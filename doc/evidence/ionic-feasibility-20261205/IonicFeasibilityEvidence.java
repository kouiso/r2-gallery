import javax.crypto.Cipher;
import javax.crypto.CipherInputStream;
import javax.crypto.CipherOutputStream;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.OAEPParameterSpec;
import javax.crypto.spec.PSource;
import javax.crypto.spec.SecretKeySpec;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.security.spec.MGF1ParameterSpec;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Random;

public final class IonicFeasibilityEvidence {
  private static final int BUFFER_SIZE = 1024 * 1024;
  private static final long STREAM_BYTES = 300L * 1024 * 1024;

  public static void main(String[] args) throws Exception {
    Path outDir = args.length > 0 ? Path.of(args[0]) : Path.of(".");
    Files.createDirectories(outDir);
    Map<String, Object> secureStorage = secureStorageEvidence();
    Map<String, Object> offlineCrypto = offlineCryptoEvidence(outDir);
    String json = toJson(Map.of(
        "secureStorage", secureStorage,
        "offlineCrypto", offlineCrypto));
    Files.writeString(outDir.resolve("results.json"), json + "\n");
    System.out.println(json);
  }

  private static Map<String, Object> secureStorageEvidence() throws Exception {
    KeyPairGenerator pairGen = KeyPairGenerator.getInstance("RSA");
    pairGen.initialize(2048);
    KeyPair pair = pairGen.generateKeyPair();
    byte[] aesBytes = new byte[16];
    new SecureRandom().nextBytes(aesBytes);
    SecretKeySpec aes = new SecretKeySpec(aesBytes, "AES");

    OAEPParameterSpec goodOaep = new OAEPParameterSpec(
        "SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT);
    Cipher wrapCipher = Cipher.getInstance("RSA/ECB/OAEPPadding");
    wrapCipher.init(Cipher.WRAP_MODE, pair.getPublic(), goodOaep);
    byte[] wrapped = wrapCipher.wrap(aes);
    Cipher unwrapCipher = Cipher.getInstance("RSA/ECB/OAEPPadding");
    unwrapCipher.init(Cipher.UNWRAP_MODE, pair.getPrivate(), goodOaep);
    SecretKey unwrapped = (SecretKey) unwrapCipher.unwrap(wrapped, "AES", Cipher.SECRET_KEY);

    boolean sha1RoundTrip = MessageDigest.isEqual(aesBytes, unwrapped.getEncoded());
    boolean sha256Rejected = false;
    String sha256Failure = "";
    try {
      OAEPParameterSpec wrongOaep = new OAEPParameterSpec(
          "SHA-256", "MGF1", MGF1ParameterSpec.SHA256, PSource.PSpecified.DEFAULT);
      Cipher wrongCipher = Cipher.getInstance("RSA/ECB/OAEPPadding");
      wrongCipher.init(Cipher.UNWRAP_MODE, pair.getPrivate(), wrongOaep);
      wrongCipher.unwrap(wrapped, "AES", Cipher.SECRET_KEY);
    } catch (Exception e) {
      sha256Rejected = true;
      sha256Failure = e.getClass().getSimpleName();
    }

    Map<String, String> keys = new LinkedHashMap<>();
    keys.put("r2g.endpoint", "https://example.worker.dev");
    keys.put("r2g.token", "token-0123456789abcdef");
    keys.put("r2g.pin.hash", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
    keys.put("r2g.pin.salt", "c2FsdC0xMjM0NTY3ODk=");
    keys.put("r2g.deviceLock", "true");
    keys.put("r2g.offline.dek", Base64.getEncoder().encodeToString(new byte[] {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32}));
    keys.put("r2g.offline.manifest", "{\"entries\":[{\"sha256\":\"abc\",\"bytes\":123}]}");
    keys.put("r2g.transferQueue", "[{\"id\":\"up-1\",\"state\":\"paused\"}]");

    int roundTripped = 0;
    List<String> lengths = new ArrayList<>();
    for (Map.Entry<String, String> entry : keys.entrySet()) {
      byte[] iv = new byte[12];
      new SecureRandom().nextBytes(iv);
      Cipher gcm = Cipher.getInstance("AES/GCM/NoPadding");
      gcm.init(Cipher.ENCRYPT_MODE, aes, new GCMParameterSpec(128, iv));
      byte[] payload = gcm.doFinal(entry.getValue().getBytes("UTF-8"));
      byte[] stored = new byte[iv.length + payload.length];
      System.arraycopy(iv, 0, stored, 0, iv.length);
      System.arraycopy(payload, 0, stored, iv.length, payload.length);
      String encoded = Base64.getEncoder().encodeToString(stored);
      lengths.add(entry.getKey() + "=" + encoded.length());

      byte[] decoded = Base64.getDecoder().decode(encoded);
      byte[] readIv = new byte[12];
      byte[] readPayload = new byte[decoded.length - 12];
      System.arraycopy(decoded, 0, readIv, 0, 12);
      System.arraycopy(decoded, 12, readPayload, 0, readPayload.length);
      Cipher reader = Cipher.getInstance("AES/GCM/NoPadding");
      reader.init(Cipher.DECRYPT_MODE, aes, new GCMParameterSpec(128, readIv));
      String plain = new String(reader.doFinal(readPayload), "UTF-8");
      if (plain.equals(entry.getValue())) roundTripped++;
    }

    Map<String, Object> out = new LinkedHashMap<>();
    out.put("keyCount", keys.size());
    out.put("roundTripped", roundTripped);
    out.put("oaepSha256Mgf1Sha1RoundTrip", sha1RoundTrip);
    out.put("oaepSha256Mgf1Sha256Rejected", sha256Rejected);
    out.put("mgf1Sha256Failure", sha256Failure);
    out.put("storedValueShape", "base64(iv12|ciphertext|gcmTag16)");
    out.put("encodedLengths", lengths);
    return out;
  }

  private static Map<String, Object> offlineCryptoEvidence(Path outDir) throws Exception {
    Path bin = outDir.resolve("stream-fixture.bin");
    byte[] key = new byte[32];
    byte[] nonce = new byte[12];
    for (int i = 0; i < key.length; i++) key[i] = (byte) (i * 17 + 3);
    for (int i = 0; i < nonce.length; i++) nonce[i] = (byte) (i * 29 + 7);

    MessageDigest plainDigest = MessageDigest.getInstance("SHA-256");
    long encryptStarted = System.nanoTime();
    encryptStreaming(bin, key, nonce, plainDigest);
    double encryptSeconds = (System.nanoTime() - encryptStarted) / 1_000_000_000.0;
    String plainSha = hex(plainDigest.digest());
    long fileBytes = Files.size(bin);
    boolean shape = fileBytes == STREAM_BYTES + 12 + 16;

    long rangeStarted = System.nanoTime();
    RangeResult ranges = verifyRanges(bin, key, nonce);
    double rangeSeconds = (System.nanoTime() - rangeStarted) / 1_000_000_000.0;

    long wholeStarted = System.nanoTime();
    String wholeSha = decryptWholeCtrSha256(bin, key, nonce);
    double wholeSeconds = (System.nanoTime() - wholeStarted) / 1_000_000_000.0;

    Files.deleteIfExists(bin);
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("plainBytes", STREAM_BYTES);
    out.put("storedBytes", fileBytes);
    out.put("storedShapeIvCipherTag", shape);
    out.put("plainSha256", plainSha);
    out.put("wholeCtrDecryptSha256", wholeSha);
    out.put("wholeCtrDecryptMatches", plainSha.equals(wholeSha));
    out.put("rangeCount", ranges.count);
    out.put("rangeMatches", ranges.matches);
    out.put("rangeMaxFirstByteMicros", ranges.maxFirstByteMicros);
    out.put("heapMegabytesLimit", 24);
    out.put("encryptSeconds", round(encryptSeconds));
    out.put("rangeSeconds", round(rangeSeconds));
    out.put("wholeSeconds", round(wholeSeconds));
    return out;
  }

  private static void encryptStreaming(Path bin, byte[] key, byte[] nonce, MessageDigest plainDigest) throws Exception {
    Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
    cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
    try (OutputStream file = new BufferedOutputStream(Files.newOutputStream(bin), BUFFER_SIZE)) {
      file.write(nonce);
      try (OutputStream encrypted = new CipherOutputStream(file, cipher)) {
        byte[] buffer = new byte[BUFFER_SIZE];
        long written = 0;
        while (written < STREAM_BYTES) {
          int n = (int) Math.min(buffer.length, STREAM_BYTES - written);
          fillDeterministic(buffer, n, written);
          plainDigest.update(buffer, 0, n);
          encrypted.write(buffer, 0, n);
          written += n;
        }
      }
    }
  }

  private static void fillDeterministic(byte[] buffer, int length, long absolutePosition) {
    for (int i = 0; i < length; i++) {
      long p = absolutePosition + i;
      buffer[i] = (byte) ((p * 31 + (p >>> 7) + (p >>> 13) + 19) & 0xff);
    }
  }

  private static byte deterministicByte(long p) {
    return (byte) ((p * 31 + (p >>> 7) + (p >>> 13) + 19) & 0xff);
  }

  private static final class RangeResult {
    int count;
    int matches;
    long maxFirstByteMicros;
  }

  private static RangeResult verifyRanges(Path bin, byte[] key, byte[] nonce) throws Exception {
    RangeResult result = new RangeResult();
    Random random = new Random(20261205);
    List<long[]> cases = new ArrayList<>();
    cases.add(new long[] {0, 1});
    cases.add(new long[] {0, 16});
    cases.add(new long[] {1, 4096});
    cases.add(new long[] {15, 4096});
    cases.add(new long[] {16, 4096});
    cases.add(new long[] {STREAM_BYTES - 4096, 4096});
    cases.add(new long[] {STREAM_BYTES - 1, 1});
    while (cases.size() < 1010) {
      long length = 1 + random.nextInt(4096);
      long start = random.nextInt((int) (STREAM_BYTES - length));
      cases.add(new long[] {start, length});
    }
    try (RandomAccessFile file = new RandomAccessFile(bin.toFile(), "r")) {
      for (long[] c : cases) {
        long started = System.nanoTime();
        byte[] plain = decryptCtrRange(file, key, nonce, c[0], (int) c[1]);
        long micros = (System.nanoTime() - started) / 1000;
        result.maxFirstByteMicros = Math.max(result.maxFirstByteMicros, micros);
        boolean ok = true;
        for (int i = 0; i < plain.length; i++) {
          if (plain[i] != deterministicByte(c[0] + i)) {
            ok = false;
            break;
          }
        }
        result.count++;
        if (ok) result.matches++;
      }
    }
    return result;
  }

  private static byte[] decryptCtrRange(RandomAccessFile file, byte[] key, byte[] nonce, long start, int length) throws Exception {
    long aligned = start - start % 16;
    int prefix = (int) (start - aligned);
    int total = prefix + length;
    int padded = (total + 15) / 16 * 16;
    byte[] input = new byte[padded];
    file.seek(12 + aligned);
    file.readFully(input);
    byte[] counter = new byte[16];
    System.arraycopy(nonce, 0, counter, 0, 12);
    writeBe32(counter, 12, 2 + aligned / 16);
    Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
    cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(counter));
    byte[] decoded = cipher.doFinal(input);
    byte[] out = new byte[length];
    System.arraycopy(decoded, prefix, out, 0, length);
    return out;
  }

  private static String decryptWholeCtrSha256(Path bin, byte[] key, byte[] nonce) throws Exception {
    byte[] counter = new byte[16];
    System.arraycopy(nonce, 0, counter, 0, 12);
    writeBe32(counter, 12, 2);
    Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
    cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(counter));
    MessageDigest digest = MessageDigest.getInstance("SHA-256");
    long remaining = STREAM_BYTES;
    byte[] input = new byte[BUFFER_SIZE];
    try (RandomAccessFile file = new RandomAccessFile(bin.toFile(), "r")) {
      file.seek(12);
      while (remaining > 0) {
        int n = (int) Math.min(input.length, remaining);
        file.readFully(input, 0, n);
        byte[] decoded = cipher.update(input, 0, n);
        if (decoded != null) digest.update(decoded);
        remaining -= n;
      }
      byte[] tail = cipher.doFinal();
      if (tail != null) digest.update(tail);
    }
    return hex(digest.digest());
  }

  private static void writeBe32(byte[] bytes, int offset, long value) {
    bytes[offset] = (byte) (value >>> 24);
    bytes[offset + 1] = (byte) (value >>> 16);
    bytes[offset + 2] = (byte) (value >>> 8);
    bytes[offset + 3] = (byte) value;
  }

  private static String hex(byte[] bytes) {
    StringBuilder out = new StringBuilder(bytes.length * 2);
    for (byte b : bytes) out.append(String.format("%02x", b));
    return out.toString();
  }

  private static double round(double value) {
    return Math.round(value * 1000.0) / 1000.0;
  }

  private static String toJson(Map<String, Object> map) {
    StringBuilder out = new StringBuilder();
    writeJson(out, map, 0);
    return out.toString();
  }

  @SuppressWarnings("unchecked")
  private static void writeJson(StringBuilder out, Object value, int indent) {
    if (value instanceof Map) {
      out.append("{");
      boolean first = true;
      for (Map.Entry<String, Object> entry : ((Map<String, Object>) value).entrySet()) {
        if (!first) out.append(",");
        first = false;
        out.append("\n").append("  ".repeat(indent + 1)).append(quote(entry.getKey())).append(": ");
        writeJson(out, entry.getValue(), indent + 1);
      }
      out.append("\n").append("  ".repeat(indent)).append("}");
    } else if (value instanceof List) {
      out.append("[");
      boolean first = true;
      for (Object item : (List<Object>) value) {
        if (!first) out.append(",");
        first = false;
        out.append(" ");
        writeJson(out, item, indent + 1);
      }
      out.append(" ]");
    } else if (value instanceof String) {
      out.append(quote((String) value));
    } else if (value instanceof Boolean || value instanceof Number) {
      out.append(value);
    } else {
      out.append(quote(String.valueOf(value)));
    }
  }

  private static String quote(String s) {
    return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
  }
}
