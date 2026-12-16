import SwiftUI
import Combine
import AppKit
import QuickLookThumbnailing
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

struct Thumb: View {
    let shot: Shot
    @State private var image: NSImage?
    @State private var duration: Double? // videos only

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else { ProgressView() }
        }
        .frame(width: 200, height: 130)
        .overlay(alignment: .bottomTrailing) {
            if isVideo(shot.url) {
                Label(duration.map(durationLabel) ?? "Video", systemImage: "play.fill")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
            }
        }
        .task(id: shot.modified) {
            if isVideo(shot.url) { duration = try? await AVURLAsset(url: shot.url).load(.duration).seconds }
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
            HStack(spacing: 3) {
                if shot.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("Favorit") }
                Text(shot.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
            .font(.caption)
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

/// Display wake, display reconfiguration and day change: the gallery grid is built anew after each.
private let rebuildGrid = Publishers.MergeMany(
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification),
    NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification),
    NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification),
    NotificationCenter.default.publisher(for: .NSCalendarDayChanged))
    .receive(on: DispatchQueue.main)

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
    @State private var gridGeneration = 0 // bumped to rebuild the grid, see `rebuildGrid`
    @FocusState private var gridFocused: Bool
    @State private var selectAllMonitor: Any?
    @AppStorage("sortKey") private var sortKey: SortKey = .date
    @AppStorage("sortAscending") private var ascending = false
    @AppStorage("groupByDay") private var grouped = true
    @State private var kind: ShotKind? // filter; nil = all
    @State private var favoritesOnly = false
    @State private var renaming: Shot?
    @State private var newName = ""
    @Environment(\.openWindow) private var openWindow
    @AppStorage("firstRunAsked") private var firstRunAsked = false

    var filtered: [Shot] {
        let found = search.isEmpty ? store.shots
            : store.shots.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(search)
                || store.texts[$0.url]?.localizedCaseInsensitiveContains(search) == true }
        return sortShots(filterShots(found, kind: kind, favoritesOnly: favoritesOnly), by: sortKey, ascending: ascending)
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
    private func edit(_ url: URL) {
        if isVideo(url) { store.play(url) } else { openWindow(id: "editor", value: url) } // ↩ and double-click play a video
    }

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
        if n == 1, isVideo(shot.url) {
            Button("Abspielen") { store.play(shot.url) }
            Button("Als GIF exportieren") { store.exportGIF(shot.url) }
            Button("Umbenennen …") { startRename(shot) }
            Divider()
        } else if n == 1 {
            Button("Bearbeiten") { edit(shot.url) }
            Button("In Vorschau öffnen") { store.openInPreview(shot) }
            Button("Anheften") { store.pin(url: shot.url) }
            Button("Text kopieren (OCR)") { store.copyText(shot) }
            Button("Umbenennen …") { startRename(shot) }
            Divider()
        }
        let allFavorite = targets.allSatisfy(\.favorite)
        Button(allFavorite ? "Favorit entfernen" : "Als Favorit markieren") { store.setFavorite(targets, !allFavorite) }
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
            // After a display wake or reconfiguration in a long-running app, the lazy grid kept its cells but stopped
            // redrawing them: clicks selected, yet no highlight, and double-click (which needs `selected`) did nothing.
            // A new identity rebuilds all cells. The day change also renames the groups ("Heute" becomes "Gestern").
            .id(gridGeneration)
            .onReceive(rebuildGrid) { _ in gridGeneration += 1 }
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
        .onCommand(#selector(NSText.copy(_:))) { store.copy(selectedShots) } // not onCopyCommand: same result as ⌘C, frame included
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
                if kind != nil || favoritesOnly {
                    ContentUnavailableView("Keine Treffer für den Filter", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Filter in der Symbolleiste auf „Alle“ stellen."))
                } else if !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ContentUnavailableView("Keine Screenshots", systemImage: "camera.viewfinder",
                                           description: Text("Ordner: \(store.folder.path)"))
                }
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
            Menu {
                Picker("Art", selection: $kind) {
                    Text("Alle").tag(ShotKind?.none)
                    ForEach(ShotKind.allCases) { Text($0.rawValue).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Nur Favoriten", isOn: $favoritesOnly)
            } label: {
                let on = kind != nil || favoritesOnly
                Label(on ? "Filter an" : "Filter", systemImage: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .help("Nach Aufnahmeart oder Favoriten filtern (Favorit: Rechtsklick auf ein Bild)")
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
