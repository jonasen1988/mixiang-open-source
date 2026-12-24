import Foundation

/// A projection of the fields needed to draw the widget. It never opens the vault.
struct ExpiryItem {
    enum Kind: String, Decodable {
        case account, asset

        var label: String { self == .account ? "账户" : "资产" }
    }

    let kind: Kind
    let title: String
    let platform: String
    let due: Date
    let boundary: Date
    let dayOnly: Bool

    var caption: String {
        platform.isEmpty ? kind.label : "\(platform) · \(kind.label)"
    }

    func status(on now: Date, calendar: Calendar) -> String {
        let delta = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                            to: calendar.startOfDay(for: due)).day ?? 0
        if boundary <= now {
            if delta == 0 { return "今日已到期" }
            if delta == -1 { return "昨日已到期" }
            return "已到期 \(-delta) 天"
        }
        switch delta {
        case 0: return "今天到期"
        case 1: return "明天到期"
        default: return "\(delta) 天后到期"
        }
    }

    func dueLabel(calendar: Calendar, now: Date) -> String {
        let dueParts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        let prefix = dueParts.year == calendar.component(.year, from: now) ? "" : "\(dueParts.year!)年"
        let date = "\(prefix)\(dueParts.month!)月\(dueParts.day!)日"
        return dayOnly ? date : date + String(format: " %02d:%02d", dueParts.hour!, dueParts.minute!)
    }
}

struct ExpirySnapshot: Decodable {
    struct Record: Decodable {
        let kind: ExpiryItem.Kind
        let title: String
        let platform: String?
        let day: String?
        let at: Int64?

        func item(calendar: Calendar) throws -> ExpiryItem {
            let due: Date
            let boundary: Date
            switch (day, at) {
            case (let day?, nil):
                let fields = day.split(separator: "-", omittingEmptySubsequences: false)
                guard fields.count == 3, fields[0].count == 4, fields[1].count == 2, fields[2].count == 2,
                      let year = Int(fields[0]), let month = Int(fields[1]), let dayOfMonth = Int(fields[2]),
                      let date = calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth)),
                      calendar.component(.year, from: date) == year,
                      calendar.component(.month, from: date) == month,
                      calendar.component(.day, from: date) == dayOfMonth,
                      let interval = calendar.dateInterval(of: .day, for: date) else { throw InvalidSnapshot() }
                due = interval.start
                boundary = interval.end
            case (nil, let ms?):
                due = Date(timeIntervalSince1970: Double(ms) / 1_000)
                boundary = due
            default:
                throw InvalidSnapshot()
            }
            return ExpiryItem(kind: kind, title: title.isEmpty ? kind.label : title, platform: platform ?? "",
                              due: due, boundary: boundary, dayOnly: day != nil)
        }
    }

    private struct InvalidSnapshot: Error {}
    let version: Int
    let items: [Record]

    static var localCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    static func decode(_ data: Data, calendar: Calendar) throws -> [ExpiryItem] {
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.version == 1 else { throw InvalidSnapshot() }
        return try snapshot.items.map { try $0.item(calendar: calendar) }.sorted { lhs, rhs in
            if lhs.boundary != rhs.boundary { return lhs.boundary < rhs.boundary }
            if lhs.platform != rhs.platform { return lhs.platform < rhs.platform }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.kind.rawValue < rhs.kind.rawValue
        }
    }
}

struct ExpirySummary {
    let rows: [ExpiryItem]
    let expiredCount: Int

    /// Input is sorted by expiry boundary. Show the nearest upcoming items and
    /// reserve one row for the most recent overdue item when both exist.
    init(items: [ExpiryItem], now: Date) {
        let firstUpcoming = items.firstIndex { $0.boundary > now } ?? items.endIndex
        expiredCount = firstUpcoming
        let upcoming = items[firstUpcoming...]
        let expired = items[..<firstUpcoming].reversed()
        let upcomingLimit = firstUpcoming > 0 ? 2 : 3
        let next = Array(upcoming.prefix(upcomingLimit))
        rows = next + expired.prefix(3 - next.count)
    }
}

struct ExpirySchedule {
    let dates: [Date]
    let reload: Date

    init(items: [ExpiryItem], now: Date, calendar: Calendar) {
        let tomorrow = calendar.dateInterval(of: .day, for: now)!.end
        let horizon = calendar.dateInterval(of: .day, for: tomorrow)!.end
        // Some vaults contain many records with identical or nearby expiry times.
        // Work on distinct events, and request the next page after a bounded timeline.
        var events = Set([tomorrow, horizon])
        for item in items where now < item.boundary && item.boundary < horizon {
            events.insert(item.boundary)
        }
        dates = [now] + events.sorted().prefix(48)
        reload = dates.last!
    }
}
