import CoreGraphics
import Foundation

/// Joins frames of a scrolled area into one tall image.
/// Each new frame is matched against the last accepted one; only its newly scrolled-in rows are kept.
struct Stitcher {
    private(set) var pieces: [CGImage] = [] // first frame whole, then strips of new rows
    private(set) var height = 0
    private(set) var lost = 0               // frames that matched nothing (scrolled too far between frames)
    private var last: [[Float]]?
    let maxHeight = 30_000                  // keeps the final bitmap within CGContext limits

    /// Returns true if the frame added content. `expected`: rows the content should have moved
    /// (auto-scroll knows it); the match is then searched near it, which avoids one-line-off matches on repetitive text.
    mutating func add(_ frame: CGImage, expected: Int? = nil) -> Bool {
        guard height < maxHeight else { return false }
        let sig = rowSignatures(frame)
        guard let prev = last else {
            pieces = [frame]; height = frame.height; last = sig
            return true
        }
        // Up to 1.5x the requested scroll; smaller is allowed because the last scroll stops at the end of the page.
        let range = expected.map { e in 1...max(1, e * 3 / 2) }
        guard let dy = scrollOffset(prev, sig, near: range) else { lost += 1; return false }
        guard dy > 0, let strip = frame.cropping(to: CGRect(x: 0, y: frame.height - dy, width: frame.width, height: dy)) else {
            return false // not scrolled
        }
        pieces.append(strip)
        height += dy
        last = sig
        return true
    }

    func image() -> CGImage? {
        guard let first = pieces.first else { return nil }
        let w = first.width
        guard let ctx = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var top = 0
        for p in pieces { // CGContext is bottom-left, pieces run top to bottom
            ctx.draw(p, in: CGRect(x: 0, y: height - top - p.height, width: w, height: p.height))
            top += p.height
        }
        return ctx.makeImage()
    }
}

let signatureBands = 128 // fine enough (~9 px on Retina) to tell "Zeile 063" from "Zeile 064"

/// Per row: mean gray value (0...255) in `signatureBands` vertical bands.
func rowSignatures(_ img: CGImage) -> [[Float]] {
    let w = img.width, h = img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let _ = ctx.data else { return [] }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var rows = [[Float]](repeating: [Float](repeating: 0, count: signatureBands), count: h)
    for y in 0..<h { // memory row 0 is the top row
        let row = px + y * ctx.bytesPerRow
        for b in 0..<signatureBands {
            // spread bands over the width; on images narrower than the band count, bands repeat columns
            let start = min(w - 1, b * w / signatureBands), end = max(start + 1, min(w, (b + 1) * w / signatureBands))
            var sum = 0
            for x in start..<end { sum += Int(row[x]) }
            rows[y][b] = Float(sum) / Float(max(1, end - start))
        }
    }
    return rows
}

/// How many rows the content moved up from `a` to `b` (0 = not scrolled); nil if no offset matches well.
/// `near`: only consider these offsets (plus 0, "not scrolled").
func scrollOffset(_ a: [[Float]], _ b: [[Float]], near: ClosedRange<Int>? = nil, maxError: Float = 6) -> Int? {
    let h = min(a.count, b.count)
    let minOverlap = max(16, h / 8)
    guard h > minOverlap else { return nil }
    let full = 0...(h - minOverlap)
    let candidates = near.map { [0] + Array($0.clamped(to: full)) } ?? Array(full)
    var best = (dy: 0, err: Float.infinity)
    for dy in candidates {
        let n = min(h - dy, 300) // compare the top of b with the matching rows of a
        var err: Float = 0, count = 0
        for r in 0..<n {
            let ra = a[dy + r], rb = b[r]
            for k in 0..<signatureBands { err += abs(ra[k] - rb[k]) }
            count += signatureBands
        }
        err /= Float(count)
        if err < best.err { best = (dy, err) } // strict: on ties the smaller offset wins
        if err == 0 { break }
    }
    return best.err <= maxError ? best.dy : nil
}

/// True if two frames show the same content (a blinking caret or similar tiny change is ignored).
func sameContent(_ a: CGImage, _ b: CGImage) -> Bool {
    let sa = rowSignatures(a), sb = rowSignatures(b)
    guard sa.count == sb.count, !sa.isEmpty else { return false }
    var err: Float = 0
    for (ra, rb) in zip(sa, sb) { for k in 0..<signatureBands { err += abs(ra[k] - rb[k]) } }
    return err / Float(sa.count * signatureBands) < 0.5
}
