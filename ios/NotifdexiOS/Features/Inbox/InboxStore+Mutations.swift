import Foundation
import NotifdexCore

extension InboxStore {
    // MARK: - Triage Mutations

    func markOpened(_ entry: InboxEntry) {
        guard !entry.isRead else { return }
        let entryID = entry.id
        let repo = repository
        Task { @MainActor [weak self] in
            do {
                let transitioned = try await repo.setRead([entryID], read: true)
                if !transitioned.isEmpty {
                    self?.onLocalMutation?()
                }
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func toggleRead(_ entry: InboxEntry) {
        setRead([entry.id], read: !entry.isRead)
    }

    func setRead(_ ids: [Int64], read: Bool) {
        guard !ids.isEmpty else { return }
        let repo = repository
        Task { @MainActor [weak self] in
            do {
                let transitioned = try await repo.setRead(ids, read: read)
                guard !transitioned.isEmpty else { return }
                let label = transitioned.count == 1 ? "alert" : "alerts"
                self?.presentToast(
                    "Marked \(transitioned.count) \(label) \(read ? "read" : "unread").",
                    undoAction: .setRead(transitioned, read: !read)
                )
                self?.onLocalMutation?()
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func markAllScopedRead() {
        guard supportsScopedMarkAllRead else { return }
        let (scope, _) = currentScopeAndReadFilter
        let search = searchText
        let repo = repository
        Task { @MainActor [weak self] in
            do {
                let transitioned = try await repo.markAllRead(scope: scope, search: search, excludeHidden: false)
                guard !transitioned.isEmpty else { return }
                let label = transitioned.count == 1 ? "alert" : "alerts"
                self?.presentToast(
                    "Marked \(transitioned.count) \(label) read.",
                    undoAction: .setRead(transitioned, read: false)
                )
                self?.onLocalMutation?()
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func toggleFlag(_ entry: InboxEntry) {
        setFlag([entry.id], flagged: !entry.isFlagged)
    }

    func setFlag(_ ids: [Int64], flagged: Bool) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "alert" : "alerts"
        let msg = ids.count == 1
            ? (flagged ? "Alert flagged." : "Flag removed.")
            : (flagged ? "Flagged \(ids.count) \(label)." : "Removed flag from \(ids.count) \(label).")
        runMutation(toast: msg) { repo in
            try await repo.setFlag(ids, flagged: flagged)
        }
    }

    func toggleSaved(_ entry: InboxEntry) {
        setSaved([entry.id], saved: !entry.saved)
    }

    func setSaved(_ ids: [Int64], saved: Bool) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "alert" : "alerts"
        let msg = ids.count == 1
            ? (saved ? "Saved for later." : "Removed from Saved.")
            : (saved ? "Saved \(ids.count) \(label)." : "Removed \(ids.count) \(label) from Saved.")
        runMutation(toast: msg) { repo in
            try await repo.setSaved(ids, saved: saved)
        }
    }

    func hideAlert(_ entry: InboxEntry) {
        hideAlerts([entry.id])
    }

    func hideAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let msg = ids.count == 1 ? "Alert hidden." : "Hid \(ids.count) alerts."
        runMutation(toast: msg, undoAction: .restoreAlerts(ids)) { repo in
            try await repo.hideAlerts(ids)
        }
    }

    func restoreAlert(_ entry: InboxEntry) {
        restoreAlerts([entry.id])
    }

    func restoreAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let msg = ids.count == 1 ? "Alert restored." : "Restored \(ids.count) alerts."
        runMutation(toast: msg) { repo in
            try await repo.restoreAlerts(ids)
        }
    }

    func deleteAlert(_ item: HybridInboxItem) {
        deleteAlerts([item])
    }

    func deleteAlerts(_ targets: [HybridInboxItem]) {
        let ids = Array(Set(targets.flatMap(\.observationIDs)))
        guard !ids.isEmpty else { return }
        let count = targets.count
        let msg = count == 1 ? "Alert deleted permanently." : "Deleted \(count) alerts permanently."
        runMutation(toast: msg) { repo in
            _ = try await repo.deleteObservations(ids)
        }
    }

    func scheduleFollowUp(_ entry: InboxEntry, dueDate: Date) {
        let entryID = entry.id
        let dueAt = dueDate.timeIntervalSince1970
        runMutation(toast: "Follow-up scheduled.") { repo in
            try await repo.scheduleFollowUp(entryID, dueAt: dueAt)
        }
    }

    func scheduleFollowUps(_ ids: [Int64], preset: FollowUpSchedulePreset) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "follow-up" : "follow-ups"
        let dueAt = preset.targetDueAt()
        runMutation(toast: "Scheduled \(ids.count) \(label) for \(preset.title).") { repo in
            try await repo.scheduleFollowUps(ids, dueAt: dueAt)
        }
    }

    func completeFollowUp(_ entry: InboxEntry) {
        completeFollowUps([entry])
    }

    func completeFollowUps(_ entries: [InboxEntry]) {
        guard !entries.isEmpty else { return }
        let restorePoints = entries.compactMap { entry in
            entry.dueAt.map { FollowUpRestorePoint(id: entry.id, dueAt: $0) }
        }
        let ids = entries.map(\.id)
        let msg = ids.count == 1 ? "Follow-up completed." : "Completed \(ids.count) follow-ups."
        runMutation(
            toast: msg,
            undoAction: restorePoints.isEmpty ? nil : .rescheduleFollowUps(restorePoints)
        ) { repo in
            try await repo.completeFollowUps(ids)
        }
    }

    // MARK: - Hide Rules

    func addHideRule(app: String, field: InboxRuleMatch.Field, text: String) {
        addHideRules([InboxRuleMatch(app: app, field: field, text: text)])
    }

    func addHideRules(_ matches: [InboxRuleMatch]) {
        guard !matches.isEmpty else { return }
        let repo = repository
        Task { @MainActor [weak self] in
            do {
                let added = try await repo.addHideRules(matches)
                guard !added.isEmpty else { return }
                let msg = added.count == 1
                    ? "Hid matching \(added[0].app) alerts."
                    : "Added \(added.count) hide rules."
                self?.presentToast(msg, undoAction: .removeHideRules(added))
                self?.onLocalMutation?()
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func setHideRuleEnabled(_ match: InboxRuleMatch, enabled: Bool) {
        runMutation(toast: enabled ? "Hide rule resumed." : "Hide rule paused.") { repo in
            try await repo.setHideRuleEnabled(match, enabled: enabled)
        }
    }

    func removeHideRule(_ match: InboxRuleMatch) {
        runMutation(toast: "Hide rule removed.") { repo in
            try await repo.removeHideRule(match)
        }
    }

    func saveCustomHideRule(_ rule: CustomHideRule) {
        runMutation(toast: "Custom hide rule saved.") { repo in
            try await repo.saveCustomHideRule(rule)
        }
    }

    func setCustomHideRuleEnabled(_ rule: CustomHideRule, enabled: Bool) {
        let ruleID = rule.id
        runMutation(toast: enabled ? "Hide rule resumed." : "Hide rule paused.") { repo in
            try await repo.setCustomHideRuleEnabled(id: ruleID, enabled: enabled)
        }
    }

    func removeCustomHideRule(_ rule: CustomHideRule) {
        let ruleID = rule.id
        runMutation(toast: "Hide rule removed.") { repo in
            try await repo.removeCustomHideRule(id: ruleID)
        }
    }

    func previewCustomHideRuleDetails(
        _ rule: CustomHideRule,
        sampleLimit: Int = 3
    ) async -> Result<CustomHideRulePreview, Error> {
        do {
            let preview = try await repository.previewCustomHideRuleDetails(rule, sampleLimit: sampleLimit)
            return .success(preview)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Contacts Lookup Index

    func refreshContactsLookupIndex() async {
        let auth = IOSAppleContactsService.authorizationStatus()
        let repo = repository
        if auth.canReadContacts {
            let contacts: [AppleContactRecord] = await Task.detached(priority: .utility) {
                (try? IOSAppleContactsService.fetchLookupContacts()) ?? []
            }.value
            try? await repo.replaceAppleContactsLookupIndex(
                contacts: contacts,
                authState: auth.lookupAuthorizationState
            )
        } else {
            try? await repo.setAppleContactsLookupAuthState(auth.lookupAuthorizationState)
        }
    }

    @discardableResult
    func requestContactsAccessAndRefreshIndex() async -> IOSContactsAuthorizationState {
        let next = await IOSAppleContactsService.requestAccess()
        await refreshContactsLookupIndex()
        return next
    }
}
