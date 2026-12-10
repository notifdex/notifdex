import Foundation

/// Calm, deterministic relative elapsed-time formatter that omits ticking seconds
/// (hours/minutes/days only) so notification rows and status metadata stay readable.
public enum RelativeTimeFormat {
    public static func elapsed(
        since timestamp: Double,
        now: Double = Date().timeIntervalSince1970
    ) -> String {
        let elapsedSeconds = max(0, Int((now - timestamp).rounded(.towardZero)))
        let totalMinutes = elapsedSeconds / 60
        if totalMinutes < 1 {
            return "Just now"
        }
        if totalMinutes < 60 {
            return "\(totalMinutes)m ago"
        }
        let totalHours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60
        if totalHours < 24 {
            return remainingMinutes == 0
                ? "\(totalHours)h ago"
                : "\(totalHours)h \(remainingMinutes)m ago"
        }
        let days = totalHours / 24
        let remainingHours = totalHours % 24
        if days < 7 {
            return remainingHours == 0
                ? "\(days)d ago"
                : "\(days)d \(remainingHours)h ago"
        }
        return "\(days)d ago"
    }

    public static func elapsed(since date: Date, now: Date = Date()) -> String {
        elapsed(since: date.timeIntervalSince1970, now: now.timeIntervalSince1970)
    }
}
