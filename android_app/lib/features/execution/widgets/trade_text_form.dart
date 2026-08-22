import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/broker_symbol.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/settings/grid_preset_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/trade_text_planner.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../providers/trade_text_providers.dart';
import '../state/trade_text_notifier.dart';

/// The example sentence from docs/TEXT_TO_TRADES_PLAN.md's own framing --
/// shown as a tappable starter, same "fills the box, doesn't send" pattern as
/// the Assistant tab's quick-start pills.
const _exampleSentence = 'sell gold eurusd audusd and buy usdjpy and risk 2% per trade';

/// Text-to-Trades: type one sentence -- in any language -- and get a
/// reviewable batch of Strategy X grid deploys, one per symbol.
/// docs/TEXT_TO_TRADES_PLAN.md is the design this implements; see its
/// "Architecture" section for the PARSE_TRADE_TEXT -> TRADE_INTENT -> app-side
/// resolution/sizing -> confirm -> N DEPLOY_STRATEGY_X pipeline this widget
/// drives the last three steps of.
///
/// **Read the wire, never place anything itself.** Every price, lot size,
/// and stop shown here is computed by [buildTradeTextPlanBatch], not by the
/// model -- see that function's own doc comment. This widget's only
/// responsibility is turning its output into a confirmation card and, on a
/// tap, calling [TradeTextNotifier.confirmBatch].
class TradeTextForm extends ConsumerStatefulWidget {
  const TradeTextForm({super.key});

  @override
  ConsumerState<TradeTextForm> createState() => _TradeTextFormState();
}

class _TradeTextFormState extends ConsumerState<TradeTextForm> {
  final _controller = TextEditingController();

  /// Broker-native symbols this form has asked the EA to stream via
  /// [DashboardNotifier.watchSymbol], mirroring strategy_x_grid_form.dart's
  /// `_watchedSymbol` but for a whole batch rather than one symbol.
  Set<String> _watchedSymbols = {};

  @override
  void dispose() {
    _controller.dispose();
    _unwatchAll();
    super.dispose();
  }

  void _unwatchAll() {
    if (_watchedSymbols.isEmpty) return;
    final notifier = ref.read(dashboardProvider.notifier);
    for (final symbol in _watchedSymbols) {
      notifier.unwatchSymbol(symbol);
    }
    _watchedSymbols = {};
  }

  void _syncSubscriptions(Set<String> desired) {
    if (!mounted || setEquals(desired, _watchedSymbols)) return;
    final notifier = ref.read(dashboardProvider.notifier);
    for (final symbol in desired) {
      if (!_watchedSymbols.contains(symbol)) notifier.watchSymbol(symbol);
    }
    for (final symbol in _watchedSymbols) {
      if (!desired.contains(symbol)) notifier.unwatchSymbol(symbol);
    }
    setState(() => _watchedSymbols = desired);
  }

  List<String> _availableSymbols(SymbolCatalog catalog) {
    final seen = <String>{};
    final result = <String>[];
    for (final entry in catalog.symbols) {
      final id = entry.canonical.trim();
      if (id.isEmpty || !seen.add(id.toUpperCase())) continue;
      result.add(id);
      // Mirrors parseTradeText.schema.ts's `availableSymbols` cap.
      if (result.length == 200) break;
    }
    return result;
  }

  void _send(bool parsing) {
    if (parsing) return; // Buffered (v1): at most one parse in flight.
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final dashboard = ref.read(dashboardProvider);
    final context = {
      'balance': dashboard.balance,
      'currency': dashboard.currency,
      'availableSymbols': _availableSymbols(dashboard.symbolCatalog),
    };
    ref.read(tradeTextProvider.notifier).parseText(text, context, accountId: dashboard.selectedAccountId);
  }

  void _dismiss() {
    _unwatchAll();
    ref.read(tradeTextProvider.notifier).dismiss();
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final tradeTextState = ref.watch(tradeTextProvider);
    final dashboard = ref.watch(dashboardProvider);
    final presetBook = ref.watch(gridPresetSettingsProvider).book;

    TradeTextPlanBatch? batch;
    final intent = tradeTextState.intent;
    if (intent != null) {
      batch = buildTradeTextPlanBatch(
        intent: intent,
        balance: dashboard.balance,
        accountCurrency: dashboard.currency,
        symbolCatalog: dashboard.symbolCatalog,
        regimeForSymbol: dashboard.regimeForSymbol,
        tickForSymbol: dashboard.tickForSymbol,
        presetBook: presetBook,
      );
      final desired = <String>{
        for (final plan in batch.plans)
          if (plan.resolvedSymbol != null) plan.resolvedSymbol!.broker,
      };
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSubscriptions(desired));
    } else if (_watchedSymbols.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unwatchAll());
    }

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: AppSpacing.pagePadding,
              children: [
                const _TradeTextPreamble(),
                AppSpacing.gapLg,
                if (tradeTextState.parseError != null) ...[
                  _MessageBanner(message: tradeTextState.parseError!, isError: true),
                  AppSpacing.gapLg,
                ],
                if (batch != null) ...[
                  _TradeTextConfirmationCard(
                    batch: batch,
                    currency: dashboard.currency,
                    confirmResults: tradeTextState.confirmResults,
                    onConfirm: () {
                      final ready = batch!.readyPlans;
                      if (ready.isEmpty) return;
                      ref.read(tradeTextProvider.notifier).confirmBatch(ready, ref.read(dashboardProvider.notifier));
                    },
                    onDismiss: _dismiss,
                  ),
                ],
              ],
            ),
          ),
          _TradeTextInputBar(
            controller: _controller,
            parsing: tradeTextState.parsing,
            onSend: () => _send(tradeTextState.parsing),
          ),
        ],
      ),
    );
  }
}

class _TradeTextPreamble extends StatelessWidget {
  const _TradeTextPreamble();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(tokens.brand),
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        borderRadius: AppRadius.cardShape,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 18, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Text('Describe trades, review, confirm', style: context.text.titleSmall?.copyWith(color: tokens.brand)),
            ],
          ),
          AppSpacing.gapSm,
          Text(
            'Type what you want in one sentence, in any language. Each symbol becomes its own '
            'Scalp Grid deploy, sized to the risk you state -- nothing is sent until you confirm.',
            style: context.text.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final accent = isError ? tokens.negative : tokens.textSecondary;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(accent),
        border: Border.all(color: tokens.strokeOf(accent)),
        borderRadius: AppRadius.cardShape,
      ),
      child: Text(message, style: context.text.bodyMedium?.copyWith(color: accent)),
    );
  }
}

class _TradeTextInputBar extends StatelessWidget {
  const _TradeTextInputBar({required this.controller, required this.parsing, required this.onSend});

  final TextEditingController controller;
  final bool parsing;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.lg),
      decoration: BoxDecoration(color: tokens.background, border: Border(top: BorderSide(color: tokens.border))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              ActionChip(
                label: const Text(_exampleSentence),
                onPressed: () => controller
                  ..text = _exampleSentence
                  ..selection = TextSelection.collapsed(offset: _exampleSentence.length),
              ),
            ],
          ),
          AppSpacing.gapSm,
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('trade-text-field'),
                  controller: controller,
                  enabled: !parsing,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend(),
                  decoration: const InputDecoration(
                    hintText: 'e.g. "sell gold and eurusd, risk 1% each"',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              IconButton(
                key: const ValueKey('trade-text-send-button'),
                tooltip: 'Parse',
                onPressed: parsing ? null : onSend,
                icon: parsing
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: tokens.textSecondary),
                      )
                    : const Icon(Icons.send),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TradeTextConfirmationCard extends StatelessWidget {
  const _TradeTextConfirmationCard({
    required this.batch,
    required this.currency,
    required this.confirmResults,
    required this.onConfirm,
    required this.onDismiss,
  });

  final TradeTextPlanBatch batch;
  final String? currency;
  final Map<int, TradeTextConfirmResult> confirmResults;
  final VoidCallback onConfirm;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final alreadySent = confirmResults.isNotEmpty;
    final readyCount = batch.readyPlans.length;

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border.all(color: tokens.border),
        borderRadius: AppRadius.cardShape,
        boxShadow: tokens.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${batch.plans.length} trade${batch.plans.length == 1 ? '' : 's'} parsed',
                  style: context.text.titleSmall),
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                tooltip: 'Dismiss',
                onPressed: onDismiss,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          AppSpacing.gapSm,
          // Locked decision: show the combined total, never silently
          // auto-scale it down (docs/TEXT_TO_TRADES_PLAN.md).
          Text(
            'Combined risk: ${batch.combinedRiskPercent.toStringAsFixed(2)}%'
            '${batch.combinedRiskMoney != null ? ' (~${formatMoney(batch.combinedRiskMoney!, currency)})' : ''}',
            style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          if (batch.currencyMismatch != null) ...[
            AppSpacing.gapSm,
            _MessageBanner(message: batch.currencyMismatch!, isError: true),
          ] else if (batch.blockedReason != null) ...[
            AppSpacing.gapSm,
            _MessageBanner(message: batch.blockedReason!, isError: false),
          ],
          AppSpacing.gapMd,
          for (final plan in batch.plans) ...[
            _TradeTextRow(plan: plan, confirmResult: confirmResults[plan.intentIndex]),
            AppSpacing.gapSm,
          ],
          if (batch.unresolvedPhrases.isNotEmpty) ...[
            Text('Not understood: ${batch.unresolvedPhrases.join(', ')}',
                style: context.text.bodySmall?.copyWith(color: tokens.negative)),
            AppSpacing.gapMd,
          ],
          if (!alreadySent)
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: readyCount == 0 ? null : onConfirm,
                child: Text(readyCount == 0 ? 'Nothing ready yet' : 'Confirm $readyCount grid${readyCount == 1 ? '' : 's'}'),
              ),
            )
          else
            Text('Sent -- watch the Positions tab for fills.', style: context.text.bodySmall?.copyWith(color: tokens.textSecondary)),
        ],
      ),
    );
  }
}

class _TradeTextRow extends StatelessWidget {
  const _TradeTextRow({required this.plan, this.confirmResult});

  final TradeTextTradePlan plan;
  final TradeTextConfirmResult? confirmResult;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final label = plan.resolvedSymbol?.broker ?? plan.intent.symbolText;
    final side = plan.intent.side == OrderSide.buy ? 'BUY' : 'SELL';

    final (String statusText, Color accent) = switch (plan.status) {
      TradeTextTradeStatus.unresolved => ('Symbol not recognized', tokens.negative),
      TradeTextTradeStatus.blocked => (plan.errorMessage ?? 'Blocked', tokens.negative),
      TradeTextTradeStatus.waitingForPrice => ('Waiting for price…', tokens.textSecondary),
      TradeTextTradeStatus.waitingForAtr => ('Waiting for ATR…', tokens.textSecondary),
      TradeTextTradeStatus.invalidGeometry => (plan.errorMessage ?? 'Could not size this leg', tokens.negative),
      TradeTextTradeStatus.ready => (
          '$side ${plan.preset!.gridLevels} levels, risk ${plan.totalRiskPercent!.toStringAsFixed(2)}%',
          tokens.positive,
        ),
    };

    final result = confirmResult;
    String? confirmText;
    Color? confirmAccent;
    if (result != null) {
      if (result.rejected == null) {
        confirmText = 'Sending…';
        confirmAccent = tokens.textSecondary;
      } else if (result.rejected == true) {
        confirmText = 'Rejected: ${result.rejectionMessage ?? "unknown reason"}';
        confirmAccent = tokens.negative;
      } else {
        confirmText = 'Sent';
        confirmAccent = tokens.positive;
      }
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 3,
          height: 32,
          margin: const EdgeInsets.only(right: AppSpacing.md, top: 2),
          decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(2)),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.bold)),
              Text(statusText, style: context.text.bodySmall?.copyWith(color: accent)),
              if (confirmText != null)
                Text(confirmText, style: context.text.bodySmall?.copyWith(color: confirmAccent)),
            ],
          ),
        ),
      ],
    );
  }
}
