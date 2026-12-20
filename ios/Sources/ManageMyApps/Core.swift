import Foundation

/// One event in the wire format (see sdks/PROTOCOL.md).
public struct WireEvent: Codable, Equatable {
    public var type: String
    public var name: String?
    public var ts: String
    public var platform: String
    public var screen: String?
    public var device: String
    public var app_version: String?
    public var props: [String: PropValue]?
}

/// A property value: text, number or true/false.
public enum PropValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .number(d) }
        else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        }
    }
}

public typealias Props = [String: PropValue]

enum Clean {
    private static let email = try! NSRegularExpression(pattern: "[^\\s@]+@[^\\s@]+")
    private static let longNumber = try! NSRegularExpression(pattern: "\\d{8,}")

    /// Removes email addresses and long digit runs, then caps the length.
    static func text(_ value: String, max: Int = 200) -> String {
        var s = value
        s = email.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[email]")
        s = longNumber.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[number]")
        return String(s.prefix(max))
    }

    /// "Sign Up!" -> "sign_up"; nil when nothing usable is left.
    static func eventName(_ name: String) -> String? {
        var out = ""
        var lastUnderscore = false
        for ch in name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") {
                out.append(ch)
                lastUnderscore = ch == "_"
            } else if !lastUnderscore {
                out.append("_")
                lastUnderscore = true
            }
        }
        while let f = out.first, !(f.isASCII && f.isLetter) { out.removeFirst() }
        while out.hasSuffix("_") { out.removeLast() }
        let n = String(out.prefix(50))
        return n.isEmpty ? nil : n
    }

    static func props(_ props: Props?) -> Props? {
        guard let props else { return nil }
        var out: Props = [:]
        for (k, v) in props.sorted(by: { $0.key < $1.key }).prefix(10) {
            let key = String(k.prefix(40))
            switch v {
            case .string(let s): out[key] = .string(text(s))
            case .number(let d) where d.isFinite: out[key] = .number(d)
            case .number: continue
            case .bool: out[key] = v
            }
        }
        return out.isEmpty ? nil : out
    }
}

/// Sends one batch. Calls back true when the server accepted it.
public typealias Transport = (_ url: URL, _ key: String, _ body: Data, _ done: @escaping (Bool) -> Void) -> Void

/// Platform-neutral client: queue, sessions, daily device id, cleaning and sending.
/// `ManageMyApps` wires it to the app lifecycle; tests use it directly.
public final class Client {
    public static let sessionTimeout: TimeInterval = 30 * 60
    public static let maxQueue = 500
    public static let maxBatch = 100

    struct Persisted: Codable {
        var queue: [WireEvent]
        var deviceDay: String?
        var deviceId: String?
        var enabled: Bool?
    }

    let key: String
    let endpoint: URL
    let platform: String
    let appVersion: String?
    let sdk: String
    let storeURL: URL?
    let transport: Transport
    var now: () -> Date

    private let lock = NSLock()
    private(set) var queue: [WireEvent] = []
    private var deviceDay: String?
    private var deviceId: String?
    private(set) var enabled = true
    private var lastActivity: Date?
    private var currentScreen: String?
    private var sending = false
    private var failures = 0
    private var backoffUntil: Date?
    private(set) var started = false

    public init(
        key: String,
        endpoint: URL = URL(string: "https://managemyapps.app")!,
        platform: String = "ios",
        appVersion: String? = nil,
        sdk: String = "ios/\(ManageMyApps.version)",
        storeURL: URL? = nil,
        transport: Transport? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.key = key
        self.endpoint = endpoint
        self.platform = platform
        self.appVersion = appVersion
        self.sdk = sdk
        self.storeURL = storeURL
        self.transport = transport ?? Client.urlSessionTransport
        self.now = now
    }

    static let urlSessionTransport: Transport = { url, key, body, done in
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { _, response, error in
            guard error == nil, let http = response as? HTTPURLResponse else { return done(false) }
            done(http.statusCode < 500 && http.statusCode != 429)
        }.resume()
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static func utcDay(_ d: Date) -> String {
        String(isoFormatter.string(from: d).prefix(10))
    }

    /// Loads the saved queue and starts a session. Refuses keys that are not publishable.
    public func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        guard key.hasPrefix("mma_pub_") else {
            enabled = false
            lock.unlock()
            print("[ManageMyApps] Use a publishable key (mma_pub_…). Events are not sent.")
            return
        }
        if let url = storeURL, let data = try? Data(contentsOf: url),
           let p = try? JSONDecoder().decode(Persisted.self, from: data) {
            queue = Array((p.queue + queue).suffix(Client.maxQueue))
            deviceDay = p.deviceDay
            deviceId = p.deviceId
            enabled = p.enabled ?? true
        }
        lock.unlock()
        foreground()
    }

    public func setEnabled(_ on: Bool) {
        lock.lock()
        enabled = on
        if !on { queue.removeAll() }
        lock.unlock()
        persist()
    }

    /// Daily device id: random, replaced every UTC day, never derived from the device.
    private func currentDeviceId() -> String {
        let day = Client.utcDay(now())
        if deviceDay != day || deviceId == nil {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
            deviceId = String((0..<22).map { _ in alphabet[Int.random(in: 0..<62)] })
            deviceDay = day
        }
        return deviceId!
    }

    func push(type: String, name: String? = nil, screen: String? = nil, props: Props? = nil) {
        lock.lock()
        guard enabled else { lock.unlock(); return }
        let t = now()
        queue.append(WireEvent(
            type: type, name: name, ts: Client.isoFormatter.string(from: t), platform: platform,
            screen: screen, device: currentDeviceId(),
            app_version: appVersion.map { String($0.prefix(40)) }, props: props
        ))
        if queue.count > Client.maxQueue { queue.removeFirst(queue.count - Client.maxQueue) }
        lastActivity = t
        lock.unlock()
        persist()
    }

    /// The app came to the foreground: a new session after 30 minutes away.
    public func foreground() {
        let t = now()
        lock.lock()
        let isNew = lastActivity.map { t.timeIntervalSince($0) > Client.sessionTimeout } ?? true
        lock.unlock()
        if isNew { push(type: "session", name: "start", props: ["sdk": .string(sdk)]) }
        lock.lock()
        lastActivity = t
        lock.unlock()
    }

    /// The app went to the background: send what is queued.
    public func background(done: (() -> Void)? = nil) {
        lock.lock()
        lastActivity = now()
        lock.unlock()
        flush(done: done)
    }

    public func screen(_ name: String, props: Props? = nil) {
        let s = Clean.text(name.trimmingCharacters(in: .whitespacesAndNewlines), max: 100)
        lock.lock()
        let same = s.isEmpty || s == currentScreen
        if !same { currentScreen = s }
        lock.unlock()
        if !same { push(type: "pageview", screen: s, props: Clean.props(props)) }
    }

    public func track(_ name: String, props: Props? = nil) {
        guard let n = Clean.eventName(name) else { return }
        lock.lock()
        let s = currentScreen
        lock.unlock()
        push(type: "custom", name: n, screen: s, props: Clean.props(props))
    }

    public func error(message: String, kind: String, frame: String? = nil, fatal: Bool = false) {
        var p: Props = ["message": .string(message), "kind": .string(kind), "fatal": .bool(fatal)]
        if let frame { p["frame"] = .string(frame) }
        lock.lock()
        let s = currentScreen
        lock.unlock()
        push(type: "error", name: fatal ? "crash" : "exception", screen: s, props: Clean.props(p))
    }

    /// Sends queued events in batches of up to 100, with backoff after a failure.
    public func flush(done: (() -> Void)? = nil) {
        lock.lock()
        if sending || queue.isEmpty || !enabled || (backoffUntil.map { now() < $0 } ?? false) {
            lock.unlock()
            done?()
            return
        }
        sending = true
        let batch = Array(queue.prefix(Client.maxBatch))
        lock.unlock()

        let body = (try? JSONEncoder().encode(["events": batch])) ?? Data()
        transport(endpoint.appendingPathComponent("v1/events"), key, body) { [weak self] ok in
            guard let self else { return }
            self.lock.lock()
            self.sending = false
            if ok {
                self.queue.removeFirst(min(batch.count, self.queue.count))
                self.failures = 0
                self.backoffUntil = nil
            } else {
                self.failures += 1
                let delay = min(300, 5 * pow(2, Double(self.failures - 1)))
                self.backoffUntil = self.now().addingTimeInterval(delay)
            }
            let more = ok && !self.queue.isEmpty
            self.lock.unlock()
            self.persist()
            if more { self.flush(done: done) } else { done?() }
        }
    }

    func persist() {
        guard let url = storeURL else { return }
        lock.lock()
        let p = Persisted(queue: queue, deviceDay: deviceDay, deviceId: deviceId, enabled: enabled)
        lock.unlock()
        if let data = try? JSONEncoder().encode(p) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public var pending: [WireEvent] {
        lock.lock()
        defer { lock.unlock() }
        return queue
    }
}
