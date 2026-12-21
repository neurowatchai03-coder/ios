package com.example.untitled5

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.app.ActivityManager
import android.content.Context
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import org.json.JSONObject

// ════════════════════════════════════════════════════════════════════════
// AppTimerEnforcer — singleton that tracks timer state and enforces limits
// ════════════════════════════════════════════════════════════════════════
object AppTimerEnforcer {

    private const val TAG = "AppTimerEnforcer"
    private const val TIMER_PREFS_NAME = "AppTimerPrefs"
    private const val TIMER_KEY = "timer_map"

    // In-memory cache: packageName -> timerMinutes
    private val timerCache = mutableMapOf<String, Int>()

    // In-memory cache: packageName -> usedMinutesToday
    private val usageCache = mutableMapOf<String, Int>()

    // Track which app is currently in foreground
    private var currentForegroundPackage: String? = null

    // Track which packages are currently blocked
    private val blockedPackages = mutableSetOf<String>()

    // Context reference for showing overlays
    private var applicationContext: Context? = null
    private var userEmail: String? = null

    /**
     * Initialize the AppTimerEnforcer with context and user email.
     * Should be called once from UsageTrackerService.onCreate()
     */
    fun initialize(context: Context, email: String?) {
        applicationContext = context.applicationContext
        userEmail = email
        refreshCache(context)
        Log.d(TAG, "✓ AppTimerEnforcer initialized")
    }

    /**
     * Refresh timer and usage caches from SharedPreferences
     */
    fun refreshCache(context: Context) {
        try {
            val timerPrefs = context.getSharedPreferences(TIMER_PREFS_NAME, Context.MODE_PRIVATE)
            val raw = timerPrefs.getString(TIMER_KEY, "{}") ?: "{}"
            val json = try { JSONObject(raw) } catch (e: Exception) { JSONObject() }

            timerCache.clear()
            json.keys().forEach { pkg ->
                val mins = json.optInt(pkg, 0)
                if (mins > 0) {
                    timerCache[pkg] = mins
                }
            }

            Log.d(TAG, "✓ Timer cache refreshed: ${timerCache.size} apps with timers")
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error refreshing timer cache: ${e.message}")
        }
    }

    /**
     * Update usage for an app (called after buildUsageJsonForWindow in UsageTrackerService)
     */
    fun updateUsage(pkg: String, usedMinutes: Int) {
        usageCache[pkg] = usedMinutes
    }

    /**
     * Check if an app is over its timer limit based on cached usage
     */
    fun isOverLimit(pkg: String): Boolean {
        val timerMins = timerCache[pkg] ?: return false
        val usedMins = usageCache[pkg] ?: 0
        val isOver = usedMins >= timerMins
        if (isOver) {
            Log.w(TAG, "⏰ $pkg is OVER limit: ${usedMins}m used of ${timerMins}m allowed")
        }
        return isOver
    }

    /**
     * Get the timer for an app (in minutes)
     */
    fun getTimerForApp(pkg: String): Int? {
        return timerCache[pkg]
    }

    /**
     * Set the current foreground package
     */
    fun setForegroundPackage(pkg: String?) {
        currentForegroundPackage = pkg
    }

    /**
     * Get the current foreground package
     */
    fun getForegroundPackage(): String? {
        return currentForegroundPackage
    }

    /**
     * Check if a package is currently blocked
     */
    fun isPackageBlocked(pkg: String): Boolean {
        return blockedPackages.contains(pkg)
    }

    /**
     * Block an app: kill its process, add to blocked set. No UI is shown —
     * the accessibility service bounces the user back to the home screen.
     */
    fun blockApp(pkg: String) {
        // Always (throttled) tell the user, even if this package was already marked blocked.
        applicationContext?.let { notifyLimitReached(it, pkg) }
        if (blockedPackages.contains(pkg)) return
        blockedPackages.add(pkg)
        // Close the app right away (works from the timer loop too).
        try { AppTimerEnforcementService.instance?.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME) } catch (_: Exception) {}
        Log.w(TAG, "🚫 BLOCKING APP: $pkg")

        try {
            applicationContext?.let { context ->
                val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                am.killBackgroundProcesses(pkg)
            }
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error blocking app $pkg: ${e.message}")
        }
    }

    /**
     * Tell the user the timer limit was reached (notification + toast fallback).
     */
    private val lastNotifiedAt = mutableMapOf<String, Long>()

    fun notifyLimitReached(context: Context, pkg: String) {
        val nowMs = System.currentTimeMillis()
        // Only collapses duplicate calls from one open event (accessibility + tracker loop);
        // every fresh open of a limited app shows the alert again.
        if (nowMs - (lastNotifiedAt[pkg] ?: 0L) < 1_500L) return
        lastNotifiedAt[pkg] = nowMs

        val appName = try {
            val pm = context.packageManager
            pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
        } catch (e: Exception) { pkg }
        val title = "Time limit reached"
        val text = "You've reached your daily limit for $appName."

        // Popup first so it appears instantly.
        try {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                val svc = AppTimerEnforcementService.instance
                if (svc != null) svc.showLimitPopup(appName, text)
                else android.widget.Toast.makeText(context, text, android.widget.Toast.LENGTH_LONG).show()
            }
        } catch (e: Exception) { }

        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
            val channelId = "app_timer_limit"
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                nm.createNotificationChannel(
                    android.app.NotificationChannel(
                        channelId, "App timer limits",
                        android.app.NotificationManager.IMPORTANCE_HIGH
                    )
                )
            }
            val builder = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O)
                android.app.Notification.Builder(context, channelId)
            else
                @Suppress("DEPRECATION") android.app.Notification.Builder(context)
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val pi = launch?.let {
                android.app.PendingIntent.getActivity(
                    context, pkg.hashCode(), it,
                    android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE
                )
            }
            val iconRes = context.applicationInfo.icon.takeIf { it != 0 } ?: android.R.drawable.ic_dialog_info
            builder
                .setSmallIcon(iconRes)
                .setContentTitle("ScreeBit · $title")
                .setContentText(text)
                .setStyle(android.app.Notification.BigTextStyle().bigText("$text Take a break — the app will reopen tomorrow or when you change the timer in ScreeBit."))
                .setCategory(android.app.Notification.CATEGORY_REMINDER)
                .setVisibility(android.app.Notification.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .setShowWhen(true)
            if (pi != null) builder.setContentIntent(pi)
            if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.O)
                @Suppress("DEPRECATION") builder.setPriority(android.app.Notification.PRIORITY_HIGH)
            val n = builder.build()
            nm.notify(pkg.hashCode(), n)
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error showing limit notification: ${e.message}")
        }
    }

    /**
     * Clear blocked status for a package
     */
    fun clearBlockedPackage(pkg: String) {
        blockedPackages.remove(pkg)
    }

    /**
     * No-op — kept for API symmetry with callers that still call this.
     * There is no overlay to remove anymore.
     */
    fun removeOverlay() {}

    /**
     * Clear all cached data (useful for testing or logout)
     */
    fun clearCache() {
        timerCache.clear()
        usageCache.clear()
        blockedPackages.clear()
        currentForegroundPackage = null
    }
}

// ════════════════════════════════════════════════════════════════════════
// AppTimerEnforcementService — accessibility service that watches for
// foreground app switches and enforces the timer via AppTimerEnforcer
// ════════════════════════════════════════════════════════════════════════
class AppTimerEnforcementService : AccessibilityService() {

    companion object {
        private const val TAG = "AppTimerEnforcement"
        @Volatile var instance: AppTimerEnforcementService? = null
    }

    private var popupView: android.view.View? = null

    // Usage is computed here so a slow query never freezes the popup's button.
    private val checkExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val pendingChecks = java.util.Collections.synchronizedSet(mutableSetOf<String>())
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    private fun dismissPopup() {
        val view = popupView ?: return
        popupView = null
        try {
            (getSystemService(Context.WINDOW_SERVICE) as android.view.WindowManager).removeViewImmediate(view)
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error closing popup: ${e.message}")
        }
    }

    /**
     * Shows a popup over any app (accessibility overlay, no extra permission).
     * It stays until the user taps "Got it"; it never closes on its own.
     */
    fun showLimitPopup(title: String, message: String, heading: String = "Time limit reached") {
        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as android.view.WindowManager
            // Already showing: leave it alone instead of rebuilding it.
            // (Checked by reference: a just-added view isn't "attached" until the next frame,
            // and a second stacked copy could never be closed.)
            if (popupView != null) return

            val dp = resources.displayMetrics.density
            val navy = android.graphics.Color.parseColor("#0B1F4B")
            val box = android.widget.LinearLayout(this).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                gravity = android.view.Gravity.CENTER_HORIZONTAL
                setPadding((24 * dp).toInt(), (24 * dp).toInt(), (24 * dp).toInt(), (20 * dp).toInt())
                background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(android.graphics.Color.WHITE)
                    cornerRadius = 28 * dp
                }
                elevation = 12 * dp
            }
            box.addView(android.widget.ImageView(this).apply {
                setImageResource(R.drawable.screebit_logo)
                scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
            }, android.widget.LinearLayout.LayoutParams((110 * dp).toInt(), (110 * dp).toInt()))
            box.addView(android.widget.TextView(this).apply {
                text = heading; textSize = 22f; setTextColor(navy)
                gravity = android.view.Gravity.CENTER
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(0, (8 * dp).toInt(), 0, 0)
            })
            box.addView(android.widget.TextView(this).apply {
                text = message; textSize = 15f
                setTextColor(android.graphics.Color.parseColor("#5A6478"))
                gravity = android.view.Gravity.CENTER
                setPadding(0, (10 * dp).toInt(), 0, (20 * dp).toInt())
            })
            box.addView(android.widget.Button(this).apply {
                text = "Got it"; setTextColor(android.graphics.Color.WHITE)
                isAllCaps = false; textSize = 16f
                background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(navy); cornerRadius = 16 * dp
                }
                setOnClickListener { dismissPopup() }
            }, android.widget.LinearLayout.LayoutParams(
                android.widget.LinearLayout.LayoutParams.MATCH_PARENT, (50 * dp).toInt()))

            val root = android.widget.FrameLayout(this).apply {
                setBackgroundColor(android.graphics.Color.parseColor("#B3000000"))
                // Swallow every touch so nothing behind the popup can be scrolled/tapped.
                isClickable = true
                isFocusable = true
                setOnTouchListener { _, _ -> true }
                setPadding((24 * dp).toInt(), 0, (24 * dp).toInt(), 0)
                addView(box, android.widget.FrameLayout.LayoutParams(
                    android.widget.FrameLayout.LayoutParams.MATCH_PARENT,
                    android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                    android.view.Gravity.CENTER))
            }
            val lp = android.view.WindowManager.LayoutParams(
                android.view.WindowManager.LayoutParams.MATCH_PARENT,
                android.view.WindowManager.LayoutParams.MATCH_PARENT,
                android.view.WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                android.view.WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                android.graphics.PixelFormat.TRANSLUCENT
            )
            wm.addView(root, lp)
            popupView = root
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error showing popup: ${e.message}")
        }
    }

    override fun onDestroy() {
        dismissPopup()
        checkExecutor.shutdown()
        instance = null
        super.onDestroy()
    }

    private lateinit var activityManager: ActivityManager
    private var lastRealForegroundPkg: String? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager

        val config = AccessibilityServiceInfo().apply {
            eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                    AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED or
                    AccessibilityEvent.TYPE_WINDOWS_CHANGED
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            flags = PipUsageTracker.requiredAccessibilityFlags()
        }
        serviceInfo = config
        Log.d(TAG, "✓ Accessibility Service Connected")
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val pkg = event.packageName?.toString()
            if (!pkg.isNullOrEmpty() && pkg != "com.example.untitled5" &&
                pkg != "com.android.systemui" && pkg != "android") {
                lastRealForegroundPkg = pkg
            }
        }

        // Checked on every event (not just window-state changes) so a PiP window
        // appearing/disappearing without a full window-state change is still caught.
        try { PipUsageTracker.onWindowsChanged(this, windows, lastRealForegroundPkg) } catch (e: Exception) {
            Log.e(TAG, "Error checking PiP windows: ${e.message}")
        }

        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val packageName = event.packageName?.toString() ?: return

            if (packageName == "com.example.untitled5" ||
                packageName.startsWith("android") ||
                packageName.startsWith("com.android")) {
                return
            }

            Log.d(TAG, "📱 App to foreground: $packageName")
            checkAndBlockIfNeeded(packageName)
        }
    }

    override fun onInterrupt() {
        Log.d(TAG, "Service interrupted")
    }

    private fun checkAndBlockIfNeeded(pkg: String) {
        try {
            AppTimerEnforcer.refreshCache(this)
            if (AppTimerEnforcer.getTimerForApp(pkg) == null) return
            // Window events arrive in bursts; one check per app at a time is enough.
            if (!pendingChecks.add(pkg)) return

            checkExecutor.execute {
                try {
                    // Live usage from the same engine as the dashboard, so a stale cached
                    // value can't block (or let through) the wrong app.
                    val liveMins = UsageTrackerService.getTodayUsageMinutesForPackage(this, pkg)
                    mainHandler.post { enforce(pkg, liveMins) }
                } catch (e: Exception) {
                    pendingChecks.remove(pkg)
                    Log.e(TAG, "✗ Error checking app: ${e.message}")
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error checking app: ${e.message}")
        }
    }

    private fun enforce(pkg: String, liveMins: Int) {
        pendingChecks.remove(pkg)
        try {
            AppTimerEnforcer.updateUsage(pkg, liveMins)
            // The user may have switched apps while usage was being computed.
            val foreground = UsageTrackerService.currentForeground(this)
            if (foreground != null && foreground != pkg) return

            if (AppTimerEnforcer.isOverLimit(pkg)) {
                Log.w(TAG, "⛔ BLOCKING: $pkg (timer limit exceeded)")
                activityManager.killBackgroundProcesses(pkg)
                // Send the user straight to the home screen; the popup explains why.
                performGlobalAction(GLOBAL_ACTION_HOME)
                AppTimerEnforcer.blockApp(pkg)
            } else {
                Log.d(TAG, "✓ $pkg is within timer limit")
            }
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error blocking app: ${e.message}")
        }
    }
}
