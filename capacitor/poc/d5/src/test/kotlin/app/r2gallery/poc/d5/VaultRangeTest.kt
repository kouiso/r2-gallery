package app.r2gallery.poc.d5

import java.io.File
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.io.path.createTempDirectory
import kotlin.random.Random

private fun assertTrue(v: Boolean, m: String) { if (!v) error("ASSERT: $m") }

private inline fun <reified T : Throwable> assertThrows(message: String, block: () -> Unit) {
  try {
    block()
  } catch (e: Throwable) {
    if (e is T) return
    error("ASSERT: $message expected=${T::class.simpleName} actual=${e::class.simpleName}: ${e.message}")
  }
  error("ASSERT: $message did not throw")
}

fun main() {
  val dir = createTempDirectory("r2-d5").toFile()
  try {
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

    val fixedRanges = listOf(
      0 to 0,
      0 to 15,
      15 to 15,
      16 to 16,
      16 to 31,
      plain.size - 1 to plain.size - 1,
      plain.size - 16 to plain.size - 1,
    )
    for ((start, end) in fixedRanges) {
      val got = VaultRange.readPlainRange(file, dek, start.toLong(), end.toLong())
      assertTrue(got.contentEquals(plain.copyOfRange(start, end + 1)), "固定境界 start=$start end=$end が一致する")
      checked += 1
    }

    assertThrows<IllegalArgumentException>("start が負") {
      VaultRange.readPlainRange(file, dek, -1, 0)
    }
    assertThrows<IllegalArgumentException>("end が start 未満") {
      VaultRange.readPlainRange(file, dek, 2, 1)
    }
    assertThrows<IllegalArgumentException>("end が平文長を超える") {
      VaultRange.readPlainRange(file, dek, 0, plain.size.toLong())
    }
    assertThrows<IllegalArgumentException>("Int に収まらない range") {
      VaultRange.readPlainRange(file, dek, 0, Int.MAX_VALUE.toLong())
    }
    assertThrows<IllegalArgumentException>("DEK の長さが不正") {
      VaultRange.readPlainRange(file, ByteArray(8), 0, 0)
    }
    assertThrows<IllegalArgumentException>("27byte の .bin は GCM の最小長未満") {
      val shortFile = File(dir, "short.bin").also { it.writeBytes(ByteArray(27)) }
      VaultRange.decryptAll(shortFile, dek)
    }

    val tampered = File(dir, "tampered.bin")
    val tamperedBytes = file.readBytes()
    tamperedBytes[20] = (tamperedBytes[20].toInt() xor 1).toByte()
    tampered.writeBytes(tamperedBytes)
    assertThrows<AEADBadTagException>("改ざんした暗号文は全体復号で tag 不一致") {
      VaultRange.decryptAll(tampered, dek)
    }

    val emptyFile = File(dir, "empty.bin")
    val emptyGcm = Cipher.getInstance("AES/GCM/NoPadding")
    emptyGcm.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
    emptyFile.writeBytes(iv + emptyGcm.doFinal(ByteArray(0)))
    assertTrue(VaultRange.decryptAll(emptyFile, dek).isEmpty(), "空平文の .bin を復号できる")

    println("D5-JVM-TEST PASS ranges=$checked edge=true bytes=${plain.size} tamperRejected=true invalidInput=true empty=true")
  } finally {
    dir.deleteRecursively()
  }
}
