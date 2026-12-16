import Foundation
import TOMLDecoder

/// The editable top-level options. Keep string lists in file order, including app lists that
/// the window manager converts to sets. Numeric fields can be incomplete until Apply.
public enum Preference: String, CaseIterable, Sendable {
    case workspaces
    case inner = "gaps-inner", outer = "gaps-outer", smartGaps = "smart-gaps"
    case padding = "accordion-padding", layout = "default-layout"
    case split = "dwindle-split-ratio", master = "master-ratio", column = "scrolling-column-width"
    case backAndForth = "workspace-auto-back-and-forth", hover = "focus-follows-mouse"
    case animations = "animations-enabled", duration = "animation-duration", curve = "animation-curve"
    case border = "border-enabled", rotation = "border-animation-enabled", smartBorder = "smart-border"
    case width = "border-width", radius = "border-radius", seconds = "border-rotation-seconds"
    case colors = "border-colors", dim = "dim-inactive", dimColor = "dim-color"
    case floating = "floating-apps", reuse = "reuse-window-apps"

    fileprivate func read(_ table: TOMLTable) throws -> [String] {
        switch self {
        case .workspaces, .colors, .floating, .reuse:
            let values = try table.array(forKey: rawValue)
            return try (0..<values.count).map { try values.string(atIndex: $0) }
        case .layout, .curve, .dimColor:
            return [try table.string(forKey: rawValue)]
        case .smartGaps, .backAndForth, .hover, .animations, .border, .rotation, .smartBorder:
            return [String(try table.bool(forKey: rawValue))]
        default:
            if let n = try? table.integer(forKey: rawValue) { return [String(n)] }
            return [String(try table.float(forKey: rawValue))]
        }
    }

    fileprivate func encode(_ values: [String]) throws -> String {
        func quote(_ text: String) -> String {
            var result = "\""
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\"": result += "\\\""
                case "\\": result += "\\\\"
                case _ where scalar.value < 32 || scalar.value == 127:
                    result += String(format: "\\u%04X", scalar.value)
                default: result.unicodeScalars.append(scalar)
                }
            }
            return result + "\""
        }

        let value = values.first ?? ""
        switch self {
        case .workspaces, .colors, .floating, .reuse:
            guard !values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw ConfigError(description: "Remove empty entries from \(rawValue).")
            }
            return "[" + values.map(quote).joined(separator: ", ") + "]"
        case .layout, .curve, .dimColor:
            return quote(value)
        case .smartGaps, .backAndForth, .hover, .animations, .border, .rotation, .smartBorder:
            guard let flag = Bool(value) else { throw ConfigError(description: "Invalid \(rawValue).") }
            return String(flag)
        default:
            guard let number = Double(value.replacingOccurrences(of: ",", with: ".")), number.isFinite, number >= 0 else {
                throw ConfigError(description: "Enter a nonnegative number for \(rawValue).")
            }
            return String(number)
        }
    }
}

public struct SettingsDocument {
    private let source: String
    private let original: [Preference: [String]]
    public let settings: Settings
    public var values: [Preference: [String]]
    public var changed: Bool { values != original }

    public init(source: String) throws {
        settings = try Settings.parse(source)
        let user = try TOMLTable(source: source)
        let defaults = try TOMLTable(source: defaultConfig)
        var fields: [Preference: [String]] = [:]
        for field in Preference.allCases {
            fields[field] = try field.read(user.contains(key: field.rawValue) ? user : defaults)
        }
        self.source = source
        original = fields
        values = fields
    }

    public init(url: URL) throws {
        try self.init(source: String(contentsOf: url, encoding: .utf8))
    }

    /// Ask the existing TOML parser where each root assignment ends. This skips strings,
    /// comments and multiline arrays without interpreting their contents as more settings.
    private func editedSource() throws -> String {
        var edits: [String: String] = [:]
        for field in Preference.allCases where values[field] != original[field] {
            edits[field.rawValue] = try field.encode(values[field] ?? [])
        }
        guard !edits.isEmpty else { return source }
        var result = ""
        var rest = source[...]
        while !rest.isEmpty {
            let line = rest.prefix { !$0.isNewline }
            let trimmed = line.drop(while: \.isWhitespace)
            if trimmed.first == "[" { break }
            if trimmed.isEmpty || trimmed.first == "#" {
                let part = rest.prefix(line.count + 1)
                result += part
                rest = rest.dropFirst(part.count)
                continue
            }
            var end = line.endIndex
            while (try? TOMLTable(source: String(rest[..<end]))) == nil {
                guard end != rest.endIndex else { throw ConfigError(description: "Cannot locate the setting in config.toml.") }
                end = rest[rest.index(after: end)...].prefix { !$0.isNewline }.endIndex
            }
            let assignment = rest[..<end]
            let table = try TOMLTable(source: String(assignment))
            if let key = table.keys.first, let replacement = edits.removeValue(forKey: key),
               let equals = assignment.firstIndex(of: "=") {
                let start = assignment[assignment.index(after: equals)...].drop(while: \.isWhitespace).startIndex
                // A # inside a color string or an unfinished array cannot end a valid assignment.
                let comment = assignment.indices.first { i in
                    assignment[i] == "#" && (try? TOMLTable(source: String(assignment[..<i]))) != nil
                } ?? end
                let suffix = assignment[..<comment].lastIndex { !$0.isWhitespace }.map { assignment.index(after: $0) } ?? comment
                result += assignment[..<start] + replacement + assignment[suffix...]
            } else {
                result += assignment
            }
            rest = rest[end...]
        }
        let newline = source.contains("\r\n") ? "\r\n" : "\n"
        let additions = edits.keys.sorted().map { "\($0) = \(edits[$0]!)" + newline }.joined()
        return additions + result + rest
    }

    /// Parse before touching the file, and refuse to overwrite edits made since the form opened.
    public func save(to url: URL) throws -> SettingsDocument {
        let updated = try editedSource()
        let document = try SettingsDocument(source: updated)
        let target = url.resolvingSymlinksInPath()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { file in
            result = Result {
                guard try Data(contentsOf: file) == Data(source.utf8) else {
                    throw ConfigError(description: "config.toml changed on disk. Reload before saving.")
                }
                if updated != source { try Data(updated.utf8).write(to: file, options: .atomic) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ConfigError(description: "Could not coordinate the save of config.toml.") }
        try result.get()
        return document
    }
}
