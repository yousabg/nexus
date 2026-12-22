import SwiftUI
import SwiftTerm

/// Hosts a SwiftTerm terminal fed by the streamed bytes from the Mac, and sends
/// typed input back over the WebSocket.
struct TerminalScreen: View {
    @EnvironmentObject private var client: NexusClient
    let session: RemoteSession

    var body: some View {
        TerminalContainer(session: session, client: client)
            .ignoresSafeArea(.container, edges: .bottom)
            .background(Theme.background)
    }
}

private struct TerminalContainer: UIViewRepresentable {
    let session: RemoteSession
    let client: NexusClient

    func makeCoordinator() -> Coordinator { Coordinator(session: session, client: client) }

    func makeUIView(context: Context) -> TerminalView {
        let terminal = TerminalView(frame: .zero)
        terminal.terminalDelegate = context.coordinator
        terminal.nativeBackgroundColor = Theme.terminalBackground
        terminal.nativeForegroundColor = Theme.terminalForeground
        if let font = UIFont(name: "Menlo", size: 12) { terminal.font = font }
        context.coordinator.terminal = terminal

        // Remove SwiftTerm's default extra-keys accessory bar for a clean screen.
        terminal.inputAccessoryView = nil

        // Two-finger drag scrolls the remote app (Claude/Codex run full-screen and
        // scroll on wheel events, which we forward to the Mac). One-finger stays
        // free for tapping/selection.
        let scrollPan = UIPanGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleScrollPan(_:)))
        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        terminal.addGestureRecognizer(scrollPan)

        // Feed streamed output for this session into the terminal.
        client.onOutput = { [weak terminal] id, data in
            guard id == session.id, let terminal else { return }
            terminal.feed(byteArray: [UInt8](data)[...])
        }
        client.attach(session.id)

        DispatchQueue.main.async { terminal.becomeFirstResponder() }
        return terminal
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {}

    static func dismantleUIView(_ uiView: TerminalView, coordinator: Coordinator) {
        MainActor.assumeIsolated {
            coordinator.client.detach(coordinator.session.id)
            coordinator.client.onOutput = nil
        }
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        let session: RemoteSession
        let client: NexusClient
        weak var terminal: TerminalView?

        init(session: RemoteSession, client: NexusClient) {
            self.session = session
            self.client = client
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Data(data)
            MainActor.assumeIsolated { client.sendInput(session.id, bytes) }
        }

        // MARK: Two-finger scroll → wheel events to the remote app

        private var scrollAccum: CGFloat = 0
        /// Points of finger travel per emitted scroll notch (higher = calmer).
        private let pointsPerNotch: CGFloat = 22

        @objc func handleScrollPan(_ g: UIPanGestureRecognizer) {
            guard let view = terminal else { return }
            switch g.state {
            case .changed:
                scrollAccum += g.translation(in: view).y
                g.setTranslation(.zero, in: view)   // make each callback incremental
                var emitted = 0
                while abs(scrollAccum) >= pointsPerNotch && emitted < 4 {
                    let up = scrollAccum > 0        // fingers down → reveal earlier → wheel up
                    sendWheel(up: up)
                    scrollAccum -= up ? pointsPerNotch : -pointsPerNotch
                    emitted += 1
                }
            case .ended, .cancelled, .failed:
                scrollAccum = 0
            default:
                break
            }
        }

        /// SGR mouse wheel sequence (button 64 = up, 65 = down). Claude/Codex
        /// enable SGR mouse mode, so this is what they scroll on.
        private func sendWheel(up: Bool) {
            let seq = up ? "\u{1b}[<64;1;1M" : "\u{1b}[<65;1;1M"
            let bytes = Data(seq.utf8)
            MainActor.assumeIsolated { client.sendInput(session.id, bytes) }
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
