-- Version 17 adds local notification/follow-up linkage to calendar events.
-- Keyed by (observation_id, external_event_uid, occurrence_start_at) so links
-- remain stable across macOS and iOS for iCloud, Google, and Outlook calendars.
CREATE TABLE IF NOT EXISTS observation_calendar_links (
    observation_id INTEGER NOT NULL REFERENCES observations(id) ON DELETE CASCADE,
    external_event_uid TEXT NOT NULL,
    occurrence_start_at REAL NOT NULL,
    event_end_at REAL NOT NULL,
    event_title TEXT NOT NULL,
    calendar_title TEXT NOT NULL,
    source_title TEXT NOT NULL DEFAULT '',
    color_hex TEXT NOT NULL DEFAULT '#4285F4',
    is_all_day INTEGER NOT NULL DEFAULT 0 CHECK (is_all_day IN (0, 1)),
    linked_at REAL NOT NULL,
    PRIMARY KEY (observation_id, external_event_uid, occurrence_start_at)
);
CREATE INDEX IF NOT EXISTS observation_calendar_links_event
    ON observation_calendar_links(external_event_uid, occurrence_start_at);
