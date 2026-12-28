import Foundation

@MainActor
final class StateScheduler {
    private var timer: Timer?

    func schedule(after interval: TimeInterval, action: @escaping @MainActor () -> Void) {
        cancel()
        let newTimer = Timer(timeInterval: interval, repeats: false) { _ in
            Task { @MainActor in
                action()
            }
        }
        newTimer.tolerance = min(5.0, max(0.2, interval * 0.1))
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
