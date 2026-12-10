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
    @Published var editRequest: URL? // taken by ContentView, which opens the editor window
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
        indexTexts()
    }

    /// Text recognized in each shot, so the gallery search finds what a screenshot shows, not only its name.
    @Published private(set) var texts: [URL: String] = [:]
    private var textDates: [URL: Date] = [:] // modification date each text was read at
    private var indexing = false
    private static let textCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.screenshots/texts.json")
    private struct CachedText: Codable { let modified: Date; let text: String }

    /// Reads the text of every shot that is new or changed, one at a time in the background, on the device
    /// (Vision); the results are kept in Caches, so each file is read once.
    private func indexTexts() {
        if textDates.isEmpty, let data = try? Data(contentsOf: Self.textCache),
           let cached = try? JSONDecoder().decode([String: CachedText].self, from: data) {
            for (path, c) in cached { texts[URL(fileURLWithPath: path)] = c.text; textDates[URL(fileURLWithPath: path)] = c.modified }
        }
        guard !indexing else { return } // the running pass picks up new shots too
        indexing = true
        Task(priority: .utility) {
            while let s = shots.first(where: { textDates[$0.url] != $0.modified }) {
                let img = loadImage(s.url)
                let text = if let img { await recognizeText(img, windowScale: windowScale(s.url, imageWidth: img.width)) } else { "" }
                texts[s.url] = text
                textDates[s.url] = s.modified
            }
            indexing = false
            saveTexts()
        }
    }

    private func saveTexts() {
        let current = Set(shots.map(\.url)) // texts of deleted files are dropped
        var out: [String: CachedText] = [:]
        for (url, text) in texts where current.contains(url) { out[url.path] = CachedText(modified: textDates[url] ?? .distantPast, text: text) }
        try? FileManager.default.createDirectory(at: Self.textCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(out).write(to: Self.textCache)
    }

    /// Files present when the folder was first read; nil until then, so existing files never pop up.
    private var known: Set<URL>?

    /// The area of the last region screenshot (also ⌘⇧4), in global points, top-left origin, as `screencapture -R` takes it.
    @Published private(set) var lastArea: CGRect? = (UserDefaults.standard.array(forKey: "lastArea") as? [Double])
        .flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }

    /// Captures `lastArea` again, at once (with the self-timer if set).
    func captureLastArea() {
        guard let r = lastArea else { return }
        capture(["-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"])
    }

    private func announce(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path), isScreenCapture(url) else { return }
        // a picked region, not a window or a whole screen: remember it for "Letzten Bereich erneut aufnehmen"
        if captureTag(url, "kMDItemScreenCaptureType") as? String == "selection", let r = selectionRect(url), r.width >= 2, r.height >= 2 {
            lastArea = r
            UserDefaults.standard.set([r.minX, r.minY, r.width, r.height].map { Double($0) }, forKey: "lastArea")
        }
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

    /// Pins the file as a floating picture (pin.swift); NSImage reads its size in points from the file's resolution.
    func pin(url: URL) {
        if let img = NSImage(contentsOf: url) { Pins.shared.pin(img) }
    }

    func copy(url: URL) {
        guard let img = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }

    func reveal(_ shots: [Shot]) { NSWorkspace.shared.activateFileViewerSelecting(shots.map(\.url)) }

    func trash(_ shots: [Shot]) { trash(urls: shots.map(\.url)) }

    func trash(url: URL) { trash(urls: [url]) }

    /// The gallery window's undo manager: Bearbeiten > Rückgängig there (also ⌘Z) reaches it through undo:.
    private var undo: UndoManager? { NSApp.windows.first { $0.identifier?.rawValue == "main" }?.undoManager }

    /// Moves files to the Trash. Undo puts them back, Redo trashes them again.
    private func trash(urls: [URL]) {
        var moved: [(from: URL, to: URL)] = []
        for u in urls {
            var result: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &result)
                if let r = result as URL? { moved.append((u, r)) }
            } catch { fail(error) }
        }
        reload()
        guard !moved.isEmpty, let undo else { return }
        undo.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { s.restore(moved) } }
        undo.setActionName(moved.count == 1 ? "In den Papierkorb legen" : "\(moved.count) Bilder in den Papierkorb legen")
    }

    /// Undo of trash(urls:): back to the old place; moveItem never overwrites a file that is there now.
    private func restore(_ moved: [(from: URL, to: URL)]) {
        var back: [URL] = []
        for m in moved {
            do { try FileManager.default.moveItem(at: m.to, to: m.from); back.append(m.from) } catch { fail(error) }
        }
        known?.formUnion(back) // a restored file is not a new capture: no preview, no copy
        reload()
        guard !back.isEmpty, let undo else { return }
        undo.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { s.trash(urls: back) } } // Redo
        undo.setActionName(back.count == 1 ? "In den Papierkorb legen" : "\(back.count) Bilder in den Papierkorb legen")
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
    var focused = false // keyboard cursor while the grid has focus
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
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3) }
        }
        .contentShape(Rectangle())
        // One gesture, read at once: a separate double-tap gesture made SwiftUI hold every click back until the
        // double-click time had passed, so a selection showed late and ⌘/⇧ were often released by then.
        // `selected`: the first click of a double-click selected this cell; two quick clicks on two cells don't open the editor.
        .onTapGesture { if NSApp.currentEvent?.clickCount == 2 && selected { onEdit() } else { onSelect() } }
        .onDrag { NSItemProvider(contentsOf: shot.url) ?? NSItemProvider() } // into Mail, Finder, chats
        .help("Ziehen, um das Bild in eine andere App zu legen")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: "Bearbeiten") { onEdit() }
    }
}

/// What the menu bar can do with the gallery's selection (see AppCommands).
struct GalleryActions {
    let count: Int // selected shots
    let open, preview, copyText, rename, reveal, move, export, trash: () -> Void
}

struct GalleryKey: FocusedValueKey { typealias Value = GalleryActions }
extension FocusedValues {
    var gallery: GalleryActions? {
        get { self[GalleryKey.self] }
        set { self[GalleryKey.self] = newValue }
    }
}

struct ContentView: View {
    @ObservedObject var store: Store
    @State private var search = ""
    @State private var selection: Set<URL> = []
    @State private var anchor: URL? // start of a ⇧-click range
    @State private var cursor: URL? // the cell arrow keys move from
    @State private var gridWidth: CGFloat = 0
    @FocusState private var gridFocused: Bool
    @State private var selectAllMonitor: Any?
    @AppStorage("sortKey") private var sortKey: SortKey = .date
    @AppStorage("sortAscending") private var ascending = false
    @AppStorage("groupByDay") private var grouped = true
    @State private var renaming: Shot?
    @State private var newName = ""
    @Environment(\.openWindow) private var openWindow
    @AppStorage("firstRunAsked") private var firstRunAsked = false

    var filtered: [Shot] {
        let found = search.isEmpty ? store.shots
            : store.shots.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(search)
                || store.texts[$0.url]?.localizedCaseInsensitiveContains(search) == true }
        return sortShots(found, by: sortKey, ascending: ascending)
    }

    var sections: [(title: String, shots: [Shot])] {
        grouped ? groupShots(filtered, oldestFirst: sortKey == .date && ascending) : [("", filtered)]
    }

    /// Shots in the order they appear on screen, for ⇧-click ranges.
    var ordered: [Shot] { sections.flatMap(\.shots) }

    var body: some View {
        gallery
        .onAppear {
            store.openMain = { [openWindow] in openWindow(id: "main") }
            takeEditRequest()
        }
        .onChange(of: store.editRequest) { _, _ in takeEditRequest() }
        .sheet(isPresented: Binding(get: { !firstRunAsked }, set: { _ in })) {
            FirstRunView { firstRunAsked = true }
        }
    }

    private func takeEditRequest() {
        guard let url = store.editRequest else { return }
        store.editRequest = nil
        edit(url)
    }

    /// The editor gets its own window, so the gallery stays in view (windows.md); one window per file.
    private func edit(_ url: URL) { openWindow(id: "editor", value: url) }

    private var selectedShots: [Shot] { filtered.filter { selection.contains($0.url) } }

    /// Click selects one, ⌘-click toggles, ⇧-click selects the range from the last click.
    private func select(_ shot: Shot) {
        gridFocused = true
        cursor = shot.url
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

    /// Columns of the adaptive grid below: minimum 210, spacing 16.
    private var columns: Int { max(1, Int((gridWidth + 16) / (210 + 16))) }

    /// Arrow keys move the cursor and select that cell; with ⇧ they select the range from the anchor.
    private func move(_ d: GridMove, extend: Bool, _ proxy: ScrollViewProxy) {
        let list = ordered
        guard !list.isEmpty else { return }
        var to = 0
        if let c = cursor, let i = list.firstIndex(where: { $0.url == c }) {
            guard let j = gridMove(sections.map(\.shots.count), from: i, d, columns: columns) else { return }
            to = j
        }
        let url = list[to].url
        if extend, let a = anchor,
           let i = list.firstIndex(where: { $0.url == a }) {
            selection = Set(list[min(i, to)...max(i, to)].map(\.url))
        } else {
            selection = [url]
            anchor = url
        }
        cursor = url
        withAnimation { proxy.scrollTo(url) }
    }

    private func startRename(_ shot: Shot) {
        newName = shot.url.deletingPathExtension().lastPathComponent
        renaming = shot
    }

    private var galleryActions: GalleryActions {
        let t = selectedShots
        return GalleryActions(
            count: t.count,
            open: { if let s = t.first { edit(s.url) } },
            preview: { if let s = t.first { store.openInPreview(s) } },
            copyText: { if let s = t.first { store.copyText(s) } },
            rename: { if let s = t.first { startRename(s) } },
            reveal: { store.reveal(t) },
            move: { store.transfer(t, move: true) },
            export: { store.transfer(t, move: false) },
            trash: { store.trash(t); selection.subtract(t.map(\.url)) })
    }

    /// A right-click acts on the selection if the clicked shot is part of it, else on that shot alone.
    @ViewBuilder private func menu(for shot: Shot) -> some View {
        let targets = selection.contains(shot.url) ? selectedShots : [shot]
        let n = targets.count
        if n == 1 {
            Button("Bearbeiten") { edit(shot.url) }
            Button("In Vorschau öffnen") { store.openInPreview(shot) }
            Button("Anheften") { store.pin(url: shot.url) }
            Button("Text kopieren (OCR)") { store.copyText(shot) }
            Button("Umbenennen …") { startRename(shot) }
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
        ScrollViewReader { proxy in
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 16, pinnedViews: [.sectionHeaders]) {
                ForEach(sections, id: \.title) { section in
                    Section {
                        ForEach(section.shots) { shot in
                            Cell(shot: shot, selected: selection.contains(shot.url),
                                 focused: gridFocused && cursor == shot.url,
                                 onSelect: { select(shot) }, onEdit: { edit(shot.url) })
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
            .background { GeometryReader { g in Color.clear.onAppear { gridWidth = g.size.width }
                .onChange(of: g.size.width) { _, w in gridWidth = w } } }
            .padding()
            // A click on empty space (between, below or beside the cells) clears the selection; a cell's own tap wins.
            .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { selection = []; gridFocused = true }
        }
        // Keyboard: the grid takes focus (Tab, or a click), arrow keys move, ↩ opens the editor.
        .focusable()
        .focused($gridFocused)
        .focusEffectDisabled() // the cursor cell shows the focus instead of a ring around the whole grid
        // onKeyPress, not onMoveCommand: ⇧-arrows arrive as moveLeftAndModifySelection:, which onMoveCommand never sees.
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let d: GridMove = switch press.key {
            case .leftArrow: .left
            case .rightArrow: .right
            case .upArrow: .up
            default: .down
            }
            move(d, extend: press.modifiers.contains(.shift), proxy)
            return .handled
        }
        // Edit menu > Kopieren / Alles auswählen; the key monitor below handles the keys themselves
        .onCopyCommand { selectedShots.compactMap { NSItemProvider(contentsOf: $0.url) } }
        .onCommand(#selector(NSResponder.selectAll(_:))) { selection = Set(filtered.map(\.url)) }
        .onKeyPress(.return) {
            guard let c = cursor, selection.contains(c) else { return .ignored }
            edit(c)
            return .handled
        }
        }
        }
        .defaultFocus($gridFocused, true)
        .focusedSceneValue(\.gallery, galleryActions)
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView("Keine Screenshots", systemImage: "camera.viewfinder",
                                       description: Text("Ordner: \(store.folder.path)"))
            }
        }
        .searchable(text: $search, prompt: "Name oder Text im Bild")
        .onDeleteCommand { store.trash(selectedShots); selection = [] }
        .onAppear {
            gridFocused = true // also when the window opens again, where defaultFocus no longer applies
            // ⌘A selects all shown shots, ⌘C copies the selected images, ⌫ / ⌘⌫ / ⌦ move the selection to the Trash;
            // while a text field (search) has focus they keep editing text.
            // The grid never takes focus, so onDeleteCommand alone does not get these keys.
            selectAllMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                // only the gallery window: the monitor also sees keys for Settings, the editor and the preview panel
                guard e.window?.identifier?.rawValue == "main",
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
                .help("Bereich aufnehmen (⌘1)")
            Button { store.capture(["-i", "-w"]) } label: { Label("Fenster", systemImage: "macwindow") }
                .help("Fenster aufnehmen (⌘2)")
            Button { store.capture([]) } label: { Label("Bildschirm", systemImage: "display") }
                .help("Ganzen Bildschirm aufnehmen (⌘3)")
            Button { ScrollCapture.start(store: store, auto: true) } label: { Label("Scroll-Screenshot", systemImage: "arrow.up.and.down.text.horizontal") }
                .help("Bereich wählen, die App scrollt ihn bis zum Ende: ergibt ein langes Bild (⌘4)")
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
                .help("Aktualisieren (⌘R)")
        }
        .navigationTitle(selection.count > 1 ? "\(selection.count) ausgewählt" : "Screenshots (\(filtered.count))")
        .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Umbenennen") { if let r = renaming { store.rename(r, to: newName) } }
            Button("Abbrechen", role: .cancel) {}
        }
    }
}

/// The editor in a window of its own. With unsaved changes the window shows the edited dot and its close button
/// is off, so it closes only through Schließen (Esc), which asks first.
struct EditorWindow: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var window: NSWindow?
    @State private var resizeObserver: NSObjectProtocol? // remembers the size the user gives an editor window

    var body: some View {
        // close(), not dismiss(): dismiss goes through the close button, which is off while there are changes
        EditorView(url: url, onClose: { if let window { window.close() } else { dismiss() } }, onDirty: { d in
            window?.isDocumentEdited = d
            window?.standardWindowButton(.closeButton)?.isEnabled = !d
        })
        .frame(minWidth: 800, minHeight: 500)
        .background(WindowReader { w in
            window = w
            // which file the window shows: proxy icon in the title bar, and the editor's tool keys find their window by it
            w.representedURL = url
            // SwiftUI opens every editor window (new, second, restored at launch) at 900 × 552 and ignores
            // defaultSize, idealWidth and the saved frame: so the size is kept here. First time: wide enough
            // for the whole toolbar. SwiftUI's position (cascaded, restored) stays.
            let saved = UserDefaults.standard.string(forKey: "editorSize").map(NSSizeFromString)
            let top = NSPoint(x: w.frame.minX, y: w.frame.maxY)
            w.setContentSize(saved ?? NSSize(width: 1150, height: 750))
            w.setFrameTopLeftPoint(top)
            if saved == nil, !NSApp.windows.contains(where: { $0 !== w && $0.representedURL != nil && $0.isVisible }) { w.center() }
            resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification,
                                                                    object: w, queue: .main) { [weak w] _ in
                if let size = w?.contentView?.frame.size { UserDefaults.standard.set(NSStringFromSize(size), forKey: "editorSize") }
            }
        })
        .onDisappear { if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) } }
        .task { if !FileManager.default.fileExists(atPath: url.path) { dismiss() } } // a restored window whose file is gone
    }
}

/// Hands the NSWindow a view lives in to `found`, once it is in one.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { found(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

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
            // VoiceOver users need longer than 8 s to reach the panel's buttons
            if hovering || NSWorkspace.shared.isVoiceOverEnabled { closeLater(p) } else { close() }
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
                Button("Anheften") { store.pin(url: url); PreviewPanel.close() }
                    .help("Als schwebendes Fenster immer im Vordergrund zeigen")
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
    @ObservedObject private var pins = Pins.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Bereich aufnehmen … (\(store.hotkeyLabel))") { store.capture(["-i"]) }
        Button("Fenster aufnehmen …") { store.capture(["-i", "-w"]) }
        Button("Bildschirm aufnehmen") { store.capture([]) }
        Button("Letzten Bereich erneut aufnehmen") { store.captureLastArea() }.disabled(store.lastArea == nil)
        Button("Scroll-Screenshot (automatisch) …") { ScrollCapture.start(store: store, auto: true) }
        Button("Scroll-Screenshot (selbst scrollen) …") { ScrollCapture.start(store: store, auto: false) }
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
        if updater.enabled {
            Divider()
            if updater.installing {
                Text("Update wird installiert …")
            } else if updater.available > 0 {
                Button("Update installieren (\(updater.available) neue Änderung\(updater.available == 1 ? "" : "en"))") { updater.confirmInstall() }
            } else {
                Button("Nach Updates suchen") { Task { await updater.check(manual: true) } }
            }
        } else if updater.usesSparkle {
            Divider()
            Button("Nach Updates suchen") { updater.checkWithSparkle() }
        }
        Divider()
        Button("Beenden") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// Every command in the menu bar (the-menu-bar.md: list commands there even when the toolbar has them).
/// Gallery and editor commands act through the focused scene's GalleryActions / EditorActions.
struct AppCommands: Commands {
    @ObservedObject var store: Store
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

    private var count: Int { gallery?.count ?? 0 }

    var body: some Commands {
        CommandMenu("Aufnahme") {
            // "…": the capture waits for a region or window to be picked (menus.md › ellipsis); Bildschirm starts at once
            Button("Bereich aufnehmen …") { store.capture(["-i"]) }.keyboardShortcut("1")
            Button("Fenster aufnehmen …") { store.capture(["-i", "-w"]) }.keyboardShortcut("2")
            Button("Bildschirm aufnehmen") { store.capture([]) }.keyboardShortcut("3")
            Button("Letzten Bereich erneut aufnehmen") { store.captureLastArea() }.keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(store.lastArea == nil)
            Button("Scroll-Screenshot (automatisch) …") { ScrollCapture.start(store: store, auto: true) }.keyboardShortcut("4")
            Button("Scroll-Screenshot (selbst scrollen) …") { ScrollCapture.start(store: store, auto: false) }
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

    init() {
        // Builds up to 2026-12 were "local.screenshots": take over their settings (folder, shortcut, choices) once.
        if let id = Bundle.main.bundleIdentifier { adoptDefaults(from: legacyBundleID, into: id) }
        // Versions before the first-run sheet changed the system settings silently (flag systemShotsToFiles):
        // those users were set up already and are not asked again.
        UserDefaults.standard.register(defaults: ["firstRunAsked": UserDefaults.standard.bool(forKey: "systemShotsToFiles")])
    }

    var body: some Scene {
        Window("Screenshots", id: "main") { ContentView(store: store).frame(minWidth: 800, minHeight: 500) }
            .commands { AppCommands(store: store) }
        WindowGroup("Editor", id: "editor", for: URL.self) { $url in
            if let url { EditorWindow(url: url) }
        }
        Settings { SettingsView(store: store) }
        MenuBarExtra("Screenshots", systemImage: "camera.viewfinder") { MenuContent(store: store, updater: updater) }
    }
}
