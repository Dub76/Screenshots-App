import SwiftUI
import AppKit
import CoreImage
import UniformTypeIdentifiers
import Vision

enum Tool: String, CaseIterable, Identifiable, Codable {
    case select = "Auswahl", arrow = "Pfeil", line = "Linie", rect = "Rechteck", ellipse = "Ellipse", pen = "Stift", highlight = "Textmarker", text = "Text", counter = "Nummer", magnify = "Lupe", pipette = "Pipette", blur = "Blur", pixelate = "Verpixeln", redact = "Schwärzen", spotlight = "Spotlight", crop = "Zuschneiden"
    var id: Self { self }
    /// Single-key shortcut in the editor (no modifier, like Preview's and Figma's tools).
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "u" // Photoshop's key; L is the magnifier
        case .rect: "r"
        case .ellipse: "o"
        case .pen: "p"
        case .highlight: "h"
        case .text: "t"
        case .counter: "n"
        case .magnify: "l"
        case .pipette: "i" // eyedropper in Photoshop and Figma
        case .blur: "b"
        case .pixelate: "x"
        case .redact: "s"
        case .spotlight: "f" // Fokus
        case .crop: "c"
        }
    }
    var icon: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .pen: "pencil.tip"
        case .highlight: "highlighter"
        case .counter: "1.circle"
        case .magnify: "magnifyingglass"
        case .pipette: "eyedropper"
        case .text: "textformat"
        case .blur: "drop.halffull"
        case .pixelate: "squareshape.split.3x3"
        case .redact: "rectangle.fill"
        case .spotlight: "light.max"
        case .crop: "crop"
        }
    }
}

/// Tools as the toolbar shows them: one segment per group, so the toolbar fits a narrow window
/// (toolbars.md: avoid layouts that overflow by default). The group's other tools are in the pop-up next to it.
enum ToolGroup: String, CaseIterable, Identifiable {
    case select = "Auswahl", shapes = "Formen", draw = "Zeichnen", text = "Text", magnify = "Ansehen", cover = "Abdecken", crop = "Zuschneiden"
    var id: Self { self }
    var tools: [Tool] {
        switch self {
        case .select: [.select]
        case .shapes: [.arrow, .line, .rect, .ellipse]
        case .draw: [.pen, .highlight]
        case .text: [.text, .counter]
        case .magnify: [.magnify, .pipette]
        case .cover: [.redact, .blur, .pixelate, .spotlight]
        case .crop: [.crop]
        }
    }
}

extension Tool {
    var group: ToolGroup { ToolGroup.allCases.first { $0.tools.contains(self) }! }
}

/// One annotation, in image pixel coordinates (origin top-left).
struct Mark {
    var tool: Tool
    var points: [CGPoint] // never empty; shapes use first + last, pen uses all, text uses first
    var color: Color
    var width: CGFloat
    var text = ""
}

/// Saved as JSON; the colour as sRGB red, green, blue, opacity.
extension Mark: Codable {
    private enum CodingKeys: String, CodingKey { case tool, points, color, width, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rgba = try c.decode([Double].self, forKey: .color), points = try c.decode([CGPoint].self, forKey: .points)
        guard rgba.count == 4, !points.isEmpty else { // drawing needs a point; a damaged file must not crash the editor
            throw DecodingError.dataCorruptedError(forKey: .points, in: c, debugDescription: "Mark without points or colour")
        }
        self.init(tool: try c.decode(Tool.self, forKey: .tool), points: points,
                  color: Color(.sRGB, red: rgba[0], green: rgba[1], blue: rgba[2], opacity: rgba[3]),
                  width: try c.decode(CGFloat.self, forKey: .width), text: try c.decode(String.self, forKey: .text))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .red
        try c.encode(tool, forKey: .tool)
        try c.encode(points, forKey: .points)
        try c.encode([ns.redComponent, ns.greenComponent, ns.blueComponent, ns.alphaComponent].map(Double.init), forKey: .color)
        try c.encode(width, forKey: .width)
        try c.encode(text, forKey: .text)
    }
}

/// What the editor needs to open a saved picture with its marks still editable: the picture without them (PNG) and the marks.
private struct MarkFile: Codable {
    var base: Data
    var marks: [Mark]
}

/// Hidden file next to a picture that holds its editable marks (".Bild.png.marks.json"). The gallery skips hidden files.
func marksURL(_ url: URL) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).marks.json")
}

/// Keeps `marks` on `base` editable for the picture just saved at `url`; without marks an old file goes.
func saveMarks(_ marks: [Mark], base: CGImage, for url: URL) {
    let side = marksURL(url), png = NSMutableData()
    guard !marks.isEmpty, let out = CGImageDestinationCreateWithData(png as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
        try? FileManager.default.removeItem(at: side)
        return
    }
    CGImageDestinationAddImage(out, base, nil)
    guard CGImageDestinationFinalize(out), let data = try? JSONEncoder().encode(MarkFile(base: png as Data, marks: marks)) else { return }
    try? data.write(to: side, options: .atomic)
}

/// The picture at `url` without its marks, and the marks, if they were saved with it and still fit:
/// a picture changed later (by another app) is newer than its marks file and opens as it is.
func loadMarks(for url: URL) -> (base: CGImage, marks: [Mark])? {
    let side = marksURL(url)
    // FileManager, not URL.resourceValues: a URL keeps its values cached and would miss a change just made
    func modified(_ u: URL) -> Date? { try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date }
    guard let saved = modified(side), let changed = modified(url), saved >= changed,
          let data = try? Data(contentsOf: side), let file = try? JSONDecoder().decode(MarkFile.self, from: data),
          let src = CGImageSourceCreateWithData(file.base as CFData, nil), let base = CGImageSourceCreateImageAtIndex(src, 0, nil),
          let shown = loadImage(url), shown.width == base.width, shown.height == base.height else { return nil }
    return (base, file.marks)
}

func box(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

func draw(_ m: Mark, in ctx: GraphicsContext) {
    let a = m.points[0], b = m.points[m.points.count - 1]
    let style = StrokeStyle(lineWidth: m.width, lineCap: .round, lineJoin: .round)
    switch m.tool {
    case .rect:
        ctx.stroke(Path(box(a, b)), with: .color(m.color), style: style)
    case .ellipse:
        ctx.stroke(Path(ellipseIn: box(a, b)), with: .color(m.color), style: style)
    case .pen:
        var p = Path()
        p.addLines(m.points)
        ctx.stroke(p, with: .color(m.color), style: style)
    case .arrow:
        let angle = atan2(b.y - a.y, b.x - a.x), head = max(12, m.width * 4)
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        for d in [CGFloat.pi * 0.8, -CGFloat.pi * 0.8] {
            p.move(to: b)
            p.addLine(to: CGPoint(x: b.x + head * cos(angle + d), y: b.y + head * sin(angle + d)))
        }
        ctx.stroke(p, with: .color(m.color), style: style)
    case .line:
        ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(m.color), style: style)
    case .spotlight, .pipette: // spotlight: dimmed together in `Picture`; pipette makes no mark
        break
    case .highlight:
        var p = Path()
        p.addLines(m.points)
        var c = ctx
        c.blendMode = .multiply // text underneath stays readable
        c.stroke(p, with: .color(m.color.opacity(0.45)), style: StrokeStyle(lineWidth: m.width * 5, lineCap: .butt, lineJoin: .round))
    case .counter:
        let r = m.width * 4
        ctx.fill(Path(ellipseIn: CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)), with: .color(m.color))
        ctx.draw(Text(m.text).font(.system(size: r * 1.1, weight: .bold)).foregroundColor(.white), at: a, anchor: .center)
    case .magnify: // only shown while dragging; applied to the pixels on release
        let r = hypot(b.x - a.x, b.y - a.y)
        ctx.stroke(Path(ellipseIn: CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)), with: .color(.gray),
                   style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
    case .text:
        ctx.draw(Text(m.text).font(.system(size: m.width * 6, weight: .semibold)).foregroundColor(m.color),
                 at: a, anchor: .topLeading)
    case .select, .blur, .pixelate, .redact, .crop: // only shown while dragging; applied to the pixels on release
        ctx.stroke(Path(box(a, b)), with: .color(.gray), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
    }
}

/// Rough bounds of a mark, used to click on it.
func bounds(_ m: Mark) -> CGRect {
    if m.tool == .counter {
        let r = m.width * 4
        return CGRect(x: m.points[0].x - r, y: m.points[0].y - r, width: 2 * r, height: 2 * r)
    }
    if m.tool == .text { // estimate: no text layout outside the Canvas
        let size = m.width * 6
        return CGRect(x: m.points[0].x, y: m.points[0].y, width: CGFloat(m.text.count) * size * 0.6, height: size * 1.3)
    }
    let xs = m.points.map(\.x), ys = m.points.map(\.y)
    let minX = xs.min()!, minY = ys.min()! // points is never empty
    return CGRect(x: minX, y: minY, width: xs.max()! - minX, height: ys.max()! - minY).insetBy(dx: -m.width, dy: -m.width)
}

/// Everything a mark may draw on, rather too large than too small: `bounds` leaves out arrow heads and the highlighter's
/// width and only estimates text.
func extent(_ m: Mark) -> CGRect {
    var r = bounds(m)
    if m.tool == .text {
        let font = NSFont.systemFont(ofSize: m.width * 6, weight: .semibold)
        r = r.union(CGRect(origin: m.points[0], size: (m.text as NSString).size(withAttributes: [.font: font])))
    }
    let pad = max(12, m.width * 4)
    return r.insetBy(dx: -pad, dy: -pad)
}

/// Splits the marks for a change to the pixels: `baked` ones go into the picture first, `kept` ones stay editable.
/// A mark is baked if `bake` says so for its extent, or if it lies under a baked one, so the picture looks the same.
/// Spotlights dim the picture below all marks, so they are baked as soon as any other mark is.
func splitMarks(_ marks: [Mark], bake: (CGRect) -> Bool) -> (baked: [Mark], kept: [Mark]) {
    var hit = Set<Int>()
    for i in marks.indices.reversed() where marks[i].tool != .spotlight {
        let e = extent(marks[i])
        if bake(e) || hit.contains(where: { extent(marks[$0]).intersects(e) }) { hit.insert(i) }
    }
    func isBaked(_ i: Int) -> Bool { hit.contains(i) || (!hit.isEmpty && marks[i].tool == .spotlight) }
    return (marks.indices.filter(isBaked).map { marks[$0] }, marks.indices.filter { !isBaked($0) }.map { marks[$0] })
}

/// Index of the top-most mark under `p`, if any.
func hit(_ marks: [Mark], at p: CGPoint, slop: CGFloat) -> Int? {
    marks.indices.reversed().first { bounds(marks[$0]).insetBy(dx: -slop, dy: -slop).contains(p) }
}

/// Everything outside the spotlight marks' rectangles: the area `Picture` dims. Overlapping spotlights stay bright together.
func spotlight(_ spots: [Mark], size: CGSize) -> Path {
    var holes = Path()
    for m in spots { holes.addRect(box(m.points[0], m.points[m.points.count - 1])) }
    return Path(CGRect(origin: .zero, size: size)).subtracting(holes)
}

/// Colour of the pixel at `x`, `y` (top-left origin) as sRGB red, green, blue; nil outside the image.
/// Transparent pixels (window shadow) give their colour without the alpha.
func pixel(_ img: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8)? {
    guard x >= 0, y >= 0, x < img.width, y < img.height, let one = img.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
          let px = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    px.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let c = px.data!.assumingMemoryBound(to: UInt8.self)
    func straight(_ v: UInt8) -> UInt8 { c[3] == 0 ? 0 : UInt8(min(255, Int(v) * 255 / Int(c[3]))) } // undo premultiplied alpha
    return (straight(c[0]), straight(c[1]), straight(c[2]))
}

func hex(_ p: (r: UInt8, g: UInt8, b: UInt8)) -> String { String(format: "#%02X%02X%02X", p.r, p.g, p.b) }

/// The image at full pixel size with its marks. Used for display and for export.
struct Picture: View {
    let base: CGImage
    let marks: [Mark]
    var selected: Int? = nil // outlined on screen only; export passes nil

    var body: some View {
        Image(decorative: base, scale: 1)
            .overlay {
                Canvas { ctx, size in
                    let spots = marks.filter { $0.tool == .spotlight }
                    if !spots.isEmpty { ctx.fill(spotlight(spots, size: size), with: .color(.black.opacity(0.55))) }
                    for m in marks { draw(m, in: ctx) }
                    if let i = selected, marks.indices.contains(i) {
                        let w = max(2, CGFloat(base.width) / 500)
                        ctx.stroke(Path(bounds(marks[i]).insetBy(dx: -w * 2, dy: -w * 2)), with: .color(.accentColor),
                                   style: StrokeStyle(lineWidth: w, dash: [w * 4, w * 3]))
                    }
                }
            }
            .frame(width: CGFloat(base.width), height: CGFloat(base.height))
    }
}

/// Text found in the image (German and English), one line per text block.
/// OCR with Vision, on-device. Tall images (scroll screenshots) are read in overlapping strips:
/// Vision scales a whole image down to its input size, which makes small text on a tall page unreadable.
/// Lines come back in reading order: column by column, see `readingOrder`.
/// `windowScale`: set for a window screenshot (pixels per point, see `windowScale(_:imageWidth:)`);
/// text in its title bar and toolbar is then left out.
func recognizeText(_ img: CGImage, windowScale: CGFloat? = nil) async -> String {
    await Task.detached {
        let toolbar = windowScale.map { scale in
            let edge = toolbarHeight(img)
            return edge > 0 ? edge : Int(52 * scale) // no edge (toolbar over the content, macOS 26): a standard toolbar's height
        } ?? 0
        let step = min(max(img.width, 800), 2000) // each strip roughly square
        let overlap = 150                          // taller than a line, so every line lies whole in some strip
        var lines: [OCRLine] = []
        var top = 0
        repeat {
            let y0 = max(0, top - overlap), y1 = min(img.height, top + step + overlap)
            guard let cut = img.cropping(to: CGRect(x: 0, y: y0, width: img.width, height: y1 - y0)),
                  let strip = bordered(cut, margin: ocrMargin) else { break }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["de-DE", "en-US"]
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: strip).perform([req])
            let w = CGFloat(strip.width), h = CGFloat(strip.height), m = CGFloat(ocrMargin)
            for o in req.results ?? [] {
                guard let text = o.topCandidates(1).first?.string else { continue }
                let bb = o.boundingBox // normalized to the bordered strip, bottom-left origin
                let r = CGRect(x: bb.minX * w - m, y: CGFloat(y0) + (1 - bb.maxY) * h - m, width: bb.width * w, height: bb.height * h)
                // Keep a line only in the strip whose own range [top, top+step) holds its centre: no duplicates.
                // Vision measures a line at a strip edge slightly differently in each strip, so its centre can
                // fall into both ranges: skip it if the previous strip already has the same text at that height.
                // (same text in two table columns at one height overlaps only vertically and stays)
                let seen = lines.contains { $0.text == text && $0.rect.intersects(r) }
                if !seen && r.midY >= CGFloat(top) && r.midY < CGFloat(top + step) && r.midY >= CGFloat(toolbar) {
                    lines.append(OCRLine(text: text, rect: r))
                }
            }
            top += step
        } while top < img.height
        return readingOrder(lines).map(\.text).joined(separator: "\n")
    }.value
}

/// Measured: Vision dropped a lone "27" table cell without a border and found it with any border from 20 px up.
let ocrMargin = 40

/// The image on a `margin` wide border in the colour of its top-left pixel (the page background, light or dark).
func bordered(_ img: CGImage, margin: Int) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: img.width + 2 * margin, height: img.height + 2 * margin, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    if let c = pixel(img, x: 0, y: 0) {
        ctx.setFillColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    } else { ctx.setFillColor(.white) }
    ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    ctx.draw(img, in: CGRect(x: margin, y: margin, width: img.width, height: img.height))
    return ctx.makeImage()
}

struct OCRLine {
    var text: String
    var rect: CGRect // image pixels, top-left origin
}

/// Reading order for recognized lines (recursive XY cut): side-by-side columns are read one after the other,
/// left to right; a line spanning several columns (heading, footer) ends the column block above it.
/// Tables are read row by row instead, with cells joined by tabs (pastes into Numbers or Excel as cells).
func readingOrder(_ lines: [OCRLine]) -> [OCRLine] {
    guard lines.count > 1 else { return lines }
    let heights = lines.map(\.rect.height).sorted()
    let minGap = max(6, heights[heights.count / 2] / 2) // a column gap is at least half a line height wide
    return orderRegion(lines, minGap: minGap)
}

private func orderRegion(_ ls: [OCRLine], minGap: CGFloat) -> [OCRLine] {
    guard ls.count > 1 else { return ls }
    if let groups = columns(ls, minGap: minGap, minExtent: 0), isSidebar(groups[0], in: ls) {
        let rest = groups.dropFirst().flatMap { $0 }
        return orderRegion(groups[0], minGap: minGap) + orderRegion(rest, minGap: minGap)
    }
    if let cols = columns(ls, minGap: minGap) {
        return isTable(cols) ? tableRows(cols) : cols.flatMap { orderRegion($0, minGap: minGap) }
    }
    // No gap runs top to bottom: cut into rows at vertical gaps, then join neighbouring rows
    // while together they still split into columns (rows of a two-column block stay one block).
    var blocks: [[OCRLine]] = []
    for row in rows(ls) {
        if let last = blocks.last, let cols = columns(last + row, minGap: minGap, minExtent: 0), !splitsRow(row, cols) { blocks[blocks.count - 1] += row }
        else { blocks.append(row) }
    }
    guard blocks.count > 1 else {
        return ls.sorted { a, b in // same line (centres closer than half a line): left first
            abs(a.rect.midY - b.rect.midY) < min(a.rect.height, b.rect.height) / 2 ? a.rect.minX < b.rect.minX : a.rect.midY < b.rect.midY
        }
    }
    return blocks.flatMap { orderRegion($0, minGap: minGap) }
}

/// Groups split by vertical gaps at least `minGap` wide, left to right; nil if there is no such gap,
/// if fewer than two groups hold several lines (then it is a line broken into pieces, not columns),
/// or if a group covers less than `minExtent` of the height of all lines (a toolbar or a paragraph beside a longer
/// column above a table: those are blocks on top of each other, not columns side by side).
/// Joining rows into a block passes 0: a table column beside a wrapped cell is briefly short there.
private func columns(_ ls: [OCRLine], minGap: CGFloat, minExtent: CGFloat = 0.5) -> [[OCRLine]]? {
    let sorted = ls.sorted { $0.rect.minX < $1.rect.minX }
    var groups = [[sorted[0]]], right = sorted[0].rect.maxX
    for l in sorted.dropFirst() {
        if l.rect.minX - right >= minGap { groups.append([l]) } else { groups[groups.count - 1].append(l) }
        right = max(right, l.rect.maxX)
    }
    guard groups.filter({ $0.count > 1 }).count > 1 else { return nil }
    func extent(_ g: [OCRLine]) -> CGFloat { g.map(\.rect.maxY).max()! - g.map(\.rect.minY).min()! }
    let height = extent(ls)
    return groups.allSatisfy { extent($0) >= minExtent * height } ? groups : nil
}

/// A sidebar (Finder, Mail, Notes): the leftmost group, tall (half the region's height or more), at least 3 lines,
/// and 70 % of them have nothing beside them, in the group or outside it. It is read first, on its own.
/// Columns of a table or of text always have lines beside them, so they never count.
private func isSidebar(_ g: [OCRLine], in all: [OCRLine]) -> Bool {
    func extent(_ ls: [OCRLine]) -> CGFloat { ls.map(\.rect.maxY).max()! - ls.map(\.rect.minY).min()! }
    guard g.count >= 3, g.count < all.count, extent(g) >= 0.5 * extent(all) else { return false }
    let alone = g.filter { l in !all.contains { o in
        o.rect != l.rect && min(l.rect.maxY, o.rect.maxY) - max(l.rect.minY, o.rect.minY) > min(l.rect.height, o.rect.height) / 2
    } }.count
    return alone * 10 >= g.count * 7
}

/// True if two side-by-side lines of `row` fall into one of `cols`: the row has a different
/// column layout than the block (the next table below another), so it must not join that block.
private func splitsRow(_ row: [OCRLine], _ cols: [[OCRLine]]) -> Bool {
    cols.contains { g in
        let mine = row.filter { r in g.contains { $0.rect == r.rect } }
        return mine.indices.contains { i in mine.indices.contains { j in
            // side by side: overlapping by more than half a line (stacked lines of a wrapped cell may touch)
            i < j && min(mine[i].rect.maxY, mine[j].rect.maxY) - max(mine[i].rect.minY, mine[j].rect.minY)
                > min(mine[i].rect.height, mine[j].rect.height) / 2
        } }
    }
}

/// Table, not text columns: short lines (text columns hold lines of many words), and at least half
/// of the visual rows hold text in two or more columns (side by side, not just stacked lists).
private func isTable(_ cols: [[OCRLine]]) -> Bool {
    let words = cols.flatMap { $0 }.map { $0.text.split(whereSeparator: \.isWhitespace).count }.sorted()
    guard words[words.count / 2] <= 3 else { return false }
    let visual = visualRows(cols)
    return visual.filter { Set($0.map(\.col)).count >= 2 }.count * 2 >= visual.count
}

/// Lines of all columns grouped by height: centres closer than half a line are one visual row, top to bottom.
private func visualRows(_ cols: [[OCRLine]]) -> [[(col: Int, line: OCRLine)]] {
    let items = cols.enumerated().flatMap { c in c.element.map { (col: c.offset, line: $0) } }
        .sorted { $0.line.rect.midY < $1.line.rect.midY }
    var rows: [[(col: Int, line: OCRLine)]] = []
    for it in items {
        if let f = rows.last?.first, it.line.rect.midY - f.line.rect.midY < min(f.line.rect.height, it.line.rect.height) / 2 {
            rows[rows.count - 1].append(it)
        } else { rows.append([it]) }
    }
    return rows
}

/// One line per table row: cells left to right, separated by tabs, an empty cell stays an empty field.
/// A wrapped cell's further lines join their cell with a space. A visual row continues the table row above only if
/// - it leaves a column empty,
/// - its gap to the row above is under 0.6 line heights and clearly smaller than every gap before a full row
///   (full rows always start a table row, so those gaps show the table's row spacing),
/// - and every line in it could be a wrap: the line above in its column plus its first word would not fit the column.
/// In a dense table (row gaps as small as line gaps) wrapped cells therefore stay separate rows rather than
/// rows with empty cells getting merged.
private func tableRows(_ cols: [[OCRLine]]) -> [OCRLine] {
    let visual = visualRows(cols)
    let heights = visual.flatMap { $0.map(\.line.rect.height) }.sorted()
    let lineH = heights[heights.count / 2]
    let colWidth = cols.map { $0.map(\.rect.width).max() ?? 0 }
    func top(_ v: [(col: Int, line: OCRLine)]) -> CGFloat { v.map(\.line.rect.minY).min()! }
    func bottom(_ v: [(col: Int, line: OCRLine)]) -> CGFloat { v.map(\.line.rect.maxY).max()! }
    func full(_ v: [(col: Int, line: OCRLine)]) -> Bool { Set(v.map(\.col)).count == cols.count }
    let rowGaps = visual.indices.dropFirst().filter { full(visual[$0]) }.map { top(visual[$0]) - bottom(visual[$0 - 1]) }
    let rowGap = rowGaps.min() ?? .infinity

    /// The pieces of `v` in column `c`, as one line.
    func cell(_ v: [(col: Int, line: OCRLine)], _ c: Int) -> OCRLine? {
        let ls = v.filter { $0.col == c }.map(\.line).sorted { $0.rect.minX < $1.rect.minX }
        guard let f = ls.first else { return nil }
        return OCRLine(text: ls.map(\.text).joined(separator: " "), rect: ls.dropFirst().reduce(f.rect) { $0.union($1.rect) })
    }
    func couldWrap(_ above: OCRLine, _ next: OCRLine, width: CGFloat) -> Bool {
        let charW = above.rect.width / CGFloat(max(1, above.text.count))
        let word = CGFloat(next.text.prefix { !$0.isWhitespace }.count) * charW
        return above.rect.width + charW + word >= 0.9 * width // 0.9: the character width is only an estimate
    }
    func continues(_ i: Int) -> Bool {
        let v = visual[i], prev = visual[i - 1]
        let gap = top(v) - bottom(prev)
        guard !full(v), gap < 0.6 * lineH, gap < rowGap - 0.15 * lineH else { return false }
        return Set(v.map(\.col)).allSatisfy { c in
            guard let above = cell(prev, c), let next = cell(v, c) else { return false }
            return couldWrap(above, next, width: colWidth[c])
        }
    }

    var rows: [[[OCRLine]]] = [] // rows[r][c]: the lines of that cell, top to bottom
    for (i, v) in visual.enumerated() {
        if i == 0 || !continues(i) { rows.append(Array(repeating: [], count: cols.count)) }
        for it in v.sorted(by: { $0.line.rect.minX < $1.line.rect.minX }) { rows[rows.count - 1][it.col].append(it.line) }
    }
    return rows.map { cells in
        let rects = cells.flatMap { $0.map(\.rect) }
        return OCRLine(text: cells.map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\t"),
                       rect: rects.dropFirst().reduce(rects[0]) { $0.union($1) })
    }
}

/// Groups split by horizontal gaps (no line overlaps the gap), top to bottom.
private func rows(_ ls: [OCRLine]) -> [[OCRLine]] {
    let sorted = ls.sorted { $0.rect.minY < $1.rect.minY }
    var groups = [[sorted[0]]], bottom = sorted[0].rect.maxY
    for l in sorted.dropFirst() {
        if l.rect.minY > bottom { groups.append([l]) } else { groups[groups.count - 1].append(l) }
        bottom = max(bottom, l.rect.maxY)
    }
    return groups
}

/// Contents of the QR codes and barcodes in the image, top to bottom. Vision, on-device.
/// shortcut: reads the whole image at once, so a small code in a very tall scroll screenshot can be missed; read in strips like `recognizeText` if that matters.
func recognizeCodes(_ img: CGImage) async -> [String] {
    await Task.detached {
        let req = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([req])
        var seen = Set<String>()
        return (req.results ?? [])
            .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY } // bottom-left origin: higher first
            .compactMap(\.payloadStringValue)
            .filter { seen.insert($0).inserted }
    }.value
}

/// OCRs the image into the clipboard, followed by the contents of its QR codes and barcodes;
/// tells the user when nothing was found.
@MainActor func copyRecognizedText(_ img: CGImage?, windowScale: CGFloat? = nil) async {
    guard let img else { return }
    async let codes = recognizeCodes(img)
    let text = ([await recognizeText(img, windowScale: windowScale)] + (await codes))
        .filter { !$0.isEmpty }.joined(separator: "\n")
    guard !text.isEmpty else {
        NSApp.activate() // after Store.captureText() another app is in front
        let a = NSAlert()
        a.messageText = "Kein Text gefunden"
        a.runModal()
        return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    NSSound(named: "Pop")?.play()
}

/// A metadata tag screencapture writes on its files, e.g. "kMDItemScreenCaptureType".
func captureTag(_ url: URL, _ key: String) -> Any? {
    let name = "com.apple.metadata:" + key
    let len = getxattr(url.path, name, nil, 0, 0, 0)
    guard len > 0 else { return nil }
    var data = Data(count: len)
    _ = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, len, 0, 0) }
    return try? PropertyListSerialization.propertyList(from: data, format: nil)
}

/// The area the user picked, from the tag screencapture writes on its file.
func selectionRect(_ url: URL) -> CGRect? {
    guard let v = captureTag(url, "kMDItemScreenCaptureGlobalRect") as? [Double], v.count == 4 else { return nil }
    return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
}

/// `type`: what the capture shows, like screencapture's own "selection", "window", "display" (the gallery filters by it).
func tagAsScreenCapture(_ url: URL, type: String? = nil) {
    var tags: [(String, Any)] = [("kMDItemIsScreenCapture", true)]
    if let type { tags.append(("kMDItemScreenCaptureType", type)) }
    for (key, value) in tags {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { continue }
        _ = data.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:" + key, $0.baseAddress, data.count, 0, 0) }
    }
}

private let framedTag = "io.github.dub76.screenshots.framed"

/// True for a picture saved with a frame from the editor: "Rahmen beim Kopieren" must not add a second one.
func isFramed(_ url: URL) -> Bool { getxattr(url.path, framedTag, nil, 0, 0, 0) >= 0 }

func setFramed(_ url: URL, _ on: Bool) {
    if on { setxattr(url.path, framedTag, "1", 1, 0, 0) } else { removexattr(url.path, framedTag, 0) }
}

/// True for a screenshot of one window (screencapture -w / -l, or ⌘⇧4 then Space): macOS tags its type.
func isWindowCapture(_ url: URL) -> Bool {
    captureTag(url, "kMDItemScreenCaptureType") as? String == "window"
}

/// Pixels per point of a window screenshot, nil if the file is not one. The window's size in points
/// comes from the capture's rectangle tag; without it Retina (2) is assumed.
func windowScale(_ url: URL, imageWidth: Int) -> CGFloat? {
    guard isWindowCapture(url) else { return nil }
    guard let r = captureTag(url, "kMDItemScreenCaptureGlobalRect") as? [Double], r.count == 4, r[2] > 0 else { return 2 }
    return CGFloat(imageWidth) / CGFloat(r[2])
}

/// Height in pixels of a window screenshot's title bar and toolbar, 0 if none is found.
/// The bar ends at the first edge below its top border that runs across the whole width:
/// two plain rows of clearly different colour, or a hairline. Searched in the top 300 px and top 30 %.
/// A separate tab bar (Safari) right below counts too: a second edge no further down than the toolbar is tall,
/// above which the rows have about the toolbar's colour.
/// shortcut: a page header in the toolbar's colour right below the toolbar is also taken for a tab bar; rare, since the fallback drops 52 pt anyway.
func toolbarHeight(_ img: CGImage) -> Int {
    let w = img.width, h = min(img.height, 300, img.height * 3 / 10)
    guard h > 20, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
    // draw the top `h` rows; CGContext is bottom-left, so memory row 0 is the image's top row
    ctx.draw(img, in: CGRect(x: 0, y: h - img.height, width: w, height: img.height))
    let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
    /// Mean colour of a row if it is plain (97 % of samples close to it), else nil. Skips the rounded corners.
    func plain(_ y: Int) -> (Int, Int, Int)? {
        let xs = Array(stride(from: w / 20, to: w - w / 20, by: max(1, w / 400)))
        var sum = (0, 0, 0)
        for x in xs { let p = px + (y * w + x) * 4; sum.0 += Int(p[0]); sum.1 += Int(p[1]); sum.2 += Int(p[2]) }
        let mean = (sum.0 / xs.count, sum.1 / xs.count, sum.2 / xs.count)
        let close = xs.filter { x in
            let p = px + (y * w + x) * 4
            return abs(Int(p[0]) - mean.0) + abs(Int(p[1]) - mean.1) + abs(Int(p[2]) - mean.2) <= 12
        }.count
        return close * 100 >= xs.count * 97 ? mean : nil
    }
    func diff(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int { abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) }
    /// Rows y-1 and y both plain and clearly different; returns the colour above the edge.
    func edge(_ y: Int) -> (Int, Int, Int)? {
        guard let a = plain(y - 1), let b = plain(y), diff(a, b) > 24 else { return nil }
        return a
    }
    guard let first = (16..<h).first(where: { edge($0) != nil }) else { return 0 } // below the window's top border highlight
    let toolbar = edge(first)!
    // +8 skips the far side of the hairline itself
    let tabs = (first + 8..<min(h, 2 * first)).first { y in edge(y).map { diff($0, toolbar) <= 48 } ?? false }
    return tabs ?? first
}

func loadImage(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

/// The resolution stored in the file (144 for a Retina screenshot), nil if it has none.
func imageDPI(_ url: URL) -> Double? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    return props[kCGImagePropertyDPIWidth] as? Double
}

/// Writes the picture in the format of the file extension. Without `dpi` a Retina picture shows at twice its size.
func writeImage(_ img: CGImage, to url: URL, dpi: Double?) -> Bool {
    let type = UTType(filenameExtension: url.pathExtension) ?? .png
    guard let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(out, img, dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary })
    return CGImageDestinationFinalize(out)
}

/// Draws a round lens at `center` (top-left origin) showing the image under it `zoom` times larger.
func magnified(_ img: CGImage, center: CGPoint, radius r: CGFloat, zoom: CGFloat = 2) -> CGImage {
    let w = img.width, h = img.height, H = CGFloat(h)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let c = CGPoint(x: center.x, y: H - center.y) // CGContext is bottom-left
    let lens = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
    ctx.saveGState()
    ctx.addEllipse(in: lens)
    ctx.clip()
    // scale around the centre: a point p lands at c + (p - c) * zoom
    ctx.draw(img, in: CGRect(x: c.x - c.x * zoom, y: c.y - c.y * zoom, width: CGFloat(w) * zoom, height: H * zoom))
    ctx.restoreGState()
    ctx.setStrokeColor(CGColor(gray: 0.35, alpha: 1))
    ctx.setLineWidth(max(2, r / 25))
    ctx.strokeEllipse(in: lens)
    return ctx.makeImage() ?? img
}

/// Replaces the pixels in `r` (top-left origin) with a blurred, pixelated or black version.
func obscured(_ img: CGImage, _ r: CGRect, _ tool: Tool) -> CGImage {
    let ci = CIImage(cgImage: img)
    let area = CGRect(x: r.minX, y: CGFloat(img.height) - r.maxY, width: r.width, height: r.height) // Core Image is bottom-left
    let patch: CIImage
    switch tool {
    case .pixelate:
        let f = CIFilter(name: "CIPixellate", parameters: [kCIInputImageKey: ci.clampedToExtent(),
                                                           kCIInputScaleKey: max(8, CGFloat(img.width) / 80),
                                                           kCIInputCenterKey: CIVector(x: area.minX, y: area.minY)])
        patch = f?.outputImage ?? ci
    case .redact:
        patch = CIImage(color: .black)
    default:
        patch = ci.clampedToExtent().applyingGaussianBlur(sigma: max(10, CGFloat(img.width) / 120))
    }
    let out = patch.cropped(to: area).composited(over: ci)
    return CIContext().createCGImage(out, from: ci.extent) ?? img
}

/// Background for `ImageOp.frame`: a diagonal gradient (two equal colours = plain).
enum Backdrop: String, CaseIterable, Identifiable {
    case blue = "Blau", violet = "Violett", sunset = "Abendrot", green = "Grün", gray = "Grau", white = "Weiß"
    var id: Self { self }
    /// Top-left and bottom-right colour, sRGB.
    var colors: (CGColor, CGColor) {
        func c(_ r: Int, _ g: Int, _ b: Int) -> CGColor { CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
        switch self {
        case .blue: return (c(86, 204, 242), c(47, 128, 237))
        case .violet: return (c(168, 85, 247), c(99, 102, 241))
        case .sunset: return (c(251, 146, 60), c(236, 72, 153))
        case .green: return (c(52, 211, 153), c(16, 150, 120))
        case .gray: return (c(229, 231, 235), c(156, 163, 175))
        case .white: return (c(255, 255, 255), c(255, 255, 255))
        }
    }
}

/// Changes to the whole picture. They apply to the rendered image, so marks are baked in (like cropping).
enum ImageOp: Equatable {
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, scale(CGFloat), frame(Backdrop)
    /// Shown in the undo menu and the editor's menu.
    var name: String {
        switch self {
        case .rotateLeft: "Nach links drehen"
        case .rotateRight: "Nach rechts drehen"
        case .flipHorizontal: "Horizontal spiegeln"
        case .flipVertical: "Vertikal spiegeln"
        case .scale(let s): "Größe \(Int((s * 100).rounded())) %"
        case .frame(let b): "Rahmen \(b.rawValue)"
        }
    }
}

/// The image rotated, mirrored, resized or framed. Frame: margin of 6 % of the longer side (at least 24 px)
/// with the backdrop gradient, rounded corners and a soft shadow. A window screenshot's own transparent
/// shadow stays: the corners are cut only where it is transparent anyway, and the new shadow follows its alpha.
func transformed(_ img: CGImage, _ op: ImageOp) -> CGImage {
    let w = img.width, h = img.height, W = CGFloat(w), H = CGFloat(h)
    func context(_ cw: Int, _ ch: Int) -> CGContext? {
        CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    // CGContext is bottom-left; x' = a x + c y + tx, y' = b x + d y + ty (exact matrices, no rounding from rotate(by:))
    let size: (Int, Int), t: CGAffineTransform
    switch op {
    case .rotateRight: size = (h, w); t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: W)
    case .rotateLeft: size = (h, w); t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: H, ty: 0)
    case .flipHorizontal: size = (w, h); t = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: W, ty: 0)
    case .flipVertical: size = (w, h); t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: H)
    case .scale(let s):
        let sw = max(1, Int((W * s).rounded())), sh = max(1, Int((H * s).rounded()))
        guard let ctx = context(sw, sh) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        return ctx.makeImage() ?? img
    case .frame(let b):
        let pad = max(24, Int((CGFloat(max(w, h)) * 0.06).rounded())), P = CGFloat(pad)
        let radius = max(6, min(W, H) / 60)
        guard let round = context(w, h), let ctx = context(w + 2 * pad, h + 2 * pad) else { return img }
        round.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: W, height: H), cornerWidth: radius, cornerHeight: radius, transform: nil))
        round.clip()
        round.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let rounded = round.makeImage(),
              let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [b.colors.0, b.colors.1] as CFArray, locations: [0, 1])
        else { return img }
        let full = CGFloat(ctx.height)
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: full), end: CGPoint(x: CGFloat(ctx.width), y: 0), options: [])
        ctx.setShadow(offset: CGSize(width: 0, height: -P / 8), blur: P / 2, color: CGColor(gray: 0, alpha: 0.35))
        ctx.draw(rounded, in: CGRect(x: P, y: P, width: W, height: H))
        return ctx.makeImage() ?? img
    }
    guard let ctx = context(size.0, size.1) else { return img }
    ctx.concatenate(t)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    return ctx.makeImage() ?? img
}

/// What the menu bar can do in the open editor (see AppCommands).
struct EditorActions {
    let tool: Binding<Tool>
    let canUndo, canRedo: Bool
    let undoName, redoName: String? // shown in the Edit menu: "Rückgängig: Pfeil"
    let canDelete: Bool
    let undo, redo, deleteMark, saveCopy, overwrite, copyText: () -> Void
    let apply: (ImageOp) -> Void
}

struct EditorKey: FocusedValueKey { typealias Value = EditorActions }
extension FocusedValues {
    var editor: EditorActions? {
        get { self[EditorKey.self] }
        set { self[EditorKey.self] = newValue }
    }
}

/// The editor's picture commands, in its toolbar menu and in the menu bar.
struct ImageOpButtons: View {
    let apply: (ImageOp) -> Void
    var body: some View {
        Button("Nach links drehen") { apply(.rotateLeft) }
        Button("Nach rechts drehen") { apply(.rotateRight) }
        Button("Horizontal spiegeln") { apply(.flipHorizontal) }
        Button("Vertikal spiegeln") { apply(.flipVertical) }
        Divider()
        Menu("Größe ändern") {
            ForEach([0.75, 0.5, 0.25], id: \.self) { s in Button("\(Int(s * 100)) %") { apply(.scale(s)) } }
        }
        Menu("Rahmen hinzufügen") {
            ForEach(Backdrop.allCases) { b in Button(b.rawValue) { apply(.frame(b)) } }
        }
    }
}

struct EditorView: View {
    let url: URL
    let onClose: () -> Void
    var onDirty: (Bool) -> Void = { _ in }
    @State private var version = 0 // +1 per change and redo, -1 per undo
    @State private var savedVersion = 0 // version of what is on disk
    private var dirty: Bool { version != savedVersion } // undoing back to the saved state is clean again
    @State private var selected: Int?
    @State private var dragOrigin: [Mark]? // marks before the current move
    @State private var wasSelected: Int?
    @State private var editIndex: Int? // text mark being edited
    @State private var confirmClose = false
    @State private var base: CGImage?
    @State private var marks: [Mark] = []
    @State private var openedFramed = false // the file already had a frame when it was opened
    @State private var draft: Mark?
    @State private var history: [(CGImage, [Mark], String)] = [] // state before a change, and the change's name
    @State private var future: [(CGImage, [Mark], String)] = [] // for redo; a new change drops it
    @State private var keyMonitor: Any? // single-key tool shortcuts
    @State private var tool: Tool = .arrow
    @State private var lastInGroup: [ToolGroup: Tool] = [:] // a group's segment brings back the tool last used in it
    @State private var color: Color = .red
    @State private var width: CGFloat = 4
    @State private var textAt: CGPoint? // where the text field is open, in image pixels
    @State private var newText = ""
    @State private var picked: (hex: String, at: CGPoint)? // last pipette colour, shown briefly where it was picked
    @FocusState private var textFocused: Bool

    var body: some View {
        Group {
            if let base { canvas(base) } else { ProgressView() }
        }
        // a monitor, not onKeyPress: that needs the canvas focused, and clicking a toolbar control takes the focus
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in toolKey(e) ? nil : e }
        }
        .onDisappear { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
        .task {
            openedFramed = isFramed(url)
            if let saved = loadMarks(for: url) { base = saved.base; marks = saved.marks } else { base = loadImage(url) }
            if let base { width = max(3, CGFloat(base.width) / 400) } // same visual weight on Retina shots
        }
        .onChange(of: dirty) { _, d in onDirty(d) }
        .onChange(of: tool) { _, t in finishText(); selected = nil; lastInGroup[t.group] = t }
        .onChange(of: color) { _, c in
            if tool == .select, let i = selected, marks.indices.contains(i), marks[i].color != c {
                var m = marks
                m[i].color = c
                commit(base, m, "Farbe")
            }
        }
        .onChange(of: width) { _, w in
            if tool == .select, let i = selected, marks.indices.contains(i) { marks[i].width = w } // undo step set when the drag began
        }
        .navigationTitle(url.lastPathComponent)
        .focusedSceneValue(\.editor, EditorActions(tool: $tool, canUndo: !history.isEmpty, canRedo: !future.isEmpty,
                                                   undoName: history.last?.2, redoName: future.last?.2,
                                                   canDelete: selected != nil, undo: undo, redo: redo, deleteMark: deleteSelected, saveCopy: saveCopy,
                                                   overwrite: { save(to: url) }, copyText: copyText, apply: apply))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { if dirty { confirmClose = true } else { onClose() } } label: {
                    Label("Schließen", systemImage: "xmark")
                }
                .keyboardShortcut(textAt == nil ? KeyboardShortcut(.escape, modifiers: []) : nil) // Esc in the text field cancels the text
                .help("Editor schließen (Esc)")
            }
            ToolbarItem {
                Picker("Werkzeug", selection: Binding(get: { tool.group }, set: { tool = lastInGroup[$0] ?? $0.tools[0] })) {
                    ForEach(ToolGroup.allCases) { g in
                        let t = g == tool.group ? tool : lastInGroup[g] ?? g.tools[0] // the segment shows the tool it selects
                        // explicit label: in a segmented picker VoiceOver otherwise reads the symbol's name ("Halb voller Wassertropfen")
                        Image(systemName: t.icon).accessibilityLabel(t.rawValue)
                            .help(toolHelp(g, t)).tag(g)
                    }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem {
                Menu {
                    Picker("Werkzeug in der Gruppe", selection: $tool) {
                        ForEach(tool.group.tools) { Label("\($0.rawValue) (\($0.key.uppercased()))", systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    Label("Werkzeug in der Gruppe", systemImage: "chevron.down") // narrow: the segment already shows the tool
                }
                .menuIndicator(.hidden) // the label is the indicator
                .disabled(tool.group.tools.count == 1)
                .help("Anderes Werkzeug dieser Gruppe wählen")
            }
            ToolbarItem { ColorPicker("Farbe", selection: $color).labelsHidden().help("Farbe") }
            ToolbarItem {
                Slider(value: $width, in: 1...40) { began in
                    if began, tool == .select, selected != nil, let base { push(base, marks, "Strichstärke") }
                }
                .frame(width: 100).help("Strichstärke / Textgröße")
            }
            ToolbarItem {
                Button(action: deleteSelected) { Label("Markierung löschen", systemImage: "trash") }
                    .keyboardShortcut(textAt == nil ? KeyboardShortcut(.delete, modifiers: []) : nil).disabled(selected == nil)
                    .help("Ausgewählte Markierung löschen (⌫)")
            }
            ToolbarItem {
                Menu {
                    ImageOpButtons(apply: apply)
                } label: { Label("Bild", systemImage: "rotate.right") }
                .help("Drehen, Spiegeln, Größe ändern, Rahmen")
            }
            ToolbarItemGroup {
                Button(action: pin) { Label("Anheften", systemImage: "pin") }
                    .help("Bild mit Markierungen als schwebendes Fenster immer im Vordergrund zeigen")
                Button(action: copyText) {
                    Label("Text kopieren", systemImage: "text.viewfinder")
                }
                .help("Text im Bild erkennen und kopieren")
            }
            ToolbarItem {
                Button(action: undo) { Label("Rückgängig", systemImage: "arrow.uturn.backward") }
                    .disabled(history.isEmpty).help("Rückgängig (⌘Z), Wiederholen im Menü Bearbeiten (⇧⌘Z)") // keys: AppCommands
            }
            ToolbarItem {
                Menu {
                    Button("Als Kopie sichern (⌘S)") { saveCopy() } // ⌘S lives in the File menu (AppCommands)
                    Button("Original überschreiben") { save(to: url) }
                } label: { Label("Sichern", systemImage: "square.and.arrow.down") }
            }
        }
        .confirmationDialog("Ungesicherte Änderungen verwerfen?", isPresented: $confirmClose) {
            Button("Verwerfen", role: .destructive, action: onClose)
            Button("Abbrechen", role: .cancel) {}
        }
    }

    /// Takes the open text field's text: a new text mark, or the edited one (emptied = removed).
    private func finishText() {
        guard let p = textAt else { return }
        if let i = editIndex, marks.indices.contains(i) {
            if newText != marks[i].text {
                var m = marks
                if newText.isEmpty { m.remove(at: i); selected = nil } else { m[i].text = newText }
                commit(base, m, "Text")
            }
        } else if !newText.isEmpty {
            commit(base, marks + [Mark(tool: .text, points: [p], color: color, width: width, text: newText)], "Text") // tool may have changed already
        }
        cancelText()
    }

    /// Switches the tool on its key (Tool.key) in this editor's window, unless text is being typed.
    private func toolKey(_ e: NSEvent) -> Bool {
        guard textAt == nil, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let w = e.window, w.representedURL == url, !(w.firstResponder is NSText), // not the title: two files can share a name
              let t = Tool.allCases.first(where: { String($0.key) == e.charactersIgnoringModifiers }) else { return false }
        tool = t
        return true
    }

    private func cancelText() {
        textAt = nil
        editIndex = nil
        newText = ""
    }

    private func canvas(_ img: CGImage) -> some View {
        GeometryReader { geo in
            let w = CGFloat(img.width), h = CGFloat(img.height)
            let s = min(geo.size.width / w, geo.size.height / h, 1)
            // Gesture sits inside scaleEffect, so its locations are in image pixels.
            Picture(base: img, marks: marks + (draft.map { [$0] } ?? []), selected: selected)
                .contentShape(Rectangle())
                .gesture(drag)
                .scaleEffect(s, anchor: .topLeading)
                .frame(width: w * s, height: h * s, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    // typed where the text goes (no dialog): ↩ places it, Esc cancels, a click elsewhere places it too
                    if let p = textAt {
                        TextField("Text", text: $newText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .offset(x: p.x * s, y: max(0, p.y * s - 11))
                            .focused($textFocused)
                            .onAppear { textFocused = true }
                            .onSubmit(finishText)
                            .onExitCommand(perform: cancelText)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let p = picked {
                        Text("\(p.hex) kopiert").font(.callout.monospaced()).padding(6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .offset(x: p.at.x * s + 12, y: p.at.y * s + 12)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding()
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if tool == .select { moveSelection(v); return }
                guard tool != .text, tool != .counter, tool != .pipette else { return } // placed or picked on release
                if draft == nil { draft = Mark(tool: tool, points: [v.startLocation], color: color, width: width) }
                if tool == .pen || tool == .highlight { draft?.points.append(v.location) } else { draft?.points = [v.startLocation, v.location] }
            }
            .onEnded { v in
                defer { draft = nil }
                if tool == .select { endMove(v); return }
                if tool == .text { finishText(); textAt = v.location; return }
                if tool == .pipette { pickColor(at: v.location); return }
                if tool == .counter {
                    let n = (marks.filter { $0.tool == .counter }.compactMap { Int($0.text) }.max() ?? 0) + 1 // some may be baked in
                    commit(base, marks + [Mark(tool: .counter, points: [v.location], color: color, width: width, text: "\(n)")])
                    return
                }
                guard let d = draft else { return }
                let r = box(d.points[0], d.points[d.points.count - 1]).integral
                switch tool {
                case .blur, .pixelate, .redact: // baked into the pixels, so nothing is hidden only visually
                    if r.width > 2, r.height > 2 { changePixels(baking: { $0.intersects(r) }) { obscured($0, r, tool) } }
                case .magnify:
                    let a = d.points[0], b = d.points[d.points.count - 1]
                    let radius = hypot(b.x - a.x, b.y - a.y)
                    let lens = CGRect(x: a.x - radius, y: a.y - radius, width: 2 * radius, height: 2 * radius)
                    if radius > 5 { changePixels(baking: { $0.intersects(lens) }) { magnified($0, center: a, radius: radius) } }
                case .crop:
                    guard let base else { return }
                    // a drag may end outside the picture; marks reaching over the edge are baked, so nothing cut off is kept
                    let c = r.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
                    if c.width > 2, c.height > 2 {
                        changePixels(baking: { !c.contains($0) }, offset: c.origin) { $0.cropping(to: c) }
                    }
                case .spotlight: // a click without a drag would dim the whole image
                    if r.width > 2, r.height > 2 { commit(base, marks + [d]) }
                default:
                    commit(base, marks + [d])
                }
            }
    }

    /// Copies the hex code of the colour under `p` (marks included) and makes it the drawing colour.
    private func pickColor(at p: CGPoint) {
        guard let img = render(), let c = pixel(img, x: Int(p.x), y: Int(p.y)) else { return }
        let code = hex(c)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        color = Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
        picked = (code, p)
        Task { try? await Task.sleep(for: .seconds(2)); if picked?.hex == code { picked = nil } }
    }

    private func moveSelection(_ v: DragGesture.Value) {
        if dragOrigin == nil { // drag just started: pick what is under the pointer
            dragOrigin = marks
            wasSelected = selected
            selected = hit(marks, at: v.startLocation, slop: width * 2)
            if let i = selected { color = marks[i].color; width = marks[i].width }
        }
        guard let i = selected, let o = dragOrigin, o.indices.contains(i) else { return }
        marks[i].points = o[i].points.map { CGPoint(x: $0.x + v.translation.width, y: $0.y + v.translation.height) }
    }

    private func endMove(_ v: DragGesture.Value) {
        defer { dragOrigin = nil }
        guard let i = selected, let o = dragOrigin, let base else { return }
        if v.translation != .zero {
            push(base, o, "Bewegen")
        } else if i == wasSelected, marks[i].tool == .text { // second click on a selected text edits it
            finishText()
            editIndex = i
            newText = marks[i].text
            textAt = marks[i].points[0]
        }
    }

    private func deleteSelected() {
        guard let i = selected, marks.indices.contains(i) else { return }
        var m = marks
        m.remove(at: i)
        var k = 0 // keep numbered marks 1, 2, 3 … without gaps
        for j in m.indices where m[j].tool == .counter { k += 1; m[j].text = "\(k)" }
        selected = nil
        commit(base, m, "Löschen")
    }

    private func commit(_ newBase: CGImage?, _ newMarks: [Mark], _ name: String? = nil) {
        guard let base, let newBase else { return }
        if newMarks.isEmpty { selected = nil }
        push(base, marks, name ?? tool.rawValue)
        self.base = newBase
        marks = newMarks
    }

    /// Changes the pixels as one undo step. Marks for which `baking` is true go into the pixels first, so what gets covered
    /// or cut off is gone from the marks file too; the others stay editable, moved by `offset` (the crop's origin).
    private func changePixels(baking: (CGRect) -> Bool, offset: CGPoint = .zero, _ change: (CGImage) -> CGImage?) {
        guard let base else { return }
        var (baked, kept) = splitMarks(marks, bake: baking)
        guard let flat = flatten(base, baked), let changed = change(flat) else { return }
        for i in kept.indices { kept[i].points = kept[i].points.map { CGPoint(x: $0.x - offset.x, y: $0.y - offset.y) } }
        selected = nil // the indices have changed
        commit(changed, kept)
    }

    /// Records the state before a change as one undo step.
    private func push(_ b: CGImage, _ m: [Mark], _ name: String) {
        history.append((b, m, name))
        if savedVersion > version { savedVersion = -1 } // the saved state was in the dropped redo steps
        future.removeAll()
        version += 1
    }

    /// Rotates, mirrors, resizes or frames the picture as one undo step; the marks go into the pixels.
    private func apply(_ op: ImageOp) {
        finishText()
        guard let flat = render() else { return }
        selected = nil
        commit(transformed(flat, op), [], op.name)
    }

    // own function: inline in the toolbar it is too much for the type checker
    private func toolHelp(_ g: ToolGroup, _ t: Tool) -> String {
        (g.tools.count > 1 ? "\(g.rawValue): \(t.rawValue)" : t.rawValue) + " (\(t.key.uppercased()))"
    }

    /// Pins the picture as it looks now, marks included, at the screen's point size.
    private func pin() {
        finishText()
        guard let img = render() else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        Pins.shared.pin(NSImage(cgImage: img, size: NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)))
    }

    private func copyText() {
        Task {
            guard let img = render() else { return }
            // the toolbar is only still on top if the image was not cropped, rotated or flipped upside down
            let uncropped = (loadImage(url).map { $0.width == img.width && $0.height == img.height } ?? false)
                && !history.contains { $0.2 == ImageOp.flipVertical.name }
            await copyRecognizedText(img, windowScale: uncropped ? windowScale(url, imageWidth: img.width) : nil)
        }
    }

    private func undo() {
        guard let current = base, let (b, m, name) = history.popLast() else { return }
        future.append((current, marks, name))
        selected = nil
        base = b
        marks = m
        version -= 1
    }

    private func redo() {
        guard let current = base, let (b, m, name) = future.popLast() else { return }
        history.append((current, marks, name))
        selected = nil
        base = b
        marks = m
        version += 1
    }

    /// Flattens image + marks to one bitmap at the original pixel size.
    private func render() -> CGImage? {
        base.flatMap { flatten($0, marks) }
    }

    private func flatten(_ base: CGImage, _ marks: [Mark]) -> CGImage? {
        let r = ImageRenderer(content: Picture(base: base, marks: marks))
        r.scale = 1
        return r.cgImage
    }

    private func saveCopy() {
        let dir = url.deletingLastPathComponent(), name = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var dest = dir.appendingPathComponent("\(name) bearbeitet").appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) { // never overwrite an existing file
            dest = dir.appendingPathComponent("\(name) bearbeitet \(n)").appendingPathExtension(ext)
            n += 1
        }
        save(to: dest)
    }

    private func save(to dest: URL) {
        guard let img = render(), writeImage(img, to: dest, dpi: imageDPI(url)) else { NSAlert(error: CocoaError(.fileWriteUnknown)).runModal(); return }
        setFramed(dest, openedFramed || history.contains { h in Backdrop.allCases.contains { ImageOp.frame($0).name == h.2 } })
        if let base { saveMarks(marks, base: base, for: dest) } // after the picture: an older marks file would not count
        savedVersion = version
    }
}
