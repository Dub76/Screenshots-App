import SwiftUI
import AppKit
import QuickLookThumbnailing
import Carbon.HIToolbox
import ServiceManagement

// Global hotkey via Carbon: works system-wide without Accessibility permission.
enum HotKey {
    static var action: (() -> Void)?
    private static var ref: EventHotKeyRef?

    private static var installed = false

    /// Replaces the current hotkey. Returns false if the combination is taken by another app.
    static func register(keyCode: Int, modifiers: Int, action: @escaping () -> Void) -> Bool {
        self.action = action
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in HotKey.action?(); return noErr }, 1, &spec, nil, nil)
            installed = true
        }
        unregister()
        let id = EventHotKeyID(signature: OSType(0x5348_4F54), id: 1) // 'SHOT'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Hotkey registration failed: \(status)") }
        return status == noErr
    }

    static func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif"]

// Same folder macOS uses for Cmd+Shift+3/4/5, so system screenshots show up too.
let systemFolder: URL = {
    if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
        return URL(fileURLWithPath: (loc as NSString).expandingTildeInPath, isDirectory: true)
    }
    return desktop
}()

/// macOS default screenshot folder.
let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]

/// Points Cmd+Shift+3/4/5 at `url`; nil restores the macOS default (Desktop).
func setSystemScreenshotFolder(_ url: URL?) {
    let args = url.map { ["write", "com.apple.screencapture", "location", $0.path] } ?? ["delete", "com.apple.screencapture", "location"]
    runAll([("/usr/bin/defaults", args), ("/usr/bin/killall", ["SystemUIServer"])]) // restart applies it
}

/// Makes Cmd+Shift+3/4/5 save a file (not only the clipboard) without the macOS floating thumbnail,
/// so the app's own preview is the only one and the file appears at once.
func routeSystemScreenshotsToFiles() {
    runAll([("/usr/bin/defaults", ["write", "com.apple.screencapture", "target", "file"]),
            ("/usr/bin/defaults", ["write", "com.apple.screencapture", "target-screenshot", "file"]),
            ("/usr/bin/defaults", ["write", "com.apple.screencapture", "show-thumbnail", "-bool", "false"]),
            ("/usr/bin/killall", ["SystemUIServer"])])
}

private func runAll(_ commands: [(String, [String])]) {
    for (tool, a) in commands {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = a
        try? p.run()
        p.waitUntilExit()
    }
}

/// macOS tags every screenshot file (its own and `screencapture`'s); edited copies don't have it.
func isScreenCapture(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0
}

@MainActor final class Store: ObservableObject {
    @Published var shots: [Shot] = []
    /// Where captures are saved and what the gallery shows. Unset = the system screenshot folder.
    @Published private(set) var folder = UserDefaults.standard.url(forKey: "folder") ?? systemFolder
    @Published var hotkeyLabel = UserDefaults.standard.string(forKey: "hotkeyLabel") ?? "⌥⇧4"
    /// Screenshots older than this many days go to the Trash (0 = off).
    @Published var cleanupDays = UserDefaults.standard.integer(forKey: "cleanupDays") {
        didSet { UserDefaults.standard.set(cleanupDays, forKey: "cleanupDays"); cleanup() }
    }
    private var cleanupTimer: Timer?

    func expired(days: Int) -> [Shot] { expiredShots(shots, days: days, isScreenshot: isScreenCapture) }

    /// Moves expired screenshots to the Trash (recoverable). Silent: runs in the background.
    func cleanup() {
        let old = expired(days: cleanupDays)
        guard !old.isEmpty else { return }
        for s in old {
            do { try FileManager.default.trashItem(at: s.url, resultingItemURL: nil) }
            catch { NSLog("Cleanup could not trash \(s.url.lastPathComponent): \(error)") }
        }
        NSLog("Cleanup moved \(old.count) screenshot(s) older than \(cleanupDays) days to the Trash")
        reload()
    }

    /// Self-timer in seconds for every capture (0 = off).
    @Published var timer = UserDefaults.standard.integer(forKey: "timer") {
        didSet { UserDefaults.standard.set(timer, forKey: "timer") }
    }
    private var watcher: DispatchSourceFileSystemObject?
    /// Screenshot the preview panel asked to edit; ContentView picks it up.
    @Published var editRequest: URL?
    var editorDirty = false
    var openMain: (() -> Void)? // set by ContentView, which has the openWindow action

    init() {
        reload()
        applyHotkey()
        watch()
        cleanup()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanup() }
        }
        // Test hook: `open -a Screenshots --args -captureOnLaunch YES` takes a full-screen shot at start.
        // Test hook: `open -a Screenshots --args -scrollTestRect 100,100,400,300` runs a 2 s scroll capture there.
        if let v = UserDefaults.standard.string(forKey: "scrollTestRect")?.split(separator: ",").compactMap({ Double($0) }), v.count == 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                ScrollCapture.runFixed(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]), store: self, seconds: 2,
                                     auto: UserDefaults.standard.bool(forKey: "scrollTestAuto"))
            }
        }
        if UserDefaults.standard.bool(forKey: "captureOnLaunch") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.capture([]) }
        }
    }

    /// Also moves the macOS screenshot folder there. nil resets both to the Desktop.
    func setFolder(_ url: URL?) {
        if let url { UserDefaults.standard.set(url, forKey: "folder") } else { UserDefaults.standard.removeObject(forKey: "folder") }
        setSystemScreenshotFolder(url)
        folder = url ?? desktop
        known = nil // don't announce the new folder's existing files
        reload()
        watch()
    }

    private func watch() {
        watcher?.cancel()
        watcher = nil
        // Refresh when files appear/vanish in the folder (e.g. Cmd+Shift+4 shots).
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reload() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    /// Registers the saved region-screenshot hotkey (default ⌥⇧4).
    @discardableResult func applyHotkey() -> Bool {
        let d = UserDefaults.standard
        let code = d.object(forKey: "hotkeyCode") as? Int ?? kVK_ANSI_4
        let mods = d.object(forKey: "hotkeyMods") as? Int ?? (optionKey | shiftKey)
        return HotKey.register(keyCode: code, modifiers: mods) { [weak self] in
            MainActor.assumeIsolated { self?.capture(["-i"]) }
        }
    }

    /// Saves and activates a new hotkey; keeps the old one if the new one is taken.
    func setHotkey(code: Int, mods: Int, label: String) -> Bool {
        let d = UserDefaults.standard
        let old = (d.object(forKey: "hotkeyCode"), d.object(forKey: "hotkeyMods"), d.object(forKey: "hotkeyLabel"))
        d.set(code, forKey: "hotkeyCode"); d.set(mods, forKey: "hotkeyMods"); d.set(label, forKey: "hotkeyLabel")
        if applyHotkey() { hotkeyLabel = label; return true }
        d.set(old.0, forKey: "hotkeyCode"); d.set(old.1, forKey: "hotkeyMods"); d.set(old.2, forKey: "hotkeyLabel")
        applyHotkey()
        return false
    }

    func reload() {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        shots = urls
            .filter { imageExts.contains($0.pathExtension.lowercased()) }
            .map { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                return Shot(url: url, created: v?.creationDate ?? .distantPast, modified: v?.contentModificationDate ?? .distantPast,
                            size: v?.fileSize ?? 0)
            }
            .sorted { $0.created > $1.created }
        // New, just-created files: a screenshot from the app or from Cmd+Shift+3/4/5. Renames keep their old date.
        let fresh = shots.filter { known != nil && !known!.contains($0.url) && $0.created > Date.now.addingTimeInterval(-30) }
        known = Set(shots.map(\.url))
        if let newest = fresh.first?.url {
            // The screenshot tag is written right after the file; give it a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.announce(newest) }
        }
    }

    /// Files present when the folder was first read; nil until then, so existing files never pop up.
    private var known: Set<URL>?

    private func announce(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path), isScreenCapture(url) else { return }
        let d = UserDefaults.standard
        if d.object(forKey: "autoCopy") as? Bool ?? true { copy(url: url) }
        if d.bool(forKey: "editAfterCapture") { requestEdit(url) }
        else if d.object(forKey: "showPreview") as? Bool ?? true { PreviewPanel.show(url, store: self) }
    }

    func capture(_ flags: [String]) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        let target = folder.appendingPathComponent("Screenshot \(f.string(from: .now)).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = flags + (timer > 0 ? ["-T", String(timer)] : []) + [target.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.terminationHandler = { proc in
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                NSApp.unhide(nil)
                self.reload()
                NSLog("screencapture exit \(status): \(err)")
                // Copy and preview happen in reload() for every new screenshot, this one included.
                if !FileManager.default.fileExists(atPath: target.path), status != 0 { self.captureFailed(err) } // status 0 without a file = cancelled with Esc
            }
        }
        NSApp.hide(nil)
        // Let our window disappear before the capture starts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            do { try p.run() } catch { NSApp.unhide(nil); self.fail(error) }
        }
    }

    private func captureFailed(_ err: String) {
        let a = NSAlert()
        a.messageText = "Aufnahme fehlgeschlagen"
        a.informativeText = (err.isEmpty ? "" : err + "\n\n")
            + "Meist fehlt die Berechtigung: Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme → Screenshots einschalten, dann die App neu starten."
        a.addButton(withTitle: "Einstellungen öffnen")
        a.addButton(withTitle: "OK")
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openInPreview(_ s: Shot) {
        NSWorkspace.shared.open([s.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Preview.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func copy(_ shots: [Shot]) {
        let images = shots.compactMap { NSImage(contentsOf: $0.url) }
        guard !images.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(images)
    }

    /// Moves or copies the files into a folder the user picks; never overwrites a file there.
    func transfer(_ shots: [Shot], move: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = move ? "Verschieben" : "Exportieren"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        var failed: [String] = []
        for s in shots {
            let dest = dir.appendingPathComponent(s.url.lastPathComponent)
            do {
                if move { try FileManager.default.moveItem(at: s.url, to: dest) } else { try FileManager.default.copyItem(at: s.url, to: dest) }
            } catch { failed.append(s.url.lastPathComponent) }
        }
        reload()
        if !failed.isEmpty {
            let a = NSAlert()
            a.messageText = "\(failed.count) Datei(en) nicht übertragen"
            a.informativeText = "Gibt es dort schon eine Datei mit dem Namen?\n" + failed.joined(separator: "\n")
            a.runModal()
        }
    }

    func copyText(_ s: Shot) {
        let img = loadImage(s.url)
        Task { await copyRecognizedText(img, windowScale: img.flatMap { windowScale(s.url, imageWidth: $0.width) }) }
    }

    func requestEdit(_ url: URL) {
        editRequest = url
        openMain?()
        NSApp.activate()
    }

    func copy(url: URL) {
        guard let img = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }

    func reveal(_ shots: [Shot]) { NSWorkspace.shared.activateFileViewerSelecting(shots.map(\.url)) }

    func trash(_ shots: [Shot]) {
        for s in shots {
            do { try FileManager.default.trashItem(at: s.url, resultingItemURL: nil) } catch { fail(error) }
        }
        reload()
    }

    func trash(url: URL) {
        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { fail(error) }
        reload()
    }

    func rename(_ s: Shot, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty else { return }
        let dest = s.url.deletingLastPathComponent().appendingPathComponent(clean).appendingPathExtension(s.url.pathExtension)
        // moveItem refuses to overwrite an existing file, so no data loss.
        do { try FileManager.default.moveItem(at: s.url, to: dest) } catch { fail(error) }
        reload()
    }

    private func fail(_ error: Error) { NSAlert(error: error).runModal() }
}

struct Thumb: View {
    let shot: Shot
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .frame(width: 200, height: 130)
        .task(id: shot.modified) {
            let req = QLThumbnailGenerator.Request(fileAt: shot.url, size: CGSize(width: 200, height: 130),
                                                   scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
        }
    }
}

struct Cell: View {
    let shot: Shot
    let selected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Thumb(shot: shot)
            Text(shot.url.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(shot.created, format: .dateTime).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        // One gesture, read at once: a separate double-tap gesture made SwiftUI hold every click back until the
        // double-click time had passed, so a selection showed late and ⌘/⇧ were often released by then.
        // `selected`: the first click of a double-click selected this cell; two quick clicks on two cells don't open the editor.
        .onTapGesture { if NSApp.currentEvent?.clickCount == 2 && selected { onEdit() } else { onSelect() } }
        .onDrag { NSItemProvider(contentsOf: shot.url) ?? NSItemProvider() } // into Mail, Finder, chats
        .help("Ziehen, um das Bild in eine andere App zu legen")
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @State private var search = ""
    @State private var selection: Set<URL> = []
    @State private var anchor: URL? // start of a ⇧-click range
    @State private var selectAllMonitor: Any?
    @AppStorage("sortKey") private var sortKey: SortKey = .date
    @AppStorage("sortAscending") private var ascending = false
    @AppStorage("groupByDay") private var grouped = true
    @State private var renaming: Shot?
    @State private var newName = ""
    @State private var editing: URL?
    @Environment(\.openWindow) private var openWindow

    var filtered: [Shot] {
        let found = search.isEmpty ? store.shots
            : store.shots.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(search) }
        return sortShots(found, by: sortKey, ascending: ascending)
    }

    var sections: [(title: String, shots: [Shot])] {
        grouped ? groupShots(filtered, oldestFirst: sortKey == .date && ascending) : [("", filtered)]
    }

    /// Shots in the order they appear on screen, for ⇧-click ranges.
    var ordered: [Shot] { sections.flatMap(\.shots) }

    var body: some View {
        Group {
            if let editing {
                EditorView(url: editing, onClose: { self.editing = nil; store.editorDirty = false },
                           onDirty: { store.editorDirty = $0 })
                    .id(editing)
            } else {
                gallery
            }
        }
        .onAppear {
            store.openMain = { [openWindow] in openWindow(id: "main") }
            takeEditRequest()
        }
        .onChange(of: store.editRequest) { _, _ in takeEditRequest() }
    }

    private func takeEditRequest() {
        guard let url = store.editRequest else { return }
        store.editRequest = nil
        if store.editorDirty, editing != nil {
            let a = NSAlert()
            a.messageText = "Ungesicherte Änderungen verwerfen?"
            a.addButton(withTitle: "Verwerfen")
            a.addButton(withTitle: "Abbrechen")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        store.editorDirty = false
        editing = url
    }

    private var selectedShots: [Shot] { filtered.filter { selection.contains($0.url) } }

    /// Click selects one, ⌘-click toggles, ⇧-click selects the range from the last click.
    private func select(_ shot: Shot) {
        let mods = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags // the keys held at this click
        if mods.contains(.command) {
            if selection.contains(shot.url) { selection.remove(shot.url) } else { selection.insert(shot.url) }
            anchor = shot.url
        } else if mods.contains(.shift), let a = anchor,
                  let i = ordered.firstIndex(where: { $0.url == a }), let j = ordered.firstIndex(of: shot) {
            selection = Set(ordered[min(i, j)...max(i, j)].map(\.url))
        } else {
            selection = [shot.url]
            anchor = shot.url
        }
    }

    /// A right-click acts on the selection if the clicked shot is part of it, else on that shot alone.
    @ViewBuilder private func menu(for shot: Shot) -> some View {
        let targets = selection.contains(shot.url) ? selectedShots : [shot]
        let n = targets.count
        if n == 1 {
            Button("Bearbeiten") { editing = shot.url }
            Button("In Vorschau öffnen") { store.openInPreview(shot) }
            Button("Text kopieren (OCR)") { store.copyText(shot) }
            Button("Umbenennen …") {
                newName = shot.url.deletingPathExtension().lastPathComponent
                renaming = shot
            }
            Divider()
        }
        Button(n > 1 ? "\(n) Bilder kopieren" : "Kopieren") { store.copy(targets) }
        Button("Im Finder zeigen") { store.reveal(targets) }
        Button(n > 1 ? "\(n) Bilder verschieben nach …" : "Verschieben nach …") { store.transfer(targets, move: true) }
        Button(n > 1 ? "\(n) Bilder exportieren nach …" : "Exportieren nach …") { store.transfer(targets, move: false) }
        Divider()
        Button(n > 1 ? "\(n) Bilder in den Papierkorb" : "In den Papierkorb", role: .destructive) {
            store.trash(targets)
            selection.subtract(targets.map(\.url))
        }
    }

    private var gallery: some View {
        GeometryReader { viewport in
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 16, pinnedViews: [.sectionHeaders]) {
                ForEach(sections, id: \.title) { section in
                    Section {
                        ForEach(section.shots) { shot in
                            Cell(shot: shot, selected: selection.contains(shot.url),
                                 onSelect: { select(shot) }, onEdit: { editing = shot.url })
                                .contextMenu { menu(for: shot) }
                        }
                    } header: {
                        if !section.title.isEmpty {
                            Text("\(section.title)  ·  \(section.shots.count)")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .background(.bar)
                        }
                    }
                }
            }
            .padding()
            // A click on empty space (between, below or beside the cells) clears the selection; a cell's own tap wins.
            .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { selection = [] }
        }
        }
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView("Keine Screenshots", systemImage: "camera.viewfinder",
                                       description: Text("Ordner: \(store.folder.path)"))
            }
        }
        .searchable(text: $search, prompt: "Name suchen")
        .onDeleteCommand { store.trash(selectedShots); selection = [] }
        .onAppear {
            // ⌘A selects all shown shots, ⌘C copies the selected images, ⌫ / ⌘⌫ / ⌦ move the selection to the Trash;
            // while a text field (search) has focus they keep editing text.
            // The grid never takes focus, so onDeleteCommand alone does not get these keys.
            selectAllMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                // only the gallery window: the monitor also sees keys for Settings, the editor and the preview panel
                guard e.window?.identifier?.rawValue == "main", editing == nil,
                      !(e.window?.firstResponder is NSText) else { return e }
                let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
                if mods == .command, e.charactersIgnoringModifiers == "a" {
                    selection = Set(filtered.map(\.url))
                    return nil
                }
                if mods == .command, e.charactersIgnoringModifiers == "c", !selection.isEmpty {
                    store.copy(selectedShots)
                    return nil
                }
                let delete = e.keyCode == UInt16(kVK_Delete) || e.keyCode == UInt16(kVK_ForwardDelete)
                if delete, mods.isEmpty || mods == .command, !selection.isEmpty {
                    store.trash(selectedShots)
                    selection = []
                    return nil
                }
                return e
            }
        }
        .onDisappear {
            if let m = selectAllMonitor { NSEvent.removeMonitor(m) }
            selectAllMonitor = nil
        }
        .toolbar {
            Button { store.capture(["-i"]) } label: { Label("Bereich", systemImage: "rectangle.dashed") }
                .keyboardShortcut("1").help("Bereich aufnehmen (⌘1)")
            Button { store.capture(["-i", "-w"]) } label: { Label("Fenster", systemImage: "macwindow") }
                .keyboardShortcut("2").help("Fenster aufnehmen (⌘2)")
            Button { store.capture([]) } label: { Label("Bildschirm", systemImage: "display") }
                .keyboardShortcut("3").help("Ganzen Bildschirm aufnehmen (⌘3)")
            Button { ScrollCapture.start(store: store, auto: true) } label: { Label("Scroll-Screenshot", systemImage: "arrow.up.and.down.text.horizontal") }
                .keyboardShortcut("4").help("Bereich wählen, die App scrollt ihn bis zum Ende: ergibt ein langes Bild (⌘4)")
            Picker(selection: $store.timer) {
                Text("Kein Selbstauslöser").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0) Sekunden").tag($0) }
            } label: {
                Label(store.timer > 0 ? "\(store.timer) s" : "Selbstauslöser", systemImage: "timer")
            }
            .help("Selbstauslöser für Aufnahmen der App (Knöpfe, Menü, Kürzel)")
            Menu {
                Picker("Sortieren nach", selection: $sortKey) {
                    ForEach(SortKey.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Reihenfolge", selection: $ascending) {
                    Text("Absteigend").tag(false)
                    Text("Aufsteigend").tag(true)
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Nach Tag gruppieren", isOn: $grouped)
            } label: {
                Label("Sortieren", systemImage: "arrow.up.arrow.down")
            }
            .help("Sortieren und gruppieren")
            Button { store.reload() } label: { Label("Aktualisieren", systemImage: "arrow.clockwise") }
                .keyboardShortcut("r")
        }
        .navigationTitle(selection.count > 1 ? "\(selection.count) ausgewählt" : "Screenshots (\(filtered.count))")
        .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Umbenennen") { if let r = renaming { store.rename(r, to: newName) } }
            Button("Abbrechen", role: .cancel) {}
        }
    }
}

/// Small floating window after a capture, like the macOS thumbnail: copy, edit, delete, or drag out.
@MainActor enum PreviewPanel {
    private static var panel: NSPanel?
    static var hovering = false

    static func show(_ url: URL, store: Store) {
        close()
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 190),
                        styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: CapturePreview(url: url, store: store))
        if let s = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: s.maxX - 280, y: s.minY + 20)) }
        p.orderFrontRegardless()
        panel = p
        closeLater(p)
    }

    /// Closes after 8 s, but not while the pointer is on it.
    private static func closeLater(_ p: NSPanel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            guard panel === p else { return }
            if hovering { closeLater(p) } else { close() }
        }
    }

    static func close() {
        panel?.close()
        panel = nil
        hovering = false
    }
}

struct CapturePreview: View {
    let url: URL
    let store: Store

    var body: some View {
        VStack(spacing: 8) {
            if let img = NSImage(contentsOf: url) {
                Image(nsImage: img).resizable().scaledToFit()
                    .frame(maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .help("In eine andere App ziehen")
            }
            HStack {
                Button("Kopieren") { store.copy(url: url); PreviewPanel.close() }
                Button("Bearbeiten") { PreviewPanel.close(); store.requestEdit(url) }
                Button("Löschen", role: .destructive) { store.trash(url: url); PreviewPanel.close() }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { PreviewPanel.hovering = $0 }
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @AppStorage("autoCopy") private var autoCopy = true
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("editAfterCapture") private var editAfterCapture = false
    @State private var monitor: Any?
    @State private var message = ""
    @State private var pendingDays: Int? // asks before the first cleanup trashes anything

    var body: some View {
        Form {
            Section("Tastenkürzel") {
            LabeledContent("Bereichs-Screenshot") {
                Button(monitor == nil ? store.hotkeyLabel : "Tasten drücken … (Esc bricht ab)") {
                    if monitor == nil { record() } else { stop() }
                }
                .help("Klicken und neues Tastenkürzel drücken")
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.red) }
            }
            Section("Nach der Aufnahme") {
                Toggle("In die Zwischenablage kopieren", isOn: $autoCopy)
                Toggle("Direkt im Editor öffnen", isOn: $editAfterCapture)
                Toggle("Vorschaufenster zeigen", isOn: $showPreview).disabled(editAfterCapture)
            }
            Section("Aufräumen") {
                Picker("Screenshots in den Papierkorb nach", selection: Binding(
                    get: { store.cleanupDays },
                    set: { d in
                        if d > 0, !store.expired(days: d).isEmpty { pendingDays = d } else { store.cleanupDays = d }
                    })) {
                    Text("Nie").tag(0)
                    ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) Tagen").tag($0) }
                }
                Text("Nur echte Screenshots, keine bearbeiteten Kopien oder anderen Bilder im Ordner. Prüft stündlich.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .confirmationDialog(pendingDays.map { "\(store.expired(days: $0).count) Screenshots älter als \($0) Tage jetzt in den Papierkorb legen?" } ?? "",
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

    private func record() {
        message = ""
        HotKey.unregister() // else pressing the current combo would trigger a capture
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
            if !store.setHotkey(code: Int(e.keyCode), mods: mods, label: label) { message = "\(label) ist schon belegt." }
            return nil
        }
    }

    private func stop() {
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m)
        monitor = nil
        store.applyHotkey()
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

struct MenuContent: View {
    @ObservedObject var store: Store
    @ObservedObject var updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Bereich aufnehmen (\(store.hotkeyLabel))") { store.capture(["-i"]) }
        Button("Fenster aufnehmen") { store.capture(["-i", "-w"]) }
        Button("Bildschirm aufnehmen") { store.capture([]) }
        Button("Scroll-Screenshot (automatisch) …") { ScrollCapture.start(store: store, auto: true) }
        Button("Scroll-Screenshot (selbst scrollen) …") { ScrollCapture.start(store: store, auto: false) }
        Picker("Selbstauslöser", selection: $store.timer) {
            Text("Aus").tag(0)
            ForEach([3, 5, 10], id: \.self) { Text("\($0) Sekunden").tag($0) }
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
        if updater.enabled {
            Divider()
            if updater.installing {
                Text("Update wird installiert …")
            } else if updater.available > 0 {
                Button("Update installieren (\(updater.available) neue Änderung\(updater.available == 1 ? "" : "en"))") { updater.install() }
            } else {
                Button("Nach Updates suchen") { Task { await updater.check(manual: true) } }
            }
        }
        Divider()
        Button("Beenden") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

@main struct ScreenshotsApp: App {
    @StateObject private var store = Store()
    @StateObject private var updater = Updater()

    init() {
        // Turn autostart on once; afterwards the menu toggle decides, so switching it off sticks.
        // Once, so later changes in the Cmd+Shift+5 options stick.
        if !UserDefaults.standard.bool(forKey: "systemShotsToFiles") {
            UserDefaults.standard.set(true, forKey: "systemShotsToFiles")
            routeSystemScreenshotsToFiles()
        }
        if !UserDefaults.standard.bool(forKey: "loginItemSetUp") {
            UserDefaults.standard.set(true, forKey: "loginItemSetUp")
            do { try SMAppService.mainApp.register() } catch { NSLog("Login item registration failed: \(error)") }
        }
    }

    var body: some Scene {
        Window("Screenshots", id: "main") { ContentView(store: store).frame(minWidth: 800, minHeight: 500) }
        Settings { SettingsView(store: store) }
        MenuBarExtra("Screenshots", systemImage: "camera.viewfinder") { MenuContent(store: store, updater: updater) }
    }
}
