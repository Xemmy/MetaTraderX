import { config } from "../config";

export interface SlippageCheckInput {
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
export function checkSlippage({ submittedPrice, currentBid, currentAsk, pipSize }: SlippageCheckInput): SlippageCheckResult {
  if (submittedPrice === undefined || currentBid === undefined || currentAsk === undefined || pipSize === undefined || pipSize <= 0) {
    return { allowed: true };
  }

  const currentMid = (currentBid + currentAsk) / 2;
  const deviationPips = Math.abs(submittedPrice - currentMid) / pipSize;
  if (deviationPips > config.risk.maxSlippagePips) {
    return {
      allowed: false,
      reason: `Order price deviates ${deviationPips.toFixed(1)} pips from the current broker price, exceeding the maximum allowed ${config.risk.maxSlippagePips} pips`,
    };
  }
  return { allowed: true };
}

/** Mirrors BridgeEA.mq5's PipSize()/SymbolInfo.pipSize exactly -- keep all three in sync if this formula ever changes. */
export function pipSizeFromDigits(point: number, digits: number): number {
  return digits === 3 || digits === 5 ? point * 10 : point;
}
