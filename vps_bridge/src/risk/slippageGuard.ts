import { config } from "../config";

export interface SlippageCheckInput {
  /**
   * The order's side. The app submits the ask for a BUY and the bid for a
   * SELL, so that is the quote it must be compared with; measuring against
   * the mid would charge every order half the spread as "drift" and reject
   * wide-spread symbols (BTC, indices) with no price movement at all.
   * Absent -> compare against the mid, as before.
   */
  side?: "BUY" | "SELL";
  /** The client's observed price at submit time (ExecuteOrderPayload.price), if it sent one. */
  submittedPrice?: number;
  /** The bridge's most recently cached tick for this account's symbol, if any -- and only if the symbol matches. */
  currentBid?: number;
  currentAsk?: number;
  /** Price size of one pip for this symbol, from the cached ACCOUNT_INFO symbol block. See pipSizeFromDigits. */
  pipSize?: number;
}

export interface SlippageCheckResult {
  allowed: boolean;
  reason?: string;
}

/**
 * Bridge Safety Rule (CLAUDE.md Phase 6): reject EXECUTE_ORDER if the
 * client's submitted price differs from the broker's current tick by more
 * than a configurable pip threshold. Fails open (allowed) whenever any of
 * the inputs needed to actually compare are missing -- no submitted price,
 * no live tick cached yet for this account/symbol, or no symbol metadata to
 * size a pip -- same "skip rather than guess" stance gridRiskGuard takes
 * with an unknown account balance.
 */
export function checkSlippage({ side, submittedPrice, currentBid, currentAsk, pipSize }: SlippageCheckInput): SlippageCheckResult {
  if (submittedPrice === undefined || currentBid === undefined || currentAsk === undefined || pipSize === undefined || pipSize <= 0) {
    return { allowed: true };
  }

  const reference = side === "BUY" ? currentAsk : side === "SELL" ? currentBid : (currentBid + currentAsk) / 2;
  const deviationPips = Math.abs(submittedPrice - reference) / pipSize;
  // A live spread wider than the configured cap is normal for that symbol
  // (BTC), not slippage: never tighter than the spread itself.
  const spreadPips = Math.max(0, currentAsk - currentBid) / pipSize;
  const allowedPips = Math.max(config.risk.maxSlippagePips, spreadPips);
  if (deviationPips > allowedPips) {
    return {
      allowed: false,
      reason: `Order price deviates ${deviationPips.toFixed(1)} pips from the current broker price, exceeding the maximum allowed ${allowedPips.toFixed(allowedPips === config.risk.maxSlippagePips ? 0 : 1)} pips`,
    };
  }
  return { allowed: true };
}

/** Mirrors BridgeEA.mq5's PipSize()/SymbolInfo.pipSize exactly -- keep all three in sync if this formula ever changes. */
export function pipSizeFromDigits(point: number, digits: number): number {
  return digits === 3 || digits === 5 ? point * 10 : point;
}
