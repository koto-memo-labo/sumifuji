# KotoType

macOS 専用の完全ローカル・無通信・文脈認識型日本語 IME です。
`AzooKeyKanaKanjiConverter` を基盤に、**軽量ルールベース文脈リランカー**と **Zenzai（ローカル GGUF ニューラルかな漢字変換 / Metal GPU）** を組み合わせた **Hybrid 文脈変換アーキテクチャ** を採用しています。

- **完全ローカル・無通信**：外部ネットワーク権限を持たず、モデルダウンロードや外部送信を一切行いません。
- **プライバシー最優先**：パスワード入力欄（`IsSecureEventInputEnabled()` / `AXSecureTextField`）では、文脈取得・動的カタカナ辞書注入・Zenzai 推論・リランキング・文節文脈合成・文節後処理フック・確定履歴記録をすべてバイパスします。
- **高速な起動と応答**：起動直後は軽量リランカー単体で即座に応答し、バックグラウンドで GGUF ロード＆Metal 初期化が完了すると自動で Hybrid 変換へ昇格します。

---

## 主な機能

- **ローマ字入力・JIS かな入力・ローマ字カスタム & スペースキー変換**（ライブ変換は行わず、明示的なスペース変換を採用。設定アプリ「入力・キー操作」タブからローマ字入力／JIS かな標準配列の切替および `romaji_custom.tsv` によるローマ字打鍵カスタムを IME 再起動なしで即時反映）
- **ローカルユーザー辞書・他 IME 辞書インポート・別プロセス設定アプリ（`KotoTypeSettings.app`）**：`~/Library/Application Support/KotoType/user_dictionary.tsv` によるローカル完結ユーザー辞書、Google 日本語入力（Mozc）／Microsoft IME（UTF-16・UTF-8・条件付き Shift_JIS）／macOS テキスト辞書／macOS 標準ユーザ辞書（`.plist`）の自動判別プレビュー付き非破壊インポート（IME 再起動なし即反映）、周囲文脈読み込み ON/OFF、および `idle` 時ショートカット（既定 `Ctrl + Shift + D`・カスタマイズ可）による選択語句プリフィル付き直接起動（クリップボード不使用・`0600` ローカル `AF_UNIX` IPC）
- **Google 日本語入力風の Shift 一時英数入力**：未確定のまま `Shift + 英字` で一時英数モードへ移行し、`Space`（変換開始）／`Enter`（確定）／`Backspace`（英字部分全削除）でかな入力へ復帰（例：`きょうはGitHub`）
- **種別変換ショートカット**：`F6`〜`F10` および `Ctrl + J / K / L` によるひらがな・カタカナ・英数変換（生ローマ字保持による復元対応）
- **文脈認識 Hybrid 変換（Phase 2 / 3.6 / 4A / 4B）**：
  - Accessibility API（オプトイン）でアクティブアプリのウィンドウタイトル（最大 200 文字）とカーソル前後テキスト（直前最大 **2,000 文字**・直後最大 200 文字）を取得（Chrome / Chromium 系 PWA 向け `AXManualAccessibility` 対応・3,000 文字超での `AXStringForRange` 部分取得（UTF-16 倍率 2）・$O(\text{limit})$ 局所スライス・10 万文字超 `AXValue` フォールバック安全弁・AX テキストからの未確定文字列剥離）
  - 権限未許可・Canvas アプリ・空欄時はメモリ上の確定履歴バッファ（最大 **2,000 文字**）へ自動フォールバック
  - **層別独立トリミング**：Zenzai ニューラル変換（既定 `zenz-v3.2-small`＋右文脈 ON・直前 40 文字の文境界／読点境界クリーン化済み左文脈・`topic` 注入は既定 OFF）、軽量ルールベース全文リランカー（直前 300 文字独立維持・`windowTitleWeight = 2.2` を含む語彙一致評価）、および安全ガード強化済み **自動文節リランカー（`AutoRerankingClausePostProcessor`・Phase 4B 既定 ON：走査幅 2,000 文字・距離減衰下限 `0.50`・2 文字部分一致下限 `2.2`）** を組み合わせた Hybrid 候補生成
  - 周囲テキスト（直前最大 2,000 文字・近傍優先収集による 48 枠枯渇防止）およびウィンドウタイトル由来のカタカナ語をステートレスに抽出し、入力読みに一致する語のみ変換前に動的辞書へ一時注入・`defer` で即時クリアする **動的カタカナ辞書注入（Phase 4A Step 4A-1 / 4A-2）**（完全メモリ完結・`InputContext.secure` 完全バイパス）
- **文節単位の変換・フォーカス移動・伸縮（Phase 3 / 3.5）**：
  - 初回一括変換で日本語文法に則った 2 段階パイプライン（`ClauseSegmenter`：未登録カタカナ語や入力揺れ由来の連続純カタカナ短断片結合ガード付き、3 文字以上同士の自然な 2 語分割は維持）により文節分割し、複数文節時は注目文節に太下線・非注目文節に細下線（TSM 標準属性 `mark(forStyle:at:)` 準拠）を表示（単一文節時は初回から候補ウィンドウ表示）
  - `←` / `→` で注目文節を移動し、未取得文節は前後文節表記を文脈合成したうえでバックグラウンドプリフェッチ再変換（表示のチラつきを防止）。Zenzai ON 時の単文節再変換（`reconvertClause`）および単文節初回変換では、Zenzai 結果の後ろへ軽量辞書候補を重複排除補完してリカバリ性を向上（1 位順位・複文節初回変換レイテンシ・`InputContext.secure` へ非干渉）
  - `Shift + ←` / `Shift + →` で注目文節の読み長を伸縮し、残余かな塊を自動再分割（固定英字区間を跨がない境界保護付き）
  - 候補ウィンドウは **注目文節先頭 → 未確定先頭 → マウスカーソル近傍 → メインスクリーン下部中央** の 4 段フォールバックで追従し、Spaces 切替時は非追従で自動非表示化

---

## 動作要件

- **OS**：macOS 14.0 以降（Metal GPU による Zenzai 推論のため Apple Silicon 推奨）
- **開発ツール**：Swift 6.1 以降（Xcode または Command Line Tools）

---

## 変換アーキテクチャ（Phase 2〜3 Hybrid・文節変換構成）

`App/`（`InputMethodKit` 層）は変換実装を直接扱わず、必ず `IMECore` の `ClauseAwareConverter`（`ContextAwareConverter`）プロトコル越しに変換を実行します。

```text
InputController (IMKInputController / TSM mark(forStyle:at:))
  └─ RuntimeServices (専用バックグラウンドキュー)
       ├─ ContextCollector ──▶ ContextAssembler（未確定文字列剥離）──▶ InputContext（揮発性メモリのみ）
       ├─ ClauseContextComposer（注目文節再変換・伸縮時の前後文節文脈合成）
       └─ WarmupPromotingConverter（非同期プリウォーム・自動昇格）
            ├─ [起動直後 / モデル未配置 / 破損時]
            │    ContextRerankingConverter（+ AutoRerankingClausePostProcessor 既定 ON）
            │      └─ AzooKeyConverter（デフォルト辞書 + ClauseSegmenter）
            └─ [バックグラウンド warmUpZenzai() 完了後に自動昇格]
                 ContextRerankingConverter（+ AutoRerankingClausePostProcessor 既定 ON）
                   └─ AzooKeyConverter（デフォルト辞書 + Zenzai / Metal + ClauseSegmenter）
                      ※昇格完了後、旧フォールバック変換器の参照を解放し辞書二重常駐を防止
```

- **`ContextRerankingConverter`**：直前テキスト（300 文字独立維持）・直後テキスト・ウィンドウタイトル・確定履歴フォールバックを用いた軽量ルールベースリランカー（平均 1ms 未満）。有理飽和式の部分一致スコアと共通トークン除外・境界チェックを備え、リランク後 1 位候補の文節境界をそのまま保持します。
- **`AzooKeyConverter` + Zenzai + `ClauseSegmenter`**：`ZenzaiConfiguration` / `ZenzaiModelLocator` を通じてローカル GGUF モデルで文脈連想を含むニューラル変換を行います（`ContextTextExtractor.trimPreceding(..., alignToSentenceBoundary: true)` による文境界・読点境界クリーン化済み左文脈、`zenz-v3.2` 系での右文脈自動有効化、メタタイトル誤爆防止のため `enableWindowTitleAsTopic` は既定 `false`・オプトイン維持、非対応モデルへの安全弁および破損モデル等でロード失敗時は通常辞書変換へ自動フォールバック）。初回一括変換結果は `ClauseSegmenter`（Stage 2 の連続純カタカナ短断片結合ガード付き：小書きカタカナ／長音始まり、または 2 文字以下の純カタカナ断片を結合し、3 文字以上同士の自然な 2 語分割は維持）で文節列（`[ConversionClause]`）へ分割します。また Zenzai ON 時の単文節再変換（`reconvertClause`）および単文節初回変換では、軽量辞書専用セッション（`lookupDictionaryCandidates`）の候補を Zenzai 結果の後ろへ重複排除して補完します（1 位順位・複文節初回変換レイテンシ・`InputContext.secure` バイパスへ非干渉）。
- **`ClausePostProcessor` / `AutoRerankingClausePostProcessor`（Phase 4B 安全ガード強化・高速化・本番既定 ON）**：初回一括変換・文節分割の直後に、軽量辞書（Zenzai オフ・独立セッション・特殊候補プロバイダ無効化）で形態素 CID 付き同音候補を補完し、文脈（走査幅 2,000 文字・距離減衰下限 `0.50`）と高確度一致した候補のみ 1 位を差し替えます（元 1 位を必ず第 2 候補に保持）。混ぜ書き・ひらがな崩れ禁止（ガード ①）、末尾連続ひらがな整合・形態素 CID による非サ変名詞サ変結合抑制・1 文字漢字単独抑制・2 文字部分一致下限 `2.2`（ガード ②）、および 2-gram 事前インデックス `PreparedContextSource`・事前スキップ・同一文内重複読みキャッシュにより、3 データセットすべてで Exact Loss 0・BW 悪化 0 を達成したため `WarmupPromotingConverter.makeDefaultHybrid` で本番既定 ON としました。
- **`WarmupPromotingConverter`**：変換リクエスト時はロックをアクティブ変換器参照の取り出しのみに使用するため、バックグラウンドのプリウォーム中も入力を待たせません。
- **機密入力欄バイパス**：`InputContext.isSecureField == true`（`InputContext.secure`）のときは、すべての層で文脈解析・動的カタカナ辞書注入・Zenzai 推論・リランキング・文節文脈合成（`ClauseContextComposer`）・文節後処理フック（`ClausePostProcessorRunner`）・履歴記録を完全にスキップします。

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

### 文節自動リランク補正（Step 3-3）の定量検証結果（既定 OFF 据え置きの根拠）

`zenz-v3.2-small-Q5_K_M.gguf`（右文脈 ON・`requestRichCandidates: false`・`inferenceLimit: 3`・`-c release --traits Zenzai`）で、`NoOpClausePostProcessor`（OFF）と `AutoRerankingClausePostProcessor`（ON）を 36 問および Wikipedia 300 問で比較検証しました。

| データセット | OFF Exact (CER) | ON Exact (CER) | Win / Loss | 定常レイテンシ mean (差分) | 発火件数 |
|---|---:|---:|---:|---:|---:|
| **36 問** (`eval_dataset.json`) | 32/36 (88.9%, 1.51%) | 32/36 (88.9%, 1.51%) | 0 / 0 | 12.35 → 13.19 ms (+0.84 ms) | 0 文 |
| **Wikipedia 300 問** (`eval_dataset_wiki_300.json`) | 213/300 (71.0%, 3.30%) | 210/300 (70.0%, 3.37%) | 0 / 3 | 33.11 → 38.43 ms (+5.31 ms) | 4 文 (4 文節) |

- 追加の Oracle 診断により、300 問の誤答 87 件（単一文節修正可能 66 文・個別評価 86 文節）について軽量辞書（Zenzai オフ）上位 20 件への正解出現率は **80.2%（69/86 文節）** と高い一方、文脈語彙一致（`expectedBoost > 0`）となるケースは単一文節修正可能文で **0/50 件**（全体でも `wp007` 1 文節のみ）、36 問でも **0/3 件** でした。
- 実運用を模した **数文節チャンク逐次変換シミュレーション（Wikipedia 300 問）** でも同様の傾向を確認しました：
  - **2 文節チャンク・新規入力（833 チャンク）**: `zenzai` 196/300 (65.3%, 14.67 ms) / `hybrid` 196/300 (65.3%, 14.62 ms) / `hybrid+Step3-3` 193/300 (64.3%, Win 0 / Loss 3, 16.61 ms)（候補 1 件のみ率 76.0%）
  - **2 文節チャンク・文中編集（833 チャンク）**: `zenzai` / `hybrid` ともに 203/300 (67.7%, 約 19.1 ms) / `hybrid+Step3-3` 200/300 (66.7%, Win 0 / Loss 3, 21.22 ms)
  - **1 文節チャンク・新規入力（1,537 チャンク）**: `zenzai` 193/300 (64.3%, 10.33 ms) → `hybrid` 194/300 (64.7%, Win 1 / Loss 0, CER -0.06pt, 10.32 ms)（候補 1 件のみ率 68.3%）
  - 全シナリオを通じて既存 `hybrid`（`zenz-v3.2-small`＋右文脈 ON＋`ContextRerankingConverter`）は追加レイテンシ実質 0.0 ms・Exact Loss 0 件（一括変換 213/300・Win +1、1 文節逐次 194/300・Win +1）で安定動作しました。
- すなわち現行 `hybrid` が文脈一致語をすでにほぼ取り切っており、語彙一致ベースの自動差し替えによる Exact Match 改善の理論上限は +0 件（かつ複合語分断による過補正リスクあり）であるため、`AutoRerankingClausePostProcessor` はオプトイン拡張として残し、**本番既定は `NoOpClausePostProcessor`（OFF）を維持**しています。軽量辞書の高い単文節カバレッジは、ユーザーが注目文節を選択して展開する文節再変換 UI（Step 3-1 / 3-2）で活用します。
- **Phase 3.5（日本語文法ベース文節分割）後の 300 問再検証**：`ClauseSegmenter` の 2 段階パイプライン導入により、読み・表記連結不変条件 300/300（100%）を維持したまま `len >= 12` を `135 → 22 件 (-83.7%)`、`len >= 15` を `52 → 5 件 (-90.4%)`、文中読点出現を `6 → 0 回` に改善（`len <= 2` 割合は `4.62% → 5.02%`）し、Oracle の軽量辞書ヒット率も **80.23% → 84.88%**（理論上限 Exact **90.33% → 91.67%**）へ向上しました。一方、自動リランカー ON では混ぜ書き・ひらがな崩れ候補の誤昇格により **0 Win / 4 Loss**（Exact 71.0% → 69.7%）となったため、引き続き既定 OFF を維持しています（全 171 テスト通過）。

### Phase 3.6（Zenzai 左文脈クリーン化）3 データセット 2×2 アブレーション実測結果

`zenz-v3.2-small-Q5_K_M.gguf`（右文脈 ON・`hybrid`・自動文節リランカー OFF 固定・`-c release --traits Zenzai`）で、`enableWindowTitleAsTopic = false` 既定化と `ContextTextExtractor.trimPreceding` の文境界・読点境界トリミング（Step 0 直前文境界・閉じ括弧保護 → Step 1 文境界 `。！？\n`・残余 ≥ 4 文字 → Step 2 読点 `、`・先頭ドロップ ≤ 10 文字限定 → Step 3 末尾 40 文字フォールバック）を適用した **Phase 3.6（V3c）** と現行（V0）を比較しました。

| データセット | 現行（V0）Exact / CER | Phase 3.6（V3c）Exact / CER | 主な変化 |
|---|---:|---:|---|
| **`eval_dataset_wiki_300.json`**（300 問） | 213/300 (71.0%) / 3.30% | **215/300 (71.7%) / 3.17%** | `wiki_title_hit` 含む全カテゴリで副作用なし（`67→70/100`） |
| **`eval_dataset_longform_v1.json`**（40 文） | 26/40 (65.0%) / 1.98% | **27/40 (67.5%)** / 2.35% | `tech` ジャンル `9/13 → 11/13` 改善（タイトル語上書き解消） |
| **ローカル実在小説テキスト**（23 文） | 5/23 (21.7%) / 8.24% | **5/23 (21.7%) / 7.91%** | メタタイトル崩壊解消・p95 `78.59ms → 67.60ms` |

- `ContextRerankingConverter` の `windowTitleWeight = 2.2` は独立して維持しつつ、Zenzai `\u{EE04}` への常時注入のみ既定無効化しています。単体テストは **176 tests in 18 suites 全通過**、実機ビルド配置・動作確認完了済みです。

### Phase 4A（Step 4A-2：カーソル前文脈 2,000 文字拡張＆層別トリミング）検証サマリー

カーソル前文脈の取得幅および `CommittedHistoryBuffer` 上限を 300 文字 → **2,000 文字** へ拡張しつつ、消費層ごとに独立した上限（Zenzai 左文脈 40 文字＋文境界、リランカー 300 文字独立維持、動的カタカナ辞書 2,000 文字・近傍 300 文字優先収集で 48 枠枯渇防止）と AX 部分取得最適化（`defaultPartialFetchThreshold = 3_000`・UTF-16 倍率 2・$O(\text{limit})$ 局所スライス・10 万文字超 `AXValue` フォールバック安全弁）を適用しました。

- **ローカル長文コーパス（178 文・約 6,943 文字、`zenz-v3.2-small`＋動的カタカナ辞書 ON、`--anonymize` 集計）**：
  - `historyMax = 300` → `1000` / `2000` で Exact `85/178 (47.8%) → 89/178 (50.0%)`（**Win 4 / Loss 0 / Net +4**）、CER `4.79% → 4.60%`（**-0.19pt**）
  - 帯域別カタカナ再登場語正答率：`300 文字以内` `41/42 (97.6%)` 維持、**`301〜2,000 文字` `11/14 (78.6%) → 14/14 (100.0%)`**、`全既出合算` `54/59 (91.5%) → 57/59 (96.6%)`
  - レイテンシ p50 `35.97 → 34.56 ms` / p95 `77.60 → 77.23 ms`（悪化なし）、`eval_dataset_longform_v1.json`（40 文）も Win 0 / Loss 0 で完全無退行
- **実機計測（`./Scripts/probe_context.sh --installed`）**：
  - テキストエディット（`partialRange=true`）：`--max-preceding 300` 定常 `1.02〜1.62 ms`、`--max-preceding 2000` で `precedingLen=2000`・定常 `1.03〜2.29 ms`
  - Chrome 機密入力状態：`status=secureSkipped` / `precedingLen=0` / 定常 `0.01〜0.04 ms`
- 単体テストは **194 tests in 19 suites 全通過** です。

### Phase 4B / 4B.1（自動文節リランカーの安全ガード強化・3 層高速化・本番既定 ON 化）検証サマリー

Step 3-3 時点で既定 OFF としていた `AutoRerankingClausePostProcessor` に対し、既知 Loss パターンを根絶する安全ガード ①〜③ と 3 層高速化を導入し、`WarmupPromotingConverter.makeDefaultHybrid` で本番既定 ON 化しました（`ContextRerankingConfiguration.default` の 300 文字・`proximityFloorRatio = 0.90` は独立維持）。

- **確定本番既定パラメータ**：走査幅 `maxPrecedingScanLength = 2_000`、`proximityFloorRatio = 0.50`、`minimumTwoCharPartialPromotionBoost = 2.2`
- **安全ガード強化**：
  - **ガード ①（Phase 4B）**：元 1 位より内容語文字（漢字・カタカナ・英字）が減少しひらがなが増加する混ぜ書き・ひらがな崩れ候補を禁止し、元 1 位内容語トークンの真の部分文字列となる分断サブトークンを加点対象から除外
  - **ガード ②（Phase 4B）**：末尾連続ひらがな列（付属語・活用語尾）の厳密整合、形態素 CID（`ClauseMorphemeInfo`）による非サ変名詞への不自然なサ変結合抑制（表層フォールバック併用）、日本語混在語の語尾途中切り全文一致防止、内容語 1 文字以下候補の単独昇格抑制、2 文字内容語部分一致の下限ブースト `2.2`
  - **ガード ③（Phase 4B.1・多ジャンル検証に基づくピンポイント補強）**：
    1. 全ひらがな→内容語の語尾ドロップ例外の厳格化（2 文字内容語は近傍 300 文字以内／タイトルまたは複数回出現に限定）
    2. 2 文字漢字の複合語内部分文字列（`[漢][AB]` / `[AB][漢][漢]`）除外＋遠方（300 文字超）単発全文一致への `2.2` 閾値整合
    3. ASCII 英数字含有読みの事前スキップ＋ASCII 大小文字差のみ候補の昇格禁止
- **3 層高速化**：軽量辞書専用 `ConvertRequestOptions`（`specialCandidateProviders: []`, `N_best <= 6`）と独立一時セッションによる `zenz?.endSession()` 回避、揮発性 2-gram 事前インデックス `PreparedContextSource`（O(1) 事前棄却）、無内容文脈・純機能語ひらがな文節スキップ・同一文内重複読みキャッシュ・内容語文節優先キャップ
- **Phase 4B.1 全 5 データセット検証結果（`zenz-v3.2-small`＋右文脈 ON・動的カタカナ辞書 ON・履歴 2,000 文字・`-c release --traits Zenzai`、外部コーパスはすべて `--anonymize` 集計）**：

| データセット | Phase 4A（OFF / Cond B） | Phase 4A+4B.1（ON / Cond C） | Win / Loss | BW 改善/悪化 | CER 変化 | 読み連結 / 第 2 候補保持 |
|---|---:|---:|---:|---:|---:|---:|
| **`eval_dataset_wiki_300.json`** (300) | 215/300 (71.7%) | **215/300 (71.7%)** | **0 / 0** | **0 / 0** | `3.17% → 3.17%` | 300/300・0/0 (100%) |
| **`eval_dataset_longform_v1.json`** (40) | 27/40 (67.5%) | **28/40 (70.0%)** | **1 / 0** | **2 / 0** | `2.35% → 2.16%` (-0.19pt) | 40/40・3/3 (100%) |
| **ローカル長文小説コーパス** (178, `--anonymize`) | 89/178 (50.0%) | **91/178 (51.1%)** | **2 / 0** | **3 / 0** | `4.60% → 4.45%` (-0.15pt) | 178/178・5/5 (100%) |
| **現代 Web 記事コーパス** (173, `--anonymize`) | 111/173 (64.2%) | **112/173 (64.7%)** | **1 / 0** | **1 / 1** | `2.16% → 2.10%` (-0.06pt) | 173/173・3/3 (100%) |
| **フォーマル話し言葉コーパス** (175, `--anonymize`) | 86/175 (49.1%) | **89/175 (50.9%)** | **3 / 0** | **6 / 0** | `3.25% → 3.06%` (-0.19pt) | 175/175・10/10 (100%) |
| **5 データセット合算（全 866 文）** | **528/866 (61.0%)** | **535/866 (61.8%)** | **7 / 0** | **12 / 1** | 長文 4 本すべて改善 | **866/866・21/21 (100%)** |

- **合算結果**：全 5 データセット（866 文）すべてで **Exact Loss = 0**（**Win 7 / Loss 0 / Net +7**、**BW 改善 12 vs 悪化 1**）、長文 4 データセットすべてで CER 改善、構造不変条件（読み連結 `866/866`・第 2 候補元 1 位保持 `21/21`）**100%**。単体テスト **204 tests in 19 suites 全通過**、実機ビルド配置完了済みです。

### 文脈取得の実機計測（本文非出力 CLI）

ウィンドウタイトルや入力本文を 1 文字も出力せず、取得成否・文字数・`AXSecureTextField` 判定・所要時間（ms）のみを確認できます。

```bash
# 配置済み KotoType バイナリで 3 秒後に連続計測（デフォルト: maxPreceding=2000 / 10 回）
./Scripts/probe_context.sh --installed --delay 3 --watch

# 300 文字 vs 2,000 文字の比較計測
./Scripts/probe_context.sh --installed --delay 3 --watch --max-preceding 300
./Scripts/probe_context.sh --installed --delay 3 --watch --max-preceding 2000
```

---

## プライバシー・セキュリティ方針

- **完全ローカル・無通信**：`App/Resources/KotoType.entitlements` に通信権限を持たせず、`URLSession` 等の外部通信コードを一切含みません。
- **機密入力欄の厳格な除外**：`IsSecureEventInputEnabled()` が真、またはフォーカス要素（および直近親要素）が `AXSecureTextField` のときは、文脈取得・Zenzai 推論・リランキング・文節文脈合成・文節後処理フック・確定履歴記録を完全にスキップします。
- **取得文脈の揮発性**：Accessibility API で取得したテキストやウィンドウタイトル、確定履歴バッファはメモリ上のみで扱い、ディスク保存やログ出力を行いません。
- **個人データ・モデルの分離**：ローカルモデルやユーザー設定・辞書（`user_dictionary.tsv`・`romaji_custom.tsv`・`settings.json`）は `~/Library/Application Support/KotoType/` 配下に分離し、Git リポジトリへは含めません。

---

## ロードマップ

- [x] **Phase 1**：最小 IME の器・Shift 一時英数・`F6`〜`F10` / `Ctrl+J/K/L` 種別変換・文脈コレクター（Chrome / Gemini 対応・`--probe-context` 計測）
- [x] **Phase 2**：軽量文脈リランカー＋Zenzai Hybrid 統合・非同期プリウォーム＆自動昇格・`zenz-v3.2-small`＋右文脈 ON 昇格・固定証明書署名＆インプレース配置の実機検証
- [x] **Phase 3**：文節単位変換（初回一括変換・`←` / `→` フォーカス移動＆プリフェッチ再変換・`Shift + ←` / `→` 文節伸縮・前後文節文脈合成・TSM 標準属性下線＆候補ウィンドウ 4 段フォールバック・Step 3-3 オプトイン後処理基盤と 36/300 問定量評価）
- [x] **Phase 3.5**：日本語文法に則った文節区切り改善（`ClauseSegmenter` Stage 1 `mid == 17` S1〜S4 展開＋連結不変検証、Stage 2 B0〜B3 境界判定＋過細分化防止ガード、300 問診断・Oracle 改善・自動リランカー既定 OFF 維持確認・全 171 テスト通過）
- [x] **Phase 3.6**：Zenzai 左文脈クリーン化（`enableWindowTitleAsTopic` 既定 `false` 化、`ContextTextExtractor.trimPreceding` の文境界・読点ドロップ ≤ 10 文字トリミング追加と `AzooKeyConverter.resolveZenzaiMode` 適用、3 データセット 2×2 アブレーション実測・全 176 テスト通過・実機確認完了）
- [x] **Phase 4A（Step 4A-1）**：周囲テキスト・ウィンドウタイトル由来カタカナ語のステートレス・入力読みスコープ動的辞書注入（`ContextKatakanaExtractor`＋`AzooKeyConverter` 一時注入＆`defer` 即時クリア・`InputContext.secure` 完全バイパス、3 データセット全 Loss 0・ローカル実在小説テキスト 300 文字窓内カタカナ再登場語 `50%→100%` / CER `-0.64pt`・全 189 テスト通過）
- [x] **Phase 4A（Step 4A-2）**：カーソル前文脈の取得幅・履歴フォールバック上限の 2,000 文字拡張と層別独立トリミング（Zenzai 40 文字＋文境界、リランカー 300 文字維持、動的カタカナ辞書 2,000 文字・近傍優先収集で 48 枠枯渇防止）、AX 部分取得最適化（閾値 3,000・UTF-16 倍率 2・$O(\text{limit})$ 局所スライス・10 万文字超 `AXValue` 安全弁）、長文コーパス `301〜2,000 文字` 帯域 `78.6%→100.0%`（Win 4 / Loss 0・CER `-0.19pt`）・実機 `probe_context.sh` 計測確認（`precedingLen=2000` 定常 `1.03〜2.29 ms`）・全 194 テスト通過
- [x] **Phase 4B / 4B.1**：自動文節リランカー（`AutoRerankingClausePostProcessor`）の安全ガード強化（ガード ① 混ぜ書き禁止・分断サブトークン除外、ガード ② 末尾連続ひらがな整合・形態素 CID 非サ変結合抑制・1 文字漢字単独抑制・2 文字部分一致下限 `2.2`、Phase 4B.1 ガード ③ 全ひらがな→2 文字内容語の語尾ドロップ例外厳格化・2 文字漢字の複合語内部分文字列 `[漢][AB]`/`[AB][漢][漢]` 除外＋遠方単発全文一致への `2.2` 閾値整合・ASCII 英数字読みスキップ＆大小文字差のみ昇格禁止）、3 層高速化（軽量辞書専用オプション・独立セッション・2-gram 事前インデックス `PreparedContextSource`・事前スキップ・同一文内キャッシュ）、本番既定 ON 化（走査幅 2,000 文字・`proximityFloorRatio = 0.50`・`minimumTwoCharPartialPromotionBoost = 2.2`、全文リランカー本体は 300 文字維持）、全 5 データセット（866 文）で Exact Loss 0・Win 7 / Loss 0・BW 改善 12 vs 悪化 1・構造不変条件 100%・全 204 テスト通過・実機配置完了
- [x] **Phase 4C（Step 4C-1 / 4C-2 / 4C-3）**：軽量共有モジュール `KotoTypeStorage` 分離、ローカルユーザー辞書（`user_dictionary.tsv`・10,000 件 / 2 MB・9 品詞 CID/MID・入力読みスコープ注入＆2 位以降補完・機密欄完全バイパス）、周囲文脈読み込み ON/OFF（`settings.json`）、別プロセス設定アプリ `KotoTypeSettings.app`（`ZenzBackend.framework` 非リンク・3 重自動反映）、辞書直接起動ショートカット（既定 `Ctrl+Shift+D`・2 段構え選択語句プリフィル・`0600` ローカル `AF_UNIX` IPC）、および他 IME 辞書インポート（Google 日本語入力 / Microsoft IME / macOS テキスト辞書 / macOS `.plist` 自動判別・プレビュー確認シート・TOCTOU 再照合付き 1 回 atomic 非破壊マージ）を実装
- [x] **Phase 4D（Step 4D-1 / 4D-2）**：「入力・キー操作」タブ新設、ローマ字入力／JIS かな標準配列（全 48 物理キー・濁点／半濁点 NFC 後置合成）の切替と `idle` 境界安全反映、およびローマ字カスタム（`romaji_custom.tsv`・1,000 件 / 256 KB・コメント保持編集、`RomajiRuleTable` オーバーレイ＆最長一致バックトラック・`flushUnit()` テーブル照合、世代番号キャッシュ O(1) 即時反映、かな入力選択時グレーアウト）を実装

---

## 関連ドキュメント

- [SPEC.md](SPEC.md) — アーキテクチャ・機能仕様・テスト／ビルド仕様の詳細
- [RULES.md](RULES.md) — 開発・プライバシー・コーディング規約
