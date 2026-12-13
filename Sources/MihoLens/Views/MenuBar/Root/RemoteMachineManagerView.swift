import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private enum EditorMode: Hashable {
    case add
    case edit(RemoteMachine)

    var machine: RemoteMachine? {
        if case let .edit(machine) = self {
            return machine
        }
        return nil
    }
}

private let sheetHeight: CGFloat = 520
private let rowActionSize: CGFloat = 24
private let portFieldWidth: CGFloat = 96

struct RemoteMachineManagerView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @ObservedObject var store: RemoteMachineStore
    let localControllerDisplay: String
    let onSwitchTarget: (MachineTarget) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var editorMode: EditorMode?
    @State private var pendingDeleteMachine: RemoteMachine?
    @State private var isHoveringLocalRow = false

    private var headerTitle: String {
        if let editorMode {
            return editorMode.machine == nil ? self.tr("ui.machine.add") : self.tr("ui.machine.edit")
        }
        return self.tr("ui.machine.manage")
    }

    var body: some View {
        ModalSheetContainer(
            title: self.headerTitle,
            subtitle: self.editorMode == nil ? self.localControllerDisplay : nil,
            symbol: "network",
            width: T.Sheet.width,
            height: sheetHeight,
            backLabel: self.tr("ui.machine.manage"),
            onBack: self.editorMode == nil ? nil : { self.editorMode = nil })
        {
            if let mode = self.editorMode {
                RemoteMachineEditorView(store: self.store, mode: mode) {
                    self.editorMode = nil
                }
            } else {
                self.machineList
            }
        } footer: {
            HStack(spacing: T.space8) {
                if self.editorMode == nil {
                    Button {
                        self.editorMode = .add
                    } label: {
                        Label(self.tr("ui.machine.add"), systemImage: "plus")
                    }
                    .appBorderedButtonStyle(prominent: true)
                    Spacer()
                    Button(self.tr("ui.action.close")) { self.dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .appBorderedButtonStyle()
                } else {
                    Button(self.tr("ui.action.cancel")) { self.editorMode = nil }
                        .keyboardShortcut(.cancelAction)
                        .appBorderedButtonStyle()
                    Spacer()
                }
            }
        }
        .onAppear { self.store.startPeriodicConnectivityChecks() }
        .onDisappear { self.store.stopPeriodicConnectivityChecks() }
        .alert(
            self.tr("ui.machine.delete_confirm_title"),
            isPresented: Binding(
                get: { self.pendingDeleteMachine != nil },
                set: { if !$0 { self.pendingDeleteMachine = nil } }),
            presenting: self.pendingDeleteMachine)
        { machine in
            Button(self.tr("ui.action.cancel"), role: .cancel) {
                self.pendingDeleteMachine = nil
            }
            Button(self.tr("ui.action.delete"), role: .destructive) {
                self.pendingDeleteMachine = nil
                Task {
                    if self.store.activeTargetID == machine.id {
                        await self.appViewModel.switchToMachineTarget(.local)
                        guard self.store.activeTargetID != machine.id else { return }
                    }
                    self.store.removeMachine(id: machine.id)
                }
            }
        } message: { machine in
            Text(self.tr("ui.machine.delete_confirm_message", machine.name))
        }
    }

    private var machineList: some View {
        VStack(alignment: .leading, spacing: T.space12) {
            VStack(alignment: .leading, spacing: T.space6) {
                AppSectionHeader(self.tr("ui.machine.local_label"), symbol: "desktopcomputer")
                self.localMachineRow
            }
            .appSectionCard(padding: T.space10)

            VStack(alignment: .leading, spacing: T.space6) {
                AppSectionHeader(
                    self.tr("ui.machine.remote_label"),
                    symbol: "network",
                    count: "\(self.store.machines.count)")
                if self.store.machines.isEmpty {
                    SheetNote(text: self.tr("ui.machine.empty"))
                } else {
                    VStack(spacing: T.space4) {
                        ForEach(self.store.machines) { machine in
                            RemoteMachineRowView(
                                machine: machine,
                                store: self.store,
                                onEdit: { self.editorMode = .edit(machine) },
                                onRequestDelete: { self.pendingDeleteMachine = machine },
                                editAccessibilityLabel: self.tr("ui.machine.edit"),
                                deleteAccessibilityLabel: self.tr("ui.action.delete"),
                                onSwitchTarget: self.onSwitchTarget,
                                dismiss: self.dismiss)
                        }
                    }
                }
            }
            .appSectionCard(padding: T.space10)
        }
    }

    private var localMachineRow: some View {
        let isActive = self.store.activeTarget.isLocal

        return Button {
            guard !isActive else { return }
            self.onSwitchTarget(.local)
            self.dismiss()
        } label: {
            HStack(spacing: T.space8) {
                IconBadge(symbol: "desktopcomputer", tint: self.nativeAccent, size: 26)

                VStack(alignment: .leading, spacing: T.space2) {
                    Text(self.tr("ui.machine.local"))
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .foregroundStyle(self.nativePrimaryLabel)

                    Text(self.localControllerDisplay)
                        .font(.appMono(size: T.FontSize.caption))
                        .foregroundStyle(self.nativeSecondaryLabel)
                }

                Spacer()

                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(self.nativePositive.opacity(T.Opacity.solid))
                }
            }
            .padding(T.space8)
            .background(
                self.nativeRowFill(active: isActive, hovered: self.isHoveringLocalRow && !isActive),
                in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: T.AnimationDuration.quick)) {
                self.isHoveringLocalRow = hovering
            }
        }
    }
}

private struct RemoteMachineRowView: View {
    let machine: RemoteMachine
    @ObservedObject var store: RemoteMachineStore
    let onEdit: () -> Void
    let onRequestDelete: () -> Void
    let editAccessibilityLabel: String
    let deleteAccessibilityLabel: String
    let onSwitchTarget: (MachineTarget) -> Void
    let dismiss: DismissAction

    @State private var isHoveringRow = false

    var body: some View {
        let status = self.store.statusFor(self.machine.id)
        let isActive = self.store.activeTargetID == self.machine.id
        let isSwitchEnabled = status.isConnected && !isActive

        return HStack(spacing: T.space6) {
            Button {
                guard isSwitchEnabled else { return }
                self.onSwitchTarget(.remote(self.machine))
                self.dismiss()
            } label: {
                HStack(spacing: T.space8) {
                    IconBadge(symbol: "network", tint: self.machineStatusTint(status), size: 26)

                    VStack(alignment: .leading, spacing: T.space2) {
                        Text(self.machine.name)
                            .font(.app(size: T.FontSize.body, weight: .semibold))
                            .foregroundStyle(self.nativePrimaryLabel)
                            .lineLimit(1)

                        HStack(spacing: T.space4) {
                            self.statusDot(status)

                            Text(self.machine.displayAddress)
                                .font(.appMono(size: T.FontSize.caption))
                                .foregroundStyle(self.nativeSecondaryLabel)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isSwitchEnabled)

            HStack(spacing: T.space4) {
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(self.nativePositive.opacity(T.Opacity.solid))
                }

                self.compactIconButton(
                    symbol: "pencil",
                    label: self.editAccessibilityLabel,
                    tint: self.nativeInfo.opacity(T.Opacity.solid),
                    size: rowActionSize,
                    fontSize: T.FontSize.callout)
                {
                    self.onEdit()
                }

                self.compactIconButton(
                    symbol: "trash",
                    label: self.deleteAccessibilityLabel,
                    tint: self.nativeCritical.opacity(T.Opacity.solid),
                    role: .destructive,
                    size: rowActionSize,
                    fontSize: T.FontSize.callout)
                {
                    self.onRequestDelete()
                }
            }
        }
        .padding(T.space8)
        .background(
            self.nativeRowFill(active: isActive, hovered: self.isHoveringRow && !isActive),
            in: RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: T.AnimationDuration.quick)) {
                self.isHoveringRow = hovering
            }
        }
    }

    @ViewBuilder
    private func statusDot(_ status: MachineConnectionStatus) -> some View {
        if case .checking = status {
            ProgressView()
                .controlSize(.mini)
        } else {
            Circle()
                .fill(self.machineStatusTint(status))
                .frame(width: T.space6, height: T.space6)
        }
    }
}

private struct RemoteMachineEditorView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @ObservedObject var store: RemoteMachineStore
    let mode: EditorMode
    let onComplete: () -> Void

    @State private var name: String = ""
    @State private var host: String = ""
    @State private var port: String = "9090"
    @State private var secret: String = ""
    @State private var useHTTPS = false
    @State private var testStatus: MachineConnectionStatus?
    @State private var isSaving = false
    @State private var testTask: Task<Void, Never>?

    @FocusState private var isNameFocused: Bool

    private var isFormValid: Bool {
        !self.name.trimmingCharacters(in: .whitespaces).isEmpty &&
            !self.host.trimmingCharacters(in: .whitespaces).isEmpty &&
            (Int(self.port) ?? 0) > 0 && (Int(self.port) ?? 0) <= 65535
    }

    private var canTestConnection: Bool {
        !self.host.trimmingCharacters(in: .whitespaces).isEmpty &&
            (Int(self.port) ?? 0) > 0 && (Int(self.port) ?? 0) <= 65535 &&
            self.testStatus != .checking
    }

    private var draftMachine: RemoteMachine {
        let trimmedName = self.name.trimmingCharacters(in: .whitespaces)
        let trimmedHost = self.host.trimmingCharacters(in: .whitespaces)
        let portValue = Int(self.port) ?? 9090
        let trimmedSecret = self.secret.trimmingCharacters(in: .whitespaces)

        return RemoteMachine(
            id: self.mode.machine?.id ?? UUID(),
            name: trimmedName.isEmpty ? trimmedHost : trimmedName,
            host: trimmedHost,
            port: portValue,
            secret: trimmedSecret.isEmpty ? nil : trimmedSecret,
            useHTTPS: self.useHTTPS)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.space12) {
            VStack(alignment: .leading, spacing: T.space4) {
                Text(self.name.trimmingCharacters(in: .whitespaces).isEmpty ? self.tr("ui.machine.field.name") : self.name)
                    .font(.app(size: T.FontSize.body, weight: .semibold))
                    .foregroundStyle(self.nativePrimaryLabel)

                Text(self.connectionPreview)
                    .font(.appMono(size: T.FontSize.caption))
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            .appSectionCard(padding: T.space12)

            VStack(alignment: .leading, spacing: T.space12) {
                SheetField(title: self.tr("ui.machine.field.name")) {
                    TextField(self.tr("ui.machine.field.name"), text: self.$name)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .focused(self.$isNameFocused)
                }

                HStack(alignment: .top, spacing: T.space10) {
                    SheetField(title: self.tr("ui.machine.field.host")) {
                        TextField("192.168.1.2", text: self.$host)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.appMono(size: T.FontSize.callout))
                    }

                    SheetField(title: self.tr("ui.machine.field.port")) {
                        TextField("9090", text: self.$port)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.appMono(size: T.FontSize.callout))
                    }
                    .frame(width: portFieldWidth)
                }

                SheetField(title: self.tr("ui.machine.field.secret")) {
                    SecureField("", text: self.$secret)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.appMono(size: T.FontSize.callout))
                }

                HStack {
                    Text("HTTPS")
                        .font(.app(size: T.FontSize.body, weight: .medium))
                        .foregroundStyle(self.nativePrimaryLabel)

                    Spacer()

                    Toggle("HTTPS", isOn: self.$useHTTPS)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            .appSectionCard(padding: T.space12)

            if let testStatus {
                self.testFeedbackNote(testStatus)
            }

            HStack(spacing: T.space8) {
                Button {
                    self.runConnectionTest()
                } label: {
                    HStack(spacing: T.space4) {
                        if testStatus == .checking {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                        }
                        Text(self.tr("ui.machine.test_connection"))
                    }
                }
                .appBorderedButtonStyle()
                .disabled(!self.canTestConnection)

                Spacer()

                Button(self.tr("ui.machine.save"), action: self.save)
                    .keyboardShortcut(.defaultAction)
                    .appBorderedButtonStyle(prominent: true)
                    .disabled(!self.isFormValid || self.isSaving ||
                        (self.mode.machine != nil && self.mode.machine?.id == self.store.activeTargetID && !self.appViewModel.canChangeMachineTarget))
            }
        }
        .onAppear {
            if let machine = self.mode.machine {
                self.name = machine.name
                self.host = machine.host
                self.port = "\(machine.port)"
                self.secret = machine.secret ?? ""
                self.useHTTPS = machine.useHTTPS
            } else {
                self.isNameFocused = true
            }
        }
        .onChange(of: self.host) { _ in self.testStatus = nil }
        .onChange(of: self.port) { _ in self.testStatus = nil }
        .onChange(of: self.secret) { _ in self.testStatus = nil }
        .onChange(of: self.useHTTPS) { _ in self.testStatus = nil }
        .onDisappear {
            self.testTask?.cancel()
            self.testTask = nil
        }
    }

    @ViewBuilder
    private func testFeedbackNote(_ status: MachineConnectionStatus) -> some View {
        switch status {
        case .checking:
            SheetNote(text: self.tr("ui.machine.testing"), tint: self.nativeInfo, symbol: "network")
                .appSectionCard(padding: T.space10)
        case let .connected(version):
            SheetNote(
                text: self.tr("ui.machine.test_success", version),
                tint: self.nativePositive,
                symbol: "checkmark.circle.fill")
                .appSectionCard(padding: T.space10)
        case let .failed(reason):
            SheetNote(
                text: self.tr("ui.machine.test_failed", reason),
                tint: self.nativeCritical,
                symbol: "exclamationmark.triangle.fill")
                .appSectionCard(padding: T.space10)
        case .unknown:
            EmptyView()
        }
    }

    private var connectionPreview: String {
        let resolvedHost = self.host.trimmingCharacters(in: .whitespaces).isEmpty ? "controller.example.com" : self.host
        let resolvedPort = self.port.trimmingCharacters(in: .whitespaces).isEmpty ? "9090" : self.port
        let scheme = self.useHTTPS ? "https" : "http"
        return self.tr("ui.machine.preview", scheme, resolvedHost, resolvedPort)
    }

    private func runConnectionTest() {
        self.testTask?.cancel()
        self.testStatus = .checking
        let candidate = self.draftMachine
        self.testTask = Task { @MainActor in
            let result = await self.store.testConnection(to: candidate)
            guard !Task.isCancelled else { return }
            self.testStatus = result
        }
    }

    private func save() {
        let machine = self.draftMachine
        self.isSaving = true
        Task {
            let result = await self.appViewModel.saveRemoteMachine(machine)
            self.isSaving = false
            switch result {
            case .saved:
                self.onComplete()
            case .blocked:
                return
            case let .rebindFailed(reason):
                self.testStatus = .failed(reason: reason)
            }
        }
    }
}
