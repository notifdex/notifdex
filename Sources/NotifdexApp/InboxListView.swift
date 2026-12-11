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
            if model.mode == .today && !model.workspaces.isEmpty {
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
        let presentation = switch model.mode {
        case .inbox, .flagged: model.inboxPresentation
        case .saved, .hidden: InboxPresentation(order: .byApp)
        case .people, .today, .notes, .docs: InboxPresentation()
        }
        // SwiftUI may clear a selection when its row leaves the list. Keep the
        // single-alert detail open in Inbox and Flagged until the user chooses
        // another item or presses Escape.
        let visibleIDs = Set(rows.map(\.id))
        let selection = Binding<Set<Int64>>(
            get: { model.selectedIDs.intersection(visibleIDs) },
            set: { next in
                if next.count <= 1 && !model.isCheckboxSelectionMode {
                    model.isCheckboxSelectionMode = false
                }
                model.selectedIDs = InboxSelectionState.reconciledSelection(
                    current: model.selectedIDs,
                    proposed: next,
                    visibleIDs: visibleIDs,
                    retainsSingleMissingRow: model.mode.hasTriageControls && !model.isCheckboxSelectionMode
                )
            }
        )
        return List(selection: selection) {
            ForEach(presentation.sections(for: rows), id: \.app) { section in
                if let app = section.app {
                    Section {
                        if section.expanded { listedRows(section.rows) }
                    } header: {
                        if model.mode.hasTriageControls {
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
            guard !model.selectedIDs.isEmpty || (model.mode == .people && !model.inspectorPane.isDismissed) else {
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

    @ViewBuilder
    private func alertContextMenu(for ids: Set<Int64>, rows: [InboxEntry]) -> some View {
        let targets = InboxSelectionState.resolveTargets(ids: ids, visibleEntries: rows)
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
        let hovered = model.hoveredAppSection == app
        let sectionUnreadCount = section.rows.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
        return HStack(spacing: 4) {
            Button {
                model.toggleAppSection(app)
            } label: {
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
            .buttonStyle(AppGroupDisclosureButtonStyle(hovered: hovered, tokens: themeTokens))
            .accessibilityLabel(section.disclosureAccessibilityLabel)
            .accessibilityValue(section.disclosureAccessibilityValue)
            .accessibilityHint(section.disclosureAccessibilityHint)
            .accessibilityAddTraits(.isHeader)

            if hovered, sectionUnreadCount > 0 {
                Button {
                    model.markAppSectionRead(app)
                } label: {
                    Label("Mark read", systemImage: "envelope.open")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .disabled(!ready || model.busy)
                .accessibilityLabel("Mark all \(app) alerts read")
                .help("Mark all unread \(app) alerts as read")
            }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .onHover { inside in
            if inside {
                model.hoveredAppSection = app
            } else if model.hoveredAppSection == app {
                model.hoveredAppSection = nil
            }
        }
    }

    private var triageActionStrip: some View {
        let tokens = themeTokens
        let visibleRows = Array(model.visibleEntries.prefix(model.limit))
        let visibleIDs = Set(visibleRows.map(\.id))
        let allVisibleSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: model.selectedIDs)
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
                        } label: {
                            Label("Hide", systemImage: "eye.slash")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Hide selected alerts or create hide rules by title or body")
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

                    if model.mode == .hidden, !model.rules.isEmpty {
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
                        if model.mode.hasTriageControls, model.inboxPresentation.order == .byApp, !visibleRows.isEmpty {
                            Divider()
                            if model.inboxPresentation.hasCollapsedApps {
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
        let selectedVisibleCount = model.selectedIDs.intersection(visibleIDs).count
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
            entryRow(row)
                .notifdexAlertSelection(model.selectedIDs.contains(row.id))
                .listRowBackground(Color.clear)
                .tag(row.id)
        }
    }

    private func readFilterTab(_ title: String, filter: InboxQuery.ReadFilter, tokens: ThemeTokens) -> some View {
        let active = model.readFilter == filter
        return Button {
            model.readFilter = filter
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

    func entryRow(_ entry: InboxEntry) -> some View {
        let isHovered = model.hoveredRowID == entry.id
        let isChecked = model.selectedIDs.contains(entry.id) && (model.isCheckboxSelectionMode || model.isMultiSelecting)
        let showsFlagToggle = model.mode != .hidden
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
                                ? themeTokens.accent
                                : Color.secondary.opacity(isHovered ? 0.75 : 0.32)
                        )
                        .frame(width: 16, height: 18)
                }
                .buttonStyle(.borderless)
                .disabled(!ready || model.busy)
                .accessibilityLabel(isChecked ? "Deselect alert" : "Select alert")
                .help(isChecked ? "Deselect alert" : "Select alert (Shift-click for range)")

                if showsFlagToggle {
                    Button {
                        model.edit { try $0.setFlag(entry.id, flagged: !entry.isFlagged) }
                    } label: {
                        Image(systemName: entry.isFlagged ? "flag.fill" : "flag")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(
                                entry.isFlagged
                                    ? themeTokens.accent
                                    : Color.secondary.opacity(isHovered ? 0.75 : 0.32)
                            )
                            .frame(width: 16, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!ready || model.busy)
                    .accessibilityLabel(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .help(entry.isFlagged ? "Remove flag" : "Flag alert")
                }
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if !entry.isRead {
                        Circle()
                            .fill(themeTokens.accent)
                            .frame(width: 5, height: 5)
                            .accessibilityLabel("Unread")
                    }
                    Text(entry.title.isEmpty ? "Notification" : entry.title)
                        .font(.system(size: 13.5, weight: entry.isRead ? .regular : .medium))
                        .foregroundStyle(entry.isRead ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isHovered {
                        HStack(spacing: 8) {
                            if model.mode == .today, entry.dueAt != nil, !entry.done {
                                Button {
                                    model.completeFollowUps([entry.id])
                                } label: {
                                    Image(systemName: "checkmark.circle")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(themeTokens.accent)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Mark Done")
                                .help("Mark follow-up done")
                                .disabled(!ready || model.busy)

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
                                .disabled(!ready || model.busy)
                            }

                            if model.mode == .hidden, entry.individuallyHidden {
                                Button {
                                    model.restoreAlerts([entry.id])
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 11))
                                        .foregroundStyle(themeTokens.accent)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Restore alert")
                                .help("Restore alert")
                                .disabled(!ready || model.busy)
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
                            .disabled(!ready || model.busy)

                            if model.mode != .hidden && model.mode != .today {
                                Button {
                                    model.toggleRowSavedInPlace(entry)
                                } label: {
                                    Image(systemName: entry.saved ? "bookmark.fill" : "bookmark")
                                        .font(.system(size: 11))
                                        .foregroundStyle(entry.saved ? themeTokens.accent : Color.secondary.opacity(0.9))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(entry.saved ? "Remove from Saved" : "Save for later")
                                .help(entry.saved ? "Remove from Saved" : "Save for later")
                                .disabled(!ready || model.busy)
                            }

                            if model.mode != .hidden {
                                hideMenu(entry)
                            }
                        }
                    } else {
                        Group {
                            if model.mode == .today, let due = entry.dueAt {
                                Text(Date(timeIntervalSince1970: due).formatted(date: .abbreviated, time: .shortened))
                            } else {
                                Text(Date(timeIntervalSince1970: entry.capturedAt).formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    }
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
                    if let badges = model.provenanceBadgesByID[entry.id],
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
                        .foregroundStyle(themeTokens.accent)
                        .layoutPriority(-1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Linked to \(linkedPerson)")
                    }
                    Spacer(minLength: 4)
                    if entry.saved {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(themeTokens.accent)
                            .accessibilityLabel("Saved")
                    }
                    if !showsFlagToggle, entry.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(themeTokens.accent)
                            .accessibilityLabel("Flagged")
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .onHover { inside in
            if inside {
                model.hoveredRowID = entry.id
            } else if model.hoveredRowID == entry.id {
                model.hoveredRowID = nil
            }
        }
    }

    func hideMenu(_ entry: InboxEntry) -> some View {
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
        .disabled(!ready || model.busy)
    }

    var hideRules: some View {
        Menu("Hide rules") {
            ForEach(model.rules) { rule in
                let match = rule.match
                let summary = match.field == .app
                    ? "\(match.app) · All alerts"
                    : "\(match.app) · \(match.field.displayLabel) · \(match.text)"
                Menu(rule.enabled ? summary : "\(summary) (Paused)") {
                    Button(rule.enabled ? "Pause rule" : "Resume rule") {
                        let nextEnabled = !rule.enabled
                        model.edit { try $0.setHideRuleEnabled(match, enabled: nextEnabled) }
                    }
                    Button("Remove rule", role: .destructive) {
                        model.restore(.rule(match))
                    }
                }
            }
        }
        .disabled(!ready || model.busy)
        .help("Pause, resume, or remove hide rules. Rules sync across paired devices.")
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
#endif
