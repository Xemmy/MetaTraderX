import fs from "fs";
import path from "path";
import { createLogger } from "../logger";
import type { AlertRuleDefinition, AlertRulesStatePayload } from "../schemas/types";
import { buildAlertMessage, evaluateAlertRule, type AlertReadings } from "./alertEvaluator";

const logger = createLogger("alert-rules");

interface StoredRule {
  rule: AlertRuleDefinition;
  conditionMet: boolean;
  lastFiredAt?: number;
  /**
   * Set when a one-shot rule disarmed itself by firing. Until the app syncs
   * a `lastFiredAt` at least this recent (i.e. it has seen the fire), its
   * `enabled: true` is a stale copy, not a re-enable -- see replaceAll.
   */
  disabledByFireAt?: number;
}

export interface FiredAlert {
  rule: AlertRuleDefinition;
  accountId: string;
  message: string;
  firedAt: number;
  /** A one-shot rule disarmed itself by firing. */
  disabled: boolean;
}

/** The definition fields that, when edited, make a rule a new rule for edge-trigger purposes. */
function sameDefinition(a: AlertRuleDefinition, b: AlertRuleDefinition): boolean {
  return (
    a.symbol === b.symbol &&
    a.kind === b.kind &&
    a.direction === b.direction &&
    a.threshold === b.threshold &&
    a.anchorPrice === b.anchorPrice &&
    a.oneShot === b.oneShot &&
    a.cooldownSeconds === b.cooldownSeconds
  );
}

/**
 * The bridge's copy of the trader's alert rules plus their edge-trigger
 * state, evaluated against every TICK/MARKET_REGIME/BASKET_STATUS the EA
 * sends (relay.ts) whether or not the app is connected.
 *
 * Persisted to one small JSON file (write-temp-then-rename, same as the
 * terminal registry) on every change, so a bridge restart neither forgets
 * the rules nor re-fires one whose condition was already met -- the second
 * deliberate exception, after the trade journal, to this bridge otherwise
 * being in-memory. Changes are rare (an edge flip or a sync), never per
 * tick.
 */
export class AlertRuleStore {
  private readonly rules = new Map<string, StoredRule>();

  constructor(
    private readonly filePath: string,
    private readonly now: () => number = Date.now
  ) {}

  load(): void {
    let raw: string;
    try {
      raw = fs.readFileSync(this.filePath, "utf8");
    } catch {
      return; // no file yet -- no rules
    }
    try {
      const parsed = JSON.parse(raw) as { rules?: unknown };
      for (const entry of Array.isArray(parsed.rules) ? parsed.rules : []) {
        const stored = entry as Partial<StoredRule>;
        if (typeof stored.rule?.id !== "string") continue;
        this.rules.set(stored.rule.id, {
          rule: stored.rule,
          conditionMet: stored.conditionMet === true,
          lastFiredAt: typeof stored.lastFiredAt === "number" ? stored.lastFiredAt : undefined,
          disabledByFireAt: typeof stored.disabledByFireAt === "number" ? stored.disabledByFireAt : undefined,
        });
      }
    } catch (err) {
      logger.error("Alert rules file is unreadable; starting with none", {
        path: this.filePath,
        error: (err as Error).message,
      });
    }
  }

  get size(): number {
    return this.rules.size;
  }

  /**
   * Applies an app's SYNC_ALERT_RULES snapshot and returns the merged state
   * to send back as ALERT_RULES_STATE. Rules missing from the snapshot are
   * deleted. An unchanged definition keeps its edge-trigger state (so a
   * resync on every reconnect doesn't re-fire a condition already met); an
   * edited one starts fresh.
   */
  replaceAll(definitions: AlertRuleDefinition[]): AlertRulesStatePayload {
    const next = new Map<string, StoredRule>();
    for (const incoming of definitions) {
      const existing = this.rules.get(incoming.id);
      const appLastFiredAt = incoming.lastFiredAt;
      const lastFiredAt = Math.max(existing?.lastFiredAt ?? 0, appLastFiredAt ?? 0) || undefined;
      const appMissedTheFire =
        existing?.disabledByFireAt !== undefined && (appLastFiredAt ?? 0) < existing.disabledByFireAt;
      const enabled = appMissedTheFire ? false : incoming.enabled;
      const rule: AlertRuleDefinition = { ...incoming, enabled };
      delete rule.lastFiredAt;
      next.set(incoming.id, {
        rule,
        conditionMet: existing !== undefined && sameDefinition(existing.rule, incoming) ? existing.conditionMet : false,
        lastFiredAt,
        disabledByFireAt: appMissedTheFire ? existing?.disabledByFireAt : undefined,
      });
    }
    this.rules.clear();
    for (const [id, stored] of next) this.rules.set(id, stored);
    this.save();
    return {
      rules: [...this.rules.values()].map((s) => ({
        id: s.rule.id,
        enabled: s.rule.enabled,
        ...(s.lastFiredAt !== undefined ? { lastFiredAt: s.lastFiredAt } : {}),
      })),
    };
  }

  /**
   * Evaluates the rules one EA frame can speak to and returns the ones that
   * fired. Never throws on a malformed frame -- EA payloads are narrowed
   * defensively, same stance as the rest of the bridge.
   */
  onEaFrame(accountId: string, type: string, payload: unknown): FiredAlert[] {
    if (this.rules.size === 0 || typeof payload !== "object" || payload === null) return [];
    const p = payload as Record<string, unknown>;

    // symbol (upper-case) -> readings this frame carries for it
    const readingsBySymbol = new Map<string, AlertReadings>();
    if (type === "TICK") {
      if (typeof p.symbol === "string" && typeof p.bid === "number" && typeof p.ask === "number") {
        readingsBySymbol.set(p.symbol.toUpperCase(), { price: (p.bid + p.ask) / 2 });
      }
    } else if (type === "MARKET_REGIME") {
      const direction = p.direction;
      if (typeof p.symbol === "string") {
        readingsBySymbol.set(p.symbol.toUpperCase(), {
          regimeDirection: direction === "UP" || direction === "DOWN" || direction === "FLAT" ? direction : undefined,
        });
      }
    } else if (type === "BASKET_STATUS") {
      // A symbol's whole net P&L (swap + commission included) across this
      // account's positions, managed and unmanaged, both sides -- same as
      // the app's former AlertEvaluationController.onPositionsUpdated.
      for (const position of Array.isArray(p.positions) ? p.positions : []) {
        const pos = position as Record<string, unknown>;
        if (typeof pos.symbol !== "string" || typeof pos.floatingPnl !== "number") continue;
        const net = pos.floatingPnl + (typeof pos.swap === "number" ? pos.swap : 0) + (typeof pos.commission === "number" ? pos.commission : 0);
        const key = pos.symbol.toUpperCase();
        const readings = readingsBySymbol.get(key) ?? { netPnl: 0 };
        readings.netPnl = (readings.netPnl ?? 0) + net;
        readingsBySymbol.set(key, readings);
      }
    } else {
      return [];
    }
    if (readingsBySymbol.size === 0) return [];

    const nowMs = this.now();
    const fired: FiredAlert[] = [];
    let changed = false;
    for (const stored of this.rules.values()) {
      if (!stored.rule.enabled) continue;
      const readings = readingsBySymbol.get(stored.rule.symbol.toUpperCase());
      if (!readings) continue;
      const outcome = evaluateAlertRule(stored.rule, stored, readings, nowMs);
      if (!outcome) continue;
      if (outcome.conditionMet === stored.conditionMet && !outcome.fired) continue;
      changed = true;
      stored.conditionMet = outcome.conditionMet;
      if (outcome.fired) {
        stored.lastFiredAt = nowMs;
        const disabled = stored.rule.oneShot;
        if (disabled) {
          stored.rule = { ...stored.rule, enabled: false };
          stored.disabledByFireAt = nowMs;
        }
        fired.push({ rule: stored.rule, accountId, message: buildAlertMessage(stored.rule, readings), firedAt: nowMs, disabled });
      }
    }
    if (changed) this.save();
    return fired;
  }

  private save(): void {
    try {
      const body = JSON.stringify({ version: 1, rules: [...this.rules.values()] }, null, 2);
      fs.mkdirSync(path.dirname(this.filePath), { recursive: true });
      const tmp = `${this.filePath}.tmp`;
      fs.writeFileSync(tmp, body);
      fs.renameSync(tmp, this.filePath);
    } catch (err) {
      // Alerts are informational: a disk failure costs a restart's memory of
      // edge state, never anything on the trading path.
      logger.error("Could not save alert rules", { path: this.filePath, error: (err as Error).message });
    }
  }
}
