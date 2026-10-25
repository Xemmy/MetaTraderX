/**
 * Power a standby bridge-managed terminal back on; its EA reconnects and re-sends full state. `password` is optional, as in RESTART_TERMINAL.
 *
 * Answered by the bridge, never forwarded to the EA (relay.ts's
 * forwardedToEa omits it). Admin-only, like RESTART_TERMINAL.
 */
export const startTerminalSchema = {
  $id: "START_TERMINAL",
  type: "object",
  additionalProperties: false,
  required: ["login"],
  properties: {
    login: { type: "string", pattern: "^[0-9]{1,20}$" },
    password: { type: "string", pattern: "^[^\\x00-\\x1F\\x7F]{1,64}$" },
  },
} as const;
