import { config } from "../config";
import { createLogger } from "../logger";

const logger = createLogger("critical-event-notifier");

export type CriticalEventKind = "EMERGENCY_HALT" | "TERMINAL_DISCONNECTED" | "ALERT_RULE" | "PLAN_BREAK" | "TRADE_ZONE";

export interface CriticalEvent {
  kind: CriticalEventKind;
  accountId: string;
  message: string;
  /**
   * Overrides the default `accountId:kind` dedupe key. ALERT_RULE passes
   * one per rule: two different rules firing within the window are two
   * separate alerts, not a duplicate.
   */
  dedupeKey?: string;
}

export interface CriticalEventNotifierOptions {
  telegramBotToken?: string;
  telegramChatId?: string;
  discordWebhookUrl?: string;
  dedupeWindowMs?: number;
  requestTimeoutMs?: number;
}

/**
 * Fires the truly critical events -- the ones a trader needs to know about
 * even if their phone is off or the app isn't open. Deliberately narrow:
 * only EMERGENCY_HALT (the kill-switch actually tripping), a terminal
 * disconnecting, and the trader's own alert rules firing (ALERT_RULE, from
 * alerts/alertRuleStore.ts) -- not every risk-guard rejection, which happens
 * routinely during normal trading and would just be noise.
 *
 * Off by default -- a no-op unless TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID or
 * DISCORD_WEBHOOK_URL is configured. A send failure is logged and swallowed:
 * a notification channel being unreachable must never affect trading logic,
 * the same fail-open stance every risk guard in this codebase already takes
 * on its own inputs.
 *
 * Takes its channel config as constructor options (defaulting to the shared
 * `config.criticalEventNotifier.*`), the same pattern AnthropicProvider/
 * OpenAiCompatibleProvider already use -- keeps it testable without env-var
 * gymnastics, since config.ts computes its values once at import time.
 */
export class CriticalEventNotifier {
  private readonly options: Required<CriticalEventNotifierOptions>;
  private readonly lastFiredAt = new Map<string, number>();
  private readonly inFlight = new Set<string>();

  constructor(options: CriticalEventNotifierOptions = {}) {
    this.options = {
      telegramBotToken: options.telegramBotToken ?? config.criticalEventNotifier.telegramBotToken ?? "",
      telegramChatId: options.telegramChatId ?? config.criticalEventNotifier.telegramChatId ?? "",
      discordWebhookUrl: options.discordWebhookUrl ?? config.criticalEventNotifier.discordWebhookUrl ?? "",
      dedupeWindowMs: options.dedupeWindowMs ?? config.criticalEventNotifier.dedupeWindowMs,
      requestTimeoutMs: options.requestTimeoutMs ?? config.criticalEventNotifier.requestTimeoutMs,
    };
  }

  async notify(event: CriticalEvent): Promise<void> {
    const dedupeKey = event.dedupeKey ?? `${event.accountId}:${event.kind}`;
    const now = Date.now();
    const last = this.lastFiredAt.get(dedupeKey);
    if (last !== undefined && now - last < this.options.dedupeWindowMs) {
      logger.debug("Suppressed duplicate critical event within dedupe window", { kind: event.kind, accountId: event.accountId });
      return;
    }
    // A send already in flight for this key counts as a duplicate, but the
    // dedupe time is only recorded after a send SUCCEEDS, so a failed halt
    // alert is retried on the next event instead of being suppressed.
    if (this.inFlight.has(dedupeKey)) return;

    const sends: Promise<void>[] = [];
    if (this.options.telegramBotToken && this.options.telegramChatId) {
      sends.push(this.sendTelegram(event));
    }
    if (this.options.discordWebhookUrl) {
      sends.push(this.sendDiscord(event));
    }
    if (sends.length === 0) return; // no channel configured -- a no-op, by design

    this.inFlight.add(dedupeKey);
    let results: PromiseSettledResult<void>[];
    try {
      results = await Promise.allSettled(sends);
    } finally {
      this.inFlight.delete(dedupeKey);
    }
    if (results.some((r) => r.status === "fulfilled")) this.lastFiredAt.set(dedupeKey, now);
    for (const result of results) {
      if (result.status === "rejected") {
        logger.warn("Critical event notification failed", { kind: event.kind, accountId: event.accountId, error: String(result.reason) });
      }
    }
  }

  private async sendTelegram(event: CriticalEvent): Promise<void> {
    const url = `https://api.telegram.org/bot${this.options.telegramBotToken}/sendMessage`;
    const response = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chat_id: this.options.telegramChatId, text: event.message }),
      signal: AbortSignal.timeout(this.options.requestTimeoutMs),
    });
    if (!response.ok) {
      throw new Error(`Telegram API returned ${response.status}`);
    }
  }

  private async sendDiscord(event: CriticalEvent): Promise<void> {
    const response = await fetch(this.options.discordWebhookUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ content: event.message }),
      signal: AbortSignal.timeout(this.options.requestTimeoutMs),
    });
    if (!response.ok) {
      throw new Error(`Discord webhook returned ${response.status}`);
    }
  }

  /** Test-only: clears the dedupe ledger. */
  clear(): void {
    this.lastFiredAt.clear();
  }
}

export const criticalEventNotifier = new CriticalEventNotifier();

/** Builds the EMERGENCY_HALT notification message -- kept pure/exported so its wording can be unit-tested without a real send. */
export function buildEmergencyHaltMessage(accountId: string, equity: number, drawdownPercent: number): string {
  return `MetaTraderX: EMERGENCY HALT on account ${accountId} -- equity ${equity.toFixed(2)}, drawdown ${drawdownPercent.toFixed(1)}%. Trading has been frozen by the kill-switch.`;
}

/** Builds the terminal-disconnected notification message. */
export function buildTerminalDisconnectedMessage(accountId: string): string {
  return `MetaTraderX: MT5 terminal for account ${accountId} disconnected from vps_bridge.`;
}

/**
 * Builds the trading-plan breach message: a position opened by hand in MT5
 * while the trader's own plan was refusing new entries. The bridge cannot
 * refuse a trade it never sees as a command, so it reports it.
 */
export function buildPlanBreakMessage(accountId: string, tickets: number[], lockReason: string): string {
  const what = tickets.length === 1 ? `Position #${tickets[0]} was` : `${tickets.length} positions were`;
  return `MetaTraderX plan: ${what} opened in MT5 on account ${accountId} while your trading plan was refusing new entries. ${lockReason}`;
}

/** Builds the alert-rule notification message from the rule's own text (alerts/alertEvaluator.ts's buildAlertMessage). */
export function buildAlertRuleMessage(alertText: string): string {
  return `MetaTraderX alert: ${alertText}`;
}
