/**
 * Power one bridge-managed MT5 terminal off and keep it off (standby): the bridge kills the process and will not relaunch it on a bridge restart until START_TERMINAL.
 *
 * Answered by the bridge, never forwarded to the EA (relay.ts's
 * forwardedToEa omits it). Admin-only, like RESTART_TERMINAL.
 */
export const stopTerminalSchema = {
  $id: "STOP_TERMINAL",
  type: "object",
  additionalProperties: false,
  required: ["login"],
  properties: {
    login: { type: "string", pattern: "^[0-9]{1,20}$" },
  },
} as const;
