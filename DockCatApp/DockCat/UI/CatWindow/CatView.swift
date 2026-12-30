import AppKit
import CoreText
import QuartzCore

enum CatMotionMode: Equatable {
    case none
    case breathing
    case sleepBreathing
    case pendulumSway
    case walkingBounce
    case pounceWiggle
    case bellyLounge
    case curiousTilt
    case purrPulse
}

final class CatView: NSView {
    private let surfaceLayer = CALayer()
    private let motionLayer = CALayer()
    private let spriteLayer = CALayer()
    private let cgImageCache: NSCache<NSImage, AnyObject> = {
        let cache = NSCache<NSImage, AnyObject>()
        cache.countLimit = 48
        cache.totalCostLimit = 18 * 1024 * 1024
        return cache
    }()

    var image: NSImage? {
        didSet { applyImage() }
    }

    var isMirrored: Bool {
        get { _isMirrored }
        set {
            guard newValue != _isMirrored else { return }
            _isMirrored = newValue
            applyMirror()
        }
    }

    var motionMode: CatMotionMode = .none {
        didSet {
            guard motionMode != oldValue else { return }
            applyMotionMode()
        }
    }

    var surfaceEdge: ScreenPerimeterEdge = .bottom {
        didSet {
            guard surfaceEdge != oldValue else { return }
            _surfaceEdge = surfaceEdge
            applySpriteLayout()
        }
    }

    private var _surfaceEdge: ScreenPerimeterEdge = .bottom

    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
        surfaceLayer.masksToBounds = false
        surfaceLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        motionLayer.masksToBounds = false
        spriteLayer.masksToBounds = false
        spriteLayer.contentsGravity = .resizeAspect
        spriteLayer.magnificationFilter = .trilinear
        spriteLayer.minificationFilter = .trilinear
        spriteLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        motionLayer.addSublayer(spriteLayer)
        surfaceLayer.addSublayer(motionLayer)
        layer?.addSublayer(surfaceLayer)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scale = window?.backingScaleFactor {
            surfaceLayer.contentsScale = scale
            spriteLayer.contentsScale = scale
            motionLayer.contentsScale = scale
        }
    }

    override func layout() {
        super.layout()
        applySpriteLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            surfaceLayer.contentsScale = scale
            spriteLayer.contentsScale = scale
            motionLayer.contentsScale = scale
        }
    }

    private var lastLaidOutBoundsSize: CGSize = .zero
    private var lastLaidOutEdge: ScreenPerimeterEdge = .bottom
    private var lastLaidOutImageSize: CGSize = .zero
    private var currentCGImage: CGImage?
    private var hasValidSpriteLayout = false

    /// Ultra-fast zero-copy frame swap path for active animations.
    /// Skips layout/anchor recalculation when bounds & surface edge are unchanged.
    func setFrame(_ cgImage: CGImage, mirrored: Bool) {
        let needsLayout = !hasValidSpriteLayout
            || lastLaidOutBoundsSize != bounds.size
            || lastLaidOutEdge != _surfaceEdge

        currentCGImage = cgImage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contents = cgImage
        if needsLayout, bounds.width > 0, bounds.height > 0 {
            let size = _image?.size ?? CGSize(width: cgImage.width, height: cgImage.height)
            layoutSurfaceAndSprite(imageSize: size)
        }
        if mirrored != _isMirrored {
            _isMirrored = mirrored
            spriteLayer.transform = mirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        }
        CATransaction.commit()
    }

    /// Atomically updates sprite contents, mirroring, motion mode, optional surface edge,
    /// and optional cross-fade transition (used on state switches, 0 for per-frame ticks).
    func update(
        image: NSImage?,
        cgImage providedCGImage: CGImage? = nil,
        mirrored: Bool,
        motionMode newMode: CatMotionMode? = nil,
        surfaceEdge newEdge: ScreenPerimeterEdge? = nil,
        crossFadeDuration: CFTimeInterval = 0
    ) {
        let modeChanged = (newMode != nil && newMode != _motionMode)
        if let newMode {
            _motionMode = newMode
        }
        if let newEdge {
            _surfaceEdge = newEdge
        }

        let hadPreviousContents = (spriteLayer.contents != nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if modeChanged {
            motionLayer.removeAnimation(forKey: "qiaoba.motion")
            motionLayer.transform = CATransform3DIdentity
        }

        _image = image
        _isMirrored = mirrored

        let resolvedCG = providedCGImage ?? image.flatMap { cgImage(for: $0) }
        currentCGImage = resolvedCG
        if let cg = resolvedCG {
            if crossFadeDuration > 0 && hadPreviousContents {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = crossFadeDuration
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                spriteLayer.add(transition, forKey: "qiaoba.crossfade")
            } else {
                spriteLayer.removeAnimation(forKey: "qiaoba.crossfade")
            }
            spriteLayer.contents = cg
            if bounds.width > 0, bounds.height > 0 {
                let layoutSize = image?.size ?? CGSize(width: cg.width, height: cg.height)
                layoutSurfaceAndSprite(imageSize: layoutSize)
            }
        } else {
            spriteLayer.removeAnimation(forKey: "qiaoba.crossfade")
            spriteLayer.contents = nil
            surfaceLayer.bounds = .zero
            surfaceLayer.position = .zero
            motionLayer.bounds = .zero
            motionLayer.position = .zero
            spriteLayer.bounds = .zero
            spriteLayer.position = .zero
            hasValidSpriteLayout = false
        }
        spriteLayer.transform = mirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        if modeChanged {
            attachMotionAnimation(for: _motionMode)
        }
        CATransaction.commit()
    }

    func setOccluded(_ occluded: Bool) {
        guard isOccluded != occluded else { return }
        isOccluded = occluded
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if occluded {
            motionLayer.removeAnimation(forKey: "qiaoba.motion")
            motionLayer.removeAnimation(forKey: "qiaoba.hop")
            motionLayer.transform = CATransform3DIdentity
        } else {
            attachMotionAnimation(for: _motionMode)
        }
        CATransaction.commit()
    }

    private var _image: NSImage?
    private var _isMirrored = false
    private var _motionMode: CatMotionMode = .none
    private var isOccluded = false

    // MARK: - Layer commits

    private func applySpriteLayout() {
        guard let image = _image,
              image.size.width > 0, image.size.height > 0,
              bounds.width > 0, bounds.height > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surfaceLayer.bounds = .zero
            surfaceLayer.position = .zero
            motionLayer.bounds = .zero
            motionLayer.position = .zero
            spriteLayer.bounds = .zero
            spriteLayer.position = .zero
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSurfaceAndSprite(imageSize: image.size)
        CATransaction.commit()
    }

    private func layoutSurfaceAndSprite(imageSize: CGSize) {
        let localSize = _surfaceEdge.isVertical
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        surfaceLayer.bounds = CGRect(origin: .zero, size: localSize)
        surfaceLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        surfaceLayer.transform = CATransform3DMakeRotation(_surfaceEdge.surfaceRotationRadians, 0, 0, 1)

        let localBounds = CGRect(origin: .zero, size: localSize)
        let target = bottomAlignedAspectFitRect(imageSize: imageSize, in: localBounds)
        applyAnchorAndPosition(for: target)
        lastLaidOutBoundsSize = bounds.size
        lastLaidOutEdge = _surfaceEdge
        lastLaidOutImageSize = imageSize
        hasValidSpriteLayout = true
    }

    private func applyImage() {
        update(image: image, mirrored: _isMirrored, motionMode: nil)
    }

    private func applyMirror() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.transform = _isMirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    private func commitGeometry(_ target: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyAnchorAndPosition(for: target)
        CATransaction.commit()
    }

    private func applyAnchorAndPosition(for target: CGRect) {
        let isLayerFlipped = layer?.isGeometryFlipped ?? true
        let bottomAnchorY: CGFloat = isLayerFlipped ? 1.0 : 0.0
        let scruffAnchorY: CGFloat = isLayerFlipped ? 0.14 : 0.86
        let centerAnchorY: CGFloat = 0.5

        let anchorY: CGFloat
        let posY: CGFloat
        switch _motionMode {
        case .breathing, .sleepBreathing, .walkingBounce, .pounceWiggle, .curiousTilt, .purrPulse:
            anchorY = bottomAnchorY
            posY = target.maxY
        case .pendulumSway:
            anchorY = scruffAnchorY
            posY = target.minY + target.height * 0.14
        case .bellyLounge, .none:
            anchorY = centerAnchorY
            posY = target.midY
        }

        motionLayer.anchorPoint = CGPoint(x: 0.5, y: anchorY)
        motionLayer.bounds = CGRect(origin: .zero, size: target.size)
        motionLayer.position = CGPoint(x: target.midX, y: posY)

        spriteLayer.bounds = CGRect(origin: .zero, size: target.size)
        spriteLayer.position = CGPoint(x: target.width / 2, y: target.height / 2)
    }

    private func applyMotionMode() {
        _motionMode = motionMode
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        motionLayer.removeAnimation(forKey: "qiaoba.motion")
        motionLayer.transform = CATransform3DIdentity
        CATransaction.commit()
        applySpriteLayout()
        attachMotionAnimation(for: motionMode)
    }

    private func attachMotionAnimation(for mode: CatMotionMode) {
        guard !isOccluded else { return }
        switch mode {
        case .none:
            break

        case .breathing:
            let group = CAAnimationGroup()
            group.duration = 2.6
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            let sy = CABasicAnimation(keyPath: "transform.scale.y")
            sy.fromValue = 1.0
            sy.toValue = 1.016

            let sx = CABasicAnimation(keyPath: "transform.scale.x")
            sx.fromValue = 1.0
            sx.toValue = 0.994

            group.animations = [sy, sx]
            motionLayer.add(group, forKey: "qiaoba.motion")

        case .sleepBreathing:
            let group = CAAnimationGroup()
            group.duration = 3.2
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            let sy = CABasicAnimation(keyPath: "transform.scale.y")
            sy.fromValue = 1.0
            sy.toValue = 1.024

            let sx = CABasicAnimation(keyPath: "transform.scale.x")
            sx.fromValue = 1.0
            sx.toValue = 1.007

            group.animations = [sy, sx]
            motionLayer.add(group, forKey: "qiaoba.motion")

        case .walkingBounce:
            // Disabled: sequence frames carry natural feline gait & shoulder undulation.
            // Applying synthetic Y-axis squash/stretch fights the hand-drawn stride cadence.
            break

        case .pendulumSway:
            let sway = CABasicAnimation(keyPath: "transform.rotation.z")
            sway.fromValue = -0.065
            sway.toValue = 0.065
            sway.duration = 1.35
            sway.autoreverses = true
            sway.repeatCount = .infinity
            sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            motionLayer.add(sway, forKey: "qiaoba.motion")

        case .pounceWiggle:
            // Rock-steady poised hunter crouch (zero side-to-side wobble!)
            let crouch = CABasicAnimation(keyPath: "transform.scale.y")
            crouch.fromValue = 1.0
            crouch.toValue = 0.986
            crouch.duration = 1.5
            crouch.autoreverses = true
            crouch.repeatCount = .infinity
            crouch.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            motionLayer.add(crouch, forKey: "qiaoba.motion")

        case .bellyLounge:
            let group = CAAnimationGroup()
            group.duration = 3.6
            group.autoreverses = true
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            let sway = CABasicAnimation(keyPath: "transform.rotation.z")
            sway.fromValue = -0.025
            sway.toValue = 0.025

            let stretch = CABasicAnimation(keyPath: "transform.scale.y")
            stretch.fromValue = 1.0
            stretch.toValue = 1.02

            group.animations = [sway, stretch]
            motionLayer.add(group, forKey: "qiaoba.motion")

        case .curiousTilt:
            let tilt = CABasicAnimation(keyPath: "transform.rotation.z")
            tilt.fromValue = -0.02
            tilt.toValue = 0.05
            tilt.duration = 2.0
            tilt.autoreverses = true
            tilt.repeatCount = .infinity
            tilt.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            motionLayer.add(tilt, forKey: "qiaoba.motion")

        case .purrPulse:
            let pulse = CABasicAnimation(keyPath: "transform.scale.y")
            pulse.fromValue = 1.0
            pulse.toValue = 1.028
            pulse.duration = 0.28
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            motionLayer.add(pulse, forKey: "qiaoba.motion")
        }
    }

    // MARK: - Playful one-shot effects

    func playHappyHop() {
        guard _image != nil, !isOccluded else { return }
        motionLayer.removeAnimation(forKey: "qiaoba.hop")

        let group = CAAnimationGroup()
        group.duration = 0.52

        let translate = CAKeyframeAnimation(keyPath: "transform.translation.y")
        translate.values = [0, -14, -14, -4, 0]
        translate.keyTimes = [0, 0.24, 0.44, 0.75, 1.0]
        translate.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .easeIn),
            CAMediaTimingFunction(name: .easeOut)
        ]

        let squash = CAKeyframeAnimation(keyPath: "transform.scale.y")
        squash.values = [1.0, 0.94, 1.06, 0.96, 1.0]
        squash.keyTimes = [0, 0.18, 0.40, 0.72, 1.0]
        squash.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        group.animations = [translate, squash]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        motionLayer.add(group, forKey: "qiaoba.hop")
        CATransaction.commit()
    }

    func emitReactionSymbol(_ symbol: String, color: NSColor) {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let fontSize: CGFloat = 20
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let measured = NSAttributedString(string: symbol, attributes: [.font: font]).size()
        let layerSize = CGSize(width: ceil(measured.width) + 10, height: ceil(measured.height) + 6)

        let textLayer = CATextLayer()
        textLayer.string = symbol
        textLayer.font = font as CTFont
        textLayer.fontSize = fontSize
        textLayer.foregroundColor = color.cgColor
        textLayer.alignmentMode = .center
        textLayer.contentsScale = window?.backingScaleFactor ?? 2
        textLayer.bounds = CGRect(origin: .zero, size: layerSize)

        let startX: CGFloat
        let startY: CGFloat
        if let visible = visibleSpriteRectInLocalBounds() {
            startX = visible.midX
            startY = max(28, min(bounds.height - 16, visible.minY + 4))
        } else {
            startX = bounds.midX
            startY = max(28, bounds.height * 0.35)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.position = CGPoint(x: startX, y: startY)
        textLayer.opacity = 0
        layer?.addSublayer(textLayer)
        CATransaction.commit()

        let duration: CFTimeInterval = 1.35

        let floatUp = CABasicAnimation(keyPath: "position.y")
        floatUp.fromValue = startY
        floatUp.toValue = startY - 24
        floatUp.duration = duration
        floatUp.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let sway = CAKeyframeAnimation(keyPath: "position.x")
        sway.values = [startX, startX - 5, startX + 4, startX - 2, startX]
        sway.keyTimes = [0, 0.25, 0.55, 0.75, 1.0]
        sway.duration = duration
        sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 1.0, 0.0]
        fade.keyTimes = [0, 0.14, 0.65, 1.0]
        fade.duration = duration

        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [0.6, 1.08, 1.0, 0.9]
        scale.keyTimes = [0, 0.22, 0.5, 1.0]
        scale.duration = duration

        let group = CAAnimationGroup()
        group.animations = [floatUp, sway, fade, scale]
        group.duration = duration
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.add(group, forKey: "qiaoba.symbol")
        CATransaction.commit()

        Task { @MainActor [weak textLayer] in
            try? await Task.sleep(nanoseconds: UInt64((duration + 0.08) * 1_000_000_000))
            textLayer?.removeFromSuperlayer()
        }
    }

    // MARK: - CGImage cache

    private func cgImage(for image: NSImage) -> CGImage? {
        // Zero-copy fast path: avoids AppKit @2x re-rasterization and duplicate CGImage memory.
        if let bitmapRep = image.representations.first as? NSBitmapImageRep, let cg = bitmapRep.cgImage {
            return cg
        }
        if let cached = cgImageCache.object(forKey: image) {
            return (cached as! CGImage)
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let cost = max(1, cg.bytesPerRow * cg.height)
        cgImageCache.setObject(cg, forKey: image, cost: cost)
        return cg
    }

    func clearImageCache() {
        cgImageCache.removeAllObjects()
    }

    // MARK: - Aspect-fit (paws planted flush on Dock / surface edge)

    private func bottomAlignedAspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        // Our normalized 640x640 sprites place Qiaoba's paws at y = 0.88–0.90 (leaving ~10.2%
        // empty transparent margin below the paws). Shift downward so paws rest flush on the Dock.
        let pawSinkOffset = size.height * 0.102
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.maxY - size.height + pawSinkOffset,
            width: size.width,
            height: size.height
        )
    }

    /// Computes Qiaoba's exact visible (opaque) bounding rect inside `CatView`'s flipped local bounds
    /// (origin at top-left, +Y down), accounting for paw sink, mirroring, and perimeter edge rotation.
    func visibleSpriteRectInLocalBounds() -> CGRect? {
        guard let cg = currentCGImage, hasValidSpriteLayout,
              bounds.width > 0, bounds.height > 0,
              let norm = normalizedOpaqueBounds(for: cg, threshold: 28) else {
            return nil
        }

        let localSize = _surfaceEdge.isVertical
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        let target = bottomAlignedAspectFitRect(
            imageSize: lastLaidOutImageSize,
            in: CGRect(origin: .zero, size: localSize)
        )

        let uMin = _isMirrored ? (1.0 - norm.maxX) : norm.minX
        let uMax = _isMirrored ? (1.0 - norm.minX) : norm.maxX
        let vMin = norm.minY
        let vMax = norm.maxY

        let sx0 = target.minX + uMin * target.width
        let sx1 = target.minX + uMax * target.width
        let sy0 = target.minY + vMin * target.height
        let sy1 = target.minY + vMax * target.height

        let angle = _surfaceEdge.surfaceRotationRadians
        let cosA = cos(angle)
        let sinA = sin(angle)
        let surfaceMidX = localSize.width / 2
        let surfaceMidY = localSize.height / 2
        let corners = [
            CGPoint(x: sx0, y: sy0),
            CGPoint(x: sx1, y: sy0),
            CGPoint(x: sx0, y: sy1),
            CGPoint(x: sx1, y: sy1)
        ]

        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for pt in corners {
            let rx = pt.x - surfaceMidX
            let ry = pt.y - surfaceMidY
            let bx = (rx * cosA - ry * sinA) + bounds.midX
            let by = (rx * sinA + ry * cosA) + bounds.midY
            minX = min(minX, bx)
            minY = min(minY, by)
            maxX = max(maxX, bx)
            maxY = max(maxY, by)
        }

        let rect = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
            .intersection(bounds)
        return rect.isEmpty ? nil : rect
    }

    /// Maps Qiaoba's exact visible (opaque) sprite bounds onto macOS screen coordinates (+Y up),
    /// given `catScreenRect` (the screen-space frame of `CatView`).
    func visibleSpriteScreenRect(forCatScreenRect catScreenRect: NSRect) -> NSRect {
        guard let localRect = visibleSpriteRectInLocalBounds(),
              bounds.width > 0, bounds.height > 0 else {
            return catScreenRect
        }
        // `CatView` is flipped (+Y down), whereas macOS screen coordinates are unflipped (+Y up).
        let x = catScreenRect.minX + localRect.minX
        let y = catScreenRect.minY + (bounds.height - localRect.maxY)
        return NSRect(x: x, y: y, width: localRect.width, height: localRect.height)
    }

    /// Pixel-exact opacity test at a point in the owning window's coordinate space.
    func isOpaque(atWindowPoint windowPoint: NSPoint) -> Bool {
        let localPoint = convert(windowPoint, from: nil)
        return isOpaque(atLocalPoint: localPoint)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        return isOpaque(atLocalPoint: localPoint) ? self : nil
    }

    private func isOpaque(atLocalPoint localPoint: NSPoint) -> Bool {
        guard !isHidden, alphaValue > 0.01 else { return false }
        guard bounds.contains(localPoint) else { return false }
        guard let cg = currentCGImage, hasValidSpriteLayout else { return false }

        // Inverse-rotate from CatView bounds into surfaceLayer's local coordinate space.
        let localSize = _surfaceEdge.isVertical
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        let angle = -_surfaceEdge.surfaceRotationRadians
        let cosA = cos(angle)
        let sinA = sin(angle)
        let surfacePt = CGPoint(
            x: (dx * cosA - dy * sinA) + localSize.width / 2,
            y: (dx * sinA + dy * cosA) + localSize.height / 2
        )

        let target = bottomAlignedAspectFitRect(
            imageSize: lastLaidOutImageSize,
            in: CGRect(origin: .zero, size: localSize)
        )
        guard target.width > 0, target.height > 0, target.contains(surfacePt) else {
            return false
        }

        var u = (surfacePt.x - target.minX) / target.width
        let v = (surfacePt.y - target.minY) / target.height
        if _isMirrored {
            u = 1.0 - u
        }

        let px = Int((u * CGFloat(cg.width)).rounded(.down))
        let py = Int((v * CGFloat(cg.height)).rounded(.down))
        return isOpaqueNear(cgImage: cg, x: px, y: py, radius: 2, threshold: 28)
    }

    /// Scans the backing CGImage with stride 2 to find the normalized opaque bounding box in [0, 1]^2.
    /// Called only on demand (banner/bubble popup or symbol emission), never on animation ticks.
    private func normalizedOpaqueBounds(for cgImage: CGImage, threshold: UInt8) -> CGRect? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0,
              let alphaOffset = Self.alphaByteOffset(for: cgImage),
              let cfData = cgImage.dataProvider?.data,
              let basePtr = CFDataGetBytePtr(cfData) else {
            return nil
        }
        let dataLength = CFDataGetLength(cfData)
        let bytesPerRow = cgImage.bytesPerRow
        let bytesPerPixel = cgImage.bitsPerPixel / 8

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        var row = 0
        while row < height {
            let rowOffset = row * bytesPerRow
            var col = 0
            while col < width {
                let offset = rowOffset + col * bytesPerPixel + alphaOffset
                if offset >= 0 && offset < dataLength && basePtr[offset] >= threshold {
                    if col < minX { minX = col }
                    if col > maxX { maxX = col }
                    if row < minY { minY = row }
                    if row > maxY { maxY = row }
                }
                col += 2
            }
            row += 2
        }

        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(
            x: CGFloat(minX) / CGFloat(width),
            y: CGFloat(minY) / CGFloat(height),
            width: CGFloat(min(width, maxX + 2) - minX) / CGFloat(width),
            height: CGFloat(min(height, maxY + 2) - minY) / CGFloat(height)
        )
    }

    /// Zero-copy pixel alpha hit check directly against the backing CGImage buffer.
    private func isOpaqueNear(cgImage: CGImage, x: Int, y: Int, radius: Int, threshold: UInt8) -> Bool {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else {
            return false
        }
        guard let alphaOffset = Self.alphaByteOffset(for: cgImage),
              let cfData = cgImage.dataProvider?.data,
              let basePtr = CFDataGetBytePtr(cfData) else {
            return true
        }
        let dataLength = CFDataGetLength(cfData)
        let bytesPerRow = cgImage.bytesPerRow
        let bytesPerPixel = cgImage.bitsPerPixel / 8

        let minY = max(0, y - radius)
        let maxY = min(height - 1, y + radius)
        let minX = max(0, x - radius)
        let maxX = min(width - 1, x + radius)

        for row in minY...maxY {
            let rowOffset = row * bytesPerRow
            for col in minX...maxX {
                let offset = rowOffset + col * bytesPerPixel + alphaOffset
                if offset >= 0 && offset < dataLength && basePtr[offset] >= threshold {
                    return true
                }
            }
        }
        return false
    }

    private static func alphaByteOffset(for cgImage: CGImage) -> Int? {
        guard cgImage.bitsPerComponent == 8 else { return nil }
        let alphaInfo = cgImage.alphaInfo
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return nil
        case .alphaOnly:
            return cgImage.bitsPerPixel == 8 ? 0 : nil
        default:
            break
        }
        guard cgImage.bitsPerPixel == 32 else { return nil }
        let byteOrder = cgImage.bitmapInfo.intersection(.byteOrderMask)
        let isLittleEndian32 = (byteOrder == .byteOrder32Little)
        switch alphaInfo {
        case .premultipliedFirst, .first:
            return isLittleEndian32 ? 3 : 0
        case .premultipliedLast, .last:
            return isLittleEndian32 ? 0 : 3
        default:
            return nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event)
    }

    override func mouseDragged(with event: NSEvent) {
        onMouseDragged?(event)
    }

    override func mouseUp(with event: NSEvent) {
        onMouseUp?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightMouseDown?(event)
    }
}
