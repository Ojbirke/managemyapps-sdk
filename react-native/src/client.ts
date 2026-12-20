/**
 * Platform-neutral ManageMyApps client: queue, sessions, daily device id, cleaning and sending.
 * The React Native entry point (index.ts) wires it to AppState, ErrorUtils and fetch.
 * The same rules are implemented in the Swift, Kotlin and Dart SDKs; see sdks/PROTOCOL.md.
 */

export type Platform = "ios" | "android";
export type Props = Record<string, string | number | boolean>;

export interface WireEvent {
  type: "session" | "pageview" | "error" | "custom";
  name?: string;
  ts: string;
  platform: Platform;
  screen?: string;
  device: string;
  app_version?: string;
  props?: Props;
}

/** Key/value storage, e.g. AsyncStorage. Without one, the queue lives in memory only. */
export interface KeyValueStorage {
  getItem(key: string): Promise<string | null>;
  setItem(key: string, value: string): Promise<void>;
}

/** Sends one batch. Resolves true when the server accepted it. */
export type Transport = (url: string, key: string, body: string) => Promise<boolean>;

export interface ClientOptions {
  /** Publishable key (mma_pub_…). */
  key: string;
  platform: Platform;
  /** Defaults to https://managemyapps.app */
  endpoint?: string;
  appVersion?: string;
  /** SDK name and version, sent as a property on session events. */
  sdk?: string;
  storage?: KeyValueStorage;
  transport?: Transport;
  /** How often queued events are sent. Default 15 s. */
  flushIntervalMs?: number;
  debug?: boolean;
  now?: () => Date;
  random?: () => number;
}

export const SESSION_TIMEOUT_MS = 30 * 60_000;
export const MAX_QUEUE = 500;
export const MAX_BATCH = 100;
const STORAGE_KEY = "managemyapps.v1";

const EMAIL = /[^\s@]+@[^\s@]+/g;
const LONG_NUMBER = /\d{8,}/g;

/** Removes what looks like personal data. The server rejects batches that still contain it. */
export function clean(value: string, max = 200): string {
  return value.replace(EMAIL, "[email]").replace(LONG_NUMBER, "[number]").slice(0, max);
}

/** "Sign Up!" -> "sign_up". Returns null when nothing usable is left. */
export function eventName(name: string): string | null {
  const n = name
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_]+/g, "_")
    .replace(/^[^a-z]+/, "")
    .replace(/_+$/, "")
    .slice(0, 50);
  return n.length > 0 ? n : null;
}

export function cleanProps(props: Props | undefined): Props | undefined {
  if (!props) return undefined;
  const out: Props = {};
  for (const [k, v] of Object.entries(props).slice(0, 10)) {
    const key = k.slice(0, 40);
    if (typeof v === "string") out[key] = clean(v);
    else if (typeof v === "number" && Number.isFinite(v)) out[key] = v;
    else if (typeof v === "boolean") out[key] = v;
  }
  return Object.keys(out).length > 0 ? out : undefined;
}

const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
const utcDay = (d: Date) => d.toISOString().slice(0, 10);

interface Persisted {
  queue: WireEvent[];
  device?: { day: string; id: string };
  enabled?: boolean;
}

export class ManageMyAppsClient {
  private readonly opts: Required<Pick<ClientOptions, "key" | "platform" | "endpoint" | "flushIntervalMs">> &
    ClientOptions;
  private queue: WireEvent[] = [];
  private device: { day: string; id: string } | undefined;
  private enabled = true;
  private lastActivity = 0;
  private currentScreen: string | undefined;
  private timer: ReturnType<typeof setInterval> | undefined;
  private sending = false;
  private backoffUntil = 0;
  private failures = 0;
  private started = false;

  constructor(options: ClientOptions) {
    this.opts = {
      endpoint: "https://managemyapps.app",
      flushIntervalMs: 15_000,
      ...options,
    };
    this.opts.endpoint = this.opts.endpoint.replace(/\/+$/, "");
  }

  private now() {
    return this.opts.now?.() ?? new Date();
  }

  private log(...args: unknown[]) {
    if (this.opts.debug) console.log("[ManageMyApps]", ...args);
  }

  /** Loads queued events from storage, starts a session and the send timer. */
  async start() {
    if (this.started) return;
    this.started = true;
    if (!this.opts.key.startsWith("mma_pub_")) {
      console.warn("[ManageMyApps] Use a publishable key (mma_pub_…). Events are not sent.");
      this.enabled = false;
      return;
    }
    try {
      const raw = await this.opts.storage?.getItem(STORAGE_KEY);
      if (raw) {
        const p = JSON.parse(raw) as Persisted;
        // Events queued before start() keep their place after the saved ones.
        this.queue = [...(p.queue ?? []), ...this.queue].slice(-MAX_QUEUE);
        this.device = p.device;
        this.enabled = p.enabled ?? true;
      }
    } catch {
      // A broken store must never break the app.
    }
    this.foreground();
    if (this.opts.flushIntervalMs > 0) {
      this.timer = setInterval(() => void this.flush(), this.opts.flushIntervalMs);
    }
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
  }

  /** Turns collection on or off, e.g. from a privacy setting. Off also empties the queue. */
  setEnabled(on: boolean) {
    this.enabled = on;
    if (!on) this.queue = [];
    void this.persist();
  }

  isEnabled() {
    return this.enabled;
  }

  /** Daily device id: random, replaced every UTC day, never derived from the device. */
  private deviceId(): string {
    const day = utcDay(this.now());
    if (!this.device || this.device.day !== day) {
      const rnd = this.opts.random ?? Math.random;
      let id = "";
      for (let i = 0; i < 22; i++) id += ALPHABET[Math.floor(rnd() * 62) % 62];
      this.device = { day, id };
    }
    return this.device.id;
  }

  private push(e: Omit<WireEvent, "ts" | "platform" | "device" | "app_version">) {
    if (!this.enabled) return;
    const event: WireEvent = {
      ...e,
      ts: this.now().toISOString(),
      platform: this.opts.platform,
      device: this.deviceId(),
      ...(this.opts.appVersion ? { app_version: this.opts.appVersion.slice(0, 40) } : {}),
    };
    this.queue.push(event);
    if (this.queue.length > MAX_QUEUE) this.queue.splice(0, this.queue.length - MAX_QUEUE);
    this.lastActivity = this.now().getTime();
    void this.persist();
  }

  /** Call when the app comes to the foreground. Starts a new session after 30 minutes away. */
  foreground() {
    const t = this.now().getTime();
    if (this.lastActivity === 0 || t - this.lastActivity > SESSION_TIMEOUT_MS) {
      this.push({
        type: "session",
        name: "start",
        props: this.opts.sdk ? { sdk: this.opts.sdk } : undefined,
      });
    }
    this.lastActivity = t;
  }

  /** Call when the app goes to the background: sends what is queued. */
  background() {
    this.lastActivity = this.now().getTime();
    return this.flush();
  }

  /** A screen view. Repeating the current screen is ignored. */
  screen(name: string, props?: Props) {
    const screen = clean(name.trim(), 100);
    if (!screen || screen === this.currentScreen) return;
    this.currentScreen = screen;
    this.push({ type: "pageview", screen, props: cleanProps(props) });
  }

  /** A custom event, e.g. track("signup"). Names become snake_case. */
  track(name: string, props?: Props) {
    const n = eventName(name);
    if (!n) {
      this.log("ignored event with an unusable name:", name);
      return;
    }
    this.push({ type: "custom", name: n, screen: this.currentScreen, props: cleanProps(props) });
  }

  /** A handled error, or a crash with fatal: true. Messages are cleaned of personal data. */
  error(err: unknown, opts: { fatal?: boolean } = {}) {
    const e = err instanceof Error ? err : new Error(String(err));
    const frame = (e.stack ?? "")
      .split("\n")
      .map((l) => l.trim())
      .find((l) => l.startsWith("at ") || l.includes("@"));
    this.push({
      type: "error",
      name: opts.fatal ? "crash" : "exception",
      screen: this.currentScreen,
      props: cleanProps({
        message: e.message || e.name,
        kind: e.name,
        fatal: Boolean(opts.fatal),
        ...(frame ? { frame } : {}),
      }),
    });
    if (opts.fatal) void this.flush();
  }

  /** Sends queued events in batches of up to 100. Failed sends are retried with backoff. */
  async flush(): Promise<void> {
    if (this.sending || this.queue.length === 0 || !this.enabled) return;
    if (this.now().getTime() < this.backoffUntil) return;
    this.sending = true;
    try {
      while (this.queue.length > 0) {
        const batch = this.queue.slice(0, MAX_BATCH);
        const ok = await this.send(JSON.stringify({ events: batch }));
        if (!ok) {
          this.failures++;
          const delay = Math.min(5 * 60_000, 5_000 * 2 ** (this.failures - 1));
          this.backoffUntil = this.now().getTime() + delay;
          this.log(`send failed, retrying in ${delay / 1000} s`);
          break;
        }
        this.failures = 0;
        this.backoffUntil = 0;
        this.queue.splice(0, batch.length);
      }
    } finally {
      this.sending = false;
      await this.persist();
    }
  }

  private async send(body: string): Promise<boolean> {
    const url = `${this.opts.endpoint}/v1/events`;
    try {
      if (this.opts.transport) return await this.opts.transport(url, this.opts.key, body);
      const res = await fetch(url, {
        method: "POST",
        headers: { authorization: `Bearer ${this.opts.key}`, "content-type": "application/json" },
        body,
      });
      return res.status < 500 && res.status !== 429;
    } catch {
      return false;
    }
  }

  private async persist() {
    if (!this.opts.storage) return;
    try {
      const p: Persisted = { queue: this.queue, device: this.device, enabled: this.enabled };
      await this.opts.storage.setItem(STORAGE_KEY, JSON.stringify(p));
    } catch {
      // ignore
    }
  }

  /** For tests and debugging. */
  pending(): readonly WireEvent[] {
    return this.queue;
  }
}
