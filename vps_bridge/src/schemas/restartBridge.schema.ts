/**
 * Restarts the vps_bridge process itself, via the same file-based control
 * channel mt5_ea/ControlPanel.mqh's "Restart Bridge" on-chart button
 * already uses (supervisor.ts's BridgeSupervisor polls
 * MTX_BridgeControl.json in MetaTrader's shared Common\Files folder).
 *
 * Only takes effect when the bridge is run under `npm run supervise`
 * (the Scheduled Task/service wrapper) rather than plain `npm start` --
 * see supervisor.ts's doc comment. Answered by the bridge itself with an
 * ACK confirming the command was written, NOT confirming the restart
 * completed: the bridge process that answers this request is the one
 * about to die, so there is no later point at which it could reply
 * "done". The app finds out the restart actually happened by its socket
 * dropping and reconnecting, same as it already observes an EA-side
 * Restart Bridge button click.
 *
 * Disconnects every account currently routed through this bridge, not
 * just one -- same blast radius the EA panel's own confirmation dialog
 * warns about. Admin-only (mayManageTerminals), the same audience as
 * RESET_SAFETY_LOCKOUT/terminal management.
 */
export const restartBridgeSchema = {
  $id: "RESTART_BRIDGE",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
