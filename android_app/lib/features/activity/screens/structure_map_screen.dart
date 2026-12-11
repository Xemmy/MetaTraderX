import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/mtf_structure.dart';
import '../../../core/models/structure_analysis_error.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/status_pill.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../providers/chart_trading_provider.dart';
import '../state/structure_notes.dart';
import '../../../core/utils/price_format.dart';

/// Multi-Timeframe Structure & POI Engine screen, opened from the Activity
/// tab.
///
/// **Read-only by construction.** The only messages it can send are the two
/// analysis reads (GET_STRUCTURE_SNAPSHOT on open/symbol change,
/// REQUEST_STRUCTURE_ANALYSIS on Re-run); there is no path from this screen
/// to an order, and nothing here writes to the chart order draft.
///
/// That is a deliberate departure from the neighbouring
/// SmartAnalysisPanel, whose Auto-Grid Suggestion chip *does* pre-fill a
/// Strategy X draft. Please don't "improve" this screen by adding
/// tap-to-prefill: a structural level is a place to watch, not a place to
/// enter, and the moment a level becomes one tap from a ticket it starts
/// being read as a signal. `structure_map_screen_test.dart` asserts the
/// absence of any such control.
///
/// **Real data only.** Nothing here is defaulted, sampled, or filled in. A
/// missing reading renders as an explicit waiting state; a session the EA
/// could not measure renders as unavailable; a stale reading is labelled
/// with its age rather than shown as current.
///
/// **The trader picks the pair.** The symbol selector below re-uses
/// [SymbolSelectorWidget] -- the same broker-verified picker every order
/// form uses -- rather than free text, so a re-run always names a symbol the
/// EA's `SymbolSelect` can actually resolve. Picking a symbol is free, same
/// as picking a preset: it fires only the cache-answered
/// GET_STRUCTURE_SNAPSHOT, never REQUEST_STRUCTURE_ANALYSIS, so a trader
/// browsing pairs costs the EA nothing until they explicitly tap Re-run.
/// Sections only ever render a reading whose `symbol` matches the current
/// selection -- a periodic broadcast for the EA's own chart symbol arriving
/// while a different pair is selected must never be mistaken for that
/// pair's map.
class StructureMapScreen extends ConsumerStatefulWidget {
  const StructureMapScreen({super.key});

  @override
  ConsumerState<StructureMapScreen> createState() => _StructureMapScreenState();
}

class _StructureMapScreenState extends ConsumerState<StructureMapScreen> {
  /// Generous enough to cover the EA's own re-run rate limit
  /// (InpMtfMinManualIntervalSeconds) plus a history download for a
  /// timeframe it has never touched.
  static const Duration _rerunTimeout = Duration(seconds: 15);

  StructurePreset _selectedPreset = StructurePreset.swing;

  /// The symbol this screen is about, chosen through [SymbolSelectorWidget].
  /// Seeded from the latest reading (if any) or the account's reported
  /// symbol so the screen is useful before the trader ever touches the
  /// picker, but from then on it answers only to their selection -- never
  /// silently re-derived from whatever the EA happens to broadcast next.
  String? _selectedSymbol;

  /// The requestId of the re-run currently in flight, or null when idle.
  /// Arriving broadcasts are matched against it so the EA's periodic
  /// broadcast -- or a late answer to a request the trader already
  /// superseded -- can never settle the button.
  String? _pendingRequestId;
  Timer? _rerunTimeout_;
  String? _rerunError;

  @override
  void initState() {
    super.initState();
    _selectedSymbol = _initialSymbol();
    // Deferred: the first frame hasn't been built yet, and requesting during
    // initState would touch the notifier mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestSnapshot());
  }

  @override
  void dispose() {
    _rerunTimeout_?.cancel();
    super.dispose();
  }

  void _requestSnapshot() {
    final symbol = _selectedSymbol;
    if (symbol == null) return;
    ref.read(dashboardProvider.notifier).requestStructureSnapshot(symbol);
  }

  /// The symbol the picker starts on, before the trader has touched it:
  /// whatever the EA already reported (its own chart symbol, via the last
  /// reading) or, failing that, the account's reported symbol. Never a
  /// guess -- just the best available default for a control the trader is
  /// always free to change.
  String? _initialSymbol() {
    final map = ref.read(mtfStructureProvider);
    if (map != null && map.symbol.isNotEmpty) return map.symbol;
    return ref.read(dashboardProvider).symbolInfo?.name;
  }

  /// Picking a symbol is free, same as picking a preset: it only refreshes
  /// from the bridge's cache (which will usually answer "unavailable" for
  /// anything but the EA's own chart symbol) and abandons whatever re-run
  /// was in flight for the symbol just left behind -- that answer, if it
  /// ever arrives, is no longer about the pair on screen.
  void _onSymbolChanged(List<String> selection) {
    final symbol = selection.isEmpty ? null : selection.first;
    if (symbol == _selectedSymbol) return;

    _rerunTimeout_?.cancel();
    setState(() {
      _selectedSymbol = symbol;
      _pendingRequestId = null;
      _rerunError = null;
    });
    _requestSnapshot();
  }

  void _rerun() {
    final symbol = _selectedSymbol;
    if (symbol == null) return;

    final requestId = ref
        .read(dashboardProvider.notifier)
        .requestStructureAnalysis(symbol, _selectedPreset);
    if (requestId == null) {
      setState(
        () => _rerunError =
            'Could not send the request — not connected to the bridge.',
      );
      return;
    }

    _rerunTimeout_?.cancel();
    setState(() {
      _pendingRequestId = requestId;
      _rerunError = null;
    });

    // The EA answers with a broadcast rather than a reply, so there is no
    // future to await and no error frame to catch. A timeout is the only
    // way this can end honestly if the answer never comes.
    _rerunTimeout_ = Timer(_rerunTimeout, () {
      if (!mounted) return;
      setState(() {
        _pendingRequestId = null;
        _rerunError =
            'No response from the EA — it may still be downloading '
            '${_selectedPreset.triplet.split('/').last} history. Try again in a moment.';
      });
    });
  }

  /// Settles the in-flight re-run when, and only when, the arriving map
  /// echoes the requestId we are waiting on.
  void _settleIfMatching(MtfStructureMap? map) {
    final pending = _pendingRequestId;
    if (pending == null || map == null) return;
    if (map.requestId != pending) return;

    _rerunTimeout_?.cancel();
    // Called from a provider listener during build, so the state change has
    // to wait for the frame to finish.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _pendingRequestId = null;
        _rerunError = null;
      });
    });
  }

  /// Settles the in-flight re-run with the EA's stated reason when, and only
  /// when, the failure frame echoes the requestId we are waiting on. The
  /// timeout stays as the fallback for an EA build that never sends one.
  void _failIfMatching(StructureAnalysisError? error) {
    final pending = _pendingRequestId;
    if (pending == null || error == null) return;
    if (error.requestId != pending) return;

    _rerunTimeout_?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingRequestId != pending) return;
      setState(() {
        _pendingRequestId = null;
        _rerunError = error.displayMessage;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final map = ref.watch(mtfStructureProvider);
    final snapshot = ref.watch(structureSnapshotProvider);
    _settleIfMatching(map);
    _failIfMatching(ref.watch(structureErrorProvider));

    final selected = _selectedSymbol;
    // Guarded by symbol, not just presence: the EA's own periodic broadcast
    // (or a snapshot reply for a symbol the trader has since moved away
    // from) must never be rendered as if it were about the selected pair --
    // that would be the exact fabrication this screen's "real data only"
    // rule exists to prevent.
    final matchedSnapshot =
        (snapshot != null &&
            selected != null &&
            _symbolsMatch(snapshot.symbol, selected))
        ? snapshot
        : null;
    // Falls back to the bridge-cached reading from GET_STRUCTURE_SNAPSHOT
    // when no live broadcast for this symbol has arrived (fresh connect,
    // bridge restart). Same symbol guard as above, so it is still real data
    // about the selected pair -- and it carries its own age, so staleness is
    // flagged rather than hidden.
    final matchedMap =
        (map != null && selected != null && _symbolsMatch(map.symbol, selected))
        ? map
        : matchedSnapshot?.map;

    return Scaffold(
      appBar: AppBar(title: const Text('Structure Map')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _Header(
              selectedSymbol: selected,
              map: matchedMap,
              snapshot: matchedSnapshot,
              onSymbolChanged: _onSymbolChanged,
            ),
            const SizedBox(height: 12),
            _TimeframeControl(
              selected: _selectedPreset,
              busy: _pendingRequestId != null,
              error: _rerunError,
              onPresetChanged: (preset) =>
                  setState(() => _selectedPreset = preset),
              onRerun: _rerun,
            ),
            const SizedBox(height: 16),
            if (matchedMap == null)
              _EmptyState(symbol: selected, snapshot: matchedSnapshot)
            else
              ..._sections(context, matchedMap),
            const SizedBox(height: 16),
            const _AdvisoryCaption(),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  List<Widget> _sections(BuildContext context, MtfStructureMap map) {
    final notes = deriveStructureNotes(map);
    List<StructureNote> forSection(StructureSection section) =>
        notes.where((note) => note.section == section).toList();

    return [
      // Section headings come from the *result's* timeframes, never from
      // _selectedPreset: while a re-run is in flight the two disagree, and
      // labelling a SWING reading "M15" because the selector moved would be
      // a lie the trader has no way to catch.
      _SectionCard(
        icon: Icons.public_outlined,
        accent: _structuralAccent(
          context,
          map.macroBias != StructureMacroBias.unknown,
        ),
        title: '${map.macroTf} — Macro Baseline',
        badge: map.macroBias.label,
        initiallyExpanded: true,
        rows: [
          _Row('Corridor high', _price(map, map.macroHigh)),
          _Row('Corridor low', _price(map, map.macroLow)),
          _Row('Range', _pips(map.macroRangePips)),
          _Row('${map.macroTf} ATR', _price(map, map.macroAtr)),
        ],
        notes: forSection(StructureSection.macro),
      ),
      _SectionCard(
        icon: Icons.show_chart,
        accent: _structuralAccent(
          context,
          map.swingBias != StructureSwingBias.unknown,
        ),
        title: '${map.swingTf} — Swing Structure & Liquidity',
        badge: map.swingBias.label,
        initiallyExpanded: true,
        rows: [
          _Row('Range high', _price(map, map.swingHigh)),
          _Row('Range low', _price(map, map.swingLow)),
          _Row('Range', _pips(map.swingRangePips)),
          _Row('${map.swingTf} ATR', _price(map, map.swingAtr)),
        ],
        notes: forSection(StructureSection.swing),
      ),
      _SessionCard(map: map, notes: forSection(StructureSection.entry)),
      _ConfluenceCard(map: map),
      _PoiCard(map: map, notes: forSection(StructureSection.poi)),
      _FvgCard(map: map),
      if (forSection(StructureSection.freshness).isNotEmpty)
        _NoteBanner(notes: forSection(StructureSection.freshness)),
    ];
  }
}

// Formatting helpers. All return an explicit em dash for absent values --
// never a zero, which would be indistinguishable from a real reading.
String _price(MtfStructureMap map, double? value) {
  if (value == null) return '—';
  final reference = map.midPrice ?? map.macroHigh ?? value;
  return value.toStringAsFixed(guessPriceDigits(reference));
}

String _pips(double? value) =>
    value == null ? '—' : '${value.toStringAsFixed(1)} pips';

/// Case-insensitive on purpose, matching vps_bridge/src/analysis/
/// structureSnapshot.ts's helper of the same name: broker suffixes
/// ("XAUUSDm") are case-sensitive on the wire, but comparing a symbol
/// against itself for display purposes carries none of that risk.
bool _symbolsMatch(String a, String b) =>
    a.trim().toUpperCase() == b.trim().toUpperCase();

// Timeframes first, preset name last -- deliberately the reverse of the
// "$label · $triplet" order the preset ChoiceChips use, so a reading that
// matches its own preset (the common case) never renders the exact same
// string in two places on screen at once.
String _presetLine(MtfStructureMap map) =>
    '${map.macroTf}/${map.swingTf}/${map.entryTf} · ${map.preset?.label ?? 'Custom'}';

/// Null when [MtfStructureMap.age] can't be computed -- the caller omits the
/// chip entirely rather than showing a meaningless "updated" label.
String? _agoLabel(MtfStructureMap map) {
  final age = map.age;
  if (age == null) return null;
  final minutes = age.inMinutes;
  final ago = minutes < 1
      ? 'just now'
      : minutes < 60
      ? '$minutes min ago'
      : '${age.inHours} h ago';
  return 'Updated $ago';
}

/// Muted "the EA has a reading here" indicator for the macro/swing/session
/// badges -- deliberately not the confluence layer's bullish/bearish
/// palette below, since none of these three biases carry a direction, only
/// whether the structure produced a read at all.
Color _structuralAccent(BuildContext context, bool hasReading) =>
    hasReading ? AppColors.categoryBlueGrey : context.tokens.textSecondary;

/// The confluence layer's directional colour, shared by its collapsed badge
/// and its expanded "Directional read" pill so the two never disagree.
Color _directionalAccent(BuildContext context, StructureDirectionalBias bias) {
  final tokens = context.tokens;
  switch (bias) {
    case StructureDirectionalBias.bullish:
      return tokens.positive;
    case StructureDirectionalBias.bearish:
      return tokens.negative;
    case StructureDirectionalBias.neutral:
    case StructureDirectionalBias.unknown:
      return tokens.textSecondary;
  }
}

/// A small icon+label tag for the header's meta row -- preset/timeframes,
/// freshness, broker clock -- replacing what used to be a stack of plain
/// text lines with something scannable at a glance.
class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.border),
        borderRadius: context.shape.chipRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: tokens.textSecondary),
          const SizedBox(width: 4),
          Text(label, style: context.text.bodySmall?.copyWith(color: tokens.textSecondary)),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.selectedSymbol,
    required this.map,
    required this.snapshot,
    required this.onSymbolChanged,
  });

  /// The symbol the trader picked. [map] and [snapshot], when non-null, are
  /// always readings *for this symbol* -- the screen filters out anything
  /// else before it ever reaches here.
  final String? selectedSymbol;
  final MtfStructureMap? map;
  final MtfStructureSnapshot? snapshot;
  final ValueChanged<List<String>> onSymbolChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = map;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SymbolSelectorWidget(
                    selected: selectedSymbol == null
                        ? const []
                        : [selectedSymbol!],
                    onSelectionChanged: onSymbolChanged,
                    label: 'Symbol',
                  ),
                ),
                if (current != null && current.isStale) ...[
                  const SizedBox(width: 8),
                  StatusPill(label: 'Stale', accent: context.tokens.negative),
                ],
              ],
            ),
            if (current != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _MetaChip(icon: Icons.tune, label: _presetLine(current)),
                  if (_agoLabel(current) case final ago?)
                    _MetaChip(icon: Icons.access_time, label: ago),
                  // Surfaced rather than buried in a log: if the broker's GMT
                  // offset was misdetected, every session level below is
                  // shifted by hours, and this chip is the only place the
                  // trader can catch it.
                  if (current.serverGmtOffsetMinutes != null)
                    _MetaChip(
                      icon: Icons.public,
                      label:
                          'Broker clock: GMT${_signedHours(current.serverGmtOffsetMinutes!)}',
                    ),
                ],
              ),
            ],
            if (snapshot != null &&
                !snapshot!.available &&
                snapshot!.message.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(snapshot!.message, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }

  String _signedHours(int minutes) {
    final sign = minutes < 0 ? '-' : '+';
    final abs = minutes.abs();
    final hours = abs ~/ 60;
    final rem = abs % 60;
    return rem == 0
        ? '$sign$hours'
        : '$sign$hours:${rem.toString().padLeft(2, '0')}';
  }
}

/// Preset selector plus the Re-run button.
///
/// Changing the preset deliberately does NOT fire a request on its own: the
/// trader picks, then re-runs. A mis-tap therefore costs the EA nothing,
/// which matters because each run reads real history on the terminal.
class _TimeframeControl extends StatelessWidget {
  const _TimeframeControl({
    required this.selected,
    required this.busy,
    required this.error,
    required this.onPresetChanged,
    required this.onRerun,
  });

  final StructurePreset selected;
  final bool busy;
  final String? error;
  final ValueChanged<StructurePreset> onPresetChanged;
  final VoidCallback onRerun;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.timeline, size: 16, color: AppColors.categoryBlueGrey),
                const SizedBox(width: 6),
                Text('Timeframe scale', style: theme.textTheme.labelLarge),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in StructurePreset.values)
                  ChoiceChip(
                    selected: preset == selected,
                    selectedColor: tokens.fillOf(AppColors.categoryBlueGrey),
                    side: BorderSide(
                      color: preset == selected
                          ? tokens.strokeOf(AppColors.categoryBlueGrey)
                          : tokens.border,
                    ),
                    // The triplet is in the label so the button says what it
                    // will actually do, rather than hiding it behind a name.
                    label: Text(
                      '${preset.label} · ${preset.triplet}',
                      style: TextStyle(
                        fontSize: 12,
                        color: preset == selected ? AppColors.categoryBlueGrey : null,
                        fontWeight: preset == selected ? FontWeight.w600 : null,
                      ),
                    ),
                    onSelected: busy ? null : (_) => onPresetChanged(preset),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.categoryBlueGrey,
                    side: BorderSide(
                      color: tokens.strokeOf(AppColors.categoryBlueGrey),
                    ),
                  ),
                  onPressed: busy ? null : onRerun,
                  icon: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  label: Text(busy ? 'Analysing…' : 'Re-run analysis'),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(
                error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.symbol, required this.snapshot});

  /// The selected symbol, so the hint below can point the trader at the
  /// Re-run button by name instead of a generic "nothing is shown".
  final String? symbol;
  final MtfStructureSnapshot? snapshot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final selected = symbol;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.satellite_alt_outlined, size: 28, color: tokens.textSecondary),
            const SizedBox(height: 8),
            Text(
              'Waiting for the first reading from the EA',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Text(
              snapshot?.message.isNotEmpty == true
                  ? snapshot!.message
                  : selected == null
                  ? 'The EA broadcasts a structural map on its own schedule. '
                        'Nothing is shown until a real reading arrives.'
                  : 'No cached reading for $selected yet.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Text(
              selected == null
                  ? 'Pick a symbol above, then tap Re-run to ask the EA for a live reading.'
                  : 'Tap Re-run below to ask the EA for a live reading of $selected.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _Row {
  const _Row(this.label, this.value);

  final String label;
  final String value;
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.accent,
    required this.title,
    required this.badge,
    required this.rows,
    required this.notes,
    this.initiallyExpanded = false,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String badge;
  final List<_Row> rows;
  final List<StructureNote> notes;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ExpansionTile(
        initiallyExpanded: initiallyExpanded,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(icon, color: accent),
        title: Text(title, style: Theme.of(context).textTheme.titleSmall),
        subtitle: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: StatusPill(label: badge, accent: accent),
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          for (final row in rows)
            _KeyValueRow(label: row.label, value: row.value),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 8),
            _NoteList(notes: notes),
          ],
        ],
      ),
    );
  }
}

/// The session section, which needs an explicit unavailable branch the other
/// sections don't: a symbol that doesn't trade during Asia has no session
/// levels at all, and showing zeroes there would be a fabrication.
class _SessionCard extends StatelessWidget {
  const _SessionCard({required this.map, required this.notes});

  final MtfStructureMap map;
  final List<StructureNote> notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = _structuralAccent(
      context,
      map.entryBias != StructureEntryBias.unknown,
    );

    return Card(
      child: ExpansionTile(
        initiallyExpanded: true,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(Icons.schedule_outlined, color: accent),
        title: Text(
          '${map.entryTf} — Intraday Session Setup',
          style: theme.textTheme.titleSmall,
        ),
        subtitle: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: StatusPill(label: map.entryBias.label, accent: accent),
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (!map.asianValid)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Asian session not available for this symbol — too few '
                '${map.entryTf} bars in the window to measure. Session sweep levels are omitted.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else ...[
            _KeyValueRow(
              label: 'Session high',
              value: _price(map, map.asianHigh),
            ),
            _KeyValueRow(
              label: 'Session low',
              value: _price(map, map.asianLow),
            ),
            _KeyValueRow(
              label: 'Session range',
              value: _pips(map.asianRangePips),
            ),
            _KeyValueRow(
              label: 'Bars measured',
              value: map.asianBars?.toString() ?? '—',
            ),
            if (map.asianStartHourGmt != null && map.asianEndHourGmt != null)
              _KeyValueRow(
                label: 'Window (GMT)',
                value:
                    '${map.asianStartHourGmt}:00 – ${map.asianEndHourGmt}:00'
                    '${map.asianComplete ? '' : ' (forming)'}',
              ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              _NoteList(notes: notes),
            ],
          ],
        ],
      ),
    );
  }
}

/// Indicator Confluence Layer: session VWAP + bands, 9/21 EMA trend, and
/// Stochastic RSI(14,3,3), combined into a directional read the EA already
/// computed. This genuinely IS a suggested trade idea -- unlike every other
/// card on this screen -- so it says so plainly rather than folding it into
/// the same "reference level" language. What does NOT change: no button, no
/// tap target, nothing that pre-fills or submits anything -- see this
/// file's class doc comment and `structure_map_screen_test.dart`'s
/// "exposes no control that could submit or pre-fill a trade".
///
/// Needs its own unavailable branch, same reasoning as [_SessionCard]: an EA
/// build that predates this layer sends the rest of the reading with these
/// fields simply absent, and showing zeroes there would be a fabrication.
class _ConfluenceCard extends StatelessWidget {
  const _ConfluenceCard({required this.map});

  final MtfStructureMap map;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final hasReading = map.vwap != null;

    return Card(
      child: ExpansionTile(
        initiallyExpanded: true,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(Icons.insights_outlined, color: AppColors.categoryBlueGrey),
        title: Text(
          '${map.entryTf} — Indicator Confluence',
          style: theme.textTheme.titleSmall,
        ),
        subtitle: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: hasReading
                ? StatusPill(
                    label: map.directionalBias.label,
                    accent: _directionalAccent(context, map.directionalBias),
                  )
                : Text(
                    'No reading',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (!hasReading)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Not available -- the connected EA build predates this indicator layer.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else ...[
            _KeyValueRow(label: 'VWAP', value: _price(map, map.vwap)),
            _KeyValueRow(
              label: 'VWAP bands (±1σ / ±2σ)',
              value:
                  '${_price(map, map.vwapLowerBand1)}–${_price(map, map.vwapUpperBand1)} / '
                  '${_price(map, map.vwapLowerBand2)}–${_price(map, map.vwapUpperBand2)}',
            ),
            _KeyValueRow(label: '9 EMA', value: _price(map, map.ema9)),
            _KeyValueRow(label: '21 EMA', value: _price(map, map.ema21)),
            _KeyValueRow(label: 'EMA trend', value: map.trendStatus.label),
            _KeyValueRow(
              label: 'Stochastic RSI (14,3,3)',
              value:
                  '${map.stochK?.toStringAsFixed(1) ?? '—'} / ${map.stochD?.toStringAsFixed(1) ?? '—'}'
                  ' · ${map.stochZone.label}',
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Directional read', style: theme.textTheme.labelLarge),
                const SizedBox(width: 8),
                StatusPill(
                  label: map.directionalBias.label,
                  accent: _directionalAccent(context, map.directionalBias),
                ),
                if (map.confidence != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    '${map.confidence!.label} confidence',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
            if (map.hasConfluenceSetup) ...[
              const SizedBox(height: 4),
              _KeyValueRow(
                label: 'Entry zone',
                value:
                    '${_price(map, map.entryZoneLow)}–${_price(map, map.entryZoneHigh)}',
              ),
              _KeyValueRow(
                label: 'Stop loss',
                value: _price(map, map.stopLoss),
              ),
              _KeyValueRow(
                label: 'Take profit 1',
                value: _price(map, map.takeProfit1),
              ),
              _KeyValueRow(
                label: 'Take profit 2',
                value: _price(map, map.takeProfit2),
              ),
              if (map.invalidationNote?.isNotEmpty == true) ...[
                const SizedBox(height: 6),
                Text(map.invalidationNote!, style: theme.textTheme.bodySmall),
              ],
            ] else ...[
              const SizedBox(height: 4),
              Text(
                'No confluence setup right now -- VWAP, EMA trend and StochRSI don\'t agree.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// The POI ladder: levels ordered high to low with a mid-price marker
/// slotted in, so the card reads the way the map looks on a chart --
/// resistance above, equilibrium in the middle, support below.
class _PoiCard extends StatelessWidget {
  const _PoiCard({required this.map, required this.notes});

  final MtfStructureMap map;
  final List<StructureNote> notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pois = map.poisByPriceDescending;
    final mid = map.midPrice;

    return Card(
      child: ExpansionTile(
        initiallyExpanded: true,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(Icons.place_outlined, color: AppColors.categoryBlueGrey),
        title: Text('POI Map', style: theme.textTheme.titleSmall),
        subtitle: Text('${pois.length} level${pois.length == 1 ? '' : 's'}'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (pois.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'No levels in this reading.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else ...[
            _PoiRangeGauge(map: map, pois: pois),
            for (final entry in _withMidMarker(pois, mid))
              entry.poi == null
                  ? _MidPriceMarker(price: entry.midPrice!, map: map)
                  : _PoiRow(poi: entry.poi!, map: map),
          ],
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 8),
            _NoteList(notes: notes),
          ],
        ],
      ),
    );
  }

  /// Splices the mid-price marker into the descending list at the point
  /// price actually sits, so the ladder shows what is above and below right
  /// now rather than leaving the reader to work it out.
  List<_LadderEntry> _withMidMarker(List<PointOfInterest> pois, double? mid) {
    if (mid == null) return [for (final poi in pois) _LadderEntry.poi(poi)];

    final entries = <_LadderEntry>[];
    var inserted = false;
    for (final poi in pois) {
      if (!inserted && poi.price < mid) {
        entries.add(_LadderEntry.mid(mid));
        inserted = true;
      }
      entries.add(_LadderEntry.poi(poi));
    }
    if (!inserted) entries.add(_LadderEntry.mid(mid));
    return entries;
  }
}

/// A compact visual rail above the ladder: every level as a tick along the
/// map's own price span, with the current price marked. Purely a picture of
/// the rows below it -- no price or label text of its own, so it can never
/// drift out of sync with (or duplicate) what the ladder already states in
/// words.
class _PoiRangeGauge extends StatelessWidget {
  const _PoiRangeGauge({required this.map, required this.pois});

  final MtfStructureMap map;
  final List<PointOfInterest> pois;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final mid = map.midPrice;
    final prices = [for (final poi in pois) poi.price, if (mid != null) mid];
    if (prices.length < 2) return const SizedBox.shrink();

    final highest = prices.reduce((a, b) => a > b ? a : b);
    final lowest = prices.reduce((a, b) => a < b ? a : b);
    final span = highest - lowest;
    if (span <= 0) return const SizedBox.shrink();

    double fractionOf(double price) => ((price - lowest) / span).clamp(0.0, 1.0);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: SizedBox(
        height: 32,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  top: 14,
                  left: 0,
                  right: 0,
                  child: Container(
                    height: 3,
                    decoration: BoxDecoration(
                      color: tokens.surfaceRaised,
                      border: Border.all(color: tokens.border),
                      borderRadius: AppRadius.pillShape,
                    ),
                  ),
                ),
                for (final poi in pois)
                  Positioned(
                    left: (fractionOf(poi.price) * width - 1)
                        .clamp(0.0, width - 2),
                    top: poi.near ? 6 : 10,
                    child: Container(
                      width: 2,
                      height: poi.near ? 20 : 12,
                      decoration: BoxDecoration(
                        color: AppColors.categoryBlueGrey.withValues(
                          alpha: poi.near ? 0.9 : 0.45,
                        ),
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
                if (mid != null)
                  Positioned(
                    left: (fractionOf(mid) * width - 6).clamp(0.0, width - 12),
                    top: 0,
                    child: Icon(
                      Icons.arrow_drop_down,
                      size: 22,
                      color: tokens.brand,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _LadderEntry {
  const _LadderEntry.poi(this.poi) : midPrice = null;
  const _LadderEntry.mid(this.midPrice) : poi = null;

  final PointOfInterest? poi;
  final double? midPrice;
}

class _MidPriceMarker extends StatelessWidget {
  const _MidPriceMarker({required this.price, required this.map});

  final double price;
  final MtfStructureMap map;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Divider(color: theme.colorScheme.outline)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'price ${_price(map, price)}',
              style: theme.textTheme.bodySmall,
            ),
          ),
          Expanded(child: Divider(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}

/// One level. Expands to reveal its idea concept -- what the level means
/// structurally. Note there is no action button here, by design.
class _PoiRow extends StatelessWidget {
  const _PoiRow({required this.poi, required this.map});

  final PointOfInterest poi;
  final MtfStructureMap map;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final arrow = poi.side == PoiSide.above
        ? '↑'
        : poi.side == PoiSide.below
        ? '↓'
        : '·';

    return Theme(
      // Strips the divider lines ExpansionTile draws by default, which read
      // as card boundaries when several are stacked in a ladder.
      data: theme.copyWith(dividerColor: AppColors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(left: 8, bottom: 8),
        // Neutral outline emphasis for a level inside the watch band --
        // deliberately not the green/red safe-vs-danger palette the Market
        // Regime Badge uses, since green-means-go is exactly the
        // execution-signal association this screen avoids.
        leading: Container(
          width: 4,
          height: 28,
          decoration: BoxDecoration(
            color: poi.near ? AppColors.categoryBlueGrey : AppColors.transparent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(poi.kind.label, style: theme.textTheme.bodyMedium),
            ),
            Text(_price(map, poi.price), style: theme.textTheme.bodyMedium),
          ],
        ),
        subtitle: Text(
          '$arrow ${poi.distancePips.toStringAsFixed(1)} pips'
          '${poi.timeframe.isEmpty ? '' : ' · ${poi.timeframe}'}'
          '${poi.near ? ' · in watch band' : ''}',
          style: theme.textTheme.bodySmall,
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(poi.kind.idea, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

/// Fair value gaps: for each timeframe the EA scanned, the nearest unfilled
/// gap above price and the nearest below (plus one price is inside, when
/// there is one). Same read-only contract as every other card -- a zone and
/// its numbers, never a control -- and the same neutral colouring as the POI
/// ladder: a gap's direction describes a past candle, and green/red would
/// read as a signal.
///
/// Needs its own "not reported" branch, same reasoning as [_ConfluenceCard]:
/// an EA build before 4.50, or one with InpMtfFvgEnabled off, sends no gap
/// fields at all, and saying "none open" then would be a fabrication.
class _FvgCard extends StatelessWidget {
  const _FvgCard({required this.map});

  final MtfStructureMap map;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeframes = map.fvgTimeframes;
    final nearCount = map.nearFvgs.length;

    final String subtitle;
    if (timeframes == null) {
      subtitle = 'Not reported';
    } else if (timeframes.isEmpty) {
      subtitle = 'No timeframe scanned yet';
    } else {
      final count = map.fvgs.length;
      subtitle =
          '$count open gap${count == 1 ? '' : 's'} on ${timeframes.length} '
          'timeframe${timeframes.length == 1 ? '' : 's'}'
          '${nearCount > 0 ? ' · $nearCount in watch band' : ''}';
    }

    return Card(
      child: ExpansionTile(
        initiallyExpanded: true,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(Icons.unfold_more, color: AppColors.categoryBlueGrey),
        title: Text('Fair Value Gaps', style: theme.textTheme.titleSmall),
        subtitle: Text(subtitle),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (timeframes == null)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Not available -- the connected EA does not report fair value gaps '
                '(needs EA 4.50 or later with InpMtfFvgEnabled on).',
                style: theme.textTheme.bodySmall,
              ),
            )
          else if (timeframes.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'No timeframe had enough history to scan yet -- '
                'MT5 may still be downloading it.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else ...[
            for (final timeframe in timeframes)
              _FvgTimeframeBlock(map: map, timeframe: timeframe),
            const SizedBox(height: 4),
            Text(
              'Nearest unfilled three-candle gap on each side of price'
              '${map.fvgLookbackBars == null ? '' : ', from the last ${map.fvgLookbackBars} bars of each timeframe'}. '
              'A gap shrinks as price trades into it and disappears once traded through.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _FvgTimeframeBlock extends StatelessWidget {
  const _FvgTimeframeBlock({required this.map, required this.timeframe});

  final MtfStructureMap map;
  final String timeframe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final above = map.nearestFvg(timeframe, PoiSide.above);
    final inside = map.nearestFvg(timeframe, PoiSide.at);
    final below = map.nearestFvg(timeframe, PoiSide.below);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(timeframe, style: theme.textTheme.labelLarge),
          _FvgLine(label: 'Above', gap: above, map: map),
          if (inside != null)
            _FvgLine(label: 'Price inside', gap: inside, map: map),
          _FvgLine(label: 'Below', gap: below, map: map),
        ],
      ),
    );
  }
}

/// One side of one timeframe. "none open" rather than an em dash: the EA
/// did scan this timeframe (it is in fvgTimeframes), so the absence is a
/// real answer, not a missing reading.
class _FvgLine extends StatelessWidget {
  const _FvgLine({required this.label, required this.gap, required this.map});

  final String label;
  final FairValueGap? gap;
  final MtfStructureMap map;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final gap = this.gap;

    if (gap == null) {
      return _KeyValueRow(label: label, value: 'none open');
    }

    // Floored, not rounded: an open gap is never 100% filled, and 99.6 must
    // not read as if it were.
    final filled = gap.filledPercent.floor();
    final details = [
      gap.direction.label,
      if (gap.side == PoiSide.above)
        '↑ ${gap.distancePips.toStringAsFixed(1)} pips'
      else if (gap.side == PoiSide.below)
        '↓ ${gap.distancePips.toStringAsFixed(1)} pips',
      if (filled > 0) '$filled% filled',
      '${gap.ageBars} bars back',
      if (gap.near) 'in watch band',
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Same neutral watch-band marker the POI ladder uses.
          Container(
            width: 4,
            height: 34,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(
              color: gap.near
                  ? AppColors.categoryBlueGrey
                  : AppColors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(label, style: theme.textTheme.bodySmall),
                    Text(
                      '${_price(map, gap.bottom)}–${_price(map, gap.top)}',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
                Text(details, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _NoteList extends StatelessWidget {
  const _NoteList({required this.notes});

  final List<StructureNote> notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final note in notes)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('• ', style: theme.textTheme.bodySmall),
                Expanded(
                  child: Text(note.text, style: theme.textTheme.bodySmall),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _NoteBanner extends StatelessWidget {
  const _NoteBanner({required this.notes});

  final List<StructureNote> notes;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _NoteList(notes: notes),
      ),
    );
  }
}

class _AdvisoryCaption extends StatelessWidget {
  const _AdvisoryCaption();

  @override
  Widget build(BuildContext context) {
    return Text(
      'Reference levels and a suggested read — for your own judgment, not an order. '
      'Nothing here submits, blocks, or pre-fills a trade.',
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}
