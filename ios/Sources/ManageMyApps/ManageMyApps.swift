import Foundation
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

/// ManageMyApps for iOS: active users, screens, custom events and crashes.
///
/// ```swift
/// ManageMyApps.start(key: "mma_pub_…")
/// ManageMyApps.screen("Settings")
/// ManageMyApps.track("signup", props: ["plan": .string("pro")])
/// ```
public enum ManageMyApps {
    public static let version = "0.1.0"
    private static var client: Client?
    private static var observers: [NSObjectProtocol] = []

    private static var directory: URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("ManageMyApps", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Starts the SDK. Call once, early, e.g. in `application(_:didFinishLaunchingWithOptions:)`
    /// or in your SwiftUI `App` initializer.
    public static func start(
        key: String,
        endpoint: URL = URL(string: "https://managemyapps.app")!,
        captureCrashes: Bool = true
    ) {
        guard client == nil else { return }
        let info = Bundle.main.infoDictionary
        let version = [info?["CFBundleShortVersionString"] as? String, (info?["CFBundleVersion"] as? String).map { "(\($0))" }]
            .compactMap { $0 }.joined(separator: " ")
        let c = Client(
            key: key, endpoint: endpoint, platform: "ios",
            appVersion: version.isEmpty ? nil : version,
            storeURL: directory?.appendingPathComponent("queue.json")
        )
        client = c
        CrashReporter.sendPending(to: c, directory: directory)
        c.start()
        if captureCrashes { CrashReporter.install(directory: directory) }
        observeLifecycle(c)
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in c.flush() }
    }

    private static func observeLifecycle(_ c: Client) {
        #if canImport(UIKit) && !os(watchOS)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            c.foreground()
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            // Ask for a little time so the queue can be sent before the app is suspended.
            var task: UIBackgroundTaskIdentifier = .invalid
            task = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(task) }
            c.background { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) } }
        })
        #endif
    }

    /// A screen view. In SwiftUI: `.onAppear { ManageMyApps.screen("Settings") }`, or `.trackScreen("Settings")`.
    public static func screen(_ name: String, props: Props? = nil) { client?.screen(name, props: props) }

    /// A custom event, e.g. `track("purchase", props: ["amount": .number(99)])`. Names become snake_case.
    public static func track(_ name: String, props: Props? = nil) { client?.track(name, props: props) }

    /// A handled error.
    public static func error(_ error: Error) {
        client?.error(message: String(describing: error), kind: String(describing: type(of: error)))
    }

    /// Turns collection on or off, e.g. from a privacy setting in your app.
    public static func setEnabled(_ on: Bool) { client?.setEnabled(on) }

    public static func flush() { client?.flush() }
}

#if canImport(SwiftUI)
@available(iOS 14.0, macOS 11.0, tvOS 14.0, watchOS 7.0, *)
public extension View {
    /// Reports a screen view when this view appears.
    func trackScreen(_ name: String) -> some View {
        onAppear { ManageMyApps.screen(name) }
    }
}
#endif
