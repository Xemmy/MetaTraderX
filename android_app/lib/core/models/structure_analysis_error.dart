/// Mirrors the EA's STRUCTURE_ANALYSIS_ERROR broadcast
/// (mt5_ea/MtfStructureAnalyzer.mqh's SendStructureError): the explicit
/// answer to a Structure Map re-run the EA could not satisfy.
///
/// Advisory plumbing only -- it tells the screen *why* no map came back, so
/// the trader is not left guessing through a timeout.
enum StructureErrorReason { disabled, unknownSymbol, throttled, noHistory, other }

class StructureAnalysisError {
  const StructureAnalysisError({
    required this.requestId,
    required this.symbol,
    required this.reason,
    required this.message,
    required this.retryAfterSeconds,
    required this.timestamp,
  });

  /// Tolerant of absent optional fields and of reasons a newer EA may add:
  /// an unrecognised reason maps to [StructureErrorReason.other] and the EA's
  /// own [message] is shown instead.
  factory StructureAnalysisError.fromJson(Map<String, dynamic> json) {
    final requestId = json['requestId'] as String?;
    return StructureAnalysisError(
      requestId: (requestId == null || requestId.isEmpty) ? null : requestId,
      symbol: json['symbol'] as String? ?? '',
      reason: _reasonFrom(json['reason'] as String?),
      message: json['message'] as String? ?? '',
      retryAfterSeconds: (json['retryAfterSeconds'] as num?)?.toInt(),
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  static StructureErrorReason _reasonFrom(String? raw) {
    switch (raw) {
      case 'DISABLED':
        return StructureErrorReason.disabled;
      case 'UNKNOWN_SYMBOL':
        return StructureErrorReason.unknownSymbol;
      case 'THROTTLED':
        return StructureErrorReason.throttled;
      case 'NO_HISTORY':
        return StructureErrorReason.noHistory;
      default:
        return StructureErrorReason.other;
    }
  }

  final String? requestId;
  final String symbol;
  final StructureErrorReason reason;
  final String message;
  final int? retryAfterSeconds;
  final int timestamp;

  /// Trader-facing sentence for the re-run control.
  String get displayMessage {
    switch (reason) {
      case StructureErrorReason.disabled:
        return 'The EA\'s Structure engine is turned off (InpMtfEnabled).';
      case StructureErrorReason.unknownSymbol:
        return '${symbol.isEmpty ? 'That symbol' : symbol} is not available in the MT5 terminal.';
      case StructureErrorReason.throttled:
        final wait = retryAfterSeconds;
        return wait == null || wait <= 0
            ? 'Re-run requested too soon — try again in a moment.'
            : 'Re-run requested too soon — try again in ${wait}s.';
      case StructureErrorReason.noHistory:
        return 'The EA has no price history for ${symbol.isEmpty ? 'this symbol' : symbol} yet. Try again in a moment.';
      case StructureErrorReason.other:
        return message.isEmpty ? 'The EA could not produce a reading.' : message;
    }
  }
}
