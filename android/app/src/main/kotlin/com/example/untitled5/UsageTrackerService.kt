package com.example.untitled5

import android.app.*
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Base64
import android.util.Log
import androidx.core.app.NotificationCompat
import com.google.android.gms.tasks.Tasks
import com.google.firebase.FirebaseApp
import com.google.firebase.firestore.FirebaseFirestore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.*
import java.util.concurrent.ConcurrentHashMap

class UsageTrackerService : Service() {

    companion object {
        const val CHANNEL_ID = "usage_tracker_channel"
        const val NOTIFICATION_ID = 1001
        const val TAG = "UsageTrackerService"
        const val UPLOAD_INTERVAL = 30_000L
        const val ICON_SIZE_PX = 96
        const val BACKFILL_DAYS = 30

        const val MIN_SESSION_MS = 0L

        // Apps used for at least 1 second are reported (like "View All" in Digital Wellbeing).
        const val MIN_REPORT_MS = 1_000L
        const val EVENT_RETENTION_DAYS = 7

        // Bump this whenever the calculation changes. Old stored days are recomputed
        // (if Android still has their events) when their version is lower.
        const val ALGO_VERSION = 2L

        const val MAX_TOTAL_HOURS = 23L
        const val MAX_TOTAL_MS = MAX_TOTAL_HOURS * 3600_000L

        const val SCREEN_LIMIT_MINS = 240
        const val SCREEN_OVER_MINS = 360
        const val FOCUS_EXCELLENT_MINS = 60
        const val FOCUS_GOOD_MINS = 30
        const val FOCUS_LOW_MINS = 10
        const val SLEEP_LOW_MINS = 10
        const val SLEEP_MODERATE_MINS = 30
        const val CONTINUOUS_ALERT_MINS = 40

        const val JOB_ID_PERIODIC = 42
        const val JOB_ID_EOD = 43

        const val TIMER_PREFS_NAME = "AppTimerPrefs"
        const val TIMER_KEY = "timer_map"

        const val SLEEP_WINDOW_END_HOUR = 6

        // Safety net only: an activity "resumed" with no pause / screen-off / keyguard /
        // shutdown event for longer than this is treated as orphaned (missed event).
        const val ORPHAN_SESSION_CAP_MS = 6 * 3600_000L

        // Raw UsageEvents types (literals so we don't depend on compile SDK level).
        private const val EV_RESUMED = 1                 // ACTIVITY_RESUMED / MOVE_TO_FOREGROUND
        private const val EV_PAUSED = 2                  // ACTIVITY_PAUSED  / MOVE_TO_BACKGROUND
        private const val EV_SCREEN_INTERACTIVE = 15
        private const val EV_SCREEN_NON_INTERACTIVE = 16
        private const val EV_KEYGUARD_SHOWN = 17
        private const val EV_KEYGUARD_HIDDEN = 18
        private const val EV_STOPPED = 23                // ACTIVITY_STOPPED
        private const val EV_SHUTDOWN = 26               // DEVICE_SHUTDOWN

        // Two segments of the same app closer than this are one session.
        private const val SESSION_GAP_MS = 2_000L
        private const val CONTINUOUS_GAP_MS = 5_000L
        private const val LOOKBACK_MS = ORPHAN_SESSION_CAP_MS

        // Packages that commonly run Custom Tabs / embedded WebViews on behalf of another
        // app (ads, "open in browser" links, embedded livestream chrome). A short session of
        // one of these, bracketed by the same app on both sides, is folded into that app
        // instead of being reported separately — see reattributeBracketedBrowserSessions().
        private val BROWSER_HOST_PACKAGES = setOf(
            "com.android.chrome", "com.android.webview", "com.google.android.webview",
            "com.android.browser", "com.sec.android.app.sbrowser"
        )
        private const val BRACKETED_BROWSER_FOLD_MS = 2 * 60_000L

        // The Google app opening search results in a Chrome Custom Tab is near-certain
        // (not just a plausible guess like other apps), so it gets a longer fold window.
        private val EXTENDED_FOLD_BRACKETS = setOf("com.google.android.googlequicksearchbox")
        private const val EXTENDED_BRACKETED_BROWSER_FOLD_MS = 10 * 60_000L

        // Only things Digital Wellbeing also ignores: launchers, System UI, recents and the
        // bare "android" package. Everything else (Settings, Phone, photo editors, Play
        // services...) is real foreground time and is now counted.
        private val EXCLUDED_PACKAGES = setOf(
            "com.miui.home", "com.android.launcher", "com.android.launcher2", "com.android.launcher3",
            "com.google.android.apps.nexuslauncher", "com.sec.android.app.launcher", "com.oneplus.launcher",
            "com.oppo.launcher", "com.realme.launcher", "com.vivo.launcher", "com.asus.launcher",
            "com.huawei.android.launcher", "com.nothing.launcher", "com.hihonor.android.launcher",
            "com.lge.launcher3", "com.tcl.launcher", "com.transsion.launcher", "com.itel.launcher",
            "com.infinix.launcher", "com.android.systemui", "com.miui.home.recents",
            "com.android.systemui.recents", "com.samsung.android.app.recents",
            "com.android.internal.systemui", "android"
        )

        data class AppSession(
            val startTime: Long,
            val endTime: Long,
            val durationMs: Long
        )

        /** One continuous stretch of a single app being in the foreground. */
        data class Seg(val pkg: String, val start: Long, val end: Long)

        class UsageResult(val raw: List<Seg>, val pickups: Int) {
            /** ms per package (uses raw segments so no gap time is ever added). */
            fun usageMap(): Map<String, Long> {
                val m = mutableMapOf<String, Long>()
                raw.forEach { m[it.pkg] = (m[it.pkg] ?: 0L) + (it.end - it.start) }
                return m
            }

            /** Adjacent segments of the same app (gap <= gapMs) joined into sessions. */
            fun merged(gapMs: Long): List<Seg> {
                val out = mutableListOf<Seg>()
                for (s in raw.sortedBy { it.start }) {
                    val last = out.lastOrNull()
                    if (last != null && last.pkg == s.pkg && s.start - last.end <= gapMs) {
                        out[out.size - 1] = Seg(last.pkg, last.start, maxOf(last.end, s.end))
                    } else out.add(s)
                }
                return out
            }
        }

        /**
         * Single source of truth for all usage numbers (same approach Digital Wellbeing uses):
         *  - only ONE app can be in the foreground at a time
         *  - an app session ends on: pause/stop of its last activity, another app resuming
         *    (including launcher / system UI), screen off, keyguard shown, device shutdown
         *  - a session still open at "now" only counts while the screen is interactive
         */
        fun computeUsage(context: Context, windowStart: Long, windowEnd: Long): UsageResult {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val raw = mutableListOf<Seg>()
            var pickups = 0
            var lastPickup = 0L
            var openPkg: String? = null
            var openStart = 0L
            val openClasses = mutableSetOf<String>()
            var lastEventTs = windowStart

            fun addClipped(pkg: String, start: Long, end: Long) {
                val s = maxOf(start, windowStart)
                val e = minOf(end, windowEnd)
                if (e > s) raw.add(Seg(pkg, s, e))
            }

            fun closeOpen(ts: Long) {
                val p = openPkg
                if (p != null) addClipped(p, openStart, minOf(ts, openStart + ORPHAN_SESSION_CAP_MS))
                openPkg = null
                openClasses.clear()
            }

            try {
                val iter = usm.queryEvents(windowStart - LOOKBACK_MS, windowEnd)
                val ev = UsageEvents.Event()
                while (iter.hasNextEvent()) {
                    iter.getNextEvent(ev)
                    val ts = ev.timeStamp
                    val type = ev.eventType
                    val pkg = ev.packageName ?: ""
                    lastEventTs = ts

                    if (ts in windowStart..windowEnd &&
                        (type == EV_KEYGUARD_HIDDEN || type == EV_SCREEN_INTERACTIVE)) {
                        if (ts - lastPickup > 10_000L) { pickups++; lastPickup = ts }
                    }

                    when (type) {
                        EV_RESUMED -> {
                            if (pkg in EXCLUDED_PACKAGES || pkg.isEmpty()) {
                                // launcher / system UI in front => whatever was open is now hidden
                                closeOpen(ts)
                            } else {
                                if (openPkg != null && openPkg != pkg) closeOpen(ts)
                                if (openPkg == null) { openPkg = pkg; openStart = ts; openClasses.clear() }
                                ev.className?.let { openClasses.add(it) }
                            }
                        }
                        EV_PAUSED, EV_STOPPED -> {
                            if (pkg == openPkg) {
                                ev.className?.let { openClasses.remove(it) }
                                if (openClasses.isEmpty()) closeOpen(ts)
                            }
                        }
                        EV_SCREEN_NON_INTERACTIVE, EV_KEYGUARD_SHOWN, EV_SHUTDOWN -> closeOpen(ts)
                    }
                }

                val op = openPkg
                if (op != null) {
                    var end = windowEnd
                    val live = windowEnd >= System.currentTimeMillis() - 10_000L
                    if (live) {
                        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                        if (!pm.isInteractive) end = minOf(end, maxOf(lastEventTs, openStart))
                    }
                    end = minOf(end, openStart + ORPHAN_SESSION_CAP_MS)
                    addClipped(op, openStart, end)
                }
            } catch (e: Exception) {
                Log.e(TAG, "computeUsage error: ${e.message}")
            }

            // Picture-in-picture: the app above only ever has ONE package "resumed" at a
            // time, so an app playing video in a small PiP window while another app is in
            // full-screen foreground loses that time entirely. Add it back in separately —
            // it legitimately overlaps the segment of whichever app is actually foreground.
            // Defensively subtract any overlap with that SAME package's own normally-tracked
            // segments first, so a detection glitch can never double-count its time.
            try {
                PipUsageTracker.getPipSegmentsForWindow(context, windowStart, windowEnd).forEach { seg ->
                    if (seg.pkg in EXCLUDED_PACKAGES || seg.pkg == context.packageName) return@forEach
                    var pieces = listOf(seg.start to seg.end)
                    raw.filter { it.pkg == seg.pkg }.forEach { existing ->
                        pieces = pieces.flatMap { (s, e) ->
                            if (existing.end <= s || existing.start >= e) listOf(s to e)
                            else listOfNotNull(
                                if (existing.start > s) s to existing.start else null,
                                if (existing.end < e) existing.end to e else null
                            )
                        }
                    }
                    pieces.forEach { (s, e) -> if (e > s) raw.add(Seg(seg.pkg, s, e)) }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error merging PiP segments: ${e.message}")
            }

            // Floor against Android's own per-app totals (what Digital Wellbeing reads) for
            // "today". Event replay can lose time to ad activities, PiP, or missed events;
            // if the system reports more foreground time for a package, add back the gap.
            try {
                val cal0 = Calendar.getInstance().apply { timeInMillis = windowStart }
                val isDayStart = cal0.get(Calendar.HOUR_OF_DAY) == 0 && cal0.get(Calendar.MINUTE) == 0 &&
                    cal0.get(Calendar.SECOND) == 0
                if (isDayStart && windowEnd - windowStart <= 86_400_000L + 3_600_000L) {
                    val stats = usageMapViaStats(context, windowStart, windowEnd)
                    val mine = mutableMapOf<String, Long>()
                    raw.forEach { mine[it.pkg] = (mine[it.pkg] ?: 0L) + (it.end - it.start) }
                    stats.forEach { (pkg, sysMs) ->
                        if (pkg == context.packageName) return@forEach
                        val gap = sysMs - (mine[pkg] ?: 0L)
                        if (gap >= 5_000L) {
                            val anchor = raw.filter { it.pkg == pkg }.maxOfOrNull { it.end } ?: windowEnd
                            val end = minOf(anchor, windowEnd)
                            val start = maxOf(windowStart, end - gap)
                            if (end > start) raw.add(Seg(pkg, start, end))
                            Log.d(TAG, "USAGE_FLOOR pkg=$pkg addedMs=${end - start} sysMs=$sysMs")
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error applying usage floor: ${e.message}")
            }

            return UsageResult(reattributeBracketedBrowserSessions(raw), pickups)
        }

        /**
         * Folds a short browser/WebView segment into the app that runs immediately before
         * AND after it (same package on both sides) — the common signature of a Custom Tab
         * or embedded WebView opened by that app (ads, in-app links, embedded video chrome)
         * rather than the user deliberately switching to the browser. Sorted by start first
         * so list-adjacency means time-adjacency (PiP segments are appended out of order).
         */
        private fun reattributeBracketedBrowserSessions(raw: List<Seg>): List<Seg> {
            if (raw.size < 3) return raw
            val out = raw.sortedBy { it.start }.toMutableList()
            for (i in 1 until out.size - 1) {
                val cur = out[i]
                if (cur.pkg !in BROWSER_HOST_PACKAGES) continue
                val prev = out[i - 1]
                val next = out[i + 1]
                if (prev.pkg != next.pkg || prev.pkg in BROWSER_HOST_PACKAGES) continue
                val foldLimit = if (prev.pkg in EXTENDED_FOLD_BRACKETS)
                    EXTENDED_BRACKETED_BROWSER_FOLD_MS else BRACKETED_BROWSER_FOLD_MS
                if (cur.end - cur.start > foldLimit) continue
                out[i] = Seg(prev.pkg, cur.start, cur.end)
            }
            return out
        }

        // ---------- Live foreground tracker (incremental, replaces the 2-second window) ----------
        private val fgLock = Any()
        private var fgPkg: String? = null
        private val fgClasses = mutableSetOf<String>()
        private var fgCursor = 0L

        /**
         * Returns the app currently in the foreground (null for launcher / system UI / screen off).
         * Keeps state between calls and only reads NEW events, so an app that has been in front
         * for minutes is still reported correctly.
         */
        fun currentForeground(context: Context): String? = synchronized(fgLock) {
            try {
                val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
                val now = System.currentTimeMillis()
                val from = if (fgCursor == 0L) now - LOOKBACK_MS else fgCursor
                val iter = usm.queryEvents(from, now + 1000L)
                val ev = UsageEvents.Event()
                while (iter.hasNextEvent()) {
                    iter.getNextEvent(ev)
                    val pkg = ev.packageName ?: ""
                    when (ev.eventType) {
                        EV_RESUMED -> {
                            if (pkg in EXCLUDED_PACKAGES || pkg.isEmpty()) {
                                fgPkg = null; fgClasses.clear()
                            } else {
                                if (fgPkg != pkg) { fgPkg = pkg; fgClasses.clear() }
                                ev.className?.let { fgClasses.add(it) }
                            }
                        }
                        EV_PAUSED, EV_STOPPED -> {
                            if (pkg == fgPkg) {
                                ev.className?.let { fgClasses.remove(it) }
                                if (fgClasses.isEmpty()) fgPkg = null
                            }
                        }
                        EV_SCREEN_NON_INTERACTIVE, EV_KEYGUARD_SHOWN, EV_SHUTDOWN -> {
                            fgPkg = null; fgClasses.clear()
                        }
                    }
                }
                // overlap by 1s so late-delivered events are never missed (replay is idempotent)
                fgCursor = now - 1000L
                val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                if (!pm.isInteractive) { fgPkg = null; fgClasses.clear() }
            } catch (e: Exception) {
                Log.e(TAG, "currentForeground error: ${e.message}")
            }
            fgPkg
        }

        private fun addHourly(arr: LongArray, segs: List<Seg>) {
            val cal = Calendar.getInstance()
            for (s in segs) {
                var t = s.start
                while (t < s.end) {
                    cal.timeInMillis = t
                    val h = cal.get(Calendar.HOUR_OF_DAY)
                    cal.set(Calendar.MINUTE, 0); cal.set(Calendar.SECOND, 0); cal.set(Calendar.MILLISECOND, 0)
                    cal.add(Calendar.HOUR_OF_DAY, 1)
                    val next = minOf(maxOf(cal.timeInMillis, t + 1), s.end)
                    arr[h] += next - t
                    t = next
                }
            }
        }

        private fun continuousFrom(r: UsageResult): Map<String, Int> {
            val res = mutableMapOf<String, Int>()
            r.merged(CONTINUOUS_GAP_MS).forEach { s ->
                val mins = ((s.end - s.start) / 60_000L).toInt()
                if (mins >= CONTINUOUS_ALERT_MINS && mins > (res[s.pkg] ?: 0)) res[s.pkg] = mins
            }
            return res
        }

        private fun usageMapViaStats(context: Context, windowStart: Long, windowEnd: Long): Map<String, Long> {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val res = mutableMapOf<String, Long>()
            val windowDurMs = windowEnd - windowStart
            try {
                usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, windowStart - 1000, windowEnd + 1000)?.forEach { st ->
                    val pkg = st.packageName ?: return@forEach
                    if (pkg in EXCLUDED_PACKAGES) return@forEach
                    if (st.firstTimeStamp < windowStart - 60_000L || st.firstTimeStamp >= windowEnd) return@forEach
                    val ms = st.totalTimeInForeground.coerceAtMost(windowDurMs)
                    if (ms > (res[pkg] ?: 0L)) res[pkg] = ms
                }
            } catch (e: Exception) { Log.e(TAG, "usageStats error: ${e.message}") }
            return res
        }

        fun getUsageMapForWindowStatic(context: Context, windowStart: Long, windowEnd: Long): Map<String, Long> {
            val daysAgo = ((System.currentTimeMillis() - windowStart) / 86_400_000L).toInt()
            val map = if (daysAgo < EVENT_RETENTION_DAYS)
                computeUsage(context, windowStart, minOf(windowEnd, System.currentTimeMillis())).usageMap()
            else usageMapViaStats(context, windowStart, windowEnd)
            return map.filter { it.value >= MIN_REPORT_MS }
        }

        fun getAppSessionsForWindow(context: Context, pkg: String, windowStart: Long, windowEnd: Long): List<AppSession> {
            return try {
                computeUsage(context, windowStart, windowEnd).merged(SESSION_GAP_MS)
                    .filter { it.pkg == pkg }
                    .map { AppSession(it.start, it.end, it.end - it.start) }
                    .sortedBy { it.startTime }
            } catch (e: Exception) {
                Log.e(TAG, "Error getting sessions: ${e.message}")
                emptyList()
            }
        }

        fun buildSessionsJson(sessions: List<AppSession>): JSONObject {
            val sessionsArray = org.json.JSONArray()
            val timeFormat = SimpleDateFormat("hh:mm a", Locale.getDefault())

            sessions.forEach { session ->
                val startCalendar = Calendar.getInstance().apply { timeInMillis = session.startTime }
                val endCalendar = Calendar.getInstance().apply { timeInMillis = session.endTime }
                val startMinutes = startCalendar.get(Calendar.HOUR_OF_DAY) * 60 + startCalendar.get(Calendar.MINUTE)
                val endMinutes = endCalendar.get(Calendar.HOUR_OF_DAY) * 60 + endCalendar.get(Calendar.MINUTE)

                val obj = JSONObject()
                obj.put("startTime", timeFormat.format(Date(session.startTime)))
                obj.put("endTime", timeFormat.format(Date(session.endTime)))
                obj.put("startMinutes", startMinutes)
                obj.put("endMinutes", endMinutes)
                obj.put("durationMinutes", session.durationMs / 60_000.0)
                obj.put("durationMs", session.durationMs)
                sessionsArray.put(obj)
            }
            return JSONObject().put("sessions", sessionsArray)
        }

        fun isAccessibilityServiceEnabled(context: Context): Boolean {
            return try {
                val enabledServices = Settings.Secure.getString(
                    context.contentResolver,
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
                ) ?: return false
                val expectedService = ComponentName(context, AppTimerEnforcementService::class.java).flattenToString()
                enabledServices.split(':').any { it.equals(expectedService, ignoreCase = true) }
            } catch (e: Exception) {
                Log.e(TAG, "Error checking accessibility service status: ${e.message}")
                false
            }
        }

        fun startService(context: Context) {
            val intent = Intent(context, UsageTrackerService::class.java)
            try {
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O)
                    context.startForegroundService(intent)
                else
                    context.startService(intent)
                Log.d(TAG, "✓ Service start requested")
            } catch (e: Exception) {
                Log.e(TAG, "✗ Failed to start service: ${e.message}")
            }
        }

        fun schedulePeriodicJobIfNeeded(context: Context) {
            val js = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            if (js.getPendingJob(JOB_ID_PERIODIC) != null) return
            val info = JobInfo.Builder(JOB_ID_PERIODIC, ComponentName(context, UsageTrackerJobService::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPeriodic(15 * 60 * 1000L)
                .setPersisted(true).build()
            js.schedule(info)
            Log.d(TAG, "✓ Periodic job scheduled")
        }

        fun scheduleEndOfDayJob(context: Context) {
            val js = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            js.cancel(JOB_ID_EOD)
            val now = Calendar.getInstance()
            val target = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 23); set(Calendar.MINUTE, 50)
                set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            }
            if (now.after(target)) target.add(Calendar.DAY_OF_YEAR, 1)
            val delayMs = target.timeInMillis - now.timeInMillis
            val info = JobInfo.Builder(JOB_ID_EOD, ComponentName(context, UsageTrackerJobService::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setMinimumLatency(delayMs)
                .setOverrideDeadline(delayMs + 30 * 60 * 1000L)
                .setPersisted(true).build()
            js.schedule(info)
        }

        fun scheduleJobIfNeeded(context: Context) {
            schedulePeriodicJobIfNeeded(context)
            scheduleEndOfDayJob(context)
        }

        fun finalizeYesterdayIfNeeded(context: Context) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val todayKey = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(startOfTodayMs()))
            val lastKey = prefs.getString("lastFinalizedDate", null)
            if (lastKey == todayKey) return
            val yesterdayStart = startOfTodayMs() - 86_400_000L
            val yesterdayKey = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(yesterdayStart))
            Thread {
                try { doUpload(context, isEndOfDay = true, forceDate = yesterdayKey) }
                catch (e: Exception) { Log.e(TAG, "✗ Yesterday finalization failed: ${e.message}") }
            }.start()
            prefs.edit().putString("lastFinalizedDate", todayKey).apply()
        }

        fun onUserLogin(context: Context) {
            Thread {
                try { doUpload(context, isEndOfDay = false) } catch (e: Exception) {}
                try { finalizeYesterdayIfNeeded(context) } catch (e: Exception) {}
                try { runFullBackfill(context, forceOverwrite = true) } catch (e: Exception) {}
            }.start()
            scheduleJobIfNeeded(context)
            startService(context)
        }

        private fun readUser(context: Context): Pair<String?, String> {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val email = prefs.getString("flutter.userEmail", null) ?: prefs.getString("flutter.flutter.userEmail", null)
            val name = prefs.getString("flutter.userName", null)
                ?: prefs.getString("flutter.flutter.userName", null)
                ?: email?.substringBefore('@') ?: "User"
            return Pair(email, name)
        }

        fun doUpload(context: Context, isEndOfDay: Boolean = false, forceDate: String? = null): JSONObject? {
            try { FirebaseApp.initializeApp(context) } catch (_: Exception) {}
            val db = FirebaseFirestore.getInstance()
            val (userEmail, userName) = readUser(context)
            if (userEmail.isNullOrEmpty()) return null

            val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault())
            val now = System.currentTimeMillis()
            val (windowStart, windowEnd) = if (forceDate != null) windowForDateKey(forceDate) else Pair(startOfTodayMs(), now)
            val dateKey = forceDate ?: fmt.format(Date(windowStart))
            val yesterdayKey = fmt.format(Date(windowStart - 86_400_000L))
            val isTodayDoc = dateKey == fmt.format(Date(startOfTodayMs()))

            // Only "today" feeds the live timer enforcer.
            val json = try { buildUsageJsonForWindow(context, windowStart, windowEnd, updateEnforcer = isTodayDoc) } catch (e: Exception) { return null }
            val ref = db.collection("reports").document(userEmail)

            var prevTotalMins: Int? = null; var prevApps: Int? = null
            var prevFocusMins: Int? = null; var prevPickups: Int? = null

            try {
                val snap = Tasks.await(ref.collection("days").document(yesterdayKey).get())
                if (snap.exists()) {
                    prevTotalMins = (snap.getLong("totalMins") ?: 0L).toInt()
                    prevApps = (snap.getLong("appCount") ?: 0L).toInt()
                    prevFocusMins = (snap.getLong("focusMinutes") ?: 0L).toInt()
                    prevPickups = (snap.getLong("pickups") ?: 0L).toInt()
                }
            } catch (e: Exception) {}

            val payload = buildPayload(userEmail, userName, json, prevTotalMins, prevApps, prevFocusMins, prevPickups, isEndOfDay)

            try {
                // The top-level doc is the "today" doc. It must NEVER be overwritten
                // with a past day's data.
                if (isTodayDoc) Tasks.await<Void>(ref.set(payload))
                Tasks.await<Void>(ref.collection("days").document(dateKey).set(payload))
            } catch (e: Exception) {
                Log.e(TAG, "✗ Firestore write failed: ${e.message}")
            }
            return json
        }

        private fun buildPayload(
            userEmail: String, userName: String, json: JSONObject,
            prevTotalMins: Int?, prevApps: Int?, prevFocusMins: Int?, prevPickups: Int?,
            isEndOfDay: Boolean
        ): Map<String, Any?> {
            val iconMap = mutableMapOf<String, String>()
            val contMap = mutableMapOf<String, Int>()
            val hourlyMap = mutableMapOf<String, Long>()
            val appsList = mutableListOf<Map<String, Any>>()

            json.optJSONObject("icons")?.keys()?.forEach { k ->
                val b64 = json.optJSONObject("icons")!!.optString(k, "")
                if (b64.isNotEmpty()) iconMap[k.replace(".", "_")] = b64
            }
            json.optJSONObject("continuousUsage")?.keys()?.forEach { k ->
                contMap[k.replace(".", "_")] = json.optJSONObject("continuousUsage")!!.optInt(k, 0)
            }
            json.optJSONObject("apps")?.keys()?.forEach { pkg ->
                val appNode = json.optJSONObject("apps")!!.optJSONObject(pkg)
                if (appNode != null) {
                    appsList.add(mapOf(
                        "packageName" to appNode.optString("packageName"),
                        "displayName" to appNode.optString("displayName"),
                        "durationMins" to appNode.optLong("durationMins"),
                        "durationSecs" to appNode.optLong("durationSecs"),
                        "launches" to appNode.optInt("launches")
                    ))
                }
            }
            json.optJSONObject("hourlyBreakdown")?.keys()?.forEach { hour ->
                hourlyMap[hour] = json.optJSONObject("hourlyBreakdown")!!.optLong(hour, 0L)
            }

            return mutableMapOf<String, Any?>(
                "userName" to userName,
                "userEmail" to userEmail,
                "report" to json.optString("report"),
                "updatedAt" to json.optString("updatedAt"),
                "icons" to iconMap,
                "apps" to appsList,
                "hourlyBreakdown" to hourlyMap,
                "totalMins" to json.optLong("totalMins"),
                "totalSecs" to json.optLong("totalSecs"),
                "appCount" to json.optInt("appCount"),
                "focusMinutes" to json.optLong("focusMinutes"),
                "pickups" to json.optInt("pickups"),
                "screenTimeStatus" to json.optString("screenTimeStatus"),
                "focusTimeStatus" to json.optString("focusTimeStatus"),
                "sleepImpactStatus" to json.optString("sleepImpactStatus"),
                "continuousUsage" to contMap,
                "uploadedByJob" to true,
                "isEndOfDay" to isEndOfDay,
                "dataSource" to json.optString("dataSource"),
                "algoVersion" to ALGO_VERSION,
                "timestamp" to System.currentTimeMillis()
            ).also { map ->
                if (prevTotalMins != null) map["prevTotalMins"] = prevTotalMins
                if (prevApps != null) map["prevApps"] = prevApps
                if (prevFocusMins != null) map["prevFocusMins"] = prevFocusMins
                if (prevPickups != null) map["prevPickups"] = prevPickups
            }
        }

        fun runFullBackfill(context: Context, forceOverwrite: Boolean = false) {
            try { FirebaseApp.initializeApp(context) } catch (_: Exception) {}
            val db = FirebaseFirestore.getInstance()
            val (userEmail, userName) = readUser(context)
            if (userEmail.isNullOrEmpty()) return

            val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault())
            val today = fmt.format(Date())
            val ref = db.collection("reports").document(userEmail)

            for (daysAgo in 1..BACKFILL_DAYS) {
                val cal = Calendar.getInstance().also { it.add(Calendar.DAY_OF_YEAR, -daysAgo) }
                val dayStart = cal.apply {
                    set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
                }.timeInMillis
                val dayEnd = dayStart + 86_400_000L
                val dateKey = fmt.format(Date(dayStart))

                if (dateKey == today) continue

                val withinEvents = daysAgo < EVENT_RETENTION_DAYS

                try {
                    val docRef = ref.collection("days").document(dateKey)
                    var skip = false
                    try {
                        val snap = Tasks.await(docRef.get())
                        if (snap.exists()) {
                            val src = snap.getString("dataSource") ?: ""
                            val ver = snap.getLong("algoVersion") ?: 1L
                            when {
                                // Exact event-based data that Android no longer has events for:
                                // NEVER replace it with the coarse usageStats estimate.
                                src == "events" && !withinEvents -> skip = true
                                // Already computed with the current algorithm, day is complete.
                                src == "events" && ver >= ALGO_VERSION && daysAgo >= 2 -> skip = true
                                !forceOverwrite && ver >= ALGO_VERSION -> skip = true
                            }
                        }
                    } catch (e: Exception) {}
                    if (skip) continue

                    val json = buildUsageJsonForWindow(context, dayStart, dayEnd, updateEnforcer = false)
                    val payload = buildPayload(userEmail, userName, json, null, null, null, null, true)
                    Tasks.await<Void>(docRef.set(payload))
                } catch (e: Exception) {}
            }
        }

        fun hasUsagePermission(context: Context): Boolean {
            val appOps = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            return appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), context.packageName) == AppOpsManager.MODE_ALLOWED
        }

        fun startOfTodayMs(): Long = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        fun windowForDateKey(dateKey: String): Pair<Long, Long> {
            val sdf = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault())
            val date = sdf.parse(dateKey) ?: throw IllegalArgumentException("Bad dateKey: $dateKey")
            val cal = Calendar.getInstance().apply {
                time = date
                set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            }
            val dayStart = cal.timeInMillis
            return Pair(dayStart, minOf(dayStart + 86_400_000L, System.currentTimeMillis()))
        }

        private val liveCache = ConcurrentHashMap<String, Pair<Long, Int>>()

        /**
         * Live minutes used today by one package, computed from the same engine as the
         * dashboard (so the timer limit and the dashboard always agree). Cached ~1s.
         * Minutes are floored from exact milliseconds, so "30 min" is reached at exactly 30:00.
         */
        fun getTodayUsageMinutesForPackage(context: Context, pkg: String): Int {
            val now = System.currentTimeMillis()
            liveCache[pkg]?.let { if (now - it.first < 1000L) return it.second }
            val ms = try {
                computeUsage(context, startOfTodayMs(), now).raw
                    .filter { it.pkg == pkg }
                    .fold(0L) { a, s -> a + (s.end - s.start) }
            } catch (e: Exception) {
                Log.e(TAG, "Error computing live usage for $pkg: ${e.message}")
                0L
            }
            val mins = (ms / 60_000L).toInt()
            liveCache[pkg] = Pair(now, mins)
            return mins
        }

        fun checkAndEnforceTimer(context: Context, pkg: String) {
            AppTimerEnforcer.refreshCache(context)

            val currentFg = currentForeground(context)

            if (currentFg == pkg) {
                liveCache.remove(pkg)
                val liveMins = getTodayUsageMinutesForPackage(context, pkg)
                AppTimerEnforcer.updateUsage(pkg, liveMins)
                if (AppTimerEnforcer.isOverLimit(pkg)) {
                    Log.w(TAG, "⏰ Immediate enforcement: blocking $pkg")
                    AppTimerEnforcer.blockApp(pkg)
                }
            }
        }

        fun registerChannel(context: Context, flutterEngine: FlutterEngine) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.example.untitled5/usage").setMethodCallHandler { call, result ->
                when (call.method) {
                    "getTodayUsage" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            Thread {
                                try {
                                    val jsonRes = doUpload(context, isEndOfDay = false) ?: buildUsageJsonForWindow(context, startOfTodayMs(), System.currentTimeMillis(), updateEnforcer = true)
                                    Handler(Looper.getMainLooper()).post { result.success(jsonRes.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "getUsageForDate" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            val dateKey = call.argument<String>("dateKey") ?: return@setMethodCallHandler result.error("BAD_ARGS", "dateKey required", null)
                            Thread {
                                try {
                                    val jsonRes = doUpload(context, isEndOfDay = false, forceDate = dateKey) ?: run {
                                        val (s, e) = windowForDateKey(dateKey)
                                        buildUsageJsonForWindow(context, s, e)
                                    }
                                    Handler(Looper.getMainLooper()).post { result.success(jsonRes.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "getAppSessions" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            val pkg = call.argument<String>("packageName") ?: return@setMethodCallHandler result.error("BAD_ARGS", "packageName required", null)
                            val dateKey = call.argument<String>("dateKey") ?: return@setMethodCallHandler result.error("BAD_ARGS", "dateKey required", null)
                            Thread {
                                try {
                                    val (windowStart, windowEnd) = windowForDateKey(dateKey)
                                    val sessions = getAppSessionsForWindow(context, pkg, windowStart, windowEnd)
                                    val sessionsJson = buildSessionsJson(sessions)
                                    Handler(Looper.getMainLooper()).post { result.success(sessionsJson.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "getLocalDaysWithData" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            Thread {
                                try {
                                    val days = mutableListOf<String>()
                                    val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault())
                                    for (ago in 0..29) {
                                        val cal = Calendar.getInstance().also { it.add(Calendar.DAY_OF_YEAR, -ago) }
                                        val dayStart = cal.apply {
                                            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
                                        }.timeInMillis
                                        val dayEnd = if (ago == 0) System.currentTimeMillis() else minOf(dayStart + 86_400_000L, System.currentTimeMillis())
                                        val map = getUsageMapForWindowStatic(context, dayStart, dayEnd)
                                        if (map.isNotEmpty() || ago == 0) days.add(fmt.format(Date(dayStart)))
                                    }
                                    val out = org.json.JSONArray(days).toString()
                                    Handler(Looper.getMainLooper()).post { result.success(out) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "requestBatteryExemption" -> {
                        try {
                            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                            if (!pm.isIgnoringBatteryOptimizations(context.packageName)) {
                                context.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                    data = Uri.parse("package:${context.packageName}"); addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                })
                            }
                            result.success(null)
                        } catch (e: Exception) { result.error("ERROR", e.message, null) }
                    }
                    "openUsageSettings" -> {
                        try {
                            context.startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) })
                            result.success(null)
                        } catch (e: Exception) { result.error("ERROR", e.message, null) }
                    }
                    "onUserLogin" -> {
                        if (!hasUsagePermission(context)) result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        else { onUserLogin(context); result.success(null) }
                    }
                    "forceBackfill" -> {
                        if (!hasUsagePermission(context)) result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        else {
                            Thread { try { runFullBackfill(context, forceOverwrite = true) } catch (e: Exception) {} }.start()
                            result.success(null)
                        }
                    }
                    "getPostMidnightUsage" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            Thread {
                                try {
                                    val json = buildPostMidnightJson(context)
                                    Handler(Looper.getMainLooper()).post { result.success(json.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "getOverusedApps" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            Thread {
                                try {
                                    val json = buildOverusedAppsJson(context)
                                    Handler(Looper.getMainLooper()).post { result.success(json.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "getInstalledAppsForTimer" -> {
                        if (!hasUsagePermission(context)) {
                            result.error("PERMISSION_DENIED", "Usage Access not granted", null)
                        } else {
                            Thread {
                                try {
                                    val json = getInstalledAppsForTimerJson(context)
                                    Handler(Looper.getMainLooper()).post { result.success(json.toString()) }
                                } catch (e: Exception) {
                                    Handler(Looper.getMainLooper()).post { result.error("ERROR", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "setAppTimer" -> {
                        val pkg = call.argument<String>("packageName")
                        val mins = call.argument<Int>("minutes") ?: 0
                        if (pkg.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "packageName required", null)
                        } else {
                            setAppTimer(context, pkg, mins)
                            AppTimerEnforcer.refreshCache(context)
                            checkAndEnforceTimer(context, pkg)
                            result.success(null)
                        }
                    }
                    "removeAppTimer" -> {
                        val pkg = call.argument<String>("packageName")
                        if (pkg.isNullOrEmpty()) {
                            result.error("BAD_ARGS", "packageName required", null)
                        } else {
                            removeAppTimer(context, pkg)
                            AppTimerEnforcer.refreshCache(context)
                            if (AppTimerEnforcer.isPackageBlocked(pkg)) {
                                Log.d(TAG, "✓ Timer removed for $pkg - clearing overlay")
                                AppTimerEnforcer.removeOverlay()
                                AppTimerEnforcer.clearBlockedPackage(pkg)
                            }
                            result.success(null)
                        }
                    }
                    "isAccessibilityServiceEnabled" -> {
                        result.success(isAccessibilityServiceEnabled(context))
                    }
                    "openAccessibilitySettings" -> {
                        try {
                            context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) })
                            result.success(null)
                        } catch (e: Exception) { result.error("ERROR", e.message, null) }
                    }
                    "hasUsagePermission" -> {
                        result.success(hasUsagePermission(context))
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        try {
                            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                            result.success(pm.isIgnoringBatteryOptimizations(context.packageName))
                        } catch (e: Exception) { result.error("ERROR", e.message, null) }
                    }
                    "hasNotificationPermission" -> {
                        try {
                            val granted = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
                                androidx.core.content.ContextCompat.checkSelfPermission(
                                    context, android.Manifest.permission.POST_NOTIFICATIONS
                                ) == PackageManager.PERMISSION_GRANTED
                            } else true
                            result.success(granted)
                        } catch (e: Exception) { result.error("ERROR", e.message, null) }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        /**
         * @param updateEnforcer true ONLY when this window is "today up to now". Past days and the
         *   00:00-06:00 sleep window must never overwrite the live timer usage.
         */
        fun buildUsageJsonForWindow(
            context: Context, windowStart: Long, windowEnd: Long, updateEnforcer: Boolean = false
        ): JSONObject {
            val daysAgo = ((System.currentTimeMillis() - windowStart) / 86_400_000L).toInt()
            val windowDurMs = windowEnd - windowStart
            val hourlyMs = LongArray(24)
            var usageMap: Map<String, Long>
            var launchMap: Map<String, Int> = emptyMap()
            var continuousMap: Map<String, Int> = emptyMap()
            var pickups = 0
            var dataSource: String
            var lateNight = 0

            var eventResult: UsageResult? = null
            if (daysAgo < EVENT_RETENTION_DAYS) {
                val r = computeUsage(context, windowStart, windowEnd)
                // Diagnostic comparison only: UsageStats is bucket-based and may not represent
                // an exact partial-day window. Never use it to silently adjust event totals.
                val eventMap = r.usageMap()
                val statsMap = usageMapViaStats(context, windowStart, windowEnd)
                val allPackages = (eventMap.keys + statsMap.keys).toSortedSet()
                val eventTotal = eventMap.values.sum()
                val statsTotal = statsMap.values.sum()
                Log.d(TAG, "USAGE_DIAGNOSTIC windowStart=$windowStart windowEnd=$windowEnd " +
                        "source=events eventTotalMs=$eventTotal statsBucketTotalMs=$statsTotal " +
                        "eventPackages=${eventMap.size} statsPackages=${statsMap.size}")
                allPackages.forEach { pkg ->
                    val eventMs = eventMap[pkg] ?: 0L
                    val statsMs = statsMap[pkg] ?: 0L
                    val deltaMs = eventMs - statsMs
                    if (kotlin.math.abs(deltaMs) >= 60_000L) {
                        Log.d(TAG, "USAGE_DIAGNOSTIC_APP package=$pkg " +
                                "eventsMs=$eventMs statsBucketMs=$statsMs deltaMs=$deltaMs")
                    }
                }
                // Android may already have dropped the events -> fall back to daily stats.
                // Preserve the existing source-selection behavior while collecting diagnostics.
                if (r.raw.isNotEmpty() || daysAgo == 0) eventResult = r
            }

            if (eventResult != null) {
                val r = eventResult
                dataSource = "events"
                usageMap = r.usageMap()
                addHourly(hourlyMs, r.raw)
                launchMap = r.merged(SESSION_GAP_MS).groupingBy { it.pkg }.eachCount()
                continuousMap = continuousFrom(r)
                pickups = r.pickups
                lateNight = getLateNightMinutesStatic(context, windowStart)
            } else {
                // Coarse fallback. We do NOT fabricate an hourly breakdown or pickups here.
                dataSource = "usageStats"
                usageMap = usageMapViaStats(context, windowStart, windowEnd)
                pickups = 0
            }

            val cleanMap = usageMap.filter { it.value >= MIN_REPORT_MS }
            val totalMs = cleanMap.values.sum()

            if (updateEnforcer) {
                cleanMap.forEach { (pkg, ms) ->
                    AppTimerEnforcer.updateUsage(pkg, (ms / 60_000L).toInt())
                }
            }

            // "Focus" = time in the window the phone was NOT being used.
            val focusMins = ((windowDurMs - totalMs).coerceAtLeast(0L)) / 60_000L

            val dateLabel = SimpleDateFormat("dd MMM yyyy", Locale.getDefault()).format(Date(windowStart))
            val timeLabel = SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date())
            val report = buildReportStringStatic(context, cleanMap, dateLabel, timeLabel)
            val totalMins = totalMs / 60_000L

            val hourlyJson = JSONObject()
            for (i in 0..23) hourlyJson.put(String.format(Locale.getDefault(), "%02d:00", i), Math.round(hourlyMs[i] / 60_000.0))

            val iconMapJson = JSONObject()
            val appsJson = JSONObject()
            var iconBytes = 0

            cleanMap.entries.sortedByDescending { it.value }.forEach { entry ->
                val pkg = entry.key
                val ms = entry.value
                val appNode = JSONObject()
                appNode.put("packageName", pkg)
                appNode.put("displayName", appNameStatic(context, pkg))
                appNode.put("durationMins", ms / 60_000L)
                appNode.put("durationSecs", ms / 1000L)
                appNode.put("launches", launchMap[pkg] ?: 1)
                appsJson.put(pkg, appNode)

                if (iconBytes < MAX_ICONS_BYTES) {
                    val b64 = getAppIconBase64Static(context, pkg)
                    if (b64.isNotEmpty()) {
                        iconBytes += b64.length
                        iconMapJson.put(pkg, b64)
                    }
                }
            }

            val continuousJson = JSONObject()
            continuousMap.forEach { (pkg, mins) -> continuousJson.put(pkg, mins) }

            return JSONObject().apply {
                put("report", report)
                put("updatedAt", "$dateLabel $timeLabel")
                put("apps", appsJson)
                put("hourlyBreakdown", hourlyJson)
                put("icons", iconMapJson)
                put("totalMins", totalMins)
                put("totalSecs", totalMs / 1000L)
                put("appCount", appsJson.length())
                put("focusMinutes", focusMins)
                put("pickups", pickups)
                put("screenTimeStatus", computeScreenTimeStatusStatic(totalMins.toInt()))
                put("focusTimeStatus", computeFocusTimeStatusStatic(focusMins.toInt()))
                put("sleepImpactStatus", computeSleepImpactStatusStatic(lateNight))
                put("continuousUsage", continuousJson)
                put("dataSource", dataSource)
            }
        }

        fun buildTodayUsageJson(context: Context): JSONObject =
            buildUsageJsonForWindow(context, startOfTodayMs(), System.currentTimeMillis(), updateEnforcer = true)

        fun getMidnightWindow(): Pair<Long, Long> {
            val cal = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            }
            val start = cal.timeInMillis
            val cap = start + SLEEP_WINDOW_END_HOUR * 3600_000L
            val end = minOf(cap, System.currentTimeMillis())
            return Pair(start, end)
        }

        fun buildPostMidnightJson(context: Context): JSONObject {
            val (windowStart, windowEnd) = getMidnightWindow()
            if (windowEnd <= windowStart) {
                return JSONObject().apply {
                    put("totalMins", 0L)
                    put("apps", JSONObject())
                    put("icons", JSONObject())
                    put("sleepImpactStatus", "None")
                    put("windowLabel", "12:00 AM – ${SLEEP_WINDOW_END_HOUR}:00 AM")
                }
            }
            val base = buildUsageJsonForWindow(context, windowStart, windowEnd, updateEnforcer = false)
            val totalMins = base.optLong("totalMins", 0L)
            base.put("sleepImpactStatus", computeSleepImpactStatusStatic(totalMins.toInt()))
            val endLabel = SimpleDateFormat("h:mm a", Locale.getDefault()).format(Date(windowEnd))
            base.put("windowLabel", "12:00 AM – $endLabel")
            return base
        }

        fun buildOverusedAppsJson(context: Context): JSONObject {
            val todayUsage = getUsageMapForWindowStatic(context, startOfTodayMs(), System.currentTimeMillis())
            val timers = getAppTimers(context)
            val iconMap = JSONObject()
            val appsArray = org.json.JSONArray()

            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val windowStart = startOfTodayMs()
            val windowEnd = System.currentTimeMillis()
            val usageTimes = mutableMapOf<String, MutableList<String>>()

            try {
                val events = usm.queryEvents(windowStart, windowEnd)
                val event = UsageEvents.Event()
                val cal = Calendar.getInstance()

                while (events.hasNextEvent()) {
                    events.getNextEvent(event)
                    val pkg = event.packageName ?: continue
                    if (pkg in EXCLUDED_PACKAGES) continue

                    if (event.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND && event.timeStamp in windowStart..windowEnd) {
                        cal.timeInMillis = event.timeStamp
                        val hourKey = String.format(Locale.getDefault(), "%02d:00", cal.get(Calendar.HOUR_OF_DAY))
                        if (!usageTimes.containsKey(pkg)) usageTimes[pkg] = mutableListOf()
                        if (!usageTimes[pkg]!!.contains(hourKey)) usageTimes[pkg]!!.add(hourKey)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error getting usage times: ${e.message}")
            }

            val overusedApps = mutableListOf<Map<String, Any>>()

            todayUsage.forEach { (pkg, usedMs) ->
                val timerMins = timers[pkg] ?: 0
                if (timerMins > 0) {
                    val usedMins = (usedMs / 60_000L).toInt()
                    val overMins = maxOf(0, usedMins - timerMins)

                    if (overMins > 0) {
                        val appMap = mutableMapOf<String, Any>()
                        appMap["packageName"] = pkg
                        appMap["displayName"] = appNameStatic(context, pkg)
                        appMap["totalMins"] = usedMins.toLong()
                        appMap["limitMins"] = timerMins.toLong()
                        appMap["overMins"] = overMins.toLong()
                        appMap["usageTimes"] = usageTimes[pkg] ?: emptyList<String>()

                        try {
                            val b64 = getAppIconBase64Static(context, pkg)
                            if (b64.isNotEmpty()) {
                                iconMap.put(pkg, b64)
                                appMap["icon"] = b64
                            }
                        } catch (e: Exception) {
                            Log.d(TAG, "Could not load icon for $pkg: ${e.message}")
                        }
                        overusedApps.add(appMap)
                    }
                }
            }

            overusedApps.sortByDescending { (it["overMins"] as Long).toInt() }

            overusedApps.forEach { app ->
                val appJson = JSONObject()
                appJson.put("packageName", app["packageName"])
                appJson.put("displayName", app["displayName"])
                appJson.put("totalMins", app["totalMins"])
                appJson.put("limitMins", app["limitMins"])
                appJson.put("overMins", app["overMins"])

                val timesArray = org.json.JSONArray()
                @Suppress("UNCHECKED_CAST")
                (app["usageTimes"] as List<String>).forEach { timesArray.put(it) }
                appJson.put("usageTimes", timesArray)
                appsArray.put(appJson)
            }

            return JSONObject().apply {
                put("apps", appsArray)
                put("icons", iconMap)
            }
        }

        fun getAppTimers(context: Context): Map<String, Int> {
            val prefs = context.getSharedPreferences(TIMER_PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(TIMER_KEY, "{}") ?: "{}"
            val json = try { JSONObject(raw) } catch (e: Exception) { JSONObject() }
            val map = mutableMapOf<String, Int>()
            json.keys().forEach { k -> map[k] = json.optInt(k, 0) }
            return map
        }

        fun setAppTimer(context: Context, pkg: String, minutes: Int) {
            val prefs = context.getSharedPreferences(TIMER_PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(TIMER_KEY, "{}") ?: "{}"
            val json = try { JSONObject(raw) } catch (e: Exception) { JSONObject() }
            json.put(pkg, minutes)
            prefs.edit().putString(TIMER_KEY, json.toString()).apply()
        }

        fun removeAppTimer(context: Context, pkg: String) {
            val prefs = context.getSharedPreferences(TIMER_PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(TIMER_KEY, "{}") ?: "{}"
            val json = try { JSONObject(raw) } catch (e: Exception) { JSONObject() }
            json.remove(pkg)
            prefs.edit().putString(TIMER_KEY, json.toString()).apply()
        }

        fun getInstalledAppsForTimerJson(context: Context): JSONObject {
            val pm = context.packageManager
            val todayUsage = getUsageMapForWindowStatic(context, startOfTodayMs(), System.currentTimeMillis())
            val timers = getAppTimers(context)
            val launcherIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val resolvedApps = try { pm.queryIntentActivities(launcherIntent, 0) } catch (e: Exception) { emptyList() }
            val seen = mutableSetOf<String>()
            val entries = mutableListOf<JSONObject>()

            resolvedApps.forEach { ri ->
                val pkg = ri.activityInfo?.packageName ?: return@forEach
                if (pkg in EXCLUDED_PACKAGES || pkg == context.packageName || pkg in seen) return@forEach
                seen.add(pkg)
                val usedMs = todayUsage[pkg] ?: 0L
                val obj = JSONObject()
                obj.put("packageName", pkg)
                obj.put("displayName", appNameStatic(context, pkg))
                obj.put("usedMins", usedMs / 60_000L)
                obj.put("timerMins", timers[pkg] ?: 0)
                obj.put("icon", getAppIconBase64Static(context, pkg))
                entries.add(obj)
            }

            val sorted = entries.sortedWith(
                compareByDescending<JSONObject> { it.optInt("timerMins", 0) > 0 }
                    .thenByDescending { it.optLong("usedMins", 0L) }
            )
            val appsArray = org.json.JSONArray()
            sorted.forEach { appsArray.put(it) }
            return JSONObject().put("apps", appsArray)
        }

        private fun getLateNightMinutesStatic(context: Context, dayStart: Long): Int {
            val cal = Calendar.getInstance().apply {
                timeInMillis = dayStart
                set(Calendar.HOUR_OF_DAY, 22); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            }
            val ws = cal.timeInMillis
            val we = minOf(ws + 3 * 60 * 60 * 1000L, System.currentTimeMillis())
            if (we <= ws) return 0
            val ms = computeUsage(context, ws, we).raw.fold(0L) { a, s -> a + (s.end - s.start) }
            return (ms / 60_000L).toInt()
        }

        private fun buildReportStringStatic(context: Context, usageMap: Map<String, Long>, dateLabel: String, timeLabel: String): String {
            val sb = StringBuilder()
            val sorted = usageMap.entries.sortedByDescending { it.value }
            sb.appendLine("📅 $dateLabel 🕐 Updated $timeLabel")
            sb.appendLine("─".repeat(38))
            if (sorted.isEmpty()) { sb.appendLine("No app usage recorded."); return sb.toString() }
            var totalMs = 0L
            sorted.forEach { (pkg, ms) ->
                totalMs += ms
                sb.appendLine("${appNameStatic(context, pkg).padEnd(22)} ${formatDurationStatic(ms)}|$pkg")
            }
            sb.appendLine("─".repeat(38))
            sb.appendLine("${"TOTAL".padEnd(22)} ${formatDurationStatic(totalMs)}")
            return sb.toString()
        }

        fun appNameStatic(context: Context, pkg: String): String {
            KNOWN_APP_NAMES[pkg]?.let { return it }
            return try {
                val pm = context.packageManager
                val info = pm.getApplicationInfo(pkg, PackageManager.GET_META_DATA)
                val label = pm.getApplicationLabel(info).toString().trim()
                if (label.isNotEmpty() && !label.contains('.') && label != pkg) label else smartFallbackName(pkg)
            } catch (e: PackageManager.NameNotFoundException) { smartFallbackName(pkg) }
        }

        private fun smartFallbackName(pkg: String): String {
            val generic = setOf("android", "app", "mobile", "phone", "main", "core", "com", "org", "net", "io", "in", "co", "activity", "ui", "client", "service", "lite", "pro", "plus")
            for (seg in pkg.split('.').reversed()) {
                if (seg.lowercase() !in generic && seg.length > 2) {
                    return seg.replace(Regex("([a-z])([A-Z])"), "$1 $2").replace(Regex("([A-Z]+)([A-Z][a-z])"), "$1 $2").trim().replaceFirstChar { it.uppercaseChar() }
                }
            }
            return pkg.split('.').last().replaceFirstChar { it.uppercaseChar() }
        }

        const val MAX_ICONS_BYTES = 700_000

        // Icons are encoded once per package (was re-encoded for every app on every 30s upload).
        private val iconCache = ConcurrentHashMap<String, String>()

        fun getAppIconBase64Static(context: Context, pkg: String): String {
            iconCache[pkg]?.let { return it }
            val ctx = android.view.ContextThemeWrapper(context.applicationContext, android.R.style.Theme_DeviceDefault)
            val bmp = fetchIconBitmap(ctx, ctx.packageManager, pkg) ?: return ""
            return try {
                val bos = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 0, bos)
                val b64 = Base64.encodeToString(bos.toByteArray(), Base64.NO_WRAP)
                if (b64.isNotEmpty()) iconCache[pkg] = b64
                b64
            } catch (e: Exception) { "" }
        }

        private fun fetchIconBitmap(context: Context, pm: PackageManager, pkg: String): Bitmap? {
            for (strategy in 1..4) {
                try {
                    val d: Drawable = when (strategy) {
                        1 -> pm.getApplicationIcon(pkg)
                        2 -> pm.getApplicationInfo(pkg, 0).loadIcon(pm)
                        3 -> pm.getLaunchIntentForPackage(pkg)?.let { pm.getActivityIcon(it) } ?: continue
                        4 -> {
                            val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(pkg)
                            pm.queryIntentActivities(intent, 0).firstOrNull()?.loadIcon(pm) ?: continue
                        }
                        else -> continue
                    }
                    return renderIconBitmap(d)
                } catch (e: Exception) {}
            }
            return null
        }

        private fun renderIconBitmap(drawable: Drawable): Bitmap {
            val bmp = Bitmap.createBitmap(ICON_SIZE_PX, ICON_SIZE_PX, Bitmap.Config.ARGB_8888)
            drawable.setBounds(0, 0, ICON_SIZE_PX, ICON_SIZE_PX)
            drawable.draw(Canvas(bmp))
            return bmp
        }

        /** "1h 05m" style >= 1h, "12m" >= 1 min, "45s" below one minute (parsed by the dashboard). */
        private fun formatDurationStatic(ms: Long): String {
            val m = ms / 60_000L
            return when {
                m >= 60 -> "${m / 60}h ${m % 60}m"
                m >= 1 -> "${m}m"
                else -> "${maxOf(1L, ms / 1000L)}s"
            }
        }

        fun computeScreenTimeStatusStatic(totalMins: Int) = when {
            totalMins <= SCREEN_LIMIT_MINS -> "Within Limit"
            totalMins <= SCREEN_OVER_MINS -> "Over Limit"
            else -> "Way Over"
        }

        fun computeFocusTimeStatusStatic(focusMins: Int) = when {
            focusMins >= FOCUS_EXCELLENT_MINS -> "Excellent"
            focusMins >= FOCUS_GOOD_MINS -> "Good"
            focusMins >= FOCUS_LOW_MINS -> "Low"
            else -> "None"
        }

        fun computeSleepImpactStatusStatic(lateNightMins: Int) = when {
            lateNightMins <= SLEEP_LOW_MINS -> "Low"
            lateNightMins <= SLEEP_MODERATE_MINS -> "Moderate"
            else -> "High"
        }

        private val KNOWN_APP_NAMES = mapOf(
            "com.whatsapp" to "WhatsApp", "com.whatsapp.w4b" to "WhatsApp Business",
            "com.instagram.android" to "Instagram", "com.facebook.katana" to "Facebook",
            "com.facebook.lite" to "Facebook Lite", "com.facebook.orca" to "Messenger",
            "com.google.android.youtube" to "YouTube", "com.google.android.gm" to "Gmail",
            "com.google.android.apps.maps" to "Google Maps", "com.google.android.googlequicksearchbox" to "Google",
            "com.google.android.chrome" to "Chrome", "com.android.chrome" to "Chrome",
            "com.google.android.apps.photos" to "Google Photos", "com.spotify.music" to "Spotify",
            "com.netflix.mediaclient" to "Netflix", "com.amazon.avod.thirdpartyclient" to "Prime Video",
            "com.snapchat.android" to "Snapchat", "com.twitter.android" to "Twitter / X",
            "com.zhiliaoapp.musically" to "TikTok", "com.ss.android.ugc.trill" to "TikTok",
            "com.linkedin.android" to "LinkedIn", "com.pinterest" to "Pinterest",
            "com.reddit.frontpage" to "Reddit", "com.discord" to "Discord",
            "com.telegram.messenger" to "Telegram", "org.telegram.messenger" to "Telegram",
            "com.viber.voip" to "Viber", "com.skype.raider" to "Skype",
            "com.microsoft.teams" to "Microsoft Teams", "com.microsoft.office.outlook" to "Outlook",
            "com.google.android.apps.docs" to "Google Docs", "com.google.android.apps.sheets" to "Google Sheets",
            "com.google.android.apps.slides" to "Google Slides", "com.google.android.apps.drive" to "Google Drive",
            "com.google.android.keep" to "Google Keep", "com.google.android.calendar" to "Google Calendar",
            "com.google.android.dialer" to "Phone", "com.google.android.contacts" to "Contacts",
            "com.google.android.apps.messaging" to "Messages", "com.android.mms" to "Messages",
            "com.samsung.android.messaging" to "Messages", "com.samsung.android.contacts" to "Contacts",
            "com.samsung.android.dialer" to "Phone", "com.samsung.android.gallery3d" to "Gallery",
            "com.sec.android.app.camera" to "Camera", "com.android.camera2" to "Camera",
            "com.amazon.mShop.android.shopping" to "Amazon", "in.amazon.mShop.android.shopping" to "Amazon",
            "com.flipkart.android" to "Flipkart", "com.myntra.android" to "Myntra",
            "com.swiggy.android" to "Swiggy", "app.zomato" to "Zomato",
            "com.phonepe.app" to "PhonePe", "com.google.android.apps.nbu.paisa.user" to "Google Pay",
            "net.one97.paytm" to "Paytm", "com.truecaller" to "Truecaller",
            "com.pubg.imobile" to "BGMI", "com.tencent.ig" to "PUBG Mobile",
            "com.garena.game.freefire" to "Free Fire", "com.mojang.minecraftpe" to "Minecraft",
            "com.roblox.client" to "Roblox", "com.supercell.clashofclans" to "Clash of Clans",
            "com.king.candycrushsaga" to "Candy Crush", "com.hotstar.android" to "Disney+ Hotstar",
            "com.mxtech.videoplayer.ad" to "MX Player", "com.mxtech.videoplayer.pro" to "MX Player Pro",
            "com.jio.media.ondemand" to "JioCinema", "com.jio.jioplay.tv" to "JioTV",
            "com.opera.browser" to "Opera", "com.opera.mini.native" to "Opera Mini",
            "org.mozilla.firefox" to "Firefox", "com.brave.browser" to "Brave",
            "com.UCMobile.intl" to "UC Browser", "com.android.vending" to "Play Store",
            "com.google.android.play.games" to "Google Play Games", "com.mi.health" to "Mi Health",
            "com.xiaomi.mipicks" to "GetApps"
        )
    }

    private val handler = Handler(Looper.getMainLooper())
    private var db: FirebaseFirestore? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val uploadRunnable = object : Runnable {
        override fun run() {
            Thread {
                try { doUpload(applicationContext) } catch (e: Exception) {}
            }.start()
            handler.postDelayed(this, UPLOAD_INTERVAL)
        }
    }

    private val enforceTimerRunnable = object : Runnable {
        override fun run() {
            try {
                // Stateful tracker: correct even when the app has been in front for a long time.
                val currentForegroundApp = currentForeground(applicationContext)

                if (!currentForegroundApp.isNullOrEmpty()) {
                    AppTimerEnforcer.setForegroundPackage(currentForegroundApp)

                    val fgLimit = AppTimerEnforcer.getTimerForApp(currentForegroundApp)
                    if (fgLimit != null) {
                        val liveMins = getTodayUsageMinutesForPackage(applicationContext, currentForegroundApp)
                        AppTimerEnforcer.updateUsage(currentForegroundApp, liveMins)
                        WellbeingCoach.checkLimit(applicationContext, currentForegroundApp, liveMins, fgLimit)
                    }

                    if (AppTimerEnforcer.isOverLimit(currentForegroundApp)) {
                        if (!AppTimerEnforcer.isPackageBlocked(currentForegroundApp)) {
                            Log.w(TAG, "⏰ BLOCKING $currentForegroundApp - over timer limit!")
                            AppTimerEnforcer.blockApp(currentForegroundApp)
                        }
                    } else {
                        if (AppTimerEnforcer.isPackageBlocked(currentForegroundApp)) {
                            Log.d(TAG, "✓ Clearing block for $currentForegroundApp - back within limits")
                            AppTimerEnforcer.removeOverlay()
                            AppTimerEnforcer.clearBlockedPackage(currentForegroundApp)
                        }
                    }
                } else {
                    val lastKnownApp = AppTimerEnforcer.getForegroundPackage()
                    if (lastKnownApp != null && AppTimerEnforcer.isPackageBlocked(lastKnownApp)) {
                        // Recompute live usage even though the app isn't in front right now —
                        // otherwise the cached value freezes and a midnight reset (or the user
                        // turning the timer off) never clears the block.
                        if (AppTimerEnforcer.getTimerForApp(lastKnownApp) != null) {
                            val liveMins = getTodayUsageMinutesForPackage(applicationContext, lastKnownApp)
                            AppTimerEnforcer.updateUsage(lastKnownApp, liveMins)
                        }
                        if (AppTimerEnforcer.isOverLimit(lastKnownApp)) {
                            Log.d(TAG, "✓ Maintaining overlay for $lastKnownApp (still over limit)")
                        } else {
                            Log.d(TAG, "✓ Clearing block for $lastKnownApp (no longer over limit)")
                            AppTimerEnforcer.removeOverlay()
                            AppTimerEnforcer.clearBlockedPackage(lastKnownApp)
                        }
                    }
                }

            } catch (e: Exception) {
                Log.e(TAG, "✗ Error in timer enforcement loop: ${e.message}")
            }

            WellbeingCoach.tick(applicationContext)
            handler.postDelayed(this, 250L)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "UsageTracker::WakeLock").apply {
            setReferenceCounted(false)
            acquire(10 * 60 * 1000L)
        }
        try { FirebaseApp.initializeApp(this); db = FirebaseFirestore.getInstance() } catch (e: Exception) {}

        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val userEmail = prefs.getString("flutter.userEmail", null) ?: prefs.getString("flutter.flutter.userEmail", null)
        AppTimerEnforcer.initialize(this, userEmail)

        if (!isAccessibilityServiceEnabled(this)) {
            Log.w(TAG, "⚠ Accessibility service is NOT enabled — app timer blocking will not work until the user enables it in Settings → Accessibility.")
        }

        createNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
        schedulePeriodicJobIfNeeded(this)
        scheduleEndOfDayJob(this)
        finalizeYesterdayIfNeeded(this)
        // forceOverwrite=false: the service restarts often; only recompute days that need it.
        Thread { try { runFullBackfill(this, forceOverwrite = false) } catch (e: Exception) {} }.start()

        handler.post(uploadRunnable)
        handler.post(enforceTimerRunnable)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (wakeLock?.isHeld == false) wakeLock?.acquire(10 * 60 * 1000L)
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        super.onDestroy()
        handler.removeCallbacks(uploadRunnable)
        handler.removeCallbacks(enforceTimerRunnable)
        wakeLock?.let { if (it.isHeld) it.release() }
        sendBroadcast(Intent("com.example.untitled5.RESTART_SERVICE"))
        scheduleImmediateRestart()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        scheduleImmediateRestart()
    }

    private fun scheduleImmediateRestart() {
        val pi = PendingIntent.getService(
            applicationContext, 1,
            Intent(applicationContext, UsageTrackerService::class.java),
            PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
        )
        (getSystemService(Context.ALARM_SERVICE) as AlarmManager).set(
            AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 2_000L, pi
        )
    }

    private fun createNotificationChannel() {
        val channel = NotificationChannel(CHANNEL_ID, "Usage Tracker", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Usage Tracker Running")
            .setContentText("Monitoring app usage in background…")
            .setSmallIcon(android.R.drawable.ic_menu_info_details)
            .setOngoing(true)
            .build()
}

class UsageTrackerJobService : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        val isEod = params?.jobId == UsageTrackerService.JOB_ID_EOD
        Thread {
            try {
                UsageTrackerService.doUpload(applicationContext, isEod)
                if (!isEod) UsageTrackerService.runFullBackfill(applicationContext, forceOverwrite = false)
            } catch (e: Exception) {} finally {
                jobFinished(params, false)
                if (isEod) UsageTrackerService.scheduleEndOfDayJob(applicationContext)
            }
        }.start()
        return true
    }
    override fun onStopJob(params: JobParameters?): Boolean = true
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED ||
            intent?.action == "android.intent.action.QUICKBOOT_POWERON" ||
            intent?.action == "com.htc.intent.action.QUICKBOOT_POWERON") {
            UsageTrackerService.schedulePeriodicJobIfNeeded(context)
            UsageTrackerService.scheduleEndOfDayJob(context)
            UsageTrackerService.startService(context)
        }
    }
}

class ServiceWatchdogReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        UsageTrackerService.startService(context)
    }
}
