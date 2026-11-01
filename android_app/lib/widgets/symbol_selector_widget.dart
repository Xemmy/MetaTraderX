import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/models/broker_symbol.dart';
import '../core/models/symbol_category.dart';
import '../core/settings/watchlist_repository.dart';
import '../features/dashboard/providers/dashboard_providers.dart';
import 'symbol_pill.dart';

/// Dynamic Symbol Synchronization: replaces the free-text "Symbol" fields
/// the deployment/execution forms used to carry.
///
/// Typing a symbol by hand was the single most failure-prone input in the
/// app: MQL5's `SymbolSelect` is literal and case-sensitive, so `XAUUSD` on
/// an Exness account (`XAUUSDm`) is simply rejected by the EA, and the
/// trader only finds out after submitting. This picker instead lists what
/// the connected broker actually offers -- its full instrument catalogue,
/// pushed by the EA as MARKET_WATCH_SYMBOLS on connect, refreshed on demand
/// via GET_AVAILABLE_SYMBOLS -- and sends the broker's own spelling
/// verbatim.
///
/// [selected] and the values handed back through [onSelectionChanged] are
/// always broker spellings, never canonical ids: they go straight onto the
/// wire. (The bridge would map a canonical id for us, but there is no reason
/// to make it guess when the exact name is right here.)
///
/// Free text is still reachable through the sheet's "use it anyway" row --
/// see [_SymbolPickerSheet]. Without it, a trader whose EA hasn't reported
/// its Market Watch yet would be unable to place an order at all, which is a
/// worse failure than an unverified symbol.
class SymbolSelectorWidget extends ConsumerStatefulWidget {
  const SymbolSelectorWidget({
    super.key,
    required this.selected,
    required this.onSelectionChanged,
    this.multiSelect = false,
    this.label = 'Symbol',
    this.errorText,
    this.enabled = true,
    this.compact = false,
  });

  /// Currently chosen broker symbols. Single-select callers pass at most one.
  final List<String> selected;

  /// Fires with the full new selection every time it changes -- a pick, a
  /// chip dismissal, or a sheet confirmation.
  final ValueChanged<List<String>> onSelectionChanged;

  /// Multi-select shows checkboxes and keeps the sheet open between picks;
  /// single-select picks one and closes immediately.
  final bool multiSelect;

  /// Floating label above the field; null for none (Execution's forms, where
  /// the selected symbol already says what the field is).
  final String? label;
  final String? errorText;
  final bool enabled;

  /// Collapses a single chosen symbol into a slim highlighted [SymbolPill]
  /// (with a fade-up) so the form below gets the height back. Callers pass it
  /// once the symbol has a live price. Ignored for multi-select, while the
  /// field has an [errorText], and while nothing is chosen -- those states
  /// need the full field.
  final bool compact;

  @override
  ConsumerState<SymbolSelectorWidget> createState() => _SymbolSelectorWidgetState();
}

class _SymbolSelectorWidgetState extends ConsumerState<SymbolSelectorWidget> {
  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(dashboardProvider.select((s) => s.symbolCatalog));
    final theme = Theme.of(context);
    final showPill =
        widget.compact && !widget.multiSelect && widget.errorText == null && widget.selected.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The All / FX Majors / FX Minors / Metals / Indices row used to sit
        // here, above the field. It is gone from the inline widget: the same
        // filter already exists inside the picker sheet, next to the long
        // list it actually filters, and duplicating it out here cost a full
        // row of height on every form carrying a symbol -- for a control
        // that only makes sense once the list is open.
        SymbolFieldSwitcher(
          compact: showPill,
          child: showPill
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: SymbolPill(
                    inkKey: const ValueKey('symbol-selector-field'),
                    symbol: widget.selected.first,
                    onTap: widget.enabled
                        ? () => _openPicker(context, catalog, initialCategory: SymbolCategory.all)
                        : null,
                  ),
                )
              : InkWell(
          key: const ValueKey('symbol-selector-field'),
          onTap: widget.enabled ? () => _openPicker(context, catalog, initialCategory: SymbolCategory.all) : null,
          borderRadius: BorderRadius.circular(4),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: widget.label,
              // Without a label an empty field would be a blank box.
              hintText: widget.label == null ? 'Choose a symbol' : null,
              errorText: widget.errorText,
              enabled: widget.enabled,
              suffixIcon: const Icon(Icons.arrow_drop_down),
              isDense: true,
              // Only the informative case survives. "Tap to choose a symbol"
              // restated what a dropdown arrow already says, and spent a
              // permanent third line doing it.
              helperText: catalog.synced ? null : 'Waiting for MT5 to report its Market Watch',
            ),
            isEmpty: widget.selected.isEmpty,
            // Single-select renders the pick as plain text, not a chip: a
            // chip's own pill border plus delete button, sitting inside the
            // field's own outline and dropdown arrow, read as two nested
            // boxes for one value that can only ever be *replaced* (tap
            // anywhere to reopen the picker), never cleared to empty -- the
            // form always needs exactly one symbol. Multi-select keeps the
            // chip treatment below it, where "remove just this one" without
            // reopening the picker is a real action worth the affordance.
            child: widget.selected.isEmpty
                ? null
                : (!widget.multiSelect
                    ? _SingleSelectedSymbolText(
                        symbol: widget.selected.first,
                        verified: catalog.contains(widget.selected.first),
                        catalogSynced: catalog.synced,
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final symbol in widget.selected)
                              _SelectedSymbolChip(
                                symbol: symbol,
                                // Green tick only once the terminal has
                                // actually confirmed it carries this
                                // instrument; anything unverified is
                                // flagged, never quietly blessed.
                                verified: catalog.contains(symbol),
                                catalogSynced: catalog.synced,
                                onRemoved: widget.enabled ? () => _remove(symbol) : null,
                              ),
                          ],
                        ),
                      )),
          ),
        ),
        ),
        if (widget.selected.any((s) => catalog.synced && !catalog.contains(s)))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Highlighted symbols are not in this broker\'s Market Watch -- the EA will reject them unless you add them in MT5.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }

  void _remove(String symbol) {
    widget.onSelectionChanged(widget.selected.where((s) => s != symbol).toList());
  }

  Future<void> _openPicker(
    BuildContext context,
    SymbolCatalog catalog, {
    required SymbolCategory initialCategory,
  }) async {
    // Refresh on open: the EA only pushes its Market Watch on connect, so a
    // symbol the trader added in MT5 since then would otherwise be missing
    // until the next reconnect. Fire-and-forget -- the sheet renders from
    // whatever is already cached and rebuilds if a fresher list lands.
    ref.read(dashboardProvider.notifier).requestAvailableSymbols();

    final result = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => _SymbolPickerSheet(
        initiallySelected: widget.selected,
        multiSelect: widget.multiSelect,
        initialCategory: initialCategory,
      ),
    );

    if (result != null) widget.onSelectionChanged(result);
  }
}

/// Opens the searchable single-select symbol picker and returns the chosen
/// broker symbol, or null if dismissed. For forms that render their own
/// symbol control but want the same search + category filter as
/// [SymbolSelectorWidget].
Future<String?> showSymbolPickerSheet(BuildContext context, WidgetRef ref, {String? current}) async {
  // Same refresh-on-open as SymbolSelectorWidget._openPicker.
  ref.read(dashboardProvider.notifier).requestAvailableSymbols();
  final result = await showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => _SymbolPickerSheet(
      initiallySelected: [if (current != null && current.isNotEmpty) current],
      multiSelect: false,
      initialCategory: SymbolCategory.all,
    ),
  );
  return result == null || result.isEmpty ? null : result.first;
}

/// The `[ All ] [ FX Majors ] [ FX Minors ] [ Metals & Energy ] [ Indices ]`
/// preset row. Purely a filter over the list below -- see [SymbolCategory].
///
/// Lives only inside [_SymbolPickerSheet] now. It used to be mirrored above
/// the inline field as well, where it filtered a list that was not on screen;
/// the `enabled` flag went with that copy, since the sheet's row is never
/// shown in a disabled state.
class _CategoryChipRow extends StatelessWidget {
  const _CategoryChipRow({required this.active, required this.onSelected});

  final SymbolCategory active;
  final ValueChanged<SymbolCategory> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final category in SymbolCategory.values) ...[
            ChoiceChip(
              key: ValueKey('symbol-category-${category.name}'),
              label: Text(category.label),
              selected: category == active,
              onSelected: (_) => onSelected(category),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

/// The shared favorites, one tap each. Names resolve to this account's broker
/// spelling; once the catalog has synced, favorites this broker doesn't carry
/// are left out rather than offered and then rejected by the EA.
class _FavouritesRow extends StatelessWidget {
  const _FavouritesRow({
    required this.catalog,
    required this.favourites,
    required this.selected,
    required this.onPick,
  });

  final SymbolCatalog catalog;
  final List<String> favourites;
  final List<String> selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final brokers = <String, String>{}; // broker spelling -> favourite name
    for (final f in favourites) {
      final resolved = catalog.resolve(f)?.broker;
      if (resolved != null) {
        brokers.putIfAbsent(resolved, () => f);
      } else if (!catalog.synced) {
        brokers.putIfAbsent(f, () => f);
      }
    }
    final theme = Theme.of(context);
    if (brokers.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'No favorites yet - search and tap the star to add one.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
        ),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final broker in brokers.keys)
            ChoiceChip(
              key: ValueKey('favourite-$broker'),
              label: Text(broker),
              selected: selected.contains(broker),
              onSelected: (_) => onPick(broker),
            ),
        ],
      ),
    );
  }
}

/// Single-select's rendering of the chosen symbol -- plain text with a
/// leading status icon carrying the same meaning as [_SelectedSymbolChip]'s
/// avatar (green check = the terminal confirmed it, amber/hourglass = it
/// doesn't or hasn't reported yet), but no chip border and no delete
/// button: there's nothing to delete *to*, only another symbol to pick.
class _SingleSelectedSymbolText extends StatelessWidget {
  const _SingleSelectedSymbolText({required this.symbol, required this.verified, required this.catalogSynced});

  final String symbol;
  final bool verified;
  final bool catalogSynced;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          verified ? Icons.check_circle : (catalogSynced ? Icons.warning_amber_rounded : Icons.hourglass_empty),
          size: 18,
          color: verified ? theme.colorScheme.primary : (catalogSynced ? theme.colorScheme.error : theme.colorScheme.outline),
        ),
        const SizedBox(width: 8),
        Text(symbol, style: theme.textTheme.bodyLarge),
      ],
    );
  }
}

/// A chosen symbol as a compact, dismissible chip -- `[ EURUSD x ]`. The
/// trailing icon is a live status badge, not decoration: a green check means
/// the connected terminal confirmed it carries this instrument, an amber
/// warning means it doesn't (or hasn't reported yet).
class _SelectedSymbolChip extends StatelessWidget {
  const _SelectedSymbolChip({
    required this.symbol,
    required this.verified,
    required this.catalogSynced,
    this.onRemoved,
  });

  final String symbol;
  final bool verified;
  final bool catalogSynced;
  final VoidCallback? onRemoved;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unavailable = catalogSynced && !verified;

    return InputChip(
      key: ValueKey('selected-symbol-$symbol'),
      label: Text(symbol),
      avatar: verified
          ? Icon(Icons.check_circle, size: 18, color: theme.colorScheme.primary)
          : Icon(
              catalogSynced ? Icons.warning_amber_rounded : Icons.hourglass_empty,
              size: 18,
              color: catalogSynced ? theme.colorScheme.error : theme.colorScheme.outline,
            ),
      side: unavailable ? BorderSide(color: theme.colorScheme.error) : null,
      onDeleted: onRemoved,
      deleteIcon: const Icon(Icons.close, size: 18),
      tooltip: verified
          ? '$symbol is available on this broker'
          : (catalogSynced ? '$symbol is not in this broker\'s Market Watch' : 'Waiting for MT5 to report its Market Watch'),
    );
  }
}

/// The searchable multi-select sheet itself. Keeps its own working copy of
/// the selection so a cancelled sheet leaves the form untouched; the
/// confirmed list is returned through [Navigator.pop].
class _SymbolPickerSheet extends ConsumerStatefulWidget {
  const _SymbolPickerSheet({
    required this.initiallySelected,
    required this.multiSelect,
    required this.initialCategory,
  });

  final List<String> initiallySelected;
  final bool multiSelect;
  final SymbolCategory initialCategory;

  @override
  ConsumerState<_SymbolPickerSheet> createState() => _SymbolPickerSheetState();
}

class _SymbolPickerSheetState extends ConsumerState<_SymbolPickerSheet> {
  late List<String> _selected;
  late SymbolCategory _category;
  bool _browseAll = false;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selected = [...widget.initiallySelected];
    _category = widget.initialCategory;
    _searchController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(dashboardProvider.select((s) => s.symbolCatalog));
    final theme = Theme.of(context);
    final query = _searchController.text.trim();
    // The long list stays out of the way until the trader searches or asks
    // for it: favorites are what almost every pick is.
    final showList = query.isNotEmpty || _browseAll;
    final visible = showList ? catalog.symbols.where((s) => _category.contains(s) && s.matches(query)).toList() : <BrokerSymbol>[];
    final favourites = ref.watch(watchlistProvider);

    return Padding(
      // Lifts the sheet clear of the keyboard the search field summons.
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        // Sized to its content and capped by the screen (the sheet is opened
        // isScrollControlled) rather than pinned to a fixed fraction: a
        // three-symbol Market Watch shouldn't render a mostly-empty
        // full-height sheet, and the list below is the only scrollable here.
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: theme.colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.multiSelect ? 'Select symbols' : 'Select a symbol',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('symbol-picker-refresh'),
                    tooltip: 'Refresh from MT5',
                    icon: const Icon(Icons.refresh),
                    onPressed: () => ref.read(dashboardProvider.notifier).requestAvailableSymbols(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                key: const ValueKey('symbol-picker-search'),
                controller: _searchController,
                autofocus: false,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search symbols',
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(icon: const Icon(Icons.clear), onPressed: _searchController.clear),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (!showList || query.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _FavouritesRow(
                  catalog: catalog,
                  favourites: favourites,
                  selected: _selected,
                  onPick: _toggle,
                ),
              ),
            if (_browseAll)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: _CategoryChipRow(
                  active: _category,
                  onSelected: (category) => setState(() => _category = category),
                ),
              ),
            const SizedBox(height: 8),
            if (_selected.isNotEmpty && widget.multiSelect)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final symbol in _selected)
                        _SelectedSymbolChip(
                          symbol: symbol,
                          verified: catalog.contains(symbol),
                          catalogSynced: catalog.synced,
                          onRemoved: () => setState(() => _selected.remove(symbol)),
                        ),
                    ],
                  ),
                ),
              ),
            const Divider(height: 1),
            if (showList)
              Flexible(child: _buildList(context, catalog, visible, query, favourites))
            else ...[
              if (!catalog.synced)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'MT5 has not reported its Market Watch yet. Check the EA is attached and connected, then refresh.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ),
              TextButton(
                key: const ValueKey('symbol-browse-all'),
                onPressed: () => setState(() => _browseAll = true),
                child: const Text('Browse all symbols'),
              ),
            ],
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const Spacer(),
                  if (widget.multiSelect)
                    FilledButton(
                      key: const ValueKey('symbol-picker-done'),
                      onPressed: () => Navigator.of(context).pop(_selected),
                      child: Text('Done (${_selected.length})'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    SymbolCatalog catalog,
    List<BrokerSymbol> visible,
    String query,
    List<String> favourites,
  ) {
    final theme = Theme.of(context);

    if (visible.isEmpty) {
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            catalog.synced
                ? 'No symbol in this broker\'s Market Watch matches that.'
                : 'MT5 has not reported its Market Watch yet. Check the EA is attached and connected, then refresh.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline),
          ),
          if (query.isNotEmpty) ...[
            const SizedBox(height: 16),
            _manualEntryTile(context, query),
          ],
        ],
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      itemCount: visible.length + (_shouldOfferManualEntry(visible, query) ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= visible.length) return _manualEntryTile(context, query);

        final symbol = visible[index];
        final isSelected = _selected.contains(symbol.broker);
        final isFavourite = _isFavourite(favourites, symbol);
        return CheckboxListTile(
          key: ValueKey('symbol-option-${symbol.broker}'),
          value: isSelected,
          controlAffinity: ListTileControlAffinity.trailing,
          // The star adds/removes this instrument from the one favorites
          // list shared by every strategy.
          secondary: IconButton(
            key: ValueKey('symbol-star-${symbol.broker}'),
            tooltip: isFavourite ? 'Remove from favorites' : 'Add to favorites',
            icon: Icon(isFavourite ? Icons.star : Icons.star_border, color: isFavourite ? theme.colorScheme.primary : null),
            onPressed: () => _toggleFavourite(symbol),
          ),
          title: Text(symbol.broker),
          subtitle: symbol.canonical == symbol.broker ? null : Text(symbol.canonical),
          onChanged: (_) => _toggle(symbol.broker),
        );
      },
    );
  }

  /// Offer free text only when the search looks like a symbol the terminal
  /// doesn't list -- otherwise it's noise under every search.
  bool _shouldOfferManualEntry(List<BrokerSymbol> visible, String query) {
    if (query.isEmpty) return false;
    return !visible.any((s) => s.broker.toUpperCase() == query.toUpperCase());
  }

  /// Escape hatch for a symbol the terminal hasn't reported -- a Market
  /// Watch that hasn't synced yet, or an instrument the trader knows the
  /// broker has but hasn't added in MT5. Deliberately worded as unverified:
  /// the EA is still free to reject it, and the resulting chip carries the
  /// warning badge rather than the green tick.
  Widget _manualEntryTile(BuildContext context, String query) {
    final theme = Theme.of(context);
    final typed = query.trim();
    return ListTile(
      key: const ValueKey('symbol-manual-entry'),
      leading: Icon(Icons.edit_outlined, color: theme.colorScheme.outline),
      title: Text('Use "$typed" anyway'),
      subtitle: const Text('Not confirmed on this broker -- the EA may reject it'),
      onTap: () => _toggle(typed),
    );
  }

  bool _isFavourite(List<String> favourites, BrokerSymbol symbol) =>
      favourites.any((f) => f == symbol.broker || f.toUpperCase() == symbol.canonical.toUpperCase());

  /// Favorites hold the standard (canonical) name, so they carry over to
  /// another broker's spelling of the same instrument.
  void _toggleFavourite(BrokerSymbol symbol) {
    final notifier = ref.read(watchlistProvider.notifier);
    final current = ref.read(watchlistProvider);
    if (_isFavourite(current, symbol)) {
      for (final f in current.where((f) => f == symbol.broker || f.toUpperCase() == symbol.canonical.toUpperCase())) {
        notifier.remove(f);
      }
    } else {
      notifier.add(symbol.canonical);
    }
  }

  void _toggle(String symbol) {
    if (!widget.multiSelect) {
      // Single-select: the pick IS the answer, so close on it rather than
      // making the trader confirm a one-item list.
      Navigator.of(context).pop([symbol]);
      return;
    }
    setState(() {
      if (_selected.contains(symbol)) {
        _selected.remove(symbol);
      } else {
        _selected.add(symbol);
      }
    });
  }
}
