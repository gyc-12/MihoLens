import Foundation
import Testing
import Yams

@testable import MihoLens

@MainActor
struct CustomRuleDeletionTests {
    private let duplicate = "DOMAIN,duplicate.example,DIRECT"

    @Test func removeOneFilteredGroupedDuplicatePreservesOtherBytesAndBackup() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let yaml = """
        # Header
        rules:
          - \(duplicate) # ordinary
          - '\(duplicate)' # first miholens:custom
          # standalone note
          - \(duplicate) # second miholens:custom
          - MATCH,DIRECT # keep
        other: &shared {a: 1} # keep this
        copy: *shared
        """.replacingOccurrences(of: "\n", with: "\r\n")
        try Data(yaml.utf8).write(to: env.config)
        model.refreshNativeRuleDocument()
        let list = RulesViewModel()
        list.customOnly = true
        list.groupByPolicy = true
        list.sortByHits = true
        list.filterText = "duplicate"
        let hits = try JSONDecoder().decode(RuleStatistics.self, from: Data(#"{"hitCount":99}"#.utf8))
        let items = model.displayedRuleItems.map { item in
            RuleItem(type: item.type, payload: item.payload, proxy: item.proxy, nativeEntry: item.nativeEntry,
                     statistics: item.nativeEntry?.index == 2 ? hits : nil)
        }
        list.updateVisibleRules(items: items, providers: [:])
        let selected = try #require(list.output.groups.first?.rules.first?.nativeEntry)
        try #require(selected.index == 2 && list.output.hasEditableRows)
        model.ruleNavigationIDs = [selected.item.id]
        let revision = model.nativeRuleDocumentRevision
        let result = try await model.deleteNativeRule(selected, revision: revision) { document, entry in
            #expect(document.configURL == env.config && entry.index == 2 && entry.raw == duplicate)
            return true
        }
        let backup = try #require(result?.backupURL)
        #expect(try Data(contentsOf: backup) == Data(yaml.utf8))
        let expected = yaml.replacingOccurrences(of: "  - \(duplicate) # second miholens:custom\r\n", with: "")
        #expect(try Data(contentsOf: env.config) == Data(expected.utf8))
        #expect(model.displayedRuleItems.compactMap(\.nativeEntry).map(\.isCustom) == [false, true, false])
        #expect(result?.applied == false && model.ruleNavigationIDs.isEmpty)
        #expect(model.nativeRuleSaveNotice == model.tr("ui.native_rule.deleted_file"))
        #expect(!model.isQuickRuleSaving && model.nativeRuleSavingIndex == nil)
        #expect(!model.pendingConfigChangeRestart)
        #expect(model.configFileSignatureSnapshot[env.config.lastPathComponent] != nil)
        await expectConflict(model, entry: selected, revision: revision)
        #expect(try Data(contentsOf: env.config) == Data(expected.utf8))

        // When two equal custom records are adjacent, all row fields at the original index can stay equal.
        // Only the original document revision distinguishes a delayed second callback.
        let twins = "rules:\n  - \(duplicate) # first miholens:custom\n  - \(duplicate) # second miholens:custom\n"
        try Data(twins.utf8).write(to: env.config)
        model.refreshNativeRuleDocument()
        let twin = try #require(model.nativeRuleDocument?.entries.first)
        let twinRevision = model.nativeRuleDocumentRevision
        _ = try await model.deleteNativeRule(twin, revision: twinRevision) { _, _ in true }
        try #require(model.nativeRuleDocument?.entries.first == twin)
        await expectConflict(model, entry: twin, revision: twinRevision)
        #expect(try String(contentsOf: env.config, encoding: .utf8) == "rules:\n  - \(duplicate) # second miholens:custom\n")
    }

    @Test(arguments: [
        ("rules:\n  - MATCH,DIRECT # miholens:custom\n", "rules: []\n"),
        ("'rules': # header\r\n- 'MATCH,DIRECT' # miholens:custom\r\n# tail", "'rules': [] # header\r\n# tail"),
        ("rules:\n  - >- # miholens:custom\n    MATCH,DIRECT\n", "rules: []\n"),
        ("rules: ['MATCH,DIRECT'] # miholens:custom\n", "rules: []\n"),
        ("rules: [\n  'MATCH,DIRECT', # miholens:custom\n  'MATCH,REJECT' # keep\n]\n", "rules: [\n  'MATCH,REJECT' # keep\n]\n"),
    ])
    func nativeEmptyArrayAndPreservation(source: String, expected: String) throws {
        let prefix = "# Header\nmode: rule # keep\n".replacingOccurrences(of: "\n", with: source.contains("\r\n") ? "\r\n" : "\n")
        let f = try QuickRuleFixture(yaml: prefix + source)
        defer { f.clean() }
        let service = NativeRuleService(homeDirectory: f.root)
        let doc = try service.read(configURL: f.config)
        let edit = try service.prepareDeletion(document: doc, entry: doc.entries[0])
        #expect(edit.updatedData == Data((prefix + expected).utf8))
        #expect(try Data(contentsOf: f.config) == doc.originalData)
        #expect(edit.provider == nil)
    }

    @Test func protectedSharedAnchorFailsWithoutReformatting() throws {
        let yaml = "# unrelated\nrules:\n  - &first 'MATCH,DIRECT' # miholens:custom\ncopy: *first\n"
        let f = try QuickRuleFixture(yaml: yaml)
        defer { f.clean() }
        let service = NativeRuleService(homeDirectory: f.root)
        let doc = try service.read(configURL: f.config)
        #expect(throws: NativeRuleListEditor.Failure.self) {
            try service.prepareDeletion(document: doc, entry: doc.entries[0])
        }
        #expect(try Data(contentsOf: f.config) == Data(yaml.utf8))
    }

    @Test func removesOnlyRuleSetReference() async throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let provider = env.model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("domains.txt")
        let bytes = Data("example.com\n".utf8)
        try bytes.write(to: provider)
        let source = """
        rule-providers:
          examples: {type: file, behavior: domain, format: text, path: ./domains.txt}
        rules:
          - RULE-SET,examples,DIRECT # miholens:custom
          - RULE-SET,examples,REJECT
          - MATCH,DIRECT
        """
        try Data(source.utf8).write(to: env.config)
        env.model.refreshNativeRuleDocument()
        let entry = try #require(env.model.nativeRuleDocument?.entries.first)
        _ = try await env.model.deleteNativeRule(entry, revision: env.model.nativeRuleDocumentRevision) { _, _ in true }
        let result = source.replacingOccurrences(of: "  - RULE-SET,examples,DIRECT # miholens:custom\n", with: "")
        #expect(try Data(contentsOf: env.config) == Data(result.utf8))
        #expect(try Data(contentsOf: provider) == bytes)
    }

    @Test func cancellationOrdinaryForgedBusyAndRemoteSelectionsCannotDelete() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = try #require(model.nativeRuleDocument)
        let entry = original.entries[0]
        let revision = model.nativeRuleDocumentRevision
        let cancelled = try await model.deleteNativeRule(entry, revision: revision) { _, _ in false }
        #expect(cancelled == nil)
        let cancelOrdinary = try await model.deleteNativeRule(original.entries[1], revision: revision) { _, _ in false }
        #expect(cancelOrdinary == nil)
        let forged = NativeRuleEntry(index: 1, raw: original.entries[1].raw, isCustom: true, sourcePath: entry.sourcePath)
        await expectConflict(model, entry: forged, revision: revision)
        model.lifecycle.writer = .dns
        await expectConflict(model, entry: entry, revision: revision)
        model.lifecycle.writer = nil
        let remote = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        await expectConflict(model, entry: entry, revision: revision)
        #expect(try Data(contentsOf: env.config) == original.originalData)
        let files = try FileManager.default.contentsOfDirectory(atPath: env.config.deletingLastPathComponent().path)
        #expect(!files.contains { $0.contains("miholens-backup-") })
    }

    @Test func switchingProfileDuringConfirmationRejectsOldSelection() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let doc = try #require(model.nativeRuleDocument)
        let other = env.config.deletingLastPathComponent().appendingPathComponent("other.yaml")
        try doc.originalData.write(to: other)
        model.reloadConfigFileList()
        do {
            _ = try await model.deleteNativeRule(doc.entries[0], revision: model.nativeRuleDocumentRevision) { _, _ in
                model.commitSelection(other)
                return true
            }
            Issue.record("A newly selected file was accepted")
        } catch QuickRuleError.contextChanged {}
        #expect(try Data(contentsOf: env.config) == doc.originalData)
        #expect(try Data(contentsOf: other) == doc.originalData)
    }

    @Test func changedOnDiskBetweenOpeningAndConfirmationIsNotOverwritten() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let entry = try #require(model.nativeRuleDocument?.entries.first)
        let external = Data("# changed\nrules: ['MATCH,DIRECT']\n".utf8)
        do {
            _ = try await model.deleteNativeRule(entry, revision: model.nativeRuleDocumentRevision) { _, _ in
                do { try external.write(to: env.config) } catch { Issue.record(error) }
                return true
            }
            Issue.record("External edit was accepted")
        } catch QuickRuleError.contextChanged {}
        #expect(try Data(contentsOf: env.config) == external)
        #expect(model.displayedRuleItems.first?.type == "MATCH")
        #expect(!model.isQuickRuleSaving && model.nativeRuleSavingIndex == nil)
    }

    @Test func validationAndReloadFailureKeepOriginal() async throws {
        let f = try QuickRuleFixture(yaml: "rules:\n  - DOMAIN,a.example,DIRECT # miholens:custom\n  - MATCH,DIRECT\n")
        defer { f.clean() }
        let service = NativeRuleService(homeDirectory: f.root)
        let doc = try service.read(configURL: f.config)
        let edit = try service.prepareDeletion(document: doc, entry: doc.entries[0])
        enum Failure: Error { case validation, reload }
        var writes = 0
        var restored = false
        for rejectValidation in [true, false] {
            do {
                _ = try await f.service.commit(edit, validate: { _ in
                    if rejectValidation { throw Failure.validation }
                }, didWrite: { writes += 1 }, apply: {
                    #expect(try Data(contentsOf: f.config) == edit.updatedData)
                    throw Failure.reload
                }, restoreRuntime: {
                    #expect((try? Data(contentsOf: f.config)) == doc.originalData)
                    restored = true
                })
                Issue.record("Expected error")
            } catch Failure.validation { #expect(rejectValidation) }
              catch Failure.reload { #expect(!rejectValidation) }
            #expect(try Data(contentsOf: f.config) == doc.originalData)
            #expect(writes == (rejectValidation ? 0 : 2))
            #expect(restored == !rejectValidation)
        }
    }

    private func expectConflict(_ model: AppViewModel, entry: NativeRuleEntry, revision: UInt64) async {
        do {
            _ = try await model.deleteNativeRule(entry, revision: revision) { _, _ in
                Issue.record("Invalid selection prompted for confirmation")
                return true
            }
            Issue.record("Expected contextChanged")
        } catch QuickRuleError.contextChanged {} catch { Issue.record(error) }
    }
}
