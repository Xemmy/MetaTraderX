import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/app_version.dart';
import '../../help/help_screen.dart';
import '../../help/whats_new_screen.dart';
import '../../../core/settings/feature_flag_catalog.dart';
import '../../../core/settings/feature_flags.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/theme/theme_mode_providers.dart';
import '../../../core/utils/ea_config_clamps.dart';
import '../../../widgets/collapsible_section_card.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../../../core/theme/app_design.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/design_providers.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../widgets/app_lock_section.dart';
import '../widgets/backup_section.dart';
import '../widgets/breakeven_trail_section.dart';
import '../widgets/ea_tuning_section.dart';
import '../widgets/manual_risk_guard_section.dart';
import '../widgets/manual_tp_guard_section.dart';
import '../widgets/reversal_guard_section.dart';
import '../widgets/virtual_sl_tp_section.dart';
import '../../onboarding/screens/setup_screen.dart';
import '../../plan/screens/trading_plan_screen.dart';

/// Settings tab: every option the app exposes, grouped by **which screen it
/// changes** and searchable.
///
/// The grouping axis is deliberate. This screen used to be a flat list with
/// nine of its ten toggles under a single "Dashboard & Execution" heading --
/// a heading that was wrong for most of them, since they governed Positions,
/// Activity, and in one case four screens at once. Naming the sections after
/// the bottom-nav tabs the trader already knows turns "where is that
/// setting?" into "where do I see the thing I want to change?".
///
/// Sections are rendered from [kFeatureFlagCatalog] rather than hardcoded, so
/// search can filter across every setting generically and adding a flag is a
/// catalogue entry rather than another hand-written tile.
///
/// The settings that genuinely belong next to the thing they affect (standing
/// rules, the watchlist, the preset book) stay where they are -- this screen
/// links to them instead of relocating them, so it is still a complete index
/// of everything configurable without stranding a control away from its
/// context.
class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key});

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

const _rescueHedgeId = 'show_rescue_hedge';
final _rescueHedge = kFeatureFlagCatalog.singleWhere((f) => f.id == _rescueHedgeId);

class _SettingsTabState extends ConsumerState<SettingsTab> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(featureFlagsProvider);
    final notifier = ref.read(featureFlagsProvider.notifier);

    // Rescue Hedge's switch is rendered inside the Risk & automation card, next
    // to the numbers it governs, so it is dropped from its catalogue section.
    final grouped = {
      for (final e in groupedFlags(query: _query).entries)
        e.key: [for (final d in e.value) if (d.id != _rescueHedgeId) d],
    }..removeWhere((_, v) => v.isEmpty);
    final searching = _query.isNotEmpty;
    final nothingMatched = grouped.isEmpty &&
        !_eaTuningMatches(_query) &&
        !_appearanceMatches(_query) &&
        !_copyTradingMatches(_query) &&
        !_connectionMatches(_query);

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (value) => setState(() => _query = value.trim()),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search settings',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                suffixIcon: searching
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
              ),
            ),
          ),
          Expanded(
            child: nothingMatched
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'No settings match "$_query".',
                        style: Theme.of(context).textTheme.bodyMedium,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    children: [
                      const ExpTabHeader(ExpTab.settings),
                      if (_appearanceMatches(_query) || grouped.containsKey(SettingsSection.appearance))
                        CollapsibleSectionCard(
                          accent: context.tokens.brand,
                          icon: Icons.palette_outlined,
                          title: SettingsSection.appearance.label,
                          subtitle: SettingsSection.appearance.description,
                          forceExpanded: searching,
                          children: [
                            const _DesignTile(),
                            for (final descriptor in kFeatureFlagCatalog.where((f) => f.section == SettingsSection.appearance))
                              _FlagTile(
                                key: ValueKey('flag-${descriptor.id}'),
                                descriptor: descriptor,
                                flags: flags,
                                notifier: notifier,
                              ),
                            const _ThemeModeTile(),
                          ],
                        ),
                      for (final entry in grouped.entries.where((e) => e.key != SettingsSection.appearance))
                        CollapsibleSectionCard(
                          accent: _sectionAccent(context, entry.key),
                          icon: _sectionIcon(entry.key),
                          title: entry.key.label,
                          subtitle: entry.key.description,
                          // Execution is where most of the day-to-day
                          // switches live, so it opens by default; the rest
                          // stay collapsed to keep the screen scannable.
                          initiallyExpanded: entry.key == SettingsSection.execution,
                          // While a search is running every matching section
                          // opens, otherwise matches would be hidden inside
                          // collapsed cards -- which is the opposite of what
                          // searching is for.
                          forceExpanded: searching,
                          children: [
                            for (final descriptor in entry.value)
                              _FlagTile(
                                key: ValueKey('flag-${descriptor.id}'),
                                descriptor: descriptor,
                                flags: flags,
                                notifier: notifier,
                              ),
                            _SectionResetButton(
                              section: entry.key,
                              flags: flags,
                              notifier: notifier,
                            ),
                          ],
                        ),
                      if (_copyTradingMatches(_query))
                        CollapsibleSectionCard(
                          accent: context.tokens.brand,
                          icon: Icons.copy_all_outlined,
                          title: 'Copy trading',
                          subtitle: 'Copy orders to the accounts you pick, each at its own size',
                          forceExpanded: searching,
                          children: const [CopyTargetsEditor()],
                        ),
                      if (_eaTuningMatches(_query))
                        CollapsibleSectionCard(
                          accent: context.tokens.brand,
                          icon: Icons.memory,
                          title: 'Risk & automation (EA)',
                          subtitle:
                              'Safety limits and automatic stop-loss / take-profit behaviour that run inside the EA '
                              'on MT5: kill switch, breakeven, trailing stop, SL/TP guards. Changes are sent to the live EA.',
                          // Starts collapsed even though it is the newest
                          // section: it is the only one that writes to a
                          // live EA, so it should be opened deliberately.
                          forceExpanded: searching,
                          children: [
                            KillSwitchTuningSection(),
                            Divider(height: 24),
                            GridBreakevenTuningSection(),
                            Divider(height: 24),
                            BasketScopeTuningSection(),
                            Divider(height: 24),
                            // Right after the basket scope card, which holds the
                            // Global Breakeven threshold this trail builds on.
                            BreakevenTrailSection(),
                            Divider(height: 24),
                            ManualRiskGuardSection(),
                            Divider(height: 24),
                            ManualTpGuardSection(),
                            Divider(height: 24),
                            ReversalGuardSection(),
                            Divider(height: 24),
                            VirtualSlTpSection(),
                            Divider(height: 24),
                            // Hedge rescue is a niche, advanced tool, so it
                            // is tucked away. Opens by itself while searching.
                            ExpansionTile(
                              key: ValueKey('advanced-rescue-$searching'),
                              initiallyExpanded: searching,
                              maintainState: true,
                              tilePadding: EdgeInsets.zero,
                              childrenPadding: EdgeInsets.zero,
                              title: const Text('Advanced: hedge rescue'),
                              subtitle: const Text(
                                'Opens an opposite trade to freeze a losing trade. Off by default; '
                                'most traders never need it.',
                              ),
                              children: [
                                _FlagTile(
                                  key: const ValueKey('flag-$_rescueHedgeId'),
                                  descriptor: _rescueHedge,
                                  flags: flags,
                                  notifier: notifier,
                                ),
                                const EaTuningSection(),
                              ],
                            ),
                          ],
                        ),
                      if (_connectionMatches(_query))
                        CollapsibleSectionCard(
                          accent: context.tokens.brand,
                          icon: Icons.shield_outlined,
                          title: 'Connection & security',
                          subtitle: 'Bridge link, app lock, and settings backup',
                          forceExpanded: searching,
                          children: const [
                            _BridgeTile(),
                            Divider(height: 24),
                            AppLockSection(),
                            Divider(height: 24),
                            BackupSection(),
                          ],
                        ),
                      if (!searching) ...[
                        const SizedBox(height: 8),
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.rule),
                            title: const Text('Trading plan'),
                            subtitle: const Text('Your own daily limits, enforced by the bridge'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(builder: (_) => const TradingPlanScreen()),
                            ),
                          ),
                        ),
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.help_outline),
                            title: const Text('Help & glossary'),
                            subtitle: const Text('What each term and feature means'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(builder: (_) => const HelpScreen()),
                            ),
                          ),
                        ),
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.new_releases_outlined),
                            title: const Text("What's new"),
                            subtitle: const Text('Recent changes to the app'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(builder: (_) => const WhatsNewScreen()),
                            ),
                          ),
                        ),
                        _ResetTile(onReset: notifier.resetToDefaults),
                        const SizedBox(height: 8),
                        Center(
                          child: Text(
                            'MetaTraderX app $kAppVersion (build $kAppBuild)',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// Whether the EA Tuning section survives the current search.
  ///
  /// Matched against the field labels themselves rather than a duplicate
  /// keyword list, so searching "abort" or "cycles" finds the section that
  /// actually contains them and the two can never disagree.
  /// Keywords deliberately avoid every term the other sections match on, so
  /// searching for a flag never drags the Appearance card along with it.
  bool _appearanceMatches(String query) {
    if (query.isEmpty) return true;
    return 'appearance new look theme design skin style light dark system colour color display'.contains(query.toLowerCase());
  }

  bool _copyTradingMatches(String query) {
    if (query.isEmpty) return true;
    return 'copy trading copier accounts mirror multiplier lot size equity broadcast'.contains(query.toLowerCase());
  }

  bool _connectionMatches(String query) {
    if (query.isEmpty) return true;
    return 'connection security bridge wss url hmac secret access token keep-alive background '
            'app lock pin biometric biometrics fingerprint face password '
            'backup restore export import jwt transfer encrypted file'
        .contains(query.toLowerCase());
  }

  bool _eaTuningMatches(String query) {
    if (query.isEmpty) return true;
    final q = query.toLowerCase();
    if ('ea tuning advanced rescue hedge deleverage shrink loss bank profit kill switch drawdown grid breakeven stop loss trigger points '
            'basket scope manual hand-opened foreign global breakeven threshold '
            'manual risk guard sl automatic stop loss risk percent balance '
            'trail past breakeven trailing step distance pips coverage half all legs '
            'virtual sl tp hidden chart broker take profit'
        .contains(q)) {
      return true;
    }
    return kEaTuningFields.any(
      (f) => f.label.toLowerCase().contains(q) || (f.helper?.toLowerCase().contains(q) ?? false),
    );
  }

  Color _sectionAccent(BuildContext context, SettingsSection section) => switch (section) {
        SettingsSection.appearance => context.tokens.brand,
        SettingsSection.execution => context.tokens.brand,
        SettingsSection.activity => AppColors.categoryIndigo,
        SettingsSection.everywhere => AppColors.categoryPurple,
      };

  IconData _sectionIcon(SettingsSection section) => switch (section) {
        SettingsSection.appearance => Icons.palette_outlined,
        SettingsSection.execution => Icons.bolt_outlined,
        SettingsSection.activity => Icons.history_outlined,
        SettingsSection.everywhere => Icons.public,
      };
}

/// Opens the bridge setup screen. Not a cross-link: nothing else in the app
/// edits the connection, so it belongs with the other security settings.
class _BridgeTile extends StatelessWidget {
  const _BridgeTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.dns_outlined),
      title: const Text('Bridge connection'),
      subtitle: const Text('WSS URL, HMAC secret, access token, background keep-alive.'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SetupScreen(isReconfigure: true)),
      ),
    );
  }
}

/// Light / Dark / System, persisted via [themeModeProvider].
///
/// A [SegmentedButton] rather than a switch: "follow the system" is a real
/// third state, not the absence of a choice, and a two-position switch cannot
/// express it. System is the default, so a trader who never opens this sees
/// exactly the behaviour the app had before the setting existed.
/// Design picker: every design as a full-width preview card in a vertical
/// list, so each can be judged by its actual colours before choosing.
class _DesignTile extends ConsumerWidget {
  const _DesignTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(designProvider);
    final brightness = Theme.of(context).brightness;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Design', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          for (final design in AppDesign.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _DesignPreviewCard(
                design: design,
                brightness: brightness,
                selected: design == selected,
                onTap: () => ref.read(designProvider.notifier).setDesign(design),
              ),
            ),
        ],
      ),
    );
  }
}

/// A miniature of one design: its ground, a card with a figure in its brand
/// colour, and profit/loss swatches -- drawn from the design's own tokens.
class _DesignPreviewCard extends StatelessWidget {
  const _DesignPreviewCard({
    required this.design,
    required this.brightness,
    required this.selected,
    required this.onTap,
  });

  final AppDesign design;
  final Brightness brightness;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = design.tokens(brightness);
    final shape = design.shape;
    final current = context.tokens;
    return Semantics(
      selected: selected,
      button: true,
      label: '${design.label} design',
      child: InkWell(
        key: ValueKey('design-${design.id}'),
        borderRadius: BorderRadius.circular(shape.card),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: t.background,
            gradient: t.heroGradient,
            borderRadius: BorderRadius.circular(shape.card),
            border: Border.all(
              color: selected ? current.brand : t.border,
              width: selected ? AppStroke.emphasis * 2 : AppStroke.hairline,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 44,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(shape.chip),
                  border: Border.all(color: t.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      height: 6,
                      width: 36,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        gradient: LinearGradient(colors: [t.brand, t.accent2]),
                      ),
                    ),
                    Row(
                      children: [
                        _Swatch(color: t.positive),
                        const SizedBox(width: 4),
                        _Swatch(color: t.negative),
                        const SizedBox(width: 4),
                        _Swatch(color: t.textSecondary),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(design.label, style: TextStyle(color: t.textPrimary, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(design.description, style: TextStyle(color: t.textSecondary, fontSize: 12)),
                  ],
                ),
              ),
              if (selected) Icon(Icons.check_circle, color: t.brand),
            ],
          ),
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
  }
}

class _ThemeModeTile extends ConsumerWidget {
  const _ThemeModeTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Theme', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(value: ThemeMode.system, label: Text('System'), icon: Icon(Icons.brightness_auto)),
                ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
              ],
              selected: {mode},
              showSelectedIcon: false,
              onSelectionChanged: (selection) =>
                  ref.read(themeModeProvider.notifier).setThemeMode(selection.first),
            ),
          ),
        ],
      ),
    );
  }
}

/// One toggle, built from a [FeatureFlagDescriptor].
///
/// The whole row is tappable, not just the switch -- the previous hand-rolled
/// version put a bare [CupertinoSwitch] in a Row, so the only hit target was
/// the switch itself.
class _FlagTile extends StatelessWidget {
  const _FlagTile({
    super.key,
    required this.descriptor,
    required this.flags,
    required this.notifier,
  });

  final FeatureFlagDescriptor descriptor;
  final FeatureFlags flags;
  final FeatureFlagsNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = descriptor.read(flags);

    return InkWell(
      onTap: () => descriptor.write(notifier, !value),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(child: Text(descriptor.title, style: theme.textTheme.bodyLarge)),
                      if (descriptor.isChanged(flags)) ...[
                        const SizedBox(width: 6),
                        Text('Changed', key: ValueKey('changed-${descriptor.id}'), style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary)),
                      ],
                      if (descriptor.infoExplanation != null) ...[
                        const SizedBox(width: 6),
                        FeatureInfoIcon(
                          title: descriptor.title,
                          explanation: descriptor.infoExplanation!,
                          example: descriptor.infoExample,
                        ),
                      ],
                    ],
                  ),
                  Text(
                    descriptor.subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            CupertinoSwitch(value: value, onChanged: (next) => descriptor.write(notifier, next)),
          ],
        ),
      ),
    );
  }
}

/// "Reset this section" -- shown only while something in the section differs
/// from its shipped default. Resets only the switches in this card.
class _SectionResetButton extends StatelessWidget {
  const _SectionResetButton({required this.section, required this.flags, required this.notifier});

  final SettingsSection section;
  final FeatureFlags flags;
  final FeatureFlagsNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final inSection = kFeatureFlagCatalog.where((f) => f.section == section).toList();
    if (changedFlags(flags, inSection).isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerRight,
      child: TextButton(
        key: ValueKey('reset-section-${section.name}'),
        onPressed: () => resetFlagsToDefault(notifier, inSection),
        child: Text('Reset ${section.label}'),
      ),
    );
  }
}

class _ResetTile extends StatelessWidget {
  const _ResetTile({required this.onReset});

  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: TextButton.icon(
        icon: const Icon(Icons.restore, size: 18),
        label: const Text('Reset all to defaults'),
        onPressed: () => _confirm(context),
      ),
    );
  }

  Future<void> _confirm(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset all settings?'),
        content: const Text(
          'Puts every app switch back to how the app ships, including ones no longer listed '
          'here. That includes turning Rescue Hedge, Profit Cycle and Trade Copier Broadcast back '
          'OFF, since those deliberately ship off.\n\n'
          'Your bridge connection, saved presets and Market Watch symbols are not affected.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Reset')),
        ],
      ),
    );
    if (confirmed == true) onReset();
  }
}
