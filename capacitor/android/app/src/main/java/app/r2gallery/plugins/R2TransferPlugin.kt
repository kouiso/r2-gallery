package app.r2gallery.plugins

import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

@CapacitorPlugin(name = "R2Transfer")
class R2TransferPlugin : Plugin() {
  @PluginMethod
  fun enqueue(call: PluginCall) {
    // PoC の multipart・台帳・暗号化ロジックは capacitor/poc/d4。
    call.reject("D4 PoC: JVM test implementation lives under capacitor/poc/d4")
  }
}
