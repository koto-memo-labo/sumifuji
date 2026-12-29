import AppKit
import InputMethodKit

/// KotoType IME サーバ（および `--probe-context` 実機検証 CLI）のエントリポイント。
private func runApplication() {
    if CommandLine.arguments.contains("--probe-context") {
        let exitCode = ContextProbeCLI.run(arguments: Array(CommandLine.arguments.dropFirst()))
        Foundation.exit(exitCode)
    }

    autoreleasepool {
        let application = NSApplication.shared

        // 初回変換時の遅延を抑えるため、バックグラウンドで設定・辞書監視、変換エンジン・辞書初期化、
        // および Chromium 向けアクティブアプリ監視を開始する。
        RuntimeServices.shared.startConfigurationMonitoring()
        RuntimeServices.shared.preloadConverter()
        RuntimeServices.shared.startContextMonitoring()

        let terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: application,
            queue: .main
        ) { _ in
            RuntimeServices.shared.stopSettingsIPCServer()
        }

        let infoDictionary = Bundle.main.infoDictionary
        let connectionName = (infoDictionary?["InputMethodConnectionName"] as? String)
            ?? "KotoType_Connection"
        let bundleIdentifier = Bundle.main.bundleIdentifier
            ?? "io.github.koto-memo-labo.inputmethod.KotoType"

        guard let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier) else {
            NotificationCenter.default.removeObserver(terminateObserver)
            RuntimeServices.shared.stopSettingsIPCServer()
            return
        }

        withExtendedLifetime((server, terminateObserver)) {
            application.run()
        }
        NotificationCenter.default.removeObserver(terminateObserver)
        RuntimeServices.shared.stopSettingsIPCServer()
    }
}

runApplication()
