import { describe, expect, it } from "vitest";
import { narrowCalendarEvent, narrowHeadline } from "../src/news/newsProvider";

/**
 * narrowCalendarEvent/narrowHeadline are the boundary every vendor
 * adapter's raw response passes through before a CalendarEventPayload/
 * HeadlinePayload is trusted -- same "validate and drop unusable entries"
 * stance as wsServer.ts's narrowMtfStructure, applied to a third-party news
 * vendor instead of the EA.
 */
describe("narrowCalendarEvent", () => {
  const valid = { at: 1_700_000_000_000, currency: "usd", title: "CPI m/m", impact: "high" };

  it("accepts a well-formed entry and normalises currency to uppercase", () => {
    const result = narrowCalendarEvent(valid);
    expect(result).toEqual({ at: valid.at, currency: "USD", title: "CPI m/m", impact: "high" });
  });

  it("carries actual/forecast/previous through when present", () => {
    const result = narrowCalendarEvent({ ...valid, actual: "3.1%", forecast: "3.0%", previous: "2.9%" });
    expect(result).toMatchObject({ actual: "3.1%", forecast: "3.0%", previous: "2.9%" });
  });

  it("omits actual/forecast/previous when absent rather than inventing empty strings", () => {
    const result = narrowCalendarEvent(valid);
    expect(result).not.toHaveProperty("actual");
    expect(result).not.toHaveProperty("forecast");
    expect(result).not.toHaveProperty("previous");
  });

  it.each([
    ["missing at", { ...valid, at: undefined }],
    ["non-finite at", { ...valid, at: Number.POSITIVE_INFINITY }],
    ["empty currency", { ...valid, currency: "" }],
    ["missing currency", { ...valid, currency: undefined }],
    ["empty title", { ...valid, title: "" }],
    ["missing impact", { ...valid, impact: undefined }],
    ["unrecognised string impact", { ...valid, impact: "extreme" }],
    ["not an object", "not an object"],
    ["null", null],
  ])("drops a malformed entry: %s", (_label, input) => {
    expect(narrowCalendarEvent(input)).toBeUndefined();
  });

  it.each([
    [3, "high"],
    [2, "medium"],
    [0, "low"],
  ])("normalises a numeric impact rating %d to %s", (numeric, expected) => {
    expect(narrowCalendarEvent({ ...valid, impact: numeric })?.impact).toBe(expected);
  });

  it("length-bounds title/currency/actual so a vendor cannot smuggle an oversized string onto the wire", () => {
    const result = narrowCalendarEvent({ ...valid, title: "x".repeat(500), actual: "y".repeat(100) });
    expect(result?.title.length).toBeLessThanOrEqual(200);
    expect(result?.actual?.length).toBeLessThanOrEqual(32);
  });
});

describe("narrowHeadline", () => {
  const valid = { at: 1_700_000_000_000, source: "Example Wire", title: "Fed holds rates steady", url: "https://example.com/a" };

  it("accepts a well-formed entry", () => {
    expect(narrowHeadline(valid)).toEqual(valid);
  });

  it.each([
    ["missing at", { ...valid, at: undefined }],
    ["empty source", { ...valid, source: "" }],
    ["empty title", { ...valid, title: "" }],
    ["missing url", { ...valid, url: undefined }],
    ["a javascript: url", { ...valid, url: "javascript:alert(1)" }],
    ["a non-URL string", { ...valid, url: "not a url" }],
    ["not an object", 42],
  ])("drops a malformed entry: %s", (_label, input) => {
    expect(narrowHeadline(input)).toBeUndefined();
  });

  it("accepts an http (not just https) url", () => {
    expect(narrowHeadline({ ...valid, url: "http://example.com/a" })).toBeDefined();
  });

  it("length-bounds title/source -- headlines are attacker-influenceable in principle", () => {
    const result = narrowHeadline({ ...valid, title: "x".repeat(1000), source: "y".repeat(200) });
    expect(result?.title.length).toBeLessThanOrEqual(300);
    expect(result?.source.length).toBeLessThanOrEqual(80);
  });
});
