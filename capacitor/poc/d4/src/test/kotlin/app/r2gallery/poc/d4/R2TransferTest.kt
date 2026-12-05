package app.r2gallery.poc.d4

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest

private fun assertTrue(v: Boolean, m: String) { if (!v) error("ASSERT: $m") }

fun main() {
  val dir = kotlin.io.path.createTempDirectory("r2-d4").toFile()
  val ledgerFile = File(dir, "upload-ledger.tsv")
  val ledger = TransferLedger(ledgerFile)
  val transfer = R2Transfer(ledger, partSize = 5 * 1024 * 1024)
  val size = 17L * 1024 * 1024 + 123
  val planned = transfer.plan(size)
  assertTrue(planned.size == 4 && planned.last().length == 2 * 1024 * 1024 + 123, "multipart の分割が正しい")

  val plain = File(dir, "plain.bin")
  RandomAccessFile(plain, "rw").use { f ->
    var x = 1L
    val buf = ByteArray(1024 * 1024)
    repeat((size / buf.size).toInt()) {
      for (i in buf.indices) { x = (x * 1103515245 + 12345) and 0x7fffffff; buf[i] = x.toByte() }
      f.write(buf)
    }
    val rest = ByteArray((size % buf.size).toInt()) { (it * 17).toByte() }
    f.write(rest)
  }
  val plainSha = StreamingBin.sha256(plain)

  val beforeResume = transfer.pending(size)
  assertTrue(beforeResume.size == 4, "最初は4件未送信")
  transfer.markUploaded(planned[0], shaBytes(plain, planned[0].offset, planned[0].length), "etag-1")
  transfer.markUploaded(planned[2], shaBytes(plain, planned[2].offset, planned[2].length), "etag-3")
  val resume = transfer.pending(size)
  assertTrue(resume.map { it.partNumber } == listOf(2, 4), "台帳から途中再開できる")

  val dek = ByteArray(32) { it.toByte() }
  val encrypted = File(dir, "offline.bin")
  StreamingBin.encryptFile(plain, encrypted, dek, ByteArray(12) { (it * 3).toByte() })
  assertTrue(encrypted.length() == plain.length() + 28, ".bin は IV12 + tag16 だけ大きい")
  assertTrue(encrypted.readBytes().copyOfRange(0, 12).contentEquals(ByteArray(12) { (it * 3).toByte() }), ".bin の先頭は IV")

  val smallPlain = File(dir, "small-plain.bin").apply { writeBytes(ByteArray(8193) { (it * 19).toByte() }) }
  val smallEncrypted = File(dir, "small-offline.bin")
  val smallRoundTrip = File(dir, "small-roundtrip.bin")
  StreamingBin.encryptFile(smallPlain, smallEncrypted, dek, ByteArray(12) { (it + 4).toByte() })
  StreamingBin.decryptFile(smallEncrypted, smallRoundTrip, dek)
  assertTrue(StreamingBin.sha256(smallRoundTrip) == StreamingBin.sha256(smallPlain), "小さな .bin の復号往復が一致する")

  val dartFixture = File("fixtures/flutter-cryptography-2.9.0.bin")
  val dartOut = File(dir, "dart-fixture.out")
  StreamingBin.decryptFile(dartFixture, dartOut, dek)
  val expectedDartPlain = ByteArray(8193) { (it * 19).toByte() }
  assertTrue(dartOut.readBytes().contentEquals(expectedDartPlain), "Dart cryptography 2.9.0 が作った .bin を読める")

  // Flutter 版と同じ規則の独立性を、暗号仕様どおり手動で組んだバイト列でも確認する。
  val manualCipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
  val manualIv = ByteArray(12) { (it + 9).toByte() }
  manualCipher.init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(dek, "AES"), javax.crypto.spec.GCMParameterSpec(128, manualIv))
  val manual = manualIv + manualCipher.doFinal(byteArrayOf(1, 2, 3, 4, 5))
  File(dir, "flutter-shape.bin").writeBytes(manual)
  val manualOut = File(dir, "flutter-shape.out")
  StreamingBin.decryptFile(File(dir, "flutter-shape.bin"), manualOut, dek)
  assertTrue(manualOut.readBytes().contentEquals(byteArrayOf(1, 2, 3, 4, 5)), "Flutter版と同じ IV|cipher|tag 形を読める")

  println("D4-JVM-TEST PASS parts=${planned.size} resume=${resume.map { it.partNumber }} streamingBytes=${plain.length()} encryptedBytes=${encrypted.length()} smallRoundTrip=true dartFixture=true")
}

private fun shaBytes(file: File, offset: Long, length: Int): String {
  val digest = MessageDigest.getInstance("SHA-256")
  RandomAccessFile(file, "r").use { f ->
    f.seek(offset)
    val buf = ByteArray(8192)
    var left = length
    while (left > 0) {
      val n = f.read(buf, 0, minOf(buf.size, left))
      digest.update(buf, 0, n)
      left -= n
    }
  }
  return digest.digest().joinToString("") { "%02x".format(it) }
}
