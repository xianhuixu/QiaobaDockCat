import AppKit
import SwiftUI

struct QuickHubActions {
    var onOpenKimi: () -> Void
    var onOpenQuickNote: () -> Void
    var onOpenAppLauncher: () -> Void
    var onOpenHealthCenter: () -> Void
    var onTogglePomodoro: () -> Void
    var onPetCat: () -> Void
    var onOpenSettings: () -> Void

    init(
        onOpenKimi: @escaping () -> Void = {},
        onOpenQuickNote: @escaping () -> Void = {},
        onOpenAppLauncher: @escaping () -> Void = {},
        onOpenHealthCenter: @escaping () -> Void = {},
        onTogglePomodoro: @escaping () -> Void = {},
        onPetCat: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {}
    ) {
        self.onOpenKimi = onOpenKimi
        self.onOpenQuickNote = onOpenQuickNote
        self.onOpenAppLauncher = onOpenAppLauncher
        self.onOpenHealthCenter = onOpenHealthCenter
        self.onTogglePomodoro = onTogglePomodoro
        self.onPetCat = onPetCat
        self.onOpenSettings = onOpenSettings
    }
}

@MainActor
final class CatQuickHubPanelController: NSObject {
    private let actions: QuickHubActions
    private let healthManager: HealthCenterManager
    private let panelSize = NSSize(width: 454, height: 103)
    private var panel: CatQuickHubPanel?

    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var dismissHandlersInstalled = false

    private var visibilityGeneration = 0
    private var isHiding = false

    init(actions: QuickHubActions, healthManager: HealthCenterManager) {
        self.actions = actions
        self.healthManager = healthManager
        super.init()
    }

    var isVisible: Bool {
        guard let panel else { return false }
        return panel.isVisible && !isHiding
    }

    func show(above catFrame: NSRect) {
        let target = ensurePanel()
        visibilityGeneration &+= 1
        isHiding = false
        target.alphaValue = 1
        position(target, above: catFrame)
        target.makeKeyAndOrderFront(nil)
        target.orderFrontRegardless()
        installDismissHandlers()
    }

    func toggle(above catFrame: NSRect) {
        if isVisible {
            hide()
        } else {
            show(above: catFrame)
        }
    }

    func hide() {
        guard let panel, panel.isVisible, !isHiding else { return }
        removeDismissHandlers()
        isHiding = true
        visibilityGeneration &+= 1
        let generation = visibilityGeneration

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, self.visibilityGeneration == generation else { return }
            self.panel?.orderOut(nil)
            self.panel?.contentViewController = nil
            self.panel = nil
            self.isHiding = false
        }
    }

    private func ensurePanel() -> CatQuickHubPanel {
        if let panel { return panel }

        let newPanel = CatQuickHubPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.title = "乔巴快捷舱"
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.isReleasedWhenClosed = false
        newPanel.isFloatingPanel = true
        newPanel.becomesKeyOnlyIfNeeded = false
        newPanel.hidesOnDeactivate = false
        newPanel.worksWhenModal = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.animationBehavior = .utilityWindow

        let hosting = NSHostingController(
            rootView: CatQuickHubView(
                actions: actions,
                healthManager: healthManager
            ) { [weak self] in
                self?.hide()
            }
        )
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        newPanel.contentViewController = hosting
        newPanel.setContentSize(panelSize)
        newPanel.onDismissRequest = { [weak self] in
            guard let self, self.isVisible else { return }
            self.hide()
        }
        panel = newPanel
        return newPanel
    }

    private func position(_ panel: NSPanel, above catFrame: NSRect) {
        let size = panel.frame.size
        let anchorPoint = NSPoint(x: catFrame.midX, y: catFrame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(anchorPoint) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Compensate for transparent headroom inside the 640x640 sprite canvas (~30% after paw sink)
        // plus the 12pt transparent outer shadow margin of the QuickHub panel.
        let canvasHeadroom = catFrame.height * 0.30
        let panelBottomPad: CGFloat = 12
        let desiredGap: CGFloat = 4

        let minX = visible.minX + 8
        let maxX = max(minX, visible.maxX - size.width - 8)
        let x = min(maxX, max(minX, catFrame.midX - size.width / 2))

        let minY = visible.minY + 8
        let maxY = max(minY, visible.maxY - size.height - 8)
        let above = catFrame.maxY - canvasHeadroom - panelBottomPad + desiredGap
        let below = catFrame.minY - desiredGap - size.height + panelBottomPad
        let y: CGFloat
        if above <= maxY {
            y = max(minY, above)
        } else if below >= minY {
            y = min(maxY, below)
        } else {
            y = min(maxY, max(minY, above))
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func installDismissHandlers() {
        guard !dismissHandlersInstalled, let panel else { return }
        let hubWindowNumber = panel.windowNumber

        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            if event.windowNumber != hubWindowNumber {
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible else { return }
                    self.hide()
                }
            }
            return event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.hide()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        dismissHandlersInstalled = true
    }

    private func removeDismissHandlers() {
        guard dismissHandlersInstalled else { return }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        dismissHandlersInstalled = false
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        guard isVisible else { return }
        hide()
    }
}

@MainActor
private final class CatQuickHubPanel: NSPanel {
    var onDismissRequest: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onDismissRequest?()
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissRequest?()
    }
}

private struct CatQuickHubView: View {
    let actions: QuickHubActions
    @ObservedObject var healthManager: HealthCenterManager
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            CatQuickHubLiquidGlassSurface(cornerRadius: 26) {
                actionRow
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .frame(width: 430, height: 79)
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14),
                radius: 10,
                x: 0,
                y: 4
            )
        }
        .padding(12)
        .frame(width: 454, height: 103)
    }

    private var actionRow: some View {
        HStack(spacing: 7) {
            QuickHubActionButton(
                title: "Kimi 对话",
                systemImage: "bubble.left.fill",
                tint: Color(red: 0.18, green: 0.66, blue: 0.82)
            ) {
                onDismiss()
                actions.onOpenKimi()
            }

            QuickHubActionButton(
                title: "写备忘录",
                systemImage: "square.and.pencil",
                tint: Color(red: 0.90, green: 0.56, blue: 0.16)
            ) {
                onDismiss()
                actions.onOpenQuickNote()
            }

            QuickHubActionButton(
                title: "快捷软件",
                systemImage: "square.grid.2x2.fill",
                tint: Color(red: 0.50, green: 0.38, blue: 0.90)
            ) {
                onDismiss()
                actions.onOpenAppLauncher()
            }

            QuickHubActionButton(
                title: "健康提醒",
                systemImage: "heart.fill",
                tint: Color(red: 0.90, green: 0.30, blue: 0.48)
            ) {
                onDismiss()
                actions.onOpenHealthCenter()
            }

            QuickHubActionButton(
                title: "撸一下",
                systemImage: "pawprint.fill",
                tint: Color(red: 0.92, green: 0.47, blue: 0.20)
            ) {
                onDismiss()
                actions.onPetCat()
            }
        }
    }
}

private struct QuickHubActionButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var hoverState = QuickHubHoverState()

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(isDark ? .white.opacity(hoverState.isHovering ? 1 : 0.92) : tint)
                    .frame(height: 21)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundColor(
                        isDark
                            ? .white.opacity(hoverState.isHovering ? 1 : 0.88)
                            : .primary.opacity(hoverState.isHovering ? 0.96 : 0.80)
                    )
                    .lineLimit(1)
            }
            .frame(width: 74, height: 55)
            .background(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(
                        tint.opacity(
                            isDark
                                ? (hoverState.isHovering ? 0.36 : 0.18)
                                : (hoverState.isHovering ? 0.24 : 0.12)
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(
                        isDark
                            ? tint.opacity(hoverState.isHovering ? 0.72 : 0.28)
                            : Color.white.opacity(hoverState.isHovering ? 0.75 : 0.45),
                        lineWidth: 0.9
                    )
            )
            .shadow(
                color: tint.opacity(hoverState.isHovering ? (isDark ? 0.38 : 0.22) : 0),
                radius: 8,
                x: 0,
                y: 3
            )
            .scaleEffect(hoverState.isHovering ? 1.055 : 1)
            .offset(y: hoverState.isHovering ? -1.5 : 0)
        }
        .buttonStyle(QuickHubPressStyle())
        .onHover { hovering in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                hoverState.isHovering = hovering
            }
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

private final class QuickHubHoverState: ObservableObject {
    @Published var isHovering = false
}

private struct QuickHubPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Hosts SwiftUI content inside native macOS 26+ `NSGlassEffectView` Liquid Glass
/// (with graceful `NSVisualEffectView` fallback on macOS 12–15).
private struct CatQuickHubLiquidGlassSurface<Content: View>: NSViewRepresentable {
    let cornerRadius: CGFloat
    let content: Content

    init(cornerRadius: CGFloat, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    final class Coordinator {
        var hostingView: NSHostingView<Content>?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let hosting = NSHostingView(rootView: content)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        context.coordinator.hostingView = hosting

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = nil
            glass.contentView = hosting
            return glass
        } else {
            let visual = NSVisualEffectView()
            visual.material = .hudWindow
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = cornerRadius
            visual.layer?.cornerCurve = .continuous
            visual.layer?.masksToBounds = true
            hosting.translatesAutoresizingMaskIntoConstraints = false
            visual.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: visual.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: visual.bottomAnchor)
            ])
            return visual
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostingView?.rootView = content
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
        } else {
            nsView.layer?.cornerRadius = cornerRadius
        }
    }
}
