package com.skylane.app

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.util.Log

/**
 * One-tap VPN toggle shared by the Quick Settings tile and the
 * app-shortcut toggle activity. Runs without Flutter:
 *  - running/starting -> ACTION_STOP (explicit user stop, so
 *    boot recovery is disarmed exactly like the in-app stop);
 *  - stopped -> start the last-known-good config persisted by
 *    BootState, when the kernel is bundled and VPN permission
 *    is still granted;
 *  - otherwise [Result.NEEDS_APP]: the caller opens SkyLane so
 *    the user can grant permission / import nodes / connect
 *    once (which persists a config for future one-tap use).
 */
object VpnToggle {
    private const val TAG = "SkyLaneToggle"

    enum class Result { STARTED, STOPPED, NEEDS_APP }

    fun isActive(): Boolean =
        KernelState.state == "running" || KernelState.state == "starting"

    fun toggle(context: Context): Result {
        if (isActive()) {
            BootState.markStopped(context)
            val intent = Intent(context, SkyLaneVpnService::class.java)
                .setAction(SkyLaneVpnService.ACTION_STOP)
            try {
                context.startService(intent)
            } catch (e: Exception) {
                Log.w(TAG, "stop rejected: ${e.message}")
                return Result.NEEDS_APP
            }
            return Result.STOPPED
        }
        if (!KernelBackend.available) return Result.NEEDS_APP
        if (VpnService.prepare(context) != null) return Result.NEEDS_APP
        // No config token: the service resumes the
        // last-known-good config file itself (same path as
        // BootReceiver).
        BootState.savedConfig(context) ?: return Result.NEEDS_APP
        val intent = Intent(context, SkyLaneVpnService::class.java)
            .setAction(SkyLaneVpnService.ACTION_START)
            .putExtra(
                SkyLaneVpnService.EXTRA_PROFILE_NAME,
                BootState.profileName(context),
            )
            .putExtra(
                SkyLaneVpnService.EXTRA_EXIT_NAME,
                BootState.exitName(context),
            )
            .putExtra(
                SkyLaneVpnService.EXTRA_MODE_LABEL,
                BootState.modeLabel(context),
            )
        return try {
            KernelState.state = "starting"
            KernelEvents.emitState("starting", "正在启动内核…")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            Result.STARTED
        } catch (e: Exception) {
            // Background FGS restrictions on strict OEM builds:
            // fall back to opening the app instead of failing
            // silently.
            Log.w(TAG, "start rejected: ${e.message}")
            KernelState.state = "stopped"
            Result.NEEDS_APP
        }
    }

    /** Open SkyLane (used when a one-tap toggle needs the UI). */
    fun openApp(context: Context) {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP,
            )
        context.startActivity(intent)
    }
}
