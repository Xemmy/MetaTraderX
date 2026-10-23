/// Explainer copy for Trail Past Breakeven's info icon.
///
/// Shared because the feature is controlled from two places -- the
/// Dashboard's Automation card (quick on/off and All/Half) and Settings ->
/// EA Tuning (every setting) -- and both must explain it the same way.
library;

const kBreakevenTrailExplanation =
    'Extends Global Basket Breakeven: once a leg\'s stop has already been locked '
    'to its own fee-inclusive breakeven, this keeps tightening that same stop as '
    'price continues to run in its favor, using the identical fee-inclusive offset '
    '(spread + commission + swap + buffer) but measured from the current price '
    'instead of the entry price.\n\n'
    'It only ever moves the stop in whole pip steps, and only once price has moved '
    'far enough to clear a full step -- never continuously. That keeps the number '
    'of stop modifications low on purpose, so it does not read as hyperactive '
    'stop-loss churn to your broker or liquidity provider. It never widens a stop, '
    'and it never touches a leg that has not reached its own breakeven yet.\n\n'
    'Distance: extra room between the price and the trailed stop, on top of that '
    'fee offset. 0 keeps the stop right behind price, which is how the trail has '
    'always worked. A bigger distance lets a trade ride out pullbacks but gives '
    'back more when it does reverse. Raising it never loosens a stop that already '
    'moved -- it only waits for price to run further before the next move.\n\n'
    'All legs / Half: "All legs" trails every locked leg. "Half" trails only the '
    'oldest half (rounded up) of each pair\'s locked buys and, separately, its '
    'locked sells; the newer ones keep their breakeven stop and have room to run. '
    'Oldest first, so the same legs stay in the trailed half as prices move.\n\n'
    'Step, distance and coverage are set in Settings > Risk & automation. The EA saves '
    'them, together with the on/off switch, and keeps them after a restart.';

const kBreakevenTrailExample =
    'Step 5 pips, distance 0, and say spread + fees + buffer come to 1 pip. A leg '
    'locks to breakeven at 1.1000. When price reaches 1.1006, the stop can gain a '
    'full step, so it moves to 1.1005 -- 1 pip behind price. Price then drifts '
    'between 1.1006 and 1.1010: the stop does not move again until price reaches '
    '1.1011.\n\n'
    'Same leg with a distance of 10 pips: the stop first moves when price reaches '
    '1.1016, and lands at 1.1005 -- 11 pips behind price (the distance plus the '
    '1 pip).\n\n'
    'With "Half": four EURUSD buys are locked. The two opened first trail as above; '
    'the two newer ones stay at their own breakeven.';
