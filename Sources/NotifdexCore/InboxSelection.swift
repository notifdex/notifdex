import Foundation

/// Standard snooze / reschedule presets for open follow-ups.
public enum FollowUpSnoozePreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case tomorrow
    case nextWeek

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }

    /// Computes the target due timestamp (9:00 AM local time, 1 or 7 days from today).
    public func targetDueAt(from now: Date = .now, calendar: Calendar = .current) -> Double {
        let days = self == .tomorrow ? 1 : 7
        let startOfToday = calendar.startOfDay(for: now)
        if let nextDay = calendar.date(byAdding: .day, value: days, to: startOfToday),
           let nineAM = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextDay) {
            return nineAM.timeIntervalSince1970
        }
        return now.addingTimeInterval(Double(days) * 86_400).timeIntervalSince1970
    }
}

/// Quick follow-up scheduling presets for Inbox, Flagged, Saved, and People alerts.
public enum FollowUpSchedulePreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case today
    case tomorrow
    case nextWeek

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }

    /// Computes the target due timestamp:
    /// - `.today`: 5:00 PM local time today when still earlier in the day, otherwise `now` (stays on today).
    /// - `.tomorrow` / `.nextWeek`: 9:00 AM local time +1 or +7 days (matching `FollowUpSnoozePreset`).
    public func targetDueAt(from now: Date = .now, calendar: Calendar = .current) -> Double {
        switch self {
        case .today:
            let startOfToday = calendar.startOfDay(for: now)
            if let fivePM = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: startOfToday),
               now < fivePM {
                return fivePM.timeIntervalSince1970
            }
            return now.timeIntervalSince1970
        case .tomorrow:
            return FollowUpSnoozePreset.tomorrow.targetDueAt(from: now, calendar: calendar)
        case .nextWeek:
            return FollowUpSnoozePreset.nextWeek.targetDueAt(from: now, calendar: calendar)
        }
    }
}

/// Summarizes the aggregate state and available bulk actions for a set of
/// targeted inbox alerts (either the active multi-selection or a single
/// right-clicked unselected item).
public struct InboxBulkActionSummary: Equatable, Sendable {
    public let ids: [Int64]
    public let unreadCount: Int
    public let readCount: Int
    public let flaggedCount: Int
    public let unflaggedCount: Int
    public let savedCount: Int
    public let unsavedCount: Int
    public let individuallyHiddenIDs: [Int64]
    public let openFollowUpIDs: [Int64]
    public let titleHideRules: [InboxRuleMatch]
    public let bodyHideRules: [InboxRuleMatch]

    public init(entries: [InboxEntry]) {
        var seen = Set<Int64>()
        var uniqueEntries: [InboxEntry] = []
        uniqueEntries.reserveCapacity(entries.count)
        for entry in entries where seen.insert(entry.id).inserted {
            uniqueEntries.append(entry)
        }
        self.ids = uniqueEntries.map(\.id)
        var unread = 0
        var read = 0
        var flagged = 0
        var unflagged = 0
        var saved = 0
        var unsaved = 0
        var hiddenIDs: [Int64] = []
        var followUpIDs: [Int64] = []
        var seenTitleRules = Set<InboxRuleMatch>()
        var titleRules: [InboxRuleMatch] = []
        var seenBodyRules = Set<InboxRuleMatch>()
        var bodyRules: [InboxRuleMatch] = []
        for entry in uniqueEntries {
            if entry.isRead { read += 1 } else { unread += 1 }
            if entry.isFlagged { flagged += 1 } else { unflagged += 1 }
            if entry.saved { saved += 1 } else { unsaved += 1 }
            if entry.individuallyHidden { hiddenIDs.append(entry.id) }
            if entry.dueAt != nil, !entry.done { followUpIDs.append(entry.id) }
            if entry.app != "Unknown app" {
                if !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let rule = InboxRuleMatch(app: entry.app, field: .title, text: entry.title)
                    if seenTitleRules.insert(rule).inserted { titleRules.append(rule) }
                }
                if !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let rule = InboxRuleMatch(app: entry.app, field: .body, text: entry.body)
                    if seenBodyRules.insert(rule).inserted { bodyRules.append(rule) }
                }
            }
        }
        self.unreadCount = unread
        self.readCount = read
        self.flaggedCount = flagged
        self.unflaggedCount = unflagged
        self.savedCount = saved
        self.unsavedCount = unsaved
        self.individuallyHiddenIDs = hiddenIDs
        self.openFollowUpIDs = followUpIDs
        self.titleHideRules = titleRules
        self.bodyHideRules = bodyRules
    }

    public var count: Int { ids.count }
    public var isEmpty: Bool { ids.isEmpty }
    public var isSingle: Bool { count == 1 }
    public var isMultiple: Bool { count > 1 }
    public var openFollowUpCount: Int { openFollowUpIDs.count }

    public var canMarkRead: Bool { unreadCount > 0 }
    public var canMarkUnread: Bool { readCount > 0 }
    public var canFlag: Bool { unflaggedCount > 0 }
    public var canUnflag: Bool { flaggedCount > 0 }
    public var canSave: Bool { unsavedCount > 0 }
    public var canUnsave: Bool { savedCount > 0 }
    public var canRestore: Bool { !individuallyHiddenIDs.isEmpty }
    public var canMarkDone: Bool { !openFollowUpIDs.isEmpty }
    public var canSnooze: Bool { !openFollowUpIDs.isEmpty }
    public var canHideByTitle: Bool { !titleHideRules.isEmpty }
    public var canHideByBody: Bool { !bodyHideRules.isEmpty }

    public var markReadTitle: String {
        isSingle ? "Mark Read" : "Mark \(count) as Read"
    }

    public var markUnreadTitle: String {
        isSingle ? "Mark Unread" : "Mark \(count) as Unread"
    }

    public var flagTitle: String {
        isSingle ? "Flag Alert" : "Flag \(count) Alerts"
    }

    public var unflagTitle: String {
        isSingle ? "Remove Flag" : "Remove Flag from \(count) Alerts"
    }

    public var saveTitle: String {
        isSingle ? "Save for Later" : "Save \(count) Alerts"
    }

    public var unsaveTitle: String {
        isSingle ? "Remove from Saved" : "Remove \(count) from Saved"
    }

    public var hideTitle: String {
        isSingle ? "Hide Alert" : "Hide \(count) Alerts"
    }

    public var hideByTitleTitle: String {
        titleHideRules.count == 1
            ? "Hide All with This Title"
            : "Hide All Matching These \(titleHideRules.count) Titles"
    }

    public var hideByBodyTitle: String {
        bodyHideRules.count == 1
            ? "Hide All with This Body"
            : "Hide All Matching These \(bodyHideRules.count) Bodies"
    }

    public var restoreTitle: String {
        let restoreCount = individuallyHiddenIDs.count
        return restoreCount == 1 ? "Restore Alert" : "Restore \(restoreCount) Alerts"
    }

    public var markDoneTitle: String {
        openFollowUpCount == 1 ? "Mark Done" : "Mark \(openFollowUpCount) Done"
    }

    public var snoozeTitle: String {
        openFollowUpCount == 1 ? "Snooze" : "Snooze \(openFollowUpCount) Follow-ups"
    }

    public var rescheduleTitle: String {
        openFollowUpCount == 1 ? "Reschedule" : "Reschedule \(openFollowUpCount) Follow-ups"
    }

    public var followUpMenuTitle: String {
        isSingle ? "Follow Up" : "Follow Up \(count) Alerts"
    }

    public var scheduleTitle: String {
        if isSingle {
            return openFollowUpCount == 1 ? "Reschedule" : "Add Follow-up"
        }
        return openFollowUpCount == count ? "Reschedule \(count) Follow-ups" : "Schedule \(count) Alerts"
    }

    /// Smart target state for compact single-button toggles (e.g., floating bar):
    /// applies the state when any selected item lacks it, otherwise removes it.
    public var bulkReadTarget: Bool { unreadCount > 0 }
    public var bulkFlagTarget: Bool { unflaggedCount > 0 }
    public var bulkSaveTarget: Bool { unsavedCount > 0 }
}

/// Gmail-style quick selection presets for the Select-All dropdown menu.
public enum InboxSelectionPreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case all
    case none
    case unread
    case read
    case flagged

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .none: "None"
        case .unread: "Unread"
        case .read: "Read"
        case .flagged: "Flagged"
        }
    }

    public func matchingIDs(in entries: [InboxEntry]) -> Set<Int64> {
        switch self {
        case .all: Set(entries.map(\.id))
        case .none: []
        case .unread: Set(entries.filter { !$0.isRead }.map(\.id))
        case .read: Set(entries.filter(\.isRead).map(\.id))
        case .flagged: Set(entries.filter(\.isFlagged).map(\.id))
        }
    }
}

/// Pure helpers for deterministic multi-select reconciliation in the alert list.
public enum InboxSelectionState {
    /// Gmail-style master checkbox toggle: if any visible alert is currently selected
    /// (partial or full), clicking clears selection; if none are selected, it selects all visible.
    public static func toggledSelectAll(
        current: Set<Int64>,
        visibleIDs: Set<Int64>
    ) -> Set<Int64> {
        guard !visibleIDs.isEmpty else { return [] }
        return current.intersection(visibleIDs).isEmpty ? visibleIDs : []
    }

    /// Toggles a row checkbox, or extends the checked range from `anchorID` to `clickedID`
    /// when `extendingRange` (Shift+Click) is true and both endpoints exist in `orderedIDs`.
    public static func toggledCheckboxSelection(
        current: Set<Int64>,
        clickedID: Int64,
        anchorID: Int64?,
        orderedIDs: [Int64],
        extendingRange: Bool
    ) -> (selection: Set<Int64>, nextAnchor: Int64?) {
        if extendingRange,
           let anchorID,
           let startIndex = orderedIDs.firstIndex(of: anchorID),
           let endIndex = orderedIDs.firstIndex(of: clickedID) {
            let lower = min(startIndex, endIndex)
            let upper = max(startIndex, endIndex)
            var next = current
            for id in orderedIDs[lower...upper] {
                next.insert(id)
            }
            return (next, clickedID)
        }
        var next = current
        if next.contains(clickedID) {
            next.remove(clickedID)
            return (next, next.isEmpty ? nil : anchorID)
        } else {
            next.insert(clickedID)
            return (next, clickedID)
        }
    }

    /// Auto-mark-read only fires when a single alert is selected outside checkbox batch-selection mode.
    public static func autoMarkReadID(
        for selection: Set<Int64>,
        isCheckboxSelectionMode: Bool = false
    ) -> Int64? {
        guard !isCheckboxSelectionMode else { return nil }
        return selection.count == 1 ? selection.first : nil
    }

    /// Removes marked-read alert IDs from selection when they leave the Unread view.
    /// IDs present in `retainedIDs` stay visible in the current Unread session and keep selection.
    public static func pruningAfterMarkingRead(
        selection: Set<Int64>,
        markedReadIDs: [Int64],
        readFilter: InboxQuery.ReadFilter,
        retainedIDs: Set<Int64> = []
    ) -> Set<Int64> {
        guard readFilter == .unread, !selection.isEmpty, !markedReadIDs.isEmpty else { return selection }
        let removable = Set(markedReadIDs).subtracting(retainedIDs)
        guard !removable.isEmpty else { return selection }
        return selection.subtracting(removable)
    }

    /// Formats a concise, scope-aware label for the "Mark all read" header action.
    public static func markAllReadButtonTitle(
        unreadCount: Int,
        app: String?,
        search: String
    ) -> String {
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            return "Mark \(unreadCount) matching read"
        }
        if let app, !app.isEmpty {
            return "Mark \(unreadCount) \(app) read"
        }
        return "Mark all read (\(unreadCount))"
    }

    /// Returns the active bulk-action target IDs: persistent checkbox selections
    /// take priority over `List` focus; when no rows are checked, multi-row `List`
    /// selections (e.g., Cmd/Shift+Click) remain active for bulk actions.
    public static func activeBulkSelectionIDs(
        checkedIDs: Set<Int64>,
        listSelectionIDs: Set<Int64>
    ) -> Set<Int64> {
        if !checkedIDs.isEmpty {
            return checkedIDs
        }
        return listSelectionIDs.count > 1 ? listSelectionIDs : []
    }

    /// Resolves right-click context menu targets: when checkboxes are checked,
    /// right-clicking any row targets the checked batch; right-clicking empty list
    /// space returns empty; when nothing is checked, falls back to `clickedIDs`.
    public static func contextMenuTargetIDs(
        clickedIDs: Set<Int64>,
        checkedIDs: Set<Int64>
    ) -> Set<Int64> {
        guard !clickedIDs.isEmpty else { return [] }
        if !checkedIDs.isEmpty {
            return checkedIDs
        }
        return clickedIDs
    }

    /// Reconciles a SwiftUI `List(selection:)` update against persistent `checkedIDs`.
    /// Non-checkbox clicks (single-row clicks, misclicks, or empty-space clicks) update
    /// `listSelection` without ever wiping `checkedIDs`. `Cmd+A` on a multi-row list
    /// while items are already checked promotes all visible rows into `checkedIDs`.
    public static func reconciledListClick(
        currentChecked: Set<Int64>,
        currentListSelection: Set<Int64>,
        proposedListSelection: Set<Int64>,
        visibleIDs: Set<Int64>,
        retainsSingleMissingRow: Bool
    ) -> (checked: Set<Int64>, listSelection: Set<Int64>) {
        if !currentChecked.isEmpty,
           proposedListSelection.count > 1,
           proposedListSelection == visibleIDs {
            return (checked: visibleIDs, listSelection: currentListSelection)
        }
        let nextListSelection = reconciledSelection(
            current: currentListSelection,
            proposed: proposedListSelection,
            visibleIDs: visibleIDs,
            retainsSingleMissingRow: retainsSingleMissingRow
        )
        return (checked: currentChecked, listSelection: nextListSelection)
    }

    /// Preserves the open single-alert detail in Inbox/Flagged when SwiftUI
    /// clears selection because that row just left the filtered list (e.g., an
    /// unread alert marked read under the Unread filter). Explicit clears while
    /// the row is visible, or any multi-selection change, are accepted as-is.
    public static func reconciledSelection(
        current: Set<Int64>,
        proposed: Set<Int64>,
        visibleIDs: Set<Int64>,
        retainsSingleMissingRow: Bool
    ) -> Set<Int64> {
        if proposed.isEmpty,
           retainsSingleMissingRow,
           current.count == 1,
           let single = current.first,
           !visibleIDs.contains(single) {
            return current
        }
        return proposed
    }

    /// Removes selected alert IDs whose app section is currently collapsed.
    public static func pruningCollapsed(
        selection: Set<Int64>,
        entries: [InboxEntry],
        presentation: InboxPresentation
    ) -> Set<Int64> {
        guard !selection.isEmpty else { return selection }
        let collapsedIDs = Set(entries.compactMap { entry in
            presentation.isExpanded(entry.app) ? nil : entry.id
        })
        return selection.subtracting(collapsedIDs)
    }

    /// Removes selected alert IDs that are no longer present in the visible list
    /// (for example, follow-ups that left Today after being marked done or snoozed).
    public static func pruningUnavailable(
        selection: Set<Int64>,
        visibleIDs: Set<Int64>
    ) -> Set<Int64> {
        guard !selection.isEmpty else { return selection }
        return selection.intersection(visibleIDs)
    }

    /// Resolves a set of targeted IDs against visible entries in list display order.
    public static func resolveTargets(
        ids: Set<Int64>,
        visibleEntries: [InboxEntry]
    ) -> [InboxEntry] {
        guard !ids.isEmpty else { return [] }
        return visibleEntries.filter { ids.contains($0.id) }
    }
}

/// Tracks recently-read alert IDs that should remain visible in the Unread tab
/// until the user navigates away or explicitly refreshes/clears the view.
public struct UnreadSessionRetention: Equatable, Sendable {
    public private(set) var pinnedIDs: Set<Int64>

    public init(pinnedIDs: Set<Int64> = []) {
        self.pinnedIDs = pinnedIDs
    }

    public var isEmpty: Bool { pinnedIDs.isEmpty }

    /// Records an alert (and any cross-device twin IDs) as pinned when opened in the Unread tab.
    public mutating func retainOpened(
        _ ids: [Int64],
        readFilter: InboxQuery.ReadFilter,
        hasTriageControls: Bool
    ) {
        guard hasTriageControls, readFilter == .unread, !ids.isEmpty else { return }
        pinnedIDs.formUnion(ids)
    }

    /// Returns the pinned IDs that apply to the current query.
    public func activePinnedIDs(
        readFilter: InboxQuery.ReadFilter,
        hasTriageControls: Bool
    ) -> Set<Int64> {
        guard hasTriageControls, readFilter == .unread else { return [] }
        return pinnedIDs
    }

    /// Removes specific IDs (e.g., after bulk-clearing an app section or multi-select mark-read).
    public mutating func remove(_ ids: some Sequence<Int64>) {
        pinnedIDs.subtract(ids)
    }

    /// Clears all pinned IDs (on tab switch, mode switch, manual refresh, or mark-all-read).
    public mutating func clear() {
        pinnedIDs.removeAll()
    }
}
