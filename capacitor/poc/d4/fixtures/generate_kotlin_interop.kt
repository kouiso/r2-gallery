import java.io.File
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

fun main(args: Array<String>) {
  val outDir = File(args.getOrElse(0) { "build/interop" }).apply { mkdirs() }
  val plain = ByteArray(8193) { (it * 19).toByte() }
  val key = ByteArray(32) { it.toByte() }
  val iv = ByteArray(12) { (it * 7 + 2).toByte() }
  val cipher = Cipher.getInstance("AES/GCM/NoPadding")
  cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))

  File(outDir, "plain.bin").writeBytes(plain)
  File(outDir, "kotlin.bin").writeBytes(iv + cipher.doFinal(plain))
  println("KOTLIN-INTEROP wrotePlain=true wroteKotlinBin=true")
}
