import { afterEach, describe, expect, it } from "vitest";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { decodeLogBuffer, diagnoseLogLines, diagnoseTerminalLogs } from "../src/terminals/terminalLogDiagnosis";

describe("diagnoseLogLines", () => {
  it("reports a failed login", () => {
    expect(diagnoseLogLines(["Network\t'1': authorization failed"], [])).toMatch(/could not log in/);
    expect(diagnoseLogLines(["Network\t'1': invalid account"], [])).toMatch(/could not log in/);
  });

  it("reports a logged-in terminal with no EA as a symbol problem", () => {
    expect(diagnoseLogLines(["Network\t'1': authorized on Exness-MT5Trial16"], [])).toMatch(/never attached/);
  });

  it("reports a loaded EA that never handshook, even after a cancelled first init", () => {
    const journal = [
      "Network\t'1': authorized on Exness-MT5Trial16",
      "Experts\texpert BridgeEA (EURUSDm,M15) loaded successfully",
      "Experts\tinitializing of BridgeEA (EURUSDm,M15) failed with code 0 (execution canceled)",
      "Experts\texpert BridgeEA (EURUSDm,M15) removed",
      "Experts\texpert BridgeEA (EURUSDm,M15) loaded successfully",
    ];
    const msg = diagnoseLogLines(journal, []);
    expect(msg).toMatch(/logged in and BridgeEA loaded/);
    expect(msg).not.toMatch(/never attached/);
  });

  it("reports a terminal that loaded the EA but never attempted a login", () => {
    // The 20:36 Exness-MT5Trial16 Journal, verbatim apart from the paths.
    const journal = [
      "2026.10.22 20:36:07.762\tStartup\tsuccessfully initialized from start config \"C:\\x\\mtx-startup.ini\"",
      "2026.10.22 20:36:07.837\tTerminal\tMetaTrader 5 x64 build 6230 started for MetaQuotes Ltd.",
      "2026.10.22 20:36:07.839\tMCP\tbind error on 127.0.0.1:22346 [Only one usage of each socket address (protocol/network address/port) is normally permitted. (10048)]",
      "2026.10.22 20:36:16.667\tMQL5\t21 inputs read from expert 'BridgeEA' set file \"C:\\x\\Standard_Account.set\"",
      "2026.10.22 20:36:16.689\tExperts\texpert BridgeEA (EURUSD,M15) loaded successfully",
    ];
    expect(diagnoseLogLines(journal, [])).toMatch(/never logged in to the broker/);
  });

  it("reports a failed init when nothing loaded after it", () => {
    const journal = [
      "Experts\texpert BridgeEA (EURUSDm,M15) loaded successfully",
      "Experts\tinitializing of BridgeEA (EURUSDm,M15) failed with code 1",
    ];
    expect(diagnoseLogLines(journal, [])).toMatch(/failed to initialise \(initializing of BridgeEA/);
  });

  it("tells a blocked socket (4014) apart from a bridge that is down", () => {
    const line = "2026.10.23 06:21:37.961\tBridgeEA (XAUUSDm,M15)\tBridgeEA: SocketConnect to 127.0.0.1:5555 failed, err=4014 (check vps_bridge is running and 127.0.0.1 is in Allow WebRequest for listed URL)";
    const msg = diagnoseLogLines([], [line]);
    expect(msg).toMatch(/blocked the EA's connection/);
    expect(msg).toMatch(/Allow WebRequest for listed URL/);
    expect(msg).not.toMatch(/TCP_PORT/);
  });

  it("reports an EA socket failure", () => {
    expect(diagnoseLogLines([], ["BridgeEA: SocketConnect to 127.0.0.1:5555 failed, err=5272"])).toMatch(
      /could not reach vps_bridge/
    );
  });

  it("returns undefined for unrecognised logs", () => {
    expect(diagnoseLogLines(["something else"], [])).toBeUndefined();
  });
});

describe("decodeLogBuffer", () => {
  it("decodes UTF-16LE with and without a BOM, and UTF-8", () => {
    const text = "authorized on X";
    const utf16 = Buffer.from(text, "utf16le");
    expect(decodeLogBuffer(Buffer.concat([Buffer.from([0xff, 0xfe]), utf16]))).toBe(text);
    expect(decodeLogBuffer(utf16)).toBe(text);
    expect(decodeLogBuffer(Buffer.from(text, "utf8"))).toBe(text);
  });
});

describe("diagnoseTerminalLogs", () => {
  let dir: string | undefined;
  afterEach(() => {
    if (dir) fs.rmSync(dir, { recursive: true, force: true });
    dir = undefined;
  });

  it("reads the newest Journal log of a clone", () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-clone-"));
    fs.mkdirSync(path.join(dir, "logs"));
    fs.writeFileSync(
      path.join(dir, "logs", "20261022.log"),
      Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from("Network\t'1': invalid account\r\n", "utf16le")])
    );
    expect(diagnoseTerminalLogs(dir)).toMatch(/could not log in/);
  });

  it("returns undefined when the clone has no logs", () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-clone-"));
    expect(diagnoseTerminalLogs(dir)).toBeUndefined();
  });
});
