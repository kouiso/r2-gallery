package app.r2gallery.poc.d2

import java.io.File
import java.security.KeyPairGenerator
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec

private fun assertTrue(value: Boolean, message: String) {
  if (!value) error("ASSERT: $message")
}

private fun wrapKey(publicKey: java.security.PublicKey, aes: ByteArray): String {
  val spec = OAEPParameterSpec("SHA-256", "MGF1", java.security.spec.MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)
  val cipher = Cipher.getInstance("RSA/ECB/OAEPPadding")
  cipher.init(Cipher.WRAP_MODE, publicKey, spec)
  return Base64.getEncoder().encodeToString(cipher.wrap(SecretKeySpec(aes, "AES")))
}

private fun encryptValue(aes: ByteArray, plain: String, iv: ByteArray): String {
  val cipher = Cipher.getInstance("AES/GCM/NoPadding")
  cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(aes, "AES"), GCMParameterSpec(128, iv))
  return Base64.getEncoder().encodeToString(iv + cipher.doFinal(plain.toByteArray(Charsets.UTF_8)))
}

fun main() {
  val dir = createTempDir("r2-d2")
  val pair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
  val aes = ByteArray(16) { (it * 7 + 1).toByte() }
  val values = linkedMapOf(
    "r2g.endpoint" to "https://example.worker.dev",
    "r2g.token" to "token-abc",
    "r2g.pin.hash" to "hash",
    "r2g.pin.salt" to "salt",
    "r2g.pin.len" to "6",
    "r2g.deviceLock" to "true",
    "r2g.offline.dek" to Base64.getEncoder().encodeToString(ByteArray(32) { it.toByte() }),
    "r2g.offline.manifest" to "{\"files\":3}",
  )
  val prefix = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_"
  val secure = File(dir, "FlutterSecureStorage.xml")
  SecureMigration.writePrefs(secure, values.entries.associate { (k, v) ->
    prefix + k to encryptValue(aes, v, ByteArray(12) { (it + k.length).toByte() })
  })
  val keys = File(dir, "FlutterSecureKeyStorage.xml")
  SecureMigration.writePrefs(keys, mapOf(SecureMigration.WRAPPED_KEY_PREF to wrapKey(pair.public, aes)))

  val out = File(dir, "Migrated.xml")
  val ledger = File(dir, "migration-ledger.txt")
  var crashed = false
  var writesBeforeCrash = 0
  try {
    SecureMigration(pair.private, secure, keys, out, ledger) {
      writesBeforeCrash += 1
      if (writesBeforeCrash == 4) error("simulated process death")
    }.migrate()
  } catch (expected: IllegalStateException) {
    crashed = expected.message == "simulated process death"
  }
  assertTrue(crashed, "擬似クラッシュが起きる")
  assertTrue(readLinesCount(ledger) == 3, "クラッシュ時は書いた4件目が台帳へ入らず3件だけ残る")

  val result = SecureMigration(pair.private, secure, keys, out, ledger).migrate()
  val migrated = SecureMigration.readPrefs(out)
  assertTrue(result.keys.size == 8, "8キーを読む")
  assertTrue(values.all { (k, v) -> migrated[k] == v }, "全キーが元の値へ復号される")
  assertTrue(readLinesCount(ledger) == 8, "やり直し後は8件が台帳へ入る")

  val dek = result.dek
  val binDir = File(dir, "offline").apply { mkdirs() }
  val expected = mutableMapOf<String, ByteArray>()
  for ((index, size) in listOf(1, 4097, 1024 * 1024 + 33).withIndex()) {
    val plain = ByteArray(size) { ((it + index * 13) % 251).toByte() }
    expected["file$index.bin"] = plain
    File(binDir, "file$index.bin").writeBytes(OfflineBin.encrypt(plain, dek, ByteArray(12) { (it + index).toByte() }))
  }
  val decrypted = OfflineBin.decryptAll(binDir, dek)
  assertTrue(decrypted.size == 3, ".bin 全件を読む")
  assertTrue(expected.all { (name, bytes) -> decrypted[name]?.contentEquals(bytes) == true }, ".bin 全件が一致する")

  println("D2-JVM-TEST PASS keys=${result.keys.size} bins=${decrypted.size} crashRecovery=true")
}

private fun readLinesCount(file: File): Int = if (file.exists()) file.readLines().count { it.isNotBlank() } else 0
