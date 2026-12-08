import Foundation

struct Shot: Identifiable, Hashable {
    let url: URL
    let created: Date
    let modified: Date
    var size = 0 // bytes
    var id: URL { url }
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

/// Screenshots older than `days` (0 = never). Only files `isScreenshot` accepts, so other images
/// and edited copies in the folder are never touched.
func expiredShots(_ shots: [Shot], days: Int, now: Date = .now, isScreenshot: (URL) -> Bool) -> [Shot] {
    guard days > 0 else { return [] }
    let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
    return shots.filter { $0.created < cutoff && isScreenshot($0.url) }
}
