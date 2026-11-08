import { randomUUID } from "crypto";
import { ASSISTANT_PROPOSAL_COMMANDS, type AssistantProposalCommand, type AssistantProposalPayload } from "../schemas/types";
import { validatePayloadForType } from "../schemas/validator";
import { asRecord } from "../utils/asRecord";
import type { ToolDefinition } from "./llmProvider";

/**
 * The assistant's ONLY write-shaped capability: recording a *proposal*.
 *
 * [ProposalSink] has `add` and `list` and nothing else -- no socket, no
 * relay, no send path -- the same containment pattern as AssistantDataSource.
 * A proposal is returned to the asking app inside ASSISTANT_RESPONSE; only the
 * app can turn it into a normal HMAC-signed command, and only after the
 * trader taps Apply and confirms. The bridge never sends it anywhere.
 */
export interface ProposalSink {
  add(proposal: AssistantProposalPayload): void;
  list(): AssistantProposalPayload[];
}

export const MAX_PROPOSALS_PER_ANSWER = 3;
export const PROPOSE_TOOL_NAME = "propose_settings_change";

export function createProposalSink(): ProposalSink {
  const items: AssistantProposalPayload[] = [];
  return {
    add: (p) => {
      items.push(p);
    },
    list: () => [...items],
  };
}

/**
 * Per SET_EA_CONFIG group, the fields the assistant may touch. `null` = every
 * field the schema allows. Anything not listed (or any group not listed) is
 * rejected, e.g. rescue.defaultHedgeSlUsd (deprecated).
 */
export const EA_CONFIG_ALLOWED: Record<string, readonly string[] | null> = {
  manualRiskGuard: ["enabled", "riskPercent", "virtual"],
  manualTpGuard: ["enabled", "mode", "pips", "money", "virtual"],
  killSwitch: ["maxDrawdownPercent", "preferHedgeOnTrip"],
  gridBreakeven: null,
  globalBreakeven: null,
  globalBreakevenTrail: null,
  virtualSlTp: null,
  basketScope: ["includeManual", "includeForeign"],
  reversalGuard: null,
  rescue: null,
};
export const EA_CONFIG_DENIED_FIELDS: Record<string, readonly string[]> = { rescue: ["defaultHedgeSlUsd"] };

export const proposeSettingsChangeDefinition: ToolDefinition = {
  name: PROPOSE_TOOL_NAME,
  description:
    "Suggest ONE change to an EA setting. This does NOT change anything: the trader sees a confirm card " +
    "and decides. Use only when the trader asks to change a supported setting. `command` is the wire " +
    "command type; `payload` is its payload without requestId (for SET_EA_CONFIG: one or more groups such " +
    "as manualRiskGuard {enabled, riskPercent}, manualTpGuard {enabled, mode:'PIPS'|'MONEY', pips, money}, " +
    "killSwitch {maxDrawdownPercent}). Call get_ea_settings first to see current values and bounds. " +
    "Returns an error describing what to fix if the payload is invalid.",
  inputSchema: {
    type: "object",
    properties: {
      command: { type: "string", enum: [...ASSISTANT_PROPOSAL_COMMANDS] },
      payload: { type: "object" },
    },
    required: ["command", "payload"],
    additionalProperties: false,
  },
};

/** Never throws; returns a JSON-serialisable result for the model. */
export function executeProposeSettingsChange(input: Record<string, unknown>, sink: ProposalSink): unknown {
  const command = input.command;
  if (typeof command !== "string" || !(ASSISTANT_PROPOSAL_COMMANDS as readonly string[]).includes(command)) {
    return { error: `command must be one of: ${ASSISTANT_PROPOSAL_COMMANDS.join(", ")}.` };
  }
  const raw = asRecord(input.payload);
  if (!raw) return { error: "payload must be an object." };
  if (sink.list().length >= MAX_PROPOSALS_PER_ANSWER) {
    return { error: `At most ${MAX_PROPOSALS_PER_ANSWER} proposals per answer.` };
  }

  const payload: Record<string, unknown> = { ...raw };
  delete payload.requestId;

  if (command === "SET_EA_CONFIG") {
    const err = checkEaConfigAllowList(payload);
    if (err) return { error: err };
  }

  const result = validatePayloadForType(command as AssistantProposalCommand, payload);
  if (!result.valid) return { error: `Invalid payload: ${(result.errors ?? []).join("; ")}` };

  const id = randomUUID();
  sink.add({ id, command: command as AssistantProposalCommand, payload });
  return { ok: true, proposalId: id, note: "Shown to the trader as a card; nothing has changed yet." };
}

function checkEaConfigAllowList(payload: Record<string, unknown>): string | undefined {
  for (const [group, value] of Object.entries(payload)) {
    if (!(group in EA_CONFIG_ALLOWED)) return `SET_EA_CONFIG group "${group}" is not allowed.`;
    const group_ = asRecord(value);
    if (!group_) return `SET_EA_CONFIG group "${group}" must be an object.`;
    const allowed = EA_CONFIG_ALLOWED[group];
    const denied = EA_CONFIG_DENIED_FIELDS[group] ?? [];
    for (const field of Object.keys(group_)) {
      if (denied.includes(field) || (allowed && !allowed.includes(field))) {
        return `Field "${group}.${field}" is not allowed.`;
      }
    }
  }
  return undefined;
}
