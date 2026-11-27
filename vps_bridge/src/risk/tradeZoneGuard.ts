import type { DeployTradeZonePayload } from "../schemas/types";

/**
 * Pre-trade checks for Zones (DEPLOY_TRADE_ZONE). Pure: no clock, state or I/O
 * beyond what is passed in, so every boundary is unit-testable.
 *
 * Failure stances, on purpose:
 *   - GEOMETRY of the payload itself is checked strictly: a zone whose stop is
 *     not beyond the far edge would either never be valid on the broker or
 *     risk more than the form said. Nothing is "unknown" about the payload.
 *   - The MARKET reading (is price already inside the zone?) FAILS OPEN when no
 *     tick for that symbol is cached, like every other risk guard here. The EA
 *     repeats the check against its own live quote and refuses the ladder, so
 *     a missing cache never lets a wrong-side limit through.
 *   - The CAPABILITY check FAILS CLOSED: an older EA drops an unknown type
 *     silently while the bridge would ACK it green, so absence of the
 *     TRADE_ZONES_STATUS frame refuses the command instead.
 */

export interface TradeZoneGuardResult {
  allowed: boolean;
  /** Why it was refused, in words the trader can act on. */
  reason: string;
}

const ALLOWED: TradeZoneGuardResult = { allowed: true, reason: "" };

export interface ZoneTick {
  symbol: string;
  bid: number;
  ask: number;
}

export function checkTradeZoneGeometry(
  zone: Pick<DeployTradeZonePayload, "symbol" | "direction" | "lowerPrice" | "upperPrice" | "stopLoss" | "takeProfit" | "expiresAt">,
  options: { tick?: ZoneTick; now?: number } = {}
): TradeZoneGuardResult {
  const { lowerPrice: lower, upperPrice: upper, stopLoss, takeProfit } = zone;
  const buy = zone.direction === "BUY_ZONE";

  if (![lower, upper, stopLoss, takeProfit].every((n) => Number.isFinite(n) && n > 0)) {
    return { allowed: false, reason: "Zone prices must be positive numbers." };
  }
  if (!(upper > lower)) {
    return { allowed: false, reason: "The zone's top price must be above its bottom price." };
  }
  if (buy ? !(stopLoss < lower) : !(stopLoss > upper)) {
    return {
      allowed: false,
      reason: buy
        ? `A Buy zone's stop loss must be below the zone (${lower}).`
        : `A Sell zone's stop loss must be above the zone (${upper}).`,
    };
  }
  if (buy ? !(takeProfit > upper) : !(takeProfit < lower)) {
    return {
      allowed: false,
      reason: buy
        ? `A Buy zone's take profit must be above the zone (${upper}).`
        : `A Sell zone's take profit must be below the zone (${lower}).`,
    };
  }
  if (zone.expiresAt !== undefined && options.now !== undefined && zone.expiresAt <= options.now) {
    return { allowed: false, reason: "The zone's expiry time has already passed." };
  }

  const tick = options.tick;
  if (tick && tick.symbol.toUpperCase() === zone.symbol.toUpperCase() && tick.bid > 0 && tick.ask > 0) {
    // Buy limits fill at the ask, so the market must be above the whole zone
    // (a BUY_LIMIT at or above the ask is not a limit order). Mirrored for sell.
    if (buy && tick.ask <= upper) {
      return { allowed: false, reason: `Price (${tick.ask}) is already inside or below this Buy zone. Place it below the market.` };
    }
    if (!buy && tick.bid >= lower) {
      return { allowed: false, reason: `Price (${tick.bid}) is already inside or above this Sell zone. Place it above the market.` };
    }
  }
  return ALLOWED;
}

/** Fail closed: `statusSeen` is whether a TRADE_ZONES_STATUS is cached for the account. */
export function checkTradeZoneCapability(statusSeen: boolean): TradeZoneGuardResult {
  return statusSeen
    ? ALLOWED
    : { allowed: false, reason: "This account's EA does not support Zones yet. Install EA 4.46 or newer, then reconnect." };
}

/** A zone belongs to one terminal: copying it to every account would act on unrelated prices. */
export function checkTradeZoneNotBroadcast(broadcast: boolean): TradeZoneGuardResult {
  return broadcast ? { allowed: false, reason: "Zones cannot be sent to every account at once." } : ALLOWED;
}
