import AppKit
import SwiftUI

/// Scroll positions belong to a panel instance, not user defaults. Updating this quiet
/// reference from the clip view avoids invalidating SwiftUI on every trackpad frame.
@MainActor
final class PanelScrollOffset {
    var y: CGFloat = 0
    var didPositionInitialSelection = false
}

/// A marker inside a vertical ScrollView. On macOS 13 the SwiftUI ScrollViewReader
/// cannot restore a pixel offset when switching back to a tab or clearing a filter.
struct PanelScrollCheckpoint: NSViewRepresentable {
    let position: PanelScrollOffset
    var initialCenterFraction: CGFloat?
    var onReady: (() -> Void)?

    static func initialScrollY(centerFraction: CGFloat, documentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let limit = max(0, documentHeight - viewportHeight)
        guard limit > 0, viewportHeight > 0 else { return 0 }
        let clampedFraction = min(max(centerFraction, 0), 1)
        return min(max(clampedFraction * documentHeight - viewportHeight / 2, 0), limit)
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.initialCenterFraction = initialCenterFraction
        view.onReady = onReady
        view.position = position
        view.refreshAfterUpdate()
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        view.stopObserving()
        view.initialCenterFraction = nil
        view.onReady = nil
        view.position = nil
    }

    final class Marker: NSView {
        var initialCenterFraction: CGFloat?
        var onReady: (() -> Void)?
        private weak var scroll: NSScrollView?
        private weak var observedDocument: NSView?
        private var waitingForScrollableContent = false
        private var attachScheduled = false
        var position: PanelScrollOffset? {
            didSet {
                if oldValue !== position { reconnect() }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reconnect()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if scroll !== enclosingScrollView { reconnect() }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            if scroll == nil {
                scheduleAttachIfNeeded()
            } else if waitingForScrollableContent {
                rowsDidLoad()
            }
        }

        func refreshAfterUpdate() {
            if scroll == nil {
                scheduleAttachIfNeeded()
            } else if waitingForScrollableContent {
                rowsDidLoad()
            }
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: scroll?.contentView)
            stopObservingFrames()
        }

        private func stopObservingFrames() {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: observedDocument)
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: scroll?.contentView)
            observedDocument = nil
            waitingForScrollableContent = false
        }

        private func reconnect() {
            stopObserving()
            scroll = nil
            scheduleAttachIfNeeded()
        }

        private func scheduleAttachIfNeeded() {
            guard scroll == nil, window != nil, position != nil, !attachScheduled else { return }
            attachScheduled = true
            // Wait for SwiftUI to finish attaching and measuring the new document.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.attachScheduled = false
                self.attach()
            }
        }

        private func attach() {
            guard window != nil, scroll == nil, let position, let parent = enclosingScrollView else { return }
            scroll = parent
            let needsSavedRestore = position.y > 0
            let hasInitialTarget = initialCenterFraction != nil || onReady != nil
            let needsInitialTarget = !position.didPositionInitialSelection && hasInitialTarget
            if needsInitialTarget { parent.layoutSubtreeIfNeeded() }
            let viewportHeight = parent.contentSize.height
            let documentHeight = parent.documentView?.frame.height ?? 0
            // Connections/rules build their rows after onAppear; lazy node lists can also
            // mount before their clip view or document reaches its scrollable height.
            let shouldWaitForLayout = needsSavedRestore || needsInitialTarget
            if shouldWaitForLayout, viewportHeight <= 0 || documentHeight <= viewportHeight {
                observeLayoutUntilScrollable(parent: parent, observeBoundsNow: !needsSavedRestore)
                return
            }
            restoreAndObserve()
        }

        private func observeLayoutUntilScrollable(parent: NSScrollView, observeBoundsNow: Bool) {
            waitingForScrollableContent = true
            let clip = parent.contentView
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: clip)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(rowsDidLoad),
                name: NSView.frameDidChangeNotification,
                object: clip)
            observeDocumentFrameIfNeeded(parent.documentView)
            if observeBoundsNow {
                observeBounds(on: clip)
            }
        }

        private func observeDocumentFrameIfNeeded(_ document: NSView?) {
            guard let document, document !== observedDocument else { return }
            if let previous = observedDocument {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.frameDidChangeNotification,
                    object: previous)
            }
            observedDocument = document
            document.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(rowsDidLoad),
                name: NSView.frameDidChangeNotification,
                object: document)
        }

        private func observeBounds(on clip: NSClipView) {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: clip)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(recordPosition),
                name: NSView.boundsDidChangeNotification,
                object: clip)
        }

        @objc private func rowsDidLoad() {
            guard waitingForScrollableContent, let scroll else { return }
            observeDocumentFrameIfNeeded(scroll.documentView)
            guard let document = scroll.documentView,
                  scroll.contentSize.height > 0,
                  document.frame.height > scroll.contentSize.height
            else { return }
            stopObservingFrames()
            DispatchQueue.main.async { [weak self] in self?.restoreAndObserve() }
        }

        private func restoreAndObserve() {
            guard let parent = scroll, let position, window != nil else { return }
            let clip = parent.contentView
            let viewportHeight = parent.contentSize.height
            let documentHeight = parent.documentView?.frame.height ?? 0
            let shouldRunInitialPositioning = !position.didPositionInitialSelection && position.y == 0
            if position.y > 0 {
                let limit = max(0, documentHeight - viewportHeight)
                clip.scroll(to: NSPoint(x: 0, y: min(position.y, limit)))
                parent.reflectScrolledClipView(clip)
                position.didPositionInitialSelection = true
            } else if shouldRunInitialPositioning {
                position.didPositionInitialSelection = true
                if let fraction = initialCenterFraction {
                    let targetY = PanelScrollCheckpoint.initialScrollY(
                        centerFraction: fraction,
                        documentHeight: documentHeight,
                        viewportHeight: viewportHeight)
                    if targetY > 0 {
                        clip.scroll(to: NSPoint(x: 0, y: targetY))
                        parent.reflectScrolledClipView(clip)
                        parent.layoutSubtreeIfNeeded()
                    }
                }
            }
            observeBounds(on: clip)
            recordPosition()
            let ready = shouldRunInitialPositioning ? onReady : nil
            onReady = nil
            ready?()
        }

        @objc private func recordPosition() {
            guard let scroll, let document = scroll.documentView, document.window != nil,
                  scroll.contentSize.height > 0, document.frame.height > 0 else { return }
            let limit = max(0, document.frame.height - scroll.contentSize.height)
            let clamped = min(max(scroll.documentVisibleRect.minY, 0), limit)
            position?.y = clamped
            if clamped > 1 {
                position?.didPositionInitialSelection = true
                if waitingForScrollableContent {
                    stopObservingFrames()
                }
            }
        }
    }
}
