import SwiftUI
import AppKit
import QuickLookThumbnailing
import Carbon.HIToolbox
import ServiceManagement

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
            if isVideo(url) {
                Thumb(shot: Shot(url: url, created: .now, modified: .now))
                    .frame(maxHeight: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .help("In eine andere App ziehen")
                HStack {
                    Button("Abspielen") { store.play(url); PreviewPanel.close() }
                    Button("Als GIF") { store.exportGIF(url); PreviewPanel.close() }
                    Button("Löschen", role: .destructive) { store.trash(url: url); PreviewPanel.close() }
                }
                .controlSize(.small)
            } else {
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
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { PreviewPanel.hovering = $0 }
    }
}
