import AetherCore
import AppKit
import Testing
@testable import aether

@MainActor @Test func editorAppliesOnlySuccessfulSavesAndReloadsFromDisk() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try "gaps-inner = 6".write(to: url, atomically: true, encoding: .utf8)
    var applied: [Settings] = []
    let editor = SettingsEditor(url: url) { saved in
        applied.append(saved)
        return saved.workspaces == ["Desk"]
    }
    #expect(editor.document?.settings.gapsInner == 6)
    editor.document?.values[.inner] = ["12"]
    editor.document?.values[.hover] = ["true"]
    editor.save()
    #expect(editor.error == nil && applied.count == 1)
    #expect(applied.first?.focusFollowsMouse == true)
    #expect(applied.first?.gapsInner == 12)
    #expect(try SettingsDocument(url: url).settings == applied.first)
    editor.document?.values[.dim] = ["2"]
    editor.save()
    #expect(editor.error != nil && applied.count == 1)
    editor.reload()
    #expect(editor.error == nil && editor.document?.changed == false)
    editor.document?.values[.workspaces] = ["Desk"]
    editor.save()
    #expect(editor.message.contains("Restart") && applied.last?.workspaces == ["Desk"])
}

@MainActor @Test func settingsWindowAcceptsKeyboardActionsWithoutGlobalBindings() throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try "".write(to: url, atomically: true, encoding: .utf8)
    let editor = SettingsEditor(url: url) { _ in false }
    let window = SettingsWindow(editor: editor, onClose: {})
    defer { window.close() }
    func key(_ character: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: character,
                                      charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0))
    }
    window.keyDown(with: try key("2"))
    #expect(editor.page == .appearance)
    editor.document?.values[.border] = ["false"]
    #expect(try window.performKeyEquivalent(with: key("s", flags: .command)))
    #expect(try SettingsDocument(url: url).settings.borderEnabled == false)
    #expect(try window.performKeyEquivalent(with: key("k", flags: .command)))
    #expect(editor.commands)
    editor.select(.apps)
    #expect(!editor.commands)
}

@Test func runningAppPickerListsMenuBarAppsButNotBackgroundOnes() {
    let apps = pickableApps([
        (.regular, "app.zen-browser.zen", "Zen"),
        (.accessory, "com.vorssaint.utils", "Vorssaint"),
        (.prohibited, "com.apple.helper", "Helper"),
        (.regular, nil, "No bundle"),
        (.regular, "app.zen-browser.zen", "Zen"),
    ])
    #expect(apps.map(\.id) == ["com.vorssaint.utils", "app.zen-browser.zen"])
}
