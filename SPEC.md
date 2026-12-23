# 仕様書（SPEC.md）— Phase 1

## 1. プロジェクト概要
macOS専用の完全ローカル・文脈認識型日本語IME。
将来的なGitHub（OSS）公開と、Apple SiliconのNeural Engine（ANE）を活用した広域文脈変換を目標とする。

### 開発ロードマップ
- **Phase 1（本仕様書の対象）**: 毎日使える最小のIMEの器＋Google日本語入力風のShift一時英数入力＋ブラウザ向け文脈取得の検証。
- **Phase 2（予定）**: 既存の超小型日本語LMをCore ML（INT4/INT8）化し、ANEによる文脈リランキングと打鍵中プリフィルを導入。
- **Phase 3（予定）**: 自前学習環境（RTX 4070 Ti）による変換特化モデルのファインチューニング／蒸留と、ローカル完結のパーソナライズ学習。

---

## 2. 機能仕様（Phase 1）

### 2.1 入力方式
- **ローマ字入力**をベースとする。
- **英数シームレス入力（Google日本語入力準拠）**:
  - かな未確定の途中（または未入力状態）で `Shift + 英字` を押下した場合、**未確定文字列を確定せずそのまま繋げた状態で「一時英数モード」へ移行**する（例：`きょうは` → `Shift + G` → `きょうはG` → `itHub` → `きょうはGitHub`）。
  - `Shift + 記号`（`!`, `(`, `?` などアルファベット以外）は一時英数モードへ移行せず、通常の記号入力として扱う。
  - **一時英数モードからかな入力へ戻るトリガー**:
    - `Space` で変換を開始したとき
    - `Enter` で確定したとき
    - `Backspace` で英字部分をすべて消し切ったとき

### 2.2 変換スタイル・キーバインド
- **スペースキー変換のみ**（ライブ変換は行わない）。
- Phase 1 の最小キーバインド：
  - `Space`: 変換開始／次候補へ移動
  - `Shift + Space` / `↑` / `↓`: 前後候補へ移動
  - `Enter`: 確定（未確定または選択中の候補を確定）
  - `Esc`: 変換中ならひらがな未確定へ戻す／未確定中なら全消去
  - `Backspace`: 1文字削除（変換中なら変換をキャンセルして末尾削除）
  - `F6`〜`F10`（または `Ctrl + J / K / L`）: ひらがな・カタカナ・半角英数への種別変換
- `Cmd` / `Ctrl` を含むOS・ブラウザ側のショートカットは、未確定文字列がない状態（またはIMEが処理しないキー）では確実にアプリ側へパススルーする。

### 2.3 状態遷移（ステートマシン）
入力状態は `enum` による以下の4状態で厳密に管理する。
1. `idle`: 未入力
2. `composingKana`: かな未確定（ローマ字バッファ保持）
3. `composingAlphanumeric`: Shift一時英数（未確定文字列を維持したまま英字を追記）
4. `converting`: 変換中（候補リストと選択インデックスを保持）

### 2.4 変換エンジンと拡張境界
- Phase 1 では `AzooKeyKanaKanjiConverter`（`KanaKanjiConverterModuleWithDefaultDictionary`）を変換バックエンドとして組み込む。
- `IMKInputController` から外部エンジンを直接呼ばず、必ず自前の変換プロトコル（`ContextAwareConverter`）を経由させる。
  - **入力**: 未確定読み文字列 ＋ `InputContext`（アプリ名、ウィンドウタイトル、カーソル前後テキスト）
  - **出力**: 変換候補リスト（`[ConversionCandidate]`）
- かな・英字混在文字列（例：`きょうはGitHub`）の変換時、英字区間が意図せず破壊される場合は、変換前に「かな区間」と「英字区間」を分割して制御する。
- Phase 1 では `InputContext` を変換スコアにはまだ反映せず（そのまま返す）、Phase 2 でANEリランカーのラッパーを差し込む構造とする。

### 2.5 文脈コレクター（優先対象：Chrome / Geminiアプリ）
- **優先検証対象**: Google Chrome（Chromium系）および Geminiアプリ。
- **取得対象**:
  1. アクティブアプリのBundle ID / アプリ名
  2. ウィンドウタイトル（ブラウザのページタイトル／チャットタイトル）
  3. フォーカス中の入力欄のテキストおよびカーソル位置（`AXValue` / `AXSelectedTextRange`）
- **Chromium対応の検証**:
  - Webページ内のAccessibilityツリー取得に必要な属性（`AXManualAccessibility` 等）の有効化タイミングと、タブ多数時のパフォーマンス影響を実機検証する。
- **フォールバック**:
  - Accessibility権限がOFFの場合、またはCanvas描画等でテキスト取得不可のWebアプリでは、エラーを出さずに「IME自身の確定履歴バッファ（メモリ上・最大数百文字）」へ自動フォールバックする。

### 2.6 候補ウィンドウUI
- Phase 1 では最小構成（`IMKCandidates` またはフォーカスを奪わないシンプルな `NSPanel`）で実装する。
- Chrome・Electronアプリ・ターミナル等でカーソル座標の取得に失敗または異常値が返った場合は、画面内の安全なフォールバック位置へ表示する。

---

## 3. セキュリティ・プライバシー要件（OSS公開前提）
- **完全ローカル・無通信**: ネットワーク通信権限を持たず、外部送信処理を一切実装しない。
- **オプトイン設計**: Accessibility権限はデフォルトOFF前提とし、未許可でもIMEの基本機能（入力・変換・確定）が完全に動作する。
- **機密入力欄の完全除外**: `IsSecureEventInputEnabled()` が真のとき、および `AXSecureTextField` フォーカス時は、文脈取得・確定履歴バッファへの記録を一切行わない。
- **取得文脈の揮発性**: 取得した周囲テキスト・ウィンドウタイトルはメモリ上のみで保持し、ディスク保存およびログ出力（`print` / `NSLog` / `os_log`）を禁止する。
- **個人データの分離**: 将来のユーザー辞書・ローカル学習DBは `~/Library/Application Support/KotoType/` 配下に保存し、Gitリポジトリには一切含めない。

---

## 4. ディレクトリ構成案（VSCode開発最適化）

コアロジックを `InputMethodKit` から完全に分離したSwift Packageとして配置し、VSCode上から `swift test` で高速にテストできる構成とする。

```text
KotoType/
├── RULES.md                        # 開発・コーディングルール
├── SPEC.md                         # 本仕様書
├── Scripts/
│   ├── build_and_install.sh        # xcodebuild → ~/Library/Input Methods/ 配置 → killall再起動
│   └── run_tests.sh                # コアロジックの swift test 実行
├── Packages/
│   └── IMECore/                    # InputMethodKit非依存の純粋なSwift Package
│       ├── Package.swift           # AzooKeyKanaKanjiConverter を依存に追加
│       ├── Sources/IMECore/
│       │   ├── State/              # InputState (enum) と状態遷移ロジック
│       │   ├── Romaji/             # ローマ字→かな変換テーブル・バッファ
│       │   ├── Converter/          # ContextAwareConverterプロトコル & AzooKeyアダプタ
│       │   └── Context/            # InputContext型定義・確定履歴バッファ
│       └── Tests/IMECoreTests/     # ローマ字・Shift一時英数・状態遷移の単体テスト
└── App/                            # macOS InputMethodKit アプリ本体（Xcodeプロジェクト）
    ├── Info.plist                  # InputMethodConnectionName, LSBackgroundOnly 等
    ├── KotoType.entitlements     # 通信権限なし設定
    └── Sources/
        ├── main.swift              # IMKServer 起動
        ├── InputController.swift   # IMKInputController（キーイベントの薄い振り分け）
        ├── ContextCollector.swift  # Accessibility API による文脈取得・SecureField除外
        └── CandidateWindow.swift   # 候補表示と座標フォールバック
```

---

## 5. Phase 1 検証マイルストーン

1. **M1: コアロジック単体テスト（VSCode + `swift test`）**
   - ローマ字変換、Shift一時英数（`きょうはGitHub` 等）、`Backspace` 復帰、`AzooKeyKanaKanjiConverter` 経由の変換がテストで通る。
2. **M2: 最小IMEの実機動作（macOS + Chrome）**
   - `build_and_install.sh` で配置し、Chrome上で「ローマ字入力 → Space変換 → Enter確定」および「Shift一時英数」がクラッシュなく動く。
3. **M3: 文脈コレクターの実機検証（Chrome / Geminiアプリ）**
   - ウィンドウタイトルと入力欄のカーソル前後テキストの取得可否・取得レイテンシを確認（デバッグ時はテキスト本文をログ出力せず、文字数や取得成否・所要msのみを計測）。
   - パスワード欄（`AXSecureTextField`）で確実にスキップされることを確認。
4. **M4: 常用テスト（Phase 2への橋渡し）**
   - 日常のChrome / Gemini利用で数日間使い、操作感の調整と「文脈があれば改善できる誤変換パターン」の把握を行う。
