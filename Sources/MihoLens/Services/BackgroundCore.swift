import CryptoKit
import Darwin
import Foundation

/// Only the local process manager supports a handoff. A remote controller is never a process owner.
protocol BackgroundCoreManaging: MihomoControlling {
    func leaveRunning(pid: Int32, context: BackgroundCoreContext) throws
    func resumeBackgroundCore() -> BackgroundCoreResumption
}

enum BackgroundCoreHandoffFailure: String, Error {
    case unavailable = "process-unavailable"
    case identityUnverified = "identity-unverified"
    case receiptWrite = "receipt-write"
    case logDrainStart = "log-drain-start"
}

enum BackgroundCoreResumption: Equatable, Sendable {
    case none
    case expired(ManagedProxyTarget)
    case running(BackgroundCoreContext)
}

struct BackgroundCoreContext: Codable, Equatable, Sendable {
    let configDigest: Data?
    let proxy: ManagedProxyTarget?

    static func digest(url: URL, data: Data) -> Data {
        var hash = SHA256()
        hash.update(data: Data(url.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
        hash.update(data: [0])
        hash.update(data: data)
        return Data(hash.finalize())
    }
}

struct BackgroundCoreIdentity: Codable, Equatable, Sendable {
    let pid: pid_t
    let seconds: UInt64
    let microseconds: UInt64

    // Never assume a PID, a controller port or the process name identifies our child.
    static func capture(pid: pid_t, binary: URL) -> Self? {
        guard pid > 1, Darwin.kill(pid, 0) == 0,
              let identity = Self.readIdentity(pid: pid) else { return nil }
        var path = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0, let executable = String(bytes: path.prefix { $0 != 0 }, encoding: .utf8),
              URL(fileURLWithPath: executable).standardizedFileURL.resolvingSymlinksInPath().path ==
                binary.standardizedFileURL.resolvingSymlinksInPath().path,
              Self.readIdentity(pid: pid) == identity else { return nil }
        return identity
    }

    private static func readIdentity(pid: pid_t) -> Self? {
        // PROC_PIDTBSDINFO can deny access to our own setuid core. KERN_PROC_PID exposes
        // the real UID and precise process birth time even after TUN authorization.
        var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        let expectedSize = MemoryLayout<kinfo_proc>.stride
        var size = expectedSize
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size == expectedSize,
              info.kp_proc.p_pid == pid, info.kp_eproc.e_pcred.p_ruid == getuid(),
              info.kp_proc.p_stat != SZOMB else { return nil }
        let birth = info.kp_proc.p_starttime
        guard birth.tv_sec > 0, (0..<1_000_000).contains(birth.tv_usec) else { return nil }
        return Self(pid: pid, seconds: UInt64(birth.tv_sec), microseconds: UInt64(birth.tv_usec))
    }

    func matches(_ directory: WorkingDirectoryManager) -> Bool {
        Self.capture(pid: self.pid, binary: directory.managedMihomoBinaryURL) == self
    }
}

struct BackgroundCoreRecord: Codable, Sendable {
    let identity: BackgroundCoreIdentity
    let context: BackgroundCoreContext

    static func url(in directory: WorkingDirectoryManager) -> URL {
        directory.stateDirectoryURL.appendingPathComponent("background-core.json")
    }

    static func read(in directory: WorkingDirectoryManager) -> Self? {
        let url = self.url(in: directory)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size < 16_384,
              let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }

    func save(in directory: WorkingDirectoryManager) throws {
        try JSONEncoder().encode(self).write(to: Self.url(in: directory), options: .atomic)
    }

    func discard(in directory: WorkingDirectoryManager) -> BackgroundCoreResumption {
        Self.remove(self.identity, in: directory)
        // A recycled PID or a permissions error is not proof that it is safe to touch proxy settings.
        guard self.identity.pid > 1, Darwin.kill(self.identity.pid, 0) == -1, errno == ESRCH,
              let proxy = self.context.proxy, proxy.isLocal, proxy.ports.hasEnabledPort else { return .none }
        return .expired(proxy)
    }

    static func remove(_ identity: BackgroundCoreIdentity, in directory: WorkingDirectoryManager) {
        guard self.read(in: directory)?.identity == identity else { return }
        try? FileManager.default.removeItem(at: self.url(in: directory))
    }
}
