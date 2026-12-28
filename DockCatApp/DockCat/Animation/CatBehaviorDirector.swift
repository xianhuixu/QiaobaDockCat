import AppKit
import Foundation

enum SpontaneousAction: CaseIterable {
    case stretch
    case yawn
    case pounceCrouch
    case noseLick
    case groomPaw
    case tailSwish
    case sitWatch
    case curledSleep
    case bellySunbath
    case happyHop
}

enum QiaobaActionWhispers {
    static let lines: [String: [String]] = [
        "petted": [
            "呼噜呼噜，摸头技术不错嘛",
            "就、就再摸一下下哦",
            "铲屎官的手，是暖和的"
        ],
        "stretch": [
            "伸个懒腰，骨头咔啦咔啦",
            "懒腰伸完，腿长一米八",
            "唔——把困意都拉出去"
        ],
        "yawn": [
            "哈啊——才不是困，是嘴巴痒",
            "打哈欠是会被传染的，喵",
            "嘴巴张这么大，都没人夸"
        ],
        "pounceCrouch": [
            "尾巴压低……目标锁定",
            "那只鼠标，别再动了",
            "三、二、一——假装没扑"
        ],
        "noseLick": [
            "鼻子有点干，舔舔",
            "舔鼻子不是馋，是优雅",
            "嘿嘿，被本喵可爱到了吧"
        ],
        "groomPaw": [
            "爪爪要舔得干干净净",
            "洗脸可是很讲究的工序",
            "本喵的颜值，全靠打理"
        ],
        "playPaw": [
            "空气里有小虫子，拍它",
            "爪子举高高，看招",
            "抓不到，但是姿势要帅"
        ],
        "sleepy": [
            "团成球球，充电五分钟",
            "肚皮翻给你看，就一眼哦",
            "困了困了，替本喵关灯"
        ],
        "edgeClimb": [
            "边缘探险，朕的专属赛道",
            "贴墙走，谁也不爱",
            "爬高点，俯瞰铲屎官"
        ],
        "ceilingWalk": [
            "天花板上，重力不存在",
            "倒挂金钩，轻轻松松",
            "上面空气果然更新鲜"
        ],
        "tailSwish": [
            "尾巴摇摆，心情不坏",
            "尾巴画的圈比你圆",
            "坐累了，甩甩大尾巴"
        ],
        "happyBop": [
            "跟着节拍，脑袋摇摆",
            "摇头晃脑，超有节奏感",
            "这歌不错，朕准了"
        ]
    ]

    static func randomLine(for key: String) -> String? {
        lines[key]?.randomElement()
    }
}

/// Schedules spontaneous personality moments for Qiaoba during idle strolling/resting.
/// Uses a single low-power coalesced Timer (tolerance = 3s) and never interrupts
/// dragging, dialogues, outings, Kimi thinking, Pomodoro focus, or transient bubbles.
@MainActor
final class CatBehaviorDirector {
    var onTriggerAction: ((SpontaneousAction, TimeInterval) -> Void)?
    var onFinishAction: (() -> Void)?

    private let minInterval: TimeInterval = 24
    private let maxInterval: TimeInterval = 46
    private let actionDurationRange: ClosedRange<TimeInterval> = 3.4...5.4

    private var scheduleTimer: Timer?
    private var finishTimer: Timer?
    private var isPaused = false
    private var isInterruptible = true
    private(set) var isRunningAction = false
    private var lastSpontaneous: SpontaneousAction?
    private var lastPetReaction: SpontaneousAction?
    private var lastPlayAction: SpontaneousAction?

    func start() {
        isPaused = false
        scheduleNext()
    }

    func setInterruptible(_ interruptible: Bool) {
        isInterruptible = interruptible
        if !interruptible {
            cancelAllTimers()
            isRunningAction = false
        } else if scheduleTimer == nil && !isRunningAction && !isPaused {
            scheduleNext()
        }
    }

    func pause() {
        isPaused = true
        cancelAllTimers()
        isRunningAction = false
    }

    func resume() {
        isPaused = false
        if scheduleTimer == nil && !isRunningAction && isInterruptible {
            scheduleNext()
        }
    }

    /// Manually trigger a specific or random playful action right now (e.g., from petting or menu).
    func triggerManualAction(_ action: SpontaneousAction, duration: TimeInterval = 4.0) {
        guard !isPaused else { return }
        cancelAllTimers()
        isRunningAction = true
        lastSpontaneous = action
        onTriggerAction?(action, duration)
        armFinishTimer(after: duration)
    }

    func randomPetReaction() -> SpontaneousAction {
        let pool = Self.petFriendlyActions.filter { $0 != lastPetReaction }
        let pick = pool.randomElement() ?? .happyHop
        lastPetReaction = pick
        return pick
    }

    func randomPlayAction() -> SpontaneousAction {
        let pool = Self.playActions.filter { $0 != lastPlayAction }
        let pick = pool.randomElement() ?? .pounceCrouch
        lastPlayAction = pick
        return pick
    }

    private static let petFriendlyActions: [SpontaneousAction] = [
        .happyHop, .groomPaw, .stretch, .yawn, .bellySunbath, .sitWatch
    ]

    private static let playActions: [SpontaneousAction] = [
        .pounceCrouch, .groomPaw, .stretch, .yawn, .happyHop, .curledSleep, .bellySunbath, .sitWatch
    ]

    private func scheduleNext() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        guard !isPaused, isInterruptible, !isRunningAction else { return }

        let interval = TimeInterval.random(in: minInterval...maxInterval)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fireIfAllowed()
            }
        }
        timer.tolerance = 3.0
        RunLoop.main.add(timer, forMode: .common)
        scheduleTimer = timer
    }

    private func fireIfAllowed() {
        scheduleTimer = nil
        guard !isPaused, isInterruptible, !isRunningAction else {
            scheduleNext()
            return
        }

        let pool = SpontaneousAction.allCases.filter { $0 != lastSpontaneous }
        let action = pool.randomElement() ?? .stretch
        let duration = TimeInterval.random(in: actionDurationRange)

        isRunningAction = true
        lastSpontaneous = action
        onTriggerAction?(action, duration)
        armFinishTimer(after: duration)
    }

    private func armFinishTimer(after duration: TimeInterval) {
        finishTimer?.invalidate()
        let timer = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finishAction()
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        finishTimer = timer
    }

    private func finishAction() {
        finishTimer = nil
        guard isRunningAction else { return }
        isRunningAction = false
        onFinishAction?()
        scheduleNext()
    }

    private func cancelAllTimers() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        finishTimer?.invalidate()
        finishTimer = nil
    }
}

@MainActor
final class TypingQuietMonitor {
    var onTypingActiveChanged: ((Bool) -> Void)?
    private(set) var isTypingActive = false

    private let quietInterval: TimeInterval
    private var quietTimer: Timer?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(quietInterval: TimeInterval = 5.0) {
        self.quietInterval = quietInterval
    }

    func start() {
        guard localMonitor == nil, globalMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.noteKeyDown()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.noteKeyDown()
            }
        }
    }

    func stop() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        quietTimer?.invalidate()
        quietTimer = nil
        isTypingActive = false
    }

    private func noteKeyDown() {
        quietTimer?.invalidate()
        let timer = Timer(timeInterval: quietInterval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.endTypingQuiet()
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        quietTimer = timer

        guard !isTypingActive else { return }
        isTypingActive = true
        onTypingActiveChanged?(true)
    }

    private func endTypingQuiet() {
        quietTimer?.invalidate()
        quietTimer = nil
        guard isTypingActive else { return }
        isTypingActive = false
        onTypingActiveChanged?(false)
    }
}
