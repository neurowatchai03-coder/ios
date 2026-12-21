package com.example.untitled5

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.os.Build
import android.util.Log
import android.view.accessibility.AccessibilityWindowInfo
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Tracks time an app spends visible in a picture-in-picture window while a different
 * app is in full-screen foreground (e.g. watching a video in a small floating window
 * while browsing another app). The Activity-lifecycle events UsageTrackerService's
 * computeUsage() relies on close that app's session the moment it enters PiP — because
 * only one app is ever "resumed" at a time — so without this, time spent that way is
 * lost. Digital Wellbeing counts it because it has privileged OS access; this is the
 * nearest equivalent available through AccessibilityService window info.
 */
object PipUsageTracker {
    private const val TAG = "PipUsageTracker"
    private const val PREFS_NAME = "PipSessionPrefs"
    private const val RETENTION_DAYS = 35

    private val lock = Any()
    private var activePkg: String? = null
    private var activeStart: Long = 0L

    // Apps whose PiP window is frequently reported under a generic host package instead
    // of the app actually playing the video (e.g. a video player rendered through a
    // WebView/Chrome-hosted component). Trusting the window's own packageName for these
    // steals time from the real app and wrongly inflates the host — see getOwnerPkg().
    private val UNRELIABLE_PIP_OWNERS = setOf(
        "com.android.chrome", "com.android.webview", "com.google.android.webview",
        "com.android.browser", "com.sec.android.app.sbrowser"
    )

    /**
     * Resolves the real owner of a PiP window. If the window itself is reported under a
     * generic browser/WebView host, attribute it to whichever app was actually in the
     * foreground right before PiP started instead — that's almost always who launched it.
     */
    private fun getOwnerPkg(reportedPkg: String?, lastRealForegroundPkg: String?): String? {
        if (reportedPkg == null) return null
        if (reportedPkg !in UNRELIABLE_PIP_OWNERS) return reportedPkg
        if (lastRealForegroundPkg != null && lastRealForegroundPkg !in UNRELIABLE_PIP_OWNERS) {
            return lastRealForegroundPkg
        }
        return reportedPkg
    }

    /**
     * Call from the accessibility service on every window-state change.
     * [lastRealForegroundPkg] is the most recent non-launcher/non-system app the service
     * saw resumed — used to correct misattributed PiP windows (see getOwnerPkg()).
     */
    fun onWindowsChanged(context: Context, windows: List<AccessibilityWindowInfo>?, lastRealForegroundPkg: String? = null) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        var reportedPkg: String? = null
        windows?.forEach { w ->
            try {
                if (w.isInPictureInPictureMode) {
                    val pkg = w.root?.packageName?.toString()
                    if (!pkg.isNullOrEmpty()) reportedPkg = pkg
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error reading window: ${e.message}")
            }
        }
        val pipPkg = getOwnerPkg(reportedPkg, lastRealForegroundPkg)
        synchronized(lock) {
            if (pipPkg == activePkg) return
            val oldPkg = activePkg
            val now = System.currentTimeMillis()
            if (oldPkg != null) persistSession(context, oldPkg, activeStart, now)
            activePkg = pipPkg
            activeStart = now
        }
    }

    private fun dateKey(ms: Long): String =
        SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).format(Date(ms))

    private fun persistSession(context: Context, pkg: String, start: Long, end: Long) {
        if (end - start < 1_000L) return
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val key = dateKey(start)
            val raw = prefs.getString(key, "[]") ?: "[]"
            val arr = try { JSONArray(raw) } catch (e: Exception) { JSONArray() }
            arr.put(JSONObject().apply {
                put("pkg", pkg); put("start", start); put("end", end)
            })
            prefs.edit().putString(key, arr.toString()).apply()
            pruneOldDays(context)
        } catch (e: Exception) {
            Log.e(TAG, "Error persisting PiP session: ${e.message}")
        }
    }

    private fun pruneOldDays(context: Context) {
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val cutoff = System.currentTimeMillis() - RETENTION_DAYS * 86_400_000L
            val editor = prefs.edit()
            var changed = false
            prefs.all.keys.forEach { key ->
                val d = try { SimpleDateFormat("yyyy-MM-dd", Locale.getDefault()).parse(key)?.time } catch (e: Exception) { null }
                if (d != null && d < cutoff) { editor.remove(key); changed = true }
            }
            if (changed) editor.apply()
        } catch (e: Exception) {}
    }

    /**
     * Segments of PiP time for [pkg]-agnostic use within [windowStart, windowEnd),
     * including the still-open in-memory session (clamped to now) when the window
     * covers "live" time. Only whole days within the window are read from storage.
     */
    fun getPipSegmentsForWindow(context: Context, windowStart: Long, windowEnd: Long): List<UsageTrackerService.Companion.Seg> {
        val segs = mutableListOf<UsageTrackerService.Companion.Seg>()
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            var day = windowStart
            while (day < windowEnd) {
                val key = dateKey(day)
                val raw = prefs.getString(key, null)
                if (raw != null) {
                    val arr = try { JSONArray(raw) } catch (e: Exception) { JSONArray() }
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val pkg = o.optString("pkg", "")
                        val s = maxOf(o.optLong("start", 0L), windowStart)
                        val e = minOf(o.optLong("end", 0L), windowEnd)
                        if (pkg.isNotEmpty() && e > s) segs.add(UsageTrackerService.Companion.Seg(pkg, s, e))
                    }
                }
                day += 86_400_000L
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error reading PiP sessions: ${e.message}")
        }

        synchronized(lock) {
            val pkg = activePkg
            if (pkg != null) {
                val now = System.currentTimeMillis()
                val isLive = windowEnd >= now - 10_000L
                if (isLive) {
                    val s = maxOf(activeStart, windowStart)
                    val e = minOf(now, windowEnd)
                    if (e > s) segs.add(UsageTrackerService.Companion.Seg(pkg, s, e))
                }
            }
        }
        return segs
    }

    /** Matches the flags AppTimerEnforcementService already needs for timer enforcement. */
    fun requiredAccessibilityFlags(): Int =
        AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or
                AccessibilityServiceInfo.FLAG_REQUEST_TOUCH_EXPLORATION_MODE or
                AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
}
