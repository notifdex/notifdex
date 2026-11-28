-- Version 14 adds manual relationship profile overrides, pins, categories, and network exclusions.
CREATE TABLE IF NOT EXISTS person_relationship_profiles (
    person_id TEXT NOT NULL PRIMARY KEY REFERENCES people(id) ON DELETE CASCADE,
    pinned INTEGER NOT NULL DEFAULT 0 CHECK (pinned IN (0, 1)),
    manual_ring TEXT CHECK (manual_ring IS NULL OR manual_ring IN ('veryFrequent', 'frequent', 'occasional', 'infrequent', 'quiet')),
    category TEXT NOT NULL DEFAULT '',
    excluded_from_network INTEGER NOT NULL DEFAULT 0 CHECK (excluded_from_network IN (0, 1)),
    updated_at REAL NOT NULL DEFAULT 0
);
