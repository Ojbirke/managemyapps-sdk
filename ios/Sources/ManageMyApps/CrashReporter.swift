import Foundation

/// Uncaught Objective-C exceptions are written to disk in the handler and sent on the next launch.
/// Swift runtime traps and signals are not caught: handling signals safely needs a dedicated
/// crash reporter, and Apple already collects those crashes in Xcode Organizer.
enum CrashReporter {
    struct Report: Codable {
        var message: String
        var kind: String
        var frame: String?
    }

    private static var fileURL: URL?
    private static var previous: (@convention(c) (NSException) -> Void)?

    static func install(directory: URL?) {
        guard let directory else { return }
        fileURL = directory.appendingPathComponent("crash.json")
        previous = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            let frame = exception.callStackSymbols.dropFirst().first(where: { !$0.contains("CoreFoundation") && !$0.contains("libobjc") })
            let report = Report(
                message: exception.reason ?? exception.name.rawValue,
                kind: exception.name.rawValue,
                frame: frame.map { $0.trimmingCharacters(in: .whitespaces) }
            )
            if let url = CrashReporter.fileURL, let data = try? JSONEncoder().encode(report) {
                try? data.write(to: url, options: .atomic)
            }
            CrashReporter.previous?(exception)
        }
    }

    static func sendPending(to client: Client, directory: URL?) {
        guard let url = directory?.appendingPathComponent("crash.json"),
              let data = try? Data(contentsOf: url),
              let r = try? JSONDecoder().decode(Report.self, from: data) else { return }
        try? FileManager.default.removeItem(at: url)
        client.error(message: r.message, kind: r.kind, frame: r.frame, fatal: true)
    }
}
