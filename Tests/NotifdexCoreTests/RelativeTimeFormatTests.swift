import XCTest
@testable import NotifdexCore

final class RelativeTimeFormatTests: XCTestCase {
    func testElapsedOmitsSecondsAndFormatsMinutesHoursAndDaysCalmly() {
        let now: Double = 1_760_000_000

        // Future / clock-skew and sub-minute values never show ticking seconds.
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now + 30, now: now), "Just now")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now, now: now), "Just now")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 59, now: now), "Just now")

        // Minutes (1m..59m)
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 60, now: now), "1m ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 5 * 60 - 47, now: now), "5m ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 59 * 60 - 59, now: now), "59m ago")

        // Hours + minutes (1h..23h 59m)
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 3600, now: now), "1h ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - (2 * 3600 + 15 * 60 + 33), now: now), "2h 15m ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - (23 * 3600 + 59 * 60), now: now), "23h 59m ago")

        // Days (1d..6d with optional hours, 7d+ compact days)
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - 86_400, now: now), "1d ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - (2 * 86_400 + 4 * 3600 + 50 * 60), now: now), "2d 4h ago")
        XCTAssertEqual(RelativeTimeFormat.elapsed(since: now - (10 * 86_400 + 6 * 3600), now: now), "10d ago")
    }
}
