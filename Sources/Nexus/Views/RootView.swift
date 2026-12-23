import AppKit
import SwiftUI

/// Top-level layout: sidebar · chat · one inspector panel (Files/Comms/
/// Terminals/Usage/Metrics/Scheduled — single-slot, see `SidePanel`), each
/// boundary a draggable divider so either side can grow past the other.
struct RootView: View {
    @EnvironmentObject private var appState: AppState

    @AppStorage("sidebarWidth") private var storedSidebarWidth: Double = 268
    @AppStorage("panelWidth") private var storedPanelWidth: Double = 380
    @State private var sidebarWidth: CGFloat = 268
    @State private var panelWidth: CGFloat = 380
    @AppStorage("didOfferTools") private var didOfferTools = false
    @State private var isOfferingTools = false
    @State private var sidebarDragStart: CGFloat?
    @State private var panelDragStart: CGFloat?

    private let sidebarMin: CGFloat = 200
    private let sidebarMax: CGFloat = 520
    private let panelMin: CGFloat = 260
    /// The chat pane never shrinks below this, however wide the panel gets.
    private let detailMin: CGFloat = 340

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: sidebarWidth)

                divider(value: $sidebarWidth, dragStart: $sidebarDragStart, stored: $storedSidebarWidth,
                        min: sidebarMin, max: sidebarMax)

                DetailView()
                    .frame(maxWidth: .infinity)

                if let panel = appState.activePanel, isAvailable(panel) {
                    let maxPanel = panelMax(totalWidth: geo.size.width)
                    divider(value: $panelWidth, dragStart: $panelDragStart, stored: $storedPanelWidth,
                            min: panelMin, max: maxPanel, invert: true)
                    panelView(panel)
                        .frame(width: min(panelWidth, maxPanel))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $appState.isShowingImprover) {
            PromptImproverView().environmentObject(appState)
        }
        .sheet(isPresented: $isOfferingTools) {
            ToolsWelcomeView().environmentObject(appState)
        }
        .overlay(ModalHost())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .animation(.easeInOut(duration: 0.18), value: appState.activePanel)
        .onAppear {
            sidebarWidth = CGFloat(min(max(storedSidebarWidth, sidebarMin), sidebarMax))
            panelWidth = CGFloat(max(storedPanelWidth, panelMin))
            if !didOfferTools {
                didOfferTools = true
                isOfferingTools = true
            }
        }
    }

    private func isAvailable(_ panel: SidePanel) -> Bool {
        panel.needsProject ? appState.selectedProject != nil : true
    }

    /// Leaves the chat pane at least `detailMin` wide, however far the panel
    /// divider is dragged.
    private func panelMax(totalWidth: CGFloat) -> CGFloat {
        max(panelMin, totalWidth - sidebarWidth - detailMin)
    }

    @ViewBuilder
    private func panelView(_ panel: SidePanel) -> some View {
        switch panel {
        case .files:
            if let project = appState.selectedProject { FilesPanel(project: project) }
        case .terminals:
            if let project = appState.selectedProject { TerminalsPanel(project: project) }
        }
    }

    /// A 1px divider with a wider invisible hit area for dragging. `invert`
    /// flips the drag direction for a divider whose pane sits to its LEFT
    /// (the panel divider — dragging left should widen the panel) versus one
    /// whose pane sits to its right (the sidebar divider).
    private func divider(
        value: Binding<CGFloat>, dragStart: Binding<CGFloat?>, stored: Binding<Double>,
        min minWidth: CGFloat, max maxWidth: CGFloat, invert: Bool = false
    ) -> some View {
        Rectangle()
            .fill(Theme.stroke)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 10)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture()
                            .onChanged { drag in
                                if dragStart.wrappedValue == nil { dragStart.wrappedValue = value.wrappedValue }
                                let base = dragStart.wrappedValue ?? value.wrappedValue
                                let delta = invert ? -drag.translation.width : drag.translation.width
                                value.wrappedValue = min(max(base + delta, minWidth), maxWidth)
                            }
                            .onEnded { _ in
                                dragStart.wrappedValue = nil
                                stored.wrappedValue = Double(value.wrappedValue)
                            }
                    )
            )
    }
}
