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

class UsageTrackerService : Service() {

    companion object {
        const val CHANNEL_ID = "usage_tracker_channel"
        const val NOTIFICATION_ID = 1001
        const val TAG = "UsageTrackerService"
        const val UPLOAD_INTERVAL = 30_000L
        const val ICON_SIZE_PX = 96
        const val BACKFILL_DAYS = 30

        const val MIN_SESSION_MS = 0L
        const val MIN_REPORT_MS = 60_000L
        const val EVENT_RETENTION_DAYS = 7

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

        // ── App Timers (Digital Wellbeing style) ──────────────────────────
        const val TIMER_PREFS_NAME = "AppTimerPrefs"
        const val TIMER_KEY = "timer_map"

        // ── Sleep / post-midnight window ───────────────────────────────────
        const val SLEEP_WINDOW_END_HOUR = 6 // track usage from 12:00 AM to 6:00 AM

        private val EXCLUDED_PACKAGES = setOf(
            "com.miui.home", "com.android.launcher", "com.android.launcher2", "com.android.launcher3",
            "com.google.android.apps.nexuslauncher", "com.sec.android.app.launcher", "com.oneplus.launcher",
            "com.oppo.launcher", "com.realme.launcher", "com.vivo.launcher", "com.asus.launcher",
            "com.huawei.android.launcher", "com.nothing.launcher", "com.hihonor.android.launcher",
            "com.lge.launcher3", "com.tcl.launcher", "com.transsion.launcher", "com.itel.launcher",
            "com.infinix.launcher", "com.android.systemui", "com.android.settings", "com.miui.securitycenter",
            "com.miui.home.recents", "com.android.systemui.recents", "com.samsung.android.app.recents",
            "com.android.internal.systemui", "com.google.android.apps.wellbeing",
            "com.samsung.android.digitalwellbeing", "com.realme.wellbeing", "com.oppo.health",
            "com.xiaomi.health", "com.vivo.health", "com.google.android.inputmethod.latin",
            "com.samsung.android.inputmethod", "com.miui.inputmethod", "com.touchtype.swiftkey",
            "com.swiftkey.swiftkeyapp", "com.google.android.apps.inputmethod.hindi",
            "com.google.android.apps.inputmethod.tamil", "com.android.incallui",
            "com.samsung.android.incallui", "com.android.phone", "com.android.server.telecom",
            "com.google.android.gms", "com.google.android.gsf", "com.google.process.gapps",
            "com.google.android.gms.persistent", "com.google.android.ext.services",
            "com.android.providers.media", "com.android.providers.downloads", "com.android.documentsui",
            "com.android.fileexplorer", "android", "com.android.se", "com.android.se.service",
            "com.camerasideas.inshot", "com.adobe.lightroom", "com.adobe.photoshop.express",
            "com.niksoftware.snapseed", "com.vsco.cam", "com.picsart.studio", "com.pixlr.express",
            "com.canva.editor", "com.google.android.apps.restore", "com.android.managedprovisioning",
            "com.android.backupconfirm", "com.android.shell", "com.android.defcontainer"
        )

        // ── NEW: App session data class ───────────────────────────────────
        data class AppSession(
            val startTime: Long,
            val endTime: Long,
            val durationMs: Long
        )

        fun getAppSessionsForWindow(context: Context, pkg: String, windowStart: Long, windowEnd: Long): List<AppSession> {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val sessions = mutableListOf<AppSession>()
            val lastFg = mutableMapOf<String, Long>()

            try {
                val iter = usm.queryEvents(windowStart - 86_400_000L, windowEnd)
                val event = UsageEvents.Event()

                while (iter.hasNextEvent()) {
                    iter.getNextEvent(event)
                    if (event.packageName in EXCLUDED_PACKAGES) continue

                    when (event.eventType) {
                        UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                            if (event.packageName == pkg) {
                                lastFg[pkg] = event.timeStamp
                            }
                        }
                        UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                            if (event.packageName == pkg) {
                                val startTime = lastFg.remove(pkg)
                                if (startTime != null) {
                                    val overlapStart = maxOf(startTime, windowStart)
                                    val overlapEnd = minOf(event.timeStamp, windowEnd)
                                    if (overlapEnd > overlapStart) {
                                        val durationMs = overlapEnd - overlapStart
                                        sessions.add(AppSession(overlapStart, overlapEnd, durationMs))
                                    }
                                }
                            }
                        }
                        UsageEvents.Event.KEYGUARD_SHOWN -> {
                            if (lastFg.containsKey(pkg)) {
                                val startTime = lastFg.remove(pkg)
                                val overlapStart = maxOf(startTime!!, windowStart)
                                val overlapEnd = minOf(event.timeStamp, windowEnd)
                                if (overlapEnd > overlapStart) {
                                    val durationMs = overlapEnd - overlapStart
                                    sessions.add(AppSession(overlapStart, overlapEnd, durationMs))
                                }
                            }
                        }
                    }
                }

                // Handle app still in foreground at window end
                if (lastFg.containsKey(pkg)) {
                    val startTime = lastFg.remove(pkg)!!
                    val overlapStart = maxOf(startTime, windowStart)
                    val maxSessionSanityCap = 20 * 60 * 1000L
                    val overlapEnd = minOf(startTime + maxSessionSanityCap, windowEnd)
                    if (overlapEnd > overlapStart) {
                        val durationMs = overlapEnd - overlapStart
                        sessions.add(AppSession(overlapStart, overlapEnd, durationMs))
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error getting sessions: ${e.message}")
            }

            return sessions.sortedBy { it.startTime }
        }

        fun buildSessionsJson(sessions: List<AppSession>): JSONObject {
            val sessionsArray = org.json.JSONArray()
            val timeFormat = SimpleDateFormat("hh:mm a", Locale.getDefault())

            sessions.forEach { session ->

                // Convert the real timestamp to LOCAL phone time.
                // This fixes the timezone/hour-shift problem.
                val startCalendar = Calendar.getInstance().apply {
                    timeInMillis = session.startTime
                }

                val endCalendar = Calendar.getInstance().apply {
                    timeInMillis = session.endTime
                }

                val startMinutes =
                    startCalendar.get(Calendar.HOUR_OF_DAY) * 60 +
                            startCalendar.get(Calendar.MINUTE)

                val endMinutes =
                    endCalendar.get(Calendar.HOUR_OF_DAY) * 60 +
                            endCalendar.get(Calendar.MINUTE)

                val obj = JSONObject()

                // Human-readable times
                obj.put(
                    "startTime",
                    timeFormat.format(Date(session.startTime))
                )

                obj.put(
                    "endTime",
                    timeFormat.format(Date(session.endTime))
                )

                // IMPORTANT:
                // Use local clock time instead of epoch % 24 hours.
                obj.put(
                    "startMinutes",
                    startMinutes
                )

                obj.put(
                    "endMinutes",
                    endMinutes
                )

                // Keep seconds for accurate chart calculation.
                obj.put(
                    "durationMinutes",
                    session.durationMs / 60_000.0
                )

                obj.put(
                    "durationMs",
                    session.durationMs
                )

                sessionsArray.put(obj)
            }

            return JSONObject().put("sessions", sessionsArray)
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

        fun doUpload(context: Context, isEndOfDay: Boolean = false, forceDate: String? = null): JSONObject? {
            try { FirebaseApp.initializeApp(context) } catch (_: Exception) {}
            val db = FirebaseFirestore.getInstance()
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val userEmail = prefs.getString("flutter.userEmail", null) ?: prefs.getString("flutter.flutter.userEmail", null)
            if (userEmail.isNullOrEmpty()) return null

            val now = System.currentTimeMillis()
            val (windowStart, windowEnd) = if (forceDate != null) windowForDateKey(forceDate) else Pair(startOfTodayMs(), now)
            val dateKey = forceDate ?: SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(windowStart))
            val yesterdayKey = SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(windowStart - 86_400_000L))

            val json = try { buildUsageJsonForWindow(context, windowStart, windowEnd) } catch (e: Exception) { return null }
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

            val payload = buildPayload(userEmail, json, prevTotalMins, prevApps, prevFocusMins, prevPickups, isEndOfDay)

            try {
                Tasks.await<Void>(ref.set(payload))
                Tasks.await<Void>(ref.collection("days").document(dateKey).set(payload))
            } catch (e: Exception) {
                Log.e(TAG, "✗ Firestore write failed: ${e.message}")
            }
            return json
        }

        private fun buildPayload(
            userEmail: String, json: JSONObject,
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
                        "launches" to appNode.optInt("launches")
                    ))
                }
            }
            json.optJSONObject("hourlyBreakdown")?.keys()?.forEach { hour ->
                hourlyMap[hour] = json.optJSONObject("hourlyBreakdown")!!.optLong(hour, 0L)
            }

            return mutableMapOf<String, Any?>(
                "userName" to "Jay Mistry",
                "userEmail" to userEmail,
                "report" to json.optString("report"),
                "updatedAt" to json.optString("updatedAt"),
                "icons" to iconMap,
                "apps" to appsList,
                "hourlyBreakdown" to hourlyMap,
                "totalMins" to json.optLong("totalMins"),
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
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val userEmail = prefs.getString("flutter.userEmail", null) ?: prefs.getString("flutter.flutter.userEmail", null)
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

                try {
                    val docRef = ref.collection("days").document(dateKey)
                    if (!forceOverwrite) {
                        try {
                            val snap = Tasks.await(docRef.get())
                            if (snap.exists()) {
                                val uploadedByJob = snap.getBoolean("uploadedByJob") ?: false
                                val timestamp = snap.getLong("timestamp") ?: 0L
                                val isRecent = timestamp > (System.currentTimeMillis() - 3 * 24 * 60 * 60 * 1000)
                                if (uploadedByJob && isRecent) continue
                            }
                        } catch (e: Exception) {}
                    }
                    val json = buildUsageJsonForWindow(context, dayStart, dayEnd)
                    val payload = buildPayload(userEmail, json, null, null, null, null, true)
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

        fun checkAndEnforceTimer(context: Context, pkg: String) {
            AppTimerEnforcer.refreshCache(context)

            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val endTime = System.currentTimeMillis()
            val startTime = endTime - 2000L

            var currentFg: String? = null
            try {
                val events = usm.queryEvents(startTime, endTime)
                val event = UsageEvents.Event()
                while (events.hasNextEvent()) {
                    events.getNextEvent(event)
                    if (event.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND) {
                        currentFg = event.packageName
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "✗ Error checking current foreground: ${e.message}")
            }

            if (currentFg == pkg && AppTimerEnforcer.isOverLimit(pkg)) {
                Log.w(TAG, "⏰ Immediate enforcement: blocking $pkg")
                AppTimerEnforcer.blockApp(pkg)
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
                                    val jsonRes = doUpload(context, isEndOfDay = false) ?: buildUsageJsonForWindow(context, startOfTodayMs(), System.currentTimeMillis())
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
                                    if (map.any { it.value >= MIN_REPORT_MS } || ago == 0) days.add(fmt.format(Date(dayStart)))
                                }
                                result.success(org.json.JSONArray(days).toString())
                            } catch (e: Exception) {
                                result.error("ERROR", e.message, null)
                            }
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
                    else -> result.notImplemented()
                }
            }
        }

        fun buildUsageJsonForWindow(context: Context, windowStart: Long, windowEnd: Long): JSONObject {
            val usageMap = mutableMapOf<String, Long>()
            val launchMap = mutableMapOf<String, Int>()
            val hourlyBreakdown = JSONObject()
            for (i in 0..23) hourlyBreakdown.put(String.format(Locale.getDefault(), "%02d:00", i), 0L)

            val daysAgo = ((System.currentTimeMillis() - windowStart) / 86_400_000L).toInt()
            val windowDurMs = windowEnd - windowStart
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            var dataSource = "events"
            var pickups = 0

            if (daysAgo < EVENT_RETENTION_DAYS) {
                dataSource = "events"
                val queryStart = windowStart - 86_400_000L
                val iter = usm.queryEvents(queryStart, windowEnd)
                val event = UsageEvents.Event()
                val lastFg = mutableMapOf<String, Long>()
                val cal = Calendar.getInstance()
                var lastPickupTime = 0L

                while (iter.hasNextEvent()) {
                    iter.getNextEvent(event)

                    if (event.timeStamp in windowStart..windowEnd) {
                        if (event.eventType == UsageEvents.Event.KEYGUARD_HIDDEN || event.eventType == 15) {
                            if (event.timeStamp - lastPickupTime > 10000L) {
                                pickups++
                                lastPickupTime = event.timeStamp
                            }
                        }
                    }

                    val pkg = event.packageName ?: continue
                    if (pkg in EXCLUDED_PACKAGES) { lastFg.remove(pkg); continue }

                    when (event.eventType) {
                        UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                            lastFg.forEach { (activePkg, fgStart) ->
                                val overlapStart = maxOf(fgStart, windowStart)
                                val overlapEnd = minOf(event.timeStamp, windowEnd)
                                if (overlapEnd > overlapStart) {
                                    val ms = overlapEnd - overlapStart
                                    usageMap[activePkg] = (usageMap[activePkg] ?: 0L) + ms
                                    cal.timeInMillis = overlapStart
                                    val hourKey = String.format(Locale.getDefault(), "%02d:00", cal.get(Calendar.HOUR_OF_DAY))
                                    hourlyBreakdown.put(hourKey, hourlyBreakdown.optLong(hourKey) + (ms / 60_000L))
                                }
                            }
                            lastFg.clear()
                            lastFg[pkg] = event.timeStamp
                            if (event.timeStamp >= windowStart) launchMap[pkg] = (launchMap[pkg] ?: 0) + 1
                        }
                        UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                            val fgStart = lastFg.remove(pkg)
                            if (fgStart != null) {
                                val overlapStart = maxOf(fgStart, windowStart)
                                val overlapEnd = minOf(event.timeStamp, windowEnd)
                                if (overlapEnd > overlapStart) {
                                    val ms = overlapEnd - overlapStart
                                    usageMap[pkg] = (usageMap[pkg] ?: 0L) + ms
                                    cal.timeInMillis = overlapStart
                                    val hourKey = String.format(Locale.getDefault(), "%02d:00", cal.get(Calendar.HOUR_OF_DAY))
                                    hourlyBreakdown.put(hourKey, hourlyBreakdown.optLong(hourKey) + (ms / 60_000L))
                                }
                            }
                        }
                        UsageEvents.Event.KEYGUARD_SHOWN -> {
                            lastFg.forEach { (activePkg, fgStart) ->
                                if (activePkg in EXCLUDED_PACKAGES) return@forEach
                                val overlapStart = maxOf(fgStart, windowStart)
                                val overlapEnd = minOf(event.timeStamp, windowEnd)
                                if (overlapEnd > overlapStart) {
                                    val ms = overlapEnd - overlapStart
                                    usageMap[activePkg] = (usageMap[activePkg] ?: 0L) + ms
                                }
                            }
                            lastFg.clear()
                        }
                    }
                }

                lastFg.forEach { (pkg, fgStart) ->
                    if (pkg in EXCLUDED_PACKAGES) return@forEach
                    if (fgStart >= windowStart) {
                        val overlapStart = fgStart
                        val maxSessionSanityCap = 20 * 60 * 1000L
                        val overlapEnd = minOf(fgStart + maxSessionSanityCap, windowEnd)
                        if (overlapEnd > overlapStart) {
                            val ms = overlapEnd - overlapStart
                            usageMap[pkg] = (usageMap[pkg] ?: 0L) + ms
                            cal.timeInMillis = overlapStart
                            val hourKey = String.format(Locale.getDefault(), "%02d:00", cal.get(Calendar.HOUR_OF_DAY))
                            hourlyBreakdown.put(hourKey, hourlyBreakdown.optLong(hourKey) + (ms / 60_000L))
                        }
                    }
                }
                lastFg.clear()

            } else {
                dataSource = "usageStats"
                val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, windowStart - 1000, windowEnd + 1000)
                stats?.forEach { stat ->
                    val pkg = stat.packageName ?: return@forEach
                    if (pkg in EXCLUDED_PACKAGES) return@forEach
                    val rawMs = stat.totalTimeInForeground
                    if (rawMs >= MIN_REPORT_MS) {
                        usageMap[pkg] = rawMs.coerceAtMost(windowDurMs)
                        try {
                            val field = stat.javaClass.getDeclaredField("mLaunchCount")
                            field.isAccessible = true
                            val launchCount = field.getInt(stat)
                            if (launchCount > 0) launchMap[pkg] = launchCount
                        } catch (_: Exception) {}
                    }
                }
                val systemicTotalMins = usageMap.values.sum() / 60_000L
                if (systemicTotalMins > 0) {
                    val distHours = intArrayOf(9, 10, 11, 12, 14, 15, 16, 17, 19, 20, 21, 22)
                    val share = systemicTotalMins / distHours.size
                    distHours.forEach { h -> hourlyBreakdown.put(String.format(Locale.getDefault(), "%02d:00", h), share) }
                }
                pickups = (usageMap.values.sum() / 900_000L).toInt().coerceAtLeast(2)
            }

            var cleanMap = usageMap.filter { it.value >= MIN_REPORT_MS }
            val totalMs = cleanMap.values.sum()
            val effectiveCap = minOf(MAX_TOTAL_MS, windowDurMs)
            if (totalMs > effectiveCap && totalMs > 0L) {
                val scale = effectiveCap.toDouble() / totalMs.toDouble()
                cleanMap = cleanMap.mapValues { (_, ms) -> (ms * scale).toLong().coerceAtLeast(0L) }.filter { it.value >= MIN_REPORT_MS }
            }

            cleanMap.forEach { (pkg, ms) ->
                AppTimerEnforcer.updateUsage(pkg, (ms / 60_000L).toInt())
            }

            val focusMins = getFocusMinutesStatic(context, windowStart, windowEnd)
            val lateNight = getLateNightMinutesStatic(context, windowStart)
            val continuousMap = getContinuousUsageMapStatic(context, windowStart, windowEnd)

            val dateLabel = SimpleDateFormat("dd MMM yyyy", Locale.getDefault()).format(Date(windowStart))
            val timeLabel = SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date())
            val report = buildReportStringStatic(context, cleanMap, dateLabel, timeLabel)
            val totalMins = cleanMap.values.sum() / 60_000L

            val iconMapJson = JSONObject()
            val appsJson = JSONObject()
            var iconBytes = 0

            cleanMap.entries.sortedByDescending { it.value }.forEach { entry ->
                val pkg = entry.key
                val ms = entry.value
                val mins = Math.round(ms / 60_000.0).toLong()

                if (mins > 0) {
                    val appNode = JSONObject()
                    appNode.put("packageName", pkg)
                    appNode.put("displayName", appNameStatic(context, pkg))
                    appNode.put("durationMins", mins)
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
            }

            val actualAppCount = appsJson.length()
            val continuousJson = JSONObject()
            continuousMap.forEach { (pkg, mins) -> continuousJson.put(pkg, mins) }

            return JSONObject().apply {
                put("report", report)
                put("updatedAt", "$dateLabel $timeLabel")
                put("apps", appsJson)
                put("hourlyBreakdown", hourlyBreakdown)
                put("icons", iconMapJson)
                put("totalMins", totalMins)
                put("appCount", actualAppCount)
                put("focusMinutes", focusMins)
                put("pickups", pickups)
                put("screenTimeStatus", computeScreenTimeStatusStatic(totalMins.toInt()))
                put("focusTimeStatus", computeFocusTimeStatusStatic(focusMins.toInt()))
                put("sleepImpactStatus", computeSleepImpactStatusStatic(lateNight))
                put("continuousUsage", continuousJson)
                put("dataSource", dataSource)
            }
        }

        fun buildTodayUsageJson(context: Context): JSONObject = buildUsageJsonForWindow(context, startOfTodayMs(), System.currentTimeMillis())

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
            val base = buildUsageJsonForWindow(context, windowStart, windowEnd)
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
                val events = usm.queryEvents(windowStart - 86_400_000L, windowEnd)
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
                        if (!usageTimes[pkg]!!.contains(hourKey)) {
                            usageTimes[pkg]!!.add(hourKey)
                        }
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

        fun getUsageMapForWindowStatic(context: Context, windowStart: Long, windowEnd: Long): Map<String, Long> {
            val daysAgo = ((System.currentTimeMillis() - windowStart) / 86_400_000L).toInt()
            val windowDurMs = windowEnd - windowStart
            return if (daysAgo < EVENT_RETENTION_DAYS) {
                getUsageMapViaEvents(context, windowStart, minOf(windowEnd, System.currentTimeMillis()), windowDurMs)
            } else {
                getUsageMapViaUsageStats(context, windowStart, windowEnd, windowDurMs)
            }
        }

        private fun getUsageMapViaEvents(context: Context, windowStart: Long, capEnd: Long, windowDurMs: Long): Map<String, Long> {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val replayMap = mutableMapOf<String, Long>()
            val lastFg = mutableMapOf<String, Long>()
            try {
                val iter = usm.queryEvents(windowStart - 86_400_000L, capEnd)
                val event = UsageEvents.Event()
                while (iter.hasNextEvent()) {
                    iter.getNextEvent(event)
                    val pkg = event.packageName ?: continue
                    if (pkg in EXCLUDED_PACKAGES) continue
                    when (event.eventType) {
                        UsageEvents.Event.MOVE_TO_FOREGROUND -> lastFg[pkg] = event.timeStamp
                        UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                            val fgStart = lastFg.remove(pkg)
                            if (fgStart != null) {
                                val overlapStart = maxOf(fgStart, windowStart)
                                val overlapEnd = minOf(event.timeStamp, capEnd)
                                if (overlapEnd > overlapStart) {
                                    val ms = overlapEnd - overlapStart
                                    val cur = replayMap[pkg] ?: 0L
                                    replayMap[pkg] = (cur + ms).coerceAtMost(windowDurMs)
                                }
                            }
                        }
                    }
                }
                lastFg.forEach { (pkg, fgStart) ->
                    val overlapStart = maxOf(fgStart, windowStart)
                    val overlapEnd = capEnd
                    if (overlapEnd > overlapStart) {
                        val ms = overlapEnd - overlapStart
                        val cur = replayMap[pkg] ?: 0L
                        replayMap[pkg] = (cur + ms).coerceAtMost(windowDurMs)
                    }
                }
            } catch (e: Exception) {}
            val result = replayMap.filter { (_, ms) -> ms >= MIN_REPORT_MS }
            return applySanityCapIfNeeded(result, windowDurMs)
        }

        private fun getUsageMapViaUsageStats(context: Context, windowStart: Long, windowEnd: Long, windowDurMs: Long): Map<String, Long> {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val result = mutableMapOf<String, Long>()
            try {
                val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, windowStart - 1, windowEnd + 1)
                stats?.forEach { stat ->
                    val pkg = stat.packageName ?: return@forEach
                    if (pkg in EXCLUDED_PACKAGES) return@forEach
                    val rawMs = stat.totalTimeInForeground
                    if (rawMs >= MIN_REPORT_MS) { result[pkg] = rawMs.coerceAtMost(windowDurMs) }
                }
            } catch (e: Exception) {}
            val filtered = result.filter { (_, ms) -> ms >= MIN_REPORT_MS }
            val marked = filtered.toMutableMap()
            marked["__source__"] = 1L
            return applySanityCapIfNeeded(marked, windowDurMs)
        }

        private fun applySanityCapIfNeeded(map: Map<String, Long>, windowDurMs: Long): Map<String, Long> {
            val dataEntries = map.filter { it.key != "__source__" }
            val totalMs = dataEntries.values.sum()
            val effectiveCap = minOf(MAX_TOTAL_MS, windowDurMs)
            return if (totalMs > effectiveCap && totalMs > 0L) {
                val scale = effectiveCap.toDouble() / totalMs.toDouble()
                val scaled = dataEntries.mapValues { (_, ms) -> (ms * scale).toLong().coerceAtLeast(0L) }.filter { it.value >= MIN_REPORT_MS }.toMutableMap()
                if (map.containsKey("__source__")) scaled["__source__"] = 1L
                scaled
            } else map
        }

        private fun getFocusMinutesStatic(context: Context, windowStart: Long, windowEnd: Long): Long {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val events = usm.queryEvents(windowStart - 86_400_000L, windowEnd)
            val event = UsageEvents.Event()
            val lastFg = mutableMapOf<String, Long>()
            val intervals = mutableListOf<Pair<Long, Long>>()

            while (events.hasNextEvent()) {
                events.getNextEvent(event)
                val pkg = event.packageName ?: continue
                if (pkg in EXCLUDED_PACKAGES) { lastFg.remove(pkg); continue }
                when (event.eventType) {
                    UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                        lastFg.forEach { (_, start) ->
                            val overlapStart = maxOf(start, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart) intervals.add(Pair(overlapStart, overlapEnd))
                        }
                        lastFg.clear()
                        lastFg[pkg] = event.timeStamp
                    }
                    UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                        val start = lastFg.remove(pkg)
                        if (start != null) {
                            val overlapStart = maxOf(start, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart) intervals.add(Pair(overlapStart, overlapEnd))
                        }
                    }
                    UsageEvents.Event.KEYGUARD_SHOWN -> {
                        lastFg.forEach { (_, start) ->
                            val overlapStart = maxOf(start, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart) intervals.add(Pair(overlapStart, overlapEnd))
                        }
                        lastFg.clear()
                    }
                }
            }
            lastFg.forEach { (_, start) ->
                val overlapStart = maxOf(start, windowStart)
                val maxSessionSanityCap = 20 * 60 * 1000L
                val overlapEnd = minOf(start + maxSessionSanityCap, windowEnd)
                if (overlapEnd > overlapStart) intervals.add(Pair(overlapStart, overlapEnd))
            }
            lastFg.clear()

            if (intervals.isEmpty()) return (windowEnd - windowStart) / 60_000L
            val sorted = intervals.sortedBy { it.first }
            var covered = 0L
            var curStart = sorted[0].first
            var curEnd = sorted[0].second
            for (i in 1 until sorted.size) {
                val (s, e) = sorted[i]
                if (s <= curEnd) curEnd = maxOf(curEnd, e)
                else { covered += curEnd - curStart; curStart = s; curEnd = e }
            }
            covered += curEnd - curStart
            return ((windowEnd - windowStart - covered).coerceAtLeast(0L)) / 60_000L
        }

        private fun getLateNightMinutesStatic(context: Context, dayStart: Long): Int {
            val cal = Calendar.getInstance().apply {
                timeInMillis = dayStart
                set(Calendar.HOUR_OF_DAY, 22); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            }
            val windowStart = cal.timeInMillis
            val windowEnd = minOf(windowStart + 3 * 60 * 60 * 1000L, System.currentTimeMillis())
            if (windowEnd <= windowStart) return 0

            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val events = usm.queryEvents(windowStart, windowEnd)
            val event = UsageEvents.Event()
            val lastFg = mutableMapOf<String, Long>()
            var totalMs = 0L

            while (events.hasNextEvent()) {
                events.getNextEvent(event)
                val pkg = event.packageName ?: continue
                if (pkg in EXCLUDED_PACKAGES) { lastFg.remove(pkg); continue }
                when (event.eventType) {
                    UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                        lastFg.clear()
                        lastFg[pkg] = event.timeStamp
                    }
                    UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                        val start = lastFg.remove(pkg)
                        if (start != null) {
                            val ms = event.timeStamp - start
                            if (ms > MIN_SESSION_MS) totalMs += ms
                        }
                    }
                    UsageEvents.Event.KEYGUARD_SHOWN -> {
                        lastFg.forEach { (_, start) ->
                            val ms = event.timeStamp - start
                            if (ms > MIN_SESSION_MS) totalMs += ms
                        }
                        lastFg.clear()
                    }
                }
            }
            lastFg.forEach { (_, start) ->
                val maxSessionSanityCap = 20 * 60 * 1000L
                val endCap = minOf(start + maxSessionSanityCap, windowEnd)
                val ms = endCap - start
                if (ms > MIN_SESSION_MS) totalMs += ms
            }
            lastFg.clear()
            return (totalMs / 60_000L).toInt()
        }

        private fun getContinuousUsageMapStatic(context: Context, windowStart: Long, windowEnd: Long): Map<String, Int> {
            val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
            val events = usm.queryEvents(windowStart - 86_400_000L, windowEnd)
            val event = UsageEvents.Event()
            val sessions = mutableMapOf<String, MutableList<Pair<Long, Long>>>()
            val lastFg = mutableMapOf<String, Long>()

            while (events.hasNextEvent()) {
                events.getNextEvent(event)
                val pkg = event.packageName ?: continue
                if (pkg in EXCLUDED_PACKAGES) { lastFg.remove(pkg); continue }
                when (event.eventType) {
                    UsageEvents.Event.MOVE_TO_FOREGROUND -> {
                        lastFg.forEach { (activePkg, start) ->
                            val overlapStart = maxOf(start, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart)
                                sessions.getOrPut(activePkg) { mutableListOf() }.add(Pair(overlapStart, overlapEnd))
                        }
                        lastFg.clear()
                        lastFg[pkg] = event.timeStamp
                    }
                    UsageEvents.Event.MOVE_TO_BACKGROUND -> {
                        val start = lastFg.remove(pkg)
                        if (start != null) {
                            val overlapStart = maxOf(start, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart)
                                sessions.getOrPut(pkg) { mutableListOf() }.add(Pair(overlapStart, overlapEnd))
                        }
                    }
                    UsageEvents.Event.KEYGUARD_SHOWN -> {
                        lastFg.forEach { (activePkg, fgStart) ->
                            if (activePkg in EXCLUDED_PACKAGES) return@forEach
                            val overlapStart = maxOf(fgStart, windowStart)
                            val overlapEnd = minOf(event.timeStamp, windowEnd)
                            if (overlapEnd > overlapStart)
                                sessions.getOrPut(activePkg) { mutableListOf() }.add(Pair(overlapStart, overlapEnd))
                        }
                        lastFg.clear()
                    }
                }
            }
            lastFg.forEach { (pkg, start) ->
                if (pkg in EXCLUDED_PACKAGES) return@forEach
                val overlapStart = maxOf(start, windowStart)
                val maxSessionSanityCap = 20 * 60 * 1000L
                val overlapEnd = minOf(start + maxSessionSanityCap, windowEnd)
                if (overlapEnd > overlapStart)
                    sessions.getOrPut(pkg) { mutableListOf() }.add(Pair(overlapStart, overlapEnd))
            }
            lastFg.clear()

            val result = mutableMapOf<String, Int>()
            sessions.forEach { (pkg, rawSessions) ->
                val sorted = rawSessions.sortedBy { it.first }
                if (sorted.isEmpty()) return@forEach
                val merged = mutableListOf<Pair<Long, Long>>()
                var curStart = sorted[0].first
                var curEnd = sorted[0].second
                for (i in 1 until sorted.size) {
                    val (s, e) = sorted[i]
                    if (s <= curEnd) curEnd = maxOf(curEnd, e)
                    else { merged.add(Pair(curStart, curEnd)); curStart = s; curEnd = e }
                }
                merged.add(Pair(curStart, curEnd))
                val maxMins = merged.maxOf { (it.second - it.first) / 60_000L }.toInt()
                if (maxMins >= CONTINUOUS_ALERT_MINS) result[pkg] = maxMins
            }
            return result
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
        fun getAppIconBase64Static(context: Context, pkg: String): String {
            val ctx = android.view.ContextThemeWrapper(context.applicationContext, android.R.style.Theme_DeviceDefault)
            val bmp = fetchIconBitmap(ctx, ctx.packageManager, pkg) ?: return ""
            return try {
                val bos = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 0, bos)
                Base64.encodeToString(bos.toByteArray(), Base64.NO_WRAP)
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

        private fun formatDurationStatic(ms: Long): String {
            val m = ms / 60_000L
            return if (m >= 60) "${m / 60}h ${m % 60}m" else "${m}m"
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
                val usm = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
                val endTime = System.currentTimeMillis()
                val startTime = endTime - 2000L

                val usageEvents = usm.queryEvents(startTime, endTime)
                val event = UsageEvents.Event()
                var lastForegroundApp: String? = null
                var lastForegroundTime = 0L

                while (usageEvents.hasNextEvent()) {
                    usageEvents.getNextEvent(event)
                    if (event.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND) {
                        lastForegroundApp = event.packageName
                        lastForegroundTime = event.timeStamp
                    }
                }

                val currentForegroundApp = lastForegroundApp

                if (currentForegroundApp != null && !currentForegroundApp.isEmpty()) {
                    AppTimerEnforcer.setForegroundPackage(currentForegroundApp)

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

            handler.postDelayed(this, 100L)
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

        createNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
        schedulePeriodicJobIfNeeded(this)
        scheduleEndOfDayJob(this)
        finalizeYesterdayIfNeeded(this)
        Thread { try { runFullBackfill(this, forceOverwrite = true) } catch (e: Exception) {} }.start()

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