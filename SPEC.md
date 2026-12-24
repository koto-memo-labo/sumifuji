# 仕様書（SPEC.md）

## 1. プロジェクト概要
macOS（macOS 14.0 以降）専用の完全ローカル・無通信・文脈認識型日本語 IME。
将来的な GitHub（OSS）公開を前提に、プライバシーを厳格に守りながら Apple Silicon 上で高速・高精度な文脈変換を実現することを目標とする。

### 開発ロードマップ
- **Phase 1（完了）**: 毎日使える最小の IME の器＋Google 日本語入力風の Shift 一時英数入力＋`F6`〜`F10` / `Ctrl+J/K/L` 種別変換＋ブラウザ（Chrome / Gemini 等）向け文脈コレクターと計測 CLI の実装・実機検証。
- **Phase 2（完了）**: 軽量ルールベース文脈リランカー（`ContextRerankingConverter`）＋ `AzooKeyKanaKanjiConverter` の Zenzai バックエンド（ローカル GGUF / Metal GPU）による Hybrid 変換統合、非同期プリウォーム＆自動昇格（`WarmupPromotingConverter`）、固定証明書署名・`ZenzBackend.framework` 同梱・インプレース配置ワークフローの実装・実機検証。
- **次のステップ（Phase 2 運用改善）**: 実機（Apple M4 等）での普段使いを通じた誤変換パターン収集とリランカー重み／変換パラメータの調整、必要に応じたモデル比較（`zenz-v3.1-small` / `zenz-v3.2` 等）や設定・UI 拡張の検討。
- **Phase 3（将来検討）**: ローカル完結のパーソナライズ学習や、変換特化モデルのファインチューニング／最適化の検討。

---

## 2. 機能仕様（Phase 1〜2 実装済み）

### 2.1 入力方式
- **ローマ字入力**をベースとする（`RomajiTable` / `RomajiBuffer`）。
- **英数シームレス入力（Google 日本語入力準拠）**:
  - かな未確定の途中（または未入力状態）で `Shift + 英字` を押下した場合、**未確定文字列を確定せずそのまま繋げた状態で「一時英数モード」へ移行**する（例：`きょうは` → `Shift + G` → `きょうはG` → `itHub` → `きょうはGitHub`）。
  - `Shift + 記号`（`!`, `(`, `?` などアルファベット以外）は一時英数モードへ移行せず、通常の記号入力として扱う。
  - **一時英数モードからかな入力へ戻るトリガー**:
    - `Space` で変換を開始したとき
    - `Enter` で確定したとき
    - `Backspace` で英字部分をすべて消し切ったとき
- 生ローマ字の保持（`CompositionEntry`）：かな区間ごとに元ローマ字を同期保持し、`Backspace` 削除や `F9` / `F10` 英数変換時の復元整合性を保つ。

### 2.2 変換スタイル・キーバインド
- **スペースキー変換のみ**（ライブ変換は行わない）。
- 実装済みキーバインド（`KeyEventMapper` / `InputStateMachine`）：
  - `Space`: 変換開始／次候補へ移動
  - `Shift + Space` / `↑` / `↓`: 前後候補へ移動
  - `Enter`: 確定（未確定または選択中の候補を確定）
  - `Esc`: 変換中ならひらがな未確定へ戻す／未確定中なら全消去
  - `Backspace`: 1 文字削除（変換中なら変換をキャンセルして末尾削除）
  - `F6`〜`F10`（または `Ctrl + J / K / L`）: `CharacterTransformer` によるひらがな・全角カタカナ・半角カタカナ・全角英数・半角英数への種別変換
- `Cmd` / `Ctrl` / `Option` を含む OS・ブラウザ側のショートカットは、未確定文字列がない状態（または IME が処理しないキー）では確実にアプリ側へパススルーする。

### 2.3 状態遷移（ステートマシン）
入力状態は `enum InputState` による以下の 4 状態で厳密に管理する。
1. `idle`: 未入力
2. `composingKana(KanaComposition)`: かな未確定（ローマ字バッファと生ローマ字対応エントリを保持）
3. `composingAlphanumeric(AlphanumericComposition)`: Shift 一時英数（未確定文字列を維持したまま英字を追記）
4. `converting(ConversionSession)`: 変換中（候補リスト・選択インデックス・元セグメント・種別変換状態を保持）

### 2.4 変換アーキテクチャ（Phase 2 Hybrid 構成）
- **変換エンジンの境界維持**:
  - `IMKInputController`（`InputController`）および `RuntimeServices` は外部変換エンジンを直接呼ばず、必ず自前プロトコル `ContextAwareConverter`（`convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate]`）を経由する。
- **かな・英字混在セグメントの分割変換（`AzooKeyConverter`）**:
  - かな・英字混在文字列（例：`きょうはGitHub`）では、英字区間を固定保持し、かな区間ごとに分割変換して合成する。
  - 通常入力欄では先行区間の確定／第 1 候補テキストを後続かな区間の左文脈へ連結する。機密入力欄（`InputContext.isSecureField == true`）では連結せず常に `InputContext.secure` を渡す。
- **軽量ルールベース文脈リランカー（`ContextRerankingConverter`）**:
  - 任意の `ContextAwareConverter` をラップする純粋 Swift デコレータ（1 回あたりの平均計算時間は 1ms 未満）。
  - `ContextRerankingConfiguration` のデフォルト優先重み：
    - カーソル直前テキスト（Accessibility 取得）：`3.4`（末尾側ほど高評価の近接係数）
    - カーソル直後テキスト（Accessibility 取得）：`2.6`（先頭側ほど高評価の近接係数）
    - ウィンドウタイトル：`2.2`（位置非依存の一律評価）
    - 確定履歴バッファ（フォールバック文脈）：`1.6`（末尾側ほど高評価の近接係数）
  - ベース変換器の元順位を大きく壊さないため、合算ブースト上限 `maxBoost = 3.6`（1 ランク減点 `rankPenaltyStep = 1.0`）を設定し、同点時は元順位を維持する安定ソートを行う。
  - 漢字・カタカナ・英数字の内容語トークン抽出、最小文字数フィルタ（デフォルト 2 文字）、英語短機能語（ストップワード）除外、ASCII 単語境界チェック、Shift 一時英数の固定英字区間除外を行う。
- **Zenzai ニューラル変換統合（`AzooKeyConverter` + `ZenzaiConfiguration` / `ZenzaiModelLocator`）**:
  - `AzooKeyKanaKanjiConverter`（`KanaKanjiConverterModuleWithDefaultDictionary`）へオプトインで `ZenzaiConfiguration` を注入できる。
  - デフォルト設定：`modelVersion = .v3`（`.v2` / `.v3` 対応）、`inferenceLimit = 3`、`requestRichCandidates = false`、`maxLeftContextLength = 40`、`maxRightContextLength = 40`、`enableWindowTitleAsTopic = true`（最大 25 文字）、`enableRightSideContext` はモデル URL のファイル名から自動判定（`zenz-v3.2` 系では既定 `true`、`zenz-v3.1` / `v3.0` / `v2` / 未知ファイル名へフォールバック時は安全弁として自動 `false`、明示上書き可、履歴フォールバック時は常に無効）。
  - 学習はディスクへ書き出さない設定（`learningType: .nothing`, `maxMemoryCount: 0`）。
  - 破損モデル等で実行時に Zenzai ロードに失敗した場合は `isZenzaiDisabledByRuntimeFailure` を立てて通常の辞書変換（`zenzaiMode: .off`）へ自動再変換・フォールバックする。
- **非同期プリウォーム＆自動昇格（`WarmupPromotingConverter`）**:
  - 起動時（`main.swift` → `RuntimeServices.shared.preloadConverter()`）に `WarmupPromotingConverter.makeDefaultHybrid(preloadDictionary: true)` を生成し、`startWarmup()` を呼び出す。
  - 状態遷移（`ConverterWarmupState`）：`idle` → `warmingUp` → `promoted` または `fallbackOnly`。
  - **起動直後（`idle` / `warmingUp`）**：`ContextRerankingConverter(base: AzooKeyConverter)` 単体で即座に応答する。変換実行時のロックはアクティブ変換器参照の取り出しのみに使用し、バックグラウンドのプリウォーム完了を待たない。
  - **バックグラウンド昇格**：専用キュー（`qos: .utility`）上で GGUF モデル解決 → `AzooKeyConverter(zenzaiConfiguration:)` 構築 → `warmUpZenzai()`（モデルロード＋ダミー推論による Metal シェーダ初期化＋メモ化キャッシュ清掃）を実行する。
  - **昇格完了（`promoted`）**：`ContextRerankingConverter(base: AzooKeyConverter(zenzaiConfiguration:))`（Hybrid 構成）へ自動切替し、**ロック解放後に旧フォールバック変換器への強参照を解放**して辞書メモリの二重常駐を防ぐ。
  - **フォールバック固定（`fallbackOnly`）**：Trait 未有効・モデル未配置・破損ファイル等で `warmUpZenzai()` が失敗した場合はエラーを出さず軽量リランカー単体で継続稼働する。
- **機密入力欄（`InputContext.secure`）の完全バイパス**:
  - `IsSecureEventInputEnabled()` が真、またはフォーカス要素が `AXSecureTextField` の場合、文脈収集・Zenzai 推論・リランキング・確定履歴記録をすべてスキップし、文脈なしの通常辞書変換のみを実行する。

### 2.5 文脈コレクター（Chrome / Gemini アプリ対応）
- **対象と責務分離**:
  - `App/Sources/ContextCollector.swift`（Accessibility API 収集層）と `Packages/IMECore/Sources/IMECore/Context/`（`InputContext` / `ContextAssembler` / `ContextTextExtractor` / `CommittedHistoryBuffer`）に分離。
- **取得対象と上限**:
  - アクティブアプリの Bundle ID / アプリ名
  - ウィンドウタイトル（`AXFocusedWindow` → `AXMainWindow`、最大 200 文字）
  - カーソル直前テキスト（最大 300 文字）およびカーソル直後テキスト（最大 200 文字）
- **パフォーマンス・Chromium 対応**:
  - 変換時の文脈取得は非同期実行し、全体タイムアウトバジェット **50ms**（単発 AX IPC タイムアウト **40ms**、確定時の軽量 SecureField 判定 **20ms**）で打ち切る。
  - `NSWorkspace` のアプリ切替監視により、Chrome や Chromium 系 PWA（Gemini 等）に対してプロセス単位で 1 回だけ `AXManualAccessibility` をバックグラウンド事前適用する。
  - 2,000 文字を超える長文入力欄では `AXStringForRange` でカーソル周辺のみを部分取得して IPC 転送量を抑える。
- **フォールバック優先順位（`ContextAssembler`）**:
  1. 機密入力欄（`IsSecureEventInputEnabled()` またはフォーカス要素／直近親 2 階層以内に `AXSecureTextField`）→ 常に `InputContext.secure`（履歴フォールバック禁止）
  2. Accessibility 権限 ON かつ非空テキスト取得成功 → AX の前後テキストを採用（履歴を混ぜない）
  3. 権限 OFF / タイムアウト / 取得不可（Canvas 等） / 空欄 → メモリ上の `CommittedHistoryBuffer`（最大 300 文字）へ自動フォールバック
- **安全な実機計測 CLI**:
  - `KotoType --probe-context`（`Scripts/probe_context.sh`）により、テキスト本文・ウィンドウタイトルを 1 文字も扱わず、取得成否・文字数・`AXSecureTextField` 判定・所要時間（ms）のみを計測できる。

### 2.6 候補ウィンドウ UI
- フォーカスを奪わない `NSPanel`（`CandidateWindow` / `NonActivatingPanel`、9 件/ページ表示）で実装。
- クライアントから取得したカーソル矩形が `(0, 0, 0, 0)`・異常値・画面外となった場合（Chrome / Electron / ターミナル等）は、**マウスカーソル近傍 → メインスクリーン下部中央**の順で画面内の安全な位置へフォールバック表示する。

---

## 3. セキュリティ・プライバシー要件およびローカルモデル配置

### 3.1 プライバシー・セキュリティ原則（OSS 公開前提）
- **完全ローカル・無通信**: `App/Resources/KotoType.entitlements` に通信権限を持たせず、外部送信処理や自動ダウンロード処理を一切実装しない。
- **オプトイン設計**: Accessibility 権限はデフォルト OFF 前提とし、`AXIsProcessTrusted()` のみで判定（勝手に権限ダイアログを出さない）。未許可でも IME の基本機能（入力・変換・確定・履歴フォールバック）が完全に動作する。
- **機密入力欄の完全除外**: `IsSecureEventInputEnabled()` が真のとき、および `AXSecureTextField` フォーカス時は、文脈取得・Zenzai 推論・リランキング・確定履歴バッファへの記録を一切行わない。
- **取得文脈の揮発性**: 取得した周囲テキスト・ウィンドウタイトル・確定履歴バッファはメモリ上のみで保持し、ディスク保存およびログ出力（`print` / `NSLog` / `os_log`）を禁止する。
- **個人データ・モデルの分離**: ローカル GGUF モデルおよび将来のユーザー辞書・学習データは `~/Library/Application Support/KotoType/` 配下に保存し、Git リポジトリには一切含めない。

### 3.2 GGUF モデルのローカル配置仕様とフォールバック（`ZenzaiModelLocator`）
- **自動ダウンロードなし・`.app` バンドル非同梱**。
- **解決優先順位**:
  1. 環境変数 `KOTOTYPE_ZENZAI_MODEL_PATH`（設定時はそのパスのみを検証。無効な場合は意図しない別モデル誤読を防ぐため `nil` を返す）
  2. 新既定モデル：`~/Library/Application Support/KotoType/Models/zenz-v3.2-small-Q5_K_M.gguf`（`zenz-v3.2` 系では `enableRightSideContext = true` を自動有効化）
  3. 後方互換フォールバック：`~/Library/Application Support/KotoType/Models/zenz-v3.1-small.gguf`（非対応モデルでは安全弁として `enableRightSideContext = false` を自動適用）
  4. フォールバック探索：上記が存在しない場合、`~/Library/Application Support/KotoType/Models/` 配下の読み取り可能な `.gguf` ファイルを名前順で 1 件選択
- **未配置・破損時の動作**: エラーや警告ダイアログを出さず、`WarmupPromotingConverter` が `.fallbackOnly` へ遷移して軽量リランカー単体で継続動作する。

---

## 4. ディレクトリ構成・パッケージ設計・ビルド／配置ワークフロー

### 4.1 ディレクトリ構成（SwiftPM / VSCode 開発最適化）
コアロジックを `InputMethodKit` / `AppKit` から完全に分離した Swift Package（`Packages/IMECore`）として配置し、`App/` も SwiftPM（Swift 6.1 tools / macOS 14+ / `swift build --build-system swiftbuild`）でビルドする構成とする。

```text
koto-type/
├── README.md                                 # 導入・ビルド・モデル配置・テスト実行ガイド
├── RULES.md                                  # 開発・プライバシー・コーディング規約
├── SPEC.md                                   # 本仕様書
├── Scripts/
│   ├── build_and_install.sh                  # SwiftPM ビルド → .app 組立 → 固定証明書署名 → インプレース配置・自動リロード
│   ├── run_tests.sh                          # IMECore 単体テスト／ベンチマーク実行（CLT TestingMacros 自動対応）
│   └── probe_context.sh                      # 本文非出力の文脈取得実機計測 CLI ラッパー
├── Packages/
│   └── IMECore/                              # InputMethodKit / AppKit 非依存の純粋 Swift Package
│       ├── Package.swift                     # opt-in Trait（Zenzai / ZenzaiCPU、デフォルト空 []）
│       ├── Sources/IMECore/
│       │   ├── IMECore.swift
│       │   ├── Context/
│       │   │   ├── InputContext.swift        # 揮発性文脈モデル（.empty / .secure）
│       │   │   ├── CommittedHistoryBuffer.swift # メモリ上の確定履歴フォールバック（最大 300 文字）
│       │   │   ├── ContextTextExtractor.swift   # UTF-16 安全切り出し・部分取得ウィンドウ計算
│       │   │   └── ContextAssembler.swift       # 優先順位合成・SecureField 判定・メトリクス生成
│       │   ├── Converter/
│       │   │   ├── ContextAwareConverter.swift    # 変換エンジン境界プロトコル
│       │   │   ├── AzooKeyConverter.swift         # AzooKey + Zenzai アダプタ・混在セグメント変換
│       │   │   ├── ContextRerankingConverter.swift # 軽量ルールベース文脈リランカー
│       │   │   ├── WarmupPromotingConverter.swift # 非同期プリウォーム・Hybrid 自動昇格
│       │   │   └── ZenzaiConfiguration.swift      # Zenzai 設定・Backend 判定・ローカルモデルロケータ
│       │   ├── Romaji/
│       │   │   ├── RomajiTable.swift
│       │   │   └── RomajiBuffer.swift
│       │   ├── State/
│       │   │   ├── KeyEvent.swift
│       │   │   ├── InputState.swift
│       │   │   └── InputStateMachine.swift
│       │   └── Transform/
│       │       └── CharacterTransformer.swift # F6〜F10 / Ctrl+J/K/L 種別変換
│       └── Tests/IMECoreTests/               # 単体テスト・リランカー／Zenzai 4 パターン比較ベンチマーク
└── App/                                      # macOS InputMethodKit アプリ（SwiftPM executableTarget）
    ├── Package.swift                         # IMECore を traits: ["Zenzai"]（Metal/GPU）で依存
    ├── Resources/
    │   ├── Info.plist                        # InputMethodConnectionName, ComponentInputModeDict 等
    │   ├── KotoType.entitlements             # 通信権限なし設定
    │   ├── en.lproj/InfoPlist.strings
    │   └── ja.lproj/InfoPlist.strings
    └── Sources/
        ├── main.swift                        # IMKServer 起動（--probe-context CLI 分岐含む）
        ├── InputController.swift             # IMKInputController（キーイベントの薄い振り分け）
        ├── KeyEventMapper.swift              # NSEvent → IMECore.KeyEvent 変換
        ├── RuntimeServices.swift             # 変換キュー・WarmupPromotingConverter・確定履歴管理
        ├── ContextCollector.swift            # Accessibility API 文脈取得・SecureField 除外
        ├── ContextProbeCLI.swift             # 本文非出力の実機計測 CLI
        └── CandidateWindow.swift             # 非アクティブ NSPanel 候補表示・座標フォールバック
```

### 4.2 Swift Package Traits 設計
- **`Packages/IMECore/Package.swift`（Swift 6.1 tools）**:
  - `.trait(name: "Zenzai")` および `.trait(name: "ZenzaiCPU")` を定義し、`.default(enabledTraits: [])`（opt-in）とする。
  - C++ 相互運用（`.interoperabilityMode(.Cxx)`）は `Zenzai` / `ZenzaiCPU` Trait 有効時のみ付与し、通常開発時の単体テストを高速に保つ。
- **`App/Package.swift`**:
  - `IMECore` 依存に対して `.trait(name: "Zenzai")`（Metal/GPU）を有効化し、`.interoperabilityMode(.Cxx)` を付与してビルドする。

### 4.3 ビルド・固定証明書署名・配置ワークフロー（`Scripts/build_and_install.sh`）
- **対応オプション**：`--release`（デフォルト）、`--debug`、`--register`（既存登録があっても `lsregister` / `TISRegisterInputSource` を強制再実行）、`--no-reload`（配置後の自動リロードをスキップ）。
- **コード署名証明書の解決優先順位**：
  1. 環境変数 `KOTOTYPE_CODESIGN_IDENTITY`（証明書名または SHA-1 ハッシュ。`"-"` で明示アドホック、未検出・重複時はエラー終了）
  2. キーチェーン上のデフォルトローカル証明書 `"KotoType Local Dev"` を自動検出
  3. 未検出時はアドホック署名（`"-"`）へフォールバック
- **TCC 権限維持（CDHash 非依存化）**：固定証明書署名時は `--timestamp=none` を指定して Designated Requirement が CDHash に依存しない署名とし、再ビルド後のアクセシビリティ権限失効を防ぐ。
- **バンドル組み立て・フレームワーク同梱・検証**：
  - `Contents/Resources/` へ `Info.plist`、`*.lproj`、AzooKey 辞書リソースバンドル（`*.bundle`）を同梱。
  - `Contents/Frameworks/` へ `ZenzBackend.framework` 等の `@rpath` 動的フレームワーク／`.dylib` を同梱し、バイナリの `LC_RPATH` に `@executable_path/../Frameworks` を保証する。
  - **内側→外側の明示署名**：`Contents/Frameworks/` 配下（entitlements なし）を先に署名し、最後に `KotoType.app` 本体へ `--deep` なしで `KotoType.entitlements` を付与して署名する。
  - `otool -L` / `otool -l` による `@rpath` 解決検証と、`codesign --verify --strict`（Frameworks）＋ `codesign --verify --deep --strict`（`.app`）で健全性を検証する。
- **インプレース配置と自動リロード**：
  - KotoType 選択中は一時的に別入力ソースへ退避 → 既存 `KotoType` プロセス停止 → `rsync -a --delete` で `~/Library/Input Methods/KotoType.app` へインプレース同期 → 必要時に TIS 登録および `TISEnableInputSource` で有効化 → `TISSelectInputSource` で自動リロード（元の入力ソース復元含む）。

---

## 5. テスト・ベンチマーク仕様および検証進捗

### 5.1 テスト・ベンチマーク実行手順
- **高速単体テスト（Trait なし）**：
  ```bash
  ./Scripts/run_tests.sh
  ```
- **Zenzai 4 パターン比較ベンチマーク（`ZenzaiBenchmarkTests`）**：
  - ローカルに GGUF モデルが存在し、かつ対応 Trait が有効な場合のみ実推論ベンチマークを実行（未配置時は前提条件検証のみ実行）。
  ```bash
  # Metal/GPU バックエンド
  ./Scripts/run_tests.sh -c release --traits Zenzai --filter ZenzaiBenchmarkTests

  # CPU 専用バックエンド
  ./Scripts/run_tests.sh -c release --traits ZenzaiCPU --filter ZenzaiBenchmarkTests
  ```

### 5.2 4 パターン比較ベンチマーク実測サマリー（参考値）
- **評価データ（計 14 ケース）**：
  - カテゴリ A（既出語・ウィンドウタイトル系 6 ケース：`ContextRerankingBenchmarkTests.standardCases` 流用）
  - カテゴリ B（文脈連想・意味文脈系 8 ケース：文脈に期待候補文字列を含まない）
  - 全ケースとも Plain（文脈なし）では期待候補が 2 位以下であることをテストで保証し、あわせて `InputContext.secure` 時に実 Zenzai / Hybrid が Plain と完全一致することを検証する。
- **計測環境**：Release ビルド / Apple M4 / `zenz-v3.1-small.gguf`（3 ラウンド・各推論前に Zenzai メモ化キャッシュをクリア）
- ※数値はハードウェア・OS・モデル・負荷状況に依存する参考値。

**Metal/GPU（`--traits Zenzai`）**

| 構成 | A.既出語・タイトル | B.文脈連想 | 合計 Top-1 | 初回ロード (ms) | 定常平均 (ms) | 定常 p95 (ms) |
|---|---:|---:|---:|---:|---:|---:|
| Plain | 0/6 (0.0%) | 0/8 (0.0%) | 0/14 (0.0%) | - | 2.07 | 3.40 |
| Reranker | 6/6 (100.0%) | 0/8 (0.0%) | 6/14 (42.9%) | - | 2.12 | 3.39 |
| Zenzai | 5/6 (83.3%) | 8/8 (100.0%) | 13/14 (92.9%) | 132.0 | 10.18 | 13.07 |
| **Hybrid** | **6/6 (100.0%)** | **8/8 (100.0%)** | **14/14 (100.0%)** | **132.0** | **9.97** | **12.97** |

**CPU のみ（`--traits ZenzaiCPU`）参考値**
- **Zenzai**：合計 Top-1 `13/14 (92.9%)` / 初回ロード `84.4 ms` / 定常平均 `24.20 ms` / 定常 p95 `29.58 ms`
- **Hybrid**：合計 Top-1 `14/14 (100.0%)` / 初回ロード `84.4 ms` / 定常平均 `22.75 ms` / 定常 p95 `28.10 ms`

### 5.3 検証マイルストーン進捗
1. **M1（完了）**: コアロジック単体テスト（ローマ字変換、Shift 一時英数、`Backspace` 復帰、`AzooKeyConverter` 変換、確定履歴バッファ）。
2. **M2 / M2.5（完了）**: 最小 IME 実機動作（macOS + Chrome）、TIS 登録、`F6`〜`F10` / `Ctrl+J/K/L` 種別変換。
3. **M3（完了）**: 文脈コレクター実機検証（Chrome / Gemini でのタイトル・前後テキスト取得、レイテンシ計測、パスワード欄スキップ、`--probe-context` CLI）。
4. **Phase 2 実装・実機検証（完了）**:
   - 軽量ルールベースリランカー（`ContextRerankingConverter`）実装と 1ms 未満オーバーヘッド検証
   - `IMECore` opt-in Zenzai Trait 統合と 4 パターン比較ベンチマーク（Hybrid Top-1 14/14、Metal 定常平均約 10ms / p95 約 13ms）
   - `WarmupPromotingConverter` による非同期プリウォーム＆自動昇格の実機統合
   - 固定証明書署名（CDHash 非依存）・`ZenzBackend.framework` 同梱・`rsync -a --delete` インプレース配置と自動リロードの確立
5. **M4（次のステップ）**:
   - Apple M4 実機での普段使い（Chrome / Gemini / エディタ等）を通じて誤変換パターンや取りこぼしを収集
   - 収集結果に基づくリランカー重み・推論パラメータ調整、必要に応じたモデル比較（`zenz-v3.1-small` / `zenz-v3.2` 等）や設定拡張の検討
