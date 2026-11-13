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
        if (blockedPackages.contains(pkg)) return
        blockedPackages.add(pkg)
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
    }

    private lateinit var activityManager: ActivityManager

    override fun onServiceConnected() {
        super.onServiceConnected()
        activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager

        val config = AccessibilityServiceInfo().apply {
            eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                    AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
            feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
            flags = AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
                    AccessibilityServiceInfo.FLAG_REQUEST_TOUCH_EXPLORATION_MODE
        }
        serviceInfo = config
        Log.d(TAG, "✓ Accessibility Service Connected")
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return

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

            // Recompute live usage from the same engine as the dashboard right before
            // deciding — the periodic 250ms loop may not have ticked yet for this app
            // (e.g. right after the user reopens it), and a stale cached value could
            // either block an app that's actually back within its limit (reset at
            // midnight / timer just removed) or let one through that just went over.
            if (AppTimerEnforcer.getTimerForApp(pkg) != null) {
                val liveMins = UsageTrackerService.getTodayUsageMinutesForPackage(this, pkg)
                AppTimerEnforcer.updateUsage(pkg, liveMins)
            }

            if (AppTimerEnforcer.isOverLimit(pkg)) {
                Log.w(TAG, "⛔ BLOCKING: $pkg (timer limit exceeded)")
                activityManager.killBackgroundProcesses(pkg)
                // Send the user straight to the home screen — no blocking
                // screen, no dialog, the app just refuses to stay open.
                performGlobalAction(GLOBAL_ACTION_HOME)
                AppTimerEnforcer.blockApp(pkg)
            } else {
                Log.d(TAG, "✓ $pkg is within timer limit")
            }
        } catch (e: Exception) {
            Log.e(TAG, "✗ Error checking app: ${e.message}")
        }
    }
}