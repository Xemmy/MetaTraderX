#!/usr/bin/env python3
"""Static desk-check for MQL5 sources, because nothing here compiles them.

This repo has no MQL5 compiler and no MQL5 test harness, so every .mq5/.mqh
change ships on review alone. This catches mistakes that are both easy to
make and invisible until MetaEditor refuses the file, or until the rare
branch that hits them fires on a live account:

  1. Unbalanced braces/parens (comments, strings and char literals stripped
     first, so a brace inside a string or comment doesn't produce a phantom
     error; the location of the unmatched opener/closer is reported).
  2. StringFormat/PrintFormat argument arity -- a format string whose
     specifier count disagrees with the number of arguments passed. MQL5
     does not check this, and the result is garbage in the Experts log or a
     crash, usually only on the rare branch that logs.
  3. MqlTradeRequest/MqlTradeResult declared without a following
     ZeroMemory() call. MQL5 does not zero-initialise these; an unset
     type_filling, deviation or magic is a live-money bug no compiler will
     ever mention.
  4. OrderSendAsync/OrderSend/OrderCheck whose return value is not consumed
     by an if, assignment, return or boolean operator.
  5. CopyBuffer/CopyRates/CopyHigh/CopyLow/CopyClose/CopyOpen/CopyTime/
     CopyTickVolume/CopySpread whose return value is not consumed. These
     return -1 on failure and leave the destination array holding garbage
     that then prices a trade if nobody checked.
  6. An indicator handle (iATR/iADX/iMA/iRSI/iStdDev/iBands/iCustom/iMACD/
     iStochastic) assigned but never compared against INVALID_HANDLE
     nearby.
  7. A bare Print()/PrintFormat() outside Logging.mqh. Every message goes
     through LogError/LogWarn/LogInfo/LogDebug so the EA's one InpLogLevel
     input decides what reaches the Experts tab; a direct Print would
     bypass it and log at every level, including the errors-only default.

Usage:
    python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5

Exit status is 0 when clean, 1 otherwise, so it can gate CI.

Checks 2-6 all scan comment-stripped source (see strip_comments()), so a
comma or a stray keyword inside a // or /* */ comment can never trigger a
finding. That used to not be true: the format-arity scan ran over raw
source, so a comment sitting between two StringFormat arguments had its
commas parsed as argument separators, which is what produced the three
"known failures" an earlier version of this docstring listed and blamed on
`? :` ternaries. Ternaries were never the problem -- see git history on
this file for the full diagnosis. There is no known-failure list any more:
clean means clean, and a StringFormat mismatch reported by this tool is
real until proven otherwise.

An earlier version of this script also counted `%%` followed by a space and
a conversion letter (`"%.1f%% give-back"`) as a second specifier, because
its flag character class included a space, making `% g` match. That fix is
why this file is checked in rather than rewritten from memory each time --
see test_deskcheck.py for the regression test.

Window-based checks (3-6) look ahead a fixed distance from the declaration
or assignment rather than tracing control flow, so a legitimate pattern
that separates declaration from initialisation/validation further than the
window would false-positive. The windows are sized generously against this
tree's actual longest gap (see the *_WINDOW constants below); widen them if
one ever fires against a real, correct pattern.
"""

import re
import sys

FORMAT_FUNCS = ("StringFormat", "PrintFormat")
ORDER_SEND_FUNCS = ("OrderSendAsync", "OrderSend", "OrderCheck")
COPY_FUNCS = (
    "CopyBuffer", "CopyRates", "CopyHigh", "CopyLow", "CopyClose",
    "CopyOpen", "CopyTime", "CopyTickVolume", "CopySpread",
)
INDICATOR_FUNCS = (
    "iATR", "iADX", "iMA", "iRSI", "iStdDev", "iBands", "iCustom",
    "iMACD", "iStochastic",
)

# Generous on purpose -- see the window-based-checks note in the module
# docstring. ZERO_MEMORY_WINDOW and the consumed-call lookback only ever
# need to span a couple of statements in this codebase; HANDLE_WINDOW is
# sized against MarketRegimeAnalyzer.mqh's m_htfSmaHandle, whose only
# INVALID_HANDLE check sits ~4.6KB (comments included) after its
# assignment -- the largest real gap in the tree today.
ZERO_MEMORY_WINDOW = 300
CONSUMED_LOOKBACK = 60
HANDLE_WINDOW = 6000


def strip(src):
    """Comments AND string/char literal contents removed. For brace/paren
    balance, which wants literals gone so a brace inside a string never
    counts. Newlines inside block comments are preserved (as bare '\\n',
    with no other content) so line numbers computed against the result
    still match the original file."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                i += 1
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            i += 2
            while i + 1 < n and not (src[i] == '*' and src[i + 1] == '/'):
                if src[i] == '\n':
                    out.append('\n')
                i += 1
            i += 2
        elif c == '"':
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                i += 1
        elif c == "'":
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == "'":
                    i += 1
                    break
                i += 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def strip_comments(src):
    """Comments removed, string/char literals PRESERVED verbatim. For the
    format-arity and invariant checks, which need the literal contents
    (format specifiers, variable names inside strings do not matter, but
    the literal must stay intact for split_args to see real argument
    boundaries) while ignoring prose that happens to contain commas,
    keywords or parens. Newlines inside block comments are preserved so
    line numbers stay accurate."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                i += 1
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            i += 2
            while i + 1 < n and not (src[i] == '*' and src[i + 1] == '/'):
                if src[i] == '\n':
                    out.append('\n')
                i += 1
            i += 2
        elif c == '"':
            j = i
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                i += 1
            out.append(src[j:i])
        elif c == "'":
            j = i
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                    continue
                if src[i] == "'":
                    i += 1
                    break
                i += 1
            out.append(src[j:i])
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def split_args(s):
    d = 0
    cur = ''
    parts = []
    i = 0
    while i < len(s):
        c = s[i]
        if c == '"':
            cur += c
            i += 1
            while i < len(s):
                cur += s[i]
                if s[i] == '\\':
                    cur += s[i + 1]
                    i += 2
                    continue
                if s[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if c in '([':
            d += 1
        if c in ')]':
            d -= 1
        if c == ',' and d == 0:
            parts.append(cur)
            cur = ''
            i += 1
            continue
        cur += c
        i += 1
    if cur.strip():
        parts.append(cur)
    return parts


def line_of(src, pos):
    return src.count('\n', 0, pos) + 1


def check_balance(path, src):
    """Brace/paren balance over strip(src). Reports the location of every
    unmatched opener (and, defensively, of a stray closer with nothing to
    match) rather than a bare count mismatch."""
    findings = []
    stripped = strip(src)
    for open_c, close_c, name in (('{', '}', 'brace'), ('(', ')', 'paren')):
        stack = []
        located = []
        for i, c in enumerate(stripped):
            if c == open_c:
                stack.append(i)
            elif c == close_c:
                if stack:
                    stack.pop()
                else:
                    located.append((i, f"unmatched closing {name}"))
        located += [(pos, f"unclosed {name}") for pos in stack]
        for pos, msg in sorted(located):
            findings.append(f"{path}:{line_of(stripped, pos)}: {msg}")
    return findings


def check_format_arity(path, cleaned):
    """StringFormat/PrintFormat specifier count vs. argument count, over
    comment-stripped source so a comma inside a comment between two
    arguments can never be parsed as an argument separator."""
    findings = []
    for m in re.finditer(r'\b(' + '|'.join(FORMAT_FUNCS) + r')\s*\(', cleaned):
        start = m.end()
        d = 1
        i = start
        n = len(cleaned)
        while i < n and d > 0:
            if cleaned[i] == '"':
                i += 1
                while i < n:
                    if cleaned[i] == '\\':
                        i += 2
                        continue
                    if cleaned[i] == '"':
                        i += 1
                        break
                    i += 1
                continue
            if cleaned[i] == '(':
                d += 1
            elif cleaned[i] == ')':
                d -= 1
            i += 1
        body = cleaned[start:i - 1]
        args = split_args(body)
        if not args:
            continue
        fmt = args[0].strip()
        if not fmt.startswith('"'):
            continue
        lit = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', fmt))
        lit = lit.replace('%%', '')
        specs = len(re.findall(
            r'%[-+#0-9.]*(?:I64[duxX]|ll[duxX]|[dioxXucsfeEgGp])', lit))
        got = len(args) - 1
        if specs != got:
            line = line_of(cleaned, m.start())
            findings.append(f"{path}:{line}: {m.group(1)} expects {specs} args, got {got}")
    return findings


def check_zero_memory(path, cleaned):
    """MqlTradeRequest/MqlTradeResult local declarations must be followed
    by a ZeroMemory() call on the same variable within ZERO_MEMORY_WINDOW
    characters. Matches only bare local declarations ('Type var;'), not
    reference parameters ('const Type &var'), which end in ')' not ';'."""
    findings = []
    for m in re.finditer(r'\b(MqlTradeRequest|MqlTradeResult)\s+(\w+)\s*;', cleaned):
        typ, var = m.group(1), m.group(2)
        window = cleaned[m.end():m.end() + ZERO_MEMORY_WINDOW]
        if not re.search(r'\bZeroMemory\s*\(\s*' + re.escape(var) + r'\s*\)', window):
            line = line_of(cleaned, m.start())
            findings.append(f"{path}:{line}: {var} ({typ}) declared without a following ZeroMemory({var})")
    return findings


_CONSUMED_TAIL_RE = re.compile(
    r'('
    r'\b(if|while)\s*\(\s*!?\s*'
    r'|(?<![=!<>])=\s*'
    r'|\breturn\s*'
    r'|(?:&&|\|\|)\s*'
    r'|!\s*'
    r')$'
)


def _is_consumed(cleaned, call_start):
    prefix = cleaned[max(0, call_start - CONSUMED_LOOKBACK):call_start].rstrip()
    return bool(_CONSUMED_TAIL_RE.search(prefix))


def _check_unconsumed(path, cleaned, funcs, label):
    findings = []
    pattern = re.compile(r'\b(' + '|'.join(funcs) + r')\s*\(')
    for m in pattern.finditer(cleaned):
        if not _is_consumed(cleaned, m.start()):
            line = line_of(cleaned, m.start())
            findings.append(f"{path}:{line}: {m.group(1)} return value not consumed ({label})")
    return findings


def check_order_send_consumed(path, cleaned):
    """OrderSendAsync/OrderSend/OrderCheck must feed an if, an assignment,
    a return or a boolean operator -- never a bare statement."""
    return _check_unconsumed(path, cleaned, ORDER_SEND_FUNCS, "order-send/check")


def check_copy_consumed(path, cleaned):
    """Series/indicator Copy* calls must feed an if, an assignment, a
    return or a boolean operator. They return -1 on failure and otherwise
    leave the destination array holding garbage."""
    return _check_unconsumed(path, cleaned, COPY_FUNCS, "series copy")


def check_indicator_handle(path, cleaned):
    """An indicator handle assigned from iATR/iADX/... must be compared
    against INVALID_HANDLE somewhere within HANDLE_WINDOW characters."""
    findings = []
    pattern = re.compile(r'\b(\w+)\s*=\s*(' + '|'.join(INDICATOR_FUNCS) + r')\s*\(')
    for m in pattern.finditer(cleaned):
        var, fn = m.group(1), m.group(2)
        window = cleaned[m.end():m.end() + HANDLE_WINDOW]
        check_re = re.compile(
            r'\b' + re.escape(var) + r'\s*(?:==|!=)\s*INVALID_HANDLE'
            r'|INVALID_HANDLE\s*(?:==|!=)\s*\b' + re.escape(var) + r'\b'
        )
        if not check_re.search(window):
            line = line_of(cleaned, m.start())
            findings.append(f"{path}:{line}: {var} ({fn} handle) never checked against INVALID_HANDLE")
    return findings


LOGGING_FILE = "Logging.mqh"


def check_bare_print(path, cleaned):
    """Print/PrintFormat called anywhere but Logging.mqh (see check 7 in
    the module docstring). Scans comment-stripped source with string
    literal contents blanked, so the word inside a message or a comment
    never matches; a match must be the identifier itself followed by `(`."""
    if path.replace('\\', '/').rsplit('/', 1)[-1] == LOGGING_FILE:
        return []
    findings = []
    for m in re.compile(r'(?<![\w.])(Print|PrintFormat)\s*\(').finditer(blank_strings(cleaned)):
        findings.append(
            f"{path}:{line_of(cleaned, m.start())}: bare {m.group(1)}() bypasses InpLogLevel -- "
            f"use LogError/LogWarn/LogInfo/LogDebug (Logging.mqh)"
        )
    return findings


def blank_strings(src):
    """src with every string/char literal's contents replaced by spaces
    (quotes and length kept, so offsets and line numbers still line up)."""
    return re.sub(r'"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'',
                  lambda m: m.group(0)[0] + ' ' * (len(m.group(0)) - 2) + m.group(0)[-1], src)


CHECKS = (
    check_balance,       # runs on strip(src)
    check_format_arity,  # the rest run on strip_comments(src)
    check_zero_memory,
    check_order_send_consumed,
    check_copy_consumed,
    check_indicator_handle,
    check_bare_print,
)


def run_checks(path, src):
    findings = []
    findings += check_balance(path, src)
    cleaned = strip_comments(src)
    for check in CHECKS[1:]:
        findings += check(path, cleaned)
    return findings


def main(argv):
    ok = True
    for path in argv[1:]:
        src = open(path, encoding='utf-8', errors='replace').read()
        for finding in run_checks(path, src):
            ok = False
            print(finding)
    print("DESK-CHECK CLEAN" if ok else "DESK-CHECK FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
