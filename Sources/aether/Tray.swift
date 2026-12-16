import AetherCore
import AppKit

struct TrayWorkspace {
    let name: String
    let monitor: String?
    let windows: [TrayWindow]

    var label: String {
        let summary = windows.isEmpty ? "\(name) - Empty" : trayTitle(workspace: name, apps: windows.map(\.app))
        return monitor.map { "\(summary) (\($0))" } ?? summary
    }
}

struct TrayWindow {
    let id: CGWindowID
    let app: String
    let title: String
    let layout: String

    var label: String {
        let text = title.split(whereSeparator: \.isNewline).joined(separator: " ")
        let detail = text.isEmpty || text == app ? "" : " - " + String(text.prefix(42)) + (text.count > 42 ? "…" : "")
        return "\(app) #\(id)\(detail) (\(layout))"
    }
}

enum TrayAction: Equatable {
    case workspace(String)
    case focus(CGWindowID)
    case move(CGWindowID, String)
    case settings, quit
}

struct TraySnapshot {
    let workspaces: [TrayWorkspace]
    let current: String
    let focused: CGWindowID?
    let mode: String

    func populate(_ menu: NSMenu, perform: @escaping (TrayAction) -> Void) {
        menu.removeAllItems()
        let focus = workspaces.first { $0.name == current }?.windows.first { $0.id == focused }
        menu.addItem(.sectionHeader(title: "Aether workspace \(current)  ·  Mode \(mode)"))
        menu.addItem(withTitle: "Independent of macOS Spaces", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: focus.map { "Focused: \($0.label)" } ?? "No managed window focused", action: nil, keyEquivalent: "")
        let windows = menu.group("Focus window")
        for ws in workspaces where !ws.windows.isEmpty {
            windows.addItem(.sectionHeader(title: "Workspace \(ws.name)"))
            for window in ws.windows {
                let entry = MenuAction(window.label) { perform(.focus(window.id)) }
                entry.state = window.id == focus?.id ? .on : .off
                windows.addItem(entry)
            }
        }
        if let focus, workspaces.count > 1 {
            let move = menu.group("Move \(focus.app) #\(focus.id) to workspace")
            for ws in workspaces where ws.name != current {
                move.addItem(MenuAction(ws.label) { perform(.move(focus.id, ws.name)) })
            }
        } else {
            menu.addItem(withTitle: "Move focused window to workspace", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Switch workspace"))
        for ws in workspaces where ws.name == current || ws.monitor != nil || !ws.windows.isEmpty {
            let entry = MenuAction(ws.label) { perform(.workspace(ws.name)) }
            entry.state = ws.name == current ? .on : .off
            menu.addItem(entry)
        }
        let empty = workspaces.filter { $0.name != current && $0.monitor == nil && $0.windows.isEmpty }
        if !empty.isEmpty {
            let more = menu.group("Empty workspaces")
            for ws in empty { more.addItem(MenuAction(ws.name) { perform(.workspace(ws.name)) }) }
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction("Settings…", key: ",") { perform(.settings) })
        menu.addItem(MenuAction("Quit aether", key: "q") { perform(.quit) })
    }
}

private extension NSMenu {
    func group(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }
}

final class Tray: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private(set) var tracking = false
    var snapshot: (() -> TraySnapshot)?
    var perform: ((TrayAction) -> Void)?
    private var status = ""
    private var feedback: DispatchWorkItem?
    private var suffix = ""

    override init() {
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
    }

    func update(current: String, mode: String, count: Int, focus: String?) {
        status = "Aether \(current)" + (mode == "main" ? "" : " [\(mode)]")
        let detail = "Aether workspace \(current), \(count) windows, \(focus ?? "no managed focus"), mode \(mode)"
        item.button?.toolTip = detail
        item.button?.setAccessibilityLabel(detail)
        item.button?.title = status + suffix
    }

    func report(_ message: String) {
        feedback?.cancel()
        suffix = " · " + message
        item.button?.title = status + suffix
        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            suffix = ""
            item.button?.title = status
            feedback = nil
        }
        feedback = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reset)
    }

    // Read titles only on demand. A refresh must not replace the menu under the pointer.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !tracking, let perform else { return }
        snapshot?().populate(menu, perform: perform)
    }

    func menuWillOpen(_ menu: NSMenu) { tracking = true }
    func menuDidClose(_ menu: NSMenu) { tracking = false }
}

private final class MenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}
