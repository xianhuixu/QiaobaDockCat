import AppKit

/// Root container that forwards hit testing strictly to interactive subviews
/// (the visible speech bubble or opaque pixels of Qiaoba), letting clicks on
/// transparent surrounding pixels pass straight through to windows underneath.
private final class PassThroughRootView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        for subview in subviews.reversed() {
            guard !subview.isHidden, subview.alphaValue > 0.01 else { continue }
            let localPoint = convert(point, from: superview)
            if let hit = subview.hitTest(localPoint) {
                return hit
            }
        }
        return nil
    }
}

@MainActor
final class CatWindowController {
    let panel: NSPanel
    let catView: CatView
    private let rootView: NSView
    private var bubbleView: SpeechBubbleView?
    private let fallbackCatSize = CGSize(width: 96, height: 96)
    private let topHeadroom: CGFloat = 0
    private var bubbleSize = CGSize(width: 220, height: 78)
    private var imageScale: CGFloat = 0.1
    private var logicalCanvasSize: CGSize?
    private(set) var surfaceEdge: ScreenPerimeterEdge = .bottom
    private var currentImage: NSImage?
    private var currentSourceSize: CGSize?
    private var currentMirrored = false
    private var lastCommittedOrigin: CGPoint?
    nonisolated(unsafe) private var occlusionObserver: NSObjectProtocol?
    nonisolated(unsafe) private var localMouseMoveMonitor: Any?
    nonisolated(unsafe) private var globalMouseMoveMonitor: Any?
    private(set) var isOccluded = false

    var onOcclusionChanged: ((Bool) -> Void)?

    var catFrameSize: CGSize {
        catView.frame.size
    }

    /// Returns Qiaoba's exact visible (opaque) bounding rect in screen coordinates (+Y up),
    /// trimming all transparent canvas headroom regardless of pose or perimeter edge rotation.
    func visibleCatScreenFrame() -> NSRect {
        let catScreenRect = panel.convertToScreen(catView.frame)
        return catView.visibleSpriteScreenRect(forCatScreenRect: catScreenRect)
    }

    private var isBubbleVisible: Bool {
        guard let bubbleView else { return false }
        return !bubbleView.isHidden
    }

    private func ensureBubbleView() -> SpeechBubbleView {
        if let bubbleView {
            return bubbleView
        }
        let created = SpeechBubbleView(frame: NSRect(origin: .zero, size: bubbleSize))
        bubbleView = created
        rootView.addSubview(created)
        return created
    }

    init() {
        let initialSize = CGSize(width: 240, height: 190)
        rootView = PassThroughRootView(frame: NSRect(origin: .zero, size: initialSize))
        rootView.wantsLayer = true
        rootView.layer?.masksToBounds = false
        catView = CatView(frame: NSRect(origin: .zero, size: fallbackCatSize))
        rootView.addSubview(catView)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = rootView
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        // Default to click-through; event-driven mouse monitoring toggles to `false` only
        // while the cursor hovers over opaque Qiaoba pixels or a visible speech bubble.
        panel.ignoresMouseEvents = true
        updateLayout(catSize: fallbackCatSize)
        observeOcclusion()
    }

    deinit {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
        }
        if let globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMouseMoveMonitor)
        }
    }

    private func observeOcclusion() {
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let occluded = !self.panel.occlusionState.contains(.visible)
                guard occluded != self.isOccluded else { return }
                self.isOccluded = occluded
                self.catView.setOccluded(occluded)
                if occluded {
                    self.removeMousePassThroughMonitors()
                    self.setIgnoresMouseEventsIfNeeded(true)
                } else if self.panel.isVisible {
                    self.installMousePassThroughMonitors()
                    self.refreshMousePassThroughForCurrentCursor()
                }
                self.onOcclusionChanged?(occluded)
            }
        }
    }

    private func installMousePassThroughMonitors() {
        guard localMouseMoveMonitor == nil, globalMouseMoveMonitor == nil else { return }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.refreshMousePassThroughForCurrentCursor()
            }
            return event
        }
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshMousePassThroughForCurrentCursor()
            }
        }
    }

    private func removeMousePassThroughMonitors() {
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
            self.localMouseMoveMonitor = nil
        }
        if let globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMouseMoveMonitor)
            self.globalMouseMoveMonitor = nil
        }
    }

    private func setIgnoresMouseEventsIfNeeded(_ ignores: Bool) {
        guard panel.ignoresMouseEvents != ignores else { return }
        panel.ignoresMouseEvents = ignores
    }

    /// Ultra-fast event-driven pass-through check: when the cursor is outside `panel.frame`
    /// (99% of mouse movement), returns immediately after a single CGRect check with zero IPC.
    /// Inside `panel.frame`, enables mouse events strictly over opaque Qiaoba pixels or a visible bubble.
    private func refreshMousePassThroughForCurrentCursor() {
        guard panel.isVisible, !isOccluded else {
            setIgnoresMouseEventsIfNeeded(true)
            return
        }
        // Never interrupt an active click/drag on Qiaoba or the speech bubble.
        if NSEvent.pressedMouseButtons != 0 && !panel.ignoresMouseEvents {
            return
        }
        let mouseScreenPoint = NSEvent.mouseLocation
        guard panel.frame.contains(mouseScreenPoint) else {
            setIgnoresMouseEventsIfNeeded(true)
            return
        }
        let windowPoint = panel.convertPoint(fromScreen: mouseScreenPoint)
        let hitsBubble = isBubbleVisible && (bubbleView?.frame.contains(windowPoint) == true)
        let hitsCat = hitsBubble ? false : catView.isOpaque(atWindowPoint: windowPoint)
        setIgnoresMouseEventsIfNeeded(!(hitsBubble || hitsCat))
    }

    func show(at anchor: CGPoint) {
        setAnchor(anchor)
        RuntimeDiagnostics.record("show panel frame=\(panel.frame) anchor=\(anchor)")
        panel.orderFrontRegardless()
        if !isOccluded {
            installMousePassThroughMonitors()
            refreshMousePassThroughForCurrentCursor()
        }
    }

    func hide() {
        catView.motionMode = .none
        removeMousePassThroughMonitors()
        setIgnoresMouseEventsIfNeeded(true)
        panel.orderOut(nil)
    }

    func setAnchor(_ anchor: CGPoint) {
        if isBubbleVisible {
            layoutWithClampedBubble(catSize: catView.frame.size, anchor: anchor)
            lastCommittedOrigin = panel.frame.origin
            refreshMousePassThroughForCurrentCursor()
            return
        }
        let scale = max(1.0, panel.backingScaleFactor)
        let rawX = anchor.x - catView.frame.minX
        let rawY = anchor.y - catView.frame.minY
        let alignedOrigin = CGPoint(
            x: (rawX * scale).rounded() / scale,
            y: (rawY * scale).rounded() / scale
        )
        if let prev = lastCommittedOrigin {
            let halfPixel = 0.5 / scale
            if abs(alignedOrigin.x - prev.x) < halfPixel && abs(alignedOrigin.y - prev.y) < halfPixel {
                return
            }
        }
        lastCommittedOrigin = alignedOrigin
        panel.setFrameOrigin(alignedOrigin)
        // Fast-path: only re-check pixel alpha if cursor is currently inside panel or panel is active.
        if !panel.ignoresMouseEvents || panel.frame.contains(NSEvent.mouseLocation) {
            refreshMousePassThroughForCurrentCursor()
        }
    }

    func refreshVisibilityAfterWorkspaceChange() {
        RuntimeDiagnostics.record("workspace refresh panelVisible=\(panel.isVisible) panelFrame=\(panel.frame)")
        guard panel.isVisible else { return }
        panel.orderFrontRegardless()
    }

    func setLogicalCanvasSize(_ size: CGSize?) {
        let valid: CGSize?
        if let size, size.width > 0, size.height > 0 {
            valid = size
        } else {
            valid = nil
        }
        guard valid != logicalCanvasSize else { return }
        let anchor = currentAnchor()
        logicalCanvasSize = valid
        lastCommittedOrigin = nil
        updateLayout(catSize: scaledSize(for: currentImage, sourceSize: currentSourceSize))
        if panel.isVisible {
            setAnchor(anchor)
        }
    }

    func setImage(
        _ image: NSImage?,
        cgImage: CGImage? = nil,
        mirrored: Bool = false,
        sourceSize: CGSize? = nil,
        motionMode: CatMotionMode? = nil,
        preserveCenterX: Bool = false,
        surfaceEdge newEdge: ScreenPerimeterEdge? = nil,
        crossFadeDuration: CFTimeInterval = 0
    ) {
        let edgeChanged = (newEdge != nil && newEdge != surfaceEdge)
        if let newEdge {
            surfaceEdge = newEdge
        }
        let newSize = scaledSize(for: image, sourceSize: sourceSize)
        if !edgeChanged && catView.frame.size == newSize && !isBubbleVisible {
            currentImage = image
            currentSourceSize = sourceSize
            currentMirrored = mirrored
            catView.update(
                image: image,
                cgImage: cgImage,
                mirrored: mirrored,
                motionMode: motionMode,
                surfaceEdge: surfaceEdge,
                crossFadeDuration: crossFadeDuration
            )
            return
        }

        RuntimeDiagnostics.record("setImage loaded=\(image != nil) size=\(image?.size ?? .zero) mirrored=\(mirrored) edge=\(surfaceEdge.rawValue)")
        let oldAnchor = currentAnchor()
        let oldCenterX = oldAnchor.x + catView.frame.width / 2
        currentImage = image
        currentSourceSize = sourceSize
        currentMirrored = mirrored
        lastCommittedOrigin = nil
        updateLayout(catSize: newSize)
        catView.update(
            image: image,
            cgImage: cgImage,
            mirrored: mirrored,
            motionMode: motionMode,
            surfaceEdge: surfaceEdge,
            crossFadeDuration: crossFadeDuration
        )
        if panel.isVisible {
            if preserveCenterX && !surfaceEdge.isVertical {
                setAnchor(CGPoint(x: oldCenterX - newSize.width / 2, y: oldAnchor.y))
            } else {
                setAnchor(oldAnchor)
            }
        }
    }

    func setSurfaceEdge(_ edge: ScreenPerimeterEdge) {
        guard edge != surfaceEdge else { return }
        surfaceEdge = edge
        let newSize = scaledSize(for: currentImage, sourceSize: currentSourceSize)
        lastCommittedOrigin = nil
        updateLayout(catSize: newSize)
        catView.update(image: currentImage, mirrored: currentMirrored, motionMode: nil, surfaceEdge: edge)
    }

    func setAnimationFrame(_ image: NSImage, mirrored: Bool, sourceSize: CGSize) {
        currentImage = image
        currentSourceSize = sourceSize
        currentMirrored = mirrored
        catView.update(image: image, mirrored: mirrored, motionMode: nil, surfaceEdge: nil)
    }

    /// Zero-copy CGImage animation frame swap (skips layout/NSImage overhead on hot ticks).
    func setAnimationCGFrame(_ cgImage: CGImage, mirrored: Bool) {
        currentMirrored = mirrored
        catView.setFrame(cgImage, mirrored: mirrored)
    }

    func setMotionMode(_ mode: CatMotionMode) {
        catView.motionMode = mode
    }

    func setMirrored(_ mirrored: Bool) {
        guard mirrored != currentMirrored else { return }
        currentMirrored = mirrored
        catView.isMirrored = mirrored
    }

    func clearImageCache() {
        catView.clearImageCache()
    }

    func playHappyHop() {
        catView.playHappyHop()
    }

    func emitReactionSymbol(_ symbol: String, color: NSColor) {
        catView.emitReactionSymbol(symbol, color: color)
    }

    func setImageScale(percent: Double) {
        let anchor = currentAnchor()
        imageScale = CGFloat(max(1, min(100, percent)) / 100)
        lastCommittedOrigin = nil
        updateLayout(catSize: scaledSize(for: currentImage, sourceSize: currentSourceSize))
        if panel.isVisible {
            setAnchor(anchor)
        }
    }

    func showBubble(
        message: String,
        primaryTitle: String,
        secondaryTitle: String,
        onPrimary: @escaping () -> Void,
        onSecondary: @escaping () -> Void
    ) {
        bubbleSize = textBubbleSize(message: message, width: 260, minimumHeight: 86)
        let bubble = ensureBubbleView()
        bubble.isHidden = false
        updateLayoutPreservingAnchor(catSize: catView.frame.size)
        bubble.configure(message: message, primaryTitle: primaryTitle, secondaryTitle: secondaryTitle)
        bubble.onPrimary = { _ in onPrimary() }
        bubble.onSecondary = onSecondary
    }

    func showBubble(
        message: String,
        primaryTitle: String,
        onPrimary: @escaping () -> Void
    ) {
        bubbleSize = textBubbleSize(message: message, width: 260, minimumHeight: 86)
        let bubble = ensureBubbleView()
        bubble.isHidden = false
        updateLayoutPreservingAnchor(catSize: catView.frame.size)
        bubble.configure(message: message, primaryTitle: primaryTitle, secondaryTitle: nil)
        bubble.onPrimary = { _ in onPrimary() }
        bubble.onSecondary = nil
    }

    func showImageBubble(
        message: String,
        image: NSImage?,
        imageTitle: String?,
        primaryTitle: String,
        onPrimary: @escaping () -> Void
    ) {
        let minimumHeight: CGFloat = 86
        bubbleSize = imageBubbleSize(message: message, width: 260, minimumHeight: minimumHeight, hasImage: image != nil, hasImageTitle: imageTitle?.isEmpty == false)
        let bubble = ensureBubbleView()
        bubble.isHidden = false
        updateLayoutPreservingAnchor(catSize: catView.frame.size)
        bubble.configureImage(message: message, image: image, imageTitle: imageTitle, primaryTitle: primaryTitle)
        bubble.onPrimary = { _ in onPrimary() }
        bubble.onSecondary = nil
    }

    func showInputBubble(
        message: String,
        value: String,
        primaryTitle: String,
        secondaryTitle: String,
        minuteUnit: String = "分钟",
        onPrimary: @escaping (String) -> Void,
        onSecondary: @escaping () -> Void
    ) {
        bubbleSize = inputBubbleSize(message: message, width: 260, minimumHeight: 112)
        let bubble = ensureBubbleView()
        bubble.isHidden = false
        updateLayoutPreservingAnchor(catSize: catView.frame.size)
        bubble.configureInput(message: message, value: value, primaryTitle: primaryTitle, secondaryTitle: secondaryTitle, minuteUnit: minuteUnit)
        bubble.onPrimary = { value in onPrimary(value ?? "") }
        bubble.onSecondary = onSecondary
    }

    func hideBubble() {
        guard let bubbleView else { return }
        bubbleView.onPrimary = nil
        bubbleView.onSecondary = nil
        bubbleView.isHidden = true
        bubbleView.removeFromSuperview()
        self.bubbleView = nil
        bubbleSize = CGSize(width: 220, height: 78)
        updateLayoutPreservingAnchor(catSize: catView.frame.size)
    }

    private func scaledSize(for image: NSImage?, sourceSize: CGSize? = nil) -> CGSize {
        let base: CGSize
        if let logicalCanvasSize, logicalCanvasSize.width > 0, logicalCanvasSize.height > 0 {
            base = CGSize(width: logicalCanvasSize.width * imageScale, height: logicalCanvasSize.height * imageScale)
        } else if let sourceSize, sourceSize.width > 0, sourceSize.height > 0 {
            base = CGSize(width: sourceSize.width * imageScale, height: sourceSize.height * imageScale)
        } else if let image, image.size.width > 0, image.size.height > 0 {
            base = CGSize(width: image.size.width * imageScale, height: image.size.height * imageScale)
        } else {
            base = fallbackCatSize
        }
        return surfaceEdge.isVertical ? CGSize(width: base.height, height: base.width) : base
    }

    private func updateLayout(catSize: CGSize) {
        let bubbleVisible = isBubbleVisible
        let activeBubbleSize = bubbleVisible ? bubbleSize : .zero
        let bubbleSpacing: CGFloat = bubbleVisible ? 16 : 0
        let extraTop: CGFloat = (!bubbleVisible && surfaceEdge == .bottom) ? topHeadroom : 0
        let rootWidth = max(catSize.width, activeBubbleSize.width)
        let rootHeight = catSize.height + activeBubbleSize.height + bubbleSpacing + extraTop
        rootView.frame = NSRect(x: 0, y: 0, width: rootWidth, height: rootHeight)
        catView.frame = NSRect(
            x: (rootWidth - catSize.width) / 2,
            y: 0,
            width: catSize.width,
            height: catSize.height
        )
        bubbleView?.frame = NSRect(
            x: (rootWidth - activeBubbleSize.width) / 2,
            y: catSize.height + 8,
            width: activeBubbleSize.width,
            height: activeBubbleSize.height
        )
        panel.setContentSize(rootView.frame.size)
    }

    private func updateLayoutPreservingAnchor(catSize: CGSize) {
        let anchor = currentAnchor()
        if isBubbleVisible {
            layoutWithClampedBubble(catSize: catSize, anchor: anchor)
            refreshMousePassThroughForCurrentCursor()
            return
        }
        updateLayout(catSize: catSize)
        if panel.isVisible {
            setAnchor(anchor)
            refreshMousePassThroughForCurrentCursor()
        }
    }

    /// Keeps `catView` pinned at `anchor` while clamping `bubbleView` strictly inside the
    /// active screen's `visibleFrame` and snug against Qiaoba's exact visible body on all 4 edges.
    private func layoutWithClampedBubble(catSize: CGSize, anchor: CGPoint) {
        let catScreenRect = NSRect(origin: anchor, size: catSize)
        let visibleCatRect = catView.visibleSpriteScreenRect(forCatScreenRect: catScreenRect)
        let centerPoint = NSPoint(x: visibleCatRect.midX, y: visibleCatRect.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(centerPoint) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10
        let spacing: CGFloat = 8

        let minBubbleX = visible.minX + margin
        let maxBubbleX = max(minBubbleX, visible.maxX - margin - bubbleSize.width)
        let idealBubbleX = visibleCatRect.midX - bubbleSize.width / 2
        let bubbleX = min(maxBubbleX, max(minBubbleX, idealBubbleX))

        let minBubbleY = visible.minY + margin
        let maxBubbleY = max(minBubbleY, visible.maxY - margin - bubbleSize.height)
        let aboveY = visibleCatRect.maxY + spacing
        let belowY = visibleCatRect.minY - spacing - bubbleSize.height
        let bubbleY: CGFloat
        if surfaceEdge == .top {
            if belowY >= minBubbleY {
                bubbleY = min(maxBubbleY, belowY)
            } else {
                bubbleY = min(maxBubbleY, max(minBubbleY, aboveY))
            }
        } else if aboveY <= maxBubbleY {
            bubbleY = max(minBubbleY, aboveY)
        } else if belowY >= minBubbleY {
            bubbleY = min(maxBubbleY, belowY)
        } else {
            bubbleY = min(maxBubbleY, max(minBubbleY, aboveY))
        }

        let bubbleScreenRect = NSRect(origin: CGPoint(x: bubbleX, y: bubbleY), size: bubbleSize)
        // Add subtle padding around bubble shadow so soft drop shadow isn't clipped by window bounds.
        let shadowPad: CGFloat = 8
        let paddedBubble = bubbleScreenRect.insetBy(dx: -shadowPad, dy: -shadowPad)
        let unionRect = catScreenRect.union(paddedBubble)

        rootView.frame = NSRect(origin: .zero, size: unionRect.size)
        catView.frame = NSRect(
            x: catScreenRect.minX - unionRect.minX,
            y: catScreenRect.minY - unionRect.minY,
            width: catScreenRect.width,
            height: catScreenRect.height
        )
        bubbleView?.frame = NSRect(
            x: bubbleScreenRect.minX - unionRect.minX,
            y: bubbleScreenRect.minY - unionRect.minY,
            width: bubbleScreenRect.width,
            height: bubbleScreenRect.height
        )
        panel.setFrame(unionRect, display: true)
    }

    private func textBubbleSize(message: String, width: CGFloat, minimumHeight: CGFloat) -> CGSize {
        let textHeight = measuredTextHeight(message, width: width - 22)
        return CGSize(width: width, height: max(minimumHeight, ceil(textHeight) + 72))
    }

    private func inputBubbleSize(message: String, width: CGFloat, minimumHeight: CGFloat) -> CGSize {
        let textHeight = measuredTextHeight(message, width: width - 20)
        return CGSize(width: width, height: max(minimumHeight, ceil(textHeight) + 77))
    }

    private func imageBubbleSize(message: String, width: CGFloat, minimumHeight: CGFloat, hasImage: Bool, hasImageTitle: Bool) -> CGSize {
        let textHeight = measuredTextHeight(message, width: width - 20)
        let imageBlockHeight: CGFloat = hasImage ? 80 : 0
        let imageTitleHeight: CGFloat = hasImage && hasImageTitle ? 20 : 0
        let contentPadding: CGFloat = hasImage && hasImageTitle ? 68 : 64
        return CGSize(width: width, height: max(minimumHeight, ceil(textHeight) + imageBlockHeight + imageTitleHeight + contentPadding))
    }

    private func measuredTextHeight(_ text: String, width: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let rect = NSString(string: text).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return rect.height
    }

    private func currentAnchor() -> CGPoint {
        CGPoint(x: panel.frame.minX + catView.frame.minX, y: panel.frame.minY + catView.frame.minY)
    }
}
