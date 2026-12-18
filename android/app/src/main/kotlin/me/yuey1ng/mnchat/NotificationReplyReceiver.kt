package me.yuey1ng.mnchat

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 接收通知上的内联回复。
 *
 * RemoteInput 的文本只能从 Intent 的 clipData 里取；取到后交给
 * [ChatBackgroundService.deliverReply]：Dart 引擎还活着就立即发送，
 * 否则写入待发队列，等应用下次启动补发。
 */
class NotificationReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getStringExtra(ChatBackgroundService.EXTRA_SESSION_KEY)
        if (key.isNullOrEmpty()) return
        val results = RemoteInput.getResultsFromIntent(intent) ?: return
        val text = results
            .getCharSequence(ChatBackgroundService.EXTRA_REPLY_TEXT)
            ?.toString()
            ?.trim()
        if (text.isNullOrEmpty()) return
        ChatBackgroundService.deliverReply(context, key, text)
        ChatBackgroundService.cancelMessageNotification(context, key)
    }
}
