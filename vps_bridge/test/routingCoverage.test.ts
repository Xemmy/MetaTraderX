import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { forwardedToEa } from "../src/relay";
import { MESSAGE_TYPES } from "../src/schemas/types";

/**
 * Every wire type is either forwarded to the EA (relay.ts forwardedToEa) or
 * handled locally by the WebSocket server. A type that is neither would pass
 * validation and ACK without doing anything.
 */
describe("message routing coverage", () => {
  const wsServer = readFileSync(path.resolve(__dirname, "../src/ws/wsServer.ts"), "utf8");
  const local = MESSAGE_TYPES.filter((t) => !forwardedToEa.includes(t));

  it.each(local)("%s is handled locally in wsServer.ts", (type) => {
    expect(wsServer.includes(`"${type}"`)).toBe(true);
  });

  it("every forwarded type is a known message type", () => {
    for (const t of forwardedToEa) expect(MESSAGE_TYPES).toContain(t);
  });
});
