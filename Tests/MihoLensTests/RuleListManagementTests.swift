import Foundation
import Testing
import Yams

@testable import MihoLens

@MainActor
struct RuleListManagementTests {
    private func install(_ yaml: String, in env: NativeRuleTestEnvironment) throws {
        try Data(yaml.utf8).write(to: env.config)
        env.model.refreshNativeRuleDocument()
    }

    @Test func editorInsertsWithoutDeduplicationFindsAndDeletesOnlyTheUnstarredOccurrence() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let raw = "DST-PORT,443,DIRECT"
        let original = "# heading\nrules:\n  - \(raw) # first\n  - \(raw) # ordinary\n  - MATCH,DIRECT # keep\n"
        try install(original, in: env)
        let ordinary = try #require(model.displayedRuleItems[1].nativeEntry)
        model.openNativeRuleInsertion(before: ordinary, copy: true, revision: model.nativeRuleDocumentRevision)
        let context = try #require(model.nativeRuleEditorContext)
        #expect(context.insertionIndex == 1 && context.entry.raw == raw)
        let added = try await model.saveNativeRule(document: context.document, entry: context.entry, raw: raw, isCustom: true,
                                                   insertionIndex: context.insertionIndex, session: context.session, revision: context.revision)
        #expect(added.applied == false && added.backupURL != nil)
        #expect(model.displayedRuleItems.compactMap(\.nativeEntry).map(\.isCustom) == [false, true, false, false])
        let list = RulesViewModel()
        for (query, expected) in [(raw, [0, 1, 2]), ("#3", [2]), ("personal.yaml", [0, 1, 2, 3]), ("custom", [1])] {
            list.filterText = query
            list.groupByPolicy = true
            list.updateVisibleRules(items: model.displayedRuleItems, providers: [:], source: "personal.yaml", customLabel: "custom")
            #expect(list.output.rules.compactMap { $0.nativeEntry?.index } == expected)
        }
        let chosen = try #require(model.displayedRuleItems[2].nativeEntry)
        model.openNativeRuleEditor(chosen)
        let edit = try #require(model.nativeRuleEditorContext)
        _ = try await model.saveNativeRule(document: edit.document, entry: edit.entry, raw: "DST-PORT,443,REJECT",
                                           isCustom: false, session: edit.session, revision: edit.revision)
        let target = try #require(model.displayedRuleItems[2].nativeEntry)
        #expect(!target.isCustom && target.raw == "DST-PORT,443,REJECT")
        _ = try await model.deleteNativeRule(target, revision: model.nativeRuleDocumentRevision) { _, row in
            #expect(row.index == 2 && !row.isCustom)
            return true
        }
        let actual = try String(contentsOf: env.config, encoding: .utf8)
        #expect(actual == original.replacingOccurrences(of: "  - \(raw) # ordinary", with: "  - '\(raw)' # miholens:custom"))
        #expect(!model.isQuickRuleSaving)
    }

    @Test(arguments: [
        "mode: rule # unchanged\n",
        "rules: [] # empty\nmode: rule # unchanged\n",
        "rules: # empty\nmode: rule # unchanged\n",
        "rules: ['MATCH,DIRECT'] # final\nmode: rule # unchanged\n",
        "rules:\r\n  - MATCH,DIRECT # first\r\nmode: rule # unchanged\r\n",
    ])
    func insertIntoMissingEmptyFlowOrCRLF(yaml: String) throws {
        let f = try QuickRuleFixture(yaml: yaml)
        defer { f.clean() }
        let service = NativeRuleService(homeDirectory: f.root)
        let doc = try service.read(configURL: f.config)
        let raw = "AND,((NETWORK,TCP),(DST-PORT,443)),DIRECT"
        let edit = try service.prepareInsertion(document: doc, index: 0, raw: raw, isCustom: true)
        let updated = try service.read(configURL: f.config, data: edit.updatedData)
        #expect(updated.entries.map(\.raw) == [raw] + doc.entries.map(\.raw))
        #expect(updated.entries.first?.isCustom == true)
        #expect(String(decoding: edit.updatedData, as: UTF8.self).contains("mode: rule # unchanged"))
        #expect(try Data(contentsOf: f.config) == doc.originalData)
    }

    @Test func ordinaryFlowReferenceCanBeRemovedWithoutChangingTheSetOrSibling() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let yaml = """
        rule-providers:
          policy: {type: inline, behavior: domain, payload: ['one.example']}
        rules: ['RULE-SET,policy,DIRECT', 'MATCH,REJECT'] # note
        tail: &value [a,b] # keep
        copy: *value
        """
        try install(yaml, in: env)
        let entry = try #require(model.displayedRuleItems.first?.nativeEntry)
        _ = try await model.deleteNativeRule(entry, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        #expect(try String(contentsOf: env.config, encoding: .utf8) == yaml.replacingOccurrences(of: "'RULE-SET,policy,DIRECT', ", with: ""))
    }

    @Test(arguments: ["text", "yaml", "inline", "subrule"])
    func collectionCRUDFromTheSheetActionPath(kind: String) async throws {
        let env = try NativeRuleTestEnvironment()
        let m = env.model
        defer { m.cancelOwnedTasks(); env.clean() }
        let isSubrule = kind == "subrule"
        let isFile = kind == "text" || kind == "yaml"
        let source: RuleListSource = isSubrule ? .subrule("test") : .provider("test")
        let url = env.model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("sample." + kind)
        let duplicate = isSubrule ? "DOMAIN,same.example,DIRECT" : "same.example"
        let replacement = isSubrule ? "DST-PORT,443,REJECT" : "+.another.example"
        let body = """
        # header
        rule-providers:
          test:
            type: \(isFile ? "file" : "inline")
            behavior: domain
            \(isFile ? "format: \(kind)\n    path: ./sample.\(kind)" : "payload: ['same.example', 'same.example'] # inline")
        sub-rules:
          test:
            - DOMAIN,same.example,DIRECT # first
            - DOMAIN,same.example,DIRECT # second
        rules:
          - RULE-SET,test,REJECT # reference
          - SUB-RULE,(NETWORK,tcp),test
          - MATCH,DIRECT
        """
        let providerText = kind == "text"
            ? "# note\r\nsame.example\r\n\r\n// comment\r\nsame.example\r\n"
            : "payload: # note\n  - same.example # first\n  - 'same.example' # second\n"
        if isFile { try Data(providerText.utf8).write(to: url) }
        try install(body, in: env)
        m.openRuleLibrary(source)
        let context = try #require(m.ruleLibraryContext)
        try #require(context.initial == source)
        var list = try await m.loadRuleList(source, context: context)
        try #require(list.writable)
        #expect(list.entries == [duplicate, duplicate])
        #expect(list.matchingIndices("#2") == [1] && list.matchingIndices("SAME.example") == [0, 1])
        let before = try Data(contentsOf: isFile ? url : env.config)
        let cancelled = try await m.saveRuleList(list, change: .remove(at: 1), session: context.session,
                                                 revision: m.nativeRuleDocumentRevision) { _, index, value in
            #expect(index == 1 && value == duplicate)
            return false
        }
        #expect(cancelled == nil)
        #expect(try Data(contentsOf: isFile ? url : env.config) == before)
        let result = try await m.saveRuleList(list, change: .replace(at: 1, value: replacement),
                                               session: context.session, revision: m.nativeRuleDocumentRevision)
        let backup = try #require(result?.backupURL)
        #expect(try Data(contentsOf: backup) == before)
        let changed = try String(contentsOf: isFile ? url : env.config, encoding: .utf8)
        if kind == "text" { #expect(changed == "# note\r\nsame.example\r\n\r\n// comment\r\n+.another.example\r\n") }
        if kind == "yaml" { #expect(changed == "payload: # note\n  - same.example # first\n  - '+.another.example' # second\n") }
        list = try await m.loadRuleList(source, context: context)
        #expect(list.entries == [duplicate, replacement])
        _ = try await m.saveRuleList(list, change: .insert(at: 1, value: duplicate), session: context.session,
                                     revision: m.nativeRuleDocumentRevision)
        list = try await m.loadRuleList(source, context: context)
        #expect(list.entries == [duplicate, duplicate, replacement])
        _ = try await m.saveRuleList(list, change: .remove(at: 1), session: context.session,
                                     revision: m.nativeRuleDocumentRevision) { _, _, _ in true }
        let final = try await m.loadRuleList(source, context: context)
        #expect(final.entries == [duplicate, replacement])
        if isFile { #expect(try String(contentsOf: env.config, encoding: .utf8) == body) }
        #expect(try String(contentsOf: env.config, encoding: .utf8).contains("# reference"))
    }

    @Test(arguments: ["http", "file", "malformed"])
    func crossProfileProviderCannotBeEditedOrQuickAdded(kind: String) async throws {
        let env = try NativeRuleTestEnvironment()
        let m = env.model
        defer { m.cancelOwnedTasks(); env.clean() }
        let url = env.model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("shared.txt")
        let other = env.config.deletingLastPathComponent().appendingPathComponent("other.yaml")
        let profile = "rule-providers:\n  first: {type: file, behavior: domain, format: text, path: ./shared.txt}\nrules: ['RULE-SET,first,DIRECT']\n"
        try install(profile, in: env)
        try Data("example.org\n".utf8).write(to: url)
        m.openRuleLibrary(.provider("first"))
        let context = try #require(m.ruleLibraryContext)
        let original = try await m.loadRuleList(.provider("first"), context: context)
        try #require(original.writable)
        let second = kind == "malformed" ? "rules: [\n" : "rule-providers:\n  second: {type: \(kind), path: ./a/../shared.txt}\n"
        try Data(second.utf8).write(to: other)
        let locked = try await m.loadRuleList(.provider("first"), context: context)
        #expect(!locked.writable && locked.entries == ["example.org"])
        #expect(try m.quickRuleService.localProviders(in: Data(profile.utf8), configURL: env.config).isEmpty)
        await #expect(throws: QuickRuleError.self) {
            try await m.saveRuleList(original, change: .remove(at: 0), session: context.session,
                                     revision: m.nativeRuleDocumentRevision) { _, _, _ in true }
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "example.org\n")
        #expect(try Data(contentsOf: other) == Data(second.utf8))
        #expect(!m.isQuickRuleSaving)
    }

    @Test func remoteHttpAndBinarySourcesCannotBecomeWriteTargets() async throws {
        let env = try NativeRuleTestEnvironment()
        let m = env.model
        defer { m.cancelOwnedTasks(); env.clean() }
        let cache = env.model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("cached.txt")
        try Data("+.only.example\n".utf8).write(to: cache)
        let yaml = """
        rule-providers:
          cached: {type: http, behavior: domain, format: text, path: ./cached.txt}
          alias: {type: file, behavior: domain, format: text, path: ./cached.txt}
          opaque: {type: http, behavior: domain, format: mrs, path: ./opaque.mrs}
          absent: {type: http, behavior: domain, format: yaml}
          outside: {type: file, behavior: domain, format: text, path: ../not-allowed.txt}
        rules: ['RULE-SET,cached,REJECT', 'MATCH,DIRECT']
        """
        try install(yaml, in: env)
        let doc = try #require(m.nativeRuleDocument)
        let service = m.ruleLibraryService
        for name in ["cached", "alias", "opaque", "absent", "outside"] {
            let source = try service.load(.provider(name), document: doc)
            #expect(!source.writable && source.lockReason != nil)
            if name == "cached" || name == "alias" { #expect(source.entries == ["+.only.example"]) }
            else { #expect(source.entries == nil) }
            #expect(throws: QuickRuleError.self) { try service.prepare(source, change: .remove(at: 0)) }
        }
        let source = try service.load(.provider("cached"), document: doc)
        let draft = try #require(source.overrideDraft(at: 0, subscription: true, session: m.controllerSessionID,
                                                      revision: m.nativeRuleDocumentRevision))
        #expect(draft.entry.raw == "DOMAIN-SUFFIX,only.example,DIRECT" && draft.insertionIndex == 0)
        #expect(draft.overrideSource == "cached · #1" && draft.isSubscription)
        let remote = try service.load(.remote("cached"), document: nil, controllerCount: 132)
        #expect(!remote.writable && remote.entries == nil && remote.controllerCount == 132)
        #expect(remote.overrideDraft(at: nil, subscription: false, session: m.controllerSessionID, revision: 0) == nil)
        #expect(try Data(contentsOf: env.config) == doc.originalData)
        #expect(try String(contentsOf: cache, encoding: .utf8) == "+.only.example\n")
    }
}
