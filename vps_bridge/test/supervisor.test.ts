import { describe, expect, it } from "vitest";
import * as path from "path";
import { parseControlFile, defaultCommonFilesDir, decideCrashRestart } from "../src/supervisor";

/**
 * parseControlFile/defaultCommonFilesDir are the pure logic behind
 * BridgeSupervisor -- the actual process spawn/kill orchestration is
 * integration-level and deliberately not unit-tested here, same stance the
 * rest of this codebase takes toward not spinning up a real WsServer/socket
 * in tests (see wsServer.ts's own header comment on that convention).
 */
describe("parseControlFile", () => {
  it("parses a valid RESTART command", () => {
    const raw = JSON.stringify({ command: "RESTART", requestId: "123-456", requestedAt: 1700000000000 });
    expect(parseControlFile(raw)).toEqual({ command: "RESTART", requestId: "123-456", requestedAt: 1700000000000 });
  });

  it("parses a valid STOP command", () => {
    const raw = JSON.stringify({ command: "STOP", requestId: "abc", requestedAt: 1 });
    expect(parseControlFile(raw)?.command).toBe("STOP");
  });

  it("parses a valid START command", () => {
    const raw = JSON.stringify({ command: "START", requestId: "abc", requestedAt: 1 });
    expect(parseControlFile(raw)?.command).toBe("START");
  });

  it("rejects an unknown command value", () => {
    const raw = JSON.stringify({ command: "NUKE_ALL", requestId: "abc", requestedAt: 1 });
    expect(parseControlFile(raw)).toBeNull();
  });

  it("rejects a missing requestId", () => {
    const raw = JSON.stringify({ command: "RESTART", requestedAt: 1 });
    expect(parseControlFile(raw)).toBeNull();
  });

  it("rejects an empty requestId", () => {
    const raw = JSON.stringify({ command: "RESTART", requestId: "", requestedAt: 1 });
    expect(parseControlFile(raw)).toBeNull();
  });

  it("rejects a missing requestedAt", () => {
    const raw = JSON.stringify({ command: "RESTART", requestId: "abc" });
    expect(parseControlFile(raw)).toBeNull();
  });

  it("returns null on malformed JSON (a write caught mid-FileWrite on the EA side)", () => {
    expect(parseControlFile('{"command":"RESTART","requ')).toBeNull();
  });

  it("returns null on valid JSON that isn't an object", () => {
    expect(parseControlFile("42")).toBeNull();
    expect(parseControlFile("null")).toBeNull();
    expect(parseControlFile('"RESTART"')).toBeNull();
  });
});

describe("defaultCommonFilesDir", () => {
  it("builds the MetaTrader Common\\Files path under APPDATA when set", () => {
    const dir = defaultCommonFilesDir({ APPDATA: "C:\\Users\\trader\\AppData\\Roaming" } as NodeJS.ProcessEnv);
    expect(dir).toBe("C:\\Users\\trader\\AppData\\Roaming\\MetaQuotes\\Terminal\\Common\\Files");
  });

  it("falls back to a local ./data/bridge-control dir when APPDATA is unset", () => {
    const dir = defaultCommonFilesDir({} as NodeJS.ProcessEnv);
    expect(dir.endsWith(path.join("data", "bridge-control"))).toBe(true);
  });
});

describe("decideCrashRestart", () => {
  const MIN = 60_000;

  it("allows a first crash restart and records it", () => {
    expect(decideCrashRestart([], 1_000, 5, 10 * MIN)).toEqual({ restart: true, history: [1_000] });
  });

  it("refuses once the cap is reached inside the window, so a crash-on-boot cannot loop", () => {
    const history = [0, MIN, 2 * MIN, 3 * MIN, 4 * MIN];
    expect(decideCrashRestart(history, 5 * MIN, 5, 10 * MIN).restart).toBe(false);
  });

  it("forgets restarts older than the window", () => {
    const history = [0, MIN, 2 * MIN, 3 * MIN, 4 * MIN];
    const decision = decideCrashRestart(history, 12 * MIN, 5, 10 * MIN);
    expect(decision.restart).toBe(true);
    expect(decision.history).toEqual([3 * MIN, 4 * MIN, 12 * MIN]);
  });
});
