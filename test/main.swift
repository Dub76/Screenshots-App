import SwiftUI
import AppKit
import ImageIO
// Checkerboard 200x100: blur top-left 50x50 must change only pixels there.
let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100)); ctx.setFillColor(.black)
for x in 0..<200 { for y in 0..<100 where (x + y) % 2 == 0 { ctx.fill(CGRect(x: x, y: y, width: 1, height: 1)) } }
let img = ctx.makeImage()!
func px(_ i: CGImage, _ x: Int, _ y: Int) -> UInt8 { // y from top
    let d = CFDataGetBytePtr(i.dataProvider!.data)!; return d[y * i.bytesPerRow + x * 4]
}
let area = CGRect(x: 0, y: 0, width: 50, height: 50)
let red = obscured(img, area, .redact)
assert(px(red, 10, 10) == 0 && px(red, 11, 10) == 0 && px(red, 10, 60) == 255, "redact wrong area")
let pix = obscured(img, area, .pixelate)
assert(px(pix, 10, 10) == px(pix, 11, 10) && px(img, 10, 10) != px(img, 11, 10), "pixelate did nothing")
assert(px(pix, 150, 25) == px(img, 150, 25), "pixelate leaked outside")
let out = obscured(img, area, .blur)
let insideChanged = px(out, 25, 25) != px(img, 25, 25) || px(out, 26, 25) != px(img, 26, 25)
assert(insideChanged, "blur missed top-left area")
assert(px(out, 25, 75) == px(img, 25, 75) && px(out, 150, 25) == px(img, 150, 25), "blur leaked outside")
let r = MainActor.assumeIsolated { () -> CGImage? in let ir = ImageRenderer(content: Picture(base: img, marks: [])); ir.scale = 1; return ir.cgImage }!
assert(r.width == 200 && r.height == 100, "render size \(r.width)x\(r.height)")

// Every tool has its own key and sits in exactly one toolbar group.
assert(Set(Tool.allCases.map(\.key)).count == Tool.allCases.count, "two tools share a key")
assert(Tool.allCases.allSatisfy { t in ToolGroup.allCases.filter { $0.tools.contains(t) }.count == 1 }, "tool not in exactly one group")

// Pipette: colour at a top-left point as hex; nil outside the image.
let halves = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
halves.setFillColor(.white); halves.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
halves.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); halves.fill(CGRect(x: 0, y: 50, width: 100, height: 50)) // bottom-left origin: top half
let halvesImg = halves.makeImage()!
assert(pixel(halvesImg, x: 10, y: 10).map(hex) == "#FF0000", "pipette top: \(String(describing: pixel(halvesImg, x: 10, y: 10)))")
assert(pixel(halvesImg, x: 10, y: 90).map(hex) == "#FFFFFF", "pipette bottom")
assert(pixel(halvesImg, x: 100, y: 10) == nil && pixel(halvesImg, x: -1, y: 0) == nil, "pipette outside the image")
assert(hex((r: 1, g: 171, b: 255)) == "#01ABFF", "hex format")

// Line is drawn between its ends; spotlight dims only outside its rectangle.
let white = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: Color.white.frame(width: 200, height: 100)); ir.scale = 1; return ir.cgImage }!
let marked = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: Picture(base: white, marks: [
        Mark(tool: .line, points: [CGPoint(x: 10, y: 50), CGPoint(x: 190, y: 50)], color: .black, width: 6),
        Mark(tool: .spotlight, points: [CGPoint(x: 120, y: 10), CGPoint(x: 180, y: 40)], color: .red, width: 4)]))
    ir.scale = 1; return ir.cgImage }!
func gray(_ x: Int, _ y: Int) -> Int { Int(pixel(marked, x: x, y: y)!.g) }
assert(gray(100, 50) < 60, "line missing: \(gray(100, 50))")
assert(gray(150, 25) > 245, "spotlight dimmed its own area: \(gray(150, 25))")
assert(gray(30, 20) < 160 && gray(150, 80) < 160, "spotlight did not dim outside: \(gray(30, 20)), \(gray(150, 80))")

// Rotate, flip, resize, frame. Test image 100x50: red top half, white bottom, a blue pixel block at the top-left.
let probe = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
probe.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); probe.fill(CGRect(x: 0, y: 0, width: 100, height: 25))
probe.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); probe.fill(CGRect(x: 0, y: 25, width: 100, height: 25))
probe.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); probe.fill(CGRect(x: 0, y: 45, width: 5, height: 5)) // top-left, CG is bottom-left
let probeImg = probe.makeImage()!
func col(_ i: CGImage, _ x: Int, _ y: Int) -> String { pixel(i, x: x, y: y).map(hex) ?? "-" }
assert(col(probeImg, 2, 2) == "#0000FF" && col(probeImg, 50, 10) == "#FF0000" && col(probeImg, 50, 40) == "#FFFFFF", "probe image")
let rr = transformed(probeImg, .rotateRight) // clockwise: top-left goes to top-right, red top half becomes the right half
assert(rr.width == 50 && rr.height == 100 && col(rr, 47, 2) == "#0000FF" && col(rr, 40, 50) == "#FF0000" && col(rr, 10, 50) == "#FFFFFF", "rotate right")
let rl = transformed(probeImg, .rotateLeft) // counter-clockwise: top-left goes to bottom-left, red becomes the left half
assert(rl.width == 50 && rl.height == 100 && col(rl, 2, 97) == "#0000FF" && col(rl, 10, 50) == "#FF0000" && col(rl, 40, 50) == "#FFFFFF", "rotate left")
let fh = transformed(probeImg, .flipHorizontal)
assert(fh.width == 100 && col(fh, 97, 2) == "#0000FF" && col(fh, 50, 10) == "#FF0000", "flip horizontal")
let fv = transformed(probeImg, .flipVertical)
assert(col(fv, 2, 47) == "#0000FF" && col(fv, 50, 40) == "#FF0000" && col(fv, 50, 10) == "#FFFFFF", "flip vertical")
let half = transformed(probeImg, .scale(0.5))
assert(half.width == 50 && half.height == 25 && col(half, 25, 5) == "#FF0000", "scale \(half.width)x\(half.height)")
let framedImg = transformed(probeImg, .frame(.white))
assert(framedImg.width == 148 && framedImg.height == 98, "frame size \(framedImg.width)x\(framedImg.height)") // margin 24 px minimum
assert(pixel(framedImg, x: 1, y: 1)!.g >= 240 && col(framedImg, 74, 34) == "#FF0000" && col(framedImg, 74, 64) == "#FFFFFF", "frame content")
assert(col(framedImg, 24, 24) != "#0000FF" && col(framedImg, 28, 28) == "#0000FF", "frame: rounded corner, image inside")
assert(Set(Backdrop.allCases.map { ImageOp.frame($0).name }).count == Backdrop.allCases.count, "frame names")

// Clicking selects the top-most mark; empty space selects nothing.
let marks = [Mark(tool: .rect, points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 60)], color: .red, width: 4),
             Mark(tool: .arrow, points: [CGPoint(x: 50, y: 30), CGPoint(x: 150, y: 90)], color: .red, width: 4)]
assert(hit(marks, at: CGPoint(x: 60, y: 40), slop: 4) == 1, "top-most mark not picked")
assert(hit(marks, at: CGPoint(x: 15, y: 15), slop: 4) == 0, "lower mark not picked")
assert(hit(marks, at: CGPoint(x: 190, y: 5), slop: 4) == nil, "empty space picked a mark")

// OCR reads rendered text.
let textImg = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: Text("Hallo Welt 2026").font(.system(size: 48)).foregroundStyle(.black)
        .padding(30).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let found = await recognizeText(textImg)
assert(found.contains("Hallo") && found.contains("2026"), "OCR read: \(found)")

// OCR of a tall page (scroll screenshot): every line found once, in order.
let tallImg = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: VStack(alignment: .leading, spacing: 14) {
        ForEach(1...150, id: \.self) { Text(String(format: "Zeile %03d Testtext", $0)).font(.system(size: 15)) }
    }.foregroundStyle(.black).padding(20).frame(width: 500, alignment: .leading).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let tallText = await recognizeText(tallImg)
let nums = tallText.split(separator: "\n").compactMap { l in l.split(separator: " ").dropFirst().first.flatMap { Int($0) } }
assert(tallImg.height > 5000, "tall test image \(tallImg.height)")
let dupes = Dictionary(grouping: nums, by: { $0 }).filter { $1.count > 1 }.keys.sorted()
let dupeLines = tallText.split(separator: "\n").filter { l in dupes.contains { l.contains(String(format: "%03d", $0)) } }
assert(nums == Array(1...150), "tall OCR lines: \(nums.count), first gaps: \(Set(1...150).subtracting(nums).sorted().prefix(10)), duplicates: \(dupeLines)")

// Reading order: heading, left column, right column, footer, even when column lines sit side by side.
func ln(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> OCRLine { OCRLine(text: t, rect: CGRect(x: x, y: y, width: w, height: 20)) }
let w5 = " und noch mehr Worte"
let layout = [ln("R1" + w5, 320, 60, 250), ln("L1" + w5, 10, 60, 250), ln("Titel", 10, 10, 560), ln("R2" + w5, 320, 90, 250),
              ln("L2" + w5, 10, 90, 250), ln("L3" + w5, 10, 120, 200), ln("Fuss", 10, 170, 560), ln("Seite 2", 480, 120, 90)]
let layoutOrder = readingOrder(layout).map { String($0.text.prefix { $0 != " " }) }
assert(layoutOrder == ["Titel", "L1", "L2", "L3", "R1", "R2", "Seite", "Fuss"], "\(layoutOrder)")

// Tables: short aligned cells are read row by row, cells joined by tabs.
let table = [ln("Name", 10, 10, 60), ln("Alter", 200, 10, 50), ln("Stadt", 400, 10, 60),
             ln("Anna", 10, 40, 50), ln("34", 200, 41, 20), ln("Berlin", 400, 39, 60),
             ln("Ben", 10, 70, 40), ln("27", 200, 70, 20), ln("Hamburg", 400, 70, 80)]
assert(readingOrder(table.reversed()).map(\.text) == ["Name\tAlter\tStadt", "Anna\t34\tBerlin", "Ben\t27\tHamburg"],
       "\(readingOrder(table).map(\.text))")
let single = [ln("b", 10, 40, 300), ln("a", 10, 10, 300), ln("a2", 330, 12, 100)] // one column; a2 continues line a
assert(readingOrder(single).map(\.text) == ["a", "a2", "b"], "\(readingOrder(single).map(\.text))")

// OCR of a real two-column page.
let colsImg = MainActor.assumeIsolated { () -> CGImage? in
    let col = { (p: String) in VStack(alignment: .leading, spacing: 10) {
        ForEach(1...6, id: \.self) { Text("\(p) Zeile \($0) mit etwas mehr Text").font(.system(size: 16)) } }.frame(width: 300, alignment: .leading) }
    let ir = ImageRenderer(content: VStack(alignment: .leading, spacing: 20) {
        Text("Überschrift der Seite").font(.system(size: 26, weight: .bold))
        HStack(alignment: .top, spacing: 60) { col("Links"); col("Rechts") }
        Text("Fußzeile ganz unten über die volle Breite der Seite").font(.system(size: 18))
    }.foregroundStyle(.black).padding(30).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let colText = await recognizeText(colsImg)
let expectedCols = ["Überschrift der Seite"] + (1...6).map { "Links Zeile \($0) mit etwas mehr Text" } + (1...6).map { "Rechts Zeile \($0) mit etwas mehr Text" } + ["Fußzeile ganz unten über die volle Breite der Seite"]
assert(colText.split(separator: "\n").map(String.init) == expectedCols, "two-column OCR:\n\(colText)")

// Wrapped table cells: further lines join their cell; an empty cell stays an empty field.
let wrapped = [ln("Name", 10, 10, 60), ln("Notiz", 200, 10, 60), ln("Ort", 400, 10, 40),
               ln("Anna", 10, 50, 50), ln("kommt am", 200, 50, 90), ln("Berlin", 400, 50, 60),
               ln("Montag an", 200, 74, 100),
               ln("Ben", 10, 110, 40), ln("Hamburg", 400, 110, 80)]
assert(readingOrder(wrapped).map(\.text) == ["Name\tNotiz\tOrt", "Anna\tkommt am Montag an\tBerlin", "Ben\t\tHamburg"],
       "\(readingOrder(wrapped).map(\.text))")

// Dense table (rows 2 px apart) with empty cells: every row stays its own row.
let dense = [ln("Name", 10, 10, 60), ln("Notiz", 200, 10, 60), ln("Ort", 400, 10, 40),
             ln("Anna", 10, 32, 50), ln("ja", 200, 32, 20), ln("Berlin", 400, 32, 60),
             ln("Ben", 10, 54, 40), ln("Hamburg", 400, 54, 80),
             ln("Clara", 10, 76, 60), ln("nein", 200, 76, 45), ln("Köln", 400, 76, 50),
             ln("vielleicht", 200, 98, 60)]
assert(readingOrder(dense).map(\.text) == ["Name\tNotiz\tOrt", "Anna\tja\tBerlin", "Ben\t\tHamburg", "Clara\tnein\tKöln", "\tvielleicht\t"],
       "\(readingOrder(dense).map(\.text))")

// Finder window (line boxes measured on a real screenshot, names replaced): sidebar first, then the
// file list as a table, then the path bar; the sidebar's last item sits at the path bar's height.
func box(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> OCRLine { OCRLine(text: t, rect: CGRect(x: x, y: y, width: w, height: h)) }
let finder = [box("^ Änderungsdatum", 992, 118, 224, 29), box("Größe", 1386, 121, 76, 24), box("Name", 440, 122, 64, 20),
              box("Art", 1581, 125, 42, 17), box("Zuletzt benutzt", 88, 128, 193, 25), box("Heute, 15:49", 1032, 180, 162, 32),
              box("Datei.txt", 423, 181, 248, 25), box("46 Byte", 1470, 181, 98, 28), box("Reiner Text", 1587, 181, 142, 25),
              box("Geteilt", 91, 192, 84, 22), box("Favoriten", 32, 272, 104, 21), box("Programme", 85, 321, 151, 28),
              box("Schreibtisch", 88, 382, 156, 25), box("Dokumente", 88, 449, 145, 22), box("Downloads", 88, 509, 140, 27),
              box("Ordner", 88, 574, 92, 25), box("Orte", 30, 655, 53, 22), box("iCloud Drive", 88, 703, 153, 25),
              box("Laufwerk", 88, 767, 156, 25), box("Benutzer", 91, 831, 154, 27),
              box("claude ›", 853, 889, 140, 24), box("scratch ›", 1344, 889, 140, 24), box("Macintosh HD ›", 387, 890, 170, 20),
              box("1234 ›", 1113, 890, 184, 22), box("private ›", 580, 893, 120, 22), box("win", 1523, 893, 45, 22),
              box("tmp ›", 741, 894, 65, 19), box("Macintosh HD", 91, 895, 173, 26)]
assert(readingOrder(finder).map(\.text) == ["Zuletzt benutzt", "Geteilt", "Favoriten", "Programme", "Schreibtisch", "Dokumente",
    "Downloads", "Ordner", "Orte", "iCloud Drive", "Laufwerk", "Benutzer", "Macintosh HD",
    "Name\t^ Änderungsdatum\tGröße\tArt", "Datei.txt\tHeute, 15:49\t46 Byte\tReiner Text",
    "Macintosh HD ›", "private ›", "tmp ›", "claude ›", "1234 ›", "scratch ›", "win"], "Finder: \(readingOrder(finder).map(\.text))")

// OCR of a real table.
let tableImg = MainActor.assumeIsolated { () -> CGImage? in
    let rows = [["Name", "Alter", "Stadt"], ["Anna", "34", "Berlin"], ["Ben", "27", "Hamburg"], ["Clara", "41", "Köln"]]
    let ir = ImageRenderer(content: HStack(alignment: .top, spacing: 70) {
        ForEach(0..<3, id: \.self) { c in VStack(alignment: .leading, spacing: 12) { ForEach(rows, id: \.self) { Text($0[c]) } } }
    }.font(.system(size: 20)).foregroundStyle(.black).padding(30).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let tableText = await recognizeText(tableImg)
assert(tableText == "Name\tAlter\tStadt\nAnna\t34\tBerlin\nBen\t27\tHamburg\nClara\t41\tKöln", "table OCR:\n\(tableText)")

// OCR of a dense table with an empty cell.
let denseImg = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: Grid(alignment: .leading, horizontalSpacing: 60, verticalSpacing: 1) {
        GridRow { Text("Name"); Text("Notiz"); Text("Ort") }
        GridRow { Text("Anna"); Text("erledigt"); Text("Berlin") }
        GridRow { Text("Ben"); Text(""); Text("Hamburg") }
        GridRow { Text("Clara"); Text("nein"); Text("Köln") }
    }.font(.system(size: 20)).foregroundStyle(.black).padding(30).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let denseText = await recognizeText(denseImg)
assert(denseText == "Name\tNotiz\tOrt\nAnna\terledigt\tBerlin\nBen\t\tHamburg\nClara\tnein\tKöln", "dense table OCR:\n\(denseText)")

// OCR of a table with a wrapped cell.
let wrapImg = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: Grid(alignment: .topLeading, horizontalSpacing: 60, verticalSpacing: 24) {
        GridRow { Text("Name"); Text("Notiz"); Text("Ort") }
        GridRow { Text("Anna"); Text("Kommt am Montag mit dem Zug an").fixedSize(horizontal: false, vertical: true).frame(width: 150, alignment: .leading); Text("Berlin") }
        GridRow { Text("Ben"); Text("Keine"); Text("Hamburg") }
    }.font(.system(size: 20)).foregroundStyle(.black).padding(30).background(.white))
    ir.scale = 2
    return ir.cgImage
}!
let wrapText = await recognizeText(wrapImg)
assert(wrapText == "Name\tNotiz\tOrt\nAnna\tKommt am Montag mit dem Zug an\tBerlin\nBen\tKeine\tHamburg", "wrapped table OCR:\n\(wrapText)")

// Real Safari window screenshot (test/fixtures/safari-tabellen.html): heading, two text columns, a bordered table
// with a wrapped and an empty cell, a dense table with empty cells. As a window capture, its toolbar is left out.
// git keeps no xattrs, so the window tag macOS wrote on the capture is set again on a temporary copy.
let fixtureSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/safari-tabellen.png")
let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("safari-tabellen-\(UUID().uuidString).png")
try! FileManager.default.copyItem(at: fixtureSource, to: fixture)
defer { try? FileManager.default.removeItem(at: fixture) }
let windowTag = try! PropertyListSerialization.data(fromPropertyList: "window", format: .binary, options: 0)
_ = windowTag.withUnsafeBytes { setxattr(fixture.path, "com.apple.metadata:kMDItemScreenCaptureType", $0.baseAddress, windowTag.count, 0, 0) }
assert(isWindowCapture(fixture), "fixture copy has its window tag")
let bar = toolbarHeight(loadImage(fixture)!)
assert((95...115).contains(bar), "Safari toolbar ends at about 104 px, found \(bar)") // 52 pt at 2 px/pt
// Separate tab bar below the toolbar (Safari): tab titles are chrome too, the bar ends at the second hairline.
let tabbed = MainActor.assumeIsolated { () -> CGImage? in
    let ir = ImageRenderer(content: VStack(spacing: 0) {
        Color(white: 0.93).frame(height: 52); Color(white: 0.78).frame(height: 1)
        Text("Tab Eins    Tab Zwei").font(.system(size: 13)).frame(maxWidth: .infinity, maxHeight: .infinity).frame(height: 30).background(Color(white: 0.87))
        Color(white: 0.78).frame(height: 1)
        Text("Seiteninhalt").font(.system(size: 20)).padding(30).frame(maxWidth: .infinity, minHeight: 500, alignment: .topLeading).background(.white)
    }.foregroundStyle(.black).frame(width: 600))
    ir.scale = 2
    return ir.cgImage
}!
let tabEdge = toolbarHeight(tabbed)
assert((164...170).contains(tabEdge), "tab bar ends at about 166 px, found \(tabEdge)") // (52+1+30) pt at 2 px/pt
let fixtureScale = windowScale(fixture, imageWidth: loadImage(fixture)!.width)!
assert(fixtureScale == 2, "window scale \(fixtureScale)") // Retina
let safariText = await recognizeText(loadImage(fixture)!, windowScale: fixtureScale)
// No toolbar edge: the top 52 pt are dropped; the text 58 pt down stays.
let noEdge = await recognizeText(textImg, windowScale: 2)
assert(noEdge.contains("Hallo"), "fallback band too tall: \(noEdge)")
let body = safariText.split(separator: "\n").map(String.init)
assert(toolbarHeight(textImg) == 0, "plain image has no toolbar")
let expectedBody = [
    "Quartalsbericht Werkstatt",
    "Im ersten Quartal haben wir die neue Fräse aufgebaut und die",
    "Abläufe in der Werkstatt deutlich vereinfacht. Die Wartezeiten",
    "für Aufträge sind dadurch spürbar gesunken.",
    "Für das zweite Quartal planen wir eine bessere Lagerhaltung,",
    "damit Material schneller gefunden wird. Außerdem sollen alle",
    "Maschinen ein festes Prüfintervall bekommen.",
    "Maschine\tHinweis\tStatus",
    "Fräse\tSpindel wurde im März ausgetauscht und neu kalibriert\tläuft",
    "Drehbank\t\tWartung",
    "Bandsäge\tSägeband bestellt\tsteht",
    "Artikel\tMenge\tLager",
    "Schrauben M6\t250\tRegal A",
    "Muttern M6\t\tRegal A",
    "Unterlegscheiben\t400\tRegal B",
    "Dübel\t120\t",
]
if ProcessInfo.processInfo.environment["CI"] == nil {
    assert(body == expectedBody, "real screenshot OCR:\n\(safariText)")
} else {
    // GitHub's macOS VM (no Neural Engine) reads this screenshot's table headers differently, so CI checks the essentials:
    // the prose whole and in order with the toolbar left out, and every table row label in its order.
    assert(Array(body.prefix(7)) == Array(expectedBody.prefix(7)), "real screenshot OCR (CI):\n\(safariText)")
    let labels = ["Fräse", "Drehbank", "Bandsäge", "Schrauben M6", "Muttern M6", "Unterlegscheiben", "Dübel"]
    let found = labels.compactMap { l in body.firstIndex { $0.hasPrefix(l) } }
    assert(found.count == labels.count && found == found.sorted(), "real screenshot OCR rows (CI):\n\(safariText)")
}

// QR codes: content read, duplicates dropped, top one first; none in a plain text image.
func qr(_ text: String) -> CIImage {
    CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8)])!.outputImage!
        .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
}
let qrA = qr("https://example.com/a"), qrB = qr("Hallo QR")
let qrCanvas = qrA.transformed(by: CGAffineTransform(translationX: 40, y: 500))
    .composited(over: qrB.transformed(by: CGAffineTransform(translationX: 40, y: 40)))
    .composited(over: qrA.transformed(by: CGAffineTransform(translationX: 400, y: 500)))
    .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 800, height: 800)))
let qrImg = CIContext().createCGImage(qrCanvas, from: qrCanvas.extent)!
let codes = await recognizeCodes(qrImg)
assert(codes == ["https://example.com/a", "Hallo QR"], "QR codes: \(codes)")
let noCodes = await recognizeCodes(textImg)
assert(noCodes.isEmpty, "QR found in plain text: \(noCodes)")

// Sorting and day groups (now = Thursday 2026-12-10 12:00).
let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
func day(_ d: Int, _ m: Int = 12) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: m, day: d, hour: 10))! }
func shot(_ n: String, _ d: Date, _ size: Int) -> Shot { Shot(url: URL(fileURLWithPath: "/x/\(n).png"), created: d, modified: d, size: size) }
let all = [shot("b10", day(10), 30), shot("a9", day(9), 10), shot("Bild 2", day(8), 20), shot("Bild 10", day(20, 11), 40)]
assert(sortShots(all, by: .date, ascending: false).map(\.url.lastPathComponent) == ["b10.png", "a9.png", "Bild 2.png", "Bild 10.png"])
assert(sortShots(all, by: .size, ascending: true).map(\.size) == [10, 20, 30, 40])
let byName = sortShots(all, by: .name, ascending: true).map(\.url.lastPathComponent)
assert(byName.firstIndex(of: "Bild 2.png")! < byName.firstIndex(of: "Bild 10.png")!, "natural number order")
let groups = groupShots(sortShots(all, by: .date, ascending: false), oldestFirst: false, now: now)
assert(groups.map(\.title) == ["Heute", "Gestern", "Diese Woche", day(20, 11).formatted(.dateTime.month(.wide).year())], "\(groups.map(\.title))")
let groupsAsc = groupShots(sortShots(all, by: .size, ascending: true), oldestFirst: true, now: now)
assert(groupsAsc.first?.title != "Heute" && groupsAsc.last?.title == "Heute", "oldest group first")

// Stitching: frames cut from a tall pseudo-random page must rebuild the page exactly.
var seed: UInt64 = 42
func rnd() -> UInt8 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 56) }
let pageW = 64, pageH = 1000, frameH = 200
var page = [UInt8](repeating: 0, count: pageW * pageH * 4)
for y in 0..<pageH { let v = rnd(); for x in 0..<pageW { let i = (y * pageW + x) * 4; let c = x < 32 ? v : rnd(); page[i] = c; page[i+1] = c; page[i+2] = c; page[i+3] = 255 } }
func frame(_ top: Int) -> CGImage {
    var bytes = Array(page[(top * pageW * 4)..<((top + frameH) * pageW * 4)])
    let ctx = CGContext(data: &bytes, width: pageW, height: frameH, bitsPerComponent: 8, bytesPerRow: pageW * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}
var st = Stitcher()
for top in [0, 37, 37, 90, 600, 150] { _ = st.add(frame(top)) } // 37 twice = no scroll, 600 = jumped too far
assert(st.height == 150 + frameH && st.lost == 1, "height \(st.height) lost \(st.lost)")
let stitched = st.image()!
let outCtx = CGContext(data: nil, width: pageW, height: stitched.height, bitsPerComponent: 8, bytesPerRow: pageW * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
outCtx.draw(stitched, in: CGRect(x: 0, y: 0, width: pageW, height: stitched.height))
let got = outCtx.data!.assumingMemoryBound(to: UInt8.self)
var mismatches = 0
for i in 0..<(stitched.height * pageW * 4) where abs(Int(got[i]) - Int(page[i])) > 2 { mismatches += 1 }
assert(mismatches == 0, "stitched image differs in \(mismatches) bytes")

// Cleanup picks only old, real screenshots.
let oldShot = shot("alt", day(1, 11), 1), oldOther = shot("foto", day(1, 11), 1), fresh = shot("neu", day(9), 1)
let expired = expiredShots([oldShot, oldOther, fresh], days: 7, now: now) { $0.lastPathComponent != "foto.png" }
assert(expired.map(\.url.lastPathComponent) == ["alt.png"], "\(expired)")
assert(expiredShots([oldShot], days: 0, now: now) { _ in true }.isEmpty, "0 days = off")
var oldFavorite = oldShot
oldFavorite.favorite = true
assert(expiredShots([oldFavorite], days: 7, now: now) { _ in true }.isEmpty, "cleanup took a favourite")

// Lens: inside the circle a pixel at distance d from the centre shows what was at d / 2.
let gw = 200, gh = 100
let grad = CGContext(data: nil, width: gw, height: gh, bitsPerComponent: 8, bytesPerRow: gw * 4,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
for x in 0..<gw { grad.setFillColor(CGColor(red: CGFloat(x) / 199, green: 0, blue: 0, alpha: 1)); grad.fill(CGRect(x: x, y: 0, width: 1, height: gh)) }
let gradImg = grad.makeImage()!
let lensImg = magnified(gradImg, center: CGPoint(x: 100, y: 50), radius: 40)
func red(_ i: CGImage, _ x: Int, _ y: Int) -> Int {
    let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
    return Int(c.data!.assumingMemoryBound(to: UInt8.self)[(y * i.width + x) * 4])
}
assert(abs(red(lensImg, 120, 50) - red(gradImg, 110, 50)) <= 3, "lens should show x=110 at x=120")
assert(red(lensImg, 180, 50) == red(gradImg, 180, 50), "outside the lens unchanged")

// Update check: commits on main beyond the built one (compare API answer).
func compare(_ json: String) -> Int? { commitsBehind(compareJSON: Data(json.utf8)) }
assert(compare(#"{"status":"ahead","ahead_by":3,"behind_by":0}"#) == 3, "main is 3 commits newer")
assert(compare(#"{"status":"diverged","ahead_by":2,"behind_by":1}"#) == 2, "main has 2 commits the build lacks")
assert(compare(#"{"status":"identical","ahead_by":0,"behind_by":0}"#) == 0, "up to date")
assert(compare(#"{"status":"behind","ahead_by":0,"behind_by":4}"#) == 0, "local build newer than main")
assert(compare(#"{"message":"Not Found"}"#) == nil, "unreadable answer")
let changesJSON = #"""
{"status":"ahead","ahead_by":3,"commits":[
 {"commit":{"message":"docs: README neu\n\nLängere Beschreibung"}},
 {"commit":{"message":"Merge pull request #12 from Dub76/docs/readme\n\ndocs: README neu"}},
 {"commit":{"message":"feat: Update-Mitteilung"}}]}
"""#
assert(newChanges(compareJSON: Data(changesJSON.utf8)) == ["feat: Update-Mitteilung", "docs: README neu"],
       "newest first, merge commit as its PR title, repeated line once")
assert(newChanges(compareJSON: Data(#"{"message":"Not Found"}"#.utf8)).isEmpty, "unreadable answer")

// Settings move once from the old bundle identifier, never over existing ones.
let oldID = "test.screenshots.old.\(UUID().uuidString)", newID = "test.screenshots.new.\(UUID().uuidString)"
let ud = UserDefaults.standard
assert(!adoptDefaults(from: oldID, into: newID), "nothing to adopt")
ud.setPersistentDomain(["hotkeyLabel": "⌘⇧2", "cleanupDays": 30], forName: oldID)
assert(adoptDefaults(from: oldID, into: newID), "adopts old settings")
assert(ud.persistentDomain(forName: newID)?["hotkeyLabel"] as? String == "⌘⇧2", "copied value")
ud.setPersistentDomain(["hotkeyLabel": "⌥⇧4"], forName: newID)
assert(!adoptDefaults(from: oldID, into: newID), "keeps newer settings")
assert(ud.persistentDomain(forName: newID)?["hotkeyLabel"] as? String == "⌥⇧4", "not overwritten")
assert(!adoptDefaults(from: oldID, into: oldID), "same identifier")

// Branch guard before an update: switch back to main only from a clean named branch.
assert(cloneState(head: "main\n", status: "") == .onMain, "on main")
assert(cloneState(head: "main\n", status: " M store.swift\n") == .onMain, "on main: pull decides")
assert(cloneState(head: "claude/test\n", status: "") == .branch("claude/test"), "clean test branch")
assert(cloneState(head: "claude/test\n", status: " M store.swift\n") == .dirty("claude/test"), "changes stay")
assert(cloneState(head: "HEAD\n", status: "") == .detached, "detached HEAD")
ud.removePersistentDomain(forName: oldID); ud.removePersistentDomain(forName: newID)
assert(changeList(["a", "b", "c"], limit: 2) == "• a\n• b\n… und 1 weitere", "list capped at the limit")

// Arrow keys in the gallery: sections of 5 and 2 cells, 3 columns
//  0 1 2      section 0
//  3 4
//  5 6        section 1
let gc = [5, 2]
assert(gridMove(gc, from: 0, .left, columns: 3) == nil && gridMove(gc, from: 6, .right, columns: 3) == nil, "edges")
assert(gridMove(gc, from: 4, .right, columns: 3) == 5, "right crosses into next section")
assert(gridMove(gc, from: 1, .down, columns: 3) == 4 && gridMove(gc, from: 2, .down, columns: 3) == 4, "down to shorter row")
assert(gridMove(gc, from: 4, .down, columns: 3) == 6 && gridMove(gc, from: 3, .down, columns: 3) == 5, "down into next section")
assert(gridMove(gc, from: 6, .up, columns: 3) == 4 && gridMove(gc, from: 5, .up, columns: 3) == 3, "up into last row of previous section")
assert(gridMove(gc, from: 4, .up, columns: 3) == 1 && gridMove(gc, from: 1, .up, columns: 3) == nil, "up inside section, top edge")
assert(gridMove(gc, from: 6, .down, columns: 3) == nil && gridMove([3], from: 1, .down, columns: 1) == 2, "bottom edge, one column")
// Pinned pictures: own size, shrunk to the limit with the aspect ratio kept
assert(pinSize(CGSize(width: 400, height: 300), fitting: CGSize(width: 800, height: 600)) == CGSize(width: 400, height: 300), "fits as is")
assert(pinSize(CGSize(width: 1600, height: 400), fitting: CGSize(width: 800, height: 600)) == CGSize(width: 800, height: 200), "too wide")
assert(pinSize(CGSize(width: 300, height: 3000), fitting: CGSize(width: 800, height: 600)) == CGSize(width: 60, height: 600), "scroll shot")
assert(pinSize(.zero, fitting: CGSize(width: 800, height: 600)).width > 0, "empty image")
// Screen videos: file types, duration labels, GIF frame size and the GIF writer
assert(isVideo(URL(fileURLWithPath: "/x/Bildschirmvideo.MOV")) && !isVideo(URL(fileURLWithPath: "/x/a.png")), "video by extension")
assert(durationLabel(7.4) == "0:07" && durationLabel(750) == "12:30" && durationLabel(3903) == "1:05:03" && durationLabel(-1) == "0:00", "duration labels")
assert(gifSize(CGSize(width: 1600, height: 900)) == CGSize(width: 800, height: 450) && gifSize(CGSize(width: 400, height: 300)) == CGSize(width: 400, height: 300), "gif size")
let gifURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).gif")
let gifW = GIFWriter(url: gifURL, frames: 3, delay: 0.1)!
for _ in 0..<3 { gifW.add(img) }
assert(gifW.finish(), "gif written")
let gifSrc = CGImageSourceCreateWithURL(gifURL as CFURL, nil)!
let gifProps = CGImageSourceCopyPropertiesAtIndex(gifSrc, 1, nil) as! [CFString: Any]
let gifDelay = (gifProps[kCGImagePropertyGIFDictionary] as! [CFString: Any])[kCGImagePropertyGIFDelayTime] as! Double
assert(CGImageSourceGetCount(gifSrc) == 3 && abs(gifDelay - 0.1) < 0.01, "gif frames and delay")
try? FileManager.default.removeItem(at: gifURL)
assert(GIFWriter(url: gifURL, frames: 0, delay: 0.1) == nil, "no empty gif")
// Gallery filter: kind from the capture tags, favourites
assert(shotKind(name: "a.mov", video: true, capture: true, captureType: nil) == .video, "video")
assert(shotKind(name: "a bearbeitet.png", video: false, capture: false, captureType: nil) == .edited, "edited copy")
assert(shotKind(name: "a.png", video: false, capture: true, captureType: "window") == .window, "window")
assert(shotKind(name: "a.png", video: false, capture: true, captureType: "display") == .display, "display")
assert(shotKind(name: "a.png", video: false, capture: true, captureType: "selection") == .selection, "selection")
assert(shotKind(name: "x.png", video: false, capture: true, captureType: "scroll") == .scroll, "scroll by tag")
assert(shotKind(name: "Scroll-Screenshot 2026-12-01.png", video: false, capture: true, captureType: nil) == .scroll, "older scroll by name")
var kinds = all
kinds[0].kind = .window; kinds[0].favorite = true; kinds[1].kind = .window
assert(filterShots(kinds, kind: nil, favoritesOnly: false).count == 4, "no filter")
assert(filterShots(kinds, kind: .window, favoritesOnly: false).map(\.url.lastPathComponent) == ["b10.png", "a9.png"], "by kind")
assert(filterShots(kinds, kind: nil, favoritesOnly: true).map(\.url.lastPathComponent) == ["b10.png"], "favourites")
assert(filterShots(kinds, kind: .edited, favoritesOnly: true).isEmpty, "kind and favourites")

// Editable marks: JSON round trip, and the hidden file next to a saved picture
let markIn = [Mark(tool: .arrow, points: [CGPoint(x: 1, y: 2), CGPoint(x: 30, y: 40)], color: Color(.sRGB, red: 1, green: 0.5, blue: 0, opacity: 1), width: 4),
              Mark(tool: .text, points: [CGPoint(x: 5, y: 6)], color: .blue, width: 3, text: "Hallo")]
let markOut = try! JSONDecoder().decode([Mark].self, from: JSONEncoder().encode(markIn))
assert(markOut.map(\.tool) == [.arrow, .text] && markOut.map(\.points) == markIn.map(\.points) && markOut[1].text == "Hallo" && markOut[0].width == 4, "marks round trip")
let orange = NSColor(markOut[0].color).usingColorSpace(.sRGB)!
assert(abs(orange.redComponent - 1) < 0.01 && abs(orange.greenComponent - 0.5) < 0.01 && orange.blueComponent < 0.01, "colour round trip")
assert((try? JSONDecoder().decode(Mark.self, from: Data(#"{"tool":"pen","points":[],"color":[1,0,0,1],"width":2,"text":""}"#.utf8))) == nil, "mark without points refused")
let markDir = FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: markDir, withIntermediateDirectories: true)
let saved = markDir.appendingPathComponent("Bild bearbeitet.png")
assert(marksURL(saved).lastPathComponent == ".Bild bearbeitet.png.marks.json", "hidden marks file")
func writePNG(_ i: CGImage, _ u: URL) { let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!; CGImageDestinationAddImage(d, i, nil); assert(CGImageDestinationFinalize(d)) }
writePNG(img, saved)
assert(loadMarks(for: saved) == nil, "no marks file")
saveMarks(markIn, base: img, for: saved)
let reopened = loadMarks(for: saved)
assert(reopened?.marks.count == 2 && reopened?.base.width == img.width && pixel(reopened!.base, x: 1, y: 0)?.r == pixel(img, x: 1, y: 0)?.r && pixel(reopened!.base, x: 0, y: 0)?.r == pixel(img, x: 0, y: 0)?.r, "marks and base back")
try! FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: saved.path)
assert(loadMarks(for: saved) == nil, "picture changed after its marks: opens as it is")
saveMarks([], base: img, for: saved)
assert(!FileManager.default.fileExists(atPath: marksURL(saved).path), "no marks: no file")
// Resolution survives saving, so a Retina picture keeps its size in points.
let retina = markDir.appendingPathComponent("retina.png"), plain = markDir.appendingPathComponent("plain.png")
assert(writeImage(img, to: retina, dpi: 144) && abs(imageDPI(retina)! - 144) < 0.1, "dpi lost")
assert(abs(NSImage(contentsOf: retina)!.size.width - 100) < 0.1, "200 px at 144 dpi are 100 pt")
assert(writeImage(img, to: plain, dpi: nil) && imageDPI(plain) == nil, "dpi made up")
// The frame tag, which keeps "Rahmen beim Kopieren" from adding a second frame, follows a renamed or copied file.
assert(!isFramed(plain), "framed without a tag")
setFramed(plain, true)
let plainCopy = markDir.appendingPathComponent("copy.png")
try! FileManager.default.copyItem(at: plain, to: plainCopy)
assert(isFramed(plain) && isFramed(plainCopy), "frame tag lost")
setFramed(plain, false)
assert(!isFramed(plain), "frame tag not removed")
try? FileManager.default.removeItem(at: markDir)

// Redacting bakes only the marks it touches (and those below them); covered text must not stay in the marks file.
func mark(_ t: Tool, _ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat, text: String = "") -> Mark {
    Mark(tool: t, points: [CGPoint(x: x, y: y), CGPoint(x: x2, y: y2)], color: .red, width: 4, text: text)
}
let secretArea = CGRect(x: 100, y: 100, width: 100, height: 50)
let far = mark(.arrow, 400, 400, 500, 450), secret = mark(.text, 120, 110, 120, 110, text: "Geheim")
let below = mark(.rect, 160, 120, 300, 300), belowThat = mark(.line, 290, 290, 350, 330)
let spot = mark(.spotlight, 600, 600, 700, 700)
var split = splitMarks([far, belowThat, below, secret, spot]) { $0.intersects(secretArea) }
assert(split.kept.map(\.tool) == [.arrow], "kept \(split.kept.map(\.tool))")
assert(split.baked.map(\.tool) == [.line, .rect, .text, .spotlight], "baked \(split.baked.map(\.tool))")
split = splitMarks([far, spot]) { $0.intersects(secretArea) }
assert(split.baked.isEmpty && split.kept.count == 2, "nothing touched: all stay editable")
// wide letters reach further than the estimate in bounds(); an arrow head and the highlighter are wider than the line
let wide = mark(.text, 0, 110, 0, 110, text: "WWWWWWWW")
assert(extent(wide).maxX >= ("WWWWWWWW" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .semibold)]).width, "text extent too small")
assert(extent(mark(.highlight, 0, 50, 100, 50)).maxY >= 60, "highlighter extent too small")
print("OK")
