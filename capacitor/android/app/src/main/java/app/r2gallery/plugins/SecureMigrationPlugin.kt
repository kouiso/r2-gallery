package app.r2gallery.plugins

import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

@CapacitorPlugin(name = "SecureMigration")
class SecureMigrationPlugin : Plugin() {
  @PluginMethod
  fun migrate(call: PluginCall) {
    // PoC の JVM 実装は capacitor/poc/d2。実機組み込み時は AndroidKeyStore の alias から
    // RSA 鍵を取り、同じ移行器へ渡す。ここでは bridge の形だけ固定する。
    call.reject("D2 PoC: JVM test implementation lives under capacitor/poc/d2")
  }
}
