import SwiftUI

private typealias Layout = MenuBarLayoutTokens

extension SystemTabView {
    var proxyPortsCard: some View {
        let fields = self.appViewModel.proxyPortFields
        let ports = ProxyPortsPresentation(fields: fields)
        let visible = ports.visiblePorts(expanded: self.isSecondaryPortsExpanded, focused: self.focusedPort)
        let firstTransparent = visible.first(where: \.isTransparent)

        return VStack(spacing: 0) {
            self.settingsCardHeader(self.tr("ui.section.proxy_ports"), symbol: "point.3.connected.trianglepath.dotted")
            VStack(alignment: .leading, spacing: Layout.space4) {
                if self.appViewModel.settingsFailure == .lastProxyPort,
                   let message = self.appViewModel.settingsErrorMessage {
                    SheetNote(text: message, tint: self.nativeWarning, symbol: "exclamationmark.triangle.fill")
                }
                ForEach(visible, id: \.self) { kind in
                    if kind == firstTransparent {
                        Divider()
                        Text(self.tr("ui.settings.port.transparent"))
                            .font(.app(size: Layout.FontSize.caption))
                            .foregroundStyle(self.nativeSecondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    self.portRow(kind, ports: ports)
                }
                if let summary = ports.disclosureSummary(focused: self.focusedPort, language: self.language) {
                    Divider()
                    self.secondaryPortsDisclosure(summary: summary)
                }
            }
            .menuRowPadding(vertical: Layout.space4)
            .disabled(!self.appViewModel.canEditCoreFlags)
            Divider()
            self.terminalProxyRow
        }
        .appSectionCard()
    }

    private func portField(_ kind: ProxyPortKind) -> (titleKey: String, symbol: String, raw: Binding<String>) {
        switch kind {
        case .mixed: ("ui.settings.port.mixed", "arrow.triangle.merge", self.$appViewModel.settingsMixedPort)
        case .http: ("ui.settings.port.port", "network", self.$appViewModel.settingsPort)
        case .socks: ("ui.settings.port.socks", "wave.3.right", self.$appViewModel.settingsSocksPort)
        case .redir: ("ui.settings.port.redir", "arrowshape.turn.up.right", self.$appViewModel.settingsRedirPort)
        case .tproxy: ("ui.settings.port.tproxy", "shield.lefthalf.filled", self.$appViewModel.settingsTProxyPort)
        }
    }

    private func portRow(_ kind: ProxyPortKind, ports: ProxyPortsPresentation) -> some View {
        let field = self.portField(kind)
        let title = self.tr(field.titleKey)
        let prompt = ports.placeholder(for: kind, language: self.language)
        let session = self.appViewModel.controllerSessionID
        let text = Binding(get: { ProxyPortsPresentation.displayText(field.raw.wrappedValue) }, set: { value in
            guard self.appViewModel.isCurrentControllerSession(session),
                  self.appViewModel.canEditControllerSettings else { return }
            let stored = ProxyPortsPresentation.storedText(value)
            guard stored != field.raw.wrappedValue else { return }
            field.raw.wrappedValue = stored
            self.appViewModel.scheduleProxyPortsAutoSaveIfNeeded()
        })
        let mixedTint = ports.mixedPort != nil ? self.nativePositive : self.nativeSecondaryLabel

        return HStack(spacing: Layout.space8) {
            VStack(alignment: .leading, spacing: Layout.space2) {
                self.settingsRowLabel(symbol: field.symbol, title: title, tint: kind == .mixed ? mixedTint : nil)
                if kind == .mixed {
                    HStack(spacing: Layout.space4) {
                        SemanticTag(text: "HTTP", tint: mixedTint)
                        SemanticTag(text: "SOCKS5", tint: mixedTint)
                        Text(self.tr("ui.settings.port.shared"))
                            .font(.app(size: Layout.FontSize.caption))
                            .foregroundStyle(self.nativeSecondaryLabel)
                    }
                    .padding(.leading, Layout.space20 + Layout.space6)
                }
            }
            Spacer(minLength: 0)
            TextField(title, text: text, prompt: Text(prompt).foregroundColor(self.nativeSecondaryLabel))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.appMono(size: Layout.FontSize.callout))
                .multilineTextAlignment(.trailing)
                .frame(width: self.settingsPortFieldWidth)
                .focused(self.$focusedPort, equals: kind)
                .onSubmit {
                    Task {
                        guard self.appViewModel.isCurrentControllerSession(session) else { return }
                        await self.appViewModel.applyProxyPorts(autoSaved: true)
                    }
                }
        }
        .padding(.vertical, Layout.space4)
    }

    private func secondaryPortsDisclosure(summary: String) -> some View {
        Button {
            self.isSecondaryPortsExpanded.toggle()
        } label: {
            HStack(spacing: Layout.space4) {
                Image(systemName: self.isSecondaryPortsExpanded ? "chevron.down" : "chevron.right")
                    .frame(width: 10)
                    .accessibilityHidden(true)
                Text(self.tr("ui.settings.port.secondary"))
                    .fontWeight(.medium)
                Spacer(minLength: 0)
                Text(summary)
                    .foregroundStyle(self.nativeSecondaryLabel)
            }
            .font(.app(size: Layout.FontSize.caption))
            .padding(.vertical, Layout.space4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(self.tr(self.isSecondaryPortsExpanded ? "ui.action.collapse" : "ui.action.expand"))
    }
}
