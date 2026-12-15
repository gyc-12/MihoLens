import Darwin
import Foundation

/// A complete file replacement and a native rule edit share the same commit and recovery boundary.
enum NativeConfigTransaction {
    static func original(at url: URL) throws -> Data? {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw QuickRuleError.contextChanged }
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    @MainActor
    static func commit(_ edit: NativeRuleEdit, staging: QuickRuleService,
                       validate: (String) async throws -> Void, didWrite: () -> Void,
                       apply: () async throws -> Void, restoreRuntime: () async throws -> Void) async throws -> URL? {
        try edit.checkUnchanged()
        guard edit.hasChanges else {
            do { try await apply() }
            catch {
                let failure = error
                try await restoreRuntime()
                throw failure
            }
            return nil
        }
        let staged = try staging.validationFiles(for: edit)
        defer { staged.files.forEach { try? FileManager.default.removeItem(at: $0) } }
        try await validate(staged.config.path)
        try Task.checkCancellation()
        try edit.checkUnchanged()
        let url = edit.targetURL
        let backup = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).miholens-backup-\(UUID())")
        if !edit.creating { try replace(edit.originalData, at: backup, creating: true) }
        try replace(edit.updatedData, at: url, creating: edit.creating, expected: edit.originalData)
        didWrite()
        do {
            try await apply()
        } catch {
            let failure = error
            do {
                guard try original(at: url) == edit.updatedData else { throw QuickRuleError.contextChanged }
                if edit.creating {
                    try FileManager.default.removeItem(at: url)
                } else {
                    try replace(edit.originalData, at: url, creating: false, expected: edit.updatedData)
                }
                didWrite()
                try await restoreRuntime()
            } catch {
                throw QuickRuleError.recoveryFailed(edit.creating ? url.path : backup.path)
            }
            throw failure
        }
        return edit.creating ? nil : backup
    }

    static func installTemplate(_ data: Data, at url: URL, replacing original: Data?) throws {
        try replace(data, at: url, creating: original == nil, expected: original)
    }

    private static func replace(_ data: Data, at url: URL, creating: Bool, expected: Data? = nil) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".miholens-write-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let mode = creating ? 0o600 : try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0o600
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: mode])
        else { throw CocoaError(.fileWriteUnknown) }
        if creating {
            guard link(temporary.path, url.path) == 0 else { throw QuickRuleError.contextChanged }
        } else {
            guard try original(at: url) == expected else { throw QuickRuleError.contextChanged }
            guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
