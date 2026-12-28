import Foundation
import QuartzCore

/// High-precision, zero-allocation monotonic-clock sprite frame scheduler.
/// Creates a SINGLE `DispatchSourceTimer` per `start()` and re-schedules it in place
/// (never cancel+recreate per frame). Supports:
/// - Burst-then-Sleep resting cycles (plays 1 full breathing cycle, then sleeps 3.5–6.5s at 0 wakeups;
///   doubled automatically in macOS Low Power Mode).
/// - Occlusion pause/resume (parks timer at `.distantFuture` with 0 wakeups when window is occluded).
@MainActor
final class SpriteAnimator {
    private var timer: DispatchSourceTimer?
    private var currentAnimation: SpriteAnimation?
    private var onFrameHandler: ((Int) -> Void)?
    private var onFinishHandler: (() -> Void)?
    private var burstRestRange: ClosedRange<TimeInterval>?

    private var startTimestamp: CFTimeInterval = 0
    private var lastRenderedStep = 0
    private var lastDisplayedFrameIndex = -1
    private var playbackToken: UInt64 = 0
    private var isRestingBetweenBursts = false
    private var isOccluded = false

    func start(
        animation: SpriteAnimation,
        burstRestRange: ClosedRange<TimeInterval>? = nil,
        emitInitialFrame: Bool = true,
        onFrame: @escaping (Int) -> Void,
        onFinish: (() -> Void)? = nil
    ) {
        stop()
        let count = animation.frameCount
        guard count > 0 else {
            onFinish?()
            return
        }

        playbackToken &+= 1
        let token = playbackToken
        currentAnimation = animation
        self.burstRestRange = animation.loops ? burstRestRange : nil
        onFrameHandler = onFrame
        onFinishHandler = onFinish
        startTimestamp = CACurrentMediaTime()
        lastRenderedStep = 0
        lastDisplayedFrameIndex = 0
        isRestingBetweenBursts = false

        if emitInitialFrame {
            onFrame(0)
        }

        guard count > 1 else {
            if !animation.loops {
                let source = makeReusableTimer(token: token)
                timer = source
                let delay = max(0.016, animation.frameDuration)
                let leewayMs = max(2, Int(min(12.0, delay * 120.0)))
                source.schedule(deadline: .now() + delay, leeway: .milliseconds(leewayMs))
                source.resume()
            }
            return
        }

        let source = makeReusableTimer(token: token)
        timer = source
        if isOccluded {
            source.schedule(deadline: .distantFuture)
        } else {
            scheduleNextStepInPlace(source: source, targetStep: 1, frameDuration: max(1.0 / 60.0, animation.frameDuration))
        }
        source.resume()
    }

    func setOccluded(_ occluded: Bool) {
        guard isOccluded != occluded else { return }
        isOccluded = occluded
        guard let timer, let animation = currentAnimation, animation.frameCount > 1 else { return }
        if occluded {
            timer.schedule(deadline: .distantFuture)
        } else {
            let frameDuration = max(1.0 / 60.0, animation.frameDuration)
            isRestingBetweenBursts = false
            startTimestamp = CACurrentMediaTime() - Double(lastRenderedStep) * frameDuration
            scheduleNextStepInPlace(source: timer, targetStep: lastRenderedStep + 1, frameDuration: frameDuration)
        }
    }

    func stop() {
        playbackToken &+= 1
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        currentAnimation = nil
        burstRestRange = nil
        onFrameHandler = nil
        onFinishHandler = nil
        startTimestamp = 0
        lastRenderedStep = 0
        lastDisplayedFrameIndex = -1
        isRestingBetweenBursts = false
    }

    private func makeReusableTimer(token: UInt64) -> DispatchSourceTimer {
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleTick(token: token)
            }
        }
        return source
    }

    private func scheduleNextStepInPlace(source: DispatchSourceTimer, targetStep: Int, frameDuration: TimeInterval) {
        let targetTimestamp = startTimestamp + Double(targetStep) * frameDuration
        let delay = max(0.004, targetTimestamp - CACurrentMediaTime())
        let leewayMs = max(2, Int(min(12.0, frameDuration * 120.0)))
        source.schedule(deadline: .now() + delay, leeway: .milliseconds(leewayMs))
    }

    private func handleTick(token: UInt64) {
        guard let animation = currentAnimation,
              let timer,
              playbackToken == token,
              !isOccluded else { return }

        let count = animation.frameCount
        if count <= 1 {
            let finish = onFinishHandler
            stop()
            finish?()
            return
        }

        let frameDuration = max(1.0 / 60.0, animation.frameDuration)

        // Waking from a Burst-then-Sleep rest window: start a fresh single breathing cycle.
        if isRestingBetweenBursts {
            isRestingBetweenBursts = false
            startTimestamp = CACurrentMediaTime()
            lastRenderedStep = 0
            if lastDisplayedFrameIndex != 0 {
                lastDisplayedFrameIndex = 0
                onFrameHandler?(0)
            }
            scheduleNextStepInPlace(source: timer, targetStep: 1, frameDuration: frameDuration)
            return
        }

        let elapsed = max(0, CACurrentMediaTime() - startTimestamp)
        let exactStep = Int(floor(elapsed / frameDuration + 0.0001))

        let nextStep: Int
        if exactStep <= lastRenderedStep {
            nextStep = lastRenderedStep + 1
        } else if exactStep - lastRenderedStep > 3 {
            nextStep = lastRenderedStep + 1
            startTimestamp = CACurrentMediaTime() - Double(nextStep) * frameDuration
        } else {
            nextStep = exactStep
        }

        if nextStep >= count {
            if !animation.loops {
                let finish = onFinishHandler
                stop()
                finish?()
                return
            }

            if let restRange = burstRestRange {
                // Finished 1 full breathing burst: settle on frame 0 and sleep with 0 CPU wakeups.
                isRestingBetweenBursts = true
                lastRenderedStep = 0
                if lastDisplayedFrameIndex != 0 {
                    lastDisplayedFrameIndex = 0
                    onFrameHandler?(0)
                }
                let baseRest = TimeInterval.random(in: restRange)
                let multiplier: TimeInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 2.0 : 1.0
                let restDelay = baseRest * multiplier
                timer.schedule(deadline: .now() + restDelay, leeway: .milliseconds(250))
                return
            }
        }

        lastRenderedStep = nextStep
        let frameIndex = animation.loops ? (nextStep % count) : min(nextStep, count - 1)
        if frameIndex != lastDisplayedFrameIndex {
            lastDisplayedFrameIndex = frameIndex
            onFrameHandler?(frameIndex)
        }
        scheduleNextStepInPlace(source: timer, targetStep: nextStep + 1, frameDuration: frameDuration)
    }
}
