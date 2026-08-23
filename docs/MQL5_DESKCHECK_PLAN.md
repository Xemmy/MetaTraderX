# An enforced MQL5 safety net in CI

> **Status: IMPLEMENTED.** All six plan items landed: the `strip_comments()` parser fix, located
> brace/paren balance errors, the four new invariant checks, `test_deskcheck.py` (27 stdlib
> `unittest` cases), `.github/workflows/mt5-ea-ci.yml` (gating, no `continue-on-error`), and the
> doc corrections (this file, `docs/USABILITY_ROADMAP.md`'s review section, `mt5_ea/README.md`,
> root `README.md`). `deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5` now prints `DESK-CHECK CLEAN`, exit
> 0 — it printed `DESK-CHECK FAILED`, exit 1, before this change. No `.mq5`/`.mqh` source changes
> and no `#property version` bump, exactly as this plan predicted: the EA had no violations to
> fix, and nothing under `mt5_ea/scripts/` or `.github/` ships to a terminal.
>
> **Confirmed by a real GitHub Actions run.** Item 7 is done: `mt5_ea desk-check` (workflow
> `.github/workflows/mt5-ea-ci.yml`, run 1, `24eeb17`) executed on GitHub and reported `success` —
> not just well-formed YAML, an actual gated run. Every later `mt5_ea/**` push on this branch has
> kept it green. The original investigation below *was* run — every claim about current behaviour
> was reproduced, and every proposed check was prototyped against the full EA source. Line
> references were accurate when written; re-confirm before relying on any one of them.

## Context

`mt5_ea/` is 16,204 lines of MQL5 — the only component that touches real money — and the only
component with **zero CI**. `vps_bridge` and `android_app` both have gating workflows (lint, type
check, 564 bridge tests). `mt5_ea/` has none.

A tool for this already exists and was written for exactly this purpose.
`mt5_ea/scripts/deskcheck.py`'s own docstring says *"Exit status is 0 when clean, 1 otherwise, so
it can gate CI."* It has never gated anything, because **it fails on this repo's own tree**:

```
mt5_ea/RescueHedge.mqh:2010: StringFormat expects 19 args, got 20
mt5_ea/BridgeEA.mq5:3993:   StringFormat expects 16 args, got 17
mt5_ea/BridgeEA.mq5:4239:   StringFormat expects 11 args, got 15
DESK-CHECK FAILED
```

### The documented cause is wrong

The docstring calls these known false positives and blames `? :` ternaries being split on
top-level commas. That is not what happens.

The real cause: **the format-arity scan runs over raw `src`, while only the brace/paren check
runs over comment-stripped source.** Every comma inside a `//` comment sitting between two
arguments is parsed as an argument separator. Dumping the parsed arguments for
`BuildAccountInfoJson` (`BridgeEA.mq5:4239` — 11 specifiers, 11 real arguments) shows it:

```
[7]  'symbolBlock'
[8]  '// Phase RISK: ACCOUNT_MARGIN_FREE'                        <- comment fragment
[9]  "consumed by the bridge's Free // Margin Ratio guard (..."  <- comment fragment
[10] '// Rescue Hedge gate: the app must know whether this ...'  <- comment fragment
[11] 'since on // a netting/exchange account the same order ...' <- comment fragment
[12] 'not just the boolean'                                      <- comment fragment
[13] "so the app // can explain WHICH mode blocked it. AccountMarginModeName()"
[14] 'IsHedgingAccount() ? "true" : "false"'
```

11 real arguments + 4 phantom commas = 15. The ternary at `[14]` was counted correctly as **one**
argument. Ternaries were never the problem. All three reported failures have the same cause.

### It can hide bugs, not just cry wolf

Note `[13]`. The real argument `DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2)` was
**swallowed into a comment fragment and lost**. The parser is not merely over-counting — it is
mis-parsing.

The consequence runs the other way too: a comment carrying exactly one comma inflates the count
by exactly one, which would **mask a genuinely missing argument**. The checker can hide the class
of bug it exists to find.

### The repo already warned itself about this

Both `deskcheck.py` and `docs/USABILITY_ROADMAP.md` carry a hand-verified "known failures" list —
19/19, 16/16, 11/11 — and the roadmap explicitly records that an earlier version of that list
named the wrong function, *"which would have let a genuine new mismatch hide behind 'known'."*

**The list is stale again right now.** The tool prints 20, 17 and 15 against a note claiming 19,
16 and 11. The mechanism the roadmap warned about is live.

**Intended outcome:** the desk-check runs clean, gains checks for the MQL5 invariants this EA
already honours, gets its own tests, and gates CI on every `mt5_ea/**` change — so discipline
that currently lives only in code review survives the next contributor.

---

## What is already true — verified, do not re-audit

Every proposed check was prototyped against the full tree. All five come back **clean, zero false
positives**, so each can gate from day one:

| Invariant | Sites | Violations |
|---|---|---|
| `MqlTradeRequest`/`MqlTradeResult` zeroed before use | 16 | 0 |
| `OrderSendAsync`/`OrderSend`/`OrderCheck` return consumed | 16 | 0 |
| `CopyBuffer`/`CopyRates`/`CopyHigh`/… return consumed | 20 | 0 |
| Indicator handle checked against `INVALID_HANDLE` | all | 0 |
| `StringFormat`/`PrintFormat` arity, after the parser fix | all | 0 |

**Say this plainly in the commit messages: these checks fix no existing bug.** The EA is correct
today. They are regression guards. The one real defect being fixed is the desk-check's own parser.

That is not an argument against doing it. It is the argument *for* doing it now, while the
baseline is clean — a checker introduced against a dirty tree gets a suppression list, and a
suppression list is how this tool got into its current state.

---

## Plan

### 1. Fix the parser — `mt5_ea/scripts/deskcheck.py`

Add `strip_comments(src)` alongside the existing `strip()`:

- removes `//` and `/* */` comments but **preserves string and char literals** — unlike `strip()`,
  which removes both; the arity check needs the format literal intact;
- emits a `\n` for every newline consumed inside a block comment, so reported line numbers stay
  accurate.

Run the format-arity scan over `strip_comments(src)` instead of raw `src`. Leave the brace/paren
balance check on `strip()`, which wants literals gone.

**Prototyped:** this takes the tree from three failures to zero, and confirms no genuine arity
mismatch was hiding behind the false ones.

### 2. Make the balance check actionable

`brace MISMATCH 5121 vs 5120` across a 4,586-line file names no location — it tells you something
is wrong and leaves you to bisect by hand. Track the line of each unmatched opener on a stack and
report it:

```
mt5_ea/BridgeEA.mq5:2317: unclosed brace
```

Same for parens.

### 3. Add four MQL5 invariant checks

Ordered by what it costs when violated. Each must stay **low-false-positive** — the lesson of
this entire change is that a tool which cries wolf gets ignored, and this one was ignored for
precisely that reason.

- **`ZeroMemory` on trade structs.** For each `MqlTradeRequest|MqlTradeResult <var>;`, require a
  `ZeroMemory(<var>)` in the following window. MQL5 does not zero-initialise these; an unset
  `type_filling`, `deviation` or `magic` is a live-money bug no compiler will ever mention.
- **Unconsumed order-send return.** `OrderSendAsync`/`OrderSend`/`OrderCheck` whose result feeds
  no `if`, assignment, `return` or operator. CLAUDE.md already mandates this — *"Always implement
  robust error handling (e.g. checking `GetLastError()`) after execution attempts"* — and nothing
  has ever enforced it.
- **Unconsumed series/indicator copy.** `CopyBuffer`, `CopyRates`, `CopyHigh`, `CopyLow`,
  `CopyClose`, `CopyOpen`, `CopyTime`, `CopyTickVolume`, `CopySpread`. These return `-1` on
  failure and leave the destination array holding garbage that then prices a trade.
- **Unvalidated indicator handle.** `<var> = iATR|iADX|iMA|iRSI|iStdDev|iBands|iCustom|iMACD|
  iStochastic(...)` with no `INVALID_HANDLE` comparison in the following window.

All four scan `strip_comments(src)`, so prose inside comments can never trigger them — the same
bug, avoided by construction.

### 4. Give the desk-check its own tests — `mt5_ea/scripts/test_deskcheck.py`

**This is the part that matters most for durability.** The parser bug survived because nothing
tested the tool, and its docstring encoded a wrong theory of its own behaviour which then
propagated into `docs/USABILITY_ROADMAP.md` and stayed there.

Refactor `deskcheck.py` so each check is an importable function returning findings, with the
`print`/`sys.exit` shell under `if __name__ == "__main__":`. Then test with stdlib `unittest`
only — no new dependency, nothing to install in CI:

- **Regression for this bug:** a `StringFormat` with comments carrying commas between its
  arguments → no finding. **Confirm this test fails against the pre-fix parser** before trusting it.
- A genuine arity mismatch → still reported. Guards against "fixing" the checker into silence.
- A `? :` ternary argument → no finding, pinning the behaviour the docstring got wrong.
- `%%` adjacent to a conversion letter (`"%.1f%% give-back"`) → no finding. The docstring records
  this as a real past bug — an earlier flag character class included a space, so `% g` matched —
  and it has no test today.
- One positive and one negative fixture for each of the four new checks.
- An unbalanced brace → reported, with the correct line number.

### 5. Wire it into CI — `.github/workflows/mt5-ea-ci.yml`

New workflow mirroring `vps-bridge-ci.yml`'s triggers: `pull_request` and `push` on `main` and
`claude/trade-manager-ecosystem-ydk7np`, both filtered to `mt5_ea/**` plus the workflow file, and
`workflow_dispatch`.

```yaml
- uses: actions/setup-python@v5   # pin 3.12 rather than riding the runner image
- run: python3 mt5_ea/scripts/test_deskcheck.py
- run: python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5
```

**Gating — no `continue-on-error`.** The `dart format` step in `flutter-ci.yml` is deliberately
non-gating for a reason stated in its own comment; that reasoning does not apply here, because
the desk-check passes clean.

Run the tests **before** the desk-check, so a broken checker is distinguishable from a broken EA.

### 6. Correct the stale notes

- **`deskcheck.py`'s docstring** — replace the ternary misdiagnosis and the three-item known-
  failures list with what the tool now does. There is no known-failure list any more: clean means
  clean. **Keep** the `%%`-flag-class note; it is accurate, and it explains why this file is
  checked in rather than rewritten from memory each time.
- **`docs/USABILITY_ROADMAP.md`** — its review section repeats the ternary theory and the
  hand-counted 19/16/11. Correct it and add a status row for this work.
- **`mt5_ea/README.md` and the root `README.md`** layout table — say the gate exists and what it
  enforces, so a contributor learns it before CI tells them.

---

## Files

| File | Change |
|---|---|
| `mt5_ea/scripts/deskcheck.py` | Parser fix, located balance errors, four new checks, importable refactor, docstring rewrite |
| `mt5_ea/scripts/test_deskcheck.py` | **new** — stdlib `unittest` suite |
| `.github/workflows/mt5-ea-ci.yml` | **new** — gating workflow |
| `docs/USABILITY_ROADMAP.md` | Correct the stale diagnosis; add a status row |
| `mt5_ea/README.md`, `README.md` | Document the gate |

**No `.mq5`/`.mqh` source changes** — the EA has no violations to fix.

Suggested commit series, each leaving the desk-check clean: (1) parser fix + located balance
errors, (2) the test suite, (3) the four invariant checks, (4) the CI workflow, (5) the doc
corrections.

## Versioning

**Assumption — flag it in the commit and overrule if you disagree:** no `#property version` bump
on `BridgeEA.mq5`. Nothing under `mt5_ea/scripts/` or `.github/` ships to a terminal; the
deployed EA is byte-identical, and bumping it would tell an operator to reinstall an unchanged
file. `vps_bridge` and `android_app` are untouched, so their versions hold too.

## Verification

1. `python3 mt5_ea/scripts/test_deskcheck.py` — all green.
2. **Confirm the regression test genuinely bites.** Stash the parser fix, re-run, watch the
   comment-between-args test fail, unstash. Do this; do not assume it.
3. `python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5` → `DESK-CHECK CLEAN`, exit 0.
   It prints `DESK-CHECK FAILED`, exit 1, on the current tree — that difference is the deliverable.
4. Negative end-to-end: temporarily delete a `ZeroMemory(req)` and drop an argument from a
   `StringFormat`; confirm both are reported with correct line numbers; revert.
5. `cd vps_bridge && npm test` → 564 passing, unchanged. Nothing here touches the bridge; this is
   proof of that, not a real risk.
6. `flutter test` is not runnable in this container (no Flutter SDK) and no Dart file changes. CI
   covers it.
7. After pushing, **confirm the new workflow actually ran** on GitHub. A workflow whose path
   filter never matches is indistinguishable from one that passes.

## Open risks

- **A gating check on the one component with no compiler** means CI can now block a change it
  cannot actually verify compiles. The desk-check is a lint, not a build — say so in the workflow
  name so a red run is not mistaken for a compile failure.
- **Window-based checks are heuristics.** The `ZeroMemory` and `INVALID_HANDLE` checks look ahead
  a fixed distance. A legitimate pattern that separates declaration from initialisation further
  than the window would false-positive. Keep the window generous and revisit if one ever fires.
- **The checker is now load-bearing.** Once CI gates on it, a bug in `deskcheck.py` blocks EA
  work. That is what §4's test suite is for, and it is why the tests run first in the workflow.
