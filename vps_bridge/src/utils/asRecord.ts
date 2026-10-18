/**
 * Narrows an off-the-wire `unknown` (an EA frame, a vendor API body) to a
 * plain record, or null if it isn't an object. Field-level types are still
 * checked at each use site -- this only gets callers past the object check
 * without repeating it.
 */
export function asRecord(value: unknown): Record<string, unknown> | null {
  return typeof value === "object" && value !== null ? (value as Record<string, unknown>) : null;
}
