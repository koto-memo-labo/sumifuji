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

    @Test("長文向け部分取得ウィンドウの計算が相対選択範囲を正しく維持する")
    func computesPartialFetchWindowAccurately() {
        let window = ContextTextExtractor.partialFetchWindow(
            totalUTF16Length: 10_000,
            selectedUTF16Range: UTF16Range(location: 5_000, length: 10),
            maxPrecedingLength: 100,
            maxFollowingLength: 50
        )

        #expect(window != nil)
        if let window {
            // 100 * 4 = 400 前から、50 * 4 = 200 後まで
            #expect(window.fetchRange == UTF16Range(location: 4_600, length: 610))
            #expect(window.relativeSelectedRange == UTF16Range(location: 400, length: 10))
        }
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
}
