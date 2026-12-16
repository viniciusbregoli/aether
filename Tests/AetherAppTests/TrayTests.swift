import AppKit
import Testing
@testable import aether

@MainActor @Test func menuSelectsSpecificWindowsAndEmptyWorkspaces() throws {
    let first = TrayWindow(id: 41, app: "Editor", title: "Notes\nToday", layout: "Floating")
    let second = TrayWindow(id: 42, app: "Editor", title: first.title, layout: "dwindle")
    let entries = [TrayWorkspace(name: "1", monitor: "Built-in", windows: [first, second]),
                   TrayWorkspace(name: "3", monitor: nil, windows: []),
                   TrayWorkspace(name: "Docs", monitor: "Desk", windows: [])]
    _ = NSApplication.shared
    let menu = NSMenu()
    var actions: [TrayAction] = []
    TraySnapshot(workspaces: entries, current: "1", focused: 42, mode: "main").populate(menu) { actions.append($0) }
    #expect(menu.items.contains { $0.title == "1 - Editor (Built-in)" && $0.state == .on })
    let focus = try #require(menu.item(withTitle: "Focus window")?.submenu)
    #expect(focus.items[1].title == "Editor #41 - Notes Today (Floating)")
    #expect(focus.items[2].state == .on)
    focus.performActionForItem(at: 1)
    let move = try #require(menu.item(withTitle: "Move Editor #42 to workspace")?.submenu)
    #expect(move.items.map(\.title) == ["3 - Empty", "Docs - Empty (Desk)"])
    move.performActionForItem(at: 0)
    let empty = try #require(menu.item(withTitle: "Empty workspaces")?.submenu)
    empty.performActionForItem(at: 0)
    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Settings…"))
    #expect(actions == [.focus(41), .move(42, "3"), .workspace("3"), .settings])

    TraySnapshot(workspaces: entries, current: "3", focused: 42, mode: "service").populate(menu) { actions.append($0) }
    #expect(menu.item(withTitle: "No managed window focused") != nil)
    #expect(menu.item(withTitle: "Move Editor #42 to workspace") == nil)
    #expect(menu.items.contains { $0.title == "3 - Empty" && $0.state == .on })
}
