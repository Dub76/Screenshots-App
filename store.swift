import SwiftUI
import AppKit
import QuickLookThumbnailing
import Carbon.HIToolbox
import ServiceManagement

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
    /// The global hotkeys that are set, as shown in menus and Settings. Only the area has one from the start.
    @Published private(set) var hotkeyLabels: [GlobalShortcut: String] = {
        var labels = [GlobalShortcut.area: "⌥⇧4"]
        for s in GlobalShortcut.allCases { if let l = UserDefaults.standard.string(forKey: s.key + "Label") { labels[s] = l } }
        return labels
    }()
    /// Screenshots older than this many days go to the Trash (0 = off).
    @Published var cleanupDays = UserDefaults.standard.integer(forKey: "cleanupDays") {
        didSet { UserDefaults.standard.set(cleanupDays, forKey: "cleanupDays"); cleanup() }
    }
    private var cleanupTimer: Timer?

    func expired(days: Int) -> [Shot] { expiredShots(shots, days: days, isScreenshot: isScreenCapture) }

    /// Moves expired screenshots to the Trash (recoverable). Silent: runs in the background.
    func cleanup() {
        guard cleanupDays > 0 else { return }
        reload() // a favourite tag set in the Finder does not trigger the folder watcher
        let old = expired(days: cleanupDays)
        guard !old.isEmpty else { return }
        for s in old {
            do { try FileManager.default.trashItem(at: s.url, resultingItemURL: nil) }
            catch { NSLog("Cleanup could not trash \(s.url.lastPathComponent): \(error)"); continue }
            try? FileManager.default.trashItem(at: marksURL(s.url), resultingItemURL: nil) // an overwritten original's marks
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
        applyHotkeys()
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

    /// Key code and modifiers saved for a hotkey, nil if none is set (the area's default is ⌥⇧4).
    private func savedHotkey(_ s: GlobalShortcut) -> (code: Int, mods: Int)? {
        let d = UserDefaults.standard
        if let code = d.object(forKey: s.key + "Code") as? Int, let mods = d.object(forKey: s.key + "Mods") as? Int { return (code, mods) }
        return s == .area ? (kVK_ANSI_4, optionKey | shiftKey) : nil
    }

    private func register(_ s: GlobalShortcut, code: Int, mods: Int) -> Bool {
        HotKey.register(id: s.rawValue, keyCode: code, modifiers: mods) { [weak self] in
            MainActor.assumeIsolated {
                switch s {
                case .area: self?.capture(["-i"])
                case .window: self?.capture(["-i", "-w"])
                case .text: self?.captureText()
                }
            }
        }
    }

    /// Registers all saved hotkeys.
    func applyHotkeys() {
        for s in GlobalShortcut.allCases { if let h = savedHotkey(s) { _ = register(s, code: h.code, mods: h.mods) } }
    }

    /// Off while Settings records a new one, else pressing a current combination would trigger its action.
    func pauseHotkeys() { for s in GlobalShortcut.allCases { HotKey.unregister(id: s.rawValue) } }

    /// Saves and activates a new hotkey. Keeps the old one and returns what is wrong if the combination is taken.
    func setHotkey(_ s: GlobalShortcut, code: Int, mods: Int, label: String) -> String? {
        // checked here, not by macOS: the other hotkeys are paused while a new one is recorded
        if let other = GlobalShortcut.allCases.first(where: { o in o != s && savedHotkey(o).map { $0.code == code && $0.mods == mods } == true }) {
            return "\(label) ist schon für „\(other.title)“ vergeben."
        }
        guard register(s, code: code, mods: mods) else {
            if let old = savedHotkey(s) { _ = register(s, code: old.code, mods: old.mods) }
            return "\(label) ist schon belegt."
        }
        let d = UserDefaults.standard
        d.set(code, forKey: s.key + "Code"); d.set(mods, forKey: s.key + "Mods"); d.set(label, forKey: s.key + "Label")
        hotkeyLabels[s] = label
        return nil
    }

    func removeHotkey(_ s: GlobalShortcut) {
        HotKey.unregister(id: s.rawValue)
        for part in ["Code", "Mods", "Label"] { UserDefaults.standard.removeObject(forKey: s.key + part) }
        hotkeyLabels[s] = nil
    }

    func reload() {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .tagNamesKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        shots = urls
            .filter { imageExts.contains($0.pathExtension.lowercased()) || isVideo($0) }
            .map { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                return Shot(url: url, created: v?.creationDate ?? .distantPast, modified: v?.contentModificationDate ?? .distantPast,
                            size: v?.fileSize ?? 0,
                            kind: shotKind(name: url.lastPathComponent, video: isVideo(url), capture: isScreenCapture(url),
                                           captureType: captureTag(url, "kMDItemScreenCaptureType") as? String),
                            favorite: v?.tagNames?.contains(favoriteTag) ?? false)
            }
            .sorted { $0.created > $1.created }
        // New, just-created files: a screenshot from the app or from Cmd+Shift+3/4/5. Renames keep their old date.
        // Videos are announced by recordVideo() once screencapture has finished writing them.
        let fresh = shots.filter { known != nil && !known!.contains($0.url) && $0.created > Date.now.addingTimeInterval(-30) && !isVideo($0.url) }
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

    /// Screen video of an area or a window (video.swift); the preview shows it when it is done.
    func recordVideo() {
        Recorder.shared.start(folder: folder) { [weak self] url in
            guard let self else { return }
            reload()
            if UserDefaults.standard.object(forKey: "showPreview") as? Bool ?? true { PreviewPanel.show(url, store: self) }
        }
    }

    func play(_ url: URL) { NSWorkspace.shared.open(url) }

    /// Saves the video as a GIF beside it; the gallery shows it as soon as it is written.
    func exportGIF(_ url: URL) {
        Task {
            if await makeGIF(url) == nil {
                let a = NSAlert()
                a.messageText = "GIF-Export fehlgeschlagen"
                a.informativeText = "Gibt es neben dem Video schon eine Datei „\(url.deletingPathExtension().lastPathComponent).gif“?"
                a.runModal()
            }
        }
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
        // Copy and preview happen in reload() for every new screenshot, this one included.
        screencapture(flags, to: target) { NSApp.unhide(nil); self.reload() }
    }

    /// Picks an area (or a window with Space) and copies the text in it; the picture itself is not kept.
    func captureText() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("text-select-\(UUID().uuidString).png")
        screencapture(["-i", "-x"], to: tmp) {
            NSApp.unhideWithoutActivation() // the app the user wants to paste into stays in front
            guard let img = loadImage(tmp) else { return } // cancelled
            Task {
                await copyRecognizedText(img, windowScale: windowScale(tmp, imageWidth: img.width))
                try? FileManager.default.removeItem(at: tmp) // only now: the image is read from the file lazily
            }
        }
    }

    /// Runs screencapture with our windows hidden; `done` runs when it has ended, also after a cancel, and shows them again.
    private func screencapture(_ flags: [String], to target: URL, done: @escaping @MainActor () -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = flags + (timer > 0 ? ["-T", String(timer)] : []) + [target.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.terminationHandler = { proc in
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                done()
                NSLog("screencapture exit \(status): \(err)")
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
        NSApp.activate() // after captureText() another app is in front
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
        if isVideo(s.url) { play(s.url); return } // Preview can't play videos
        NSWorkspace.shared.open([s.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Preview.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func copy(_ shots: [Shot]) {
        // videos go as files, which Finder, Mail and chats take
        let items: [NSPasteboardWriting] = shots.compactMap { s -> NSPasteboardWriting? in
            if isVideo(s.url) { return s.url as NSURL }
            return pasteImage(s.url)
        }
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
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
            } catch { failed.append(s.url.lastPathComponent); continue }
            // the hidden marks file goes along, so the picture stays editable there
            let (from, to) = (marksURL(s.url), marksURL(dest))
            if move { try? FileManager.default.moveItem(at: from, to: to) } else { try? FileManager.default.copyItem(at: from, to: to) }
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
        if isVideo(url) { play(url); return } // the editor is for pictures
        editRequest = url
        openMain?()
        NSApp.activate()
    }

    /// Pins the file as a floating picture (pin.swift); NSImage reads its size in points from the file's resolution.
    func pin(url: URL) {
        if let img = NSImage(contentsOf: url) { Pins.shared.pin(img) }
    }

    func copy(url: URL) {
        if isVideo(url) { copy([Shot(url: url, created: .now, modified: .now)]); return }
        guard let img = pasteImage(url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }

    /// The picture for the clipboard: framed with the backdrop chosen in Settings ("copyFrame", empty = none).
    /// A picture that got a frame in the editor is copied as it is. Keeps the file's point size, so a Retina shot pastes at the same size as without the frame.
    private func pasteImage(_ url: URL) -> NSImage? {
        guard let img = NSImage(contentsOf: url) else { return nil }
        guard let b = Backdrop(rawValue: UserDefaults.standard.string(forKey: "copyFrame") ?? ""), !isFramed(url),
              let cg = loadImage(url) else { return img }
        let framed = transformed(cg, .frame(b)), k = img.size.width / CGFloat(cg.width)
        return NSImage(cgImage: framed, size: NSSize(width: CGFloat(framed.width) * k, height: CGFloat(framed.height) * k))
    }

    func reveal(_ shots: [Shot]) { NSWorkspace.shared.activateFileViewerSelecting(shots.map(\.url)) }

    func trash(_ shots: [Shot]) { trash(urls: shots.map(\.url)) }

    func trash(url: URL) { trash(urls: [url]) }

    /// The gallery window's undo manager: Bearbeiten > Rückgängig there (also ⌘Z) reaches it through undo:.
    private var undo: UndoManager? { NSApp.windows.first { $0.identifier?.rawValue == "main" }?.undoManager }

    /// Moves files to the Trash. Undo puts them back, Redo trashes them again.
    private func trash(urls: [URL]) {
        var moved: [(from: URL, to: URL)] = []
        // hidden marks files go too (and come back with Undo)
        for u in urls + urls.map(marksURL).filter({ FileManager.default.fileExists(atPath: $0.path) }) {
            var result: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &result)
                if let r = result as URL? { moved.append((u, r)) }
            } catch { fail(error) }
        }
        reload()
        guard !moved.isEmpty, let undo else { return }
        undo.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { s.restore(moved) } }
        let n = moved.filter { urls.contains($0.from) }.count
        undo.setActionName(n == 1 ? "In den Papierkorb legen" : "\(n) Bilder in den Papierkorb legen")
    }

    /// Undo of trash(urls:): back to the old place; moveItem never overwrites a file that is there now.
    private func restore(_ moved: [(from: URL, to: URL)]) {
        var back: [URL] = []
        for m in moved {
            do { try FileManager.default.moveItem(at: m.to, to: m.from); back.append(m.from) } catch { fail(error) }
        }
        known?.formUnion(back) // a restored file is not a new capture: no preview, no copy
        reload()
        let pictures = back.filter { !$0.lastPathComponent.hasPrefix(".") } // without the marks files, trash(urls:) adds them again
        guard !pictures.isEmpty, let undo else { return }
        undo.registerUndo(withTarget: self) { s in MainActor.assumeIsolated { s.trash(urls: pictures) } } // Redo
        undo.setActionName(pictures.count == 1 ? "In den Papierkorb legen" : "\(pictures.count) Bilder in den Papierkorb legen")
    }

    func rename(_ s: Shot, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty else { return }
        let dest = s.url.deletingLastPathComponent().appendingPathComponent(clean).appendingPathExtension(s.url.pathExtension)
        // moveItem refuses to overwrite an existing file, so no data loss.
        do {
            try FileManager.default.moveItem(at: s.url, to: dest)
            try? FileManager.default.moveItem(at: marksURL(s.url), to: marksURL(dest))
        } catch { fail(error) }
        reload()
    }

    /// Adds or removes the Finder tag `favoriteTag` (shown in the Finder too, and kept when files move).
    func setFavorite(_ shots: [Shot], _ on: Bool) {
        for s in shots {
            var tags = (try? s.url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            tags.removeAll { $0 == favoriteTag }
            if on { tags.append(favoriteTag) }
            do { try (s.url as NSURL).setResourceValue(tags, forKey: .tagNamesKey) } catch { fail(error); break }
        }
        reload() // a tag changes no file content, so the folder watcher may not notice
    }

    private func fail(_ error: Error) { NSAlert(error: error).runModal() }
}
