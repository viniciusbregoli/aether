import Foundation

/// Read-only requests the command line can make, as opposed to `Action`s that change state.
public enum Query: Equatable, Sendable {
    case workspaces
    case focusedWorkspace
    case occupiedWorkspaces
    case windows
    case windowsIn(String)
    case focusedWindows
}

/// Parses `list-workspaces` and `list-windows` with their flags. Anything else is nil.
public func parseQuery(_ command: String) -> Query? {
    let words = command.split(separator: " ").map(String.init)
    guard let name = words.first else { return nil }
    let args = Array(words.dropFirst())
    switch (name, args) {
    case ("list-workspaces", []): return .workspaces
    case ("list-workspaces", ["--focused"]): return .focusedWorkspace
    case ("list-workspaces", ["--occupied"]): return .occupiedWorkspaces
    case ("list-windows", []): return .windows
    case ("list-windows", ["--focused"]): return .focusedWindows
    case ("list-windows", _) where args.count == 2 && args[0] == "--workspace": return .windowsIn(args[1])
    default: return nil
    }
}

/// `parseQuery` plus a `--json` flag anywhere after the command name. A workspace may be named
/// `--json`, so the word after `--workspace` is never the flag.
public func parseQueryRequest(_ command: String) -> (query: Query, json: Bool)? {
    let words = command.split(separator: " ").map(String.init)
    let flags = words.indices.filter { $0 > 0 && words[$0] == "--json" && words[$0 - 1] != "--workspace" }
    let rest = words.indices.filter { !flags.contains($0) }.map { words[$0] }
    return parseQuery(rest.joined(separator: " ")).map { ($0, !flags.isEmpty) }
}

/// Requests for scripts and agents. They name a window by id instead of acting on the focused one,
/// which is whatever the user or an app last clicked, and they reply with JSON or an error.
public enum WindowRequest: Equatable, Sendable {
    case focus(UInt32)
    case move(UInt32, to: String)
    case close(UInt32)
    /// Shows a workspace even when it is already current, where `workspace` with
    /// `workspace-auto-back-and-forth` would go back to the previous one.
    case workspace(String)
    /// Opens a new window of the app on `workspace`, or on an empty hidden one.
    case open(app: String, workspace: String?)
}

/// AeroSpace's spellings: `focus --window-id <id>`, `close --window-id <id>` and
/// `move-node-to-workspace --window-id <id> <name>` (either order), plus aether's
/// `open-app [--workspace <name>] <app>`, where the app is the rest of the line as written, so
/// names and paths may have spaces, even several in a row.
public func parseWindowRequest(_ command: String) -> WindowRequest? {
    let words = command.split(separator: " ").map(String.init)
    guard let name = words.first else { return nil }
    var args = Array(words.dropFirst())
    if name == "open-app" {
        func dropWord(_ text: Substring) -> Substring {
            text.drop { $0 == " " }.drop { $0 != " " }.drop { $0 == " " }
        }
        var rest = dropWord(Substring(command))
        var workspace: String?
        if args.first == "--workspace" {
            guard args.count >= 2 else { return nil }
            workspace = args[1]
            rest = dropWord(dropWord(rest))
        }
        let app = String(rest).trimmingCharacters(in: .whitespaces)
        guard !app.isEmpty, !app.hasPrefix("--") else { return nil }
        return .open(app: app, workspace: workspace)
    }
    if name == "workspace", args.count == 2, args[0] == "--exact" { return .workspace(args[1]) }
    guard let flag = args.firstIndex(of: "--window-id"), args.indices.contains(flag + 1),
          let id = UInt32(args[flag + 1]), id > 0 else { return nil }
    args.removeSubrange(flag...flag + 1)
    switch (name, args.count) {
    case ("focus", 0): return .focus(id)
    case ("close", 0): return .close(id)
    case ("move-node-to-workspace", 1): return .move(id, to: args[0])
    default: return nil
    }
}

public struct WindowInfo: Codable, Equatable, Sendable {
    public let id: UInt32
    public let workspace: String
    public let app: String
    public let bundleId: String
    public let title: String
    public let focused: Bool
    /// On a monitor now, as opposed to parked with a hidden workspace.
    public let visible: Bool
    public let floating: Bool

    public init(id: UInt32, workspace: String, app: String, bundleId: String, title: String, focused: Bool, visible: Bool, floating: Bool) {
        self.id = id
        self.workspace = workspace
        self.app = app
        self.bundleId = bundleId
        self.title = title
        self.focused = focused
        self.visible = visible
        self.floating = floating
    }
}

public struct WorkspaceInfo: Codable, Equatable, Sendable {
    public let name: String
    public let focused: Bool
    public let visible: Bool
    public let monitor: String?
    public let windows: Int

    public init(name: String, focused: Bool, visible: Bool, monitor: String?, windows: Int) {
        self.name = name
        self.focused = focused
        self.visible = visible
        self.monitor = monitor
        self.windows = windows
    }
}

/// The reply to a `WindowRequest`.
public struct WindowResult: Codable, Equatable, Sendable {
    public let windowId: UInt32
    public let workspace: String
    public let app: String
    /// For `focus`: where the user was, to switch back to.
    public let previousWorkspace: String?

    public init(windowId: UInt32, workspace: String, app: String, previousWorkspace: String? = nil) {
        self.windowId = windowId
        self.workspace = workspace
        self.app = app
        self.previousWorkspace = previousWorkspace
    }
}

/// One line of JSON with snake_case keys, the shape agents and `jq` expect.
public func encodeJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) + "\n" } ?? "null\n"
}

/// The workspace `open-app` uses: empty, shown on no monitor, and not promised to another request.
/// It counts from the end of the list, so the user's first workspaces stay free.
public func emptyWorkspace(count: Int, occupied: Set<Int>, shown: Set<Int>, reserved: Set<Int>) -> Int? {
    (0..<count).reversed().first { !occupied.contains($0) && !shown.contains($0) && !reserved.contains($0) }
}
