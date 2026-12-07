package app.r2gallery.poc.d5

import java.io.File
import java.io.RandomAccessFile
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

object VaultRange {
  fun decryptAll(file: File, dek: ByteArray): ByteArray {
    val bin = file.readBytes()
    require(bin.size >= 28) { ".bin が短すぎる" }
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, bin.copyOfRange(0, 12)))
    return cipher.doFinal(bin.copyOfRange(12, bin.size))
  }

  /**
   * .bin（IV12 | AES-256-GCM ciphertext | tag16）の平文 [start, end] を返す。
   * GCM の中の CTR にだけ触れる。tag は全体認証用なので、配信前の全体検証か署名付きメタデータと組み合わせる前提。
   */
  fun readPlainRange(file: File, dek: ByteArray, start: Long, end: Long): ByteArray {
    require(dek.size == 16 || dek.size == 24 || dek.size == 32) { "DEK の長さが不正" }
    require(start >= 0 && end >= start) { "range が不正" }
    val lengthLong = end - start + 1
    require(lengthLong <= Int.MAX_VALUE - 31L) { "range が大きすぎる" }
    val length = lengthLong.toInt()
    val aligned = start - (start % 16)
    val before = (start - aligned).toInt()
    val total = before + length
    val paddedTotal = ((total + 15) / 16) * 16
    val cipherOffset = 12 + aligned
    val encryptedLength = file.length() - 12 - 16
    require(end < encryptedLength) { "range が平文長を超える" }

    val encrypted = ByteArray(paddedTotal)
    RandomAccessFile(file, "r").use { f ->
      f.seek(cipherOffset)
      var read = 0
      while (read < paddedTotal) {
        val n = f.read(encrypted, read, paddedTotal - read)
        if (n < 0) break
        read += n
      }
    }

    val counter = ByteArray(16)
    RandomAccessFile(file, "r").use { it.readFully(counter, 0, 12) }
    writeBe32(counter, 12, (2 + aligned / 16).toInt())
    val cipher = Cipher.getInstance("AES/CTR/NoPadding")
    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), IvParameterSpec(counter))
    val plain = cipher.update(encrypted)
    return plain.copyOfRange(before, before + length)
  }

  private fun writeBe32(target: ByteArray, offset: Int, value: Int) {
    target[offset] = (value ushr 24).toByte()
    target[offset + 1] = (value ushr 16).toByte()
    target[offset + 2] = (value ushr 8).toByte()
    target[offset + 3] = value.toByte()
  }
}
