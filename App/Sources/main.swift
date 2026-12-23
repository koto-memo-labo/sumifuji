import AppKit
import InputMethodKit

/// KotoType IME サーバのエントリポイント。
private func runApplication() {
    autoreleasepool {
        let application = NSApplication.shared

        // 初回変換時の遅延を抑えるため、バックグラウンドで変換エンジンと辞書を事前初期化する。
        RuntimeServices.shared.preloadConverter()

        let infoDictionary = Bundle.main.infoDictionary
        let connectionName = (infoDictionary?["InputMethodConnectionName"] as? String)
            ?? "KotoType_Connection"
        let bundleIdentifier = Bundle.main.bundleIdentifier
            ?? "io.github.koto-memo-labo.inputmethod.KotoType"

        guard let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier) else {
            return
        }

        withExtendedLifetime(server) {
            application.run()
        }
    }
}

runApplication()
