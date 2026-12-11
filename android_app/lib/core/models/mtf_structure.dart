/// Multi-Timeframe Structure & POI Engine models: the structural map the EA
/// computes (mt5_ea/MtfStructureAnalyzer.mqh) and broadcasts as
/// MTF_STRUCTURE, plus the bridge's cached STRUCTURE_SNAPSHOT reply.
///
/// The macro/swing/entry biases and POIs are advisory-only structural
/// levels, no code path from these models reaches an order, and neither the
/// bridge nor the EA consults any of it to allow or block a trade (unlike
/// [MarketRegimeStatus], whose verdict does gate grid deploys).
///
/// [MtfStructureMap.directionalBias] onward IS a suggested trade idea --
/// session VWAP, 9/21 EMA trend and Stochastic RSI(14,3,3) combined into a
/// direction, confidence, and ATR-multiple entry/stop/target levels. Say so
/// plainly rather than hiding it behind "advisory": it genuinely is one.
/// What does not change is the safety invariant -- still a number for the
/// trader's own judgment, not an order; nothing here is consulted by a risk
/// guard or an execution path either. There is no CVD/order-flow reading:
/// MT5 exposes tick-volume (trade count) and close direction only, never
/// real bid/ask aggressor volume.
///
/// Every wire-value lookup here falls back to an `unknown` variant rather
/// than a real state. An EA on a newer build emitting a bias this app doesn't
/// know about must render as "no reading", never as a confident verdict.
library;

/// Which timeframe triplet a reading was computed on. Mirrors the EA's
/// ENUM_MTF_PRESET; MtfResolvePreset in MtfStructureAnalyzer.mqh is the
/// single source of the preset -> timeframe mapping, so the labels here are
/// only ever used for display -- the actual timeframes always come off the
/// wire in [MtfStructureMap.macroTf]/[swingTf]/[entryTf].
enum StructurePreset {
  swing('SWING', 'Swing', 'D1/H4/M15'),
  intraday('INTRADAY', 'Intraday', 'H4/M15/M5'),
  scalp('SCALP', 'Scalp', 'M15/M5/M1');

  const StructurePreset(this.wireValue, this.label, this.triplet);

  final String wireValue;
  final String label;

  /// The timeframes this preset resolves to, for the selector's label only.
  /// Never used to interpret a reading -- see the enum's doc comment.
  final String triplet;

  static StructurePreset? fromWireValue(String? value) {
    for (final preset in StructurePreset.values) {
      if (preset.wireValue == value) return preset;
    }
    return null;
  }
}

enum StructureMacroBias {
  rangeCompression('RANGE_COMPRESSION', 'Range Compression'),
  expansion('EXPANSION', 'Expansion'),
  unknown('UNKNOWN', 'No reading');

  const StructureMacroBias(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureMacroBias fromWireValue(String? value) {
    for (final bias in StructureMacroBias.values) {
      if (bias.wireValue == value) return bias;
    }
    return StructureMacroBias.unknown;
  }
}

enum StructureSwingBias {
  consolidation('CONSOLIDATION', 'Consolidation'),
  neutral('NEUTRAL', 'Neutral'),
  unknown('UNKNOWN', 'No reading');

  const StructureSwingBias(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureSwingBias fromWireValue(String? value) {
    for (final bias in StructureSwingBias.values) {
      if (bias.wireValue == value) return bias;
    }
    return StructureSwingBias.unknown;
  }
}

enum StructureEntryBias {
  sweepRevert('SWEEP_REVERT', 'Sweep & Revert'),
  neutral('NEUTRAL', 'Inside Range'),
  unknown('UNKNOWN', 'No reading');

  const StructureEntryBias(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureEntryBias fromWireValue(String? value) {
    for (final bias in StructureEntryBias.values) {
      if (bias.wireValue == value) return bias;
    }
    return StructureEntryBias.unknown;
  }
}

/// The five level kinds the EA locates. Each carries the "idea concept" the
/// Structure Map screen reveals when a POI row is expanded -- what the level
/// means structurally, not what to do about it.
enum PoiKind {
  sessionSweepHigh(
    'SESSION_SWEEP_HIGH',
    'Session Sweep High',
    'Just beyond the Asian high, where stop orders cluster. A fast push into '
        'this zone that leaves a wick and closes back inside reads as '
        'exhaustion rather than a genuine breakout.',
  ),
  sessionSweepLow(
    'SESSION_SWEEP_LOW',
    'Session Sweep Low',
    'The mirror of the sweep high: a stop-run pocket under the Asian low. '
        'Watch whether price holds below it or snaps back into the range.',
  ),
  midRangeEquilibrium(
    'MID_RANGE_EQUILIBRIUM',
    'Mid-Range Equilibrium',
    'The structural midpoint of the combined corridor. Generally a dead zone '
        'for direction, but the reference line stretched moves tend to snap '
        'back toward.',
  ),
  htfSupportDemand(
    'HTF_SUPPORT_DEMAND',
    'HTF Support / Demand',
    'The floor of the higher-timeframe consolidation. Selling that dries up '
        'here, rather than accelerating, is the accumulation tell.',
  ),
  htfResistanceSupply(
    'HTF_RESISTANCE_SUPPLY',
    'HTF Resistance / Supply',
    'The ceiling of the higher-timeframe consolidation, and the liquidity '
        'pool sitting above the range.',
  );

  const PoiKind(this.wireValue, this.label, this.idea);

  final String wireValue;
  final String label;
  final String idea;

  static PoiKind? fromWireValue(String? value) {
    for (final kind in PoiKind.values) {
      if (kind.wireValue == value) return kind;
    }
    return null;
  }
}

/// Whether the entry-TF 9/21 EMA just crossed, are pinched together
/// (ratio-tested against entry ATR, same idiom as [StructureMacroBias]/
/// [StructureSwingBias]), or neither.
enum StructureTrendStatus {
  bullishCrossover('BULLISH_CROSSOVER', 'Bullish Crossover'),
  bearishCrossover('BEARISH_CROSSOVER', 'Bearish Crossover'),
  compression('COMPRESSION', 'Compression'),
  neutral('NEUTRAL', 'Neutral'),
  unknown('UNKNOWN', 'No reading');

  const StructureTrendStatus(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureTrendStatus fromWireValue(String? value) {
    for (final status in StructureTrendStatus.values) {
      if (status.wireValue == value) return status;
    }
    return StructureTrendStatus.unknown;
  }
}

enum StructureStochZone {
  overbought('OVERBOUGHT', 'Overbought'),
  oversold('OVERSOLD', 'Oversold'),
  neutral('NEUTRAL', 'Neutral'),
  unknown('UNKNOWN', 'No reading');

  const StructureStochZone(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureStochZone fromWireValue(String? value) {
    for (final zone in StructureStochZone.values) {
      if (zone.wireValue == value) return zone;
    }
    return StructureStochZone.unknown;
  }
}

/// This IS a suggested trade direction, unlike [StructureMacroBias]/
/// [StructureSwingBias]/[StructureEntryBias] -- see this library's doc
/// comment on why that's fine to broadcast (advisory, never executed) but
/// not fine to hide behind vaguer wording.
enum StructureDirectionalBias {
  bullish('BULLISH', 'Bullish'),
  bearish('BEARISH', 'Bearish'),
  neutral('NEUTRAL', 'Neutral'),
  unknown('UNKNOWN', 'No reading');

  const StructureDirectionalBias(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureDirectionalBias fromWireValue(String? value) {
    for (final bias in StructureDirectionalBias.values) {
      if (bias.wireValue == value) return bias;
    }
    return StructureDirectionalBias.unknown;
  }
}

/// HIGH: VWAP position, EMA trend and StochRSI all agree. MEDIUM: two of
/// three. LOW: the NEUTRAL case -- no working majority, or the layers
/// actively disagree. Unlike the other confluence enums this has no
/// `unknown` wire value of its own -- the EA only ever sends one of the
/// three when it sends this layer at all, so absence is modelled by the
/// nullable field on [MtfStructureMap], not by a fourth member here.
enum StructureConfidence {
  high('HIGH', 'High'),
  medium('MEDIUM', 'Medium'),
  low('LOW', 'Low');

  const StructureConfidence(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static StructureConfidence? fromWireValue(String? value) {
    for (final confidence in StructureConfidence.values) {
      if (confidence.wireValue == value) return confidence;
    }
    return null;
  }
}

/// Where a level sits relative to current mid price. Geometric on purpose,
/// never buy/sell -- see the EA's ENUM_MTF_POI_SIDE for the full reasoning.
enum PoiSide {
  above('ABOVE'),
  below('BELOW'),
  at('AT');

  const PoiSide(this.wireValue);

  final String wireValue;

  static PoiSide fromWireValue(String? value) {
    for (final side in PoiSide.values) {
      if (side.wireValue == value) return side;
    }
    return PoiSide.at;
  }
}

/// One level on the map. [kind] is nullable because an unrecognized wire
/// value must not be coerced into one of the five known kinds -- the parser
/// drops such entries rather than mislabelling them (see
/// [MtfStructureMap._parsePois]).
class PointOfInterest {
  const PointOfInterest({
    required this.kind,
    required this.timeframe,
    required this.price,
    required this.side,
    required this.distancePips,
    required this.near,
  });

  static PointOfInterest? fromJson(Map<String, dynamic> json) {
    final kind = PoiKind.fromWireValue(json['kind'] as String?);
    final price = (json['price'] as num?)?.toDouble();
    if (kind == null || price == null) return null;

    return PointOfInterest(
      kind: kind,
      timeframe: json['timeframe'] as String? ?? '',
      price: price,
      side: PoiSide.fromWireValue(json['side'] as String?),
      distancePips: (json['distancePips'] as num?)?.toDouble() ?? 0,
      near: json['near'] as bool? ?? false,
    );
  }

  final PoiKind kind;
  final String timeframe;
  final double price;
  final PoiSide side;
  final double distancePips;

  /// True when the EA flagged this level as inside its proximity watch band.
  final bool near;
}

/// Which way the displacement candle moved when a fair value gap formed.
/// Standard FVG vocabulary describing a past candle, not a trade
/// instruction -- where the gap sits relative to price is
/// [FairValueGap.side], the same geometric [PoiSide] the levels use.
enum FvgDirection {
  bullish('BULLISH', 'Bullish'),
  bearish('BEARISH', 'Bearish');

  const FvgDirection(this.wireValue, this.label);

  final String wireValue;
  final String label;

  /// Null for anything else: a gap whose direction this build can't name is
  /// dropped rather than shown as one of the two (see [FairValueGap.fromJson]).
  static FvgDirection? fromWireValue(String? value) {
    for (final direction in FvgDirection.values) {
      if (direction.wireValue == value) return direction;
    }
    return null;
  }
}

/// The fair value gap ladder's timeframes, shortest first. Mirrors
/// STRUCTURE_FVG_TIMEFRAMES in vps_bridge/src/schemas/types.ts and the EA's
/// MtfTimeframeFromString allow-list; only used to order rows.
const List<String> fvgTimeframeOrder = [
  'M1',
  'M5',
  'M15',
  'M30',
  'H1',
  'H4',
  'D1',
  'W1',
];

/// One unfilled three-candle fair value gap (EA 4.50+) -- see MtfFvg in
/// vps_bridge/src/schemas/types.ts.
///
/// [top]/[bottom] are what is still UNFILLED, not the original gap: every
/// later wick into it shrinks the zone and raises [filledPercent], and a gap
/// traded through its far edge is gone. So a gap price is trading inside
/// usually reads as above/below with a small distance and a non-zero fill.
class FairValueGap {
  const FairValueGap({
    required this.timeframe,
    required this.direction,
    required this.top,
    required this.bottom,
    required this.side,
    required this.distancePips,
    required this.sizePips,
    required this.filledPercent,
    required this.ageBars,
    required this.near,
  });

  /// Null for an entry this build can't trust -- a missing timeframe, an
  /// unknown direction or side, a missing or inverted zone, no distance -- so
  /// the card shows one gap fewer rather than a mislabelled one. Unlike
  /// [PoiSide.fromWireValue], an unknown side is not coerced to "at": telling
  /// the trader price is inside a gap the wire never said it was inside
  /// would be the worst misreading available here.
  static FairValueGap? fromJson(Map<String, dynamic> json) {
    final timeframe = json['timeframe'];
    final rawDirection = json['direction'];
    final rawSide = json['side'];
    final top = _asDouble(json['top']);
    final bottom = _asDouble(json['bottom']);
    final distancePips = _asDouble(json['distancePips']);
    if (timeframe is! String || timeframe.isEmpty) return null;
    final direction = rawDirection is String
        ? FvgDirection.fromWireValue(rawDirection)
        : null;
    final side = rawSide is String ? _strictSide(rawSide) : null;
    if (direction == null ||
        side == null ||
        top == null ||
        bottom == null ||
        top < bottom ||
        distancePips == null) {
      return null;
    }

    return FairValueGap(
      timeframe: timeframe,
      direction: direction,
      top: top,
      bottom: bottom,
      side: side,
      distancePips: distancePips,
      sizePips: _asDouble(json['sizePips']) ?? 0,
      filledPercent: (_asDouble(json['filledPercent']) ?? 0)
          .clamp(0.0, 100.0)
          .toDouble(),
      ageBars: _asInt(json['ageBars']) ?? 0,
      near: json['near'] == true,
    );
  }

  static PoiSide? _strictSide(String value) {
    for (final side in PoiSide.values) {
      if (side.wireValue == value) return side;
    }
    return null;
  }

  /// MQL5 period name ("M5", "H1", ...).
  final String timeframe;
  final FvgDirection direction;

  /// Edges of the still-unfilled remainder.
  final double top;
  final double bottom;
  final PoiSide side;

  /// Mid price to the nearest edge of the remainder; 0 when price is inside.
  final double distancePips;

  /// Height of the remainder.
  final double sizePips;

  /// Share of the original gap already traded into: 0 means untouched.
  final double filledPercent;

  /// Bars back to the gap's displacement (middle) candle on its own
  /// timeframe; 2 is the newest possible gap.
  final int ageBars;

  /// True when the EA flagged this gap as inside its proximity watch band,
  /// same as [PointOfInterest.near].
  final bool near;
}

double? _asDouble(Object? value) => value is num ? value.toDouble() : null;

int? _asInt(Object? value) => value is num ? value.toInt() : null;

/// The EA's MTF_STRUCTURE broadcast.
class MtfStructureMap {
  const MtfStructureMap({
    required this.symbol,
    required this.preset,
    required this.macroTf,
    required this.swingTf,
    required this.entryTf,
    required this.requestId,
    required this.onDemand,
    required this.macroBias,
    required this.swingBias,
    required this.entryBias,
    required this.macroHigh,
    required this.macroLow,
    required this.macroRangePips,
    required this.macroAtr,
    required this.swingHigh,
    required this.swingLow,
    required this.swingRangePips,
    required this.swingAtr,
    required this.asianValid,
    required this.asianComplete,
    required this.asianHigh,
    required this.asianLow,
    required this.asianRangePips,
    required this.asianBars,
    required this.asianStartHourGmt,
    required this.asianEndHourGmt,
    required this.serverGmtOffsetMinutes,
    required this.midPrice,
    required this.pois,
    this.vwap,
    this.vwapUpperBand1,
    this.vwapLowerBand1,
    this.vwapUpperBand2,
    this.vwapLowerBand2,
    this.ema9,
    this.ema21,
    this.trendStatus = StructureTrendStatus.unknown,
    this.entryAtr,
    this.stochK,
    this.stochD,
    this.stochZone = StructureStochZone.unknown,
    this.directionalBias = StructureDirectionalBias.unknown,
    this.confidence,
    this.entryZoneLow,
    this.entryZoneHigh,
    this.stopLoss,
    this.takeProfit1,
    this.takeProfit2,
    this.invalidationNote,
    this.fvgLookbackBars,
    this.fvgTimeframes,
    this.fvgs = const [],
    required this.timestamp,
  });

  factory MtfStructureMap.fromJson(Map<String, dynamic> json) {
    // Fair value gaps (EA 4.50+): fvgTimeframes is the anchor. Absent means
    // this EA build doesn't report gaps at all, and then any stray list is
    // ignored rather than shown against an unknown set of timeframes.
    final fvgTimeframes = _parseFvgTimeframes(json['fvgTimeframes']);
    return MtfStructureMap(
      symbol: json['symbol'] as String? ?? '',
      preset: StructurePreset.fromWireValue(json['preset'] as String?),
      macroTf: json['macroTf'] as String? ?? '',
      swingTf: json['swingTf'] as String? ?? '',
      entryTf: json['entryTf'] as String? ?? '',
      // Normalized to null: the EA sends "" on its periodic broadcast, and an
      // empty string would otherwise look like a correlation id that could
      // match an in-flight re-run's own empty default.
      requestId: _emptyToNull(json['requestId'] as String?),
      onDemand: json['onDemand'] as bool? ?? false,
      macroBias: StructureMacroBias.fromWireValue(json['macroBias'] as String?),
      swingBias: StructureSwingBias.fromWireValue(json['swingBias'] as String?),
      entryBias: StructureEntryBias.fromWireValue(json['entryBias'] as String?),
      macroHigh: (json['macroHigh'] as num?)?.toDouble(),
      macroLow: (json['macroLow'] as num?)?.toDouble(),
      macroRangePips: (json['macroRangePips'] as num?)?.toDouble(),
      macroAtr: (json['macroAtr'] as num?)?.toDouble(),
      swingHigh: (json['swingHigh'] as num?)?.toDouble(),
      swingLow: (json['swingLow'] as num?)?.toDouble(),
      swingRangePips: (json['swingRangePips'] as num?)?.toDouble(),
      swingAtr: (json['swingAtr'] as num?)?.toDouble(),
      asianValid: json['asianValid'] as bool? ?? false,
      asianComplete: json['asianComplete'] as bool? ?? false,
      asianHigh: (json['asianHigh'] as num?)?.toDouble(),
      asianLow: (json['asianLow'] as num?)?.toDouble(),
      asianRangePips: (json['asianRangePips'] as num?)?.toDouble(),
      asianBars: (json['asianBars'] as num?)?.toInt(),
      asianStartHourGmt: (json['asianStartHourGmt'] as num?)?.toInt(),
      asianEndHourGmt: (json['asianEndHourGmt'] as num?)?.toInt(),
      serverGmtOffsetMinutes: (json['serverGmtOffsetMinutes'] as num?)?.toInt(),
      midPrice: (json['midPrice'] as num?)?.toDouble(),
      pois: _parsePois(json['pois']),
      // Indicator Confluence Layer -- all absent (null / unknown) on a
      // reading from an EA build that predates it, same "older build
      // predates it" stance every other optional field here takes.
      vwap: (json['vwap'] as num?)?.toDouble(),
      vwapUpperBand1: (json['vwapUpperBand1'] as num?)?.toDouble(),
      vwapLowerBand1: (json['vwapLowerBand1'] as num?)?.toDouble(),
      vwapUpperBand2: (json['vwapUpperBand2'] as num?)?.toDouble(),
      vwapLowerBand2: (json['vwapLowerBand2'] as num?)?.toDouble(),
      ema9: (json['ema9'] as num?)?.toDouble(),
      ema21: (json['ema21'] as num?)?.toDouble(),
      trendStatus: StructureTrendStatus.fromWireValue(
        json['trendStatus'] as String?,
      ),
      entryAtr: (json['entryAtr'] as num?)?.toDouble(),
      stochK: (json['stochK'] as num?)?.toDouble(),
      stochD: (json['stochD'] as num?)?.toDouble(),
      stochZone: StructureStochZone.fromWireValue(json['stochZone'] as String?),
      directionalBias: StructureDirectionalBias.fromWireValue(
        json['directionalBias'] as String?,
      ),
      confidence: StructureConfidence.fromWireValue(
        json['confidence'] as String?,
      ),
      // 0 means "no setup" (directionalBias is NEUTRAL) -- same convention
      // pending orders' sl/tp already use -- so these pass through the raw
      // wire value rather than being normalized to null at 0; the app
      // decides whether to render them off directionalBias instead.
      entryZoneLow: (json['entryZoneLow'] as num?)?.toDouble(),
      entryZoneHigh: (json['entryZoneHigh'] as num?)?.toDouble(),
      stopLoss: (json['stopLoss'] as num?)?.toDouble(),
      takeProfit1: (json['takeProfit1'] as num?)?.toDouble(),
      takeProfit2: (json['takeProfit2'] as num?)?.toDouble(),
      invalidationNote: json['invalidationNote'] as String?,
      fvgLookbackBars: _asInt(json['fvgLookbackBars']),
      fvgTimeframes: fvgTimeframes,
      fvgs: fvgTimeframes == null
          ? const []
          : _parseFvgs(json['fvgs'], fvgTimeframes),
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  /// Null when absent or not a list. Otherwise the distinct names, known
  /// timeframes shortest first, then any name this build doesn't know in
  /// arrival order -- kept rather than dropped, since a timeframe is only
  /// ever a row label here.
  static List<String>? _parseFvgTimeframes(Object? raw) {
    if (raw is! List) return null;
    final names = <String>[];
    for (final entry in raw) {
      if (entry is String && entry.isNotEmpty && !names.contains(entry)) {
        names.add(entry);
      }
    }
    return [
      for (final tf in fvgTimeframeOrder)
        if (names.contains(tf)) tf,
      for (final tf in names)
        if (!fvgTimeframeOrder.contains(tf)) tf,
    ];
  }

  /// Same per-entry tolerance as [_parsePois]. A gap on a timeframe the same
  /// reading says it did not scan contradicts itself and is dropped.
  static List<FairValueGap> _parseFvgs(Object? raw, List<String> scanned) {
    if (raw is! List) return const [];
    final parsed = <FairValueGap>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final gap = FairValueGap.fromJson(Map<String, dynamic>.from(entry));
      if (gap != null && scanned.contains(gap.timeframe)) parsed.add(gap);
    }
    return parsed;
  }

  /// Defensive on every axis: a missing key, a non-list, a non-map entry, or
  /// an entry with an unknown kind/absent price all degrade to "one fewer
  /// level" rather than throwing or rendering a placeholder.
  static List<PointOfInterest> _parsePois(Object? raw) {
    if (raw is! List) return const [];
    final parsed = <PointOfInterest>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final poi = PointOfInterest.fromJson(Map<String, dynamic>.from(entry));
      if (poi != null) parsed.add(poi);
    }
    return parsed;
  }

  static String? _emptyToNull(String? value) {
    if (value == null || value.isEmpty) return null;
    return value;
  }

  final String symbol;

  /// Null when the EA reported a preset this build doesn't know. The screen
  /// still renders the reading -- the timeframes below are authoritative for
  /// labelling -- it just can't highlight a selector entry for it.
  final StructurePreset? preset;

  final String macroTf;
  final String swingTf;
  final String entryTf;

  /// Set only when this reading answered a REQUEST_STRUCTURE_ANALYSIS.
  final String? requestId;
  final bool onDemand;

  final StructureMacroBias macroBias;
  final StructureSwingBias swingBias;
  final StructureEntryBias entryBias;

  final double? macroHigh;
  final double? macroLow;
  final double? macroRangePips;
  final double? macroAtr;

  final double? swingHigh;
  final double? swingLow;
  final double? swingRangePips;
  final double? swingAtr;

  /// False when the Asian window was too thin to trust. Both sweep levels are
  /// then absent from [pois] and [entryBias] is unknown -- the screen must
  /// render that absence rather than a level at zero.
  final bool asianValid;
  final bool asianComplete;
  final double? asianHigh;
  final double? asianLow;
  final double? asianRangePips;
  final int? asianBars;
  final int? asianStartHourGmt;
  final int? asianEndHourGmt;

  /// The broker/GMT offset the EA resolved for this run, surfaced on screen
  /// so a misdetection is visible instead of silently shifting every session
  /// level by hours.
  final int? serverGmtOffsetMinutes;

  final double? midPrice;
  final List<PointOfInterest> pois;

  // --- Indicator Confluence Layer (entry TF only) -- see library doc comment.
  final double? vwap;
  final double? vwapUpperBand1;
  final double? vwapLowerBand1;
  final double? vwapUpperBand2;
  final double? vwapLowerBand2;

  final double? ema9;
  final double? ema21;
  final StructureTrendStatus trendStatus;

  /// ATR on the entry TF, distinct from [macroAtr]/[swingAtr] -- what
  /// [stopLoss]/[takeProfit1]/[takeProfit2] are sized off.
  final double? entryAtr;

  final double? stochK;
  final double? stochD;
  final StructureStochZone stochZone;

  final StructureDirectionalBias directionalBias;

  /// Null whenever the EA build predates this layer. Not `unknown` --
  /// [StructureConfidence] has no such member, see its doc comment.
  final StructureConfidence? confidence;

  /// 0 on every field below means "no setup" ([directionalBias] is
  /// [StructureDirectionalBias.neutral]) -- same "0 means unset" convention
  /// pending orders' sl/tp already use, not a real price at zero. Render
  /// this section only when [directionalBias] is bullish or bearish.
  final double? entryZoneLow;
  final double? entryZoneHigh;
  final double? stopLoss;
  final double? takeProfit1;
  final double? takeProfit2;

  /// Empty string when [directionalBias] is neutral -- no setup to
  /// invalidate. Null only when the EA build predates this layer.
  final String? invalidationNote;

  // --- Fair value gaps (EA 4.50+) -- see [FairValueGap].

  /// Closed bars the EA scanned per timeframe; null when not reported.
  final int? fvgLookbackBars;

  /// The timeframes actually scanned for this reading, shortest first. Null
  /// means the EA does not report gaps at all (a build before 4.50, or
  /// InpMtfFvgEnabled off), which the screen shows differently from a scan
  /// that found none open. A configured timeframe missing from the list had
  /// too little history to scan this time.
  final List<String>? fvgTimeframes;

  /// Empty whenever [fvgTimeframes] is null.
  final List<FairValueGap> fvgs;

  final int timestamp;

  bool get reportsFvgs => fvgTimeframes != null;

  List<FairValueGap> get nearFvgs => fvgs.where((gap) => gap.near).toList();

  /// The open gap closest to price on [side] of it on [timeframe], or null
  /// when there is none. The EA sends at most one per side and timeframe,
  /// but the closest is picked anyway rather than trusting list order.
  FairValueGap? nearestFvg(String timeframe, PoiSide side) {
    FairValueGap? best;
    for (final gap in fvgs) {
      if (gap.timeframe != timeframe || gap.side != side) continue;
      if (best == null || gap.distancePips < best.distancePips) best = gap;
    }
    return best;
  }

  /// Whether the confluence layer produced a real bullish/bearish reading
  /// worth rendering an execution-plan section for.
  bool get hasConfluenceSetup =>
      directionalBias == StructureDirectionalBias.bullish ||
      directionalBias == StructureDirectionalBias.bearish;

  PointOfInterest? poiFor(PoiKind kind) {
    for (final poi in pois) {
      if (poi.kind == kind) return poi;
    }
    return null;
  }

  List<PointOfInterest> get nearPois => pois.where((poi) => poi.near).toList();

  /// Levels ordered high to low, the way the map reads on a chart:
  /// resistance at the top, support at the bottom.
  List<PointOfInterest> get poisByPriceDescending {
    final sorted = [...pois]..sort((a, b) => b.price.compareTo(a.price));
    return sorted;
  }

  Duration? get age {
    if (timestamp <= 0) return null;
    final ms = DateTime.now().millisecondsSinceEpoch - timestamp;
    return Duration(milliseconds: ms < 0 ? 0 : ms);
  }

  /// Mirrors the bridge's own STRUCTURE_STALE_AFTER_MS default. Kept in step
  /// with vps_bridge/src/config.ts's analysis.structureStaleAfterMs -- the
  /// two flagging differently would be confusing, not dangerous, since this
  /// only decides whether the screen shows an age caveat.
  static const Duration staleAfter = Duration(minutes: 15);

  bool get isStale {
    final current = age;
    return current != null && current > staleAfter;
  }
}

/// The bridge's STRUCTURE_SNAPSHOT reply to a GET_STRUCTURE_SNAPSHOT: the
/// same map, plus availability and freshness the bridge computed
/// (vps_bridge/src/analysis/structureSnapshot.ts).
///
/// [available] false means there is genuinely nothing to show -- no reading
/// cached yet, or the EA is attached to a different symbol. The screen
/// renders [message] verbatim in that case rather than an empty skeleton.
class MtfStructureSnapshot {
  const MtfStructureSnapshot({
    required this.symbol,
    required this.available,
    required this.message,
    required this.asOfMs,
    required this.ageMs,
    required this.stale,
    required this.map,
  });

  factory MtfStructureSnapshot.fromJson(Map<String, dynamic> json) {
    final available = json['available'] as bool? ?? false;
    return MtfStructureSnapshot(
      symbol: json['symbol'] as String? ?? '',
      available: available,
      message: json['message'] as String? ?? '',
      asOfMs: (json['asOfMs'] as num?)?.toInt(),
      ageMs: (json['ageMs'] as num?)?.toInt(),
      stale: json['stale'] as bool? ?? false,
      // The snapshot's body is the same field set as the broadcast, so it is
      // reparsed through the same code rather than duplicated -- one parser,
      // one set of fallbacks. Skipped entirely when unavailable: a map built
      // from all-null fields would be indistinguishable from a real reading
      // of zeros.
      //
      // `asOfMs` is mapped onto the broadcast's `timestamp`: the snapshot
      // names the same quantity differently, and without this the resulting
      // map would report an age of null and never look stale.
      map: available
          ? MtfStructureMap.fromJson({
              ...json,
              'timestamp': json['asOfMs'] ?? 0,
            })
          : null,
    );
  }

  final String symbol;
  final bool available;
  final String message;
  final int? asOfMs;
  final int? ageMs;
  final bool stale;

  /// Null whenever [available] is false.
  final MtfStructureMap? map;
}
