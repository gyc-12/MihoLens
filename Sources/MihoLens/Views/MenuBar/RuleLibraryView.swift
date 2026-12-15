import AppKit
import SwiftUI

/// Collection conditions are not main rules: their policy belongs to each RULE-SET reference.
struct RuleLibraryView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let context: RuleLibraryContext

    private struct Draft {
        var index: Int?
        var text: String
        var position: String
    }
    private struct LoadKey: Equatable { let source: RuleListSource?; let token: UUID }
    private struct SearchKey: Equatable { let token: UUID; let text: String }

    @State private var selection: RuleListSource?
    @State private var snapshot: RuleListSnapshot?
    @State private var revision: UInt64 = 0
    @State private var reload = UUID()
    @State private var contentID = UUID()
    @State private var loading = true
    @State private var query = ""
    @State private var matches: [Int] = []
    @State private var limit = 150
    @State private var draft: Draft?
    @State private var overrideContext: NativeRuleEditorContext?
    @State private var saving = false
    @State private var error: String?
    @State private var notice: String?

    init(context: RuleLibraryContext) {
        self.context = context
        _selection = State(initialValue: context.initial)
    }

    private var stale: Bool {
        context.session != appViewModel.controllerSessionID ||
            (context.configURL != nil && (context.configURL != appViewModel.configService.selectedConfig ||
                                           (snapshot != nil && revision != appViewModel.nativeRuleDocumentRevision)))
    }
    private var editable: Bool { appViewModel.canEditQuickRules && !stale && !saving }
    private var sourceCount: Int { snapshot?.entries?.count ?? 0 }

    var body: some View {
        ModalSheetContainer(title: tr("ui.rule_list.title"),
                            subtitle: context.configURL?.lastPathComponent ?? tr("ui.native_rule.runtime_source"),
                            symbol: "list.bullet.rectangle", height: MenuBarLayoutTokens.Sheet.tallHeight) {
            VStack(alignment: .leading, spacing: 10) {
                chooser.disabled(saving || draft != nil)
                if let error { SheetNote(text: error, tint: nativeCritical, symbol: "exclamationmark.triangle") }
                if stale { SheetNote(text: tr("ui.native_rule.delete_stale"), tint: nativeWarning) }
                if let notice { SheetNote(text: notice, tint: nativePositive, symbol: "checkmark.circle.fill") }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                else if let snapshot, snapshot.source == selection {
                    details(snapshot)
                    if let draft { editing(draft, snapshot: snapshot) }
                    else if let rows = snapshot.entries { list(rows, snapshot: snapshot) }
                }
            }
        } footer: {
            footer
        }
        .interactiveDismissDisabled(saving || draft != nil)
        .task(id: LoadKey(source: selection, token: reload)) { await load() }
        .task(id: SearchKey(token: contentID, text: query)) { await search() }
        .sheet(item: $overrideContext, onDismiss: { reload = UUID() }) { context in
            NativeRuleEditorView(context: context).environmentObject(appViewModel)
        }
    }

    private var chooser: some View {
        HStack {
            Picker(tr("ui.rule_list.source"), selection: $selection) {
                ForEach(appViewModel.ruleListSources) { source in
                    Text(tr(source.kindKey) + " · " + source.name).tag(Optional(source))
                }
            }.labelsHidden().frame(maxWidth: .infinity)
            Button { notice = nil; reload = UUID() } label: { Image(systemName: "arrow.clockwise") }
                .help(tr("ui.action.refresh")).accessibilityLabel(tr("ui.action.refresh"))
        }
        .onChange(of: selection) { _ in query = ""; notice = nil; error = nil }
    }

    @ViewBuilder
    private func details(_ item: RuleListSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr("ui.rule_list.origin." + item.origin.rawValue)).font(.headline)
                Text([item.behavior, item.format].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if let count = item.entries?.count ?? item.controllerCount {
                    Text(tr("ui.rule_list.count", count)).monospacedDigit()
                }
            }
            if let reason = item.lockReason {
                SheetNote(text: tr(reason), tint: nativeWarning, symbol: "lock")
            } else {
                SheetNote(text: tr(item.origin == .subrule ? "ui.rule_list.subrule_hint" : "ui.rule_list.reference_hint"))
            }
            if item.writable, item.provider == nil, let url = context.configURL,
               appViewModel.remoteConfigSubscriptions[url.lastPathComponent] != nil {
                SheetNote(text: tr("ui.quick_rule.subscription_hint"), tint: nativeWarning)
            }
        }.appSectionCard(padding: 10)
    }

    private func list(_ rows: [String], snapshot: RuleListSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(tr("ui.rule_list.search"), text: $query).textFieldStyle(.roundedBorder)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(tr("ui.action.clear_search"))
                }
                Text("\(matches.count)/\(rows.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if matches.isEmpty {
                Text(tr(rows.isEmpty ? "ui.rule_list.empty" : "ui.rule_list.no_matches")).foregroundStyle(.secondary)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(matches.prefix(limit), id: \.self) { index in
                    if rows.indices.contains(index) {
                        row(index, text: rows[index], snapshot: snapshot)
                        Divider()
                    }
                }
                if matches.count > limit {
                    Button(tr("ui.rule_list.more")) { limit += 150 }.padding(.vertical, 8)
                }
            }
        }
    }

    private func row(_ index: Int, text: String, snapshot: RuleListSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("#\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(text).font(.system(.callout, design: .monospaced))
                .textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).help(text)
            Button { appViewModel.copyTextToPasteboard(text) } label: { Image(systemName: "doc.on.doc") }
                .help(tr("ui.rule_list.copy")).accessibilityLabel(tr("ui.rule_list.copy"))
            if snapshot.writable {
                Button { begin(index, text: text) } label: { Image(systemName: "pencil") }
                    .help(tr("ui.native_rule.edit")).accessibilityLabel(tr("ui.native_rule.edit")).disabled(!editable)
                Button(role: .destructive) { submit(.remove(at: index), snapshot: snapshot) } label: { Image(systemName: "trash") }
                    .help(tr("ui.action.delete")).accessibilityLabel(tr("ui.native_rule.delete_row", index + 1)).disabled(!editable)
            } else if snapshot.document != nil {
                Button(tr("ui.rule_list.override")) { createOverride(snapshot, index: index) }.disabled(!editable)
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 8)
        .contextMenu {
            Button(tr("ui.rule_list.copy")) { appViewModel.copyTextToPasteboard(text) }
            if snapshot.writable {
                Button(tr("ui.native_rule.insert_before")) { begin(nil, text: "", before: index) }.disabled(!editable)
                Button(tr("ui.native_rule.duplicate")) { begin(nil, text: text, before: index) }.disabled(!editable)
            }
            if snapshot.document != nil {
                Button(tr("ui.rule_list.override")) { createOverride(snapshot, index: index) }.disabled(!editable)
            }
        }
    }

    private func editing(_ current: Draft, snapshot: RuleListSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let index = current.index {
                Text(tr("ui.native_rule.edit") + " · #\(index + 1)").font(.headline)
            } else {
                RulePositionInput(text: Binding(get: { draft?.position ?? "" }, set: { draft?.position = $0 }), count: sourceCount)
            }
            TextEditor(text: Binding(get: { draft?.text ?? "" }, set: { draft?.text = $0 }))
                .font(.system(.body, design: .monospaced)).scrollContentBackground(.hidden).frame(height: 88).appCodeBlock()
                .accessibilityLabel(tr("ui.native_rule.raw"))
            SheetNote(text: tr("ui.rule_list.example." + (snapshot.source.isSubrule ? "subrule" : snapshot.behavior)))
        }.appSectionCard(padding: 12).disabled(saving)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if saving { ProgressView().controlSize(.small) }
            if let draft, let snapshot {
                Spacer()
                Button(tr("ui.action.cancel")) { self.draft = nil; error = nil }
                    .keyboardShortcut(.cancelAction).appBorderedButtonStyle().disabled(saving)
                Button(tr("ui.rule_list.save")) {
                    if let index = draft.index { submit(.replace(at: index, value: draft.text), snapshot: snapshot) }
                    else if let index = RulePositionInput.index(draft.position, count: sourceCount) {
                        submit(.insert(at: index, value: draft.text), snapshot: snapshot)
                    }
                }
                .keyboardShortcut(.defaultAction).appBorderedButtonStyle(prominent: true)
                .disabled(!editable || draft.text.trimmed.isEmpty ||
                          (draft.index == nil && RulePositionInput.index(draft.position, count: sourceCount) == nil))
            } else {
                if let snapshot, snapshot.source == selection, !loading {
                    if snapshot.writable {
                        Button(tr("ui.rule_list.add")) { begin(nil, text: "") }
                            .appBorderedButtonStyle(prominent: true).disabled(!editable)
                    } else if snapshot.document != nil {
                        Button(tr("ui.rule_list.override")) { createOverride(snapshot, index: nil) }
                            .appBorderedButtonStyle().disabled(!editable)
                    } else {
                        Button(tr("ui.rule_list.copy_name")) { appViewModel.copyTextToPasteboard(snapshot.source.name) }
                            .appBorderedButtonStyle()
                    }
                }
                Spacer()
                Button(tr("ui.action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .appBorderedButtonStyle().disabled(saving)
            }
        }
    }

    private func begin(_ index: Int?, text: String, before: Int = 0) {
        notice = nil; error = nil
        draft = Draft(index: index, text: text, position: "\(before + 1)")
    }

    private func createOverride(_ snapshot: RuleListSnapshot, index: Int?) {
        guard editable, let url = snapshot.document?.configURL else { return }
        overrideContext = snapshot.overrideDraft(at: index, subscription: appViewModel.remoteConfigSubscriptions[url.lastPathComponent] != nil,
                                                  session: context.session, revision: revision)
    }

    private func load() async {
        guard let selection else { loading = false; return }
        loading = true; error = nil; snapshot = nil; matches = []
        do {
            let result = try await appViewModel.loadRuleList(selection, context: context)
            guard !Task.isCancelled, self.selection == selection else { return }
            snapshot = result
            revision = appViewModel.nativeRuleDocumentRevision
            contentID = UUID()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = appViewModel.quickRuleErrorText(error)
        }
        loading = false
    }

    private func search() async {
        guard let snapshot else { return }
        let term = query
        let found = await Task.detached(priority: .userInitiated) { snapshot.matchingIndices(term) }.value
        guard !Task.isCancelled else { return }
        limit = 150; matches = found
    }

    private func submit(_ change: RuleListChange, snapshot: RuleListSnapshot) {
        guard editable, self.snapshot?.source == snapshot.source else { return }
        saving = true; error = nil; notice = nil
        let originalRevision = revision
        Task {
            defer { saving = false }
            do {
                guard let result = try await appViewModel.saveRuleList(snapshot, change: change, session: context.session,
                                                                      revision: originalRevision) else { return }
                draft = nil
                notice = tr(result.applied ? "ui.native_rule.saved" : "ui.native_rule.saved_file")
                reload = UUID()
            } catch { self.error = appViewModel.quickRuleErrorText(error) }
        }
    }
}
