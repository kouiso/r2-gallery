package com.r2gallery.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * 転送中だけ張る dataSync のフォアグラウンドサービス（KMP 版 TransferService と同じ）。
 * 別のアプリへ切り替えたり画面を消したりしても、アップロード・オフライン保存の処理が止められんようにする。
 */
class TransferService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        ensureChannel()
        // intent ではなく companion の件数を読む。start の直後に届いた update を古い値で上書きしないため
        val notification = buildNotification(this, waiting)
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: IllegalStateException) {
            // dataSync の時間枠を使い切った後はここで拒まれる。受けないとアプリごと落ちる。
            // 親の型で受けるのは、ForegroundServiceStartNotAllowedException が無い版の分岐を作らないため
            Log.w("TransferService", "foreground start refused: ${e.javaClass.simpleName}")
            giveUp { stopSelf(startId) }
            return START_NOT_STICKY
        }
        onRunningChanged?.invoke()
        // 転送の処理は Flutter の画面側で動いている。プロセスごと作り直されても続きは次の起動で台帳から再開するので、
        // 中身の無いサービスだけを OS に立て直させない
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 最近使ったアプリから消されても、転送中はエンジン（SharedEngine）が残って Dart の転送が続く。
        // 終われば Dart 側が止めに来るので、ここではサービスを止めない
        super.onTaskRemoved(rootIntent)
    }

    /** Android 15 以降は dataSync のサービスに時間の上限があり、数秒以内に止めないとアプリが落とされる。 */
    override fun onTimeout(startId: Int, fgsType: Int) {
        giveUp {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
    }

    /**
     * 前面で居続けられなくなった時の後始末。行は台帳に残るので、画面が無ければエンジンも畳んで次の起動で戻す。
     * 残すと、守りの無いプロセスに「サービスは張ってある」と思ったままの Dart が居座り、開き直しても張り直さない。
     */
    private fun giveUp(stopService: () -> Unit) {
        // onDestroy より先に下ろす。後から来た update がサービスに付かない通知を出して残さないため
        running = false
        onRunningChanged?.invoke()
        stopService()
        SharedEngine.releaseIfDetached(applicationContext)
    }

    override fun onDestroy() {
        running = false
        onRunningChanged?.invoke()
        super.onDestroy()
    }

    private fun ensureChannel() {
        // 通知チャンネルは Android 8.0 から。それより前はチャンネル無しで出る
        if (Build.VERSION.SDK_INT < 26) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL) != null) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "転送", NotificationManager.IMPORTANCE_LOW),
        )
    }

    companion object {
        private const val CHANNEL = "transfers"
        private const val NOTIFICATION_ID = 42
        private const val ACTION_STOP = "com.r2gallery.app.transfer.STOP"

        /** 転送中か（サービスが前面で動いているか）。画面を閉じた時にエンジンを残すかの目安。 */
        @Volatile
        var running = false
            private set

        /** サービスが張れた・消えたことの知らせ先（回線の見張りが使う）。main スレッドで呼ぶ。 */
        var onRunningChanged: (() -> Unit)? = null

        @Volatile
        private var waiting = 0

        fun start(context: Context, waiting: Int) {
            this.waiting = waiting
            ContextCompat.startForegroundService(context, Intent(context, TransferService::class.java))
        }

        /** 張っている間の件数の変化。startForegroundService は呼ばず、同じ通知を差し替える。 */
        fun update(context: Context, waiting: Int) {
            this.waiting = waiting
            if (!running) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, buildNotification(context, waiting))
        }

        private fun buildNotification(context: Context, waiting: Int): Notification =
            NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(if (waiting > 0) "Wi‑Fi接続待ち" else "転送中")
                .setContentText(
                    if (waiting > 0) {
                        "${waiting}件の転送が Wi‑Fi を待っています"
                    } else {
                        "アップロード・ダウンロードを実行しています"
                    },
                )
                .setOngoing(true)
                .setContentIntent(
                    PendingIntent.getActivity(
                        context,
                        0,
                        Intent(context, MainActivity::class.java),
                        PendingIntent.FLAG_IMMUTABLE,
                    ),
                )
                .build()

        fun stop(context: Context) {
            // サービスの onDestroy は後から届く。止めると決めた時点で転送中ではないとみなし、エンジンを畳む判断を遅らせない
            running = false
            onRunningChanged?.invoke()
            // 動いていないサービスへ startService で止めに行くと、裏からの起動制限に掛かることがある
            context.stopService(Intent(context, TransferService::class.java))
        }
    }
}
