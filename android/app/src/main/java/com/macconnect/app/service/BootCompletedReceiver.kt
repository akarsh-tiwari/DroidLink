package com.macconnect.app.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.macconnect.app.MacConnectApplication

class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val ctx = context ?: return
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED || action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            val repo = MacConnectApplication.repository(ctx)
            if (repo.settings.value.backgroundListenerEnabled && repo.trustedMacs.value.isNotEmpty()) {
                MacConnectService.wakeForEvent(ctx)
            }
        }
    }
}
