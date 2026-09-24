import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/modify_grid.dart';

/// MODIFY_GRID's outbound payload. Every field is optional, so what matters
/// most is that an unchanged field is ABSENT from the wire rather than sent
/// as null or 0 -- the EA treats 0 on a take profit as "clear this bucket",
/// so a sloppy encoder would silently wipe exit levels the trader never
/// touched.
void main() {
  test('sends only the grid id when nothing else changed is impossible', () {
    // The assert is the app-side half of the schema's anyOf.
    expect(() => ModifyGridPayload(orderId: 'grid-1'), throwsA(isA<AssertionError>()));
  });

  test('encodes a stop-only edit with no other keys', () {
    final json = const ModifyGridPayload(orderId: 'grid-1', outerSL: 1.19).toJson();
    expect(json, {'orderId': 'grid-1', 'outerSL': 1.19});
  });

  test('omits take profits that were left blank', () {
    final json = const ModifyGridPayload(orderId: 'grid-1', tp2: 1.22).toJson();
    expect(json, {'orderId': 'grid-1', 'tp2': 1.22});
    expect(json.containsKey('tp1'), isFalse);
    expect(json.containsKey('tp3'), isFalse);
  });

  test('sends an explicit 0 take profit, which clears that bucket', () {
    // Distinct from omitting it: 0 is a real instruction, not a default.
    final json = const ModifyGridPayload(orderId: 'grid-1', tp1: 0).toJson();
    expect(json, {'orderId': 'grid-1', 'tp1': 0.0});
  });

  test('encodes leg resizes as level/volume pairs', () {
    final json = const ModifyGridPayload(
      orderId: 'grid-1',
      legVolumes: [GridLegVolume(level: 0, volume: 0.05), GridLegVolume(level: 3, volume: 0.2)],
    ).toJson();

    expect(json, {
      'orderId': 'grid-1',
      'legVolumes': [
        {'level': 0, 'volume': 0.05},
        {'level': 3, 'volume': 0.2},
      ],
    });
  });

  test('omits legVolumes entirely when the list is empty', () {
    // An empty array fails the schema's minItems, so it must never be sent.
    final json = const ModifyGridPayload(orderId: 'grid-1', outerSL: 1.19, legVolumes: []).toJson();
    expect(json, {'orderId': 'grid-1', 'outerSL': 1.19});
  });

  test('encodes a full edit', () {
    final json = const ModifyGridPayload(
      orderId: 'grid-1',
      outerSL: 1.185,
      tp1: 1.21,
      tp2: 1.22,
      tp3: 1.23,
      legVolumes: [GridLegVolume(level: 2, volume: 0.15)],
    ).toJson();

    expect(json, {
      'orderId': 'grid-1',
      'outerSL': 1.185,
      'tp1': 1.21,
      'tp2': 1.22,
      'tp3': 1.23,
      'legVolumes': [
        {'level': 2, 'volume': 0.15},
      ],
    });
  });

  test('serializes legPrices addressed by level, and omits an empty list', () {
    final json = const ModifyGridPayload(
      orderId: 'grid-1',
      legPrices: [GridLegPrice(level: 2, price: 1.1935)],
    ).toJson();
    expect(json, {
      'orderId': 'grid-1',
      'legPrices': [
        {'level': 2, 'price': 1.1935},
      ],
    });
    expect(
      const ModifyGridPayload(orderId: 'grid-1', outerSL: 1.19, legPrices: []).toJson().containsKey('legPrices'),
      isFalse,
    );
  });
}
