package app.managemyapps.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.Instant

class ClientTest {
    private val key = "mma_pub_abcdefghijklmnopqrstuvwxyz012345"

    private class Rig(start: String = "2026-05-01T10:00:00Z") {
        var t = Instant.parse(start).toEpochMilli()
        var up = true
        val batches = mutableListOf<List<Map<String, Any?>>>()
        val transport = Transport { url, key, body ->
            assertEquals("https://mma.test/v1/events", url)
            assertTrue(key.startsWith("mma_pub_"))
            if (!up) return@Transport false
            @Suppress("UNCHECKED_CAST")
            batches.add((Json.parse(body) as Map<String, Any?>)["events"] as List<Map<String, Any?>>)
            true
        }
        val all get() = batches.flatten()
    }

    private fun client(r: Rig, store: File? = null, k: String = key) = Client(
        key = k, endpoint = "https://mma.test/", appVersion = "2.1 (40)", sdk = "android/test",
        storeFile = store, transport = r.transport, executor = { it.run() }, now = { r.t },
    )

    @Test fun cleaning() {
        assertEquals("Failed for [email] order [number]", Clean.text("Failed for ola@example.no order 1234567890"))
        assertEquals("sign_up", Clean.eventName("Sign Up!"))
        assertEquals("things", Clean.eventName("42 things"))
        assertNull(Clean.eventName("!!!"))
    }

    @Test fun jsonRoundTrip() {
        val m = mapOf("a" to "x\"y\n", "b" to 1.5, "c" to true, "d" to listOf(1, "z"), "e" to 99)
        val text = Json.write(m)
        assertEquals("""{"a":"x\"y\n","b":1.5,"c":true,"d":[1,"z"],"e":99}""", text)
        assertEquals(mapOf("a" to "x\"y\n", "b" to 1.5, "c" to true, "d" to listOf(1.0, "z"), "e" to 99.0), Json.parse(text))
    }

    @Test fun sessionScreensAndEventsInWireFormat() {
        val r = Rig()
        val c = client(r)
        c.start()
        c.screen("Home")
        c.screen("Home")
        c.track("Match Started", mapOf("league" to "Eliteserien", "email" to "a@b.no"))
        c.flush()
        assertEquals(1, r.batches.size)
        val ev = r.batches[0]
        assertEquals(listOf("session", "pageview", "custom"), ev.map { it["type"] })
        assertEquals("Home", ev[1]["screen"])
        assertEquals("match_started", ev[2]["name"])
        assertEquals("Home", ev[2]["screen"])
        assertEquals(mapOf("league" to "Eliteserien", "email" to "[email]"), ev[2]["props"])
        assertEquals("2026-05-01T10:00:00.000Z", ev[0]["ts"])
        assertTrue(ev.all { it["platform"] == "android" && it["app_version"] == "2.1 (40)" })
        assertEquals(1, ev.map { it["device"] }.toSet().size)
        assertTrue((ev[0]["device"] as String).matches(Regex("[A-Za-z0-9]{22}")))
        assertTrue(c.pending.isEmpty())
    }

    @Test fun newSessionAfterThirtyMinutes() {
        val r = Rig()
        val c = client(r)
        c.start()
        c.background()
        r.t += 10 * 60_000
        c.foreground()
        r.t += 31 * 60_000
        c.foreground()
        c.flush()
        assertEquals(2, r.all.count { it["type"] == "session" })
    }

    @Test fun deviceIdRotatesDaily() {
        val r = Rig("2026-05-01T23:50:00Z")
        val c = client(r)
        c.start()
        r.t += 20 * 60_000
        c.track("tick")
        c.flush()
        assertNotEquals(r.all[0]["device"], r.all[1]["device"])
    }

    @Test fun backoffAndRetry() {
        val r = Rig()
        val c = client(r)
        c.start()
        r.up = false
        c.flush()
        assertEquals(1, c.pending.size)
        r.up = true
        c.flush()
        assertTrue(r.batches.isEmpty())
        r.t += 6_000
        c.flush()
        assertEquals(1, r.batches.size)
    }

    @Test fun batchSizeAndQueueCap() {
        val r = Rig()
        val c = client(r)
        c.start()
        repeat(Client.MAX_QUEUE + 50) { c.track("e") }
        assertEquals(Client.MAX_QUEUE, c.pending.size)
        c.flush()
        assertEquals(listOf(100, 100, 100, 100, 100), r.batches.map { it.size })
    }

    @Test fun persistenceAndOptOut() {
        val store = File.createTempFile("mma", ".json").apply { delete() }
        val r = Rig().apply { up = false }
        val first = client(r, store)
        first.start()
        first.track("offline_event")
        val second = client(Rig(), store)
        second.start()
        assertTrue(second.pending.any { it.name == "offline_event" })
        second.setEnabled(false)
        second.track("ignored")
        assertTrue(second.pending.isEmpty())
        val third = client(Rig(), store)
        third.start()
        third.track("still_off")
        assertTrue(third.pending.isEmpty())
        store.delete()
    }

    @Test fun errorsCrashFileAndSecretKeys() {
        val r = Rig()
        val c = client(r)
        c.start()
        c.error(IllegalStateException("Cannot load user 98765432101 for ola@x.no"), fatal = true)
        c.flush()
        val err = r.all.first { it["type"] == "error" }
        assertEquals("crash", err["name"])
        @Suppress("UNCHECKED_CAST")
        val props = err["props"] as Map<String, Any?>
        assertEquals("Cannot load user [number] for [email]", props["message"])
        assertEquals("IllegalStateException", props["kind"])
        assertEquals(true, props["fatal"])

        val dir = java.nio.file.Files.createTempDirectory("mma").toFile()
        File(dir, "crash.json").writeText("""{"message":"boom","kind":"NullPointerException","frame":"a.b(C.kt:1)"}""")
        val r2 = Rig()
        val c2 = client(r2)
        CrashReporter.sendPending(c2, dir)
        c2.start()
        c2.flush()
        assertEquals("crash", r2.all.first()["name"])
        assertTrue(!File(dir, "crash.json").exists())
        dir.deleteRecursively()

        val bad = client(Rig(), k = "mma_sk_secret")
        bad.start()
        bad.track("x")
        assertTrue(bad.pending.isEmpty())
    }
}
