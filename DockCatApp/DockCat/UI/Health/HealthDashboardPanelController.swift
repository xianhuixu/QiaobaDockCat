import AppKit
import SwiftUI

@MainActor
final class HealthDashboardPanelController: NSObject {
    private let manager: HealthCenterManager
    private let panelSize = NSSize(width: 500, height: 600)
    private var panel: HealthDashboardPanel?

    init(manager: HealthCenterManager) {
        self.manager = manager
        super.init()
    }

    func show(relativeTo anchorFrame: NSRect? = nil) {
        let target = ensurePanel()
        position(target, relativeTo: anchorFrame)
        NSApp.activate(ignoringOtherApps: true)
        target.makeKeyAndOrderFront(nil)
        target.orderFrontRegardless()
    }

    func toggle(relativeTo anchorFrame: NSRect? = nil) {
        if panel?.isVisible == true {
            hide()
        } else {
            show(relativeTo: anchorFrame)
        }
    }

    func hide() {
        // Completely tear down SwiftUI view hierarchy so all 6 1Hz TimelineViews & NSVisualEffectView stop cleanly.
        panel?.makeFirstResponder(nil)
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil
    }

    private func ensurePanel() -> HealthDashboardPanel {
        if let panel { return panel }

        let newPanel = HealthDashboardPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.title = "乔巴健康中心"
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.titlebarSeparatorStyle = .none
        newPanel.isMovableByWindowBackground = true
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isReleasedWhenClosed = false
        newPanel.isFloatingPanel = true
        newPanel.becomesKeyOnlyIfNeeded = false
        newPanel.hidesOnDeactivate = false
        newPanel.worksWhenModal = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.animationBehavior = .utilityWindow
        newPanel.appearance = NSAppearance(named: .darkAqua)
        for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            newPanel.standardWindowButton(buttonType)?.isHidden = true
        }

        let hosting = NSHostingController(
            rootView: HealthDashboardView(manager: manager) { [weak self] in
                self?.hide()
            }
        )
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        newPanel.contentViewController = hosting
        newPanel.setContentSize(panelSize)
        newPanel.onCancel = { [weak self] in
            self?.hide()
        }
        panel = newPanel
        return newPanel
    }

    private func position(_ panel: NSPanel, relativeTo anchorFrame: NSRect?) {
        let size = panel.frame.size
        guard let anchor = anchorFrame else {
            let screen = NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            panel.setFrameOrigin(NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2
            ))
            return
        }

        let anchorPoint = NSPoint(x: anchor.midX, y: anchor.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(anchorPoint) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let spacing: CGFloat = 10

        var originX = anchor.midX - size.width / 2
        var originY: CGFloat
        if anchor.midY > visible.maxY - 50 {
            originY = anchor.minY - size.height - spacing
        } else if anchor.maxY + spacing + size.height <= visible.maxY {
            originY = anchor.maxY + spacing
        } else if anchor.minY - spacing - size.height >= visible.minY {
            originY = anchor.minY - spacing - size.height
        } else {
            originY = visible.midY - size.height / 2
        }

        let minX = visible.minX + 8
        let maxX = max(minX, visible.maxX - size.width - 8)
        let minY = visible.minY + 8
        let maxY = max(minY, visible.maxY - size.height - 8)
        originX = min(maxX, max(minX, originX))
        originY = min(maxY, max(minY, originY))
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }
}

@MainActor
private final class HealthDashboardPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private struct HealthDashboardView: View {
    @ObservedObject var manager: HealthCenterManager
    let onClose: () -> Void

    var body: some View {
        ZStack {
            HealthDashboardGlassBackground(cornerRadius: 26)
                .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.28, green: 0.65, blue: 1.0).opacity(0.16),
                    Color(red: 0.75, green: 0.39, blue: 0.98).opacity(0.08),
                    Color.clear
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 9) {
                header
                todayCard
                pomodoroCard
                reminderSectionHeader
                remindersList
            }
            .padding(.horizontal, 20)
            .padding(.top, 17)
            .padding(.bottom, 15)
        }
        .frame(width: 500, height: 600)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.40), .white.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.99, green: 0.48, blue: 0.58),
                                Color(red: 0.98, green: 0.70, blue: 0.38)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 35, height: 35)
            .shadow(color: Color(red: 0.99, green: 0.45, blue: 0.55).opacity(0.35), radius: 8, y: 3)

            VStack(alignment: .leading, spacing: 1) {
                Text("乔巴健康中心")
                    .font(.system(size: 19, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                Text(manager.isSuspended
                     ? "\(manager.suspensionStatusText)，健康计时已暂停"
                     : "把照顾自己，变成一件甜甜的小事")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(manager.isSuspended ? Color(red: 0.45, green: 0.85, blue: 0.95) : .white.opacity(0.56))
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white.opacity(0.72))
                    .frame(width: 27, height: 27)
                    .background(Circle().fill(Color.white.opacity(0.10)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .help("收起健康中心")
            .accessibilityLabel("关闭健康中心")
        }
        .frame(height: 35)
    }

    private var todayCard: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(spacing: 0) {
                Text("\(manager.totalCheckInsToday())")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                Text("今日健康打卡")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.68))
            }
            .frame(width: 90, height: 72)
            .background(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.99, green: 0.43, blue: 0.55).opacity(0.82),
                                Color(red: 0.98, green: 0.63, blue: 0.34).opacity(0.78)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text("今天也在好好照顾自己")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                    Spacer(minLength: 2)
                    Toggle("免打扰", isOn: quietHoursEnabledBinding)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                        .fixedSize()
                }

                HStack(spacing: 4) {
                    ForEach(HealthReminderKind.allCases) { kind in
                        let count = manager.checkInCount(for: kind)
                        HStack(spacing: 2) {
                            Image(systemName: kind.symbolName)
                                .font(.system(size: 8.5, weight: .bold))
                            Text("\(count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .monospacedDigit()
                        }
                        .foregroundColor(kind.healthTint)
                        .padding(.horizontal, 5)
                        .frame(height: 19)
                        .background(Capsule().fill(kind.healthTint.opacity(0.15)))
                        .overlay(Capsule().strokeBorder(kind.healthTint.opacity(0.22), lineWidth: 0.8))
                        .help("\(kind.title)：今日 \(count) 次")
                    }
                }

                HStack(spacing: 5) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(red: 0.69, green: 0.65, blue: 1.0))
                    Text("安静时段")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.58))
                    QuietHourMenu(hour: manager.config.quietHours.startHour) { hour in
                        manager.setQuietHoursStartHour(hour)
                    }
                    Text("—")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.30))
                    QuietHourMenu(hour: manager.config.quietHours.endHour) { hour in
                        manager.setQuietHoursEndHour(hour)
                    }
                    .disabled(!manager.config.quietHours.enabled)
                    if manager.config.quietHours.enabled && manager.isQuietHoursActive() {
                        Text("生效中")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(Color(red: 0.78, green: 0.72, blue: 1.0))
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(Capsule().fill(Color(red: 0.55, green: 0.45, blue: 0.98).opacity(0.24)))
                    }
                }
                .opacity(manager.config.quietHours.enabled ? 1 : 0.64)
            }
        }
        .padding(11)
        .background(HealthCardSurface(cornerRadius: 20))
    }

    private var pomodoroCard: some View {
        HStack(spacing: 15) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.10), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: pomodoroProgress)
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: pomodoroGradientColors),
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.28), value: pomodoroProgress)
                VStack(spacing: 0) {
                    Text(manager.formattedPomodoroRemaining())
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.58)
                    Text(manager.pomodoroPhase.title)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.54))
                }
                .frame(width: 70)
            }
            .frame(width: 92, height: 92)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("番茄钟，\(manager.pomodoroPhase.title)，剩余 \(manager.formattedPomodoroRemaining())")

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("专注番茄钟")
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text("今日 \(manager.todayRecord.pomodoroCompleted) 轮")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(red: 1.0, green: 0.76, blue: 0.76))
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(Capsule().fill(Color(red: 0.98, green: 0.42, blue: 0.55).opacity(0.22)))
                    Spacer(minLength: 0)
                }

                Text(pomodoroSubtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Button {
                        manager.startPomodoroFocus()
                    } label: {
                        Label("专注 \(manager.config.pomodoroFocusMinutes) 分", systemImage: "play.fill")
                    }
                    .buttonStyle(
                        HealthPillButtonStyle(
                            tint: Color(red: 0.96, green: 0.39, blue: 0.55),
                            prominent: true
                        )
                    )
                    .help("开始番茄专注")

                    Button {
                        manager.startPomodoroBreak()
                    } label: {
                        Label("休息 \(manager.config.pomodoroBreakMinutes) 分", systemImage: "moon.fill")
                    }
                    .buttonStyle(
                        HealthPillButtonStyle(
                            tint: Color(red: 0.45, green: 0.70, blue: 0.98),
                            prominent: false
                        )
                    )
                    .help("开始休息")

                    Button("停止") {
                        manager.stopPomodoro()
                    }
                    .buttonStyle(
                        HealthPillButtonStyle(
                            tint: Color.white.opacity(0.18),
                            prominent: false
                        )
                    )
                    .disabled(manager.pomodoroPhase == .idle)
                    .opacity(manager.pomodoroPhase == .idle ? 0.42 : 1)
                    .help("停止番茄钟")
                }

                HStack(spacing: 12) {
                    Stepper(value: pomodoroFocusBinding, in: 5...180, step: 5) {
                        Text("专注 \(manager.config.pomodoroFocusMinutes) 分")
                    }
                    Stepper(value: pomodoroBreakBinding, in: 1...60, step: 1) {
                        Text("休息 \(manager.config.pomodoroBreakMinutes) 分")
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white.opacity(0.76))
                .monospacedDigit()
                .disabled(manager.pomodoroPhase != .idle)
                .opacity(manager.pomodoroPhase != .idle ? 0.54 : 1)
                .help(manager.pomodoroPhase == .idle ? "自定义专注和休息时长" : "先结束当前番茄钟，再调节时长")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(11)
        .background(HealthCardSurface(cornerRadius: 20))
    }

    private var reminderSectionHeader: some View {
        HStack(spacing: 8) {
            Text("健康提醒")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Text(manager.isSuspended ? "已随\(manager.suspensionStatusText)暂停，恢复使用后自动继续" : "熄屏/休眠/锁屏时自动暂停")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white.opacity(0.46))
            Spacer(minLength: 0)
            Toggle("总开关", isOn: masterEnabledBinding)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white.opacity(0.68))
                .fixedSize()
        }
        .frame(height: 22)
    }

    private var remindersList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 8) {
                ForEach(HealthReminderKind.allCases) { kind in
                    HealthReminderRow(manager: manager, kind: kind)
                }
            }
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pomodoroProgress: CGFloat {
        guard manager.pomodoroPhase != .idle, manager.pomodoroTotalSeconds > 0 else { return 0 }
        let fraction = 1 - Double(manager.pomodoroRemainingSeconds) / Double(manager.pomodoroTotalSeconds)
        return CGFloat(min(1, max(0, fraction)))
    }

    private var pomodoroGradientColors: [Color] {
        switch manager.pomodoroPhase {
        case .breaking:
            return [
                Color(red: 0.32, green: 0.77, blue: 0.98),
                Color(red: 0.40, green: 0.90, blue: 0.74),
                Color(red: 0.32, green: 0.77, blue: 0.98)
            ]
        case .focusing, .idle:
            return [
                Color(red: 0.98, green: 0.41, blue: 0.55),
                Color(red: 1.0, green: 0.72, blue: 0.37),
                Color(red: 0.98, green: 0.41, blue: 0.55)
            ]
        }
    }

    private var pomodoroSubtitle: String {
        if manager.isSuspended {
            return manager.pomodoroPhase == .idle
                ? "\(manager.suspensionStatusText)，健康提醒已同步暂停。"
                : "\(manager.suspensionStatusText)，番茄钟剩余时间已冻结。"
        }
        switch manager.pomodoroPhase {
        case .idle: return "一次只做一件事，剩下的交给乔巴。"
        case .focusing: return "乔巴正在旁边乖乖压书，陪你进入心流。"
        case .breaking: return "放下屏幕，伸个懒腰，喝口水再回来。"
        }
    }

    private var masterEnabledBinding: Binding<Bool> {
        Binding(
            get: { manager.config.masterEnabled },
            set: { manager.setMasterEnabled($0) }
        )
    }

    private var quietHoursEnabledBinding: Binding<Bool> {
        Binding(
            get: { manager.config.quietHours.enabled },
            set: { manager.setQuietHoursEnabled($0) }
        )
    }

    private var pomodoroFocusBinding: Binding<Int> {
        Binding(
            get: { manager.config.pomodoroFocusMinutes },
            set: { manager.setPomodoroFocusMinutes($0) }
        )
    }

    private var pomodoroBreakBinding: Binding<Int> {
        Binding(
            get: { manager.config.pomodoroBreakMinutes },
            set: { manager.setPomodoroBreakMinutes($0) }
        )
    }
}

private struct HealthReminderRow: View {
    @ObservedObject var manager: HealthCenterManager
    let kind: HealthReminderKind

    private var rule: HealthReminderRule {
        manager.rule(for: kind) ?? HealthReminderRule(kind: kind)
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(kind.healthTint.opacity(0.20))
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(kind.healthTint)
                }
                .frame(width: 32, height: 32)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(kind.healthTint.opacity(0.24), lineWidth: 0.8)
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(kind.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.94))
                        if manager.activeAlert == kind {
                            Text("提醒中")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .frame(height: 15)
                                .background(Capsule().fill(kind.healthTint.opacity(0.82)))
                        }
                    }
                    HStack(spacing: 3) {
                        Text("下次")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.40))
                        HealthReminderCountdownText(manager: manager, kind: kind)
                            .foregroundColor(
                                manager.activeAlert == kind
                                    ? kind.healthTint
                                    : Color.white.opacity(0.66)
                            )
                        Text("· 今日 \(manager.checkInCount(for: kind)) 次")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.40))
                            .monospacedDigit()
                    }
                }

                Spacer(minLength: 2)

                HealthIntervalStepper(manager: manager, kind: kind, currentMinutes: rule.intervalMinutes)

                Toggle("", isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(kind.healthTint)
                    .accessibilityLabel("\(kind.title)提醒开关")
            }

            HStack(spacing: 6) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(kind.healthTint.opacity(0.82))
                    .frame(width: 12)

                TextField("自定义文案（留空则用乔巴的悄悄话）", text: customMessageBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .frame(height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.17))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
                    )

                Button("打卡") {
                    manager.completeReminder(kind)
                }
                .buttonStyle(
                    HealthPillButtonStyle(
                        tint: kind.healthTint,
                        prominent: true,
                        height: 25,
                        horizontalPadding: 9
                    )
                )
                .help("记录一次今日打卡并重新计时")

                Button("试看提醒") {
                    manager.triggerNow(kind)
                }
                .buttonStyle(
                    HealthPillButtonStyle(
                        tint: kind.healthTint.opacity(0.55),
                        prominent: false,
                        height: 25,
                        horizontalPadding: 9
                    )
                )
                .help("立即让乔巴说一句并预览提醒")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(manager.activeAlert == kind ? 0.105 : 0.058))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    manager.activeAlert == kind
                        ? kind.healthTint.opacity(0.58)
                        : Color.white.opacity(0.085),
                    lineWidth: 1
                )
        )
        .opacity(rule.enabled && manager.config.masterEnabled ? 1 : 0.68)
        .animation(.easeInOut(duration: 0.2), value: manager.activeAlert)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { manager.rule(for: kind)?.enabled ?? false },
            set: { manager.setRuleEnabled(kind, enabled: $0) }
        )
    }

    private var customMessageBinding: Binding<String> {
        Binding(
            get: { manager.rule(for: kind)?.customMessage ?? "" },
            set: { manager.setRuleCustomMessage(kind, message: $0) }
        )
    }
}

private struct HealthReminderCountdownText: View {
    @ObservedObject var manager: HealthCenterManager
    let kind: HealthReminderKind

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1.0)) { _ in
            Text(manager.formattedRemainingTime(for: kind))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

private struct HealthIntervalStepper: View {
    @ObservedObject var manager: HealthCenterManager
    let kind: HealthReminderKind
    let currentMinutes: Int

    var body: some View {
        HStack(spacing: 3) {
            stepButton(systemName: "minus", isDisabled: currentMinutes <= 1) {
                manager.setRuleIntervalMinutes(kind, minutes: max(1, currentMinutes - 5))
            }
            Text("\(currentMinutes) 分")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.72))
                .frame(minWidth: 37)
                .lineLimit(1)
            stepButton(systemName: "plus", isDisabled: currentMinutes >= 240) {
                manager.setRuleIntervalMinutes(kind, minutes: min(240, currentMinutes + 5))
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.065)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.8))
    }

    private func stepButton(
        systemName: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 8.5, weight: .heavy))
                .foregroundColor(.white.opacity(isDisabled ? 0.25 : 0.72))
                .frame(width: 19, height: 19)
                .background(Circle().fill(Color.white.opacity(isDisabled ? 0.02 : 0.075)))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(systemName == "plus" ? "增加提醒间隔" : "减少提醒间隔")
    }
}

private struct QuietHourMenu: View {
    let hour: Int
    let onSelect: (Int) -> Void

    var body: some View {
        Menu {
            ForEach(0..<24, id: \.self) { candidate in
                Button(String(format: "%02d:00", candidate)) {
                    onSelect(candidate)
                }
            }
        } label: {
            Text(String(format: "%02d:00", hour))
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.88))
                .padding(.horizontal, 7)
                .frame(height: 21)
                .background(Capsule().fill(Color.white.opacity(0.10)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("安静时段")
    }
}

private struct HealthCardSurface: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white.opacity(0.068))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.055), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.24), .white.opacity(0.07)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }
}

private struct HealthPillButtonStyle: ButtonStyle {
    let tint: Color
    let prominent: Bool
    var height: CGFloat = 26
    var horizontalPadding: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .foregroundColor(prominent ? .white : .white.opacity(0.88))
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                Capsule()
                    .fill(prominent ? tint : Color.white.opacity(0.10))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        prominent ? Color.white.opacity(0.24) : Color.white.opacity(0.12),
                        lineWidth: 0.8
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct HealthDashboardGlassBackground: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.isEmphasized = false
        updateLayer(view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        updateLayer(nsView)
    }

    private func updateLayer(_ view: NSVisualEffectView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }
}

private extension HealthReminderKind {
    var healthTint: Color {
        switch self {
        case .water:
            return Color(red: 0.31, green: 0.70, blue: 1.0)
        case .movement:
            return Color(red: 1.0, green: 0.63, blue: 0.32)
        case .eyeRest:
            return Color(red: 0.27, green: 0.82, blue: 0.77)
        case .neckStretch:
            return Color(red: 0.98, green: 0.48, blue: 0.65)
        case .postureBreath:
            return Color(red: 0.68, green: 0.55, blue: 1.0)
        case .custom:
            return Color(red: 1.0, green: 0.77, blue: 0.30)
        }
    }
}
