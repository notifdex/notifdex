import NotifdexCore
import SwiftUI

struct CalmRelativeTimeText: View {
    let date: Date

    init(date: Date) {
        self.date = date
    }

    init(timestamp: Double) {
        self.date = Date(timeIntervalSince1970: timestamp)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(RelativeTimeFormat.elapsed(since: date, now: context.date))
        }
    }
}

enum NotifdexTheme {
    static let prussian = Color(red: 0.28, green: 0.49, blue: 0.86)
    static let celadon = Color(red: 0.25, green: 0.62, blue: 0.54)
    static let sienna = Color(red: 0.82, green: 0.46, blue: 0.28)
    static let vermilion = Color(red: 0.84, green: 0.24, blue: 0.18)
    static let mineral = Color(red: 0.46, green: 0.48, blue: 0.52)

    static let workspacePalette: [Color] = [
        prussian,
        celadon,
        sienna,
        Color(red: 0.56, green: 0.34, blue: 0.72),
        vermilion,
        Color(red: 0.20, green: 0.56, blue: 0.64)
    ]

    static func color(for appLabel: String) -> Color {
        switch CaptureNormalizer.normalizeAppLabel(appLabel).lowercased() {
        case "x", "twitter":
            return Color.primary
        case "gmail", "mail":
            return vermilion
        case "wechat", "微信":
            return Color(red: 0.12, green: 0.68, blue: 0.32)
        case "messages":
            return Color.green
        case "phone":
            return Color.green
        case "whatsapp":
            return celadon
        case "slack":
            return Color(red: 0.46, green: 0.24, blue: 0.56)
        case "discord":
            return Color(red: 0.35, green: 0.40, blue: 0.95)
        case "linkedin", "team chat":
            return prussian
        case "forum":
            return celadon
        case "calendar":
            return sienna
        default:
            return sienna
        }
    }

    static func symbol(for appLabel: String) -> String {
        switch CaptureNormalizer.normalizeAppLabel(appLabel).lowercased() {
        case "x", "twitter":
            return "at"
        case "gmail", "mail":
            return "envelope.fill"
        case "wechat", "微信":
            return "message.fill"
        case "messages":
            return "bubble.left.fill"
        case "phone":
            return "phone.fill"
        case "whatsapp":
            return "phone.bubble.fill"
        case "slack":
            return "number"
        case "discord":
            return "headphones"
        case "linkedin":
            return "briefcase.fill"
        case "team chat":
            return "bubble.left.and.bubble.right.fill"
        case "forum":
            return "text.bubble.fill"
        case "calendar":
            return "calendar"
        default:
            return "bell.badge.fill"
        }
    }
}
