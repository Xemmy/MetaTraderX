import 'dart:math' as math;

/// How a copy leg's size is derived from the order the trader placed on the
/// selected (source) account.
enum CopySizing {
  /// Source lots x (target equity / source equity) x multiplier. The default:
  /// a $5k account copying a $10k account's 0.10 lot at 1x gets 0.05.
  /// Only valid between accounts in the same deposit currency -- see
  /// [buildCopyLegs].
  equityProportional('Scale by equity', 'Lots follow each account\'s equity'),

  /// Source lots x multiplier, whatever the account size.
  sameLot('Same lot × multiplier', 'Every account gets the source lot times its multiplier'),

  /// A fixed lot on this account for every manual order.
  fixedLot('Fixed lot', 'Always this lot size on this account');

  const CopySizing(this.label, this.description);

  final String label;
  final String description;

  static CopySizing fromId(String? id) =>
      CopySizing.values.firstWhere((s) => s.name == id, orElse: () => CopySizing.equityProportional);
}

/// One account's copy settings.
class CopyTarget {
  const CopyTarget({
    required this.accountId,
    this.included = false,
    this.sizing = CopySizing.equityProportional,
    this.multiplier = 1.0,
    this.fixedLot = 0.01,
  });

  final String accountId;

  /// Whether orders placed on another account are copied here.
  final bool included;

  final CopySizing sizing;

  /// Scales the copy's size -- lots for a manual order, Risk % for a grid or
  /// VWAP deploy. 1.0 = the same risk as the source.
  final double multiplier;

  /// Lot size used by [CopySizing.fixedLot] for manual orders.
  final double fixedLot;

  static const minMultiplier = 0.1;
  static const maxMultiplier = 5.0;

  CopyTarget copyWith({bool? included, CopySizing? sizing, double? multiplier, double? fixedLot}) => CopyTarget(
        accountId: accountId,
        included: included ?? this.included,
        sizing: sizing ?? this.sizing,
        multiplier: multiplier ?? this.multiplier,
        fixedLot: fixedLot ?? this.fixedLot,
      );

  Map<String, Object?> toJson() => {
        'included': included,
        'sizing': sizing.name,
        'multiplier': multiplier,
        'fixedLot': fixedLot,
      };

  factory CopyTarget.fromJson(String accountId, Object? json) {
    if (json is! Map) return CopyTarget(accountId: accountId);
    double numOr(Object? v, double fallback) => v is num && v.isFinite ? v.toDouble() : fallback;
    return CopyTarget(
      accountId: accountId,
      included: json['included'] == true,
      sizing: CopySizing.fromId(json['sizing'] as String?),
      multiplier: numOr(json['multiplier'], 1.0).clamp(minMultiplier, maxMultiplier).toDouble(),
      fixedLot: math.max(0.01, numOr(json['fixedLot'], 0.01)),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CopyTarget &&
      other.accountId == accountId &&
      other.included == included &&
      other.sizing == sizing &&
      other.multiplier == multiplier &&
      other.fixedLot == fixedLot;

  @override
  int get hashCode => Object.hash(accountId, included, sizing, multiplier, fixedLot);
}

/// The trader's copy-trading setup: a master switch plus per-account
/// targets. Persisted (copy_trade_settings_repository.dart), so the accounts
/// picked once stay picked.
class CopyTradeSettings {
  const CopyTradeSettings({
    this.enabled = false,
    this.targets = const {},
    this.matchStopsAcrossBrokers = true,
  });

  /// Master switch. Off, every order goes to the selected account only.
  final bool enabled;

  /// Keyed by bridge accountId. An account with no entry is not copied to.
  final Map<String, CopyTarget> targets;

  /// For a manual order copied to an account on a DIFFERENT broker, keep the
  /// stop-loss/take-profit DISTANCE rather than the absolute price (the EA
  /// re-anchors them onto its own quote -- EXECUTE_ORDER.reanchorStops).
  final bool matchStopsAcrossBrokers;

  CopyTarget targetFor(String accountId) => targets[accountId] ?? CopyTarget(accountId: accountId);

  CopyTradeSettings withTarget(CopyTarget target) =>
      copyWith(targets: {...targets, target.accountId: target});

  CopyTradeSettings copyWith({bool? enabled, Map<String, CopyTarget>? targets, bool? matchStopsAcrossBrokers}) =>
      CopyTradeSettings(
        enabled: enabled ?? this.enabled,
        targets: targets ?? this.targets,
        matchStopsAcrossBrokers: matchStopsAcrossBrokers ?? this.matchStopsAcrossBrokers,
      );

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        'matchStopsAcrossBrokers': matchStopsAcrossBrokers,
        'targets': {for (final t in targets.values) t.accountId: t.toJson()},
      };

  /// Tolerant: anything malformed reads as "copy trading off".
  factory CopyTradeSettings.fromJson(Object? json) {
    if (json is! Map) return const CopyTradeSettings();
    final raw = json['targets'];
    final targets = <String, CopyTarget>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        if (key is String && key.isNotEmpty) targets[key] = CopyTarget.fromJson(key, value);
      });
    }
    return CopyTradeSettings(
      enabled: json['enabled'] == true,
      targets: targets,
      matchStopsAcrossBrokers: json['matchStopsAcrossBrokers'] != false,
    );
  }
}

/// What the planner needs to know about one connected account.
class CopyAccount {
  const CopyAccount({
    required this.accountId,
    required this.label,
    this.equity,
    this.currency,
    this.broker,
    this.stale = false,
  });

  final String accountId;
  final String label;
  final double? equity;
  final String? currency;

  /// ACCOUNT_INFO's broker company -- a different value from the source's
  /// means a different price feed.
  final String? broker;

  /// No telemetry from this terminal recently; it may be gone.
  final bool stale;
}

/// The MT5 login behind a bridge accountId. An EA started with an instance
/// label registers as `login:label`, and two instances on one login are the
/// SAME account -- copying to both would open the trade twice.
String copyLoginOf(String accountId) => accountId.split(':').first;

/// One planned copy: either sendable ([volume] or [riskPercent] set) or
/// skipped with a reason the trader can read.
class CopyLeg {
  const CopyLeg({
    required this.accountId,
    required this.label,
    this.volume,
    this.riskPercent,
    this.reanchorStops = false,
    this.skipReason,
    this.note,
  });

  final String accountId;
  final String label;

  /// Lots, for a manual order.
  final double? volume;

  /// Risk %, for a grid or VWAP deploy.
  final double? riskPercent;

  /// Different broker from the source: shift the stops onto this terminal's
  /// own quote (manual orders only).
  final bool reanchorStops;

  /// Why this account is not being sent anything, or null when it is.
  final String? skipReason;

  /// Something the trader should know about a leg that IS sent (a sizing
  /// fallback, for instance).
  final String? note;

  bool get sendable => skipReason == null && (volume != null || riskPercent != null);
}

/// The full fan-out for one order.
class CopyPlan {
  const CopyPlan(this.legs);

  final List<CopyLeg> legs;

  List<CopyLeg> get sendable => legs.where((l) => l.sendable).toList();
  List<CopyLeg> get skipped => legs.where((l) => !l.sendable).toList();
  bool get isEmpty => legs.isEmpty;
}

/// Smallest lot a copy is sent at. The app has no lot step for accounts
/// other than the selected one, so legs are floored to 0.01 and each EA
/// re-normalizes to its own broker's step (and refuses a leg below its
/// minimum).
const double kCopyLotStep = 0.01;

/// The schema's ceiling on EXECUTE_ORDER.volume.
const double kCopyMaxVolume = 1000;

double _floorLots(double lots) => (lots / kCopyLotStep + 1e-9).floorToDouble() * kCopyLotStep;

/// Plans every copy leg for one order placed on [sourceAccountId].
///
/// Exactly one of [sourceVolume] (a manual order's lots) or
/// [sourceRiskPercent] (a grid/VWAP deploy's Risk %) is given. Deploys are
/// sized by each EA from its OWN balance already, so they scale the Risk %
/// by the multiplier only; [maxRiskPercent] is that deploy type's schema
/// ceiling.
///
/// Returns an empty plan when copy trading is off. Every included account
/// other than the source appears in the result, sendable or with a
/// [CopyLeg.skipReason], so the trader sees why an account was left out.
CopyPlan buildCopyLegs({
  required CopyTradeSettings settings,
  required String sourceAccountId,
  required List<CopyAccount> accounts,
  double? sourceVolume,
  double? sourceRiskPercent,
  double maxRiskPercent = 20,
  bool hasReferencePrice = false,
}) {
  assert((sourceVolume == null) != (sourceRiskPercent == null), 'give exactly one of sourceVolume/sourceRiskPercent');
  if (!settings.enabled) return const CopyPlan([]);

  CopyAccount? source;
  for (final a in accounts) {
    if (a.accountId == sourceAccountId) source = a;
  }
  final sourceLogin = copyLoginOf(sourceAccountId);
  final seenLogins = <String>{};
  final legs = <CopyLeg>[];

  final ordered = [...accounts]..sort((a, b) => a.accountId.compareTo(b.accountId));
  for (final account in ordered) {
    if (account.accountId == sourceAccountId) continue;
    final target = settings.targetFor(account.accountId);
    if (!target.included) continue;

    CopyLeg skip(String reason) => CopyLeg(accountId: account.accountId, label: account.label, skipReason: reason);

    final login = copyLoginOf(account.accountId);
    if (login == sourceLogin) {
      legs.add(skip('Same MT5 login as the account you are trading on'));
      continue;
    }
    if (!seenLogins.add(login)) {
      legs.add(skip('Another EA instance on this login is already copied'));
      continue;
    }
    if (account.stale) {
      legs.add(skip('No data from this terminal recently -- it may be offline'));
      continue;
    }

    if (sourceRiskPercent != null) {
      final risk = math.min(sourceRiskPercent * target.multiplier, maxRiskPercent);
      legs.add(CopyLeg(
        accountId: account.accountId,
        label: account.label,
        riskPercent: double.parse(risk.toStringAsFixed(2)),
        note: sourceRiskPercent * target.multiplier > maxRiskPercent
            ? 'Capped at the ${maxRiskPercent.toStringAsFixed(0)}% maximum'
            : null,
      ));
      continue;
    }

    final srcVol = sourceVolume!;
    String? note;
    double raw;
    switch (target.sizing) {
      case CopySizing.fixedLot:
        raw = target.fixedLot;
      case CopySizing.sameLot:
        raw = srcVol * target.multiplier;
      case CopySizing.equityProportional:
        final srcEquity = source?.equity;
        final tgtEquity = account.equity;
        final sameCurrency = source?.currency != null && source?.currency == account.currency;
        if (srcEquity == null || srcEquity <= 0 || tgtEquity == null || tgtEquity <= 0) {
          legs.add(skip('Equity not known yet for one of the accounts'));
          continue;
        }
        if (!sameCurrency) {
          // A USC cent account against a USD one would size x100 -- never
          // scale across currencies silently.
          raw = srcVol * target.multiplier;
          note = 'Different account currency -- sized as same lot × multiplier';
        } else {
          raw = srcVol * (tgtEquity / srcEquity) * target.multiplier;
        }
    }

    final lots = math.min(_floorLots(raw), kCopyMaxVolume);
    if (lots < kCopyLotStep) {
      legs.add(skip('Works out below 0.01 lot'));
      continue;
    }
    final differentBroker = source?.broker != null && account.broker != null && source!.broker != account.broker;
    legs.add(CopyLeg(
      accountId: account.accountId,
      label: account.label,
      volume: double.parse(lots.toStringAsFixed(2)),
      reanchorStops: settings.matchStopsAcrossBrokers && differentBroker && hasReferencePrice,
      note: note,
    ));
  }
  return CopyPlan(legs);
}
