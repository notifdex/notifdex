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
            if model.mode == .today {
                Text("Open follow-ups · earliest due first")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.mode == .people && model.peopleDisplayMode == .map {
                PeopleMapView(model: model, tokens: themeTokens, ready: ready)
            } else {
                entryList
                if model.visibleEntries.count > model.limit {
                    if model.limit < 1000 { Button("Show more") { model.loadMore() } }
                    else { Text("Refine search to see more results.").font(.caption) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if model.isMultiSelecting, !(model.mode == .people && model.peopleDisplayMode == .map) {
                floatingBulkActionBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.isMultiSelecting)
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
                model.selectedIDs = InboxSelectionState.reconciledSelection(
                    current: model.selectedIDs,
                    proposed: next,
                    visibleIDs: visibleIDs,
                    retainsSingleMissingRow: model.mode.hasTriageControls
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
                Text(ready ? "No matching alerts" : "Opening inbox…").foregroundStyle(.secondary)
                    .allowsHitTesting(false)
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

    private var floatingBulkActionBar: some View {
        let summary = model.selectedBulkSummary
        let tokens = themeTokens
        return HStack(spacing: 8) {
            Text("\(summary.count) selected")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .padding(.leading, 4)

            Divider().frame(height: 14)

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

                Divider().frame(height: 14)
            }

            Button {
                model.setRead(summary.ids, read: summary.bulkReadTarget)
            } label: {
                Label(summary.bulkReadTarget ? "Read" : "Unread",
                      systemImage: summary.bulkReadTarget ? "envelope.open" : "envelope.badge")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkReadTarget ? summary.markReadTitle : summary.markUnreadTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            Button {
                model.setFlag(summary.ids, flagged: summary.bulkFlagTarget)
            } label: {
                Label(summary.bulkFlagTarget ? "Flag" : "Unflag",
                      systemImage: summary.bulkFlagTarget ? "flag" : "flag.slash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkFlagTarget ? summary.flagTitle : summary.unflagTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            Button {
                model.setSaved(summary.ids, saved: summary.bulkSaveTarget)
            } label: {
                Label(summary.bulkSaveTarget ? "Save" : "Unsave",
                      systemImage: summary.bulkSaveTarget ? "bookmark" : "bookmark.slash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkSaveTarget ? summary.saveTitle : summary.unsaveTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            if model.mode == .hidden {
                if summary.canRestore {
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
            } else {
                Menu {
                    Button(summary.hideTitle) { model.hideAlerts(summary.ids) }
                    if summary.canHideByTitle {
                        Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                    }
                    if summary.canHideByBody {
                        Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                    }
                } label: {
                    Label("Hide", systemImage: "eye.slash")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Hide selected alerts or hide all matching their titles or bodies")
                .disabled(!ready || model.busy || summary.isEmpty)
            }

            Divider().frame(height: 14)

            Button {
                model.clearSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear selection")
            .help("Clear selection (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
        }
    }

    private func appSectionHeader(app: String, section: InboxPresentation.Section) -> some View {
        let hovered = model.hoveredAppSection == app
        return Button {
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
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .onHover { inside in
            if inside {
                model.hoveredAppSection = app
            } else if model.hoveredAppSection == app {
                model.hoveredAppSection = nil
            }
        }
        .accessibilityLabel(section.disclosureAccessibilityLabel)
        .accessibilityValue(section.disclosureAccessibilityValue)
        .accessibilityHint(section.disclosureAccessibilityHint)
        .accessibilityAddTraits(.isHeader)
    }

    private func listedRows(_ rows: [InboxEntry]) -> some View {
        ForEach(rows) { row in
            entryRow(row, showActions: model.mode.hasTriageControls)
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

    func entryRow(_ entry: InboxEntry, showActions: Bool = false) -> some View {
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
            if !entry.body.isEmpty {
                Text(entry.body)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .lineLimit(2)
                    .foregroundStyle(entry.isRead ? Color.secondary.opacity(0.68) : Color.primary.opacity(0.76))
            }
            HStack(spacing: 8) {
                Text(entry.app)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let badges = model.provenanceBadgesByID[entry.id],
                   badges.count > 1 || badges.contains("iPhone") {
                    Text("· \(badges.joined(separator: " + "))")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                if entry.personID != nil, !entry.personName.isEmpty {
                    let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if entry.personName.caseInsensitiveCompare(trimmedTitle) != .orderedSame {
                        Text("· \(entry.personName)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(themeTokens.accent)
                            .lineLimit(1)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(themeTokens.accent.opacity(0.75))
                            .accessibilityLabel("Linked to \(entry.personName)")
                    }
                }
                Spacer()
                if entry.saved {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(themeTokens.accent)
                        .accessibilityLabel("Saved")
                }
                if showActions {
                    Button {
                        model.edit { try $0.setFlag(entry.id, flagged: !entry.isFlagged) }
                    } label: {
                        Image(systemName: entry.isFlagged ? "flag.fill" : "flag")
                            .font(.system(size: 10.5))
                            .foregroundStyle(entry.isFlagged ? themeTokens.accent : Color.secondary.opacity(0.7))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .help(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .disabled(!ready || model.busy)
                    hideMenu(entry)
                } else if entry.isFlagged {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(themeTokens.accent)
                        .accessibilityLabel("Flagged")
                }
            }
        }
        .padding(.vertical, 8)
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
            Label("Hide", systemImage: "eye.slash")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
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
