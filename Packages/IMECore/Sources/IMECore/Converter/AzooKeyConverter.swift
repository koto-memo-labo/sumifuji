import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// `AzooKeyKanaKanjiConverter`（デフォルト辞書付き）をラップする変換アダプタ。
/// Phase 1 では `InputContext` を変換スコアへ反映せず、かな・英字混在区間の安全な分割変換を提供する。
public final class AzooKeyConverter: ContextAwareConverter, @unchecked Sendable {
    private let converter: KanaKanjiConverter
    private let options: ConvertRequestOptions
    private let maxCandidateCount: Int
    private let lock = NSLock()

    public init(
        preloadDictionary: Bool = false,
        maxCandidateCount: Int = 10
    ) {
        let clampedCount = max(1, maxCandidateCount)
        self.maxCandidateCount = clampedCount
        self.converter = KanaKanjiConverter.withDefaultDictionary(
            preloadDictionary: preloadDictionary
        )

        // Phase 1 では学習データをディスクへ書き出さず、メモリ完結の純粋辞書変換として構成する。
        let scratchDirectory = FileManager.default.temporaryDirectory
        self.options = ConvertRequestOptions(
            N_best: clampedCount,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: false,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: scratchDirectory,
            sharedContainerURL: scratchDirectory,
            textReplacer: .empty,
            specialCandidateProviders: nil,
            zenzaiMode: .off,
            preloadDictionary: preloadDictionary,
            experimentalZenzaiPredictiveInput: false,
            typoCorrectionMode: .disabled,
            metadata: .init(versionString: "KotoType")
        )
    }

    public func convert(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        _ = context

        let normalized = Self.normalizeSegments(segments)
        guard !normalized.isEmpty else {
            return []
        }

        let fullReading = normalized.joinedText
        let hasKanaSegment = normalized.contains { segment in
            if case .kana = segment { return true }
            return false
        }
        let hasAlphanumericSegment = normalized.contains { segment in
            if case .alphanumeric = segment { return true }
            return false
        }

        // 英字区間のみの場合は変換エンジンに通さずそのまま保持する。
        if !hasKanaSegment {
            return [ConversionCandidate(text: fullReading, reading: fullReading)]
        }

        // かな区間のみの場合は全体を一括変換する。
        if !hasAlphanumericSegment {
            let texts = convertKanaTexts(fullReading)
            return buildCandidateList(from: texts, fallbackReading: fullReading)
        }

        // かな・英字混在の場合は英字区間を固定保持し、かな区間ごとに分割変換して合成する。
        return convertMixedSegments(normalized, fullReading: fullReading)
    }

    // MARK: - 内部変換処理

    private enum ResolvedSegment {
        case fixed(String)
        case kanaCandidates([String])

        var primaryText: String {
            switch self {
            case .fixed(let value):
                return value
            case .kanaCandidates(let candidates):
                return candidates.first ?? ""
            }
        }
    }

    private func convertMixedSegments(
        _ segments: [CompositionSegment],
        fullReading: String
    ) -> [ConversionCandidate] {
        let resolvedSegments: [ResolvedSegment] = segments.map { segment in
            switch segment {
            case .alphanumeric(let text):
                return .fixed(text)
            case .kana(let reading):
                let candidates = convertKanaTexts(reading)
                return .kanaCandidates(candidates.isEmpty ? [reading] : candidates)
            }
        }

        var combinedTexts: [String] = []
        var seen = Set<String>()

        func appendIfUnique(_ text: String) {
            guard !text.isEmpty, seen.insert(text).inserted else {
                return
            }
            combinedTexts.append(text)
        }

        // 第1候補: 各かな区間の第1候補と固定英字区間を連結する。
        let baseParts = resolvedSegments.map(\.primaryText)
        appendIfUnique(baseParts.joined())

        // 第2候補以降: 各かな区間の代替候補を1区間ずつ差し替えて候補数爆発を防ぎつつ生成する。
        let maxAlternativesPerSegment = max(1, min(5, maxCandidateCount))
        for (segmentIndex, resolved) in resolvedSegments.enumerated() {
            guard case .kanaCandidates(let candidates) = resolved, candidates.count > 1 else {
                continue
            }
            let alternativeLimit = min(candidates.count, maxAlternativesPerSegment)
            for candidateIndex in 1..<alternativeLimit {
                if combinedTexts.count >= maxCandidateCount {
                    break
                }
                var parts = baseParts
                parts[segmentIndex] = candidates[candidateIndex]
                appendIfUnique(parts.joined())
            }
            if combinedTexts.count >= maxCandidateCount {
                break
            }
        }

        return buildCandidateList(from: combinedTexts, fallbackReading: fullReading)
    }

    private func convertKanaTexts(_ reading: String) -> [String] {
        guard !reading.isEmpty else {
            return []
        }

        lock.lock()
        defer { lock.unlock() }

        converter.stopComposition()
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composingText, options: options)
        converter.stopComposition()

        var texts: [String] = []
        var seen = Set<String>()
        for candidate in result.mainResults {
            let text = candidate.text
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            texts.append(text)
            if texts.count >= maxCandidateCount {
                break
            }
        }

        if texts.isEmpty {
            return [reading]
        }
        return texts
    }

    private func buildCandidateList(
        from texts: [String],
        fallbackReading: String
    ) -> [ConversionCandidate] {
        var candidates: [ConversionCandidate] = []
        var seen = Set<String>()

        for text in texts {
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            candidates.append(ConversionCandidate(text: text, reading: fallbackReading))
            if candidates.count >= maxCandidateCount {
                break
            }
        }

        // 元の未変換文字列をフォールバック候補として選択可能に保つ。
        if !fallbackReading.isEmpty, seen.insert(fallbackReading).inserted {
            candidates.append(ConversionCandidate(text: fallbackReading, reading: fallbackReading))
        }

        return candidates
    }

    private static func normalizeSegments(_ segments: [CompositionSegment]) -> [CompositionSegment] {
        var result: [CompositionSegment] = []
        for segment in segments where !segment.isEmpty {
            switch segment {
            case .kana(let text):
                result.appendKana(text)
            case .alphanumeric(let text):
                result.appendAlphanumeric(text)
            }
        }
        return result
    }
}
