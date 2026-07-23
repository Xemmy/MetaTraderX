import Ajv, { type ErrorObject, type ValidateFunction } from "ajv";
import { envelopeSchema } from "./envelope.schema";
import { accountInfoSchema } from "./accountInfo.schema";
import { executeOrderSchema } from "./executeOrder.schema";
import { tradeUpdateSchema } from "./tradeUpdate.schema";
import { closePositionSchema } from "./closePosition.schema";
import { setGlobalBreakevenSchema } from "./setGlobalBreakeven.schema";
import { deployStrategyXSchema } from "./deployStrategyX.schema";
import type { MessageType } from "./types";

const ajv = new Ajv({ allErrors: true, strict: true });

const validateEnvelope = ajv.compile(envelopeSchema);

const payloadValidators: Record<MessageType, ValidateFunction> = {
  ACCOUNT_INFO: ajv.compile(accountInfoSchema),
  EXECUTE_ORDER: ajv.compile(executeOrderSchema),
  TRADE_UPDATE: ajv.compile(tradeUpdateSchema),
  CLOSE_POSITION: ajv.compile(closePositionSchema),
  SET_GLOBAL_BREAKEVEN: ajv.compile(setGlobalBreakevenSchema),
  DEPLOY_STRATEGY_X: ajv.compile(deployStrategyXSchema),
};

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
