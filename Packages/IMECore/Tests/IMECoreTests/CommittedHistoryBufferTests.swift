import Testing
@testable import IMECore

@Suite("確定履歴バッファと入力文脈のテスト")
struct CommittedHistoryBufferTests {
    @Test("初期状態は空で、追記した確定文字列を順に保持する")
    func initialAndAppend() {
        var history = CommittedHistoryBuffer(maxCharacterCount: 20)
        #expect(history.isEmpty)
        #expect(history.count == 0)
        #expect(history.currentText == "")

        history.append("今日は")
        history.append("晴れです。")
        #expect(!history.isEmpty)
        #expect(history.count == 8)
        #expect(history.currentText == "今日は晴れです。")
    }

    @Test("最大文字数を超えた場合は先頭から切り詰められ直近の文字を保持する")
    func truncatesOldestCharactersBeyondLimit() {
        var history = CommittedHistoryBuffer(maxCharacterCount: 5)
        history.append("あいう")
        history.append("えおかき")
        #expect(history.count == 5)
        #expect(history.currentText == "うえおかき")

        // 1回の追記で上限を超える長文を追加しても末尾の最大文字数だけ保持する
        history.append("1234567890")
        #expect(history.count == 5)
        #expect(history.currentText == "67890")
    }

    @Test("機密入力欄フラグが真のときは記録を完全にスキップする")
    func skipsSecureFieldInput() {
        var history = CommittedHistoryBuffer(maxCharacterCount: 50)
        history.append("通常入力")
        history.append("SuperSecretPassword123!", isSecureField: true)

        #expect(history.currentText == "通常入力")
        #expect(history.count == 4)
    }

    @Test("clear で履歴を全消去できる")
    func clearEmptiesHistory() {
        var history = CommittedHistoryBuffer(maxCharacterCount: 50)
        history.append("テスト履歴")
        #expect(!history.isEmpty)

        history.clear()
        #expect(history.isEmpty)
        #expect(history.count == 0)
        #expect(history.currentText == "")
    }

    @Test("recentText で直近の指定文字数および境界値を安全に取得できる")
    func recentTextBoundaries() {
        var history = CommittedHistoryBuffer(maxCharacterCount: 20)
        history.append("きょうはGitHub")

        #expect(history.recentText(maxLength: 0) == "")
        #expect(history.recentText(maxLength: -3) == "")
        #expect(history.recentText(maxLength: 6) == "GitHub")
        #expect(history.recentText(maxLength: 100) == "きょうはGitHub")

        // 上限 0 や負数で初期化しても安全に動作する
        var zeroHistory = CommittedHistoryBuffer(maxCharacterCount: -10)
        #expect(zeroHistory.maxCharacterCount == 0)
        zeroHistory.append("記録されない")
        #expect(zeroHistory.isEmpty)
    }

    @Test("デフォルト最大保持文字数が 2,000 文字で先頭切り詰めが正しく動作する")
    func defaultsTo2000Characters() {
        #expect(CommittedHistoryBuffer.defaultMaxCharacterCount == 2_000)

        var history = CommittedHistoryBuffer()
        #expect(history.maxCharacterCount == 2_000)

        let head = String(repeating: "あ", count: 500)
        let tail = String(repeating: "い", count: 2_000)
        history.append(head)
        history.append(tail)

        #expect(history.count == 2_000)
        #expect(history.currentText == tail)
    }

    @Test("InputContext は機密入力欄フラグが真のときタイトルと前後テキストを保持しない")
    func inputContextSanitizesSecureField() {
        let normal = InputContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "GitHub - Issues",
            precedingText: "昨日の",
            followingText: "について",
            isSecureField: false
        )
        #expect(normal.windowTitle == "GitHub - Issues")
        #expect(normal.precedingText == "昨日の")
        #expect(normal.followingText == "について")

        let secure = InputContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "ログイン - パスワード",
            precedingText: "secret",
            followingText: "after",
            isSecureField: true
        )
        #expect(secure.isSecureField == true)
        #expect(secure.windowTitle == nil)
        #expect(secure.precedingText == nil)
        #expect(secure.followingText == nil)
    }
}
