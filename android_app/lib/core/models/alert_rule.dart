/// A trader-defined price or trend alert (Phase 4 Price and Trend Alerts).
///
/// Evaluated entirely on this device by alert_evaluator.dart, off the same
/// TICK/MARKET_REGIME stream DashboardNotifier already receives -- no new
/// wire message, no polling. See alert_evaluator.dart's header comment for
/// why evaluation is edge-triggered rather than level-triggered.
library;

/// What condition a rule watches.
enum AlertRuleKind {
  /// Price crosses [AlertRule.threshold] (an absolute price level).
  priceCross('Price level'),

  /// The symbol's MARKET_REGIME direction flips to [AlertRule.direction].
  trendFlip('Trend flip'),

  /// Price moves [AlertRule.threshold] percent from [AlertRule.anchorPrice],
  /// which is snapshotted the moment the rule is created.
  percentMove('Percent move'),

  /// A symbol/side's net floating P&L (Phase 2's per-pair panel,
  /// position_average_calculator.dart) crosses [AlertRule.threshold].
  pnlThreshold('P&L threshold');

  const AlertRuleKind(this.label);

  final String label;

  static AlertRuleKind fromName(String? name) =>
      AlertRuleKind.values.firstWhere((k) => k.name == name, orElse: () => AlertRuleKind.priceCross);
}

/// Which edge of the condition fires the alert. Meaning depends on
/// [AlertRuleKind]:
///  - priceCross: price crosses above ([up]) or below ([down]) the threshold.
///  - percentMove: price rises ([up]) or falls ([down]) by the threshold percent.
///  - pnlThreshold: net P&L rises to/above ([up]) or falls to/below ([down]) the threshold.
///  - trendFlip: the regime direction flips to UP ([up]) or DOWN ([down]).
enum AlertDirection {
  up('Up'),
  down('Down');

  const AlertDirection(this.label);

  final String label;

  static AlertDirection fromName(String? name) =>
      AlertDirection.values.firstWhere((d) => d.name == name, orElse: () => AlertDirection.up);
}

class AlertRule {
  const AlertRule({
    required this.id,
    required this.symbol,
    required this.kind,
    required this.direction,
    required this.threshold,
    required this.createdAt,
    this.anchorPrice,
    this.enabled = true,
    this.oneShot = false,
    this.cooldown = const Duration(minutes: 5),
    this.conditionMet = false,
    this.lastFiredAt,
  });

  /// Stable across edits, generated once at creation
  /// (`DateTime.now().microsecondsSinceEpoch.toString()`, same scheme
  /// NamedPreset ids use elsewhere in this codebase's settings screens).
  final String id;

  final String symbol;
  final AlertRuleKind kind;
  final AlertDirection direction;

  /// Absolute price ([AlertRuleKind.priceCross]), percent
  /// ([AlertRuleKind.percentMove]), or money ([AlertRuleKind.pnlThreshold]).
  /// Unused by [AlertRuleKind.trendFlip].
  final double threshold;

  /// The price at the moment this rule was created. Required for
  /// [AlertRuleKind.percentMove] ("1% from here" needs a "here"); unused
  /// otherwise. Snapshotted at arm/create time, same discipline the rescue
  /// slots and Phase 3's breakeven buffer use -- it must never silently
  /// re-anchor while the rule is armed.
  final double? anchorPrice;

  final bool enabled;

  /// True: the rule disables itself after firing once, like
  /// BasketTargetManager's one-shot arming. False: it re-arms once the
  /// condition clears (see alert_evaluator.dart) and [cooldown] elapses.
  final bool oneShot;

  /// Backstop against firing storms even when the edge-trigger alone would
  /// allow it -- e.g. a price oscillating right at the threshold.
  final Duration cooldown;

  /// Edge-trigger state: whether the condition was true on the last
  /// evaluation. Persisted (not just in-memory) so an app restart doesn't
  /// forget a rule was already armed and re-fire on the very next tick.
  final bool conditionMet;

  final DateTime createdAt;
  final DateTime? lastFiredAt;

  factory AlertRule.fromJson(Map<String, dynamic> json) {
    final lastFiredMs = json['lastFiredAt'] as int?;
    final createdMs = json['createdAt'] as int?;
    return AlertRule(
      id: json['id'] as String,
      symbol: json['symbol'] as String? ?? '',
      kind: AlertRuleKind.fromName(json['kind'] as String?),
      direction: AlertDirection.fromName(json['direction'] as String?),
      threshold: (json['threshold'] as num?)?.toDouble() ?? 0,
      anchorPrice: (json['anchorPrice'] as num?)?.toDouble(),
      enabled: json['enabled'] as bool? ?? true,
      oneShot: json['oneShot'] as bool? ?? false,
      cooldown: Duration(seconds: json['cooldownSeconds'] as int? ?? 300),
      conditionMet: json['conditionMet'] as bool? ?? false,
      createdAt: createdMs == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(createdMs),
      lastFiredAt: lastFiredMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastFiredMs),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'symbol': symbol,
        'kind': kind.name,
        'direction': direction.name,
        'threshold': threshold,
        if (anchorPrice != null) 'anchorPrice': anchorPrice,
        'enabled': enabled,
        'oneShot': oneShot,
        'cooldownSeconds': cooldown.inSeconds,
        'conditionMet': conditionMet,
        'createdAt': createdAt.millisecondsSinceEpoch,
        if (lastFiredAt != null) 'lastFiredAt': lastFiredAt!.millisecondsSinceEpoch,
      };

  AlertRule copyWith({
    String? symbol,
    AlertRuleKind? kind,
    AlertDirection? direction,
    double? threshold,
    double? anchorPrice,
    bool? enabled,
    bool? oneShot,
    Duration? cooldown,
    bool? conditionMet,
    DateTime? lastFiredAt,
  }) {
    return AlertRule(
      id: id,
      symbol: symbol ?? this.symbol,
      kind: kind ?? this.kind,
      direction: direction ?? this.direction,
      threshold: threshold ?? this.threshold,
      anchorPrice: anchorPrice ?? this.anchorPrice,
      enabled: enabled ?? this.enabled,
      oneShot: oneShot ?? this.oneShot,
      cooldown: cooldown ?? this.cooldown,
      conditionMet: conditionMet ?? this.conditionMet,
      createdAt: createdAt,
      lastFiredAt: lastFiredAt ?? this.lastFiredAt,
    );
  }
}
