import AppKit
import QuartzCore

/// Dedicated controller owning Qiaoba's walking/edge-crawling physics, outing walk-out/in
/// locomotion, occlusion auto-sleep, and pose/state sprite animation orchestration.
///
/// Power architecture:
/// - Walking uses a SINGLE `DispatchSourceTimer` (24 Hz normal / 20 Hz Low Power Mode)
///   driving BOTH position integration AND walk-frame stepping in one wakeup (~50% fewer wakeups).
/// - Turnaround pauses suspend the repeating timer and arm a single one-shot wake (0 idle wakeups).
/// - Resting / sleeping animations use Burst-then-Sleep (3.5–6.5s 0-wakeup rest between breathing cycles).
/// - Window occlusion (`!panel.occlusionState.contains(.visible)`) pauses all animators & walk timers (~0% CPU).
@MainActor
final class CatMotionController {
    private enum WalkTurnPhase {
        case cruise, decel, pause, accel
    }

    private enum ActiveMovementKind {
        case none
        case walk
        case outingWalkOut
        case outingWalkIn
    }

    static let defaultCrossFadeDuration: CFTimeInterval = 0.12

    private let poseAnimator = SpriteAnimator()

    private var renderer: PoseRenderer
    private var assetPack: CatAssetPack
    private let catWindow: CatWindowController
    private let stateMachine: CatStateMachine

    private var settingsProvider: () -> AppSettings
    private var activitySpaceProvider: () -> ActivitySpace
    private var clampedPointProvider: (CGPoint) -> CGPoint
    private var outingReturnTargetProvider: () -> CGPoint

    // Unified single walk timer (drives both movement + walk sprite frame advance)
    private var walkMovementTimer: DispatchSourceTimer?
    private var pauseResumeTimer: DispatchSourceTimer?
    private var activeMovementKind: ActiveMovementKind = .none
    private var activeWalkAnimation: SpriteAnimation?
    private var walkFrameIndex = 0
    private var walkFrameAccumulator: TimeInterval = 0
    private var lastWalkTick: CFTimeInterval = 0

    private var walkTurnPhase: WalkTurnPhase = .cruise
    private var walkTurnPhaseStart: CFTimeInterval = 0
    private(set) var currentPerimeterEdge: ScreenPerimeterEdge = .bottom
    private var perimeterClockwise = false
    private var walkDirection: CGFloat = 1
    private var isOccluded = false

    init(
        renderer: PoseRenderer,
        assetPack: CatAssetPack,
        catWindow: CatWindowController,
        stateMachine: CatStateMachine,
        settingsProvider: @escaping () -> AppSettings,
        activitySpaceProvider: @escaping () -> ActivitySpace,
        clampedPointProvider: @escaping (CGPoint) -> CGPoint,
        outingReturnTargetProvider: @escaping () -> CGPoint
    ) {
        self.renderer = renderer
        self.assetPack = assetPack
        self.catWindow = catWindow
        self.stateMachine = stateMachine
        self.settingsProvider = settingsProvider
        self.activitySpaceProvider = activitySpaceProvider
        self.clampedPointProvider = clampedPointProvider
        self.outingReturnTargetProvider = outingReturnTargetProvider
        self.isOccluded = catWindow.isOccluded

        self.catWindow.onOcclusionChanged = { [weak self] occluded in
            self?.handleOcclusionChanged(occluded)
        }
    }

    func updateAssetPack(_ pack: CatAssetPack, renderer: PoseRenderer) {
        self.assetPack = pack
        self.renderer = renderer
        self.catWindow.setLogicalCanvasSize(renderer.logicalCanvasSize)
    }

    func setPerimeterEdge(_ edge: ScreenPerimeterEdge) {
        currentPerimeterEdge = edge
        catWindow.setSurfaceEdge(edge)
    }

    func anchorPointForCurrentEdge(_ point: CGPoint) -> CGPoint {
        let settings = settingsProvider()
        if settings.catActivityScope == .screenEdges {
            let coord: CGFloat = currentPerimeterEdge.isVertical ? point.y : point.x
            return activitySpaceProvider().perimeterPoint(
                on: currentPerimeterEdge,
                coord: coord,
                catFrameSize: catWindow.catFrameSize
            )
        }
        return clampedPointProvider(point)
    }

    func stopAll() {
        poseAnimator.stop()
        cancelMovementTimers()
        activeMovementKind = .none
        activeWalkAnimation = nil
        walkFrameIndex = 0
        walkFrameAccumulator = 0
        lastWalkTick = 0
        walkTurnPhase = .cruise
        walkTurnPhaseStart = 0
    }

    func stopPoseAnimation() {
        poseAnimator.stop()
    }

    // MARK: - Window Occlusion Auto-Sleep

    private func handleOcclusionChanged(_ occluded: Bool) {
        guard isOccluded != occluded else { return }
        isOccluded = occluded
        poseAnimator.setOccluded(occluded)

        if occluded {
            walkMovementTimer?.schedule(deadline: .distantFuture)
            pauseResumeTimer?.schedule(deadline: .distantFuture)
            lastWalkTick = 0
        } else {
            lastWalkTick = 0
            if walkTurnPhase == .pause && activeMovementKind == .walk {
                resumeTurnaroundAfterPause()
            } else if activeMovementKind != .none, let timer = walkMovementTimer {
                let interval = adaptiveWalkTimerInterval()
                let leewayMs = max(4, Int((interval * 1000.0) / 4.0))
                timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(leewayMs))
            }
        }
    }

    private func cancelMovementTimers() {
        walkMovementTimer?.setEventHandler {}
        walkMovementTimer?.cancel()
        walkMovementTimer = nil
        pauseResumeTimer?.setEventHandler {}
        pauseResumeTimer?.cancel()
        pauseResumeTimer = nil
    }

    // MARK: - Pose / State Animation Orchestration

    /// Plays a named sprite animation with smooth cross-fade, zero-copy `CGImage` hot ticks,
    /// Burst-then-Sleep resting cycles, and guaranteed `onFinish` callback for one-shots.
    func playPoseAnimation(
        _ name: String,
        mirrored: Bool = false,
        loops: Bool = true,
        motionMode: CatMotionMode? = nil,
        preserveCenterX: Bool = false,
        surfaceEdge: ScreenPerimeterEdge? = nil,
        crossFadeDuration: CFTimeInterval = CatMotionController.defaultCrossFadeDuration,
        onFinish: (() -> Void)? = nil,
        fallback: () -> Void
    ) {
        poseAnimator.stop()
        guard let animation = renderer.namedAnimation(name, loops: loops),
              animation.frameCount > 0 else {
            fallback()
            return
        }

        let sourceSize = renderer.animationSourceSize(animation)
        let resolvedMode: CatMotionMode
        if name == "held" && animation.frameCount > 1 {
            resolvedMode = .none
        } else if let motionMode {
            resolvedMode = motionMode
        } else if name == "idle" || name == "thinking" {
            resolvedMode = animation.frameCount > 1 ? .none : .breathing
        } else if name == "rest_loaf" {
            resolvedMode = animation.frameCount > 1 ? .none : .sleepBreathing
        } else if name == "held" {
            resolvedMode = .pendulumSway
        } else {
            resolvedMode = .none
        }

        catWindow.setImage(
            animation.frames[0],
            cgImage: animation.cgFrames.first,
            mirrored: mirrored,
            sourceSize: sourceSize,
            motionMode: resolvedMode,
            preserveCenterX: preserveCenterX,
            surfaceEdge: surfaceEdge,
            crossFadeDuration: crossFadeDuration
        )

        let finishCallback: (() -> Void)?
        if !loops {
            finishCallback = onFinish ?? { [weak self] in
                guard let self else { return }
                self.playPoseAnimation(
                    "idle",
                    mirrored: mirrored,
                    loops: true,
                    motionMode: nil,
                    preserveCenterX: preserveCenterX,
                    surfaceEdge: surfaceEdge,
                    crossFadeDuration: Self.defaultCrossFadeDuration
                ) {
                    let pose = self.renderer.randomPose(for: .dialogue)
                    self.catWindow.setImage(
                        pose.image,
                        mirrored: mirrored,
                        motionMode: .breathing,
                        preserveCenterX: preserveCenterX,
                        surfaceEdge: surfaceEdge,
                        crossFadeDuration: Self.defaultCrossFadeDuration
                    )
                }
            }
        } else {
            finishCallback = onFinish
        }

        let restRange = burstRestRange(for: name, loops: loops)
        poseAnimator.setOccluded(isOccluded)
        poseAnimator.start(
            animation: animation,
            burstRestRange: restRange,
            emitInitialFrame: false,
            onFrame: { [weak self, animation] frameIndex in
                guard let self else { return }
                if frameIndex < animation.cgFrames.count {
                    self.catWindow.setAnimationCGFrame(animation.cgFrames[frameIndex], mirrored: mirrored)
                } else if frameIndex < animation.frames.count {
                    self.catWindow.setAnimationFrame(animation.frames[frameIndex], mirrored: mirrored, sourceSize: sourceSize)
                }
            },
            onFinish: finishCallback
        )
    }

    /// Energy-saving Burst-then-Sleep rest intervals for calm resting/idle states.
    private func burstRestRange(for animationName: String, loops: Bool) -> ClosedRange<TimeInterval>? {
        guard loops else { return nil }
        switch animationName {
        case "rest_loaf", "curled_sleep", "belly_lounge":
            return 4.0 ... 6.5
        case "idle":
            return 3.5 ... 5.5
        default:
            return nil
        }
    }

    // MARK: - Unified Single-Timer Walking & Outing Locomotion

    func startWalk() {
        let settings = settingsProvider()
        let animation = renderer.animationFrames(\.walk)
        let sourceSize = stableWalkSourceSize()
        let isPerimeter = (settings.catActivityScope == .screenEdges)
        if !isPerimeter {
            currentPerimeterEdge = .bottom
            walkDirection = Bool.random() ? 1 : -1
        } else {
            perimeterClockwise = Bool.random()
            walkDirection = perimeterStepSign(edge: currentPerimeterEdge, clockwise: perimeterClockwise)
        }
        let mirrored = isPerimeter
            ? currentPerimeterEdge.spriteMirrored(clockwise: perimeterClockwise)
            : (walkDirection < 0)

        catWindow.setImage(
            animation.frames.first ?? renderer.firstImage(for: .dialogue),
            cgImage: animation.cgFrames.first,
            mirrored: mirrored,
            sourceSize: sourceSize,
            motionMode: CatMotionMode.none,
            surfaceEdge: currentPerimeterEdge,
            crossFadeDuration: Self.defaultCrossFadeDuration
        )
        let start = anchorPointForCurrentEdge(stateMachine.position)
        stateMachine.updateLongDurationPosition(start)
        catWindow.show(at: start)

        activeWalkAnimation = animation
        activeMovementKind = .walk
        walkFrameIndex = 0
        walkFrameAccumulator = 0
        walkTurnPhase = .cruise
        walkTurnPhaseStart = 0
        lastWalkTick = 0
        startUnifiedMovementTimer { [weak self] in
            self?.advanceWalk()
        }
    }

    func startOutingWalkOut() {
        let animation = renderer.animationFrames(\.walk)
        let sourceSize = stableWalkSourceSize()
        catWindow.setImage(
            animation.frames.first ?? renderer.firstImage(for: .dialogue),
            cgImage: animation.cgFrames.first,
            mirrored: false,
            sourceSize: sourceSize,
            motionMode: CatMotionMode.none,
            crossFadeDuration: Self.defaultCrossFadeDuration
        )
        let start = clampedPointProvider(stateMachine.position)
        stateMachine.updateOutingWalkPosition(start)
        walkDirection = 1
        catWindow.show(at: start)

        activeWalkAnimation = animation
        activeMovementKind = .outingWalkOut
        walkFrameIndex = 0
        walkFrameAccumulator = 0
        walkTurnPhase = .cruise
        walkTurnPhaseStart = 0
        lastWalkTick = 0
        startUnifiedMovementTimer { [weak self] in
            self?.advanceOutingWalkOut()
        }
    }

    func startOutingWalkIn() {
        let animation = renderer.animationFrames(\.walk)
        let sourceSize = stableWalkSourceSize()
        let space = activitySpaceProvider()
        catWindow.setImage(
            animation.frames.first ?? renderer.firstImage(for: .dialogue),
            cgImage: animation.cgFrames.first,
            mirrored: true,
            sourceSize: sourceSize,
            motionMode: CatMotionMode.none,
            crossFadeDuration: Self.defaultCrossFadeDuration
        )
        let start = CGPoint(
            x: space.screenFrame.maxX + catWindow.catFrameSize.width,
            y: space.baselineY
        )
        stateMachine.updateOutingWalkPosition(start)
        walkDirection = -1
        catWindow.show(at: start)

        activeWalkAnimation = animation
        activeMovementKind = .outingWalkIn
        walkFrameIndex = 0
        walkFrameAccumulator = 0
        walkTurnPhase = .cruise
        walkTurnPhaseStart = 0
        lastWalkTick = 0
        startUnifiedMovementTimer { [weak self] in
            self?.advanceOutingWalkIn()
        }
    }

    // MARK: - Private Unified Timer & Walk Frame Stepping

    private func startUnifiedMovementTimer(handler: @escaping @MainActor () -> Void) {
        cancelMovementTimers()
        let interval = adaptiveWalkTimerInterval()
        let leewayMs = max(4, Int((interval * 1000.0) / 4.0))
        let source = DispatchSource.makeTimerSource(queue: .main)
        if isOccluded {
            source.schedule(deadline: .distantFuture)
        } else {
            source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(leewayMs))
        }
        source.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        walkMovementTimer = source
        source.resume()
    }

    private func schedulePauseResume(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        cancelMovementTimers()
        let source = DispatchSource.makeTimerSource(queue: .main)
        if isOccluded {
            source.schedule(deadline: .distantFuture)
        } else {
            source.schedule(deadline: .now() + max(0.05, delay), leeway: .milliseconds(40))
        }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.pauseResumeTimer?.setEventHandler {}
                self?.pauseResumeTimer?.cancel()
                self?.pauseResumeTimer = nil
                action()
            }
        }
        pauseResumeTimer = source
        source.resume()
    }

    private func stepWalkSpriteIfNeeded(dt: Double, mirrored: Bool) {
        guard let anim = activeWalkAnimation, anim.frameCount > 1 else { return }
        let frameDuration = max(1.0 / 60.0, anim.frameDuration)
        walkFrameAccumulator += dt
        guard walkFrameAccumulator >= frameDuration else { return }

        let steps = min(3, Int(floor(walkFrameAccumulator / frameDuration)))
        walkFrameAccumulator -= Double(steps) * frameDuration
        walkFrameIndex = (walkFrameIndex + steps) % anim.frameCount

        if walkFrameIndex < anim.cgFrames.count {
            catWindow.setAnimationCGFrame(anim.cgFrames[walkFrameIndex], mirrored: mirrored)
        } else if walkFrameIndex < anim.frames.count {
            catWindow.setAnimationFrame(anim.frames[walkFrameIndex], mirrored: mirrored, sourceSize: stableWalkSourceSize())
        }
    }

    /// 24 Hz (exact 2x of 12fps walk cycle) normal / 20 Hz Low Power Mode.
    private func adaptiveWalkTimerInterval() -> TimeInterval {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? (1.0 / 20.0) : (1.0 / 24.0)
    }

    private var outingWalkSpeed: CGFloat {
        CGFloat(settingsProvider().walkBaseSpeed) * 1.5
    }

    private func stableWalkSourceSize() -> CGSize {
        if let canvas = renderer.logicalCanvasSize {
            return canvas
        }
        let sourcePack = renderer.walkAnimationSourcePack() ?? assetPack
        if let canvas = sourcePack.manifest.logicalCanvasSize {
            return canvas
        }
        return renderer.animationFrames(\.walk).frames.reduce(CGSize.zero) { size, image in
            CGSize(width: max(size.width, image.size.width), height: max(size.height, image.size.height))
        }
    }

    private func perimeterStepSign(edge: ScreenPerimeterEdge, clockwise: Bool) -> CGFloat {
        switch (edge, clockwise) {
        case (.bottom, false), (.left, true), (.top, true), (.right, false):
            return 1
        default:
            return -1
        }
    }

    private func advanceWalk() {
        guard !isOccluded else { return }
        let now = CACurrentMediaTime()
        let dt: Double = lastWalkTick == 0 ? adaptiveWalkTimerInterval() : min(0.08, max(0.001, now - lastWalkTick))
        lastWalkTick = now

        guard case .walking = stateMachine.state else { return }
        let settings = settingsProvider()
        if settings.catActivityScope == .screenEdges {
            advancePerimeterWalk(now: now, dt: dt)
            return
        }

        let baseSpeed = CGFloat(settings.walkBaseSpeed)
        let walkRange = activitySpaceProvider().walkRangeForContent(
            width: catWindow.catFrameSize.width,
            scope: settings.catActivityScope
        )
        let rangeWidth = walkRange.upperBound - walkRange.lowerBound
        var posX = stateMachine.position.x

        let decelZone: CGFloat = 44
        if rangeWidth < 110 {
            var nextX = posX + walkDirection * baseSpeed * CGFloat(dt)
            if nextX <= walkRange.lowerBound {
                nextX = walkRange.lowerBound
                walkDirection = 1
            } else if nextX >= walkRange.upperBound {
                nextX = walkRange.upperBound
                walkDirection = -1
            }
            posX = nextX
        } else {
            switch walkTurnPhase {
            case .cruise:
                let targetEdge = walkDirection > 0 ? walkRange.upperBound : walkRange.lowerBound
                let distance = abs(targetEdge - posX)
                if distance <= decelZone {
                    walkTurnPhase = .decel
                    walkTurnPhaseStart = now
                    let t = min(1, max(0, distance / decelZone))
                    let factor = max(0.18, t * t * (3 - 2 * t))
                    posX += walkDirection * baseSpeed * CGFloat(dt) * factor
                } else {
                    posX += walkDirection * baseSpeed * CGFloat(dt)
                }

            case .decel:
                let targetEdge = walkDirection > 0 ? walkRange.upperBound : walkRange.lowerBound
                let distance = max(0, abs(targetEdge - posX))
                let t = min(1, max(0, distance / decelZone))
                let factor = max(0.15, t * t * (3 - 2 * t))
                posX += walkDirection * baseSpeed * CGFloat(dt) * factor
                if (walkDirection > 0 && posX >= targetEdge) || (walkDirection < 0 && posX <= targetEdge) {
                    posX = targetEdge
                    let settled = clampedPointProvider(CGPoint(x: posX, y: stateMachine.position.y))
                    stateMachine.updateLongDurationPosition(settled)
                    catWindow.setAnchor(settled)
                    walkTurnPhase = .pause
                    walkTurnPhaseStart = now
                    beginTurnaroundPause()
                    schedulePauseResume(after: 1.05) { [weak self] in
                        self?.resumeTurnaroundAfterPause()
                    }
                    return
                }

            case .pause:
                return

            case .accel:
                let elapsed = now - walkTurnPhaseStart
                let duration = 0.55
                let t = min(1, max(0, elapsed / duration))
                let factor = max(0.15, t * t * (3 - 2 * t))
                posX += walkDirection * baseSpeed * CGFloat(dt) * factor
                if elapsed >= duration {
                    walkTurnPhase = .cruise
                    walkTurnPhaseStart = now
                }
            }

            if posX < walkRange.lowerBound { posX = walkRange.lowerBound }
            if posX > walkRange.upperBound { posX = walkRange.upperBound }
        }

        let mirrored = walkDirection < 0
        let point = clampedPointProvider(CGPoint(x: posX, y: stateMachine.position.y))
        stateMachine.updateLongDurationPosition(point)
        catWindow.setAnchor(point)
        catWindow.setMirrored(mirrored)
        stepWalkSpriteIfNeeded(dt: dt, mirrored: mirrored)
    }

    private func advancePerimeterWalk(now: CFTimeInterval, dt: Double) {
        guard case .walking = stateMachine.state else { return }
        let settings = settingsProvider()
        let space = activitySpaceProvider()
        let baseSpeed = CGFloat(settings.walkBaseSpeed)
        let edge = currentPerimeterEdge
        let range = space.perimeterTravelRange(on: edge, catFrameSize: catWindow.catFrameSize)
        let stepSign = perimeterStepSign(edge: edge, clockwise: perimeterClockwise)
        var coord: CGFloat = edge.isVertical ? stateMachine.position.y : stateMachine.position.x
        let decelZone: CGFloat = 44

        switch walkTurnPhase {
        case .cruise:
            let target = stepSign > 0 ? range.upperBound : range.lowerBound
            let distance = abs(target - coord)
            if distance <= decelZone {
                walkTurnPhase = .decel
                walkTurnPhaseStart = now
                let t = min(1, max(0, distance / decelZone))
                let factor = max(0.20, t * t * (3 - 2 * t))
                coord += stepSign * baseSpeed * CGFloat(dt) * factor
            } else {
                coord += stepSign * baseSpeed * CGFloat(dt)
            }

        case .decel:
            let target = stepSign > 0 ? range.upperBound : range.lowerBound
            let distance = max(0, abs(target - coord))
            let t = min(1, max(0, distance / decelZone))
            let factor = max(0.18, t * t * (3 - 2 * t))
            coord += stepSign * baseSpeed * CGFloat(dt) * factor
            if (stepSign > 0 && coord >= target) || (stepSign < 0 && coord <= target) {
                coord = target
                let settled = space.perimeterPoint(on: edge, coord: coord, catFrameSize: catWindow.catFrameSize)
                stateMachine.updateLongDurationPosition(settled)
                catWindow.setAnchor(settled)
                walkTurnPhase = .pause
                walkTurnPhaseStart = now
                beginTurnaroundPause()
                schedulePauseResume(after: 0.72) { [weak self] in
                    self?.resumeTurnaroundAfterPause()
                }
                return
            }

        case .pause:
            return

        case .accel:
            let elapsed = now - walkTurnPhaseStart
            let duration = 0.48
            let t = min(1, max(0, elapsed / duration))
            let factor = max(0.18, t * t * (3 - 2 * t))
            coord += stepSign * baseSpeed * CGFloat(dt) * factor
            if elapsed >= duration {
                walkTurnPhase = .cruise
                walkTurnPhaseStart = now
            }
        }

        coord = GeometryUtils.clamped(coord, to: range)
        let mirrored = edge.spriteMirrored(clockwise: perimeterClockwise)
        let point = space.perimeterPoint(on: edge, coord: coord, catFrameSize: catWindow.catFrameSize)
        stateMachine.updateLongDurationPosition(point)
        catWindow.setAnchor(point)
        catWindow.setMirrored(mirrored)
        stepWalkSpriteIfNeeded(dt: dt, mirrored: mirrored)
    }

    private func resumeTurnaroundAfterPause() {
        guard case .walking = stateMachine.state else { return }
        let settings = settingsProvider()
        walkTurnPhase = .accel
        walkTurnPhaseStart = CACurrentMediaTime()
        lastWalkTick = 0

        if settings.catActivityScope == .screenEdges {
            let edge = currentPerimeterEdge
            let turnCorner = Double.random(in: 0..<1) < 0.78
            if turnCorner {
                let nextEdge = edge.nextEdge(clockwise: perimeterClockwise)
                currentPerimeterEdge = nextEdge
                endPerimeterCornerTurn(to: nextEdge)
            } else {
                perimeterClockwise.toggle()
                walkDirection = perimeterStepSign(edge: edge, clockwise: perimeterClockwise)
                endTurnaroundPause()
            }
        } else {
            walkDirection = -walkDirection
            endTurnaroundPause()
        }

        startUnifiedMovementTimer { [weak self] in
            self?.advanceWalk()
        }
    }

    private func endPerimeterCornerTurn(to nextEdge: ScreenPerimeterEdge) {
        poseAnimator.stop()
        let space = activitySpaceProvider()
        let animation = renderer.animationFrames(\.walk)
        let sourceSize = stableWalkSourceSize()
        let mirrored = nextEdge.spriteMirrored(clockwise: perimeterClockwise)
        catWindow.setImage(
            animation.frames.first ?? renderer.firstImage(for: .dialogue),
            cgImage: animation.cgFrames.first,
            mirrored: mirrored,
            sourceSize: sourceSize,
            motionMode: CatMotionMode.none,
            surfaceEdge: nextEdge,
            crossFadeDuration: Self.defaultCrossFadeDuration
        )
        let nextRange = space.perimeterTravelRange(on: nextEdge, catFrameSize: catWindow.catFrameSize)
        let nextSign = perimeterStepSign(edge: nextEdge, clockwise: perimeterClockwise)
        walkDirection = nextSign
        let entryCoord = (nextSign > 0) ? nextRange.lowerBound : nextRange.upperBound
        let entryPoint = space.perimeterPoint(on: nextEdge, coord: entryCoord, catFrameSize: catWindow.catFrameSize)
        stateMachine.updateLongDurationPosition(entryPoint)
        catWindow.setAnchor(entryPoint)
        activeWalkAnimation = animation
        walkFrameIndex = 0
        walkFrameAccumulator = 0
    }

    private func beginTurnaroundPause() {
        poseAnimator.stop()
        let settings = settingsProvider()
        let space = activitySpaceProvider()
        let activeEdge: ScreenPerimeterEdge = (settings.catActivityScope == .screenEdges) ? currentPerimeterEdge : .bottom
        let facingLeft = (settings.catActivityScope == .screenEdges)
            ? activeEdge.spriteMirrored(clockwise: perimeterClockwise)
            : (walkDirection < 0)
        let oldCenterX = stateMachine.position.x + catWindow.catFrameSize.width / 2
        if let idleAnim = renderer.namedAnimation("idle", loops: true), idleAnim.frameCount > 0 {
            let idleSourceSize = renderer.animationSourceSize(idleAnim)
            catWindow.setImage(
                idleAnim.frames[0],
                cgImage: idleAnim.cgFrames.first,
                mirrored: facingLeft,
                sourceSize: idleSourceSize,
                motionMode: idleAnim.frameCount > 1 ? CatMotionMode.none : CatMotionMode.breathing,
                preserveCenterX: !activeEdge.isVertical,
                surfaceEdge: activeEdge,
                crossFadeDuration: Self.defaultCrossFadeDuration
            )
            let anchor: CGPoint
            if settings.catActivityScope == .screenEdges {
                let coord: CGFloat = activeEdge.isVertical ? stateMachine.position.y : (oldCenterX - catWindow.catFrameSize.width / 2)
                anchor = space.perimeterPoint(on: activeEdge, coord: coord, catFrameSize: catWindow.catFrameSize)
            } else {
                anchor = clampedPointProvider(CGPoint(x: oldCenterX - catWindow.catFrameSize.width / 2, y: stateMachine.position.y))
            }
            catWindow.setAnchor(anchor)
            poseAnimator.setOccluded(isOccluded)
            poseAnimator.start(animation: idleAnim, emitInitialFrame: false) { [weak self, idleAnim] frameIndex in
                guard let self else { return }
                if frameIndex < idleAnim.cgFrames.count {
                    self.catWindow.setAnimationCGFrame(idleAnim.cgFrames[frameIndex], mirrored: facingLeft)
                } else {
                    self.catWindow.setAnimationFrame(idleAnim.frames[frameIndex], mirrored: facingLeft, sourceSize: idleSourceSize)
                }
            }
        } else {
            catWindow.setMotionMode(.breathing)
        }
    }

    private func endTurnaroundPause() {
        poseAnimator.stop()
        let settings = settingsProvider()
        let activeEdge: ScreenPerimeterEdge = (settings.catActivityScope == .screenEdges) ? currentPerimeterEdge : .bottom
        let animation = renderer.animationFrames(\.walk)
        let sourceSize = stableWalkSourceSize()
        let mirrored = (settings.catActivityScope == .screenEdges)
            ? activeEdge.spriteMirrored(clockwise: perimeterClockwise)
            : (walkDirection < 0)
        catWindow.setImage(
            animation.frames.first ?? renderer.firstImage(for: .dialogue),
            cgImage: animation.cgFrames.first,
            mirrored: mirrored,
            sourceSize: sourceSize,
            motionMode: CatMotionMode.none,
            preserveCenterX: !activeEdge.isVertical,
            surfaceEdge: activeEdge,
            crossFadeDuration: Self.defaultCrossFadeDuration
        )
        let restoredPoint = anchorPointForCurrentEdge(stateMachine.position)
        stateMachine.updateLongDurationPosition(restoredPoint)
        catWindow.setAnchor(restoredPoint)
        activeWalkAnimation = animation
        walkFrameIndex = 0
        walkFrameAccumulator = 0
    }

    private func advanceOutingWalkOut() {
        guard !isOccluded else { return }
        let now = CACurrentMediaTime()
        let dt: Double = lastWalkTick == 0 ? adaptiveWalkTimerInterval() : min(0.08, max(0.001, now - lastWalkTick))
        lastWalkTick = now

        guard case .outing(.leaving) = stateMachine.state else { return }
        let speed = outingWalkSpeed
        let targetX = activitySpaceProvider().screenFrame.maxX + catWindow.catFrameSize.width
        var nextX = stateMachine.position.x + speed * CGFloat(dt)
        if nextX >= targetX {
            nextX = targetX
            stopAll()
            catWindow.hide()
            stateMachine.updateOutingWalkPosition(CGPoint(x: nextX, y: stateMachine.position.y))
            stateMachine.markAway()
            return
        }
        let point = CGPoint(x: nextX, y: stateMachine.position.y)
        stateMachine.updateOutingWalkPosition(point)
        catWindow.setAnchor(point)
        catWindow.setMirrored(false)
        stepWalkSpriteIfNeeded(dt: dt, mirrored: false)
    }

    private func advanceOutingWalkIn() {
        guard !isOccluded else { return }
        let now = CACurrentMediaTime()
        let dt: Double = lastWalkTick == 0 ? adaptiveWalkTimerInterval() : min(0.08, max(0.001, now - lastWalkTick))
        lastWalkTick = now

        guard case .outing(.returning) = stateMachine.state else { return }
        let speed = outingWalkSpeed
        let target = outingReturnTargetProvider()
        let baselineY = activitySpaceProvider().baselineY
        var nextX = stateMachine.position.x - speed * CGFloat(dt)
        if nextX <= target.x {
            nextX = target.x
            let point = CGPoint(x: nextX, y: baselineY)
            stateMachine.updateOutingWalkPosition(point)
            catWindow.setAnchor(point)
            catWindow.setMirrored(true)
            stopAll()
            stateMachine.finishReturnWalk()
            return
        }
        let point = CGPoint(x: nextX, y: baselineY)
        stateMachine.updateOutingWalkPosition(point)
        catWindow.setAnchor(point)
        catWindow.setMirrored(true)
        stepWalkSpriteIfNeeded(dt: dt, mirrored: true)
    }

    // MARK: - State & Spontaneous Action Choreography

    func activeSurfaceEdge() -> ScreenPerimeterEdge {
        (settingsProvider().catActivityScope == .screenEdges) ? currentPerimeterEdge : .bottom
    }

    func playTransitionPose(surfaceEdge: ScreenPerimeterEdge) {
        let mirrored = Bool.random()
        let clipName = ["stretch", "yawn", "pounce_crouch", "groom_paw"].randomElement() ?? "stretch"
        let mode: CatMotionMode = (clipName == "pounce_crouch") ? .pounceWiggle : .none
        let loops = (clipName == "groom_paw" || clipName == "pounce_crouch")
        playPoseAnimation(clipName, mirrored: mirrored, loops: loops, motionMode: mode, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge) {
            let pose = renderer.randomPose(for: .transition, fallback: .dialogue)
            catWindow.setImage(pose.image, mirrored: pose.mirrored, motionMode: CatMotionMode.none, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge)
        }
    }

    func playRestingPose(surfaceEdge: ScreenPerimeterEdge) {
        let mirrored = Bool.random()
        let roll = Double.random(in: 0..<1)
        if roll < 0.25 {
            playPoseAnimation("belly_lounge", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge) {
                if let spluff = renderer.namedImage(for: .resting, filenamePrefix: "spluff") {
                    catWindow.setImage(spluff, mirrored: mirrored, motionMode: .bellyLounge, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge)
                }
            }
        } else if roll < 0.58 {
            playPoseAnimation("curled_sleep", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge) {
                playPoseAnimation("rest_loaf", mirrored: mirrored, loops: true, motionMode: nil, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge) {}
            }
        } else {
            playPoseAnimation("rest_loaf", mirrored: mirrored, loops: true, motionMode: nil, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge) {
                let pose = renderer.randomPose(for: .resting, fallback: .dialogue)
                catWindow.setImage(pose.image, mirrored: pose.mirrored, motionMode: .sleepBreathing, preserveCenterX: !surfaceEdge.isVertical, surfaceEdge: surfaceEdge)
            }
        }
    }

    func playHeldPose() {
        setPerimeterEdge(.bottom)
        playPoseAnimation("held", mirrored: false, loops: true, motionMode: nil, preserveCenterX: true, surfaceEdge: .bottom) {
            let pose = renderer.randomPose(for: .held, fallback: .dialogue)
            catWindow.setImage(pose.image, mirrored: pose.mirrored, motionMode: .pendulumSway, preserveCenterX: true, surfaceEdge: .bottom)
        }
    }

    func playIdlePose() {
        setPerimeterEdge(.bottom)
        playPoseAnimation("idle", mirrored: Bool.random(), loops: true, motionMode: nil, surfaceEdge: .bottom) {
            let pose = renderer.randomPose(for: .dialogue)
            catWindow.setImage(pose.image, mirrored: pose.mirrored, motionMode: .breathing, surfaceEdge: .bottom)
        }
    }

    /// Plays a spontaneous pet/idle reaction and returns its whisper key + active edge.
    @discardableResult
    func playSpontaneousAction(_ action: SpontaneousAction) -> (whisperKey: String, activeEdge: ScreenPerimeterEdge) {
        stopAll()
        let activeEdge = activeSurfaceEdge()
        let oldCenterX = stateMachine.position.x + catWindow.catFrameSize.width / 2
        let mirrored = Bool.random()
        let preserveX = !activeEdge.isVertical

        let whisperKey: String
        switch action {
        case .stretch:
            whisperKey = "stretch"
            playPoseAnimation("stretch", mirrored: mirrored, loops: false, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                let pose = renderer.randomPose(for: .transition, fallback: .dialogue)
                catWindow.setImage(pose.image, mirrored: mirrored, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge)
            }
            catWindow.emitReactionSymbol("✨", color: .systemYellow)
        case .yawn:
            whisperKey = "yawn"
            playPoseAnimation("yawn", mirrored: mirrored, loops: false, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                let pose = renderer.randomPose(for: .transition, fallback: .dialogue)
                catWindow.setImage(pose.image, mirrored: mirrored, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge)
            }
            catWindow.emitReactionSymbol("Zzz", color: .systemTeal)
        case .pounceCrouch:
            whisperKey = "pounceCrouch"
            playPoseAnimation("pounce_crouch", mirrored: mirrored, loops: true, motionMode: .pounceWiggle, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                playPoseAnimation("idle", mirrored: mirrored, loops: true, motionMode: .pounceWiggle, preserveCenterX: preserveX, surfaceEdge: activeEdge) {}
            }
            catWindow.emitReactionSymbol("🐾", color: .systemOrange)
        case .noseLick:
            whisperKey = "noseLick"
            playPoseAnimation("nose_lick", mirrored: mirrored, loops: true, motionMode: .breathing, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                playPoseAnimation("yawn", mirrored: mirrored, loops: false, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {}
            }
            catWindow.emitReactionSymbol("♪", color: .systemMint)
        case .groomPaw:
            whisperKey = "groomPaw"
            playPoseAnimation("groom_paw", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                playPoseAnimation("idle", mirrored: mirrored, loops: true, motionMode: .purrPulse, preserveCenterX: preserveX, surfaceEdge: activeEdge) {}
            }
            catWindow.emitReactionSymbol("✨", color: .systemPink)
        case .tailSwish:
            whisperKey = "tailSwish"
            playPoseAnimation("tail_swish", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                playPoseAnimation("idle", mirrored: mirrored, loops: true, motionMode: .curiousTilt, preserveCenterX: preserveX, surfaceEdge: activeEdge) {}
            }
            catWindow.emitReactionSymbol("♪", color: .systemCyan)
        case .sitWatch:
            whisperKey = (activeEdge == .top) ? "ceilingWalk" : (activeEdge.isVertical ? "edgeClimb" : "petted")
            playPoseAnimation("idle", mirrored: mirrored, loops: true, motionMode: .curiousTilt, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                let pose = renderer.randomPose(for: .dialogue)
                catWindow.setImage(pose.image, mirrored: mirrored, motionMode: .curiousTilt, preserveCenterX: preserveX, surfaceEdge: activeEdge)
            }
            catWindow.emitReactionSymbol("♪", color: .systemCyan)
        case .curledSleep:
            whisperKey = "sleepy"
            playPoseAnimation("curled_sleep", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                playPoseAnimation("rest_loaf", mirrored: mirrored, loops: true, motionMode: nil, preserveCenterX: preserveX, surfaceEdge: activeEdge) {}
            }
            catWindow.emitReactionSymbol("Zzz", color: .systemIndigo)
        case .bellySunbath:
            whisperKey = "sleepy"
            playPoseAnimation("belly_lounge", mirrored: mirrored, loops: true, motionMode: CatMotionMode.none, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                if let spluff = renderer.namedImage(for: .resting, filenamePrefix: "spluff") {
                    stopPoseAnimation()
                    catWindow.setImage(spluff, mirrored: mirrored, motionMode: .bellyLounge, preserveCenterX: preserveX, surfaceEdge: activeEdge)
                }
            }
            catWindow.emitReactionSymbol("♡", color: .systemPink)
        case .happyHop:
            whisperKey = "petted"
            playPoseAnimation("idle", mirrored: mirrored, loops: true, motionMode: .purrPulse, preserveCenterX: preserveX, surfaceEdge: activeEdge) {
                let pose = renderer.randomPose(for: .dialogue)
                catWindow.setImage(pose.image, mirrored: mirrored, motionMode: .purrPulse, preserveCenterX: preserveX, surfaceEdge: activeEdge)
            }
            catWindow.playHappyHop()
            catWindow.emitReactionSymbol("♡", color: .systemPink)
        }

        let space = activitySpaceProvider()
        let anchored: CGPoint
        if settingsProvider().catActivityScope == .screenEdges {
            let coord: CGFloat = activeEdge.isVertical ? stateMachine.position.y : (oldCenterX - catWindow.catFrameSize.width / 2)
            anchored = space.perimeterPoint(on: activeEdge, coord: coord, catFrameSize: catWindow.catFrameSize)
        } else {
            anchored = clampedPointProvider(CGPoint(x: oldCenterX - catWindow.catFrameSize.width / 2, y: stateMachine.position.y))
        }
        catWindow.setAnchor(anchored)
        catWindow.show(at: anchored)
        return (whisperKey, activeEdge)
    }
}
