import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// `AzooKeyKanaKanjiConverter` の変換候補（`Candidate`）から文節列（`[ConversionClause]`）を抽出する純粋ロジック。
/// - 公開 API `Candidate.makePrefixClauseCandidate(data:)` を反復適用することで、
///   `AzooKeyKanaKanjiConverter` 内部の `DicdataStore.isClause` と 100% 同一の文節境界を $O(M)$ で取得する。
/// - 読み長ズレ・テンプレート展開ズレ・範囲外品詞 ID などの異常系ではクラッシュせず安全に単一文節へフォールバックする。
public enum ClauseSegmenter {
    /// `Candidate` と元の入力読みから文節配列を構築する。
    public static func segment(
        candidate: Candidate,
        inputReading: String,
        fullCandidates: [ConversionCandidate] = []
    ) -> [ConversionClause] {
        segment(
            data: candidate.data,
            candidateText: candidate.text,
            inputReading: inputReading,
            fullCandidates: fullCandidates
        )
    }

    /// 形態素列と表記・入力読みから文節配列を構築する（単体テストから異常系も含めて直接検証可能）。
    internal static func segment(
        data: [DicdataElement],
        candidateText: String,
        inputReading: String,
        fullCandidates: [ConversionCandidate] = []
    ) -> [ConversionClause] {
        guard !inputReading.isEmpty else {
            return []
        }

        let fallbackSurface = candidateText.isEmpty ? inputReading : candidateText

        // 1. 基本的な健全性・整合性チェック（失敗時は安全に単一文節フォールバック）
        guard !data.isEmpty else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        let validCIDRange = DicdataStore.wordTypes.indices
        guard data.allSatisfy({ validCIDRange.contains($0.lcid) && validCIDRange.contains($0.rcid) }) else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // テンプレート展開等で `candidate.text` と `data` の表記連結がズレている場合は単一文節へフォールバックする。
        let joinedWord = data.map(\.word).joined()
        guard joinedWord == candidateText else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        let totalRubyCount = data.reduce(0) { $0 + $1.ruby.count }
        guard totalRubyCount == inputReading.count else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // 2. 公開 API `Candidate.makePrefixClauseCandidate(data:)` の反復スライスによる文節分割
        var remaining = data[...]
        var readingCursor = inputReading.startIndex
        var clauses: [ConversionClause] = []

        while !remaining.isEmpty {
            let prefix = Candidate.makePrefixClauseCandidate(data: remaining)
            let consumedCount = prefix.data.count
            guard consumedCount > 0, consumedCount <= remaining.count else {
                return [makeFallbackSingleClause(
                    reading: inputReading,
                    surface: fallbackSurface,
                    fullCandidates: fullCandidates
                )]
            }

            let clauseRuby = prefix.data.map(\.ruby).joined()
            let clauseRubyCount = clauseRuby.count
            guard clauseRubyCount > 0,
                  let nextCursor = inputReading.index(
                      readingCursor,
                      offsetBy: clauseRubyCount,
                      limitedBy: inputReading.endIndex
                  ) else {
                return [makeFallbackSingleClause(
                    reading: inputReading,
                    surface: fallbackSurface,
                    fullCandidates: fullCandidates
                )]
            }

            let readingSlice = String(inputReading[readingCursor..<nextCursor])
            guard CharacterTransformer.toFullWidthKatakana(readingSlice)
                == CharacterTransformer.toFullWidthKatakana(clauseRuby) else {
                return [makeFallbackSingleClause(
                    reading: inputReading,
                    surface: fallbackSurface,
                    fullCandidates: fullCandidates
                )]
            }

            let surface = prefix.text.isEmpty ? readingSlice : prefix.text
            clauses.append(
                ConversionClause(
                    reading: readingSlice,
                    originalSurface: surface,
                    kind: .kana,
                    candidates: [ConversionCandidate(text: surface, reading: readingSlice)],
                    selectedIndex: 0,
                    candidatesState: .initialOnly
                )
            )

            readingCursor = nextCursor
            remaining = remaining.dropFirst(consumedCount)
        }

        guard readingCursor == inputReading.endIndex, !clauses.isEmpty else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // 単一文節の場合は、初回変換で取得済みの全文候補をそのままロード済み候補として引き継ぐ。
        if clauses.count == 1, !fullCandidates.isEmpty {
            clauses[0] = makeFallbackSingleClause(
                reading: inputReading,
                surface: clauses[0].originalSurface,
                fullCandidates: fullCandidates
            )
        }

        return clauses
    }

    /// 異常系または単一文節時の安全な単一文節モデルを構築する。
    internal static func makeFallbackSingleClause(
        reading: String,
        surface: String,
        fullCandidates: [ConversionCandidate]
    ) -> ConversionClause {
        let effectiveSurface = surface.isEmpty ? reading : surface
        if fullCandidates.isEmpty {
            return ConversionClause(
                reading: reading,
                originalSurface: effectiveSurface,
                kind: .kana,
                candidates: [ConversionCandidate(text: effectiveSurface, reading: reading)],
                selectedIndex: 0,
                candidatesState: .initialOnly
            )
        }

        var ordered: [ConversionCandidate] = []
        var seen = Set<String>()
        if seen.insert(effectiveSurface).inserted {
            ordered.append(ConversionCandidate(text: effectiveSurface, reading: reading))
        }
        for candidate in fullCandidates where !candidate.text.isEmpty {
            if seen.insert(candidate.text).inserted {
                ordered.append(ConversionCandidate(text: candidate.text, reading: reading))
            }
        }
        return ConversionClause(
            reading: reading,
            originalSurface: effectiveSurface,
            kind: .kana,
            candidates: ordered,
            selectedIndex: 0,
            candidatesState: .loaded
        )
    }
}
