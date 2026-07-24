import 'package:android_app/core/models/symbol_info.dart';
import 'package:flutter_test/flutter_test.dart';

SymbolInfo _symbol({required int digits, required double point}) => SymbolInfo(
      name: 'TEST',
      digits: digits,
      point: point,
      tickValue: 1,
      tickSize: point,
      volumeMin: 0.01,
      volumeMax: 100,
      volumeStep: 0.01,
      spreadPoints: 1,
      contractSize: 100000,
    );

void main() {
  group('pipSize', () {
    test('5-digit majors: 1 pip = 10 points', () {
      final symbol = _symbol(digits: 5, point: 0.00001);
      expect(symbol.pipSize, closeTo(0.0001, 1e-12));
    });

    test('3-digit JPY-style pairs: 1 pip = 10 points', () {
      final symbol = _symbol(digits: 3, point: 0.001);
      expect(symbol.pipSize, closeTo(0.01, 1e-12));
    });

    test('4-digit brokers: 1 pip = 1 point', () {
      final symbol = _symbol(digits: 4, point: 0.0001);
      expect(symbol.pipSize, closeTo(0.0001, 1e-12));
    });

    test('2-digit brokers: 1 pip = 1 point', () {
      final symbol = _symbol(digits: 2, point: 0.01);
      expect(symbol.pipSize, closeTo(0.01, 1e-12));
    });
  });
}
