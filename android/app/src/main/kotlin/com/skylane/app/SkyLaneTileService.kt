package com.skylane.app

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile: one tap toggles the VPN via [VpnToggle]
 * (last-known-good config, no Flutter needed). When a one-tap
 * start is not possible (no saved config / VPN permission
 * revoked / no kernel), the tap opens SkyLane instead.
 * State refreshes when the QS panel opens (onStartListening)
 * and after every tap; the subtitle (API 29+) shows 出口 · 模式.
 */
class SkyLaneTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        when (VpnToggle.toggle(this)) {
            VpnToggle.Result.NEEDS_APP -> {
                // Collapse the QS panel and open the app; the
                // deprecated startActivityAndCollapse(Intent)
                // overload is the only one available below API 34.
                @Suppress("DEPRECATION")
                startActivityAndCollapse(
                    android.content.Intent(this, MainActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
            else -> refreshTile()
        }
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val active = VpnToggle.isActive()
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "SkyLane"
        tile.icon = Icon.createWithResource(this, R.drawable.ic_qs_tile)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (active) {
                listOfNotNull(
                    KernelState.exitName ?: BootState.exitName(this),
                    KernelState.modeLabel ?: BootState.modeLabel(this),
                ).joinToString(" · ").ifEmpty { "已连接" }
            } else {
                "点按连接"
            }
        }
        tile.updateTile()
    }
}
