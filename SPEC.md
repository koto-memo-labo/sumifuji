# 仕様書（SPEC.md）

## 1. プロジェクト概要
macOS（macOS 14.0 以降）専用の完全ローカル・無通信・文脈認識型日本語 IME。
将来的な GitHub（OSS）公開を前提に、プライバシーを厳格に守りながら Apple Silicon 上で高速・高精度な文脈変換を実現することを目標とする。

### 開発ロードマップ
- **Phase 1（完了）**: 毎日使える最小の IME の器＋Google 日本語入力風の Shift 一時英数入力＋`F6`〜`F10` / `Ctrl+J/K/L` 種別変換＋ブラウザ（Chrome / Gemini 等）向け文脈コレクターと計測 CLI の実装・実機検証。
- **Phase 2（完了）**: 軽量ルールベース文脈リランカー（`ContextRerankingConverter`）＋ `AzooKeyKanaKanjiConverter` の Zenzai バックエンド（ローカル GGUF / Metal GPU）による Hybrid 変換統合、非同期プリウォーム＆自動昇格（`WarmupPromotingConverter`）、`zenz-v3.2-small`＋右文脈 ON の本番昇格、固定証明書署名・`ZenzBackend.framework` 同梱・インプレース配置ワークフローの実装・実機検証。
- **Phase 3（完了）**: 文節単位変換（`ClauseSegmenter` による初回一括文節分割、`←` / `→` 注目文節フォーカス移動とプリフェッチ再変換、`Shift + ←` / `→` 文節伸縮と残余かな再分割、`ClauseContextComposer` による前後文節の文脈合成、TSM 標準属性 `mark(forStyle:at:)` による太下線／細下線表示と候補ウィンドウ 4 段フォールバック追従、実機対応の強化）、および Step 3-3 文節自動リランク後処理基盤（`ClausePostProcessor` / `AutoRerankingClausePostProcessor`）の実装・定量評価（既定 OFF 据え置き）。
- **Phase 3.5（完了）**: 日本語文法に則った文節区切りの改善（`ClauseSegmenter` の純粋 Swift・$O(M)$ 2 段階パイプライン：Stage 1 `mid == 17` 境界またぎ連語の S1〜S4 展開＋連結不変検証、Stage 2 B0〜B3 境界判定＋過細分化防止ガード）、300 問文節診断・Oracle 診断・リランカー再検証（既定 OFF 維持）、および実機確認（171 テスト全通過）。
- **Phase 3.6（完了）**: Zenzai 左文脈クリーン化（`ZenzaiConfiguration.enableWindowTitleAsTopic` の既定値 `false` 化、`ContextTextExtractor.trimPreceding` への文境界・読点境界トリミング `alignToSentenceBoundary` 追加と `AzooKeyConverter.resolveZenzaiMode` 適用）、3 データセット 2×2 アブレーション実測、単体テスト拡充（176 tests in 18 suites 全通過）、および実機ビルド配置・動作確認完了。
- **Phase 4A（Step 4A-1 / 4A-2 完了）**:
  - **Step 4A-1**: 周囲テキストおよびウィンドウタイトル由来カタカナ語のステートレス・入力読みスコープ動的辞書注入（`ContextKatakanaExtractor` / `DynamicKatakanaVocabularyConfiguration`、既定 ON：`minimumLength = 3`・`maximumLength = 20`・`baseEntryValue = -10.0`・`shortEntryValuePenalty = -1.0`・`includeWindowTitle = true`・`enableVuBaFallback = true`・`enableNakaguroConcatenatedReading = false`、`AzooKeyConverter` の `NSLock` 内一時注入＋`defer` 空クリア、`InputContext.secure` 完全バイパス）。
  - **Step 4A-2**: カーソル前文脈の取得幅・確定履歴フォールバック上限を 300 文字 → **2,000 文字**へ拡張（`followingText` / `windowTitle` は 200 文字据え置き）しつつ、消費層ごとの独立トリミング（Zenzai 左文脈 40 文字＋文境界、リランカー 300 文字独立維持、動的カタカナ辞書 2,000 文字・近傍優先収集による 48 枠枯渇防止）および AX 部分取得最適化（`defaultPartialFetchThreshold = 3_000`・UTF-16 倍率 2・$O(\text{limit})$ 局所スライス・10 万文字超 `AXValue` フォールバック安全弁）を実装・実機計測完了（194 テスト全通過）。
- **Phase 4B / 4B.1（完了）**: 自動文節リランカー（`AutoRerankingClausePostProcessor`）の安全ガード強化（ガード ① 混ぜ書き禁止・分断サブトークン除外、ガード ② 末尾連続ひらがな列整合・形態素 CID による非サ変名詞サ変結合抑制・語尾途中切り全文一致防止・1 文字漢字単独昇格抑制・2 文字部分一致下限 `2.2`）および 3 層高速化（軽量辞書専用 `ConvertRequestOptions`・独立セッションによる `zenz?.endSession()` 回避・2-gram 事前インデックス `PreparedContextSource`・事前スキップ・同一文内重複読みキャッシュ）を実装し、`WarmupPromotingConverter.makeDefaultHybrid` で本番既定 ON 化（走査幅 2,000 文字・`proximityFloorRatio = 0.50`・`minimumTwoCharPartialPromotionBoost = 2.2`、全文リランカー本体 `ContextRerankingConfiguration.default` は 300 文字維持）。さらに **Phase 4B.1** で多ジャンル長文検証に基づくピンポイント補強（① 全ひらがな→内容語の語尾ドロップ例外厳格化、② 2 文字漢字の複合語内部分文字列 `[漢][AB]` / `[AB][漢][漢]` 除外＋遠方単発全文一致への `2.2` 閾値整合、③ ASCII 英数字含有読みの事前スキップ＋ASCII 大小文字差のみ候補の昇格禁止）を実施。全 5 データセット（計 866 文）で **Exact Loss = 0・Win 7 / Loss 0・BW 改善 12 vs 悪化 1・構造不変条件 100%** を達成、全 204 テスト通過・実機配置完了。
- **Phase 4C（Step 4C-1 / Step 4C-2 / Step 4C-3 完了）**:
  - **Step 4C-1**: `Foundation` のみ依存の軽量共有モジュール `SumiFujiStorage` を分離新設し、ローカル完結のユーザー辞書（`~/Library/Application Support/SumiFuji/user_dictionary.tsv`：UTF-8 BOM なし LF・コメント保持・9 品詞 CID/MID マッピング・10,000 件 / 2 MB 上限・入力読みスコープ最大 32 件一時注入＋単体読み完全一致 1 位優先・複文節日常語非干渉・`InputContext.secure` 完全バイパス）、周囲文脈読み込み ON/OFF 設定（`settings.json`：`disabledBySetting` フォールバック・OFF 時 AXUIElement / AXManualAccessibility 完全スキップ＋`IsSecureEventInputEnabled()` 遮断維持）、および別プロセス設定アプリ `SumiFuji.app/Contents/Helpers/SumiFujiSettings.app`（`ZenzBackend.framework` 非リンク・ウィンドウ閉鎖即終了・3 重経路による IME 再起動なし自動反映）を実装。
  - **Step 4C-2**: ユーザー辞書を直接開くショートカット導線（既定 `Ctrl+Shift+D`、`idle` 時のみ反応・非 `idle` 時は透過、`settings.json` からのキーバインド変更・有効/無効・初期値リセット＋IME 再起動なし即時反映）、クリップボード不使用の 2 段構え選択テキスト取得（第 1 経路 `IMKTextInput`・第 2 経路 AX `kAXSelectedTextAttribute` 非同期 80ms フォールバック・`IsSecureEventInputEnabled()` / `AXSecureTextField` 完全遮断・`UserDictionaryPrefillSanitizer` サニタイズ）、`0600` ローカル `AF_UNIX` ソケットによる揮発性ワンショット IPC（`getpeereid` / `LOCAL_PEERPID` / `proc_pidpath` 検証・TTL 10 秒・未起動／既起動単一経路）、および `SumiFujiSettings` のタブ切替・単語欄プリフィル・「読み」欄初期フォーカス＋Enter 登録 UX を実装。
  - **Step 4C-3**: 他 IME 辞書インポート機能（`UserDictionaryImporter` / `UserDictionaryStore.appendEntries` / `UserDictionaryImportSheet`）を実装。Google 日本語入力 (Mozc)・Microsoft IME（UTF-16 BOM / UTF-8 / 条件付き Shift_JIS CP932・`!` ヘッダ）・macOS テキスト辞書／SumiFuji TSV・macOS 標準ユーザ辞書（`.plist`：XML / Binary 双方）を自動判別し、書き込み前のプレビュー確認シートと TOCTOU 再照合付き 1 回 atomic 非破壊マージ（IME 再起動なし即反映）に対応。
- **Phase 4D（Step 4D-1 / Step 4D-2 完了）**:
  - **Step 4D-1**: 設定アプリへ「入力・キー操作」タブを新設（辞書ショートカットカードを移設）し、`settings.json` の `inputMode`（`romaji` / `kana`）によるローマ字入力・JIS かな標準配列（全 48 物理キー・濁点 21 文字／半濁点 5 文字の NFC 後置合成・JIS 固有キー `kVK_JIS_Yen` / `kVK_JIS_Underscore` 対応・かな入力時 Shift 一時英数無効化）の切替と `InputStateMachine` の `idle` 境界安全反映を実装。
  - **Step 4D-2**: ローマ字カスタム（`~/Library/Application Support/SumiFuji/romaji_custom.tsv`：UTF-8 BOM なし LF・BOM/CRLF/CR 許容・`#` コメント保持での追加／削除／全クリア・先勝ち重複排除・上限 1,000 件 / 256 KB・設定アプリ初回操作時のみテンプレート生成、`settings.json` の `romajiCustomEnabled` 既定 `true`）、`IMECore` の不変 `RomajiRuleTable` オーバーレイ（無効・0 件時は `.default` で既存挙動と 100% 一致）と `RomajiBuffer` 最長一致プレフィックスバックトラック・`flushUnit()` テーブル照合、`RuntimeServices` の 3 重監視統合＋世代番号キャッシュによる O(1) 即時反映、および `SumiFujiSettings` の `RomajiCustomCard`（かな入力選択時は保存値を変更せず `.disabled(true)`・`.opacity(0.52)` でグレーアウト）を実装。

---

## 2. 機能仕様（Phase 1〜4D 実装済み）

### 2.1 入力方式
- **ローマ字入力**（`RomajiTable` / `RomajiRuleTable` / `RomajiBuffer`）をベースとし、設定アプリの「入力・キー操作」タブから **JIS かな標準配列**（`JISKanaMapper`）への切替、**数字の入力幅設定**、および **`romaji_custom.tsv` によるローマ字カスタム** にも対応する（詳細仕様はセクション 2.9 を参照）。
- **主要記号の既定全角・和文記号化（ローマ字入力時・Google 日本語入力 / macOS 標準 IM 準拠）**:
  - `RomajiTable.entries` に既定値として以下を登録し、すべて未確定 `composingKana` として保持する。
    - 句読点・長音・基本記号：`-`→`ー`、`,`→`、`、`.`→`。`、`[`→`「`、`]`→`」`、`/`→`・`
    - 主要記号：`!`→`！`（`U+FF01`）、`?`→`？`（`U+FF1F`）、`(`→`（`（`U+FF08`）、`)`→`）`（`U+FF09`）、`{`→`｛`（`U+FF5B`）、`}`→`｝`（`U+FF5D`）、`:`→`：`（`U+FF1A`）、`;`→`；`（`U+FF1B`）、`~`→`〜`（`U+301C` 波ダッシュ）、`'`→`’`（`U+2019`）、`"`→`”`（`U+201D`）、`¥`（`U+00A5`）→`￥`（`U+FFE5`）、`\`（`U+005C`）→`＼`（`U+FF3C`）、およびその他 ASCII 記号（``@ # $ % & * + = < > ^ _ ` |``）→ 対応する全角 ASCII（`＠ ＃ ＄ ％ ＆ ＊ ＋ ＝ ＜ ＞ ＾ ＿ ｀ ｜`）
  - 直前が未確定 `n` のときの `n'` → `ん`（撥音）は維持する。
  - `¥`（`U+00A5`）と `\`（`U+005C`）は分離マッピングとし、OS・キーボード設定の出力文字を尊重する。
- **英数シームレス入力（Google 日本語入力準拠）**:
  - かな未確定の途中（または未入力状態）で `Shift + 英字` を押下した場合、**未確定文字列を確定せずそのまま繋げた状態で「一時英数モード」へ移行**する（例：`きょうは` → `Shift + G` → `きょうはG` → `itHub` → `きょうはGitHub`）。
  - 一時英数モード（`composingAlphanumeric`）は `RomajiBuffer` 非経由のため、全角記号や全角数字設定の影響を受けず記号・数字とも半角のまま維持される（例：`GPT-4`・`V1.0`・`Foo_bar`）。
  - `Shift + 記号`（`!`, `(`, `?` などアルファベット以外）は一時英数モードへ移行せず、かな未確定のまま既定の全角・和文記号として扱う。
  - **一時英数モードからかな入力へ戻るトリガー**:
    - `Space` で変換を開始したとき
    - `Enter` で確定したとき
    - `Backspace` で英字部分をすべて消し切ったとき
- 生ローマ字の保持（`CompositionEntry`）：かな区間ごとに元ローマ字を同期保持し、`Backspace` 削除や `F9` / `F10` 英数変換時の復元整合性を保つ。

### 2.2 変換スタイル・キーバインド
- **スペースキー変換のみ**（ライブ変換は行わない）。
- 実装済みキーバインド（`KeyEventMapper` / `InputStateMachine`）：
  - `Space`: 変換開始／（複数文節の初回表示直後は）注目文節の候補ウィンドウ展開／次候補へ移動
  - `Shift + Space` / `↑` / `↓`: 候補ウィンドウ展開／前後候補へ移動
  - `←` / `→`: 変換中の注目文節を左右へ移動（未取得文節 `.initialOnly` はバックグラウンドでプリフェッチ再変換を自動開始し、表示表記を固定したままキャッシュ更新）
  - `Shift + ←` / `Shift + →`: 注目文節の読み長を 1 文字ずつ縮小／伸長し、直後の残余かな塊を自動再変換・再分割（最小長 1・文節末尾・固定英字区間 `.alphanumeric` 境界では安全に No-op）
  - `Enter`: 確定（未確定または全選択文節の連結テキストを確定）
  - `Esc`: 変換中ならひらがな未確定へ戻す／未確定中なら全消去
  - `Backspace`: 1 文字削除（変換中なら変換をキャンセルして末尾削除）
  - `F6`〜`F10`（または `Ctrl + J / K / L`）: `CharacterTransformer` によるひらがな・全角カタカナ・半角カタカナ・全角英数・半角英数への種別変換
    - 未確定入力中（`composingKana` / `composingAlphanumeric`）は未確定文字列全体へ適用し、文節変換中（`converting` の `.clause` モード）は**注目文節のみ**へ適用して他文節の選択表記・`converting` 状態を維持する（注目文節で `Space` / `Shift + Space` / `↑` / `↓` を押すと、選択インデックスを進めずに種別変換を解除して通常候補ウィンドウへ復帰する）。
    - `F9`（全角英数）・`F10` / `Ctrl + L`（半角英数）は Google 日本語入力準拠で「1 回目：元の大小文字維持（`.original`）→ すべて小文字 → すべて大文字 → 先頭大文字（空白区切り複数語は各単語先頭大文字）→ 元の大小文字…」を同一出力の重複を除去して循環する。
    - `CharacterTransformer` の `singleKanaToRomajiMap` / `fallbackRomaji` および半角・全角正規化経路は非 `U+FFxx` の和文記号（`〜` `’` `”` `￥`）と全角記号・数字を補完し、`F8` / `F9`（`¥`→`￥` 含む）/ `F10` / `Ctrl + L` の相互変換整合性を保つ。
- `Cmd` / `Ctrl` / `Option` を含む OS・ブラウザ側のショートカット（`Cmd + ←/→` 等を含む）は、未確定文字列がない状態（または IME が処理しないキー）では確実にアプリ側へパススルーする。

### 2.3 状態遷移（ステートマシン）
入力状態は `enum InputState` による以下の 4 状態で厳密に管理する。
1. `idle`: 未入力
2. `composingKana(KanaComposition)`: かな未確定（ローマ字バッファと生ローマ字対応エントリを保持）
3. `composingAlphanumeric(AlphanumericComposition)`: Shift 一時英数（未確定文字列を維持したまま英字を追記）
4. `converting(ConversionSession)`: 変換中（文節列 `[ConversionClause]`、注目文節インデックス、各文節の候補取得状態 `ClauseCandidatesState`（`.initialOnly` / `.loading` / `.loaded`）および文節単位種別変換 `AppliedClauseTransform?`、世代番号 `clauseRevision`、候補ウィンドウ表示状態、元セグメント、全体種別変換状態を保持）

### 2.4 変換アーキテクチャ（Phase 2〜3 Hybrid・文節変換構成）
- **変換エンジンの境界維持**:
  - `IMKInputController`（`InputController`）および `RuntimeServices` は外部変換エンジンを直接呼ばず、必ず自前プロトコル `ClauseAwareConverter`（`ContextAwareConverter` 拡張：`convertWithClauses` / `reconvertClause` / `reconvertResizedClause`）を経由する。
- **かな・英字混在セグメントの分割変換（`AzooKeyConverter`）**:
  - かな・英字混在文字列（例：`きょうはGitHub`）では、英字区間を `.alphanumeric` 固定文節として保持し、かな区間ごとに分割変換して合成する。
  - 通常入力欄では先行区間の確定／第 1 候補テキストを後続かな区間の左文脈へ連結する。機密入力欄（`InputContext.isSecureField == true`）では連結せず常に `InputContext.secure` を渡す。
- **初回一括文節分割と文節単位の再変換・伸縮（Phase 3）**:
  - **文節分割（`ClauseSegmenter`・Phase 3.5 改善）**: 純粋 Swift・$O(M)$ の 2 段階パイプラインを採用する。Stage 1 で辞書内の境界またぎ連語（`mid == 17`）を S1（助詞先頭・スタック助詞・前置接頭辞保持・`て/で`＋許可補助動詞 ≥ 3 文字、必要に応じ S1→S4 1 段連鎖）・S2（連体「な」）・S3（形式名詞＋助詞）・S4（1 要素融合の `動詞＋て/で＋許可補助動詞`）で展開し、展開前後の表記・カタカナ正規化読みの 100% 連結一致を検証したうえで採用する。Stage 2 で B0（`DicdataStore.isClause` 相当）・B1（Stage 1 明示境界）・B2（読点「、」直後、文頭単独読点保護付き）・B3（要素間 `て/で`＋非自立動詞、補助動詞句読み長 ≥ 3）により分割し、複合名詞（`mid != 17`）・動詞活用・複合機能語・スタック助詞誤吸収を防ぐ過細分化防止ガードを適用する。加えて Stage 2 の B0 判定前には**連続純カタカナ短断片結合ガード**を設け、未登録カタカナ語や 1 文字タイプミス由来の連続純全角カタカナ（長音 `ー` 含む・`word == ruby`・`forceCutBefore`／句読点終端なし）で、後続が小書きカタカナ（`ァィゥェォャュョッヮヵヶ`）／長音 `ー` 始まり、または前後いずれかが 2 文字以下の断片境界を同一文節へ結合する（3 文字以上同士の自然な 2 語分割は維持）。読み長ズレや異常系では単一文節へ安全フォールバックする（Wikipedia 300 問診断で読み・表記連結不変条件 300/300、`len >= 12` 135→22 件、`len >= 15` 52→5 件、文中読点 6→0 回を確認済み）。
  - **単文節・文節再変換の候補上限拡張と分離（`AzooKeyConverter` / `WarmupPromotingConverter`）**: 複数文節初回変換の上限および `baseOptions.N_best` は `defaultMaxCandidateCount = 10` に据え置きつつ、単一文節変換（`convert` / `convertWithClauses` 単文節）および文節再変換（`reconvertClause`）の候補上限を `defaultClauseCandidateLimit = 45`（候補ウィンドウ 9 件/ページ × 5 ページ相当）へ分離・拡張し、`WarmupPromotingConverter.makeDefaultHybrid` の昇格前後へ同一設定を引き継ぐ。軽量辞書専用セッション（`executeDictionaryLookupLocked`）の `N_best` 上限は `maxDictionaryLookupNBest = 10`（`AutoRerankingClausePostProcessor` からの `maxCount = 6` 呼び出し時は 6 を維持）とし、BOS 連接あり上位 10 件と単一辞書語を効率的に抽出する。
  - **Zenzai ON 時の単文節再変換・単文節初回変換での軽量辞書マージ順序（`AzooKeyConverter` / `ContextRerankingConverter`）**: Zenzai ON 時の単文節初回変換（`clauses.count == 1` で `candidatesState == .loaded` になる経路）および `reconvertClause` で実際に Zenzai が使用された場合に、`mergeSupplementaryCandidates` により **① 個人ユーザー辞書（単体読み完全一致・非 `secure` 時のみ） → ② Zenzai 上位保護枠（`protectedPrimaryCount`：既定 `2` 件 / `requestRichCandidates == true` 時は `3` 件、単文節初回変換時は先頭ユーザー辞書完全一致語数を加算） → ③ 軽量辞書候補（`lookupDictionaryCandidates`・BOS 連接ありの自然な順位） → ④ Zenzai 側の残余候補 → ⑤ 未変換読み・単体全角括弧（`（` `）` `｛` `｝`）の半角括弧補完（上限到達時も欠落させない）** の順で重複排除マージを行う。1 位精度・複文節初回変換のレイテンシ（追加ルックアップなし）・`InputContext.secure` バイパスへは干渉しない。
  - **単体全角括弧の半角括弧候補補完（`AzooKeyConverter`）**: 読みが単体の全角括弧（`（` `）` `｛` `｝`）と完全一致する場合、`convert` / `convertWithClauses` / `reconvertClause` および Zenzai ON 時の単文節マージ経路（`mergeSupplementaryCandidates`）において、対応する半角括弧（`(` `)` `{` `}`）を重複なく変換候補へ補完する（既存第 1 候補の順序・文節読み連結不変条件・`InputContext.secure` 動作を損なわない）。
  - **前後文節の文脈合成（`ClauseContextComposer`）**: 注目文節の再変換・文節伸縮時は、AX を再取得せずセッション開始時に保持した基準 `InputContext` へ先行文節の最新 `surface` を左文脈へ、後続文節の `surface` を右文脈へ合成する。履歴フォールバック時（`isHistoryFallback == true`）でも外部右文脈を混ぜず、セッション内後続文節のみを `hasSessionFollowingContext = true` 付きで安全に活用する。
  - **表示チラつき・遅延応答ガード**: プリフェッチ完了時は `preservingCurrentSurface: true` で通常候補表記を先頭維持しつつ `originalSurface` も重複排除して保持する。古い `clauseRevision`・読み不一致・全体種別変換中（`session.activeTransform != nil`）の遅延応答は安全に破棄し、文節単位種別変換中（`ConversionClause.appliedTransform != nil`）に届いたプリフェッチ／伸縮結果は種別変換表記を上書きせず裏側の候補キャッシュのみ更新する。
- **軽量ルールベース文脈リランカー（`ContextRerankingConverter` / `ContextLexicalScorer`）**:
  - 任意の `ContextAwareConverter` をラップする純粋 Swift デコレータ（1 回あたりの平均計算時間は 1ms 未満）。スコアリング本体は `ContextLexicalScorer` として共通化している。
  - `ContextRerankingConfiguration` のデフォルト優先重み：
    - カーソル直前テキスト（Accessibility 取得）：`3.4`（末尾側ほど高評価の近接係数）
    - カーソル直後テキスト（Accessibility 取得）：`2.6`（先頭側ほど高評価の近接係数）
    - ウィンドウタイトル：`2.2`（位置非依存の一律評価）
    - 確定履歴バッファ（フォールバック文脈）：`1.6`（末尾側ほど高評価の近接係数）
  - ベース変換器の元順位を大きく壊さないため、合算ブースト上限 `maxBoost = 3.6`（1 ランク減点 `rankPenaltyStep = 1.0`）を設定し、同点時は元順位を維持する安定ソートを行う。走査幅の上限は `ContextRerankingConfiguration.defaultMaxPrecedingScanLength = 300` として抽出側の 2,000 文字上限から独立維持し、話題ドリフトと走査コスト増を抑止する。さらに候補上限拡張時の計算負荷増と末尾候補による共通トークン汚染を防ぐため、リランキング評価対象の上限を `maxRerankCandidateCount = 15`（既定 15 件のみスコア評価・ソートし、16 位以降は元順序のまま末尾へ連結）に制限する。
  - 部分一致は文長非依存の有理飽和式 $M / (M + K)$（`partialMatchSaturationLength = 2.5`）を採用し、全実質候補の共通内容語トークン除外、漢字・カタカナ・英数字の内容語トークン抽出（最小 2 文字）、2 文字以下短カタカナの前後カタカナ境界チェック、英語ストップワード除外、ASCII 単語境界チェック、1 位以外の未変換読み・全文カタカナ候補の部分一致禁止、Shift 一時英数の固定英字区間除外を行う。
  - `SegmentedCandidateProvidingConverter` 連携により、全文リランクで 1 位になった候補の文節境界をそのまま `convertWithClauses` へ引き継ぐ。
- **文節後処理フックと自動リランク補正（Step 3-3 基盤 / Phase 4B 安全ガード強化・高速化・本番既定 ON）**:
  - 初回一括変換→文節分割の直後に差し込める `ClausePostProcessor` プロトコルおよび安全ランナー `ClausePostProcessorRunner`（機密入力欄バイパス・読み連結不変条件フォールバック付き）を備える。
  - 具象実装 `AutoRerankingClausePostProcessor` は、本番既定設定として走査幅 `defaultMaxPrecedingScanLength = 2_000`・距離減衰下限 `defaultProximityFloorRatio = 0.50`・2 文字部分一致下限 `defaultMinimumTwoCharPartialPromotionBoost = 2.2` を採用する（全文リランカー本体の `ContextRerankingConfiguration.default` の 300 文字 / `0.90` は責務分離のため独立維持）。
  - **安全ガード強化（Phase 4B / 4B.1）**：従来の事前スキップ・末尾句読点分離復元・7 重過補正ガードに加え、以下を適用する。
    - **ガード ①（混ぜ書き・ひらがな崩れ禁止＆分断サブトークン除外）**：元 1 位より内容語文字（漢字・カタカナ・英字）が減少しひらがなが増加する劣化候補を無条件却下し、元 1 位内容語トークンの真の部分文字列となる分断サブトークンを加点対象から除外する。
    - **ガード ②（活用語尾・品詞整合＆境界チェック）**：末尾連続ひらがな列（付属語・活用語尾）の厳密整合（3 文字以上カタカナ固有名詞全文一致、および全ひらがな→内容語全文一致の例外のみ許可）、形態素 CID（`ClauseMorphemeInfo` / `DicdataElement`）による非サ変名詞（一般名詞・固有名詞等）への不自然なサ変結合抑制（形態素なしスタブ時の表層フォールバック併用）、`ContextLexicalScorer` 側の日本語混在語における語尾途中切り全文一致防止、内容語 1 文字以下候補の単独昇格抑制、2 文字内容語部分一致の下限ブースト `2.2` を適用する。
    - **ガード ③（Phase 4B.1 ピンポイント補強）**：
      1. **全ひらがな→内容語の語尾ドロップ例外厳格化**：3 文字以上内容語は従来どおり許可しつつ、2 文字内容語は近傍（300 文字以内／タイトル）または複数回出現に限定し、遠方単発の 2 文字漢字による誤昇格を抑止する。
      2. **2 文字漢字の複合語内部分文字列除外＋遠方単発全文一致の閾値整合**：`ContextLexicalScorer` の自動文節リランカー経路で、2 文字漢字の照合時に直前が漢字（`[漢][AB]`）または直後が 2 文字以上の連続漢字（`[AB][漢][漢]`）となる複合語内部分文字列を一致除外する（`霞野市`・`汐見駅` 等の接尾 1 漢字付き固有名詞は維持）。あわせて 2 文字漢字が遠方（300 文字超）の単発出現に全文一致（`matchedFullText`）した場合も `minimumTwoCharPartialPromotionBoost`（`2.2`）を要求する。
      3. **ASCII 英数字含有読みの事前スキップ＋ASCII 大小文字差のみ昇格禁止**：`coreReading` に ASCII 英数字を含む文節は辞書引き前にスキップし、元 1 位と候補が ASCII 大小文字の差のみとなる昇格を禁止する。
  - **3 層高速化（Phase 4B）**：`AzooKeyConverter` 側に軽量辞書専用 `dictionaryLookupBaseOptions`（`specialCandidateProviders: []`, `N_best <= 10`・自動文節リランカーの `maxCount = 6` 時は `6` 維持）と `KanaKanjiConverter` 独立一時セッション（`createSession()` / `withSession` / `removeSession` による `stopComposition()`・`zenz?.endSession()` 連打回避）および形態素付き候補返却 `lookupDictionaryCandidatesWithMorphemes` を実装し、`ContextLexicalScorer` 側で揮発性 2-gram 事前インデックス `PreparedContextSource`（O(1) 事前棄却）、`AutoRerankingClausePostProcessor` 側で無内容文脈・純機能語ひらがな文節スキップ、同一文内重複読みキャッシュ（メソッドローカル・非永続）、内容語文節優先キャップを行う。
  - 差し替え時は `ConversionClause.replacingPrimarySurfaceWithAutoRerank` により元 1 位を必ず第 2 候補（インデックス 1）として保持する。Phase 4B の 3 データセット検証（セクション 5.3 参照）で全 Exact Loss = 0・BW 悪化 = 0・合算 Net Exact +4 を確認し、`WarmupPromotingConverter.makeDefaultHybrid` で**本番既定 ON** とした。
- **Zenzai ニューラル変換統合（`AzooKeyConverter` + `ZenzaiConfiguration` / `ZenzaiModelLocator`）**:
  - `AzooKeyKanaKanjiConverter`（`KanaKanjiConverterModuleWithDefaultDictionary`）へオプトインで `ZenzaiConfiguration` を注入できる。
  - デフォルト設定：`modelVersion = .v3`（`.v2` / `.v3` 対応）、`inferenceLimit = 3`、`requestRichCandidates = false`、`maxLeftContextLength = 40`、`maxRightContextLength = 40`、`enableWindowTitleAsTopic = false`（Phase 3.6 にてメタタイトル誤爆・同音異義語上書き防止のため既定無効へ変更。プロパティ自体は後方互換・ベンチマーク用に最大 25 文字で維持し、タイトル語の活用は独立した `ContextRerankingConverter` の `windowTitleWeight = 2.2` へ委ねる）、`enableRightSideContext` はモデル URL のファイル名から自動判定（`zenz-v3.2` 系では既定 `true`、`zenz-v3.1` / `v3.0` / `v2` / 未知ファイル名へフォールバック時は安全弁として自動 `false`、明示上書き可、履歴フォールバック時は常に無効）。
  - **Zenzai 左文脈の文境界・読点境界トリミング（Phase 3.6）**：`AzooKeyConverter.resolveZenzaiMode`（`.v2` / `.v3` 共通）では `ContextTextExtractor.trimPreceding(context.precedingText, maxLength: configuration.maxLeftContextLength, alignToSentenceBoundary: true)` を使用する。40 文字超の前文で単純 `suffix(40)` による単語途中断片が `\u{EE02}` へ渡るのを防ぐため、Step 0（切り出し直前の文境界・閉じ括弧保護）→ Step 1（文境界 `。`/`！`/`？`/改行＋直後の閉じ括弧・空白スキップ、残余 ≥ 4 文字）→ Step 2（読点 `、`/`，`・先頭ドロップ ≤ 10 文字限定、残余 ≥ 4 文字）→ Step 3（適切な境界がない単一長節・URL・チャット等は末尾 40 文字へフォールバック）の順で安全に整形する（既定 `alignToSentenceBoundary: false` を用いる 2,000 文字抽出・履歴正規化・リランカー 300 文字走査経路は独立して維持）。
  - 学習はディスクへ書き出さない設定（`learningType: .nothing`, `maxMemoryCount: 0`）。
  - 破損モデル等で実行時に Zenzai ロードに失敗した場合は `isZenzaiDisabledByRuntimeFailure` を立てて通常の辞書変換（`zenzaiMode: .off`）へ自動再変換・フォールバックする。
- **非同期プリウォーム＆自動昇格（`WarmupPromotingConverter`）**:
  - 起動時（`main.swift` → `RuntimeServices.shared.preloadConverter()`）に `WarmupPromotingConverter.makeDefaultHybrid(preloadDictionary: true)`（`clausePostProcessor` 既定 `AutoRerankingClausePostProcessor()`）を生成し、`startWarmup()` を呼び出す。
  - 状態遷移（`ConverterWarmupState`）：`idle` → `warmingUp` → `promoted` または `fallbackOnly`。
  - **起動直後（`idle` / `warmingUp`）**：`ContextRerankingConverter(base: AzooKeyConverter)` 単体で即座に応答する。変換実行時のロックはアクティブ変換器参照の取り出しのみに使用し、バックグラウンドのプリウォーム完了を待たない。
  - **バックグラウンド昇格**：専用キュー（`qos: .utility`）上で GGUF モデル解決 → `AzooKeyConverter(zenzaiConfiguration:)` 構築 → `warmUpZenzai()`（モデルロード＋ダミー推論による Metal シェーダ初期化＋メモ化キャッシュ清掃）を実行する。
  - **昇格完了（`promoted`）**：`ContextRerankingConverter(base: AzooKeyConverter(zenzaiConfiguration:))`（Hybrid 構成）へ自動切替し、**ロック解放後に旧フォールバック変換器への強参照を解放**して辞書メモリの二重常駐を防ぐ。
  - **フォールバック固定（`fallbackOnly`）**：Trait 未有効・モデル未配置・破損ファイル等で `warmUpZenzai()` が失敗した場合はエラーを出さず軽量リランカー単体で継続稼働する。
- **周囲テキスト由来カタカナ語の動的辞書注入（Phase 4A Step 4A-1 / 4A-2：`ContextKatakanaExtractor` / `AzooKeyConverter`）**:
  - `InputContext` から 3〜20 文字の全角カタカナ語をステートレスに抽出し、NFC 正規化・長音トリム・単独中黒の 3 文字以上パート分割および中黒ありフル語登録・`ヴ`→バ行代替読み 1 パターン生成・反復擬音および静的ストップワード除外を行う。
  - 直前テキストは防御的上限 `maxPrecedingScanLength = 2_000` 文字全体で 1 回スパン抽出したうえで、300 文字境界またぎ語を分断せずに **① 直前 300 文字（末尾優先） → ② カーソル直後 200 文字（先頭優先） → ③ ウィンドウタイトル → ④ 直前 301〜2,000 文字（末尾優先）** の順で収集し、カタカナ密集文書でも 48 枠枯渇による直後・タイトル語欠落を防ぐ。
  - 今回の入力読みに部分一致する語だけへスコープ絞込（読み長降順・最大 16 件）し、`AzooKeyConverter` の `NSLock` 保護下で `KanaKanjiConverter.importDynamicUserDictionary` へ `CIDData.固有名詞.cid` / `MIDData.一般.mid`（`baseEntryValue = -10.0`・3 文字時 `-11.0`）として一時注入、変換直後に `defer` で必ず空配列 `[]` へクリアする。
  - 入力読み不一致時は空辞書のまま維持して静的キャッシュ（`ZenzaiMemoizationCache`）を阻害せず、変換器側へ揮発性語彙バッファを持たないため別文書遷移時の残留も起きない。ディスク書き出し禁止・完全メモリ完結。
  - `InputContext.secure`（`isSecureField == true`）時は抽出・動的辞書注入を完全にバイパスする。
- **機密入力欄（`InputContext.secure`）の完全バイパス**:
  - `IsSecureEventInputEnabled()` が真、またはフォーカス要素が `AXSecureTextField` の場合、文脈収集・動的カタカナ辞書注入・Zenzai 推論・リランキング・文節文脈合成（`ClauseContextComposer`）・文節後処理フック（`ClausePostProcessorRunner` / `AutoRerankingClausePostProcessor`）・確定履歴記録をすべてバイパスし、文脈なしの通常辞書変換のみを実行する。

### 2.5 文脈コレクター（Chrome / Gemini アプリ対応）
- **対象と責務分離**:
  - `App/Sources/ContextCollector.swift`（Accessibility API 収集層）と `Packages/IMECore/Sources/IMECore/Context/`（`InputContext` / `ContextAssembler` / `ContextTextExtractor` / `CommittedHistoryBuffer`）に分離。
- **取得対象と上限（層別独立トリミング）**:
  - アクティブアプリの Bundle ID / アプリ名
  - ウィンドウタイトル（`AXFocusedWindow` → `AXMainWindow`、最大 200 文字）
  - カーソル直前テキスト（最大 **2,000 文字**）およびカーソル直後テキスト（最大 200 文字）
  - 取得した 2,000 文字の `precedingText` に対し、各消費層が独立して必要幅のみ使用する（Zenzai 左文脈：40 文字＋文境界トリミング、全文リランカー：300 文字独立維持、自動文節リランカー：2,000 文字・距離減衰下限 `0.50`、動的カタカナ辞書：2,000 文字全体・近傍優先収集）。
- **パフォーマンス・Chromium 対応**:
  - 変換時の文脈取得は非同期実行し、全体タイムアウトバジェット **50ms**（単発 AX IPC タイムアウト **40ms**、確定時の軽量 SecureField 判定 **20ms**）で打ち切る。
  - `NSWorkspace` のアプリ切替監視により、Chrome や Chromium 系 PWA（Gemini 等）に対してプロセス単位で 1 回だけ `AXManualAccessibility` をバックグラウンド事前適用する。
  - **3,000 文字**を超える長文入力欄では `AXStringForRange` でカーソル周辺のみを部分取得（`utf16FetchBudget`：UTF-16 倍率 2、直前最大 4,000＋直後最大 400＝最大 4,400 UTF-16 単位）して IPC 転送量を抑える。
  - `AXStringForRange` 非対応アプリでの `AXValue` フォールバックに備え、`ContextTextExtractor.extract` / `trimPreceding` / `trimFollowing` は $O(\text{limit})$ の局所スライス実装とし、さらに **100,000 文字**を超える超巨大ドキュメントでは全文 IPC によるハングを防ぐため `AXValue` フォールバックを抑止して履歴フォールバックへ安全に逃がす。
  - **未確定文字列の剥離（実機対応）**: 変換開始時に Accessibility API の `AXValue` へ混入している現在の未確定文字列を、`ContextTextExtractor.extract(..., excludingMarkedText:)` によりカーソル境界から最大 1 回安全に剥離し、未確定読み自身が文脈へ自己混入するのを防ぐ（機密入力欄では未確定文字列自体を渡さない）。
- **フォールバック優先順位（`ContextAssembler`）**:
  1. 機密入力欄（`IsSecureEventInputEnabled()` またはフォーカス要素／直近親 2 階層以内に `AXSecureTextField`）→ 常に `InputContext.secure`（履歴フォールバック禁止）
  2. Accessibility 権限 ON かつ非空テキスト取得成功 → AX の前後テキストを採用（履歴を混ぜない）
  3. 権限 OFF / タイムアウト / 取得不可（Canvas 等） / 空欄 → メモリ上の `CommittedHistoryBuffer`（最大 **2,000 文字**）へ自動フォールバック
- **安全な実機計測 CLI**:
  - `SumiFuji --probe-context`（`Scripts/probe_context.sh`）により、テキスト本文・ウィンドウタイトルを 1 文字も扱わず、取得成否・文字数・`AXSecureTextField` 判定・所要時間（ms）のみを計測できる（`--max-preceding <文字数>` で取得上限を切替比較可能）。

### 2.6 未確定下線表示・候補ウィンドウ UI（実機対応含む）
- **TSM 標準属性による文節下線表示（`InputController`）**:
  - `IMECore` から受け取る純粋表現 `MarkedTextPresentation`（`MarkedTextSpan` 列・UTF-16 カーソル位置・注目文節先頭オフセット）を、`IMKInputController.mark(forStyle:at:)`（注目文節 `kTSMHiliteSelectedConvertedText` / 非注目文節 `kTSMHiliteConvertedText` / 未確定 `kTSMHiliteSelectedRawText`）で `NSAttributedString` へ変換し、`NSAttributedString.Key.markedClauseSegment` および太下線（`.thick`）／細下線（`.single`）のフォールバック属性を付与して `setMarkedText` へ渡す。
  - 初回変換待機中に未確定テキストが変化していない場合は不要な中間 `setMarkedText` をスキップし、Chrome 等の連続更新競合や太下線のチラつきを防ぐ。
- **フォーカスを奪わない候補ウィンドウ（`CandidateWindow` / `NonActivatingPanel`、9 件/ページ表示）**:
  - 複数文節の初回一括変換直後は下線表示のみ行い候補ウィンドウを非表示とし、2 回目の `Space` / `↓` で注目文節位置へ展開する（単一文節時は初回から表示）。
  - 座標取得が不安定なアプリ（Chrome / Electron / ターミナル等）に対応するため、**注目文節先頭（`anchorUTF16Offset`）→ 未確定先頭（`0`）→ マウスカーソル近傍 → メインスクリーン下部中央** の **4 段フォールバック** で画面内の安全な位置へ表示する。
  - **Spaces 切替時の非追従**: `NSWorkspace.activeSpaceDidChangeNotification` を購読し、仮想デスクトップ（Spaces）切替時に候補ウィンドウを即座に非表示（`hide()`）にして他スペースへ取り残されるのを防ぐ。

### 2.7 ユーザー辞書・文脈読み込み ON/OFF・別プロセス設定アプリ（Step 4C-1）
- **軽量共有モジュール `SumiFujiStorage`**:
  - `Packages/IMECore/Package.swift` に `Foundation` のみ依存のライブラリ `SumiFujiStorage` を分離し、`IMECore`（IME 本体）と `SumiFujiSettings`（設定アプリ）の双方から依存する（設定アプリへ `ZenzBackend.framework` をリンクさせない）。
  - 永続データは `~/Library/Application Support/SumiFuji/` 配下の `user_dictionary.tsv`・`romaji_custom.tsv`・`settings.json` のみに厳格分離し、取得文脈・動的辞書は揮発性を維持する。
- **ユーザー辞書（`user_dictionary.tsv`）と変換統合**:
  - 形式：`読み\t単語\t品詞(任意)\tコメント(任意)`（UTF-8 BOM なし LF 書き出し、読み込み時は BOM・CRLF 許容、`#` コメント行・空行を保持して atomic 置換）。未作成時は設定アプリ初回起動または「TSV を開く」押下時のみテンプレート生成（変換ホットパスでは自動生成しない）。
  - バリデーション：読みは NFC 正規化後ひらがな・全角カタカナ・`ー`・`・` のみ 1〜20 文字、単語は 1〜128 文字（制御文字・タブ・改行不可）、重複 `(katakanaReading, word)` 先勝ち排除、上限 10,000 件 / 2 MB。
  - 品詞マッピング（省略・未知時は `固有名詞`）：`固有名詞` (1288/501) / `名詞` (1285/501) / `サ変名詞` (1283/501) / `人名` (1289/501) / `姓` (1290/344) / `名` (1291/370) / `組織` (1292/378) / `地名` (1293/501) / `記号` (5/501)。
  - 変換エンジン統合：`AzooKeyConverter` の通常変換経路および軽量辞書ルックアップ（`reconvertClause`・単文節初回変換・`AutoRerankingClausePostProcessor`）の双方へ入力読み部分一致分のみ最大 32 件を `importDynamicUserDictionary` で一時注入し `defer` で空クリア（動的カタカナ辞書との重複時はユーザー辞書優先、`WarmupPromotingConverter` の昇格前後で同一プロバイダを共有）。
  - 候補順位と日常語非干渉：コスト基準は読み 3 文字以上 `-10.0`・1〜2 文字 `-11.5`・同一読み複数件 `-0.05 * index`（下限 `-14.5`）。入力読み全体が単一かな区間でユーザー辞書と完全一致する場合（`convert`・`convertWithClauses`・`reconvertClause`）は登録順で第 1 候補へ重複排除配置し、元の第 1 候補を直後へ保持する（ベース変換器が複数文節へ誤分割した場合も単一文節として救済）。同一読みに複数語登録されている場合は前段の優先配置後に `ContextRerankingConverter` が文脈一致語を自然に昇格する。一方、複文節・部分一致・かな英字混在・軽量辞書ルックアップ（`AutoRerankingClausePostProcessor` 用の 2 位以降補完）では従来どおり Zenzai／辞書優先を維持し、日常文中の日常語 1 位への干渉を抑止する。
  - 機密入力欄（`InputContext.secure`）ではユーザー辞書（ラティス注入・単体完全一致優先配置・軽量辞書ルックアップすべて）を完全バイパスする。
- **周囲文脈読み込み ON/OFF（`settings.json`）**:
  - `accessibilityContextEnabled`（既定 `true`）が OFF のとき、`ContextCollector` は `collectAsync` / `startMonitoringWorkspace` / `checkSecureFieldForCommitAsync` で `AXUIElement` / `AXManualAccessibility` 呼び出しを完全スキップし、`ContextAssembler` は `status = .disabledBySetting` で `CommittedHistoryBuffer` フォールバックへ落とす（`ContextProbeCLI` も連動計測）。
  - 設定 OFF 時でも `IsSecureEventInputEnabled()` による機密入力遮断と確定履歴記録抑止は確実に維持する。
- **入力メニューと別プロセス設定アプリ（`SumiFujiSettings.app`）**:
  - `InputController.menu()` は「SumiFuji 設定…」の 1 項目のみを返す。
  - `SumiFuji.app/Contents/Helpers/SumiFujiSettings.app`（Bundle ID: `io.github.koto-memo-labo.inputmethod.SumiFuji.Settings`、無通信 entitlements）として同梱。左サイドバー（「ユーザー辞書」「入力・キー操作」「文脈・プライバシー」）＋右ペインカード型 UI で変更は自動保存。
  - 通常アプリ（Dock 表示、`Cmd+W` / `Cmd+Q` 対応）かつ `applicationShouldTerminateAfterLastWindowClosed(_:)` で `true` を返しウィンドウ閉鎖時に即終了（常駐メモリ 0）。重複起動時は既存ウィンドウを最前面化。
  - `RuntimeServices` は（A）ローカル `DistributedNotificationCenter`（通知名と最小限の Bool 権限フラグのみ、本文・登録語・パスは一切乗せない）、（B）設定ディレクトリ `DispatchSource` 監視、（C）`converterQueue` でのスロットル付き `(mtime, size, inode)` チェックの 3 重経路でメインスレッド非接触のまま IME 再起動なしに自動反映する。

- **他 IME 辞書インポート（Step 4C-3：`UserDictionaryImporter` / `UserDictionaryImportSheet`）**:
  - 対応形式（自動判別・読み取り専用、インポート元ファイル上限 **8 MB**・通常ファイル `S_IFREG` のみ受理、元ファイルは一切変更しない）：
    - **TSV テキスト辞書（`.txt` / `.tsv`）**：Google 日本語入力（Mozc：UTF-8 BOM あり/なし）、Microsoft IME（UTF-16LE/BE BOM・UTF-8・条件付き Shift_JIS CP932、`!` ヘッダ行無視）、macOS 日本語 IM テキスト辞書／SumiFuji 形式（`#` コメント行無視、品詞列省略可）。Shift_JIS (CP932) フォールバックは UTF-8 厳密デコード失敗かつ NUL 非含有時に限り、MS-IME ヘッダまたは有効エントリ 1 件以上が抽出できる場合のみ受理してバイナリ誤読・文字化けを防止する。
    - **macOS 標準ユーザ辞書（`.plist`）**：`PropertyListSerialization` で XML / Binary 双方を読み取り、配列内 `{ "shortcut", "phrase" }` を読み／単語として取り込む（ASCII 略語等の読み規約外は書式対象外として安全にスキップ・件数報告）。
  - 品詞マッピング（`UserDictionaryImportPartOfSpeechMapper`）：主要品詞（`固有名詞`/`短縮よみ`→`固有名詞`、`名詞`/`普通名詞`/`名詞形動`/`単漢字`→`名詞`、`サ変名詞`/`さ変名詞`/`名詞サ変`→`サ変名詞`、`人名`・`姓`・`名`、`組織`/`団体`/`会社`→`組織`、`地名`/`地名その他`→`地名`、`記号`/`顔文字`→`記号`）を変換し、Mozc 固有の変換抑止指定 `抑制単語` は対象外スキップ、未知品詞および品詞省略時は既定の `固有名詞` へ安全フォールバックする（未知品詞フォールバック件数はプレビューへ明示）。
  - 非破壊マージとプレビュー確認 UI：`SumiFujiSettings`「ユーザー辞書」タブの「インポート…」から `NSOpenPanel`（単一選択・`UTType` 指定）で選択したファイルをバックグラウンド解析し、検出フォーマット・文字コード・新規追加件数・重複件数（既存／ファイル内）・書式対象外件数・上限超過切り捨て件数・先頭サンプルをプレビューシートで提示（0 件時は取り込みボタン無効化＋理由表示、シート表示中の `reloadAllFromDisk()` で状態がリセットされない）。承認時は `UserDictionaryStore.appendEntries(_:)` が最新ディスク状態へ TOCTOU 再照合（`(katakanaReading, word)` 先勝ち重複排除・10,000 件＋2 MB 二段上限ガード・既存ファイル破損保護）を行い、既存の `#` コメント行・空行・既存エントリを保持したまま **1 回の atomic 書き込み**と 1 回の `userDictionaryDidChangeNotification` 送信で IME 再起動なしに即時反映する。

### 2.8 ショートカットによるユーザー辞書直接起動・選択語句プリフィル・キーバインド変更（Step 4C-2）
- **ショートカット仕様とカスタマイズ（`UserDictionaryShortcutSetting` / `ShortcutConfiguration`）**:
  - 既定キーは **`Ctrl + Shift + D`**（`idle` 状態でのみ反応して `InputEffect.openUserDictionary` を発火し、`composingKana` / `composingAlphanumeric` / `converting` 中は既存規約どおり `.passThrough`）。
  - `InputStateMachine` は `idle` 状態でのみカスタムショートカット判定を `shouldPassThroughModifierEvent(_:)` より先に行うため、`Option` を含むカスタムキー（`Ctrl+Option+D`、`Option+Shift+D`、`Option+D` 等）にも対応する。
  - `KeyEventMapper` は `Ctrl` / `Option` 併用時に `charactersIgnoringModifiers` が制御文字やシフト後記号になる環境向けに英数字 `A`〜`Z`・`0`〜`9` 全仮想キーコードのフォールバックを備える。
  - `settings.json` の `userDictionaryShortcut`（`enabled`, `key`, `modifiers`）へ自動保存し、既存 3 重経路により IME 再起動なしで即時反映する。欠損キーは既定値（有効・`Ctrl+Shift+D`）へ安全フォールバックし、明示的な無効化（`enabled: false`）と区別する。
  - 安全バリデーション：許可対象は英数字（`A`〜`Z`, `0`〜`9`）＋ `Control` または `Option` を 1 つ以上含む組み合わせ（`Shift`・`Command` 併用可）。修飾なし・`Shift` のみ・`Command` のみ、`Ctrl+J/K/L`、特殊キー（Space / Enter / Tab / Esc / Delete / 矢印 / ファンクションキー等）は拒否し、単一修飾キー（例：`Option+D` / `Ctrl+D`）は許可しつつ衝突注意文を表示する。
  - 設定画面 UI：「入力・キー操作」タブへ独立コンポーネント `UserDictionaryShortcutCard` を配置（Step 4D-1 で「ユーザー辞書」タブから移設済み。有効/無効トグル、記号表記、`NSEvent` ローカルモニターによるキー記録＋`Esc` キャンセル、初期値リセット）。記録開始時に First Responder を解除し、記録終了・タブ遷移・非アクティブ化・ウィンドウ閉鎖時にモニターを確実に解除する。
- **2 段構えの選択テキスト取得とサニタイズ（クリップボード完全不使用）**:
  - **第 1 経路（`IMKTextInput`・AX 権限不要）**: `client.selectedRange()`（UTF-16 長 512 超は `attributedSubstring` 未呼出で即破棄）→ `client.attributedSubstring(from:)` で取得。非空の有効語句が取れた場合でも、AX 権限 ON かつ設定トグル ON 時は軽量 `AXSecureTextField` 確認（40ms タイムアウト）を挟んで機密欄を二重遮断する。
  - **第 2 経路（Accessibility API フォールバック）**: 第 1 経路が空を返したアプリ（Chrome / VSCode 等）向けに、**AX 権限 ON かつ `settings.json` の周囲文脈読み込みトグル ON のときに限り**、`ContextCollector.collectSelectedTextAsync`（全体 80ms / 単発 IPC 40ms タイムアウト・非ブロッキング）で `kAXSelectedTextAttribute`（空時は安全範囲内の `kAXStringForRangeParameterizedAttribute` のみ、`kAXValueAttribute` 全文読取は禁止）を取得する。
  - **機密入力欄遮断・サニタイズ（`UserDictionaryPrefillSanitizer`）**: `IsSecureEventInputEnabled()` または `AXSecureTextField` では選択テキスト取得を完全遮断して空欄で開く。NFC 正規化後、改行・タブ・制御文字・`U+2028`/`U+2029` を 1 文字でも含む場合、および非制御空白トリム後に空文字または 128 文字超となる場合は単語欄へセットせず空欄で開く（送信側・受信側の双方で二重適用）。
- **別プロセス間の揮発性ローカル IPC（`SettingsLaunchIPC`）**:
  - 選択語句はディスク・コマンドライン引数・`DistributedNotificationCenter.userInfo`・クリップボードへ一切書き出さない。
  - `SumiFuji` 本体側が `confstr(_CS_DARWIN_USER_TEMP_DIR)` 配下の `0700` 専用ディレクトリ内に `0600` の `AF_UNIX` ソケット（`DispatchSource.makeReadSource` 非ブロッキング）を待ち受け、保留中の `SettingsLaunchIntent` をメモリ上に最大 1 件（TTL 10 秒）保持する。
  - `accept()` 後に `getpeereid`（同一実効 UID）および `LOCAL_PEERPID`＋`proc_pidpath`（バンドル同梱の `Contents/Helpers/SumiFujiSettings.app/Contents/MacOS/SumiFujiSettings` と完全一致）を検証し、正規クライアントへ送信した瞬間にメモリから即破棄する（ワンショット消費）。
  - `SumiFujiSettings` は新規起動時（二重起動チェック通過後）および既起動時の再前面化通知受信時の単一経路でソケットからインテントを非同期 pull し、タブ切替・単語欄プリフィル・「読み」欄への初期フォーカス（`@FocusState`＋サイドバー奪取補完）を行う。通常起動（「SumiFuji 設定…」メニュー等）時は `SumiFuji` 側が保留インテントをクリアするため、既存入力内容を消さずに開く。

### 2.9 入力方式切替（JIS かな入力）・数字の入力幅・ローマ字カスタム（Step 4D-1 / Step 4D-2 / 記号・数字幅拡張）
- **入力方式切替と JIS かな入力（Step 4D-1：`JISKanaMapper` / `InputMode` / `InputConfiguration`）**:
  - `settings.json` の `inputMode`（`romaji` / `kana`、既定 `romaji`、欠損・不正値時は他フィールドを壊さず `romaji` へフォールバック）によりローマ字入力と JIS かな標準配列を切り替える。
  - `JISKanaMapper` は JIS かな標準配列の全 48 物理仮想キーコード（`kVK_JIS_Yen` / `kVK_JIS_Underscore` 含む）を重複なく定義し、濁点（`゛`・21 文字）および半濁点（`゜`・5 文字）は直前の未確定かなへ NFC 単一スカラーとして自動合成する（結合不可時は記号をそのまま出力）。かな入力時は Shift を小書き文字・記号入力に割り当て、Shift 一時英数モードを無効化する。
  - `InputStateMachine` は `InputConfiguration`（`inputMode`・`romajiTable`・`numberWidthMode`）を保持し、未確定・変換中の設定変更は保留して `idle` 境界（確定・Esc・Backspace 全消去・`reset()`・変換中次文字入力）で安全反映する。
- **数字の入力幅設定（`NumberWidthMode` / `settings.json` の `numberWidthMode`）**:
  - `settings.json` に `numberWidthMode`（`halfWidth` 既定 / `fullWidth`）を永続化する（欠損・未知文字列・型不正時は他フィールドを壊さず `halfWidth` へ安全フォールバック）。
  - 適用優先順位は **「`romaji_custom.tsv` カスタムルール > 数字幅設定 > 既定ローマ字テーブル」** とする。
    - ローマ字入力時：`RomajiTable.entries` をベースに `numberWidthMode == .fullWidth` のときのみ `"0"..."9"` → `"０"..."９"`（`RomajiTable.fullWidthNumberEntries` / `RomajiRuleTable.fullWidthNumbers`）のベース層を合成し、その上から `romaji_custom.tsv` を最優先でオーバーレイする（`romajiCustomEnabled == false` 時も `numberWidthMode` は維持される）。
    - JIS かな入力時：`InputStateMachine.resolveKanaModeUnit` の未マップフォールバック（テンキー数字 `0-9` 等）で `numberWidthMode == .fullWidth` の場合のみ全角 `０-９` へ変換し、`RomajiOutputUnit.romaji` に元の半角数字を保持する（物理数字行のかな入力および未マップ記号は現行挙動を維持）。
- **ローマ字カスタムの永続化とバリデーション（Step 4D-2：`RomajiCustomEntry` / `RomajiCustomTSVCodec` / `RomajiCustomStore`）**:
  - 永続ファイル：`~/Library/Application Support/SumiFuji/romaji_custom.tsv`（`打鍵\t出力\tコメント(任意)`、UTF-8 BOM なし LF 書き出し・BOM/CRLF/CR 許容読み込み、`#` コメント行・空行保持での追加／削除／全クリア、先勝ち重複排除、上限 **1,000 件 / 256 KB**）。変換・入力ホットパスでは自動生成せず、設定アプリの初回操作時（追加／TSV を開く）のみテンプレート生成する。
  - `settings.json` に `romajiCustomEnabled: Bool`（既定 `true`、欠損・型不正時は他フィールドを壊さず `true` へ安全フォールバック）を保持する。
  - バリデーション：打鍵（`input`）は空白を除く ASCII 印字文字（`0x21...0x7E`）1〜6 文字・英字小文字正規化・先頭 `#` 禁止（制御文字・タブ・改行・非 ASCII 不可）。出力（`output`）は NFC 正規化後 1〜16 文字・空文字／空白のみ／制御文字／タブ／改行／`U+2028`/`U+2029` 不可（ひらがな・全角カタカナ・記号・漢字・英数字を許可）。コメントは 1 行正規化。
  - `RomajiCustomStore` は `(mtime, size, inode)` 変更検知と世代番号管理を備え、不正 UTF-8 バイト列・256 KB 超過・書式不正行でもクラッシュせず安全フォールバックする。
- **オーバーレイテーブル・最長一致バックトラック・即時反映（`RomajiRuleTable` / `RomajiBuffer` / `RuntimeServices`）**:
  - `RomajiRuleTable` は共有不変 `.default` / `.fullWidthNumbers` と 3 層合成（`overlaying(customEntries:enabled:numberWidthMode:)`、`entries`・`validPrefixes`・`maxKeyLength` 事前計算・不変参照共有による O(1) コピー＆等価比較）を提供する。`romajiCustomEnabled == false` または有効エントリ 0 件時は `baseTable(for: numberWidthMode)` を O(1) で返す。
  - `RomajiBuffer` は `RomajiRuleTable` を参照し、**排他的完全一致 → プレフィックス待機 → 最長一致プレフィックス確定 → 撥音 `n` ルール → 促音ルール → 安全フォールバック** の順でバックトラック解決する。`flushUnit()` / `flushUnits()` も `table.entries` および最長一致プレフィックスを照合してから未登録単独 `n` → `ん` を適用するため、`"-"`＋`"--"` や `"ca"`＋`"can"`、`"1"`＋`"10"`、単一子音カスタムでも取りこぼしなく確定できる。
  - `RuntimeServices` は `RomajiCustomStore` と `SettingsStore` を既存 3 重監視経路（`romajiCustomDidChangeNotification` / `settingsDidChangeNotification` 分散通知・設定ディレクトリ `DispatchSource`・スロットル付きメタデータ検査）へ統合し、`(storeGeneration, numberWidthMode)` でキャッシュした不変 `RomajiRuleTable` を `currentInputConfiguration()` から O(1) 提供する（IME 再起動なし即反映）。
- **設定画面 UI（`InputKeyOperationsView` / `RomajiCustomCard` / `ContextPrivacyView`）**:
  - 「入力・キー操作」タブに **1 段目：入力方式**、**2 段目：数字の入力幅（半角（既定）／全角）**、**3 段目：`RomajiCustomCard`**、**4 段目：`UserDictionaryShortcutCard`** を配置する。「数字の入力幅」はローマ字入力・JIS かな入力（テンキー数字）の双方に適用されるため入力方式にかかわらず操作可能とし、変更は自動保存・通知で IME 再起動なしに即時反映する。
  - `RomajiCustomCard` は有効／無効トグル（自動保存＋通知）、追加フォーム（打鍵・出力・コメント任意・クリア／追加ボタン・エラー／ステータス表示）、操作バー（再読み込み・TSV を開く・確認アラート付きすべてクリア）、診断表示、個別削除付き一覧を提供し、かな入力選択中（`inputMode == .kana`）は `romajiCustomEnabled` や `romaji_custom.tsv` の保存値を変更・削除せずカード内操作を `.disabled(true)`・`.opacity(0.52)` でグレーアウトして「ローマ字入力のときに有効になります」を表示する。

---

## 3. セキュリティ・プライバシー要件およびローカルモデル配置

### 3.1 プライバシー・セキュリティ原則（OSS 公開前提）
- **完全ローカル・無通信**: `App/Resources/SumiFuji.entitlements` に通信権限を持たせず、外部送信処理や自動ダウンロード処理を一切実装しない。
- **オプトイン設計**: Accessibility 権限はデフォルト OFF 前提とし、`AXIsProcessTrusted()` のみで判定（勝手に権限ダイアログを出さない）。未許可でも IME の基本機能（入力・変換・確定・履歴フォールバック）が完全に動作する。
- **機密入力欄の完全除外**: `IsSecureEventInputEnabled()` が真のとき、および `AXSecureTextField` フォーカス時は、文脈取得・Zenzai 推論・リランキング・文節文脈合成・文節後処理フック・確定履歴バッファへの記録を一切行わない。
- **取得文脈の揮発性**: 取得した周囲テキスト・ウィンドウタイトル・確定履歴バッファはメモリ上のみで保持し、ディスク保存およびログ出力（`print` / `NSLog` / `os_log`）を禁止する。
- **個人データ・モデルの分離**: ローカル GGUF モデル、ユーザー辞書（`user_dictionary.tsv`）、ローマ字カスタム（`romaji_custom.tsv`）、設定（`settings.json`）、および将来の学習データは `~/Library/Application Support/SumiFuji/` 配下に保存し、Git リポジトリには一切含めない。

### 3.2 GGUF モデルのローカル配置仕様とフォールバック（`ZenzaiModelLocator`）
- **自動ダウンロードなし・`.app` バンドル非同梱**。
- **解決優先順位**:
  1. 環境変数 `SUMIFUJI_ZENZAI_MODEL_PATH`（設定時はそのパスのみを検証。無効な場合は意図しない別モデル誤読を防ぐため `nil` を返す）
  2. 新既定モデル：`~/Library/Application Support/SumiFuji/Models/zenz-v3.2-small-Q5_K_M.gguf`（`zenz-v3.2` 系では `enableRightSideContext = true` を自動有効化）
  3. 後方互換フォールバック：`~/Library/Application Support/SumiFuji/Models/zenz-v3.1-small.gguf`（非対応モデルでは安全弁として `enableRightSideContext = false` を自動適用）
  4. フォールバック探索：上記が存在しない場合、`~/Library/Application Support/SumiFuji/Models/` 配下の読み取り可能な `.gguf` ファイルを名前順で 1 件選択
- **未配置・破損時の動作**: エラーや警告ダイアログを出さず、`WarmupPromotingConverter` が `.fallbackOnly` へ遷移して軽量リランカー単体で継続動作する。

---

## 4. ディレクトリ構成・パッケージ設計・ビルド／配置ワークフロー

### 4.1 ディレクトリ構成（SwiftPM / VSCode 開発最適化）
コアロジックを `InputMethodKit` / `AppKit` から完全に分離した Swift Package（`Packages/IMECore`）として配置し、`App/` も SwiftPM（Swift 6.1 tools / macOS 14+ / `swift build --build-system swiftbuild`）でビルドする構成とする。

```text
sumifuji/
├── LICENSE                                   # MIT License（SumiFuji 本体）
├── THIRD_PARTY_LICENSES.md                   # 依存パッケージ・同梱辞書・ZenzBackend の帰属表示とライセンス条文
├── README.md                                 # 導入・ビルド・モデル配置・テスト実行ガイド
├── RULES.md                                  # 開発・プライバシー・コーディング規約
├── SPEC.md                                   # 本仕様書
├── Scripts/
│   ├── build_and_install.sh                  # SwiftPM ビルド → アイコン生成 → .app 組立 → 固定証明書署名 → インプレース配置・自動リロード
│   ├── generate_icons.sh                     # App/Resources/sumifuji.png から AppIcon.icns / MenuIcon.tiff を生成
│   ├── run_tests.sh                          # IMECore 単体テスト／ベンチマーク実行（CLT TestingMacros 自動対応）
│   ├── probe_context.sh                      # 本文非出力の文脈取得実機計測 CLI ラッパー
│   └── eval/                                 # 定量評価・文節診断スクリプトおよび公開ベンチマーク用データセット
│       ├── audit_clauses.py
│       ├── eval_dataset.json
│       ├── prepare_longform_from_text.py
│       ├── score_ime.py
│       └── score_longform.py
├── Packages/
│   └── IMECore/                              # InputMethodKit / AppKit 非依存の純粋 Swift Package
│       ├── Package.swift                     # SumiFujiStorage（Foundation のみ）＋ IMECore（opt-in Trait: Zenzai / ZenzaiCPU）
│       ├── Sources/
│       │   ├── SumiFujiStorage/              # 永続パス・設定 JSON・ユーザー辞書 TSV・他 IME インポート・ローマ字カスタム TSV・ショートカット設定・プリフィルサニタイザ・0600 ローカル IPC
│       │   └── IMECore/
│       │       ├── IMECore.swift
│       │       ├── Context/
│       │       │   ├── InputContext.swift          # 揮発性文脈モデル（.empty / .secure / hasSessionFollowingContext）
│       │       │   ├── CommittedHistoryBuffer.swift # メモリ上の確定履歴フォールバック（最大 2,000 文字）
│       │       │   ├── ContextTextExtractor.swift   # UTF-16 安全切り出し・文境界トリミング・部分取得ウィンドウ計算・未確定文字列剥離
│       │       │   ├── ContextKatakanaExtractor.swift # 周囲テキスト・タイトル由来カタカナ語のステートレス抽出・スコープ絞込（Phase 4A）
│       │       │   ├── ContextAssembler.swift       # 優先順位合成・SecureField 判定・メトリクス生成
│       │       │   └── ClauseContextComposer.swift  # 注目文節再変換・伸縮時の前後文節文脈合成
│       │       ├── Converter/
│       │       │   ├── ContextAwareConverter.swift    # 変換エンジン境界プロトコル（ClauseAwareConverter 含む）
│       │       │   ├── AzooKeyConverter.swift         # AzooKey + Zenzai アダプタ・混在セグメント変換・軽量辞書参照
│       │       │   ├── ClauseSegmenter.swift          # 日本語文法ベース 2 段階文節分割（Stage 1/2）・異常系フォールバック
│       │       │   ├── ClausePostProcessor.swift      # 文節後処理フックプロトコル・NoOp 実装・安全ランナー
│       │       │   ├── ContextLexicalScorer.swift     # 文脈照合・近接係数・トークン抽出・ブースト計算の共通コア
│       │       │   ├── ContextRerankingConverter.swift # 軽量ルールベース文脈リランカー・文節境界引き継ぎ
│       │       │   ├── AutoRerankingClausePostProcessor.swift # 文節自動リランク後処理（Phase 4B ガード強化・高速化・既定 ON）
│       │       │   ├── WarmupPromotingConverter.swift # 非同期プリウォーム・Hybrid 自動昇格
│       │       │   └── ZenzaiConfiguration.swift      # Zenzai 設定・Backend 判定・ローカルモデルロケータ
│       │       ├── Kana/
│       │       │   └── JISKanaMapper.swift            # JIS かな標準配列（48 物理キー・濁点/半濁点 NFC 合成）
│       │       ├── Romaji/
│       │       │   ├── RomajiTable.swift              # 既定ローマ字テーブル・不変 RomajiRuleTable オーバーレイ
│       │       │   └── RomajiBuffer.swift             # 最長一致バックトラック・flushUnit() テーブル照合対応バッファ
│       │       ├── State/
│       │       │   ├── KeyEvent.swift
│       │       │   ├── ConversionClause.swift         # 1 文節モデル・MarkedTextPresentation・再変換リクエスト
│       │       │   ├── InputState.swift
│       │       │   └── InputStateMachine.swift
│       │       └── Transform/
│       │           └── CharacterTransformer.swift # F6〜F10 / Ctrl+J/K/L 種別変換
│       └── Tests/IMECoreTests/               # 単体テスト・リランカー／Zenzai 4 パターン比較ベンチマーク
└── App/                                      # macOS InputMethodKit アプリ＋別プロセス設定アプリ（SwiftPM）
    ├── Package.swift                         # SumiFuji（Zenzai 有効 IMECore + SumiFujiStorage）＋ SumiFujiSettings（SumiFujiStorage のみ）
    ├── Resources/
    │   ├── Info.plist                        # InputMethodConnectionName, ComponentInputModeDict 等
    │   ├── SumiFuji.entitlements             # 通信権限なし設定
    │   ├── sumifuji.png                      # アプリアイコン・メニューバーアイコン生成用マスター画像
    │   ├── en.lproj/InfoPlist.strings
    │   └── ja.lproj/InfoPlist.strings
    ├── SettingsResources/
    │   ├── Info.plist                        # SumiFujiSettings.app メタデータ（通常アプリ）
    │   └── SumiFujiSettings.entitlements     # 通信権限なし設定
    ├── SettingsSources/                      # 別プロセス設定アプリ（SwiftUI + AppKit + SumiFujiStorage、ZenzBackend 非依存）
    └── Sources/
        ├── main.swift                        # IMKServer 起動（--probe-context CLI 分岐含む）
        ├── InputController.swift             # IMKInputController（キーイベント振り分け・1 項目入力メニュー）
        ├── KeyEventMapper.swift              # NSEvent → IMECore.KeyEvent 変換
        ├── RuntimeServices.swift             # 変換キュー・WarmupPromotingConverter・設定／辞書 3 重自動反映・確定履歴管理
        ├── ContextCollector.swift            # Accessibility API 文脈取得・設定 OFF スキップ・SecureField 除外
        ├── ContextProbeCLI.swift             # 本文非出力の実機計測 CLI（settings.json 連動）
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
  1. 環境変数 `SUMIFUJI_CODESIGN_IDENTITY`（証明書名または SHA-1 ハッシュ。`"-"` で明示アドホック、未検出・重複時はエラー終了）
  2. キーチェーン上のデフォルトローカル証明書 `"SumiFuji Local Dev"` を自動検出
  3. 未検出時はアドホック署名（`"-"`）へフォールバック
- **TCC 権限維持（CDHash 非依存化）**：固定証明書署名時は `--timestamp=none` を指定して Designated Requirement が CDHash に依存しない署名とし、再ビルド後のアクセシビリティ権限失効を防ぐ。
- **バンドル組み立て・アイコン生成・フレームワーク同梱・検証**：
  - `Scripts/generate_icons.sh` により `App/Resources/sumifuji.png` から `AppIcon.icns` および Retina 対応マルチページ `MenuIcon.tiff`（16x16 @72DPI + 32x32 @144DPI）を自動生成し、`SumiFuji.app/Contents/Resources/`（`AppIcon.icns`・`MenuIcon.tiff`）および `SumiFujiSettings.app/Contents/Resources/`（`AppIcon.icns`）へ同梱する。
  - `Contents/Resources/` へ `Info.plist`、`*.lproj`、AzooKey 辞書リソースバンドル（`*.bundle`）を同梱。
  - `Contents/Frameworks/` へ `ZenzBackend.framework` 等の `@rpath` 動的フレームワーク／`.dylib` を同梱し、バイナリの `LC_RPATH` に `@executable_path/../Frameworks` を保証する。
  - `Contents/Helpers/SumiFujiSettings.app` を組み立て、`otool -L` で `ZenzBackend.framework` 非リンクを検証する。
  - **内側→外側の明示署名**：`Contents/Frameworks/` 配下（entitlements なし）→ `Contents/Helpers/SumiFujiSettings.app`（無通信 entitlements）→ `SumiFuji.app` 本体（`--deep` なし、`SumiFuji.entitlements`）の順で署名する。
  - `otool -L` / `otool -l` による `@rpath` 解決・非リンク検証と、`codesign --verify --strict`（Frameworks）＋ `codesign --verify --deep --strict`（`SumiFujiSettings.app` / `SumiFuji.app`）で健全性を検証する。
- **インプレース配置と自動リロード**：
  - SumiFuji 選択中は一時的に別入力ソースへ退避 → 既存 `SumiFujiSettings` / `SumiFuji` プロセス停止 → `rsync -a --delete` で `~/Library/Input Methods/SumiFuji.app` へインプレース同期 → 必要時に TIS 登録および `TISEnableInputSource` で有効化 → `TISSelectInputSource` で自動リロード（元の入力ソース復元含む）。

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

### 5.3 Step 3-3（文節自動リランク後処理）定量評価および Oracle 診断結果
- **評価条件**：Release ビルド（`-c release --traits Zenzai`）/ Apple M4 / `zenz-v3.2-small-Q5_K_M.gguf` / `enableRightSideContext=true` / `requestRichCandidates=false` / `inferenceLimit=3` / `convertWithClauses` 経路（`SUMIFUJI_EVAL_CLAUSE_RERANK=0` vs `1`）
- **OFF（`NoOpClausePostProcessor`）vs ON（`AutoRerankingClausePostProcessor`）比較**：
  - **36 問（`eval_dataset.json`）**: Exact `32/36 (88.9%) → 32/36 (88.9%)`（Win 0 / Loss 0、CER `1.51% → 1.51%`）、定常レイテンシ mean `12.35 → 13.19 ms` (`+0.84 ms`) / p50 `9.80 → 11.68 ms` / p95 `27.21 → 24.02 ms`、発火 0 文、読み連結不変条件 36/36。
  - **Wikipedia 300 問（`eval_dataset_wiki_300.json`）**: Exact `213/300 (71.0%) → 210/300 (70.0%)`（Win 0 / Loss 3、Both Wrong 内改善 1 件 `wp007`、CER `3.30% → 3.37%`）、定常レイテンシ mean `33.11 → 38.43 ms` (`+5.31 ms`) / p50 `31.76 → 37.07 ms` (`+5.31 ms`) / p95 `51.63 → 61.42 ms` (`+9.79 ms`)、発火 4 文（4/1,537 文節）、読み連結不変条件 300/300、第 2 候補保持 4/4。
- **軽量辞書（Zenzai オフ）Oracle カバレッジおよび脱落内訳診断**：
  - 300 問の誤答 87 件の内訳は、単一文節差し替えで Exact 一致可能 66 件（75.9%）、複数文節独立誤り 9 件（10.3%）、連続複数文節・境界ズレ 12 件（13.8%）。個別評価 86 文節のうち軽量辞書 Top-5 に 54 文節（62.8%）、Top-20 に 69 文節（80.2%）の正解表記が存在した（36 問は 4/4 単一文節、Top-5: 2 件、Top-20: 3 件）。
  - 一方、辞書 Top-20 ヒットのうち現行 `ContextLexicalScorer` で文脈一致（`expectedBoost > 0`）したケースは、300 問の単一文節修正可能 50 ヒット中 **0 件**（複数誤り由来の `wp007` 1 文節のみ）、36 問の 3 ヒット中も **0 件**であった。
- **一括変換ベースライン（`zenzai` 単体 vs `hybrid`）および数文節チャンク逐次変換比較（Wikipedia 300 問）**：
  - **一括変換**: 36 問は `zenzai` / `hybrid` ともに `32/36 (88.9%, CER 1.51%)`（Win 0 / Loss 0、mean 12.32 vs 11.52 ms）、300 問は `zenzai 212/300 (70.7%) → hybrid 213/300 (71.0%)`（Win 1 / Loss 0、mean 32.96 vs 32.89 ms、候補 1 件のみ率 56.3%）。
  - **2 文節チャンク逐次変換（833 チャンク、平均 11.92 文字、候補 1 件のみ率 76.0%）**:
    - 新規入力（`following = nil`）: `zenzai` `196/300 (65.3%, 14.67 ms)` / `hybrid` `196/300 (65.3%, 14.62 ms)` / `hybrid+Step3-3` `193/300 (64.3%, Win 0 / Loss 3, 16.61 ms)`。
    - 文中編集（`following` 維持）: `zenzai` / `hybrid` ともに `203/300 (67.7%, 19.12 vs 19.16 ms)` / `hybrid+Step3-3` `200/300 (66.7%, Win 0 / Loss 3, 21.22 ms)`。
  - **1 文節チャンク逐次変換（1,537 チャンク、平均 6.46 文字、候補 1 件のみ率 68.3%、新規入力）**:
    - `zenzai` `193/300 (64.3%, CER 3.83%, 10.33 ms)` → `hybrid` `194/300 (64.7%, CER 3.77%, Win 1 / Loss 0, 10.32 ms)`。
  - **当時の判断（Step 3-3 時点）**: 現行 `hybrid`（`zenz-v3.2-small`＋右文脈 ON＋既存 `ContextRerankingConverter`）は全条件で追加レイテンシ実質 0.0 ms・Exact Loss 0 件かつ文脈一致語をほぼ取り切っており、Step 3-3 時点の語彙一致自動リランクは一括・チャンク変換ともに Exact Match 改善上限 +0 件（Loss 3 件）と確認されたため、この時点では `AutoRerankingClausePostProcessor` をオプトイン拡張として保持し、本番既定は `NoOpClausePostProcessor`（OFF）に据え置いた（軽量辞書の高い単文節カバレッジ 80.2% は Step 3-1 / 3-2 の注目文節フォーカス・候補展開 UI で活用）。※その後、Phase 4B にて安全ガード強化・3 層高速化を経て本番既定 ON へ昇格済み。
- **Phase 3.5（文節区切り改善後）300 問再計測・Oracle 診断（`zenz-v3.2-small`＋右文脈 ON・`-c release`）**：
  - **文節分割品質**：読み・表記連結不変条件 `300/300 (100%)` 維持。`len >= 12` が `135 → 22 件 (-83.7%)`、`len >= 15` が `52 → 5 件 (-90.4%)`、文中読点出現が `6 → 0 回` へ改善し、`len <= 2` 割合は `4.62% → 5.02%` と過細分化なし。
  - **Oracle 診断**：誤答文節の軽量辞書ヒット率が `80.23% (69/86) → 84.88% (73/86)` へ向上し、理論上限 Exact も `90.33% (271/300) → 91.67% (275/300)`（CER `1.52% → 1.40%`）へ改善。
  - **自動リランカー（`AutoRerankingClausePostProcessor`）再検証（Phase 3.5 当時）**：OFF `213/300 (71.0%, CER 3.30%, mean 34.20 ms)` に対し ON `209/300 (69.7%, CER 3.40%, mean 39.61 ms)`（**0 Win / 4 Loss**、Both Wrong 内部分改善 2 件）。混ぜ書き・ひらがな崩れ候補の誤昇格が主因であったため、Phase 3.5 時点では引き続き既定 OFF（`NoOpClausePostProcessor`）を維持していた（※その後、Phase 4B の安全ガード ①〜③ 導入と 3 層高速化により Exact Loss 0 を達成し、本番既定 ON へ昇格済み）。
- **Phase 3.6（Zenzai 左文脈クリーン化）3 データセット 2×2 アブレーション実測結果（`zenz-v3.2-small`＋右文脈 ON・`hybrid`・リランカー OFF 固定・`-c release --traits Zenzai`）**：
  - 現行（V0：`topic = ON`＋単純 `suffix(40)`）と採用構成（V3c：`enableWindowTitleAsTopic = false`＋`alignToSentenceBoundary = true`（残余 ≥ 4 文字・読点先頭ドロップ ≤ 10 文字限定））の比較：
    - **`eval_dataset_wiki_300.json`（300 問）**：Exact `213/300 (71.0%) → 215/300 (71.7%)`、CER `3.30% → 3.17%`（`wiki_title_hit` を含む全カテゴリで副作用なし：`wiki_title_hit` は `67/100 → 70/100` へ改善）。
    - **`eval_dataset_longform_v1.json`（40 文）**：Exact `26/40 (65.0%) → 27/40 (67.5%)`（`tech` ジャンルがタイトル語上書き解消により `9/13 → 11/13` へ改善）。
    - **ローカル実在小説テキスト（23 文）**：Exact `5/23 (21.7%)` 維持、CER `8.24% → 7.91%`、定常 p95 レイテンシ `78.59ms → 67.60ms`。
  - 単体テスト `176 tests in 18 suites` 全通過および実機ビルド配置・動作確認完了。
- **Phase 4A（Step 4A-1：周囲テキスト由来カタカナ語の動的辞書注入）3 データセット比較実測結果（`zenz-v3.2-small`＋右文脈 ON・`hybrid`・リランカー OFF 固定・`-c release --traits Zenzai`）**：
  - 確定パラメータ（`isEnabled = true`, `minimumLength = 3`, `maximumLength = 20`, `baseEntryValue = -10.0`, `shortEntryValuePenalty = -1.0`, `includeWindowTitle = true`, `enableVuBaFallback = true`, `enableNakaguroConcatenatedReading = false`）と OFF の比較：
    - **`eval_dataset_wiki_300.json`（300 問）**：Exact `215/300 (71.7%)`・CER `3.17%` 維持（Win 0 / Loss 0、カタカナ再登場語 62/62 = 100.0%、p50 `30.13→30.67ms` / p95 `50.89→50.85ms`）。
    - **`eval_dataset_longform_v1.json`（40 文）**：Exact `27/40 (67.5%)`・CER `2.35%` 維持（Win 0 / Loss 0、カタカナ再登場語 8/8 = 100.0%、p50 `49.03→49.39ms` / p95 `74.98→76.00ms`）。
    - **ローカル実在小説テキスト（23 文）**：Exact `5/23 (21.7%)` 維持（Loss 0、Both Wrong 内 2 件改善）、**CER `7.91% → 7.27%`（-0.64pt）**、**300 文字窓内カタカナ再登場語正答率 `2/4 (50.0%) → 4/4 (100.0%)`**（300 文字超のみ既出 `0/1`）、p50 `38.78→39.28ms` / p95 `66.39→66.46ms`。
  - 単体テスト `189 tests in 19 suites` 全通過。
- **Phase 4A（Step 4A-2：カーソル前文脈 2,000 文字拡張と層別トリミング）ベンチマーク・実機計測結果（`zenz-v3.2-small`＋右文脈 ON・`hybrid`・動的カタカナ辞書 ON・`-c release --traits Zenzai`）**：
  - **`eval_dataset_longform_v1.json`（40 文）**：`historyMax = 300` vs `2000` で Exact `27/40 (67.5%)`・CER `2.35%`・カタカナ再登場語 `8/8 (100.0%)` 維持（Win 0 / Loss 0、p50 `51.96→52.20ms`）。
  - **ローカル長文コーパス（178 文・約 6,943 文字、`--anonymize` 集計）**：
    - `historyMax = 300` → `1000` / `2000` で Exact `85/178 (47.8%) → 89/178 (50.0%)`（**Win 4 / Loss 0 / Net +4**）、CER `4.79% → 4.60%`（**-0.19pt**）。
    - 固定帯域別カタカナ再登場語正答率：`300 文字以内` `41/42 (97.6%)` 維持、**`301〜2,000 文字` `11/14 (78.6%) → 14/14 (100.0%)`（+3 件）**、`2,000 文字超` `2/3 (66.7%)`、`全既出合算` `54/59 (91.5%) → 57/59 (96.6%)`。
    - 定常レイテンシ p50 `35.97 → 34.56 ms` / p95 `77.60 → 77.23 ms`（悪化なし）。
  - **実機計測（`./Scripts/probe_context.sh --installed`）**：
    - テキストエディット（`partialRange=true`）：`--max-preceding 300` で定常 `1.02〜1.62 ms`、`--max-preceding 2000` で `precedingLen=2000`・定常 `1.03〜2.29 ms`（50ms バジェットに対し十分な余裕）。
    - Chrome 機密入力欄：`status=secureSkipped` / `precedingLen=0` / 定常 `0.01〜0.04 ms`。
  - 単体テスト `194 tests in 19 suites` 全通過。
- **Phase 4B（自動文節リランカー安全ガード強化・3 層高速化・本番既定 ON 化）3 データセット検証結果（`zenz-v3.2-small`＋右文脈 ON・動的カタカナ辞書 ON・履歴 2,000 文字・`-c release --traits Zenzai`）**：
  - 確定設定（`maxPrecedingScanLength = 2_000`, `proximityFloorRatio = 0.50`, `minimumTwoCharPartialPromotionBoost = 2.2`）による OFF / Cond B vs ON / Cond C 比較：
    - **`eval_dataset_wiki_300.json`（300 問）**：Exact `215/300 (71.7%)` 維持（Win 0 / Loss 0、BW 改善 1 / 悪化 0）、CER `3.17% → 3.15%`（-0.02pt）、発火 1 文 / 1 文節、読み連結 300/300・第 2 候補元 1 位保持 1/1。
    - **`eval_dataset_longform_v1.json`（40 文）**：Exact `27/40 (67.5%) → 28/40 (70.0%)`（**Win 1 / Loss 0**、BW 改善 2 / 悪化 0）、CER `2.35% → 2.16%`（**-0.19pt**）、発火 3 文 / 3 文節、読み連結 40/40・第 2 候補元 1 位保持 3/3。
    - **ローカル長文コーパス（178 文、`--anonymize` 集計）**：Exact `89/178 (50.0%) → 92/178 (51.7%)`（**Win 3 / Loss 0**、BW 改善 3 / 悪化 0）、CER `4.60% → 4.36%`（**-0.24pt**）、発火 6 文 / 7 文節、読み連結 178/178・第 2 候補元 1 位保持 7/7。
    - **走査幅アブレーション（ローカル長文 178 文、`twoCharMin = 2.2`）**：`scan=300`（Win 0 / Loss 0, BW 改善 1, CER 4.57%）→ `scan=1000`（Win 1 / Loss 0, BW 改善 3, CER 4.45%）→ `scan=2000`（**Win 3 / Loss 0, BW 改善 3, CER 4.36%**）。2-gram 事前インデックスにより 300→2,000 文字拡張の追加コスト増を約 +0.7〜+1.1ms に抑えつつ長距離同音語救済を獲得。
  - **Phase 4B.1（多ジャンル検証に基づくピンポイントガード補強）全 5 データセット再計測結果（計 866 文、外部コーパスはすべて `--anonymize` 集計）**：
    - **`eval_dataset_wiki_300.json`（300 文）**：Exact `215/300 (71.7%)` 維持（Win 0 / Loss 0、BW 改善 0 / 悪化 0）、CER `3.17% → 3.17%`、発火 0 文 / 0 文節、読み連結 300/300。
    - **`eval_dataset_longform_v1.json`（40 文）**：Exact `27/40 (67.5%) → 28/40 (70.0%)`（**Win 1 / Loss 0**、BW 改善 2 / 悪化 0）、CER `2.35% → 2.16%`（**-0.19pt**）、発火 3 文 / 3 文節、読み連結 40/40・第 2 候補元 1 位保持 3/3。
    - **ローカル長文小説コーパス（178 文、`--anonymize`）**：Exact `89/178 (50.0%) → 91/178 (51.1%)`（**Win 2 / Loss 0**、BW 改善 3 / 悪化 0）、CER `4.60% → 4.45%`（**-0.15pt**）、発火 5 文 / 5 文節、読み連結 178/178・第 2 候補元 1 位保持 5/5。
    - **現代 Web 記事コーパス（4 記事・173 文、`--anonymize`）**：Exact `111/173 (64.2%) → 112/173 (64.7%)`（**Win 1 / Loss 0**、BW 改善 1 / 悪化 1）、CER `2.16% → 2.10%`（**-0.06pt**）、カタカナ再登場語 `175/176 (99.4%) → 176/176 (100.0%)`、発火 3 文 / 3 文節、読み連結 173/173・第 2 候補元 1 位保持 3/3（Phase 4B 時点の Exact Loss 5 件を全件解消）。
    - **フォーマル話し言葉コーパス（3 ファイル・175 文、`--anonymize`）**：Exact `86/175 (49.1%) → 89/175 (50.9%)`（**Win 3 / Loss 0**、BW 改善 6 / 悪化 0）、CER `3.25% → 3.06%`（**-0.19pt**）、カタカナ再登場語 `28/29 (96.6%) → 29/29 (100.0%)`、発火 9 文 / 10 文節、読み連結 175/175・第 2 候補元 1 位保持 10/10。
    - **5 データセット合算（全 866 文）**：Exact `528/866 (61.0%) → 535/866 (61.8%)`（**Win 7 / Loss 0 / Net +7**）、**BW 改善 12 vs 悪化 1**、長文 4 データセットすべてで CER 改善、構造不変条件（読み連結 `866/866`・第 2 候補元 1 位保持 `21/21`）**100%**。単体テスト `204 tests in 19 suites` 全通過、実機ビルド配置完了。

### 5.4 公開ベンチマーク検証結果（MCK-Bench 400 / AJIMEE-Bench）
- 外部公開データセット本体は `.gitignore` 配下（`Scripts/eval/local_corpora/`）に分離し、Git リポジトリには含めない。以下は Phase 4B.1 以降の本番構成（`zenz-v3.2-small-Q5_K_M.gguf` / Metal GPU `-c release --traits Zenzai` / Apple M4 / 右文脈 ON / `inferenceLimit = 3` / `requestRichCandidates = false` / 動的カタカナ辞書 ON [`minLength = 3, baseValue = -10, includeTitle = true`] / 自動文節リランカー ON [`scanMax = 2000, proximityFloor = 0.50, twoCharPartialMinBoost = 2.2`] / ユーザー辞書なし、`EvalDatasetExportTests` の `convertWithClauses` 経路）での公式採点集計記録。

#### 5.4.1 MCK-Bench 400（文脈依存かな漢字変換：400 大問・931 文・8 分野）
- **出典・ライセンス**：[MCK-Bench 400（xoughn/mck-bench）](https://huggingface.co/datasets/xoughn/mck-bench)（[Exner](https://exner.jp/) 公開ベンチマーク、データ・採点コードともに **MIT License** `Copyright (c) 2026 xoughn`、取得版 commit `831aa92b3a28b2b531755c7592dfebaaded434ac` / 2026-12-23 修正反映版）。
- **評価条件**：公式採点スクリプト `score.py` 準拠（**NFKC 正規化**のうえ複数許容解 `answers` のいずれかと 1 位一致で正解。主指標：大問正解率、従指標：文ごと正解率 8 ジャンル単純平均 macro、ブートストラップ 1,000 回・seed=0 の 95% 信頼区間）。文脈あり条件では各文の `context`（2〜108 文字・平均 38.8 文字）を `preceding` として渡し、`following = ""`・`title = ""` とした。
- **条件比較サマリー**：

| 構成 | 文脈 | 大問正解率 (400) [95% CI] | 文ごと正解率 macro [95% CI] (micro) | CER [95% CI] | 定常レイテンシ mean / p50 / p95 / max (ms, n=928) |
|---|---|---:|---:|---:|---:|
| `plain`（辞書のみ） | なし | 8.00% (32/400) `[5.5, 10.8]` | 42.49% `[40.0, 45.1]` (42.43%, 395/931) | 17.72% `[16.3, 19.2]` | 2.74 / 2.30 / 6.10 / 11.85 |
| `cond0`（`hybrid`, リランカー OFF） | なし | 26.00% (104/400) `[21.8, 30.3]` | 58.80% `[56.0, 61.7]` (58.75%, 547/931) | 14.29% `[12.8, 15.9]` | 11.32 / 9.82 / 20.35 / 37.34 |
| `cond1`（`hybrid`, リランカー OFF） | あり | 73.00% (292/400) `[68.4, 77.3]` | 87.08% `[84.9, 89.2]` (87.11%, 811/931) | 3.91% `[3.1, 4.8]` | 14.99 / 13.49 / 25.37 / 62.44 |
| **`cond2`（`hybrid`, 本番構成 ON）** | **あり** | **73.00% (292/400) `[68.4, 77.3]`** | **87.08% `[84.9, 89.2]` (87.11%, 811/931)** | **3.91% `[3.1, 4.8]`** | **17.56 / 16.11 / 29.85 / 50.02** |

- **構成間差分・安全性**：
  - 文脈付与（`cond0 → cond1`）：大問 **+47.0 pt**（Win 194 / Loss 6、Net +188）、文ごと **+28.3 pt**（Win 273 / Loss 9、Net +264）、CER `14.29% → 3.91%`。
  - 本番構成（`cond2`）は `cond1`（自動リランカー OFF）・`zenzai` 単体・動的カタカナ OFF 診断条件と全 931 文で完全一致（自動リランカー発火 0 文 / 0 文節、評価文節数 1,908、読み不変条件 931/931、平均レイテンシ増分 `+2.57 ms`）。短文文脈連想ベンチマークにおいて独自拡張による劣化ゼロを確認。
  - 他 IME の公式基準値（Mozc 2.28：文脈なし条件、Exner LM 1.0：2026-12-20 版）は条件差・データセット版差があるため本表には混在させず、比較時は公式リポジトリを参照する。
- **型別内訳（`cond2` 本番構成）**：

| 大問の型 | 大問正解率 | 文ごと正解率 |
|---|---:|---:|
| 同音異義語（313 大問・750 文） | 70.6% (221/313) | 86.1% (646/750) |
| 区切り（44 大問・92 文） | 86.4% (38/44) | 93.5% (86/92) |
| 複合語（26 大問・54 文） | 73.1% (19/26) | 87.0% (47/54) |
| 活用・口語（17 大問・35 文） | 82.4% (14/17) | 91.4% (32/35) |

- **ジャンル別内訳（`cond2` 本番構成、各 50 大問、公式 `score.py` 95% CI）**：

| ジャンル | 大問正解率 [95% CI] | 文ごと正解率 [95% CI] |
|---|---:|---:|
| `chat` | 82.0% `[70.9, 91.7]` | 90.4% `[84.1, 95.7]` |
| `sns` | 76.0% `[63.6, 87.0]` | 86.2% `[78.7, 93.3]` |
| `official` | 74.0% `[60.8, 85.5]` | 88.7% `[82.9, 93.8]` |
| `encyclopedia` | 72.0% `[58.8, 84.8]` | 88.7% `[83.3, 93.8]` |
| `news` | 72.0% `[59.1, 84.2]` | 88.2% `[83.1, 93.4]` |
| `tech` | 72.0% `[58.9, 83.9]` | 85.5% `[78.4, 91.9]` |
| `mail` | 70.0% `[57.6, 82.5]` | 87.2% `[82.1, 92.6]` |
| `fiction` | 66.0% `[52.2, 78.4]` | 81.7% `[74.1, 88.7]` |

#### 5.4.2 AJIMEE-Bench（`JWTD_v2/v1`：200 件）
- **出典・ライセンス**：[azooKey/AJIMEE-Bench](https://github.com/azooKey/AJIMEE-Bench)（`JWTD_v2/v1`、commit `401666c`、元データ：[日本語 Wikipedia 入力誤りデータセット v2](https://nlp.ist.i.kyoto-u.ac.jp/?%E6%97%A5%E6%9C%AC%E8%AA%9EWikipedia%E5%85%A5%E5%8A%9B%E8%AA%A4%E3%82%8A%E3%83%87%E3%83%BC%E3%82%BF%E3%82%BB%E3%83%83%E3%83%88)）。評価データは元データ準拠の **CC BY-SA 3.0**、評価コード（`utils.py`・`test_utils.py`）は **CC0 1.0 Universal**。ライセンス分離のため、リポジトリにはデータ本体および個別文例を含めず集計スコアのみを記録する。
- **評価条件**：公式 `utils.py`（`test_utils.py` 通過検証済み）による複数許容解 **acc@1**（正規化なし完全一致）および **MinCER**（許容解集合に対する最小文字誤り率）。全 200 件（文脈なし 100 件・左文脈あり 100 件、左文脈 1〜67 文字・平均 12.8 文字）について、`context_text` を `preceding` へ渡し（`following = ""`, `title = ""`）、元データのカタカナ `input` をひらがな読みへ変換して一括入力（`splitted_input_for_limited_input_length` 未使用）。
- **計測結果**：

| 構成 | 全体 acc@1 (N=200) | 全体 MinCER | 文脈なし acc@1 / MinCER (N=100) | 左文脈あり acc@1 / MinCER (N=100) | 定常レイテンシ mean / p50 / p95 / max (ms, n=197) |
|---|---:|---:|---:|---:|---:|
| Baseline（`zenzai` 単体・動的カタカナ OFF・自動リランカー OFF） | 83.50% (167/200) | 2.064% | 86.00% (86/100) / 1.760% | 81.00% (81/100) / 2.368% | 24.32 / 19.35 / 65.82 / 126.81 |
| **本番構成（`hybrid`・動的カタカナ ON・自動リランカー ON）** | **83.50% (167/200)** | **2.064%** | **86.00% (86/100) / 1.760%** | **81.00% (81/100) / 2.368%** | **27.54 / 21.71 / 81.50 / 135.22** |

- **補足**：Baseline と本番構成で全 200 件の出力が完全一致（出力変化 0 件、Win 0 / Loss 0、自動リランカー発火 0 文 / 0 文節、評価文節数 1,201、読み不変条件 200/200）。また左文脈中に 3 文字以上のカタカナ語と入力読みが重複するケースは 0 件であり、Phase 4B.1 以降の文節カタカナ断片結合・ユーザー辞書統合（評価時未使用）によるスコア影響はない。

### 5.5 検証マイルストーン進捗
1. **M1（完了）**: コアロジック単体テスト（ローマ字変換、Shift 一時英数、`Backspace` 復帰、`AzooKeyConverter` 変換、確定履歴バッファ）。
2. **M2 / M2.5（完了）**: 最小 IME 実機動作（macOS + Chrome）、TIS 登録、`F6`〜`F10` / `Ctrl+J/K/L` 種別変換。
3. **M3（完了）**: 文脈コレクター実機検証（Chrome / Gemini でのタイトル・前後テキスト取得、レイテンシ計測、パスワード欄スキップ、`--probe-context` CLI）。
4. **Phase 2 実装・実機検証（完了）**:
   - 軽量ルールベースリランカー（`ContextRerankingConverter`）実装と有理飽和式・共通トークン除外・境界ガード強化
   - `IMECore` opt-in Zenzai Trait 統合と 4 パターン比較ベンチマーク（Hybrid Top-1 14/14、Metal 定常平均約 10ms / p95 約 13ms）
   - `zenz-v3.2-small`＋右文脈 ON の本番昇格と 36 問 / Wikipedia 300 問の定量評価基盤構築
   - `WarmupPromotingConverter` による非同期プリウォーム＆自動昇格の実機統合
   - 固定証明書署名（CDHash 非依存）・`ZenzBackend.framework` 同梱・`rsync -a --delete` インプレース配置と自動リロードの確立
5. **Phase 3 実装・実機検証・定量評価（完了）**:
   - 文節分割（`ClauseSegmenter`）・注目文節フォーカス移動＆プリフェッチ再変換・`Shift + ←/→` 文節伸縮・前後文節文脈合成（`ClauseContextComposer`）
   - 実機対応（AX テキストからの未確定文字列剥離、TSM 標準属性 `mark(forStyle:at:)` による太下線／細下線、候補ウィンドウ 4 段フォールバックと Spaces 切替時非追従）
   - 300 問文節分割健全性診断（不変条件 300/300、単一文節フォールバック 0/298）
   - Step 3-3 オプトイン自動リランク後処理基盤（`ClausePostProcessor` / `AutoRerankingClausePostProcessor`）実装と 36 問 / 300 問 OFF vs ON 比較＋Oracle 診断＋数文節チャンク逐次変換シミュレーションによる現行 `hybrid`（既定 OFF）維持判断
6. **Phase 3.5 実装・実機確認・300 問検証（完了）**:
   - `ClauseSegmenter` の日本語文法ベース 2 段階文節分割（Stage 1：`mid == 17` 境界またぎ連語の S1〜S4 展開＋連結不変検証、Stage 2：B0〜B3 境界判定＋過細分化防止ガード）実装と単体・統合テスト追加（171 tests in 17 suites 全通過）
   - 300 問文節診断（`len >= 12` 135→22 件、`len >= 15` 52→5 件、文中読点 6→0 回、`len <= 2` 4.62%→5.02%）、Oracle 診断（軽量辞書ヒット率 80.23%→84.88%、理論上限 Exact 90.33%→91.67%）、自動リランカー再検証（0 Win / 4 Loss のため既定 OFF 維持）、および実機体感確認完了
7. **Phase 3.6 実装・アブレーション検証・実機確認（完了）**:
   - `ZenzaiConfiguration.enableWindowTitleAsTopic` の既定 `false` 化（`ContextRerankingConverter` の `windowTitleWeight = 2.2` は維持）と、`ContextTextExtractor.trimPreceding` への文境界・読点境界トリミング（`alignToSentenceBoundary`：Step 0〜3・残余 ≥ 4 文字・読点ドロップ ≤ 10 文字限定）実装および `AzooKeyConverter.resolveZenzaiMode` への適用
   - 3 データセット 2×2 アブレーション実測（`wiki300` `213→215/300`・CER `3.30%→3.17%`、`longform_v1` `26→27/40`・`tech` `9→11/13`、ローカル実在小説テキスト 23 文 CER `8.24%→7.91%`・p95 `78.59ms→67.60ms`）、176 tests in 18 suites 全通過、および実機ビルド配置・動作確認完了
8. **Phase 4A（Step 4A-1 / 4A-2 完了）**:
   - **Step 4A-1**：周囲テキストおよびウィンドウタイトル由来カタカナ語のステートレス・入力読みスコープ動的辞書注入（`ContextKatakanaExtractor`＋`AzooKeyConverter` `importDynamicUserDictionary` 一時注入・`defer` 空クリア・`InputContext.secure` 完全バイパス）を実装し、3 データセット実測（全データセット Loss 0、ローカル実在小説テキスト CER `7.91%→7.27%`・300 文字窓内カタカナ再登場語 `2/4→4/4 (100%)`・p95 増分 +1ms 未満）に基づき本番既定 ON で昇格（189 tests in 19 suites 全通過）。
   - **Step 4A-2**：カーソル前文脈の取得幅および `CommittedHistoryBuffer` 上限を 300 文字 → 2,000 文字へ拡張（`followingText` / `windowTitle` は 200 文字据え置き）しつつ、層別独立トリミング（Zenzai 左文脈 40 文字＋文境界、リランカー 300 文字独立維持、動的カタカナ辞書 2,000 文字・近傍優先収集による 48 枠枯渇防止）および AX 部分取得最適化（`defaultPartialFetchThreshold = 3_000`、UTF-16 倍率 2、$O(\text{limit})$ 局所スライス、10 万文字超 `AXValue` フォールバック安全弁）を実装。ローカル長文コーパス（178 文・約 6,943 文字）で `301〜2,000 文字` 帯域カタカナ再登場語 `78.6%→100.0%`・Win 4 / Loss 0・CER `-0.19pt`、実機 `probe_context.sh` で `precedingLen=2000` 定常 `1.03〜2.29 ms`・Chrome 機密欄 `0.01〜0.04 ms` (`secureSkipped`) を確認（194 tests in 19 suites 全通過）。
9. **Phase 4B / 4B.1（完了）**:
   - 自動文節リランカー（`AutoRerankingClausePostProcessor`）の安全ガード強化（ガード ① 混ぜ書き禁止・分断サブトークン除外、ガード ② 末尾連続ひらがな列整合・形態素 CID 非サ変結合抑制・語尾途中切り全文一致防止・1 文字漢字単独抑制・2 文字部分一致下限 `2.2`）および 3 層高速化（軽量辞書専用オプション・独立セッション・2-gram 事前インデックス `PreparedContextSource`・事前スキップ・同一文内キャッシュ）を実装し、`WarmupPromotingConverter.makeDefaultHybrid` で本番既定 ON 化（走査幅 2,000 文字・`proximityFloorRatio = 0.50`・`minimumTwoCharPartialPromotionBoost = 2.2`、全文リランカー本体は 300 文字維持）。
   - **Phase 4B.1** にて多ジャンル長文検証で顕在化した 3 つの抜け穴を補強（① 全ひらがな→2 文字内容語の語尾ドロップ例外を近傍 300 文字以内／タイトル・複数回出現へ限定、② 2 文字漢字の複合語内部分文字列 `[漢][AB]` / `[AB][漢][漢]` 除外＋遠方単発全文一致への `2.2` 閾値整合、③ ASCII 英数字含有読みの事前スキップ＋ASCII 大小文字差のみ候補の昇格禁止）。
   - 全 5 データセット（計 866 文）で **Exact Loss = 0・Win 7 / Loss 0・BW 改善 12 vs 悪化 1・構造不変条件 100%** を達成、全 204 テスト通過および実機ビルド配置完了。
   - **実機 UX 改善（カタカナ過細分化防止・再変換候補補完）**：`ClauseSegmenter` Stage 2 に連続純カタカナ短断片結合ガード（小書きカタカナ／長音始まり、または 2 文字以下の純カタカナ断片を同一文節へ結合し、3 文字以上同士の自然な 2 語分割は維持）を追加し、`AzooKeyConverter` / `ContextRerankingConverter` の Zenzai ON 単文節再変換（`reconvertClause`）および単文節初回変換へ軽量辞書候補マージ補完（1 位順位・複文節初回変換レイテンシ・`InputContext.secure` 非干渉）を実装。全 210 テスト（19 スイート）通過および実機確認完了。
10. **Phase 4C（Step 4C-1 / Step 4C-2 / Step 4C-3 完了）**:
    - **Step 4C-1**：`SumiFujiStorage` モジュール分離、ユーザー辞書（`user_dictionary.tsv`：TSV コーデック・バリデーション・9 品詞 CID/MID・入力読みスコープ注入＋完全一致 2 位以降補完・日常語非干渉・`InputContext.secure` 完全バイパス）、周囲文脈読み込み ON/OFF トグル（`settings.json`・`disabledBySetting`・OFF 時 AX 完全スキップ＋`IsSecureEventInputEnabled()` 遮断維持）、別プロセス設定アプリ `SumiFujiSettings.app`（`ZenzBackend.framework` 非リンク・ウィンドウ閉鎖即終了・3 重自動反映）を実装。
    - **Step 4C-2**：ユーザー辞書直接起動ショートカット（既定 `Ctrl+Shift+D`、`idle` のみ反応・非 `idle` 透過、設定画面からのキーバインド変更・有効/無効・初期値リセット＋安全バリデーション＋IME 再起動なし即時反映）、クリップボード不使用の 2 段構え選択テキスト取得（`IMKTextInput`＋AX `kAXSelectedTextAttribute` 80ms フォールバック・`IsSecureEventInputEnabled()`/`AXSecureTextField` 完全遮断・`UserDictionaryPrefillSanitizer`）、`0600` ローカル `AF_UNIX` ソケットによるワンショット揮発性 IPC（`getpeereid`/`LOCAL_PEERPID`/`proc_pidpath` 検証・TTL 10 秒）、および「読み」欄初期フォーカス＋Enter 登録 UX を実装。単体テスト 234 tests / 21 suites（Trait なし・`-c release --traits Zenzai` 双方）・静的規約チェック 0 件違反・実機ビルド配置／固定証明書署名／依存検証を全通過。
    - **Step 4C-3**：他 IME 辞書インポート機能（Google 日本語入力 / Microsoft IME（UTF-16 BOM・UTF-8・条件付き Shift_JIS CP932・`!` ヘッダ）/ macOS テキスト辞書・SumiFuji TSV / macOS 標準ユーザ辞書 `.plist`（XML・Binary）の自動判別、主要品詞マッピング＋Mozc `抑制単語` スキップ＋未知品詞フォールバック、8 MB 読込上限・10,000 件＋2 MB 二段上限ガード、TOCTOU 再照合付き 1 回 atomic 非破壊マージ、および `SumiFujiSettings` プレビュー確認シート UI）を実装。
11. **Phase 4D（Step 4D-1 / Step 4D-2 完了）**:
    - **Step 4D-1**：設定アプリへ「入力・キー操作」タブを新設（辞書ショートカットカード移設）し、`settings.json` の `inputMode` によるローマ字入力／JIS かな標準配列（全 48 物理キー・濁点 21 文字／半濁点 5 文字 NFC 後置合成・JIS 固有キー対応・Shift 一時英数無効化）の切替と `InputStateMachine` の `idle` 境界安全反映を実装。
    - **Step 4D-2**：ローマ字カスタム（`romaji_custom.tsv`：TSV コーデック・バリデーション・コメント保持での追加／削除／全クリア・1,000 件 / 256 KB 上限・設定初回操作時のみテンプレート生成・破損データ安全フォールバック、`settings.json` の `romajiCustomEnabled`）、不変 `RomajiRuleTable` オーバーレイ（無効・0 件時は `.default` で既存挙動 100% 一致）、`RomajiBuffer` 最長一致プレフィックスバックトラック＆`flushUnit()` テーブル照合、`RuntimeServices` の 3 重監視統合＋世代番号キャッシュによる O(1) 即時反映、`SumiFujiSettings` の `RomajiCustomCard`（かな入力選択時のグレーアウト＆保存値非破壊）および `ContextPrivacyView` 反映を実装。単体テスト **262 tests / 23 suites**（Trait なし・`-c release --traits Zenzai` 双方）・静的規約チェック違反 0 件・実機ビルド配置／固定証明書署名／`SumiFujiSettings` の `ZenzBackend.framework` 非リンク検証を全通過。
12. **OSS 公開準備・ブランディング整備（完了）**:
    - 正式名称 `SumiFuji` への統一・バンドル／設定パス整備、アイコン自動生成・組み込み（`App/Resources/sumifuji.png`＋`Scripts/generate_icons.sh` による `AppIcon.icns` / Retina `MenuIcon.tiff` 生成・同梱）、全 **284 tests / 24 suites** 通過、および OSS 公開ドキュメント・ライセンス整備（`LICENSE`・`THIRD_PARTY_LICENSES.md`・`README.md`・`SPEC.md`・`RULES.md`）を完了。
13. **主要記号の全角・和文記号化および数字の入力幅設定（完了）**:
    - ローマ字入力時の既定記号テーブル（Google 日本語入力 / macOS 標準 IM 準拠、`n'` 撥音維持・`¥`/`\` 分離・`Shift` 一時英数保護）、`settings.json` の `numberWidthMode`（`halfWidth` 既定 / `fullWidth`、`romaji_custom.tsv` > 数字幅設定 > 既定テーブルの 3 層優先合成、JIS かな入力テンキー数字対応）、単体全角括弧（`（` `）` `｛` `｝`）の半角候補補完、`CharacterTransformer` の和文記号（`〜` `’` `”` `￥`）整合、`RuntimeServices` キャッシュ更新、および `SumiFujiSettings`「入力・キー操作」タブ UI を実装。単体テスト **297 tests / 24 suites**（Trait なし・`-c release --traits Zenzai` 双方）全通過および実機ビルド配置・動作確認完了。
14. **単文節・再変換の候補上限拡張および Zenzai ON 時の軽量辞書マージ順序是正（完了）**:
    - 単一文節変換および `reconvertClause` の候補上限を `45` 件（9 件 × 5 ページ相当）へ拡張して複数文節初回変換上限（`10` 件 / `N_best = 10`）と分離（`WarmupPromotingConverter.makeDefaultHybrid` 昇格前後引き継ぎ・軽量辞書 `N_best` 上限 `10` 調整）。
    - Zenzai ON 時の単文節初回変換および `reconvertClause` における `mergeSupplementaryCandidates` の合成順を「個人ユーザー辞書完全一致 → Zenzai 上位保護枠（既定 `2` 件 / Rich 時 `3` 件）→ 軽量辞書候補（BOS 連接あり）→ Zenzai 残余候補 → 未変換読み・単体括弧半角補完」へ是正し、同音異義語・一般教養語の候補欠落を解消。
    - `ContextRerankingConverter` にリランキング評価対象上限 `maxRerankCandidateCount = 15`（16 位以降は元順維持）を導入。単体テスト **302 tests / 24 suites**（Trait なし・`-c release --traits Zenzai` 双方、`ZenzaiBenchmarkTests` Hybrid 14/14 = 100.0% 維持）全通過および実機ビルド配置・動作確認完了。
