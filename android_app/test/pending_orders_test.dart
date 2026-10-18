import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';

/// BASKET_STATUS's `pendingOrders` -- the EA's working orders, i.e. the grid
/// legs that haven't filled yet. Parsing has to degrade cleanly against an
/// EA build that predates the field, since the app is updated independently
/// of whatever is running on the VPS.
void main() {
  Map<String, dynamic> basket({Object? pendingOrders, Object? pendingTruncated}) => {
        'totalFloatingPnl': 12.5,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'positions': const [],
        if (pendingOrders != null) 'pendingOrders': pendingOrders,
        if (pendingTruncated != null) 'pendingTruncated': pendingTruncated,
        'timestamp': 1700000000000,
      };

  Map<String, dynamic> order({
    int ticket = 2001,
    String orderId = 'grid-1',
    String tranche = 'Grid-L3',
    Object? sl = 2350.0,
    Object? tp = 2400.0,
    Object? gridId = 7,
    Object? level = 3,
    String type = 'BUY_LIMIT',
    String direction = 'BUY',
  }) =>
      {
        'ticket': ticket,
        'orderId': orderId,
        'tranche': tranche,
        'symbol': 'XAUUSD',
        'type': type,
        'direction': direction,
        'volume': 0.05,
        'price': 2381.5,
        'sl': sl,
        'tp': tp,
        if (gridId != null) 'gridId': gridId,
        if (level != null) 'level': level,
        'typeTime': 'GTC',
        'expiry': 0,
      };

  test('parses a grid leg with every field', () {
    final payload = BasketStatusPayload.fromJson(basket(pendingOrders: [order()]));

    expect(payload.pendingOrders, hasLength(1));
    final parsed = payload.pendingOrders.single;
    expect(parsed.ticket, 2001);
    expect(parsed.orderId, 'grid-1');
    expect(parsed.tranche, 'Grid-L3');
    expect(parsed.symbol, 'XAUUSD');
    expect(parsed.type, PendingOrderType.buyLimit);
    expect(parsed.direction, OrderSide.buy);
    expect(parsed.volume, 0.05);
    expect(parsed.price, 2381.5);
    expect(parsed.sl, 2350.0);
    expect(parsed.tp, 2400.0);
    expect(parsed.gridId, 7);
    expect(parsed.level, 3);
    expect(parsed.isGridLeg, isTrue);
  });

  test('degrades to an empty list against an EA that omits the field', () {
    // The whole backward-compatibility contract: an older EA reports open
    // positions only, and the app must render that as "no resting orders"
    // rather than failing to parse the broadcast at all.
    final payload = BasketStatusPayload.fromJson(basket());
    expect(payload.pendingOrders, isEmpty);
    expect(payload.pendingTruncated, isFalse);
    expect(payload.totalFloatingPnl, 12.5);
  });

  test('treats MT5\'s zero as "no stop / no take profit", not as price 0', () {
    final parsed = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order(sl: 0, tp: 0)]),
    ).pendingOrders.single;

    expect(parsed.sl, isNull);
    expect(parsed.tp, isNull);
  });

  test('tolerates a non-grid pending order with no gridId/level', () {
    final parsed = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order(tranche: '', orderId: '', gridId: null, level: null)]),
    ).pendingOrders.single;

    expect(parsed.gridId, isNull);
    expect(parsed.level, isNull);
    expect(parsed.orderId, '');
    // Not addressable by MODIFY_GRID's legVolumes, so not a resizable leg.
    expect(parsed.isGridLeg, isFalse);
  });

  test('leaves direction and type null for values it does not recognise', () {
    final parsed = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order(type: 'SOMETHING_NEW', direction: 'LONG')]),
    ).pendingOrders.single;

    expect(parsed.type, isNull);
    expect(parsed.direction, isNull);
    // The rest of the row still parses -- an unknown enum shouldn't cost the
    // trader visibility of the order.
    expect(parsed.ticket, 2001);
    expect(parsed.price, 2381.5);
  });

  test('carries the truncation flag through', () {
    final payload = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order()], pendingTruncated: true),
    );
    expect(payload.pendingTruncated, isTrue);
  });

  test('labels hand-placed and other-EA orders (EA 4.23 Basket Command Scope)', () {
    final manual = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order(tranche: 'Manual', orderId: '', gridId: null, level: null)]),
    ).pendingOrders.single;
    final foreign = BasketStatusPayload.fromJson(
      basket(pendingOrders: [order(tranche: 'Foreign', orderId: '', gridId: null, level: null)]),
    ).pendingOrders.single;
    expect(manual.isManual, isTrue);
    expect(manual.isForeign, isFalse);
    expect(foreign.isForeign, isTrue);
    expect(manual.canCancelOrMove, isTrue);
  });

  test('a grid leg cannot be cancelled or moved per-order', () {
    final leg = BasketStatusPayload.fromJson(basket(pendingOrders: [order()])).pendingOrders.single;
    expect(leg.canCancelOrMove, isFalse);
  });

  test('parses typeTime/expiry, tolerating an EA that omits them', () {
    final parsed = BasketStatusPayload.fromJson(basket(pendingOrders: [order()])).pendingOrders.single;
    expect(parsed.typeTime, 'GTC');
    expect(parsed.expiry, 0);
    final bare = Map<String, dynamic>.from(order())
      ..remove('typeTime')
      ..remove('expiry');
    final old = BasketStatusPayload.fromJson(basket(pendingOrders: [bare])).pendingOrders.single;
    expect(old.typeTime, isNull);
    expect(old.expiry, isNull);
  });

  test('PendingOrderType.label renders the wire value readably', () {
    expect(PendingOrderType.buyLimit.label, 'BUY LIMIT');
    expect(PendingOrderType.sellStopLimit.label, 'SELL STOP LIMIT');
  });
}
