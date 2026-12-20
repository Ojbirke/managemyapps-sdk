package app.managemyapps.sdk

import android.app.Activity
import android.app.Application
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import java.io.File

/**
 * ManageMyApps for Android: active users, screens, custom events and crashes.
 *
 * ```kotlin
 * class App : Application() {
 *     override fun onCreate() {
 *         super.onCreate()
 *         ManageMyApps.start(this, "mma_pub_…")
 *     }
 * }
 * ManageMyApps.screen("Settings")
 * ManageMyApps.track("signup", mapOf("plan" to "pro"))
 * ```
 */
object ManageMyApps {
    @Volatile private var client: Client? = null

    @JvmStatic
    @JvmOverloads
    fun start(
        context: Context,
        key: String,
        endpoint: String = "https://managemyapps.app",
        captureCrashes: Boolean = true,
        trackActivities: Boolean = false,
    ) {
        if (client != null) return
        val app = context.applicationContext as Application
        val dir = File(app.filesDir, "managemyapps").apply { mkdirs() }
        val c = Client(key = key, endpoint = endpoint, appVersion = appVersion(app), storeFile = File(dir, "queue.json"))
        client = c
        CrashReporter.sendPending(c, dir)
        c.start()
        if (captureCrashes) CrashReporter.install(dir)
        app.registerActivityLifecycleCallbacks(Lifecycle(c, trackActivities))
        val handler = Handler(Looper.getMainLooper())
        handler.post(object : Runnable {
            override fun run() {
                c.flush()
                handler.postDelayed(this, 15_000)
            }
        })
    }

    private fun appVersion(context: Context): String? = try {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        @Suppress("DEPRECATION")
        val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        listOfNotNull(info.versionName, "($code)").joinToString(" ")
    } catch (_: Exception) {
        null
    }

    /** A screen view. In Compose: `LaunchedEffect(Unit) { ManageMyApps.screen("Settings") }`. */
    @JvmStatic @JvmOverloads
    fun screen(name: String, props: Map<String, Any?>? = null) { client?.screen(name, props) }

    /** A custom event, e.g. `track("purchase", mapOf("amount" to 99))`. Names become snake_case. */
    @JvmStatic @JvmOverloads
    fun track(name: String, props: Map<String, Any?>? = null) { client?.track(name, props) }

    /** A handled error. */
    @JvmStatic
    fun error(t: Throwable) { client?.error(t) }

    /** Turns collection on or off, e.g. from a privacy setting in your app. */
    @JvmStatic
    fun setEnabled(on: Boolean) { client?.setEnabled(on) }

    @JvmStatic
    fun flush() { client?.flush() }

    /** Foreground and background from started activities; optionally one screen view per activity. */
    private class Lifecycle(val c: Client, val trackActivities: Boolean) : Application.ActivityLifecycleCallbacks {
        private var started = 0
        override fun onActivityStarted(activity: Activity) {
            if (started++ == 0) c.foreground()
        }
        override fun onActivityStopped(activity: Activity) {
            if (--started == 0) c.background()
        }
        override fun onActivityResumed(activity: Activity) {
            if (trackActivities) c.screen(activity.javaClass.simpleName.removeSuffix("Activity"))
        }
        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
        override fun onActivityPaused(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
        override fun onActivityDestroyed(activity: Activity) {}
    }
}
