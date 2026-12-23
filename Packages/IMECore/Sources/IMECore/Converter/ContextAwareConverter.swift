import Foundation

/// 変換エンジンの境界となるプロトコル。
/// コントローラ層は外部変換エンジンを直接呼ばず、必ずこのプロトコルを経由する。
public protocol ContextAwareConverter: Sendable {
    /// 未確定セグメント列と入力文脈から変換候補リストを生成する。
    func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate]
}

public extension ContextAwareConverter {
    /// 単一のかな読み文字列から変換候補リストを生成する便宜メソッド。
    func convert(reading: String, context: InputContext = .empty) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        return convert(segments: [.kana(reading)], context: context)
    }
}
