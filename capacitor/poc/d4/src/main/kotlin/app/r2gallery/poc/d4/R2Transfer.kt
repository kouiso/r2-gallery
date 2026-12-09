package app.r2gallery.poc.d4

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.nio.file.Files
import java.nio.file.StandardCopyOption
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
      require(a.size in 4..5) { "台帳の行が壊れている: $line" }
      val partNumber = a[0].toIntOrNull() ?: throw IllegalArgumentException("台帳の partNumber が壊れている: $line")
      val offset = a[1].toLongOrNull() ?: throw IllegalArgumentException("台帳の offset が壊れている: $line")
      val length = a[2].toIntOrNull() ?: throw IllegalArgumentException("台帳の length が壊れている: $line")
      val sha256 = a.getOrNull(4)?.ifBlank { null }
      require(sha256 == null || sha256.matches(Regex("[0-9a-f]{64}"))) { "台帳の sha256 が壊れている: $line" }
      partNumber to Part(partNumber, offset, length, a[3].ifBlank { null }, sha256)
    }
  }

  fun write(parts: Collection<Part>) {
    file.parentFile?.mkdirs()
    val body = parts.sortedBy { it.partNumber }.joinToString("\n") {
      "${it.partNumber}\t${it.offset}\t${it.length}\t${it.etag ?: ""}\t${it.sha256 ?: ""}"
    } + "\n"
    val tmp = File(file.parentFile, file.name + ".tmp")
    tmp.writeText(body)
    moveAtomically(tmp, file)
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

  fun pending(size: Long, source: File? = null): List<TransferLedger.Part> {
    val planned = plan(size).associateBy { it.partNumber }
    val done = ledger.read().filterValues { it.etag != null && it.sha256 != null }
    return planned.values.filter { p ->
      val d = done[p.partNumber]
      d == null || d.offset != p.offset || d.length != p.length || !shaMatches(source, p, d.sha256)
    }
  }

  private fun shaMatches(source: File?, part: TransferLedger.Part, recorded: String?): Boolean {
    if (source == null || recorded == null) return true
    return StreamingBin.sha256Part(source, part.offset, part.length) == recorded
  }

  fun markUploaded(part: TransferLedger.Part, sha256: String, etag: String) {
    require(sha256.matches(Regex("[0-9a-f]{64}"))) { "part digest の形が正しくない" }
    require(etag.isNotBlank()) { "etag が空" }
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
    output.parentFile?.mkdirs()
    val tmp = File(output.parentFile, output.name + ".tmp")
    tmp.delete()
    try {
      BufferedInputStream(FileInputStream(input), BUFFER_SIZE).use { source ->
        val iv = source.readNBytes(12)
        require(iv.size == 12) { ".bin の IV が無い" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(128, iv))
        BufferedOutputStream(FileOutputStream(tmp), BUFFER_SIZE).use { file ->
          val buf = ByteArray(BUFFER_SIZE)
          while (true) {
            val n = source.read(buf)
            if (n < 0) break
            if (n > 0) cipher.update(buf, 0, n)?.let { file.write(it) }
          }
          cipher.doFinal()?.let { file.write(it) }
        }
      }
      moveAtomically(tmp, output)
    } catch (e: Throwable) {
      tmp.delete()
      throw e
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
    return hex(digest.digest())
  }

  fun sha256Part(file: File, offset: Long, length: Int): String {
    val digest = MessageDigest.getInstance("SHA-256")
    java.io.RandomAccessFile(file, "r").use { input ->
      input.seek(offset)
      val buf = ByteArray(minOf(BUFFER_SIZE, length))
      var left = length
      while (left > 0) {
        val n = input.read(buf, 0, minOf(buf.size, left))
        if (n < 0) break
        if (n > 0) {
          digest.update(buf, 0, n)
          left -= n
        }
      }
    }
    return hex(digest.digest())
  }

  private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}

private fun moveAtomically(source: File, target: File) {
  try {
    Files.move(source.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
  } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
    Files.move(source.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
  }
}
