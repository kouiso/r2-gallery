package com.r2gallery.app

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * 転送キューと端末をつなぐ口。サービスの開始・停止と、既定の回線・省データ設定・サービスの有無の変化を Dart へ流す
 * （KMP 版 ConnectivityMonitor と同じく既定の回線だけを見る。別経路が生えただけで「繋がった」にしない）。
 */
object TransferBridge {
    private var askedNotifications = false
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var saverReceiver: BroadcastReceiver? = null

    // 下の2つは main スレッドだけで読み書きする
    private var lastCaps: NetworkCapabilities? = null
    private var lastSent: Map<String, Boolean>? = null

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val app = activity.applicationContext
        MethodChannel(messenger, "com.r2gallery.app/transfer").setMethodCallHandler { call, result ->
            val waiting = call.argument<Number>("waiting")?.toInt()?.coerceAtLeast(0) ?: 0
            when (call.method) {
                "start" -> {
                    requestNotificationsOnce(activity)
                    try {
                        TransferService.start(app, waiting)
                        result.success(null)
                    } catch (e: IllegalStateException) {
                        // Android 12 以降、裏からはサービスを始められない。前面に戻った時の次の切り替えで張り直す
                        result.error("start_failed", e.message, null)
                    }
                }
                "update" -> {
                    TransferService.update(app, waiting)
                    result.success(null)
                }
                "stop" -> {
                    TransferService.stop(app)
                    result.success(null)
                    // 画面を消された後に転送が終わったなら、残しておいたエンジンもここで畳む
                    SharedEngine.releaseIfDetached(app)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "com.r2gallery.app/connectivity").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    if (cm == null) {
                        events.success(true)
                        return
                    }
                    watch(app, cm, events)
                }

                override fun onCancel(arguments: Any?) {
                    unwatch(app)
                }
            },
        )
    }

    /** エンジンを畳む時（Dart 側の処理も止まる時）に、通知つきのサービスと回線の見張りを残さない。 */
    fun release(context: Context) {
        TransferService.stop(context.applicationContext)
        unwatch(context.applicationContext)
    }

    private fun watch(app: Context, cm: ConnectivityManager, events: EventChannel.EventSink) {
        unwatch(app)
        val main = Handler(Looper.getMainLooper())
        val cb = object : ConnectivityManager.NetworkCallback() {
            // Android 7 は切り替えの直後に onCapabilitiesChanged が届くとは限らないので、ここでも読む
            override fun onAvailable(network: Network) {
                main.post {
                    if (callback !== this) return@post
                    // 読めない時に「回線なし」を一瞬流すと、動いている転送が止まる
                    lastCaps = cm.getNetworkCapabilities(network) ?: return@post
                    emit(cm, events)
                }
            }

            // 引き直すと切り替え直後の古い回線や、裏で塞がれた時の「回線なし」を拾うので、渡された値を使う
            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                main.post {
                    if (callback !== this) return@post
                    lastCaps = networkCapabilities
                    emit(cm, events)
                }
            }

            // 既定の回線の見張りでは、替わりがある時は onAvailable が来る。ここで読み直すと、
            // 切れた回線がまだ返って「繋がったまま」と流すことがある
            override fun onLost(network: Network) {
                main.post {
                    if (callback !== this) return@post
                    lastCaps = null
                    emit(cm, events)
                }
            }
        }
        callback = cb
        // 省データでも裏の通信が通るのはサービスがある間だけなので、有無が変わるたびに流し直す
        TransferService.onRunningChanged = { if (callback === cb) emit(cm, events) }
        lastCaps = currentCapabilities(cm)
        emit(cm, events)
        cm.registerDefaultNetworkCallback(cb)
        // 省データの切り替えは回線の能力が変わらないので、NetworkCallback では届かない
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (saverReceiver === this) emit(cm, events)
            }
        }
        saverReceiver = receiver
        ContextCompat.registerReceiver(
            app,
            receiver,
            IntentFilter(ConnectivityManager.ACTION_RESTRICT_BACKGROUND_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    private fun unwatch(app: Context) {
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        callback?.let { cb -> cm?.let { runCatching { it.unregisterNetworkCallback(cb) } } }
        callback = null
        TransferService.onRunningChanged = null
        saverReceiver?.let { runCatching { app.unregisterReceiver(it) } }
        saverReceiver = null
        lastCaps = null
        // 次の購読者に最初の値が届くように消す
        lastSent = null
    }

    private fun currentCapabilities(cm: ConnectivityManager): NetworkCapabilities? =
        cm.activeNetwork?.let { cm.getNetworkCapabilities(it) }

    // 能力の知らせは電波の強さでも届くので、Dart が見る値が変わった時だけ流す
    private fun emit(cm: ConnectivityManager, events: EventChannel.EventSink) {
        val state = stateOf(cm, lastCaps)
        if (state == lastSent) return
        lastSent = state
        events.success(state)
    }

    private fun stateOf(cm: ConnectivityManager, caps: NetworkCapabilities?): Map<String, Boolean> = mapOf(
        "online" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true),
        "wifi" to (
            caps != null &&
                (
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                    )
            ),
        "metered" to (caps != null && !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)),
        "dataSaver" to (
            cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
            ),
        "serviceRunning" to TransferService.running,
    )

    // Android 13 以降は通知の許可が無いと転送中の通知が出ない（転送自体は続く）。最初の転送の時に1回だけ聞く
    private fun requestNotificationsOnce(activity: Activity) {
        if (askedNotifications || Build.VERSION.SDK_INT < 33) return
        // 画面を消された後の転送からは聞けない。次に画面がある時の転送で聞く
        if (activity.isFinishing || activity.isDestroyed) return
        askedNotifications = true
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4201)
    }
}
