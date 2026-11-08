import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const validContext = {
  balance: 10_000,
  equity: 9_800,
  currency: "USD",
  marginMode: "HEDGING",
  brokerCompanyRaw: "Exness",
  floatingPnl: -200,
  drawdownUsedPercent: 2,
  drawdownCeilingPercent: 20,
  positions: [{ symbol: "XAUUSD", direction: "BUY", volume: 0.1, openPrice: 2400, floatingPnl: -50 }],
  exposure: [{ symbol: "XAUUSD", netVolume: 0.1 }],
  regimes: [{ symbol: "XAUUSD", regime: "RANGING" }],
  rulesArmed: { rescueActive: false, basketTargetArmed: true, profitCycleActive: false },
};

describe("Q_ASSISTANT envelope acceptance", () => {
  const envelope = {
    type: "Q_ASSISTANT",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: { question: "Where is my drawdown?", context: validContext },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });

  // Answered directly by the bridge (wsServer.ts), same stance as
  // GET_STRUCTURE_SNAPSHOT/GET_REGIME_SNAPSHOT -- the EA has nothing to do
  // with a question about data the app already has.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("Q_ASSISTANT");
  });
});

describe("Q_ASSISTANT payload schema", () => {
  it("accepts allowProposals boolean and rejects a non-boolean", () => {
    const ok = { question: "auto sl 1%", context: validContext, allowProposals: true };
    expect(validatePayloadForType("Q_ASSISTANT", ok).valid).toBe(true);
    expect(validatePayloadForType("Q_ASSISTANT", { ...ok, allowProposals: "yes" }).valid).toBe(false);
  });

  it("accepts a well-formed question and context", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "What is costing me most?", context: validContext }).valid).toBe(
      true
    );
  });

  it("accepts a context with every position/exposure/regime array empty", () => {
    const emptyContext = { ...validContext, positions: [], exposure: [], regimes: [] };
    expect(validatePayloadForType("Q_ASSISTANT", { question: "Am I flat?", context: emptyContext }).valid).toBe(true);
  });

  it("accepts every nullable context field as null", () => {
    const nullContext = {
      ...validContext,
      balance: null,
      equity: null,
      currency: null,
      marginMode: null,
      brokerCompanyRaw: null,
      floatingPnl: null,
      drawdownUsedPercent: null,
      drawdownCeilingPercent: null,
    };
    expect(validatePayloadForType("Q_ASSISTANT", { question: "Has the EA reported yet?", context: nullContext }).valid).toBe(
      true
    );
  });

  it("rejects a missing question", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { context: validContext }).valid).toBe(false);
  });

  it("rejects an empty question", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "", context: validContext }).valid).toBe(false);
  });

  it("rejects a question past the 500-character bound", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q".repeat(501), context: validContext }).valid).toBe(false);
  });

  it("accepts a question at exactly the 500-character bound", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q".repeat(500), context: validContext }).valid).toBe(true);
  });

  it("rejects a missing context", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "Where is my drawdown?" }).valid).toBe(false);
  });

  it("rejects a context missing a required field", () => {
    const { balance: _balance, ...withoutBalance } = validContext;
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q", context: withoutBalance }).valid).toBe(false);
  });

  it("rejects an unknown top-level field smuggled alongside the question", () => {
    expect(
      validatePayloadForType("Q_ASSISTANT", { question: "q", context: validContext, volume: 1.0 }).valid
    ).toBe(false);
  });

  it("rejects an unknown field inside context", () => {
    expect(
      validatePayloadForType("Q_ASSISTANT", {
        question: "q",
        context: { ...validContext, hmacSecret: "leaked" },
      }).valid
    ).toBe(false);
  });

  it("rejects a position with an invalid direction", () => {
    const badContext = { ...validContext, positions: [{ ...validContext.positions[0], direction: "LONG" }] };
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q", context: badContext }).valid).toBe(false);
  });

  it("rejects a regime outside the closed enum", () => {
    const badContext = { ...validContext, regimes: [{ symbol: "XAUUSD", regime: "BULLISH" }] };
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q", context: badContext }).valid).toBe(false);
  });

  it("rejects more than 20 regimes (mirrors SUBSCRIBE_SYMBOLS's watch-list cap)", () => {
    const regimes = Array.from({ length: 21 }, (_, i) => ({ symbol: `SYM${i}`, regime: "UNKNOWN" as const }));
    const badContext = { ...validContext, regimes };
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q", context: badContext }).valid).toBe(false);
  });
});

describe("Q_ASSISTANT history (conversation memory)", () => {
  const turn = { question: "Where is my drawdown?", answer: "2% of a 20% ceiling." };
  const check = (history: unknown) =>
    validatePayloadForType("Q_ASSISTANT", { question: "and now?", context: validContext, history }).valid;

  it("is optional", () => {
    expect(validatePayloadForType("Q_ASSISTANT", { question: "q", context: validContext }).valid).toBe(true);
  });

  it("accepts up to 6 well-formed turns", () => {
    expect(check([turn])).toBe(true);
    expect(check(Array.from({ length: 6 }, () => turn))).toBe(true);
    expect(check([])).toBe(true);
  });

  it("rejects more than 6 turns", () => {
    expect(check(Array.from({ length: 7 }, () => turn))).toBe(false);
  });

  it("rejects empty or oversized text and unknown turn fields", () => {
    expect(check([{ ...turn, question: "" }])).toBe(false);
    expect(check([{ ...turn, answer: "x".repeat(2001) }])).toBe(false);
    expect(check([{ ...turn, question: "x".repeat(501) }])).toBe(false);
    expect(check([{ ...turn, role: "system" }])).toBe(false);
  });
});
