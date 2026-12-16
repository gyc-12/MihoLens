import AppKit
import SwiftUI

@MainActor
enum ScrollIndicatorPolicy {
    static func suppressRecursively(in rootView: NSView?) {
        guard let rootView else { return }

        for scrollView in self.allScrollViews(in: rootView) {
            self.suppress(for: scrollView)
        }
    }

    private static func allScrollViews(in rootView: NSView) -> [NSScrollView] {
        var stack: [NSView] = [rootView]
        var scrollViews: [NSScrollView] = []

        while let view = stack.popLast() {
            if let scrollView = view as? NSScrollView {
                scrollViews.append(scrollView)
            }
            stack.append(contentsOf: view.subviews)
        }

        return scrollViews
    }

    static func suppress(for scrollView: NSScrollView) {
        if scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = false }
        if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
        if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
        if let scroller = scrollView.verticalScroller, !scroller.isHidden { scroller.isHidden = true }
        if let scroller = scrollView.horizontalScroller, !scroller.isHidden { scroller.isHidden = true }
    }
}

/// Keep the AppKit fallback local to each SwiftUI scroll view, including one
/// recreated after changing tabs. It never searches the rest of the panel.
struct PanelScrollIndicatorGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) { view.scheduleSuppression() }

    final class Marker: NSView {
        private var scheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleSuppression()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            scheduleSuppression()
        }

        func scheduleSuppression() {
            guard window != nil, !scheduled else { return }
            scheduled = true
            // SwiftUI can configure the scrollers while attaching its document view.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard self.window != nil, let scroll = self.enclosingScrollView else { return }
                ScrollIndicatorPolicy.suppress(for: scroll)
            }
        }
    }
}
