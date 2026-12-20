import { afterEach, describe, expect, it, vi } from "vitest";
import {
  clean,
  eventName,
  type KeyValueStorage,
  MAX_QUEUE,
  ManageMyAppsClient,
  type WireEvent,
} from "./client.ts";

const KEY = "mma_pub_abcdefghijklmnopqrstuvwxyz012345";

function setup(
  start = "2026-05-01T10:00:00Z",
  extra: Partial<ConstructorParameters<typeof ManageMyAppsClient>[0]> = {},
) {
  let now = new Date(start);
  const sent: { url: string; key: string; events: WireEvent[] }[] = [];
  let up = true;
  const client = new ManageMyAppsClient({
    key: KEY,
    platform: "ios",
    endpoint: "https://mma.test/",
    appVersion: "2.1.0",
    sdk: "test/1",
    flushIntervalMs: 0,
    now: () => now,
    transport: async (url, key, body) => {
      if (!up) return false;
      sent.push({ url, key, events: (JSON.parse(body) as { events: WireEvent[] }).events });
      return true;
    },
    ...extra,
  });
  return {
    client,
    sent,
    advance: (ms: number) => {
      now = new Date(now.getTime() + ms);
    },
    setUp: (v: boolean) => {
      up = v;
    },
  };
}

afterEach(() => vi.restoreAllMocks());

describe("cleaning", () => {
  it("removes emails and long numbers and normalizes event names", () => {
    expect(clean("Failed for ola@example.no, order 1234567890")).toBe("Failed for [email] order [number]");
    expect(eventName("Sign Up!")).toBe("sign_up");
    expect(eventName("42 things")).toBe("things");
    expect(eventName("!!!")).toBeNull();
  });
});

describe("ManageMyAppsClient", () => {
  it("starts a session, records screens and events, and sends them in the wire format", async () => {
    const { client, sent } = setup();
    await client.start();
    client.screen("Home");
    client.screen("Home"); // repeated: ignored
    client.track("Match Started", { league: "Eliteserien", email: "a@b.no" });
    await client.flush();
    expect(sent).toHaveLength(1);
    expect(sent[0]?.url).toBe("https://mma.test/v1/events");
    expect(sent[0]?.key).toBe(KEY);
    const ev = sent[0]?.events ?? [];
    expect(ev.map((e) => [e.type, e.name ?? e.screen])).toEqual([
      ["session", "start"],
      ["pageview", "Home"],
      ["custom", "match_started"],
    ]);
    expect(ev[2]?.screen).toBe("Home");
    expect(ev[2]?.props).toEqual({ league: "Eliteserien", email: "[email]" });
    expect(ev.every((e) => e.platform === "ios" && e.app_version === "2.1.0")).toBe(true);
    expect(new Set(ev.map((e) => e.device)).size).toBe(1);
    expect(ev[0]?.device).toMatch(/^[A-Za-z0-9]{22}$/);
    expect(client.pending()).toHaveLength(0);
  });

  it("starts a new session only after 30 minutes in the background", async () => {
    const { client } = setup();
    await client.start();
    void client.background();
    client.foreground();
    expect(client.pending().filter((e) => e.type === "session")).toHaveLength(1);
    void client.background();
    // background() flushed the queue; count sessions over what is left plus what was sent.
    const { client: c2, sent, advance } = setup();
    await c2.start();
    await c2.background();
    advance(31 * 60_000);
    c2.foreground();
    await c2.flush();
    expect(sent.flatMap((s) => s.events).filter((e) => e.type === "session")).toHaveLength(2);
  });

  it("replaces the device id when the UTC day changes", async () => {
    const { client, sent, advance } = setup("2026-05-01T23:50:00Z");
    await client.start();
    advance(20 * 60_000);
    client.track("tick");
    await client.flush();
    const [a, b] = sent[0]?.events ?? [];
    expect(a?.device).not.toBe(b?.device);
  });

  it("keeps events when sending fails, backs off and retries", async () => {
    const { client, sent, setUp, advance } = setup();
    await client.start();
    setUp(false);
    await client.flush();
    expect(client.pending()).toHaveLength(1);
    setUp(true);
    await client.flush(); // still backing off
    expect(sent).toHaveLength(0);
    advance(6_000);
    await client.flush();
    expect(sent).toHaveLength(1);
    expect(client.pending()).toHaveLength(0);
  });

  it("sends at most 100 events per request and caps the queue", async () => {
    const { client, sent } = setup();
    await client.start();
    for (let i = 0; i < MAX_QUEUE + 50; i++) client.track("e");
    expect(client.pending()).toHaveLength(MAX_QUEUE);
    await client.flush();
    expect(sent.map((s) => s.events.length)).toEqual([100, 100, 100, 100, 100]);
  });

  it("persists the queue across restarts and honours opt-out", async () => {
    const store = new Map<string, string>();
    const storage: KeyValueStorage = {
      getItem: async (k) => store.get(k) ?? null,
      setItem: async (k, v) => {
        store.set(k, v);
      },
    };
    const first = setup("2026-05-01T10:00:00Z", { storage, transport: async () => false });
    await first.client.start();
    first.client.track("offline_event");
    await new Promise((r) => setTimeout(r, 0));
    const second = setup("2026-05-01T10:05:00Z", { storage });
    await second.client.start();
    expect(second.client.pending().map((e) => e.name)).toContain("offline_event");
    second.client.setEnabled(false);
    second.client.track("ignored");
    expect(second.client.pending()).toHaveLength(0);
  });

  it("reports errors with a cleaned message and refuses secret keys", async () => {
    const { client, sent } = setup();
    await client.start();
    client.error(new TypeError("Cannot read user 98765432101 of ola@x.no"), { fatal: true });
    await client.flush();
    const err = sent.flatMap((s) => s.events).find((e) => e.type === "error");
    expect(err?.name).toBe("crash");
    expect(err?.props).toMatchObject({
      kind: "TypeError",
      fatal: true,
      message: "Cannot read user [number] of [email]",
    });

    vi.spyOn(console, "warn").mockImplementation(() => {});
    const bad = new ManageMyAppsClient({ key: "mma_sk_secret", platform: "android", flushIntervalMs: 0 });
    await bad.start();
    bad.track("x");
    expect(bad.pending()).toHaveLength(0);
  });
});
