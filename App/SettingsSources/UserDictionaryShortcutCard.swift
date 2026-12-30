import AppKit
import KotoTypeStorage
import SwiftUI

/// ローカルキーモニターを用いて設定画面内のキーバインド入力を安全に記録するコントローラ。
/// - 記録開始時に現在ウィンドウの First Responder を解除し、かつローカルモニターで `.keyDown` を消費するため、
///   記録中に `KotoType` IME 本体が反応しない。
/// - 記録完了・`Esc` キャンセル・画面遷移・非アクティブ化・ウィンドウ閉鎖時にモニターを確実に解除する。
@MainActor
final class ShortcutKeyRecorder: ObservableObject {
    @Published private(set) var isRecording = false

    private var keyDownMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var windowCloseObserver: NSObjectProtocol?

    /// 特殊キーの仮想キーコード集合（Space / Enter / Tab / Esc / Delete / 矢印 / ファンクションキー等）。
    private static let disallowedSpecialKeyCodes: Set<UInt16> = [
        0x24, // Return
        0x30, // Tab
        0x31, // Space
        0x33, // Delete (Backspace)
        0x35, // Escape
        0x47, // Keypad Clear
        0x4C, // Keypad Enter
        0x60, 0x61, 0x62, 0x63, 0x64, 0x65, // F5, F6, F7, F3, F8, F9
        0x66, 0x68, // JIS Eisu, JIS Kana
        0x67, 0x69, 0x6A, 0x6B, 0x6D, 0x6F, 0x71, // F11, F13, F16, F14, F10, F12, F15
        0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, // Help, Home, PageUp, FwdDel, F4, End, F2, PageDown, F1
        0x7B, 0x7C, 0x7D, 0x7E, // Left, Right, Down, Up
    ]

    /// macOS ANSI 英数字（A〜Z・0〜9）の仮想キーコードから小文字 ASCII 1 文字への対応表。
    private static let ansiAlphanumericByKeyCode: [UInt16: String] = [
        0x00: "a", 0x01: "s", 0x02: "d", 0x03: "f", 0x04: "h", 0x05: "g",
        0x06: "z", 0x07: "x", 0x08: "c", 0x09: "v", 0x0B: "b", 0x0C: "q",
        0x0D: "w", 0x0E: "e", 0x0F: "r", 0x10: "y", 0x11: "t", 0x12: "1",
        0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x19: "9",
        0x1A: "7", 0x1C: "8", 0x1D: "0", 0x1F: "o", 0x20: "u", 0x22: "i",
        0x23: "p", 0x25: "l", 0x26: "j", 0x28: "k", 0x2D: "n", 0x2E: "m",
    ]

    func startRecording(
        onCapture: @escaping (String?, [ShortcutModifierKey]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        stopRecording()

        // TextField の field editor（IME コンテキスト）からフォーカスを外し、KotoType 本体の干渉を遮断する。
        NSApp.keyWindow?.makeFirstResponder(nil)
        isRecording = true

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else {
                return event
            }
            let modifiers = Self.extractModifiers(from: event.modifierFlags)

            // Esc 単押しで記録キャンセル
            if event.keyCode == 0x35 && modifiers.isEmpty {
                self.stopRecording()
                onCancel()
                return nil
            }

            let capturedKey = Self.extractAlphanumericKey(from: event)
            self.stopRecording()
            onCapture(capturedKey, modifiers)
            return nil
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.stopRecording()
                onCancel()
            }
        }

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.stopRecording()
                onCancel()
            }
        }
    }

    func stopRecording() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        isRecording = false
    }

    private static func extractModifiers(from flags: NSEvent.ModifierFlags) -> [ShortcutModifierKey] {
        var result: [ShortcutModifierKey] = []
        if flags.contains(.control) { result.append(.control) }
        if flags.contains(.option) { result.append(.option) }
        if flags.contains(.shift) { result.append(.shift) }
        if flags.contains(.command) { result.append(.command) }
        return result
    }

    private static func extractAlphanumericKey(from event: NSEvent) -> String? {
        if disallowedSpecialKeyCodes.contains(event.keyCode) {
            return nil
        }
        if let candidate = event.charactersIgnoringModifiers,
           let normalized = UserDictionaryShortcutSetting.normalizeASCIIAlphanumericKey(candidate) {
            return normalized
        }
        return ansiAlphanumericByKeyCode[event.keyCode]
    }
}

/// 「辞書を開くショートカット」設定カード（「入力・キー操作」タブ内）。
struct UserDictionaryShortcutCard: View {
    @ObservedObject var viewModel: SettingsViewModel
    @StateObject private var recorder = ShortcutKeyRecorder()

    var body: some View {
        SettingsCard(
            title: "辞書を開くショートカット",
            subtitle: "範囲選択した状態で押すと単語欄に自動入力されます。変更は IME の再起動なしで即座に反映されます。"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Toggle(
                        "ショートカットを有効にする",
                        isOn: Binding(
                            get: { viewModel.userDictionaryShortcut.enabled },
                            set: { newValue in
                                recorder.stopRecording()
                                viewModel.setUserDictionaryShortcutEnabled(newValue)
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .font(.system(size: 14))

                    Spacer(minLength: 8)

                    Text(
                        recorder.isRecording
                            ? "入力待機中…"
                            : viewModel.userDictionaryShortcut.displaySymbols
                    )
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(
                        recorder.isRecording
                            ? Color.accentColor
                            : (viewModel.userDictionaryShortcut.enabled ? Color.primary : Color.secondary)
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                recorder.isRecording
                                    ? Color.accentColor.opacity(0.14)
                                    : Color.primary.opacity(0.06)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(
                                recorder.isRecording
                                    ? Color.accentColor.opacity(0.65)
                                    : Color.primary.opacity(0.12),
                                lineWidth: 1
                            )
                    )

                    HStack(spacing: 8) {
                        if recorder.isRecording {
                            Button("キャンセル") {
                                recorder.stopRecording()
                                viewModel.shortcutValidationError = nil
                            }
                            .font(.system(size: 13.5))
                            .buttonStyle(.bordered)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .help("ショートカットの変更をキャンセル（Esc）")
                        } else {
                            Button("変更") {
                                viewModel.shortcutValidationError = nil
                                recorder.startRecording(
                                    onCapture: { capturedKey, modifiers in
                                        if let capturedKey {
                                            viewModel.updateUserDictionaryShortcut(
                                                key: capturedKey,
                                                modifiers: modifiers
                                            )
                                        } else {
                                            viewModel.reportInvalidShortcutKey()
                                        }
                                    },
                                    onCancel: {
                                        viewModel.shortcutValidationError = nil
                                    }
                                )
                            }
                            .font(.system(size: 13.5))
                            .buttonStyle(.bordered)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .disabled(!viewModel.userDictionaryShortcut.enabled)
                            .help("新しいショートカットキーを記録して変更")
                        }

                        Button("初期値に戻す") {
                            recorder.stopRecording()
                            viewModel.resetUserDictionaryShortcutToDefault()
                        }
                        .font(.system(size: 13.5))
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(viewModel.userDictionaryShortcut == .defaultShortcut)
                        .help("既定の \(UserDictionaryShortcutSetting.defaultShortcut.readableLabel) に戻す")
                    }
                }

                if recorder.isRecording {
                    Text("設定したいキーを押してください（Control または Option を 1 つ以上含めた英数字、Esc でキャンセル）。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.accentColor)
                } else if let error = viewModel.shortcutValidationError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if viewModel.userDictionaryShortcut.enabled
                    && viewModel.userDictionaryShortcut.hasSingleModifierConflictWarning {
                    Label(
                        "修飾キーが 1 つだけ（\(viewModel.userDictionaryShortcut.readableLabel)）のため、他アプリのショートカットや記号入力と衝突する可能性があります。",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear {
            recorder.stopRecording()
        }
        .onChange(of: viewModel.shortcutCancelRecordingID) { _, _ in
            recorder.stopRecording()
        }
        .onChange(of: viewModel.selectedCategory) { _, _ in
            recorder.stopRecording()
        }
    }
}
