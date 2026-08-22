import Ajv, { type ValidateFunction } from "ajv";
import { tradeIntentSchema } from "../schemas/tradeIntent.schema";
import type { TradeIntentPayload } from "../schemas/types";

const ajv = new Ajv({ allErrors: true, strict: true });
const validateTradeIntent: ValidateFunction = ajv.compile(tradeIntentSchema);

export type IntentParseResult = { ok: true; intent: TradeIntentPayload } | { ok: false; error: string };

/**
 * Turns the model's raw completion text into a validated TradeIntentPayload,
 * or a clean error -- never a partial trade
 * (docs/TEXT_TO_TRADES_PLAN.md's "Any failure -> a clean error" rule).
 *
 * Three independent failure modes, all collapsed to the same shape so the
 * caller (wsServer.ts) never has to branch on which one happened: the text
 * isn't JSON at all (a model that ignored the "JSON only" instruction), the
 * JSON doesn't match TRADE_INTENT_MODEL_OUTPUT's shape (a model that
 * invented a field, e.g. a price or a lot size, or omitted a required one),
 * or -- functionally the same case as the second -- prompt-injected input
 * that talks the model into emitting something else entirely.
 */
export function parseTradeIntent(raw: string): IntentParseResult {
  const stripped = stripMarkdownFence(raw);

  let parsed: unknown;
  try {
    parsed = JSON.parse(stripped);
  } catch {
    return { ok: false, error: "The assistant did not return valid JSON." };
  }

  if (!validateTradeIntent(parsed)) {
    const detail = (validateTradeIntent.errors ?? [])
      .map((e) => `${e.instancePath || "/"} ${e.message ?? "invalid"}`)
      .join("; ");
    return { ok: false, error: `The assistant's response did not match the expected shape: ${detail}` };
  }

  return { ok: true, intent: parsed as TradeIntentPayload };
}

/**
 * Strips a single leading/trailing ```json ... ``` or ``` ... ``` fence, the
 * most common way a chat-tuned model wraps "JSON only" output despite being
 * told not to. Leaves anything else untouched -- JSON.parse is the real
 * arbiter of validity, this just removes the one wrapper that would
 * otherwise make well-formed JSON fail to parse.
 */
function stripMarkdownFence(text: string): string {
  const trimmed = text.trim();
  const fenceMatch = /^```(?:json)?\s*\n?([\s\S]*?)\n?```$/i.exec(trimmed);
  return fenceMatch ? fenceMatch[1].trim() : trimmed;
}
