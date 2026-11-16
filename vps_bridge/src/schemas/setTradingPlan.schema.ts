/** Most trading-hours windows one plan may hold: two a day for a week. A usability bound, not a safety one. */
export const TRADING_PLAN_MAX_WINDOWS = 14;

/**
 * SET_TRADING_PLAN: the trader's own rules for one account
 * (plan/tradingPlanStore.ts, plan/tradingPlanGuard.ts). App->bridge only,
 * answered by the bridge with a TRADING_PLAN_STATE frame and never
 * forwarded to the EA (relay.ts's forwardedToEa omits it): the bridge
 * stores the plan and enforces it in its pre-trade guards.
 *
 * Every rule is optional. A rule left out is switched off; an empty `rules`
 * object is "no rules". The payload always carries the WHOLE plan the
 * trader wants -- there is no patch form -- so the bridge can tell a rule
 * that was removed from one that was never mentioned.
 *
 * Every rule can only REFUSE a new entry. None can open, close or modify a
 * position, and none applies to closing, reducing, protecting or cancelling.
 *
 * The bounds below are what makes a typo harmless: a limit can be
 * mistyped tight (a nuisance the trader notices at once) but not so loose
 * that it silently stops being a limit.
 *
 * - `dailyLossLimitPercent` / `weeklyLossLimitPercent`: percent of the
 *   balance at the start of the plan day / week, measured against equity.
 * - `maxEntriesPerDay`: orders and deploys sent through the bridge.
 * - `cooldown`: after `afterLosses` losing orders in a row, no new entry
 *   for `minutes`.
 * - `tradingHours.windows`: new entries only inside these. `days` are
 *   0 (Sunday) to 6 (Saturday); `start`/`end` are minutes of the plan day,
 *   `start` inclusive and `end` exclusive, `start` < `end` (checked in
 *   code -- JSON Schema cannot compare two fields). A session that crosses
 *   midnight is two windows.
 * - `maxRiskPerOrderPercent`: an EXECUTE_ORDER whose lots x stop distance
 *   would lose more than this share of the balance is refused.
 * - `dayProfitLock`: once the day is up `targetPercent`, stop for the day;
 *   or, with `giveBackPercent`, stop once that share of the day's best gain
 *   has been given back.
 *
 * - `dayOffsetMinutes`: where the plan day starts, as minutes east of UTC
 *   (the week starts on that day boundary on Monday).
 * - `commitment`: when true, a change that LOOSENS the plan -- a higher
 *   limit, a removed rule, a moved day boundary, or switching this off --
 *   only takes effect at the next day boundary. Tightening always applies
 *   at once.
 */
export const setTradingPlanSchema = {
  $id: "SET_TRADING_PLAN",
  type: "object",
  additionalProperties: false,
  required: ["rules", "dayOffsetMinutes", "commitment"],
  properties: {
    rules: {
      type: "object",
      additionalProperties: false,
      properties: {
        dailyLossLimitPercent: { type: "number", exclusiveMinimum: 0, maximum: 50 },
        weeklyLossLimitPercent: { type: "number", exclusiveMinimum: 0, maximum: 80 },
        maxEntriesPerDay: { type: "integer", minimum: 1, maximum: 500 },
        cooldown: {
          type: "object",
          additionalProperties: false,
          required: ["afterLosses", "minutes"],
          properties: {
            afterLosses: { type: "integer", minimum: 1, maximum: 20 },
            minutes: { type: "integer", minimum: 1, maximum: 1440 },
          },
        },
        tradingHours: {
          type: "object",
          additionalProperties: false,
          required: ["windows"],
          properties: {
            windows: {
              type: "array",
              minItems: 1,
              maxItems: TRADING_PLAN_MAX_WINDOWS,
              items: {
                type: "object",
                additionalProperties: false,
                required: ["days", "start", "end"],
                properties: {
                  days: {
                    type: "array",
                    minItems: 1,
                    maxItems: 7,
                    uniqueItems: true,
                    items: { type: "integer", minimum: 0, maximum: 6 },
                  },
                  start: { type: "integer", minimum: 0, maximum: 1439 },
                  end: { type: "integer", minimum: 1, maximum: 1440 },
                },
              },
            },
          },
        },
        maxRiskPerOrderPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
        dayProfitLock: {
          type: "object",
          additionalProperties: false,
          required: ["targetPercent"],
          properties: {
            targetPercent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
            giveBackPercent: { type: "number", minimum: 1, maximum: 100 },
          },
        },
      },
    },
    dayOffsetMinutes: { type: "integer", minimum: -720, maximum: 840 },
    commitment: { type: "boolean" },
  },
} as const;
