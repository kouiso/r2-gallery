package app.r2gallery

import android.os.Bundle
import app.r2gallery.plugins.SecureMigrationPlugin
import com.getcapacitor.BridgeActivity

class MainActivity : BridgeActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    registerPlugin(SecureMigrationPlugin::class.java)
    super.onCreate(savedInstanceState)
  }
}
