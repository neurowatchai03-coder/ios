package com.example.untitled5

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.provider.Settings
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile ("Payment mode"). One tap from the notification shade switches
 * ScreeBit's accessibility service off so payment apps stop blocking payments.
 * Android doesn't let an app switch it back on, so when it is off the tile opens
 * the accessibility settings page instead.
 */
class PaymentModeTileService : TileService() {

    private fun blockingOn() = AppTimerEnforcementService.instance != null

    private fun refresh() {
        val tile = qsTile ?: return
        val on = blockingOn()
        tile.label = "Payment mode"
        tile.icon = Icon.createWithResource(this, R.drawable.ic_payment_tile)
        tile.state = if (on) Tile.STATE_INACTIVE else Tile.STATE_ACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (on) "App blocking on" else "Blocking paused"
        }
        tile.updateTile()
    }

    override fun onStartListening() = refresh()

    override fun onClick() {
        val svc = AppTimerEnforcementService.instance
        if (svc != null) {
            try { svc.disableSelf() } catch (_: Exception) {}
            // Give Android a moment to drop the service before the tile redraws.
            android.os.Handler(mainLooper).postDelayed({ refresh() }, 700)
        } else {
            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(
                    PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
                )
            } else {
                @Suppress("DEPRECATION") startActivityAndCollapse(intent)
            }
        }
    }
}
