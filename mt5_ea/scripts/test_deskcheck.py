#!/usr/bin/env python3
"""unittest suite for deskcheck.py -- stdlib only, nothing to install in CI.

Run directly: python3 mt5_ea/scripts/test_deskcheck.py

Why this exists: deskcheck.py's own parser bug (raw source fed to the
format-arity scan, so a comma inside a // comment between two StringFormat
arguments was parsed as an argument separator) survived undetected for a
long time because nothing tested the tool itself, and a wrong theory of
its own behaviour (blaming `? :` ternaries) got written into its docstring
and copied into docs/USABILITY_ROADMAP.md. Testing the checker, not just
running it, is the point.
"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import deskcheck  # noqa: E402


PATH = "test.mqh"


def arity_findings(src):
    return deskcheck.check_format_arity(PATH, deskcheck.strip_comments(src))


def balance_findings(src):
    return deskcheck.check_balance(PATH, src)


def zero_memory_findings(src):
    return deskcheck.check_zero_memory(PATH, deskcheck.strip_comments(src))


def order_send_findings(src):
    return deskcheck.check_order_send_consumed(PATH, deskcheck.strip_comments(src))


def copy_findings(src):
    return deskcheck.check_copy_consumed(PATH, deskcheck.strip_comments(src))


def handle_findings(src):
    return deskcheck.check_indicator_handle(PATH, deskcheck.strip_comments(src))


class StripCommentsTest(unittest.TestCase):
    def test_line_comment_removed_but_newline_kept(self):
        src = 'int a; // trailing comment\nint b;\n'
        cleaned = deskcheck.strip_comments(src)
        self.assertNotIn('trailing comment', cleaned)
        self.assertEqual(cleaned.count('\n'), src.count('\n'))

    def test_block_comment_removed_newlines_preserved(self):
        src = 'int a;\n/* line one\nline two\nline three */\nint b;\n'
        cleaned = deskcheck.strip_comments(src)
        self.assertNotIn('line one', cleaned)
        self.assertEqual(cleaned.count('\n'), src.count('\n'))

    def test_string_literal_preserved(self):
        src = 'string s = "keep me, comma and all";\n'
        cleaned = deskcheck.strip_comments(src)
        self.assertIn('keep me, comma and all', cleaned)


class FormatArityTest(unittest.TestCase):
    def test_comment_with_comma_between_args_no_finding(self):
        # This is the exact bug: a // comment sitting between two
        # StringFormat arguments, carrying a comma of its own. The
        # pre-fix parser (raw src fed to the scan) parsed the comment's
        # comma as an argument separator and reported a phantom mismatch.
        src = (
            'string f()\n'
            '{\n'
            '   return StringFormat("%s %s",\n'
            '      a, // comment, with a comma inside it\n'
            '      b);\n'
            '}\n'
        )
        self.assertEqual(arity_findings(src), [])

    def test_comment_with_comma_would_fail_pre_fix_parser(self):
        # Proves the regression test above actually bites: running the
        # same arity scan over RAW (non-comment-stripped) source -- the
        # pre-fix behaviour -- reproduces the phantom mismatch.
        src = (
            'string f()\n'
            '{\n'
            '   return StringFormat("%s %s",\n'
            '      a, // comment, with a comma inside it\n'
            '      b);\n'
            '}\n'
        )
        pre_fix_findings = deskcheck.check_format_arity(PATH, src)
        self.assertNotEqual(pre_fix_findings, [])

    def test_genuine_mismatch_still_reported(self):
        src = 'void f() { StringFormat("%s %s", a); }\n'
        findings = arity_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertIn("expects 2 args, got 1", findings[0])

    def test_matching_arity_no_finding(self):
        src = 'void f() { StringFormat("%s %s", a, b); }\n'
        self.assertEqual(arity_findings(src), [])

    def test_ternary_argument_counted_once(self):
        src = 'void f() { StringFormat("%s", cond ? "true" : "false"); }\n'
        self.assertEqual(arity_findings(src), [])

    def test_percent_percent_adjacent_to_conversion_not_double_counted(self):
        # An earlier version of this script's flag character class
        # included a space, so "% g" (the space between %% and the next
        # specifier) matched as a second specifier. "%.1f%% give-back"
        # must count as exactly one specifier.
        src = 'void f() { StringFormat("%.1f%% give-back", x); }\n'
        self.assertEqual(arity_findings(src), [])

    def test_reports_correct_line_number(self):
        src = (
            'void f()\n'
            '{\n'
            '   int x = 1;\n'
            '   StringFormat("%s %s", x);\n'
            '}\n'
        )
        findings = arity_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertTrue(findings[0].startswith(f"{PATH}:4:"))


class BalanceTest(unittest.TestCase):
    def test_balanced_no_finding(self):
        src = 'void f() { if (a) { g(1, 2); } }\n'
        self.assertEqual(balance_findings(src), [])

    def test_brace_inside_string_ignored(self):
        src = 'void f() { string s = "{ not a brace"; }\n'
        self.assertEqual(balance_findings(src), [])

    def test_brace_inside_comment_ignored(self):
        src = 'void f() { /* { not a brace */ }\n'
        self.assertEqual(balance_findings(src), [])

    def test_unclosed_brace_reported_with_line(self):
        # A fully-balanced function followed by one stray unmatched
        # opener, so exactly one location is unambiguous.
        src = (
            'void f()\n'
            '{\n'
            '   if (a) { g(); }\n'
            '}\n'
            '{\n'
        )
        findings = balance_findings(src)
        brace_findings = [f for f in findings if 'brace' in f]
        self.assertEqual(len(brace_findings), 1)
        self.assertTrue(brace_findings[0].startswith(f"{PATH}:5:"))
        self.assertIn("unclosed brace", brace_findings[0])

    def test_unclosed_brace_across_block_comment_reports_correct_line(self):
        # Regression for the balance-check's own line-number bug: the
        # original strip() dropped newlines inside block comments, so a
        # multi-line comment before an unclosed brace shifted the
        # reported line number.
        src = (
            'void f()\n'
            '{\n'
            '   if (a) { g(); }\n'
            '}\n'
            '/* line one\n'
            '   line two\n'
            '   line three */\n'
            '{\n'
        )
        findings = balance_findings(src)
        brace_findings = [f for f in findings if 'brace' in f]
        self.assertEqual(len(brace_findings), 1)
        self.assertTrue(brace_findings[0].startswith(f"{PATH}:8:"))


class ZeroMemoryTest(unittest.TestCase):
    def test_zeroed_no_finding(self):
        src = (
            'void f()\n'
            '{\n'
            '   MqlTradeRequest req;\n'
            '   MqlTradeResult  res;\n'
            '   ZeroMemory(req);\n'
            '   ZeroMemory(res);\n'
            '}\n'
        )
        self.assertEqual(zero_memory_findings(src), [])

    def test_not_zeroed_reported(self):
        src = (
            'void f()\n'
            '{\n'
            '   MqlTradeRequest req;\n'
            '   OrderSendAsync(req, res);\n'
            '}\n'
        )
        findings = zero_memory_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertIn("req", findings[0])
        self.assertIn("ZeroMemory", findings[0])

    def test_reference_parameter_not_flagged(self):
        # A function parameter ('const MqlTradeRequest &request)') is not
        # a local declaration and must never be flagged -- it ends in ')'
        # not ';', which is exactly what the declaration regex requires.
        src = 'void f(const MqlTradeRequest &request, const MqlTradeResult &result)\n{\n}\n'
        self.assertEqual(zero_memory_findings(src), [])


class OrderSendConsumedTest(unittest.TestCase):
    def test_if_wrapped_consumed(self):
        src = 'void f() { if (!OrderSendAsync(req, res)) { return; } }\n'
        self.assertEqual(order_send_findings(src), [])

    def test_bare_call_reported(self):
        src = 'void f() { OrderSendAsync(req, res); }\n'
        findings = order_send_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertIn("OrderSendAsync", findings[0])


class CopyConsumedTest(unittest.TestCase):
    def test_if_wrapped_consumed(self):
        src = 'void f() { if (CopyBuffer(h, 0, 0, 1, buf) <= 0) { return; } }\n'
        self.assertEqual(copy_findings(src), [])

    def test_assignment_consumed(self):
        src = 'void f() { int copied = CopyRates(sym, tf, 1, bars, rates); }\n'
        self.assertEqual(copy_findings(src), [])

    def test_bare_call_reported(self):
        src = 'void f() { CopyBuffer(h, 0, 0, 1, buf); }\n'
        findings = copy_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertIn("CopyBuffer", findings[0])


class IndicatorHandleTest(unittest.TestCase):
    def test_checked_no_finding(self):
        src = (
            'void f()\n'
            '{\n'
            '   int h = iATR(sym, tf, period);\n'
            '   if (h == INVALID_HANDLE) return;\n'
            '}\n'
        )
        self.assertEqual(handle_findings(src), [])

    def test_reversed_comparison_no_finding(self):
        src = (
            'void f()\n'
            '{\n'
            '   int h = iADX(sym, tf, period);\n'
            '   if (INVALID_HANDLE != h) return;\n'
            '}\n'
        )
        self.assertEqual(handle_findings(src), [])

    def test_unchecked_reported(self):
        src = 'void f() { int h = iATR(sym, tf, period); }\n'
        findings = handle_findings(src)
        self.assertEqual(len(findings), 1)
        self.assertIn("h", findings[0])
        self.assertIn("INVALID_HANDLE", findings[0])


def bare_print_findings(src, path=PATH):
    return deskcheck.check_bare_print(path, deskcheck.strip_comments(src))


class BarePrintTest(unittest.TestCase):
    def test_bare_print_and_printformat_are_flagged(self):
        src = 'void f() { Print("x"); PrintFormat("%d", 1); }\n'
        findings = bare_print_findings(src)
        self.assertEqual(len(findings), 2)
        self.assertIn("bare Print()", findings[0])
        self.assertIn("bare PrintFormat()", findings[1])

    def test_leveled_helpers_are_clean(self):
        src = 'void f() { LogError(StringFormat("%d", 1)); LogDebug("x"); }\n'
        self.assertEqual(bare_print_findings(src), [])

    def test_the_word_in_a_string_or_comment_is_not_a_call(self):
        src = (
            '// Print( in a comment\n'
            'void f() { LogInfo("call Print(x) later"); }\n'
        )
        self.assertEqual(bare_print_findings(src), [])

    def test_logging_mqh_itself_is_exempt(self):
        src = 'void LogError(string m) { Print(m); }\n'
        self.assertEqual(bare_print_findings(src, path="mt5_ea/Logging.mqh"), [])

    def test_line_number_is_reported(self):
        src = 'void f()\n{\n   Print("x");\n}\n'
        self.assertIn(":3:", bare_print_findings(src)[0])


class RunChecksIntegrationTest(unittest.TestCase):
    def test_clean_source_no_findings(self):
        src = (
            'void f()\n'
            '{\n'
            '   MqlTradeRequest req;\n'
            '   MqlTradeResult  res;\n'
            '   ZeroMemory(req);\n'
            '   ZeroMemory(res);\n'
            '   int h = iATR(_Symbol, PERIOD_CURRENT, 14);\n'
            '   if (h == INVALID_HANDLE) return;\n'
            '   double buf[];\n'
            '   if (CopyBuffer(h, 0, 0, 1, buf) <= 0) return;\n'
            '   if (!OrderSendAsync(req, res))\n'
            '   {\n'
            '      LogError(StringFormat("send failed: %d", GetLastError()));\n'
            '      return;\n'
            '   }\n'
            '}\n'
        )
        self.assertEqual(deskcheck.run_checks(PATH, src), [])


if __name__ == "__main__":
    unittest.main()
