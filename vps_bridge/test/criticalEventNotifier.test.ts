import { afterEach, describe, expect, it, vi } from "vitest";
import {
  CriticalEventNotifier,
  buildEmergencyHaltMessage,
  buildTerminalDisconnectedMessage,
} from "../src/notifications/criticalEventNotifier";
import { jsonResponse } from "./helpers/jsonResponse";

describe("CriticalEventNotifier", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("retries a halt alert whose first send failed instead of deduping it", async () => {
    const fetchMock = vi
      .fn()
      .mockRejectedValueOnce(new Error("network down"))
      .mockResolvedValue(jsonResponse(200, { ok: true }));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ telegramBotToken: "t", telegramChatId: "1" });
    const event = { kind: "EMERGENCY_HALT" as const, accountId: "acc-1", message: "halted" };

    await notifier.notify(event);
    await notifier.notify(event); // retried: the first never reached the trader
    await notifier.notify(event); // now deduped: the second succeeded

    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("is a no-op when no channel is configured", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({});
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "test" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("posts to the Telegram Bot API when a bot token and chat id are configured", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { ok: true }));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ telegramBotToken: "test-token", telegramChatId: "12345" });

    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "halted" });

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("https://api.telegram.org/bottest-token/sendMessage");
    const body = JSON.parse(init.body);
    expect(body.chat_id).toBe("12345");
    expect(body.text).toBe("halted");
  });

  it("does not fire Telegram with only a bot token and no chat id", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ telegramBotToken: "test-token" });
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "test" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("posts to a Discord webhook when configured", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook" });

    await notifier.notify({ kind: "TERMINAL_DISCONNECTED", accountId: "acc-2", message: "disconnected" });

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("https://discord.example/webhook");
    expect(JSON.parse(init.body).content).toBe("disconnected");
  });

  it("fires both channels when both are configured", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({
      telegramBotToken: "tok",
      telegramChatId: "1",
      discordWebhookUrl: "https://discord.example/webhook",
    });
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "test" });
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("suppresses a duplicate (accountId, kind) within the dedupe window", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook", dedupeWindowMs: 60_000 });

    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "first" });
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "second" });

    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("does not suppress a different accountId within the same window", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook", dedupeWindowMs: 60_000 });

    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "first" });
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-2", message: "second" });

    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("does not suppress a different kind for the same accountId within the same window", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook", dedupeWindowMs: 60_000 });

    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "first" });
    await notifier.notify({ kind: "TERMINAL_DISCONNECTED", accountId: "acc-1", message: "second" });

    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("fires again once the dedupe window has passed", async () => {
    vi.useFakeTimers();
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, {}));
    vi.stubGlobal("fetch", fetchMock);
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook", dedupeWindowMs: 1000 });

    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "first" });
    vi.advanceTimersByTime(1001);
    await notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "second" });

    expect(fetchMock).toHaveBeenCalledTimes(2);
    vi.useRealTimers();
  });

  it("swallows a send failure rather than throwing", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("network down")));
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook" });
    await expect(notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "test" })).resolves.toBeUndefined();
  });

  it("swallows a non-ok HTTP response rather than throwing", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(500, {})));
    const notifier = new CriticalEventNotifier({ discordWebhookUrl: "https://discord.example/webhook" });
    await expect(notifier.notify({ kind: "EMERGENCY_HALT", accountId: "acc-1", message: "test" })).resolves.toBeUndefined();
  });
});

describe("buildEmergencyHaltMessage", () => {
  it("includes the account, equity and drawdown percent", () => {
    const message = buildEmergencyHaltMessage("acc-1", 8234.56, 20.3);
    expect(message).toContain("acc-1");
    expect(message).toContain("8234.56");
    expect(message).toContain("20.3");
  });
});

describe("buildTerminalDisconnectedMessage", () => {
  it("includes the account id", () => {
    expect(buildTerminalDisconnectedMessage("acc-9")).toContain("acc-9");
  });
});
