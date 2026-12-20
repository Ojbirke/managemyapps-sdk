// Minimal types for the parts of react-native this SDK uses, so the package does not need
// react-native installed to typecheck. The real module is a peer dependency.
declare module "react-native" {
  export const Platform: { OS: "ios" | "android" | "web" | "windows" | "macos" };
  export const AppState: {
    addEventListener(type: "change", listener: (state: string) => void): { remove(): void };
  };
}

declare const ErrorUtils:
  | {
      getGlobalHandler(): (error: unknown, isFatal?: boolean) => void;
      setGlobalHandler(handler: (error: unknown, isFatal?: boolean) => void): void;
    }
  | undefined;
