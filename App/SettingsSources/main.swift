import AppKit
import Foundation
import KotoTypeStorage
import SwiftUI

/// 別プロセス設定アプリ（`KotoTypeSettings.app`）のアプリケーションデリゲート。
/// - 通常アプリ（Dock 表示・`Cmd+W` / `Cmd+Q` 対応）として動作し、ウィンドウを閉じた時点で即終了して常駐メモリ 0 を維持する。
/// - 起動中に再度開かれた場合は重複起動せず既存ウィンドウを最前面化する。
@MainActor
final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = SettingsViewModel()
    private var mainWindow: NSWindow?
    private var openWindowObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var launchIntentFetchGeneration: UInt64 = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 二重起動防止: すでに別の KotoTypeSettings プロセスが起動している場合は既存側を前面化して即終了する。
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existingInstances = NSRunningApplication
            .runningApplications(withBundleIdentifier: KotoTypeIPCConstants.settingsAppBundleIdentifier)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }

        if let existing = existingInstances.first {
            existing.activate(options: [])
            DistributedNotificationCenter.default().postNotificationName(
                KotoTypeIPCConstants.openSettingsWindowNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.regular)
        setupMainMenu()

        viewModel.initializeOnLaunch()
        createAndShowMainWindow()
        registerLifecycleObservers()
        fetchAndApplyLaunchIntent()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringWindowToFront()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let openWindowObserver {
            DistributedNotificationCenter.default().removeObserver(openWindowObserver)
        }
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    // MARK: - ウィンドウ・メニュー構築

    private func createAndShowMainWindow() {
        let hostingController = NSHostingController(
            rootView: SettingsRootView(viewModel: viewModel)
        )
        let window = NSWindow(contentViewController: hostingController)
        window.title = "KotoType 設定"
        window.setContentSize(NSSize(width: 900, height: 660))
        window.minSize = NSSize(width: 780, height: 560)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.center()

        mainWindow = window
        bringWindowToFront()
    }

    private func bringWindowToFront() {
        guard let window = mainWindow else {
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func registerLifecycleObservers() {
        openWindowObserver = DistributedNotificationCenter.default().addObserver(
            forName: KotoTypeIPCConstants.openSettingsWindowNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewModel.reloadAllFromDisk()
                self.viewModel.refreshMainAppAccessibilityStatus()
                self.bringWindowToFront()
                self.fetchAndApplyLaunchIntent()
            }
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewModel.reloadAllFromDisk()
                self.viewModel.refreshMainAppAccessibilityStatus()
            }
        }
    }

    private func fetchAndApplyLaunchIntent() {
        launchIntentFetchGeneration &+= 1
        let expectedGeneration = launchIntentFetchGeneration

        Task.detached(priority: .userInitiated) {
            let intent = SettingsLaunchIPCClient.fetchLaunchIntent()
            await MainActor.run { [weak self] in
                guard let self, self.launchIntentFetchGeneration == expectedGeneration else {
                    return
                }
                guard let intent else {
                    return
                }
                self.bringWindowToFront()
                self.viewModel.applyLaunchIntent(intent)
            }
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // アプリメニュー（Cmd+Q）
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "KotoType 設定を終了",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // ファイルメニュー（Cmd+W）
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "ファイル")
        fileMenu.addItem(
            withTitle: "ウィンドウを閉じる",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 編集メニュー（テキスト入力欄のカット・コピー・ペースト・全選択・取り消し）
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

@MainActor
private func runSettingsApplication() {
    autoreleasepool {
        let app = NSApplication.shared
        let delegate = SettingsAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

MainActor.assumeIsolated {
    runSettingsApplication()
}
