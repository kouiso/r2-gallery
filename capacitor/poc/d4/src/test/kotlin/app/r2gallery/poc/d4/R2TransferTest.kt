package app.r2gallery.poc.d4

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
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

fun main() {
  val dir = kotlin.io.path.createTempDirectory("r2-d4").toFile()
  try {
    val plain = File(dir, "plain.bin")
    val size = 17L * 1024 * 1024 + 123
    writePlain(plain, size)

    testMultipartPlanAndResume(dir, plain, size)
    testStreamingEncryption(dir, plain)
    testDecryptAndFailures(dir)
    testDartFixture(dir)

    println("D4-JVM-TEST PASS parts=4 resume=[2, 4] streamingBytes=${plain.length()} largeCipherVerified=true smallRoundTrip=true dartFixture=true failurePaths=true")
  } finally {
    dir.deleteRecursively()
  }
}

private fun testMultipartPlanAndResume(dir: File, plain: File, size: Long) {
  val ledgerFile = File(dir, "upload-ledger.tsv")
  val ledger = TransferLedger(ledgerFile)
  val transfer = R2Transfer(ledger, partSize = 5 * 1024 * 1024)

  val exact = transfer.plan(10L * 1024 * 1024)
  assertEquals(2, exact.size, "size が partSize の倍数なら空 part を作らない")
  assertTrue(exact.all { it.length == 5 * 1024 * 1024 }, "倍数境界の part 長")

  val planned = transfer.plan(size)
  assertEquals(4, planned.size, "multipart の分割数")
  assertEquals(2 * 1024 * 1024 + 123, planned.last().length, "multipart の末尾長")

  assertEquals(4, transfer.pending(size, plain).size, "最初は4件未送信")
  transfer.markUploaded(planned[0], shaBytes(plain, planned[0].offset, planned[0].length), "etag-1")
  transfer.markUploaded(planned[2], shaBytes(plain, planned[2].offset, planned[2].length), "etag-3")
  val resume = transfer.pending(size, plain)
  assertEquals(listOf(2, 4), resume.map { it.partNumber }, "台帳から途中再開できる")

  val lengthMismatch = ledger.read()
  lengthMismatch[1] = lengthMismatch.getValue(1).copy(length = lengthMismatch.getValue(1).length - 1)
  ledger.write(lengthMismatch.values)
  assertTrue(transfer.pending(size, plain).any { it.partNumber == 1 }, "台帳 length 不一致は再送対象へ戻す")

  val shaMismatch = ledger.read()
  shaMismatch[1] = shaMismatch.getValue(1).copy(length = planned[0].length, sha256 = "0".repeat(64))
  ledger.write(shaMismatch.values)
  assertTrue(transfer.pending(size, plain).any { it.partNumber == 1 }, "台帳 digest 不一致は再送対象へ戻す")

  val truncatedSha = ledger.read()
  truncatedSha[1] = truncatedSha.getValue(1).copy(sha256 = truncatedSha.getValue(1).sha256?.take(32))
  ledger.write(truncatedSha.values)
  assertThrows<IllegalArgumentException>("途中で切れた digest は壊れた台帳として弾く") { ledger.read() }

  ledgerFile.writeText("broken\n")
  assertThrows<IllegalArgumentException>("壊れた台帳は黙って再送しない") { ledger.read() }
}

private fun testStreamingEncryption(dir: File, plain: File) {
  val dek = ByteArray(32) { it.toByte() }
  val iv = ByteArray(12) { (it * 3).toByte() }
  val encrypted = File(dir, "offline.bin")
  StreamingBin.encryptFile(plain, encrypted, dek, iv)

  assertEquals(plain.length() + 28, encrypted.length(), ".bin は IV12 + tag16 だけ大きい")
  assertTrue(readPrefix(encrypted, 12).contentEquals(iv), ".bin の先頭は IV")

  val reference = File(dir, "reference.bin")
  referenceEncryptFile(plain, reference, dek, iv)
  assertTrue(compareFiles(encrypted, reference), "17MiB強の暗号化結果が JCA 参照実装と一致する")
}

private fun testDecryptAndFailures(dir: File) {
  val dek = ByteArray(32) { it.toByte() }
  val smallPlain = File(dir, "small-plain.bin").apply { writeBytes(ByteArray(8193) { (it * 19).toByte() }) }
  val smallEncrypted = File(dir, "small-offline.bin")
  val smallRoundTrip = File(dir, "small-roundtrip.bin")
  StreamingBin.encryptFile(smallPlain, smallEncrypted, dek, ByteArray(12) { (it + 4).toByte() })
  StreamingBin.decryptFile(smallEncrypted, smallRoundTrip, dek)
  assertTrue(compareFiles(smallRoundTrip, smallPlain), "小さな .bin の復号往復が一致する")

  val tampered = File(dir, "tampered.bin")
  tampered.writeBytes(smallEncrypted.readBytes().also { it[it.lastIndex] = (it[it.lastIndex].toInt() xor 1).toByte() })
  val tamperedOut = File(dir, "tampered.out")
  assertThrows<AEADBadTagException>("改ざんされた .bin は復号できない") { StreamingBin.decryptFile(tampered, tamperedOut, dek) }
  assertTrue(!tamperedOut.exists(), "認証失敗の平文は残さない")

  val existingOut = File(dir, "existing.out").apply { writeBytes(byteArrayOf(9, 9, 9)) }
  assertThrows<AEADBadTagException>("上書き前の出力は認証失敗で消さない") { StreamingBin.decryptFile(tampered, existingOut, dek) }
  assertTrue(existingOut.readBytes().contentEquals(byteArrayOf(9, 9, 9)), "認証失敗時は既存の出力を残す")

  val shortIv = File(dir, "short-iv.bin").apply { writeBytes(ByteArray(5) { it.toByte() }) }
  assertThrows<IllegalArgumentException>("IV が12byte未満なら弾く") { StreamingBin.decryptFile(shortIv, File(dir, "short-iv.out"), dek) }

  val empty = File(dir, "empty.bin").apply { writeBytes(ByteArray(0)) }
  assertThrows<IllegalArgumentException>("空ファイルは IV が無いので弾く") { StreamingBin.decryptFile(empty, File(dir, "empty.out"), dek) }
}

private fun testDartFixture(dir: File) {
  val dek = ByteArray(32) { it.toByte() }
  val dartFixture = File("fixtures/flutter-cryptography-2.9.0.bin")
  val dartOut = File(dir, "dart-fixture.out")
  StreamingBin.decryptFile(dartFixture, dartOut, dek)
  val expectedDartPlain = ByteArray(8193) { (it * 19).toByte() }
  assertTrue(dartOut.readBytes().contentEquals(expectedDartPlain), "Dart cryptography 2.9.0 が作った .bin を読める")

  // Flutter 版と同じ規則の独立性を、暗号仕様どおり手動で組んだバイト列でも確認する。
  val manualCipher = Cipher.getInstance("AES/GCM/NoPadding")
  val manualIv = ByteArray(12) { (it + 9).toByte() }
  manualCipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, manualIv))
  val manual = manualIv + manualCipher.doFinal(byteArrayOf(1, 2, 3, 4, 5))
  File(dir, "flutter-shape.bin").writeBytes(manual)
  val manualOut = File(dir, "flutter-shape.out")
  StreamingBin.decryptFile(File(dir, "flutter-shape.bin"), manualOut, dek)
  assertTrue(manualOut.readBytes().contentEquals(byteArrayOf(1, 2, 3, 4, 5)), "Flutter版と同じ IV|cipher|tag 形を読める")
}

private fun writePlain(file: File, size: Long) {
  RandomAccessFile(file, "rw").use { output ->
    var x = 1L
    val buf = ByteArray(1024 * 1024)
    repeat((size / buf.size).toInt()) {
      for (i in buf.indices) {
        x = (x * 1103515245 + 12345) and 0x7fffffff
        buf[i] = x.toByte()
      }
      output.write(buf)
    }
    val rest = ByteArray((size % buf.size).toInt()) { (it * 17).toByte() }
    output.write(rest)
  }
}

private fun referenceEncryptFile(input: File, output: File, dek: ByteArray, iv: ByteArray) {
  val cipher = Cipher.getInstance("AES/GCM/NoPadding")
  cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
  BufferedOutputStream(FileOutputStream(output), StreamingBin.BUFFER_SIZE).use { destination ->
    destination.write(iv)
    BufferedInputStream(FileInputStream(input), StreamingBin.BUFFER_SIZE).use { source ->
      val buf = ByteArray(StreamingBin.BUFFER_SIZE)
      while (true) {
        val n = source.read(buf)
        if (n < 0) break
        if (n > 0) cipher.update(buf, 0, n)?.let { destination.write(it) }
      }
      cipher.doFinal()?.let { destination.write(it) }
    }
  }
}

private fun compareFiles(left: File, right: File): Boolean {
  if (left.length() != right.length()) return false
  BufferedInputStream(FileInputStream(left), StreamingBin.BUFFER_SIZE).use { a ->
    BufferedInputStream(FileInputStream(right), StreamingBin.BUFFER_SIZE).use { b ->
      val ab = ByteArray(StreamingBin.BUFFER_SIZE)
      val bb = ByteArray(StreamingBin.BUFFER_SIZE)
      while (true) {
        val an = a.read(ab)
        val bn = b.read(bb)
        if (an != bn) return false
        if (an < 0) return true
        for (i in 0 until an) if (ab[i] != bb[i]) return false
      }
    }
  }
}

private fun readPrefix(file: File, size: Int): ByteArray {
  BufferedInputStream(FileInputStream(file), size).use { input -> return input.readNBytes(size) }
}

private fun shaBytes(file: File, offset: Long, length: Int): String {
  val digest = MessageDigest.getInstance("SHA-256")
  RandomAccessFile(file, "r").use { input ->
    input.seek(offset)
    val buf = ByteArray(8192)
    var left = length
    while (left > 0) {
      val n = input.read(buf, 0, minOf(buf.size, left))
      digest.update(buf, 0, n)
      left -= n
    }
  }
  return digest.digest().joinToString("") { "%02x".format(it) }
}
