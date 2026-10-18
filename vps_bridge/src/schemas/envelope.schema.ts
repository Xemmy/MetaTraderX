import { MESSAGE_TYPES } from "./types";

/** Outer envelope wrapping every signed WSS message. */
export const envelopeSchema = {
  $id: "ENVELOPE",
  type: "object",
  additionalProperties: false,
  required: ["type", "timestamp", "nonce", "signature", "payload"],
  properties: {
    type: {
      type: "string",
      enum: MESSAGE_TYPES,
    },
    timestamp: { type: "integer" },
    nonce: { type: "string", minLength: 8, maxLength: 128 },
    signature: { type: "string", minLength: 32, maxLength: 128, pattern: "^[0-9a-fA-F]+$" },
    payload: { type: "object" },
    // Multi-account routing (CLAUDE.md "simultaneous multi-account
    // routing"): identifies which MT5 terminal a command targets. Omitted
    // when there's exactly one terminal connected (routed there by
    // default) or when `broadcast` is true.
    accountId: { type: "string", minLength: 1, maxLength: 64 },
    // Trade Copier mode: fan this command out to every connected terminal
    // instead of routing to a single accountId.
    broadcast: { type: "boolean" },
  },
} as const;
