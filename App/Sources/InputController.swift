import AppKit
import Carbon
import IMECore
import InputMethodKit

/// `InputMethodKit` と `IMECore` を橋渡しする薄い入力コントローラ。
/// 変換エンジン自体は直接扱わず、必ず `RuntimeServices`（`ContextAwareConverter` プロトコル）経由で呼び出す。
@objc(KotoTypeInputController)
final class InputController: IMKInputController {
    private var stateMachine = InputStateMachine()
    private let services = RuntimeServices.shared
    private let candidateWindow = CandidateWindow.shared

    /// 非同期変換結果の競合を防ぐための世代カウンタ。
    private var conversionGeneration: UInt64 = 0
    /// 非同期コールバック時に `self.client()` が一時的に取得できない場合のフォールバック参照。
    private weak var lastActiveClient: AnyObject?

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else {
            return false
        }
        guard let keyEvent = KeyEventMapper.map(event) else {
            return false
        }

        let targetClient = resolveClient(from: sender)
        let action = stateMachine.handle(keyEvent)
        switch action {
        case .passThrough:
            return false
        case .handled(let effects):
            conversionGeneration &+= 1
            execute(effects, client: targetClient)
            return true
        }
    }

    override func commitComposition(_ sender: Any!) {
        conversionGeneration &+= 1
        guard stateMachine.state != .idle else {
            candidateWindow.hide()
            return
        }

        let targetClient = resolveClient(from: sender)
        let action = stateMachine.handle(KeyEvent(key: .enter))
        if case .handled(let effects) = action {
            execute(effects, client: targetClient)
        }
        candidateWindow.hide()
    }

    override func deactivateServer(_ sender: Any!) {
        conversionGeneration &+= 1
        if stateMachine.state != .idle {
            let targetClient = resolveClient(from: sender)
            let action = stateMachine.handle(KeyEvent(key: .enter))
            if case .handled(let effects) = action {
                execute(effects, client: targetClient)
            }
        }
        stateMachine.reset()
        candidateWindow.hide()
        lastActiveClient = nil
        super.deactivateServer(sender)
    }

    // MARK: - 副作用の実行

    private func execute(_ effects: [InputEffect], client: (any IMKTextInput)?) {
        for effect in effects {
            switch effect {
            case .updateMarkedText(let text):
                applyMarkedText(text, client: client)
                if case .converting = stateMachine.state {
                    // 変換中は後続の updateCandidates で候補ウィンドウを更新する。
                } else {
                    candidateWindow.hide()
                }

            case .commitText(let text):
                commitText(text, client: client)
                candidateWindow.hide()

            case .clearMarkedText:
                clearMarkedText(client: client)
                candidateWindow.hide()

            case .requestConversion(let segments):
                requestConversionAsync(segments: segments)

            case .updateCandidates(let candidates, let selectedIndex):
                candidateWindow.show(
                    candidates: candidates,
                    selectedIndex: selectedIndex,
                    client: client
                )

            case .hideCandidates:
                conversionGeneration &+= 1
                candidateWindow.hide()
            }
        }
    }

    private func applyMarkedText(_ text: String, client: (any IMKTextInput)?) {
        guard let client else {
            return
        }

        let underlineStyle: Int
        if case .converting = stateMachine.state {
            underlineStyle = NSUnderlineStyle.thick.rawValue
        } else {
            underlineStyle = NSUnderlineStyle.single.rawValue
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .underlineStyle: underlineStyle,
            .markedClauseSegment: 0,
        ]
        let attributedText = NSAttributedString(string: text, attributes: attributes)
        let utf16Length = text.utf16.count

        client.setMarkedText(
            attributedText,
            selectionRange: NSRange(location: utf16Length, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private func commitText(_ text: String, client: (any IMKTextInput)?) {
        client?.insertText(
            text,
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        let isSecureEventInput = isSecureInputActive()
        let appSnapshot = FrontmostAppSnapshot.current()
        services.recordCommittedText(
            text,
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput
        )
    }

    private func clearMarkedText(client: (any IMKTextInput)?) {
        client?.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private struct WeakControllerBox: @unchecked Sendable {
        weak var controller: InputController?
    }

    private func requestConversionAsync(segments: [CompositionSegment]) {
        let requestGeneration = conversionGeneration
        let isSecureEventInput = isSecureInputActive()
        let appSnapshot = FrontmostAppSnapshot.current()
        let box = WeakControllerBox(controller: self)

        services.convertWithContextAsync(
            segments: segments,
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput
        ) { candidates in
            DispatchQueue.main.async {
                guard let controller = box.controller,
                      controller.conversionGeneration == requestGeneration else {
                    return
                }
                let applyAction = controller.stateMachine.applyCandidates(candidates)
                if case .handled(let appliedEffects) = applyAction {
                    // `applyCandidates` が返す `.updateMarkedText`（第1候補）と `.updateCandidates` を
                    // 確実にクライアントと候補ウィンドウの両方へ反映する。
                    let latestClient = controller.resolveClient(from: nil)
                    controller.execute(appliedEffects, client: latestClient)
                }
            }
        }
    }

    // MARK: - ヘルパー

    private func resolveClient(from sender: Any?) -> (any IMKTextInput)? {
        if let senderObject = sender as AnyObject?, let textInput = senderObject as? any IMKTextInput {
            lastActiveClient = senderObject
            return textInput
        }
        if let currentClient = client() {
            let clientObject = currentClient as AnyObject
            lastActiveClient = clientObject
            return currentClient
        }
        if let fallbackObject = lastActiveClient, let textInput = fallbackObject as? any IMKTextInput {
            return textInput
        }
        return nil
    }

    private func isSecureInputActive() -> Bool {
        IsSecureEventInputEnabled()
    }
}
