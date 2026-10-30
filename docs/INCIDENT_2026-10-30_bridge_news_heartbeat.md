# Incident summary — 2026-10-30: bridge deploy, news feed, EA heartbeat drops

Context: routine "pull / stop bridge / start bridge / compile EA / sync to
terminals" deploy, followed by two live issues (news feed empty, new account
474830320 stuck on "Waiting for the price, symbol specs and account data from
the EA") surfaced after the deploy. Documented here so the pattern is
recognized faster next time.

## 1. News feed never populated (GDELT timeout too short)

**Symptom:** `.env` had `NEWS_PROVIDER=` blank (feature never enabled).
Enabled it (`NEWS_PROVIDER=gdelt`, the built-in keyless headlines adapter at
`src/news/gdeltProvider.ts`), but every poll failed with
`"Could not reach the GDELT DOC API"`.

**Root cause:** `NEWS_REQUEST_TIMEOUT_MS` was 15000 (15s), but GDELT's DOC API
routinely takes 11-18s to respond from this VPS. `fetchJson()` uses
`AbortSignal.timeout(timeoutMs)`, so every single request was aborted before
GDELT could answer — a 100% failure rate that looked like a dead API but
wasn't.

**Fix:** Raised `NEWS_REQUEST_TIMEOUT_MS` to 30000 in `vps_bridge/.env`,
restarted the bridge (not hot-reloaded — needs a full stop/start cycle).
Confirmed fixed: polls succeed on the `NEWS_REFRESH_INTERVAL_MS` (15 min)
cadence, verified by log silence (`newsPoller` only logs on *failure*) and a
direct `curl` against the GDELT endpoint returning 200 with real article JSON.

**Secondary noise, not bugs:** GDELT is a shared public API and intermittently
429s regardless of this fix — harmless, the bridge keeps the last-good cache
and flags it `stale` rather than going empty; self-heals on the next poll.

**Takeaway:** when enabling a new outbound-HTTP feature, check the vendor's
*actual* observed latency (not just vendor docs) against the configured
timeout before assuming "returned 429/can't reach" means the integration is
broken — it may just be `fetchJson`'s own abort firing early.

## 2. EA heartbeat drops under high trading load (account 255125494)

**Symptom:** Bridge log showed, for one account, a recurring
`"Terminating unresponsive EA terminal (missed heartbeat)"` /
`"EA terminal disconnected"` pair every ~45s, indefinitely. The EA
auto-reconnects within ~1s each time (not a trading outage), but it's noisy
and signals a real margin problem.

**Root cause:** That account's terminal was running very high-frequency grid
trading (dozens of deals/hour) and racked up heavy CPU time, too busy to
reply to the bridge's heartbeat PING inside the default grace window
(`HEARTBEAT_INTERVAL_MS=10000` x `MISSED_HEARTBEAT_LIMIT=2` ≈ 20-30s).

**Fix (mitigation, not root fix):** Raised `HEARTBEAT_INTERVAL_MS` to 20000 in
`.env` (doubles the grace window to ~40s), full bridge stop/start to apply.
Reduced drop frequency from every ~45s to every ~140s — better, not eliminated.

**Still open:** the EA's own `OnTimer`/grid-sweep logic is blocking long enough
to miss heartbeats under load; the real fix is investigating why that loop
takes that long, not just raising the timeout further. Flagged to the user,
not yet pursued.

## 3. New account 474830320 stuck "Waiting for price/symbol specs/account data"

**Symptom:** Account added successfully (MT5 login, EA load, and even live
trades all logged fine on the MT5 side), bridge showed it as
`"EA terminal authenticated"` / `"Terminal registered"` — yet the Android app
never got live tick/symbol data and stayed on the loading message
(`MaxLotLadderError.missingData` in `max_lot_ladder_form.dart`, which fires
whenever `symbolInfo`, `tick`, or `accountInfo` haven't arrived yet).

**Root cause:** A **full MetaEditor recompile** (`131 files compiled`) ran
against this terminal's MQL5 folder moments after the EA first loaded and
started trading. The recompile tore the EA off the chart and reloaded it
mid-session (`"expert BridgeEA removed"` -> `"loaded successfully"` in the
terminal's own Journal), which corrupted the live bridge socket: repeated
`BridgeEA: ... not delivered -- socket write failed (err 5273)` and
missed-heartbeat disconnects followed, in a tight ~45s loop, never settling.
This is a one-time collision (EA-reload-during-recompile), not the same
root cause as issue #2's sustained high-CPU heartbeat loss, even though the
bridge-side symptom (missed heartbeat) looks identical.

**Fix:** Killed that one terminal's `terminal64.exe` process directly, then
restarted the bridge. `terminalProvisioner.ts`'s `resumeAll()` runs on bridge
startup and relaunches any *registered* terminal that isn't currently
running — this gave the account a clean MT5 process + fresh bridge socket
instead of trying to repair the corrupted one in place. Confirmed stable:
`Established` TCP connection on 5555, held 4+ minutes with zero further drops.

**Diagnostic note:** `LOG_LEVEL` was `warn` in production, which hides the
`info`-level `"EA terminal authenticated"` / `"Terminal registered"` /
`"Client connected"` lines needed to tell "never connected" apart from
"connected fine, then silently dropped." Bumped to `info` for the
investigation; left at `info` afterward pending the user's call on reverting
to `warn` for quieter logs.

**Takeaway:** if an account's EA was reloaded by a compile right after
provisioning (check the terminal's own Journal for "expert ... removed" close
to a "full recompilation" line), don't just wait for the bridge's own
reconnect logic — the socket state left behind by an EA unload mid-session is
suspect. Killing + letting the bridge's `resumeAll()` relaunch is faster and
more reliable than trying to repair a flapping connection in place.

## Housekeeping found, not yet cleaned up

- `vps_bridge/device-token-for-app.txt` (an Oct 22 leftover device-token file)
  is still sitting on disk — the `jwt-401-troubleshooting` skill's own
  procedure says to delete this once the user confirms the token was copied.
  Should be deleted; left for the user/next session.
- Two previously-unidentified terminal directories
  (`5AF7A4F33D91985FB3D347081B4C3556`, `B21D846D3E7C45B98151E3AB4B3CEFB7`)
  were confirmed genuine this session and added to the EA sync allowlist
  (`metatraderx-bridge-ops` skill's `scripts/sync-ea-allowlist.sh`).

## Config changes made this session (vps_bridge/.env)

| Key | Before | After | Reason |
|---|---|---|---|
| `ASSISTANT_MAX_TOOL_ROUNDS` | (missing) | `5` | new field from `.env.example`, pulled upstream |
| `ASSISTANT_TOTAL_TIMEOUT_MS` | (missing) | `60000` | new field from `.env.example`, pulled upstream |
| `NEWS_PROVIDER` | (blank) | `gdelt` | enable the news feed |
| `NEWS_REQUEST_TIMEOUT_MS` | `15000` | `30000` | GDELT's real latency exceeds 15s |
| `HEARTBEAT_INTERVAL_MS` | `10000` | `20000` | widen heartbeat grace window for busy terminals |
| `LOG_LEVEL` | `warn` | `info` | needed for this session's live diagnosis; revisit |
