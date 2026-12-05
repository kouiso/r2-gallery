package app.r2gallery.poc.d4

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.CipherOutputStream
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class TransferLedger(private val file: File) {
  data class Part(val partNumber: Int, val offset: Long, val length: Int, val etag: String?, val sha256: String?)

  fun read(): MutableMap<Int, Part> {
    if (!file.exists()) return mutableMapOf()
    return file.readLines().filter { it.isNotBlank() }.associateTo(mutableMapOf()) { line ->
      val a = line.split('\t')
      a[0].toInt() to Part(a[0].toInt(), a[1].toLong(), a[2].toInt(), a[3].ifBlank { null }, a.getOrNull(4)?.ifBlank { null })
    }
  }

  fun write(parts: Collection<Part>) {
    file.parentFile?.mkdirs()
    file.writeText(parts.sortedBy { it.partNumber }.joinToString("\n") {
      "${it.partNumber}\t${it.offset}\t${it.length}\t${it.etag ?: ""}\t${it.sha256 ?: ""}"
    } + "\n")
  }
}

class R2Transfer(private val ledger: TransferLedger, private val partSize: Int = 8 * 1024 * 1024) {
  fun plan(size: Long): List<TransferLedger.Part> {
    var offset = 0L
    var n = 1
    val out = mutableListOf<TransferLedger.Part>()
    while (offset < size) {
      val len = minOf(partSize.toLong(), size - offset).toInt()
      out += TransferLedger.Part(n, offset, len, null, null)
      offset += len
      n += 1
    }
    return out
  }

  fun pending(size: Long): List<TransferLedger.Part> {
    val planned = plan(size).associateBy { it.partNumber }
    val done = ledger.read().filterValues { it.etag != null && it.sha256 != null }
    return planned.values.filter { p ->
      val d = done[p.partNumber]
      d == null || d.offset != p.offset || d.length != p.length
    }
  }

  fun markUploaded(part: TransferLedger.Part, sha256: String, etag: String) {
    val all = ledger.read()
    all[part.partNumber] = part.copy(etag = etag, sha256 = sha256)
    ledger.write(all.values)
  }
}

object StreamingBin {
  const val BUFFER_SIZE = 1024 * 1024

  fun encryptFile(input: File, output: File, dek: ByteArray, iv: ByteArray = ByteArray(12).also(SecureRandom()::nextBytes)) {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
    output.parentFile?.mkdirs()
    BufferedOutputStream(FileOutputStream(output), BUFFER_SIZE).use { file ->
      file.write(iv)
      CipherOutputStream(file, cipher).use { encrypted ->
        BufferedInputStream(FileInputStream(input), BUFFER_SIZE).use { source -> source.copyTo(encrypted, BUFFER_SIZE) }
      }
    }
  }

  fun decryptFile(input: File, output: File, dek: ByteArray) {
    BufferedInputStream(FileInputStream(input), BUFFER_SIZE).use { source ->
      val iv = source.readNBytes(12)
      require(iv.size == 12) { ".bin の IV が無い" }
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
      output.parentFile?.mkdirs()
      BufferedOutputStream(FileOutputStream(output), BUFFER_SIZE).use { file ->
        javax.crypto.CipherInputStream(source, cipher).use { encrypted -> encrypted.copyTo(file, BUFFER_SIZE) }
      }
    }
  }

  fun sha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    BufferedInputStream(FileInputStream(file), BUFFER_SIZE).use { input ->
      val buf = ByteArray(BUFFER_SIZE)
      while (true) {
        val n = input.read(buf)
        if (n < 0) break
        if (n > 0) digest.update(buf, 0, n)
      }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
  }
}
