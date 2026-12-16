import Foundation
import Testing
@testable import aether

private let display = CGRect(x: 0, y: 0, width: 1000, height: 600)
private let old = CGRect(x: 10, y: 20, width: 300, height: 300)

@Test func mirroringRetriesOnlyWhileShownAndRequiresLiveSize() {
    var retry: (() -> Void)?
    let placement = FloatingPlacement { retry = $0 }
    placement.park(live: old, animationTarget: nil)
    var frame: CGRect?
    var screen: CGRect? = display
    var frames: [CGRect] = []
    func restore() {
        placement.request(bundleId: "com.apple.ScreenContinuity", restoring: true, screen: { screen },
                          live: { frame }, place: { frames.append($0); return true })
    }
    restore()
    #expect(placement.pending && frames.isEmpty)
    screen = nil
    retry?()
    #expect(!placement.pending && frames.isEmpty)
    screen = display
    restore()
    frame = CGRect(x: 999, y: 599, width: 240, height: 520)
    retry?()
    #expect(frames == [CGRect(x: 10, y: 20, width: 240, height: 520)])
    #expect(!placement.pending)
}

@Test func interruptedToggleRestoresTheAnimationTarget() {
    let placement = FloatingPlacement()
    let target = display.insetBy(dx: 200, dy: 120)
    placement.park(live: old, animationTarget: nil)
    placement.park(live: old, animationTarget: target)
    var restored: CGRect?
    placement.request(bundleId: "editor", restoring: true, screen: { display }, live: { old },
                      place: { restored = $0; return true })
    #expect(restored == target)
}

@Test func monitorMoveWaitsForReadableGeometryAndAnAcceptedWrite() {
    var retry: (() -> Void)?
    let placement = FloatingPlacement { retry = $0 }
    placement.park(live: old, animationTarget: nil)
    var live: CGRect?
    var writes = 0
    var moved = false
    placement.request(bundleId: "editor", restoring: false, screen: { display.offsetBy(dx: 1000, dy: 0) },
                      live: { live }, place: { target in
        #expect(target == CGRect(x: 1350, y: 150, width: 300, height: 300))
        writes += 1
        moved = writes == 2
        return moved
    })
    #expect(writes == 0 && !moved)
    live = old
    retry?()
    #expect(placement.pending && !moved)
    retry?()
    #expect(moved && !placement.pending)
}

@Test func placementBoundsRetriesAndCancelsSupersededRequests() {
    var retries: [() -> Void] = []
    let placement = FloatingPlacement { retries.append($0) }
    var failures = 0
    var reads = 0
    func move() {
        placement.request(bundleId: "editor", restoring: false, screen: { display }, live: { reads += 1; return nil },
                          place: { _ in Issue.record("no frame"); return true }, failed: { failures += 1 })
    }
    move()
    move()
    for _ in 0..<6 where !retries.isEmpty { retries.removeFirst()() }
    #expect(reads == 5 && failures == 1 && retries.isEmpty && !placement.pending)
}
