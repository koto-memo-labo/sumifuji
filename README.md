<p align="center">
  <img src="App/Resources/sumifuji.png" width="96" alt="SumiFuji アイコン">
</p>

<h1 align="center">SumiFuji（墨藤）</h1>

<p align="center">
  macOS 専用の完全ローカル・無通信・文脈認識型日本語 IME
</p>

---

## SumiFuji が目指しているもの

プログラミング、技術記事、ビジネスメール、創作、AI チャット——。
日常的にジャンルの異なる文章を行き来していると、「さっき書いた言葉や、今書いている文章の文脈から察してほしい単語が出てこない」という小さなストレスが積み重なります。

SumiFuji（墨藤）は、そうした変換のフラストレーションを解消するために生まれた **macOS 専用の完全ローカル・文脈認識型日本語 IME** です。

- **「今書いている文章」を察して変換する**：カーソル前後のテキストやウィンドウタイトル、直前の入力履歴を手がかりに、ニューラル変換（Zenzai）と軽量リランカー、動的カタカナ語抽出を組み合わせることで、同音異義語やその文書特有の固有名詞・カタカナ語を自然に変換します。
- **文脈を読むからこそ、完全ローカル・無通信**：周囲の文章を扱う IME だからこそ、入力内容が外部へ送信される不安をゼロにしたいと考えました。ネットワーク権限を持たず、推論も辞書もすべて自分の Mac 上だけで完結し、パスワード入力欄では文脈処理そのものを完全にバイパスします。
- **意図どおりに操れる入力体験**：ライブ変換ではなく、スペースキーによる明示的な変換と文節単位のフォーカス移動・伸縮を採用しています。Google 日本語入力風の Shift 一時英数や JIS かな入力、ローマ字カスタム、他 IME からのユーザー辞書インポートも備え、日常の執筆環境に無理なく馴染む操作感を目指しています。

> **フル機能を使うための 2 つの設定（どちらも任意・オプトイン）**
>
> SumiFuji は初期状態のままでも基本入力・変換（直前の確定履歴フォールバック含む）が動作しますが、文脈認識 Hybrid 変換をフル活用するには以下を設定してください。
>
> 1. **アクセシビリティ権限を ON にする**：カーソル前後のテキストやウィンドウタイトルを読み取るため、**システム設定 → プライバシーとセキュリティ → アクセシビリティ** で `~/Library/Input Methods/SumiFuji.app` を許可してください（権限を許可しても通信は一切行わず、パスワード入力欄では文脈取得を完全にバイパスします）。
> 2. **ローカル GGUF モデルを配置する**：Zenzai ニューラル変換を使う場合は、入手済みの GGUF モデル（推奨：`zenz-v3.2-small-Q5_K_M.gguf`）を所定のフォルダへ配置してください。
>
> 詳しい手順は「[ビルドとインストール](#ビルドとインストール)」および「[ローカル GGUF モデルの配置（任意）](#ローカル-gguf-モデルの配置任意)」を参照してください。

---

## 主な機能

### 文脈認識 Hybrid 変換
- **Zenzai ニューラル変換＋軽量リランカーのハイブリッド構成**：`AzooKeyKanaKanjiConverter` を基盤に、ローカル GGUF モデルによるニューラルかな漢字変換（Zenzai / Metal GPU）と、軽量ルールベース文脈リランカー・安全ガード付き自動文節リランカーを組み合わせて変換精度を高めます。
- **周囲の文章・タイトルからの文脈取得（オプトイン）**：macOS Accessibility API を通じてアクティブアプリのウィンドウタイトル（最大 200 文字）とカーソル前後テキスト（直前最大 2,000 文字・直後最大 200 文字）を参照します。Chrome / Chromium 系 PWA（Gemini 等）や長文エディタにも対応し、権限未許可や取得不可アプリではメモリ上の直近確定履歴（最大 2,000 文字）へ自動フォールバックします。
- **文書内カタカナ語の動的反映**：カーソル前後やウィンドウタイトルに登場したカタカナ語をメモリ上で抽出し、入力読みと一致する語のみを一時的に変換候補へ反映します（変換直後に即時クリア）。
- **高速起動と自動昇格**：起動直後は軽量リランカー単体で即座に応答し、バックグラウンドで GGUF ロードと Metal 初期化が完了すると自動で Hybrid 変換へ切り替わります。

### 明示的なスペース変換と文節編集
- **スペースキー変換＆文節操作**：ライブ変換は行わず、スペースキーで明示的に変換します。`←` / `→` で注目文節を移動し、`Shift + ←` / `Shift + →` で文節の区切りを 1 文字単位で伸縮できます。単文節変換および文節再変換では最大 45 件（9 件/ページ × 5 ページ相当）まで候補を展開でき、Zenzai 有効時も上位候補を保護しつつ標準辞書候補（BOS 連接あり）を優先マージすることで同音異義語の候補欠落を防ぎます。
- **日本語入力時の全角・和文記号と単体括弧補完**：ローマ字入力時の主要記号（`! ? () [] {} : ; - ~ ' " ¥ \` 等）は Google 日本語入力 / macOS 標準 IM 準拠の全角・和文記号（`！ ？ （ ） 「 」 ｛ ｝ ： ； ー 〜 ’ ” ￥ ＼` 等）として未確定保持され（`n'`→`ん` 維持）、単体の全角括弧（`（` `）` `｛` `｝`）は `Space` 変換で半角括弧（`(` `)` `{` `}`）候補にも切り替えられます。
- **Google 日本語入力風の Shift 一時英数**：かな未確定のまま `Shift + 英字` を押すと一時英数モードへ移行し、記号・数字を含めて半角のまま入力できます（例：`きょうはGitHub`・`GPT-4`）。`Space`（変換）／`Enter`（確定）／`Backspace`（英字部分全削除）でかな入力へ戻ります。
- **種別変換ショートカット**：`F6`〜`F10` および `Ctrl + J / K / L` でひらがな・カタカナ・英数へ切り替えられます（文節変換中は注目文節のみへ適用、和文記号や生ローマ字の復元・大小文字循環に対応）。

### 入力方式とキー操作のカスタマイズ
- **ローマ字入力 / JIS かな標準配列の切替**：設定アプリの「入力・キー操作」タブから、IME を再起動せずに切り替えられます（JIS かな入力時は濁点・半濁点の自動合成に対応）。
- **数字の入力幅設定（半角既定／全角切替）**：設定アプリの「入力・キー操作」タブから、日本語入力時の数字（`0-9`）を半角・全角のどちらで入力するかを IME 再起動なしで切り替えられます（ローマ字入力および JIS かな入力のテンキー数字に適用。ローマ字カスタムが最優先され、`Shift` 一時英数中は半角を維持します）。
- **ローマ字カスタム（`romaji_custom.tsv`）**：独自の打鍵→出力ルールを TSV で管理でき、設定画面の GUI または直接編集で即座に反映されます。
- **ユーザー辞書直接起動ショートカット**：未入力状態から `Ctrl + Shift + D`（カスタマイズ可）で設定アプリのユーザー辞書登録画面を直接開けます。クリップボードを使わずに選択中のテキストを単語欄へプリフィルできます。

### ローカルユーザー辞書・他 IME インポート・別プロセス設定アプリ
- **ローカル完結のユーザー辞書（`user_dictionary.tsv`）**：最大 10,000 件・9 品詞に対応し、設定アプリからの編集・TSV 直接編集のいずれも IME 再起動なしで自動反映されます。
- **他 IME 辞書の非破壊インポート**：Google 日本語入力（Mozc）・Microsoft IME（UTF-16 / UTF-8 / 条件付き Shift_JIS）・macOS テキスト辞書・macOS 標準ユーザ辞書（`.plist`）を自動判別し、プレビュー確認のうえ重複を除外して追記できます。
- **軽量な別プロセス設定アプリ（`SumiFujiSettings.app`）**：入力メニューの「SumiFuji 設定…」から起動し、ウィンドウを閉じると即座に終了して常駐メモリを消費しません（周囲文脈読み込みの ON/OFF もここから切り替えられます）。

> 各機能のアルゴリズム・データ形式・制約事項の詳細は [SPEC.md](SPEC.md) を参照してください。

---

## 動作要件

- **OS**：macOS 14.0 以降（Metal GPU による Zenzai 推論のため Apple Silicon 推奨）
- **開発ツール**：Swift 6.1 以降（Xcode または Command Line Tools）

---

## ビルドとインストール

ビルド・アイコン生成・バンドル組み立て・署名・配置・リロードは [`Scripts/build_and_install.sh`](Scripts/build_and_install.sh) で一括実行できます。

### 1. ローカルコード署名証明書の作成（推奨）

再ビルドのたびに macOS のアクセシビリティ権限（TCC）が失効するのを防ぐため、キーチェーンアクセスでローカルのコード署名証明書を作成しておくことを推奨します。

1. 「キーチェーンアクセス」を開く
2. メニューから **証明書アシスタント → 証明書を作成...** を選択
3. 以下の設定で作成：
   - **名前**：`SumiFuji Local Dev`
   - **固有名のタイプ**：自己署名ルート
   - **証明書のタイプ**：コード署名

`build_and_install.sh` は次の優先順位で署名証明書を自動解決します：
1. 環境変数 `SUMIFUJI_CODESIGN_IDENTITY`（証明書名または SHA-1 ハッシュ。`"-"` 指定で明示アドホック）
2. キーチェーン上の `"SumiFuji Local Dev"`
3. 未検出時はアドホック署名（`"-"`）へフォールバック

固定証明書を使用した場合、`--timestamp=none` により Designated Requirement が CDHash 非依存となり、再ビルド後もアクセシビリティ権限が維持されます。

### 2. ビルド・配置の実行

```bash
# Release 構成でビルド・署名・配置・自動リロード（通常開発・更新時のデフォルト）
./Scripts/build_and_install.sh

# 初回導入時や macOS の入力ソース一覧へ明示的に再登録したい場合
./Scripts/build_and_install.sh --register

# Debug 構成でビルドする場合
./Scripts/build_and_install.sh --debug

# 配置後の入力ソース自動リロードをスキップする場合
./Scripts/build_and_install.sh --no-reload
```

スクリプト内部では以下を自動実行します：
- `swift build --package-path App --build-system swiftbuild` による `SumiFuji`（`Zenzai` Trait 有効）および `SumiFujiSettings` のビルド
- [`Scripts/generate_icons.sh`](Scripts/generate_icons.sh) による `App/Resources/sumifuji.png` からの `AppIcon.icns`（本体・設定アプリ用）および Retina 対応 `MenuIcon.tiff` の自動生成・同梱
- `Contents/Resources/` への `Info.plist`・ローカライズ文字列・辞書リソースバンドル（`*.bundle`）配置
- `Contents/Frameworks/` への `ZenzBackend.framework` 同梱および `Contents/Helpers/SumiFujiSettings.app` 同梱（設定アプリが `ZenzBackend.framework` にリンクしていないことも自動検証）
- 内側（`Frameworks` → `SumiFujiSettings.app`）から外側（`SumiFuji.app`）への明示署名と `otool` / `codesign --verify` 検証
- `~/Library/Input Methods/SumiFuji.app` へのインプレース配置（`rsync -a --delete`）と必要に応じた TIS 登録・自動リロード

### 3. 初回セットアップ（macOS 設定）

- **入力ソースの追加**：初回配置後にメニューバーへ表示されない場合は、**システム設定 → キーボード → テキスト入力 → 入力ソース「編集...」** から「SumiFuji」を追加してください（初回のみ再ログインが必要な場合があります）。
- **アクセシビリティ権限（任意・オプトイン）**：ウィンドウタイトルやカーソル前後テキストの取得を使う場合のみ、**システム設定 → プライバシーとセキュリティ → アクセシビリティ** で `~/Library/Input Methods/SumiFuji.app` を許可してください。未許可でも IME の基本入力・変換・履歴フォールバックはそのまま動作します。

---

## ローカル GGUF モデルの配置（任意）

SumiFuji は完全ローカル・無通信設計のため、**リポジトリおよび `.app` バンドルに GGUF モデルを同梱せず、自動ダウンロードも行いません**。

Zenzai ニューラル変換を有効化したい場合は、入手済みの GGUF モデル（推奨既定：`zenz-v3.2-small-Q5_K_M.gguf`、後方互換：`zenz-v3.1-small.gguf`）を以下の場所へ手動配置してください。

> **モデル利用時の注意**：GGUF モデルファイルは SumiFuji 本体の MIT License の対象外です。各モデルの**配布元が定めるライセンス条件を各自でご確認のうえ**入手・配置してください。

```bash
mkdir -p "$HOME/Library/Application Support/SumiFuji/Models"
cp /path/to/zenz-v3.2-small-Q5_K_M.gguf "$HOME/Library/Application Support/SumiFuji/Models/zenz-v3.2-small-Q5_K_M.gguf"
```

### モデル探索の優先順位

1. **環境変数 `SUMIFUJI_ZENZAI_MODEL_PATH`**（設定時はそのパスのみ検証し、無効なら別モデルを誤読せずフォールバック）
2. **既定モデル**：`~/Library/Application Support/SumiFuji/Models/zenz-v3.2-small-Q5_K_M.gguf`（`zenz-v3.2` 系では右文脈を自動有効化）
3. **後方互換モデル**：`~/Library/Application Support/SumiFuji/Models/zenz-v3.1-small.gguf`（右文脈非対応モデルでは安全弁として右文脈を自動無効化）
4. **フォールバック探索**：上記が存在しない場合、同ディレクトリ配下の読み取り可能な `.gguf` ファイルを名前順で 1 件選択

> モデルが未配置または破損している場合でもエラーは出さず、軽量ルールベース文脈リランカー単体でそのまま動作します。

---

## プライバシーとセキュリティ

- **完全ローカル・無通信**：`App/Resources/SumiFuji.entitlements` および `App/SettingsResources/SumiFujiSettings.entitlements` に通信権限を持たせず、`URLSession` 等の外部通信コードを一切含みません。
- **機密入力欄の完全バイパス**：`IsSecureEventInputEnabled()` が真、またはフォーカス要素（および直近親要素）が `AXSecureTextField` のときは、文脈取得・動的カタカナ辞書注入・ユーザー辞書・Zenzai 推論・リランキング・文節文脈合成・文節後処理・選択語句プリフィル・確定履歴記録をすべてスキップします。
- **取得文脈の揮発性**：Accessibility API で取得した周囲テキスト・ウィンドウタイトル・確定履歴バッファはメモリ上のみで扱い、ディスク保存やログ出力を行いません。
- **個人データ・モデルの分離**：ローカルモデルやユーザー設定・辞書（`user_dictionary.tsv`・`romaji_custom.tsv`・`settings.json`）はすべて `~/Library/Application Support/SumiFuji/` 配下に分離し、Git リポジトリへは含めません。

---

## アーキテクチャ概要

`App/`（`InputMethodKit` 層）は変換実装を直接扱わず、純粋 Swift パッケージ `Packages/IMECore` のプロトコル越しに変換を実行します。設定アプリ `SumiFujiSettings` は `Foundation` のみ依存の `SumiFujiStorage` モジュールだけを共有し、`ZenzBackend.framework` へ依存しない軽量構成としています。

```text
SumiFuji.app (IMKInputController)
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
```

> モジュール構成・Swift Package Traits・ディレクトリ構造・各種安全ガードの詳細は [SPEC.md](SPEC.md) を参照してください。

---

## テスト・ベンチマーク・文脈プローブ

### 単体テスト（高速・Trait なし）

`Packages/IMECore` の Zenzai バックエンドは opt-in Trait となっているため、通常開発時は C++ 相互運用なしで高速にテストを実行できます（最新実測：全 302 tests / 24 suites 通過）。

```bash
./Scripts/run_tests.sh
```

> Command Line Tools 環境では `TestingMacros` プラグインパスを自動付与します。追加引数はそのまま `swift test` へ転送されます。

### ベンチマーク結果

#### 1. MCK-Bench 400（文脈依存かな漢字変換：400 大問・931 文）

- **出典**：[MCK-Bench 400（xoughn/mck-bench）](https://huggingface.co/datasets/xoughn/mck-bench)（[Exner](https://exner.jp/) 公開ベンチマーク、MIT License、2026-12-23 修正反映版 / commit `831aa92b` 取得・データ本体は Git 追跡外）
- **評価条件**：公式採点スクリプト（`score.py`：NFKC 正規化・複数許容解、主指標：大問正解率、従指標：文ごと正解率 8 ジャンル単純平均 macro・ブートストラップ 1,000 回 95% 信頼区間）、Release ビルド（`-c release --traits Zenzai`）/ `zenz-v3.2-small-Q5_K_M.gguf`（右文脈 ON）/ Metal GPU / Apple M4
- ※数値はハードウェア・OS・モデル・負荷状況に依存する参考値です。他 IME との参考比較は、条件差・データセット版差による誤解を避けるため本表へ含めず、公式リポジトリ（[xoughn/mck-bench](https://huggingface.co/datasets/xoughn/mck-bench)）を参照してください。

| 構成 | 文脈 | 大問正解率 (400) [95% CI] | 文ごと正解率 macro [95% CI] | CER [95% CI] | 定常平均 / p95 (ms) |
|---|---|---:|---:|---:|---:|
| `plain`（辞書のみ） | なし | 8.00% (32/400) `[5.5, 10.8]` | 42.49% `[40.0, 45.1]` | 17.72% `[16.3, 19.2]` | 2.74 / 6.10 |
| `cond0`（Hybrid・自動文節リランカー OFF） | なし | 26.00% (104/400) `[21.8, 30.3]` | 58.80% `[56.0, 61.7]` | 14.29% `[12.8, 15.9]` | 11.32 / 20.35 |
| `cond1`（Hybrid・自動文節リランカー OFF） | あり | 73.00% (292/400) `[68.4, 77.3]` | 87.08% `[84.9, 89.2]` | 3.91% `[3.1, 4.8]` | 14.99 / 25.37 |
| **`cond2`（Hybrid・本番構成 ON）** | **あり** | **73.00% (292/400) `[68.4, 77.3]`** | **87.08% `[84.9, 89.2]`** | **3.91% `[3.1, 4.8]`** | **17.56 / 29.85** |

- **ポイント**：文脈付与（`cond0 → cond1`）により **大問 +47.0 pt（26.00% → 73.00%）・文ごと +28.3 pt（58.80% → 87.08%）** 改善しました（CER `14.29% → 3.91%`）。本番構成（`cond2`：動的カタカナ辞書 ON＋自動文節リランカー ON）は `cond1` と全 931 文で完全一致（無退行・読み不変条件 931/931）、平均レイテンシ増分 `+2.57 ms` の低オーバーヘッドです。

#### 2. AJIMEE-Bench（`JWTD_v2/v1`：200 件）

- **出典**：[azooKey/AJIMEE-Bench](https://github.com/azooKey/AJIMEE-Bench)（`JWTD_v2/v1`、元データ：[日本語 Wikipedia 入力誤りデータセット v2](https://nlp.ist.i.kyoto-u.ac.jp/?%E6%97%A5%E6%9C%AC%E8%AA%9EWikipedia%E5%85%A5%E5%8A%9B%E8%AA%A4%E3%82%8A%E3%83%87%E3%83%BC%E3%82%BF%E3%82%BB%E3%83%83%E3%83%88)、評価データ CC BY-SA 3.0 / 評価コード CC0 1.0 Universal、データ本体は Git 追跡外・集計値のみ掲載）
- **評価条件**：公式 `utils.py` による複数許容解 **acc@1**・**MinCER**（正規化なし厳密一致）、元データのカタカナ入力をひらがな読みへ変換して全 200 件を一括入力（`splitted_input_for_limited_input_length` 未使用）、Release ビルド（`-c release --traits Zenzai`）/ `zenz-v3.2-small-Q5_K_M.gguf`（右文脈 ON）/ Metal GPU / Apple M4

| 構成 | 全体 acc@1 (N=200) | 全体 MinCER | 文脈なし acc@1 / MinCER (N=100) | 左文脈あり acc@1 / MinCER (N=100) | 定常平均 / p95 (ms) |
|---|---:|---:|---:|---:|---:|
| Baseline（Zenzai 単体：動的カタカナ OFF・自動リランカー OFF） | 83.50% (167/200) | 2.064% | 86.00% / 1.760% | 81.00% / 2.368% | 24.32 / 65.82 |
| **本番構成（SumiFuji Hybrid：動的カタカナ ON・自動リランカー ON）** | **83.50% (167/200)** | **2.064%** | **86.00% / 1.760%** | **81.00% / 2.368%** | **27.54 / 81.50** |

- **ポイント**：Baseline と本番構成で全 200 件が完全一致（acc@1 **83.50% (167/200)**・MinCER **2.064%**、劣化 0 件・読み不変条件 200/200）であることを確認しています。

#### 3. 長文文脈（最大 2,000 文字）での独自拡張の検証（5 データセット計 866 文）

上記 2 つの公開ベンチマークは短文中心のため、動的カタカナ辞書・自動文節リランカーによる無退行と低オーバーヘッドを確認する位置づけです。2,000 文字規模の長文における独自拡張の改善効果は、以下の多ジャンル 5 データセット検証（計 866 文）で確認しています。

- **計測条件**：`zenz-v3.2-small-Q5_K_M.gguf`（右文脈 ON・動的カタカナ辞書 ON・前文脈 2,000 文字・`-c release --traits Zenzai`）において、安全ガード強化済み自動文節リランカー（本番既定 ON）の有効化前（Cond B）と有効化後（Cond C）を比較（外部コーパスはすべて `--anonymize` 集計）。

| データセット | 自動文節リランカー OFF | 本番既定（ON） | Win / Loss | BW 改善/悪化 | CER 変化 | 読み連結 / 第 2 候補保持 |
|---|---:|---:|---:|---:|---:|---:|
| **`eval_dataset_wiki_300.json`** (300) | 215/300 (71.7%) | **215/300 (71.7%)** | **0 / 0** | **0 / 0** | `3.17% → 3.17%` | 300/300・0/0 (100%) |
| **`eval_dataset_longform_v1.json`** (40) | 27/40 (67.5%) | **28/40 (70.0%)** | **1 / 0** | **2 / 0** | `2.35% → 2.16%` (-0.19pt) | 40/40・3/3 (100%) |
| **ローカル長文小説コーパス** (178) | 89/178 (50.0%) | **91/178 (51.1%)** | **2 / 0** | **3 / 0** | `4.60% → 4.45%` (-0.15pt) | 178/178・5/5 (100%) |
| **現代 Web 記事コーパス** (173) | 111/173 (64.2%) | **112/173 (64.7%)** | **1 / 0** | **1 / 1** | `2.16% → 2.10%` (-0.06pt) | 173/173・3/3 (100%) |
| **フォーマル話し言葉コーパス** (175) | 86/175 (49.1%) | **89/175 (50.9%)** | **3 / 0** | **6 / 0** | `3.25% → 3.06%` (-0.19pt) | 175/175・10/10 (100%) |
| **5 データセット合算（全 866 文）** | **528/866 (61.0%)** | **535/866 (61.8%)** | **7 / 0** | **12 / 1** | 長文 4 本すべて改善 | **866/866・21/21 (100%)** |

> 公開ベンチマークの型別／ジャンル別内訳や、途中 Phase（文節区切り改善・Zenzai 左文脈クリーン化・動的カタカナ辞書・2,000 文字拡張など）の個別アブレーション詳細は [SPEC.md](SPEC.md) のセクション 5 に記録しています。

### 開発者向け 4 パターン比較ベンチマーク（`ZenzaiBenchmarkTests`）

ローカルに GGUF モデルを配置した状態で、**Plain / Reranker / Zenzai / Hybrid** の 4 構成を比較計測できます（モデル未配置時は実推論テストを自動スキップします）。自作 14 ケースの実測サマリーは [SPEC.md](SPEC.md) のセクション 5.2 を参照してください。

```bash
# Metal/GPU バックエンド（本番構成）
./Scripts/run_tests.sh -c release --traits Zenzai --filter ZenzaiBenchmarkTests

# CPU 専用バックエンド（比較用）
./Scripts/run_tests.sh -c release --traits ZenzaiCPU --filter ZenzaiBenchmarkTests
```

### 文脈取得の実機計測（本文非出力 CLI）

ウィンドウタイトルや入力本文を 1 文字も出力せず、取得成否・文字数・`AXSecureTextField` 判定・所要時間（ms）のみを確認できます。

```bash
# 配置済み SumiFuji バイナリで 3 秒後に連続計測（デフォルト: maxPreceding=2000 / 10 回）
./Scripts/probe_context.sh --installed --delay 3 --watch

# 300 文字 vs 2,000 文字の比較計測
./Scripts/probe_context.sh --installed --delay 3 --watch --max-preceding 300
./Scripts/probe_context.sh --installed --delay 3 --watch --max-preceding 2000
```

---

## 関連ドキュメント

- [SPEC.md](SPEC.md) — アーキテクチャ・機能仕様・ディレクトリ構成・詳細ベンチマーク記録
- [RULES.md](RULES.md) — 開発・プライバシー・コーディング規約
- [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) — 依存パッケージ・同梱辞書データ・ネイティブバックエンドの帰属表示とライセンス条文

---

## クレジット・ライセンス

- SumiFuji 本体は **[MIT License](LICENSE)** のもとで公開されています（`Copyright (c) 2026 koto-memo-labo`）。
- かな漢字変換エンジンおよびニューラル変換基盤として [AzooKeyKanaKanjiConverter](https://github.com/ensan-hcl/AzooKeyKanaKanjiConverter)（MIT License）、デフォルト辞書データ [azooKey_dictionary_storage](https://github.com/ensan-hcl/azooKey_dictionary_storage)（Apache License 2.0）、推論バックエンドの [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT License）をはじめとするオープンソースソフトウェアを利用しています。
- すべての直接依存・推移的依存・同梱コンポーネントの正確なライセンス表記と条文は [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) を参照してください。
