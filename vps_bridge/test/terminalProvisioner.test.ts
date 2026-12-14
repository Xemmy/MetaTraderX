import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  encodeIni,
  hasWebRequestAllowList,
  mergeCommonIniExperts,
  loginOfAccountId,
  ProvisioningError,
  pruneDefaultChartProfile,
  renderStartupIni,
  serverListHint,
  TerminalProvisioner,
  terminalSpawnOptions,
  type TerminalProcessOps,
} from "../src/terminals/terminalProvisioner";
import type { ManagedTerminalPayload } from "../src/schemas/types";
import { readFileVersion } from "../src/terminals/peVersion";
import { fakeExe } from "./helpers/fakePe";

/**
 * Real filesystem (a temp dir) with fake process handling: nothing is ever
 * spawned. `running` stands in for the OS process table, keyed by
 * executable path, which is exactly what the real findPids matches on.
 */
class FakeOps implements TerminalProcessOps {
  readonly launches: { exePath: string; args: string[]; cwd: string; iniAtLaunch: string }[] = [];
  readonly killed: number[] = [];
  readonly running = new Map<string, number>();
  /** Left out by default, like the bridge off Windows: nothing is known about administrator rights. */
  isElevated?: () => Promise<boolean | undefined>;
  private nextPid = 1000;
  private readonly exitCallbacks = new Map<number, (code: number | null) => void>();

  launch(exePath: string, args: string[], cwd: string) {
    const iniPath = path.join(cwd, "mtx-startup.ini");
    const iniAtLaunch = fs.existsSync(iniPath) ? decodeIni(fs.readFileSync(iniPath)) : "";
    this.launches.push({ exePath, args, cwd, iniAtLaunch });
    const pid = this.nextPid++;
    this.running.set(exePath, pid);
    return {
      pid,
      onExit: (cb: (code: number | null) => void) => {
        this.exitCallbacks.set(pid, cb);
      },
    };
  }

  async findPids(exePath: string): Promise<number[]> {
    const pid = this.running.get(exePath);
    return pid === undefined ? [] : [pid];
  }

  kill(pid: number): void {
    this.killed.push(pid);
    for (const [exe, p] of this.running) if (p === pid) this.running.delete(exe);
    this.exitCallbacks.get(pid)?.(1);
  }
}

function decodeIni(buffer: Buffer): string {
  expect([...buffer.subarray(0, 2)]).toEqual([0xff, 0xfe]);
  return buffer.subarray(2).toString("utf16le");
}

const add = {
  login: "25049779",
  server: "Exness-MT5Real8",
  password: "s3cret!Pass",
  preset: "Standard_Account" as const,
};

describe("TerminalProvisioner", () => {
  let root: string;
  let template: string;
  let ops: FakeOps;
  let connected: string[];
  let statuses: ManagedTerminalPayload[];

  const make = (overrides: Partial<ConstructorParameters<typeof TerminalProvisioner>[0]> = {}) => {
    const provisioner = new TerminalProvisioner({
      templateDir: template,
      rootDir: path.join(root, "terminals"),
      presetsDir: path.join(root, "configs"),
      registryPath: path.join(root, "data", "terminals.json"),
      maxTerminals: 3,
      loginTimeoutMs: 60_000,
      iniDeleteAfterMs: 20_000,
      platform: "win32",
      ops,
      connectedAccounts: () => connected,
      ...overrides,
    });
    provisioner.onStatus((s) => statuses.push(s));
    return provisioner;
  };

  const terminalDir = (login: string) => path.join(root, "terminals", login);
  const iniPath = (login: string) => path.join(terminalDir(login), "mtx-startup.ini");

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-prov-"));
    template = path.join(root, "template");
    fs.mkdirSync(path.join(template, "MQL5", "Experts"), { recursive: true });
    fs.writeFileSync(path.join(template, "terminal64.exe"), "exe");
    fs.writeFileSync(path.join(template, "MQL5", "Experts", "BridgeEA.ex5"), "ea");
    fs.mkdirSync(path.join(root, "configs"));
    fs.writeFileSync(path.join(root, "configs", "Standard_Account.set"), "InpMaxLotCap=30");
    fs.writeFileSync(path.join(root, "configs", "FTMO_Challenge.set"), "InpMaxLotCap=5");
    ops = new FakeOps();
    connected = [];
    statuses = [];
  });

  afterEach(() => {
    vi.useRealTimers();
    // A test that failed mid-way must not leave its fs spy for the next one.
    vi.restoreAllMocks();
    fs.rmSync(root, { recursive: true, force: true });
  });

  describe("availability", () => {
    it("is unavailable off Windows", () => {
      const p = make({ platform: "linux" });
      expect(p.availability().available).toBe(false);
      expect(p.list().available).toBe(false);
    });

    it("is unavailable without a template dir", () => {
      expect(make({ templateDir: undefined }).availability().available).toBe(false);
    });

    it("is unavailable when the template has no terminal64.exe", () => {
      fs.rmSync(path.join(template, "terminal64.exe"));
      expect(make().availability().available).toBe(false);
    });

    it("is unavailable when no BridgeEA.ex5 exists anywhere", () => {
      fs.rmSync(path.join(template, "MQL5", "Experts", "BridgeEA.ex5"));
      const p = make({ eaDir: path.join(root, "ea") });
      expect(p.availability().available).toBe(false);
      expect(p.availability().reason).toContain("BridgeEA.ex5");
    });

    it("refuses ADD_ACCOUNT with PROVISIONING_UNAVAILABLE", async () => {
      await expect(make({ platform: "linux" }).addAccount(add)).rejects.toMatchObject({
        code: "PROVISIONING_UNAVAILABLE",
      });
      expect(ops.launches).toHaveLength(0);
    });
  });

  describe("addAccount", () => {
    it("clones the template, writes the startup ini, and launches the clone portable", async () => {
      const p = make();
      await p.addAccount(add);

      expect(fs.existsSync(path.join(terminalDir(add.login), "MQL5", "Experts", "BridgeEA.ex5"))).toBe(true);
      expect(fs.readFileSync(path.join(terminalDir(add.login), "MQL5", "Presets", "Standard_Account.set"), "utf8")).toBe(
        "InpMaxLotCap=30"
      );
      expect(ops.launches).toHaveLength(1);
      const launch = ops.launches[0];
      expect(launch.exePath).toBe(path.join(terminalDir(add.login), "terminal64.exe"));
      expect(launch.args).toEqual(["/portable", `/config:"${iniPath(add.login)}"`]);
      expect(launch.iniAtLaunch).toContain("Login=25049779\r\nPassword=s3cret!Pass\r\nServer=Exness-MT5Real8");
      expect(launch.iniAtLaunch).toContain("Expert=BridgeEA\r\nExpertParameters=Standard_Account.set");
      expect(launch.iniAtLaunch).toContain("Symbol=EURUSD\r\nPeriod=M15");
      expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "starting" });
    });

    it("installs the freshly built EA into the clone, and refreshes it on restart", async () => {
      const eaDir = path.join(root, "ea");
      fs.mkdirSync(eaDir);
      fs.writeFileSync(path.join(eaDir, "BridgeEA.ex5"), "new-ea");
      const p = make({ eaDir });
      const installed = path.join(terminalDir(add.login), "MQL5", "Experts", "BridgeEA.ex5");
      await p.addAccount(add);
      expect(fs.readFileSync(installed, "utf8")).toBe("new-ea");

      fs.writeFileSync(path.join(eaDir, "BridgeEA.ex5"), "newer-ea");
      await p.restart(add.login);
      expect(fs.readFileSync(installed, "utf8")).toBe("newer-ea");
    });

    it("pre-sets Algo Trading in the clone's common.ini, keeping other keys and never composing the allow-list", async () => {
      const tpl = template;
      fs.mkdirSync(path.join(tpl, "config"), { recursive: true });
      fs.writeFileSync(
        path.join(tpl, "config", "common.ini"),
        encodeIni("[Common]\r\nLogin=1\r\n[Experts]\r\nEnabled=0\r\nAccount=1\r\nWebRequestUrl=C426976CD3F5AA92CE74980072BF98E02D8F966CD0F2\r\n[Other]\r\nA=b\r\n")
      );
      await make().addAccount(add);
      const raw = fs.readFileSync(path.join(terminalDir(add.login), "config", "common.ini"));
      expect([raw[0], raw[1]]).toEqual([0xff, 0xfe]);
      const text = raw.subarray(2).toString("utf16le");
      expect(text).toContain("Enabled=1");
      expect(text).toContain("AllowLiveTrading=1");
      expect(text).toContain("WebRequest=1");
      expect(text).toContain("Account=0");
      expect(text).toContain("Profile=0");
      // MT5's own encoded allow-list is carried through untouched -- appending to it would corrupt it.
      expect(text).toContain("WebRequestUrl=C426976CD3F5AA92CE74980072BF98E02D8F966CD0F2\r\n");
      expect(text).not.toContain("127.0.0.1");
      expect(text).toContain("[Common]\r\nLogin=1");
      expect(text).toContain("[Other]\r\nA=b");
    });

    it("leaves common.ini alone when autoConfigureExperts is off", async () => {
      await make({ autoConfigureExperts: false }).addAccount(add);
      expect(fs.existsSync(path.join(terminalDir(add.login), "config", "common.ini"))).toBe(false);
    });

    it("never writes the password into the registry", async () => {
      await make().addAccount(add);
      const registry = fs.readFileSync(path.join(root, "data", "terminals.json"), "utf8");
      expect(registry).toContain(add.login);
      expect(registry).not.toContain(add.password);
    });

    it("never puts the password on a status payload", async () => {
      const p = make();
      await p.addAccount(add);
      expect(JSON.stringify(statuses)).not.toContain(add.password);
      expect(JSON.stringify(p.list())).not.toContain(add.password);
    });

    it("leaves run-time data (price history, logs, tester) out of the clone", async () => {
      for (const dir of ["Bases/MetaQuotes-Demo/history/EURUSD", "logs", "tester/cache", "MQL5/Logs", "config"]) {
        fs.mkdirSync(path.join(template, dir), { recursive: true });
        fs.writeFileSync(path.join(template, dir, "data.bin"), "x");
      }
      await make().addAccount(add);
      const clone = terminalDir(add.login);
      expect(fs.existsSync(path.join(clone, "Bases"))).toBe(false);
      expect(fs.existsSync(path.join(clone, "logs"))).toBe(false);
      expect(fs.existsSync(path.join(clone, "tester"))).toBe(false);
      expect(fs.existsSync(path.join(clone, "MQL5", "Logs"))).toBe(false);
      expect(fs.existsSync(path.join(clone, "config", "data.bin"))).toBe(true);
      expect(fs.existsSync(path.join(clone, "MQL5", "Experts", "BridgeEA.ex5"))).toBe(true);
    });

    it("reports each step to the app, in order, and drops the step once it is running", async () => {
      const p = make();
      await p.addAccount(add);
      const stages = statuses.map((s) => s.stage).filter((stage, i, all) => stage !== all[i - 1]);
      expect(stages).toEqual(["cloning", "configuring", "launching", "logging_in"]);
      expect(statuses.every((s) => s.state === "starting")).toBe(true);
      expect(statuses.find((s) => s.stage === "cloning")?.progress).toBe(0);
      expect(statuses.filter((s) => s.stage === "cloning").at(-1)?.progress).toBe(100);
      expect(statuses.filter((s) => s.stage !== "cloning").every((s) => s.progress === undefined)).toBe(true);

      connected = [add.login];
      p.handleEaConnected(add.login);
      expect(statuses.at(-1)).toMatchObject({ state: "running" });
      expect(statuses.at(-1)?.stage).toBeUndefined();
    });

    it("a locked template file fails the add cleanly, leaves no half-clone, and the retry re-clones", async () => {
      const realCopy = fs.promises.copyFile.bind(fs.promises);
      const spy = vi.spyOn(fs.promises, "copyFile").mockImplementation(async (src, dest, mode) => {
        if (String(src).endsWith("BridgeEA.ex5")) {
          throw Object.assign(new Error("EBUSY: resource busy or locked, copyfile"), { code: "EBUSY" });
        }
        return realCopy(src, dest, mode);
      });
      const p = make();
      await expect(p.addAccount(add)).rejects.toMatchObject({ code: "PROVISIONING_FAILED", message: expect.stringMatching(/locked/) });
      expect(fs.existsSync(terminalDir(add.login))).toBe(false);
      expect(fs.existsSync(`${terminalDir(add.login)}.partial`)).toBe(false);
      expect(p.list().terminals).toHaveLength(0);
      expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "failed" });
      expect(statuses.at(-1)?.lastError).toMatch(/locked/);
      expect(ops.launches).toHaveLength(0);

      spy.mockRestore();
      await p.addAccount(add);
      expect(fs.existsSync(path.join(terminalDir(add.login), "MQL5", "Experts", "BridgeEA.ex5"))).toBe(true);
      expect(ops.launches).toHaveLength(1);
    });

    it("clears the leftovers of an earlier failed clone before copying again", async () => {
      fs.mkdirSync(terminalDir(add.login), { recursive: true });
      fs.writeFileSync(path.join(terminalDir(add.login), "junk.txt"), "x");
      fs.mkdirSync(`${terminalDir(add.login)}.partial`, { recursive: true });
      fs.writeFileSync(path.join(`${terminalDir(add.login)}.partial`, "junk.txt"), "x");
      await make().addAccount(add);
      expect(fs.existsSync(path.join(terminalDir(add.login), "junk.txt"))).toBe(false);
      expect(fs.existsSync(`${terminalDir(add.login)}.partial`)).toBe(false);
      expect(fs.existsSync(path.join(terminalDir(add.login), "terminal64.exe"))).toBe(true);
    });

    it("attaches a second add of an already-managed account without launching again", async () => {
      const p = make();
      await expect(p.addAccount(add)).resolves.toBe("started");
      await expect(p.addAccount(add)).resolves.toBe("attached");
      expect(ops.launches).toHaveLength(1);
    });

    it("refuses an already-managed login given with a different server", async () => {
      const p = make();
      await p.addAccount(add);
      await expect(p.addAccount({ ...add, server: "Other-Server" })).rejects.toMatchObject({
        code: "ACCOUNT_ALREADY_MANAGED",
      });
      expect(ops.launches).toHaveLength(1);
    });

    it("attaches to a login whose EA is already connected from an unmanaged terminal", async () => {
      connected = [`${add.login}:XGrid`];
      await expect(make().addAccount(add)).resolves.toBe("attached");
      expect(ops.launches).toHaveLength(0);
    });

    it("refuses once MAX_MANAGED_TERMINALS is reached", async () => {
      const p = make({ maxTerminals: 1 });
      await p.addAccount(add);
      await expect(p.addAccount({ ...add, login: "111" })).rejects.toMatchObject({ code: "TERMINAL_LIMIT_REACHED" });
    });

    it("attaches a second add of the same login while the first is in flight", async () => {
      const p = make();
      const first = p.addAccount(add);
      await expect(p.addAccount(add)).resolves.toBe("attached");
      await expect(first).resolves.toBe("started");
      expect(ops.launches).toHaveLength(1);
    });

    it("forgets the account again when the launch itself throws", async () => {
      ops.launch = () => {
        throw new Error("spawn ENOENT");
      };
      const p = make();
      await expect(p.addAccount(add)).rejects.toBeInstanceOf(ProvisioningError);
      expect(p.list().terminals).toHaveLength(0);
      expect(fs.existsSync(iniPath(add.login))).toBe(false);
    });

    it("says how many managed accounts are powered off when the limit is reached", async () => {
      const p = make({ maxTerminals: 1 });
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      await p.standby(add.login);
      await expect(p.addAccount({ ...add, login: "111" })).rejects.toMatchObject({
        code: "TERMINAL_LIMIT_REACHED",
        message: expect.stringMatching(/1 of them powered off.*Delete one/),
      });
      p.stop();
    });

    describe("an account the bridge already manages", () => {
      const exe = () => path.join(terminalDir(add.login), "terminal64.exe");

      it("attaches without touching the terminal while it is running", async () => {
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        connected = [add.login];

        await expect(p.addAccount({ ...add, password: "other-pass" })).resolves.toBe("attached");

        expect(ops.launches).toHaveLength(1);
        expect(ops.killed).toHaveLength(0);
        expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "running" });
        p.stop();
      });

      it("starts a powered-off account again with the password and settings just entered", async () => {
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        await p.standby(add.login);

        await expect(
          p.addAccount({ ...add, password: "new-pass", preset: "FTMO_Challenge", chartSymbol: "XAUUSDm", chartPeriod: "H1" })
        ).resolves.toBe("started");

        expect(ops.launches).toHaveLength(2);
        const ini = ops.launches[1].iniAtLaunch;
        expect(ini).toContain("Login=25049779\r\nPassword=new-pass\r\nServer=Exness-MT5Real8");
        expect(ini).toContain("ExpertParameters=FTMO_Challenge.set");
        expect(ini).toContain("Symbol=XAUUSDm");
        expect(ini).toContain("Period=H1");
        expect(p.isStandby(add.login)).toBe(false);
        expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "starting", preset: "FTMO_Challenge" });
        // ...and those settings are what a bridge restart relaunches with.
        const reloaded = make();
        reloaded.load();
        expect(reloaded.list().terminals[0]).toMatchObject({ preset: "FTMO_Challenge" });
        expect(reloaded.isStandby(add.login)).toBe(false);
        p.stop();
      });

      it("starts a managed account whose MetaTrader 5 is no longer running", async () => {
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        p.handleEaDisconnected(add.login);
        ops.running.delete(exe()); // MT5 crashed

        await expect(p.addAccount(add)).resolves.toBe("started");

        expect(ops.launches).toHaveLength(2);
        expect(ops.launches[1].iniAtLaunch).toContain("Password=s3cret!Pass");
        expect(ops.killed).toHaveLength(0);
        p.stop();
      });

      it("refuses, saying how, when MetaTrader 5 is open but its EA is not connected", async () => {
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        p.handleEaDisconnected(add.login); // the process is still up

        await expect(p.addAccount(add)).rejects.toMatchObject({
          code: "ACCOUNT_ALREADY_MANAGED",
          message: expect.stringMatching(/Restart with password/),
        });

        expect(ops.launches).toHaveLength(1);
        expect(ops.killed).toHaveLength(0);
        p.stop();
      });

      it("a re-add whose launch fails leaves a powered-off account exactly as it was", async () => {
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        await p.standby(add.login);
        fs.rmSync(path.join(root, "configs", "FTMO_Challenge.set"));

        await expect(p.addAccount({ ...add, preset: "FTMO_Challenge" })).rejects.toMatchObject({
          code: "PROVISIONING_FAILED",
        });

        expect(p.isStandby(add.login)).toBe(true);
        expect(p.list().terminals[0]).toMatchObject({ state: "stopped", standby: true, preset: "Standard_Account" });
        const reloaded = make();
        reloaded.load();
        expect(reloaded.isStandby(add.login)).toBe(true);
        p.stop();
      });
    });

    it("says MetaTrader 5 is missing instead of waiting out the login timeout", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      fs.rmSync(path.join(terminalDir(add.login), "terminal64.exe"));

      await expect(p.restart(add.login)).rejects.toMatchObject({
        code: "PROVISIONING_FAILED",
        message: expect.stringMatching(/MetaTrader 5 is missing/),
      });
      expect(ops.launches).toHaveLength(1);
      p.stop();
    });
  });

  describe("the EA's INIT completes the add", () => {
    it("goes running and deletes the startup ini immediately", async () => {
      const p = make();
      await p.addAccount(add);
      expect(fs.existsSync(iniPath(add.login))).toBe(true);

      p.handleEaConnected(add.login);

      expect(fs.existsSync(iniPath(add.login))).toBe(false);
      expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "running" });
      expect(p.list().terminals[0].state).toBe("running");
    });

    it("matches an instance-labelled account_id to its login", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(`${add.login}:Rescue`);
      expect(p.list().terminals[0].state).toBe("running");
    });

    it("ignores INIT from logins it doesn't manage", async () => {
      const p = make();
      p.handleEaConnected("999");
      expect(statuses).toHaveLength(0);
    });

    it("reports not_connected when the EA drops", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      p.handleEaDisconnected(add.login);
      expect(statuses.at(-1)).toMatchObject({ state: "not_connected" });
    });
  });

  describe("timers", () => {
    it("deletes the ini after iniDeleteAfterMs even with no EA connection", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      await vi.advanceTimersByTimeAsync(20_000);
      expect(fs.existsSync(iniPath(add.login))).toBe(false);
      p.stop();
    });

    it("a first-time add that never connects is killed, forgotten, and reported failed", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      const pid = ops.running.get(path.join(terminalDir(add.login), "terminal64.exe"));

      await vi.advanceTimersByTimeAsync(60_000);

      expect(ops.killed).toContain(pid);
      expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "failed" });
      expect(statuses.at(-1)?.lastError).toMatch(/password and server/);
      expect(p.list().terminals).toHaveLength(0);
      const registry = JSON.parse(fs.readFileSync(path.join(root, "data", "terminals.json"), "utf8"));
      expect(registry.terminals).toHaveLength(0);
      // ...and can simply be added again, reusing the clone.
      await p.addAccount(add);
      expect(ops.launches).toHaveLength(2);
      p.stop();
    });

    it("a failed add says no EA socket reached the bridge when none did", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      await vi.advanceTimersByTimeAsync(60_000);
      expect(statuses.at(-1)?.lastError).toMatch(/No EA socket reached the bridge/);
      p.stop();
    });

    describe("early failure from the terminal's Journal", () => {
      const stamp = (d: Date) => {
        const pad = (n: number, w = 2) => String(n).padStart(w, "0");
        return `${d.getFullYear()}.${pad(d.getMonth() + 1)}.${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}.${pad(d.getMilliseconds(), 3)}`;
      };
      const writeJournal = (login: string, lines: string[]) => {
        const dir = path.join(terminalDir(login), "logs");
        fs.mkdirSync(dir, { recursive: true });
        fs.writeFileSync(
          path.join(dir, "20261022.log"),
          Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(lines.join("\r\n") + "\r\n", "utf16le")])
        );
      };

      it("fails a rejected login at the next check, not after the full timeout", async () => {
        vi.useFakeTimers();
        const p = make();
        await p.addAccount(add);
        writeJournal(add.login, [`${stamp(new Date())}\tNetwork\t'${add.login}': invalid account`]);

        await vi.advanceTimersByTimeAsync(5_000);

        expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "failed" });
        expect(statuses.at(-1)?.lastError).toMatch(/could not log in/);
        expect(p.list().terminals).toHaveLength(0);
        p.stop();
      });

      it("ignores a rejection logged before this launch (a retry reuses the clone's log)", async () => {
        vi.useFakeTimers();
        const p = make();
        const old = new Date(Date.now() - 10 * 60_000);
        await p.addAccount(add);
        writeJournal(add.login, [`${stamp(old)}\tNetwork\t'${add.login}': invalid account`]);

        await vi.advanceTimersByTimeAsync(30_000);

        expect(statuses.at(-1)?.state).not.toBe("failed");
        p.stop();
      });

      it("calls a terminal that never tries to log in broken only after the grace period", async () => {
        vi.useFakeTimers();
        const p = make();
        await p.addAccount(add);
        writeJournal(add.login, [`${stamp(new Date())}\tExperts\texpert BridgeEA (EURUSD,M15) loaded successfully`]);

        await vi.advanceTimersByTimeAsync(40_000);
        expect(statuses.at(-1)?.state).not.toBe("failed");

        await vi.advanceTimersByTimeAsync(10_000);
        expect(statuses.at(-1)).toMatchObject({ state: "failed" });
        expect(statuses.at(-1)?.lastError).toMatch(/never logged in to the broker/);
        p.stop();
      });

      it("fails a restart whose new password the broker rejects at the next check, keeping the account", async () => {
        vi.useFakeTimers();
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        await p.restart(add.login, "wrong-pass");
        writeJournal(add.login, [`${stamp(new Date())}\tNetwork\t'${add.login}': authorization failed`]);

        await vi.advanceTimersByTimeAsync(5_000);

        expect(statuses.at(-1)).toMatchObject({ login: add.login, state: "not_connected" });
        expect(statuses.at(-1)?.lastError).toMatch(/could not log in/);
        expect(p.list().terminals).toHaveLength(1);
        p.stop();
      });

      it("keeps waiting out a plain restart, which resumes the login the terminal saved", async () => {
        vi.useFakeTimers();
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        await p.restart(add.login);
        writeJournal(add.login, [`${stamp(new Date())}\tNetwork\t'${add.login}': authorization failed`]);

        await vi.advanceTimersByTimeAsync(10_000);

        expect(statuses.at(-1)?.state).toBe("starting");
        p.stop();
      });

      it("an EA that connects first cancels the check", async () => {
        vi.useFakeTimers();
        const p = make();
        await p.addAccount(add);
        p.handleEaConnected(add.login);
        writeJournal(add.login, [`${stamp(new Date())}\tNetwork\t'${add.login}': invalid account`]);

        await vi.advanceTimersByTimeAsync(10_000);

        expect(statuses.at(-1)?.state).toBe("running");
        p.stop();
      });
    });

    it("a failed add reports handshakes seen during its own wait only", async () => {
      vi.useFakeTimers();
      const p = make();
      p.handleHandshakeDropped("init_timeout"); // before the launch: not this add's
      await vi.advanceTimersByTimeAsync(1_000);
      await p.addAccount(add);
      p.handleEaConnected("0");
      p.handleEaConnected("1515046807");
      p.handleHandshakeDropped("closed_before_init");
      p.handleHandshakeDropped("rejected_ip");
      await vi.advanceTimersByTimeAsync(60_000);

      const reason = statuses.at(-1)?.lastError ?? "";
      expect(reason).toMatch(/connected as account 0/);
      expect(reason).toMatch(/EAs that registered meanwhile: 1515046807/);
      expect(reason).toMatch(/1 EA socket\(s\) reached the bridge but never sent INIT/);
      expect(reason).toMatch(/TCP_ALLOWED_IPS/);
      expect(reason).not.toMatch(/No EA socket reached/);
      p.stop();
    });

    it("explains an EA that connected before its terminal logged in (tcpBridge leaves account 0 unregistered)", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      p.handleHandshakeDropped("awaiting_login");
      await vi.advanceTimersByTimeAsync(60_000);

      const reason = statuses.at(-1)?.lastError ?? "";
      expect(reason).toMatch(/connected as account 0, i\.e\. before the terminal had logged in to 25049779/);
      // The EA did send an INIT, so it isn't counted as one that never did.
      expect(reason).not.toMatch(/never sent INIT/);
      expect(reason).not.toMatch(/No EA socket reached/);
      p.stop();
    });
  });

  describe("common.ini decoding", () => {
    it("keeps the trader's settings when common.ini is UTF-16 without a BOM", async () => {
      fs.mkdirSync(path.join(template, "config"), { recursive: true });
      fs.writeFileSync(
        path.join(template, "config", "common.ini"),
        Buffer.from("[Charts]\r\nProfileLast=Default\r\n[Experts]\r\nAllowDllImport=0\r\n", "utf16le")
      );
      const p = make();
      await p.addAccount(add);

      const written = decodeIni(fs.readFileSync(path.join(terminalDir(add.login), "config", "common.ini")));
      expect(written).toContain("ProfileLast=Default");
      expect(written).toContain("AllowDllImport=0");
      // A NUL here would mean UTF-16 was misread as UTF-8 and written back as garbage.
      expect(written).not.toContain("\u0000");
      p.stop();
    });
  });

  describe("server list refresh", () => {
    const templateServers = () => path.join(template, "config", "servers.dat");
    const cloneServers = () => path.join(terminalDir(add.login), "config", "servers.dat");
    const writeAt = (file: string, content: string, secondsAgo: number) => {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, content);
      const t = new Date(Date.now() - secondsAgo * 1000);
      fs.utimesSync(file, t, t);
    };

    it("copies a template server list that is newer than the clone's into it on the next launch", async () => {
      writeAt(templateServers(), "old-list", 600);
      const p = make();
      await p.addAccount(add);
      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("old-list");

      // The trader adds the broker's server to the template afterwards.
      writeAt(templateServers(), "list-with-exness", -60);
      p.handleEaConnected(add.login);
      await p.restart(add.login);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-with-exness");
      p.stop();
    });

    it("keeps a clone's server list that is newer than the template's", async () => {
      writeAt(templateServers(), "template-list", 600);
      const p = make();
      await p.addAccount(add);
      writeAt(cloneServers(), "added-inside-the-clone", 0);
      p.handleEaConnected(add.login);
      await p.restart(add.login);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("added-inside-the-clone");
      p.stop();
    });
  });

  describe("server list discovery", () => {
    const cloneConfig = () => path.join(terminalDir(add.login), "config");
    const cloneServers = () => path.join(cloneConfig(), "servers.dat");
    const utf16 = (text: string) => Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, "utf16le")]);
    const stamp = (d: Date) => {
      const pad = (n: number, w = 2) => String(n).padStart(w, "0");
      return `${d.getFullYear()}.${pad(d.getMonth() + 1)}.${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}.${pad(d.getMilliseconds(), 3)}`;
    };
    /** Writes `lines` as an MT5 Journal (UTF-16LE) in `dir`/logs. */
    const journal = (dir: string, lines: string[], file = "20261210.log") => {
      fs.mkdirSync(path.join(dir, "logs"), { recursive: true });
      fs.writeFileSync(path.join(dir, "logs", file), utf16(lines.join("\r\n") + "\r\n"));
    };
    const loginLine = (server: string) => `${stamp(new Date())}\tNetwork\t'1': authorized on ${server} through Access Point EU 2`;
    /** Another MT5 folder with a server list, optionally showing a login to `loggedInTo`. */
    const mt5Folder = (dir: string, list: string, loggedInTo?: string) => {
      fs.mkdirSync(path.join(dir, "config"), { recursive: true });
      fs.writeFileSync(path.join(dir, "config", "servers.dat"), list);
      if (loggedInTo) journal(dir, [loginLine(loggedInTo)]);
      return dir;
    };
    const writeList = (dir: string, content: string, secondsAgo: number) => {
      const file = path.join(dir, "config", "servers.dat");
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, content);
      const t = new Date(Date.now() - secondsAgo * 1000);
      fs.utimesSync(file, t, t);
    };
    /** An install's data folder in %APPDATA%, the way a non-portable MT5 keeps one. */
    const appDataInstall = (appData: string, origin: string, list: string) => {
      const dir = path.join(appData, "MetaQuotes", "Terminal", "D0E8209F77C8CF37AD8BF550E51FF075");
      mt5Folder(dir, list);
      fs.writeFileSync(path.join(dir, "origin.txt"), utf16(origin));
      return dir;
    };
    const neverLogsIn = () =>
      journal(terminalDir(add.login), [`${stamp(new Date())}\tExperts\texpert BridgeEA (EURUSD,M15) loaded successfully`], "20261211.log");

    beforeEach(() => writeList(template, "template-list", 600));

    it("borrows the list of another account's terminal that has logged in to the same server", async () => {
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);
      const p = make();
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-of-111");
      expect(fs.readFileSync(`${cloneServers()}.mtx-backup`, "utf8")).toBe("template-list");
      expect(JSON.parse(fs.readFileSync(path.join(cloneConfig(), "servers.dat.mtx-source"), "utf8"))).toMatchObject({
        server: add.server,
        evidence: "logged_in",
        source: "account 11111111's terminal",
      });
      expect(ops.launches).toHaveLength(1);
      p.stop();
    });

    it("uses the broker's own MT5 installed on the VPS when no terminal has logged in to the server", async () => {
      const appData = path.join(root, "AppData");
      appDataInstall(appData, "C:\\Program Files\\Exness MetaTrader 5", "exness-install-list");
      appDataInstall(path.join(root, "AppData-unused"), "C:\\Program Files\\Exness MetaTrader 5", "never-read");
      const p = make({ appDataDir: appData });
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("exness-install-list");
      p.stop();
    });

    it("leaves installed MT5s alone when TERMINAL_SCAN_INSTALLED_TERMINALS is off", async () => {
      const appData = path.join(root, "AppData");
      appDataInstall(appData, "C:\\Program Files\\Exness MetaTrader 5", "exness-install-list");
      const p = make({ appDataDir: appData, scanInstalledTerminals: false });
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("template-list");
      p.stop();
    });

    it("looks in the folders listed in TERMINAL_SERVER_SOURCES", async () => {
      const extra = mt5Folder(path.join(root, "D-drive", "MT5"), "list-on-d", add.server);
      const p = make({ serverListDirs: [extra] });
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-on-d");
      p.stop();
    });

    it("keeps the clone's list when it names the server and nothing on the VPS is surer", async () => {
      writeList(template, `\u0000${add.server}\u0000`, 600);
      const appData = path.join(root, "AppData");
      appDataInstall(appData, "C:\\Program Files\\Exness MetaTrader 5", "exness-install-list");
      const p = make({ appDataDir: appData });
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe(`\u0000${add.server}\u0000`);
      expect(fs.existsSync(`${cloneServers()}.mtx-backup`)).toBe(false);
      p.stop();
    });

    it("prefers a list a terminal has logged in with over one that only names the server", async () => {
      writeList(template, `\u0000${add.server}\u0000`, 600);
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);
      const p = make();
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-of-111");
      p.stop();
    });

    it("a retry after a failed add searches again and takes a list that has since logged in to the server", async () => {
      vi.useFakeTimers();
      const appData = path.join(root, "AppData");
      appDataInstall(appData, "C:\\Program Files\\Exness MetaTrader 5", "exness-install-list");
      const p = make({ appDataDir: appData });
      await p.addAccount(add);
      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("exness-install-list");
      neverLogsIn();
      await vi.advanceTimersByTimeAsync(50_000);
      expect(statuses.at(-1)?.state).toBe("failed");

      // What the failure message suggests: log in to the server once in another MT5 on the VPS.
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);
      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-of-111");
      // The list kept for a rollback is still the original, not the first borrowed one.
      expect(fs.readFileSync(`${cloneServers()}.mtx-backup`, "utf8")).toBe("template-list");
      p.stop();
    });

    it("does not search again for a terminal whose own Journal shows it logged in to the server", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      journal(terminalDir(add.login), [loginLine(add.server)]);
      await p.remove(add.login);
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);

      await p.addAccount(add);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("template-list");
      p.stop();
    });

    it("looks for no list when the server is given as host:port", async () => {
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", "185.97.160.18:443");
      const p = make();
      await p.addAccount({ ...add, server: "185.97.160.18:443" });

      expect(ops.launches[0].iniAtLaunch).toContain("Server=185.97.160.18:443");
      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("template-list");
      p.stop();
    });

    it("a newer template list does not replace a list the terminal has logged in with", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      journal(terminalDir(add.login), [loginLine(add.server)]);
      writeList(template, "template-list-v2", -60);

      await p.restart(add.login);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("template-list");
      p.stop();
    });

    it("a newer template list does not replace one an add borrowed for the server", async () => {
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      writeList(template, "template-list-v2", -60);

      await p.restart(add.login);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe("list-of-111");
      p.stop();
    });

    it("a newer template list that names the server does replace a borrowed one", async () => {
      const appData = path.join(root, "AppData");
      appDataInstall(appData, "C:\\Program Files\\Exness MetaTrader 5", "exness-install-list");
      const p = make({ appDataDir: appData });
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      writeList(template, `template-list-v2 ${add.server}`, -60);

      await p.restart(add.login);

      expect(fs.readFileSync(cloneServers(), "utf8")).toBe(`template-list-v2 ${add.server}`);
      expect(fs.existsSync(path.join(cloneConfig(), "servers.dat.mtx-source"))).toBe(false);
      p.stop();
    });

    it("an add that never logs in says which lists were looked at and what is left to try", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      neverLogsIn();

      await vi.advanceTimersByTimeAsync(50_000);

      const reason = statuses.at(-1)?.lastError ?? "";
      expect(statuses.at(-1)?.state).toBe("failed");
      expect(reason).toMatch(/never logged in to the broker/);
      expect(reason).toMatch(/The one MT5 server list found on this VPS is not known to have Exness-MT5Real8/);
      expect(reason).toMatch(/host:port/);
      expect(reason).not.toMatch(/template terminal use File > Open an Account/);
      p.stop();
    });

    it("an add given a borrowed list that still never logs in names where the list came from", async () => {
      vi.useFakeTimers();
      mt5Folder(path.join(root, "terminals", "11111111"), "list-of-111", add.server);
      const p = make();
      await p.addAccount(add);
      neverLogsIn();

      await vi.advanceTimersByTimeAsync(50_000);

      expect(statuses.at(-1)?.lastError).toMatch(
        /server list of account 11111111's terminal \(a terminal using it has logged in to that server\), so check that "Exness-MT5Real8" is spelled exactly/
      );
      p.stop();
    });
  });

  describe("serverListHint", () => {
    it("tells an address apart from a name", () => {
      expect(serverListHint("185.97.160.18:443", { action: "address" })).toMatch(/check the host and port/);
    });

    it("says the list already seemed right when the clone's own list showed it knows the server", () => {
      expect(serverListHint("Exness-MT5Real8", { action: "kept", evidence: "listed" })).toMatch(
        /already seemed to have Exness-MT5Real8 \(the server's name is in it\)/
      );
    });

    it("words a search that found nothing at all", () => {
      expect(serverListHint("Exness-MT5Real8", { action: "searched", checked: 0 })).toMatch(
        /^No MT5 server list on this VPS is known to have it\. Install the broker's own MetaTrader 5 on this VPS and open it once, or log in to Exness-MT5Real8 once/
      );
      expect(serverListHint("Exness-MT5Real8", { action: "searched", checked: 3 })).toMatch(/None of the 3 MT5 server lists/);
    });

    it("sends a terminal that was not just added back through an add", () => {
      expect(serverListHint("Exness-MT5Real8", { action: "unchanged" })).toMatch(/Delete the account and add it again/);
    });
  });

  describe("MetaTrader 5 updates", () => {
    const other = { ...add, login: "111" };
    const exeOf = (dir: string) => path.join(dir, "terminal64.exe");
    /** MT5 build `build` in `dir`; sizes differ per build, as real ones do. */
    const setBuild = (dir: string, build: number) =>
      fs.writeFileSync(exeOf(dir), fakeExe([5, 0, 0, build], { padding: build % 97 }));
    const buildIn = async (dir: string) => (await readFileVersion(exeOf(dir)))?.[3];

    beforeEach(() => setBuild(template, 4620));

    it("starts a terminal on the template's newer build", async () => {
      const p = make();
      await p.addAccount(other);
      expect(await buildIn(terminalDir(other.login))).toBe(4620);
      // The template was updated by hand (opened once, LiveUpdate ran).
      setBuild(template, 4755);

      await p.restart(other.login);

      expect(await buildIn(terminalDir(other.login))).toBe(4755);
      expect(ops.launches).toHaveLength(2);
      expect(fs.readdirSync(terminalDir(other.login)).filter((n) => n.includes(".mtx-"))).toEqual([]);
      p.stop();
    });

    it("passes a build one account's terminal installed to the template and to the next terminal started", async () => {
      const p = make();
      await p.addAccount(other);
      const otherPid = ops.running.get(exeOf(terminalDir(other.login)));
      // That terminal installed an update itself (someone answered the prompt once).
      setBuild(terminalDir(other.login), 4755);

      await p.addAccount(add);

      expect(await buildIn(template)).toBe(4755);
      expect(await buildIn(terminalDir(add.login))).toBe(4755);
      // The terminal it came from keeps running, untouched; the template keeps its data.
      expect(ops.killed).not.toContain(otherPid);
      expect(await buildIn(terminalDir(other.login))).toBe(4755);
      expect(fs.readFileSync(path.join(template, "MQL5", "Experts", "BridgeEA.ex5"), "utf8")).toBe("ea");
      p.stop();
    });

    it("leaves the template alone while its MetaTrader 5 is open, but still starts the terminal on the newest build", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(terminalDir(other.login), 4755);
      ops.running.set(exeOf(template), 4242);

      await p.addAccount(add);

      expect(await buildIn(template)).toBe(4620);
      expect(await buildIn(terminalDir(add.login))).toBe(4755);
      p.stop();
    });

    it("keeps a terminal's own newer build, and the template catches up from it", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(terminalDir(other.login), 4800);

      await p.restart(other.login);

      expect(await buildIn(terminalDir(other.login))).toBe(4800);
      expect(await buildIn(template)).toBe(4800);
      p.stop();
    });

    it("changes nothing when the template's build can't be read", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(terminalDir(other.login), 4755);
      fs.writeFileSync(exeOf(template), "exe");

      await p.addAccount(add);

      expect(fs.readFileSync(exeOf(template), "utf8")).toBe("exe");
      expect(fs.readFileSync(exeOf(terminalDir(add.login)), "utf8")).toBe("exe");
      p.stop();
    });

    it("still starts the terminal, on its old build, when the copy fails", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(template, 4755);
      // A folder where the old terminal64.exe would be set aside makes the swap fail.
      fs.mkdirSync(path.join(terminalDir(other.login), "terminal64.exe.mtx-prev", "x"), { recursive: true });

      await p.restart(other.login);

      expect(ops.launches).toHaveLength(2);
      expect(await buildIn(terminalDir(other.login))).toBe(4620);
      expect(statuses.at(-1)).toMatchObject({ login: other.login, state: "starting" });
      p.stop();
    });

    it("can be switched off (TERMINAL_SYNC_PROGRAM_FILES=false)", async () => {
      const p = make({ syncProgramFiles: false });
      await p.addAccount(other);
      setBuild(template, 4755);

      await p.restart(other.login);

      expect(await buildIn(terminalDir(other.login))).toBe(4620);
      p.stop();
    });

    it("never clones the template while a newer build is being copied into it", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(terminalDir(other.login), 4755);
      // Hold the template update at its "is the template's MT5 open?" check.
      let checking = false;
      let open: () => void = () => undefined;
      const gate = new Promise<void>((resolve) => (open = resolve));
      const findPids = ops.findPids.bind(ops);
      ops.findPids = async (exe: string) => {
        if (exe === exeOf(template)) {
          checking = true;
          await gate;
        }
        return findPids(exe);
      };
      const copies: string[] = [];
      const copyFile = fs.promises.copyFile.bind(fs.promises);
      vi.spyOn(fs.promises, "copyFile").mockImplementation(async (src, dest, mode) => {
        copies.push(String(dest));
        await copyFile(src, dest, mode);
      });

      const restarting = p.restart(other.login);
      await vi.waitFor(() => expect(checking).toBe(true));
      const adding = p.addAccount(add);
      // Time enough for a clone that didn't wait to have started copying.
      await new Promise((resolve) => setTimeout(resolve, 50));
      expect(copies.filter((c) => c.startsWith(terminalDir(add.login)))).toEqual([]);
      open();
      await Promise.all([restarting, adding]);

      const firstClone = copies.findIndex((c) => c.startsWith(terminalDir(add.login)));
      const lastTemplate = copies.map((c) => c.startsWith(template)).lastIndexOf(true);
      expect(lastTemplate).toBeGreaterThanOrEqual(0);
      expect(firstClone).toBeGreaterThan(lastTemplate);
      expect(await buildIn(template)).toBe(4755);
      expect(await buildIn(terminalDir(add.login))).toBe(4755);
      p.stop();
    });

    it("never copies a newer build into the template while an add is cloning it", async () => {
      const p = make();
      await p.addAccount(other);
      setBuild(terminalDir(other.login), 4755);
      // Hold the add's clone at its first file.
      let cloning = false;
      let release: () => void = () => undefined;
      const held = new Promise<void>((resolve) => (release = resolve));
      const copyFile = fs.promises.copyFile.bind(fs.promises);
      vi.spyOn(fs.promises, "copyFile").mockImplementation(async (src, dest, mode) => {
        if (String(dest).startsWith(terminalDir(add.login)) && !cloning) {
          cloning = true;
          await held;
        }
        await copyFile(src, dest, mode);
      });

      const adding = p.addAccount(add);
      await vi.waitFor(() => expect(cloning).toBe(true));
      await p.restart(other.login);
      expect(await buildIn(template)).toBe(4620);

      release();
      await adding;
      // The add's own start, once it is done copying, brings the template up to date.
      expect(await buildIn(template)).toBe(4755);
      expect(await buildIn(terminalDir(add.login))).toBe(4755);
      p.stop();
    });

    describe("administrator rights", () => {
      it("offers the administrator prompt as a cause when a start times out and the bridge isn't elevated", async () => {
        vi.useFakeTimers();
        ops.isElevated = async () => false;
        const p = make();
        await p.resumeAll();
        await p.addAccount(add);
        await vi.advanceTimersByTimeAsync(60_000);
        expect(statuses.at(-1)?.lastError).toMatch(
          /waiting for administrator permission on the VPS desktop: this bridge runs without administrator rights \(setup-windows\.ps1 -RunElevated\)\.$/
        );
        p.stop();
      });

      it("doesn't when the bridge runs elevated, or when it can't tell", async () => {
        for (const elevated of [true, undefined]) {
          vi.useFakeTimers();
          statuses = [];
          ops.isElevated = async () => elevated;
          const p = make();
          await p.resumeAll();
          await p.addAccount(add);
          await vi.advanceTimersByTimeAsync(60_000);
          expect(statuses.at(-1)?.state).toBe("failed");
          expect(statuses.at(-1)?.lastError).not.toMatch(/administrator/);
          p.stop();
          vi.useRealTimers();
        }
      });

      it("relaunches terminals at startup without waiting for the answer", async () => {
        const first = make();
        await first.addAccount(add);
        first.stop();
        // VPS rebooted: the bridge restarts and its terminal isn't running.
        ops.running.clear();
        let answer: (elevated: boolean) => void = () => undefined;
        ops.isElevated = () => new Promise((resolve) => (answer = resolve));

        const second = make();
        second.load();
        const resuming = second.resumeAll();
        await vi.waitFor(() => expect(ops.launches).toHaveLength(2));
        answer(true);
        await resuming;
        second.stop();
      });

      it("doesn't ask off Windows", async () => {
        const isElevated = vi.fn(async () => false);
        ops.isElevated = isElevated;
        await make({ platform: "linux" }).checkUpdatePermissions();
        expect(isElevated).not.toHaveBeenCalled();
      });
    });
  });

  describe("restart", () => {
    it("refuses a terminal the bridge didn't start", async () => {
      await expect(make().restart("123")).rejects.toMatchObject({ code: "TERMINAL_NOT_MANAGED" });
    });

    it("kills the managed process and relaunches without credentials by default", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      const oldPid = ops.running.get(path.join(terminalDir(add.login), "terminal64.exe"))!;

      await p.restart(add.login);

      expect(ops.killed).toEqual([oldPid]);
      expect(ops.launches).toHaveLength(2);
      expect(ops.launches[1].iniAtLaunch).not.toContain("[Common]");
      expect(ops.launches[1].iniAtLaunch).toContain("Expert=BridgeEA");
      expect(statuses.at(-1)).toMatchObject({ state: "starting" });
    });

    it("expects the EA disconnect it causes: no page, and no 'lost its connection' in between", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      connected = [add.login];
      const disconnectDuringKill: boolean[] = [];
      const kill = ops.kill.bind(ops);
      ops.kill = (pid: number) => {
        // What tcpBridge -> relay.ts do when the killed EA's socket closes.
        connected = [];
        disconnectDuringKill.push(p.isDisconnectExpected(add.login));
        p.handleEaDisconnected(add.login);
        kill(pid);
      };

      await p.restart(add.login);

      expect(disconnectDuringKill).toEqual([true]);
      expect(statuses.some((s) => s.lastError === "The EA lost its connection to the bridge.")).toBe(false);
      expect(statuses.at(-1)).toMatchObject({ state: "starting" });
      // Once the restart is under way, a real drop is news again.
      expect(p.isDisconnectExpected(add.login)).toBe(false);
      p.stop();
    });

    it("re-sends credentials when a password is supplied", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      await p.restart(add.login, "new-pass");
      expect(ops.launches[1].iniAtLaunch).toContain("Login=25049779\r\nPassword=new-pass\r\nServer=Exness-MT5Real8");
    });

    it("a restart that never reconnects stays registered as not_connected", async () => {
      vi.useFakeTimers();
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      await p.restart(add.login);
      await vi.advanceTimersByTimeAsync(60_000);
      expect(p.list().terminals).toHaveLength(1);
      expect(p.list().terminals[0].state).toBe("not_connected");
      p.stop();
    });
  });

  describe("standby / wake / remove", () => {
    const exe = () => path.join(terminalDir(add.login), "terminal64.exe");

    it("refuses a terminal the bridge didn't start", async () => {
      const p = make();
      await expect(p.standby("123")).rejects.toMatchObject({ code: "TERMINAL_NOT_MANAGED" });
      await expect(p.wake("123")).rejects.toMatchObject({ code: "TERMINAL_NOT_MANAGED" });
      await expect(p.remove("123")).rejects.toMatchObject({ code: "TERMINAL_NOT_MANAGED" });
    });

    it("standby kills the process, reports stopped + standby, and ignores the EA disconnect", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      const pid = ops.running.get(exe())!;

      await p.standby(add.login);
      p.handleEaDisconnected(add.login);

      expect(ops.killed).toEqual([pid]);
      expect(ops.running.has(exe())).toBe(false);
      expect(p.isStandby(add.login)).toBe(true);
      expect(p.list().terminals[0]).toMatchObject({ state: "stopped", standby: true });
      expect(p.list().terminals[0].lastError).toBeUndefined();
      p.stop();
    });

    it("a standby terminal is not relaunched at bridge startup, and the flag survives a reload", async () => {
      const first = make();
      await first.addAccount(add);
      first.handleEaConnected(add.login);
      await first.standby(add.login);
      first.stop();
      const launchesBefore = ops.launches.length;

      const second = make();
      second.load();
      await second.resumeAll();

      expect(ops.launches.length).toBe(launchesBefore);
      expect(second.list().terminals[0]).toMatchObject({ state: "stopped", standby: true });
      second.stop();
    });

    it("wake relaunches and clears standby", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      await p.standby(add.login);
      const launchesBefore = ops.launches.length;

      await p.wake(add.login);

      expect(ops.launches.length).toBe(launchesBefore + 1);
      expect(p.isStandby(add.login)).toBe(false);
      expect(statuses.at(-1)).toMatchObject({ state: "starting" });
      p.stop();
    });

    it("remove kills the process, drops the registry entry and pushes a final removed status", async () => {
      const p = make();
      await p.addAccount(add);
      p.handleEaConnected(add.login);

      await p.remove(add.login);

      expect(ops.running.has(exe())).toBe(false);
      expect(p.list().terminals).toHaveLength(0);
      expect(statuses.at(-1)).toMatchObject({ login: add.login, removed: true });
      const reloaded = make();
      reloaded.load();
      expect(reloaded.list().terminals).toHaveLength(0);
      p.stop();
    });
  });

  // TODO(security): TESTING ONLY feature -- delete with TERMINAL_STORE_PASSWORDS_INSECURE.
  describe("storePasswordsInsecure (testing only)", () => {
    const registry = () => fs.readFileSync(path.join(root, "data", "terminals.json"), "utf8");

    it("keeps the password in the registry and uses it for a plain restart", async () => {
      const p = make({ storePasswordsInsecure: true });
      await p.addAccount(add);
      expect(registry()).toContain(add.password);

      p.handleEaConnected(add.login);
      await p.restart(add.login);
      expect(ops.launches[1].iniAtLaunch).toContain("Login=25049779\r\nPassword=s3cret!Pass\r\nServer=Exness-MT5Real8");
      p.stop();
    });

    it("relaunches a registered terminal with its stored password after a bridge restart", async () => {
      const first = make({ storePasswordsInsecure: true });
      await first.addAccount(add);
      first.stop();
      ops.running.clear();

      const second = make({ storePasswordsInsecure: true });
      second.load();
      await second.resumeAll();

      expect(ops.launches.at(-1)!.iniAtLaunch).toContain("Password=s3cret!Pass");
      second.stop();
    });

    it("a password supplied on restart replaces the stored one", async () => {
      const p = make({ storePasswordsInsecure: true });
      await p.addAccount(add);
      p.handleEaConnected(add.login);
      await p.restart(add.login, "new-pass");
      expect(registry()).toContain("new-pass");
      expect(registry()).not.toContain(add.password);
      await p.restart(add.login);
      expect(ops.launches[2].iniAtLaunch).toContain("Password=new-pass");
      p.stop();
    });

    it("still never exposes the password to the app", async () => {
      const p = make({ storePasswordsInsecure: true });
      await p.addAccount(add);
      expect(JSON.stringify(statuses)).not.toContain(add.password);
      expect(JSON.stringify(p.list())).not.toContain(add.password);
    });

    it("ignores a password left in the file once the flag is off", async () => {
      const on = make({ storePasswordsInsecure: true });
      await on.addAccount(add);
      on.stop();
      ops.running.clear();

      const off = make();
      off.load();
      await off.resumeAll();
      expect(ops.launches.at(-1)!.iniAtLaunch).not.toContain("Password=");
      off.stop();
    });
  });

  describe("registry across bridge restarts", () => {
    it("reloads accounts and relaunches only the ones not already running", async () => {
      const first = make();
      await first.addAccount(add);
      await first.addAccount({ ...add, login: "111", preset: "FTMO_Challenge" });
      first.stop();
      // Bridge restarted; terminal 25049779 kept running, 111 didn't.
      ops.running.delete(path.join(terminalDir("111"), "terminal64.exe"));
      const launchesBefore = ops.launches.length;

      const second = make();
      second.load();
      await second.resumeAll();

      expect(second.list().terminals.map((t) => t.login).sort()).toEqual(["111", "25049779"]);
      expect(ops.launches.length - launchesBefore).toBe(1);
      const relaunch = ops.launches.at(-1)!;
      expect(relaunch.cwd).toBe(terminalDir("111"));
      expect(relaunch.iniAtLaunch).not.toContain("Password=");
      expect(relaunch.iniAtLaunch).toContain("ExpertParameters=FTMO_Challenge.set");
      second.stop();
    });

    it("treats a corrupt registry as empty", () => {
      fs.mkdirSync(path.join(root, "data"), { recursive: true });
      fs.writeFileSync(path.join(root, "data", "terminals.json"), "{not json");
      const p = make();
      p.load();
      expect(p.list().terminals).toHaveLength(0);
    });
  });
});

describe("terminalSpawnOptions", () => {
  it("quotes the executable on the command line, so a path with a space stays one argument", () => {
    const exe = "C:\\Users\\John Smith\\terminals\\25049779\\terminal64.exe";
    expect(terminalSpawnOptions(exe, "C:\\Users\\John Smith\\terminals\\25049779")).toMatchObject({
      argv0: `"${exe}"`,
      // The args keep carrying their own quoting (/config:"<path>").
      windowsVerbatimArguments: true,
      detached: true,
      cwd: "C:\\Users\\John Smith\\terminals\\25049779",
    });
  });
});

describe("renderStartupIni", () => {
  it("omits [Common] without a password", () => {
    const ini = renderStartupIni({ login: "1", preset: "Standard_Account", chartSymbol: "EURUSD", chartPeriod: "M15" });
    expect(ini).not.toContain("[Common]");
    expect(ini.startsWith("[StartUp]\r\n")).toBe(true);
  });

  it("refuses a value containing a line break even if the schema was bypassed", () => {
    expect(() =>
      renderStartupIni({
        login: "1",
        password: "x\r\n[StartUp]",
        preset: "Standard_Account",
        chartSymbol: "EURUSD",
        chartPeriod: "M15",
      })
    ).toThrow(ProvisioningError);
  });
});

describe("pruneDefaultChartProfile", () => {
  let dir: string;

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-chart-prune-"));
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("deletes every chartNN.chr in both Default profile locations, leaving order.wnd alone", () => {
    const profileDirs = [
      path.join(dir, "Profiles", "Charts", "Default"),
      path.join(dir, "MQL5", "Profiles", "Charts", "Default"),
    ];
    for (const p of profileDirs) {
      fs.mkdirSync(p, { recursive: true });
      fs.writeFileSync(path.join(p, "chart01.chr"), "a");
      fs.writeFileSync(path.join(p, "chart02.chr"), "b");
      fs.writeFileSync(path.join(p, "order.wnd"), "c");
    }

    pruneDefaultChartProfile(dir);

    for (const p of profileDirs) {
      expect(fs.existsSync(path.join(p, "chart01.chr"))).toBe(false);
      expect(fs.existsSync(path.join(p, "chart02.chr"))).toBe(false);
      expect(fs.existsSync(path.join(p, "order.wnd"))).toBe(true);
    }
  });

  it("is a no-op when neither Default profile folder exists", () => {
    expect(() => pruneDefaultChartProfile(dir)).not.toThrow();
  });

  it("only touches files matching chartNN.chr, not other profile files", () => {
    const p = path.join(dir, "Profiles", "Charts", "Default");
    fs.mkdirSync(p, { recursive: true });
    fs.writeFileSync(path.join(p, "chart01.chr"), "a");
    fs.writeFileSync(path.join(p, "notachart.txt"), "b");

    pruneDefaultChartProfile(dir);

    expect(fs.existsSync(path.join(p, "chart01.chr"))).toBe(false);
    expect(fs.existsSync(path.join(p, "notachart.txt"))).toBe(true);
  });
});

describe("encodeIni / loginOfAccountId", () => {
  it("writes UTF-16LE with a BOM", () => {
    expect([...encodeIni("A")]).toEqual([0xff, 0xfe, 0x41, 0x00]);
  });

  it("strips the instance label", () => {
    expect(loginOfAccountId("123:XGrid")).toBe("123");
    expect(loginOfAccountId("123")).toBe("123");
  });
});

describe("mergeCommonIniExperts", () => {
  const BLOB = "C426976CD3F5AA92CE74980072BF98E02D8F966CD0F2";

  it("creates an [Experts] section from nothing, without inventing an allow-list", () => {
    const out = mergeCommonIniExperts(undefined);
    expect(out).toBe("[Experts]\r\nEnabled=1\r\nAllowLiveTrading=1\r\nWebRequest=1\r\nAccount=0\r\nProfile=0\r\n");
    expect(hasWebRequestAllowList(out)).toBe(false);
  });

  it("leaves an MT5-written allow-list exactly as it is, and is idempotent", () => {
    const once = mergeCommonIniExperts(`[Experts]\r\nWebRequestUrl=${BLOB}\r\n`, "AAAAAAAAAAAAAAAAAAAA");
    expect(once).toContain(`WebRequestUrl=${BLOB}\r\n`);
    expect(mergeCommonIniExperts(once)).toBe(once);
    expect(hasWebRequestAllowList(once)).toBe(true);
  });

  it("takes the template's MT5-written allow-list when the clone has none or a hand-typed one", () => {
    expect(mergeCommonIniExperts("[Experts]\r\nEnabled=1\r\n", BLOB)).toContain(`WebRequestUrl=${BLOB}`);
    const repaired = mergeCommonIniExperts(`[Experts]\r\nWebRequestUrl=${BLOB};127.0.0.1\r\n`, BLOB);
    expect(repaired).toContain(`WebRequestUrl=${BLOB}\r\n`);
    expect(repaired).not.toContain("127.0.0.1");
  });

  it("does not copy a template value that MT5 did not write", () => {
    expect(mergeCommonIniExperts("[Experts]\r\nEnabled=1\r\n", "https://example.com")).not.toContain("WebRequestUrl");
  });
});
