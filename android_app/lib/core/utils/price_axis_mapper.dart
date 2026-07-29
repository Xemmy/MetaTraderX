/// Maps between a price and a vertical pixel offset for the chart's
/// draggable order-line overlay. [centerPrice] anchors the viewport's
/// vertical midpoint; Y grows downward (Flutter convention), so a price
/// above [centerPrice] resolves to a smaller Y and vice versa.
///
/// This intentionally has no knowledge of the WebView/TradingView chart
/// underneath it -- the free TradingView embed exposes no JS API for
/// reading its own visible price range, so the overlay keeps its own
/// independent price scale (recentered on the live tick, zoomable via
/// [pixelsPerPip]) instead of trying to stay pixel-locked to TradingView's
/// candles.
class PriceAxisMapper {
  const PriceAxisMapper({
    required this.centerPrice,
    required this.pixelsPerPip,
    required this.pipSize,
    required this.viewportHeight,
  });

  final double centerPrice;

  /// Zoom level: how many screen pixels represent one pip.
  final double pixelsPerPip;

  final double pipSize;
  final double viewportHeight;

  double yForPrice(double price) {
    final pips = (price - centerPrice) / pipSize;
    return viewportHeight / 2 - pips * pixelsPerPip;
  }

  double priceForY(double y) {
    final pips = (viewportHeight / 2 - y) / pixelsPerPip;
    return centerPrice + pips * pipSize;
  }

  /// Resolves the new price after a vertical drag of [deltaY] screen
  /// pixels starting from [currentPrice] -- dragging down (positive deltaY)
  /// lowers the price, matching the on-screen line moving down. Clamped to
  /// the current viewport so a fast/large drag can't push the line (and
  /// its price) off-screen.
  double priceAfterDrag(double currentPrice, double deltaY) {
    final deltaPips = -deltaY / pixelsPerPip;
    final proposed = currentPrice + deltaPips * pipSize;
    return proposed.clamp(priceForY(viewportHeight), priceForY(0));
  }
}
