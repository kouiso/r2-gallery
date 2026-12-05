package app.r2gallery.poc.d2

import java.io.File
import java.security.PrivateKey
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

class SecureMigration(
  private val rsaPrivateKey: PrivateKey,
  private val securePrefsFile: File,
  private val keyPrefsFile: File,
  private val migratedPrefsFile: File,
  private val ledgerFile: File,
  private val afterWrite: (String) -> Unit = {},
) {
  data class Result(val keys: List<String>, val values: Map<String, String>, val dek: ByteArray)

  fun migrate(): Result {
    val aesKey = unwrapStorageKey()
    val prefix = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_"
    val source = readPrefs(securePrefsFile)
    val done = readLedger().toMutableSet()
    val migrated = if (migratedPrefsFile.exists()) readPrefs(migratedPrefsFile).toMutableMap() else mutableMapOf()
    val plainValues = linkedMapOf<String, String>()

    for ((storedName, storedValue) in source) {
      if (!storedName.startsWith(prefix)) continue
      val key = storedName.removePrefix(prefix)
      if (!key.startsWith("r2g.")) continue
      val plain = decryptValue(aesKey, storedValue)
      plainValues[key] = plain
      if (key !in done) {
        migrated[key] = plain
        writePrefs(migratedPrefsFile, migrated)
        afterWrite(key)
        done += key
        writeLedger(done)
      }
    }

    val dekText = plainValues["r2g.offline.dek"] ?: migrated["r2g.offline.dek"] ?: error("r2g.offline.dek が無い")
    return Result(plainValues.keys.toList(), plainValues, Base64.getDecoder().decode(dekText))
  }

  private fun unwrapStorageKey(): SecretKeySpec {
    val wrappedBase64 = readPrefs(keyPrefsFile)[WRAPPED_KEY_PREF] ?: error("wrapped AES key が無い")
    val wrapped = Base64.getDecoder().decode(wrappedBase64)
    val spec = OAEPParameterSpec("SHA-256", "MGF1", java.security.spec.MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)
    val cipher = Cipher.getInstance("RSA/ECB/OAEPPadding")
    cipher.init(Cipher.UNWRAP_MODE, rsaPrivateKey, spec)
    val key = cipher.unwrap(wrapped, "AES", Cipher.SECRET_KEY)
    return SecretKeySpec(key.encoded, "AES")
  }

  private fun decryptValue(key: SecretKeySpec, encoded: String): String {
    val bytes = Base64.getDecoder().decode(encoded)
    require(bytes.size >= 29) { "secure storage value が短すぎる" }
    val iv = bytes.copyOfRange(0, 12)
    val payload = bytes.copyOfRange(12, bytes.size)
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
    return String(cipher.doFinal(payload), Charsets.UTF_8)
  }

  private fun readLedger(): Set<String> =
    if (ledgerFile.exists()) ledgerFile.readLines().filter { it.isNotBlank() }.toSet() else emptySet()

  private fun writeLedger(keys: Set<String>) {
    ledgerFile.parentFile?.mkdirs()
    ledgerFile.writeText(keys.sorted().joinToString("\n") + "\n")
  }

  companion object {
    const val WRAPPED_KEY_PREF = "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"

    fun readPrefs(file: File): Map<String, String> {
      val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
      val out = linkedMapOf<String, String>()
      val nodes = doc.documentElement.getElementsByTagName("string")
      for (i in 0 until nodes.length) {
        val node = nodes.item(i) as Element
        out[node.getAttribute("name")] = node.textContent
      }
      return out
    }

    fun writePrefs(file: File, values: Map<String, String>) {
      file.parentFile?.mkdirs()
      val body = values.entries.joinToString("\n") { (k, v) ->
        "  <string name=\"${xml(k)}\">${xml(v)}</string>"
      }
      file.writeText("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<map>\n$body\n</map>\n")
    }

    private fun xml(value: String): String = buildString {
      for (c in value) when (c) {
        '&' -> append("&amp;")
        '<' -> append("&lt;")
        '>' -> append("&gt;")
        '"' -> append("&quot;")
        '\'' -> append("&apos;")
        else -> append(c)
      }
    }
  }
}

object OfflineBin {
  fun decryptAll(directory: File, dek: ByteArray): Map<String, ByteArray> {
    val out = linkedMapOf<String, ByteArray>()
    val files = directory.listFiles()?.filter { it.isFile && it.extension == "bin" }?.sortedBy { it.name } ?: emptyList()
    for (file in files) out[file.name] = decrypt(file.readBytes(), dek)
    return out
  }

  fun decrypt(bin: ByteArray, dek: ByteArray): ByteArray {
    require(bin.size >= 29) { ".bin が短すぎる" }
    val iv = bin.copyOfRange(0, 12)
    val payload = bin.copyOfRange(12, bin.size)
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
    return cipher.doFinal(payload)
  }

  fun encrypt(plain: ByteArray, dek: ByteArray, iv: ByteArray = ByteArray(12).also(SecureRandom()::nextBytes)): ByteArray {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
    return iv + cipher.doFinal(plain)
  }
}
