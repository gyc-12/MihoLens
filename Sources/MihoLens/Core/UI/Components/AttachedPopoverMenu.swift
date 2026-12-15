import AppKit
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

struct AttachedPopoverMenu<Label: View, Content: View>: View {
    let width: CGFloat?
    let maxHeight: CGFloat?
    let expandAnchor: Bool
    let opensOnHover: Bool
    let allowsKeyFocus: Bool
    let embedsScrollView: Bool
    let onWillPresent: (() -> Void)?
    let onVisibilityChanged: ((Bool) -> Void)?
    let onPlacementChanged: ((AttachedPopoverPlacementInfo) -> Void)?
    let onCancel: (() -> Bool)?
    let label: (_ isHovered: Bool) -> Label
    let content: (_ dismiss: @escaping () -> Void) -> Content

    @State private var isAnchorHovered = false
    @State private var isPopoverRequested = false
    @State private var suppressAutoOpen = false
    @State private var shouldBuildPopoverContent = false
    @State private var popoverOpenTask: Task<Void, Never>?

    init(
        width: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        expandAnchor: Bool = true,
        opensOnHover: Bool = true,
        allowsKeyFocus: Bool = false,
        embedsScrollView: Bool = true,
        onWillPresent: (() -> Void)? = nil,
        onVisibilityChanged: ((Bool) -> Void)? = nil,
        onPlacementChanged: ((AttachedPopoverPlacementInfo) -> Void)? = nil,
        onCancel: (() -> Bool)? = nil,
        @ViewBuilder label: @escaping (_ isHovered: Bool) -> Label,
        @ViewBuilder content: @escaping (_ dismiss: @escaping () -> Void) -> Content)
    {
        self.width = width
        self.maxHeight = maxHeight
        self.expandAnchor = expandAnchor
        self.opensOnHover = opensOnHover
        self.allowsKeyFocus = allowsKeyFocus
        self.embedsScrollView = embedsScrollView
        self.onWillPresent = onWillPresent
        self.onVisibilityChanged = onVisibilityChanged
        self.onPlacementChanged = onPlacementChanged
        self.onCancel = onCancel
        self.label = label
        self.content = content
    }

    var body: some View {
        Button(action: self.activateAnchor) {
            self.anchorLabel
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            self.isAnchorHovered = hovering
            guard self.opensOnHover else { return }

            if hovering, !self.suppressAutoOpen {
                if self.shouldBuildPopoverContent {
                    self.isPopoverRequested = true
                } else {
                    self.popoverOpenTask?.cancel()
                    self.popoverOpenTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        if !Task.isCancelled, self.isAnchorHovered, !self.suppressAutoOpen {
                            self.requestOpen()
                        }
                    }
                }
            } else {
                self.popoverOpenTask?.cancel()
                self.popoverOpenTask = nil
                self.isPopoverRequested = false
            }
            if !hovering {
                self.suppressAutoOpen = false
            }
        }
        .onDisappear {
            self.popoverOpenTask?.cancel()
            self.popoverOpenTask = nil
        }
        .background(
            SideAttachedPopoverHost(
                anchorHovered: self.$isAnchorHovered,
                popoverRequested: self.$isPopoverRequested,
                suppressAutoOpen: self.$suppressAutoOpen,
                width: self.width,
                maxHeight: self.maxHeight,
                opensOnHover: self.opensOnHover,
                allowsKeyFocus: self.allowsKeyFocus,
                onVisibilityChanged: { visible in
                    self.shouldBuildPopoverContent = visible
                    self.onVisibilityChanged?(visible)
                },
                onPlacementChanged: self.onPlacementChanged,
                onCancel: self.onCancel,
                content: self.popoverContent))
    }

    var anchorLabel: some View {
        Group {
            if self.expandAnchor {
                self.label(self.isAnchorHovered)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                self.label(self.isAnchorHovered)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    var popoverContent: some View {
        if self.shouldBuildPopoverContent {
            AttachedPopoverSurface(
                width: self.width,
                maxHeight: self.maxHeight,
                embedsScrollView: self.embedsScrollView)
            {
                self.content {
                    self.dismissPopover()
                }
            }
        }
    }

    private func requestOpen() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        self.onWillPresent?()
        self.shouldBuildPopoverContent = true
        self.isPopoverRequested = true
    }

    private func activateAnchor() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        if !self.opensOnHover, self.shouldBuildPopoverContent {
            self.dismissPopover()
            return
        }
        self.suppressAutoOpen = false
        self.requestOpen()
        if self.opensOnHover {
            self.isAnchorHovered = true
        }
    }

    private func dismissPopover() {
        self.popoverOpenTask?.cancel()
        self.popoverOpenTask = nil
        self.shouldBuildPopoverContent = false
        self.isPopoverRequested = false
        self.suppressAutoOpen = self.opensOnHover
        self.isAnchorHovered = false
    }
}

struct AttachedPopoverSurface<Content: View>: View {
    let width: CGFloat?
    let maxHeight: CGFloat?
    var embedsScrollView: Bool = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if self.embedsScrollView {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0, content: self.content)
                }
                .scrollIndicators(.hidden)
            } else {
                VStack(alignment: .leading, spacing: 0, content: self.content)
            }
        }
        .padding(T.space8)
        // AppKit treats these dimensions as the outer panel bounds, including padding.
        .frame(width: self.width, alignment: .leading)
        .frame(maxHeight: self.maxHeight)
        .background {
            AppMaterialSurface(
                cornerRadius: T.panelCornerRadius,
                fallbackStyle: .material(.regularMaterial),
                stroke: self.nativeSeparator.opacity(0.46),
                lineWidth: T.stroke)
        }
        .shadow(
            color: self.nativeShadow.opacity(T.Shadow.standard.opacity),
            radius: T.Shadow.standard.radius,
            x: T.Shadow.standard.x,
            y: T.Shadow.standard.y)
    }
}

struct AttachedPopoverMenuItem: View {
    enum SelectionIndicatorPlacement {
        case leading
        case trailing
    }

    let title: String
    var subtitle: String?
    var leadingSymbol: String?
    var leadingTint: Color = .secondary
    var trailingStatusText: String?
    var trailingStatusTextColor: Color?
    var showLeadingDot: Bool = false
    var selected: Bool = false
    var selectionIndicatorPlacement: SelectionIndicatorPlacement = .leading
    var destructive: Bool = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button {
            self.action()
        } label: {
            HStack(spacing: T.space6) {
                if self.showLeadingDot {
                    Circle()
                        .fill(self.leadingTint)
                        .frame(width: 8, height: 8)
                        .frame(width: 12, alignment: .center)
                } else if let leadingSymbol {
                    Image(systemName: leadingSymbol)
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .foregroundStyle(self.leadingTint)
                        .frame(width: 12, alignment: .center)
                } else if self.selectionIndicatorPlacement == .leading {
                    Image(systemName: "checkmark")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .opacity(self.selected ? 1 : 0)
                        .frame(width: 12, alignment: .center)
                } else {
                    Color.clear
                        .frame(width: 12, height: 12)
                }
                VStack(alignment: .leading, spacing: T.space1) {
                    Text(self.title)
                        .font(.app(size: T.FontSize.body, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.app(size: T.FontSize.caption, weight: .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(self.isHovered ? self.nativeSelectedMenuText
                                .opacity(0.9) : self.nativeSecondaryLabel)
                    }
                }
                Spacer(minLength: 0)
                if let trailingStatusText = self.trailingStatusText?.trimmedNonEmpty {
                    Text(trailingStatusText)
                        .font(.app(size: T.FontSize.caption, weight: .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(self.trailingStatusForeground)
                }
                if self.selected, self.selectionIndicatorPlacement == .trailing {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.app(size: T.FontSize.caption, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(self.trailingSelectionForeground)
                }
            }
            .foregroundStyle(self.itemForeground)
            .padding(.horizontal, T.space6)
            .padding(.vertical, T.space2)
            .background(
                RoundedRectangle(cornerRadius: T.cornerRadius, style: .continuous)
                    .fill(self.itemBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .onHover { self.isHovered = $0 }
    }

    private var itemForeground: Color {
        if self.isHovered {
            return self.nativeSelectedMenuText
        }
        return self.destructive ? .red : self.nativePrimaryLabel
    }

    private var itemBackground: Color {
        self.isHovered ? self.nativeHoverFill : .clear
    }

    private var trailingSelectionForeground: Color {
        if self.isHovered {
            return self.nativeSelectedMenuText
        }
        return self.nativeAccent
    }

    private var trailingStatusForeground: Color {
        if self.isHovered {
            return self.nativeSelectedMenuText.opacity(0.96)
        }
        return self.trailingStatusTextColor ?? self.nativeSecondaryLabel
    }
}

struct AttachedPopoverMenuDivider: View {
    var body: some View {
        Divider()
            .padding(.vertical, T.space2)
    }
}

@MainActor
private protocol SideAttachedPopoverManaging: AnyObject {
    func deactivateAndClose()
}

@MainActor
enum SideAttachedPopoverRegistry {
    fileprivate static var activeCoordinator: (any SideAttachedPopoverManaging)?

    static var hasActivePopover: Bool {
        self.activeCoordinator != nil
    }

    static func closeActivePopover() {
        self.activeCoordinator?.deactivateAndClose()
    }
}

@MainActor
private struct SideAttachedPopoverHost<Content: View>: NSViewRepresentable {
    @Binding var anchorHovered: Bool
    @Binding var popoverRequested: Bool
    @Binding var suppressAutoOpen: Bool
    let width: CGFloat?
    let maxHeight: CGFloat?
    let opensOnHover: Bool
    let allowsKeyFocus: Bool
    let onVisibilityChanged: ((Bool) -> Void)?
    let onPlacementChanged: ((AttachedPopoverPlacementInfo) -> Void)?
    let onCancel: (() -> Bool)?
    let content: Content

    func makeCoordinator() -> Coordinator {
        Coordinator(
            anchorHovered: self.$anchorHovered,
            popoverRequested: self.$popoverRequested,
            suppressAutoOpen: self.$suppressAutoOpen,
            opensOnHover: self.opensOnHover,
            allowsKeyFocus: self.allowsKeyFocus,
            onVisibilityChanged: self.onVisibilityChanged,
            onPlacementChanged: self.onPlacementChanged,
            onCancel: self.onCancel,
            content: self.content)
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.anchorHovered = self.$anchorHovered
        context.coordinator.popoverRequested = self.$popoverRequested
        context.coordinator.suppressAutoOpen = self.$suppressAutoOpen
        context.coordinator.width = self.width
        context.coordinator.maxHeight = self.maxHeight
        context.coordinator.opensOnHover = self.opensOnHover
        context.coordinator.panel.allowsKeyFocus = self.allowsKeyFocus
        context.coordinator.onVisibilityChanged = self.onVisibilityChanged
        context.coordinator.onPlacementChanged = self.onPlacementChanged
        context.coordinator.onCancel = self.onCancel
        context.coordinator.hostingController.rootView = self.content
        context.coordinator.sync(anchorView: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.closeNow()
    }

    @MainActor
    final class Coordinator: NSObject, SideAttachedPopoverManaging {
        var anchorHovered: Binding<Bool>
        var popoverRequested: Binding<Bool>
        var suppressAutoOpen: Binding<Bool>
        var width: CGFloat?
        var maxHeight: CGFloat?
        var opensOnHover: Bool
        var onVisibilityChanged: ((Bool) -> Void)?
        var onPlacementChanged: ((AttachedPopoverPlacementInfo) -> Void)?
        var onCancel: (() -> Bool)?

        let panel: SideAttachedMenuPanel
        let hostingController: NSHostingController<Content>

        private weak var anchorView: NSView?
        private weak var hostWindow: NSWindow?
        private var panelTrackingArea: NSTrackingArea?
        private var panelHovering = false
        private var localMouseMonitor: Any?
        private var closeWorkItem: DispatchWorkItem?
        private var attachmentSide: PanelAttachmentSide = .right
        private let bridgeVerticalPadding: CGFloat = 14
        private let edgeOverlap: CGFloat = 1
        private let closeDebounce: TimeInterval = 0.10
        private var reportedVisible = false
        private var reportedPlacement: AttachedPopoverPlacementInfo?

        init(
            anchorHovered: Binding<Bool>,
            popoverRequested: Binding<Bool>,
            suppressAutoOpen: Binding<Bool>,
            opensOnHover: Bool,
            allowsKeyFocus: Bool,
            onVisibilityChanged: ((Bool) -> Void)?,
            onPlacementChanged: ((AttachedPopoverPlacementInfo) -> Void)?,
            onCancel: (() -> Bool)?,
            content: Content)
        {
            self.anchorHovered = anchorHovered
            self.popoverRequested = popoverRequested
            self.suppressAutoOpen = suppressAutoOpen
            self.opensOnHover = opensOnHover
            self.onVisibilityChanged = onVisibilityChanged
            self.onPlacementChanged = onPlacementChanged
            self.onCancel = onCancel
            // 注意：这里的 Content 是一个新的 SwiftUI 根视图，不会继承调用方的环境
            // （@EnvironmentObject / 自定义 EnvironmentValues 均不可见）。popover 内容里
            // 如果用到这些，需要在使用处自行 .environmentObject(_:)/.environment(_:_:) 注入。
            self.hostingController = NSHostingController(rootView: content)
            self.panel = SideAttachedMenuPanel(
                contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: true)
            self.panel.allowsKeyFocus = allowsKeyFocus

            super.init()

            self.panel.isReleasedWhenClosed = false
            self.panel.isOpaque = false
            self.panel.backgroundColor = .clear
            self.panel.hasShadow = true
            self.panel.becomesKeyOnlyIfNeeded = true
            self.panel.hidesOnDeactivate = true
            self.panel.level = .statusBar
            self.panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
            self.panel.contentViewController = self.hostingController
            self.panel.acceptsMouseMovedEvents = true
            self.panel.onCancelOperation = { [weak self] in
                guard let self else { return }
                if self.onCancel?() == true {
                    return
                }
                self.deactivateAndClose()
            }

            self.installTrackingAreaIfNeeded()
        }

        func sync(anchorView: NSView) {
            self.anchorView = anchorView
            self.hostWindow = anchorView.window
            self.installTrackingAreaIfNeeded()

            let shouldShow = self.popoverRequested.wrappedValue && !self.suppressAutoOpen.wrappedValue
            if shouldShow {
                self.cancelPendingClose()
                self.showOrUpdate()
                return
            }

            if self.suppressAutoOpen.wrappedValue || !self.opensOnHover {
                self.closeNow()
            } else {
                self.evaluateAndCloseIfNeeded()
            }
        }

        private func showOrUpdate() {
            guard
                let anchorView,
                let hostWindow,
                hostWindow.isVisible
            else { return }

            self.panel.appearance = hostWindow.effectiveAppearance
            self.hostingController.view.appearance = hostWindow.effectiveAppearance

            let fitting = self.hostingController.view.fittingSize
            guard let anchorContext = PanelAnchorContext.resolve(for: anchorView) else { return }
            let lockedSide: PanelAttachmentSide? = self.panel.isVisible ? self.attachmentSide : nil
            guard let placement = anchorContext.sideAttachedPlacement(
                contentSize: fitting,
                preferredWidth: self.width,
                maximumHeight: self.maxHeight,
                screenPadding: 6,
                edgeOverlap: self.edgeOverlap,
                preferredSide: lockedSide)
            else {
                return
            }

            if let attachmentSide = placement.attachmentSide {
                self.attachmentSide = attachmentSide
            }
            self.reportPlacement(AttachedPopoverPlacementInfo(
                attachmentSide: self.attachmentSide,
                sideAvailableWidth: placement.sideAvailableWidth ?? placement.frame.width,
                resolvedWidth: placement.frame.width))

            self.panel.setFrame(placement.frame, display: true)
            self.ensureExclusiveVisibility()

            if !self.panel.isVisible {
                self.panel.orderFront(nil)
            }
            ScrollIndicatorPolicy.suppressRecursively(in: self.panel.contentView)
            self.reportVisibility(true)
            self.startLocalMouseMonitorIfNeeded()
        }

        private var shouldKeepOpenForActiveInteraction: Bool {
            self.panelHovering
                || NativeContextMenuView.isTrackingContextMenu
                || (self.panel.isKeyWindow && self.panel.firstResponder is NSTextView)
        }

        private func evaluateAndCloseIfNeeded() {
            guard self.opensOnHover else { return }
            guard self.panel.isVisible else {
                self.cancelPendingClose()
                self.stopLocalMouseMonitor()
                return
            }
            if self.shouldKeepOpenForActiveInteraction {
                self.cancelPendingClose()
                return
            }
            let mouse = NSEvent.mouseLocation
            if self.isMouseInActiveArea(mouse) {
                self.cancelPendingClose()
                return
            }
            self.scheduleClose()
        }

        func closeNow() {
            self.cancelPendingClose()
            self.stopLocalMouseMonitor()
            let wasKey = self.panel.isKeyWindow
            if self.panel.isVisible {
                self.panel.orderOut(nil)
            }
            if wasKey {
                self.hostWindow?.makeKey()
            }
            self.panelHovering = false
            self.reportedPlacement = nil
            self.reportVisibility(false)
            if SideAttachedPopoverRegistry.activeCoordinator === self {
                SideAttachedPopoverRegistry.activeCoordinator = nil
            }
        }

        private func reportVisibility(_ visible: Bool) {
            guard self.reportedVisible != visible else { return }
            self.reportedVisible = visible
            guard let onVisibilityChanged else { return }
            DispatchQueue.main.async {
                onVisibilityChanged(visible)
            }
        }

        private func reportPlacement(_ placement: AttachedPopoverPlacementInfo) {
            guard self.reportedPlacement != placement else { return }
            self.reportedPlacement = placement
            guard let onPlacementChanged else { return }
            DispatchQueue.main.async {
                onPlacementChanged(placement)
            }
        }

        private func ensureExclusiveVisibility() {
            if let active = SideAttachedPopoverRegistry.activeCoordinator, active !== self {
                active.deactivateAndClose()
            }
            SideAttachedPopoverRegistry.activeCoordinator = self
        }

        func deactivateAndClose() {
            self.anchorHovered.wrappedValue = false
            self.popoverRequested.wrappedValue = false
            self.closeNow()
        }

        private func scheduleClose() {
            guard self.closeWorkItem == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.closeWorkItem = nil

                guard self.panel.isVisible else { return }
                if self.shouldKeepOpenForActiveInteraction {
                    return
                }

                let mouse = NSEvent.mouseLocation
                if self.isMouseInActiveArea(mouse) {
                    return
                }

                self.closeNow()
            }
            self.closeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + self.closeDebounce, execute: work)
        }

        private func cancelPendingClose() {
            self.closeWorkItem?.cancel()
            self.closeWorkItem = nil
        }

        private func startLocalMouseMonitorIfNeeded() {
            guard self.localMouseMonitor == nil else { return }
            if self.opensOnHover {
                self.localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged])
                { [weak self] event in
                    self?.evaluateAndCloseIfNeeded()
                    return event
                }
            } else {
                self.localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown])
                { [weak self] event in
                    guard let self, self.panel.isVisible, !NativeContextMenuView.isTrackingContextMenu else {
                        return event
                    }
                    let mouse = NSEvent.mouseLocation
                    if let rects = self.activityRects(),
                       !rects.panel.contains(mouse),
                       !rects.trigger.contains(mouse)
                    {
                        self.deactivateAndClose()
                    }
                    return event
                }
            }
        }

        private func stopLocalMouseMonitor() {
            guard let localMouseMonitor else { return }
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }

        private func isMouseInActiveArea(_ point: NSPoint) -> Bool {
            guard let rects = activityRects() else { return false }
            return rects.trigger.contains(point) || rects.panel.contains(point) || rects.bridge.contains(point)
        }

        private func activityRects() -> (trigger: NSRect, panel: NSRect, bridge: NSRect)? {
            guard self.panel.isVisible else { return nil }
            guard let anchorView, let hostWindow else { return nil }

            let triggerRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
            let triggerRect = hostWindow.convertToScreen(triggerRectInWindow)
            let panelRect = self.panel.frame

            let bridgeMinY = min(triggerRect.minY - self.bridgeVerticalPadding, panelRect.minY)
            let bridgeMaxY = max(triggerRect.maxY + self.bridgeVerticalPadding, panelRect.maxY)
            let bridgeHeight = max(0, bridgeMaxY - bridgeMinY)

            let bridgeRect: NSRect
            switch self.attachmentSide {
            case .right:
                let bridgeX = triggerRect.maxX
                let bridgeWidth = max(0, panelRect.minX - triggerRect.maxX)
                bridgeRect = NSRect(x: bridgeX, y: bridgeMinY, width: bridgeWidth, height: bridgeHeight)
            case .left:
                let bridgeX = panelRect.maxX
                let bridgeWidth = max(0, triggerRect.minX - panelRect.maxX)
                bridgeRect = NSRect(x: bridgeX, y: bridgeMinY, width: bridgeWidth, height: bridgeHeight)
            }

            return (triggerRect, panelRect, bridgeRect)
        }

        private func installTrackingAreaIfNeeded() {
            let view = self.hostingController.view
            if let panelTrackingArea {
                view.removeTrackingArea(panelTrackingArea)
            }
            let options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .inVisibleRect]
            let tracking = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
            view.addTrackingArea(tracking)
            panelTrackingArea = tracking
        }

        @objc(mouseEntered:)
        func mouseEntered(_ event: NSEvent) {
            self.panelHovering = true
            self.cancelPendingClose()
        }

        @objc(mouseExited:)
        func mouseExited(_ event: NSEvent) {
            self.panelHovering = false
            self.evaluateAndCloseIfNeeded()
        }
    }
}

@MainActor
private final class SideAttachedMenuPanel: NSPanel {
    var allowsKeyFocus = false
    var onCancelOperation: (() -> Void)?

    override var canBecomeKey: Bool {
        self.allowsKeyFocus
    }

    override var canBecomeMain: Bool {
        false
    }

    override func cancelOperation(_ sender: Any?) {
        self.onCancelOperation?()
    }
}
