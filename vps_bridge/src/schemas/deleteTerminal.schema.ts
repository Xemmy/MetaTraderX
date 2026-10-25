/**
 * Kill a bridge-managed terminal and forget the account (registry entry removed, folder kept on disk).
 *
 * Answered by the bridge, never forwarded to the EA (relay.ts's
 * forwardedToEa omits it). Admin-only, like RESTART_TERMINAL.
 */
export const deleteTerminalSchema = {
  $id: "DELETE_TERMINAL",
  type: "object",
  additionalProperties: false,
  required: ["login"],
  properties: {
    login: { type: "string", pattern: "^[0-9]{1,20}$" },
  },
} as const;
