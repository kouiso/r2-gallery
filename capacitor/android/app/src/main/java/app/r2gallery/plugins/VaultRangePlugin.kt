package app.r2gallery.plugins

import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

@CapacitorPlugin(name = "VaultRange")
class VaultRangePlugin : Plugin() {
  @PluginMethod
  fun open(call: PluginCall) {
    // `/_vault/<token>` 相当の Android 配信口は、まず JVM で固定した range 復号を使う。
    call.reject("D5 PoC: JVM test implementation lives under capacitor/poc/d5")
  }
}
