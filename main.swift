import SwiftUI
import AppKit
import QuickLookThumbnailing
import Carbon.HIToolbox
import ServiceManagement

/// Actions with a global hotkey, set in Settings. The raw value is the Carbon hotkey id.
enum GlobalShortcut: UInt32, CaseIterable, Identifiable {
    case area = 1, window, text
    var id: Self { self }
    var title: String {
        switch self {
        case .area: "Bereichs-Screenshot"
        case .window: "Fenster-Screenshot"
        case .text: "Text aus Bereich kopieren"
        }
    }
    /// Start of its UserDefaults keys (+ "Code", "Mods", "Label").
    var key: String {
        switch self {
        case .area: "hotkey"
        case .window: "hotkeyWindow"
        case .text: "hotkeyText"
        }
    }
}

// Global hotkeys via Carbon: work system-wide without Accessibility permission.
enum HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var refs: [UInt32: EventHotKeyRef] = [:]
    private static var installed = false

    /// Replaces the hotkey with this id. Returns false if the combination is taken by another app.
    static func register(id: UInt32, keyCode: Int, modifiers: Int, action: @escaping () -> Void) -> Bool {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var pressed = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard status == noErr, let action = HotKey.actions[pressed.id] else { return OSStatus(eventNotHandledErr) }
                action()
                return noErr
            }, 1, &spec, nil, nil)
            installed = true
        }
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: OSType(0x5348_4F54), id: id), // 'SHOT'
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Hotkey registration failed: \(status)") }
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        actions[id] = action
        return true
    }

    static func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }
}

struct MenuContent: View {
    @ObservedObject var store: Store
    @ObservedObject var updater: Updater
    @ObservedObject private var pins = Pins.shared
    @ObservedObject private var recorder = Recorder.shared
    @AppStorage("videoAudio") private var videoAudio = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title("Bereich aufnehmen …", .area)) { store.capture(["-i"]) }
        Button(title("Fenster aufnehmen …", .window)) { store.capture(["-i", "-w"]) }
        Button("Bildschirm aufnehmen") { store.capture([]) }
        Button("Letzten Bereich erneut aufnehmen") { store.captureLastArea() }.disabled(store.lastArea == nil)
        Button(title("Text aus Bereich kopieren …", .text)) { store.captureText() }
        Button("Scroll-Screenshot (automatisch) …") { ScrollCapture.start(store: store, auto: true) }
        Button("Scroll-Screenshot (selbst scrollen) …") { ScrollCapture.start(store: store, auto: false) }
        if recorder.since != nil {
            Button("Videoaufnahme beenden") { recorder.stop() }
        } else {
            Button("Bildschirmvideo …") { store.recordVideo() }
        }
        Toggle("Video mit Mikrofon", isOn: $videoAudio).disabled(recorder.since != nil)
        Picker("Selbstauslöser", selection: $store.timer) {
            Text("Aus").tag(0)
            ForEach([3, 5, 10], id: \.self) { Text("\($0) Sekunden").tag($0) }
        }
        if !pins.panels.isEmpty {
            Divider()
            if pins.clickThrough { Button("Durchklicken beenden") { pins.endClickThrough() } }
            Button("Angeheftete lösen (\(pins.panels.count))") { pins.closeAll() }
        }
        Divider()
        Button("Galerie öffnen") { openWindow(id: "main"); NSApp.activate() }
        SettingsLink { Text("Einstellungen …") }
        Toggle("Beim Anmelden starten", isOn: Binding(
            get: { SMAppService.mainApp.status == .enabled },
            set: { on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { NSAlert(error: error).runModal() }
            }))
        if updater.enabled || updater.usesSparkle {
            Divider()
            UpdateItems(updater: updater)
        }
        Divider()
        Button("Beenden") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    /// The menu title with its global hotkey, if one is set.
    private func title(_ text: String, _ s: GlobalShortcut) -> String { store.hotkeyLabels[s].map { "\(text) (\($0))" } ?? text }
}

/// The update entries, in the menu bar extra and in the app menu under "Über Screenshots".
struct UpdateItems: View {
    @ObservedObject var updater: Updater
    var body: some View {
        if updater.enabled {
            if updater.installing {
                Text("Update wird installiert …")
            } else if updater.available > 0 {
                Button("Update installieren (\(updater.available) neue Änderung\(updater.available == 1 ? "" : "en"))") { updater.confirmInstall() }
            } else {
                Button("Nach Updates suchen") { Task { await updater.check(manual: true) } }
            }
        } else if updater.usesSparkle {
            Button("Nach Updates suchen") { updater.checkWithSparkle() }
        }
    }
}

/// Every command in the menu bar (the-menu-bar.md: list commands there even when the toolbar has them).
/// Gallery and editor commands act through the focused scene's GalleryActions / EditorActions.
struct AppCommands: Commands {
    @ObservedObject var store: Store
    @ObservedObject var updater: Updater
    @FocusedValue(\.gallery) private var gallery
    @FocusedValue(\.editor) private var editor
    // the gallery's trash undo; read on each update of the menus (the store publishes after every trash and restore)
    private var galleryUndo: UndoManager? { NSApp.windows.first { $0.identifier?.rawValue == "main" }?.undoManager }
    private func undoTitle(_ name: String?, _ verb: String = "Rückgängig") -> String {
        if let name, !name.isEmpty { "\(verb): \(name)" } else { verb }
    }
    @AppStorage("sortKey") private var sortKey: SortKey = .date
    @AppStorage("sortAscending") private var ascending = false
    @AppStorage("groupByDay") private var grouped = true
    @AppStorage("videoAudio") private var videoAudio = false

    private var count: Int { gallery?.count ?? 0 }

    var body: some Commands {
        CommandMenu("Aufnahme") {
            // "…": the capture waits for a region or window to be picked (menus.md › ellipsis); Bildschirm starts at once
            Button("Bereich aufnehmen …") { store.capture(["-i"]) }.keyboardShortcut("1")
            Button("Fenster aufnehmen …") { store.capture(["-i", "-w"]) }.keyboardShortcut("2")
            Button("Bildschirm aufnehmen") { store.capture([]) }.keyboardShortcut("3")
            Button("Letzten Bereich erneut aufnehmen") { store.captureLastArea() }.keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(store.lastArea == nil)
            Button("Text aus Bereich kopieren …") { store.captureText() }
            Button("Scroll-Screenshot (automatisch) …") { ScrollCapture.start(store: store, auto: true) }.keyboardShortcut("4")
            Button("Scroll-Screenshot (selbst scrollen) …") { ScrollCapture.start(store: store, auto: false) }
            Button("Bildschirmvideo …") { store.recordVideo() }.keyboardShortcut("5")
            Toggle("Video mit Mikrofon", isOn: $videoAudio)
            Divider()
            Picker("Selbstauslöser", selection: $store.timer) {
                Text("Aus").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0) Sekunden").tag($0) }
            }
            Divider()
            // the preview panel's actions, reachable without the pointer and after the panel has closed
            Button("Letzte Aufnahme kopieren") { if let s = store.shots.first { store.copy(url: s.url); PreviewPanel.close() } }
                .disabled(store.shots.isEmpty)
            Button("Letzte Aufnahme bearbeiten") { if let s = store.shots.first { PreviewPanel.close(); store.requestEdit(s.url) } }
                .disabled(store.shots.isEmpty)
            Button("Letzte Aufnahme anheften") { if let s = store.shots.first { store.pin(url: s.url); PreviewPanel.close() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(store.shots.isEmpty)
            Button("Letzte Aufnahme in den Papierkorb legen") { if let s = store.shots.first { store.trash(url: s.url); PreviewPanel.close() } }
                .disabled(store.shots.isEmpty)
        }
        // replacing .newItem also drops the editor WindowGroup's "Neues Fenster", which would open an empty editor
        // one group: .saveItem does not exist without a document scene, and a second group at .newItem is dropped
        CommandGroup(after: .appInfo) { UpdateItems(updater: updater) }
        CommandGroup(replacing: .newItem) {
            Button("Als Kopie sichern") { editor?.saveCopy() }.keyboardShortcut("s").disabled(editor == nil)
            Button("Original überschreiben") { editor?.overwrite() }.disabled(editor == nil)
            Divider()
            Button("Im Editor öffnen") { gallery?.open() }.disabled(count != 1)
            Button("In Vorschau öffnen") { gallery?.preview() }.disabled(count != 1)
            Button("Umbenennen …") { gallery?.rename() }.disabled(count != 1)
            Button("Im Finder zeigen") { gallery?.reveal() }.disabled(count == 0)
            Button("Verschieben nach …") { gallery?.move() }.disabled(count == 0)
            Button("Exportieren nach …") { gallery?.export() }.disabled(count == 0)
            Divider()
            // no ⌘⌫ here: as a menu shortcut it would also fire while the search field is being edited;
            // the gallery's key monitor handles ⌫ / ⌘⌫ outside text fields
            Button("In den Papierkorb legen") { gallery?.trash() }.disabled(count == 0)
        }
        CommandGroup(replacing: .undoRedo) {
            // the editor keeps its own history; anywhere else (text fields) the standard undo: / redo: actions run
            Button(editor.map { $0.undoName.map { "Rückgängig: \($0)" } ?? "Rückgängig" } ?? undoTitle(galleryUndo?.undoActionName)) {
                if let editor { editor.undo() } else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z").disabled(editor.map { !$0.canUndo } ?? false)
            Button(editor.map { $0.redoName.map { "Wiederholen: \($0)" } ?? "Wiederholen" } ?? undoTitle(galleryUndo?.redoActionName, "Wiederholen")) {
                if let editor { editor.redo() } else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(editor.map { !$0.canRedo } ?? false)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Text kopieren (OCR)") { if let editor { editor.copyText() } else { gallery?.copyText() } }
                .disabled(editor == nil && count != 1)
        }
        CommandGroup(before: .toolbar) {
            Picker("Sortieren nach", selection: $sortKey) {
                ForEach(SortKey.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Reihenfolge", selection: $ascending) {
                Text("Absteigend").tag(false)
                Text("Aufsteigend").tag(true)
            }
            Toggle("Nach Tag gruppieren", isOn: $grouped)
            Divider()
            Button("Aktualisieren") { store.reload() }.keyboardShortcut("r")
            Divider()
        }
        CommandMenu("Werkzeug") {
            Picker("Werkzeug", selection: editor?.tool ?? .constant(.arrow)) {
                ForEach(Tool.allCases) { Text("\($0.rawValue) (\($0.key.uppercased()))").tag($0) }
            }
            .pickerStyle(.inline)
            .disabled(editor == nil)
            Divider()
            Button("Markierung löschen") { editor?.deleteMark() }.disabled(!(editor?.canDelete ?? false))
        }
        CommandMenu("Bild") {
            ImageOpButtons { editor?.apply($0) }.disabled(editor == nil)
        }
    }
}

/// Asks before quitting throws away unsaved editor changes (the editor windows mark them with isDocumentEdited).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let edited = sender.windows.filter(\.isDocumentEdited)
        guard !edited.isEmpty else { return .terminateNow }
        edited[0].makeKeyAndOrderFront(nil)
        let a = NSAlert()
        a.messageText = edited.count == 1 ? "Ungesicherte Änderungen in „\(edited[0].title)“ verwerfen?"
                                          : "Ungesicherte Änderungen in \(edited.count) Editor-Fenstern verwerfen?"
        a.informativeText = "Beim Beenden gehen sie verloren."
        a.addButton(withTitle: "Abbrechen") // first = default (↩): the safe choice
        a.addButton(withTitle: "Verwerfen und beenden").hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main struct ScreenshotsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    @StateObject private var updater = Updater()
    @ObservedObject private var recorder = Recorder.shared

    init() {
        // Builds up to 2026-12 were "local.screenshots": take over their settings (folder, shortcut, choices) once.
        if let id = Bundle.main.bundleIdentifier { adoptDefaults(from: legacyBundleID, into: id) }
        // Versions before the first-run sheet changed the system settings silently (flag systemShotsToFiles):
        // those users were set up already and are not asked again.
        UserDefaults.standard.register(defaults: ["firstRunAsked": UserDefaults.standard.bool(forKey: "systemShotsToFiles")])
    }

    var body: some Scene {
        Window("Screenshots", id: "main") { ContentView(store: store).frame(minWidth: 800, minHeight: 500) }
            .commands { AppCommands(store: store, updater: updater) }
        WindowGroup("Editor", id: "editor", for: URL.self) { $url in
            if let url { EditorWindow(url: url) }
        }
        Settings { SettingsView(store: store) }
        MenuBarExtra { MenuContent(store: store, updater: updater) } label: {
            // a recording shows in the menu bar; its menu has "Videoaufnahme beenden"
            Image(systemName: recorder.since == nil ? "camera.viewfinder" : "record.circle")
                .accessibilityLabel(recorder.since == nil ? "Screenshots" : "Screenshots, Videoaufnahme läuft")
        }
    }
}
