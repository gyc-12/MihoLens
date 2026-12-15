import SwiftUI

struct WebDAVSyncSheetView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let defaults: UserDefaults
    let service: WebDAVSyncService
    @State private var settings: WebDAVSettings
    @State private var password = ""
    @State private var rows: [WebDAVRemoteBackup] = []
    @State private var selected: String?
    @State private var pending: WebDAVBackupStore.Preview?
    @State private var confirming = false
    @State private var busy = false
    @State private var feedback: String?
    @State private var failed = false
    @State private var lastUpload: Date?
    @State private var lastRestore: Date?

    init(defaults: UserDefaults, service: WebDAVSyncService = WebDAVSyncService()) {
        self.defaults = defaults; self.service = service
        _settings = State(initialValue: WebDAVSettings(defaults: defaults))
        _lastUpload = State(initialValue: defaults.object(forKey: "miholens.webdav.lastUpload") as? Date)
        _lastRestore = State(initialValue: defaults.object(forKey: "miholens.webdav.lastRestore") as? Date)
    }

    var body: some View {
        ModalSheetContainer(title: tr("ui.dav.title"), subtitle: nil, symbol: "icloud.and.arrow.up",
                            width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.tallHeight) {
            VStack(alignment: .leading, spacing: 8) {
                AppSectionHeader(tr("ui.dav.server"), symbol: "externaldrive.connected.to.line.below")
                LabeledContent(tr("ui.dav.address")) { TextField("https://", text: $settings.serverURL) }
                LabeledContent(tr("ui.dav.directory")) { TextField("MihoLens", text: $settings.remoteDirectory) }
                LabeledContent(tr("ui.dav.username")) { TextField("", text: $settings.username) }
                LabeledContent(tr("ui.dav.password")) { SecureField("", text: $password) }
                if settings.serverURL.trimmed.lowercased().hasPrefix("http://") { SheetNote(text: tr("ui.dav.http"), tint: nativeWarning) }
                HStack {
                    Button(tr("ui.dav.test")) { perform { try await refresh(testConnection: true) } }
                    Button(tr("ui.dav.save_settings")) {
                        perform {
                            try service.configure(settings, password: password, defaults: defaults)
                            feedback = tr("ui.dav.settings_saved")
                        }
                    }
                    Button(tr("ui.dav.upload")) { perform { try await upload() } }.appBorderedButtonStyle(prominent: true)
                }
            }.appSectionCard(padding: 12)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    AppSectionHeader(tr("ui.dav.backups"), symbol: "clock.arrow.circlepath"); Spacer()
                    Button(tr("ui.dav.refresh")) { perform { try await refresh(testConnection: false) } }
                }
                if rows.isEmpty { Text(tr("ui.dav.empty")).foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    Button { selected = row.name } label: {
                        HStack {
                            Image(systemName: selected == row.name ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: [row.modified.map(ValueFormatter.dateTime), row.bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Button(tr("ui.dav.restore")) { perform { try await previewRestore() } }.disabled(selected == nil)
            }.appSectionCard(padding: 12)
            SheetNote(text: tr("ui.dav.scope"))
            if let lastUpload { Text(tr("ui.dav.last_upload", ValueFormatter.dateTime(lastUpload))).font(.caption) }
            if let lastRestore { Text(tr("ui.dav.last_restore", ValueFormatter.dateTime(lastRestore))).font(.caption) }
            if let feedback { SheetNote(text: feedback, tint: failed ? nativeCritical : nativePositive) }
        } footer: {
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer(); Button(tr("ui.action.close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            if let account = try? settings.keychainAccount() {
                do { password = try service.passwords.read(account: account) } catch { show(error) }
            }
        }
        .onChange(of: settings) { _ in rows = []; selected = nil; pending = nil; feedback = nil }
        .onChange(of: password) { _ in rows = []; selected = nil; pending = nil; feedback = nil }
        .onChange(of: settings.serverURL) { _ in password = "" }
        .onChange(of: settings.username) { _ in password = "" }
        .alert(tr("ui.dav.confirm"), isPresented: $confirming, presenting: pending) { backup in
            Button(tr("ui.action.cancel"), role: .cancel) { pending = nil }
            Button(tr("ui.dav.restore"), role: .destructive) {
                perform {
                    let safety = try await appViewModel.restoreWebDAVBackup(backup)
                    lastRestore = Date(); defaults.set(lastRestore, forKey: "miholens.webdav.lastRestore")
                    feedback = tr("ui.dav.restored", safety.path); pending = nil
                }
            }
        } message: { backup in
            Text(tr("ui.dav.confirm_details", ValueFormatter.dateTime(backup.createdAt), backup.files.count, backup.hostName) + "\n" + summary(backup))
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; failed = false; feedback = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                guard !appViewModel.isRemoteTarget else { throw QuickRuleError.contextChanged }
                try await action()
            } catch { show(error) }
        }
    }
    private func refresh(testConnection: Bool) async throws {
        do {
            rows = try await service.list(settings, password: password)
            if !rows.contains(where: { $0.name == selected }) { selected = rows.first?.name }
            feedback = testConnection ? tr("ui.dav.connected") : tr("ui.dav.listed", rows.count)
        } catch {
            rows = []
            selected = nil
            if (error as? WebDAVError) == .status(404) {
                failed = true
                feedback = tr("ui.dav.error.missing_directory")
                return
            }
            throw error
        }
    }
    private func upload() async throws {
        let backup = try await appViewModel.captureWebDAVBackup()
        try await service.upload(backup, settings: settings, password: password)
        lastUpload = Date(); defaults.set(lastUpload, forKey: "miholens.webdav.lastUpload")
        rows.removeAll { $0.name == backup.remoteName }
        rows.insert(.init(name: backup.remoteName, bytes: nil, modified: backup.createdAt), at: 0); selected = backup.remoteName
        feedback = tr("ui.dav.uploaded", backup.files.count)
    }
    private func previewRestore() async throws {
        guard let row = rows.first(where: { $0.name == selected }), let dir = appViewModel.configService.configDirectory else { throw WebDAVError.directory }
        let backup = try await service.download(row, settings: settings, password: password)
        let preview = try await WebDAVBackupStore().preview(backup, directory: dir)
        if !preview.missingLocal.isEmpty {
            failed = true
            feedback = summary(preview) + "\n" + tr("ui.dav.error.local", preview.missingLocal.joined(separator: ", "))
        } else if preview.changes.isEmpty {
            feedback = summary(preview)
        } else {
            pending = preview
            confirming = true
        }
    }

    private func summary(_ plan: WebDAVBackupStore.Preview) -> String {
        tr("ui.dav.preview", plan.added, plan.overwritten, plan.unchanged, plan.missingLocal.count)
    }
    private func show(_ error: Error) {
        failed = true
        guard let e = error as? WebDAVError else {
            if error is QuickRuleError || error is NativeCoreSettingsService.Failure {
                feedback = appViewModel.configErrorText(error)
            } else if error is MihomoConfigValidationError || error is MihomoBinaryResolutionError {
                feedback = appViewModel.coreErrorMessage(error)
            } else {
                feedback = tr("ui.dav.error.io")
            }
            return
        }
        switch e {
        case .address: feedback = tr("ui.dav.error.address")
        case .directory: feedback = tr("ui.dav.error.directory")
        case .credential: feedback = tr("ui.dav.error.credential")
        case .invalidList, .invalidBackup: feedback = tr("ui.dav.error.data")
        case .size: feedback = tr("ui.dav.error.size")
        case .version: feedback = tr("ui.dav.error.version")
        case .fileName: feedback = tr("ui.dav.error.name")
        case .empty: feedback = tr("ui.dav.error.empty")
        case .conflict: feedback = tr("ui.dav.error.conflict")
        case let .status(code): feedback = tr("ui.dav.error.status", code)
        case let .missingLocal(name): feedback = tr("ui.dav.error.local", name)
        case let .recovery(path): feedback = tr("ui.dav.error.recovery", path)
        }
    }
}
