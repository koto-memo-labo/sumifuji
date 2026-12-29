import Testing
@testable import IMECore

@Suite("文脈コレクター純粋ロジック（テキスト切り出し・フォールバック・SecureField 除外）のテスト")
struct ContextCollectorLogicTests {
    // MARK: - ContextTextExtractor

    @Test("カーソル位置指定で前後テキストを正しく分離できる")
    func extractsPrecedingAndFollowingAtCaret() {
        let text = "今日はGitHubでコードを書く"
        // "今日はGitHub" は UTF-16 で 9 コード単位
        let caretUTF16 = "今日はGitHub".utf16.count
        let slice = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: caretUTF16, length: 0)
        )

        #expect(slice.precedingText == "今日はGitHub")
        #expect(slice.followingText == "でコードを書く")
        #expect(slice.hasAnyText)
    }

    @Test("選択範囲があるときは選択開始前を直前、選択終了後を直後として抽出する")
    func extractsAroundSelectionRange() {
        let text = "昨日の会議メモを共有します"
        let prefixCount = "昨日の".utf16.count
        let selectedCount = "会議メモ".utf16.count
        let slice = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: prefixCount, length: selectedCount)
        )

        #expect(slice.precedingText == "昨日の")
        #expect(slice.followingText == "を共有します")
    }

    @Test("上限文字数超過時は直前テキストの末尾側と直後テキストの先頭側を優先保持する")
    func trimsLongPrecedingFromEndAndFollowingFromStart() {
        let text = "0123456789abcdefghij"
        let slice = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: 10, length: 0),
            maxPrecedingLength: 4,
            maxFollowingLength: 3
        )

        #expect(slice.precedingText == "6789")
        #expect(slice.followingText == "abc")
    }

    @Test("絵文字・サロゲートペアを含む文字列のUTF-16境界と途中オフセットを安全に処理できる")
    func handlesEmojiAndMidSurrogateOffsetSafely() {
        let text = "あ😀い👨‍👩‍👧‍👦う"
        // "あ😀" の後ろ（UTF-16 で 1 + 2 = 3）
        let afterFirstEmoji = "あ😀".utf16.count
        let exactSlice = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: afterFirstEmoji, length: 0)
        )
        #expect(exactSlice.precedingText == "あ😀")
        #expect(exactSlice.followingText == "い👨‍👩‍👧‍👦う")

        // "😀" のサロゲートペア途中（オフセット 2）を指定してもクラッシュせず境界補正される
        let midSurrogateSlice = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: 2, length: 0)
        )
        #expect(midSurrogateSlice.precedingText == "あ")
        #expect(midSurrogateSlice.followingText == "い👨‍👩‍👧‍👦う")
    }

    @Test("カーソルが先頭・末尾のときは空側が nil になる")
    func returnsNilForEmptySideAtBoundaries() {
        let text = "テスト文字列"

        let atStart = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: 0, length: 0)
        )
        #expect(atStart.precedingText == nil)
        #expect(atStart.followingText == "テスト文字列")

        let atEnd = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: text.utf16.count, length: 0)
        )
        #expect(atEnd.precedingText == "テスト文字列")
        #expect(atEnd.followingText == nil)
    }

    @Test("範囲外の UTF-16 オフセットや負数が安全にクランプされる")
    func clampsOutOfBoundsUTF16Range() {
        let text = "abc"

        let negative = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: -50, length: -10)
        )
        #expect(negative.precedingText == nil)
        #expect(negative.followingText == "abc")

        let overflow = ContextTextExtractor.extract(
            from: text,
            selectedUTF16Range: UTF16Range(location: 999, length: 500)
        )
        #expect(overflow.precedingText == "abc")
        #expect(overflow.followingText == nil)
    }

    @Test("selectedUTF16Range が nil のときは末尾から直前テキストを抽出し直後は nil とする")
    func fallsBackToEndOfTextWhenSelectedRangeIsNil() {
        let slice = ContextTextExtractor.extract(
            from: "1234567890",
            selectedUTF16Range: nil,
            maxPrecedingLength: 5,
            maxFollowingLength: 5
        )
        #expect(slice.precedingText == "67890")
        #expect(slice.followingText == nil)
    }

    @Test("ウィンドウタイトルの空白除去・改行置換・上限トリミングが正しく動作する")
    func normalizesAndTrimsWindowTitle() {
        #expect(ContextTextExtractor.trimWindowTitle("   \n\t  ") == nil)
        #expect(ContextTextExtractor.trimWindowTitle(nil) == nil)
        #expect(ContextTextExtractor.trimWindowTitle("  Gemini\nチャット  ") == "Gemini チャット")
        #expect(ContextTextExtractor.trimWindowTitle("1234567890", maxLength: 6) == "123456")
    }

    @Test("trimPreceding の文境界・読点境界トリミングがエッジケースを含めて仕様どおり動作する")
    func trimsPrecedingAtSentenceAndBoundedClauseBoundariesSafely() {
        // 1. 40 文字以下は切り詰め未発生のため途中に句読点があっても全量保持
        let shortWithPunct = "短い文。次の文、さらに続く。"
        #expect(shortWithPunct.count <= 40)
        #expect(
            ContextTextExtractor.trimPreceding(shortWithPunct, maxLength: 40, alignToSentenceBoundary: true)
                == shortWithPunct
        )

        // 2. 末尾のみに句点「。」がある 40 文字超の前文でも空文字にならず末尾 40 文字を保持（末尾句点保護）
        let onlyTrailingPeriod = "そのため高度な分散処理と厳格な監視体制を備えた複数の検証環境において設定ファイルを自動生成することが義務づけられていた。"
        #expect(onlyTrailingPeriod.count > 40)
        let trailingProtected = ContextTextExtractor.trimPreceding(
            onlyTrailingPeriod,
            maxLength: 40,
            alignToSentenceBoundary: true
        )
        #expect(trailingProtected == String(onlyTrailingPeriod.suffix(40)))
        #expect(trailingProtected?.isEmpty == false)

        // 3. 文境界（。/！/？/\n/\r\n）の直後から開始し、直後の半角・全角空白もスキップ
        let multiSentence = "駅前へ出てみると、観光客を目当てにした案内所がずらりと並んでいる。焼きたてパンの香りに心が動くが、そのまま通り過ぎる。"
        #expect(
            ContextTextExtractor.trimPreceding(multiSentence, maxLength: 40, alignToSentenceBoundary: true)
                == "焼きたてパンの香りに心が動くが、そのまま通り過ぎる。"
        )
        let withExclamationAndFullWidthSpace = "前の文がここで強く終わる！　次の段落はここから自然に始まっていく文章になっている。"
        #expect(
            ContextTextExtractor.trimPreceding(
                withExclamationAndFullWidthSpace,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == "次の段落はここから自然に始まっていく文章になっている。"
        )
        let withQuestionAndCRLF = "本当にもう準備は完了しているだろうか？\r\n  新しい運用手順について確認を進めておく。"
        #expect(
            ContextTextExtractor.trimPreceding(
                withQuestionAndCRLF,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == "新しい運用手順について確認を進めておく。"
        )
        let withNewline = "一つ目の箇条書きがかなり長く続いてここで改行される\n二つ目の項目として設計方針を確認する。"
        #expect(
            ContextTextExtractor.trimPreceding(withNewline, maxLength: 40, alignToSentenceBoundary: true)
                == "二つ目の項目として設計方針を確認する。"
        )

        // 4. 鍵括弧「」・閉じ括弧処理（ウィンドウ内「。」および Step 0 切り出し直前の文境界保護）
        let closingQuoteInWindow = "「この懐中時計と古い手帳が出てきたんです。」千尋が差し出した包みを、霧島は傷つけないよう両手で丁寧に受け取った。"
        #expect(
            ContextTextExtractor.trimPreceding(
                closingQuoteInWindow,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == "千尋が差し出した包みを、霧島は傷つけないよう両手で丁寧に受け取った。"
        )
        // Step 0: 「。」の直後の「」がちょうど 40 文字ウィンドウ先頭に掛かるケース（連続会話文）
        let quoteNext = "「ええ、祖父の遺品を整理していたら、この懐中時計と古い手帳が出てきたんです。」"
        let adjacentQuotes = "また白樺坂まで来てくれたのですか。」" + quoteNext
        #expect(adjacentQuotes.suffix(40).hasPrefix("」「"))
        #expect(
            ContextTextExtractor.trimPreceding(adjacentQuotes, maxLength: 40, alignToSentenceBoundary: true)
                == quoteNext
        )
        // Step 0: 「。」の後ろの「」がウィンドウ先頭に掛かり地の文へ続くケース
        let narrationAfterQuote = "店内の振り子時計が穏やかな音を刻む中、霧島はゆっくりと当時の記憶を語り始めた。"
        let quoteToNarration = "記録が書いてありました。」" + narrationAfterQuote
        #expect(quoteToNarration.suffix(40).hasPrefix("」店内"))
        #expect(
            ContextTextExtractor.trimPreceding(quoteToNarration, maxLength: 40, alignToSentenceBoundary: true)
                == narrationAfterQuote
        )
        // Step 0: 切り出し直前がちょうど「。」で次文がぴったり 40 文字なら読点で切らず 40 文字全量保持
        let exactFortySentence = "住民説明会では、霞野市が示した試行期間中の連絡手順や警報の基準に質問が集中した。"
        #expect(exactFortySentence.count == 40)
        let precedingPlusExactForty = "前の文はここで終わる。" + exactFortySentence
        #expect(
            ContextTextExtractor.trimPreceding(
                precedingPlusExactForty,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == exactFortySentence
        )

        // 5. 読点境界とドロップ上限（既定 10 文字）
        // 先頭 6 文字の短い途切れ断片（市では近年、）は除去される
        let shortCommaPrefix = "霞野市では近年、豪雨による浸水被害が相次ぎ、排水設備の早急な整備が課題となっていた。"
        #expect(shortCommaPrefix.suffix(40).hasPrefix("市では近年、"))
        #expect(
            ContextTextExtractor.trimPreceding(shortCommaPrefix, maxLength: 40, alignToSentenceBoundary: true)
                == "豪雨による浸水被害が相次ぎ、排水設備の早急な整備が課題となっていた。"
        )
        // 先頭 15 文字以降にしか読点がない場合はドロップ上限超過のため 40 文字を保持
        let longCommaPrefix = "欠けたままの部品が到着することを初期不良といい、その逆に検査を通過した製品を通常出荷という。"
        #expect(longCommaPrefix.suffix(40).hasPrefix("部品が到着することを初期不良といい、"))
        #expect(
            ContextTextExtractor.trimPreceding(longCommaPrefix, maxLength: 40, alignToSentenceBoundary: true)
                == String(longCommaPrefix.suffix(40))
        )
        // Step 2a: 切り出し直前が読点「、」なら先頭 10 文字以内に読点があってもそのまま 40 文字を節頭として保持
        let exactFortyAfterComma = "政治的課題、経済的課題について議論する会合であり、毎年の首脳が集まって協議する。"
        #expect(exactFortyAfterComma.count == 40)
        let commaBeforeWindow = "各国の代表者、" + exactFortyAfterComma
        #expect(
            ContextTextExtractor.trimPreceding(commaBeforeWindow, maxLength: 40, alignToSentenceBoundary: true)
                == exactFortyAfterComma
        )

        // 6. 残余極短ガード（文境界の後ろが 4 文字未満なら棄却し、より安全な読点境界または末尾 40 文字へフォールバック）
        let tailGuardSentenceOnly = "これは句点まで読点が一つも存在しないままとても長く続いて末尾の直前で切れる文です。あ。"
        #expect(tailGuardSentenceOnly.count > 40)
        #expect(
            ContextTextExtractor.trimPreceding(
                tailGuardSentenceOnly,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == String(tailGuardSentenceOnly.suffix(40))
        )
        let tailGuardFallsBackToShortComma = "前置きは省略、ここから先は読点なしで長い説明文が続いて末尾直前に短い返事がある。あ。"
        #expect(tailGuardFallsBackToShortComma.suffix(40).hasPrefix("きは省略、"))
        #expect(
            ContextTextExtractor.trimPreceding(
                tailGuardFallsBackToShortComma,
                maxLength: 40,
                alignToSentenceBoundary: true
            ) == "ここから先は読点なしで長い説明文が続いて末尾直前に短い返事がある。あ。"
        )

        // 7. 句読点なし（URL・チャット・英数字列）では nil にならず suffix(maxLength) を返す
        let urlText = "https://example.com/documentation/swift/context-text-extractor/trim-preceding-reference"
        #expect(
            ContextTextExtractor.trimPreceding(urlText, maxLength: 40, alignToSentenceBoundary: true)
                == String(urlText.suffix(40))
        )

        // 8. 既定呼び出し（alignToSentenceBoundary: false）は従来の単純 suffix(maxLength) を 100% 維持
        #expect(
            ContextTextExtractor.trimPreceding(multiSentence, maxLength: 40)
                == String(multiSentence.suffix(40))
        )
        #expect(
            ContextTextExtractor.trimPreceding(shortCommaPrefix, maxLength: 40)
                == String(shortCommaPrefix.suffix(40))
        )
    }

    @Test("長文向け部分取得ウィンドウの計算が相対選択範囲を正しく維持する")
    func computesPartialFetchWindowAccurately() {
        #expect(ContextTextExtractor.defaultMaxPrecedingLength == 2_000)
        #expect(ContextTextExtractor.defaultMaxFollowingLength == 200)
        #expect(ContextTextExtractor.defaultMaxWindowTitleLength == 200)
        #expect(ContextTextExtractor.defaultPartialFetchThreshold == 3_000)
        #expect(ContextTextExtractor.defaultPartialFetchUTF16MarginMultiplier == 2)
        #expect(ContextTextExtractor.utf16FetchBudget(forCharacterLimit: 2_000) == 4_000)

        let window = ContextTextExtractor.partialFetchWindow(
            totalUTF16Length: 10_000,
            selectedUTF16Range: UTF16Range(location: 5_000, length: 10),
            maxPrecedingLength: 100,
            maxFollowingLength: 50
        )

        #expect(window != nil)
        if let window {
            // 100 * 2 = 200 前から、50 * 2 = 100 後まで
            #expect(window.fetchRange == UTF16Range(location: 4_800, length: 310))
            #expect(window.relativeSelectedRange == UTF16Range(location: 200, length: 10))
        }

        // デフォルト 2,000 / 200 文字での部分取得ウィンドウ
        let defaultWindow = ContextTextExtractor.partialFetchWindow(
            totalUTF16Length: 20_000,
            selectedUTF16Range: UTF16Range(location: 10_000, length: 0)
        )
        #expect(defaultWindow?.fetchRange == UTF16Range(location: 6_000, length: 4_400))
        #expect(defaultWindow?.relativeSelectedRange == UTF16Range(location: 4_000, length: 0))
    }

    @Test("数万文字ドキュメントでもデフォルト 2,000 文字直前・200 文字直後を局所スライスで正確に抽出できる")
    func extractsDefault2000PrecedingAnd200FollowingFromVeryLargeText() {
        let prefixNoise = String(repeating: "あ", count: 40_000)
        let targetPreceding = "先頭印" + String(repeating: "い", count: 1_994) + "末尾印"
        let targetFollowing = "直後頭" + String(repeating: "う", count: 194) + "直後尾"
        let suffixNoise = String(repeating: "え", count: 10_000)
        let marked = "みかくてい"
        let fullText = prefixNoise + targetPreceding + marked + targetFollowing + suffixNoise

        let caretUTF16 = (prefixNoise + targetPreceding + marked).utf16.count
        let slice = ContextTextExtractor.extract(
            from: fullText,
            selectedUTF16Range: UTF16Range(location: caretUTF16, length: 0),
            excludingMarkedText: marked
        )

        #expect(slice.precedingText?.count == 2_000)
        #expect(slice.precedingText == targetPreceding)
        #expect(slice.followingText?.count == 200)
        #expect(slice.followingText == targetFollowing)

        // selectedUTF16Range == nil 時も末尾から 2,000 文字＋未確定剥離が正しく動作する
        let tailOnly = prefixNoise + targetPreceding + marked
        let nilRangeSlice = ContextTextExtractor.extract(
            from: tailOnly,
            selectedUTF16Range: nil,
            excludingMarkedText: marked
        )
        #expect(nilRangeSlice.precedingText?.count == 2_000)
        #expect(nilRangeSlice.precedingText == targetPreceding)
        #expect(nilRangeSlice.followingText == nil)
    }

    // MARK: - ContextAssembler（フォールバック優先順位）

    @Test("AX テキスト取得成功時は履歴を混ぜず AX 結果を採用する")
    func usesAXTextWhenExtractionSucceeds() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            isSecureEventInputEnabled: false,
            inspectedElementRoles: [AXElementRoleInfo(role: "AXTextArea", subrole: nil)],
            rawWindowTitle: "Gemini - Google Chrome",
            textObservation: .text("プロンプト入力中", selectedUTF16Range: UTF16Range(location: 5, length: 0)),
            manualAccessibilityApplied: true,
            usedPartialRangeFetch: false,
            elapsedMilliseconds: 4.5
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "直前の確定履歴"
        )

        #expect(result.context.appName == "Google Chrome")
        #expect(result.context.bundleIdentifier == "com.google.Chrome")
        #expect(result.context.windowTitle == "Gemini - Google Chrome")
        #expect(result.context.precedingText == "プロンプト")
        #expect(result.context.followingText == "入力中")
        #expect(result.context.isSecureField == false)
        #expect(result.context.isHistoryFallback == false)

        #expect(result.metrics.textFetchStatus == .extracted)
        #expect(result.metrics.usedHistoryFallback == false)
        #expect(result.metrics.isWindowTitleAvailable == true)
        #expect(result.metrics.windowTitleLength == "Gemini - Google Chrome".count)
        #expect(result.metrics.precedingTextLength == 5)
        #expect(result.metrics.followingTextLength == 3)
        #expect(result.metrics.manualAccessibilityApplied == true)
        #expect(result.metrics.focusedRole == "AXTextArea")
    }

    @Test("カーソル先頭で直後テキストのみ取得できたときは確定履歴を先頭に混ぜない")
    func doesNotMixHistoryWhenOnlyFollowingTextExists() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            rawWindowTitle: "Document",
            textObservation: .text("既存の文章", selectedUTF16Range: UTF16Range(location: 0, length: 0))
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "別アプリの履歴"
        )

        #expect(result.context.precedingText == nil)
        #expect(result.context.followingText == "既存の文章")
        #expect(result.metrics.textFetchStatus == .extracted)
        #expect(result.metrics.usedHistoryFallback == false)
        #expect(result.metrics.precedingTextLength == 0)
        #expect(result.metrics.followingTextLength == 5)
    }

    @Test("Accessibility 権限 OFF 時はアプリ名を保ちつつ確定履歴へフォールバックする")
    func fallsBackToHistoryWhenPermissionDenied() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: false,
            rawWindowTitle: "見えてはいけないタイトル",
            textObservation: .permissionDenied
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "直近で確定したテキスト"
        )

        #expect(result.context.appName == "Google Chrome")
        #expect(result.context.bundleIdentifier == "com.google.Chrome")
        #expect(result.context.windowTitle == nil)
        #expect(result.context.precedingText == "直近で確定したテキスト")
        #expect(result.context.followingText == nil)
        #expect(result.context.isSecureField == false)
        #expect(result.context.isHistoryFallback == true)

        #expect(result.metrics.isAccessibilityTrusted == false)
        #expect(result.metrics.textFetchStatus == .permissionDenied)
        #expect(result.metrics.usedHistoryFallback == true)
        #expect(result.metrics.isWindowTitleAvailable == false)
        #expect(result.metrics.windowTitleLength == 0)
        #expect(result.metrics.precedingTextLength == "直近で確定したテキスト".count)
    }

    @Test("Canvas 等の取得不可・タイムアウト・空欄時は確定履歴へフォールバックする")
    func fallsBackToHistoryWhenUnavailableTimedOutOrEmptyField() {
        let cases: [(AXTextObservation, ContextTextFetchStatus)] = [
            (.unavailable, .unavailable),
            (.timedOut, .timedOut),
            (.text("", selectedUTF16Range: UTF16Range(location: 0, length: 0)), .emptyField),
        ]

        for (textObs, expectedStatus) in cases {
            let observation = ContextObservation(
                appName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                isAccessibilityTrusted: true,
                rawWindowTitle: "Canvas App",
                textObservation: textObs
            )
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: "履歴フォールバック"
            )

            #expect(result.context.windowTitle == "Canvas App")
            #expect(result.context.precedingText == "履歴フォールバック")
            #expect(result.context.followingText == nil)
            #expect(result.context.isHistoryFallback == true)
            #expect(result.metrics.textFetchStatus == expectedStatus)
            #expect(result.metrics.usedHistoryFallback == true)
            #expect(result.metrics.precedingTextLength == "履歴フォールバック".count)
        }
    }

    @Test("フォールバック対象かつ確定履歴も空のときは precedingText が nil かつ fallback=false になる")
    func handlesEmptyHistoryOnFallback() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            textObservation: .unavailable
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: ""
        )

        #expect(result.context.precedingText == nil)
        #expect(result.metrics.textFetchStatus == .unavailable)
        #expect(result.metrics.usedHistoryFallback == false)
        #expect(result.metrics.precedingTextLength == 0)
    }

    // MARK: - SecureField 除外

    @Test("IsSecureEventInputEnabled が真のときは履歴があっても InputContext.secure を返す")
    func skipsEverythingWhenSecureEventInputEnabled() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            isSecureEventInputEnabled: true,
            rawWindowTitle: "Sign in",
            textObservation: .text("secret", selectedUTF16Range: UTF16Range(location: 6, length: 0))
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "通常の履歴"
        )

        #expect(result.context == .secure)
        #expect(result.metrics.isSecureField == true)
        #expect(result.metrics.textFetchStatus == .secureSkipped)
        #expect(result.metrics.windowTitleLength == 0)
        #expect(result.metrics.precedingTextLength == 0)
        #expect(result.metrics.followingTextLength == 0)
        #expect(result.metrics.usedHistoryFallback == false)
    }

    @Test("フォーカス要素自身または親要素が AXSecureTextField のときは InputContext.secure を返す")
    func skipsEverythingWhenAXSecureTextFieldDetectedInSelfOrParent() {
        let roleCases: [[AXElementRoleInfo]] = [
            [AXElementRoleInfo(role: "AXSecureTextField", subrole: nil)],
            [AXElementRoleInfo(role: "AXTextField", subrole: "AXSecureTextField")],
            [
                AXElementRoleInfo(role: "AXStaticText", subrole: nil),
                AXElementRoleInfo(role: "AXTextField", subrole: "AXSecureTextField"),
            ],
        ]

        for roles in roleCases {
            let observation = ContextObservation(
                appName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                inspectedElementRoles: roles,
                rawWindowTitle: "パスワード入力",
                textObservation: .text("password123", selectedUTF16Range: UTF16Range(location: 11, length: 0))
            )

            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: "通常履歴"
            )

            #expect(result.context == .secure)
            #expect(result.metrics.isSecureField == true)
            #expect(result.metrics.textFetchStatus == .secureSkipped)
            #expect(result.metrics.windowTitleLength == 0)
            #expect(result.metrics.precedingTextLength == 0)
            #expect(result.metrics.followingTextLength == 0)
            #expect(result.metrics.usedHistoryFallback == false)
        }
    }

    // MARK: - Chromium Bundle ID 判定

    @Test("Chrome 本体・派生版・Gemini 等の Chrome PWA が Chromium 系と判定される")
    func identifiesChromiumBundleIdentifiers() {
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.google.Chrome"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.google.Chrome.canary"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.google.Chrome.beta"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.google.Chrome.dev"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.google.Chrome.app.caidcmannjgahlnbpmidmiecjcoiiigg"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("company.thebrowser.Browser"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.brave.Browser"))
        #expect(ContextAssembler.isChromiumBundleIdentifier("com.microsoft.edgemac"))

        #expect(!ContextAssembler.isChromiumBundleIdentifier("com.apple.Safari"))
        #expect(!ContextAssembler.isChromiumBundleIdentifier("com.apple.Notes"))
        #expect(!ContextAssembler.isChromiumBundleIdentifier(""))
        #expect(!ContextAssembler.isChromiumBundleIdentifier(nil))
    }

    // MARK: - 未確定文字列（markedText）の文脈混入剥離

    @Test("AX テキストのカーソル境界に混入した未確定文字列を最大 1 回だけ安全に剥離する")
    func stripsMarkedTextFromCursorBoundaryOnce() {
        // 1. 空欄＋未確定のみ（Chrome / Gemini で末尾カーソル）→ 前後とも nil
        let onlyMarked = "きょうはいいてんき"
        let emptyAfterStrip = ContextTextExtractor.extract(
            from: onlyMarked,
            selectedUTF16Range: UTF16Range(location: onlyMarked.utf16.count, length: 0),
            excludingMarkedText: onlyMarked
        )
        #expect(emptyAfterStrip.precedingText == nil)
        #expect(emptyAfterStrip.followingText == nil)

        // ContextAssembler でも emptyField 扱いとなり、履歴がなければ文脈なし・履歴があればフォールバックする
        let geminiObs = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            rawWindowTitle: "Google Gemini",
            textObservation: .text(onlyMarked, selectedUTF16Range: UTF16Range(location: onlyMarked.utf16.count, length: 0)),
            markedText: onlyMarked
        )
        let assembledNoHistory = ContextAssembler.assemble(observation: geminiObs, historyFallbackText: nil)
        #expect(assembledNoHistory.context.precedingText == nil)
        #expect(assembledNoHistory.context.followingText == nil)
        #expect(assembledNoHistory.metrics.textFetchStatus == .emptyField)

        // 2. 確定文＋未確定（カーソル末尾）→ 確定文のみを保持
        let textWithPrefix = "明日は雨だがきょうはいいてんき"
        let prefixStripped = ContextTextExtractor.extract(
            from: textWithPrefix,
            selectedUTF16Range: UTF16Range(location: textWithPrefix.utf16.count, length: 0),
            excludingMarkedText: onlyMarked
        )
        #expect(prefixStripped.precedingText == "明日は雨だが")
        #expect(prefixStripped.followingText == nil)

        // 3. 同一文字列が直前にも存在する場合、1 回分だけ剥離し確定済み側は残す
        let repeated = "きょうはきょうは"
        let strippedOnce = ContextTextExtractor.extract(
            from: repeated,
            selectedUTF16Range: UTF16Range(location: repeated.utf16.count, length: 0),
            excludingMarkedText: "きょうは"
        )
        #expect(strippedOnce.precedingText == "きょうは")

        // 4. カーソルが未確定文字列の先頭を指している場合は followingText 先頭から 1 回だけ剥離
        let leadingMarked = "きょうはいいてんきですね"
        let followingStripped = ContextTextExtractor.extract(
            from: leadingMarked,
            selectedUTF16Range: UTF16Range(location: 0, length: 0),
            excludingMarkedText: onlyMarked
        )
        #expect(followingStripped.precedingText == nil)
        #expect(followingStripped.followingText == "ですね")

        // 5. selectedUTF16Range.length > 0 で既に範囲選択が除外されている場合は二重剥離しない
        let selectionText = "きょうはきょうはあと"
        let selectedLen = "きょうは".utf16.count
        let noDoubleStrip = ContextTextExtractor.extract(
            from: selectionText,
            selectedUTF16Range: UTF16Range(location: selectedLen, length: selectedLen),
            excludingMarkedText: "きょうは"
        )
        #expect(noDoubleStrip.precedingText == "きょうは")
        #expect(noDoubleStrip.followingText == "あと")

        // 6. 機密入力欄では markedText が渡されても常に .secure で遮断する
        let secureObs = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            isSecureEventInputEnabled: true,
            textObservation: .text("secret", selectedUTF16Range: UTF16Range(location: 6, length: 0)),
            markedText: "secret"
        )
        let secureResult = ContextAssembler.assemble(observation: secureObs, historyFallbackText: "履歴")
        #expect(secureResult.context == .secure)
    }

    // MARK: - 設定による周囲文脈読み込み OFF（disabledBySetting）と安全境界

    @Test("周囲文脈読み込み設定 OFF 時は AX 権限ありでも disabledBySetting となり確定履歴へフォールバックする")
    func fallsBackToHistoryWithDisabledBySettingWhenContextSettingIsOff() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            isAccessibilityContextEnabled: false,
            isSecureEventInputEnabled: false,
            rawWindowTitle: "見えてはいけないタイトル",
            textObservation: .text("見えてはいけない本文", selectedUTF16Range: UTF16Range(location: 5, length: 0)),
            manualAccessibilityApplied: true,
            usedPartialRangeFetch: true
        )

        let withHistory = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "直前の確定履歴"
        )
        #expect(withHistory.context.windowTitle == nil)
        #expect(withHistory.context.precedingText == "直前の確定履歴")
        #expect(withHistory.context.followingText == nil)
        #expect(withHistory.context.isSecureField == false)
        #expect(withHistory.context.isHistoryFallback == true)
        #expect(withHistory.metrics.textFetchStatus == .disabledBySetting)
        #expect(withHistory.metrics.usedHistoryFallback == true)
        #expect(withHistory.metrics.isWindowTitleAvailable == false)
        #expect(withHistory.metrics.manualAccessibilityApplied == false)
        #expect(withHistory.metrics.usedPartialRangeFetch == false)

        let withoutHistory = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: nil
        )
        #expect(withoutHistory.context.precedingText == nil)
        #expect(withoutHistory.context.isHistoryFallback == false)
        #expect(withoutHistory.metrics.textFetchStatus == .disabledBySetting)
        #expect(withoutHistory.metrics.usedHistoryFallback == false)
    }

    @Test("周囲文脈読み込み設定 OFF 時でも IsSecureEventInputEnabled が真なら常に secureSkipped で遮断する")
    func preservesSecureEventInputProtectionWhenContextSettingIsOff() {
        let observation = ContextObservation(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            isAccessibilityTrusted: true,
            isAccessibilityContextEnabled: false,
            isSecureEventInputEnabled: true,
            rawWindowTitle: "Sign in",
            textObservation: .unavailable
        )

        let result = ContextAssembler.assemble(
            observation: observation,
            historyFallbackText: "履歴が混入してはいけない"
        )
        #expect(result.context == .secure)
        #expect(result.metrics.isSecureField == true)
        #expect(result.metrics.textFetchStatus == .secureSkipped)
        #expect(result.metrics.usedHistoryFallback == false)
        #expect(result.metrics.precedingTextLength == 0)
    }
}
