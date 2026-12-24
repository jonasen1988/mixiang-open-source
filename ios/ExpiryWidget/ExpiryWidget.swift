import SwiftUI
import WidgetKit

private struct ExpiryEntry: TimelineEntry {
    let date: Date
    let summary: ExpirySummary?
    var missingSnapshot = false
}

private struct ExpiryProvider: TimelineProvider {
    private func sample() -> ExpiryEntry {
        let now = Date()
        let calendar = ExpirySnapshot.localCalendar
        let due = calendar.startOfDay(for: now)
        let end = calendar.dateInterval(of: .day, for: now)!.end
        let later = calendar.date(byAdding: .day, value: 3, to: due)!
        let laterEnd = calendar.dateInterval(of: .day, for: later)!.end
        let items = [
            ExpiryItem(kind: .asset, title: "云盘订阅", platform: "个人云盘", due: due, boundary: end, dayOnly: true),
            ExpiryItem(kind: .account, title: "工作账户", platform: "邮箱", due: later, boundary: laterEnd, dayOnly: true)
        ]
        return ExpiryEntry(date: now, summary: ExpirySummary(items: items, now: now))
    }

    func placeholder(in context: Context) -> ExpiryEntry { sample() }

    private func readItems(calendar: Calendar) throws -> [ExpiryItem] {
        let url = try ExpirySummaryFile.url()
        let items = try ExpirySnapshot.decode(Data(contentsOf: url), calendar: calendar)
        // WidgetKit can run after an update before the app has been opened.
        // A metadata repair failure must not discard already readable items.
        _ = try? ExpirySummaryFile.repair(at: url)
        return items
    }

    private func unavailable(_ error: Error, at date: Date) -> ExpiryEntry {
        let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
        return ExpiryEntry(date: date, summary: nil, missingSnapshot: missing)
    }

    func getSnapshot(in context: Context, completion: @escaping (ExpiryEntry) -> Void) {
        if context.isPreview { completion(sample()); return }
        let now = Date()
        do {
            let items = try readItems(calendar: ExpirySnapshot.localCalendar)
            completion(ExpiryEntry(date: now, summary: ExpirySummary(items: items, now: now)))
        } catch {
            completion(unavailable(error, at: now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ExpiryEntry>) -> Void) {
        let now = Date()
        let calendar = ExpirySnapshot.localCalendar
        let items: [ExpiryItem]
        do {
            items = try readItems(calendar: calendar)
        } catch {
            let entry = unavailable(error, at: now)
            // Publishing a new summary triggers an explicit reload. Retry a
            // transient read failure sooner without presenting an empty vault.
            let delay: TimeInterval = entry.missingSnapshot ? 30 * 60 : 5 * 60
            completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(delay))))
            return
        }
        let schedule = ExpirySchedule(items: items, now: now, calendar: calendar)
        let entries = schedule.dates.map { ExpiryEntry(date: $0, summary: ExpirySummary(items: items, now: $0)) }
        completion(Timeline(entries: entries, policy: .after(schedule.reload)))
    }
}

private struct ExpiryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: ExpiryEntry

    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.53, green: 0.83, blue: 0.68) : Color(red: 0.09, green: 0.42, blue: 0.33)
    }
    private var overdue: Color {
        colorScheme == .dark ? Color(red: 0.97, green: 0.66, blue: 0.48) : Color(red: 0.60, green: 0.28, blue: 0.13)
    }
    private var canvas: Color {
        colorScheme == .dark ? Color(red: 0.08, green: 0.13, blue: 0.11) : Color(red: 0.97, green: 0.98, blue: 0.96)
    }
    private let calendar = ExpirySnapshot.localCalendar

    var body: some View {
        Group {
            if #available(iOSApplicationExtension 17.0, *) {
                content.containerBackground(for: .widget) { canvas }
            } else {
                content.padding(14).background(canvas)
            }
        }
        .widgetURL(ExpirySummaryFile.hostIdentifier.flatMap { URL(string: $0 + "://expiries") })
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "calendar.badge.clock")
                    .accessibilityHidden(true)
                Text("到期提醒").fontWeight(.semibold)
                if family == .systemMedium, let count = entry.summary?.expiredCount, count > 0 {
                    Spacer(minLength: 4)
                    Text("\(count) 项已到期")
                        .foregroundStyle(overdue)
                        .privacySensitive()
                }
            }
            .font(.caption)
            .foregroundStyle(accent)
            if let summary = entry.summary, let first = summary.rows.first {
                if family == .systemSmall {
                    small(first, summary: summary)
                } else {
                    rows(summary.rows)
                }
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func small(_ item: ExpiryItem, summary: ExpirySummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Spacer(minLength: 0)
            Text(item.status(on: entry.date, calendar: calendar))
                .font(.title3.weight(.bold))
                .foregroundStyle(item.boundary <= entry.date ? overdue : accent)
                .lineLimit(1).minimumScaleFactor(0.72)
            Text(item.title)
                .font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(item.caption)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Text(item.dueLabel(calendar: calendar, now: entry.date))
                if summary.expiredCount > 0 && item.boundary > entry.date {
                    Spacer(minLength: 0)
                    Text("过期 \(summary.expiredCount)").foregroundStyle(overdue)
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .privacySensitive()
        .accessibilityElement(children: .combine)
    }

    private func rows(_ items: [ExpiryItem]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(item.caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(item.status(on: entry.date, calendar: calendar))
                            .foregroundStyle(item.boundary <= entry.date ? overdue : accent)
                        Text(item.dueLabel(calendar: calendar, now: entry.date)).foregroundStyle(.secondary)
                    }
                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
        .privacySensitive()
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 5) {
            if entry.summary != nil {
                Text("暂无到期事项").font(.headline)
                Text("可在账户或资产中设置到期日").font(.caption).foregroundStyle(.secondary)
            } else if entry.missingSnapshot {
                Text("尚未生成提醒").font(.headline)
                Text("轻点打开秘箱，查看到期清单").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("暂时无法读取提醒").font(.headline)
                Text("稍后将自动重试").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

@main
struct ExpiryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "KeyfolioExpiryWidget", provider: ExpiryProvider()) { entry in
            ExpiryView(entry: entry)
        }
        .configurationDisplayName("到期提醒")
        .description("查看账户和资产的到期时间，轻点打开到期清单。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
