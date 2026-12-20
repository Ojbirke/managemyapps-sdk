package app.managemyapps.sdk

import java.io.File

/** Uncaught exceptions are written to disk in the handler and sent on the next launch. */
internal object CrashReporter {
    fun install(dir: File) {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            try {
                val root = generateSequence(e) { it.cause }.last()
                val frame = root.stackTrace.firstOrNull()?.toString()
                val report = mapOf("message" to (root.message ?: root.javaClass.simpleName), "kind" to root.javaClass.simpleName, "frame" to frame)
                File(dir, "crash.json").writeText(Json.write(report))
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, e)
        }
    }

    @Suppress("UNCHECKED_CAST")
    fun sendPending(client: Client, dir: File) {
        val file = File(dir, "crash.json")
        if (!file.exists()) return
        try {
            val r = Json.parse(file.readText()) as Map<String, Any?>
            client.error(r["message"] as String, r["kind"] as String, r["frame"] as String?, fatal = true)
        } catch (_: Exception) {
        } finally {
            file.delete()
        }
    }
}
