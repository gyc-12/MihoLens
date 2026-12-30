import SwiftUI

private typealias Layout = MenuBarLayoutTokens

enum SettingsScope: CaseIterable {
    case core, app

    var titleKey: String {
        self == .core ? "ui.section.core_settings" : "ui.section.app_settings"
    }

    var product: String { self == .core ? "mihomo" : "MihoLens" }

    func hintKey(isRemote: Bool) -> String {
        switch self {
        case .core: isRemote ? "ui.settings.scope.remote" : "ui.settings.scope.local"
        case .app: "ui.settings.scope.app"
        }
    }
}

struct SettingsScopeHeader: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var scope: SettingsScope
    @State private var hovered: SettingsScope?

    private func tint(for scope: SettingsScope) -> Color {
        switch scope {
        case .core: self.appViewModel.isRemoteTarget ? self.nativePurple : self.nativePositive
        case .app: self.nativeInfo
        }
    }

    private var targetLabel: String {
        if self.scope == .app { return self.tr("ui.settings.scope.this_mac") }
        switch self.appViewModel.remoteMachineStore.activeTarget {
        case .local: return self.tr("ui.settings.scope.yaml")
        case let .remote(machine): return machine.name
        }
    }

    var body: some View {
        VStack(spacing: Layout.space6) {
            HStack(spacing: Layout.space2) {
                ForEach(SettingsScope.allCases, id: \.self) { item in
                    self.segment(item)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(self.colorScheme == .dark ? 0.06 : 0.04),
                        in: RoundedRectangle(cornerRadius: Layout.cardCornerRadius, style: .continuous))

            let tint = self.tint(for: self.scope)
            HStack(spacing: Layout.space6) {
                Text(self.targetLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.app(size: Layout.FontSize.caption, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, Layout.space6)
                    .padding(.vertical, Layout.space2)
                    .background(tint.opacity(0.10), in: Capsule())
                    .frame(maxWidth: 96, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(self.targetLabel)
                Text(self.tr(self.scope.hintKey(isRemote: self.appViewModel.isRemoteTarget)))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.app(size: Layout.FontSize.caption, weight: .medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Layout.space10)
            .padding(.vertical, Layout.space6)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func segment(_ item: SettingsScope) -> some View {
        let selected = self.scope == item
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            self.scope = item
        } label: {
            HStack(spacing: Layout.space6) {
                Text(self.tr(item.titleKey))
                    .font(.app(size: Layout.FontSize.callout, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? self.nativePrimaryLabel : self.nativeSecondaryLabel)
                SemanticTag(text: item.product, tint: selected ? self.tint(for: item) : self.nativeSecondaryLabel)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background {
                if selected {
                    shape.fill(self.colorScheme == .dark ? Color.white.opacity(0.12) : Color.white)
                        .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                } else if self.hovered == item {
                    shape.fill(Color.primary.opacity(0.04))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside {
                self.hovered = item
            } else if self.hovered == item {
                self.hovered = nil
            }
        }
    }
}
