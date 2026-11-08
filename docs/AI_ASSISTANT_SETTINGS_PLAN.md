# AI Assistant settings changes plan ("auto sl", "auto tp", …)

## Context

The trader wants to type short commands such as `auto sl`, `auto sl 1%`, `auto tp 30 pips`, `kill switch 8%` or `breakeven off` into the in-app AI Assistant and have the matching setting change. This should also work for free-form requests like "tighten my kill switch to 8 percent".

Today the assistant cannot do this. It is **read-only by construction**:
- Every bridge tool is a `get_*` lookup over `AssistantDataSource` (`vps_bridge/src/assistant/tools.ts:13-43`).
- The system prompt says it "cannot place, close, or modify any trade" (`promptBuilder.ts:52-56`).
- The answer is plain text with Copy and Retry buttons only (`assistant_tab.dart:344-469`).
- Docs state this as a hard constraint: `docs/USABILITY_ROADMAP.md` Phase 16/17 and `vps_bridge/README.md:946-997`.

**Decisions made with the user (2026-11-08):**

| Question | Decision |
|---|---|
| How changes are applied | **Confirm card, then one tap.** The assistant only *proposes*. The app shows a card with the old and new values. Nothing changes until the trader taps Apply and confirms. The change then goes out as the normal HMAC-signed command through the normal guards. |
| Scope | **EA settings only.** That means (a) Auto SL / Auto TP (Manual Risk/TP Guards), (b) the other `SET_EA_CONFIG` protection groups, and (c) the EA toggles/rules commands. App-only settings (theme, flags, ticket presets, alerts) are **out of scope**. |
| New modes | **Existing settings first.** Phase 1 maps only to settings that exist. If a request can't be expressed (e.g. "auto sl 20 pips"), the assistant explains why. SL-pips mode, TP R-multiple mode and per-symbol guards come in Phase 2. |
| Where commands are parsed | **Local parser plus AI fallback.** A strict parser on the device handles common short commands instantly, with no LLM call. Everything else goes to the LLM, which can propose changes through a new tool. |

**Safety principle (non-negotiable).** No bridge code path gains the ability to send a command.
- A proposal is data returned to the requesting app. Only the app sends the command, and only after a human tap.
- Card text is rendered **from the payload by app code**, never from model prose. A model can't mislabel what Apply does.
- Every existing settings-screen safety gate also applies to the card:
  - the >25 % Auto SL "I understand" tick box,
  - typing `DISABLE` to turn the kill switch off,
  - typing `INCLUDE` for foreign positions.

## Status

**Planned 2026-11-08; not started.** The next session starts at Phase 1, step 1 (bridge schemas), loading the `metatraderx` and `wire-command` skills first. Line numbers below were correct at bridge 1.31.0, EA 4.41, app 2.56.0+128; re-grep before editing.

---

## Phase 1: Proposals for existing settings

### Allow-list (what the assistant may propose)

| Kind (wire type) | Fields allowed | Risk tier on the card |
|---|---|---|
| `SET_EA_CONFIG.manualRiskGuard` | `enabled`, `riskPercent`, `virtual` | **elevated** when enabling: it writes SLs immediately and can stop out an over-budget group (`setEaConfig.schema.ts:230-236`). Tick box if `riskPercent > kManualRiskHighPercent` (25, `manual_risk_guard_section.dart:100`). |
| `SET_EA_CONFIG.manualTpGuard` | `enabled`, `mode` PIPS/MONEY, `pips`, `money`, `virtual` | normal; it writes TPs immediately, so the card says so |
| `SET_EA_CONFIG.killSwitch` | `maxDrawdownPercent`, `preferHedgeOnTrip` | **typed `DISABLE`** when the result is 0/off (same gate as `ea_tuning_section.dart:926-968`) |
| `SET_EA_CONFIG.gridBreakeven`, `globalBreakeven`, `globalBreakevenTrail`, `virtualSlTp` | all schema fields | normal |
| `SET_EA_CONFIG.basketScope` | `includeManual`, `includeForeign` | **typed `INCLUDE`** for `includeForeign: true` (`ea_tuning_section.dart:2114-2157`) |
| `SET_EA_CONFIG.reversalGuard` | all schema fields | elevated: it closes positions when it triggers |
| `SET_EA_CONFIG.rescue` | all except deprecated `defaultHedgeSlUsd` | normal (applies to new rescues) |
| `SET_GLOBAL_BREAKEVEN` | `enabled` | normal |
| `SET_GLOBAL_BREAKEVEN_TRAIL` | `enabled`, `stepPips`, `coverage` | normal |
| `ENABLE_AUTO_STRATEGY` / `DISABLE_AUTO_STRATEGY` | none | **elevated on ENABLE** ("lets the EA open trades on its own") |
| `SET_BASKET_TARGET`, `SET_BASKET_EQUITY_TRAIL` | `enabled`, money | elevated: closes everything when hit (NUKE_ALL) |
| `SET_TIME_EXIT_RULE` | `enabled`, `maxMinutesOpen` | elevated: closes old positions |
| `SET_SYMBOL_BREAKEVEN_CLOSE` / `_LOCK` | schema fields incl. `symbol` | normal |

**Never allowed:**
- Any order, close or cancel command (`EXECUTE_ORDER`, `NUKE_ALL`, `CLOSE_*` …).
- `RESET_SAFETY_LOCKOUT`.
- Per-ticket/grid commands (`SET_TP_LADDER`, `SET_RUNNER_ISOLATION`, `SET_GRID_RUN_MODE`). The assistant never sees ticket ids.
- `SYNC_ALERT_RULES` and app-local settings.
- `requestId` inside a proposal. The app sets its own.

### 1. Bridge (`vps_bridge/`): use the **wire-command** skill

1. **Schemas first** (`src/schemas/`).
   - `qAssistant.schema.ts`: add optional `allowProposals: boolean`. The app sends it only when the new flag is on. `additionalProperties:false` stays.
   - `types.ts`:
     - Add `allowProposals?: boolean` to `QAssistantPayload`.
     - Add `AssistantProposalPayload { id: string; command: AssistantProposalCommand; payload: Record<string, unknown> }`.
     - Add `proposals?: AssistantProposalPayload[]` to `AssistantResponsePayload` (`types.ts:2641`).
     - Add a new `ASSISTANT_PROPOSAL_COMMANDS` const allow-list, exported for tests.
   - No EA parser change. Q_ASSISTANT and ASSISTANT_RESPONSE never reach the EA (`relay.ts` `forwardedToEa`), so the "MQL5 parser" step of the CLAUDE.md workflow is N/A. Say so in the commit.
2. **New file `src/assistant/proposals.ts`**
   - `ProposalSink`: an interface with only `add(p)` and `list()`. It has no socket or relay, the same pattern as `AssistantDataSource`.
   - `proposeSettingsChangeTool`. Its input is `{command: enum(ASSISTANT_PROPOSAL_COMMANDS), payload: object}`. The executor:
     1. Rejects commands not on the allow-list.
     2. Drops `requestId`. For `SET_EA_CONFIG` it rejects groups/fields outside the allow-list, e.g. `defaultHedgeSlUsd`.
     3. Validates with the **existing** `validatePayloadForType(type, payload)` (`src/schemas/validator.ts:163`), so proposals obey exactly the bounds the real command will.
     4. Caps proposals per answer at 3.
     5. Assigns an id with `crypto.randomUUID()`.
     6. Returns `{ok:true, proposalId, note:"Shown to the trader as a card; nothing has changed yet."}` or `{error: <ajv messages>}`, so the model can correct itself.
3. **New read tool `get_ea_settings`** in `tools.ts`.
   - Add `eaConfig(): unknown` to `AssistantDataSource`, backed by the cached EA_CONFIG per account (`wsServer.ts:428`).
   - Return an allow-listed `effective` and `bounds`, so the model knows current values and limits.
   - Verify where the global-breakeven, auto-strategy, basket-target and time-exit *states* are cached (grep `BASKET_STATUS`/`ACCOUNT_INFO` payload types, e.g. `basketTargetArmed` at `types.ts:2605`). Expose them only if they are already cached; don't invent fields.
4. **`agentLoop.ts`**
   - Accept an optional `proposalSink`.
   - When it is present, add the propose tool to the tool list. When it is absent, a call to it is treated as an unknown tool (existing path).
   - `AssistantAgentResult` gains `proposals`.
   - Proposals made before the forced-final round are kept.
   - Extend `executeAssistantTool` (`tools.ts:301`) or add a sibling dispatcher. Keep "never throws" and `MAX_TOOL_RESULT_CHARS`.
5. **`promptBuilder.ts`**
   - `buildAgentSystemPrompt(context, {allowProposals})` adds a section only when proposals are enabled:
     - "You still cannot place, close or modify trades or change anything yourself."
     - "When the trader asks to change a supported setting, call `propose_settings_change`; the app shows a card and the trader decides."
     - "Never say a change was made."
     - "If the request maps to no supported setting (e.g. Auto SL in pips), say what exists instead (Auto SL is % of balance per symbol/side group)."
   - The read-only trade wording stays.
6. **`wsServer.ts` `handleAssistantQuery`** (`:2068-2120`)
   - Create a sink only when `payload.allowProposals === true`.
   - Add `proposals` to the reply only if it is non-empty.
   - Log proposal *commands* only.
   - Reply still goes point-to-point to the requesting socket. Nothing is forwarded.
7. **Update the comments that state the read-only guarantee:**
   - `tools.ts:13-28`, `llmProvider.ts:1-6,43-54`, `agentLoop.ts:32-45`, `promptBuilder.ts:29-38`
   - `qAssistant.schema.ts:1-18`, `types.ts:2610-2650`, `wsServer.ts:1533-1542,2056-2067`

   New guarantee: *"no assistant code can reach a send path; proposals are returned to the asking app, which sends a normal signed command only after the trader confirms."*
8. **Version.** Bump `package.json` and `src/config.ts` `BRIDGE_VERSION` from 1.31.0 to **1.32.0** (minor: new optional fields and a new tool).

### 2. App (`android_app/`)

1. **Model** `lib/core/models/assistant_proposal.dart`
   - `AssistantProposal {id, command, payload, accountId, createdAt, source: local|bridge}`.
   - Strict `fromJson`: an unknown command, an unknown group/field or a non-finite or out-of-bounds number means the proposal is **dropped**, not shown.
   - Converts to the existing typed send objects. For `SET_EA_CONFIG`, build a `SetEaConfigPayload` (`core/models/set_ea_config.dart`, factories at `:346`, `:365`) via a new strict `SetEaConfigPayload.fromProposal(Map)` that only accepts allow-listed groups.
   - Re-check bounds against `state.eaConfig.bounds` when present, or the schema bounds otherwise.
2. **Local parser** `lib/features/assistant/state/assistant_command_parser.dart`
   - Pure function `parseSettingsCommand(String text, EaConfigState? current) → ParseResult`.
   - `ParseResult` is one of: `Proposal(AssistantProposal, String replyText)`, `Reply(String text)` (explanations and "already on"), or `NoMatch` (send to AI).
   - Case-insensitive, whole-input match, strict grammar:
     - `auto sl` (on, keeping the current %); `auto sl on|off`; `auto sl 1%` / `1.5 percent`; `auto sl virtual on|off`
     - `auto tp` / `on|off`; `auto tp 30 pips`; `auto tp $25` / `25 usd` / `money 25`; `auto tp virtual on|off`
     - `kill switch 8%` / `off`; `breakeven on|off`; `trail on|off`; `trail 5 pips`; `virtual sl on|off`; `auto strategy on|off`; `basket target $200` / `off`; `time exit 120 min` / `off`
     - **Must:** `auto sl 20 pips` returns a `Reply` explaining that Auto SL is a percent of balance. Ambiguous or partial input returns `NoMatch`. Out-of-bounds values return a `Reply` stating the bounds.
     - If `eaConfig` hasn't arrived yet, a bare `auto sl` returns a `Reply` ("waiting for the EA's settings"). Never guess a value.
3. **State**
   - `AssistantTurn` (`state/assistant_turn.dart`) gains `proposals` and `source`.
   - The per-proposal status (`ready | confirming | applying | applied | failed | timedOut | stale | dismissed`) lives in `DashboardState` as a map keyed by proposal id. `copyWith` stays simple.
4. **`DashboardNotifier.askAssistant`** (`dashboard_notifier.dart:456-476`)
   - If the new flag is on, run the parser first. On `Proposal` or `Reply`, append a completed local turn and make **no bridge call**.
   - Otherwise send `Q_ASSISTANT` with `allowProposals: flag`. Update `WebSocketService.sendAssistantQuestion` (`websocket_service.dart:436-447`) and its HMAC signing, which is unchanged since it is the same `_sendSigned`.
   - The `ASSISTANT_RESPONSE` handler (`:2143-2151`) parses `proposals`, binding each to the account the question was asked for.
5. **Card widget** `lib/features/assistant/widgets/assistant_proposal_card.dart`, shown under the answer in `_AnswerBubble`.
   - It is rendered **from the payload and the current `state.eaConfig.effective`**, as "Auto SL: Off → On · Risk 1 % → 2 %".
   - It shows the account and a risk-tier banner (elevated wording from the table above).
   - Buttons are Apply and Dismiss.
   - Apply opens the **same** confirm dialog the Settings card uses. Extract the dialogs into `lib/features/settings/widgets/ea_confirm_dialogs.dart` and call them from both the Settings sections and the card, so the gates can't drift:
     - `manual_risk_guard_section.dart:454` `_confirmApply`, with its >25 % tick box
     - `manual_tp_guard_section.dart:479`
     - `ea_tuning_section.dart:302,1055,1641,2240`, plus the DISABLE and INCLUDE typed confirms
     - `breakeven_trail_section.dart:387`, `reversal_guard_section.dart:409`, `virtual_sl_tp_section.dart:159`
     - `dashboard_tab.dart:1092`
   - It sends through the existing notifier methods only:
     - `setEaConfig` (`:807`), with `requestId` prefix `ai-`
     - `setGlobalBreakeven` (`:363`), `setGlobalBreakevenTrail` (`:379`), `setAutoStrategy` (`:412`)
     - `setBasketTarget` (`:537`), `setBasketEquityTrail` (`:553`), `setSymbolBreakevenClose` (`:590`), `setSymbolBreakevenLock` (`:633`), `setTimeExitRule` (`:812`)
   - Result tracking:
     - `SET_EA_CONFIG` waits for the matching `EA_CONFIG` `requestId` echo with a 10 s timeout, and shows clamp `notes`. Reuse `EaApplyingRow` from `ea_write_status.dart`.
     - Other commands use their ACK/ERROR. Verify how the notifier exposes these: `lastOrderFeedback`, `:2168-2207`.
   - A proposal becomes **stale**, with Apply disabled and "Ask again" shown, when any of these hold:
     - the selected account ≠ the proposal's account
     - it is older than 5 minutes
     - a newer proposal for the same setting exists
     - the EA isn't connected
6. **Feature flag**
   - Add `assistantSettingsChanges` to `FeatureFlags` (default **off**), key `feature_assistant_settings_changes`. It needs a repository load/save, a notifier setter, and a `kFeatureFlagCatalog` descriptor titled "Let the assistant propose settings changes".
   - It only takes effect when `showAssistant` is on (`feature_flags.dart`, `feature_flags_repository.dart`, `feature_flags_providers.dart`, `feature_flag_catalog.dart`).
7. **Copy.** When the flag is on, `assistant_tab.dart:250` "Reads your account, never trades." and the privacy note at `:301-311` must say: "Can suggest settings changes that you approve; never places or closes trades." Add 1–2 starter cards (e.g. "auto sl 1%").
8. **Version.** Bump `pubspec.yaml` from 2.56.0+128 to **2.57.0+129**.

### 3. EA (`mt5_ea/`)
No change in Phase 1, and no EA version bump.

Optional safety fix found during exploration, as a separate patch commit: `HandleSetEaConfig` returns silently when no group is recognised (`RescueHedge.mqh:2336-2341`), so the app only sees a timeout. Make it reply `EA_CONFIG` with a note instead. If done, bump EA 4.41 → 4.42, run the desk-check, and tell the user a MetaEditor compile is still required.

### 4. Docs
Update:
- `vps_bridge/README.md` "AI Assistant" section (`:946-997`)
- `android_app/README.md` "AI Assistant" section (`:578-616`)
- `docs/USABILITY_ROADMAP.md`: new phase entry superseding the "no action capability" line at `:866`, with the safety rationale
- `.claude/skills/metatraderx/references/faq.md` ("Can the AI assistant place trades?") and `references/vps_bridge.md`, `android_app.md`, `architecture.md`, which describe it as read-only

---

## Phase 2 (later, separate plan section, not in Phase 1)

Each item is a 3-tier wire change via the wire-command skill: schema → validator → Dart → EA → desk-check → MetaEditor compile.
- Auto SL **pips mode**: `manualRiskGuard.mode: PERCENT|PIPS` plus `pips`.
- Auto TP **R-multiple mode**: `manualTpGuard.mode: R` plus `rMultiple`, relative to the guard-written SL.
- **Per-symbol** guard overrides, with EA persistence in `MTX_EaConfig_*.json`.

After each one, extend the parser grammar and the allow-list. Each bumps EA minor, bridge minor and app minor.

---

## Tests (add or update)

**Bridge (vitest)**
- `test/assistantTools.test.ts`:
  - **Deliberately** update the `/^get_/` assertion (`:38-42`): read tools must still match `^get_`, and the *only* non-get tool is `propose_settings_change`.
  - `get_ea_settings` allow-listing.
- New `test/assistantProposals.test.ts`:
  - rejects `EXECUTE_ORDER`, `NUKE_ALL`, `RESET_SAFETY_LOCKOUT`, `SET_TP_LADDER`
  - rejects `riskPercent` 0 and 101, unknown fields and `defaultHedgeSlUsd`
  - strips `requestId`; caps at 3
  - the sink is the only side effect: the structural interface test has no send or relay
- `test/assistantAgentLoop.test.ts` (scripted fake provider, `:18-28`):
  - a propose call ends up in `result.proposals`
  - with no sink, the tool isn't offered and a call to it is "unknown tool"
  - proposals survive the forced-final round
- `test/qAssistantSchema.test.ts`: `allowProposals` boolean accepted, a non-boolean rejected, still not in `forwardedToEa`.
- `test/promptBuilder.test.ts`: read-only trade wording is still present; the proposal section appears only when enabled; it contains "never say a change was made".

**App (flutter_test)**
- New `test/assistant_command_parser_test.dart`, table-driven over every grammar line above, including:
  - `auto sl 20 pips` → explanation
  - out-of-bounds → bounds reply
  - `auto sl` with no `eaConfig` → waiting reply
  - garbage → NoMatch
- New `test/assistant_proposal_test.dart`: strict `fromJson`, with unknown kinds, groups and bounds dropped.
- `test/assistant_notifier_test.dart` (`_FakeWebSocketService`, `:13-52`):
  - a local match makes **no** `sendAssistantQuestion` call
  - with the flag off, the parser is skipped and `allowProposals` is not sent
  - an `ASSISTANT_RESPONSE` with proposals populates the turn
- `test/assistant_tab_test.dart`:
  - the card renders from the payload
  - Apply → dialog → `setEaConfig` with an `ai-` requestId
  - the >25 % tick box is required
  - the kill-switch-off typed `DISABLE` is required
  - a stale proposal disables Apply
- `test/assistant_flag_test.dart`: the new flag defaults off, persists, and is in the catalog.
- Re-run the existing settings section tests after extracting the shared confirm dialogs.

## Verification

1. `cd vps_bridge && npm install && npm run typecheck && npm run lint && npm test`
2. `cd android_app && flutter pub get && flutter analyze && flutter test`. If Flutter isn't installed in the session, say so.
3. `python3 .claude/skills/wire-command/scripts/check_wiring.py --carries allowProposals` and `--carries proposals`. The EA tier is expected N/A, and that should be noted.
4. Manual E2E on a **demo** account, with the bridge deployed **before** the app (an older bridge rejects `allowProposals` with INVALID_PAYLOAD):
   - **Flag off.** The assistant behaves exactly as today.
   - **Flag on, `auto sl 1%`.** The card appears instantly with no LLM call. Apply shows the confirm dialog, then the `EA_CONFIG` echo arrives and the Settings → Auto SL card shows On, 1 %.
   - **`auto sl 30%`.** The tick box is required.
   - **`auto sl 20 pips`.** You get an explanation and no card.
   - **`auto tp 30 pips`** gives a card. Apply writes TPs on hand-opened positions.
   - **`kill switch off`** requires typing `DISABLE`.
   - **LLM configured, free-form "please tighten the kill switch to 8 percent".** A card appears for `killSwitch.maxDrawdownPercent: 8`, and the answer text never claims the change was made.
   - **Switch accounts.** The old card goes stale.
5. Commit per tier with version bumps (bridge 1.32.0, app 2.57.0+129) on `claude/trade-manager-ecosystem-ydk7np` and push. No PR unless asked.
