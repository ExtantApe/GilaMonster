import Foundation

/// A main-thread timer that also fires while a quit waits (K943 review). `Timer.scheduledTimer` runs in the default
/// mode only, and a quit that answers `.terminateLater` runs the loop in the modal-panel mode, so such a timer would
/// never fire while the quit waits. Added for the common modes, it fires in both. Used only by the quit panel.
public enum CommonModeTimer {
    @MainActor public static func every(_ interval: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
