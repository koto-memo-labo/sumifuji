import IMECore

/// テスト用のキーイベント生成および連続入力ヘルパー。
extension InputStateMachine {
    /// 通常の文字キーを1文字ずつ入力する。
    @discardableResult
    mutating func typeCharacters(_ text: String, modifiers: KeyModifier = []) -> [InputAction] {
        text.map { character in
            handle(KeyEvent(key: .character(String(character)), modifiers: modifiers))
        }
    }
}
