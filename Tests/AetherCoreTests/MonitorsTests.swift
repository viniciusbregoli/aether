import CoreGraphics
import Testing
@testable import AetherCore

// A 1920x1080 monitor with a laptop screen below it, shifted right (top-left origin).
private let top = CGRect(x: 0, y: 0, width: 1920, height: 1080)
private let below = CGRect(x: 202, y: 1080, width: 1470, height: 956)
private let window = CGSize(width: 800, height: 600)

@Test func monitorTargetsFollowGeometryAndWrap() {
    let side = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 100, y: 0, width: 100, height: 100),
                CGRect(x: 200, y: 0, width: 100, height: 100)]
    #expect(monitor(.direction(.right), from: 0, in: side) == 1)
    #expect(monitor(.direction(.left), from: 0, in: side) == nil)
    #expect(monitor(.next, from: 2, in: side) == 0)
    #expect(monitor(.prev, from: 0, in: side) == 2)
    #expect(monitor(.direction(.down), from: 0, in: [top, below]) == 1)
    #expect(monitor(.direction(.up), from: 1, in: [top, below]) == 0)
    #expect(monitor(.next, from: 0, in: [top]) == nil)
}

@Test func workspacesKeepTheirMonitorsAndFillNewOnes() {
    // A monitor that appears gets the first hidden empty workspace.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [1: 0], focused: 0, focusedMonitor: 1, count: 9, occupied: [0, 1, 2])
        == [1: 0, 2: 3])
    // Every workspace occupied: the first hidden one.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [1: 0], focused: 0, focusedMonitor: 1, count: 2, occupied: [0, 1])
        == [1: 0, 2: 1])
    // A monitor that went away takes its workspace with it, and focus lands on the main one.
    #expect(assignWorkspaces(monitors: [1], kept: [1: 0, 2: 3], focused: 3, focusedMonitor: 1, count: 9, occupied: [])
        == [1: 3])
    // Saved assignments come back, and a saved one for a missing monitor is ignored.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [:], preferred: [1: 4, 2: 6, 3: 7], focused: 4, focusedMonitor: 1,
                             count: 9, occupied: [])
        == [1: 4, 2: 6])
    // The focused workspace wins over a saved one on its monitor, which then goes elsewhere.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [:], preferred: [1: 4], focused: 2, focusedMonitor: 1, count: 9,
                             occupied: [0])
        == [1: 2, 2: 1])
    // More monitors than workspaces leaves the extra one without a workspace.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [:], focused: 0, focusedMonitor: 1, count: 1, occupied: []) == [1: 0])
}

@Test func forcePatternsPickTheFirstConnectedMatch() {
    // The Dell is main and on the left, the laptop on the right.
    let monitors: [(id: UInt32, name: String)] = [(2, "DELL S2421HN"), (1, "Built-in Retina Display")]
    #expect(forcedMonitor([.main], monitors: monitors, main: 2) == 2)
    #expect(forcedMonitor([.secondary], monitors: monitors, main: 2) == 1)
    #expect(forcedMonitor([.index(2)], monitors: monitors, main: 2) == 1)
    #expect(forcedMonitor([.name("^built-in")], monitors: monitors, main: 2) == 1)
    // Patterns that match nothing connected fall through to the next one, then to none.
    #expect(forcedMonitor([.name("lg"), .index(3), .name("dell")], monitors: monitors, main: 2) == 2)
    #expect(forcedMonitor([.name("lg")], monitors: monitors, main: 2) == nil)
    // Secondary only means something with exactly two monitors.
    #expect(forcedMonitor([.secondary], monitors: [(2, "DELL")], main: 2) == nil)
}

@Test func forcedWorkspacesOnlyShowOnTheirMonitor() {
    // A kept workspace forced elsewhere gives way, and a new monitor skips workspaces forced away.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [1: 0, 2: 1], focused: 1, focusedMonitor: 2, count: 9, occupied: [0, 1],
                             forced: [0: 2, 1: 2, 2: 2])
        == [2: 1, 1: 3])
    // The focused workspace goes to its forced monitor, not the focused one.
    #expect(assignWorkspaces(monitors: [1, 2], kept: [:], focused: 0, focusedMonitor: 1, count: 9, occupied: [], forced: [0: 2])
        == [2: 0, 1: 1])
}

@Test func parkingHangsOffACornerNoOtherMonitorSees() {
    let visibleTop = CGRect(x: 0, y: 25, width: 1920, height: 1025)
    #expect(parkingSpot(size: window, monitor: visibleTop, others: [below]) == CGPoint(x: 1919, y: 1049))
    #expect(parkingSpot(size: window, monitor: below, others: [top]) == CGPoint(x: 1671, y: 2035))
    // A monitor to the bottom right sends windows off the bottom-left corner instead.
    let right = CGRect(x: 1920, y: 500, width: 1000, height: 1000)
    #expect(parkingSpot(size: window, monitor: top, others: [right]) == CGPoint(x: 1 - 800, y: 1079))
    // Both corners covered: the bottom-right one is the fallback.
    let left = CGRect(x: -1000, y: 500, width: 1000, height: 1000)
    #expect(parkingSpot(size: window, monitor: top, others: [left, right]) == CGPoint(x: 1919, y: 1079))
}

@Test func parkedWindowsAreRepairedOnlyWhenTheyShowMoreThanASliver() {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)
    let parked = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 400, height: 300) }
    #expect(needsParking(frame: parked(40, 40), monitors: [screen], isAnimating: false))
    #expect(needsParking(frame: parked(1200, 40), monitors: [screen, CGRect(x: 1000, y: 0, width: 800, height: 600)],
                         isAnimating: false))
    #expect(!needsParking(frame: parked(999, 599), monitors: [screen], isAnimating: false))
    // An app clamped one coordinate to keep its title bar onscreen.
    #expect(!needsParking(frame: parked(999, 300), monitors: [screen], isAnimating: false))
    #expect(!needsParking(frame: parked(300, 599), monitors: [screen], isAnimating: false))
    #expect(!needsParking(frame: parked(1000, 400), monitors: [screen], isAnimating: false))
    #expect(!needsParking(frame: parked(40, 40), monitors: [screen], isAnimating: true))
    #expect(!needsParking(frame: nil, monitors: [screen], isAnimating: false))
}

@Test func slidesAvoidCrossingOtherMonitors() {
    #expect(slideDistance(for: top, others: []) == CGSize(width: 1920, height: 0))
    #expect(slideDistance(for: top, others: [below]) == CGSize(width: 1920, height: 0))
    #expect(slideDistance(for: below, others: [top]) == CGSize(width: 1470, height: 0))
    let right = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    #expect(slideDistance(for: top, others: [right]) == CGSize(width: 0, height: 1080))
    #expect(slideDistance(for: right, others: [top]) == CGSize(width: 0, height: 1080))
    #expect(slideDistance(for: top, others: [right, below]) == .zero)
}

@Test func returningMirroringUsesLiveSizeAndNeverInfersAPhoneRatio() {
    let screen = CGRect(x: 0, y: 33, width: 1322, height: 923)
    let old = CGRect(x: 10, y: 43, width: 1302, height: 903)
    let phone = "com.apple.ScreenContinuity"
    for size in [CGSize(width: 411, height: 903), CGSize(width: 903, height: 411)] {
        let live = CGRect(origin: CGPoint(x: 1321, y: 955), size: size)
        let frame = floatingDestination(saved: old, live: live, bundleId: phone, screen: screen)
        #expect(frame == CGRect(origin: old.origin, size: size))
        let recovered = floatingDestination(saved: nil, live: live, bundleId: phone, screen: screen)
        #expect(recovered?.midX == screen.midX && recovered?.size == size)
        #expect(floatingDestination(saved: old, live: live, bundleId: "other", screen: screen) == old)
    }
    #expect(floatingDestination(saved: old, live: nil, bundleId: phone, screen: screen) == nil)
}

@Test func rotatedMirroringStaysWithinTheDestinationWithoutScaling() {
    let screen = CGRect(x: -1200, y: 32, width: 1200, height: 950)
    let portrait = CGRect(x: -550, y: 42, width: 411, height: 903)
    let landscape = CGRect(x: -1, y: 981, width: 903, height: 411)
    let frame = floatingDestination(saved: portrait, live: landscape, bundleId: "com.apple.ScreenContinuity", screen: screen)
    #expect(frame == CGRect(x: -903, y: 42, width: 903, height: 411))
    let small = CGRect(x: 0, y: 32, width: 1100, height: 720)
    let tall = floatingDestination(saved: portrait, live: portrait, bundleId: "com.apple.ScreenContinuity", screen: small)
    #expect(tall?.minY == small.minY && tall?.size == portrait.size)
}
