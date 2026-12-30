# Ionic React + Capacitor への置き換え設計（SSOT・能力境界版）

作成日: 2026-12-07。改訂日: 2026-12-21。対象: #230。子 SBI: #231（D1）〜#236（D6）。

この文書は、Flutter 版を Ionic React + Capacitor へ完全に置き換える時の設計の正とする。中心は、端末ごとの分岐を禁止事項として取り締まることではなく、画面と機能が端末を知る必要のない責務の分け方である。置き換える・やめるの決定はオーナーが行う。ここでの「確定」は端末なしで確かめられる範囲で、「見込み」「未確定」は実機確認が要る。

## 1. 決まった方針

1. 見た目は「r2-gallery デザイン」に合わせる。唯一の正は現行12画面の `doc/design/project/`（11/12 の写しと同じ内容）である。`doc/design/project/review/` と `doc/design/project/redesign/` は見た目の正にしない。
2. Flutter 版の今の利用者機能は全部そのまま作り、完全に置き換える。新機能はその上に足す。機能の対応は `doc/feature-parity.md` を正とし、置き換えが決まるまでの Flutter 版への追加は1行ずつここへ足す。
3. ソースは1つ。Web 用の別 UI・別画面は作らない。端末の差は Capacitor plugin と adapter（Web の実装も持つ形）へ閉じ込め、画面と機能は同じ use case と同じ状態だけを見る。
4. 保存した動画は、平文をディスクに置かず `/_vault` で復号しながら流すことを目標にする。実機で WebView のキャッシュへ平文が残るなら、オーナーの判断へ戻す。
5. 見た目は色・余白・文字の大きさ・動きを揃える。ピクセル単位の一致までは求めない。
6. 流行りの形をなぞらない。App Router の形やファイルベースルーティングを設計の前提にも決め手にもしない。どの機能も同じ手順で同じ層へ置く、地に足の着いた作りにする。
7. Ionic の見た目の型（mode）はアプリ全体で1つに固定する。端末や実行環境ごとに Ionic へ見た目を選ばせない。
8. 「使えるか」の判定は features が1回だけ行う。画面は features が返す `使える`・`使えない`・`準備中` を表示するだけで、capability・権限・移行状態を画面側で組み合わせ直さない。

## 2. 合否の基準（設計レビュー）

一番の狙いは、画面と機能が端末名を知らなくても、利用者操作と状態を全部表せる構造にすること。

**合格条件: 画面と機能のコードに端末ごとの分岐が要らない作りになっていること。**

これは文字列の有無を数える検査ではなく、設計レビューで見る構造の条件である。合格している状態では次が成り立つ。

- 画面は feature の use case を呼び、feature が返した状態を表示する。画面は port・plugin・adapter・OS 名を知らない。
- feature は「Android だから」「iOS だから」「Web だから」ではなく、port が返す能力・状態・正規化した失敗をもとに、利用者に見せる状態を1か所で決める。
- adapter は端末差・ブラウザ差・plugin 差を吸収し、内側へは能力と正規化した結果だけを返す。
- Ionic の mode はアプリ全体で固定されているため、見た目の部品が端末ごとに別系統へ分かれない。
- 画面や機能に端末分岐が欲しくなった時は、例外的に書く場所を探すのではなく、port・adapter・feature の状態設計が足りない印として設計を直す。

## 3. 層の分け方と責務

```mermaid
flowchart TB
  subgraph inner[内側: 端末を知らない唯一の正]
    Design[design system\ntokens / components / motion]
    Screens[screens\n画面の配置と操作の受け口]
    Copy[content\n画面の文言・トンマナ]
    Features[features\n利用者の操作単位のuse case]
    Domain[domain\nmedia / album / transfer / lock の規則]
    Ports[platform/ports\n必要な能力のinterface]
  end

  subgraph outer[外側: 端末差を吸収する]
    AppShell[app shell\nrouting / composition root]
    Adapters[platform/adapters\nCapacitor plugin / Web implementation]
    Native[capacitor/android / ios\nKotlin / Swift]
    Browser[browser APIs\nService Worker / IndexedDB / media]
  end

  Screens --> Features
  Screens --> Design
  Screens --> Copy
  Features --> Domain
  Features --> Ports
  AppShell --> Screens
  AppShell --> Adapters
  Adapters --> Native
  Adapters --> Browser
  Adapters -. implements .-> Ports
```

### 3.1 domain

持つもの:

- メディア、アルバム、転送、オフライン保存、ロックの型と不変条件
- 日付表示、サイズ、状態遷移、重複判定などの純粋な規則

外へ置くもの:

- React、DOM、Capacitor、Worker API、ファイルシステム、OS 名
- 画面文言や見た目

### 3.2 features（use case）

持つもの:

- 「選択した項目をアルバムへ入れる」「オフライン保存へ送る」「ロックを解除する」「動画を再生する」といった利用者の操作単位
- 状態遷移、エラーの意味づけ、複数 port の順序付け
- port の capability・初期状態・正規化した失敗を読み、利用者へ返す `使える`・`使えない`・`準備中` の判定

外へ置くもの:

- React component、CSS、DOM
- Capacitor plugin 名、Kotlin/Swift のクラス名、OS 名
- HTTP の細かい実装（転送 port の内側へ隠す）

### 3.3 screens

持つもの:

- 画面の構造、配置、操作の受け口、画面内の一時状態
- feature が返した状態の表示

外へ置くもの:

- 端末・OS・ブラウザの判定
- Capacitor / plugin / adapter の import
- 色・余白・文字サイズのリテラル
- 業務規則そのもの

### 3.4 design system / content

`design system` は次を1か所に持つ。

- 色、余白、角丸、文字サイズ、行間、影、アイコン寸法、動きの時間と easing
- 12画面で共通の部品（グリッドのセル、選択バー、シート、タブ、操作ボタン）

`content` は次を1か所に持つ。

- 画面タイトル、ボタン名、空状態、エラー、確認文言
- 敬語・常体、句点、助詞の揺れを決める文言の型

これにより、画面ごとに色や文言が散らばらない。基本機能は features に1つだけ置き、Android/iOS/Web ごとの複製は作らない。

### 3.5 platform/ports

持つもの:

- TypeScript の interface、入力型、結果型、能力フラグ、正規化したエラー型

外へ置くもの:

- 実装
- プラットフォーム名を返して呼び出し側へ判断させる値

port は「端末は何か」ではなく「アプリが必要とする能力は何か」を表す。例えば `platform: 'android'` は返さず、`supportsPersistentUris`、`supportsBackgroundTransfer`、`supportsVaultRange` のような能力を返す。

### 3.6 platform/adapters と app shell

持つもの:

- Capacitor plugin への接続、Web fallback、Kotlin/Swift 実装への橋渡し
- 型や単位の正規化、プラットフォーム固有エラーの正規化
- plugin が使えない時の `unavailable` / capability の返し方

外へ置くもの:

- 画面文言、画面レイアウト、業務規則
- 利用者操作の順序付け

`app shell` は route と composition root だけを持つ。`main.tsx` に画面や plugin を直接書かない。

## 4. 依存の向き

依存は外側から内側へだけ進める。こうすると、内側の設計は端末の存在を前提にせず済み、adapter だけを差し替えて実行環境へ合わせられる。

```mermaid
flowchart LR
  Adapters[platform/adapters] --> Ports[platform/ports]
  AppShell[app shell/composition root] --> Adapters
  AppShell --> Screens
  Screens --> Features
  Screens --> Design[design system]
  Screens --> Content[content/copy]
  Features --> Domain
  Features --> Ports
```

守る形:

- domain / features / screens / design / content は `platform/ports` か自分より内側だけを知る。
- `platform/adapters` は port を実装し、composition root から注入される。
- adapter は画面や feature を import せず、イベントと結果を port の型で返す。
- feature 同士は循環させない。

port の所有は内側にある。adapter が port を実装する形なので、内側は外側を知らない。

### 4.1 adapter の選び方

adapter の選択に OS 名の手書き分岐を使わない。選び方は2つに絞る。

1. **plugin registration に任せる**: Capacitor plugin を使う adapter は、plugin registration に Web 実装を一緒に登録する。native と Web の切り替えは Capacitor/plugin registration が行い、アプリ側で `if (platform === ...)` を書かない。
2. **capability で選ぶ**: D1 の道A/道Bのように同じ port を満たす実装が複数ある時だけ、composition root が capability・実験設定・起動時のprobeを1回読んで1つを注入する。選択の根拠は OS 名ではなく「必要な能力を満たすか」である。勝者が決まった後は負けた実装を残し続けない。

composition root は選択結果を feature へ注入する。画面と feature は、どの実装が選ばれたかを知らない。ここでの probe は実装選択だけに使い、利用者へ見せる `使える`・`使えない`・`準備中` の判定は5節どおり feature が行う。

## 5. 「使えるか」の判定は features が1回だけ行う

「使えるか」の判定は、画面やボタンごとに繰り返さない。feature ごとに1つの availability resolver を持ち、そこだけが port の capability・権限状態・移行状態・domain の状態を組み合わせる。composition root は port の実装を feature へ注入し、画面は feature の状態と操作だけを受け取る。

「1回だけ」は実行回数を1回に固定する意味ではない。権限の復帰や adapter の初期化完了で状態が変わってよいが、判定ロジックの置き場所は feature ごとに1つだけという意味である。

```ts
type FeatureAvailability =
  | { status: "preparing"; reason?: AvailabilityPreparingReason }
  | { status: "available"; capabilities?: FeatureCapabilities }
  | {
      status: "unavailable";
      reason: AvailabilityUnavailableReason;
      recovery?: AvailabilityRecovery;
    };
```

実際の型は feature ごとに必要な項目へ狭める。`FeatureCapabilities`・`AvailabilityPreparingReason`・`AvailabilityUnavailableReason`・`AvailabilityRecovery` も feature ごとの型・union として定義し、自由な文字列にはしない。画面へ返す意味は共通の3状態に寄せる。`reason` と `recovery` は表示文言そのものではなく、content へ写すための型付きの理由である。

- `準備中`: capability・権限・移行・初期化のどれかをまだ読んでいる。画面は待ちの表示だけを出す。
- `使える`: その feature の中心操作を始められる。PiP・バックグラウンド転送のような追加能力は個別の capability として返し、中心操作の可否と混ぜない。
- `使えない`: その feature の中心操作を始められない。これはアプリ全体や画面全体の死活ではなく、その操作の状態である。理由と次の一手（再試行、接続し直す、権限を開く等）を feature が決め、文言は content から引く。

画面が直接 `capabilities()` を呼んだり、複数の capability を画面で足し合わせたりすると、同じ機能でも画面ごとに結論がずれる。画面は `使える`・`使えない`・`準備中` と、feature が返した追加 capability の表示だけを行う。

### 5.1 D1〜D6 の状態例

| 対象                    | `準備中` の例                                                                               | `使える` の例                                                                                           | `使えない` の例                                                                                                      |
| ----------------------- | ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| D1 再生                 | player adapter の初期化中。再生位置の復元中。映像・音声の codec と再生経路を調べている      | 選択した動画を開いて再生を始められる。PiP・バックグラウンド音声・保護面は追加 capability として別に返る | どの再生 adapter もその媒体を開けない。必要な復号経路または codec が無い                                             |
| D2 秘密の置き場と移行   | 既存端末の鍵の有無を確認中。旧形式からの移行中。secure store の初期化中                     | secure store を読み書きでき、移行が完了または不要                                                       | secure store を使えない。移行に失敗して接続情報や PIN を安全に再現できない                                           |
| D3 取り込みブラウザ     | 取り込みページを開く browser session を準備中。URL・戻る履歴・画面保護の状態を復元中        | 取り込み元ページを開き、検出イベントと戻る操作を受けられる                                              | ページを開ける browser implementation が無い。ロック中に必要な画面保護を提供できない                                 |
| D4 転送                 | 転送台帳を読み込み中。中断した job を再開できるか確認中。通知・長時間実行の許可状態を確認中 | enqueue・cancel・resume を受け付けられる。裏で続けられるかは追加 capability として返る                  | job を保存できない。転送 engine が起動できない。必要なファイル読み取り権利を失ったまま再取得できない                 |
| D5 `/_vault`            | DEK の解除中。vault token の発行中。Range 応答と平文キャッシュの保護状態を確認中            | 復号つきの再生 URL を作れ、平文をファイルへ残さず返せる                                                 | Range 対応の vault implementation が無い。平文キャッシュが残ると分かった。DEK を使えない                             |
| D6 細かいネイティブ機能 | 生体認証の可否・回線状態・ファイル権利・画面保持など各小さい能力の初期値を読んでいる        | 必要な小さい能力ごとに使える物だけが有効になる。1つの能力が無くても D6 全体は止まらない                 | 生体認証なし、持続するファイル権利なし、画面保持なし等を capability ごとに返す。関係する操作だけを使えない状態にする |

D5 の `plaintextCacheRisk: 'unknown'` は、確認を続けている間は `準備中`、その環境では確認できないと分かった時点で `使えない` として扱う。平文キャッシュの有無が分からないまま `使える` に倒さない。

## 6. 境界と D1〜D6 の載せ方

### 6.1 D1: 再生（#231）

port: `VideoPlayerPort`

```ts
type VideoPlayerPort = {
  open(input: {
    mediaId: string;
    url: string;
    title: string;
    startPositionMs?: number;
  }): Promise<void>;
  play(): Promise<void>;
  pause(): Promise<void>;
  seekTo(positionMs: number): Promise<void>;
  close(): Promise<void>;
  observeState(listener: (state: VideoPlayerState) => void): Promise<RemoveListener>;
  capabilities(): Promise<{ backgroundAudio: boolean; pip: boolean; secureSurface: boolean }>;
};
```

画面は `<video>` か ExoPlayer かを知らない。道Aと道Bの選択は adapter / composition root の問題で、画面コードに残さない。実機で勝者を決めるまでは両方の adapter を外側に持ってよいが、feature からは同じ `VideoPlayerPort` で呼ぶ。`capabilities()` の解釈は feature が行い、画面は feature が返した再生可否と追加能力だけを表示する。

### 6.2 D2: 秘密の置き場と移行（#232）

ports: `SecretStorePort`, `LegacySecretMigrationPort`

```ts
type SecretStorePort = {
  get(key: SecretKey): Promise<string | null>;
  set(key: SecretKey, value: string): Promise<void>;
  remove(key: SecretKey): Promise<void>;
};

type LegacySecretMigrationPort = {
  inspect(): Promise<{ pendingKeys: SecretKey[]; completedKeys: SecretKey[] }>;
  migratePending(): Promise<{ migratedKeys: SecretKey[]; failedKeys: SecretKey[] }>;
};
```

`flutter_secure_storage` の形式変換、AndroidKeyStore、再試行台帳は adapter と Kotlin 側へ置く。feature は「移行が残っているか」「失敗したか」を1か所で判定し、画面へ `準備中`・`使える`・`使えない` を返す。

### 6.3 D3: 取り込みブラウザ（#233）

port: `ImportBrowserPort`

```ts
type ImportBrowserPort = {
  open(input: {
    url: string;
    presentation: ImportBrowserPresentation;
  }): Promise<ImportBrowserSession>;
  close(sessionId: string): Promise<void>;
  goBack(sessionId: string): Promise<boolean>;
  setProtected(sessionId: string, enabled: boolean): Promise<void>;
  observeEvents(listener: (event: ImportBrowserEvent) => void): Promise<RemoveListener>;
};
```

D3 は写真選択ではなく、取り込み元ページを開くブラウザである。検出した動画・画像の一覧、URL 欄、戻る、ロック中の画面保護、キーボード表示中の座標を port のイベントと入力に閉じ込める。Custom Tabs / WebView / browser fallback の差は adapter に置く。

### 6.4 D4: 転送（#234）

port: `TransferEnginePort`

```ts
type TransferEnginePort = {
  enqueue(input: TransferJobInput): Promise<TransferJobId>;
  cancel(jobId: TransferJobId): Promise<void>;
  resume(jobId: TransferJobId): Promise<void>;
  list(): Promise<TransferJobSummary[]>;
  observeProgress(listener: (event: TransferProgress) => void): Promise<RemoveListener>;
  capabilities(): Promise<{
    backgroundTransfer: boolean;
    persistentContentUris: boolean;
    foregroundService: boolean;
  }>;
};
```

multipart、part 台帳、暗号化しながらの書き込み、HLS 連結、サムネ作成、SHA-256、強制停止後の再開は port の内側。UIDT ではなく `dataSync` foreground service が本筋というのは現時点では **見込み** で、#234 の実機で決める。WorkManager だけでは大容量の連続転送を保証できない、という判断は変えない。

### 6.5 D5: `/_vault`（#235）

port: `VaultMediaPort`

```ts
type VaultMediaPort = {
  createUrl(input: { mediaId: string }): Promise<{ url: string; expiresAt?: string }>;
  release(input: { mediaId: string }): Promise<void>;
  inspectProtection(): Promise<{ plaintextCacheRisk: "unknown" | "none" | "found" }>;
};
```

画面は返された URL を普通に描画するだけで、暗号・Range・Service Worker・native interceptor を知らない。`/_vault/<token>` は adapter 側で token から `.bin` と DEK を解決し、Range ごとに復号して返す。平文ファイルは作らない。Web fallback は Service Worker + WebCrypto、Android は Capacitor の WebView 横取りまたは localhost 経路を候補にするが、どちらも adapter の内部。

### 6.6 D6: 細かいネイティブ機能（#236）

D6 は1つの大きな interface にまとめず、必要な能力ごとに小さい port へ分ける（Interface Segregation）。

- `ScreenProtectionPort`: FLAG_SECURE 相当の保護と最近使ったアプリの対策
- `BiometricAuthPort`: 生体認証または端末資格情報
- `FilePickerPort`: content://、持続する読み取り権利、大量選択
- `DeepLinkPort`: アプリ内で受けた URL の正規化と再開
- `NetworkStatusPort`: VALIDATED を含む回線状態
- `BrightnessVolumePort`: 明るさ・音量の読み書き
- `WakeLockPort`: 再生中だけ画面を保持
- `DeviceLifecyclePort`: 単調時計、終了理由、起動後の復帰情報

既存 plugin を使うか、Flutter 版の Kotlin を移すかは adapter ごとに決める。画面と feature は plugin 名を知らない。D6 全体を1つの `使える`・`使えない` に潰さず、能力ごとの状態を feature が利用者操作へ写す。

## 7. 見た目と文言の SSOT

見た目の正は `doc/design/project/` の現行12画面:

- `Main.dc.html`（写真）
- `Albums.dc.html`（アルバム）
- `Import.dc.html`（取り込み）
- `Settings.dc.html`（設定）
- `Lock.dc.html`（ロック）
- `Connect.dc.html`（接続）
- `Viewer.dc.html`（動画ビューア）
- `Logo.dc.html`（ロゴ）
- `PipBlocked.dc.html` / `PipPlayer.dc.html` / `PipWindow.dc.html`（小窓）
- `Background.dc.html`（バックグラウンド再生）

実装では、これらを次の形で1か所へ落とす。

```text
capacitor/src/design/tokens.css       # :root の色・余白・文字・動き。生成物として扱う
capacitor/src/design/motion.ts        # duration/easing の型付き参照
capacitor/src/design/components/      # 12画面に共通する部品
capacitor/src/content/screens/        # 画面ごとの文言。文言の意味・トーンをここで揃える
```

`doc/design/project/*.dc.html` が人間にとっての唯一の正で、`tokens.css` はその実行用の投影である。画面 component へ hex・px・duration・文言を直接書かない。`review/` と `redesign/` は参照しない。ピクセル完全一致は求めないが、同じ役割の値が複数の場所へ散らばることは認めない。

### 7.1 Ionic mode は `md` で固定する

Ionic React の初期化は `capacitor/src/main.tsx` で最初の render の前に1回だけ行い、mode を `md` で固定する。

```ts
setupIonicReact({ mode: "md" });
```

`main.tsx` は画面を持たない起動口なので、mode 設定はここに置く。router や adapter の注入は `src/app/` 側へ分ける。

`md` にする理由:

1. Ionic の `mode` はアプリ全体に使う platform styles を決める設定である。未指定だと iOS 系と Material 系の見た目が実行環境に応じて分かれ、同じ画面の検証と token 設計が二重になる。
2. 現在配っているクライアントは Android/FAD が中心で、現行 Flutter 版も `MaterialApp` 系の見た目である。`md` は現行の操作感に近い。
3. r2-gallery は OS 標準の見た目をなぞるアプリではなく、`doc/design/project/` を唯一の正とするアプリである。1つの mode に固定すると、Android・Web・開発用 iOS で同じ部品の形へ同じ token を適用できる。
4. 将来 iOS 配布を考えても、mode 固定は端末分岐ではない。アプリの見た目を1つにする初期設定であり、画面ごと・端末ごとの条件分岐を増やさない。

mode を変える時はデザインの決定として `main.tsx` の1か所と design tokens を見直す。個別 component で `mode` を指定して上書きする形は取らない。

## 8. フォルダ構成

```text
capacitor/src/
  main.tsx                      # setupIonicReact({ mode: 'md' }) と root render だけ
  app/
    App.tsx
    routes.tsx
    platform-runtime.ts          # adapter の生成・注入だけ
  design/
    tokens.css
    motion.ts
    components/
  content/
    screens/
  domain/
    media.ts
    album.ts
    transfer.ts
    lock.ts
  features/
    photos/
    albums/
    viewer/
    import-browser/
    offline/
    transfer/
    settings/
    lock/
  screens/
    photos/
    albums/
    viewer/
    import-browser/
    settings/
    lock/
    connect/
  platform/
    ports/
      video-player.ts
      secret-store.ts
      legacy-secret-migration.ts
      import-browser.ts
      transfer-engine.ts
      vault-media.ts
      device/                    # D6 の小さい port
    adapters/
      capacitor/
      web/
```

ルーティングは `app/routes.tsx` に集める。Ionic React の `IonRouterOutlet` を使うのは、App Router を真似るためではなく、Ionic 公式の React navigation が route とページ遷移・状態保持をその形で提供するからである。ルーティング方式自体は設計の決め手にしない。

## 9. 後で補助として足せる検査の候補

この節は設計の中心ではない。端末分岐を減らす仕組みは、3〜8節の責務分け・capability 指向・mode 固定で作る。CI・ESLint・dependency-cruiser への端末分岐検査は今回足さない。

実装が進み、同じ種類の逸脱が繰り返し出た時だけ、次を補助として足すかを別途決める。

- import の向きを見る dependency-cruiser
- inner zone への Capacitor import を知らせる ESLint 設定
- 生成物や例外的な書き方を見る軽いテキスト走査

これらは合否の主軸ではなく、設計どおりに分かれているかを知らせる補助線である。補助を入れる場合も、画面と機能が端末を知らない設計を先に保ち、検査は逸脱の早期発見に留める。

## 10. 試作 #255〜#258 への検査結果

検査は 2026-12-07 時点の draft head の `capacitor/src/**` を `git grep` で走査し、依存箇所は差分を目視した一回限りの監査である。CI・ESLint・dependency-cruiser には足していない。

| PR                  | 対象       | 端末分岐の検査                                                                                                                           | 設計への適合                                                                                                                                                                       | 直し方                                                                                                                                                                                                                                       |
| ------------------- | ---------- | ---------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| #255 D2秘密情報移行 | `03174c0d` | `capacitor/src/**` に `Capacitor.getPlatform`・`isNativePlatform`・`isPlatform()`・`navigator.userAgent`・platform 名分岐は見つからない  | Kotlin/JVM PoC は外側の材料として使えるが、TS 側に `SecretStorePort` / `LegacySecretMigrationPort` が無く、画面/機能へどう注入するかが未設計。`pocHome.tsx` に inline style がある | Kotlin/JVM は `platform/adapters` 配下の実装材料へ移す。TS 側は port を先に作り、feature からだけ呼ぶ。`pocHome` は最終画面の正にしない                                                                                                      |
| #256 D4転送エンジン | `740c41e6` | 同上の端末分岐パターンは見つからない                                                                                                     | Kotlin の multipart/ledger/暗号化は `TransferEnginePort` の内側に入る。TS 側に job model と port が無い。PoC home は設計対象外                                                     | `TransferJobInput/Progress/Summary` を domain/features 側へ定義し、Kotlin implementation を adapter へ置く。UI は feature が返す状態と progress event だけを使う                                                                             |
| #257 D5範囲復号     | `5edc8a92` | 同上の端末分岐パターンは見つからない                                                                                                     | 範囲復号アルゴリズムは `VaultMediaPort` の adapter に入る。URL 生成・token 寿命・平文キャッシュ検査の責務が未分離                                                                  | `VaultMediaPort` を先に作り、Range/GHASH/Service Worker/native interceptor の差を adapter 内に閉じ込める。画面は feature が返す再生可能状態と URL だけを使う                                                                                 |
| #258 D1動画再生経路 | `77d1b6af` | 端末分岐パターン自体は見つからないが、`capacitor/src/poc/videoPaths.tsx` が `@capacitor/core` の `registerPlugin` を直接 import している | 端末分岐0件の字面は満たしても、依存の向きに反する。`VideoPathB` が native plugin を直接知り、道A/道Bが画面に出ている。inline style と `#000` も tokens SSOT に反する               | `R2PlayerPlugin` 接続を `platform/adapters/capacitor/video-player.ts` へ移し、feature だけが `VideoPlayerPort` を使う。画面は feature が返す状態と操作を使う。道A/道Bの選択は composition root か adapter 内へ移す。色と寸法は tokens へ移す |

結論: 4件とも「端末分岐の字面」はほぼクリアだが、設計合格には足りない。特に #258 は feature 経由へ直す必要がある。#255〜#257 はアルゴリズム資産として残し、adapter の内側へ組み込む。

## 11. 新しい画面・端末機能を足す手順の型

### 11.1 新しい画面を足す時

1. `doc/design/project/` に画面の正を足す。`review/`・`redesign/` は正にしない。
2. 必要な文言を `src/content/screens/<screen>.ts` へ足す。文言を component へ直接書かない。
3. 必要な token が既存に無ければ、設計の正へ反映してから `design/tokens.css` の生成物を更新する。component へ hex/px を書かない。
4. 利用者操作を `features/<feature>/` の use case へ足す。必要な外部能力は既存 port で足りるか先に見る。
5. port が足りない時だけ `platform/ports` に小さい interface を足す。
6. adapter を `platform/adapters/capacitor` と `platform/adapters/web` に足す。Web で未対応なら capability と normalized error を返す。
7. `src/app/platform-runtime.ts` で adapter を feature へ注入する。
8. `src/screens/<screen>/` に component を作り、`app/routes.tsx` へ route を足す。
9. feature test は adapter を fake にして書く。画面 test は tokens/copy の有無ではなく利用者操作で書く。
10. feature の availability と依存の向きをレビューで確認する。補助検査を足すかは、逸脱が繰り返し出た時に別途決める。

### 11.2 新しい端末機能を足す時

1. まず「アプリが必要とする能力」を日本語で1行に書く。例:「バックグラウンドでも転送を続ける」。
2. その能力に必要な最小 port を作る。plugin の API をそのまま写さない。
3. 既存 plugin で capability が満たせるか、公式 docs と実装を確認する。
4. 満たせない部分は小さい自作 Capacitor plugin にする。plugin は1責務に限定する。
5. Web fallback を同じ interface で作る。できない場合は `unavailable` と capability を返す。
6. adapter 内でエラー・単位・権限状態を正規化する。
7. feature の availability resolver で capability の意味を1か所だけ解釈し、`使える`・`使えない`・`準備中` として返す。OS 名は渡さない。
8. 実機でしか決まらない項目は issue の「決まること」へ残し、設計上は `確定` と書かない。

## 12. D1〜D6 の現時点の結論

| 番号    | 論点                 | 端末なしの結論                                                                                                                                                                                                                                                          | 実機で残る確認                                                                                           |
| ------- | -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| D1 #231 | 動画再生             | 道A（`<video>`+media-session+可視性）と道B（透過 WebView 下の Media3 ExoPlayer）の両方を `VideoPlayerPort` の adapter として試作する。画面はどちらかを知らない。道Bが native 再生として本筋の見込みだが、bridge と画面合成が重い                                        | バックグラウンド、画面ロック、PiP、FLAG_SECURE、targetSdk 36、復帰時の再生位置                           |
| D2 #232 | 秘密情報の移行       | flutter_secure_storage 11.2.0 の形式は JVM で再現できる。RSA/ECB/OAEPPadding は SHA-256 + MGF1 SHA-1 で通り、MGF1 SHA-256 では落ちる。値は Base64(iv12・AES-128-GCM ciphertext・tag16)。8キーの往復は `doc/evidence/ionic-feasibility-20261205/results.json` で確認済み | AndroidKeyStore の実鍵で unwrap できるか、端末移行・初期化済み端末で落ちた時の復帰                       |
| D3 #233 | 取り込みブラウザ     | Custom Tabs/WebView/browser fallback の差を `ImportBrowserPort` に隠す。枠の矩形、URL 欄、戻る、ロック中の保護を port の入力/イベントとして固定する                                                                                                                     | 枠の矩形とブラウザ実位置、キーボード表示中、戻る、ロック中のスクショ/画面録画/最近使ったアプリ           |
| D4 #234 | 裏の転送             | multipart・台帳・暗号化の流し書きは Kotlin で実装可能。UIDT より `dataSync` foreground service が本筋というのは **見込み**。WorkManager だけでは大容量の連続転送を保証できない                                                                                          | 画面OFF、ネットワーク切替、OS に殺された後の再開、500MB級、バッテリー制限、FGS 6時間制限                 |
| D5 #235 | `/_vault`            | 既存 `.bin` は AES-256-GCM で先頭12byte IV・末尾16byte tag。GCM内部のCTR性質で範囲復号できる。1,010範囲一致と全体SHA一致を確認済み。Service Worker ではなく Kotlin/Capacitor の HTTP 口が本筋の見込みだが、両方を adapter の内側で比べる                                | WebView へ見せる時のメモリ、Range 要求の実パターン、平文キャッシュが残らないこと、500MB再生・シーク・PiP |
| D6 #236 | 細かいネイティブ機能 | FLAG_SECURE・生体認証・ファイル選択・ディープリンク・回線・明るさ/音量・画面保持・単調時計/終了理由を、小さい port ごとに分ける。既存 plugin が欠ける所は自作 plugin へ寄せる                                                                                           | Pixel/別メーカーでの recents thumbnail、生体認証の pause/resume、数千件選択、権利の持続、メーカー差      |

## 13. `.bin` と転送の互換

- `.bin`: AES-256-GCM。先頭12byte IV、続いて ciphertext、末尾16byte tag。DEK は `r2g.offline.dek`。
- 書き込みは平文をメモリへ載せず、小さい buffer で GCM streaming する。JVM 証拠では heap 24MB・300MiBで成功。
- 範囲復号は GCM 認証を通す前の CTR カウンタ操作。96bit nonce の内部カウンタは `nonce || be32(2 + blockIndex)`。完全性は全体を通常復号する時の GCM tag で別に担保する。
- `/_vault/<token>` は adapter が token から対象 `.bin` と DEK を解決し、Range ごとに復号して返す。平文ファイルは作らない。
- R2Transfer は multipart part 台帳を端末に持ち、part ごと再開する。暗号化アップロードは stream で part を作る。アプリ内台帳と Worker/R2 の UploadId を両方残す。

これらは domain/features へ露出しない。domain が知るのは「オフライン保存済み」「再生できる」「転送中」といった意味だけである。

## 14. 根拠

一次出典を優先し、採った形と採らなかった形を分ける。

### 14.1 採った形

| 根拠                                                                                                                                                                                 | URL                                                                                                                                                                 | 採った形                                                                        | 設計への効き方                                                                         |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| Capacitor Plugins 公式 docs。plugin が platform ごとに違う native API を包み、JavaScript へ consistent な API を出すと明記                                                           | https://capacitorjs.com/docs/plugins                                                                                                                                | port + adapter。D1〜D6 の OS 差を外側へ寄せる                                   | 画面/機能が共通1ソースになり、端末差は adapter に集まる                                |
| Creating Capacitor Plugins 公式 docs。plugin は小さい scope にし、unified experience across platforms を目指すと明記                                                                 | https://capacitorjs.com/docs/plugins/creating-plugins                                                                                                               | 大きな万能 plugin ではなく、D1/D4/D5/D6 ごとの小さい plugin/port                | SRP/ISP に合い、責務が分かれる。分岐が画面へ漏れない                                   |
| Web/PWA Plugin Guide。`EchoPlugin` interface を `EchoWeb extends WebPlugin implements EchoPlugin` が実装する形                                                                       | https://capacitorjs.com/docs/plugins/web                                                                                                                            | TypeScript interface を先に作り、Web fallback も同じ interface で実装する       | port の所有が内側にあり、依存逆転ができる。Web 用の別 UI を作らない                    |
| 公式 plugin repo `network/src/index.ts`。`registerPlugin<NetworkPlugin>('Network', { web: () => import('./web')... })`                                                               | https://github.com/ionic-team/capacitor-plugins/blob/main/network/src/index.ts                                                                                      | adapter ファイルで plugin registration と web fallback を1か所へ閉じ込める      | 呼び出し側は実装差を知らない。分岐が inner zone に出ない                               |
| 公式 plugin repo `network/src/definitions.ts` / `web.ts`。interface と Web 実装が分かれている                                                                                        | https://github.com/ionic-team/capacitor-plugins/blob/main/network/src/definitions.ts / https://github.com/ionic-team/capacitor-plugins/blob/main/network/src/web.ts | `platform/ports` と `platform/adapters/web` の分離                              | interface が安定し、adapter だけ交換できる                                             |
| 公式 plugin repo `preferences/src/web.ts`。Web 側は localStorage 実装だが interface は native と同じ                                                                                 | https://github.com/ionic-team/capacitor-plugins/blob/main/preferences/src/web.ts                                                                                    | Web fallback を「別アプリ」ではなく同じ契約の実装にする                         | 共通1か所が正になり、platform 分岐が減る                                               |
| 公式 plugin repo `device/src/web.ts`。UA 解析は adapter の内部にあり、利用側へ分岐を要求しない                                                                                       | https://github.com/ionic-team/capacitor-plugins/blob/main/device/src/web.ts                                                                                         | UA/OS 依存は adapter の内側だけに許す                                           | 合否基準の「inner zone では UA 分岐なし」を保てる                                      |
| Ionic React Navigation 公式 docs。`IonRouterOutlet` が route の container、transition、ページ状態保持を担う                                                                          | https://ionicframework.com/docs/react/navigation                                                                                                                    | `app/routes.tsx` + `IonRouterOutlet` の中央 route table                         | 画面遷移の基盤を app shell に閉じ込め、各画面へ分散させない。App Router の真似ではない |
| Ionic Theming / CSS Variables 公式 docs。Ionic component は CSS variables で customize できる                                                                                        | https://ionicframework.com/docs/theming/basics / https://ionicframework.com/docs/theming/css-variables                                                              | `design/tokens.css` を runtime token の1か所にする                              | 色・余白・文字・動きの SSOT を作れる                                                   |
| Ionic React package types。`setupIonicReact(config?)` を公開し、`IonicConfig.mode` は “which platform styles to use for the whole application” と定義                                | https://unpkg.com/@ionic/react@8.8.21/dist/types/components/index.d.ts / https://unpkg.com/@ionic/core@8.8.21/dist/types/utils/config.d.ts                          | `capacitor/src/main.tsx` で `setupIonicReact({ mode: 'md' })` を1回だけ呼ぶ     | 見た目の系統を1つに固定し、端末ごとの暗黙の差をなくす                                  |
| Josh Morony「Creating a Local Capacitor Plugin...」。third-party plugin に依存しすぎると更新/保守で詰まるため、必要な native capability は自分で小さく書けることが重要という実務経験 | https://www.joshmorony.com/creating-a-local-capacitor-plugin-to-access-native-functionality-ios-swift/                                                              | D1/D4/D5 のように既存 plugin では要件を満たさない所は自作の小さい plugin にする | 既存 plugin の API へ画面を引きずられず、必要な能力の port を保てる                    |
| Devdactic「How to Build Your Own Capacitor Plugin for Ionic」。iOS/Android/web fallback を持つ自作 plugin の作り方を実務手順で説明                                                   | https://devdactic.com/build-capacitor-plugin                                                                                                                        | custom plugin に web fallback を付ける前提を確認                                | Web 用の別画面ではなく、同じ interface の別実装にできる                                |

### 14.2 採らなかった形

| 形                                                                          | 採らない理由                                                                                                                       |
| --------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Next.js App Router のフォルダ形やファイルベースルーティングを前提にする     | 磯貝さんの方針どおり、例えにすぎない。設計の決め手は SSOT・外側の層・責務分離で、ルーティングの見た目ではない                      |
| 画面 component から直接 `registerPlugin` する                               | #258 の PoC がこの形。端末実装が画面へ漏れ、D1 の道A/B差し替えで画面を壊す。adapter へ移す                                         |
| Web と native で画面を分ける                                                | ソースが2つになり、デザイン・文言・基本機能の SSOT が壊れる                                                                        |
| OS 名で capability を推測する                                               | Android でもメーカー・権限・WebView・ブラウザで差が出る。`supportsX` を adapter が返す形にする                                     |
| 大きな万能ネイティブ plugin に全機能を入れる                                | 責務が混ざり、D6 の小さい機能まで変更影響が広がる。小さい port/plugin に分ける                                                     |
| `@capgo/capacitor-uploader` / `capacitor-downloader` をそのまま本実装にする | #234 の調査どおり multipart の etag、Range 再開、台帳、暗号化、Worker API 互換が足りない。参考にはするが port の内側の材料に留める |
| Service Worker だけで `/_vault` を確定にする                                | #235 の調査どおり有力だが、WebView の Range/ReadableStream/キャッシュ残存は実機確認が要る。adapter の候補に留める                  |

## 15. まだ実機またはオーナー判断が要る物

- D1 の勝者。実機でしか決まらない。
- D4 の FGS/UIDT 選択。`dataSync` foreground service は見込みで、確定ではない。
- AndroidKeyStore の実鍵での unwrap。
- D3 の枠の位置、戻る、ロック中の画面保護。
- D5 の WebView キャッシュに平文が残らないか。
- D6 のメーカー差、権限の実挙動。
- 置き換え後に `doc/feature-parity.md` の全行を新実装で確認する段取り。

## 16. 直近の進め方

- `capacitor/` の試作は、この設計がレビューを通るまで止める。
- Pixel 7 Pro の実機確認も、この設計がレビューを通るまで止める。
- 次の実装ではまず `platform/ports`、feature の availability、folder と composition root の骨格を作り、その後に D1〜D6 の adapter を移す。
- D3/D6 の試作を始める時も、この文書の手順の型に従う。
