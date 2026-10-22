/**
 * "Which accounts is this bridge running terminals for, and in what state?"
 * Answered by the bridge with a MANAGED_TERMINALS reply out of
 * terminals/terminalProvisioner.ts's registry -- never forwarded to the EA
 * (relay.ts's forwardedToEa omits it). No fields, same shape as GET_NEWS:
 * the list is bridge-wide, not per account.
 *
 * Also how the app learns whether provisioning is set up at all
 * (`available`), so it can hide "Add account" on a bridge with no template
 * terminal rather than offer a button that can only fail.
 */
export const listManagedTerminalsSchema = {
  $id: "LIST_MANAGED_TERMINALS",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
