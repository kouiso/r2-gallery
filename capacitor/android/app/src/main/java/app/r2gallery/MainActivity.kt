package app.r2gallery

import android.os.Bundle
import app.r2gallery.plugins.R2TransferPlugin
import app.r2gallery.plugins.SecureMigrationPlugin
import app.r2gallery.plugins.VaultRangePlugin
import com.getcapacitor.BridgeActivity

class MainActivity : BridgeActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    registerPlugin(SecureMigrationPlugin::class.java)
    registerPlugin(R2TransferPlugin::class.java)
    registerPlugin(VaultRangePlugin::class.java)
    super.onCreate(savedInstanceState)
  }
}
