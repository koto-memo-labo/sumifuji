import AppKit
import Carbon
import IMECore
import InputMethodKit
import KotoTypeStorage

/// `InputMethodKit` と `IMECore` を橋渡しする薄い入力コントローラ。
/// 変換エンジン自体は直接扱わず、必ず `RuntimeServices`（`ClauseAwareConverter` プロトコル）経由で呼び出す。
@objc(KotoTypeInputController)
final class InputController: IMKInputController {
    /// バックグラウンドの `isCancelled` からも安全に参照できる世代カウンタ。
    private final class GenerationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        func current() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        @discardableResult
        func advance() -> UInt64 {
            lock.lock()
            value &+= 1
            let next = value
            lock.unlock()
            return next
        }
    }

    private var stateMachine = InputStateMachine()
    private let services = RuntimeServices.shared
    private let candidateWindow = CandidateWindow.shared

    /// 非同期変換結果の競合および連打時の古い推論を防ぐための世代カウンタ。
    private let conversionGeneration = GenerationCounter()
    /// 現在の変換セッションでのみ揮発保持する基準文脈（確定・キャンセル・終了時に必ず `nil` 破棄）。
    private var sessionBaseContext: InputContext?
    /// 初回変換待機中の重複 `setMarkedText` を避けるための直前未確定文字列キャッシュ（機密欄では非保持・終了時必ず `nil` 破棄）。
    private var lastSentRawMarkedText: String?
    /// 非同期コールバック時に `self.client()` が一時的に取得できない場合のフォールバック参照。
    private weak var lastActiveClient: AnyObject?

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    override func menu() -> NSMenu? {
        let menu = NSMenu(title: "KotoType")
        let settingsItem = NSMenuItem(
            title: "KotoType 設定…",
            action: #selector(openSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        return menu
    }

    @objc private func openSettings(_ sender: Any?) {
        services.openSettingsApp()
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else {
            return false
        }
        guard let keyEvent = KeyEventMapper.map(event) else {
            return false
        }

        let targetClient = resolveClient(from: sender)
        stateMachine.updateShortcuts(services.currentShortcutConfiguration())
        stateMachine.updateInputConfiguration(services.currentInputConfiguration())
        let previousState = stateMachine.state
        let action = stateMachine.handle(keyEvent)
        switch action {
        case .passThrough:
            return false
        case .handled(let effects):
            if shouldAdvanceGeneration(
                previousState: previousState,
                currentState: stateMachine.state,
                effects: effects
            ) {
                conversionGeneration.advance()
            }
            clearSessionBaseContextIfInactive()
            execute(effects, client: targetClient)
            clearSessionBaseContextIfInactive()
            return true
        }
    }

    override func commitComposition(_ sender: Any!) {
        conversionGeneration.advance()
        clearVolatileSessionState()
        guard stateMachine.state != .idle else {
            candidateWindow.hide()
            return
        }

        let targetClient = resolveClient(from: sender)
        let action = stateMachine.handle(KeyEvent(key: .enter))
        if case .handled(let effects) = action {
            execute(effects, client: targetClient)
        }
        clearVolatileSessionState()
        candidateWindow.hide()
    }

    override func deactivateServer(_ sender: Any!) {
        conversionGeneration.advance()
        clearVolatileSessionState()
        candidateWindow.hide()
        if stateMachine.state != .idle {
            let targetClient = resolveClient(from: sender)
            let action = stateMachine.handle(KeyEvent(key: .enter))
            if case .handled(let effects) = action {
                execute(effects, client: targetClient)
            }
        }
        stateMachine.reset()
        clearVolatileSessionState()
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
                    // 変換中は後続の updateCandidates / hideCandidates で候補ウィンドウを制御する。
                } else {
                    candidateWindow.hide()
                }

            case .updateMarkedClauses(let presentation):
                lastSentRawMarkedText = nil
                applyMarkedClauses(presentation, client: client)

            case .commitText(let text):
                clearVolatileSessionState()
                commitText(text, client: client)
                candidateWindow.hide()

            case .clearMarkedText:
                clearVolatileSessionState()
                clearMarkedText(client: client)
                candidateWindow.hide()

            case .requestConversion(let segments):
                requestConversionAsync(segments: segments)

            case .requestClauseConversion(let request):
                requestClauseConversionAsync(request)

            case .updateCandidates(let candidates, let selectedIndex):
                candidateWindow.show(
                    candidates: candidates,
                    selectedIndex: selectedIndex,
                    client: client
                )

            case .updateClauseCandidates(let candidates, let selectedIndex, let anchorUTF16Offset):
                candidateWindow.show(
                    candidates: candidates,
                    selectedIndex: selectedIndex,
                    client: client,
                    anchorUTF16Offset: anchorUTF16Offset
                )

            case .hideCandidates:
                candidateWindow.hide()

            case .openUserDictionary:
                handleOpenUserDictionaryShortcut(client: client)
            }
        }
    }

    private func handleOpenUserDictionaryShortcut(client: (any IMKTextInput)?) {
        let isSecureEventInput = isSecureInputActive()
        let appSnapshot = FrontmostAppSnapshot.current()

        if isSecureEventInput {
            services.openUserDictionaryFromShortcut(
                clientSelection: .empty,
                appSnapshot: appSnapshot,
                isSecureEventInput: true
            )
            return
        }

        let probe = extractClientSelection(from: client)
        services.openUserDictionaryFromShortcut(
            clientSelection: probe,
            appSnapshot: appSnapshot,
            isSecureEventInput: false
        )
    }

    /// 第 1 経路（`IMKTextInput` クライアント API・AX 権限不要）で選択中文字列を軽量取得する。
    private func extractClientSelection(from client: (any IMKTextInput)?) -> ClientSelectionProbe {
        guard let client else {
            return .empty
        }
        let selectedRange = client.selectedRange()
        guard selectedRange.location != NSNotFound, selectedRange.length > 0 else {
            return .empty
        }
        if selectedRange.length > UserDictionaryPrefillSanitizer.maxRawUTF16SelectionLength {
            return .rejectedTooLong
        }
        guard let attributed = client.attributedSubstring(from: selectedRange),
              !attributed.string.isEmpty else {
            return .empty
        }
        return .text(attributed.string)
    }

    private func applyMarkedText(_ text: String, client: (any IMKTextInput)?) {
        guard let client else {
            return
        }

        let isAwaitingInitial: Bool
        let isActiveTransform: Bool
        if case .converting(let session) = stateMachine.state {
            isAwaitingInitial = session.isAwaitingInitialConversion
            isActiveTransform = (session.activeTransform != nil)
        } else {
            isAwaitingInitial = false
            isActiveTransform = false
        }

        let isSecure = isSecureInputActive()
        if isSecure {
            lastSentRawMarkedText = nil
        } else if isAwaitingInitial, lastSentRawMarkedText == text {
            // 初回変換待機中に未確定テキストが変化していなければ不要な中間 setMarkedText をスキップし、
            // Chrome 等の連続更新競合や太下線のチラつきを防ぐ。
            lastSentRawMarkedText = nil
            return
        }

        let tsmStyle: Int
        let fallbackUnderline: NSUnderlineStyle
        if case .converting = stateMachine.state, !isAwaitingInitial {
            tsmStyle = Int(kTSMHiliteSelectedConvertedText)
            fallbackUnderline = .thick
        } else {
            tsmStyle = Int(kTSMHiliteSelectedRawText)
            fallbackUnderline = .single
        }

        let utf16Length = text.utf16.count
        let attributes = markedTextAttributes(
            forStyle: tsmStyle,
            range: NSRange(location: 0, length: utf16Length),
            fallbackUnderlineStyle: fallbackUnderline,
            clauseIndex: 0
        )
        let attributedText = NSAttributedString(string: text, attributes: attributes)

        client.setMarkedText(
            attributedText,
            selectionRange: NSRange(location: attributedText.length, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        if isSecure || isActiveTransform || isAwaitingInitial || stateMachine.state == .idle {
            lastSentRawMarkedText = nil
        } else if case .composingKana = stateMachine.state {
            lastSentRawMarkedText = text
        } else if case .composingAlphanumeric = stateMachine.state {
            lastSentRawMarkedText = text
        } else {
            lastSentRawMarkedText = nil
        }
    }

    private func applyMarkedClauses(
        _ presentation: MarkedTextPresentation,
        client: (any IMKTextInput)?
    ) {
        guard let client else {
            return
        }

        let attributedText = NSMutableAttributedString()
        var currentUTF16Offset = 0
        for span in presentation.spans where !span.text.isEmpty {
            let spanUTF16Length = span.text.utf16.count
            let tsmStyle = span.isFocused
                ? Int(kTSMHiliteSelectedConvertedText)
                : Int(kTSMHiliteConvertedText)
            let fallbackUnderline: NSUnderlineStyle = span.isFocused ? .thick : .single
            let attributes = markedTextAttributes(
                forStyle: tsmStyle,
                range: NSRange(location: currentUTF16Offset, length: spanUTF16Length),
                fallbackUnderlineStyle: fallbackUnderline,
                clauseIndex: span.clauseIndex
            )
            attributedText.append(NSAttributedString(string: span.text, attributes: attributes))
            currentUTF16Offset += spanUTF16Length
        }

        let totalUTF16Length = attributedText.length
        let clampedSelection = min(max(0, presentation.selectionUTF16Offset), totalUTF16Length)

        client.setMarkedText(
            attributedText,
            selectionRange: NSRange(location: clampedSelection, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    private func markedTextAttributes(
        forStyle style: Int,
        range: NSRange,
        fallbackUnderlineStyle: NSUnderlineStyle,
        clauseIndex: Int
    ) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [:]
        if let rawAttributes = mark(forStyle: style, at: range) {
            for (rawKey, value) in rawAttributes {
                if let attrKey = rawKey as? NSAttributedString.Key {
                    attributes[attrKey] = value
                } else if let stringKey = rawKey as? String {
                    attributes[NSAttributedString.Key(rawValue: stringKey)] = value
                }
            }
        }
        attributes[.underlineStyle] = fallbackUnderlineStyle.rawValue
        attributes[.markedClauseSegment] = clauseIndex
        return attributes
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
        sessionBaseContext = nil
        let generationCounter = conversionGeneration
        let requestGeneration = generationCounter.current()
        let isSecureEventInput = isSecureInputActive()
        let appSnapshot = FrontmostAppSnapshot.current()
        let box = WeakControllerBox(controller: self)

        services.convertWithClausesAsync(
            segments: segments,
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            isCancelled: {
                generationCounter.current() != requestGeneration
            }
        ) { result, collectedContext in
            DispatchQueue.main.async {
                guard let controller = box.controller,
                      controller.conversionGeneration.current() == requestGeneration else {
                    return
                }
                guard case .converting(let session) = controller.stateMachine.state,
                      session.activeTransform == nil else {
                    controller.sessionBaseContext = nil
                    return
                }
                controller.sessionBaseContext = collectedContext.isSecureField
                    ? .secure
                    : collectedContext

                let applyAction = controller.stateMachine.applyInitialConversion(result)
                if case .handled(let appliedEffects) = applyAction {
                    let latestClient = controller.resolveClient(from: nil)
                    controller.execute(appliedEffects, client: latestClient)
                }
                controller.clearSessionBaseContextIfInactive()
            }
        }
    }

    private func requestClauseConversionAsync(_ request: ClauseConversionRequest) {
        let generationCounter = conversionGeneration
        let requestGeneration = generationCounter.current()
        let baseContext = resolvedSessionBaseContext()
        let box = WeakControllerBox(controller: self)

        switch request {
        case .reconvertFocusedClause(let clauseIndex, let reading, let clauses, let revision):
            services.reconvertClauseAsync(
                reading: reading,
                clauses: clauses,
                clauseIndex: clauseIndex,
                baseContext: baseContext,
                isCancelled: {
                    generationCounter.current() != requestGeneration
                }
            ) { candidates in
                DispatchQueue.main.async {
                    guard let controller = box.controller,
                          controller.conversionGeneration.current() == requestGeneration else {
                        return
                    }
                    let applyAction = controller.stateMachine.applyClauseCandidates(
                        candidates,
                        forClauseIndex: clauseIndex,
                        reading: reading,
                        revision: revision
                    )
                    if case .handled(let appliedEffects) = applyAction, !appliedEffects.isEmpty {
                        let latestClient = controller.resolveClient(from: nil)
                        controller.execute(appliedEffects, client: latestClient)
                    }
                }
            }

        case .resizeClause(
            let clauseIndex,
            let focusedReading,
            let trailingKanaReading,
            let clausesSnapshot,
            let revision
        ):
            services.reconvertResizedClauseAsync(
                focusedReading: focusedReading,
                trailingKanaReading: trailingKanaReading,
                clausesSnapshot: clausesSnapshot,
                clauseIndex: clauseIndex,
                baseContext: baseContext,
                isCancelled: {
                    generationCounter.current() != requestGeneration
                }
            ) { resizedResult in
                DispatchQueue.main.async {
                    guard let controller = box.controller,
                          controller.conversionGeneration.current() == requestGeneration else {
                        return
                    }
                    let applyAction = controller.stateMachine.applyResizedClauses(
                        focusedCandidates: resizedResult.focusedCandidates,
                        trailingClauses: resizedResult.trailingClauses,
                        forClauseIndex: clauseIndex,
                        focusedReading: focusedReading,
                        trailingKanaReading: trailingKanaReading,
                        revision: revision
                    )
                    if case .handled(let appliedEffects) = applyAction, !appliedEffects.isEmpty {
                        let latestClient = controller.resolveClient(from: nil)
                        controller.execute(appliedEffects, client: latestClient)
                    }
                }
            }
        }
    }

    // MARK: - ヘルパー

    private func shouldAdvanceGeneration(
        previousState: InputState,
        currentState: InputState,
        effects: [InputEffect]
    ) -> Bool {
        for effect in effects {
            switch effect {
            case .requestConversion, .requestClauseConversion:
                return true
            case .updateMarkedText,
                 .updateMarkedClauses,
                 .commitText,
                 .clearMarkedText,
                 .updateCandidates,
                 .updateClauseCandidates,
                 .hideCandidates,
                 .openUserDictionary:
                break
            }
        }

        // 通常変換中から離脱した場合や種別変換へ切り替わった場合は進行中の非同期変換をキャンセルする。
        guard case .converting(let currentSession) = currentState,
              currentSession.activeTransform == nil else {
            return true
        }

        // 別文節へフォーカス移動した場合は、離脱元文節の未着手プリフェッチをキャンセルする。
        if case .converting(let previousSession) = previousState,
           previousSession.focusedClauseIndex != currentSession.focusedClauseIndex {
            return true
        }

        return false
    }

    private func clearSessionBaseContextIfInactive() {
        if case .idle = stateMachine.state {
            lastSentRawMarkedText = nil
        }
        if case .converting(let session) = stateMachine.state, session.activeTransform == nil {
            return
        }
        sessionBaseContext = nil
        if case .converting = stateMachine.state {
            lastSentRawMarkedText = nil
        }
    }

    private func clearVolatileSessionState() {
        sessionBaseContext = nil
        lastSentRawMarkedText = nil
    }

    private func resolvedSessionBaseContext() -> InputContext {
        if isSecureInputActive() {
            return .secure
        }
        guard let stored = sessionBaseContext else {
            return .secure
        }
        return stored.isSecureField ? .secure : stored
    }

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
