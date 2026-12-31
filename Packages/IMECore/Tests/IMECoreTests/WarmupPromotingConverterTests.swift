import Foundation
import Testing
@testable import IMECore

@Suite("WarmupPromotingConverter 非同期プリウォーム・昇格・フォールバックテスト")
struct WarmupPromotingConverterTests {
    private final class StubConverter: ContextAwareConverter, @unchecked Sendable {
        let label: String
        private let lock = NSLock()
        private var recordedContextsStorage: [InputContext] = []

        init(label: String) {
            self.label = label
        }

        var recordedContexts: [InputContext] {
            lock.lock()
            defer { lock.unlock() }
            return recordedContextsStorage
        }

        func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
            lock.lock()
            recordedContextsStorage.append(context)
            lock.unlock()
            let reading = segments.joinedText
            return [ConversionCandidate(text: "\(label):\(reading)", reading: reading)]
        }
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int = 0

        @discardableResult
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }

        var current: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ConverterWarmupState?

        func set(_ state: ConverterWarmupState) {
            lock.lock()
            value = state
            lock.unlock()
        }

        var current: ConverterWarmupState? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    // MARK: - 状態遷移・非ブロッキング応答・自動昇格

    @Test("未開始時は idle のままフォールバック変換器で応答する")
    func usesFallbackBeforeWarmupStarts() {
        let fallback = StubConverter(label: "fallback")
        let factoryCalls = AtomicCounter()

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            factoryCalls.increment()
            return StubConverter(label: "hybrid")
        }

        #expect(converter.state == .idle)
        let result = converter.convert(reading: "へんかん")
        #expect(result.first?.text == "fallback:へんかん")
        #expect(factoryCalls.current == 0)
    }

    @Test("プリウォーム中は待機せずフォールバックで即応答し、完了後に自動で昇格する")
    func respondsImmediatelyDuringWarmupThenPromotesAutomatically() {
        let fallback = StubConverter(label: "fallback")
        let hybrid = StubConverter(label: "hybrid")
        let warmupEntered = DispatchSemaphore(value: 0)
        let allowWarmupFinish = DispatchSemaphore(value: 0)
        let warmupCompleted = DispatchSemaphore(value: 0)
        let completedState = StateBox()

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            warmupEntered.signal()
            _ = allowWarmupFinish.wait(timeout: .now() + 5.0)
            return hybrid
        }

        converter.startWarmup { newState in
            completedState.set(newState)
            warmupCompleted.signal()
        }

        #expect(warmupEntered.wait(timeout: .now() + 2.0) == .success)
        #expect(converter.state == .warmingUp)

        // プリウォームがブロック中であっても変換は一切待たされず即応答する。
        let startTime = CFAbsoluteTimeGetCurrent()
        let duringWarmup = converter.convert(reading: "そくおうとう")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0

        #expect(duringWarmup.first?.text == "fallback:そくおうとう")
        #expect(elapsedMs < 200.0)

        // プリウォーム完了後に自動で Hybrid へ昇格する。
        allowWarmupFinish.signal()
        #expect(warmupCompleted.wait(timeout: .now() + 2.0) == .success)
        #expect(completedState.current == .promoted)
        #expect(converter.state == .promoted)

        let afterPromotion = converter.convert(reading: "しょうかくご")
        #expect(afterPromotion.first?.text == "hybrid:しょうかくご")
    }

    @Test("プリウォーム失敗時は fallbackOnly へ遷移しフォールバック変換器で継続動作する")
    func staysOnFallbackWhenWarmupFails() {
        let fallback = StubConverter(label: "fallback")
        let warmupCompleted = DispatchSemaphore(value: 0)
        let completedState = StateBox()

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            nil
        }

        converter.startWarmup { newState in
            completedState.set(newState)
            warmupCompleted.signal()
        }

        #expect(warmupCompleted.wait(timeout: .now() + 2.0) == .success)
        #expect(completedState.current == .fallbackOnly)
        #expect(converter.state == .fallbackOnly)

        let result = converter.convert(reading: "けいぞく")
        #expect(result.first?.text == "fallback:けいぞく")
    }

    @Test("startWarmup の重複・並列呼び出しは冪等でファクトリが1回のみ実行される")
    func startWarmupIsIdempotentUnderConcurrentCalls() {
        let fallback = StubConverter(label: "fallback")
        let hybrid = StubConverter(label: "hybrid")
        let factoryCalls = AtomicCounter()
        let allowFinish = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            factoryCalls.increment()
            _ = allowFinish.wait(timeout: .now() + 5.0)
            return hybrid
        }

        let group = DispatchGroup()
        for index in 0..<8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                if index == 0 {
                    converter.startWarmup { _ in
                        completed.signal()
                    }
                } else {
                    converter.startWarmup()
                }
                group.leave()
            }
        }
        #expect(group.wait(timeout: .now() + 2.0) == .success)

        allowFinish.signal()
        // index == 0 が初回の呼び出しでない場合も昇格完了まで待つ。
        let deadline = Date(timeIntervalSinceNow: 2.0)
        while converter.state != .promoted && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(converter.state == .promoted)
        #expect(factoryCalls.current == 1)

        // 昇格完了後の再呼び出しではファクトリを再実行せず即 .promoted を通知する。
        let repeatCompleted = DispatchSemaphore(value: 0)
        let repeatState = StateBox()
        converter.startWarmup { state in
            repeatState.set(state)
            repeatCompleted.signal()
        }
        #expect(repeatCompleted.wait(timeout: .now() + 2.0) == .success)
        #expect(repeatState.current == .promoted)
        #expect(factoryCalls.current == 1)
    }

    @Test("プリウォームと昇格の切り替え中に並列変換しても安全に有効候補を返す")
    func handlesConcurrentConversionsAcrossPromotionBoundary() {
        let fallback = StubConverter(label: "fallback")
        let hybrid = StubConverter(label: "hybrid")
        let allowFinish = DispatchSemaphore(value: 0)
        let warmupDone = DispatchSemaphore(value: 0)

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            _ = allowFinish.wait(timeout: .now() + 5.0)
            return hybrid
        }
        converter.startWarmup { _ in
            warmupDone.signal()
        }

        let workerGroup = DispatchGroup()
        let invalidResultCount = AtomicCounter()

        for worker in 0..<4 {
            workerGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                for iteration in 0..<100 {
                    if worker == 0 && iteration == 25 {
                        allowFinish.signal()
                    }
                    let reading = "てすと\(iteration)"
                    let candidates = converter.convert(reading: reading)
                    let text = candidates.first?.text
                    if text != "fallback:\(reading)" && text != "hybrid:\(reading)" {
                        invalidResultCount.increment()
                    }
                }
                workerGroup.leave()
            }
        }

        #expect(workerGroup.wait(timeout: .now() + 5.0) == .success)
        #expect(warmupDone.wait(timeout: .now() + 2.0) == .success)
        #expect(invalidResultCount.current == 0)
        #expect(converter.state == .promoted)
        #expect(converter.convert(reading: "さいご").first?.text == "hybrid:さいご")
    }

    @Test("昇格完了後にフォールバック変換器の強参照が解放される")
    func releasesFallbackConverterAfterPromotion() {
        weak var weakFallback: StubConverter?
        let warmupDone = DispatchSemaphore(value: 0)
        let converter: WarmupPromotingConverter

        do {
            let localFallback = StubConverter(label: "fallback")
            weakFallback = localFallback
            converter = WarmupPromotingConverter(fallbackConverter: localFallback) {
                StubConverter(label: "hybrid")
            }
        }

        #expect(weakFallback != nil)
        converter.startWarmup { _ in
            warmupDone.signal()
        }
        #expect(warmupDone.wait(timeout: .now() + 2.0) == .success)
        #expect(converter.state == .promoted)
        #expect(weakFallback == nil)
        #expect(converter.convert(reading: "かいほう").first?.text == "hybrid:かいほう")
    }

    // MARK: - 機密入力欄（InputContext.secure）遮断

    @Test("機密入力欄では全フェーズで文脈本文が除去され InputContext.secure のみ下流へ渡される")
    func sanitizesSecureContextAcrossAllPhases() {
        let fallback = StubConverter(label: "fallback")
        let hybrid = StubConverter(label: "hybrid")
        let entered = DispatchSemaphore(value: 0)
        let allowFinish = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)

        let converter = WarmupPromotingConverter(fallbackConverter: fallback) {
            entered.signal()
            _ = allowFinish.wait(timeout: .now() + 5.0)
            return hybrid
        }

        let taintedSecureContext = InputContext(
            appName: "1Password",
            bundleIdentifier: "com.1password.1password",
            windowTitle: "パスワード入力",
            precedingText: "秘密のトークン",
            followingText: "後続シークレット",
            isSecureField: true,
            isHistoryFallback: false
        )

        // 1. idle
        _ = converter.convert(reading: "ひみつ", context: taintedSecureContext)

        // 2. warmingUp
        converter.startWarmup { _ in done.signal() }
        #expect(entered.wait(timeout: .now() + 2.0) == .success)
        _ = converter.convert(reading: "ひみつ", context: taintedSecureContext)

        // 3. promoted
        allowFinish.signal()
        #expect(done.wait(timeout: .now() + 2.0) == .success)
        _ = converter.convert(reading: "ひみつ", context: taintedSecureContext)

        for received in fallback.recordedContexts + hybrid.recordedContexts {
            #expect(received == .secure)
            #expect(received.isSecureField == true)
            #expect(received.precedingText == nil)
            #expect(received.followingText == nil)
            #expect(received.windowTitle == nil)
        }
    }

    // MARK: - 実 AzooKeyConverter.warmUpZenzai() 異常系・実モデル検証

    @Test("実 AzooKeyConverter.warmUpZenzai() は設定なし・未配置・破損ファイルで安全に false を返しフォールバックする")
    func warmUpZenzaiFailsSafelyWithoutValidModel() throws {
        let plain = AzooKeyConverter()
        #expect(plain.warmUpZenzai() == false)

        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-warmup-\(UUID().uuidString).gguf")
        let missingConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: missingURL)
        )
        #expect(missingConverter.warmUpZenzai() == false)

        let corruptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("corrupt-warmup-\(UUID().uuidString).gguf")
        try Data("CORRUPT_GGUF_DATA".utf8).write(to: corruptURL)
        defer { try? FileManager.default.removeItem(at: corruptURL) }

        let corruptConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: corruptURL)
        )
        #expect(corruptConverter.warmUpZenzai() == false)

        // 失敗後も通常変換として完全動作する。
        let expected = plain.convert(reading: "しょうかい", context: .empty)
        let actual = corruptConverter.convert(reading: "しょうかい", context: .empty)
        #expect(actual == expected)

        // makeDefaultHybrid に未配置モデルを渡した場合は fallbackOnly へ安全に遷移する。
        let fallbackDone = DispatchSemaphore(value: 0)
        let fallbackState = StateBox()
        let defaultHybrid = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: false,
            modelURLResolver: { nil }
        )
        defaultHybrid.startWarmup { state in
            fallbackState.set(state)
            fallbackDone.signal()
        }
        #expect(fallbackDone.wait(timeout: .now() + 2.0) == .success)
        #expect(fallbackState.current == .fallbackOnly)
        #expect(defaultHybrid.convert(reading: "しょうかい", context: .secure) == expected)
    }

    @Test(
        "実 Zenzai モデル配置かつ Trait 有効時は warmUpZenzai() と makeDefaultHybrid() が昇格に成功し機密欄を遮断する",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func promotesRealHybridConverterWithRealZenzaiModel() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let zenzaiConverter = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: modelURL)
        )
        #expect(zenzaiConverter.warmUpZenzai() == true)
        #expect(!zenzaiConverter.isZenzaiDisabledForFallback)

        let done = DispatchSemaphore(value: 0)
        let finalState = StateBox()
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: true,
            modelURLResolver: { modelURL }
        )
        coordinator.startWarmup { state in
            finalState.set(state)
            done.signal()
        }

        #expect(done.wait(timeout: .now() + 30.0) == .success)
        #expect(finalState.current == .promoted)
        #expect(coordinator.state == .promoted)

        // 昇格後も機密入力欄では Plain 変換と完全一致する。
        let plain = AzooKeyConverter(preloadDictionary: true)
        let plainCandidates = plain.convert(reading: "しょうかい", context: .empty)
        let secureCandidates = coordinator.convert(reading: "しょうかい", context: .secure)
        #expect(secureCandidates == plainCandidates)

        // 昇格後も既定の clauseCandidateLimit(45) が引き継がれ、同音異義語が候補に含まれる。
        let shikiInitial = coordinator.convertWithClauses(segments: [.kana("しき")], context: .empty)
        #expect(shikiInitial.clauses.count == 1)
        #expect(shikiInitial.clauses[0].candidates.map(\.text).contains("史記"))
        #expect(shikiInitial.clauses[0].candidates.count > 10)

        // 非機密の文脈変換で候補が返る。
        let contextual = coordinator.convert(
            reading: "きかい",
            context: InputContext(precedingText: "学習モデルの推論を高速化する専用の")
        )
        #expect(contextual.first?.text == "機械")
    }

    @Test("makeDefaultHybrid は既定およびカスタムの候補上限設定を昇格前後に引き継ぐ")
    func propagatesCandidateLimitsInMakeDefaultHybrid() {
        // 既定設定（10 / 45）でフォールバック時も「しき → 史記」を含む 10 件超の単文節候補を返す。
        let defaultCoordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: false,
            modelURLResolver: { nil }
        )
        let shikiDefault = defaultCoordinator.convertWithClauses(segments: [.kana("しき")], context: .empty)
        #expect(shikiDefault.clauses.count == 1)
        #expect(shikiDefault.clauses[0].candidates.count > 10)
        #expect(shikiDefault.clauses[0].candidates.map(\.text).contains("史記"))

        // カスタム上限（clauseCandidateLimit: 18）を指定した場合はその上限へ正確にクランプされる。
        let customCoordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: false,
            maxCandidateCount: 6,
            clauseCandidateLimit: 18,
            modelURLResolver: { nil }
        )
        let shikiCustom = customCoordinator.convertWithClauses(segments: [.kana("しき")], context: .empty)
        #expect(shikiCustom.clauses.count == 1)
        #expect(shikiCustom.clauses[0].candidates.count <= 19)
        #expect(shikiCustom.clauses[0].candidates.count > 10)
        #expect(shikiCustom.clauses[0].candidates.map(\.text).contains("史記"))
    }
}
