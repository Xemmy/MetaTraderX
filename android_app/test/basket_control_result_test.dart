import 'package:android_app/core/models/basket_control.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ScaleOutResultPayload', () {
    // The ACK ("Scaled out") fires the same way whether every matched
    // position closed or every one was skipped -- this is the real outcome,
    // and its summary is what the app shows instead of that unconditional
    // toast.
    test('parses every field from the wire shape', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 7,
        'submitted': 7,
        'belowMinimum': 0,
        'submitFailed': 0,
        'timestamp': 1735689600000,
      });
      expect(result.percent, 50.0);
      expect(result.matched, 7);
      expect(result.submitted, 7);
      expect(result.belowMinimum, 0);
      expect(result.submitFailed, 0);
      expect(result.timestamp, 1735689600000);
    });

    test('no positions in scope at all', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 0,
        'submitted': 0,
        'belowMinimum': 0,
        'submitFailed': 0,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'No positions in scope -- nothing to scale out');
    });

    // The exact scenario the SCALE_OUT/REDUCE_POSITION bug produced: every
    // matched position was already at the broker's volume minimum, so
    // nothing was ever submitted, but the app used to show a green "Scaled
    // out" toast anyway.
    test('every matched position already at the broker minimum', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 3,
        'submitted': 0,
        'belowMinimum': 3,
        'submitFailed': 0,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'Nothing scaled out -- 3 position(s) already at the broker minimum');
    });

    test('everything refused or skipped for mixed reasons', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 2,
        'submitted': 0,
        'belowMinimum': 1,
        'submitFailed': 1,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'Nothing scaled out -- every position was skipped or refused');
    });

    test('partial success reports every bucket that has a count', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 5,
        'submitted': 3,
        'belowMinimum': 1,
        'submitFailed': 1,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'Scaled out: 3 submitted, 1 at broker minimum, 1 failed');
    });

    test('full success omits the zero buckets', () {
      final result = ScaleOutResultPayload.fromJson(const {
        'percent': 50.0,
        'matched': 4,
        'submitted': 4,
        'belowMinimum': 0,
        'submitFailed': 0,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'Scaled out: 4 submitted');
    });
  });

  group('ReducePositionResultPayload', () {
    test('SUBMITTED', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'SUBMITTED',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.submitted);
      expect(result.summary, 'Position #391227493 reduced by 50.0%');
    });

    test('BELOW_MINIMUM', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'BELOW_MINIMUM',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.belowMinimum);
      expect(
        result.summary,
        'Position #391227493 not reduced -- no usable broker volume minimum for this symbol',
      );
    });

    test('SUBMIT_FAILED', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'SUBMIT_FAILED',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.submitFailed);
      expect(result.summary, 'Position #391227493 not reduced -- the broker rejected the close');
    });

    test('NOT_FOUND', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'NOT_FOUND',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.notFound);
      expect(result.summary, 'Position #391227493 was already closed');
    });

    test('REFUSED_SCOPE', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'REFUSED_SCOPE',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.refusedScope);
      expect(result.summary, 'Position #391227493 is outside the current basket command scope');
    });

    // An EA build older than this feature (or a malformed frame) must not
    // crash the parse or assert something false -- it falls back to plain
    // wording instead of claiming a specific outcome.
    test('unrecognized status falls back to unknown rather than throwing', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'status': 'SOMETHING_NEW',
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.unknown);
      expect(result.summary, 'Position #391227493 reduce request sent');
    });

    test('missing status field also falls back to unknown', () {
      final result = ReducePositionResultPayload.fromJson(const {
        'ticket': 391227493,
        'percent': 50.0,
        'timestamp': 1735689600000,
      });
      expect(result.status, ReducePositionStatus.unknown);
    });
  });
  group('ClosePositionsPayload / ClosePositionsResultPayload', () {
    test('payload carries exactly the confirmed tickets, reason only when set', () {
      expect(const ClosePositionsPayload(tickets: [11, 12]).toJson(), {'tickets': [11, 12]});
      expect(
        const ClosePositionsPayload(tickets: [11], reason: 'CLOSE_TOP_1').toJson(),
        {'tickets': [11], 'reason': 'CLOSE_TOP_1'},
      );
    });

    test('parses every field from the wire shape', () {
      final result = ClosePositionsResultPayload.fromJson(const {
        'requested': 3,
        'submitted': 1,
        'notFound': 1,
        'refusedScope': 0,
        'skippedRescue': 1,
        'submitFailed': 0,
        'timestamp': 1735689600000,
      });
      expect(result.requested, 3);
      expect(result.submitted, 1);
      expect(result.notFound, 1);
      expect(result.refusedScope, 0);
      expect(result.skippedRescue, 1);
      expect(result.submitFailed, 0);
      expect(result.timestamp, 1735689600000);
      expect(result.summary, 'Closed 1 of 3 position(s) -- 1 already closed, 1 under rescue');
    });

    test('all submitted reads as a plain success', () {
      final result = ClosePositionsResultPayload.fromJson(const {'requested': 2, 'submitted': 2});
      expect(result.summary, 'Closed 2 of 2 position(s)');
    });

    test('nothing submitted never reads as a success', () {
      final result = ClosePositionsResultPayload.fromJson(const {'requested': 2, 'submitted': 0, 'refusedScope': 2});
      expect(result.summary, 'Nothing closed -- 2 out of scope');
    });
  });
}
