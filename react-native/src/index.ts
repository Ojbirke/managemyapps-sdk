import { AppState, Platform } from "react-native";
import { type ClientOptions, type KeyValueStorage, ManageMyAppsClient, type Props } from "./client.ts";

export { clean, type KeyValueStorage, ManageMyAppsClient, type Props } from "./client.ts";

export const SDK_VERSION = "0.1.0";

export interface StartOptions {
  /** Defaults to https://managemyapps.app */
  endpoint?: string;
  /** Your app's version, e.g. from react-native-device-info or expo-application. */
  appVersion?: string;
  /** Keeps unsent events across restarts, e.g. AsyncStorage from @react-native-async-storage/async-storage. */
  storage?: KeyValueStorage;
  /** Report uncaught JavaScript errors as crashes. Default true. */
  captureErrors?: boolean;
  debug?: boolean;
}

let client: ManageMyAppsClient | undefined;
let subscription: { remove(): void } | undefined;

/**
 * Starts the SDK. Call once, as early as possible:
 *   ManageMyApps.start("mma_pub_…", { storage: AsyncStorage, appVersion: "1.4.0" })
 */
export function start(key: string, options: StartOptions = {}) {
  if (client) return client;
  const platform = Platform.OS === "android" ? "android" : "ios";
  const opts: ClientOptions = {
    key,
    platform,
    endpoint: options.endpoint,
    appVersion: options.appVersion,
    storage: options.storage,
    debug: options.debug,
    sdk: `react-native/${SDK_VERSION}`,
  };
  const c = new ManageMyAppsClient(opts);
  client = c;
  subscription = AppState.addEventListener("change", (state) => {
    if (state === "active") c.foreground();
    else if (state === "background" || state === "inactive") void c.background();
  });
  if (options.captureErrors !== false && typeof ErrorUtils !== "undefined" && ErrorUtils) {
    const previous = ErrorUtils.getGlobalHandler();
    ErrorUtils.setGlobalHandler((error, isFatal) => {
      c.error(error, { fatal: Boolean(isFatal) });
      previous(error, isFatal);
    });
  }
  void c.start();
  return c;
}

/** A screen view. With React Navigation, see trackNavigation below. */
export const screen = (name: string, props?: Props) => client?.screen(name, props);
/** A custom event, e.g. track("signup", { plan: "pro" }). */
export const track = (name: string, props?: Props) => client?.track(name, props);
/** A handled error. */
export const error = (err: unknown) => client?.error(err);
export const flush = () => client?.flush();
/** Turns collection on or off, e.g. from a privacy setting in your app. */
export const setEnabled = (on: boolean) => client?.setEnabled(on);

/**
 * Reports a screen view for each React Navigation route change:
 *   <NavigationContainer ref={ref} onReady={() => trackNavigation(ref)} />
 */
export function trackNavigation(ref: {
  getCurrentRoute(): { name: string } | undefined;
  addListener(event: "state", cb: () => void): () => void;
}) {
  const report = () => {
    const name = ref.getCurrentRoute()?.name;
    if (name) screen(name);
  };
  report();
  return ref.addListener("state", report);
}

/** For tests: forget the running client. */
export function _reset() {
  client?.stop();
  subscription?.remove();
  client = undefined;
  subscription = undefined;
}

export default { start, screen, track, error, flush, setEnabled, trackNavigation };
