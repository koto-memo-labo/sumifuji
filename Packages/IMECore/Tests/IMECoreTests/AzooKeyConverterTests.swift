import Testing
@testable import IMECore

@Suite("AzooKeyConverter の変換テスト")
struct AzooKeyConverterTests {
    /// テスト全体で辞書ロードを共有し、スレッドセーフ性も併せて検証する。
    private static let converter = AzooKeyConverter()

    @Test("通常のかな文を漢字混じり候補へ変換できる")
    func convertsStandardKanaSentence() {
        let reading = "きょうはいいてんき"
        let candidates = Self.converter.convert(reading: reading, context: .empty)

        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.reading == reading })

        // 元のひらがな読み以外の漢字変換候補が含まれること（例: 「今日はいい天気」等）
        let texts = candidates.map(\.text)
        #expect(texts.contains { $0 != reading && ($0.contains("今日") || $0.contains("天気")) })
        // 元の読みもフォールバック候補として選択可能であること
        #expect(texts.contains(reading))
        // 重複候補が存在しないこと
        #expect(Set(texts).count == texts.count)
    }

    @Test("かな・英字混在文で英字区間が破壊されず保持され、かな区間が変換される")
    func convertsMixedKanaAndAlphanumericWithoutDestroyingAscii() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("をひらく"),
        ]
        let candidates = Self.converter.convert(segments: segments, context: .empty)

        #expect(!candidates.isEmpty)
        let texts = candidates.map(\.text)

        // 全候補において英字区間 "GitHub" が大文字・小文字そのまま保持されること
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") })
        // かな部分が漢字変換された候補（例: 「今日はGitHubを開く」等）が含まれること
        #expect(texts.contains { $0.contains("今日") && $0.contains("GitHub") })
        // 元の混在文字列もフォールバック候補として含まれること
        #expect(texts.contains("きょうはGitHubをひらく"))
        // 重複候補が存在しないこと
        #expect(Set(texts).count == texts.count)
    }

    @Test("複数の英字区間を含む混在文でもすべての英字区間が保持される")
    func preservesMultipleAlphanumericSegments() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("で"),
            .alphanumeric("Swift"),
            .kana("をかく"),
        ]
        let candidates = Self.converter.convert(segments: segments, context: .empty)

        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") && $0.text.contains("Swift") })
        #expect(candidates.contains { $0.text.contains("今日") && $0.text.contains("GitHub") && $0.text.contains("Swift") })
    }

    @Test("英字区間のみのセグメントはそのまま保持される")
    func keepsAlphanumericOnlySegmentAsIs() {
        let candidates = Self.converter.convert(
            segments: [.alphanumeric("GitHub")],
            context: .empty
        )

        #expect(candidates == [ConversionCandidate(text: "GitHub", reading: "GitHub")])
    }

    @Test("空セグメント列および機密入力欄コンテキストでも安全に動作する")
    func handlesEmptySegmentsAndSecureContextSafely() {
        #expect(Self.converter.convert(segments: [], context: .empty).isEmpty)
        #expect(Self.converter.convert(segments: [.kana("")], context: .empty).isEmpty)

        // 機密入力欄コンテキストを渡しても変換自体はエラーなく動作する
        let candidates = Self.converter.convert(reading: "きょうは", context: .secure)
        #expect(!candidates.isEmpty)
    }

    @Test("InputStateMachine と連携してShift一時英数を含む未確定文字列を変換・確定できる")
    func integratesWithInputStateMachineForMixedInput() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm.typeCharacters("it")
        _ = sm.handle(KeyEvent(key: .character("H"), modifiers: .shift))
        sm.typeCharacters("ub")

        let spaceAction = sm.handle(KeyEvent(key: .space))
        guard case .handled(let effects) = spaceAction,
              case .requestConversion(let requestedSegments) = effects.first else {
            Issue.record("Space で requestConversion が発行されるべき")
            return
        }

        let candidates = Self.converter.convert(segments: requestedSegments, context: .empty)
        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") })

        _ = sm.applyCandidates(candidates)
        let enterAction = sm.handle(KeyEvent(key: .enter))
        guard case .handled(let commitEffects) = enterAction,
              case .commitText(let committed) = commitEffects.first else {
            Issue.record("Enter で commitText が発行されるべき")
            return
        }
        #expect(committed.contains("GitHub"))
        #expect(sm.state == .idle)
    }
}
