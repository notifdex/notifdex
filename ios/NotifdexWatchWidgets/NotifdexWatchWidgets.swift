import NotifdexCore
import SwiftUI
import WidgetKit

struct NotifdexPulseEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchPulseSnapshot
}

struct NotifdexPulseProvider: TimelineProvider {
    func placeholder(in context: Context) -> NotifdexPulseEntry {
        NotifdexPulseEntry(date: Date(), snapshot: Self.sampleSnapshot)
    }

    func getSnapshot(in context: Context, completion: @escaping (NotifdexPulseEntry) -> Void) {
        let snapshot = WatchPulseSnapshot.loadFromAppGroup() ?? (context.isPreview ? Self.sampleSnapshot : WatchPulseSnapshot())
        completion(NotifdexPulseEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NotifdexPulseEntry>) -> Void) {
        let now = Date()
        let snapshot = WatchPulseSnapshot.loadFromAppGroup() ?? WatchPulseSnapshot()
        let entry = NotifdexPulseEntry(date: now, snapshot: snapshot)
        let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now.addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }

    private static var sampleSnapshot: WatchPulseSnapshot {
        WatchPulseSnapshot(
            unreadCount: 12,
            todayCount: 2,
            flaggedCount: 3,
            todayVisibleCount: 24,
            hourlyBuckets: [0, 1, 0, 2, 4, 3, 1, 2, 5, 3, 1, 2],
            unreadByApp: [
                WatchAppUnreadBucket(app: "Messages", unreadCount: 4),
                WatchAppUnreadBucket(app: "Gmail", unreadCount: 3),
                WatchAppUnreadBucket(app: "WhatsApp", unreadCount: 3)
            ]
        )
    }
}

struct NotifdexPulseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NotifdexPulseEntry

    private static let prussian = Color(red: 0.28, green: 0.49, blue: 0.86)

    var body: some View {
        switch family {
        case .accessoryCircular:
            circularView
        case .accessoryInline:
            inlineView
        case .accessoryCorner:
            cornerView
        case .accessoryRectangular:
            rectangularView
        default:
            rectangularView
        }
    }

    private var circularView: some View {
        let progress = min(1.0, Double(entry.snapshot.unreadCount) / 20.0)
        return Gauge(value: progress) {
            Text("UNREAD")
                .font(.system(size: 7, weight: .bold, design: .rounded))
        } currentValueLabel: {
            Text("\(entry.snapshot.unreadCount)")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(Self.prussian)
        .containerBackground(.clear, for: .widget)
    }

    private var inlineView: some View {
        Text(entry.snapshot.unreadCount == 0 ? "Notifdex · Caught up" : "\(entry.snapshot.unreadCount) unread · Notifdex")
            .containerBackground(.clear, for: .widget)
    }

    private var cornerView: some View {
        Text("\(entry.snapshot.unreadCount)")
            .font(.system(size: 20, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Self.prussian)
            .widgetLabel {
                Text("Notifdex")
            }
            .containerBackground(.clear, for: .widget)
    }

    private var rectangularView: some View {
        let buckets = entry.snapshot.hourlyBuckets.isEmpty ? Array(repeating: 0, count: 12) : entry.snapshot.hourlyBuckets
        let maxBucket = max(1, buckets.max() ?? 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("NOTIFDEX")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.prussian)
                Spacer()
                Text("\(entry.snapshot.unreadCount) unread")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }

            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(Array(buckets.enumerated()), id: \.offset) { idx, val in
                    let h = val == 0 ? 3.0 : max(5.0, (Double(val) / Double(maxBucket)) * 16.0)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(idx == buckets.count - 1 ? Self.prussian : Color.primary.opacity(0.32))
                        .frame(maxWidth: .infinity)
                        .frame(height: h)
                }
            }
            .frame(height: 16, alignment: .bottom)

            Text(entry.snapshot.compactAppSummary(limit: 3))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .privacySensitive()
        }
        .containerBackground(.clear, for: .widget)
    }
}

struct NotifdexPulseWidget: Widget {
    let kind = "NotifdexPulseWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NotifdexPulseProvider()) { entry in
            NotifdexPulseWidgetView(entry: entry)
        }
        .configurationDisplayName("Notifdex Pulse")
        .description("Unread count, 12-hour activity pulse, and top apps.")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryInline,
            .accessoryCorner,
            .accessoryRectangular
        ])
    }
}

@main
struct NotifdexWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NotifdexPulseWidget()
    }
}
