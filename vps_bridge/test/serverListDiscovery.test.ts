import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  assessServerList,
  BACKUP_SUFFIX,
  brokerKeyOf,
  collectServerListSources,
  hintNamesBroker,
  INSTALL_MARKER,
  installServerList,
  isServerAddress,
  logsShowLogin,
  logTextShowsLogin,
  MAX_SERVER_LIST_SOURCES,
  rankServerLists,
  readInstallMarker,
  serverListMentions,
  type ServerListSource,
} from "../src/terminals/serverListDiscovery";

const utf16 = (text: string) => Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, "utf16le")]);
/** A made-up binary list: the name between NUL-padded fields, as UTF-16LE. */
const binaryList = (...names: string[]) =>
  Buffer.concat([Buffer.from([1, 0, 0, 0, 0x7f, 0x80]), ...names.map((n) => Buffer.concat([Buffer.from(n, "utf16le"), Buffer.alloc(32)]))]);

describe("isServerAddress", () => {
  it.each(["185.97.160.18:443", "access.broker.com:443", "mt5-eu.example.net:1950"])("reads %s as an address", (s) => {
    expect(isServerAddress(s)).toBe(true);
  });

  it.each(["Exness-MT5Real8", "Broker Live (2)", "a b:443", "host:port", "host:", ":443"])("reads %s as a name", (s) => {
    expect(isServerAddress(s)).toBe(false);
  });
});

describe("logTextShowsLogin", () => {
  const line = "2026.12.11 09:00:00.123\tNetwork\t'25049779': authorized on Exness-MT5Real8 through Access Point EU 2 (ping: 21.34 ms)";

  it("finds the Journal's login line for the server, in any letter case", () => {
    expect(logTextShowsLogin(line, "Exness-MT5Real8")).toBe(true);
    expect(logTextShowsLogin(line, "exness-mt5real8")).toBe(true);
    expect(logTextShowsLogin("'1': authorized on Exness-MT5Trial16", "Exness-MT5Trial16")).toBe(true);
  });

  it("does not take a longer server name for the one asked about", () => {
    expect(logTextShowsLogin(line.replace("Real8", "Real80"), "Exness-MT5Real8")).toBe(false);
    expect(logTextShowsLogin(line, "Exness-MT5Real")).toBe(false);
  });

  it("needs an actual login, not just the name", () => {
    expect(logTextShowsLogin("'1': authorization on Exness-MT5Real8 failed", "Exness-MT5Real8")).toBe(false);
    expect(logTextShowsLogin(line, "  ")).toBe(false);
  });

  it("treats regex characters in a name literally", () => {
    expect(logTextShowsLogin("authorized on Broker Live (2) through", "Broker Live (2)")).toBe(true);
    expect(logTextShowsLogin("authorized on BrokerXLive", "Broker.Live")).toBe(false);
  });
});

describe("serverListMentions", () => {
  it("finds a UTF-16LE name between binary fields", () => {
    expect(serverListMentions(binaryList("MetaQuotes-Demo", "Exness-MT5Real8"), "Exness-MT5Real8")).toBe(true);
  });

  it("finds an ASCII name, in any letter case", () => {
    expect(serverListMentions(Buffer.from("\x00\x01EXNESS-MT5REAL8\x00"), "Exness-MT5Real8")).toBe(true);
  });

  it("does not match a name inside a longer one, on either side", () => {
    expect(serverListMentions(binaryList("Exness-MT5Real80"), "Exness-MT5Real8")).toBe(false);
    expect(serverListMentions(binaryList("Exness-MT5Real8"), "MT5Real8")).toBe(false);
    expect(serverListMentions(Buffer.from("xExness-MT5Real8"), "Exness-MT5Real8")).toBe(false);
  });

  it("finds nothing in a list that does not hold the name", () => {
    expect(serverListMentions(binaryList("MetaQuotes-Demo"), "Exness-MT5Real8")).toBe(false);
    expect(serverListMentions(Buffer.alloc(0), "Exness-MT5Real8")).toBe(false);
  });
});

describe("broker names", () => {
  it.each([
    ["Exness-MT5Real8", "exness"],
    ["FTMO-Demo", "ftmo"],
    ["ICMarketsSC-Demo", "icmarketssc"],
    ["Pepperstone-MT5-Live01", "pepperstone"],
  ])("%s belongs to %s", (server, key) => {
    expect(brokerKeyOf(server)).toBe(key);
  });

  it("has no broker for a name without a company part, or one too short to tell brokers apart", () => {
    expect(brokerKeyOf("NoDashHere")).toBeUndefined();
    expect(brokerKeyOf("FBS-Real")).toBeUndefined();
    expect(brokerKeyOf("-Demo")).toBeUndefined();
  });

  it("recognises the broker's install folder, ignoring spaces and case", () => {
    expect(hintNamesBroker("C:\\Program Files\\Exness MetaTrader 5", "Exness-MT5Real8")).toBe(true);
    expect(hintNamesBroker("C:\\Program Files\\IC Markets (SC) MetaTrader 5", "ICMarketsSC-Demo")).toBe(true);
    expect(hintNamesBroker("C:\\Program Files\\MetaTrader 5", "Exness-MT5Real8")).toBe(false);
    expect(hintNamesBroker("C:\\Program Files\\FBS MetaTrader 5", "FBS-Real")).toBe(false);
  });
});

describe("on disk", () => {
  let root: string;

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-servers-"));
  });

  afterEach(() => {
    fs.rmSync(root, { recursive: true, force: true });
  });

  /** An MT5 folder with a servers.dat and, optionally, Journal lines (UTF-16LE, as MT5 writes them). */
  const terminal = (dir: string, list: Buffer | string, journal?: { file: string; lines: string[] }, secondsAgo = 0) => {
    fs.mkdirSync(path.join(dir, "config"), { recursive: true });
    const file = path.join(dir, "config", "servers.dat");
    fs.writeFileSync(file, list);
    const t = new Date(Date.now() - secondsAgo * 1000);
    fs.utimesSync(file, t, t);
    if (journal) {
      fs.mkdirSync(path.join(dir, "logs"), { recursive: true });
      fs.writeFileSync(path.join(dir, "logs", journal.file), utf16(journal.lines.join("\r\n") + "\r\n"));
    }
    return dir;
  };
  const source = (dir: string, hint?: string): ServerListSource => ({ dir, label: path.basename(dir), kind: "installed", hint });
  const loggedIn = (server: string) => ({ file: "20261210.log", lines: [`2026.12.10 09:00:00.000\tNetwork\t'1': authorized on ${server} through Access Point`] });

  describe("logsShowLogin", () => {
    it("reads only the newest daily logs, by their YYYYMMDD names", async () => {
      const logs = path.join(root, "logs");
      fs.mkdirSync(logs);
      fs.writeFileSync(path.join(logs, "20260101.log"), utf16("authorized on Exness-MT5Real8\r\n"));
      for (let day = 1; day <= 3; day++) fs.writeFileSync(path.join(logs, `2026120${day}.log`), utf16("nothing\r\n"));

      expect(await logsShowLogin(logs, "Exness-MT5Real8", 3)).toBe(false);
      expect(await logsShowLogin(logs, "Exness-MT5Real8", 4)).toBe(true);
    });

    it("is false for a missing logs folder", async () => {
      expect(await logsShowLogin(path.join(root, "nope"), "Exness-MT5Real8")).toBe(false);
    });
  });

  describe("assessServerList", () => {
    it("ranks a terminal that logged in to the server above everything else", async () => {
      const dir = terminal(path.join(root, "a"), binaryList("MetaQuotes-Demo"), loggedIn("Exness-MT5Real8"));
      expect((await assessServerList(source(dir), "Exness-MT5Real8"))?.evidence).toBe("logged_in");
    });

    it("falls back to the name in the list, then to the folder naming the broker", async () => {
      const listed = terminal(path.join(root, "b"), binaryList("Exness-MT5Real8"));
      const broker = terminal(path.join(root, "Exness MetaTrader 5"), binaryList("Other-Live"));
      expect((await assessServerList(source(listed), "Exness-MT5Real8"))?.evidence).toBe("listed");
      expect((await assessServerList(source(broker, "Exness MetaTrader 5"), "Exness-MT5Real8"))?.evidence).toBe("broker_name");
      expect((await assessServerList(source(broker), "Exness-MT5Real8"))?.evidence).toBeUndefined();
    });

    it("skips a folder without a server list", async () => {
      fs.mkdirSync(path.join(root, "empty"));
      expect(await assessServerList(source(path.join(root, "empty")), "Exness-MT5Real8")).toBeUndefined();
    });
  });

  describe("rankServerLists", () => {
    it("orders surest first and, between equals, the most recently written", async () => {
      terminal(path.join(root, "older"), binaryList("Exness-MT5Real8"), undefined, 600);
      terminal(path.join(root, "newer"), binaryList("Exness-MT5Real8"), undefined, 60);
      terminal(path.join(root, "proven"), "opaque", loggedIn("Exness-MT5Real8"), 3600);
      terminal(path.join(root, "unrelated"), binaryList("Other-Live"));
      fs.mkdirSync(path.join(root, "no-list"));

      const { candidates, checked } = await rankServerLists(
        ["older", "newer", "proven", "unrelated", "no-list"].map((d) => source(path.join(root, d))),
        "Exness-MT5Real8"
      );

      expect(candidates.map((c) => path.basename(c.source.dir))).toEqual(["proven", "newer", "older"]);
      expect(checked).toBe(4);
    });
  });

  describe("collectServerListSources", () => {
    const tree = () => {
      const template = path.join(root, "template");
      const rootDir = path.join(root, "terminals");
      for (const login of ["111", "222", "333", "25049779", "444.partial"]) fs.mkdirSync(path.join(rootDir, login), { recursive: true });
      fs.mkdirSync(path.join(rootDir, "notes"));
      const appData = path.join(root, "AppData");
      const id = "D0E8209F77C8CF37AD8BF550E51FF075";
      fs.mkdirSync(path.join(appData, "MetaQuotes", "Terminal", id), { recursive: true });
      fs.mkdirSync(path.join(appData, "MetaQuotes", "Terminal", "Common"), { recursive: true });
      fs.writeFileSync(path.join(appData, "MetaQuotes", "Terminal", id, "origin.txt"), utf16("C:\\Program Files\\Exness MetaTrader 5"));
      const programFiles = path.join(root, "Program Files");
      fs.mkdirSync(path.join(programFiles, "Portable MT5"), { recursive: true });
      fs.writeFileSync(path.join(programFiles, "Portable MT5", "terminal64.exe"), "exe");
      fs.mkdirSync(path.join(programFiles, "Some Other App"), { recursive: true });
      return { template, rootDir, appData, id, programFiles };
    };
    const servers: Record<string, string> = { "111": "OtherBroker-Live", "222": "Exness-MT5Real7" };

    it("lists the template, configured folders, same-broker accounts, installs, then other accounts", async () => {
      const t = tree();
      const sources = await collectServerListSources({
        templateDir: t.template,
        rootDir: t.rootDir,
        excludeLogin: "25049779",
        serverOfLogin: (login) => servers[login],
        server: "Exness-MT5Real8",
        extraDirs: [path.join(root, "D-drive-MT5")],
        appDataDir: t.appData,
        programFilesDirs: [t.programFiles],
      });

      expect(sources.map((s) => [s.kind, s.label])).toEqual([
        ["template", "the template"],
        ["configured", path.join(root, "D-drive-MT5")],
        ["account", "account 222's terminal (Exness-MT5Real7)"],
        ["installed", "the MT5 installed at C:\\Program Files\\Exness MetaTrader 5"],
        ["installed", `the MT5 installed at ${path.join(t.programFiles, "Portable MT5")}`],
        ["account", "account 111's terminal (OtherBroker-Live)"],
        ["account", "account 333's terminal"],
      ]);
      // The broker's install is recognised by its origin path.
      expect(sources[3].hint).toBe("C:\\Program Files\\Exness MetaTrader 5");
    });

    it("leaves installed MT5s alone when told to", async () => {
      const t = tree();
      const sources = await collectServerListSources({
        templateDir: t.template,
        rootDir: t.rootDir,
        excludeLogin: "25049779",
        serverOfLogin: () => undefined,
        server: "Exness-MT5Real8",
        scanInstalled: false,
        appDataDir: t.appData,
        programFilesDirs: [t.programFiles],
      });
      expect(sources.some((s) => s.kind === "installed")).toBe(false);
    });

    it("lists a folder once and stops at the cap", async () => {
      const rootDir = path.join(root, "many");
      for (let i = 0; i < MAX_SERVER_LIST_SOURCES + 10; i++) fs.mkdirSync(path.join(rootDir, String(1000 + i)), { recursive: true });
      const sources = await collectServerListSources({
        templateDir: path.join(rootDir, "1000"),
        rootDir,
        excludeLogin: "1",
        serverOfLogin: () => undefined,
        server: "Exness-MT5Real8",
      });
      expect(sources).toHaveLength(MAX_SERVER_LIST_SOURCES);
      expect(sources.filter((s) => s.dir === path.join(rootDir, "1000"))).toHaveLength(1);
    });
  });

  describe("installServerList", () => {
    it("replaces the list, keeps the original once, carries the source's time and records why", async () => {
      const from = terminal(path.join(root, "src"), "borrowed-list", undefined, 3600);
      const target = path.join(root, "clone", "config", "servers.dat");
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, "template-list");

      await installServerList(path.join(from, "config", "servers.dat"), target, {
        server: "Exness-MT5Real8",
        evidence: "logged_in",
        source: "src",
      });
      await installServerList(path.join(from, "config", "servers.dat"), target, {
        server: "Exness-MT5Real8",
        evidence: "logged_in",
        source: "src",
      });

      expect(fs.readFileSync(target, "utf8")).toBe("borrowed-list");
      expect(fs.readFileSync(`${target}${BACKUP_SUFFIX}`, "utf8")).toBe("template-list");
      expect(Math.abs(fs.statSync(target).mtimeMs - fs.statSync(path.join(from, "config", "servers.dat")).mtimeMs)).toBeLessThan(1000);
      expect(fs.existsSync(`${target}.mtx-tmp`)).toBe(false);
      expect(await readInstallMarker(path.dirname(target), "exness-mt5real8")).toBe("logged_in");
      expect(await readInstallMarker(path.dirname(target), "Exness-MT5Real7")).toBeUndefined();
      expect(JSON.parse(fs.readFileSync(path.join(path.dirname(target), INSTALL_MARKER), "utf8")).source).toBe("src");
    });

    it("leaves the target untouched when the source cannot be read", async () => {
      const target = path.join(root, "clone", "config", "servers.dat");
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, "template-list");

      await expect(
        installServerList(path.join(root, "missing.dat"), target, { server: "S-1", evidence: "listed", source: "x" })
      ).rejects.toThrow();
      expect(fs.readFileSync(target, "utf8")).toBe("template-list");
      expect(fs.existsSync(path.join(path.dirname(target), INSTALL_MARKER))).toBe(false);
    });
  });
});
