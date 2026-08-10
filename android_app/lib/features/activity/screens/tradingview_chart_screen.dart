import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/settings/watchlist_repository.dart';
import '../widgets/chart_order_overlay.dart';
import '../widgets/smart_analysis_panel.dart';

/// Full-screen TradingView Advanced Chart for one Market Watch symbol,
/// rendered in a webview (tv.js loaded from TradingView's CDN -- needs
/// internet access, and shows TradingView's OWN market feed, which is a
/// different price source than the broker feed the EA trades on; treat it
/// as visual context, not an execution price). The symbol is passed
/// through [sanitizeWatchlistSymbol] before being interpolated into the
/// HTML, so a hand-typed watchlist entry can't inject markup/JS here.
///
/// Not constructed anywhere in widget tests: WebViewController needs a
/// real platform implementation, which the Flutter test harness doesn't
/// register (same class of limitation as BackgroundKeepAliveService).
class TradingViewChartScreen extends StatefulWidget {
  const TradingViewChartScreen({super.key, required this.symbol});

  final String symbol;

  @override
  State<TradingViewChartScreen> createState() => _TradingViewChartScreenState();
}

class _TradingViewChartScreenState extends State<TradingViewChartScreen> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    final symbol = sanitizeWatchlistSymbol(widget.symbol);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // TradingView's own dark-chart canvas colour -- not part of this app's
      // UI, so it stays out of AppColors/AppTokens on purpose, and matching
      // it here prevents a flash of the wrong colour while the widget loads.
      // Same reasoning for the `#131722` in the embedded HTML below.
      // `test/no_raw_colors_test.dart` exempts this file by name for exactly
      // this reason -- it is the one legitimate "raw colour" left in `lib/`.
      ..setBackgroundColor(const Color(0xFF131722))
      ..loadHtmlString(_chartHtml(symbol));
  }

  /// TradingView resolves plain symbols like EURUSD across its own data
  /// sources; broker-suffixed symbols (EURUSDm, EURUSD.a, ...) may not
  /// resolve -- the widget then shows its own "invalid symbol" screen,
  /// which is the honest failure mode here.
  String _chartHtml(String symbol) =>
      '''
<!DOCTYPE html>
<html>
<head><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
<body style="margin:0;background:#131722;">
<div id="tv-chart" style="height:100vh;"></div>
<script src="https://s3.tradingview.com/tv.js"></script>
<script>
new TradingView.widget({
  container_id: "tv-chart",
  symbol: "$symbol",
  autosize: true,
  interval: "15",
  timezone: "Etc/UTC",
  theme: "dark",
  style: "1",
  hide_side_toolbar: false,
  allow_symbol_change: true,
});
</script>
</body>
</html>''';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.symbol} · TradingView'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(20),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              'TradingView feed -- may differ slightly from broker prices',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
        ),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          // On-chart order builder (CLAUDE.md "MT5-style" trade manager UX):
          // an independent Flutter overlay, not a hook into TradingView's
          // own JS -- the free embed widget's iframe exposes no public API
          // for draggable order lines (see ChartOrderOverlay's doc comment).
          Positioned.fill(child: ChartOrderOverlay(symbol: widget.symbol)),
          // Phase 13 Smart Market Regime Detection & 10% Hard Risk Guard:
          // Market Regime Badge, Auto-Grid Suggestion, and the Safety
          // Lockout overlay (see smart_analysis_panel.dart). Layered above
          // ChartOrderOverlay so its TRADING HALTED overlay covers the
          // order builder too.
          Positioned.fill(child: SmartAnalysisPanel(symbol: widget.symbol)),
        ],
      ),
    );
  }
}
