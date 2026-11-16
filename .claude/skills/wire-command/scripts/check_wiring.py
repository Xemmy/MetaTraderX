#!/usr/bin/env python3
"""Check that a wire message type is registered everywhere it needs to be.

Two of the registration points in this repo fail *silently* when missed:
a type absent from envelope.schema.ts's enum is rejected at validation
time, and a type absent from relay.ts's forwardedToEa validates fine,
ACKs delivered:true, and never reaches MT5. Neither is caught by tsc.
This script makes both visible.

    check_wiring.py MY_TYPE --kind command   # check one type
    check_wiring.py --all                    # audit every known type for drift

Exits non-zero if a required registration point is missing.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

# Resolve the repo root from this file's location: .claude/skills/wire-command/scripts/
ROOT = Path(__file__).resolve().parents[4]

TYPES_TS = ROOT / "vps_bridge/src/schemas/types.ts"
ENVELOPE_TS = ROOT / "vps_bridge/src/schemas/envelope.schema.ts"
VALIDATOR_TS = ROOT / "vps_bridge/src/schemas/validator.ts"
RELAY_TS = ROOT / "vps_bridge/src/relay.ts"
SCHEMA_DIR = ROOT / "vps_bridge/src/schemas"
BRIDGE_TEST_DIR = ROOT / "vps_bridge/test"
WS_SERVICE = ROOT / "android_app/lib/core/network/websocket_service.dart"
WIRE_LABELS = ROOT / "android_app/lib/core/utils/wire_labels.dart"
DART_MSG_TYPE = ROOT / "android_app/lib/core/models/message_type.dart"
EA_MAIN = ROOT / "mt5_ea/BridgeEA.mq5"
EA_DIR = ROOT / "mt5_ea"

OK, MISSING, NA = "OK", "MISSING", "n/a"


def read(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def block(text: str, start_pat: str, end: str = "];") -> str:
    """The text between a starting pattern and the next terminator."""
    m = re.search(start_pat, text)
    if not m:
        return ""
    tail = text[m.end():]
    stop = tail.find(end)
    return tail[:stop] if stop != -1 else tail


# ---------------------------------------------------------------- collectors

def message_type_union() -> set[str]:
    # The union is derived: `MessageType = (typeof MESSAGE_TYPES)[number]`.
    body = block(read(TYPES_TS), r"export const MESSAGE_TYPES\s*=\s*\[", "]")
    return set(re.findall(r'"([A-Z][A-Z0-9_]*)"', body))


def envelope_enum() -> set[str]:
    text = read(ENVELOPE_TS)
    if re.search(r"enum:\s*\[?\s*\.{0,3}\s*MESSAGE_TYPES", text):
        return message_type_union()  # envelope enum is the shared list
    body = block(text, r"enum:\s*\[", "]")
    return set(re.findall(r'"([A-Z][A-Z0-9_]*)"', body))


def validator_keys() -> set[str]:
    return set(re.findall(r"^\s*([A-Z][A-Z0-9_]*)\s*:\s*ajv\.compile\(", read(VALIDATOR_TS), re.M))


def forwarded_to_ea() -> set[str]:
    body = block(read(RELAY_TS), r"export const forwardedToEa[^=]*=\s*\[")
    return set(re.findall(r'"([A-Z][A-Z0-9_]*)"', body))


def schema_file_for(wire_type: str) -> Path | None:
    for path in sorted(SCHEMA_DIR.glob("*.schema.ts")):
        if re.search(rf'\$id:\s*"{re.escape(wire_type)}"', read(path)):
            return path
    return None


def has_forwarding_test(wire_type: str) -> bool:
    pat = re.compile(rf"forwardedToEa\s*\)\s*\.toContain\(\s*[\"']{re.escape(wire_type)}[\"']")
    return any(pat.search(read(p)) for p in BRIDGE_TEST_DIR.glob("*.test.ts"))


def ack_labels() -> set[str]:
    return set(re.findall(r"^\s*'([A-Z][A-Z0-9_]*)'\s*:", read(WIRE_LABELS), re.M))


def app_sends(wire_type: str) -> bool:
    return bool(re.search(rf"_sendSigned\(\s*'{re.escape(wire_type)}'", read(WS_SERVICE)))


def dart_message_types() -> set[str]:
    return set(re.findall(r"\(\s*'([A-Z][A-Z0-9_]*)'\s*\)", read(DART_MSG_TYPE)))


def ea_dispatches(wire_type: str) -> bool:
    return bool(re.search(rf'type\s*==\s*"{re.escape(wire_type)}"', read(EA_MAIN)))


def ea_broadcasts(wire_type: str) -> bool:
    pat = re.compile(rf'BuildEnvelope\(\s*"{re.escape(wire_type)}"')
    return any(pat.search(read(p)) for p in list(EA_DIR.glob("*.mq5")) + list(EA_DIR.glob("*.mqh")))


# ------------------------------------------------------------------- checking

def check(wire_type: str, kind: str) -> list[tuple[str, str, str]]:
    """Returns (label, status, hint) rows for one type."""
    rows: list[tuple[str, str, str]] = []

    def add(label: str, present: bool, required: bool, hint: str) -> None:
        if not required:
            rows.append((label, NA, ""))
        else:
            rows.append((label, OK if present else MISSING, "" if present else hint))

    inbound = kind in ("command", "request")

    add("schemas/types.ts  MessageType union", wire_type in message_type_union(), inbound,
        f'add `| "{wire_type}"` to the union')
    add("schemas/<name>.schema.ts", schema_file_for(wire_type) is not None, inbound,
        f'new file exporting a schema with $id: "{wire_type}"')
    add("schemas/validator.ts  payloadValidators", wire_type in validator_keys(), inbound,
        f"add `{wire_type}: ajv.compile(...)` (tsc also catches this)")
    add("schemas/envelope.schema.ts  type enum", wire_type in envelope_enum(), inbound,
        "SILENT FAILURE: every send is rejected as an invalid type")
    add("relay.ts  forwardedToEa", wire_type in forwarded_to_ea(), kind == "command",
        "SILENT FAILURE: ACKs delivered:true and never reaches MT5")
    add("test/  asserts forwardedToEa membership", has_forwarding_test(wire_type), kind == "command",
        f'add `expect(forwardedToEa).toContain("{wire_type}")`')
    add("websocket_service.dart  send method", app_sends(wire_type), inbound,
        f"add a method calling _sendSigned('{wire_type}', ...)")
    add("wire_labels.dart  _ackLabels", wire_type in ack_labels(), kind == "command",
        "without it the trader sees a raw wire token in the ACK toast")
    # Commands only: a bridge-answered request is never forwarded, so the EA
    # has no branch for it by design (GET_TRADE_HISTORY, GET_NEWS, ...).
    add("BridgeEA.mq5  dispatch branch", ea_dispatches(wire_type), kind == "command",
        f'add `else if(type == "{wire_type}")` calling a handler')
    add("message_type.dart  enum member", wire_type in dart_message_types(), kind == "broadcast",
        f"add an enum member with wire value '{wire_type}'")
    add("mt5_ea  BuildEnvelope sender", ea_broadcasts(wire_type), kind == "broadcast",
        f'send it via SendLine(BuildEnvelope("{wire_type}", payload))')

    if kind == "request":
        forwarded = wire_type in forwarded_to_ea()
        rows.append((
            "relay.ts  forwardedToEa (must be ABSENT)",
            MISSING if forwarded else OK,
            "a bridge-answered request must not be forwarded to the EA" if forwarded else "",
        ))

    return rows


def report(wire_type: str, kind: str) -> bool:
    rows = check(wire_type, kind)
    width = max(len(label) for label, _, _ in rows)
    print(f"\n{wire_type}  (kind: {kind})\n")
    for label, status, hint in rows:
        mark = {OK: "PASS", MISSING: "FAIL", NA: "  --"}[status]
        line = f"  {mark}  {label.ljust(width)}"
        print(f"{line}  {hint}" if hint else line)
    failed = [r for r in rows if r[1] == MISSING]
    print()
    if failed:
        print(f"  {len(failed)} registration point(s) missing.\n")
        return False
    print("  Fully wired.\n")
    return True


def audit_all() -> bool:
    """Cross-check the invariants that hold across every registered type."""
    union, envelope, validators, forwarded = (
        message_type_union(), envelope_enum(), validator_keys(), forwarded_to_ea())
    labels, dart = ack_labels(), dart_message_types()

    problems: list[str] = []
    warnings: list[str] = []

    def diff(desc: str, missing: set[str]) -> None:
        for t in sorted(missing):
            problems.append(f"  {t}: {desc}")

    diff("in MessageType union but NOT in envelope enum -- every send rejected", union - envelope)
    diff("in envelope enum but NOT in MessageType union", envelope - union)
    diff("in MessageType union but NOT in payloadValidators", union - validators)
    diff("in forwardedToEa but NOT in MessageType union", forwarded - union)
    diff("no schema file with a matching $id", {t for t in union if schema_file_for(t) is None})

    for t in sorted(forwarded):
        # A type forwarded to the EA with nothing to receive it is a genuine
        # silent drop -- the command arrives at MT5 and is ignored.
        if not ea_dispatches(t):
            problems.append(f"  {t}: forwarded to the EA but BridgeEA.mq5 has no dispatch branch")
        # A missing ACK label is only advisory: humanAckLabel derives a
        # readable sentence from any unmapped type by design, and silent
        # plumbing commands (SUBSCRIBE_SYMBOLS, REQUEST_STRUCTURE_ANALYSIS)
        # never surface an ACK toast at all. Worth a look, not a failure.
        if app_sends(t) and t not in labels:
            warnings.append(f"  {t}: no wire_labels ACK label (fine if it raises no ACK toast)")

    print(f"\nAudit: {len(union)} inbound types, {len(forwarded)} forwarded to the EA, "
          f"{len(dart)} app-side message types.\n")
    if problems:
        print("Drift found:\n" + "\n".join(problems) + "\n")
    else:
        print("  No drift: every inbound type is registered consistently across all tiers.\n")
    if warnings:
        print("Advisory:\n" + "\n".join(warnings) + "\n")
    return not problems


def suggest_carriers(field: str) -> bool:
    """Step 0: is this data already on the wire?

    Adding a second channel for something an existing payload already carries
    is worse than doing nothing -- two sources that can disagree. Returns True
    when nothing already carries it (i.e. it is safe to add a new type).
    """
    text = read(TYPES_TS)
    needle = re.compile(rf"\b{re.escape(field)}\b")

    carriers: list[tuple[str, str]] = []
    for m in re.finditer(r"export interface (\w+)\s*\{", text):
        name = m.group(1)
        body = block(text[m.start():], r"\{", "\n}")
        if needle.search(body):
            direction = ("EA->app broadcast" if "EA->bridge->app only" in text[max(0, m.start() - 700):m.start()]
                         else "inbound/other")
            carriers.append((name, direction))

    senders = sorted(set(
        s for p in list(EA_DIR.glob("*.mq5")) + list(EA_DIR.glob("*.mqh"))
        for s in re.findall(r'BuildEnvelope\(\s*"([A-Z][A-Z0-9_]*)"', read(p))))

    app_hits = []
    app_lib = ROOT / "android_app/lib"
    if app_lib.exists():
        for p in app_lib.rglob("*.dart"):
            if needle.search(read(p)):
                app_hits.append(str(p.relative_to(ROOT)))

    print(f"\nStep 0 -- is `{field}` already on the wire?\n")
    if carriers:
        print("  ALREADY CARRIED BY:")
        for name, direction in carriers:
            print(f"    types.ts  {name}  ({direction})")
    else:
        print("  No existing payload in types.ts carries this field.")

    if app_hits:
        print(f"\n  App already references it in {len(app_hits)} file(s):")
        for h in app_hits[:6]:
            print(f"    {h}")

    print(f"\n  EA currently emits {len(senders)} envelope type(s): {', '.join(senders)}")

    if carriers:
        print("\n  => An existing payload already delivers this. Prefer an app-side change;\n"
              "     adding a second channel creates two sources that can disagree.\n")
        return False
    print("\n  => Nothing carries it yet. Continue to Step 1 (classify the direction).\n")
    return True


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("wire_type", nargs="?", help="e.g. SCALE_OUT")
    ap.add_argument("--carries", metavar="FIELD",
                    help="Step 0: report which existing payloads already carry FIELD")
    ap.add_argument("--kind", choices=("command", "broadcast", "request"), default="command",
                    help="direction of travel (default: command)")
    ap.add_argument("--all", action="store_true", help="audit every existing type for drift")
    args = ap.parse_args()

    if not TYPES_TS.exists():
        print(f"error: cannot find the repo at {ROOT} (looked for {TYPES_TS})", file=sys.stderr)
        return 2
    if args.carries:
        return 0 if suggest_carriers(args.carries) else 1
    if args.all:
        return 0 if audit_all() else 1
    if not args.wire_type:
        ap.error("give a wire type, --carries FIELD, or --all")
    return 0 if report(args.wire_type.upper(), args.kind) else 1


if __name__ == "__main__":
    sys.exit(main())
