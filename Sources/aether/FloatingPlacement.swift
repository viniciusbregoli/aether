import AetherCore
import Foundation

/// One outstanding request per window. AX can be unavailable during a workspace transition.
final class FloatingPlacement {
    private(set) var saved: CGRect?
    private(set) var pending = false
    private var generation = 0
    private let schedule: (@escaping () -> Void) -> Void

    init(schedule: @escaping (@escaping () -> Void) -> Void = { retry in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: retry)
    }) {
        self.schedule = schedule
    }

    func park(live: CGRect?, animationTarget: CGRect?) {
        cancel()
        // An interrupted toggle or slide has already chosen the on-screen destination.
        saved = animationTarget ?? live
    }

    func cancel() {
        generation += 1
        pending = false
    }

    /// A missing destination cancels the request. A missing frame or rejected write can recover.
    func request(bundleId: String, restoring: Bool, screen: @escaping () -> CGRect?, live: @escaping () -> CGRect?,
                 place: @escaping (CGRect) -> Bool, failed: @escaping () -> Void = {}) {
        cancel()
        let token = generation
        func attempt(_ remaining: Int) {
            guard generation == token else { return }
            guard let destination = screen() else { return cancel() }
            let frame = live()
            if let target = floatingDestination(saved: restoring ? saved : frame, live: frame,
                                                 bundleId: bundleId, screen: destination), place(target) {
                pending = false
                return
            }
            pending = false
            guard remaining > 0 else { return failed() }
            pending = true
            schedule { attempt(remaining - 1) }
        }
        attempt(3)
    }
}
