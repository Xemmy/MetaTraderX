import Ajv, { type ErrorObject, type ValidateFunction } from "ajv";
import { envelopeSchema } from "./envelope.schema";
import { addAccountSchema } from "./addAccount.schema";
import { restartTerminalSchema } from "./restartTerminal.schema";
import { stopTerminalSchema } from "./stopTerminal.schema";
import { startTerminalSchema } from "./startTerminal.schema";
import { deleteTerminalSchema } from "./deleteTerminal.schema";
import { listManagedTerminalsSchema } from "./listManagedTerminals.schema";
import { accountInfoSchema } from "./accountInfo.schema";
import { executeOrderSchema } from "./executeOrder.schema";
import { tradeUpdateSchema } from "./tradeUpdate.schema";
import { closePositionSchema } from "./closePosition.schema";
import { setGlobalBreakevenSchema } from "./setGlobalBreakeven.schema";
import { setGlobalBreakevenTrailSchema } from "./setGlobalBreakevenTrail.schema";
import { deployStrategyXSchema } from "./deployStrategyX.schema";
import { deployMaxLotLadderSchema } from "./deployMaxLotLadder.schema";
import { deployStrategyZVwapSchema } from "./deployStrategyZVwap.schema";
import { deployStrategyNNightScalpSchema } from "./deployStrategyNNightScalp.schema";
import { deployStrategySSwingSchema } from "./deployStrategySSwing.schema";
import { stopStrategyDeploySchema } from "./stopStrategyDeploy.schema";
import { deployTradeZoneSchema } from "./deployTradeZone.schema";
import { pauseTradeZoneSchema } from "./pauseTradeZone.schema";
import { resumeTradeZoneSchema } from "./resumeTradeZone.schema";
import { removeTradeZoneSchema } from "./removeTradeZone.schema";
import { cancelPendingsSchema } from "./cancelPendings.schema";
import { cancelPendingOrderSchema } from "./cancelPendingOrder.schema";
import { modifyPendingOrderSchema } from "./modifyPendingOrder.schema";
import { closeAllSchema } from "./closeAll.schema";
import { nukeAllSchema } from "./nukeAll.schema";
import { reverseAllSchema } from "./reverseAll.schema";
import { panicBreakevenSchema } from "./panicBreakeven.schema";
import { setBasketTargetSchema } from "./setBasketTarget.schema";
import { setBasketEquityTrailSchema } from "./setBasketEquityTrail.schema";
import { setSymbolBreakevenCloseSchema } from "./setSymbolBreakevenClose.schema";
import { setSymbolBreakevenLockSchema } from "./setSymbolBreakevenLock.schema";
import { scaleOutSchema } from "./scaleOut.schema";
import { reducePositionSchema } from "./reducePosition.schema";
import { closePositionsSchema } from "./closePositions.schema";
import { rescueHedgeSchema } from "./rescueHedge.schema";
import { setEaConfigSchema } from "./setEaConfig.schema";
import { startProfitCycleSchema } from "./startProfitCycle.schema";
import { stopProfitCycleSchema } from "./stopProfitCycle.schema";
import { setTimeExitRuleSchema } from "./setTimeExitRule.schema";
import { modifySlTpSchema } from "./modifySlTp.schema";
import { setTpLadderSchema } from "./setTpLadder.schema";
import { modifyGridSchema } from "./modifyGrid.schema";
import { setRunnerIsolationSchema } from "./setRunnerIsolation.schema";
import { setGridRunModeSchema } from "./setGridRunMode.schema";
import { getRegimeSnapshotSchema } from "./getRegimeSnapshot.schema";
import { getStructureSnapshotSchema } from "./getStructureSnapshot.schema";
import { requestStructureAnalysisSchema } from "./requestStructureAnalysis.schema";
import { getAvailableSymbolsSchema } from "./getAvailableSymbols.schema";
import { resetZoneSchema } from "./resetZone.schema";
import { resetSafetyLockoutSchema } from "./resetSafetyLockout.schema";
import { resetDailyLossLimitSchema } from "./resetDailyLossLimit.schema";
import { restartBridgeSchema } from "./restartBridge.schema";
import { activateDormantGridSchema } from "./activateDormantGrid.schema";
import { enableAutoStrategySchema } from "./enableAutoStrategy.schema";
import { disableAutoStrategySchema } from "./disableAutoStrategy.schema";
import { subscribeSymbolsSchema } from "./subscribeSymbols.schema";
import { qAssistantSchema } from "./qAssistant.schema";
import { getNewsSchema } from "./getNews.schema";
import { getTradeHistorySchema } from "./getTradeHistory.schema";
import { getEquityHistorySchema } from "./getEquityHistory.schema";
import { setTradingPlanSchema } from "./setTradingPlan.schema";
import { pingSchema } from "./ping.schema";
import { syncAlertRulesSchema } from "./syncAlertRules.schema";
import type { MessageType } from "./types";

// strictRequired disabled: it flags modifySlTpSchema's `not: { required:
// [...] }` mutual-exclusion check as an error, since it can't see the
// `properties` declared as a sibling of `not` rather than nested inside
// it -- that's a valid JSON Schema pattern, so silence just this one
// pedantic check rather than restructuring the schema around it. Every
// other strict-mode check (unknown keywords, unevaluated properties,
// etc.) stays on.
const ajv = new Ajv({ allErrors: true, strict: true, strictRequired: false });

const validateEnvelope = ajv.compile(envelopeSchema);

const payloadValidators: Record<MessageType, ValidateFunction> = {
  ACCOUNT_INFO: ajv.compile(accountInfoSchema),
  EXECUTE_ORDER: ajv.compile(executeOrderSchema),
  TRADE_UPDATE: ajv.compile(tradeUpdateSchema),
  CLOSE_POSITION: ajv.compile(closePositionSchema),
  SET_GLOBAL_BREAKEVEN: ajv.compile(setGlobalBreakevenSchema),
  SET_GLOBAL_BREAKEVEN_TRAIL: ajv.compile(setGlobalBreakevenTrailSchema),
  DEPLOY_STRATEGY_X: ajv.compile(deployStrategyXSchema),
  DEPLOY_MAX_LOT_LADDER: ajv.compile(deployMaxLotLadderSchema),
  DEPLOY_STRATEGY_Z_VWAP: ajv.compile(deployStrategyZVwapSchema),
  DEPLOY_STRATEGY_N_NIGHT_SCALP: ajv.compile(deployStrategyNNightScalpSchema),
  DEPLOY_STRATEGY_S_SWING: ajv.compile(deployStrategySSwingSchema),
  STOP_STRATEGY_DEPLOY: ajv.compile(stopStrategyDeploySchema),
  DEPLOY_TRADE_ZONE: ajv.compile(deployTradeZoneSchema),
  PAUSE_TRADE_ZONE: ajv.compile(pauseTradeZoneSchema),
  RESUME_TRADE_ZONE: ajv.compile(resumeTradeZoneSchema),
  REMOVE_TRADE_ZONE: ajv.compile(removeTradeZoneSchema),
  CANCEL_PENDINGS: ajv.compile(cancelPendingsSchema),
  CANCEL_PENDING_ORDER: ajv.compile(cancelPendingOrderSchema),
  MODIFY_PENDING_ORDER: ajv.compile(modifyPendingOrderSchema),
  CLOSE_ALL: ajv.compile(closeAllSchema),
  NUKE_ALL: ajv.compile(nukeAllSchema),
  REVERSE_ALL: ajv.compile(reverseAllSchema),
  PANIC_BREAKEVEN: ajv.compile(panicBreakevenSchema),
  SET_BASKET_TARGET: ajv.compile(setBasketTargetSchema),
  SET_BASKET_EQUITY_TRAIL: ajv.compile(setBasketEquityTrailSchema),
  SET_SYMBOL_BREAKEVEN_CLOSE: ajv.compile(setSymbolBreakevenCloseSchema),
  SET_SYMBOL_BREAKEVEN_LOCK: ajv.compile(setSymbolBreakevenLockSchema),
  SCALE_OUT: ajv.compile(scaleOutSchema),
  REDUCE_POSITION: ajv.compile(reducePositionSchema),
  CLOSE_POSITIONS: ajv.compile(closePositionsSchema),
  RESCUE_HEDGE: ajv.compile(rescueHedgeSchema),
  SET_EA_CONFIG: ajv.compile(setEaConfigSchema),
  START_PROFIT_CYCLE: ajv.compile(startProfitCycleSchema),
  STOP_PROFIT_CYCLE: ajv.compile(stopProfitCycleSchema),
  SET_TIME_EXIT_RULE: ajv.compile(setTimeExitRuleSchema),
  MODIFY_SL_TP: ajv.compile(modifySlTpSchema),
  SET_TP_LADDER: ajv.compile(setTpLadderSchema),
  MODIFY_GRID: ajv.compile(modifyGridSchema),
  SET_RUNNER_ISOLATION: ajv.compile(setRunnerIsolationSchema),
  SET_GRID_RUN_MODE: ajv.compile(setGridRunModeSchema),
  GET_REGIME_SNAPSHOT: ajv.compile(getRegimeSnapshotSchema),
  GET_STRUCTURE_SNAPSHOT: ajv.compile(getStructureSnapshotSchema),
  REQUEST_STRUCTURE_ANALYSIS: ajv.compile(requestStructureAnalysisSchema),
  GET_AVAILABLE_SYMBOLS: ajv.compile(getAvailableSymbolsSchema),
  RESET_ZONE: ajv.compile(resetZoneSchema),
  RESET_SAFETY_LOCKOUT: ajv.compile(resetSafetyLockoutSchema),
  RESET_DAILY_LOSS_LIMIT: ajv.compile(resetDailyLossLimitSchema),
  RESTART_BRIDGE: ajv.compile(restartBridgeSchema),
  ACTIVATE_DORMANT_GRID: ajv.compile(activateDormantGridSchema),
  ENABLE_AUTO_STRATEGY: ajv.compile(enableAutoStrategySchema),
  DISABLE_AUTO_STRATEGY: ajv.compile(disableAutoStrategySchema),
  SUBSCRIBE_SYMBOLS: ajv.compile(subscribeSymbolsSchema),
  Q_ASSISTANT: ajv.compile(qAssistantSchema),
  GET_NEWS: ajv.compile(getNewsSchema),
  GET_TRADE_HISTORY: ajv.compile(getTradeHistorySchema),
  GET_EQUITY_HISTORY: ajv.compile(getEquityHistorySchema),
  SET_TRADING_PLAN: ajv.compile(setTradingPlanSchema),
  ADD_ACCOUNT: ajv.compile(addAccountSchema),
  RESTART_TERMINAL: ajv.compile(restartTerminalSchema),
  STOP_TERMINAL: ajv.compile(stopTerminalSchema),
  START_TERMINAL: ajv.compile(startTerminalSchema),
  DELETE_TERMINAL: ajv.compile(deleteTerminalSchema),
  LIST_MANAGED_TERMINALS: ajv.compile(listManagedTerminalsSchema),
  PING: ajv.compile(pingSchema),
  SYNC_ALERT_RULES: ajv.compile(syncAlertRulesSchema),
};

/**
 * Every message type that declares a top-level `symbol` in its payload
 * schema, read back off the compiled validators rather than maintained by
 * hand -- so a schema added with a `symbol` shows up here the moment it is
 * registered, with nothing to remember to update.
 *
 * Exists for utils/symbolMapper.ts's SYMBOL_BEARING_TYPES, whose omissions
 * are otherwise invisible: the command validates, the bridge ACKs
 * `delivered: true`, and on a suffixed-symbol broker the EA matches nothing.
 * test/symbolMapper.test.ts asserts the two agree.
 */
export function typesWithTopLevelSymbol(): MessageType[] {
  return (Object.keys(payloadValidators) as MessageType[]).filter((type) => {
    const schema = payloadValidators[type].schema;
    if (typeof schema !== "object" || schema === null) return false;
    const properties = (schema as { properties?: Record<string, unknown> }).properties;
    return typeof properties === "object" && properties !== null && "symbol" in properties;
  });
}

export interface ValidationResult {
  valid: boolean;
  errors?: string[];
}

export function validateEnvelopeShape(data: unknown): ValidationResult {
  const valid = validateEnvelope(data);
  return valid ? { valid: true } : { valid: false, errors: formatErrors(validateEnvelope.errors) };
}

export function validatePayloadForType(type: MessageType, payload: unknown): ValidationResult {
  const validator = payloadValidators[type];
  const valid = validator(payload);
  return valid ? { valid: true } : { valid: false, errors: formatErrors(validator.errors) };
}

function formatErrors(errors: ErrorObject[] | null | undefined): string[] {
  return (errors ?? []).map((e) => `${e.instancePath || "/"} ${e.message ?? "invalid"}`);
}
