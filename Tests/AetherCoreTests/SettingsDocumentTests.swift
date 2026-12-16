import Foundation
import Testing
@testable import AetherCore

private func withConfig(_ source: String, _ test: (URL) throws -> Void) throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try source.write(to: file, atomically: true, encoding: .utf8)
    try test(file)
}

@Test func formLoadsDefaultsAndLeavesAnUnchangedFileIntact() throws {
    let form = try SettingsDocument(source: "")
    #expect(form.values == (try SettingsDocument(source: defaultConfig)).values)
    #expect(form.values[.layout] == ["dwindle"])
    #expect(form.values[.colors] == ["#64d2ff", "#bf5af2", "#64d2ff"])
    try withConfig(defaultConfig) { file in
        var document = try SettingsDocument(url: file)
        #expect(!document.changed)
        _ = try document.save(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == defaultConfig)
        document.values[.hover] = ["true"]
        _ = try document.save(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == defaultConfig.replacingOccurrences(of: "focus-follows-mouse = false", with: "focus-follows-mouse = true"))
    }
}

@Test func formEditsOnlyRootOptionsAndPreservesAdvancedTables() throws {
    let advanced = """
    [workspace.3]
    gaps-inner = 7
    default-layout = 'accordion'
    [workspace-to-monitor-force-assignment]
    3 = [1, 'main']
    [[on-window-detected]]
    if.app-id = 'demo'
    run = 'move-node-to-workspace 3'
    [mode.main.binding]
    alt-3 = 'workspace 3'
    """
    let source = """
    # gaps-inner = 12
    'gaps-inner'  =  8   # my gap
    future = '''
    [not.a.table]
    gaps-inner = 123
    '''
    border-colors = [
      '#aabbcc', # old
      '#ddeeff'
    ] # gradient
    \(advanced)
    """
    try withConfig(source) { file in
        var form = try SettingsDocument(url: file)
        let old = form.settings
        form.values[.inner] = ["4,5"]
        form.values[.colors] = ["#12345678"]
        form.values[.layout] = ["master"]
        form.values[.floating] = [#"org."a"\demo"#]
        let saved = try form.save(to: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.changed)
        #expect(text.hasSuffix(advanced))
        #expect(text.contains("'gaps-inner'  =  4.5   # my gap"))
        #expect(text.contains("gaps-inner = 123"))
        #expect(text.contains("] # gradient"))
        #expect(saved.settings.gapsInner == 4.5)
        #expect(saved.settings.gapsInner(in: "3") == 7)
        #expect(saved.settings.defaultLayout == .master)
        #expect(saved.settings.modes == old.modes)
        #expect(saved.settings.windowRules == old.windowRules)
        #expect(saved.settings.workspaceMonitors == old.workspaceMonitors)
        #expect(saved.values[.floating] == form.values[.floating])
        #expect(try Settings.parse(text) == saved.settings)
    }
}

@Test func formRejectsInvalidOrConflictingEditsWithoutWriting() throws {
    try withConfig("gaps-inner = 5") { file in
        for (field, input) in [(Preference.inner, "-1"), (.master, "1.1"), (.colors, "bad"), (.duration, "nan"), (.workspaces, "")] {
            var form = try SettingsDocument(url: file)
            form.values[field] = [input]
            #expect(throws: ConfigError.self) { try form.save(to: file) }
            #expect(try String(contentsOf: file, encoding: .utf8) == "gaps-inner = 5")
        }
        var form = try SettingsDocument(url: file)
        form.values[.inner] = ["8"]
        try "gaps-inner = 2".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: ConfigError.self) { try form.save(to: file) }
        #expect(try SettingsDocument(url: file).settings.gapsInner == 2)
    }
}

@Test func formSavesAllGlobalOptionsAndRetainsCRLFAndComments() throws {
    let source = "border-colors = ['#123456'] # palette\r\n# untouched\r\n"
    try withConfig(source) { file in
        var form = try SettingsDocument(url: file)
        for option in Preference.allCases {
            switch option {
            case .colors, .dimColor: form.values[option] = ["#112233"]
            case .curve: form.values[option] = ["linear"]
            case .layout: form.values[option] = ["scrolling"]
            case .workspaces: form.values[option] = ["One", "Two"]
            case .floating, .reuse: form.values[option] = ["first", "second"]
            case .smartGaps, .backAndForth, .hover, .animations, .border, .rotation, .smartBorder:
                form.values[option] = [form.values[option] == ["true"] ? "false" : "true"]
            default: form.values[option] = ["0.4"]
            }
        }
        let saved = try form.save(to: file)
        #expect(saved.values == form.values)
        #expect(try String(contentsOf: file, encoding: .utf8).hasSuffix(" # palette\r\n# untouched\r\n"))
    }
}

@Test func saveChecksForChangesAfterAConcurrentWriterFinishes() throws {
    try withConfig("gaps-inner = 5") { file in
        var form = try SettingsDocument(url: file)
        form.values[.inner] = ["8"]
        let writing = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let external = "gaps-inner = 5\ngaps-outer = 12"
        DispatchQueue.global().async {
            defer { finished.signal() }
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &error) { url in
                writing.signal()
                Thread.sleep(forTimeInterval: 0.2)
                try? external.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        try #require(writing.wait(timeout: .now() + 5) == .success)
        #expect(throws: ConfigError.self) { try form.save(to: file) }
        try #require(finished.wait(timeout: .now() + 5) == .success)
        #expect(try String(contentsOf: file, encoding: .utf8) == external)
    }
}
