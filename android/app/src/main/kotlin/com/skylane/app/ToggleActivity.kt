package com.skylane.app

import android.app.Activity
import android.os.Bundle

/**
 * App-shortcut「连接/断开」target: toggles the VPN via
 * [VpnToggle] without showing UI; opens SkyLane only when a
 * one-tap toggle needs the UI (no saved config / permission).
 * Translucent, no-history, excluded from recents (manifest).
 *
 * Declared `exported=false`: no other app can start this
 * activity directly and silently toggle the VPN. The static
 * shortcut still works because LauncherApps.startShortcut is
 * dispatched by the system as the publishing package, so the
 * target activity does not need to be exported.
 */
class ToggleActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (VpnToggle.toggle(this) == VpnToggle.Result.NEEDS_APP) {
            VpnToggle.openApp(this)
        }
        finish()
    }
}
