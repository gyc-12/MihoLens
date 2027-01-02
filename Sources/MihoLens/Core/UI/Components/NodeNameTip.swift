import SwiftUI

private struct NodeNameTip: PreferenceKey {
    struct Request {
        let text: String
        let row: Anchor<CGRect>
        let hovered: Bool
    }

    static var defaultValue: Request? { nil }

    static func reduce(value: inout Request?, nextValue: () -> Request?) {
        guard let next = nextValue() else { return }
        if value == nil || next.hovered { value = next }
    }
}

extension View {
    func nodeNameTip(_ text: String?, hovered: Bool) -> some View {
        self.anchorPreference(key: NodeNameTip.self, value: .bounds) { bounds in
            text.map { NodeNameTip.Request(text: $0, row: bounds, hovered: hovered) }
        }
    }

    // Render outside the scrolling area so a tip can extend over the header of a short list.
    func nodeNameTipOverlay() -> some View {
        self.overlayPreferenceValue(NodeNameTip.self) { request in
            if let request {
                GeometryReader { proxy in
                    let row = proxy[request.row]
                    if row.intersects(CGRect(origin: .zero, size: proxy.size)) {
                        NodeNameBubble(text: request.text, hovered: request.hovered, row: row)
                            .id(request.text)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct NodeNameBubble: View {
    let text: String
    let hovered: Bool
    let row: CGRect
    @State private var ready = false

    var body: some View {
        NodeNameTipLayout(row: self.row) {
            Text(verbatim: self.text)
                .font(.app(size: MenuBarLayoutTokens.FontSize.callout))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
        .opacity(self.ready || !self.hovered ? 1 : 0)
        .task(id: self.hovered) {
            if self.hovered {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            self.ready = true
        }
    }
}

struct NodeNameTipLayout: Layout {
    let row: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func origin(for tip: CGSize, in size: CGSize) -> CGPoint {
        let below = self.row.maxY + 2
        let above = self.row.minY - 2 - tip.height
        let y = below + tip.height <= size.height ? below : above
        return CGPoint(x: max(0, min(self.row.minX + 18, size.width - tip.width)), y: max(0, y))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let tip = subviews.first else { return }
        let offered = ProposedViewSize(width: bounds.width, height: nil)
        let origin = self.origin(for: tip.sizeThatFits(offered), in: bounds.size)
        tip.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: offered)
    }
}
