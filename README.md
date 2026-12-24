# KotoType

macOS 専用の完全ローカル・無通信・文脈認識型日本語 IME です。
`AzooKeyKanaKanjiConverter` を基盤に、**軽量ルールベース文脈リランカー**と **Zenzai（ローカル GGUF ニューラルかな漢字変換 / Metal GPU）** を組み合わせた **Hybrid 文脈変換アーキテクチャ** を採用しています。

- **完全ローカル・無通信**：外部ネットワーク権限を持たず、モデルダウンロードや外部送信を一切行いません。
- **プライバシー最優先**：パスワード入力欄（`IsSecureEventInputEnabled()` / `AXSecureTextField`）では、文脈取得・Zenzai 推論・リランキング・確定履歴記録をすべてバイパスします。
- **高速な起動と応答**：起動直後は軽量リランカー単体で即座に応答し、バックグラウンドで GGUF ロード＆Metal 初期化が完了すると自動で Hybrid 変換へ昇格します。

---

## 主な機能

- **ローマ字入力 & スペースキー変換**（ライブ変換は行わず、明示的なスペース変換を採用）
- **Google 日本語入力風の Shift 一時英数入力**：未確定のまま `Shift + 英字` で一時英数モードへ移行し、`Space`（変換開始）／`Enter`（確定）／`Backspace`（英字部分全削除）でかな入力へ復帰（例：`きょうはGitHub`）
- **種別変換ショートカット**：`F6`〜`F10` および `Ctrl + J / K / L` によるひらがな・カタカナ・英数変換（生ローマ字保持による復元対応）
- **文脈認識 Hybrid 変換（Phase 2）**：
  - Accessibility API（オプトイン）でアクティブアプリのウィンドウタイトルとカーソル前後テキストを取得（Chrome / Chromium 系 PWA 向け `AXManualAccessibility` 対応・長文時の `AXStringForRange` 部分取得）
  - 権限未許可・Canvas アプリ・空欄時はメモリ上の確定履歴バッファ（最大 300 文字）へ自動フォールバック
  - Zenzai ニューラル変換と軽量ルールベースリランカーを組み合わせた Hybrid 候補生成
- **フォーカスを奪わない候補ウィンドウ**：カーソル座標が取得できないアプリ（Chrome / Electron / ターミナル等）でも画面内の安全な位置へフォールバック表示

---

## 動作要件

- **OS**：macOS 14.0 以降（Metal GPU による Zenzai 推論のため Apple Silicon 推奨）
- **開発ツール**：Swift 6.1 以降（Xcode または Command Line Tools）

---

## 変換アーキテクチャ（Phase 2 Hybrid 構成）

`App/`（`InputMethodKit` 層）は変換実装を直接扱わず、必ず `IMECore` の `ContextAwareConverter` プロトコル越しに変換を実行します。

```text
InputController (IMKInputController)
  └─ RuntimeServices (専用バックグラウンドキュー)
       ├─ ContextCollector ──▶ ContextAssembler ──▶ InputContext（揮発性メモリのみ）
       └─ WarmupPromotingConverter（非同期プリウォーム・自動昇格）
            ├─ [起動直後 / モデル未配置 / 破損時]
            │    ContextRerankingConverter
            │      └─ AzooKeyConverter（デフォルト辞書）
            └─ [バックグラウンド warmUpZenzai() 完了後に自動昇格]
                 ContextRerankingConverter
                   └─ AzooKeyConverter（デフォルト辞書 + Zenzai / Metal）
                      ※昇格完了後、旧フォールバック変換器の参照を解放し辞書二重常駐を防止
```

- **`ContextRerankingConverter`**：直前テキスト・直後テキスト・ウィンドウタイトル・確定履歴フォールバックを用いた軽量ルールベースリランカー（平均 1ms 未満）。既出語やタイトル内の語彙を安定ソートで引き上げます。
- **`AzooKeyConverter` + Zenzai**：`ZenzaiConfiguration` / `ZenzaiModelLocator` を通じてローカル GGUF モデルで文脈連想を含むニューラル変換を行います（左文脈・`zenz-v3.2` 系での右文脈自動有効化・v3 トピック注入対応、非対応モデルへの安全弁および破損モデル等でロード失敗時は通常辞書変換へ自動フォールバック）。
- **`WarmupPromotingConverter`**：変換リクエスト時はロックをアクティブ変換器参照の取り出しのみに使用するため、バックグラウンドのプリウォーム中も入力を待たせません。
- **機密入力欄バイパス**：`InputContext.isSecureField == true`（`InputContext.secure`）のときは、すべての層で文脈解析・Zenzai 推論・リランキング・履歴記録をスキップします。

---

## ローカル GGUF モデルの配置（任意・完全ローカル）

KotoType は完全ローカル・無通信設計のため、**モデルの自動ダウンロードは行わず、`.app` バンドルにも GGUF モデルを同梱しません**。

Zenzai を有効化したい場合は、入手済みの GGUF モデル（推奨既定：`zenz-v3.2-small-Q5_K_M.gguf`、既存互換：`zenz-v3.1-small.gguf`）を以下の場所へ手動配置してください。

```bash
mkdir -p "$HOME/Library/Application Support/KotoType/Models"
cp /path/to/zenz-v3.2-small-Q5_K_M.gguf "$HOME/Library/Application Support/KotoType/Models/zenz-v3.2-small-Q5_K_M.gguf"
```

### モデル探索の優先順位（`ZenzaiModelLocator`）

1. **環境変数 `KOTOTYPE_ZENZAI_MODEL_PATH`**
   - 設定されている場合はそのパスのみを検証します（存在しない・読み取れない場合は別モデルを誤読せずフォールバックします）。
2. **新既定モデル**：`~/Library/Application Support/KotoType/Models/zenz-v3.2-small-Q5_K_M.gguf`（`zenz-v3.2` 系モデルでは右文脈 `enableRightSideContext` が自動有効化されます）
3. **後方互換フォールバック**：`~/Library/Application Support/KotoType/Models/zenz-v3.1-small.gguf`（右文脈非対応モデルでは安全弁として `enableRightSideContext = false` が自動適用されます）
4. **ディレクトリ内フォールバック探索**：上記ファイルがどちらも存在しない場合、`~/Library/Application Support/KotoType/Models/` 配下の読み取り可能な `.gguf` ファイルを名前順で 1 件選択します。

> **フォールバック動作**：モデルが未配置、またはファイルが破損している場合でもエラーを出さず、`ContextRerankingConverter`（軽量リランカー単体）としてそのまま動作します。

---

## ビルド・署名・インストール

ビルド・バンドル組み立て・署名・配置・再起動は [`Scripts/build_and_install.sh`](Scripts/build_and_install.sh) で一括実行できます。

### 1. ローカルコード署名証明書の作成（推奨）

再ビルドのたびに macOS のアクセシビリティ権限（TCC）が失効するのを防ぐため、キーチェーンアクセスでローカルのコード署名証明書を作成しておくことを推奨します。

1. 「キーチェーンアクセス」を開く
2. メニューから **証明書アシスタント → 証明書を作成...** を選択
3. 以下の設定で作成：
   - **名前**：`KotoType Local Dev`
   - **固有名のタイプ**：自己署名ルート
   - **証明書のタイプ**：コード署名

`build_and_install.sh` は次の優先順位で署名証明書を解決します：
1. 環境変数 `KOTOTYPE_CODESIGN_IDENTITY`（証明書名または SHA-1 ハッシュ。`"-"` 指定で明示アドホック）
2. キーチェーン上の `"KotoType Local Dev"` の自動検出
3. 未検出時はアドホック署名（`"-"`）へフォールバック

固定証明書を使用した場合、`--timestamp=none` により **Designated Requirement が CDHash 非依存** となり、再ビルド後もアクセシビリティ権限が維持されます。

### 2. ビルドと配置の実行

```bash
# Release 構成でビルド・署名・配置・自動リロード（デフォルト）
./Scripts/build_and_install.sh

# Debug 構成でビルド
./Scripts/build_and_install.sh --debug

# 既存登録がある場合も lsregister / TISRegisterInputSource を強制再実行
./Scripts/build_and_install.sh --register

# 配置後の入力ソース自動リロード（TISSelectInputSource）をスキップ
./Scripts/build_and_install.sh --no-reload
```

スクリプト内部では以下を自動実行します：
- `swift build --package-path App --build-system swiftbuild` によるビルド（`App/Package.swift` は `IMECore` の `Zenzai` Trait を有効化）
- `Contents/Resources/` への `Info.plist`・ローカライズ文字列・辞書リソースバンドル（`*.bundle`）配置
- `Contents/Frameworks/` への `ZenzBackend.framework` 同梱および `@executable_path/../Frameworks` の `LC_RPATH` 保証
- 内側（`Contents/Frameworks/` 配下を entitlements なし）→外側（`KotoType.app` を `--deep` なし＋entitlements 付き）の明示署名
- `otool` による `@rpath` 動的リンク検証および `codesign --verify --deep --strict` 検証
- KotoType 選択中の一時退避 → 既存 `KotoType` プロセス停止 → `rsync -a --delete` による `~/Library/Input Methods/KotoType.app` へのインプレース配置
- 必要に応じた TIS 登録・`TISEnableInputSource` による有効化・`TISSelectInputSource` による自動リロード

### 3. 初回セットアップ（macOS 設定）

- **入力ソースの追加**：初回配置後にメニューバーへ表示されない場合は、**システム設定 → キーボード → テキスト入力 → 入力ソース「編集...」** から「KotoType」を追加してください（初回のみ再ログインが必要な場合があります）。
- **アクセシビリティ権限（任意・オプトイン）**：ウィンドウタイトルやカーソル前後テキストの取得を使う場合のみ、**システム設定 → プライバシーとセキュリティ → アクセシビリティ** で `~/Library/Input Methods/KotoType.app` を許可してください。未許可でも IME の基本入力・変換・履歴フォールバックは完全に動作します。

---

## テスト・ベンチマーク・文脈プローブ

### Swift Package Traits 構成

- `Packages/IMECore/Package.swift`：Zenzai は **opt-in Trait**（デフォルト空 `[]`）。通常開発時は C++ 相互運用なしで高速にビルド・テストできます。
  - `--traits Zenzai`：Metal/GPU 対応 Zenzai バックエンドを有効化
  - `--traits ZenzaiCPU`：CPU 専用 Zenzai バックエンドを有効化
- `App/Package.swift`：本番アプリビルド用に `IMECore` の `Zenzai`（Metal/GPU）Trait を有効化しています。

### 単体テスト（高速・Trait なし）

```bash
./Scripts/run_tests.sh
```

> Command Line Tools 環境では `TestingMacros` プラグインパスを自動付与します。追加引数はそのまま `swift test` へ転送されます。

### 4 パターン比較ベンチマーク（`ZenzaiBenchmarkTests`）

ローカルに GGUF モデルを配置した状態で、以下のコマンドにより **Plain / Reranker / Zenzai / Hybrid** の 4 構成を比較計測できます（モデル未配置時は実推論テストを自動スキップし、前提条件検証のみ実行します）。

```bash
# Metal/GPU バックエンド（本番構成）
./Scripts/run_tests.sh -c release --traits Zenzai --filter ZenzaiBenchmarkTests

# CPU 専用バックエンド（比較用）
./Scripts/run_tests.sh -c release --traits ZenzaiCPU --filter ZenzaiBenchmarkTests
```

#### 実測サマリー（参考値）

- **計測条件**：Release ビルド / Apple M4 / `zenz-v3.1-small.gguf` / 計 14 ケース（カテゴリ A 既出語・タイトル 6 件＋カテゴリ B 文脈連想 8 件、各 3 ラウンド・Zenzai メモ化キャッシュ都度クリア）
- ※数値はハードウェア・OS・モデル・負荷状況に依存する参考値です。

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

### 文脈取得の実機計測（本文非出力 CLI）

ウィンドウタイトルや入力本文を 1 文字も出力せず、取得成否・文字数・`AXSecureTextField` 判定・所要時間（ms）のみを確認できます。

```bash
# 配置済み KotoType バイナリで 3 秒後に連続計測（デフォルト 10 回）
./Scripts/probe_context.sh --installed --delay 3 --watch
```

---

## プライバシー・セキュリティ方針

- **完全ローカル・無通信**：`App/Resources/KotoType.entitlements` に通信権限を持たせず、`URLSession` 等の外部通信コードを一切含みません。
- **機密入力欄の厳格な除外**：`IsSecureEventInputEnabled()` が真、またはフォーカス要素（および直近親要素）が `AXSecureTextField` のときは、文脈取得・Zenzai 推論・リランキング・確定履歴記録を完全にスキップします。
- **取得文脈の揮発性**：Accessibility API で取得したテキストやウィンドウタイトル、確定履歴バッファはメモリ上のみで扱い、ディスク保存やログ出力を行いません。
- **個人データ・モデルの分離**：ローカルモデルや将来の個人データは `~/Library/Application Support/KotoType/` 配下に分離し、Git リポジトリへは含めません。

---

## ロードマップ

- [x] **Phase 1**：最小 IME の器・Shift 一時英数・`F6`〜`F10` / `Ctrl+J/K/L` 種別変換・文脈コレクター（Chrome / Gemini 対応・`--probe-context` 計測）
- [x] **Phase 2**：軽量文脈リランカー＋Zenzai Hybrid 統合・非同期プリウォーム＆自動昇格・固定証明書署名＆インプレース配置の実機検証
- [ ] **次のステップ（Phase 2 運用改善）**：普段使いでの誤変換パターン収集とリランカー重み／変換パラメータ調整、必要に応じたモデル比較（`zenz-v3.1-small` / `zenz-v3.2` 等）や設定オプションの検討
- [ ] **Phase 3（将来検討）**：ローカル完結のパーソナライズ学習やモデル最適化の検討

---

## 関連ドキュメント

- [SPEC.md](SPEC.md) — アーキテクチャ・機能仕様・テスト／ビルド仕様の詳細
- [RULES.md](RULES.md) — 開発・プライバシー・コーディング規約
