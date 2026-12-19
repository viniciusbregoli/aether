import ApplicationServices
import Foundation
import Testing
@testable import aether
import AetherCore

/// A window element of no app: AX writes to it fail, which the animator ignores.
private func detachedWindow() -> Window {
    Window(id: 1, pid: 0, bundleId: "test", ax: AXUIElementCreateSystemWide())
}

// On the main actor, like aether, so the display link can't run frames while the test sleeps.
@MainActor @Test func glideClockStartsAtTheFirstFrame() throws {
    // The user's config could turn animations off or make them very short.
    let saved = config
    config = try Settings.parse(defaultConfig)
    defer { config = saved }
    let animator = Animator()
    let window = detachedWindow()
    animator.animate(window, from: CGRect(x: -1000, y: 0, width: 400, height: 300),
                     to: CGRect(x: 0, y: 0, width: 400, height: 300))
    // Work between setting up a glide and its first frame doesn't use up the glide.
    usleep(50_000)
    #expect(animator.remaining == config.animationDuration)
    animator.startPending()
    #expect(animator.isBusy)
    #expect(animator.remaining < config.animationDuration)
    #expect(animator.remaining > config.animationDuration - 0.05)
    animator.cancel(window.id)
    #expect(!animator.isBusy)
}
