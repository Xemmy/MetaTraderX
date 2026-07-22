import 'package:android_app/core/network/connection_error_formatter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatConnectionError', () {
    test('returns the error text unchanged when short', () {
      expect(formatConnectionError(Exception('connection refused')), 'Exception: connection refused');
    });

    test('caps very long error text with an ellipsis', () {
      final longError = Exception('x' * 500);
      final formatted = formatConnectionError(longError);
      expect(formatted.length, lessThan(longError.toString().length));
      expect(formatted, endsWith('…'));
    });
  });

  group('describeCloseEvent', () {
    test('returns null when there is no close code', () {
      expect(describeCloseEvent(null, null), isNull);
    });

    test('includes the reason when present', () {
      expect(describeCloseEvent(1006, 'abnormal closure'), 'Connection closed (code 1006: abnormal closure)');
    });

    test('omits the reason when empty or null', () {
      expect(describeCloseEvent(1000, null), 'Connection closed (code 1000)');
      expect(describeCloseEvent(1000, ''), 'Connection closed (code 1000)');
    });
  });
}
