import SwiftUI
import AppKit
import QuickLookThumbnailing
import Carbon.HIToolbox
import ServiceManagement

/// Asked once, at the first start: both change something outside the app, so nothing happens without a yes
/// (design-principles.md › Responsibility). Afterwards the ⌘⇧5 options and the menu bar toggle decide.
struct FirstRunView: View {
    let onDone: () -> Void
    @State private var routeSystem = true
    @State private var startAtLogin = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Willkommen bei Screenshots").font(.title2.bold()).padding([.horizontal, .top], 20)
            Form {
                Toggle(isOn: $routeSystem) {
                    Text("macOS-Screenshots (⌘⇧3/4/5) hier sammeln")
                    Text("Stellt die Bildschirmfoto-Einstellungen von macOS um: Aufnahmen landen als Datei im Screenshot-Ordner, und statt der Mini-Vorschau von macOS erscheint die Vorschau dieser App. Zurückstellen: Bildschirmfoto-App (⌘⇧5) → Optionen.")
                }
                Toggle(isOn: $startAtLogin) {
                    Text("Beim Anmelden starten")
                    Text("Damit Tastenkürzel und Vorschau immer bereitstehen. Abschaltbar im Menü in der Menüleiste.")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Weiter") {
                    if routeSystem { routeSystemScreenshotsToFiles() }
                    if startAtLogin {
                        do { try SMAppService.mainApp.register() } catch { NSLog("Login item registration failed: \(error)") }
                    }
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled() // the answer is recorded only by Weiter
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @AppStorage("autoCopy") private var autoCopy = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("editAfterCapture") private var editAfterCapture = false
    @AppStorage("copyFrame") private var copyFrame = "" // Backdrop raw value, empty = no frame
    @State private var monitor: Any?
    @State private var recording: GlobalShortcut? // the hotkey being recorded
    @State private var message = ""
    @State private var pendingDays: Int? // asks before the first cleanup trashes anything

    var body: some View {
        Form {
            Section("Tastenkürzel") {
            ForEach(GlobalShortcut.allCases) { s in
                LabeledContent(s.title) {
                    HStack {
                        Button(recording == s ? "Tasten drücken … (Esc bricht ab)" : store.hotkeyLabels[s] ?? "Festlegen …") {
                            let cancel = recording == s
                            stop()
                            if !cancel { record(s) }
                        }
                        .help("Klicken und neues Tastenkürzel drücken")
                        if s != .area, recording != s, store.hotkeyLabels[s] != nil {
                            Button { store.removeHotkey(s); message = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .help("Tastenkürzel entfernen")
                                .accessibilityLabel("Tastenkürzel für „\(s.title)“ entfernen")
                        }
                    }
                }
            }
            Text("Gelten in jeder App, auch wenn Screenshots im Hintergrund läuft.").font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
            }
            Section("Nach der Aufnahme") {
                Toggle("In die Zwischenablage kopieren", isOn: $autoCopy)
                Toggle("Direkt im Editor öffnen", isOn: $editAfterCapture)
                Toggle("Vorschaufenster zeigen", isOn: $showPreview).disabled(editAfterCapture)
            }
            Section {
                Picker("Rahmen beim Kopieren", selection: $copyFrame) {
                    Text("Ohne").tag("")
                    ForEach(Backdrop.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
            } footer: {
                Text("Kopierte Bilder bekommen Abstand, Verlauf, runde Ecken und Schatten, fertig zum Teilen. Die Datei bleibt unverändert. Bilder, die im Editor schon einen Rahmen bekommen haben, bekommen keinen zweiten.")
            }
            Section("Aufräumen") {
                Picker("Aufnahmen in den Papierkorb nach", selection: Binding(
                    get: { store.cleanupDays },
                    set: { d in
                        if d > 0, !store.expired(days: d).isEmpty { pendingDays = d } else { store.cleanupDays = d }
                    })) {
                    Text("Nie").tag(0)
                    ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) Tagen").tag($0) }
                }
                Text("Nur echte Screenshots und Bildschirmvideos, keine Favoriten, bearbeiteten Kopien, GIFs oder anderen Dateien im Ordner. Prüft stündlich.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .confirmationDialog(pendingDays.map { "\(store.expired(days: $0).count) Aufnahmen älter als \($0) Tage jetzt in den Papierkorb legen?" } ?? "",
                                isPresented: Binding(get: { pendingDays != nil }, set: { if !$0 { pendingDays = nil } })) {
                Button("In den Papierkorb") { if let d = pendingDays { store.cleanupDays = d } }
                Button("Abbrechen", role: .cancel) {}
            }
            Section("Speicherort") {
            LabeledContent("Ordner") {
                // Changing it also moves where ⌘⇧3/4/5 save.
                VStack(alignment: .trailing) {
                    Text(store.folder.path).lineLimit(1).truncationMode(.middle).help(store.folder.path)
                    HStack {
                        Button("Standard") { store.setFolder(nil) }
                            .help("Zurück auf den Schreibtisch, auch für ⌘⇧3/4/5")
                            .disabled(store.folder == desktop)
                        Button("Wählen …", action: chooseFolder)
                    }
                }
            }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { stop() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.folder
        if panel.runModal() == .OK, let url = panel.url { store.setFolder(url) }
    }

    private func record(_ s: GlobalShortcut) {
        message = ""
        recording = s
        store.pauseHotkeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            defer { stop() }
            if e.keyCode == UInt16(kVK_Escape) { return nil }
            let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !f.isDisjoint(with: [.command, .option, .control]) else {
                message = "Mindestens ⌘, ⌥ oder ⌃ verwenden."
                return nil
            }
            var mods = 0, label = ""
            if f.contains(.control) { mods |= controlKey; label += "⌃" }
            if f.contains(.option) { mods |= optionKey; label += "⌥" }
            if f.contains(.shift) { mods |= shiftKey; label += "⇧" }
            if f.contains(.command) { mods |= cmdKey; label += "⌘" }
            let key = keyNames[Int(e.keyCode)] ?? (e.characters(byApplyingModifiers: []) ?? "?").uppercased()
            label += key
            message = store.setHotkey(s, code: Int(e.keyCode), mods: mods, label: label) ?? ""
            return nil
        }
    }

    private func stop() {
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m)
        monitor = nil
        recording = nil
        store.applyHotkeys()
    }
}

/// Labels for keys whose character is invisible or a private-use glyph (F-keys, arrows, …).
let keyNames: [Int: String] = {
    var n = [kVK_Space: "Leertaste", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
             kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
             kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "Hilfe",
             kVK_ANSI_KeypadEnter: "⌤", kVK_ANSI_KeypadClear: "⌧"]
    let f = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    for (i, code) in f.enumerated() { n[code] = "F\(i + 1)" }
    return n
}()
