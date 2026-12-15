import Darwin
import Foundation
import Testing

@testable import MihoLens

struct BackgroundCoreIdentityTests {

    @Test func checksAliveExecutableAndPreservesReceiptStartTime() throws {
        let pid = getpid()
        var path = [UInt8](repeating: 0, count: 4096)
        try #require(proc_pidpath(pid, &path, UInt32(path.count)) > 0)
        let executable = URL(fileURLWithPath: try #require(String(bytes: path.prefix { $0 != 0 }, encoding: .utf8)))

        var previous = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.stride)
        try #require(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &previous, bytes) == bytes)
        let identity = try #require(BackgroundCoreIdentity.capture(pid: pid, binary: executable))
        #expect(identity == .init(pid: pid, seconds: previous.pbi_start_tvsec, microseconds: previous.pbi_start_tvusec))
        #expect(BackgroundCoreIdentity.capture(pid: pid, binary: executable.appendingPathExtension("other")) == nil)
        for invalidPID: pid_t in [-1, 0, 1, .max] {
            #expect(BackgroundCoreIdentity.capture(pid: invalidPID, binary: executable) == nil)
        }
    }

    // Optional read-only check against an already authorized elevated fixture. Never starts it,
    // sends a signal, touches its configuration, or attempts to adopt it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_ELEVATED_PID"] != nil))
    func readsElevatedCoreIdentityWithoutPrivilegeOrMutation() throws {
        let env = ProcessInfo.processInfo.environment
        let pid = try #require(env["MIHOLENS_TEST_ELEVATED_PID"].flatMap { pid_t($0) })
        let binary = URL(fileURLWithPath: try #require(env["MIHOLENS_TEST_ELEVATED_BINARY"]))
        try #require(getuid() != 0 && pid > 1)
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        try #require(sysctl(&mib, UInt32(mib.count), &process, &size, nil, 0) == 0 &&
            size == MemoryLayout<kinfo_proc>.stride)
        try #require(process.kp_proc.p_pid == pid && process.kp_eproc.e_ucred.cr_uid == 0 &&
            process.kp_eproc.e_pcred.p_ruid == getuid())
        let expectedBirth = process.kp_proc.p_starttime
        let expected = BackgroundCoreIdentity(
            pid: pid, seconds: UInt64(expectedBirth.tv_sec), microseconds: UInt64(expectedBirth.tv_usec))
        #expect(BackgroundCoreIdentity.capture(pid: pid, binary: binary) == expected)
        #expect(BackgroundCoreIdentity.capture(pid: pid, binary: binary.appendingPathExtension("other")) == nil)
    }

}
