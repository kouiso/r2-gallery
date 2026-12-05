package app.r2gallery.poc.d5

import java.io.File
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.random.Random

private fun assertTrue(v: Boolean, m: String) { if (!v) error("ASSERT: $m") }

fun main() {
  val dir = kotlin.io.path.createTempDirectory("r2-d5").toFile()
  val dek = ByteArray(32) { it.toByte() }
  val plain = ByteArray(512 * 1024 + 777) { ((it * 31 + it / 17) % 251).toByte() }
  val iv = ByteArray(12) { (it * 11 + 3).toByte() }
  val gcm = Cipher.getInstance("AES/GCM/NoPadding")
  gcm.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
  val file = File(dir, "vault.bin")
  file.writeBytes(iv + gcm.doFinal(plain))

  assertTrue(VaultRange.decryptAll(file, dek).contentEquals(plain), "全体復号が一致する")
  val rnd = Random(20261205)
  var checked = 0
  repeat(1010) {
    val start = rnd.nextInt(plain.size - 1)
    val maxLen = minOf(4096, plain.size - start)
    val len = rnd.nextInt(1, maxLen + 1)
    val got = VaultRange.readPlainRange(file, dek, start.toLong(), (start + len - 1).toLong())
    val expected = plain.copyOfRange(start, start + len)
    if (!got.contentEquals(expected)) error("range mismatch start=$start len=$len")
    checked += 1
  }
  val edge = VaultRange.readPlainRange(file, dek, (plain.size - 100).toLong(), (plain.size - 1).toLong())
  assertTrue(edge.contentEquals(plain.copyOfRange(plain.size - 100, plain.size)), "末尾 range が一致する")

  println("D5-JVM-TEST PASS ranges=$checked edge=true bytes=${plain.size}")
}
