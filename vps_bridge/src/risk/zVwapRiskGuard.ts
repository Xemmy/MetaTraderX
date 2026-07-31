import { config } from "../config";

export interface ZVwapRiskCheckResult {
  allowed: boolean;
  reason?: string;
}

/**
 * High-Frequency Risk Guard for DEPLOY_STRATEGY_Z_VWAP: tracks consecutive
 * realized losses per account for this specific strategy and blocks further
 * deploys once `config.risk.maxZVwapConsecutiveLosses` is reached, until
 * midnight server time (the block resets the instant the server's calendar
 * date rolls over, same "server time" as the feature spec, not UTC).
 *
 * A TRADE_UPDATE CLOSED event only ever counts toward this tracker if its
 * `orderId` was previously registered via `registerDeploy` -- the wire
 * protocol has no strategy tag on a closed trade, so the bridge remembers
 * which deployIds belong to this strategy at DEPLOY_STRATEGY_Z_VWAP accept
 * time (see wsServer.ts) and correlates later closes back through that.
 * Purely in-memory, same as DailyRealizedLossTracker (gridRiskGuard.ts) --
 * a bridge restart resets both the registry and the loss streak, failing
 * open on a cold start like every other guard here.
 */
export class ZVwapConsecutiveLossGuard {
  private readonly accountByDeployId = new Map<string, string>();
  private readonly stateByAccount = new Map<string, { consecutiveLosses: number; blockedDate: string | null }>();

  /** Called once a DEPLOY_STRATEGY_Z_VWAP has passed every other check and is about to be forwarded to the EA. */
  registerDeploy(deployId: string, accountId: string): void {
    this.accountByDeployId.set(deployId, accountId);
  }

  /** Called on every TRADE_UPDATE CLOSED; no-ops for an orderId that isn't a registered Z-VWAP deploy. */
  recordTradeClosed(orderId: string, netProfit: number): void {
    const accountId = this.accountByDeployId.get(orderId);
    if (!accountId) return;

    const state = this.stateFor(accountId);
    if (netProfit < 0) {
      state.consecutiveLosses += 1;
      if (state.consecutiveLosses >= config.risk.maxZVwapConsecutiveLosses) {
        state.blockedDate = currentServerDate();
      }
    } else {
      state.consecutiveLosses = 0;
    }
  }

  checkAllowed(accountId: string): ZVwapRiskCheckResult {
    const state = this.stateByAccount.get(accountId);
    if (!state?.blockedDate) {
      return { allowed: true };
    }
    if (state.blockedDate !== currentServerDate()) {
      // Server date has rolled over since the block was set -- resets at
      // midnight server time, per the feature spec.
      state.blockedDate = null;
      state.consecutiveLosses = 0;
      return { allowed: true };
    }
    return {
      allowed: false,
      reason:
        `STRATEGY_Z_VWAP blocked: ${state.consecutiveLosses} consecutive losses today ` +
        `(limit ${config.risk.maxZVwapConsecutiveLosses}) -- resets at midnight server time`,
    };
  }

  private stateFor(accountId: string): { consecutiveLosses: number; blockedDate: string | null } {
    let state = this.stateByAccount.get(accountId);
    if (!state) {
      state = { consecutiveLosses: 0, blockedDate: null };
      this.stateByAccount.set(accountId, state);
    }
    return state;
  }
}

/** Server's own local calendar date as YYYY-MM-DD -- deliberately the process's local time zone, not UTC, to match "midnight server time". */
function currentServerDate(): string {
  const now = new Date();
  const year = now.getFullYear();
  const month = String(now.getMonth() + 1).padStart(2, "0");
  const day = String(now.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}
