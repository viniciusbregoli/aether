import AetherCore
import AppKit

/// Workspaces work like AeroSpace's: they only exist in memory, each monitor shows one of them,
/// and windows of hidden workspaces are parked in a screen corner (macOS keeps a 1px sliver visible).
// shortcut: all AX calls on the main thread with a 0.5s messaging timeout, so a hung app can stall
// aether briefly. Upgrade to AeroSpace's per-app AX threads when that starts to hurt.
final class WindowManager {
    static let shared = WindowManager()

    private var windows: [CGWindowID: Window] = [:]
    /// Window order per workspace is the dwindle order.
    private var workspaces = Array(repeating: [CGWindowID](), count: config.workspaces.count)
    /// The focused workspace, which is always shown on some monitor.
    private var current = 0
    private var previous: Int?
    /// Uptime of the last workspace switch, see `isSwitchSettling`.
    private var switchedAt: Double?
    /// Uptime a window of a shown workspace last closed, see `isCloseSettling`.
    private var closedAt: Double?
    /// The window focus follows mouse last chose and when, see `holdsCloseFocus`.
    private var pointerFocused: (id: CGWindowID, at: Double)?
    /// Monitors left to right, and the workspace each one shows.
    private var monitors: [Monitor] = []
    private var shown: [CGDirectDisplayID: Int] = [:]
    /// Where a workspace was last shown, so its windows park in that monitor's corner.
    private var lastMonitor: [Int: CGDirectDisplayID] = [:]
    /// What a monitor last showed, so one that comes back (after sleep, say) shows it again.
    private var lastShown: [CGDirectDisplayID: Int] = [:]
    /// A mouse button went up: the focused window may have been dragged to another monitor.
    private var dragEnded = false
    /// The tiled window the user is resizing with the mouse, until the button goes up. Its neighbors
    /// get resized while it is dragged, and their own resize notifications must not count as drags.
    private var mouseResized: CGWindowID?
    /// The window whose coalesced resize has yet to run.
    private var mouseResizePending: CGWindowID?
    private var layouts: [Int: Layout] = [:]
    /// Dwindle split ratios, or a single master ratio or scrolling column width for those layouts.
    private var ratios: [Int: [CGFloat]] = [:]
    private var scrollOffsets: [Int: CGFloat] = [:]
    /// The size below which a tiled window refused to shrink, zero on an axis where it never did.
    private var minimums: [CGWindowID: CGSize] = [:]
    /// Sizes windows kept when asked for less, until the next check confirms them, see `learnMinimums`.
    private var refusedSizes: [CGWindowID: CGSize] = [:]
    private var minimumCheck: DispatchWorkItem?
    private var fullscreen: Set<CGWindowID> = []
    /// Tiled windows that just appeared on a shown workspace, placed by the next layout without a glide.
    private var appeared: Set<CGWindowID> = []
    /// Where a floating window was before `fullscreen`, to go back there.
    private var floatingFrames: [CGWindowID: CGRect] = [:]
    /// Windows on a native fullscreen Space. Like AeroSpace and rift, they stay in their workspace
    /// so they can't be lost or reassigned on the way out; layout just leaves them alone. Focusing
    /// one brings its Space back, which is how switching to its workspace returns to it.
    private var nativeFullscreen: Set<CGWindowID> = []
    /// Windows that just left native fullscreen: macOS still moves and focuses them for a moment.
    private var leftFullscreen = FocusHold()
    private var floating: Set<CGWindowID> = []
    private var parked: Set<CGWindowID> = []
    /// Windows of hidden apps (cmd-H, Hide Others). They keep their place in their workspace, or
    /// Show All would bring them all back on the current one; the tiling closes up meanwhile.
    private var hidden: Set<CGWindowID> = []
    private var lastFocus: [Int: CGWindowID] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    /// App notifications refused while the app was starting up, asked for again on each scan.
    private var refusedNotifications: [pid_t: Set<String>] = [:]
    private var refreshScheduled = false
    private var saveScheduled = false
    /// Apps with windows that couldn't be read yet, and how many quick rescans they have had.
    private var unsettledApps: Set<String> = []
    private var unsettledRetries = 0
    private var followFocusOnRefresh = false
    /// App activated through Dock, Spotlight or Cmd-Tab since the last refresh.
    private var activatedPid: pid_t?
    /// cmd-N sent to this app for this workspace, until its window shows up or the fallback runs.
    private var pendingNewWindow: (pid: pid_t, workspace: Int)?
    /// `open-app` requests waiting for their app's next window, see `openApp`.
    private var routes: [Route] = []
    private var routeCount = 0
    /// `cmdNOpensWindow` per app, since walking a menu bar takes up to a few hundred ms.
    private var cmdNOpensWindowCache: [pid_t: Bool] = [:]
    private var mode = "main"
    private var pendingRestore: SavedState?
    /// Saved entries (indices into the saved list) still waiting on apps that haven't answered.
    private var restoreWaiting: [Int]?
    private var restoreWaitingApps: Set<String> = []
    private var restoreRank: [CGWindowID: Int] = [:]
    /// When restoring started, measured in time because quick rescans make the count of scans unreliable.
    private var restoreStarted: CFTimeInterval?
    private var lastSaved: Data?
    private let animator = Animator()
    private let border = Border()
    private let dimmer = Dimmer()
    private let tray = Tray()
    private var settingsWindow: SettingsWindow?
    private let anchor = Anchor()
    /// Cached so per-frame border updates don't cost AX round trips.
    private var borderTarget: CGWindowID?
    /// Last frame the animator reported per window, so overlays of moving windows need no AX reads.
    private var reportedFrames: [CGWindowID: CGRect] = [:]
    private var mouseMonitor: Any?
    private var pointerCheckScheduled = false

    private init() {
        tray.snapshot = { [unowned self] in traySnapshot() }
        tray.perform = { [unowned self] in performTrayAction($0) }
        animator.onFrame = { [unowned self] id, frame in
            if id == borderTarget { border.show(around: frame, within: screenRect, above: id, reorder: false) }
            if config.dimInactive > 0 {
                reportedFrames[id] = frame
                dimmer.move(id, to: frame)
            }
        }
    }

    // MARK: Events

    func start() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [unowned self] note in
            activatedPid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            borderFollowsFocus()
            scheduleRefresh(followFocus: true)
        }
        // A launching app answers AX late and may show its first window before it sends any
        // notification we could hear, so look again a few times while it starts up.
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [unowned self] _ in
            for delay in [0.05, 0.3, 0.8, 1.6, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in scheduleRefresh() }
            }
        }
        // Entering and leaving native fullscreen switch Spaces, often without any AX notification.
        for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [unowned self] _ in scheduleRefresh() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [unowned self] _ in resumeAfterUnlock() }
        }
        // Unlocking does not always wake the display or switch the user session.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil, queue: .main) { [unowned self] _ in resumeAfterUnlock() }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main) { [unowned self] _ in
            activatedPid = nil
            pendingNewWindow = nil
            border.hide()
            dimmer.hideAll()
        }
        // AeroSpace's backstop: destroy notifications are unreliable, and a mouse-up after the user
        // drags a tiled window should snap it back into place.
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [unowned self] _ in
            dragEnded = true
            // The drag's last resize can still be queued, or not announced yet: read the final frame now.
            if let id = mouseResized ?? mouseResizePending { followMouseResize(id, released: true) }
            mouseResized = nil
            mouseResizePending = nil
            scheduleRefresh()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [unowned self] _ in
            updateMonitors()
            // Unlocking refreshes, which lays out on the monitors found here.
            if !isScreenLocked { layout() }
        }
        updateMonitors()
        updateMouseMonitor()
        pendingRestore = try? JSONDecoder().decode(SavedState.self, from: Data(contentsOf: stateURL))
        refresh(followFocus: false)
    }

    fileprivate func handle(_ notification: String, _ element: AXUIElement) {
        switch notification {
        case kAXMovedNotification, kAXResizedNotification:
            guard let id = element.windowId, !animator.isAnimating(id) else { return }
            if id == borderTarget { updateBorder() }
            // Dragging by the title bar only moves a window; it snaps back on mouse-up instead.
            if notification == kAXResizedNotification, NSEvent.pressedMouseButtons & 1 != 0,
               mouseResized == nil || mouseResized == id { scheduleMouseResize(id) }
            // macOS puts a window back at its old frame once the fullscreen exit animation ends,
            // which can be after aether parked it because the user switched workspaces meanwhile.
            if nativeFullscreen.contains(id) || leftFullscreen.isHeld(id, at: ProcessInfo.processInfo.systemUptime) {
                scheduleRefresh()
            }
        case kAXFocusedWindowChangedNotification:
            borderFollowsFocus()
            scheduleRefresh(followFocus: true)
        case kAXUIElementDestroyedNotification:
            // The app activated next can be reported before the scan that sees this window gone.
            if let closed = windows.values.first(where: { CFEqual($0.ax, element) }),
               let ws = workspace(of: closed.id), shown.values.contains(ws) {
                closedAt = ProcessInfo.processInfo.systemUptime
            }
            // The scan right away drops the window once AX calls it invalid. The later ones catch a
            // window AX still answered for at first and that only leaves its Space after its close animation.
            scheduleRefresh()
            for delay in [0.45, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in scheduleRefresh() }
            }
        default:
            scheduleRefresh()
        }
    }

    private func scheduleRefresh(followFocus: Bool = false, after delay: TimeInterval = 0.05) {
        followFocusOnRefresh = followFocusOnRefresh || followFocus
        guard !refreshScheduled else { return }
        refreshScheduled = true
        // A short delay lets new windows finish setting their subrole before we classify them.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in runScheduledRefresh(waitingSince: nil) }
    }

    /// A scan asks every app for its windows, tens of milliseconds on the main thread, and apps
    /// answer slower while their windows move. Run during a glide, it freezes the glide for a few
    /// frames, so it waits for the glide to end. The wait is capped at 0.3 s so the scan after a
    /// workspace switch still lands inside `switchSettleSeconds`.
    private func runScheduledRefresh(waitingSince: CFTimeInterval?) {
        let since = waitingSince ?? CACurrentMediaTime()
        let budget = 0.3 - (CACurrentMediaTime() - since)
        if animator.isBusy, budget > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + min(max(animator.remaining, 0.016), budget)) { [self] in
                runScheduledRefresh(waitingSince: since)
            }
            return
        }
        refreshScheduled = false
        let follow = followFocusOnRefresh
        followFocusOnRefresh = false
        refresh(followFocus: follow)
    }

    /// Moves the border to a newly focused window of this workspace right away; the scan that
    /// follows a focus change runs at least 50 ms later.
    private func borderFollowsFocus() {
        guard let id = focusedId, id != borderTarget, windows[id] != nil, workspace(of: id) == current,
              !parked.contains(id) else { return }
        updateBorder()
        updateDim()
    }

    private func updateMouseMonitor() {
        if config.focusFollowsMouse, mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [unowned self] _ in schedulePointerCheck() }
        } else if !config.focusFollowsMouse, let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    /// Mouse moves arrive at display rate; one check per 30 ms, reading the pointer when it runs,
    /// keeps the window list queries cheap and still lands on where the pointer stopped.
    private func schedulePointerCheck() {
        guard !pointerCheckScheduled else { return }
        pointerCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [self] in
            pointerCheckScheduled = false
            focusWindowUnderPointer()
        }
    }

    private func focusWindowUnderPointer() {
        guard config.focusFollowsMouse, !tray.tracking, settingsWindow?.isKeyWindow != true, NSEvent.pressedMouseButtons == 0, !isScreenLocked,
              let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return }
        let mouse = NSEvent.mouseLocation
        if let window = settingsWindow, window.isVisible, window.frame.contains(mouse) { return }
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.height ?? 0) - mouse.y)
        let stack = info.compactMap { entry -> ScreenWindow? in
            guard let id = entry[kCGWindowNumber as String] as? UInt32, let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return ScreenWindow(id: id, pid: pid, layer: entry[kCGWindowLayer as String] as? Int ?? 0,
                                alpha: entry[kCGWindowAlpha as String] as? Double ?? 1, bounds: rect)
        }
        // Every shown workspace, so hovering a window on another monitor focuses it and refresh
        // makes that monitor's workspace current.
        let focusable = Set(shown.values.flatMap { workspaces[$0] }.filter {
            !parked.contains($0) && !nativeFullscreen.contains($0) && !animator.isAnimating($0)
        })
        // borderTarget usually answers "already focused" without an AX round trip; smart-border
        // hides it on a lone window, so confirm with focusedId before focusing again.
        guard let id = windowUnderPointer(point, in: stack, ownPid: getpid(), focusable: focusable, focused: borderTarget),
              id != focusedId else { return }
        pointerFocused = (id, ProcessInfo.processInfo.systemUptime)
        windows[id]?.focus()
    }

    private func resumeAfterUnlock() {
        activatedPid = nil
        pendingNewWindow = nil
        // Unlock can precede AX availability. Retry briefly without forgetting unreadable windows.
        for delay in [0.05, 0.25, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in scheduleRefresh() }
        }
    }

    // MARK: Model

    private func refresh(followFocus: Bool) {
        guard !isScreenLocked else { return }
        var alive: [CGWindowID: Window] = [:]
        var running: Set<pid_t> = []
        var incompleteApps: Set<String> = []
        var excludedAll: Set<CGWindowID> = []
        var exitedFullscreen: Set<CGWindowID> = []
        var hiddenApps: Set<pid_t> = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let pid = app.processIdentifier
            running.insert(pid)
            // Its known windows are kept below as missing ones; new ones are picked up once it is shown.
            if app.isHidden {
                hiddenApps.insert(pid)
                continue
            }
            let axApp = AXUIElementCreateApplication(pid)
            observe(pid, axApp)
            let elements: [AXUIElement]? = axApp.get(kAXWindowsAttribute)
            var discovered: [CGWindowID: Window] = [:]
            var excluded: Set<CGWindowID> = []
            var complete = elements != nil
            for element in elements ?? [] {
                guard let id = element.windowId, let manageable = isManageable(element) else {
                    complete = false
                    continue
                }
                guard manageable else {
                    // AX calls the windows of a hidden app dialogs, which a scan can see before or
                    // after `isHidden` changes. A known window is only out of sight then, so the
                    // check for missing windows decides, unless it was minimized.
                    if windows[id] == nil || element.get(kAXMinimizedAttribute) == true { excluded.insert(id) }
                    continue
                }
                if (element.get("AXFullScreen") as Bool?) == true {
                    nativeFullscreen.insert(id)
                    // A glide still running would keep writing frames to the fullscreen window.
                    animator.cancel(id)
                } else if nativeFullscreen.remove(id) != nil {
                    exitedFullscreen.insert(id)
                }
                discovered[id] = windows[id] ?? register(Window(id: id, pid: pid, bundleId: app.bundleIdentifier ?? "", ax: element))
            }
            let snapshot = reconcileWindowSnapshot(previous: windows.filter { $0.value.pid == pid },
                                                   discovered: discovered, isComplete: complete, excluding: excluded)
            alive.merge(snapshot) { _, fresh in fresh }
            excludedAll.formUnion(excluded)
            if !complete { incompleteApps.insert(app.bundleIdentifier ?? "") }
        }
        // AX only lists windows of the Spaces on screen, and on the way out of a native fullscreen
        // Space it briefly lists none. A missing window that still sits on some Space is out of
        // sight, not closed.
        let missing = windows.filter { alive[$0.key] == nil && running.contains($0.value.pid) && !excludedAll.contains($0.key) }
        alive.merge(missing.filter { id, window in
            // A missing window may be on a fullscreen Space no scan has seen it enter yet.
            let isFullscreen = window.ax.get("AXFullScreen") as Bool?
            let onSomeSpace = isOnSomeSpace(id)
            if onSomeSpace, isFullscreen == false {
                if nativeFullscreen.remove(id) != nil { exitedFullscreen.insert(id) }
                return true
            }
            let element = window.ax.liveness
            guard keepsMissingWindow(onSomeSpace: onSomeSpace, inNativeFullscreen: nativeFullscreen.contains(id) || isFullscreen == true,
                                     appHidden: hiddenApps.contains(window.pid),
                                     elementAlive: element.alive, elementDestroyed: element.destroyed) else { return false }
            if isFullscreen == true, nativeFullscreen.insert(id).inserted { animator.cancel(id) }
            return true
        }) { fresh, _ in fresh }
        // Locking may have started while an app was answering the AX requests above.
        guard !isScreenLocked else { return }
        retryUnsettled(incompleteApps)
        for pid in observers.keys where !running.contains(pid) {
            observers[pid] = nil
            refusedNotifications[pid] = nil
            cmdNOpensWindowCache[pid] = nil
        }

        let gone = Set(windows.keys).subtracting(alive.keys)
        let now = ProcessInfo.processInfo.systemUptime
        let nowHidden = Set(alive.values.filter { hiddenApps.contains($0.pid) }.map(\.id))
        // Closed or hidden windows, and the windows of an app that quit: macOS now focuses some other app.
        if gone.union(nowHidden.subtracting(hidden)).contains(where: { workspace(of: $0).map(shown.values.contains) == true }) { closedAt = now }
        hidden = nowHidden
        for i in workspaces.indices { workspaces[i].removeAll(where: gone.contains) }
        parked.subtract(gone)
        floating.subtract(gone)
        fullscreen.subtract(gone)
        nativeFullscreen.subtract(gone)
        for id in gone {
            floatingFrames[id] = nil
            minimums[id] = nil
            refusedSizes[id] = nil
            animator.cancel(id)
            reportedFrames[id] = nil
            windows[id]?.placement.cancel()
        }
        for id in exitedFullscreen { leftFullscreen.hold(id, until: now + 1.5) }

        if let saved = pendingRestore {
            let started = restoreStarted ?? CACurrentMediaTime()
            restoreStarted = started
            // Restore what's readable now. Apps that never answer stop being waited on after ~10s.
            if restore(saved, from: alive, deferring: CACurrentMediaTime() - started < 10 ? incompleteApps : []) {
                scheduleRefresh(after: 0.5)
            } else {
                pendingRestore = nil
                restoreWaiting = nil
                restoreWaitingApps = []
                restoreRank = [:]
            }
        }

        let focused = focusedId
        // New windows a rule sent to another workspace, windows back from native fullscreen on a
        // hidden one, focus left over from a workspace switch, and focus macOS hands out after a
        // window closes: focus must not drag the user there. An emptied workspace stays current.
        var ruleMoved: Set<CGWindowID> = []
        if let focused, let ws = workspace(of: focused), ws != current {
            let offScreen = !shown.values.contains(ws)
            // An app aether is opening a window for may bring one of its others forward first.
            let opening = routes.contains { $0.bundleId == windows[focused]?.bundleId }
            if opening || holdsCloseFocus(on: focused, at: now, closedAt: closedAt, pointer: pointerFocused, switchedAt: switchedAt)
                || offScreen && (leftFullscreen.isHeld(focused, at: now) || isSwitchSettling(at: now, switchedAt: switchedAt)) {
                ruleMoved.insert(focused)
            }
        }
        // Windows of an app still being restored wait for their saved slot instead of landing here.
        for id in alive.keys.sorted() where workspace(of: id) == nil && !restoreWaitingApps.contains(alive[id]!.bundleId) {
            let window = alive[id]!
            var (isFloating, target) = classify(window)
            let route = routes.firstIndex { $0.bundleId == window.bundleId && !$0.known.contains(id) }
            if let route { target = routes[route].workspace }
            if target == current {
                // Like Hyprland's dwindle, a new window goes right after the focused one.
                let ws = workspaces[current]
                let index = focused.flatMap(ws.firstIndex(of:)).map { $0 + 1 } ?? ws.count
                workspaces[current].insert(id, at: index)
            } else {
                workspaces[target].append(id)
                ruleMoved.insert(id)
            }
            if pendingNewWindow?.pid == window.pid { pendingNewWindow = nil }
            if isFloating { floating.insert(id) } else if shown.values.contains(target) { appeared.insert(id) }
            if let route {
                routes.remove(at: route).reply(0, encodeJSON(WindowResult(windowId: id, workspace: config.workspaces[target],
                                                                          app: appName(window))))
            }
        }
        windows = alive

        let activated = activatedPid
        activatedPid = nil
        if dragEnded {
            dragEnded = false
            if let focused { adoptDragged(focused) }
        }
        if followFocus, let focused, !ruleMoved.contains(focused), let ws = workspace(of: focused), ws != current {
            let pid = windows[focused]?.pid
            if let pending = pendingNewWindow, pending.pid == pid, pending.workspace == current {
                // The app refocused its old window while we wait for the one we asked for: stay here.
            } else if let pid, pid == activated, !shown.values.contains(ws), !config.reuseWindowApps.contains(windows[focused]?.bundleId ?? ""),
               !workspaces[current].contains(where: { windows[$0]?.pid == pid }), opensWindowOnCmdN(pid) {
                // Opening an app (Dock, Spotlight, Cmd-Tab) that only has windows elsewhere asks it
                // for a new window here. Apps that ignore cmd-N fall back to jumping to their window,
                // unless the user has already moved on.
                requestNewWindow(pid)
                let request = (pid: pid, workspace: current)
                pendingNewWindow = request
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                    guard let pending = pendingNewWindow, pending == request else { return }
                    pendingNewWindow = nil
                    if current == request.workspace, let ws = workspace(of: focused) {
                        switchTo(ws, focusing: focused)
                    }
                }
            } else {
                // Focus moved to a window on another workspace by other means (a link, a notification).
                switchTo(ws, focusing: focused)
                return
            }
        }
        if let focused, workspace(of: focused) == current { lastFocus[current] = focused }
        layout()
        // The app focused its new window, which is now parked.
        if let focused, ruleMoved.contains(focused) { focus(windowToFocus(in: unhidden(in: current), remembered: lastFocus[current])) }
    }

    private func opensWindowOnCmdN(_ pid: pid_t) -> Bool {
        if let known = cmdNOpensWindowCache[pid] { return known }
        // An unreadable menu bar isn't cached; this time the app just jumps to its window.
        guard let opens = cmdNOpensWindow(pid) else { return false }
        cmdNOpensWindowCache[pid] = opens
        return opens
    }

    /// A window that is still being set up (no subrole yet, say) is skipped by a scan, and nothing
    /// may announce it again, so scans with unreadable windows repeat a few times. An app that never
    /// answers stops being retried until the set of such apps changes.
    private func retryUnsettled(_ apps: Set<String>) {
        if apps != unsettledApps {
            unsettledApps = apps
            unsettledRetries = 0
        }
        guard !apps.isEmpty, unsettledRetries < 10 else { return }
        unsettledRetries += 1
        scheduleRefresh(after: 0.2)
    }

    /// Applies `floating-apps`, then the window rules, to a window that just appeared. Returns
    /// whether it floats and the workspace index it lands on.
    private func classify(_ window: Window) -> (floating: Bool, workspace: Int) {
        let facts = WindowFacts(appId: window.bundleId, appName: config.windowRules.isEmpty ? "" : appName(window),
                                title: config.windowRules.isEmpty ? "" : window.key.title)
        let outcome = evaluateRules(config.windowRules, for: facts, workspace: currentName,
                                    floating: config.floatingApps.contains(window.bundleId))
        return (outcome.floating || !window.ax.isSettable(kAXSizeAttribute), config.workspaces.firstIndex(of: outcome.workspace) ?? current)
    }

    private func register(_ window: Window) -> Window {
        if let observer = observers[window.pid] {
            for n in [kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
                      kAXWindowMiniaturizedNotification] {
                AXObserverAddNotification(observer, window.ax, n as CFString, nil)
            }
        }
        return window
    }

    private func observe(_ pid: pid_t, _ axApp: AXUIElement) {
        if let observer = observers[pid] {
            for n in refusedNotifications[pid] ?? [] where AXObserverAddNotification(observer, axApp, n as CFString, nil) != .cannotComplete {
                refusedNotifications[pid]?.remove(n)
            }
            return
        }
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, _ in
            WindowManager.shared.handle(notification as String, element)
        }, &observer) == .success, let observer else { return }
        let refused = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification].filter {
            AXObserverAddNotification(observer, axApp, $0 as CFString, nil) == .cannotComplete
        }
        // An app that just launched can refuse these until it is ready. Without window-created its
        // windows would go unannounced for good, so the observer is dropped and the next scan starts
        // over; any other refused one is asked for again on later scans.
        guard !refused.contains(kAXWindowCreatedNotification) else { return }
        if !refused.isEmpty { refusedNotifications[pid] = Set(refused) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
        for window in windows.values where window.pid == pid { _ = register(window) }
    }

    private func isManageable(_ element: AXUIElement) -> Bool? {
        guard let subrole: String = element.get(kAXSubroleAttribute) else { return nil }
        guard subrole == kAXStandardWindowSubrole else { return false }
        guard let minimized: Bool = element.get(kAXMinimizedAttribute, ifUnsupported: false) else { return nil }
        return !minimized
    }

    private var focusedId: CGWindowID? {
        // AX requests to our own process can hang (AeroSpace hit this), and aether doesn't tile itself.
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let window: AXUIElement? = AXUIElementCreateApplication(app.processIdentifier).get(kAXFocusedWindowAttribute)
        return window?.windowId
    }

    private func workspace(of id: CGWindowID) -> Int? {
        workspaces.firstIndex { $0.contains(id) }
    }

    /// A window dropped on another monitor joins the workspace shown there, and focus follows it.
    private func adoptDragged(_ id: CGWindowID) {
        guard let from = workspace(of: id), shown.values.contains(from), !animator.isAnimating(id), !nativeFullscreen.contains(id),
              let frame = windows[id]?.frame,
              let target = monitors.first(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }),
              let to = shown[target.id], to != from else { return }
        workspaces[from].removeAll { $0 == id }
        workspaces[to].append(id)
        if lastFocus[from] == id { lastFocus[from] = nil }
        if current != to {
            previous = current
            current = to
        }
    }

    // MARK: Monitors

    private func displayId(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Reads the monitors again and gives each one a workspace. `keep` holds on to what each
    /// monitor showed and gives returning monitors what they showed last; restoring passes the
    /// saved assignments as `preferred` instead.
    private func updateMonitors(preferred: [CGDirectDisplayID: Int]? = nil, keep: Bool = true) {
        let fresh = NSScreen.screens.compactMap { screen in
            displayId(screen).map { Monitor(id: $0, name: screen.localizedName, frame: flip(screen.frame), visible: flip(screen.visibleFrame)) }
        }.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        // Closing the lid can briefly report no screens; keep the old ones until real ones show up.
        guard !fresh.isEmpty else { return }
        let ids = fresh.map(\.id)
        let main = NSScreen.screens.first.flatMap(displayId) ?? ids[0]
        let kept = keep ? shown.filter { ids.contains($0.key) } : [:]
        let wasFocused = keep ? shown.first { $0.value == current }?.key : nil
        monitors = fresh
        if let wasFocused, !ids.contains(wasFocused), forcedMonitor(of: current) == nil, let ws = kept[main] ?? kept.values.first {
            // The focused monitor went away: focus moves to one that is left, and the workspace it
            // showed stays hidden until it comes back. A pinned one that still matches a monitor
            // moves there and keeps focus.
            previous = current
            current = ws
        }
        let forced = Dictionary(uniqueKeysWithValues: workspaces.indices.compactMap { ws in forcedMonitor(of: ws).map { (ws, $0) } })
        shown = assignWorkspaces(monitors: ids, kept: kept, preferred: preferred ?? lastShown, focused: current,
                                 focusedMonitor: wasFocused.flatMap { ids.contains($0) ? $0 : nil } ?? main,
                                 count: workspaces.count, occupied: Set(workspaces.indices.filter { !workspaces[$0].isEmpty }),
                                 forced: forced)
    }

    private var mainMonitorId: CGDirectDisplayID? { NSScreen.screens.first.flatMap(displayId) ?? monitors.first?.id }

    /// The connected monitor `workspace-to-monitor-force-assignment` puts `ws` on, if any.
    private func forcedMonitor(of ws: Int) -> CGDirectDisplayID? {
        guard let patterns = config.workspaceMonitors[config.workspaces[ws]], let main = mainMonitorId else { return nil }
        return AetherCore.forcedMonitor(patterns, monitors: monitors.map { ($0.id, $0.name) }, main: main)
    }

    private func targetMonitor(_ target: MonitorTarget) -> Int? {
        guard let focused = focusedMonitor, let index = monitors.firstIndex(where: { $0.id == focused.id }),
              let next = AetherCore.monitor(target, from: index, in: monitors.map(\.frame)) else { return nil }
        return shown[monitors[next].id]
    }

    // MARK: Layout

    private func monitor(showing ws: Int) -> Monitor? {
        shown.first { $0.value == ws }.flatMap { entry in monitors.first { $0.id == entry.key } }
    }

    private var focusedMonitor: Monitor? { monitor(showing: current) ?? monitors.first }

    /// The visible frame of the monitor showing `ws`; hidden workspaces measure on the focused one.
    private func screen(_ ws: Int) -> CGRect {
        (monitor(showing: ws) ?? focusedMonitor)?.visible ?? .zero
    }

    private var screenRect: CGRect { screen(current) }

    /// Focusing a window of a hidden app would bring the app back, so only an explicit request does.
    private func unhidden(in ws: Int) -> [CGWindowID] {
        workspaces[ws].filter { !hidden.contains($0) }
    }

    private func tiled(in ws: Int) -> [CGWindowID] {
        workspaces[ws].filter { !floating.contains($0) && !nativeFullscreen.contains($0) && !hidden.contains($0) }
    }

    private var tiled: [CGWindowID] { tiled(in: current) }

    private func workArea(of ws: Int) -> CGRect {
        let gap = config.smartGaps && tiled(in: ws).count == 1 ? 0 : config.gapsOuter(in: config.workspaces[ws])
        return screen(ws).insetBy(dx: gap, dy: gap)
    }

    private var workArea: CGRect { workArea(of: current) }

    private func tiledFrames(of ws: Int) -> [CGRect] {
        let ids = tiled(in: ws)
        let name = config.workspaces[ws]
        switch layoutKind(of: ws) {
        case .dwindle:
            return dwindle(count: ids.count, in: workArea(of: ws), gap: config.gapsInner(in: name), ratios: splitRatios(of: ws), defaultRatio: config.dwindleSplitRatio)
        case .accordion:
            let focused = lastFocus[ws].flatMap(ids.firstIndex(of:)) ?? 0
            return accordion(count: ids.count, focused: focused, in: workArea(of: ws), padding: config.accordionPadding)
        case .master:
            return master(count: ids.count, in: workArea(of: ws), gap: config.gapsInner(in: name), ratio: masterRatio(of: ws))
        case .scrolling:
            // The view only moves when the focused column is not fully visible, so the offset is kept
            // between layouts. A focused floating window leaves it alone.
            // shortcut: columns beyond the screen edge get off-screen frames, and macOS may clamp a
            // window that can't be fully off-screen. Upgrade to parking them if that ever shows.
            let strip = scrolling(count: ids.count, focused: lastFocus[ws].flatMap(ids.firstIndex(of:)),
                                  offset: scrollOffsets[ws] ?? 0,
                                  columnWidth: columnWidth(of: ws),
                                  in: workArea(of: ws), gap: config.gapsInner(in: name))
            scrollOffsets[ws] = strip.offset
            return strip.frames
        }
    }

    private var tiledFrames: [CGRect] { tiledFrames(of: current) }

    // The ratios in effect: the chosen ones, moved to respect the windows' minimum sizes. `ratios`
    // keeps what the user chose, so it applies again once the window that needed the room is gone.

    private func minimumSizes(in ws: Int) -> [CGSize] { tiled(in: ws).map { minimums[$0] ?? .zero } }

    private func splitRatios(of ws: Int) -> [CGFloat] {
        fittedRatios(ratios[ws] ?? [], minimums: minimumSizes(in: ws), in: workArea(of: ws),
                     gap: config.gapsInner(in: config.workspaces[ws]), defaultRatio: config.dwindleSplitRatio)
    }

    private func masterRatio(of ws: Int) -> CGFloat {
        let widths = minimumSizes(in: ws).map(\.width)
        return fittedRatio(ratios[ws]?.first ?? config.masterRatio, first: widths.first ?? 0, second: widths.dropFirst().max() ?? 0,
                           length: workArea(of: ws).width - config.gapsInner(in: config.workspaces[ws]))
    }

    private func columnWidth(of ws: Int) -> CGFloat {
        let chosen = ratios[ws]?.first ?? config.scrollingColumnWidth
        let area = workArea(of: ws).width
        guard area > 0, let widest = minimumSizes(in: ws).map(\.width).max() else { return chosen }
        return min(max(chosen, widest / area), 1)
    }

    private func layoutKind(of ws: Int) -> Layout { layouts[ws] ?? config.defaultLayout(in: config.workspaces[ws]) }

    private var currentLayout: Layout { layoutKind(of: current) }

    private var currentName: String { config.workspaces[current] }

    /// `slide` is -1/+1 when the focused monitor switches workspaces: incoming windows slide in
    /// from that side and outgoing ones leave through the other, Hyprland style, using only
    /// position writes. Every monitor lays out the workspace it shows; the rest are parked.
    private func layout(slide: CGFloat = 0) {
        var distance = CGSize.zero
        if slide != 0, let focused = focusedMonitor {
            let d = slideDistance(for: focused.visible, others: monitors.filter { $0.id != focused.id }.map(\.frame))
            distance = CGSize(width: d.width * slide, height: d.height * slide)
        }
        // A refresh during a mouse resize (a focus change, say) leaves the dragged window to the user.
        // Checking the button too means a missed mouse-up can't keep a window out of the layout.
        let dragging = NSEvent.pressedMouseButtons & 1 != 0 ? mouseResized : nil
        for (monitorId, ws) in shown {
            lastMonitor[ws] = monitorId
            lastShown[monitorId] = ws
            let offset = ws == current ? distance : .zero
            // Fullscreen covers the whole visible frame, gaps included, so it shows on a lone window too.
            let full = screen(ws)
            for (id, frame) in zip(tiled(in: ws), tiledFrames(of: ws)) where id != dragging {
                place(id, fullscreen.contains(id) ? full : accepted(frame, by: id), offset)
            }
            for id in workspaces[ws] where floating.contains(id) && fullscreen.contains(id) && !nativeFullscreen.contains(id)
                && !hidden.contains(id) {
                place(id, full, offset)
            }
            for id in workspaces[ws] where floating.contains(id) && parked.contains(id) && !fullscreen.contains(id)
                && !nativeFullscreen.contains(id) && !hidden.contains(id) {
                guard let window = windows[id], !window.placement.pending else { continue }
                window.placement.request(bundleId: window.bundleId, restoring: true, screen: { [self] in
                    guard !isScreenLocked, workspace(of: id) == ws, floating.contains(id), parked.contains(id),
                          !nativeFullscreen.contains(id), !hidden.contains(id) else { return nil }
                    return monitor(showing: ws)?.visible
                }, live: { window.frame }, place: { [self] frame in
                    place(id, frame, offset)
                    // A deferred placement missed the original layout's focus and overlay updates.
                    if window.placement.pending { scheduleRefresh() }
                    return true
                })
            }
        }

        let screens = monitors.map(\.visible)
        for (i, ws) in workspaces.enumerated() where !shown.values.contains(i) {
            let home = monitors.first { $0.id == lastMonitor[i] } ?? focusedMonitor
            // A window on a fullscreen Space is out of sight already, and moving it would undo its fullscreen.
            for id in ws where !nativeFullscreen.contains(id) {
                guard let window = windows[id] else { continue }
                if parked.contains(id) {
                    if window.placement.pending { window.placement.cancel() }
                    let frame = window.frame
                    if needsParking(frame: frame, monitors: screens, isAnimating: animator.isAnimating(id)), let frame, let home {
                        window.setPosition(parkingSpot(for: frame.size, on: home))
                    }
                    continue
                }
                let frame = window.frame
                if floating.contains(id) { window.placement.park(live: frame, animationTarget: animator.target(of: id)) }
                parked.insert(id)
                guard let home else { continue }
                let spot = parkingSpot(for: frame?.size ?? .zero, on: home)
                if distance != .zero, let frame {
                    animator.animate(window, to: frame.offsetBy(dx: -distance.width, dy: -distance.height)) { window.setPosition(spot) }
                } else {
                    animator.cancel(id)
                    window.setPosition(spot)
                }
            }
        }
        appeared.removeAll()
        animator.startPending()
        updateBorder()
        updateDim()
        updateTray()
        scheduleSave()
        scheduleMinimumCheck()
    }

    /// `slot` at the size the window will really take. Asking for less again would glide the border
    /// to a size the window never gets, on every layout.
    private func accepted(_ slot: CGRect, by id: CGWindowID) -> CGRect {
        let minimum = minimums[id] ?? .zero
        return CGRect(origin: slot.origin, size: CGSize(width: max(slot.width, minimum.width), height: max(slot.height, minimum.height)))
    }

    private func scheduleMinimumCheck() {
        minimumCheck?.cancel()
        let check = DispatchWorkItem { [self] in learnMinimums() }
        minimumCheck = check
        // Some apps apply a new size a moment after AX accepted it.
        DispatchQueue.main.asyncAfter(deadline: .now() + animator.remaining + 0.15, execute: check)
    }

    /// AX doesn't tell a window's minimum size, so it is learned from windows that stay larger than
    /// their slot. A window can also be larger because it resized itself, or is slow to answer, so
    /// it is asked once more and only counts as refusing if the next check finds it unchanged.
    private func learnMinimums() {
        // Mouse-up lays out again, which brings the check back.
        guard !isScreenLocked, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        guard !animator.isBusy else { return scheduleMinimumCheck() }
        // Terminals round to whole character cells; taking that for a minimum would keep them from shrinking.
        let tolerance: CGFloat = 20
        let asked = refusedSizes
        refusedSizes = [:]
        var learned = false
        for ws in shown.values where layoutKind(of: ws) != .accordion {
            let ids = tiled(in: ws)
            guard ids.count > 1 else { continue }
            for (id, slot) in zip(ids, tiledFrames(of: ws)) where !fullscreen.contains(id) && !parked.contains(id) {
                let target = accepted(slot, by: id)
                guard let window = windows[id], let size = window.frame?.size else { continue }
                let wide = size.width > target.width + tolerance, tall = size.height > target.height + tolerance
                guard wide || tall else { continue }
                guard let before = asked[id] else {
                    refusedSizes[id] = size
                    window.setFrame(target)
                    continue
                }
                guard before == size else {
                    // Still settling: the next check confirms this size instead.
                    refusedSizes[id] = size
                    continue
                }
                var minimum = minimums[id] ?? .zero
                if wide { minimum.width = size.width }
                if tall { minimum.height = size.height }
                minimums[id] = minimum
                learned = true
            }
        }
        if learned { layout() } else if !refusedSizes.isEmpty { scheduleMinimumCheck() }
    }

    /// Writing the state file is the slowest part of a layout (1-4 ms) and only matters for the
    /// next start, so it is left until the layouts of a burst of changes are done.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            saveScheduled = false
            save()
        }
    }

    private func parkingSpot(for size: CGSize, on monitor: Monitor) -> CGPoint {
        AetherCore.parkingSpot(size: size, monitor: monitor.visible, others: monitors.filter { $0.id != monitor.id }.map(\.frame))
    }

    private func centered(_ size: CGSize, in screen: CGRect) -> CGPoint {
        CGPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
    }

    private var visibleFocus: CGWindowID? {
        guard let id = focusedId, workspace(of: id) == current, !parked.contains(id) else { return nil }
        return id
    }

    private func updateTray() {
        let focus = visibleFocus.flatMap { windows[$0] }.map { "focused \(appName($0)) #\($0.id)" }
        tray.update(current: currentName, mode: mode, count: workspaces[current].count, focus: focus)
    }

    private func traySnapshot() -> TraySnapshot {
        let entries = workspaces.indices.map { ws in
            let items = workspaces[ws].compactMap { id -> TrayWindow? in
                guard let window = windows[id] else { return nil }
                let layout: String
                if nativeFullscreen.contains(id) { layout = "macOS fullscreen" }
                else if appControlsSize(window.bundleId) { layout = "App-sized" }
                else if fullscreen.contains(id) { layout = "Aether fullscreen" }
                else if floating.contains(id) { layout = "Floating" }
                else { layout = layoutKind(of: ws).rawValue }
                return TrayWindow(id: id, app: appName(window), title: window.key.title, layout: layout)
            }
            return TrayWorkspace(name: config.workspaces[ws], monitor: monitor(showing: ws)?.name, windows: items)
        }
        return TraySnapshot(workspaces: entries, current: currentName, focused: visibleFocus, mode: mode)
    }

    private func performTrayAction(_ action: TrayAction) {
        guard !isScreenLocked else { return }
        switch action {
        case .workspace(let name): execute(.workspace(name))
        case .focus(let id):
            guard let ws = workspace(of: id) else { return tray.report("Window closed") }
            if ws == current { focus(id) } else { switchTo(ws, focusing: id) }
            scheduleRefresh()
        case .move(let id, let name):
            guard visibleFocus == id, let ws = config.workspaces.firstIndex(of: name), ws != current else {
                return tray.report("Focus changed. Move cancelled")
            }
            moveWindow(id, to: ws, report: true)
        case .settings: showSettings()
        case .quit: execute(.quit)
        }
    }

    private func place(_ id: CGWindowID, _ frame: CGRect, _ offset: CGSize) {
        guard let window = windows[id] else { return }
        let wasParked = parked.remove(id) != nil
        // Gliding from wherever the app opened it would cross the windows making room for it.
        if appeared.contains(id), !wasParked { return animator.jump(window, to: frame) }
        let from = wasParked ? frame.offsetBy(dx: offset.width, dy: offset.height) : nil
        if let from { reportedFrames[id] = from }
        animator.animate(window, from: from, to: frame)
    }

    private func updateBorder() {
        guard let id = focusedId, workspace(of: id) == current, !parked.contains(id), !nativeFullscreen.contains(id),
              !(config.smartBorder && tiled == [id]), let frame = windows[id]?.frame else {
            borderTarget = nil
            return border.hide()
        }
        borderTarget = id
        border.show(around: frame, within: screenRect, above: id)
    }

    /// The focused window is `borderTarget`: it is already known to be on this workspace and visible.
    private func updateDim() {
        guard config.dimInactive > 0, !isScreenLocked else { return dimmer.hideAll() }
        var frames: [CGWindowID: CGRect] = [:]
        for id in dimTargets(in: shown.values.flatMap { workspaces[$0] }, focused: borderTarget, parked: parked.union(nativeFullscreen).union(hidden)) {
            let frame = animator.isAnimating(id) ? reportedFrames[id] : windows[id]?.frame
            if let frame { frames[id] = frame }
        }
        dimmer.show(frames)
    }

    // MARK: Commands

    func execute(_ action: Action) {
        switch action {
        case .workspace(let name):
            if let ws = config.workspaces.firstIndex(of: name) {
                switchTo(workspaceToActivate(requested: ws, current: current, previous: previous,
                                             autoBackAndForth: config.workspaceAutoBackAndForth))
            }
        case .moveToWorkspace(let name): config.workspaces.firstIndex(of: name).map(moveFocused(to:))
        case .focusMonitor(let target): targetMonitor(target).map { switchTo($0) }
        case .moveToMonitor(let target): targetMonitor(target).map(moveFocused(to:))
        case .move(let direction): swap(direction)
        case .resize(let delta): resize(by: delta)
        case .layout(let layout):
            // Dwindle ratios mean nothing to master and scrolling, and the other way around.
            if layout != currentLayout, ![layout, currentLayout].allSatisfy({ $0 == .dwindle || $0 == .accordion }) {
                ratios[current] = nil
            }
            layouts[current] = layout
            self.layout()
        case .fullscreen: toggleFullscreen()
        case .backAndForth: previous.map { switchTo($0) }
        case .exec(let command): _ = try? Process.run(URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", command])
        case .mode(let mode):
            self.mode = mode
            Hotkeys.shared.activate(mode)
            updateTray()
        case .toggleFloating: toggleFloating()
        case .resetLayout:
            layouts[current] = nil
            ratios[current] = nil
            scrollOffsets[current] = nil
            // A minimum can shrink (a sidebar closed, say); this measures it again.
            for id in tiled { minimums[id] = nil }
            // Floating windows have no tile to go back to; they keep theirs until toggled.
            fullscreen.subtract(tiled)
            layout()
        case .closeAllButCurrent: closeAllButFocused()
        case .reload: reloadConfig()
        case .quit:
            save()
            Server.shared.stop()
            restoreAll()
            exit(0)
        }
    }

    /// Answers a command line query, or nil when it names a workspace that doesn't exist.
    func answer(_ query: Query, json: Bool = false) -> String? {
        let names = config.workspaces
        let listed: [Int]
        switch query {
        case .workspaces, .windows: listed = Array(names.indices)
        case .focusedWorkspace, .focusedWindows: listed = [current]
        case .occupiedWorkspaces: listed = names.indices.filter { $0 == current || !workspaces[$0].isEmpty }
        case .windowsIn(let name):
            guard let ws = names.firstIndex(of: name) else { return nil }
            listed = [ws]
        }
        switch query {
        case .workspaces, .focusedWorkspace, .occupiedWorkspaces:
            guard json else { return lines(listed.map { names[$0] }) }
            return encodeJSON(listed.map { ws in
                WorkspaceInfo(name: names[ws], focused: ws == current, visible: shown.values.contains(ws),
                              monitor: monitor(showing: ws)?.name, windows: workspaces[ws].count)
            })
        case .windows, .focusedWindows, .windowsIn:
            guard json else { return lines(listed.flatMap(windowLines(in:))) }
            let focused = focusedId
            return encodeJSON(listed.flatMap { ws in
                workspaces[ws].compactMap { id -> WindowInfo? in
                    guard let window = windows[id] else { return nil }
                    return WindowInfo(id: id, workspace: names[ws], app: appName(window), bundleId: window.bundleId,
                                      title: window.ax.get(kAXTitleAttribute) ?? "", focused: id == focused,
                                      visible: shown.values.contains(ws) && !parked.contains(id) && !hidden.contains(id), floating: floating.contains(id))
                }
            })
        }
    }

    // MARK: Window requests

    func handle(_ request: WindowRequest, reply: @escaping (Int, String) -> Void) {
        guard !isScreenLocked else { return reply(1, "the screen is locked\n") }
        func result(_ id: CGWindowID, in name: String? = nil, previous: String? = nil) -> String {
            encodeJSON(WindowResult(windowId: id, workspace: name ?? workspace(of: id).map { config.workspaces[$0] } ?? "",
                                    app: windows[id].map(appName) ?? "", previousWorkspace: previous))
        }
        switch request {
        case .focus(let id):
            guard let ws = workspace(of: id) else { return reply(1, "no window \(id)\n") }
            let previous = currentName
            if ws == current { focus(id) } else { switchTo(ws, focusing: id) }
            reply(0, result(id, previous: previous))
        case .move(let id, let name):
            guard workspace(of: id) != nil else { return reply(1, "no window \(id)\n") }
            guard let ws = config.workspaces.firstIndex(of: name) else { return reply(1, "no workspace '\(name)'\n") }
            moveWindow(id, to: ws)
            guard workspace(of: id) != ws else { return reply(0, result(id)) }
            // A floating window going to another monitor moves once AX takes the new position,
            // within three tries 0.15s apart; it stays where it was if they all fail.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                guard workspace(of: id) == ws else { return reply(1, "window \(id) could not be moved to \(name)\n") }
                reply(0, result(id))
            }
        case .close(let id):
            guard let window = windows[id], workspace(of: id) != nil else { return reply(1, "no window \(id)\n") }
            let output = result(id)
            guard let button: AXUIElement = window.ax.get(kAXCloseButtonAttribute),
                  AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                return reply(1, "window \(id) can't be closed\n")
            }
            reply(0, output)
        case .open(let app, let name):
            openApp(app, on: name, reply: reply)
        case .workspace(let name):
            guard let ws = config.workspaces.firstIndex(of: name) else { return reply(1, "no workspace '\(name)'\n") }
            let previous = currentName
            switchTo(ws)
            reply(0, encodeJSON(["workspace": name, "previous_workspace": previous]))
        }
    }

    /// Opens a new window of `spec` (a name, bundle id or .app path) straight on a workspace no
    /// monitor shows, so the user's workspace and focus stay as they are. The app's next window is
    /// routed there by `refresh` and the reply waits for it.
    private func openApp(_ spec: String, on name: String?, reply: @escaping (Int, String) -> Void) {
        guard let url = applicationURL(spec), let bundleId = Bundle(url: url)?.bundleIdentifier else {
            return reply(1, "no app '\(spec)'\n")
        }
        guard !routes.contains(where: { $0.bundleId == bundleId }) else {
            return reply(1, "\(spec) is already opening a window; wait for that reply\n")
        }
        let target: Int
        if let name {
            guard let ws = config.workspaces.firstIndex(of: name) else { return reply(1, "no workspace '\(name)'\n") }
            target = ws
        } else {
            guard let ws = emptyWorkspace(count: workspaces.count, occupied: Set(workspaces.indices.filter { !workspaces[$0].isEmpty }),
                                          shown: Set(shown.values), reserved: Set(routes.map(\.workspace))) else {
                return reply(1, "no empty hidden workspace left\n")
            }
            target = ws
        }
        routeCount += 1
        let route = Route(id: routeCount, bundleId: bundleId, workspace: target,
                          known: Set(windows.values.filter { $0.bundleId == bundleId }.map(\.id)), reply: reply)
        routes.append(route)
        func fail(_ message: String) {
            guard let i = routes.firstIndex(where: { $0.id == route.id }) else { return }
            routes.remove(at: i).reply(1, message + "\n")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { fail("\(spec) opened no new window within 10 seconds") }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first(where: { $0.activationPolicy == .regular }) {
            if pressNewWindowItem(running.processIdentifier) { return }
            // With windows already, launching it again would only bring one of them forward.
            if windows.values.contains(where: { $0.pid == running.processIdentifier }) {
                return fail("\(spec) has no New Window menu item")
            }
        }
        // Launching it, or reopening it with no windows, opens its first window. Not activating it
        // keeps focus with the user.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { fail("can't open \(spec): \(error.localizedDescription)") }
        }
    }

    private func applicationURL(_ spec: String) -> URL? {
        if spec.hasSuffix(".app"), FileManager.default.fileExists(atPath: spec) { return URL(fileURLWithPath: spec) }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec) { return url }
        if let url = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == spec })?.bundleURL { return url }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        return folders.map { URL(fileURLWithPath: "\($0)/\(spec).app") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func lines(_ items: [String]) -> String {
        items.map { $0 + "\n" }.joined()
    }

    private func windowLines(in workspace: Int) -> [String] {
        workspaces[workspace].compactMap { id in
            guard let window = windows[id] else { return nil }
            let app = appName(window)
            let title: String = window.ax.get(kAXTitleAttribute) ?? ""
            return "\(id) | \(config.workspaces[workspace]) | \(app) | \(title.replacingOccurrences(of: "\n", with: " "))"
        }
    }

    private func appName(_ window: Window) -> String {
        NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? window.bundleId
    }

    /// AeroSpace's `move`: in dwindle that means swapping places with the neighbour on that side.
    private func swap(_ direction: Direction) {
        let ids = tiled
        guard let focused = focusedId, let index = ids.firstIndex(of: focused) else { return }
        let next: Int?
        // Scrolling columns have no vertical neighbours.
        if currentLayout == .scrolling && (direction == .up || direction == .down) { return }
        if currentLayout == .accordion || currentLayout == .scrolling {
            // Accordion frames overlap and scrolling ones can be off-screen, so geometry can't find a neighbour; use list order.
            let step = direction == .left || direction == .up ? -1 : 1
            next = ids.indices.contains(index + step) ? index + step : nil
        } else {
            next = neighbor(of: index, in: tiledFrames, direction)
        }
        guard let next, let a = workspaces[current].firstIndex(of: ids[index]),
              let b = workspaces[current].firstIndex(of: ids[next]) else { return }
        workspaces[current].swapAt(a, b)
        layout()
    }

    private func resize(by delta: CGFloat) {
        let ids = tiled
        guard let focused = focusedId, let index = ids.firstIndex(of: focused) else { return }
        switch currentLayout {
        case .dwindle:
            let effective = splitRatios(of: current)
            let new = resized(effective, index: index, delta: delta, count: ids.count, in: workArea, gap: config.gapsInner(in: currentName), defaultRatio: config.dwindleSplitRatio)
            ratios[current] = keepingChosen(ratios[current] ?? [], effective: effective, resized: new, defaultRatio: config.dwindleSplitRatio)
        case .master where ids.count > 1:
            ratios[current] = [resizedMasterRatio(masterRatio(of: current), index: index, delta: delta, count: ids.count, in: workArea, gap: config.gapsInner(in: currentName))]
        case .scrolling:
            // One width for every column of the workspace, so it survives windows closing and moving.
            ratios[current] = [resizedColumnWidth(columnWidth(of: current), delta: delta, in: workArea)]
        default:
            return
        }
        layout()
    }

    /// Resize notifications come in faster than the neighbors can relayout, so they are coalesced.
    private func scheduleMouseResize(_ id: CGWindowID) {
        guard mouseResizePending == nil else { return }
        mouseResizePending = id
        DispatchQueue.main.async { [self] in
            // Mouse-up already handled it.
            guard mouseResizePending == id else { return }
            mouseResizePending = nil
            followMouseResize(id)
        }
    }

    /// A tiled window resized with the mouse moves the dividers along its dragged edges, and the
    /// other windows of its workspace make room right away. The dragged window itself is left to
    /// the app until the button goes up, when the refresh lays it out at the new ratios.
    private func followMouseResize(_ id: CGWindowID, released: Bool = false) {
        guard released || NSEvent.pressedMouseButtons & 1 != 0, let ws = workspace(of: id), shown.values.contains(ws),
              !fullscreen.contains(id), !parked.contains(id) else { return }
        let ids = tiled(in: ws)
        guard let index = ids.firstIndex(of: id), let frame = windows[id]?.frame else { return }
        let old = tiledFrames(of: ws)[index]
        guard abs(frame.width - old.width) >= 1 || abs(frame.height - old.height) >= 1 else { return lowerMinimum(of: id, to: frame.size) }
        let area = workArea(of: ws)
        let gap = config.gapsInner(in: config.workspaces[ws])
        switch layoutKind(of: ws) {
        case .dwindle:
            let effective = splitRatios(of: ws)
            let new = dragged(effective, index: index, to: frame, count: ids.count, in: area, gap: gap, defaultRatio: config.dwindleSplitRatio)
            ratios[ws] = keepingChosen(ratios[ws] ?? [], effective: effective, resized: new, defaultRatio: config.dwindleSplitRatio)
        case .master:
            // The divider is the master's right edge and every stack window's left edge.
            let delta = index == 0 ? frame.maxX - old.maxX : old.minX - frame.minX
            // A drag of only the height leaves the chosen ratio alone.
            if abs(delta) >= 1 {
                ratios[ws] = [resizedMasterRatio(masterRatio(of: ws), index: index, delta: delta, count: ids.count, in: area, gap: gap)]
            }
        case .scrolling:
            if abs(frame.width - old.width) >= 1 {
                ratios[ws] = [resizedColumnWidth(columnWidth(of: ws), delta: frame.width - old.width, in: area)]
            }
        case .accordion:
            return
        }
        lowerMinimum(of: id, to: frame.size)
        mouseResized = id
        for (other, target) in zip(ids, tiledFrames(of: ws)) where other != id && !fullscreen.contains(other) {
            guard let window = windows[other] else { continue }
            animator.cancel(other)
            if window.frame != target { window.setFrame(target) }
        }
        updateDim()
    }

    /// A window dragged below its known minimum takes less now.
    private func lowerMinimum(of id: CGWindowID, to size: CGSize) {
        guard let minimum = minimums[id] else { return }
        minimums[id] = CGSize(width: min(minimum.width, size.width), height: min(minimum.height, size.height))
    }

    private func toggleFullscreen() {
        // A window that refuses size writes would only be moved to the corner and pinned there.
        guard let id = focusedId, let window = windows[id], workspace(of: id) == current, !nativeFullscreen.contains(id),
              !appControlsSize(window.bundleId), window.ax.isSettable(kAXSizeAttribute) else { return }
        if fullscreen.remove(id) == nil {
            fullscreen.insert(id)
            if floating.contains(id) { floatingFrames[id] = animator.target(of: id) ?? window.frame }
        } else if floating.contains(id) {
            // Restored from saved state, a fullscreen floating window has no frame to go back to.
            let screen = screenRect
            animator.animate(window, to: floatingFrames.removeValue(forKey: id)
                ?? screen.insetBy(dx: screen.width * 0.2, dy: screen.height * 0.2))
        }
        layout()
        window.focus()
    }

    private func closeAllButFocused() {
        let focused = focusedId
        for id in unhidden(in: current) where id != focused {
            guard let button: AXUIElement = windows[id]?.ax.get(kAXCloseButtonAttribute) else { continue }
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
    }

    /// A workspace shown on another monitor just takes focus there; a hidden one replaces the
    /// workspace on its pinned monitor, else on the main one, and focus moves there. Where it was
    /// last shown doesn't count: a workspace once opened on the laptop screen would keep going there.
    private func switchTo(_ ws: Int, focusing target: CGWindowID? = nil) {
        guard ws != current, workspaces.indices.contains(ws) else { return }
        let slide: CGFloat = ws > current ? 1 : -1
        let visible = shown.values.contains(ws)
        if !visible, let main = mainMonitorId {
            shown[forcedMonitor(of: ws) ?? main] = ws
        }
        previous = current
        current = ws
        switchedAt = ProcessInfo.processInfo.systemUptime
        layout(slide: visible ? 0 : slide)
        focus(windowToFocus(in: target.map(hidden.contains) == true ? workspaces[ws] : unhidden(in: ws), preferred: target, remembered: lastFocus[ws]))
    }

    /// With nothing to focus, aether takes focus itself so keys don't go to a parked window, and
    /// macOS leaves a native fullscreen Space for the desktop.
    private func focus(_ id: CGWindowID?) {
        if let window = id.flatMap({ windows[$0] }) {
            window.focus()
        } else {
            anchor.focus()
        }
    }

    private func moveFocused(to ws: Int) {
        if let id = focusedId { moveWindow(id, to: ws) }
    }

    private func moveWindow(_ id: CGWindowID, to ws: Int, report: Bool = false) {
        guard let from = workspace(of: id), from != ws, workspaces.indices.contains(ws), let window = windows[id] else { return }
        window.placement.cancel()
        // A parked window has no on-screen frame to carry over; layout places it once it's shown.
        guard floating.contains(id), !nativeFullscreen.contains(id), !parked.contains(id), monitor(showing: ws) != nil else {
            return commitMove(id, from: from, to: ws, report: report)
        }
        window.placement.request(bundleId: window.bundleId, restoring: false, screen: { [self] in
            guard !isScreenLocked, workspace(of: id) == from, current == from, floating.contains(id),
                  !nativeFullscreen.contains(id), let destination = monitor(showing: ws) else { return nil }
            return destination.visible
        }, live: { [self] in
            if window.placement.pending && visibleFocus != id { return nil }
            return window.frame
        }, place: { [self] frame in
            // A floating move between displays needs only a position write. Leave membership
            // unchanged until AX accepts it, so a failed move can be retried from the source.
            animator.cancel(id)
            guard window.setPosition(frame.origin) else { return false }
            commitMove(id, from: from, to: ws, report: report)
            return true
        }, failed: { [self] in
            if report { tray.report("Could not move #\(id)") }
        })
    }

    private func commitMove(_ id: CGWindowID, from: Int, to ws: Int, report: Bool) {
        workspaces[from].removeAll { $0 == id }
        workspaces[ws].append(id)
        if lastFocus[from] == id { lastFocus[from] = nil }
        lastFocus[ws] = id
        layout()
        focus(windowToFocus(in: unhidden(in: current), remembered: lastFocus[current]))
        if report { tray.report("Moved #\(id) to \(config.workspaces[ws])") }
    }

    private func toggleFloating() {
        guard let id = focusedId, let window = windows[id], workspace(of: id) == current,
              !appControlsSize(window.bundleId) else { return }
        window.placement.cancel()
        // The toggled window leaves fullscreen, or layout would keep it covering the screen.
        fullscreen.remove(id)
        floatingFrames[id] = nil
        if floating.remove(id) == nil {
            floating.insert(id)
            let screen = screenRect
            animator.animate(window, to: screen.insetBy(dx: screen.width * 0.2, dy: screen.height * 0.2))
        }
        layout()
    }

    /// Bring every parked window back on screen so nothing is stranded in the corner after we exit.
    func restoreAll() {
        for id in parked {
            guard let window = windows[id], let frame = window.frame, let ws = workspace(of: id) else { continue }
            let screen = (monitors.first { $0.id == lastMonitor[ws] } ?? focusedMonitor)?.visible ?? screenRect
            if let target = floatingDestination(saved: window.placement.saved, live: frame, bundleId: window.bundleId, screen: screen) {
                window.setPosition(target.origin)
            }
        }
        parked.removeAll()
        // Scrolling can leave columns of shown workspaces off screen too.
        for ws in shown.values {
            let screen = screen(ws)
            for id in workspaces[ws] {
                guard let window = windows[id], let frame = window.frame, !screen.contains(frame.origin) else { continue }
                window.setPosition(centered(frame.size, in: screen))
            }
        }
    }

    // MARK: Config

    func bindHotkeys() {
        Hotkeys.shared.reset()
        for (mode, bindings) in config.modes {
            for (binding, actions) in bindings {
                Hotkeys.shared.bind(mode, binding) { [unowned self] in actions.forEach(execute) }
            }
        }
        mode = "main"
        Hotkeys.shared.activate(mode)
    }

    private func showSettings() {
        if settingsWindow == nil {
            let previousFocus = visibleFocus
            let editor = SettingsEditor(url: configURL) { [unowned self] settings in
                let restart = settings.workspaces != config.workspaces
                applyConfig(settings)
                return restart
            }
            settingsWindow = SettingsWindow(editor: editor) { [unowned self] in
                settingsWindow = nil
                if NSApp.isActive, let previousFocus, unhidden(in: current).contains(previousFocus) {
                    focus(previousFocus)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func reloadConfig() {
        guard let new = loadConfig() else { return }
        applyConfig(new)
    }

    private func applyConfig(_ settings: Settings) {
        var new = settings
        // Workspace slots are allocated at startup, so a changed list waits for a restart.
        new.workspaces = config.workspaces
        config = new
        if !config.animationsEnabled || config.animationDuration == 0 { animator.finishAll() }
        bindHotkeys()
        updateMouseMonitor()
        border.applyStyle()
        dimmer.applyStyle()
        // Force assignments may have changed: workspaces shown on the wrong monitor move.
        updateMonitors()
        refresh(followFocus: false)
    }

    // MARK: Persistence

    private var stateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/aether/state.json")
    }

    /// Written half a second after a layout (see `scheduleSave`) and on quit; skipped when nothing changed.
    private func save() {
        guard pendingRestore == nil else { return }
        let names = config.workspaces
        var state = SavedState(current: names[current], workspaces: [:], layouts: [:], ratios: [:],
                               monitors: Dictionary(uniqueKeysWithValues: shown.map { (String($0.key), names[$0.value]) }))
        for (i, ids) in workspaces.enumerated() where !ids.isEmpty {
            state.workspaces[names[i]] = ids.compactMap { id in
                windows[id].map { SavedWindow(key: $0.key, floating: floating.contains(id), fullscreen: fullscreen.contains(id)) }
            }
        }
        for (i, layout) in layouts { state.layouts[names[i]] = layout }
        for (i, r) in ratios { state.ratios[names[i]] = r }
        guard let data = try? JSONEncoder().encode(state), data != lastSaved else { return }
        lastSaved = data
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
    }

    /// Places the saved windows that can be matched now. Returns true while some saved windows are
    /// still waiting on apps whose scan was incomplete.
    private func restore(_ state: SavedState, from alive: [CGWindowID: Window], deferring incompleteApps: Set<String>) -> Bool {
        let names = config.workspaces
        let entries = names.flatMap { name in (state.workspaces[name] ?? []).map { (name, $0) } }
        let first = restoreWaiting == nil
        let waiting = restoreWaiting ?? Array(entries.indices)
        let placed = Set(workspaces.joined())
        let live = alive.keys.sorted().filter { !placed.contains($0) }.compactMap { alive[$0]?.key }
        let (matched, deferred) = matchIncrementally(saved: waiting.map { entries[$0].1.key }, alive: live, deferring: incompleteApps)
        var touched: Set<Int> = []
        for (k, id) in matched {
            let (name, saved) = entries[waiting[k]]
            guard let ws = names.firstIndex(of: name) else { continue }
            workspaces[ws].append(id)
            restoreRank[id] = waiting[k]
            touched.insert(ws)
            let fixed = appControlsSize(saved.key.bundleId)
            if saved.floating || fixed { floating.insert(id) }
            if saved.fullscreen && !fixed { fullscreen.insert(id) }
        }
        // Back in saved order; windows that arrived meanwhile keep their order after them.
        for ws in touched {
            workspaces[ws] = workspaces[ws].enumerated()
                .sorted { (restoreRank[$0.element] ?? .max, $0.offset) < (restoreRank[$1.element] ?? .max, $1.offset) }
                .map(\.element)
        }
        if first {
            for (name, layout) in state.layouts { names.firstIndex(of: name).map { layouts[$0] = layout } }
            for (name, r) in state.ratios { names.firstIndex(of: name).map { ratios[$0] = r } }
            current = names.firstIndex(of: state.current) ?? 0
            var preferred: [CGDirectDisplayID: Int] = [:]
            for (display, name) in state.monitors ?? [:] {
                if let id = CGDirectDisplayID(display), let ws = names.firstIndex(of: name) { preferred[id] = ws }
            }
            updateMonitors(preferred: preferred, keep: false)
        }
        restoreWaiting = deferred.map { waiting[$0] }
        restoreWaitingApps = Set(deferred.map { entries[waiting[$0]].1.key.bundleId })
        return !deferred.isEmpty
    }
}

private struct Route {
    let id: Int
    let bundleId: String
    let workspace: Int
    /// The app's windows before the request, which are not the one it asked for.
    let known: Set<CGWindowID>
    let reply: (Int, String) -> Void
}

private struct SavedState: Codable {
    var current: String
    var workspaces: [String: [SavedWindow]]
    var layouts: [String: Layout]
    var ratios: [String: [CGFloat]]
    /// Display id -> the workspace it showed; missing in state saved before multi-monitor support.
    var monitors: [String: String]?
}

/// A screen in AX (top-left origin) coordinates.
private struct Monitor {
    let id: CGDirectDisplayID
    let name: String
    let frame: CGRect
    let visible: CGRect
}

private struct SavedWindow: Codable {
    let key: WindowKey
    let floating: Bool
    let fullscreen: Bool
}
