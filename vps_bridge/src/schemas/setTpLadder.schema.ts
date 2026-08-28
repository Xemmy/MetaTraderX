/**
 * Arms (or clears) a Take-Profit Ladder for one hand-opened side --
 * BUY or SELL on one symbol -- letting the trader bank profit in
 * stages on a position that already exists, without MT5 ever needing
 * more than the one broker-enforced `POSITION_TP` per ticket.
 *
 * MT5 gives one position exactly one TP (see BridgeEA.mq5's top-of-file
 * hedging-account warning and REDUCE_POSITION's own doc comment for where
 * this constraint is stated elsewhere in the protocol). Every existing
 * "multiple TP" mechanism in this codebase -- DEPLOY_STRATEGY_X's
 * tp1/tp2/tp3 buckets, EXECUTE_ORDER's A/B/C tranches -- gets there by
 * holding several separate tickets, which only coexist on a hedging
 * account and only for a fresh deploy. Neither retrofits onto one
 * already-averaged position on any account mode.
 *
 * This command instead arms an EA-side standing rule (mirroring
 * SET_SYMBOL_BREAKEVEN_CLOSE's shape): the EA watches live price against
 * up to 3 levels and, as each is crossed, closes `percent` of THAT
 * MOMENT's remaining volume across every commandable leg on the side --
 * REDUCE_POSITION's own primitive (BasketManager.mqh's
 * ReducePositionByTicket), just delayed and price-triggered instead of
 * one-shot. That is why this works on netting accounts too: it never
 * needs a second ticket.
 *
 * THE HONEST LIMIT, same discipline as SET_SYMBOL_BREAKEVEN_CLOSE's own:
 * this is bounded but not broker-guaranteed. A price gap or fast market
 * can jump through a level the way it can jump through any EA-managed
 * trigger. It does not replace MODIFY_SL_TP's own `tp` field -- the two
 * are independent; a single TP set there still closes whatever volume
 * the ladder has left, in full, when reached.
 *
 * Scoped to `ticket` + `direction` only (never `orderId` -- a grid deploy
 * already has its own tp1/tp2/tp3 ladder via MODIFY_GRID). `ticket`
 * identifies the symbol; every commandable leg on that symbol matching
 * `direction` is swept, the same "one ticket names the symbol/side group"
 * convention MODIFY_SL_TP's applyToAll+direction scope already uses --
 * this command always means that scope, so there is no separate
 * `applyToAll` flag to set.
 *
 * `mode` picks how each level's price is given, same vocabulary as
 * MODIFY_SL_TP: "price" (absolute) or "pips" (a distance from each
 * matched leg's OWN entry, on the correct side for `direction`).
 *
 * `levels` is always the FULL desired ladder for this scope, not a
 * delta -- sending it replaces whatever was armed before. An empty array
 * clears the ladder outright (disarms without re-arming), the same
 * "explicit off, not just omitted" shape SET_SYMBOL_BREAKEVEN_CLOSE's
 * `enabled: false` uses. Levels must be monotonic and on the correct side
 * of each leg's entry (favourable direction) and `percent` values are
 * each independent -- they need not sum to 100, since volume remaining
 * past the last level simply keeps running with whatever TP/SL it had
 * before. All of that ordering/side validation is the EA's job, the same
 * "schema enforces shape, EA enforces trading rules" split every other
 * command in this protocol follows.
 */
export const setTpLadderSchema = {
  $id: "SET_TP_LADDER",
  type: "object",
  additionalProperties: false,
  required: ["ticket", "direction", "levels"],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    direction: { type: "string", enum: ["BUY", "SELL"] },
    mode: { type: "string", enum: ["pips", "price"] },
    levels: {
      type: "array",
      // A usability ceiling, not a safety one -- mirrors TP1/TP2/TP3's own
      // 3-bucket vocabulary elsewhere in this protocol (DEPLOY_STRATEGY_X,
      // MODIFY_GRID) so the trader vocabulary stays the same whether the
      // position came from a grid deploy or a hand-opened fill.
      minItems: 0,
      maxItems: 3,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["percent"],
        // Exactly which of price/pips is meaningful follows the payload's
        // own `mode`, same split MODIFY_SL_TP's sl/slPips pair uses --
        // enforced EA-side, not here; this only requires that a level
        // carry SOME price expression.
        anyOf: [{ required: ["price"] }, { required: ["pips"] }],
        properties: {
          price: { type: "number", exclusiveMinimum: 0 },
          pips: { type: "number", exclusiveMinimum: 0 },
          // 0% is a no-op level and >100% is meaningless -- same bound
          // reducePosition.schema.ts / scaleOut.schema.ts already use.
          percent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
        },
      },
    },
  },
} as const;
