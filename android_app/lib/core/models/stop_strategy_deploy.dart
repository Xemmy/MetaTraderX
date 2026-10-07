/// Ends a standing Strategy N (Night Scalp) or Strategy S (Swing) deploy
/// (matches vps_bridge's STOP_STRATEGY_DEPLOY schema,
/// src/schemas/stopStrategyDeploy.schema.ts). [closePositions] defaults to
/// false: stopping a strategy must never close a trade the trader didn't
/// explicitly ask to close -- the open position otherwise keeps its
/// broker-side SL/TP. Only sent on the wire when true.
class StopStrategyDeployPayload {
  const StopStrategyDeployPayload({required this.deployId, this.closePositions = false});

  final String deployId;
  final bool closePositions;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        if (closePositions) 'closePositions': true,
      };
}
