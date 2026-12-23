import Foundation
import CSQLite

public extension CaptureStore {
    func linkObservationToCalendarEvent(_ link: CalendarEventLink) throws {
        try withConnectionLock {
            guard !isReadOnly else {
                throw StoreError(description: "Cannot modify a read-only database", operation: "link_calendar_event")
            }
            let sql = """
                INSERT INTO observation_calendar_links (
                    observation_id,
                    external_event_uid,
                    occurrence_start_at,
                    event_end_at,
                    event_title,
                    calendar_title,
                    source_title,
                    color_hex,
                    is_all_day,
                    linked_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(observation_id, external_event_uid, occurrence_start_at)
                DO UPDATE SET
                    event_end_at = excluded.event_end_at,
                    event_title = excluded.event_title,
                    calendar_title = excluded.calendar_title,
                    source_title = excluded.source_title,
                    color_hex = excluded.color_hex,
                    is_all_day = excluded.is_all_day,
                    linked_at = excluded.linked_at
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw storeError(operation: "link_calendar_event")
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, link.observationID)
            bindText(statement, index: 2, value: link.externalEventUID)
            sqlite3_bind_double(statement, 3, link.occurrenceStartAt)
            sqlite3_bind_double(statement, 4, link.eventEndAt)
            bindText(statement, index: 5, value: link.eventTitle)
            bindText(statement, index: 6, value: link.calendarTitle)
            bindText(statement, index: 7, value: link.sourceTitle)
            bindText(statement, index: 8, value: link.colorHex)
            sqlite3_bind_int(statement, 9, link.isAllDay ? 1 : 0)
            sqlite3_bind_double(statement, 10, link.linkedAt)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw storeError(operation: "link_calendar_event")
            }
        }
    }

    func unlinkObservationFromCalendarEvent(observationID: Int64, key: CalendarEventLinkKey) throws {
        try withConnectionLock {
            guard !isReadOnly else {
                throw StoreError(description: "Cannot modify a read-only database", operation: "unlink_calendar_event")
            }
            let sql = """
                DELETE FROM observation_calendar_links
                WHERE observation_id = ?
                  AND external_event_uid = ?
                  AND occurrence_start_at = ?
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw storeError(operation: "unlink_calendar_event")
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, observationID)
            bindText(statement, index: 2, value: key.externalEventUID)
            sqlite3_bind_double(statement, 3, key.occurrenceStartAt)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw storeError(operation: "unlink_calendar_event")
            }
        }
    }

    func calendarLinks(forObservationID observationID: Int64) throws -> [CalendarEventLink] {
        try withConnectionLock {
            guard try tableExists("observation_calendar_links") else { return [] }
            let sql = """
                SELECT observation_id, external_event_uid, occurrence_start_at, event_end_at,
                       event_title, calendar_title, source_title, color_hex, is_all_day, linked_at
                FROM observation_calendar_links
                WHERE observation_id = ?
                ORDER BY occurrence_start_at ASC, linked_at DESC
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw storeError(operation: "calendar_links_for_observation")
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, observationID)
            var results: [CalendarEventLink] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                results.append(readCalendarEventLinkRow(statement))
            }
            return results
        }
    }

    func allCalendarLinks() throws -> [CalendarEventLink] {
        try withConnectionLock {
            guard try tableExists("observation_calendar_links") else { return [] }
            let sql = """
                SELECT observation_id, external_event_uid, occurrence_start_at, event_end_at,
                       event_title, calendar_title, source_title, color_hex, is_all_day, linked_at
                FROM observation_calendar_links
                ORDER BY occurrence_start_at ASC, linked_at DESC
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw storeError(operation: "all_calendar_links")
            }
            defer { sqlite3_finalize(statement) }
            var results: [CalendarEventLink] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                results.append(readCalendarEventLinkRow(statement))
            }
            return results
        }
    }

    func linkedObservations(for eventKey: CalendarEventLinkKey) throws -> [InboxEntry] {
        try withConnectionLock {
            guard try tableExists("observation_calendar_links") else { return [] }
            let sql = """
                SELECT observation_id
                FROM observation_calendar_links
                WHERE external_event_uid = ? AND occurrence_start_at = ?
                ORDER BY linked_at DESC
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw storeError(operation: "linked_observations_for_event")
            }
            defer { sqlite3_finalize(statement) }
            bindText(statement, index: 1, value: eventKey.externalEventUID)
            sqlite3_bind_double(statement, 2, eventKey.occurrenceStartAt)
            var ids: [Int64] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                ids.append(sqlite3_column_int64(statement, 0))
            }
            var entries: [InboxEntry] = []
            let query = InboxQuery(scope: .inbox(app: nil, saved: false), limit: 1)
            for id in ids {
                if let entry = try selectedInboxEntry(id, in: query) {
                    entries.append(entry)
                }
            }
            return entries
        }
    }

    private func readCalendarEventLinkRow(_ statement: OpaquePointer?) -> CalendarEventLink {
        let obsID = sqlite3_column_int64(statement, 0)
        let uid = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
        let startAt = sqlite3_column_double(statement, 2)
        let endAt = sqlite3_column_double(statement, 3)
        let title = sqlite3_column_text(statement, 4).map { String(cString: $0) } ?? ""
        let calTitle = sqlite3_column_text(statement, 5).map { String(cString: $0) } ?? ""
        let srcTitle = sqlite3_column_text(statement, 6).map { String(cString: $0) } ?? ""
        let colorHex = sqlite3_column_text(statement, 7).map { String(cString: $0) } ?? "#4285F4"
        let isAllDay = sqlite3_column_int(statement, 8) != 0
        let linkedAt = sqlite3_column_double(statement, 9)
        return CalendarEventLink(
            observationID: obsID,
            externalEventUID: uid,
            occurrenceStartAt: startAt,
            eventEndAt: endAt,
            eventTitle: title,
            calendarTitle: calTitle,
            sourceTitle: srcTitle,
            colorHex: colorHex,
            isAllDay: isAllDay,
            linkedAt: linkedAt
        )
    }

    private func bindText(_ statement: OpaquePointer?, index: Int32, value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    private func storeError(operation: String) -> StoreError {
        let msg = database.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite error"
        let code = database.map { sqlite3_errcode($0) }
        let ext = database.map { sqlite3_extended_errcode($0) }
        return StoreError(description: msg, operation: operation, sqliteCode: code, sqliteExtendedCode: ext)
    }
}
