/**
 * Relaunch one bridge-managed MT5 terminal (terminals/terminalProvisioner.ts):
 * stops the terminal running from TERMINALS_ROOT_DIR/<login>/ if it is up,
 * then starts it again with BridgeEA attached. Only for accounts added with
 * ADD_ACCOUNT -- a terminal someone launched by hand is not the bridge's to
 * kill.
 *
 * Answered by the bridge, never forwarded to the EA (relay.ts's
 * forwardedToEa omits it): the EA is the thing being restarted.
 *
 * `password` is optional because the relaunch normally resumes the login the
 * terminal saved itself. Supplying it re-sends the credentials (e.g. after a
 * password change at the broker), with the same ini-injection pattern as
 * ADD_ACCOUNT.
 */
export const restartTerminalSchema = {
  $id: "RESTART_TERMINAL",
  type: "object",
  additionalProperties: false,
  required: ["login"],
  properties: {
    login: { type: "string", pattern: "^[0-9]{1,20}$" },
    password: { type: "string", pattern: "^[^\\x00-\\x1F\\x7F]{1,64}$" },
  },
} as const;
