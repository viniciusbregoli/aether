import AetherCore
import AppKit

/// Animates windows by writing AX position every display frame (~0.2 ms per call) and the size
/// only at the halfway point and the end, since a resize makes the app relayout (~7-20 ms).
/// Same approach as glide and rift; needs no SIP changes.
final class Animator: NSObject {
    private struct Animation {
        let window: Window
        let from: CGRect
        let to: CGRect
        /// Set by the first frame, not by `animate`: the caller usually has more main-thread work
        /// (focusing, the rest of the layout) before frames can run, and a clock started earlier
        /// would make the first visible frame skip a large part of the glide.
        var start: CFTimeInterval?
        let duration: Double
        let curve: AnimationCurve
        var resized = false
        let completion: (() -> Void)?

        func progress(at now: CFTimeInterval) -> Double {
            start.map { (now - $0) / duration } ?? 0
        }

        func rect(at now: CFTimeInterval) -> CGRect {
            lerp(from, to, curve.value(at: progress(at: now)))
        }
    }

    private var animations: [CGWindowID: Animation] = [:]
    /// Apps that had AXEnhancedUserInterface on when one of their windows started moving.
    /// Assistive tools turn it on (Zen and Finder had it), and then the app animates every position
    /// write itself, trailing behind ours; it stays off until the app's last animation ends.
    private var enhanced: Set<pid_t> = []
    private var link: CADisplayLink?
    /// Called with every frame a window is moved to, so overlays (the border) can follow.
    var onFrame: ((CGWindowID, CGRect) -> Void)?

    func isAnimating(_ id: CGWindowID) -> Bool { animations[id] != nil }
    var isBusy: Bool { !animations.isEmpty }
    /// Seconds until the last running glide ends.
    var remaining: Double {
        let now = CACurrentMediaTime()
        return animations.values.map { $0.duration * (1 - min(1, $0.progress(at: now))) }.max() ?? 0
    }
    func target(of id: CGWindowID) -> CGRect? { animations[id]?.to }

    /// `from` pre-positions the window (used for slide-ins); nil starts from where it is now.
    /// A new animation on the same window replaces the old one and drops its completion.
    func animate(_ window: Window, from: CGRect? = nil, to: CGRect, completion: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        // Position glides, but size only changes at the resize write: start from the size the window has.
        let inFlight = animations[window.id].map { a in
            CGRect(origin: a.rect(at: now).origin, size: a.resized ? a.to.size : a.from.size)
        }
        guard let start = from ?? inFlight ?? window.frame, start != to,
              config.animationsEnabled, config.animationDuration > 0 else {
            animations[window.id] = nil
            restoreEnhanced(window.pid)
            // Every relayout lands here for windows that didn't move; skip the AX writes for those.
            if from != nil || inFlight != nil || window.frame != to { window.setFrame(to) }
            onFrame?(window.id, to)
            completion?()
            return
        }
        disableEnhanced(window.pid)
        // A parked window can have another size than the one it slides in with; sizing it while it is
        // still off screen leaves only position writes for the slide. Usually it kept its size, and a
        // move alone spares the app a relayout.
        if let from {
            if window.frame?.size == from.size { window.setPosition(from.origin) } else { window.setFrame(from) }
        }
        let shrinking = resizesAtStart(from: start, to: to)
        if shrinking { window.setSize(to.size) }
        animations[window.id] = Animation(window: window, from: start, to: to, start: nil,
                                           duration: config.animationDuration, curve: config.animationCurve,
                                           resized: shrinking, completion: completion)
        if link == nil, let screen = NSScreen.screens.first {
            link = screen.displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }
    }

    /// Puts a window at `to` right away, with no glide.
    func jump(_ window: Window, to: CGRect) {
        cancel(window.id)
        window.setFrame(to)
        onFrame?(window.id, to)
    }

    func cancel(_ id: CGWindowID) {
        guard let animation = animations.removeValue(forKey: id) else { return }
        restoreEnhanced(animation.window.pid)
    }

    private func disableEnhanced(_ pid: pid_t) {
        guard !enhanced.contains(pid) else { return }
        let app = AXUIElementCreateApplication(pid)
        guard app.get("AXEnhancedUserInterface") == true,
              AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) == .success else { return }
        enhanced.insert(pid)
    }

    private func restoreEnhanced(_ pid: pid_t) {
        guard enhanced.contains(pid), !animations.values.contains(where: { $0.window.pid == pid }) else { return }
        // A failed write keeps the app listed, so the end of its next animation tries again.
        guard AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString,
                                           kCFBooleanTrue) == .success else { return }
        enhanced.remove(pid)
    }

    /// Disabling motion on reload still completes outgoing workspace moves so they get parked.
    func finishAll() {
        let pending = Array(animations.values)
        animations.removeAll()
        link?.invalidate()
        link = nil
        for animation in pending {
            animation.window.setFrame(animation.to)
            onFrame?(animation.window.id, animation.to)
            animation.completion?()
        }
        for pid in enhanced { restoreEnhanced(pid) }
    }

    /// Draws the first frame of glides that haven't started yet now, instead of waiting a frame or
    /// two for the display link to fire. Callers that set up glides and then have more slow work
    /// (focusing a window) call this in between.
    func startPending() {
        guard animations.values.contains(where: { $0.start == nil }) else { return }
        let now = CACurrentMediaTime()
        // A display link that hasn't fired yet may not know its refresh interval.
        let frame = link?.duration ?? 0
        advance(now: now, shown: now + (frame > 0 ? frame : 1.0 / 60))
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        // Positions are for when this frame reaches the screen, one refresh from now.
        advance(now: now, shown: max(now, link.targetTimestamp))
    }

    private func advance(now: CFTimeInterval, shown: CFTimeInterval) {
        for (id, var a) in animations {
            if a.start == nil {
                a.start = now
                animations[id] = a
            }
            let t = a.progress(at: shown)
            if t >= 1 {
                animations[id] = nil
                a.window.setFrame(a.to)
                restoreEnhanced(a.window.pid)
                onFrame?(id, a.to)
                a.completion?()
                continue
            }
            if !a.resized && t >= 0.5 && a.from.size != a.to.size {
                a.window.setSize(a.to.size)
                a.resized = true
                animations[id] = a
            }
            let r = a.rect(at: shown)
            a.window.setPosition(r.origin)
            onFrame?(id, CGRect(origin: r.origin, size: a.resized ? a.to.size : a.from.size))
        }
        if animations.isEmpty {
            link?.invalidate()
            link = nil
        }
    }
}
