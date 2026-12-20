import XCTest
@testable import ManageMyApps

final class ClientTests: XCTestCase {
    final class Clock { var t = ISO8601DateFormatter().date(from: "2026-05-01T10:00:00Z")! }

    final class Recorder {
        var batches: [[WireEvent]] = []
        var up = true
        var transport: Transport {
            { [unowned self] _, key, body, done in
                XCTAssertTrue(key.hasPrefix("mma_pub_"))
                guard self.up else { return done(false) }
                let decoded = try! JSONDecoder().decode([String: [WireEvent]].self, from: body)
                self.batches.append(decoded["events"]!)
                done(true)
            }
        }
    }

    let key = "mma_pub_abcdefghijklmnopqrstuvwxyz012345"

    func make(_ clock: Clock, _ rec: Recorder, store: URL? = nil) -> Client {
        Client(key: key, appVersion: "2.1 (40)", sdk: "ios/test", storeURL: store, transport: rec.transport, now: { clock.t })
    }

    func testCleaning() {
        XCTAssertEqual(Clean.text("Failed for ola@example.no order 1234567890"), "Failed for [email] order [number]")
        XCTAssertEqual(Clean.eventName("Sign Up!"), "sign_up")
        XCTAssertEqual(Clean.eventName("42 things"), "things")
        XCTAssertNil(Clean.eventName("!!!"))
    }

    func testSessionScreenAndEventsInWireFormat() throws {
        let clock = Clock(), rec = Recorder()
        let c = make(clock, rec)
        c.start()
        c.screen("Home")
        c.screen("Home")
        c.track("Match Started", props: ["league": .string("Eliteserien"), "email": .string("a@b.no")])
        c.flush()
        XCTAssertEqual(rec.batches.count, 1)
        let ev = rec.batches[0]
        XCTAssertEqual(ev.map { $0.type }, ["session", "pageview", "custom"])
        XCTAssertEqual(ev[1].screen, "Home")
        XCTAssertEqual(ev[2].name, "match_started")
        XCTAssertEqual(ev[2].screen, "Home")
        XCTAssertEqual(ev[2].props?["email"], .string("[email]"))
        XCTAssertEqual(Set(ev.map { $0.device }).count, 1)
        XCTAssertEqual(ev[0].device.count, 22)
        XCTAssertTrue(ev.allSatisfy { $0.platform == "ios" && $0.app_version == "2.1 (40)" })
        XCTAssertTrue(c.pending.isEmpty)

        // The JSON uses the server's field names.
        let json = String(data: try JSONEncoder().encode(ev[0]), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"app_version\""))
        XCTAssertTrue(json.contains("\"ts\":\"2026-05-01T10:00:00.000Z\""))
    }

    func testNewSessionAfterThirtyMinutes() {
        let clock = Clock(), rec = Recorder()
        let c = make(clock, rec)
        c.start()
        c.background()
        clock.t += 10 * 60
        c.foreground()
        clock.t += 31 * 60
        c.foreground()
        c.flush()
        XCTAssertEqual(rec.batches.flatMap { $0 }.filter { $0.type == "session" }.count, 2)
    }

    func testDeviceIdRotatesDaily() {
        let clock = Clock(), rec = Recorder()
        clock.t = ISO8601DateFormatter().date(from: "2026-05-01T23:50:00Z")!
        let c = make(clock, rec)
        c.start()
        clock.t += 20 * 60
        c.track("tick")
        c.flush()
        let ev = rec.batches.flatMap { $0 }
        XCTAssertNotEqual(ev[0].device, ev[1].device)
    }

    func testBackoffAndRetry() {
        let clock = Clock(), rec = Recorder()
        let c = make(clock, rec)
        c.start()
        rec.up = false
        c.flush()
        XCTAssertEqual(c.pending.count, 1)
        rec.up = true
        c.flush()
        XCTAssertTrue(rec.batches.isEmpty)
        clock.t += 6
        c.flush()
        XCTAssertEqual(rec.batches.count, 1)
    }

    func testBatchSizeAndQueueCap() {
        let clock = Clock(), rec = Recorder()
        let c = make(clock, rec)
        c.start()
        for _ in 0..<(Client.maxQueue + 50) { c.track("e") }
        XCTAssertEqual(c.pending.count, Client.maxQueue)
        c.flush()
        XCTAssertEqual(rec.batches.map { $0.count }, [100, 100, 100, 100, 100])
    }

    func testPersistenceAndOptOut() {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("mma-\(UUID().uuidString).json")
        let clock = Clock(), rec = Recorder()
        rec.up = false
        let first = make(clock, rec, store: store)
        first.start()
        first.track("offline_event")
        let second = make(clock, Recorder(), store: store)
        second.start()
        XCTAssertTrue(second.pending.contains { $0.name == "offline_event" })
        second.setEnabled(false)
        second.track("ignored")
        XCTAssertTrue(second.pending.isEmpty)
        let third = make(clock, Recorder(), store: store)
        third.start()
        third.track("still_off")
        XCTAssertTrue(third.pending.isEmpty)
        try? FileManager.default.removeItem(at: store)
    }

    func testErrorsAndSecretKeys() {
        let clock = Clock(), rec = Recorder()
        let c = make(clock, rec)
        c.start()
        c.error(message: "Cannot load user 98765432101 for ola@x.no", kind: "DecodingError", fatal: true)
        c.flush()
        let err = rec.batches.flatMap { $0 }.first { $0.type == "error" }
        XCTAssertEqual(err?.name, "crash")
        XCTAssertEqual(err?.props?["message"], .string("Cannot load user [number] for [email]"))
        XCTAssertEqual(err?.props?["fatal"], .bool(true))

        let bad = Client(key: "mma_sk_secret", transport: rec.transport)
        bad.start()
        bad.track("x")
        XCTAssertTrue(bad.pending.isEmpty)
    }
}
