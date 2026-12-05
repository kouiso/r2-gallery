package app.r2gallery

import android.os.Bundle
import app.r2gallery.plugins.R2PlayerPlugin
import com.getcapacitor.BridgeActivity

class MainActivity : BridgeActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    registerPlugin(R2PlayerPlugin::class.java)
    super.onCreate(savedInstanceState)
  }
}
