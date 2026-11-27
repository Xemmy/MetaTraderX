import type { TradeZoneStatusEntry, TradeZonesStatusPayload } from "../schemas/types";

/**
 * Turns two consecutive TRADE_ZONES_STATUS frames into the events the bridge
 * acts on. Pure, so the edge rules are unit-testable without a socket.
 *
 * The "previous" map lives OUTSIDE wsServer's replay caches on purpose: those
 * are cleared when a terminal disconnects, and a reconnect re-sends every
 * state, which would otherwise page the trader about every zone again. The
 * first frame seen for an account (`prev === undefined`) produces nothing for
 * the same reason -- it is the state the bridge woke up to, not news.
 */

export interface TradeZoneEdges {
  /** Zones with `alert: true` that just became APPROACHING or ACTIVE. */
  alerts: { zone: TradeZoneStatusEntry; state: "APPROACHING" | "ACTIVE" }[];
  /** Zones whose `reentriesUsed` increased: each is a new ladder, so a new entry for the trader's plan. */
  reentryPlacements: number;
}

export function indexZones(status: TradeZonesStatusPayload): Map<string, TradeZoneStatusEntry> {
  const map = new Map<string, TradeZoneStatusEntry>();
  for (const zone of status.zones) map.set(zone.zoneId, zone);
  return map;
}

export function diffTradeZones(
  prev: Map<string, TradeZoneStatusEntry> | undefined,
  next: TradeZonesStatusPayload
): TradeZoneEdges {
  const edges: TradeZoneEdges = { alerts: [], reentryPlacements: 0 };
  if (!prev) return edges;
  for (const zone of next.zones) {
    const before = prev.get(zone.zoneId);
    if (!before) continue; // a zone we never saw is new, not changed
    if (zone.alert === true && zone.state !== before.state && (zone.state === "APPROACHING" || zone.state === "ACTIVE")) {
      edges.alerts.push({ zone, state: zone.state });
    }
    if (zone.reentriesUsed > before.reentriesUsed) {
      edges.reentryPlacements += zone.reentriesUsed - before.reentriesUsed;
    }
  }
  return edges;
}

/** Defensive narrowing of an EA frame: drops any entry the bridge cannot safely cache or replay. */
export function narrowTradeZonesStatus(payload: unknown): TradeZonesStatusPayload | undefined {
  if (typeof payload !== "object" || payload === null) return undefined;
  const candidate = payload as Partial<TradeZonesStatusPayload>;
  if (!Array.isArray(candidate.zones) || typeof candidate.timestamp !== "number") return undefined;
  const zones = candidate.zones.filter(
    (z): z is TradeZoneStatusEntry =>
      typeof z === "object" && z !== null && typeof (z as TradeZoneStatusEntry).zoneId === "string" && typeof (z as TradeZoneStatusEntry).state === "string"
  );
  return { zones, timestamp: candidate.timestamp };
}
