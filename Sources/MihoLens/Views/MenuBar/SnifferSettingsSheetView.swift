import SwiftUI

struct SnifferSettingsSheetView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let snapshot: NativeSnifferSnapshot
    @State private var draft: NativeSnifferSettings
    @State private var ports: [SniffProtocol: String]
    @State private var skip: String
    @State private var force: String
    @State private var errorText: String?
    @State private var saving = false

    init(snapshot: NativeSnifferSnapshot) {
        self.snapshot = snapshot
        let settings = snapshot.settings
        _draft = State(initialValue: settings)
        _ports = State(initialValue: settings.protocols.mapValues { $0.ports.joined(separator: ", ") })
        _skip = State(initialValue: settings.skipDomain.joined(separator: "\n"))
        _force = State(initialValue: settings.forceDomain.joined(separator: "\n"))
    }

    var body: some View {
        ModalSheetContainer(title: tr("ui.sniffer.title"), subtitle: snapshot.configURL.lastPathComponent, symbol: "waveform.path.ecg",
                            width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.tallHeight) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(tr("ui.sniffer.enable"), isOn: $draft.enable)
                Toggle(tr("ui.sniffer.force_dns"), isOn: $draft.forceDNSMapping)
                Toggle(tr("ui.sniffer.pure_ip"), isOn: $draft.parsePureIP)
                Toggle(tr("ui.sniffer.override"), isOn: $draft.overrideDestination)
            }.appSectionCard(padding: 12)
            VStack(alignment: .leading, spacing: 8) {
                AppSectionHeader(tr("ui.sniffer.protocols"), symbol: "network")
                ForEach(SniffProtocol.allCases, id: \.self) { kind in
                    HStack {
                        Toggle(kind.rawValue, isOn: Binding(get: { draft.protocols[kind]?.enabled == true },
                                                           set: { draft.protocols[kind]?.enabled = $0 }))
                            .frame(width: 84, alignment: .leading)
                        TextField(tr("ui.sniffer.ports"), text: Binding(get: { ports[kind] ?? "" }, set: { ports[kind] = $0 }))
                            .disabled(draft.protocols[kind]?.enabled != true)
                    }
                }
                Picker(tr("ui.sniffer.http_override"), selection: $draft.httpOverrideDestination) {
                    Text(tr("ui.sniffer.inherit")).tag(nil as Bool?)
                    Text(tr("ui.sniffer.on")).tag(Optional(true))
                    Text(tr("ui.sniffer.off")).tag(Optional(false))
                }.disabled(draft.protocols[.http]?.enabled != true)
            }.appSectionCard(padding: 12)
            VStack(alignment: .leading, spacing: 6) {
                AppSectionHeader(tr("ui.sniffer.domains"), symbol: "list.bullet")
                HStack {
                    Text(tr("ui.sniffer.skip")); Spacer()
                    Button(tr("ui.sniffer.recommended")) { skip = NativeSnifferSettings.recommendedSkipDomains.joined(separator: "\n") }
                }
                TextEditor(text: $skip).frame(height: 52).accessibilityLabel(tr("ui.sniffer.skip"))
                Text(tr("ui.sniffer.force"))
                TextEditor(text: $force).frame(height: 52).accessibilityLabel(tr("ui.sniffer.force"))
            }.appSectionCard(padding: 12)
            if let errorText { SheetNote(text: errorText, tint: nativeCritical) }
        } footer: {
            HStack {
                Spacer()
                Button(tr("ui.action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("ui.sniffer.save")) { Task { await save() } }.appBorderedButtonStyle(prominent: true)
            }
        }.disabled(saving).interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        for kind in SniffProtocol.allCases {
            let raw = (ports[kind] ?? "").trimmed
            draft.protocols[kind]?.ports = raw.isEmpty ? [] : raw.components(separatedBy: ",").map(\.trimmed)
        }
        draft.skipDomain = skip.components(separatedBy: .newlines).compactMap(\.trimmedNonEmpty)
        draft.forceDomain = force.components(separatedBy: .newlines).compactMap(\.trimmedNonEmpty)
        do { try await appViewModel.saveNativeSniffer(draft, snapshot: snapshot); dismiss() }
        catch let SnifferSettingsError.invalidPort(kind, port) { errorText = tr("ui.sniffer.invalid_port", kind, port) }
        catch { errorText = appViewModel.quickRuleErrorText(error) }
    }
}
