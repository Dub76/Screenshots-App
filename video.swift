import SwiftUI
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Screen videos: ours (Recorder) and those of ⌘⇧5 land in the same folder and show in the gallery.
let videoExts: Set<String> = ["mov", "mp4", "m4v"]

func isVideo(_ url: URL) -> Bool { videoExts.contains(url.pathExtension.lowercased()) }

/// "0:07", "12:30", "1:05:03".
func durationLabel(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Size of a GIF frame: at most `maxWidth` wide, aspect ratio kept, never enlarged.
func gifSize(_ size: CGSize, maxWidth: CGFloat = 800) -> CGSize {
    guard size.width > maxWidth, size.width > 0 else { return size }
    return CGSize(width: maxWidth, height: (size.height * maxWidth / size.width).rounded())
}

/// Writes a looping GIF frame by frame, so a long video never sits in memory as a whole.
struct GIFWriter {
    private let dest: CGImageDestination
    private let frame: CFDictionary

    /// `frames` must be the number of add() calls; `delay` is the time each frame shows, in seconds.
    init?(url: URL, frames: Int, delay: Double) {
        guard frames > 0, let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil) else { return nil }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        dest = d
        frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
    }

    func add(_ image: CGImage) { CGImageDestinationAddImage(dest, image, frame) }
    func finish() -> Bool { CGImageDestinationFinalize(dest) }
}

/// The video as a GIF next to it (same name, .gif): `fps` frames per second, at most `maxWidth` pixels wide.
func makeGIF(_ video: URL, fps: Double = 10, maxWidth: CGFloat = 800) async -> URL? {
    let asset = AVURLAsset(url: video)
    guard let duration = try? await asset.load(.duration).seconds, duration > 0,
          let track = try? await asset.loadTracks(withMediaType: .video).first,
          let natural = try? await track.load(.naturalSize) else { return nil }
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.maximumSize = gifSize(natural, maxWidth: maxWidth)
    let tolerance = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
    gen.requestedTimeToleranceBefore = tolerance
    gen.requestedTimeToleranceAfter = tolerance
    let times = stride(from: 0, to: duration, by: 1 / fps).map { CMTime(seconds: $0, preferredTimescale: 600) }
    let out = video.deletingPathExtension().appendingPathExtension("gif")
    guard !FileManager.default.fileExists(atPath: out.path), // never overwrite a file there
          let writer = GIFWriter(url: out, frames: times.count, delay: 1 / fps) else { return nil }
    var last: CGImage?
    for await r in gen.images(for: times) {
        // a frame that can't be read repeats the one before, so the count given to the writer holds
        if let img = try? r.image { last = img }
        if let last { writer.add(last) }
    }
    guard last != nil, writer.finish() else { try? FileManager.default.removeItem(at: out); return nil }
    return out
}

/// Where a small control panel goes: below the area if it fits, else above it, else the top right of the screen,
/// never over the area. `rect` is in global points, top-left origin, as screencapture uses them.
@MainActor func panelOrigin(_ size: NSSize, avoiding rect: CGRect) -> NSPoint {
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

/// Screen video: the user picks an area or a window (Space), then `screencapture -v` records it with the clicks
/// shown and without sound until stop(). The menu bar and a small panel beside the area show the running time.
@MainActor final class Recorder: ObservableObject {
    static let shared = Recorder()
    /// Start of the running recording; nil while none runs.
    @Published private(set) var since: Date?
    private var picking = false
    private var process: Process?
    private var input: Pipe?
    private var panel: NSPanel?
    private var hidden: [NSWindow] = []

    /// `done` gets the finished video, already tagged as a screen capture (so the cleanup treats it like a screenshot).
    func start(folder: URL, done: @escaping @MainActor (URL) -> Void) {
        guard !picking, process == nil else { return }
        picking = true
        signal(SIGPIPE, SIG_IGN) // writing the stop key after screencapture ended must not end the app
        hidden = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) } // keep our windows out of the video
        hidden.forEach { $0.orderOut(nil) }
        // The pick is a silent screenshot whose tag tells the area; -o: a window without its shadow.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("video-select-\(UUID().uuidString).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-o", "-x", tmp.path]
        p.terminationHandler = { _ in
            DispatchQueue.main.async {
                let rect = selectionRect(tmp)
                try? FileManager.default.removeItem(at: tmp)
                self.picking = false
                guard let rect, rect.width >= 10, rect.height >= 10 else { self.restore(); return } // cancelled
                self.record(rect, folder: folder, done: done)
            }
        }
        do { try p.run() } catch { picking = false; restore(); NSAlert(error: error).runModal() }
    }

    private func record(_ r: CGRect, folder: URL, done: @escaping @MainActor (URL) -> Void) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        let dest = folder.appendingPathComponent("Bildschirmvideo \(f.string(from: .now)).mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -v video, -k shows the clicks, no -g so no sound is recorded, -x no camera sound
        p.arguments = ["-v", "-k", "-x", "-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))", dest.path]
        let pipe = Pipe(), err = Pipe()
        p.standardInput = pipe // screencapture -v stops when a key is typed: stop() writes one
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        p.terminationHandler = { proc in
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                self.process = nil
                self.input = nil
                self.since = nil
                self.panel?.close()
                self.panel = nil
                self.restore()
                NSLog("screencapture -v exit \(status): \(msg)")
                if FileManager.default.fileExists(atPath: dest.path) { tagAsScreenCapture(dest); done(dest) }
                else { self.failed(msg) }
            }
        }
        do { try p.run() } catch { restore(); NSAlert(error: error).runModal(); return }
        process = p
        input = pipe
        since = .now
        showPanel(avoiding: r)
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        try? input?.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        // fallback if it ignored the key: Ctrl-C also ends it and keeps the video
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if p.isRunning { p.interrupt() } }
    }

    private func restore() {
        hidden.forEach { $0.orderFront(nil) }
        hidden = []
    }

    private func failed(_ err: String) {
        let a = NSAlert()
        a.messageText = "Videoaufnahme fehlgeschlagen"
        a.informativeText = (err.isEmpty ? "" : err + "\n\n")
            + "Meist fehlt die Berechtigung: Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme → Screenshots einschalten, dann die App neu starten."
        a.runModal()
    }

    private func showPanel(avoiding rect: CGRect) {
        guard let since else { return }
        let size = NSSize(width: 190, height: 44)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.sharingType = .none // not in the video
        p.contentView = NSHostingView(rootView: RecordingPanelView(since: since))
        p.setFrameOrigin(panelOrigin(size, avoiding: rect))
        p.orderFrontRegardless()
        panel = p
    }
}

struct RecordingPanelView: View {
    let since: Date

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "record.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                Text(durationLabel(ctx.date.timeIntervalSince(since))).monospacedDigit()
                    .accessibilityLabel("Aufnahme läuft, \(durationLabel(ctx.date.timeIntervalSince(since)))")
            }
            Button("Stopp") { Recorder.shared.stop() }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
