#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore
import NotifdexMac

extension WorkflowView {
    var feed: some View {
        VStack(spacing: 6) {
            if model.mode == .inbox && appModel.shouldShowOnboardingChecklist {
                OnboardingChecklistView(appModel: appModel, model: model, tokens: themeTokens)
            }
            if model.mode == .people && model.peopleDisplayMode == .map {
                PeopleMapView(model: model, tokens: themeTokens, ready: ready)
            } else if model.mode == .people {
                peopleDirectoryPane
            } else {
                triageActionStrip
                entryList
                if model.visibleEntries.count > model.limit {
                    if model.limit < 1000 { Button("Show more") { model.loadMore() } }
                    else { Text("Refine search to see more results.").font(.caption) }
                }
            }
        }
    }

    func filterBar(includeSearch: Bool) -> some View {
        let tokens = themeTokens
        return HStack(spacing: 12) {
            if model.mode.hasTriageControls {
                HStack(spacing: 16) {
                    readFilterTab("All", filter: .all, tokens: tokens)
                    readFilterTab("Unread", filter: .unread, tokens: tokens)
                    readFilterTab("Read", filter: .read, tokens: tokens)
                }

                Menu("Sort & group") {
                    Picker("Group by", selection: $model.inboxPresentation.order) {
                        Text("None").tag(InboxPresentation.Order.recent)
                        Text("App").tag(InboxPresentation.Order.byApp)
                    }
                    Picker("Sort", selection: $model.captureOrder) {
                        Text("Newest first").tag(InboxQuery.Order.newestFirst)
                        Text("Oldest first").tag(InboxQuery.Order.oldestFirst)
                    }
                }
                .fixedSize()
            }
            if model.mode.hasTriageControls || model.mode == .saved || model.mode == .hidden {
                let categories = Set(apps.map { $0 == "Twitter" ? "X" : ($0.isEmpty ? "Unknown app" : $0) }).sorted()
                Picker("App", selection: $model.app) {
                    Text("All apps").tag(nil as String?)
                    ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .fixedSize()
            }
            if model.mode == .today {
                Menu("Sort & group") {
                    Picker("Group by", selection: $model.todayPresentation.order) {
                        Text("None").tag(InboxPresentation.Order.recent)
                        Text("App").tag(InboxPresentation.Order.byApp)
                    }
                    Picker("Sort", selection: $model.todayOrder) {
                        Text("Soonest due first").tag(InboxQuery.Order.oldestFirst)
                        Text("Latest due first").tag(InboxQuery.Order.newestFirst)
                    }
                }
                .fixedSize()

                if !model.workspaces.isEmpty {
                    Picker("Workspace", selection: $model.todayWorkspaceID) {
                        Text("All Workspaces").tag(nil as String?)
                        ForEach(model.workspaces) { workspace in
                            Text(workspace.name).tag(Optional(workspace.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 165)
                    .help("Filter Today follow-ups by workspace")
                    .onChange(of: model.todayWorkspaceID) { _, _ in
                        model.selected = nil
                    }
                }
            }
            if model.mode == .people {
                let activePerson = model.visiblePeople.first(where: { $0.id == model.person })
                Picker("People view", selection: $model.peopleDisplayMode) {
                    ForEach(PeopleDisplayMode.allCases) { displayMode in
                        Label(displayMode.rawValue, systemImage: displayMode.symbol).tag(displayMode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Switch between People alert list and interactive Relationship Map")
                Picker("Workspace", selection: $model.workspaceID) {
                    Text("All People").tag(nil as String?)
                    ForEach(model.workspaces) { workspace in
                        Text(workspace.name).tag(Optional(workspace.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 145)
                .onChange(of: model.workspaceID) { _, _ in model.selected = nil }
                Button { model.openWorkspaceEditor() } label: {
                    Label("New workspace", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .help("Create a workspace")
                .disabled(!ready || model.busy)
                if model.peopleDisplayMode == .list {
                    Menu {
                        Picker("Sort contacts", selection: $model.peopleDirectoryOrder) {
                            ForEach(PeopleDirectoryOrder.allCases) { order in
                                Label(order.title, systemImage: order.symbol).tag(order)
                            }
                        }
                    } label: {
                        Label(model.peopleDirectoryOrder.title, systemImage: model.peopleDirectoryOrder.symbol)
                            .font(.caption.weight(.medium))
                    }
                    .fixedSize()
                    .help("Sort and group contacts")
                }
                Button {
                    model.openPeopleSwitcherPopover()
                } label: {
                    HStack(spacing: 6) {
                        if let activePerson {
                            PersonMonogram(name: activePerson.name, size: 18, tokens: tokens, prominent: true)
                            Text(activePerson.name)
                                .lineLimit(1)
                        } else {
                            Image(systemName: "person.2")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("Choose a person")
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                .disabled(!ready || model.busy)
                .help("Search and switch people")
                .popover(isPresented: $model.showingPeopleSwitcherPopover, arrowEdge: .bottom) {
                    SearchablePersonPopoverView(model: model, purpose: .switchPerson, tokens: tokens, ready: ready)
                }
                Menu("Templates") {
                    Button("Apply Founder Outreach") {
                        if let person = model.person { model.applyFounderOutreach(to: person) }
                    }
                }
                .fixedSize()
                .disabled(!ready || model.busy || model.person == nil || model.cardID != model.person)
                Button {
                    model.openAppleContactsSync()
                } label: {
                    Label("Sync Contacts", systemImage: "person.crop.circle.badge.checkmark")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                .disabled(!ready || model.busy)
                .help("Sync contacts from Apple Contacts")
                Button {
                    model.openNewPersonPopover(for: nil, inPeopleBar: true)
                } label: {
                    Label("New Person", systemImage: "person.badge.plus")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(!ready || model.busy)
                .help("Create a new person card")
                .popover(isPresented: $model.showingPeopleNewPersonPopover, arrowEdge: .bottom) {
                    NewPersonPopoverView(
                        model: model,
                        platforms: handlePlatforms(including: model.newPersonPlatform),
                        tokens: tokens,
                        ready: ready
                    )
                }
            }
            Spacer(minLength: 8)
            if includeSearch {
                searchField(tokens: tokens)
            }
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
        }
    }

    var entryList: some View {
        let rows = Array(model.visibleEntries.prefix(model.limit))
        let presentation = model.activePresentation
        // SwiftUI may clear a selection when its row leaves the list. Keep the
        // single-alert detail open in Inbox and Flagged until the user chooses
        // another item or presses Escape.
        let visibleIDs = Set(rows.map(\.id))
        let selection = Binding<Set<Int64>>(
            get: { model.selectedIDs.intersection(visibleIDs) },
            set: { next in
                let reconciled = InboxSelectionState.reconciledListClick(
                    currentChecked: model.checkedIDs,
                    currentListSelection: model.selectedIDs,
                    proposedListSelection: next,
                    visibleIDs: visibleIDs,
                    retainsSingleMissingRow: model.mode.hasTriageControls
                )
                if reconciled.checked != model.checkedIDs {
                    model.checkedIDs = reconciled.checked
                    model.lastCheckedAnchorID = nil
                }
                if reconciled.listSelection != model.selectedIDs {
                    model.selectedIDs = reconciled.listSelection
                }
            }
        )
        return InboxScrollToTopContainer(
            resetKey: "\(model.mode.rawValue)-\(model.readFilter)-\(model.app ?? "")",
            hasRows: !rows.isEmpty,
            tokens: themeTokens,
            reduceMotion: reduceMotion
        ) {
            List(selection: selection) {
                ForEach(presentation.sections(for: rows), id: \.app) { section in
                    if let app = section.app {
                        Section {
                            if section.expanded { listedRows(section.rows) }
                        } header: {
                            if model.mode.hasTriageControls || model.mode == .today {
                                appSectionHeader(app: app, section: section)
                            } else {
                                Text(app)
                            }
                        }
                    } else {
                        listedRows(section.rows)
                    }
                }
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                alertContextMenu(for: ids, rows: rows)
            }
            .onKeyPress(.escape) {
                guard !model.checkedIDs.isEmpty || !model.selectedIDs.isEmpty || (model.mode == .people && !model.inspectorPane.isDismissed) else {
                    return .ignored
                }
                model.dismissInspector()
                return .handled
            }
            .notifdexSurface(.inboxList)
            .overlay {
                if rows.isEmpty {
                    if ready, model.mode == .today, let workspaceName = model.activeTodayWorkspaceName {
                        VStack(spacing: 8) {
                            Text("No open follow-ups in \(workspaceName)")
                                .foregroundStyle(.secondary)
                            Button("Show All Workspaces") {
                                model.todayWorkspaceID = nil
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        }
                    } else {
                        Text(ready ? "No matching alerts" : "Opening inbox…").foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func alertContextMenu(for ids: Set<Int64>, rows: [InboxEntry]) -> some View {
        let effectiveIDs = InboxSelectionState.contextMenuTargetIDs(
            clickedIDs: ids,
            checkedIDs: model.checkedIDs
        )
        let targets = InboxSelectionState.resolveTargets(ids: effectiveIDs, visibleEntries: rows)
        let summary = InboxBulkActionSummary(entries: targets)
        if summary.isSingle, let entry = targets.first {
            if model.mode == .today, summary.canMarkDone {
                Button(summary.markDoneTitle) {
                    model.completeFollowUps(summary.openFollowUpIDs)
                }
                .disabled(!ready || model.busy)
                Menu(summary.snoozeTitle) {
                    ForEach(FollowUpSnoozePreset.allCases) { preset in
                        Button(preset.title) {
                            model.snoozeFollowUps(summary.openFollowUpIDs, preset: preset)
                        }
                    }
                }
                .disabled(!ready || model.busy)
                Divider()
            }
            if model.mode != .hidden && InboxDestination.canOpen(entry.app) {
                Button("Open in \(entry.app)") { model.open(entry) }
                Divider()
            }
            Button(entry.isRead ? "Mark Unread" : "Mark Read") {
                model.setRead([entry.id], read: !entry.isRead)
            }
            .disabled(!ready || model.busy)
            Button(entry.isFlagged ? "Remove Flag" : "Flag Alert") {
                model.setFlag([entry.id], flagged: !entry.isFlagged)
            }
            .disabled(!ready || model.busy)
            Button(entry.saved ? "Remove from Saved" : "Save for Later") {
                model.setSaved([entry.id], saved: !entry.saved)
            }
            .disabled(!ready || model.busy)
            if model.mode != .today && model.mode != .hidden {
                Divider()
                Menu(summary.followUpMenuTitle) {
                    ForEach(FollowUpSchedulePreset.allCases) { preset in
                        Button(preset.title) {
                            model.scheduleFollowUps([entry.id], preset: preset)
                        }
                    }
                }
                .disabled(!ready || model.busy)
                if summary.canMarkDone {
                    Button(summary.markDoneTitle) {
                        model.completeFollowUps(summary.openFollowUpIDs)
                    }
                    .disabled(!ready || model.busy)
                }
            }
            Divider()
            if model.mode == .hidden {
                if entry.individuallyHidden {
                    Button("Restore Alert") { model.restoreAlerts([entry.id]) }
                        .disabled(!ready || model.busy)
                }
                if entry.titleFiltered {
                    Button("Remove Matching Title Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .title, text: entry.title)))
                    }
                    .disabled(!ready || model.busy)
                }
                if entry.bodyFiltered {
                    Button("Remove Matching Body Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .body, text: entry.body)))
                    }
                    .disabled(!ready || model.busy)
                }
                if entry.appFiltered {
                    Button("Remove \(entry.app) App Hide Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .app, text: entry.app)))
                    }
                    .disabled(!ready || model.busy)
                }
                if entry.customRuleFiltered {
                    Button("Manage Custom Hide Rules…") {
                        model.openHideRulesManager()
                    }
                    .disabled(!ready || model.busy)
                }
            } else {
                Button("Hide Alert") { model.hideAlerts([entry.id]) }
                    .disabled(!ready || model.busy)
                if summary.canHideByTitle {
                    Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                        .disabled(!ready || model.busy)
                }
                if summary.canHideByBody {
                    Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                        .disabled(!ready || model.busy)
                }
                Button("Create Hide Rule…") {
                    model.openNewCustomHideRule(prefilledFrom: entry, knownApps: apps)
                }
                .disabled(!ready || model.busy)
            }
        } else if summary.isMultiple {
            Section("\(summary.count) Alerts Selected") {
                if model.mode == .today, summary.canMarkDone {
                    Button(summary.markDoneTitle) {
                        model.completeFollowUps(summary.openFollowUpIDs)
                    }
                    .disabled(!ready || model.busy)
                    Menu(summary.snoozeTitle) {
                        ForEach(FollowUpSnoozePreset.allCases) { preset in
                            Button(preset.title) {
                                model.snoozeFollowUps(summary.openFollowUpIDs, preset: preset)
                            }
                        }
                    }
                    .disabled(!ready || model.busy)
                    Divider()
                }
                if summary.canMarkRead {
                    Button(summary.markReadTitle) { model.setRead(summary.ids, read: true) }
                        .disabled(!ready || model.busy)
                }
                if summary.canMarkUnread {
                    Button(summary.markUnreadTitle) { model.setRead(summary.ids, read: false) }
                        .disabled(!ready || model.busy)
                }
            }
            Divider()
            if summary.canFlag {
                Button(summary.flagTitle) { model.setFlag(summary.ids, flagged: true) }
                    .disabled(!ready || model.busy)
            }
            if summary.canUnflag {
                Button(summary.unflagTitle) { model.setFlag(summary.ids, flagged: false) }
                    .disabled(!ready || model.busy)
            }
            if summary.canSave {
                Button(summary.saveTitle) { model.setSaved(summary.ids, saved: true) }
                    .disabled(!ready || model.busy)
            }
            if summary.canUnsave {
                Button(summary.unsaveTitle) { model.setSaved(summary.ids, saved: false) }
                    .disabled(!ready || model.busy)
            }
            if model.mode != .today && model.mode != .hidden {
                Divider()
                Menu(summary.followUpMenuTitle) {
                    ForEach(FollowUpSchedulePreset.allCases) { preset in
                        Button(preset.title) {
                            model.scheduleFollowUps(summary.ids, preset: preset)
                        }
                    }
                }
                .disabled(!ready || model.busy)
                if summary.canMarkDone {
                    Button(summary.markDoneTitle) {
                        model.completeFollowUps(summary.openFollowUpIDs)
                    }
                    .disabled(!ready || model.busy)
                }
            }
            Divider()
            if model.mode == .hidden {
                if summary.canRestore {
                    Button(summary.restoreTitle) { model.restoreAlerts(summary.individuallyHiddenIDs) }
                        .disabled(!ready || model.busy)
                }
            } else {
                Button(summary.hideTitle) { model.hideAlerts(summary.ids) }
                    .disabled(!ready || model.busy)
                if summary.canHideByTitle {
                    Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                        .disabled(!ready || model.busy)
                }
                if summary.canHideByBody {
                    Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                        .disabled(!ready || model.busy)
                }
            }
        }
    }

    private func appSectionHeader(app: String, section: InboxPresentation.Section) -> some View {
        AppSectionHeaderView(
            app: app,
            section: section,
            tokens: themeTokens,
            reduceMotion: reduceMotion,
            interactionsEnabled: ready && !model.busy,
            onToggle: { model.toggleAppSection(app) },
            onMarkRead: { model.markAppSectionRead(app) }
        )
    }

    private var triageActionStrip: some View {
        let tokens = themeTokens
        let visibleRows = Array(model.visibleEntries.prefix(model.limit))
        let visibleIDs = Set(visibleRows.map(\.id))
        let allVisibleSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: model.bulkSelectionIDs)
        let summary = model.selectedBulkSummary
        let canMarkAllScopedRead = model.supportsScopedMarkAllRead
            && (!model.mode.hasTriageControls || model.readFilter != .read)
            && model.scopedUnreadCount > 0
        let showPaginationBridge = model.isMultiSelecting
            && allVisibleSelected
            && model.visibleEntries.count > model.limit
            && canMarkAllScopedRead
            && model.scopedUnreadCount > model.limit

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                selectAllCheckboxButton(tokens: tokens)

                if model.isMultiSelecting {
                    Text("\(summary.count) selected")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)

                    Button {
                        model.clearSelection()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Clear selection (Esc)")
                    .accessibilityLabel("Clear selection")
                    .disabled(model.busy)

                    Divider().frame(height: 13)

                    if model.mode == .today, summary.canMarkDone {
                        Button {
                            model.completeFollowUps(summary.openFollowUpIDs)
                        } label: {
                            Label("Done", systemImage: "checkmark.circle")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .help(summary.markDoneTitle)
                        .disabled(!ready || model.busy)

                        Menu {
                            ForEach(FollowUpSnoozePreset.allCases) { preset in
                                Button(preset.title) {
                                    model.snoozeFollowUps(summary.openFollowUpIDs, preset: preset)
                                }
                            }
                        } label: {
                            Label("Snooze", systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help(summary.snoozeTitle)
                        .disabled(!ready || model.busy)

                        Divider().frame(height: 13)
                    }

                    if model.mode == .hidden, summary.canRestore {
                        Button {
                            model.restoreAlerts(summary.individuallyHiddenIDs)
                        } label: {
                            Label("Restore", systemImage: "arrow.uturn.backward")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .help(summary.restoreTitle)
                        .disabled(!ready || model.busy)
                    }

                    if model.mode == .saved {
                        Button {
                            model.setSaved(summary.ids, saved: summary.bulkSaveTarget)
                        } label: {
                            Label(
                                summary.bulkSaveTarget ? "Save" : "Unsave",
                                systemImage: summary.bulkSaveTarget ? "bookmark" : "bookmark.slash"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .help(summary.bulkSaveTarget ? summary.saveTitle : summary.unsaveTitle)
                        .disabled(!ready || model.busy || summary.isEmpty)
                    }

                    if summary.canMarkRead && summary.canMarkUnread {
                        Menu {
                            Button(summary.markReadTitle) {
                                model.setRead(summary.ids, read: true)
                            }
                            Button(summary.markUnreadTitle) {
                                model.setRead(summary.ids, read: false)
                            }
                        } label: {
                            Label("Read", systemImage: "envelope.open")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Mark selected alerts read or unread")
                        .disabled(!ready || model.busy || summary.isEmpty)
                    } else {
                        Button {
                            model.setRead(summary.ids, read: summary.bulkReadTarget)
                        } label: {
                            Label(
                                summary.bulkReadTarget ? "Read" : "Unread",
                                systemImage: summary.bulkReadTarget ? "envelope.open" : "envelope.badge"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .help(summary.bulkReadTarget ? summary.markReadTitle : summary.markUnreadTitle)
                        .disabled(!ready || model.busy || summary.isEmpty)
                    }

                    Button {
                        model.setFlag(summary.ids, flagged: summary.bulkFlagTarget)
                    } label: {
                        Label(
                            summary.bulkFlagTarget ? "Flag" : "Unflag",
                            systemImage: summary.bulkFlagTarget ? "flag" : "flag.slash"
                        )
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .help(summary.bulkFlagTarget ? summary.flagTitle : summary.unflagTitle)
                    .disabled(!ready || model.busy || summary.isEmpty)

                    if model.mode != .saved {
                        Button {
                            model.setSaved(summary.ids, saved: summary.bulkSaveTarget)
                        } label: {
                            Label(
                                summary.bulkSaveTarget ? "Save" : "Unsave",
                                systemImage: summary.bulkSaveTarget ? "bookmark" : "bookmark.slash"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .help(summary.bulkSaveTarget ? summary.saveTitle : summary.unsaveTitle)
                        .disabled(!ready || model.busy || summary.isEmpty)
                    }

                    if model.mode != .today && model.mode != .hidden {
                        Menu {
                            ForEach(FollowUpSchedulePreset.allCases) { preset in
                                Button(preset.title) {
                                    model.scheduleFollowUps(summary.ids, preset: preset)
                                }
                            }
                            if summary.canMarkDone {
                                Divider()
                                Button(summary.markDoneTitle) {
                                    model.completeFollowUps(summary.openFollowUpIDs)
                                }
                            }
                        } label: {
                            Label("Follow Up", systemImage: "calendar.badge.plus")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help(summary.followUpMenuTitle)
                        .disabled(!ready || model.busy || summary.isEmpty)
                    }

                    if model.mode != .hidden {
                        Menu {
                            Button(summary.hideTitle) {
                                model.hideAlerts(summary.ids)
                            }
                            if summary.canHideByTitle || summary.canHideByBody {
                                Divider()
                            }
                            if summary.canHideByTitle {
                                Button(summary.hideByTitleTitle) {
                                    model.reviewHideRules(summary.titleHideRules)
                                }
                            }
                            if summary.canHideByBody {
                                Button(summary.hideByBodyTitle) {
                                    model.reviewHideRules(summary.bodyHideRules)
                                }
                            }
                            Divider()
                            Button("Create hide rule…") {
                                model.openNewCustomHideRule(prefilledFrom: model.selectedEntries, knownApps: apps)
                            }
                            Button("Manage hide rules…") {
                                model.openHideRulesManager()
                            }
                        } label: {
                            Label("Hide", systemImage: "eye.slash")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Hide selected alerts or create a custom hide rule")
                        .disabled(!ready || model.busy || summary.isEmpty)
                    }

                    Spacer(minLength: 0)
                } else {
                    if model.mode == .today {
                        Divider().frame(height: 13)
                        Text("Open follow-ups · earliest due first")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if model.mode == .hidden {
                        Divider().frame(height: 13)
                        hideRules
                    }

                    if canMarkAllScopedRead {
                        Divider().frame(height: 13)
                        Button {
                            model.markAllScopedRead()
                        } label: {
                            Label(model.scopedMarkAllReadTitle, systemImage: "envelope.open")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .fixedSize()
                        .disabled(!ready || model.busy)
                        .help("Mark all unread alerts in the current view as read")
                    }

                    Spacer(minLength: 4)

                    Menu {
                        if canMarkAllScopedRead {
                            Button(model.scopedMarkAllReadTitle) {
                                model.markAllScopedRead()
                            }
                            Divider()
                        }
                        Button("Select all unread") {
                            model.selectByPreset(.unread)
                        }
                        .disabled(visibleRows.allSatisfy(\.isRead))
                        if model.mode != .flagged && model.mode != .hidden {
                            Button("Select all flagged") {
                                model.selectByPreset(.flagged)
                            }
                            .disabled(visibleRows.allSatisfy { !$0.isFlagged })
                        }
                        if (model.mode.hasTriageControls || model.mode == .today),
                           model.activePresentation.order == .byApp,
                           !visibleRows.isEmpty {
                            Divider()
                            if model.activePresentation.hasCollapsedApps {
                                Button("Expand all app groups") {
                                    model.expandAllAppSections()
                                }
                            }
                            Button("Collapse all app groups") {
                                model.collapseAllAppSections()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .rotationEffect(.degrees(90))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(!ready || model.busy || visibleRows.isEmpty)
                    .accessibilityLabel("More list actions")
                    .help("More list actions")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            if showPaginationBridge {
                HStack(spacing: 8) {
                    Text("All \(visibleRows.count) visible alerts are selected.")
                        .foregroundStyle(.secondary)
                    Button("Mark all \(model.scopedUnreadCount) unread as read") {
                        model.markAllScopedRead()
                    }
                    .buttonStyle(.link)
                    .disabled(!ready || model.busy)
                    Spacer()
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
        }
    }

    private func selectAllCheckboxButton(tokens: ThemeTokens) -> some View {
        let visibleIDs = Set(model.visibleEntries.prefix(model.limit).map(\.id))
        let selectedVisibleCount = model.bulkSelectionIDs.intersection(visibleIDs).count
        let allSelected = !visibleIDs.isEmpty && selectedVisibleCount == visibleIDs.count
        let someSelected = selectedVisibleCount > 0 && !allSelected
        let symbol = allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square")
        let willClear = selectedVisibleCount > 0
        let presets: [InboxSelectionPreset] = (model.mode == .flagged || model.mode == .hidden)
            ? [.all, .none, .unread, .read]
            : InboxSelectionPreset.allCases
        return HStack(spacing: 2) {
            Button {
                model.toggleSelectAllVisible()
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(allSelected || someSelected ? tokens.accent : Color.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ready || model.busy || visibleIDs.isEmpty)
            .accessibilityLabel(willClear ? "Deselect all alerts" : "Select all visible alerts")
            .help(willClear ? "Deselect all" : "Select all visible alerts")

            Menu {
                ForEach(presets) { preset in
                    Button(preset.title) {
                        model.selectByPreset(preset)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 16)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!ready || model.busy || visibleIDs.isEmpty)
            .accessibilityLabel("Selection options")
            .help("Select by status")
        }
    }

    private func listedRows(_ rows: [InboxEntry]) -> some View {
        ForEach(rows) { row in
            let isSelected = model.selectedIDs.contains(row.id)
            let isChecked = model.isRowChecked(row.id)
            entryRow(row, isSelected: isSelected, isChecked: isChecked)
                .notifdexAlertSelection(isSelected || isChecked)
                .listRowBackground(Color.clear)
                .tag(row.id)
        }
    }

    func entryRow(_ entry: InboxEntry, isSelected: Bool? = nil, isChecked: Bool? = nil) -> some View {
        let selected = isSelected ?? model.selectedIDs.contains(entry.id)
        let checked = isChecked ?? model.isRowChecked(entry.id)
        let mode = model.mode
        let timestamp = (mode == .today ? entry.dueAt : nil) ?? entry.capturedAt
        return InboxRowView(
            entry: entry,
            mode: mode,
            isSelected: selected && !checked,
            isChecked: checked,
            showsFlagToggle: mode != .hidden,
            provenanceBadges: model.provenanceBadgesByID[entry.id],
            timestampText: InboxRowTimestampFormatter.string(for: timestamp),
            accentColor: themeTokens.accent,
            interactionsEnabled: ready && !model.busy,
            model: model
        )
        .equatable()
    }

    private func readFilterTab(_ title: String, filter: InboxQuery.ReadFilter, tokens: ThemeTokens) -> some View {
        let active = model.readFilter == filter
        return Button {
            model.selectReadFilter(filter)
        } label: {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                Rectangle()
                    .fill(active ? tokens.accent : Color.clear)
                    .frame(height: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor
private final class InboxScrollActivity {
    static let shared = InboxScrollActivity()
    static let scrollDidStartNotification = Notification.Name("NotifdexInboxScrollDidStart")
    static let scrollDidSettleNotification = Notification.Name("NotifdexInboxScrollDidSettle")

    private(set) var isScrolling = false
    private var endScrollWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.noteScrollStarted() }
            },
            center.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.noteScrollEnded() }
            }
        ]
    }

    private func noteScrollStarted() {
        endScrollWorkItem?.cancel()
        endScrollWorkItem = nil
        if !isScrolling {
            isScrolling = true
            NotificationCenter.default.post(name: Self.scrollDidStartNotification, object: nil)
        }
    }

    private func noteScrollEnded() {
        endScrollWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.isScrolling = false
            self?.endScrollWorkItem = nil
            NotificationCenter.default.post(name: Self.scrollDidSettleNotification, object: nil)
        }
        endScrollWorkItem = workItem
        // Keep hover suppressed briefly while momentum scroll settles.
        DispatchQueue.main.asyncAfter(
            deadline: .now() + InboxHoverGate.scrollSettleDelaySeconds,
            execute: workItem
        )
    }
}

@MainActor
private final class LocalHoverState: ObservableObject {
    @Published private(set) var isHovered = false
    private var gate: InboxHoverGate
    private var pendingHoverWorkItem: DispatchWorkItem?
    private var scrollObservers: [NSObjectProtocol] = []

    init() {
        let activity = InboxScrollActivity.shared
        self.gate = InboxHoverGate(isScrolling: activity.isScrolling)
        let center = NotificationCenter.default
        scrollObservers = [
            center.addObserver(
                forName: InboxScrollActivity.scrollDidStartNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.pendingHoverWorkItem?.cancel()
                    self.pendingHoverWorkItem = nil
                    self.gate.scrollStarted()
                    self.syncPublishedHover()
                }
            },
            center.addObserver(
                forName: InboxScrollActivity.scrollDidSettleNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.gate.scrollSettled()
                }
            }
        ]
    }

    deinit {
        pendingHoverWorkItem?.cancel()
        for observer in scrollObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func setHovered(_ inside: Bool) {
        pendingHoverWorkItem?.cancel()
        pendingHoverWorkItem = nil
        if !inside {
            gate.pointerExited()
            syncPublishedHover()
            return
        }
        if InboxScrollActivity.shared.isScrolling {
            gate.scrollStarted()
            syncPublishedHover()
            return
        }
        guard let token = gate.pointerEntered() else {
            syncPublishedHover()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingHoverWorkItem = nil
            if self.gate.hoverIntentFired(token: token) {
                self.syncPublishedHover()
            }
        }
        pendingHoverWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + InboxHoverGate.hoverIntentDelaySeconds,
            execute: workItem
        )
    }

    private func syncPublishedHover() {
        if isHovered != gate.isHovered {
            isHovered = gate.isHovered
        }
    }
}

@MainActor
private enum InboxRowTimestampFormatter {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static var cache: [Int64: String] = [:]
    private static var cachedLocaleID: String = Locale.current.identifier

    static func string(for timestamp: Double) -> String {
        let localeID = Locale.current.identifier
        if localeID != cachedLocaleID {
            cachedLocaleID = localeID
            cache.removeAll(keepingCapacity: true)
            formatter.locale = Locale.current
        }
        let minuteKey = Int64(floor(timestamp / 60.0))
        if let cached = cache[minuteKey] {
            return cached
        }
        if cache.count > 2000 {
            cache.removeAll(keepingCapacity: true)
        }
        let formatted = formatter.string(from: Date(timeIntervalSince1970: timestamp))
        cache[minuteKey] = formatted
        return formatted
    }
}

@MainActor
private struct AppSectionHeaderView: View {
    let app: String
    let section: InboxPresentation.Section
    let tokens: ThemeTokens
    let reduceMotion: Bool
    let interactionsEnabled: Bool
    let onToggle: () -> Void
    let onMarkRead: () -> Void

    @StateObject private var hoverState = LocalHoverState()

    var body: some View {
        let hovered = hoverState.isHovered
        let sectionUnreadCount = section.rows.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
        return HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12, alignment: .center)
                        .rotationEffect(.degrees(section.expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: section.expanded)
                    Text(app)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(section.rows.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(AppGroupDisclosureButtonStyle(hovered: hovered, tokens: tokens))
            .accessibilityLabel(section.disclosureAccessibilityLabel)
            .accessibilityValue(section.disclosureAccessibilityValue)
            .accessibilityHint(section.disclosureAccessibilityHint)
            .accessibilityAddTraits(.isHeader)

            if hovered, sectionUnreadCount > 0 {
                Button(action: onMarkRead) {
                    Label("Mark read", systemImage: "envelope.open")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .disabled(!interactionsEnabled)
                .accessibilityLabel("Mark all \(app) alerts read")
                .help("Mark all unread \(app) alerts as read")
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .onHover { inside in
            hoverState.setHovered(inside)
        }
        .onDisappear {
            hoverState.setHovered(false)
        }
    }
}

private struct InboxRowView: View, Equatable {
    let entry: InboxEntry
    let mode: WorkflowMode
    let isSelected: Bool
    let isChecked: Bool
    let showsFlagToggle: Bool
    let provenanceBadges: [String]?
    let timestampText: String
    let accentColor: Color
    let interactionsEnabled: Bool
    let model: WorkflowModel

    @StateObject private var hoverState = LocalHoverState()

    static func == (lhs: InboxRowView, rhs: InboxRowView) -> Bool {
        lhs.entry == rhs.entry
            && lhs.mode == rhs.mode
            && lhs.isSelected == rhs.isSelected
            && lhs.isChecked == rhs.isChecked
            && lhs.showsFlagToggle == rhs.showsFlagToggle
            && lhs.provenanceBadges == rhs.provenanceBadges
            && lhs.timestampText == rhs.timestampText
            && lhs.accentColor == rhs.accentColor
            && lhs.interactionsEnabled == rhs.interactionsEnabled
    }

    var body: some View {
        let isHovered = hoverState.isHovered
        return HStack(alignment: .top, spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    let extendingRange = NSEvent.modifierFlags.contains(.shift)
                    model.toggleRowChecked(entry.id, extendingRange: extendingRange)
                } label: {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(
                            isChecked
                                ? accentColor
                                : Color.secondary.opacity(isHovered ? 0.75 : 0.32)
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, -4)
                .padding(.vertical, -3)
                .disabled(!interactionsEnabled)
                .accessibilityLabel(isChecked ? "Deselect alert" : "Select alert")
                .help(isChecked ? "Deselect alert" : "Select alert (Shift-click for range)")

                if showsFlagToggle {
                    Button {
                        model.setFlag([entry.id], flagged: !entry.isFlagged)
                    } label: {
                        Image(systemName: entry.isFlagged ? "flag.fill" : "flag")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(
                                entry.isFlagged
                                    ? accentColor
                                    : Color.secondary.opacity(isHovered ? 0.75 : 0.32)
                            )
                            .frame(width: 16, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!interactionsEnabled)
                    .accessibilityLabel(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .help(entry.isFlagged ? "Remove flag" : "Flag alert")
                }
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if !entry.isRead {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 5, height: 5)
                            .accessibilityLabel("Unread")
                    }
                    Text(entry.title.isEmpty ? "Notification" : entry.title)
                        .font(.system(size: 13.5, weight: entry.isRead ? .regular : .medium))
                        .foregroundStyle(entry.isRead ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Group {
                        if isHovered || isSelected {
                            HStack(spacing: 8) {
                                if mode == .today, entry.dueAt != nil, !entry.done {
                                    Button {
                                        model.completeFollowUps([entry.id])
                                    } label: {
                                        Image(systemName: "checkmark.circle")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(accentColor)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Mark Done")
                                    .help("Mark follow-up done")
                                    .disabled(!interactionsEnabled)

                                    Menu {
                                        ForEach(FollowUpSnoozePreset.allCases) { preset in
                                            Button(preset.title) {
                                                model.snoozeFollowUps([entry.id], preset: preset)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Color.secondary.opacity(0.9))
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                    .accessibilityLabel("Snooze follow-up")
                                    .help("Snooze follow-up")
                                    .disabled(!interactionsEnabled)
                                }

                                if mode == .hidden, entry.individuallyHidden {
                                    Button {
                                        model.restoreAlerts([entry.id])
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 11))
                                            .foregroundStyle(accentColor)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Restore alert")
                                    .help("Restore alert")
                                    .disabled(!interactionsEnabled)
                                }

                                Button {
                                    model.toggleRowReadInPlace(entry)
                                } label: {
                                    Image(systemName: entry.isRead ? "envelope.badge" : "envelope.open")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.secondary.opacity(0.9))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(entry.isRead ? "Mark as unread" : "Mark as read")
                                .help(entry.isRead ? "Mark as unread" : "Mark as read")
                                .disabled(!interactionsEnabled)

                                if mode != .hidden && mode != .today {
                                    Button {
                                        model.toggleRowSavedInPlace(entry)
                                    } label: {
                                        Image(systemName: entry.saved ? "bookmark.fill" : "bookmark")
                                            .font(.system(size: 11))
                                            .foregroundStyle(entry.saved ? accentColor : Color.secondary.opacity(0.9))
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(entry.saved ? "Remove from Saved" : "Save for later")
                                    .help(entry.saved ? "Remove from Saved" : "Save for later")
                                    .disabled(!interactionsEnabled)
                                }

                                if mode != .hidden {
                                    hideMenu(entry)
                                }
                            }
                        } else {
                            Text(timestampText)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(height: 18, alignment: .trailing)
                }
                if !entry.body.isEmpty {
                    Text(entry.body)
                        .font(.system(size: 12.5))
                        .lineSpacing(2)
                        .lineLimit(2)
                        .foregroundStyle(entry.isRead ? Color.secondary.opacity(0.68) : Color.primary.opacity(0.76))
                }
                HStack(spacing: 6) {
                    Text(entry.app)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if let badges = provenanceBadges,
                       badges.count > 1 || badges.contains("iPhone") {
                        Text("· \(badges.joined(separator: " + "))")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let linkedPerson = entry.linkedPersonDisplayName {
                        HStack(spacing: 3) {
                            Text("·")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Image(systemName: "person.fill")
                                .font(.system(size: 9.5))
                                .accessibilityHidden(true)
                            Text(linkedPerson)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(accentColor)
                        .layoutPriority(-1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Linked to \(linkedPerson)")
                    }
                    Spacer(minLength: 4)
                    if entry.saved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(accentColor)
                            .accessibilityLabel("Saved")
                    }
                    if !showsFlagToggle, entry.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(accentColor)
                            .accessibilityLabel("Flagged")
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .onHover { inside in
            hoverState.setHovered(inside)
        }
        .onDisappear {
            hoverState.setHovered(false)
        }
    }

    private func hideMenu(_ entry: InboxEntry) -> some View {
        Menu {
            Button("Hide this alert") { model.hide(.alert(entry.id)) }
            if entry.app != "Unknown app" {
                ForEach([InboxRuleMatch.Field.title, .body]) { field in
                    let text = field == .title ? entry.title : entry.body
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Hide all with this \(field.rawValue)") {
                            model.reviewHideRule(InboxRuleMatch(app: entry.app, field: field, text: text))
                        }
                    }
                }
            }
            Divider()
            Button("Create hide rule…") {
                model.openNewCustomHideRule(prefilledFrom: entry)
            }
            Button("Manage hide rules…") {
                model.openHideRulesManager()
            }
        } label: {
            Image(systemName: "eye.slash")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary.opacity(0.9))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Hide alert")
        .help("Hide this alert or hide all matching its title or body")
        .disabled(!interactionsEnabled)
    }
}

extension WorkflowView {
    var hideRules: some View {
        let totalCount = model.rules.count + model.customRules.count
        return Button {
            model.openHideRulesManager()
        } label: {
            Label(
                totalCount > 0 ? "Hide rules (\(totalCount))" : "Hide rules",
                systemImage: "line.3.horizontal.decrease.circle"
            )
            .font(.system(size: 11.5, weight: .medium))
        }
        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
        .fixedSize()
        .disabled(!ready || model.busy)
        .help("Create, edit, pause, or remove hide rules. Rules sync across paired devices.")
    }

    func hideRuleReview(_ preview: HideRulePreview) -> some View {
        let matches = preview.matches
        let isSingle = matches.count == 1
        let first = matches.first
        let fieldLabel = first?.field.rawValue ?? "text"
        let heading: String = {
            if isSingle, let match = first {
                return match.field == .app
                    ? "Hide all alerts from \(match.app)?"
                    : "Hide all with this \(match.field.rawValue)?"
            }
            let pluralField = first?.field == .title ? "titles" : "bodies"
            return "Hide all matching these \(matches.count) \(pluralField)?"
        }()
        return VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2)
            if isSingle, let match = first {
                LabeledContent("App", value: match.app)
                if match.field != .app {
                    Text("Exact \(match.field.rawValue)")
                        .font(.headline)
                    ScrollView {
                        Text(verbatim: match.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                }
            } else {
                Text("Rules to add (\(matches.count))")
                    .font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(matches, id: \.self) { match in
                            Text("\(match.app) · \(match.text)")
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
            Text("Stored alerts that match: \(preview.count)")
            Text(isSingle && first?.field == .app
                 ? "This rule hides stored and future alerts from \(first?.app ?? "") and syncs to your paired devices."
                 : (isSingle
                    ? "This rule also hides future alerts from \(first?.app ?? "") with the same \(fieldLabel) and syncs to your paired devices."
                    : "These rules also hide future matching alerts and sync to your paired devices."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.hideRulePreview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Hide matching alerts") {
                    model.hideRulePreview = nil
                    model.applyHideRules(matches)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || model.busy)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct AppGroupDisclosureButtonStyle: ButtonStyle {
    let hovered: Bool
    let tokens: ThemeTokens

    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let fill: Color = if configuration.isPressed {
            tokens.selectionFill
        } else if hovered {
            tokens.hoverFill
        } else {
            .clear
        }
        let stroke: Color = (contrast == .increased && (configuration.isPressed || hovered))
            ? tokens.hairlineStrong
            : .clear

        configuration.label
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                shape.fill(fill)
                    .overlay {
                        shape.strokeBorder(stroke, lineWidth: 0.75)
                    }
            }
            .contentShape(Rectangle())
    }
}

@MainActor
private final class InboxListScrollController: ObservableObject {
    @Published private(set) var showsBackToTop = false

    private var state = InboxScrollToTopState()
    private weak var scrollView: NSScrollView?
    private var boundsObserver: NSObjectProtocol?

    deinit {
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func attachIfNeeded(from anchor: NSView) {
        if let existing = scrollView, existing.window != nil {
            return
        }
        guard let found = findListScrollView(from: anchor) else { return }
        attach(to: found)
    }

    func attach(to scrollView: NSScrollView) {
        if self.scrollView === scrollView, boundsObserver != nil {
            return
        }
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
            boundsObserver = nil
        }
        self.scrollView = scrollView
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncFromScrollView()
            }
        }
        syncFromScrollView()
    }

    func scrollToTop(animated: Bool) {
        guard let scrollView else { return }
        let topPoint = NSPoint(
            x: scrollView.contentView.bounds.origin.x,
            y: -scrollView.contentInsets.top
        )
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scrollView.contentView.animator().setBoundsOrigin(topPoint)
            } completionHandler: { [weak scrollView] in
                Task { @MainActor in
                    guard let scrollView else { return }
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
        } else {
            scrollView.contentView.scroll(to: topPoint)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        reset()
    }

    func reset() {
        state.reset()
        if showsBackToTop {
            showsBackToTop = false
        }
    }

    private func syncFromScrollView() {
        guard let scrollView else { return }
        let topY = -scrollView.contentInsets.top
        let scrolledY = Double(scrollView.contentView.bounds.origin.y - topY)
        if state.update(offsetY: scrolledY) {
            showsBackToTop = state.isVisible
        }
    }

    private func findListScrollView(from anchor: NSView) -> NSScrollView? {
        guard let window = anchor.window else { return nil }
        let anchorRect = anchor.convert(anchor.bounds, to: nil)
        guard !anchorRect.isEmpty else { return nil }

        var ancestor: NSView? = anchor.superview
        for _ in 0..<5 {
            guard let container = ancestor else { break }
            if let match = firstMatchingScrollView(in: container, intersecting: anchorRect) {
                return match
            }
            if container === window.contentView || container is NSSplitView {
                break
            }
            ancestor = container.superview
        }
        return nil
    }

    private func firstMatchingScrollView(in root: NSView, intersecting anchorRect: NSRect) -> NSScrollView? {
        var queue: [NSView] = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            if let scrollView = current as? NSScrollView,
               scrollView.documentView is NSTableView {
                let rect = scrollView.convert(scrollView.bounds, to: nil)
                if rect.intersects(anchorRect) {
                    return scrollView
                }
            }
            queue.append(contentsOf: current.subviews)
        }
        return nil
    }
}

private struct InboxScrollViewLocator: NSViewRepresentable {
    let controller: InboxListScrollController

    func makeNSView(context: Context) -> ScrollAnchorView {
        let view = ScrollAnchorView()
        view.onResolve = { [weak controller] anchor in
            controller?.attachIfNeeded(from: anchor)
        }
        return view
    }

    func updateNSView(_ nsView: ScrollAnchorView, context: Context) {
        nsView.onResolve = { [weak controller] anchor in
            controller?.attachIfNeeded(from: anchor)
        }
        nsView.scheduleResolve()
    }

    final class ScrollAnchorView: NSView {
        var onResolve: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleResolve()
        }

        override func layout() {
            super.layout()
            scheduleResolve()
        }

        func scheduleResolve() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.onResolve?(self)
            }
        }
    }
}

private struct InboxScrollToTopContainer<Content: View>: View {
    let resetKey: String
    let hasRows: Bool
    let tokens: ThemeTokens
    let reduceMotion: Bool
    let content: () -> Content

    @StateObject private var controller = InboxListScrollController()

    var body: some View {
        ZStack(alignment: .bottom) {
            content()
                .background(InboxScrollViewLocator(controller: controller))

            if hasRows && controller.showsBackToTop {
                Button {
                    controller.scrollToTop(animated: !reduceMotion)
                } label: {
                    Label("Back to top", systemImage: "arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(.regularMaterial)
                        )
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(tokens.hairlineStrong, lineWidth: 0.75)
                        }
                        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 12)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .accessibilityLabel("Back to top")
                .help("Scroll back to the top of the list")
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.showsBackToTop)
        .onChange(of: resetKey) { _, _ in
            controller.reset()
        }
        .onChange(of: hasRows) { _, next in
            if !next {
                controller.reset()
            }
        }
    }
}
#endif
