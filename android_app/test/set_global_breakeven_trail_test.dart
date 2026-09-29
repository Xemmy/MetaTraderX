import 'package:android_app/core/models/set_global_breakeven_trail.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SetGlobalBreakevenTrailPayload.toJson', () {
    test('omits optional fields so the EA keeps its current values', () {
      expect(const SetGlobalBreakevenTrailPayload(enabled: true).toJson(), {'enabled': true});
    });

    test('sends coverage by its wire name', () {
      expect(
        const SetGlobalBreakevenTrailPayload(enabled: true, coverage: BreakevenTrailCoverage.half).toJson(),
        {'enabled': true, 'coverage': 'HALF'},
      );
      expect(
        const SetGlobalBreakevenTrailPayload(enabled: false, stepPips: 5, coverage: BreakevenTrailCoverage.all)
            .toJson(),
        {'enabled': false, 'stepPips': 5.0, 'coverage': 'ALL'},
      );
    });
  });

  test('BreakevenTrailCoverage.fromWire falls back to all', () {
    expect(BreakevenTrailCoverage.fromWire('HALF'), BreakevenTrailCoverage.half);
    expect(BreakevenTrailCoverage.fromWire(null), BreakevenTrailCoverage.all);
    expect(BreakevenTrailCoverage.fromWire('half'), BreakevenTrailCoverage.all);
  });
}
