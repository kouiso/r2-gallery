package app.r2gallery.plugins

import android.graphics.Color
import android.net.Uri
import android.view.ViewGroup
import androidx.media3.common.MediaItem
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

@CapacitorPlugin(name = "R2Player")
class R2PlayerPlugin : Plugin() {
  private var player: ExoPlayer? = null
  private var playerView: PlayerView? = null

  @PluginMethod
  fun play(call: PluginCall) {
    val url = call.getString("url") ?: return call.reject("url is required")
    activity.runOnUiThread {
      attachPlayer()
      player?.setMediaItem(MediaItem.fromUri(Uri.parse(url)))
      player?.prepare()
      player?.playWhenReady = true
      call.resolve()
    }
  }

  @PluginMethod
  fun stop(call: PluginCall) {
    activity.runOnUiThread {
      releasePlayer(resetWebViewBackground = true)
      call.resolve()
    }
  }

  override fun handleOnDestroy() {
    releasePlayer(resetWebViewBackground = false)
    super.handleOnDestroy()
  }

  private fun releasePlayer(resetWebViewBackground: Boolean) {
    player?.release()
    player = null
    playerView?.let { (it.parent as? ViewGroup)?.removeView(it) }
    playerView = null
    if (resetWebViewBackground) {
      bridge.webView.setBackgroundColor(Color.WHITE)
    }
  }

  private fun attachPlayer() {
    if (player != null) return
    val web = bridge.webView
    val parent = web.parent as ViewGroup
    val view = PlayerView(context)
    view.layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
    player = ExoPlayer.Builder(context).build()
    view.player = player
    parent.addView(view, 0)
    web.setBackgroundColor(Color.TRANSPARENT)
    playerView = view
  }
}
