import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/structure_analysis_error.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses every reason the EA emits', () {
    const cases = {
      'DISABLED': StructureErrorReason.disabled,
      'UNKNOWN_SYMBOL': StructureErrorReason.unknownSymbol,
      'THROTTLED': StructureErrorReason.throttled,
      'NO_HISTORY': StructureErrorReason.noHistory,
    };
    cases.forEach((wire, expected) {
      final e = StructureAnalysisError.fromJson({
        'requestId': 'r1',
        'symbol': 'XAUUSD',
        'preset': 'SCALP',
        'reason': wire,
        'message': 'x',
        'timestamp': 1,
      });
      expect(e.reason, expected);
      expect(e.requestId, 'r1');
    });
  });

  test('tolerates absent optionals and unknown reasons', () {
    final e = StructureAnalysisError.fromJson({'reason': 'SOMETHING_NEW', 'message': 'EA says no'});
    expect(e.requestId, isNull);
    expect(e.retryAfterSeconds, isNull);
    expect(e.reason, StructureErrorReason.other);
    expect(e.displayMessage, 'EA says no');
  });

  test('throttled message carries the retry delay', () {
    final e = StructureAnalysisError.fromJson({
      'reason': 'THROTTLED',
      'symbol': 'XAUUSD',
      'retryAfterSeconds': 4,
    });
    expect(e.displayMessage, contains('4s'));
  });

  test('wire type is registered', () {
    expect(MessageType.structureAnalysisError.wireValue, 'STRUCTURE_ANALYSIS_ERROR');
  });
}
