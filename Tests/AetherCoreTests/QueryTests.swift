import Testing
@testable import AetherCore

@Test func parsesWorkspaceQueries() {
    #expect(parseQuery("list-workspaces") == .workspaces)
    #expect(parseQuery("list-workspaces --focused") == .focusedWorkspace)
    #expect(parseQuery("list-workspaces --occupied") == .occupiedWorkspaces)
}

@Test func parsesWindowQueries() {
    #expect(parseQuery("list-windows") == .windows)
    #expect(parseQuery("list-windows --focused") == .focusedWindows)
    #expect(parseQuery("list-windows --workspace 3") == .windowsIn("3"))
    #expect(parseQuery("  list-windows   --workspace   B ") == .windowsIn("B"))
}

@Test func rejectsMalformedQueries() {
    #expect(parseQuery("") == nil)
    #expect(parseQuery("list-workspaces --bogus") == nil)
    #expect(parseQuery("list-workspaces --focused --occupied") == nil)
    #expect(parseQuery("list-windows --workspace") == nil)
    #expect(parseQuery("list-windows --workspace 1 2") == nil)
    #expect(parseQuery("list-windows 1") == nil)
    #expect(parseQuery("workspace 1") == nil)
}

@Test func jsonFlagWrapsAnyQuery() {
    #expect(parseQueryRequest("list-windows --json")! == (.windows, true))
    #expect(parseQueryRequest("list-windows --workspace 3 --json")! == (.windowsIn("3"), true))
    #expect(parseQueryRequest("list-windows --json --workspace 3")! == (.windowsIn("3"), true))
    #expect(parseQueryRequest("list-workspaces --occupied")! == (.occupiedWorkspaces, false))
    #expect(parseQueryRequest("list-windows --json --bogus") == nil)
    #expect(parseQueryRequest("--json") == nil)
    // A workspace named --json, with and without the flag.
    #expect(parseQueryRequest("list-windows --workspace --json")! == (.windowsIn("--json"), false))
    #expect(parseQueryRequest("list-windows --workspace --json --json")! == (.windowsIn("--json"), true))
}

@Test func parsesWindowRequestsById() {
    #expect(parseWindowRequest("focus --window-id 42") == .focus(42))
    #expect(parseWindowRequest("close --window-id 42") == .close(42))
    #expect(parseWindowRequest("move-node-to-workspace --window-id 42 B") == .move(42, to: "B"))
    #expect(parseWindowRequest("move-node-to-workspace B --window-id 42") == .move(42, to: "B"))
    // Without an id these are the focused-window commands, which `parseCommand` handles.
    #expect(parseWindowRequest("move-node-to-workspace B") == nil)
    #expect(parseWindowRequest("focus --window-id") == nil)
    #expect(parseWindowRequest("focus --window-id 0") == nil)
    #expect(parseWindowRequest("focus --window-id abc") == nil)
    #expect(parseWindowRequest("close --window-id 4 extra") == nil)
    #expect(parseWindowRequest("workspace --exact 3") == .workspace("3"))
    // Plain `workspace` stays a binding command, with its back-and-forth.
    #expect(parseWindowRequest("workspace 3") == nil)
}

@Test func openAppTakesTheRestOfTheLineAsTheApp() {
    #expect(parseWindowRequest("open-app Google Chrome") == .open(app: "Google Chrome", workspace: nil))
    #expect(parseWindowRequest("open-app --workspace Y com.mitchellh.ghostty") == .open(app: "com.mitchellh.ghostty", workspace: "Y"))
    #expect(parseWindowRequest("open-app  /Applications/My  App.app ") == .open(app: "/Applications/My  App.app", workspace: nil))
    #expect(parseWindowRequest("open-app --workspace  Y  Foo  Bar") == .open(app: "Foo  Bar", workspace: "Y"))
    #expect(parseWindowRequest("open-app") == nil)
    #expect(parseWindowRequest("open-app --workspace Y") == nil)
    #expect(parseWindowRequest("open-app --workspace") == nil)
}

@Test func encodesSnakeCaseJSONLines() {
    let result = WindowResult(windowId: 7, workspace: "Y", app: "Ghostty", previousWorkspace: "1")
    #expect(encodeJSON(result) == #"{"app":"Ghostty","previous_workspace":"1","window_id":7,"workspace":"Y"}"# + "\n")
    // A missing optional is left out instead of written as null.
    #expect(!encodeJSON(WindowResult(windowId: 7, workspace: "Y", app: "Ghostty")).contains("previous"))
}

@Test func openAppPicksTheLastFreeHiddenWorkspace() {
    #expect(emptyWorkspace(count: 5, occupied: [0, 1], shown: [0], reserved: []) == 4)
    #expect(emptyWorkspace(count: 5, occupied: [0, 4], shown: [3], reserved: [2]) == 1)
    #expect(emptyWorkspace(count: 3, occupied: [0, 1], shown: [2], reserved: []) == nil)
}
