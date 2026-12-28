import AppKit
import CoreGraphics
import Foundation

@MainActor
final class SystemActivityMonitor {
    var onReasonsChanged: ((Set<HealthSuspensionReason>) -> Void)?

    private(set) var activeReasons: Set<HealthSuspensionReason> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    private var isRunning: Bool { !workspaceTokens.isEmpty }

    func start() {
        guard !isRunning else { return }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            observeWorkspace(workspaceCenter, name: NSWorkspace.screensDidSleepNotification) { monitor in
                monitor.setReason(.displaySleep, active: true)
            },
            observeWorkspace(workspaceCenter, name: NSWorkspace.screensDidWakeNotification) { monitor in
                monitor.setReason(.displaySleep, active: false)
                monitor.setReason(.screenSaver, active: false)
                monitor.syncSessionLockState()
            },
            observeWorkspace(workspaceCenter, name: NSWorkspace.willSleepNotification) { monitor in
                monitor.setReason(.systemSleep, active: true)
            },
            observeWorkspace(workspaceCenter, name: NSWorkspace.didWakeNotification) { monitor in
                monitor.setReason(.systemSleep, active: false)
                monitor.syncSessionLockState()
            },
            observeWorkspace(workspaceCenter, name: NSWorkspace.sessionDidResignActiveNotification) { monitor in
                monitor.setReason(.sessionInactive, active: true)
            },
            observeWorkspace(workspaceCenter, name: NSWorkspace.sessionDidBecomeActiveNotification) { monitor in
                monitor.setReason(.sessionInactive, active: false)
                monitor.setReason(.screenSaver, active: false)
            }
        ]

        let distributedCenter = DistributedNotificationCenter.default()
        distributedTokens = [
            observeDistributed(distributedCenter, name: "com.apple.screensaver.didstart") { monitor in
                monitor.setReason(.screenSaver, active: true)
            },
            observeDistributed(distributedCenter, name: "com.apple.screensaver.didstop") { monitor in
                monitor.setReason(.screenSaver, active: false)
            },
            observeDistributed(distributedCenter, name: "com.apple.screenIsLocked") { monitor in
                monitor.setReason(.sessionInactive, active: true)
            },
            observeDistributed(distributedCenter, name: "com.apple.screenIsUnlocked") { monitor in
                monitor.setReason(.sessionInactive, active: false)
                monitor.setReason(.screenSaver, active: false)
            }
        ]

        syncSessionLockState()
        onReasonsChanged?(activeReasons)
    }

    func stop() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            workspaceCenter.removeObserver(token)
        }
        workspaceTokens.removeAll()

        let distributedCenter = DistributedNotificationCenter.default()
        for token in distributedTokens {
            distributedCenter.removeObserver(token)
        }
        distributedTokens.removeAll()
    }

    private func observeWorkspace(
        _ center: NotificationCenter,
        name: Notification.Name,
        handler: @escaping @MainActor (SystemActivityMonitor) -> Void
    ) -> NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
    }

    private func observeDistributed(
        _ center: DistributedNotificationCenter,
        name: String,
        handler: @escaping @MainActor (SystemActivityMonitor) -> Void
    ) -> NSObjectProtocol {
        center.addObserver(
            forName: Notification.Name(name),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
    }

    private func setReason(_ reason: HealthSuspensionReason, active: Bool) {
        var updated = activeReasons
        if active {
            updated.insert(reason)
        } else {
            updated.remove(reason)
        }
        guard updated != activeReasons else { return }
        activeReasons = updated
        onReasonsChanged?(activeReasons)
    }

    private func syncSessionLockState() {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return }
        let onConsole = Self.boolFlag(session["kCGSSessionOnConsoleKey"], defaultValue: true)
        let screenLocked = Self.boolFlag(session["CGSSessionScreenIsLocked"], defaultValue: false)
        setReason(.sessionInactive, active: screenLocked || !onConsole)
    }

    private static func boolFlag(_ value: Any?, defaultValue: Bool) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return defaultValue
    }
}
