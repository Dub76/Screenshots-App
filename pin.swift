import AppKit

/// Size of a pinned picture: its own size in points, shrunk to fit `limit` (part of the screen) with the aspect ratio kept.
func pinSize(_ image: CGSize, fitting limit: CGSize) -> CGSize {
    guard image.width > 0, image.height > 0 else { return CGSize(width: 200, height: 150) }
    let f = min(1, limit.width / image.width, limit.height / image.height)
    return CGSize(width: max(40, (image.width * f).rounded()), height: max(40, (image.height * f).rounded()))
}

/// All pinned pictures; the menu bar lists them so click-through ones can be reached again.
@MainActor final class Pins: ObservableObject {
    static let shared = Pins()
    @Published private(set) var panels: [PinPanel] = []
    var clickThrough: Bool { panels.contains { $0.ignoresMouseEvents } }

    /// Pins a picture on screen. `image.size` is its size in points.
    func pin(_ image: NSImage) {
        let p = PinPanel(image: image)
        panels.append(p)
        p.orderFrontRegardless()
    }

    func closeAll() { panels.forEach { $0.close() } }
    func endClickThrough() { panels.forEach { $0.ignoresMouseEvents = false }; objectWillChange.send() }
    fileprivate func removed(_ p: PinPanel) { panels.removeAll { $0 === p } }
    fileprivate func changed() { objectWillChange.send() }
}

/// A screenshot floating above all windows and on every Space. Drag to move, resize at the edges,
/// right-click for opacity, click-through, copy and close; Esc or a double click closes it.
@MainActor final class PinPanel: NSPanel {
    private var image = NSImage()

    // convenience: inherits NSPanel's initializers, so no init(coder:) is needed
    fileprivate convenience init(image: NSImage) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = pinSize(image.size, fitting: CGSize(width: screen.width * 0.6, height: screen.height * 0.6))
        self.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.image = image
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        title = "Angehefteter Screenshot" // VoiceOver and Mission Control
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = size
        let v = PinImageView()
        v.image = image
        v.imageScaling = .scaleProportionallyUpOrDown
        v.setAccessibilityLabel("Angehefteter Screenshot")
        v.menu = makeMenu()
        contentView = v
        // cascade: each new pin a little lower and to the right of the previous one
        let n = CGFloat(Pins.shared.panels.count % 8)
        setFrameOrigin(NSPoint(x: screen.midX - size.width / 2 + n * 24, y: screen.midY - size.height / 2 - n * 24))
    }

    private func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Kopieren", action: #selector(copyImage), keyEquivalent: "")
        let opacity = NSMenu()
        for p in [100, 80, 60, 40] {
            let i = opacity.addItem(withTitle: "\(p) %", action: #selector(setOpacity(_:)), keyEquivalent: "")
            i.tag = p
            i.state = p == 100 ? .on : .off
        }
        m.setSubmenu(opacity, for: m.addItem(withTitle: "Deckkraft", action: nil, keyEquivalent: ""))
        m.addItem(withTitle: "Originalgröße", action: #selector(actualSize), keyEquivalent: "")
        m.addItem(withTitle: "Durchklickbar machen", action: #selector(makeClickThrough), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Lösen", action: #selector(close), keyEquivalent: "")
        for i in m.items + opacity.items { i.target = self }
        return m
    }

    @objc private func copyImage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @objc private func setOpacity(_ item: NSMenuItem) {
        alphaValue = CGFloat(item.tag) / 100
        item.menu?.items.forEach { $0.state = $0 === item ? .on : .off }
    }

    @objc private func actualSize() {
        var f = frame
        f.origin.y += f.height - image.size.height // keep the top edge
        f.size = image.size
        setFrame(f, display: true, animate: true)
    }

    /// Clicks go to the windows below. Only the menu bar item turns it off again, so it says so the first time.
    @objc private func makeClickThrough() {
        if alphaValue == 1, let m = contentView?.menu?.item(withTitle: "Deckkraft")?.submenu?.item(withTag: 60) {
            setOpacity(m) // see-through, so the windows below can be seen
        }
        ignoresMouseEvents = true
        Pins.shared.changed()
        if !UserDefaults.standard.bool(forKey: "pinClickThroughExplained") {
            UserDefaults.standard.set(true, forKey: "pinClickThroughExplained")
            let a = NSAlert()
            a.messageText = "Klicks gehen jetzt durch das Bild hindurch"
            a.informativeText = "Zurück geht es über das Menüleisten-Symbol: „Durchklicken beenden“ oder „Angeheftete lösen“."
            a.runModal()
        }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        super.close()
        Pins.shared.removed(self)
    }
}

private final class PinImageView: NSImageView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.close() } else { window?.performDrag(with: event) }
    }
}
