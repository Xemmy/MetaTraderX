/**
 * AI Assistant question: "answer this using the trader's own account data."
 *
 * App->bridge only, answered directly by the bridge -- never forwarded to
 * the EA (relay.ts's forwardedToEa deliberately omits it), same stance as
 * GET_STRUCTURE_SNAPSHOT/GET_REGIME_SNAPSHOT. It costs the MT5 terminal
 * nothing; the bridge already has everything it needs in `context`, sent by
 * the app on every question because the bridge itself keeps no per-account
 * state store (its one deliberate exception, the structure/regime caches,
 * exists for transient chart data, not account data -- see
 * docs/USABILITY_ROADMAP.md's AI Assistant phase for why this shape was
 * chosen). No order fields anywhere in this schema. The bridge's reply is
 * text plus, only when `allowProposals` is set, proposed settings changes
 * (assistant/proposals.ts) -- data the app shows as a confirm card; no
 * assistant code can reach a send path.
 *
 * `context` is intentionally an allow-list, not "whatever DashboardState
 * has" -- see AssistantContextPayload's own doc comment in schemas/types.ts
 * for exactly what crosses the wire and what never does.
 */
/** Caps how much earlier conversation can ride along with one question (prompt size / cost). */
export const ASSISTANT_HISTORY_MAX_TURNS = 6;
export const ASSISTANT_HISTORY_MAX_ANSWER_CHARS = 2000;

export const qAssistantSchema = {
  $id: "Q_ASSISTANT",
  type: "object",
  additionalProperties: false,
  required: ["question", "context"],
  properties: {
    // Bounded well above any question a trader would actually type, but far
    // short of "cheap to spam" -- this both caps a single LLM call's cost
    // and, combined with config.assistant.maxRequestsPerMinutePerConnection
    // (wsServer.ts), is the pair of guards against runaway spend.
    question: { type: "string", minLength: 1, maxLength: 500 },
    // Conversation memory: the app replays its last few completed turns,
    // oldest first. The bridge stays stateless, so this is the only place
    // earlier turns can come from. Bounded on every axis -- turn count,
    // question length (same cap as `question`) and answer length -- because
    // all of it is replayed into the prompt on every call.
    history: {
      type: "array",
      maxItems: ASSISTANT_HISTORY_MAX_TURNS,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["question", "answer"],
        properties: {
          question: { type: "string", minLength: 1, maxLength: 500 },
          answer: { type: "string", minLength: 1, maxLength: ASSISTANT_HISTORY_MAX_ANSWER_CHARS },
        },
      },
    },
    // Opt-in from the app's feature flag. Does not make the schema carry any
    // order field: the bridge answers with *proposals* (data) that the app
    // may turn into a normal signed command only after the trader confirms.
    allowProposals: { type: "boolean" },
    context: {
      type: "object",
      additionalProperties: false,
      required: [
        "balance",
        "equity",
        "currency",
        "marginMode",
        "brokerCompanyRaw",
        "floatingPnl",
        "drawdownUsedPercent",
        "drawdownCeilingPercent",
        "positions",
        "exposure",
        "regimes",
        "rulesArmed",
      ],
      properties: {
        balance: { type: ["number", "null"] },
        equity: { type: ["number", "null"] },
        currency: { type: ["string", "null"] },
        marginMode: { type: ["string", "null"] },
        brokerCompanyRaw: { type: ["string", "null"] },
        floatingPnl: { type: ["number", "null"] },
        drawdownUsedPercent: { type: ["number", "null"] },
        drawdownCeilingPercent: { type: ["number", "null"] },
        // Capped well above any real basket -- a bound here is what keeps a
        // pathological client payload from ballooning prompt size/cost, not
        // a reflection of any expected position count.
        positions: {
          type: "array",
          maxItems: 200,
          items: {
            type: "object",
            additionalProperties: false,
            required: ["symbol", "direction", "volume", "openPrice", "floatingPnl"],
            properties: {
              symbol: { type: "string", minLength: 1, maxLength: 16 },
              direction: { type: "string", enum: ["BUY", "SELL"] },
              volume: { type: "number", exclusiveMinimum: 0 },
              openPrice: { type: "number", exclusiveMinimum: 0 },
              floatingPnl: { type: "number" },
            },
          },
        },
        exposure: {
          type: "array",
          maxItems: 200,
          items: {
            type: "object",
            additionalProperties: false,
            required: ["symbol", "netVolume"],
            properties: {
              symbol: { type: "string", minLength: 1, maxLength: 16 },
              netVolume: { type: "number" },
            },
          },
        },
        regimes: {
          type: "array",
          // Mirrors BridgeEA.mq5's REGIME_WATCHLIST_MAX -- only the first N
          // watched symbols get a MarketRegimeAnalyzer, so no more than that
          // many regime readings can exist to report. Deliberately NOT
          // SUBSCRIBE_SYMBOLS's own cap, which is higher: streaming a quote
          // for a symbol is cheap, allocating four indicator handles for it
          // is not.
          maxItems: 20,
          items: {
            type: "object",
            additionalProperties: false,
            required: ["symbol", "regime"],
            properties: {
              symbol: { type: "string", minLength: 1, maxLength: 16 },
              regime: { type: "string", enum: ["TRENDING", "RANGING", "UNKNOWN"] },
            },
          },
        },
        rulesArmed: {
          type: "object",
          additionalProperties: false,
          required: ["rescueActive", "basketTargetArmed", "profitCycleActive"],
          properties: {
            rescueActive: { type: "boolean" },
            basketTargetArmed: { type: "boolean" },
            profitCycleActive: { type: "boolean" },
          },
        },
      },
    },
  },
} as const;
