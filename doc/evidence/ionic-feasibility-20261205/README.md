# Ionic/Capacitor 根拠試験（2026-12-05）

`IonicFeasibilityEvidence.java` を `run.sh` で流す。JVM 上で flutter_secure_storage 11.2.0 の読み替え、AES-CTR 範囲復号、heap 24MB での 300MiB streaming 暗号化を確かめる。結果は `results.json`。

要点: 8キー往復 8/8。OAEP SHA-256+MGF1 SHA-1 は通り、MGF1 SHA-256 は InvalidKeyException。`.bin` は plain 314,572,800 byte に対し 314,572,828 byte（+12 byte IV・+16 byte tag）。1,010/1,010 range が一致し、AES-CTR 全体復号 SHA-256 が一致。
