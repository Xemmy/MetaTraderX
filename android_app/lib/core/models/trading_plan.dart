/// The trader's own rules for one account, as the bridge stores and enforces
/// them (vps_bridge `SET_TRADING_PLAN` / `TRADING_PLAN_STATE`,
/// `setTradingPlan.schema.ts`). Every rule is optional: null means off.
///
/// A plan can only refuse a new entry. Nothing here closes or changes a
/// position, and closing is never refused.
library;

/// New entries only inside this window. [days] are 0 (Sunday) to 6
/// (Saturday); [start] and [end] are minutes of the plan day, start
/// inclusive, end exclusive.
class TradingWindow {
  const TradingWindow({required this.days, required this.start, required this.end});

  factory TradingWindow.fromJson(Map<String, dynamic> json) => TradingWindow(
    days: (json['days'] as List<dynamic>? ?? const []).whereType<num>().map((d) => d.toInt()).toList(),
    start: (json['start'] as num?)?.toInt() ?? 0,
    end: (json['end'] as num?)?.toInt() ?? 0,
  );

  final List<int> days;
  final int start;
  final int end;

  Map<String, Object?> toWireJson() => {'days': days, 'start': start, 'end': end};
}

class TradingPlanRules {
  const TradingPlanRules({
    this.dailyLossLimitPercent,
    this.weeklyLossLimitPercent,
    this.maxEntriesPerDay,
    this.cooldownAfterLosses,
    this.cooldownMinutes,
    this.tradingHours,
    this.maxRiskPerOrderPercent,
    this.profitTargetPercent,
    this.profitGiveBackPercent,
  });

  factory TradingPlanRules.fromJson(Map<String, dynamic> json) {
    double? d(Object? v) => (v as num?)?.toDouble();
    final cooldown = json['cooldown'];
    final hours = json['tradingHours'];
    final lock = json['dayProfitLock'];
    final windows = hours is Map<String, dynamic> ? hours['windows'] : null;
    return TradingPlanRules(
      dailyLossLimitPercent: d(json['dailyLossLimitPercent']),
      weeklyLossLimitPercent: d(json['weeklyLossLimitPercent']),
      maxEntriesPerDay: (json['maxEntriesPerDay'] as num?)?.toInt(),
      cooldownAfterLosses: cooldown is Map<String, dynamic> ? (cooldown['afterLosses'] as num?)?.toInt() : null,
      cooldownMinutes: cooldown is Map<String, dynamic> ? (cooldown['minutes'] as num?)?.toInt() : null,
      tradingHours: windows is List ? windows.whereType<Map<String, dynamic>>().map(TradingWindow.fromJson).toList() : null,
      maxRiskPerOrderPercent: d(json['maxRiskPerOrderPercent']),
      profitTargetPercent: lock is Map<String, dynamic> ? d(lock['targetPercent']) : null,
      profitGiveBackPercent: lock is Map<String, dynamic> ? d(lock['giveBackPercent']) : null,
    );
  }

  /// Equity this far below the day's starting balance locks new entries
  /// until the day resets.
  final double? dailyLossLimitPercent;
  final double? weeklyLossLimitPercent;
  final int? maxEntriesPerDay;

  /// Pause for [cooldownMinutes] after this many losing orders in a row.
  /// Both are set or neither.
  final int? cooldownAfterLosses;
  final int? cooldownMinutes;
  final List<TradingWindow>? tradingHours;
  final double? maxRiskPerOrderPercent;

  /// Lock in a good day: stop at this gain, or with [profitGiveBackPercent]
  /// once that share of the day's best gain has been given back.
  final double? profitTargetPercent;
  final double? profitGiveBackPercent;

  bool get hasCooldown => cooldownAfterLosses != null && cooldownMinutes != null;

  bool get isEmpty =>
      dailyLossLimitPercent == null &&
      weeklyLossLimitPercent == null &&
      maxEntriesPerDay == null &&
      !hasCooldown &&
      (tradingHours == null || tradingHours!.isEmpty) &&
      maxRiskPerOrderPercent == null &&
      profitTargetPercent == null;

  /// Only the rules that are on: the bridge reads a missing rule as off,
  /// and rejects a null.
  Map<String, Object?> toWireJson() => {
    if (dailyLossLimitPercent != null) 'dailyLossLimitPercent': dailyLossLimitPercent,
    if (weeklyLossLimitPercent != null) 'weeklyLossLimitPercent': weeklyLossLimitPercent,
    if (maxEntriesPerDay != null) 'maxEntriesPerDay': maxEntriesPerDay,
    if (hasCooldown) 'cooldown': {'afterLosses': cooldownAfterLosses, 'minutes': cooldownMinutes},
    if (tradingHours != null && tradingHours!.isNotEmpty)
      'tradingHours': {
        'windows': [for (final w in tradingHours!) w.toWireJson()],
      },
    if (maxRiskPerOrderPercent != null) 'maxRiskPerOrderPercent': maxRiskPerOrderPercent,
    if (profitTargetPercent != null)
      'dayProfitLock': {'targetPercent': profitTargetPercent, if (profitGiveBackPercent != null) 'giveBackPercent': profitGiveBackPercent},
  };
}

/// A whole plan: the rules, where its day starts, and whether loosening it
/// has to wait for the next day.
class TradingPlanSettings {
  const TradingPlanSettings({required this.rules, required this.dayOffsetMinutes, required this.commitment});

  factory TradingPlanSettings.fromJson(Map<String, dynamic> json) => TradingPlanSettings(
    rules: TradingPlanRules.fromJson(json['rules'] as Map<String, dynamic>? ?? const {}),
    dayOffsetMinutes: (json['dayOffsetMinutes'] as num?)?.toInt() ?? 0,
    commitment: json['commitment'] as bool? ?? false,
  );

  final TradingPlanRules rules;

  /// Minutes east of UTC where the plan day starts.
  final int dayOffsetMinutes;

  /// When true, a change that loosens the plan only takes effect at the
  /// next day boundary. Tightening always applies at once.
  final bool commitment;

  Map<String, Object?> toWireJson() => {'rules': rules.toWireJson(), 'dayOffsetMinutes': dayOffsetMinutes, 'commitment': commitment};
}

/// Why a new entry would be refused right now.
class PlanLock {
  const PlanLock({required this.code, required this.reason, this.until});

  final String code;

  /// The bridge's own sentence, with the figures.
  final String reason;

  /// When this ends on its own; null when the bridge cannot tell.
  final DateTime? until;

  /// A few words for a button or a banner title.
  String get title => switch (code) {
    'PLAN_DAILY_LOSS' => 'Daily loss limit reached',
    'PLAN_WEEKLY_LOSS' => 'Weekly loss limit reached',
    'PLAN_DAY_LOCKED_IN' => 'Day locked in',
    'PLAN_OUTSIDE_HOURS' => 'Outside your trading hours',
    'PLAN_COOLDOWN' => 'Pause after losses',
    'PLAN_MAX_ENTRIES' => 'Entry limit reached',
    _ => 'Locked by your plan',
  };
}

/// The bridge's TRADING_PLAN_STATE for one account: the plan in force and
/// where the account stands against it.
class TradingPlanState {
  const TradingPlanState({
    required this.accountId,
    required this.plan,
    required this.dayStartedAt,
    required this.dayEndsAt,
    this.pending,
    this.pendingEffectiveAt,
    this.dayStartBalance,
    this.weekStartBalance,
    this.weekEndsAt,
    this.entries = 0,
    this.refusals = 0,
    this.breaks = 0,
    this.lock,
    this.consecutiveLosses = 0,
  });

  factory TradingPlanState.fromJson(Map<String, dynamic> json) {
    DateTime? at(Object? ms) => ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true) : null;
    final plan = json['plan'];
    final pending = json['pending'];
    final day = json['day'] as Map<String, dynamic>? ?? const {};
    final week = json['week'] as Map<String, dynamic>? ?? const {};
    final lock = json['lock'];
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return TradingPlanState(
      accountId: json['accountId'] as String? ?? '',
      plan: plan is Map<String, dynamic> ? TradingPlanSettings.fromJson(plan) : null,
      pending: pending is Map<String, dynamic> ? TradingPlanSettings.fromJson(pending) : null,
      pendingEffectiveAt: pending is Map<String, dynamic> ? at(pending['effectiveAt']) : null,
      dayStartedAt: at(day['startedAt']) ?? epoch,
      dayEndsAt: at(day['endsAt']) ?? epoch,
      dayStartBalance: (day['startBalance'] as num?)?.toDouble(),
      weekStartBalance: (week['startBalance'] as num?)?.toDouble(),
      weekEndsAt: at(week['endsAt']),
      entries: (day['entries'] as num?)?.toInt() ?? 0,
      refusals: (day['refusals'] as num?)?.toInt() ?? 0,
      breaks: (day['breaks'] as num?)?.toInt() ?? 0,
      lock: lock is Map<String, dynamic>
          ? PlanLock(code: lock['code'] as String? ?? '', reason: lock['reason'] as String? ?? '', until: at(lock['until']))
          : null,
      consecutiveLosses: (json['consecutiveLosses'] as num?)?.toInt() ?? 0,
    );
  }

  final String accountId;

  /// Null when the account has no plan.
  final TradingPlanSettings? plan;

  /// A looser change waiting for [pendingEffectiveAt].
  final TradingPlanSettings? pending;
  final DateTime? pendingEffectiveAt;
  final DateTime dayStartedAt;
  final DateTime dayEndsAt;

  /// Balance at the start of the plan day. Null until the bridge has had a
  /// reading; the loss rules cannot be judged before that.
  final double? dayStartBalance;
  final double? weekStartBalance;
  final DateTime? weekEndsAt;
  final int entries;

  /// Entries the plan refused today.
  final int refusals;

  /// Trades opened by hand in MT5 today while the plan was refusing entries.
  final int breaks;
  final PlanLock? lock;
  final int consecutiveLosses;

  bool get hasRules => plan != null && !plan!.rules.isEmpty;

  /// The lock, unless its own end time has already passed -- the bridge
  /// pushes a fresh state when a lock ends, but a phone that was asleep at
  /// that moment must not keep showing one that is over.
  PlanLock? lockAt(DateTime now) {
    final l = lock;
    if (l == null) return null;
    final until = l.until;
    return until != null && !now.isBefore(until) ? null : l;
  }
}

/// How much room the plan leaves today, worked out on the phone from the
/// bridge's state and the live equity -- the bridge does not push a state on
/// every tick.
class PlanRoom {
  const PlanRoom({this.dailyLimitMoney, this.dailyRoomMoney, this.entriesMax, this.entriesLeft});

  factory PlanRoom.of(TradingPlanState state, double? equity) {
    final rules = state.plan?.rules;
    if (rules == null) return const PlanRoom();
    final start = state.dayStartBalance;
    final pct = rules.dailyLossLimitPercent;
    double? limit;
    double? room;
    if (pct != null && start != null && start > 0 && equity != null) {
      limit = start * pct / 100;
      final left = limit - (start - equity);
      room = left < 0 ? 0 : left;
    }
    final max = rules.maxEntriesPerDay;
    return PlanRoom(
      dailyLimitMoney: limit,
      dailyRoomMoney: room,
      entriesMax: max,
      entriesLeft: max == null ? null : (max - state.entries < 0 ? 0 : max - state.entries),
    );
  }

  /// The daily loss limit in account currency; null when the rule is off or
  /// the day's starting balance is not known yet.
  final double? dailyLimitMoney;

  /// How much more equity can fall today before entries lock. Never below 0.
  final double? dailyRoomMoney;
  final int? entriesMax;
  final int? entriesLeft;

  bool get isEmpty => dailyRoomMoney == null && entriesLeft == null;

  /// A quarter of the daily room or less, or the last entry of the day.
  bool get nearLimit {
    final limit = dailyLimitMoney;
    final room = dailyRoomMoney;
    if (limit != null && room != null && limit > 0 && room <= limit * 0.25) return true;
    final left = entriesLeft;
    return left != null && left <= 1;
  }
}
