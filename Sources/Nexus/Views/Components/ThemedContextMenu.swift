import AppKit
import SwiftUI

/// One entry in a themed right-click menu.
struct ThemedMenuItem: Identifiable {
    let id = UUID()
    let title: String
    var systemImage: String? = nil
    var destructive = false
    var isDivider = false
    var action: () -> Void = {}

    static var divider: ThemedMenuItem { ThemedMenuItem(title: "", isDivider: true) }
}

/// Catches right-clicks while letting left-clicks pass through to the content
/// below (so row selection still works).
private struct RightClickCatcher: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> NSView { CatcherView(onClick) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class CatcherView: NSView {
        let onClick: () -> Void
        init(_ onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only intercept right-clicks; pass everything else through.
            switch NSApp.currentEvent?.type {
            case .rightMouseDown, .rightMouseUp: return super.hitTest(point)
            default: return nil
            }
        }
        override func rightMouseDown(with event: NSEvent) { onClick() }
    }
}

private struct ThemedContextMenu: ViewModifier {
    let items: [ThemedMenuItem]
    @State private var isShowing = false
    @State private var hovered: UUID?

    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { isShowing = true })
            .popover(isPresented: $isShowing, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(items) { item in
                        if item.isDivider {
                            Rectangle().fill(Theme.stroke).frame(height: 1).padding(.vertical, 3)
                        } else {
                            row(item)
                        }
                    }
                }
                .padding(5)
                .frame(minWidth: 170)
                .background(Theme.panelRaised)
            }
    }

    private func row(_ item: ThemedMenuItem) -> some View {
        let color = item.destructive ? Theme.danger : Theme.textPrimary
        return Button {
            isShowing = false
            item.action()
        } label: {
            HStack(spacing: 8) {
                if let icon = item.systemImage {
                    Image(systemName: icon).font(.system(size: 10)).frame(width: 14)
                }
                Text(item.title).font(.system(size: 12, design: .monospaced))
                Spacer(minLength: 12)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(hovered == item.id ? color.opacity(0.14) : .clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
    }
}

extension View {
    /// A fully themed right-click menu (replaces the native `.contextMenu`).
    func themedContextMenu(_ items: [ThemedMenuItem]) -> some View {
        modifier(ThemedContextMenu(items: items))
    }
}
