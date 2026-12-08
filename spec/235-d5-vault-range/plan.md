# D5 暗号化保存の表示と HEIC — 計画

1. Kotlin/JVM の `VaultRange` で GCM 全体復号と AES-CTR range 復号を実装する。
2. 固定 seed の乱数で 1,000 件以上の range を平文と突き合わせる。
3. 端の range、異常入力、改ざん、空平文を失敗系として固定する。
4. `readPlainRange` がファイル全体を読まないことを read byte 数で確認する。
5. D2 移行 PoC と共存するように Capacitor 骨組みへ統合し、base 枝との競合を解消する。
6. 実機では HTTP 配信口・Service Worker 代替・HEIC・平文残留・GCM 認証担保を確認する。
