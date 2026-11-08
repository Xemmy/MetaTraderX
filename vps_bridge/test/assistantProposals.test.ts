import { describe, expect, it } from "vitest";
import {
  MAX_PROPOSALS_PER_ANSWER,
  createProposalSink,
  executeProposeSettingsChange,
} from "../src/assistant/proposals";
import { ASSISTANT_PROPOSAL_COMMANDS } from "../src/schemas/types";

const propose = (command: unknown, payload: unknown, sink = createProposalSink()) =>
  executeProposeSettingsChange({ command, payload } as Record<string, unknown>, sink) as Record<string, unknown>;

describe("propose_settings_change", () => {
  it("accepts a valid Auto SL proposal and records it", () => {
    const sink = createProposalSink();
    const r = propose("SET_EA_CONFIG", { manualRiskGuard: { enabled: true, riskPercent: 1 } }, sink);
    expect(r.ok).toBe(true);
    expect(sink.list()).toHaveLength(1);
    expect(sink.list()[0].id).toBe(r.proposalId);
  });

  it.each(["EXECUTE_ORDER", "NUKE_ALL", "RESET_SAFETY_LOCKOUT", "SET_TP_LADDER", "CLOSE_ALL"])("rejects %s", (cmd) => {
    const sink = createProposalSink();
    expect(propose(cmd, {}, sink).error).toBeDefined();
    expect(sink.list()).toHaveLength(0);
  });

  it("never offers an order/close command on the allow-list", () => {
    for (const c of ASSISTANT_PROPOSAL_COMMANDS) expect(c).not.toMatch(/ORDER|CLOSE_ALL|NUKE|RESET_SAFETY|CLOSE_POSITION|CANCEL/);
  });

  it("rejects out-of-bounds, unknown fields and deprecated rescue fields", () => {
    expect(propose("SET_EA_CONFIG", { manualRiskGuard: { riskPercent: 0 } }).error).toBeDefined();
    expect(propose("SET_EA_CONFIG", { manualRiskGuard: { riskPercent: 101 } }).error).toBeDefined();
    expect(propose("SET_EA_CONFIG", { manualRiskGuard: { bogus: 1 } }).error).toBeDefined();
    expect(propose("SET_EA_CONFIG", { rescue: { defaultHedgeSlUsd: 5 } }).error).toBeDefined();
    expect(propose("SET_EA_CONFIG", { magicOffset: 5 }).error).toBeDefined();
  });

  it("strips requestId", () => {
    const sink = createProposalSink();
    propose("SET_EA_CONFIG", { requestId: "x", manualRiskGuard: { enabled: false } }, sink);
    expect(sink.list()[0].payload).toEqual({ manualRiskGuard: { enabled: false } });
  });

  it("caps proposals per answer", () => {
    const sink = createProposalSink();
    for (let i = 0; i < MAX_PROPOSALS_PER_ANSWER; i++) {
      expect(propose("SET_EA_CONFIG", { manualRiskGuard: { enabled: false } }, sink).ok).toBe(true);
    }
    expect(propose("SET_EA_CONFIG", { manualRiskGuard: { enabled: false } }, sink).error).toBeDefined();
  });

  it("the sink exposes only add and list (no send path)", () => {
    expect(Object.keys(createProposalSink()).sort()).toEqual(["add", "list"]);
  });
});
