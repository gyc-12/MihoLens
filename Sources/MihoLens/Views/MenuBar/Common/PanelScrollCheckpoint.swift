import AppKit
import SwiftUI

/// Scroll positions belong to a panel instance, not user defaults. Updating this quiet
/// reference from the clip view avoids invalidating SwiftUI on every trackpad frame.
@MainActor
final class PanelScrollOffset {
    var y: CGFloat = 0
}

/// A marker inside a vertical ScrollView. On macOS 13 the SwiftUI ScrollViewReader
/// cannot restore a pixel offset when switching back to a tab or clearing a filter.
struct PanelScrollCheckpoint: NSViewRepresentable {
    let position: PanelScrollOffset
    var onReady: (() -> Void)?

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.onReady = onReady
        view.position = position
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        view.onReady = nil
        view.position = nil
    }

    final class Marker: NSView {
        var onReady: (() -> Void)?
        private weak var scroll: NSScrollView?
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

        private func reconnect() {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scroll?.contentView)
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: scroll?.documentView)
            scroll = nil
            guard window != nil, position != nil else { return }
            // Wait for SwiftUI to finish attaching and measuring the new document.
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard window != nil, scroll == nil, let position, let parent = enclosingScrollView else { return }
            scroll = parent
            if onReady != nil { parent.layoutSubtreeIfNeeded() }
            // Connections/rules build their rows after onAppear. The temporary empty
            // state must not overwrite the saved offset before those rows arrive.
            if position.y > 0, let document = parent.documentView, document.frame.height <= parent.contentSize.height {
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(rowsDidLoad),
                                                       name: NSView.frameDidChangeNotification, object: document)
                return
            }
            restoreAndObserve()
        }

        @objc private func rowsDidLoad() {
            guard let scroll, let document = scroll.documentView, document.frame.height > scroll.contentSize.height else { return }
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: document)
            DispatchQueue.main.async { [weak self] in self?.restoreAndObserve() }
        }

        private func restoreAndObserve() {
            guard let parent = scroll, let position, window != nil else { return }
            let clip = parent.contentView
            if position.y > 0 {
                let limit = max(0, (parent.documentView?.frame.height ?? 0) - parent.contentSize.height)
                clip.scroll(to: NSPoint(x: 0, y: min(position.y, limit)))
                parent.reflectScrolledClipView(clip)
            }
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(recordPosition),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
            recordPosition()
            let ready = onReady
            onReady = nil
            ready?()
        }

        @objc private func recordPosition() {
            guard let scroll, let document = scroll.documentView, document.window != nil,
                  scroll.contentSize.height > 0, document.frame.height > 0 else { return }
            let limit = max(0, document.frame.height - scroll.contentSize.height)
            position?.y = min(max(scroll.documentVisibleRect.minY, 0), limit)
        }
    }
}
