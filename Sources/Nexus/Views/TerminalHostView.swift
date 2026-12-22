import AppKit
import SwiftTerm
import SwiftUI

/// Bridges a session's `LocalProcessTerminalView` (AppKit) into SwiftUI.
///
/// The terminal view is owned by the `TerminalSession`, not created here, so we
/// just re-parent it into a container. That's what preserves the running
/// process when the user switches between sessions.
struct TerminalHostView: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard terminal.superview !== container else { return }

        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)

        // Overlay that fixes trackpad scrolling: SwiftTerm's own scrollWheel
        // drops precise (trackpad) deltas, so scrollback doesn't move. This view
        // sits on top, intercepts *only* scroll events (clicks/keys fall through
        // via hitTest), and drives the terminal's scrollback directly.
        let scroller = ScrollForwarder(terminal: terminal)
        scroller.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroller)

        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: container.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroller.topAnchor.constraint(equalTo: container.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scroller.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])

        // Focus the terminal so the user can type immediately.
        DispatchQueue.main.async {
            container.window?.makeFirstResponder(terminal)
        }
    }
}

/// Transparent overlay that reliably fixes trackpad scrolling: it always sits in
/// the hit path (so it definitely receives scroll-wheel events, which SwiftTerm's
/// own `scrollWheel` drops for precise trackpad deltas) and forwards all other
/// mouse events to the terminal below so clicking, focus, and selection still work.
private final class ScrollForwarder: NSView {
    weak var terminal: LocalProcessTerminalView?

    init(terminal: LocalProcessTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    // The overlay owns the hit path for trackpad scrolling. It must also be
    // keyboard-safe: depending on SwiftUI/AppKit focus timing, AppKit can make
    // the overlay the first responder instead of the terminal underneath it.
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func becomeFirstResponder() -> Bool {
        guard let terminal else { return false }
        return window?.makeFirstResponder(terminal) ?? false
    }

    override func keyDown(with event: NSEvent) { terminal?.keyDown(with: event) }
    override func keyUp(with event: NSEvent) { terminal?.keyUp(with: event) }
    override func flagsChanged(with event: NSEvent) { terminal?.flagsChanged(with: event) }

    /// Cap notches emitted per event so a fast flick can't scroll wildly.
    private static let maxNotchesPerEvent = 2
    private var scrollAccum: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        guard let terminal else { return }
        let term = terminal.getTerminal()

        // Figure out how many discrete scroll notches to emit this event.
        let up: Bool
        let notches: Int
        if event.hasPreciseScrollingDeltas {
            // Trackpad: many small deltas per swipe — accumulate and only emit a
            // notch once enough travel builds up, so it isn't hyper-sensitive.
            // The travel threshold is the user's scroll-sensitivity setting.
            let pointsPerNotch = Preferences.scrollPointsPerNotch
            let d = event.scrollingDeltaY
            guard d != 0 else { return }
            if (d > 0) != (scrollAccum > 0) { scrollAccum = 0 }   // direction flip: reset
            scrollAccum += d
            guard abs(scrollAccum) >= pointsPerNotch else { return }
            notches = min(Int(abs(scrollAccum) / pointsPerNotch), Self.maxNotchesPerEvent)
            up = scrollAccum > 0
            scrollAccum -= CGFloat(notches) * pointsPerNotch * (up ? 1 : -1)
        } else {
            // Physical mouse wheel: each event is already one discrete notch.
            let d = event.deltaY
            guard d != 0 else { return }
            up = d > 0
            notches = min(max(1, Int(abs(d))), Self.maxNotchesPerEvent)
        }

        if term.isCurrentBufferAlternate {
            // Full-screen TUIs (Claude, Codex, vim, less) run on the alternate
            // buffer, which has no emulator scrollback. They scroll their own
            // content in response to input, so forward the wheel to the app the
            // same way xterm/iTerm2 do — as mouse-wheel events when the app has
            // mouse reporting on, otherwise as cursor-key presses.
            forwardWheelToApp(term, up: up, ticks: notches)
        } else {
            // Normal buffer (a plain shell): scroll the emulator's scrollback.
            if up { terminal.scrollUp(lines: notches) } else { terminal.scrollDown(lines: notches) }
        }
    }

    /// Sends wheel input to the child process for alternate-screen apps.
    private func forwardWheelToApp(_ term: Terminal, up: Bool, ticks: Int) {
        let steps = max(1, ticks)
        if term.mouseMode != .off {
            // SGR/x10 mouse wheel: button 4 = up, 5 = down (encodeButton adds the
            // 64 wheel bit). Position it mid-viewport so it lands in the app's
            // scroll region.
            let dims = term.getDims()
            let x = max(0, dims.cols / 2)
            let y = max(0, dims.rows / 2)
            let flags = term.encodeButton(button: up ? 4 : 5, release: false, shift: false, meta: false, control: false)
            for _ in 0..<steps { term.sendEvent(buttonFlags: flags, x: x, y: y) }
        } else {
            // Fallback for alt-screen apps without mouse reporting: cursor keys.
            let seq = up ? "\u{1b}[A" : "\u{1b}[B"
            terminal?.send(txt: String(repeating: seq, count: steps))
        }
    }

    // Forward the rest so the terminal keeps working normally.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(terminal)
        terminal?.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) { terminal?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { terminal?.mouseUp(with: event) }
    override func rightMouseDown(with event: NSEvent) { terminal?.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { terminal?.otherMouseDown(with: event) }
}
