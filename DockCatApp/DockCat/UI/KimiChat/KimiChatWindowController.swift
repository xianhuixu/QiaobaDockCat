import AppKit
import SwiftUI

@MainActor
final class KimiChatWindowController: NSObject, NSWindowDelegate {
    let panel: NSPanel

    private let service: KimiCodeService
    private let catAvatarImage: (() -> NSImage?)?
    private var hasPositionedWindow = false
    private var isContentInstalled = false

    var isVisible: Bool {
        panel.isVisible
    }

    init(service: KimiCodeService, catAvatarImage: (() -> NSImage?)? = nil) {
        self.service = service
        self.catAvatarImage = catAvatarImage

        let contentRect = NSRect(x: 0, y: 0, width: 480, height: 580)
        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        super.init()

        panel.delegate = self
        configurePanel()
    }

    func show(relativeTo anchorFrame: NSRect? = nil) {
        if !isContentInstalled {
            installContent()
        }
        if let anchorFrame {
            positionWindow(relativeTo: anchorFrame)
            hasPositionedWindow = true
        } else if !hasPositionedWindow {
            centerOnCurrentScreen()
            hasPositionedWindow = true
        }

        if panel.isMiniaturized {
            panel.deminiaturize(nil)
        }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func toggle(relativeTo anchorFrame: NSRect? = nil) {
        if panel.isVisible {
            hide()
        } else {
            show(relativeTo: anchorFrame)
        }
    }

    func hide() {
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        teardownContent()
    }

    func windowWillClose(_ notification: Notification) {
        panel.makeFirstResponder(nil)
        teardownContent()
    }

    private func teardownContent() {
        guard isContentInstalled else { return }
        // Release SwiftUI hosting tree & NSVisualEffectView while closed; chat history lives in KimiCodeService.
        panel.contentView = nil
        isContentInstalled = false
    }

    // MARK: - Window setup

    private func configurePanel() {
        panel.title = "和乔巴一起问 Kimi Code"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.tabbingMode = .disallowed
        panel.animationBehavior = .utilityWindow
        panel.becomesKeyOnlyIfNeeded = false
        panel.worksWhenModal = true
        panel.acceptsMouseMovedEvents = true
        panel.setContentSize(NSSize(width: 480, height: 580))
        panel.minSize = NSSize(width: 400, height: 480)
    }

    private func installContent() {
        let effectView = NSVisualEffectView()
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .followsWindowActiveState
        effectView.isEmphasized = false
        effectView.wantsLayer = true

        let hostingView = NSHostingView(
            rootView: KimiChatView(service: service, catAvatarImage: catAvatarImage)
        )
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        panel.contentView = effectView
        effectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
        ])
        if panel.frame.size.width < 400 || panel.frame.size.height < 480 {
            panel.setContentSize(NSSize(width: 480, height: 580))
        }
        isContentInstalled = true
    }

    // MARK: - Positioning

    private func positionWindow(relativeTo anchorFrame: NSRect) {
        guard !anchorFrame.isEmpty else {
            centerOnCurrentScreen()
            return
        }
        guard let screen = screen(containing: anchorFrame) else {
            centerOnCurrentScreen()
            return
        }

        let visibleFrame = screen.visibleFrame
        let size = panel.frame.size
        let margin: CGFloat = 10
        let gap: CGFloat = 14
        let minimumX = visibleFrame.minX + margin
        let maximumX = max(minimumX, visibleFrame.maxX - margin - size.width)

        var originX: CGFloat
        if anchorFrame.midX <= visibleFrame.midX {
            originX = anchorFrame.maxX + gap
            if originX > maximumX {
                originX = anchorFrame.minX - gap - size.width
            }
        } else {
            originX = anchorFrame.minX - gap - size.width
            if originX < minimumX {
                originX = anchorFrame.maxX + gap
            }
        }
        if originX < minimumX || originX > maximumX {
            originX = anchorFrame.midX - size.width / 2
        }
        originX = min(max(originX, minimumX), maximumX)

        let minimumY = visibleFrame.minY + margin
        let maximumY = max(minimumY, visibleFrame.maxY - margin - size.height)
        var originY = anchorFrame.midY - size.height * 0.56
        originY = min(max(originY, minimumY), maximumY)

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func screen(containing rect: NSRect) -> NSScreen? {
        if let matching = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
            return matching
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func centerOnCurrentScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel.center()
            return
        }
        let visibleFrame = screen.visibleFrame
        let size = panel.frame.size
        let margin: CGFloat = 10
        let minimumX = visibleFrame.minX + margin
        let maximumX = max(minimumX, visibleFrame.maxX - margin - size.width)
        let minimumY = visibleFrame.minY + margin
        let maximumY = max(minimumY, visibleFrame.maxY - margin - size.height)
        let originX = min(max(visibleFrame.midX - size.width / 2, minimumX), maximumX)
        let originY = min(max(visibleFrame.midY - size.height / 2 + 20, minimumY), maximumY)
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }
}
