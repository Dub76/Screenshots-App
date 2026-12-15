import Foundation

struct Shot: Identifiable, Hashable {
    let url: URL
    let created: Date
    let modified: Date
    var size = 0 // bytes
    var kind = ShotKind.edited
    var favorite = false // Finder tag `favoriteTag`
    var id: URL { url }
}

/// Finder tag that marks a favourite.
let favoriteTag = "Favorit"

/// How a file in the gallery came about, for the filter.
enum ShotKind: String, CaseIterable, Identifiable {
    case selection = "Bereich", window = "Fenster", display = "Bildschirm", scroll = "Scroll-Screenshot", video = "Video", edited = "Bearbeitet"
    var id: Self { self }
}

/// The kind from the file's screencapture tags (`captureType`: "selection", "window", "display", or "scroll" from this app).
/// A picture without the screenshot tag is an edited copy (or another image). Scroll screenshots saved
/// before they got their type tag are known by their name.
func shotKind(name: String, video: Bool, capture: Bool, captureType: String?) -> ShotKind {
    if video { return .video }
    guard capture else { return .edited }
    switch captureType {
    case "window"?: return .window
    case "display"?: return .display
    case "scroll"?: return .scroll
    case nil where name.hasPrefix("Scroll-Screenshot"): return .scroll
    default: return .selection
    }
}

/// Shots of one kind (nil = all), optionally only favourites.
func filterShots(_ shots: [Shot], kind: ShotKind?, favoritesOnly: Bool) -> [Shot] {
    shots.filter { (kind == nil || $0.kind == kind) && (!favoritesOnly || $0.favorite) }
}

enum SortKey: String, CaseIterable, Identifiable {
    case date = "Datum", name = "Name", size = "Größe"
    var id: Self { self }
}

func sortShots(_ shots: [Shot], by key: SortKey, ascending: Bool) -> [Shot] {
    func less(_ a: Shot, _ b: Shot) -> Bool {
        switch key {
        case .date: a.created < b.created
        case .name: a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        case .size: a.size < b.size
        }
    }
    return shots.sorted { ascending ? less($0, $1) : less($1, $0) }
}

/// "Heute", "Gestern", "Diese Woche", else the month ("November 2026").
func dayGroup(_ d: Date, now: Date = .now, calendar cal: Calendar = .current) -> String {
    if cal.isDate(d, inSameDayAs: now) { return "Heute" }
    if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return "Gestern" }
    if cal.isDate(d, equalTo: now, toGranularity: .weekOfYear) { return "Diese Woche" }
    return d.formatted(.dateTime.month(.wide).year())
}

/// Groups already-sorted shots by day, keeping their order inside each group.
/// Groups run newest first, or oldest first when sorting by date ascending.
func groupShots(_ sorted: [Shot], oldestFirst: Bool, now: Date = .now) -> [(title: String, shots: [Shot])] {
    var groups: [(title: String, shots: [Shot])] = []
    var index: [String: Int] = [:]
    for s in sorted {
        let t = dayGroup(s.created, now: now)
        if let i = index[t] { groups[i].shots.append(s) } else { index[t] = groups.count; groups.append((t, [s])) }
    }
    func newest(_ g: (title: String, shots: [Shot])) -> Date { g.shots.map(\.created).max() ?? .distantPast }
    return groups.sorted { oldestFirst ? newest($0) < newest($1) : newest($0) > newest($1) }
}

enum GridMove { case left, right, up, down }

/// Index in the flat list of all cells after an arrow key, nil at an edge. `counts` are the cells per section;
/// each section starts a new row of `columns` cells. Up/down keep the column and land on the last cell of a shorter row.
func gridMove(_ counts: [Int], from i: Int, _ dir: GridMove, columns: Int) -> Int? {
    let cols = max(1, columns), total = counts.reduce(0, +)
    guard (0..<total).contains(i) else { return nil }
    var s = 0, start = 0
    while i >= start + counts[s] { start += counts[s]; s += 1 }
    let k = i - start, c = counts[s], col = k % cols
    switch dir {
    case .left: return i > 0 ? i - 1 : nil
    case .right: return i < total - 1 ? i + 1 : nil
    case .up:
        if k >= cols { return i - cols }
        guard let p = counts[..<s].lastIndex(where: { $0 > 0 }) else { return nil }
        let pc = counts[p], pStart = counts[..<p].reduce(0, +)
        return pStart + min((pc - 1) / cols * cols + col, pc - 1)
    case .down:
        if k + cols < c { return i + cols }
        if k / cols < (c - 1) / cols { return start + c - 1 } // a shorter last row below
        guard let n = counts.indices.first(where: { $0 > s && counts[$0] > 0 }) else { return nil }
        return counts[..<n].reduce(0, +) + min(col, counts[n] - 1)
    }
}

/// Screenshots older than `days` (0 = never). Only files `isScreenshot` accepts, so other images
/// and edited copies in the folder are never touched; favourites stay too.
func expiredShots(_ shots: [Shot], days: Int, now: Date = .now, isScreenshot: (URL) -> Bool) -> [Shot] {
    guard days > 0 else { return [] }
    let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
    return shots.filter { $0.created < cutoff && !$0.favorite && isScreenshot($0.url) }
}
