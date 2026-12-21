package com.example.untitled5

import android.content.Context
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import org.json.JSONArray

/**
 * Notes when the phone is in any kind of call (cellular, WhatsApp, Meet, other VoIP).
 * Android reports calls through the audio mode, which needs no extra permission.
 * Only start and end times are kept. Nothing about who was called.
 */
object CallWatch {
    private val handler = Handler(Looper.getMainLooper())
    private val intervals = mutableListOf<LongArray>()
    private var openStart = 0L
    private var running = false
    private var audio: AudioManager? = null

    private fun inCall(): Boolean {
        val m = audio?.mode ?: return false
        return m == AudioManager.MODE_IN_CALL ||
            m == AudioManager.MODE_IN_COMMUNICATION ||
            m == AudioManager.MODE_RINGTONE
    }

    private val tick = object : Runnable {
        override fun run() {
            if (!running) return
            val now = System.currentTimeMillis()
            if (inCall()) {
                if (openStart == 0L) openStart = now
            } else if (openStart != 0L) {
                intervals.add(longArrayOf(openStart, now))
                openStart = 0L
            }
            handler.postDelayed(this, 1_000L)
        }
    }

    @Synchronized
    fun start(context: Context) {
        audio = context.applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        intervals.clear()
        openStart = 0L
        if (!running) {
            running = true
            handler.post(tick)
        }
    }

    /** Finished calls plus one still going, as [[startMs, endMs], ...]. */
    @Synchronized
    fun snapshot(): String {
        val arr = JSONArray()
        intervals.forEach { arr.put(JSONArray().put(it[0]).put(it[1])) }
        if (openStart != 0L) arr.put(JSONArray().put(openStart).put(System.currentTimeMillis()))
        return arr.toString()
    }

    @Synchronized
    fun stop(): String {
        val out = snapshot()
        running = false
        handler.removeCallbacks(tick)
        intervals.clear()
        openStart = 0L
        return out
    }
}
