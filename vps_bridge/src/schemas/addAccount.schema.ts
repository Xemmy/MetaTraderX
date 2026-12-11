/**
 * Add an MT5 account from the app (terminals/terminalProvisioner.ts). The
 * bridge clones its pre-configured portable template terminal into
 * TERMINALS_ROOT_DIR/<login>/, writes a one-shot `/config:` startup ini that
 * logs in and attaches BridgeEA, and launches it -- the same mechanism
 * mt5_ea/scripts/run-headless.ps1 uses, driven from the phone instead of RDP.
 *
 * Answered by the bridge itself, never forwarded to the EA (relay.ts's
 * forwardedToEa omits it): no EA exists for this account yet. Progress comes
 * back as TERMINAL_STATUS frames, ending in "running" once the new
 * terminal's EA sends its INIT handshake for this login, or "failed".
 *
 * Every string here ends up on a line of an ini file, so the patterns are an
 * injection guard, not a formatting nicety: a CR/LF in any of them would let
 * the payload write arbitrary extra ini keys (another [StartUp] Expert, a
 * different Login). That is why `password` forbids control characters rather
 * than being left free-form.
 */
export const addAccountSchema = {
  $id: "ADD_ACCOUNT",
  type: "object",
  additionalProperties: false,
  required: ["login", "server", "password", "preset"],
  properties: {
    // MT5 logins are numeric. Also the folder name under TERMINALS_ROOT_DIR,
    // so digits-only doubles as the path-traversal guard.
    login: { type: "string", pattern: "^[0-9]{1,20}$" },
    // Broker server name exactly as MT5's login dialog spells it, e.g.
    // "Exness-MT5Real8" or "FTMO-Demo" -- or the server's address as
    // host:port ("185.97.160.18:443"), which MT5's [Common] Server= also
    // takes and which needs no entry in the terminal's server list
    // (terminals/serverListDiscovery.ts). No ":" in a name, so the two
    // forms can't be confused.
    server: { type: "string", pattern: "^(?:[A-Za-z0-9 ._()-]{1,64}|[A-Za-z0-9.-]{1,64}:[0-9]{1,5})$" },
    // Never stored by the bridge, never logged: written once into the
    // startup ini, which is deleted after the terminal has read it. Any
    // later remembering is the terminal's own (its saved-accounts store in
    // the clone's folder); RESTART_TERMINAL can re-supply it if not.
    password: { type: "string", pattern: "^[^\\x00-\\x1F\\x7F]{1,64}$" },
    // One of mt5_ea/configs/*.set -- the same choice run-headless.ps1 offers.
    preset: { type: "string", enum: ["Standard_Account", "FTMO_Challenge"] },
    // Chart BridgeEA attaches to. Defaults to EURUSD / M15, same as
    // run-headless.ps1. Broker-native spelling ("XAUUSDm"), since the
    // terminal opens this chart before the bridge knows its Market Watch.
    // Deliberately not named `symbol`: that name opts a type into
    // symbolMapper.ts's canonical-to-broker resolution (via
    // validator.ts's typesWithTopLevelSymbol), which means nothing for an
    // account that has no Market Watch export yet.
    chartSymbol: { type: "string", pattern: "^[A-Za-z0-9._#-]{1,32}$" },
    chartPeriod: {
      type: "string",
      enum: ["M1", "M5", "M15", "M30", "H1", "H4", "D1", "W1", "MN1"],
    },
  },
} as const;
