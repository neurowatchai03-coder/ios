package com.example.untitled5

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.text.TextUtils
import android.util.Log
import android.content.ComponentName
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    companion object {
        const val TAG = "MainActivity"
        const val LIFECYCLE_CHANNEL = "com.example.untitled5/lifecycle"
        const val CONTENT_ANALYSIS_CHANNEL = "com.example.untitled5/contentAnalysis"
        const val WELLBEING_CHANNEL = "com.example.untitled5/wellbeing"
        const val FOCUS_USAGE_CHANNEL = "com.example.untitled5/focusUsage"
        const val PERMISSIONS_CHANNEL = "com.example.untitled5/permissions"
        const val NOTIFICATION_INSIGHTS_CHANNEL = "com.example.untitled5/notificationInsights"
        const val NOTIFICATIONS_CHANNEL = "com.example.untitled5/notifications"
        const val LIVE_ALERTS_CHANNEL = "com.example.untitled5/liveAlerts"
        private const val PERMISSION_REQUEST_CODE = 123
    }

    private var notificationContent: String? = null
    private var cachedNotificationSeverity: String? = null
    private var showWellnessAlert: Boolean = false
    private var alertReceiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Log.d(TAG, "✅ MainActivity onCreate")

        handleIntentData(intent)
        scheduleServiceWatchdog()
        UsageTrackerService.finalizeYesterdayIfNeeded(this)
    }

    override fun onResume() {
        super.onResume()
        Log.d(TAG, "✅ MainActivity onResume — checking day boundary")
        UsageTrackerService.finalizeYesterdayIfNeeded(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntentData(intent)
        this.intent = intent
    }

    private fun handleIntentData(intent: Intent?) {
        if (intent == null) return

        if (intent.getBooleanExtra("show_wellness_alert", false)) {
            notificationContent = intent.getStringExtra("alert_content") ?: intent.getStringExtra("ai_advice") ?: ""
            cachedNotificationSeverity = intent.getStringExtra("severity") ?: "medium"
            showWellnessAlert = true
            Log.d(TAG, "✅ App opened from wellness notification with content: $notificationContent")
        }

        if (intent.getBooleanExtra("show_support_screen", false)) {
            notificationContent = intent.getStringExtra("detected_content") ?: ""
            Log.d(TAG, "✅ App opened from support notification with content: $notificationContent")
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        UsageTrackerService.registerChannel(this, flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LIFECYCLE_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "onUserLoggedIn" -> {
                    startTrackerService()
                    scheduleServiceWatchdog()
                    UsageTrackerService.finalizeYesterdayIfNeeded(this@MainActivity)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // ✅ REMOVED: Accessibility Service channel (no longer needed)
        // We're using app timer enforcement via app process killing instead
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CONTENT_ANALYSIS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // These methods are no longer supported (Accessibility Service removed for Play Protect)
                "checkAccessibilityEnabled" -> {
                    // ✅ REMOVED: No longer using Accessibility Service
                    result.success(false)
                }
                "openAccessibilitySettings" -> {
                    // ✅ REMOVED: No longer using Accessibility Service
                    Log.d(TAG, "Accessibility Service settings not available (removed for Play Protect)")
                    result.success(false)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission()
                    result.success(true)
                }
                "saveUserEmail" -> {
                    val email = call.argument<String>("email") ?: ""
                    try {
                        File("${applicationContext.filesDir}/user_email.txt").writeText(email)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("FILE_WRITE_FAILED", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WELLBEING_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getSettings" -> result.success(
                    org.json.JSONObject()
                        .put("breakOn", WellbeingCoach.breakEnabled(this))
                        .put("breakMins", WellbeingCoach.breakMinutes(this))
                        .put("limitWarn", WellbeingCoach.limitWarnings(this)).toString()
                )
                "setSettings" -> {
                    WellbeingCoach.configure(
                        this, call.argument<Boolean>("breakOn"),
                        call.argument<Int>("breakMins"), call.argument<Boolean>("limitWarn")
                    )
                    result.success(true)
                }
                "getStats" -> result.success(WellbeingCoach.stats(this, call.argument<Int>("days") ?: 7))
                "getSleepNights" -> Thread {
                    val r = try { WellbeingCoach.sleepNights(this, call.argument<Int>("nights") ?: 7) } catch (e: Exception) { "[]" }
                    runOnUiThread { result.success(r) }
                }.start()
                "getWindowUsage" -> {
                    val s = call.argument<Number>("start")?.toLong() ?: 0L
                    val e = call.argument<Number>("end")?.toLong() ?: System.currentTimeMillis()
                    Thread {
                        val r = try { WellbeingCoach.windowUsage(this, s, e) } catch (ex: Exception) { "{}" }
                        runOnUiThread { result.success(r) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

        // Which apps were used during a focus session, from the same engine as the dashboard.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            FOCUS_USAGE_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getSegments" -> {
                    val start = call.argument<Number>("start")?.toLong() ?: 0L
                    val end = call.argument<Number>("end")?.toLong() ?: System.currentTimeMillis()
                    Thread {
                        val json = try {
                            val pm = packageManager
                            val arr = org.json.JSONArray()
                            UsageTrackerService.computeUsage(this@MainActivity, start, minOf(end, System.currentTimeMillis()))
                                .merged(3_000L)
                                .filter { it.pkg != packageName && it.end - it.start >= 3_000L }
                                .sortedBy { it.start }
                                .forEach { seg ->
                                    val name = try {
                                        pm.getApplicationLabel(pm.getApplicationInfo(seg.pkg, 0)).toString()
                                    } catch (e: Exception) { seg.pkg }
                                    arr.put(
                                        org.json.JSONObject()
                                            .put("pkg", seg.pkg).put("name", name)
                                            .put("start", seg.start).put("end", seg.end)
                                    )
                                }
                            arr.toString()
                        } catch (e: Exception) {
                            Log.e(TAG, "getSegments failed: ${e.message}")
                            "[]"
                        }
                        runOnUiThread { result.success(json) }
                    }.start()
                }
                "startCallWatch" -> {
                    CallWatch.start(this@MainActivity)
                    result.success(true)
                }
                "getCalls" -> result.success(CallWatch.snapshot())
                "stopCallWatch" -> result.success(CallWatch.stop())
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PERMISSIONS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "disableAccessibility" -> {
                    val svc = AppTimerEnforcementService.instance
                    if (svc != null) {
                        try { svc.disableSelf() } catch (_: Exception) {}
                        result.success(true)
                    } else result.success(false)
                }
                "openBatterySettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(true)
                    } catch (e: Exception) { result.success(false) }
                }
                "openOwnNotificationSettings" -> {
                    try {
                        startActivity(
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    } catch (e: Exception) { result.success(false) }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTIFICATION_INSIGHTS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasListenerAccess" -> result.success(
                    androidx.core.app.NotificationManagerCompat
                        .getEnabledListenerPackages(this@MainActivity)
                        .contains(packageName)
                )
                "isTrackingEnabled" -> result.success(NotificationStats.isEnabled(this@MainActivity))
                "setTrackingEnabled" -> {
                    val on = call.argument<Boolean>("enabled") ?: true
                    NotificationStats.setEnabled(this@MainActivity, on)
                    if (on) NotificationInsightsService.reconnect(this@MainActivity)
                    else NotificationInsightsService.disconnect()
                    result.success(true)
                }
                "openListenerSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(true)
                    } catch (e: Exception) { result.success(false) }
                }
                "getStats" -> {
                    val days = (call.argument<Int>("days") ?: 7).coerceIn(1, 14)
                    result.success(NotificationStats.read(this@MainActivity, days))
                }
                "openAppNotificationSettings" -> {
                    val pkg = call.argument<String>("pkg") ?: ""
                    try {
                        startActivity(
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    } catch (e: Exception) { result.success(false) }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTIFICATIONS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkNotificationIntent" -> {
                    val showSupport = intent?.getBooleanExtra("show_support_screen", false) == true
                    val content = intent?.getStringExtra("detected_content") ?: ""

                    if (showSupport) {
                        result.success(mapOf("show_support" to true, "content" to content))
                        intent?.removeExtra("show_support_screen")
                        intent?.removeExtra("detected_content")
                    } else {
                        result.success(mapOf("show_support" to false))
                    }
                }

                "checkWellnessAlert" -> {
                    val hasWellnessAlert = intent?.getBooleanExtra("show_wellness_alert", false) == true
                    if (hasWellnessAlert || showWellnessAlert) {
                        val finalContent = notificationContent ?: intent?.getStringExtra("alert_content") ?: intent?.getStringExtra("ai_advice") ?: ""
                        val finalSeverity = cachedNotificationSeverity ?: intent?.getStringExtra("severity") ?: "medium"

                        result.success(mapOf(
                            "show_alert" to true,
                            "ai_advice" to finalContent,
                            "content" to finalContent,
                            "severity" to finalSeverity
                        ))

                        showWellnessAlert = false
                        notificationContent = null
                        cachedNotificationSeverity = null
                        intent?.removeExtra("show_wellness_alert")
                        intent?.removeExtra("alert_content")
                        intent?.removeExtra("ai_advice")
                        intent?.removeExtra("severity")
                    } else {
                        result.success(null)
                    }
                }

                else -> result.notImplemented()
            }
        }

        val channelToFlutter = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_ALERTS_CHANNEL)
        alertReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                intent?.let {
                    val advice = it.getStringExtra("ai_advice") ?: ""
                    val severity = it.getStringExtra("severity") ?: "medium"
                    val suggestions = it.getStringArrayListExtra("suggestions") ?: arrayListOf<String>()

                    val map = hashMapOf(
                        "ai_advice" to advice,
                        "severity" to severity,
                        "suggestions" to suggestions
                    )
                    channelToFlutter.invokeMethod("onLiveAlertReceived", map)
                }
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(alertReceiver, IntentFilter("com.example.untitled5.WELLNESS_ALERT"), Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(alertReceiver, IntentFilter("com.example.untitled5.WELLNESS_ALERT"))
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                ActivityCompat.requestPermissions(this, arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST_CODE)
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        alertReceiver?.let { unregisterReceiver(it) }
    }

    private fun startTrackerService() {
        try {
            val intent = Intent(this, UsageTrackerService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(intent)
            else startService(intent)
        } catch (e: Exception) {
            Log.e(TAG, "❌ Failed to start service: ${e.message}")
        }
    }

    private fun scheduleServiceWatchdog() {
        try {
            val pi = PendingIntent.getBroadcast(
                this, 0, Intent(this, ServiceWatchdogReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            (getSystemService(ALARM_SERVICE) as AlarmManager).setRepeating(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + 60_000L,
                15 * 60 * 1000L, pi
            )
        } catch (e: Exception) {
            Log.e(TAG, "❌ Failed to schedule watchdog: ${e.message}")
        }
    }

    // ✅ REMOVED: isAccessibilityServiceEnabled() method
    // No longer needed since we're not using ContentAnalysisAccessibilityService

    // ✅ REMOVED: openAccessibilitySettings() method
    // No longer needed since we're not using Accessibility Service
}