import SwiftUI

struct ProxyGroupNodeEligibilityView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    let context: ProxyGroupNodeEditContext
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let change = self.context.change
        let symbol = change.disabled ? "nosign" : "checkmark.circle"
        return ModalSheetContainer(
            title: self.tr(change.disabled ? "ui.nodes.eligibility.disable" : "ui.nodes.eligibility.enable"),
            subtitle: change.group,
            symbol: symbol)
        {
            VStack(alignment: .leading, spacing: MenuBarLayoutTokens.space10) {
                Text(verbatim: change.node).font(.app(size: MenuBarLayoutTokens.FontSize.body, weight: .semibold))
                    .textSelection(.enabled)
                SheetNote(text: self.tr(change.disabled ? "ui.nodes.eligibility.disable_note" : "ui.nodes.eligibility.enable_note"))
                SheetNote(text: self.tr("ui.nodes.eligibility.reload_note"), tint: self.nativeWarning,
                          symbol: "exclamationmark.triangle")
                if self.context.isSubscription {
                    SheetNote(text: self.tr("ui.nodes.eligibility.subscription_note"))
                }
                if let error {
                    SheetNote(text: error, tint: self.nativeCritical, symbol: "exclamationmark.triangle")
                }
            }
        } footer: {
            HStack {
                Spacer()
                Button(self.tr("ui.action.cancel")) { self.dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(self.saving)
                if self.saving { ProgressView().controlSize(.small) }
                Button(self.tr("ui.nodes.eligibility.apply")) { self.apply() }
                    .appBorderedButtonStyle(prominent: true)
                    .disabled(self.saving)
            }
        }
        .interactiveDismissDisabled(self.saving)
    }

    private func apply() {
        guard !self.saving else { return }
        self.saving = true
        self.error = nil
        Task {
            defer { self.saving = false }
            do {
                try await self.appViewModel.applyProxyGroupNodeEdit(self.context)
                self.dismiss()
            } catch {
                self.error = self.appViewModel.proxyProviderErrorText(error)
            }
        }
    }
}
