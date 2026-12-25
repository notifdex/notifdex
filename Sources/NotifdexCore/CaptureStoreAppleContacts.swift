import CSQLite
import Foundation

public extension CaptureStore {
    /// Returns all saved handles grouped by `person_id`.
    func identitiesByPerson() throws -> [String: [PersonIdentity]] {
        let rows = try readRows("""
            SELECT id, person_id, platform, identifier
            FROM identities
            WHERE person_id IS NOT NULL
            ORDER BY platform COLLATE NOCASE, identifier COLLATE NOCASE, id
            """) { row in
            (
                personID: columnString(row, 1),
                identity: PersonIdentity(
                    id: columnString(row, 0),
                    platform: columnString(row, 2),
                    identifier: columnString(row, 3)
                )
            )
        }
        var grouped: [String: [PersonIdentity]] = [:]
        for item in rows {
            grouped[item.personID, default: []].append(item.identity)
        }
        return grouped
    }

    /// Returns all device-local Apple Contacts links keyed by `device_contact_id`.
    func appleContactLinks() throws -> [String: AppleContactLinkRecord] {
        let rows = try readRows("""
            SELECT device_contact_id, person_id, content_hash, last_synced_at,
                   CASE WHEN avatar_data IS NOT NULL AND length(avatar_data) > 0 THEN 1 ELSE 0 END
            FROM apple_contact_links
            """) { row in
            AppleContactLinkRecord(
                deviceContactID: columnString(row, 0),
                personID: columnString(row, 1),
                contentHash: columnString(row, 2),
                lastSyncedAt: sqlite3_column_double(row, 3),
                hasAvatar: sqlite3_column_int(row, 4) != 0
            )
        }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.deviceContactID, $0) })
    }

    /// Returns cached local thumbnail image data for all linked people (device-local only).
    func appleContactAvatarsByPerson() throws -> [String: Data] {
        var result: [String: Data] = [:]
        var statement: OpaquePointer?
        let sql = """
            SELECT person_id, avatar_data
            FROM apple_contact_links
            WHERE avatar_data IS NOT NULL AND length(avatar_data) > 0
            """
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw StoreError(description: "Failed to prepare appleContactAvatarsByPerson: \(String(cString: sqlite3_errmsg(database)))")
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let personID = columnString(stmt, 0)
            if let blobPtr = sqlite3_column_blob(stmt, 1) {
                let count = Int(sqlite3_column_bytes(stmt, 1))
                if count > 0 {
                    result[personID] = Data(bytes: blobPtr, count: count)
                }
            }
        }
        return result
    }

    /// Returns summary status of Apple Contacts sync on this device.
    func appleContactsSyncStatus() throws -> AppleContactsSyncStatus {
        let linkedCount = Int(try scalar("SELECT count(*) FROM apple_contact_links"))
        let appleSourcedPeopleCount = Int(try scalar("SELECT count(*) FROM people WHERE source = 'apple_contacts'"))
        let lastSyncedStr = try syncStateValue(for: "apple_contacts_last_synced_at")
        let lastSyncedAt = lastSyncedStr.flatMap(Double.init)
        let lastOrigin = try syncStateValue(for: "apple_contacts_last_origin")
        return AppleContactsSyncStatus(
            linkedCount: linkedCount,
            appleSourcedPeopleCount: appleSourcedPeopleCount,
            lastSyncedAt: lastSyncedAt,
            lastOrigin: lastOrigin
        )
    }

    /// Returns the set of person IDs that have at least one linked notification observation.
    func personIDsWithObservations() throws -> Set<String> {
        let ids = try readRows("SELECT DISTINCT person_id FROM person_observations") { row in
            columnString(row, 0)
        }
        return Set(ids)
    }

    /// Applies an `AppleContactsSyncPlan` atomically and non-destructively.
    /// Never overwrites user notes, workspaces, relationship profiles, templates, or manual handles.
    @discardableResult
    func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>? = nil,
        nameMatchDecisions: [String: AppleContactMergeDecision] = [:],
        includedNewContactIDs: Set<String>? = nil,
        originLabel: String,
        at now: Double = Date().timeIntervalSince1970
    ) throws -> AppleContactsSyncResult {
        var created = 0
        var updated = 0
        var merged = 0
        var skipped = 0

        try transaction(operation: "apple_contacts_sync") {
            let existingLinks = try appleContactLinks()

            // 1. Auto-linked tier (already linked or unambiguous phone/email match).
            for item in plan.autoLinked {
                if let included = includedAutoLinkIDs, !included.contains(item.contact.id) {
                    skipped += 1
                    continue
                }
                let personID = item.existingPerson.id
                let existingLink = existingLinks[item.contact.id]
                let unchanged = existingLink?.personID == personID
                    && existingLink?.contentHash == item.contact.contentHash

                try syncContactIntoExistingPersonInTransaction(
                    contact: item.contact,
                    personID: personID,
                    originLabel: originLabel,
                    updateDisplayNameIfAppleSourced: item.existingPerson.source == .appleContacts,
                    at: now
                )
                if unchanged {
                    skipped += 1
                } else {
                    updated += 1
                }
            }

            // 2. Name-only / ambiguous match tier (requires explicit user decision).
            for item in plan.nameMatches {
                let decision = nameMatchDecisions[item.contact.id] ?? .skip
                switch decision {
                case .merge(let targetPersonID):
                    guard try scalar("SELECT count(*) FROM people WHERE id = ?", strings: [targetPersonID]) == 1 else {
                        skipped += 1
                        continue
                    }
                    try syncContactIntoExistingPersonInTransaction(
                        contact: item.contact,
                        personID: targetPersonID,
                        originLabel: originLabel,
                        updateDisplayNameIfAppleSourced: false,
                        at: now
                    )
                    merged += 1

                case .keepSeparate:
                    try createPersonFromAppleContactInTransaction(
                        contact: item.contact,
                        originLabel: originLabel,
                        at: now
                    )
                    created += 1

                case .skip:
                    skipped += 1
                }
            }

            // 3. Net-new contacts tier.
            for contact in plan.newContacts {
                if let included = includedNewContactIDs, !included.contains(contact.id) {
                    skipped += 1
                    continue
                }
                try createPersonFromAppleContactInTransaction(
                    contact: contact,
                    originLabel: originLabel,
                    at: now
                )
                created += 1
            }

            try setSyncStateValue(String(now), for: "apple_contacts_last_synced_at")
            if !originLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try setSyncStateValue(originLabel, for: "apple_contacts_last_origin")
            }
        }

        return AppleContactsSyncResult(
            createdCount: created,
            updatedCount: updated,
            mergedCount: merged,
            skippedCount: skipped
        )
    }

    /// Unlinks a single person from Apple Contacts while keeping the person and all their data in Notifdex.
    func unlinkAppleContact(for personID: String, at now: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "unlink_apple_contact") {
            try execute("DELETE FROM apple_contact_links WHERE person_id = ?", strings: [personID])
            try execute("""
                UPDATE people
                SET source = 'manual', source_origin = '', updated_at = max(updated_at, ?)
                WHERE id = ?
                """, numbersFirst: [now], strings: [personID])
            try execute("""
                UPDATE identities
                SET source = 'manual'
                WHERE person_id = ? AND source = 'apple_contacts'
                """, strings: [personID])
        }
    }

    /// Disconnects Apple Contacts sync on this device.
    /// - Parameter removeUntouched: When `true`, deletes `apple_contacts`-sourced people who have
    ///   zero linked notifications, zero notes, zero workspaces, and zero relationship templates.
    @discardableResult
    func disconnectAppleContacts(
        removeUntouched: Bool,
        at now: Double = Date().timeIntervalSince1970
    ) throws -> AppleContactsDisconnectResult {
        var unlinkedCount = 0
        var removedCount = 0

        try transaction(operation: "disconnect_apple_contacts") {
            unlinkedCount = Int(try scalar("SELECT count(*) FROM apple_contact_links"))
            try execute("DELETE FROM apple_contact_links")

            if removeUntouched {
                let untouchedIDs = try readRows("""
                    SELECT p.id FROM people p
                    WHERE p.source = 'apple_contacts'
                      AND NOT EXISTS (SELECT 1 FROM person_observations po WHERE po.person_id = p.id)
                      AND NOT EXISTS (SELECT 1 FROM person_notes pn WHERE pn.person_id = p.id)
                      AND NOT EXISTS (SELECT 1 FROM person_workspaces pw WHERE pw.person_id = p.id)
                      AND NOT EXISTS (SELECT 1 FROM person_templates pt WHERE pt.person_id = p.id)
                    """) { row in
                    columnString(row, 0)
                }

                for personID in untouchedIDs {
                    try execute("DELETE FROM person_match_rules WHERE person_id = ?", strings: [personID])
                    try execute("DELETE FROM identities WHERE person_id = ?", strings: [personID])
                    try execute("DELETE FROM person_relationship_profiles WHERE person_id = ?", strings: [personID])
                    try execute("DELETE FROM people WHERE id = ?", strings: [personID])
                    try recordSyncTombstone(entityType: "person", entityID: personID, at: now)
                    removedCount += 1
                }
            }

            // Convert remaining Apple Contacts people to local manual entries so they stay cleanly editable.
            try execute("""
                UPDATE people
                SET source = 'manual', source_origin = '', updated_at = max(updated_at, ?)
                WHERE source = 'apple_contacts'
                """, numbersFirst: [now])
            try execute("UPDATE identities SET source = 'manual' WHERE source = 'apple_contacts'")
            try execute("DELETE FROM sync_state WHERE key IN ('apple_contacts_last_synced_at', 'apple_contacts_last_origin')")
        }

        return AppleContactsDisconnectResult(
            unlinkedCount: unlinkedCount,
            removedUntouchedCount: removedCount
        )
    }

    /// Losslessly merges `sourceID` into `targetID`: moves all linked notifications, match rules,
    /// handles/identities, workspaces, notes, templates, relationship profile, and Apple Contact links,
    /// then deletes `sourceID` with a CloudKit tombstone.
    func mergePerson(
        sourceID: String,
        intoTargetID targetID: String,
        at now: Double = Date().timeIntervalSince1970
    ) throws {
        guard sourceID != targetID else {
            throw StoreError(description: "Cannot merge a person into themselves.")
        }
        try transaction(operation: "merge_person") {
            guard try scalar("SELECT count(*) FROM people WHERE id = ?", strings: [sourceID]) == 1 else {
                throw StoreError(description: "Source person no longer exists.")
            }
            guard try scalar("SELECT count(*) FROM people WHERE id = ?", strings: [targetID]) == 1 else {
                throw StoreError(description: "Target person no longer exists.")
            }

            // 1. Reassign linked notification observations.
            let movedObservations = try readRows(
                "SELECT observation_id FROM person_observations WHERE person_id = ?",
                strings: [sourceID]
            ) { sqlite3_column_int64($0, 0) }
            try execute(
                "UPDATE person_observations SET person_id = ? WHERE person_id = ?",
                strings: [targetID, sourceID]
            )
            for obsID in movedObservations {
                try? bumpExistingSyncWorkflowVersion(for: obsID)
            }

            // 2. Reassign match rules (skip duplicates that already exist on target).
            let sourceRules = try readRows(
                "SELECT id, app, match_mode, title FROM person_match_rules WHERE person_id = ?",
                strings: [sourceID]
            ) { (id: columnString($0, 0), app: columnString($0, 1), mode: columnString($0, 2), title: columnString($0, 3)) }
            for rule in sourceRules {
                let targetHasRule = try scalar("""
                    SELECT count(*) FROM person_match_rules
                    WHERE person_id = ? AND app = ? AND match_mode = ? AND title = ?
                    """, strings: [targetID, rule.app, rule.mode, rule.title]) > 0
                if targetHasRule {
                    try execute("DELETE FROM person_match_rules WHERE id = ?", strings: [rule.id])
                    try recordSyncTombstone(entityType: "person_match_rule", entityID: rule.id, at: now)
                } else {
                    try execute(
                        "UPDATE person_match_rules SET updated_at = max(updated_at, ?), person_id = ? WHERE id = ?",
                        numbersFirst: [now], strings: [targetID, rule.id]
                    )
                }
            }

            // 3. Move identities (preserving all unique handles).
            let sourceIdentities = try readRows(
                "SELECT id, platform, identifier FROM identities WHERE person_id = ?",
                strings: [sourceID]
            ) { (id: columnString($0, 0), platform: columnString($0, 1), identifier: columnString($0, 2)) }
            for identity in sourceIdentities {
                try execute(
                    "UPDATE identities SET updated_at = max(updated_at, ?), person_id = ? WHERE id = ?",
                    numbersFirst: [now], strings: [targetID, identity.id]
                )
            }

            // 4. Union workspaces.
            let sourceWorkspaces = try readRows(
                "SELECT workspace_id FROM person_workspaces WHERE person_id = ?",
                strings: [sourceID]
            ) { columnString($0, 0) }
            for wsID in sourceWorkspaces {
                try execute("""
                    INSERT INTO person_workspaces (person_id, workspace_id, updated_at) VALUES (?, ?, ?)
                    ON CONFLICT(person_id, workspace_id) DO UPDATE SET
                        updated_at = max(person_workspaces.updated_at, excluded.updated_at)
                    """, strings: [targetID, wsID], numbers: [now])
            }
            try execute("DELETE FROM person_workspaces WHERE person_id = ?", strings: [sourceID])

            // 5. Move all person notes.
            try execute(
                "UPDATE person_notes SET updated_at = max(updated_at, ?), person_id = ? WHERE person_id = ?",
                numbersFirst: [now], strings: [targetID, sourceID]
            )

            // 6. Preserve target's template if present; otherwise move source's template.
            let targetHasTemplate = try scalar(
                "SELECT count(*) FROM person_templates WHERE person_id = ?",
                strings: [targetID]
            ) > 0
            if targetHasTemplate {
                try execute("DELETE FROM person_templates WHERE person_id = ?", strings: [sourceID])
            } else {
                try execute(
                    "UPDATE person_templates SET updated_at = max(updated_at, ?), person_id = ? WHERE person_id = ?",
                    numbersFirst: [now], strings: [targetID, sourceID]
                )
            }

            // 7. Merge relationship profile (preserve target pin/category/ring; inherit source if target absent).
            let targetHasProfile = try scalar(
                "SELECT count(*) FROM person_relationship_profiles WHERE person_id = ?",
                strings: [targetID]
            ) > 0
            if !targetHasProfile {
                try execute(
                    "UPDATE person_relationship_profiles SET updated_at = max(updated_at, ?), person_id = ? WHERE person_id = ?",
                    numbersFirst: [now], strings: [targetID, sourceID]
                )
            } else {
                try execute("DELETE FROM person_relationship_profiles WHERE person_id = ?", strings: [sourceID])
            }

            // 8. Re-point any local Apple Contacts links to targetID and preserve Apple Contacts origin if target was manual.
            let sourceOriginRows = try readRows(
                "SELECT source, source_origin FROM people WHERE id = ?",
                strings: [sourceID]
            ) { (columnString($0, 0), columnString($0, 1)) }
            try execute(
                "UPDATE apple_contact_links SET person_id = ? WHERE person_id = ?",
                strings: [targetID, sourceID]
            )
            if let (srcSource, srcOrigin) = sourceOriginRows.first, srcSource == PersonSource.appleContacts.rawValue {
                try execute("""
                    UPDATE people
                    SET updated_at = max(updated_at, ?),
                        source_origin = CASE WHEN length(source_origin) = 0 THEN ? ELSE source_origin END
                    WHERE id = ?
                    """, numbersFirst: [now], strings: [srcOrigin, targetID])
            } else {
                try execute(
                    "UPDATE people SET updated_at = max(updated_at, ?) WHERE id = ?",
                    numbersFirst: [now], strings: [targetID]
                )
            }

            // 9. Delete source person and emit sync tombstone.
            try execute("DELETE FROM people WHERE id = ?", strings: [sourceID])
            try recordSyncTombstone(entityType: "person", entityID: sourceID, at: now)
        }
    }

    // MARK: - Private helpers

    private func createPersonFromAppleContactInTransaction(
        contact: AppleContactRecord,
        originLabel: String,
        at now: Double
    ) throws {
        let personID = UUID().uuidString
        let displayName = contact.resolvedDisplayName
        try execute("""
            INSERT INTO people (id, display_name, updated_at, source, source_origin)
            VALUES (?, ?, ?, 'apple_contacts', '')
            """, strings: [personID, displayName], numbers: [now])
        if !originLabel.isEmpty {
            try execute(
                "UPDATE people SET source_origin = ? WHERE id = ?",
                strings: [originLabel, personID]
            )
        }

        try syncContactIdentitiesInTransaction(contact: contact, personID: personID, at: now)
        try upsertAppleContactLinkInTransaction(
            deviceContactID: contact.id,
            personID: personID,
            contentHash: contact.contentHash,
            lastSyncedAt: now,
            avatarData: contact.thumbnailImageData
        )
    }

    private func syncContactIntoExistingPersonInTransaction(
        contact: AppleContactRecord,
        personID: String,
        originLabel: String,
        updateDisplayNameIfAppleSourced: Bool,
        at now: Double
    ) throws {
        if updateDisplayNameIfAppleSourced {
            let name = contact.resolvedDisplayName
            if !name.isEmpty {
                try execute("""
                    UPDATE people
                    SET updated_at = max(updated_at, ?), display_name = ?, source_origin = ?
                    WHERE id = ? AND source = 'apple_contacts'
                    """, numbersFirst: [now], strings: [name, originLabel, personID])
            }
        } else if !originLabel.isEmpty {
            try execute("""
                UPDATE people
                SET updated_at = max(updated_at, ?),
                    source_origin = CASE WHEN length(source_origin) = 0 THEN ? ELSE source_origin END
                WHERE id = ?
                """, numbersFirst: [now], strings: [originLabel, personID])
        }

        try syncContactIdentitiesInTransaction(contact: contact, personID: personID, at: now)
        try upsertAppleContactLinkInTransaction(
            deviceContactID: contact.id,
            personID: personID,
            contentHash: contact.contentHash,
            lastSyncedAt: now,
            avatarData: contact.thumbnailImageData
        )
    }

    private func syncContactIdentitiesInTransaction(
        contact: AppleContactRecord,
        personID: String,
        at now: Double
    ) throws {
        let desired = contact.canonicalIdentities
        var desiredKeys = Set<String>()

        for (platform, identifier) in desired {
            desiredKeys.insert("\(platform.lowercased())\u{001F}\(identifier.lowercased())")
            let existingOwner = try readRows(
                "SELECT person_id FROM identities WHERE platform = ? AND identifier = ? LIMIT 1",
                strings: [platform, identifier]
            ) { optionalColumnString($0, 0) }.first ?? nil

            if existingOwner == nil {
                try execute("""
                    INSERT INTO identities (id, person_id, platform, identifier, updated_at, source)
                    VALUES (?, ?, ?, ?, ?, 'apple_contacts')
                    """, strings: [UUID().uuidString, personID, platform, identifier], numbers: [now])
            }
        }

        // Remove stale Apple-Contacts-owned identities that were deleted from the contact,
        // without ever touching manually added handles.
        let existingSynced = try readRows("""
            SELECT id, platform, identifier FROM identities
            WHERE person_id = ? AND source = 'apple_contacts'
            """, strings: [personID]) { row in
            (id: columnString(row, 0), platform: columnString(row, 1), identifier: columnString(row, 2))
        }
        for row in existingSynced {
            let key = "\(row.platform.lowercased())\u{001F}\(row.identifier.lowercased())"
            if !desiredKeys.contains(key) {
                try execute("DELETE FROM identities WHERE id = ?", strings: [row.id])
                try recordSyncTombstone(entityType: "identity", entityID: row.id, at: now)
            }
        }
    }

    private func upsertAppleContactLinkInTransaction(
        deviceContactID: String,
        personID: String,
        contentHash: String,
        lastSyncedAt: Double,
        avatarData: Data?
    ) throws {
        let sql = """
            INSERT INTO apple_contact_links (device_contact_id, person_id, content_hash, last_synced_at, avatar_data)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(device_contact_id) DO UPDATE SET
                person_id = excluded.person_id,
                content_hash = excluded.content_hash,
                last_synced_at = excluded.last_synced_at,
                avatar_data = excluded.avatar_data
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError(description: "Failed to prepare upsertAppleContactLink: \(String(cString: sqlite3_errmsg(database)))")
        }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, deviceContactID, -1, transient)
        sqlite3_bind_text(statement, 2, personID, -1, transient)
        sqlite3_bind_text(statement, 3, contentHash, -1, transient)
        sqlite3_bind_double(statement, 4, lastSyncedAt)
        if let avatarData, !avatarData.isEmpty {
            avatarData.withUnsafeBytes { rawBuffer in
                _ = sqlite3_bind_blob(statement, 5, rawBuffer.baseAddress, Int32(avatarData.count), transient)
            }
        } else {
            sqlite3_bind_null(statement, 5)
        }

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw StoreError(description: "Failed to upsertAppleContactLink: \(String(cString: sqlite3_errmsg(database)))")
        }
    }
}
