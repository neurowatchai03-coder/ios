package com.example.untitled5

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import android.os.PowerManager
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * Break reminders and "approaching limit" warnings. Called from the usage tracker's
 * existing loop, so it adds no new service. Everything stays on the device.
 */
object WellbeingCoach {
    private const val PREFS = "wellbeing_coach"
    private const val CHANNEL = "wellbeing_coach_alerts"
    private const val BREAK_GAP_MS = 3 * 60_000L      // screen off this long counts as a break

    private var lastTick = 0L
    private var screenOffSince = 0L
    private var stretchStart = 0L
    private var lastReminderAt = 0L
    private var reminderPending = false

    private val tips = listOf(
        "Stand up and stretch your arms and back for a minute.",
        "Look at something 6 metres away for 20 seconds to rest your eyes.",
        "Take a short walk. A few minutes of movement helps.",
        "Close your eyes and breathe slowly for a minute.",
        "Drink some water and rest your eyes from the screen."
    )

    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun dayKey(ms: Long = System.currentTimeMillis()) =
        SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(ms))

    fun breakEnabled(c: Context) = prefs(c).getBoolean("break_on", false)
    fun breakMinutes(c: Context) = prefs(c).getInt("break_mins", 45)
    fun limitWarnings(c: Context) = prefs(c).getBoolean("limit_warn", true)

    fun configure(c: Context, breakOn: Boolean?, mins: Int?, warn: Boolean?) {
        val e = prefs(c).edit()
        if (breakOn != null) e.putBoolean("break_on", breakOn)
        if (mins != null) e.putInt("break_mins", mins.coerceIn(1, 480))
        if (warn != null) e.putBoolean("limit_warn", warn)
        e.apply()
        if (breakOn == false) { stretchStart = 0L; reminderPending = false }
    }

    // ── Break reminder ────────────────────────────────────────────────────────

    /** Cheap: does real work at most every 15 seconds. */
    fun tick(c: Context) {
        val now = System.currentTimeMillis()
        if (now - lastTick < 15_000L) return
        lastTick = now
        try {
            if (!breakEnabled(c)) return
            val pm = c.getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isInteractive) {
                if (screenOffSince == 0L) screenOffSince = now
                if (now - screenOffSince >= BREAK_GAP_MS && stretchStart != 0L) endStretch(c, now, tookBreak = true)
                return
            }
            screenOffSince = 0L
            if (stretchStart == 0L) stretchStart = now
            val usedMins = (now - stretchStart) / 60_000L
            val gap = breakMinutes(c) * 60_000L
            if (now - stretchStart >= gap && now - lastReminderAt >= gap) {
                lastReminderAt = now
                reminderPending = true
                bumpStats(c) { it.put("reminders", it.optInt("reminders") + 1) }
                notifyBreak(c, usedMins.toInt())
            }
            bumpStats(c, save = usedMins % 5 == 0L) { it.put("longest", maxOf(it.optLong("longest"), usedMins)) }
        } catch (_: Exception) { }
    }

    private fun endStretch(c: Context, now: Long, tookBreak: Boolean) {
        if (tookBreak && reminderPending) {
            bumpStats(c) { it.put("breaks", it.optInt("breaks") + 1) }
        }
        reminderPending = false
        stretchStart = 0L
    }

    private fun notifyBreak(c: Context, mins: Int) {
        val tip = tips[(System.currentTimeMillis() / 60_000L % tips.size).toInt()]
        val text = "You've been on your phone for $mins min. $tip"
        post(c, 9001, "Time for a break", text)
        // Popup over whatever app is open (needs the accessibility service, like the limit popup).
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            AppTimerEnforcementService.instance?.showLimitPopup("ScreeBit", text, "Time for a break")
        }
    }

    private fun bumpStats(c: Context, save: Boolean = true, f: (JSONObject) -> Unit) {
        if (!save) return
        val p = prefs(c)
        val key = "stats_${dayKey()}"
        val o = try { JSONObject(p.getString(key, "{}") ?: "{}") } catch (_: Exception) { JSONObject() }
        f(o)
        p.edit().putString(key, o.toString()).apply()
    }

    fun stats(c: Context, days: Int): String {
        val p = prefs(c)
        val arr = JSONArray()
        val cal = Calendar.getInstance()
        for (i in 0 until days) {
            val key = dayKey(cal.timeInMillis)
            val o = try { JSONObject(p.getString("stats_$key", "{}") ?: "{}") } catch (_: Exception) { JSONObject() }
            o.put("date", key)
            arr.put(o)
            cal.add(Calendar.DAY_OF_YEAR, -1)
        }
        return arr.toString()
    }

    // ── App limit warnings ────────────────────────────────────────────────────

    /** Warns once a day per app when 80% of its limit (or the last few minutes) is used. */
    fun checkLimit(c: Context, pkg: String, used: Int, limit: Int) {
        try {
            if (!limitWarnings(c) || limit <= 0 || used >= limit) return
            val left = limit - used
            if (left > maxOf(3, limit / 5)) return
            val key = "warned_${dayKey()}_$pkg"
            if (prefs(c).getBoolean(key, false)) return
            prefs(c).edit().putBoolean(key, true).apply()
            val name = try {
                c.packageManager.getApplicationLabel(c.packageManager.getApplicationInfo(pkg, 0)).toString()
            } catch (_: Exception) { pkg }
            post(c, 9100 + (pkg.hashCode() and 0xfff), "Limit almost reached",
                "$left min left on $name today (limit $limit min).")
        } catch (_: Exception) { }
    }

    private fun post(c: Context, id: Int, title: String, text: String) {
        val nm = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Healthy habits", NotificationManager.IMPORTANCE_HIGH).apply {
                enableVibration(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            })
        }
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(c, CHANNEL)
        else @Suppress("DEPRECATION") Notification.Builder(c)
        val launch = c.packageManager.getLaunchIntentForPackage(c.packageName)
        if (launch != null) {
            b.setContentIntent(PendingIntent.getActivity(c, id, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        b.setSmallIcon(c.applicationInfo.icon.takeIf { it != 0 } ?: android.R.drawable.ic_dialog_info)
            .setContentTitle("ScreeBit · $title")
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setCategory(Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION") b.setPriority(Notification.PRIORITY_HIGH)
            @Suppress("DEPRECATION") b.setDefaults(Notification.DEFAULT_ALL)
        }
        nm.notify(id, b.build())
    }

    // ── Sleep analysis ────────────────────────────────────────────────────────

    /**
     * For each of the last [nights] nights (9 PM to 11 AM): minutes of use between
     * midnight and 5 AM, the last use before the longest quiet gap (bedtime), the
     * first use after it (wake time) and the apps used late.
     */
    fun sleepNights(c: Context, nights: Int): String {
        val arr = JSONArray()
        val pm = c.packageManager
        for (i in 0 until nights) {
            val cal = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 21); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
                add(Calendar.DAY_OF_YEAR, -(i + 1))
            }
            val from = cal.timeInMillis
            val to = minOf(from + 14 * 3_600_000L, System.currentTimeMillis())
            if (to <= from) continue
            val midnight = from + 3 * 3_600_000L
            val five = from + 8 * 3_600_000L
            val segs = UsageTrackerService.computeUsage(c, from, to).merged(60_000L)
                .filter { it.pkg != c.packageName && it.end - it.start >= 5_000L }.sortedBy { it.start }

            var late = 0L
            val apps = mutableMapOf<String, Long>()
            for (s in segs) {
                val a = maxOf(s.start, midnight); val b = minOf(s.end, five)
                if (b > a) { late += b - a; apps[s.pkg] = (apps[s.pkg] ?: 0L) + (b - a) }
            }
            // Longest quiet stretch = the night's sleep.
            var bed = 0L; var wake = 0L; var best = 0L
            var cursor = from
            val points = segs.map { it.start to it.end } + listOf(to to to)
            for ((s, e) in points) {
                if (s - cursor > best) { best = s - cursor; bed = cursor; wake = s }
                cursor = maxOf(cursor, e)
            }
            val appJson = JSONObject()
            apps.entries.sortedByDescending { it.value }.take(5).forEach {
                val name = try { pm.getApplicationLabel(pm.getApplicationInfo(it.key, 0)).toString() } catch (_: Exception) { it.key }
                appJson.put(name, (it.value / 60_000L).coerceAtLeast(1L))
            }
            arr.put(JSONObject().put("date", dayKey(from)).put("lateMins", late / 60_000L)
                .put("bed", if (best >= 3 * 3_600_000L) bed else 0L)
                .put("wake", if (best >= 3 * 3_600_000L) wake else 0L)
                .put("sleepMins", best / 60_000L).put("apps", appJson))
        }
        return arr.toString()
    }

    /** Seconds per app inside a window, for detox challenges. */
    fun windowUsage(c: Context, start: Long, end: Long): String {
        val pm = c.packageManager
        val o = JSONObject()
        val usage = UsageTrackerService.computeUsage(c, start, minOf(end, System.currentTimeMillis())).usageMap()
        for ((pkg, ms) in usage) {
            if (pkg == c.packageName || ms < 1_000L) continue
            val name = try { pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString() } catch (_: Exception) { pkg }
            o.put(pkg, JSONObject().put("name", name).put("secs", ms / 1000L))
        }
        return o.toString()
    }
}
