import AetherCore
import AppKit
import SwiftUI

final class SettingsEditor: ObservableObject {
    enum Page: String, CaseIterable {
        case layout = "Layout", appearance = "Appearance", motion = "Motion", apps = "Windows", workspaces = "Workspaces"

        var keywords: String {
            switch self {
            case .layout: return "gaps padding ratio columns dwindle scrolling accordion master"
            case .appearance: return "border colors radius dim inactive opacity"
            case .motion: return "animation duration curve rotation"
            case .apps: return "focus mouse floating reuse apps"
            case .workspaces: return "names order switch back forth"
            }
        }
    }

    @Published var page = Page.layout
    @Published var document: SettingsDocument?
    @Published var error: String?
    @Published var message = ""
    @Published var commands = false
    private let url: URL
    private let apply: (AetherCore.Settings) -> Bool

    init(url: URL, apply: @escaping (AetherCore.Settings) -> Bool) {
        self.url = url
        self.apply = apply
        reload()
    }

    func reload() {
        do {
            document = try SettingsDocument(url: url)
            error = nil
            message = ""
        } catch {
            self.error = String(describing: error)
        }
    }

    func save() {
        guard let document, document.changed else { return }
        do {
            let saved = try document.save(to: url)
            self.document = saved
            error = nil
            message = apply(saved.settings) ? "Saved. Restart Aether to change workspace names." : "Saved and applied."
        } catch {
            self.error = String(describing: error)
        }
    }

    func select(_ page: Page) {
        self.page = page
        commands = false
    }
}

final class SettingsWindow: NSWindow, NSWindowDelegate {
    private let editor: SettingsEditor
    private let onClose: () -> Void

    init(editor: SettingsEditor, onClose: @escaping () -> Void) {
        self.editor = editor
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 620),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        title = "Aether Settings"
        isReleasedWhenClosed = false
        delegate = self
        contentView = NSHostingView(rootView: SettingsView(editor: editor))
        contentMinSize = NSSize(width: 540, height: 430)
        center()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editor.document?.changed == true else { return true }
        let prompt = NSAlert()
        prompt.messageText = "Discard changes to Aether settings?"
        prompt.addButton(withTitle: "Keep editing")
        prompt.addButton(withTitle: "Discard")
        prompt.beginSheetModal(for: sender) { response in
            if response == .alertSecondButtonReturn { sender.close() }
        }
        return false
    }

    func windowDidBecomeMain(_ notification: Notification) { Hotkeys.shared.editingSettings = true }
    func windowDidResignMain(_ notification: Notification) { Hotkeys.shared.editingSettings = false }
    func windowWillClose(_ notification: Notification) {
        if isMainWindow { Hotkeys.shared.editingSettings = false }
        onClose()
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func keyDown(with event: NSEvent) {
        if !(firstResponder is NSTextView), event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            let key = event.characters ?? ""
            if key == "?" { editor.commands = true; return }
            if let number = Int(key), (1...SettingsEditor.Page.allCases.count).contains(number) {
                editor.select(SettingsEditor.Page.allCases[number - 1])
                return
            }
        }
        super.keyDown(with: event)
    }

    // An accessory app has no Edit menu to dispatch standard field-editor shortcuts.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers ?? ""
            switch key {
            case "w": performClose(nil)
            case "s": editor.save()
            case "k": editor.commands = true
            default:
                let edits = ["a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)),
                             "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:))]
                if let action = edits[key], let text = firstResponder as? NSTextView {
                    return text.tryToPerform(action, with: nil)
                }
                return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct SettingsView: View {
    @ObservedObject var editor: SettingsEditor
    @State private var confirmReload = false
    @FocusState private var tabsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Settings", selection: $editor.page) {
                    ForEach(SettingsEditor.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).focused($tabsFocused)
                Button("Cmd+K") { editor.commands = true }
                    .accessibilityLabel("Commands and shortcuts").help("Commands and shortcuts (Cmd+K)")
            }.padding()

            if editor.document != nil {
                Form {
                    switch editor.page {
                    case .layout:
                        Section("Tiling") {
                            choices(.layout, "Default layout", ["dwindle", "accordion", "master", "scrolling"])
                            number(.inner, "Between windows", "pt")
                            number(.outer, "Screen margins", "pt")
                            toggle(.smartGaps, "Remove margins for a single tile")
                        }
                        Section("Layout defaults") {
                            number(.padding, "Accordion padding", "pt")
                            number(.split, "Dwindle split", "0.1 to 0.9")
                            number(.master, "Master width", "0.1 to 0.9")
                            number(.column, "Scrolling column width", "0.1 to 1")
                        }
                        Text("Saved layouts and workspace overrides take priority.").foregroundStyle(.secondary)
                    case .appearance:
                        Section("Focused window") {
                            toggle(.border, "Show border")
                            toggle(.smartBorder, "Hide border for a single tile")
                            number(.width, "Thickness", "pt")
                            number(.radius, "Corner radius", "pt")
                        }
                        entries(.colors, "Border colors", "Hex colors in gradient order. Use one for a solid border.")
                        Section("Inactive windows") {
                            number(.dim, "Dimming", "0 to 1")
                            color(.dimColor, "Dim color")
                        }
                    case .motion:
                        Section("Window movement") {
                            toggle(.animations, "Enable animations")
                            number(.duration, "Duration", "seconds")
                            choices(.curve, "Curve", AnimationCurve.allCases.map(\.rawValue))
                        }
                        Section("Border") {
                            toggle(.rotation, "Rotate gradient")
                            number(.seconds, "Time per rotation", "seconds")
                            Text("Turning off animations also stops rotation.").foregroundStyle(.secondary)
                        }
                    case .apps:
                        toggle(.hover, "Focus follows mouse")
                        entries(.floating, "Floating apps", "Bundle IDs for newly detected windows. iPhone Mirroring always controls its own size.")
                        entries(.reuse, "Reuse existing windows", "Bundle IDs for apps that should switch to their existing workspace when opened.")
                    case .workspaces:
                        toggle(.backAndForth, "Select current workspace to go back")
                        entries(.workspaces, "Aether workspaces", "Independent of macOS Spaces. Changes to this list require a restart. Check custom shortcuts before renaming.")
                    }
                }.formStyle(.grouped).id(editor.page)
            } else { Spacer() }

            Divider()
            HStack {
                Button("Reload") {
                    if editor.document?.changed == true { confirmReload = true } else { editor.reload() }
                }.confirmationDialog("Discard edits and reload from disk?", isPresented: $confirmReload) {
                    Button("Discard edits", role: .destructive) { editor.reload() }
                }
                if let error = editor.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).lineLimit(4).help(error)
                } else {
                    Text(editor.document?.changed == true ? "Unsaved changes" : editor.message).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply") { editor.save() }.buttonStyle(.borderedProminent)
                    .disabled(editor.document?.changed != true).help("Save and apply (Cmd+S)")
            }.padding()
        }
        .onAppear { tabsFocused = true }
        .sheet(isPresented: $editor.commands, onDismiss: { tabsFocused = true }) {
            SettingsCommands(editor: editor)
        }
    }

    private func text(_ field: Preference, index: Int = 0) -> Binding<String> {
        Binding(get: {
            guard let list = editor.document?.values[field], list.indices.contains(index) else { return "" }
            return list[index]
        }, set: { value in
            guard editor.document?.values[field]?.indices.contains(index) == true else { return }
            editor.document?.values[field]?[index] = value
        })
    }

    private func toggle(_ field: Preference, _ name: String) -> some View {
        let value = text(field)
        return Toggle(name, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = String($0) }))
    }

    private func choices(_ field: Preference, _ name: String, _ options: [String]) -> some View {
        Picker(name, selection: text(field)) {
            ForEach(options, id: \.self) { Text($0.capitalized).tag($0) }
        }
    }

    private func number(_ field: Preference, _ name: String, _ unit: String) -> some View {
        LabeledContent(name) {
            TextField(name, text: text(field)).labelsHidden().multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder).frame(width: 84).accessibilityLabel(name)
            Text(unit).foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
        }
    }

    private func color(_ field: Preference, _ name: String, index: Int = 0) -> some View {
        let value = text(field, index: index)
        return HStack {
            if let rgba = parseHexColor(value.wrappedValue) {
                Circle().fill(Color(red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba[3]))
                    .frame(width: 16, height: 16).accessibilityHidden(true)
            }
            TextField(name, text: value, prompt: Text("#rrggbb")).autocorrectionDisabled()
        }
    }

    private func entryName(_ field: Preference) -> String {
        switch field {
        case .workspaces: return "Workspace"
        case .colors: return "Color"
        case .floating: return "Floating app"
        default: return "Reuse app"
        }
    }

    private var runningApps: [(id: String, name: String)] {
        pickableApps(NSWorkspace.shared.runningApplications.map { ($0.activationPolicy, $0.bundleIdentifier, $0.localizedName) })
    }

    private func entries(_ field: Preference, _ name: String, _ hint: String) -> some View {
        let count = editor.document?.values[field]?.count ?? 0
        return Section(name) {
            Text(hint).foregroundStyle(.secondary)
            ForEach(0..<count, id: \.self) { i in
                HStack {
                    let label = "\(entryName(field)) \(i + 1)"
                    if field == .colors {
                        color(field, label, index: i)
                    } else {
                        TextField(label, text: text(field, index: i)).autocorrectionDisabled()
                    }
                    Button("Remove \(label)", systemImage: "minus.circle") {
                        editor.document?.values[field]?.remove(at: i)
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Add entry", systemImage: "plus") {
                    editor.document?.values[field]?.append("")
                }.accessibilityLabel("Add to \(name)")
                if field == .floating || field == .reuse {
                    Menu("Add running app") {
                        ForEach(runningApps, id: \.id) { app in
                            Button(app.name) { editor.document?.values[field]?.append(app.id) }
                                .disabled(editor.document?.values[field]?.contains(app.id) == true)
                        }
                    }.fixedSize()
                }
            }
        }
    }
}

/// Apps offered by "Add running app", sorted by name. Menu bar apps (LSUIElement, like Vorssaint)
/// are accessory apps and can still open windows; background-only processes can't.
func pickableApps(_ apps: [(policy: NSApplication.ActivationPolicy, id: String?, name: String?)]) -> [(id: String, name: String)] {
    var seen = Set<String>()
    return apps.compactMap { app in
        guard app.policy != .prohibited, let id = app.id, seen.insert(id).inserted else { return nil }
        return (id, app.name ?? id)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

private struct SettingsCommands: View {
    @ObservedObject var editor: SettingsEditor
    @State private var search = ""
    @FocusState private var searching: Bool

    private var matches: [SettingsEditor.Page] {
        SettingsEditor.Page.allCases.filter {
            search.isEmpty || ($0.rawValue + " " + $0.keywords).localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Search settings", text: $search).textFieldStyle(.roundedBorder).focused($searching)
                .onSubmit { if let page = matches.first { editor.select(page) } }
            if matches.isEmpty { Text("No matching section").foregroundStyle(.secondary) }
            ForEach(matches, id: \.self) { page in
                Button { editor.select(page) } label: {
                    HStack {
                        Text(page.rawValue)
                        Spacer()
                        Text(String((SettingsEditor.Page.allCases.firstIndex(of: page) ?? 0) + 1)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.vertical, 4)
            }
            Divider()
            Text("Cmd+S applies changes. Use 1 to 5 to switch sections outside text fields.").font(.callout)
            Button("Close") { editor.commands = false }.keyboardShortcut(.cancelAction)
        }.padding().frame(width: 360).onAppear { searching = true }
    }
}
