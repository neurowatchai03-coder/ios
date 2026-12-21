package com.example.untitled5

import android.app.Notification
import android.content.Context
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * Counts notifications per app and per hour. Only counts are stored: the title and
 * text of a notification are never read or saved.
 */
class NotificationInsightsService : NotificationListenerService() {

    companion object {
        @Volatile var instance: NotificationInsightsService? = null

        /** Drops the system binding so nothing is received until re-enabled. */
        fun disconnect() {
            try { instance?.requestUnbind() } catch (_: Exception) {}
        }

        fun reconnect(context: Context) {
            try {
                requestRebind(android.content.ComponentName(context, NotificationInsightsService::class.java))
            } catch (_: Exception) {}
        }
    }

    override fun onListenerConnected() {
        instance = this
        super.onListenerConnected()
    }

    override fun onListenerDisconnected() {
        instance = null
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val n = sbn ?: return
        try {
            if (n.packageName == packageName) return
            if (!NotificationStats.isEnabled(this)) return
            val flags = n.notification.flags
            if (flags and Notification.FLAG_ONGOING_EVENT != 0) return
            if (flags and Notification.FLAG_GROUP_SUMMARY != 0) return
            NotificationStats.record(this, n.packageName, n.postTime)
        } catch (e: Exception) {
            Log.e("NotifInsights", "record failed: ${e.message}")
        }
    }

    /** A notification dismissed by tapping it means the user opened the app from it. */
    override fun onNotificationRemoved(sbn: StatusBarNotification?, rankingMap: RankingMap?, reason: Int) {
        val n = sbn ?: return
        try {
            if (reason != REASON_CLICK || n.packageName == packageName) return
            if (!NotificationStats.isEnabled(this)) return
            val flags = n.notification.flags
            if (flags and Notification.FLAG_GROUP_SUMMARY != 0) return
            NotificationStats.recordOpen(this, n.packageName)
        } catch (e: Exception) {
            Log.e("NotifInsights", "recordOpen failed: ${e.message}")
        }
    }
}

object NotificationStats {
    private const val PREFS = "notif_insights"
    private const val KEEP_DAYS = 14
    private const val SETTINGS = "notif_insights_settings"
    private val lock = Any()

    /** In-app switch. The system notification-access permission is separate. */
    fun isEnabled(context: Context): Boolean =
        context.getSharedPreferences(SETTINGS, Context.MODE_PRIVATE).getBoolean("enabled", true)

    fun setEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(SETTINGS, Context.MODE_PRIVATE).edit().putBoolean("enabled", enabled).apply()
    }

    private fun dayKey(ms: Long) = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(ms))

    fun record(context: Context, pkg: String, whenMs: Long) = synchronized(lock) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val key = dayKey(whenMs)
        val day = prefs.getString(key, null)?.let { JSONObject(it) } ?: JSONObject()
        val pkgs = day.optJSONObject("pkgs") ?: JSONObject()
        pkgs.put(pkg, pkgs.optInt(pkg, 0) + 1)
        val hours = day.optJSONArray("hours") ?: org.json.JSONArray(List(24) { 0 })
        val hour = Calendar.getInstance().apply { timeInMillis = whenMs }.get(Calendar.HOUR_OF_DAY)
        hours.put(hour, hours.optInt(hour, 0) + 1)
        day.put("pkgs", pkgs)
        day.put("hours", hours)
        day.put("total", day.optInt("total", 0) + 1)
        val edit = prefs.edit().putString(key, day.toString())
        // drop old days
        val cutoff = dayKey(System.currentTimeMillis() - KEEP_DAYS * 86_400_000L)
        prefs.all.keys.filter { it < cutoff }.forEach { edit.remove(it) }
        edit.apply()
    }

    fun recordOpen(context: Context, pkg: String) = synchronized(lock) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val key = dayKey(System.currentTimeMillis())
        val day = prefs.getString(key, null)?.let { JSONObject(it) } ?: JSONObject()
        val opens = day.optJSONObject("opens") ?: JSONObject()
        opens.put(pkg, opens.optInt(pkg, 0) + 1)
        day.put("opens", opens)
        day.put("openTotal", day.optInt("openTotal", 0) + 1)
        prefs.edit().putString(key, day.toString()).apply()
    }

    /** Last [days] days, newest first, with readable app names. */
    fun read(context: Context, days: Int): String = synchronized(lock) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val pm = context.packageManager
        val out = org.json.JSONArray()
        for (i in 0 until days) {
            val ms = System.currentTimeMillis() - i * 86_400_000L
            val key = dayKey(ms)
            val day = prefs.getString(key, null)?.let { JSONObject(it) } ?: JSONObject()
            val apps = org.json.JSONArray()
            val pkgs = day.optJSONObject("pkgs") ?: JSONObject()
            val opens = day.optJSONObject("opens") ?: JSONObject()
            val allPkgs = (pkgs.keys().asSequence() + opens.keys().asSequence()).toSet()
            run {
                val names = allPkgs.sortedByDescending { opens.optInt(it) * 1000 + pkgs.optInt(it) }
                for (p in names) {
                    val label = try {
                        pm.getApplicationLabel(pm.getApplicationInfo(p, 0)).toString()
                    } catch (e: Exception) { p }
                    apps.put(
                        JSONObject().put("pkg", p).put("name", label)
                            .put("count", pkgs.optInt(p)).put("opens", opens.optInt(p))
                    )
                }
            }
            out.put(
                JSONObject()
                    .put("date", key)
                    .put("total", day.optInt("total", 0))
                    .put("openTotal", day.optInt("openTotal", 0))
                    .put("hours", day.optJSONArray("hours") ?: org.json.JSONArray(List(24) { 0 }))
                    .put("apps", apps)
            )
        }
        out.toString()
    }
}
