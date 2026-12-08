import SwiftUI
import AppKit
import ApplicationServices

/// Scroll screenshot: the user picks an area; the app scrolls it (or the user does) and joins the frames.
@MainActor final class ScrollCapture: ObservableObject {
    static var current: ScrollCapture?
    @Published var frames = 0
    @Published var lost = 0
    let auto: Bool
    private let rect: CGRect // global points, origin top-left, as screencapture uses them
    private let store: Store
    private let hidden: [NSWindow]
    private var stitcher = Stitcher()
    private var timer: Timer?
    private var busy = false
    private var panel: NSPanel?

    private init(rect: CGRect, store: Store, hidden: [NSWindow], auto: Bool) {
        self.auto = auto
        self.rect = rect
        self.store = store
        self.hidden = hidden
    }

    /// `auto`: the app scrolls by itself, which needs the Accessibility permission.
    static func start(store: Store, auto: Bool) {
        guard current == nil else { return }
        if auto, !accessibilityGranted(prompt: true) {
            let a = NSAlert()
            a.messageText = "Freigabe „Bedienungshilfen“ nötig"
            a.informativeText = "Zum automatischen Scrollen muss die App Scroll-Eingaben senden dürfen. "
                + "Schalte „Screenshots“ unter Datenschutz & Sicherheit → Bedienungshilfen ein und starte den Scroll-Screenshot erneut."
            a.addButton(withTitle: "Einstellungen öffnen")
            a.addButton(withTitle: "Abbrechen")
            if a.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let hidden = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) } // keep our windows out of the shots
        hidden.forEach { $0.orderOut(nil) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scroll-select-\(UUID().uuidString).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-x", tmp.path]
        p.terminationHandler = { _ in
            DispatchQueue.main.async {
                let rect = selectionRect(tmp)
                try? FileManager.default.removeItem(at: tmp)
                guard let rect, rect.width >= 10, rect.height >= 10 else { // cancelled
                    hidden.forEach { $0.orderFront(nil) }
                    return
                }
                let c = ScrollCapture(rect: rect, store: store, hidden: hidden, auto: auto)
                current = c
                c.begin()
            }
        }
        do { try p.run() } catch { hidden.forEach { $0.orderFront(nil) } }
    }

    /// Test hook: captures a fixed area, then saves (manual mode after `seconds`, auto mode when done).
    static func runFixed(_ rect: CGRect, store: Store, seconds: Double, auto: Bool) {
        let hidden = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
        hidden.forEach { $0.orderOut(nil) }
        let c = ScrollCapture(rect: rect, store: store, hidden: hidden, auto: auto)
        current = c
        c.begin()
        if !auto { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { c.finish(save: true) } }
    }

    private func begin() {
        showPanel()
        if auto { autoRun(); return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard !busy else { return }
        busy = true
        let r = rect
        Task.detached {
            let frame = grabFrame(r)
            await MainActor.run {
                if let frame, self.stitcher.add(frame) { self.frames += 1 }
                self.lost = self.stitcher.lost
                self.busy = false
            }
        }
    }

    /// Grab, scroll ~60 % of the area down, repeat until two frames in a row show nothing new.
    private func autoRun() {
        Task { @MainActor in
            let center = CGPoint(x: rect.midX, y: rect.midY)
            CGWarpMouseCursorPosition(center) // scroll events go to the window under the pointer
            var unchanged = 0
            var expected: Int? = nil // pixels the last scroll should have moved the content
            while ScrollCapture.current === self {
                let r = rect
                guard var frame = await Task.detached(operation: { grabFrame(r) }).value else { break }
                // Wait until scrolling has settled: two grabs in a row with the same content (at most ~1 s).
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard let again = await Task.detached(operation: { grabFrame(r) }).value else { break }
                    if sameContent(frame, again) { break }
                    frame = again
                }
                guard ScrollCapture.current === self else { return } // cancelled meanwhile
                if stitcher.add(frame, expected: expected) { frames += 1; unchanged = 0 } else { unchanged += 1 }
                let scale = CGFloat(frame.height) / rect.height // pixels per point (2 on Retina)
                lost = stitcher.lost
                if unchanged >= 2 || lost > 0 || stitcher.height >= stitcher.maxHeight { break }
                let step = (rect.height * 0.6).rounded()
                scrollDown(points: step, at: center)
                expected = Int(step * scale)
                try? await Task.sleep(for: .milliseconds(450)) // let smooth scrolling and rendering settle
            }
            if ScrollCapture.current === self { finish(save: true) }
        }
    }

    func finish(save: Bool) {
        timer?.invalidate()
        timer = nil
        panel?.close()
        panel = nil
        hidden.forEach { $0.orderFront(nil) }
        ScrollCapture.current = nil
        guard save, let img = stitcher.image() else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        let dest = store.folder.appendingPathComponent("Scroll-Screenshot \(f.string(from: .now)).png")
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, img, nil)
        guard CGImageDestinationFinalize(out) else {
            NSAlert(error: CocoaError(.fileWriteUnknown)).runModal()
            return
        }
        tagAsScreenCapture(dest) // so the gallery treats it like any screenshot (preview, auto-copy)
        store.reload()
    }

    private func showPanel() {
        let size = NSSize(width: 300, height: 110)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.sharingType = .none
        p.contentView = NSHostingView(rootView: ScrollPanelView(capture: self))
        p.setFrameOrigin(panelOrigin(size))
        p.orderFrontRegardless()
        panel = p
    }

    /// Below the area if it fits, else above it, else the top right of the screen: never over the area.
    private func panelOrigin(_ size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: NSScreen.screens[0].frame.height - rect.midY)) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let primaryH = NSScreen.screens[0].frame.height
        let areaBottom = primaryH - rect.maxY, areaTop = primaryH - rect.minY // AppKit y, bottom-left origin
        let x = min(max(rect.minX, vf.minX + 8), vf.maxX - size.width - 8)
        if areaBottom - 8 - size.height >= vf.minY { return NSPoint(x: x, y: areaBottom - 8 - size.height) }
        if areaTop + 8 + size.height <= vf.maxY { return NSPoint(x: x, y: areaTop + 8) }
        return NSPoint(x: vf.maxX - size.width - 8, y: vf.maxY - size.height - 8)
    }
}

struct ScrollPanelView: View {
    @ObservedObject var capture: ScrollCapture

    var body: some View {
        VStack(spacing: 8) {
            Text(capture.auto ? "Scrollt automatisch …" : "Jetzt langsam scrollen …").font(.headline)
            Text(capture.lost > 0 ? "\(capture.frames) Abschnitte · \(capture.lost) übersprungen, langsamer scrollen"
                                  : "\(capture.frames) Abschnitte")
                .font(.caption)
                .foregroundStyle(capture.lost > 0 ? .orange : .secondary)
            HStack {
                Button("Abbrechen") { capture.finish(save: false) }
                Button("Fertig") { capture.finish(save: true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func accessibilityGranted(prompt: Bool) -> Bool {
    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): prompt] as CFDictionary)
}

/// Posts a pixel-precise scroll-wheel event (negative = content moves up, i.e. page scrolls down).
func scrollDown(points: CGFloat, at point: CGPoint) {
    guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                          wheel1: -Int32(points), wheel2: 0, wheel3: 0) else { return }
    e.location = point
    e.post(tap: .cghidEventTap)
}

/// The area the user picked, from the tag screencapture writes on its file.
func selectionRect(_ url: URL) -> CGRect? {
    guard let v = captureTag(url, "kMDItemScreenCaptureGlobalRect") as? [Double], v.count == 4 else { return nil }
    return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
}

func tagAsScreenCapture(_ url: URL) {
    guard let data = try? PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0) else { return }
    _ = data.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, data.count, 0, 0) }
}

/// One silent capture of `rect` (global points, top-left origin).
func grabFrame(_ rect: CGRect) -> CGImage? {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("scroll-frame-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", tmp.path]
    guard (try? p.run()) != nil else { return nil }
    p.waitUntilExit()
    // Decode now: CGImageSource reads lazily, and the file is deleted when this returns.
    guard let data = try? Data(contentsOf: tmp), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}
