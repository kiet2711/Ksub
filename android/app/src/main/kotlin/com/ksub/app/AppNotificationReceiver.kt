package com.ksub.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class AppNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        val id = intent.getIntExtra(AppNotificationHelper.EXTRA_NOTIFICATION_ID, 0)
        val title = intent.getStringExtra(AppNotificationHelper.EXTRA_TITLE) ?: "Ksub"
        val body = intent.getStringExtra(AppNotificationHelper.EXTRA_BODY) ?: ""
        val payload = intent.getStringExtra(AppNotificationHelper.EXTRA_NOTIFICATION_PAYLOAD) ?: ""
        if (body.isNotEmpty()) {
            AppNotificationHelper.showNotification(context, id, title, body, payload)
        }
    }
}
