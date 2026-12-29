import Darwin
import Foundation

/// 設定アプリ起動・再前面化時に `KotoType` 本体から `KotoTypeSettings` へ安全に渡す揮発性インテント。
/// ディスク・コマンドライン引数・`DistributedNotificationCenter.userInfo`・クリップボードには一切書き出さない。
public struct SettingsLaunchIntent: Equatable, Hashable, Codable, Sendable {
    public enum TargetCategory: String, Equatable, Hashable, Codable, Sendable {
        case userDictionary
        case contextAndPrivacy
    }

    public static let currentVersion = 1

    public let version: Int
    public let targetCategory: TargetCategory?
    public let prefillWord: String?
    public let focusReadingField: Bool

    public init(
        version: Int = SettingsLaunchIntent.currentVersion,
        targetCategory: TargetCategory?,
        prefillWord: String? = nil,
        focusReadingField: Bool = false
    ) {
        self.version = version
        self.targetCategory = targetCategory
        self.prefillWord = UserDictionaryPrefillSanitizer.sanitize(prefillWord)
        self.focusReadingField = focusReadingField
    }

    /// ユーザー辞書ショートカット用の標準インテントを生成する。
    public static func openUserDictionary(prefillWord: String?) -> SettingsLaunchIntent {
        SettingsLaunchIntent(
            targetCategory: .userDictionary,
            prefillWord: prefillWord,
            focusReadingField: true
        )
    }

    /// ペイロードが空（通常起動扱い）を表すインテント。
    public static let none = SettingsLaunchIntent(
        targetCategory: nil,
        prefillWord: nil,
        focusReadingField: false
    )

    public var isEmpty: Bool {
        targetCategory == nil && prefillWord == nil && !focusReadingField
    }
}

/// `AF_UNIX` ソケット接続元プロセスの識別情報。
public struct LocalIPCPeerIdentity: Equatable, Hashable, Sendable {
    public let pid: pid_t
    public let uid: uid_t
    public let gid: gid_t

    public init(pid: pid_t, uid: uid_t, gid: gid_t) {
        self.pid = pid
        self.uid = uid
        self.gid = gid
    }
}

/// `KotoType` 本体側で動作する `0600` ローカル Unix ドメインソケットサーバ。
/// - 保留中の `SettingsLaunchIntent` はメモリ上に最大 1 件のみ保持し、正規クライアントが読み取った瞬間に即破棄する（ワンショット消費）。
/// - TTL（既定 10 秒）経過後も自動的に破棄し、入力語句の長期残留を防ぐ。
/// - `DispatchSource.makeReadSource` により非ブロッキング・イベント駆動で動作する。
public final class SettingsLaunchIPCServer: @unchecked Sendable {
    public static let defaultTTLSeconds: TimeInterval = 10.0
    public static let maxEncodedPayloadBytes = 4096

    public typealias PeerValidator = @Sendable (LocalIPCPeerIdentity) -> Bool

    private struct StoredIntent {
        let intent: SettingsLaunchIntent
        let expiresAt: CFAbsoluteTime
    }

    public let socketURL: URL
    private let ttlSeconds: TimeInterval
    private let peerValidator: PeerValidator
    private let ipcQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.settingsIPC",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var storedIntent: StoredIntent?
    private var listenFD: Int32 = -1
    private var readSource: (any DispatchSourceRead)?
    private var isStarted = false

    public init(
        socketURL: URL? = nil,
        ttlSeconds: TimeInterval = SettingsLaunchIPCServer.defaultTTLSeconds,
        peerValidator: @escaping PeerValidator = SettingsLaunchIPCServer.defaultUIDValidator
    ) {
        self.socketURL = (socketURL ?? KotoTypeIPCConstants.defaultSettingsIPCSocketURL()).standardizedFileURL
        self.ttlSeconds = max(0.1, ttlSeconds)
        self.peerValidator = peerValidator
    }

    deinit {
        stop()
    }

    /// 既定の同一実効 UID 検証。本番ではこれに `proc_pidpath` 検証を重ねる。
    public static let defaultUIDValidator: PeerValidator = { peer in
        peer.uid == geteuid()
    }

    /// 指定した実行ファイル実体パス（`KotoTypeSettings`）かつ同一実効 UID のみを許可する厳格検証器を生成する。
    public static func makeExecutablePathValidator(expectedExecutableURL: URL) -> PeerValidator {
        let expectedPath = expectedExecutableURL.standardizedFileURL.resolvingSymlinksInPath().path
        return { peer in
            guard peer.uid == geteuid(), peer.pid > 0 else {
                return false
            }
            guard let peerPath = Self.resolveProcessExecutablePath(pid: peer.pid) else {
                return false
            }
            let normalizedPeerPath = URL(fileURLWithPath: peerPath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            return normalizedPeerPath == expectedPath
        }
    }

    /// ソケットディレクトリ（`0700`）およびソケットファイル（`0600`）を構築し、非ブロッキング待受を開始する。
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if isStarted {
            lock.unlock()
            return true
        }
        lock.unlock()

        guard let fd = createAndBindListeningSocket() else {
            return false
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ipcQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            close(fd)
        }

        lock.lock()
        if isStarted {
            lock.unlock()
            source.cancel()
            return true
        }
        listenFD = fd
        readSource = source
        isStarted = true
        lock.unlock()

        source.resume()
        return true
    }

    /// サーバを停止し、メモリ上の保留インテントとソケットファイルを安全に破棄する。
    public func stop() {
        lock.lock()
        let source = readSource
        readSource = nil
        listenFD = -1
        storedIntent = nil
        isStarted = false
        lock.unlock()

        source?.cancel()
        Self.unlinkSocketIfOwned(at: socketURL)
    }

    /// 次回の設定アプリ起動／再前面化で消費される揮発インテントをメモリ上へ登録する。
    public func setPendingIntent(_ intent: SettingsLaunchIntent) {
        let sanitizedIntent = SettingsLaunchIntent(
            version: intent.version,
            targetCategory: intent.targetCategory,
            prefillWord: intent.prefillWord,
            focusReadingField: intent.focusReadingField
        )
        let deadline = CFAbsoluteTimeGetCurrent() + ttlSeconds
        lock.lock()
        storedIntent = StoredIntent(intent: sanitizedIntent, expiresAt: deadline)
        lock.unlock()
    }

    /// メモリ上の保留インテントを即座に破棄する（通常メニュー起動時など）。
    public func clearPendingIntent() {
        lock.lock()
        storedIntent = nil
        lock.unlock()
    }

    // MARK: - 内部ソケット処理

    private func consumePendingIntentIfValid() -> SettingsLaunchIntent {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }

        guard let current = storedIntent else {
            return .none
        }
        storedIntent = nil
        if now > current.expiresAt {
            return .none
        }
        return current.intent
    }

    private func acceptPendingConnections() {
        lock.lock()
        let serverFD = listenFD
        lock.unlock()
        guard serverFD >= 0 else {
            return
        }

        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(serverFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    break
                }
                break
            }
            handleAcceptedClient(fd: clientFD)
        }
    }

    private func handleAcceptedClient(fd: Int32) {
        defer { close(fd) }

        Self.configureNoSigPipe(fd: fd)
        Self.configureSocketTimeouts(fd: fd, milliseconds: 200)

        guard let peer = Self.extractPeerIdentity(from: fd), peerValidator(peer) else {
            return
        }

        let intent = consumePendingIntentIfValid()
        guard let encoded = try? JSONEncoder().encode(intent),
              encoded.count <= Self.maxEncodedPayloadBytes else {
            return
        }

        _ = Self.writeAll(data: encoded, to: fd)
        _ = shutdown(fd, SHUT_WR)
    }

    private func createAndBindListeningSocket() -> Int32? {
        let directoryURL = socketURL.deletingLastPathComponent()
        guard Self.prepareSecureDirectory(at: directoryURL) else {
            return nil
        }

        // 既存ソケット残骸がある場合は自分が所有する S_IFSOCK のみ削除する。
        if Self.pathExistsWithLstat(socketURL.path) {
            guard Self.unlinkSocketIfOwned(at: socketURL) else {
                return nil
            }
        }

        guard var addr = Self.makeUnixSocketAddress(path: socketURL.path) else {
            return nil
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return nil
        }

        Self.configureNoSigPipe(fd: fd)

        let existingFlags = fcntl(fd, F_GETFL, 0)
        if existingFlags >= 0 {
            _ = fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK)
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            return nil
        }

        // 0700 ディレクトリ内で作成直後に 0600 権限を明示設定する。
        let chmodResult = socketURL.path.withCString { cPath in
            chmod(cPath, S_IRUSR | S_IWUSR)
        }
        guard chmodResult == 0 else {
            close(fd)
            Self.unlinkSocketIfOwned(at: socketURL)
            return nil
        }

        guard listen(fd, 8) == 0 else {
            close(fd)
            Self.unlinkSocketIfOwned(at: socketURL)
            return nil
        }

        return fd
    }

    // MARK: - POSIX セキュリティヘルパー

    private static func prepareSecureDirectory(at directoryURL: URL) -> Bool {
        let path = directoryURL.path
        var statBuf = stat()
        let exists = path.withCString { lstat($0, &statBuf) == 0 }

        if !exists {
            let mkdirResult = path.withCString { mkdir($0, S_IRWXU) }
            guard mkdirResult == 0 || errno == EEXIST else {
                return false
            }
            guard path.withCString({ lstat($0, &statBuf) == 0 }) else {
                return false
            }
        }

        // シンボリックリンク・他ユーザー所有・他者アクセス許可ディレクトリを拒否する。
        guard (statBuf.st_mode & S_IFMT) == S_IFDIR,
              statBuf.st_uid == geteuid() else {
            return false
        }

        if (statBuf.st_mode & 0o077) != 0 {
            let fixed = path.withCString { chmod($0, S_IRWXU) == 0 }
            guard fixed,
                  path.withCString({ lstat($0, &statBuf) == 0 }),
                  (statBuf.st_mode & 0o077) == 0 else {
                return false
            }
        }
        return true
    }

    private static func pathExistsWithLstat(_ path: String) -> Bool {
        var statBuf = stat()
        return path.withCString { lstat($0, &statBuf) == 0 }
    }

    @discardableResult
    private static func unlinkSocketIfOwned(at url: URL) -> Bool {
        var statBuf = stat()
        let exists = url.path.withCString { lstat($0, &statBuf) == 0 }
        guard exists else {
            return true
        }
        guard (statBuf.st_mode & S_IFMT) == S_IFSOCK,
              statBuf.st_uid == geteuid() else {
            return false
        }
        return url.path.withCString { unlink($0) == 0 }
    }

    internal static func makeUnixSocketAddress(path: String) -> sockaddr_un? {
        let utf8Bytes = Array(path.utf8)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathBytes = MemoryLayout.size(ofValue: addr.sun_path)
        guard !utf8Bytes.isEmpty, utf8Bytes.count + 1 <= maxPathBytes else {
            return nil
        }

        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathBytes) { cPtr in
                for index in 0..<utf8Bytes.count {
                    cPtr[index] = CChar(bitPattern: utf8Bytes[index])
                }
                cPtr[utf8Bytes.count] = 0
            }
        }
        return addr
    }

    internal static func configureNoSigPipe(fd: Int32) {
        var value: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    internal static func configureSocketTimeouts(fd: Int32, milliseconds: Int) {
        let clampedMs = max(10, milliseconds)
        var tv = timeval(
            tv_sec: clampedMs / 1000,
            tv_usec: __darwin_suseconds_t((clampedMs % 1000) * 1000)
        )
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func extractPeerIdentity(from fd: Int32) -> LocalIPCPeerIdentity? {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0 else {
            return nil
        }

        var peerPID: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        let pidStatus = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidLen)
        guard pidStatus == 0, peerPID > 0 else {
            return nil
        }

        return LocalIPCPeerIdentity(pid: peerPID, uid: euid, gid: egid)
    }

    private static func resolveProcessExecutablePath(pid: pid_t) -> String? {
        let bufferSize = Int(MAXPATHLEN) * 4
        var buffer = [CChar](repeating: 0, count: bufferSize)
        let result = proc_pidpath(pid, &buffer, UInt32(bufferSize))
        guard result > 0 else {
            return nil
        }
        return String(cString: buffer)
    }

    private static func writeAll(data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else {
                return true
            }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let remaining = rawBuffer.count - totalWritten
                let written = write(fd, basePtr.advanced(by: totalWritten), remaining)
                if written > 0 {
                    totalWritten += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

/// `KotoTypeSettings` 側から `KotoType` 本体のローカル IPC サーバへ接続し、
/// 保留中の `SettingsLaunchIntent` を 1 回だけ安全に読み取るクライアント。
public enum SettingsLaunchIPCClient {
    public static let defaultTimeoutMilliseconds = 300
    public static let maxResponseBytes = 8192

    /// サーバへ接続して保留中インテントを取得する。未起動・タイムアウト・破損時は安全に `nil` を返す。
    public static func fetchLaunchIntent(
        socketURL: URL? = nil,
        timeoutMilliseconds: Int = SettingsLaunchIPCClient.defaultTimeoutMilliseconds
    ) -> SettingsLaunchIntent? {
        let resolvedURL = (socketURL ?? KotoTypeIPCConstants.defaultSettingsIPCSocketURL()).standardizedFileURL

        // 自分が所有する通常ソケット以外は接続しない。
        var statBuf = stat()
        guard resolvedURL.path.withCString({ lstat($0, &statBuf) == 0 }),
              (statBuf.st_mode & S_IFMT) == S_IFSOCK,
              statBuf.st_uid == geteuid() else {
            return nil
        }

        guard var addr = SettingsLaunchIPCServer.makeUnixSocketAddress(path: resolvedURL.path) else {
            return nil
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return nil
        }
        defer { close(fd) }

        SettingsLaunchIPCServer.configureNoSigPipe(fd: fd)
        SettingsLaunchIPCServer.configureSocketTimeouts(fd: fd, milliseconds: timeoutMilliseconds)

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            return nil
        }

        var receivedData = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while receivedData.count < maxResponseBytes {
            let maxToRead = min(chunk.count, maxResponseBytes - receivedData.count)
            let bytesRead = read(fd, &chunk, maxToRead)
            if bytesRead > 0 {
                receivedData.append(contentsOf: chunk[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        guard !receivedData.isEmpty,
              let decoded = try? JSONDecoder().decode(SettingsLaunchIntent.self, from: receivedData) else {
            return nil
        }

        // 受信側でも二重防御としてサニタイズを適用する。
        let sanitized = SettingsLaunchIntent(
            version: decoded.version,
            targetCategory: decoded.targetCategory,
            prefillWord: decoded.prefillWord,
            focusReadingField: decoded.focusReadingField
        )
        return sanitized.isEmpty ? nil : sanitized
    }
}
