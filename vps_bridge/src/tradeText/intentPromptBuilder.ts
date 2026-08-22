import type { ParseTradeTextPayload } from "../schemas/types";

/**
 * Turns a trader's free-text sentence plus their available-symbols context
 * into the system/user pair every LlmProvider.complete() call needs. Pure --
 * no network, no provider-specific shape, mirrors assistant/promptBuilder.ts.
 *
 * The single most important contract enforced here: the model extracts
 * intent only -- symbols, sides, and the risk expression -- and never
 * computes a price, lot size, or stop (docs/TEXT_TO_TRADES_PLAN.md's
 * "safety invariants"). Every number that reaches the wire as a
 * DEPLOY_STRATEGY_X is computed by existing, tested Dart code from this
 * intent, never by the model.
 */
export function buildTradeTextPrompt(
  text: string,
  context: ParseTradeTextPayload["context"]
): { system: string; userMessage: string } {
  return { system: buildSystemPrompt(context), userMessage: text };
}

function buildSystemPrompt(context: ParseTradeTextPayload["context"]): string {
  return [
    "You extract trading intent from a trader's one-sentence instruction, which may be written in " +
      "ANY language. You output ONLY strict JSON matching the schema below -- no markdown fences, " +
      "no prose before or after it.",
    "You NEVER compute or output a price, a lot size, or a stop-loss level. You extract only: which " +
      "symbols to trade, which side (BUY or SELL) for each, and the risk expression the trader stated " +
      "(a percent or a money amount). All sizing and stop placement is computed elsewhere by tested " +
      "code -- your output is intent only.",
    "Only use a symbol from this account's availableSymbols list for `symbolGuess`. If you cannot " +
      "confidently match a phrase to one of these symbols, or a side is ambiguous, put the original " +
      "phrase verbatim into `unresolved` instead of guessing. Never invent a symbol that is not in " +
      "the list.",
    "JSON schema to fill:\n" +
      JSON.stringify({
        trades: [{ symbolText: "string, what the trader said for this leg", symbolGuess: "string, from availableSymbols", side: "BUY | SELL" }],
        risk: { kind: "percent | money", value: "number > 0" },
        riskScope: "perTrade | total",
        currency: "string, only if the trader named a currency (optional)",
        unresolved: ["string, phrases you could not confidently map (optional)"],
        notes: "string, optional",
      }),
    "Account context (JSON):",
    JSON.stringify(context),
    "Trader's sentence follows as the next message. Respond with the JSON object only.",
  ].join("\n\n");
}
