package app.managemyapps.sdk

import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** One event in the wire format (see sdks/PROTOCOL.md). */
data class WireEvent(
    val type: String,
    val name: String? = null,
    val ts: String,
    val platform: String,
    val screen: String? = null,
    val device: String,
    val appVersion: String? = null,
    val props: Map<String, Any>? = null,
) {
    internal fun toMap(): Map<String, Any> = buildMap {
        put("type", type)
        name?.let { put("name", it) }
        put("ts", ts)
        put("platform", platform)
        screen?.let { put("screen", it) }
        put("device", device)
        appVersion?.let { put("app_version", it) }
        props?.let { put("props", it) }
    }

    internal companion object {
        @Suppress("UNCHECKED_CAST")
        fun fromMap(m: Map<String, Any?>) = WireEvent(
            type = m["type"] as String,
            name = m["name"] as String?,
            ts = m["ts"] as String,
            platform = m["platform"] as String,
            screen = m["screen"] as String?,
            device = m["device"] as String,
            appVersion = m["app_version"] as String?,
            props = (m["props"] as Map<String, Any>?),
        )
    }
}

internal object Clean {
    private val email = Regex("[^\\s@]+@[^\\s@]+")
    private val longNumber = Regex("\\d{8,}")

    /** Removes email addresses and long digit runs, then caps the length. */
    fun text(value: String, max: Int = 200): String =
        value.replace(email, "[email]").replace(longNumber, "[number]").take(max)

    /** "Sign Up!" -> "sign_up"; null when nothing usable is left. */
    fun eventName(name: String): String? {
        val n = name.trim().lowercase(Locale.ROOT)
            .replace(Regex("[^a-z0-9_]+"), "_")
            .replace(Regex("^[^a-z]+"), "")
            .trimEnd('_')
            .take(50)
        return n.ifEmpty { null }
    }

    fun props(props: Map<String, Any?>?): Map<String, Any>? {
        if (props == null) return null
        val out = LinkedHashMap<String, Any>()
        for ((k, v) in props.entries.take(10)) {
            val key = k.take(40)
            when (v) {
                is String -> out[key] = text(v)
                is Boolean -> out[key] = v
                is Number -> if (v.toDouble().isFinite()) out[key] = v
                else -> {}
            }
        }
        return out.ifEmpty { null }
    }
}

/** Sends one batch synchronously. Returns true when the server accepted it. */
fun interface Transport {
    fun send(url: String, key: String, body: String): Boolean
}

/**
 * Platform-neutral client: queue, sessions, daily device id, cleaning and sending.
 * [ManageMyApps] wires it to the Android lifecycle; tests use it directly.
 */
class Client(
    private val key: String,
    endpoint: String = "https://managemyapps.app",
    private val platform: String = "android",
    private val appVersion: String? = null,
    private val sdk: String = "android/${BuildConfig.SDK_VERSION}",
    private val storeFile: File? = null,
    private val transport: Transport = HttpTransport,
    private val executor: Executor = Executors.newSingleThreadExecutor { r -> Thread(r, "managemyapps").apply { isDaemon = true } },
    private val now: () -> Long = System::currentTimeMillis,
) {
    companion object {
        const val SESSION_TIMEOUT_MS = 30 * 60_000L
        const val MAX_QUEUE = 500
        const val MAX_BATCH = 100
        private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    }

    private val endpoint = endpoint.trimEnd('/')
    private val lock = Any()
    private val queue = ArrayList<WireEvent>()
    private var deviceDay: String? = null
    private var deviceId: String? = null
    var enabled = true
        private set
    private var lastActivity = 0L
    private var currentScreen: String? = null
    private var sending = false
    private var failures = 0
    private var backoffUntil = 0L
    private var started = false
    private val random = java.security.SecureRandom()

    private fun iso(t: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT)
        .apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(t))

    /** Loads the saved queue and starts a session. Refuses keys that are not publishable. */
    fun start() {
        synchronized(lock) {
            if (started) return
            started = true
            if (!key.startsWith("mma_pub_")) {
                enabled = false
                System.err.println("[ManageMyApps] Use a publishable key (mma_pub_…). Events are not sent.")
                return
            }
            load()
        }
        foreground()
    }

    @Suppress("UNCHECKED_CAST")
    private fun load() {
        val file = storeFile ?: return
        try {
            if (!file.exists()) return
            val p = Json.parse(file.readText()) as Map<String, Any?>
            val saved = (p["queue"] as List<Map<String, Any?>>?)?.map(WireEvent::fromMap) ?: emptyList()
            val merged = (saved + queue).takeLast(MAX_QUEUE)
            queue.clear(); queue.addAll(merged)
            deviceDay = p["deviceDay"] as String?
            deviceId = p["deviceId"] as String?
            enabled = p["enabled"] as Boolean? ?: true
        } catch (_: Exception) {
            // A broken file must never break the app.
        }
    }

    private fun persist() {
        val file = storeFile ?: return
        val json = synchronized(lock) {
            Json.write(mapOf("queue" to queue.map { it.toMap() }, "deviceDay" to deviceDay, "deviceId" to deviceId, "enabled" to enabled))
        }
        try {
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(json)
            if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
        } catch (_: Exception) {
        }
    }

    fun setEnabled(on: Boolean) {
        synchronized(lock) {
            enabled = on
            if (!on) queue.clear()
        }
        persist()
    }

    /** Daily device id: random, replaced every UTC day, never derived from the device. */
    private fun currentDeviceId(t: Long): String {
        val day = iso(t).take(10)
        if (deviceDay != day || deviceId == null) {
            deviceId = (1..22).map { ALPHABET[random.nextInt(62)] }.joinToString("")
            deviceDay = day
        }
        return deviceId!!
    }

    internal fun push(type: String, name: String? = null, screen: String? = null, props: Map<String, Any>? = null) {
        synchronized(lock) {
            if (!enabled) return
            val t = now()
            queue.add(WireEvent(type, name, iso(t), platform, screen, currentDeviceId(t), appVersion?.take(40), props))
            while (queue.size > MAX_QUEUE) queue.removeAt(0)
            lastActivity = t
        }
        persist()
    }

    /** The app came to the foreground: a new session after 30 minutes away. */
    fun foreground() {
        val t = now()
        val isNew = synchronized(lock) { lastActivity == 0L || t - lastActivity > SESSION_TIMEOUT_MS }
        if (isNew) push("session", "start", props = mapOf("sdk" to sdk))
        synchronized(lock) { lastActivity = t }
    }

    /** The app went to the background: send what is queued. */
    fun background() {
        synchronized(lock) { lastActivity = now() }
        flush()
    }

    fun screen(name: String, props: Map<String, Any?>? = null) {
        val s = Clean.text(name.trim(), 100)
        val changed = synchronized(lock) {
            if (s.isEmpty() || s == currentScreen) false else { currentScreen = s; true }
        }
        if (changed) push("pageview", screen = s, props = Clean.props(props))
    }

    fun track(name: String, props: Map<String, Any?>? = null) {
        val n = Clean.eventName(name) ?: return
        push("custom", n, synchronized(lock) { currentScreen }, Clean.props(props))
    }

    fun error(message: String, kind: String, frame: String? = null, fatal: Boolean = false) {
        val p = mutableMapOf<String, Any?>("message" to message, "kind" to kind, "fatal" to fatal)
        if (frame != null) p["frame"] = frame
        push("error", if (fatal) "crash" else "exception", synchronized(lock) { currentScreen }, Clean.props(p))
    }

    fun error(t: Throwable, fatal: Boolean = false) {
        val frame = t.stackTrace.firstOrNull()?.toString()
        error(t.message ?: t.javaClass.simpleName, t.javaClass.simpleName, frame, fatal)
    }

    /** Sends queued events in batches of up to 100 on the SDK's own thread, with backoff after a failure. */
    fun flush() {
        executor.execute { drain() }
    }

    private fun drain() {
        while (true) {
            val batch = synchronized(lock) {
                if (sending || queue.isEmpty() || !enabled || now() < backoffUntil) return
                sending = true
                ArrayList(queue.take(MAX_BATCH))
            }
            val body = Json.write(mapOf("events" to batch.map { it.toMap() }))
            val ok = try { transport.send("$endpoint/v1/events", key, body) } catch (_: Exception) { false }
            synchronized(lock) {
                sending = false
                if (ok) {
                    repeat(minOf(batch.size, queue.size)) { queue.removeAt(0) }
                    failures = 0
                    backoffUntil = 0
                } else {
                    failures++
                    val delay = minOf(300_000L, 5_000L shl (failures - 1).coerceAtMost(10))
                    backoffUntil = now() + delay
                }
            }
            persist()
            if (!ok) return
        }
    }

    val pending: List<WireEvent> get() = synchronized(lock) { ArrayList(queue) }
}

internal object HttpTransport : Transport {
    override fun send(url: String, key: String, body: String): Boolean {
        val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        return try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 15_000
            conn.readTimeout = 20_000
            conn.doOutput = true
            conn.setRequestProperty("Authorization", "Bearer $key")
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("User-Agent", "managemyapps-android/${BuildConfig.SDK_VERSION}")
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            code < 500 && code != 429
        } finally {
            conn.disconnect()
        }
    }
}
