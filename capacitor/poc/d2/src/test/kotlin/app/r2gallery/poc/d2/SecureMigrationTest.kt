package app.r2gallery.poc.d2

import java.io.File
import java.nio.file.Files
import java.security.KeyPair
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

private fun assertEquals(expected: Any?, actual: Any?, message: String) {
  if (expected != actual) error("ASSERT: $message expected=<$expected> actual=<$actual>")
}

private inline fun <reified T : Throwable> assertThrows(message: String, block: () -> Unit) {
  try {
    block()
  } catch (e: Throwable) {
    if (e is T) return
    error("ASSERT: $message expected=${T::class.simpleName} actual=${e::class.simpleName}: ${e.message}")
  }
  error("ASSERT: $message did not throw")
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

private data class Fixture(
  val pair: KeyPair,
  val aes: ByteArray,
  val values: LinkedHashMap<String, String>,
)

private fun writeFixture(dir: File, pair: KeyPair, aes: ByteArray, values: Map<String, String>): Fixture {
  // flutter_secure_storage 11.2.0 の Android 実装が使う形。addPrefixToKey は
  // DEFAULT_KEY_PREFIX + "_" + key、wrapped key は RSA-2048 で包んだ 256byte を Base64 へする。
  val upstreamPrefix = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg" + "_"
  val upstreamWrappedKeyPref = "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"
  val secure = File(dir, "FlutterSecureStorage.xml")
  SecureMigration.writePrefs(secure, values.entries.associate { (k, v) ->
    upstreamPrefix + k to encryptValue(aes, v, ByteArray(12) { (it + k.length).toByte() })
  })
  val wrapped = wrapKey(pair.public, aes)
  assertEquals(344, wrapped.length, "RSA-2048 で包んだ AES 鍵の Base64 長")
  val keys = File(dir, "FlutterSecureKeyStorage.xml")
  SecureMigration.writePrefs(keys, mapOf(upstreamWrappedKeyPref to wrapped))
  return Fixture(pair, aes, linkedMapOf<String, String>().also { it.putAll(values) })
}

private fun baseValues(includeDek: Boolean): LinkedHashMap<String, String> {
  val values = linkedMapOf(
    "r2g.endpoint" to "https://example.worker.dev",
    "r2g.token" to "token-abc",
    "r2g.pin.hash" to "hash",
    "r2g.pin.salt" to "salt",
    "r2g.pin.len" to "6",
    "r2g.deviceLock" to "true",
    "r2g.offline.manifest" to "{\"files\":3}",
  )
  if (includeDek) values["r2g.offline.dek"] = Base64.getEncoder().encodeToString(ByteArray(32) { it.toByte() })
  return linkedMapOf<String, String>().also { it.putAll(values.entries.sortedBy { entry -> entry.key }.associate { entry -> entry.key to entry.value }) }
}

fun main() {
  val dir = Files.createTempDirectory("r2-d2").toFile()
  try {
    val pair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
    val aes = ByteArray(16) { (it * 7 + 1).toByte() }
    val values = baseValues(includeDek = true)
    val fixtureDir = File(dir, "main").apply { mkdirs() }
    writeFixture(fixtureDir, pair, aes, values)
    val secure = File(fixtureDir, "FlutterSecureStorage.xml")
    val keys = File(fixtureDir, "FlutterSecureKeyStorage.xml")

    val out = File(fixtureDir, "Migrated.xml")
    val ledger = File(fixtureDir, "migration-ledger.txt")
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
    assertEquals(3, readLinesCount(ledger), "クラッシュ時は書いた4件目が台帳へ入らず3件だけ残る")

    val result = SecureMigration(pair.private, secure, keys, out, ledger).migrate()
    val migrated = SecureMigration.readPrefs(out)
    assertEquals(8, result.keys.size, "8キーを読む")
    assertTrue(values.all { (k, v) -> migrated[k] == v }, "全キーが元の値へ復号される")
    assertEquals(8, readLinesCount(ledger), "やり直し後は8件が台帳へ入る")

    out.writeText("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<map>\n  <string name=\"broken\">")
    val recovered = SecureMigration(pair.private, secure, keys, out, ledger).migrate()
    val recoveredPrefs = SecureMigration.readPrefs(out)
    assertEquals(8, recovered.keys.size, "壊れた移行先から8キーを読み直す")
    assertTrue(values.all { (k, v) -> recoveredPrefs[k] == v }, "壊れた移行先を全キーで作り直す")
    assertTrue(!File(fixtureDir, "Migrated.xml.tmp").exists(), "atomic write の一時ファイルが残らない")

    val noDekDir = File(dir, "no-dek").apply { mkdirs() }
    val noDekValues = baseValues(includeDek = false)
    writeFixture(noDekDir, pair, aes, noDekValues)
    val noDekResult = SecureMigration(
      pair.private,
      File(noDekDir, "FlutterSecureStorage.xml"),
      File(noDekDir, "FlutterSecureKeyStorage.xml"),
      File(noDekDir, "Migrated.xml"),
      File(noDekDir, "migration-ledger.txt"),
    ).migrate()
    assertEquals(7, noDekResult.keys.size, "DEK が無い端末でも7キーを移行する")
    assertEquals(null, noDekResult.dek, "DEK が無い端末では dek は null")

    val dek = result.dek ?: error("DEK ありの fixture が必要")
    val binDir = File(dir, "offline").apply { mkdirs() }
    val expected = mutableMapOf<String, ByteArray>()
    for ((index, size) in listOf(0, 1, 4097, 1024 * 1024 + 33).withIndex()) {
      val plain = ByteArray(size) { ((it + index * 13) % 251).toByte() }
      expected["file$index.bin"] = plain
      File(binDir, "file$index.bin").writeBytes(OfflineBin.encrypt(plain, dek, ByteArray(12) { (it + index).toByte() }))
    }
    val decrypted = OfflineBin.decryptAll(binDir, dek)
    assertEquals(4, decrypted.size, ".bin 全件を読む")
    assertTrue(expected.all { (name, bytes) -> decrypted[name]?.contentEquals(bytes) == true }, ".bin 全件が一致する")
    assertThrows<IllegalArgumentException>("0byte の .bin は短すぎる") {
      OfflineBin.decrypt(ByteArray(0), dek)
    }

    println("D2-JVM-TEST PASS keys=${result.keys.size} bins=${decrypted.size} crashRecovery=true noDek=true corruptRecovery=true")
  } finally {
    dir.deleteRecursively()
  }
}

private fun readLinesCount(file: File): Int = if (file.exists()) file.readLines().count { it.isNotBlank() } else 0
