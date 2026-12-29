package com.skylane.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.util.Log

/**
 * 开机自连：BOOT_COMPLETED（及快速开机 / 应用更新后）时，若用户
 * 开启了「开机自连」且关机前隧道处于连接状态，用 BootState 保存
 * 的最后一份内核配置直接拉起 VPN 前台服务，无需打开 App。
 *
 * 前置条件不满足时不假装成功：VPN 授权已被撤销、内核未集成或
 * 前台服务被系统拒绝（部分 OEM 后台限制）时发一条通知请用户
 * 打开 App 手动连接。Android「始终开启的 VPN」则由系统直接
 * 拉起 SkyLaneVpnService（null intent），服务内走同一份配置。
 */
class BootReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "SkyLaneBoot"
        private const val CHANNEL_ID = "skylane_boot"
        private const val NOTIFICATION_ID = 1003
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != "android.intent.action.QUICKBOOT_POWERON" &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        if (!BootState.shouldAutoConnect(context)) {
            Log.i(TAG, "skip: autoConnect off, was not connected, or no config")
            return
        }
        if (!KernelBackend.available) {
            Log.w(TAG, "skip: kernel not bundled in this build")
            notifyManual(context, "当前构建未集成内核，无法开机自连")
            return
        }
        if (VpnService.prepare(context) != null) {
            Log.w(TAG, "skip: VPN permission not granted")
            notifyManual(context, "VPN 授权已失效，打开 SkyLane 重新授权后可开机自连")
            return
        }
        // No config in the Intent (Binder size limit): with no
        // pending-config token the service resumes the
        // last-known-good config file itself.
        val serviceIntent = Intent(context, SkyLaneVpnService::class.java)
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
        try {
            KernelState.state = "starting"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }
            Log.i(TAG, "auto-connect started from boot")
        } catch (e: Exception) {
            // ForegroundServiceStartNotAllowedException on strict
            // OEM builds: surface it instead of silently staying off.
            Log.w(TAG, "auto-connect start rejected", e)
            KernelState.state = "stopped"
            notifyManual(context, "系统拒绝了开机自连，打开 SkyLane 手动连接")
        }
    }

    private fun notifyManual(context: Context, text: String) {
        try {
            val manager =
                context.getSystemService(NotificationManager::class.java)
                    ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        "SkyLane 开机自连",
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
            }
            val openIntent = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            manager.notify(
                NOTIFICATION_ID,
                builder
                    .setContentTitle("SkyLane 未能开机自连")
                    .setContentText(text)
                    .setSmallIcon(android.R.drawable.stat_sys_warning)
                    .setContentIntent(openIntent)
                    .setAutoCancel(true)
                    .build(),
            )
        } catch (_: Exception) {
            // Notification permission may be off; nothing else to do.
        }
    }
}
