#if os(macOS)
import AppKit
import NotifdexArchive
import NotifdexConnectors
import SwiftUI
import NotifdexCore
import NotifdexMac

extension WorkflowView {
    @ViewBuilder var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let alert = model.alert {
                alertDetail(alert)
                if model.mode != .people, let id = alert.personID {
                    Divider()
                    personCard(id: id, name: alert.personName, showRecentActivity: true)
                }
            } else if model.isMultiSelecting {
                multiSelectionDetail(model.selectedBulkSummary)
            } else if model.mode == .people {
                if let card = model.visiblePeople.first(where: { $0.id == model.person }) {
                    personCard(id: card.id, name: card.name, showRecentActivity: false)
                } else {
                    peopleEmptyDetailState
                }
            } else {
                Text("Select an alert to see details.").foregroundStyle(.secondary)
            }
        }
        .disabled(!ready || model.busy)
    }

    func multiSelectionDetail(_ summary: InboxBulkActionSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(summary.count == 1 ? "1 Alert Selected" : "\(summary.count) Alerts Selected")
                    .font(.system(size: 20, weight: .regular, design: .serif))
                Spacer()
                Button("Clear") { model.clearSelection() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .help("Clear selection (Esc)")
            }

            Text("Right-click any selected alert or choose an action below.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Divider()

            if model.mode == .today, summary.canMarkDone {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Follow-ups")
                        .font(.headline)
                    Button {
                        model.completeFollowUps(summary.openFollowUpIDs)
                    } label: {
                        Label(summary.markDoneTitle, systemImage: "checkmark.circle")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))

                    HStack(spacing: 8) {
                        ForEach(FollowUpSnoozePreset.allCases) { preset in
                            Button {
                                model.snoozeFollowUps(summary.openFollowUpIDs, preset: preset)
                            } label: {
                                Label(preset.title, systemImage: "clock.arrow.circlepath")
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                            .help("\(summary.snoozeTitle) to \(preset.title)")
                        }
                    }

                    DatePicker("Due", selection: $model.due)
                    Button {
                        model.scheduleFollowUps(summary.openFollowUpIDs, dueAt: model.due.timeIntervalSince1970)
                    } label: {
                        Label(summary.rescheduleTitle, systemImage: "calendar.badge.clock")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }

                Divider()
            }

            VStack(alignment: .leading, spacing: 8) {
                if summary.canMarkRead {
                    Button {
                        model.setRead(summary.ids, read: true)
                    } label: {
                        Label(summary.markReadTitle, systemImage: "envelope.open")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canMarkUnread {
                    Button {
                        model.setRead(summary.ids, read: false)
                    } label: {
                        Label(summary.markUnreadTitle, systemImage: "envelope.badge")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canFlag {
                    Button {
                        model.setFlag(summary.ids, flagged: true)
                    } label: {
                        Label(summary.flagTitle, systemImage: "flag")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canUnflag {
                    Button {
                        model.setFlag(summary.ids, flagged: false)
                    } label: {
                        Label(summary.unflagTitle, systemImage: "flag.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canSave {
                    Button {
                        model.setSaved(summary.ids, saved: true)
                    } label: {
                        Label(summary.saveTitle, systemImage: "bookmark")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canUnsave {
                    Button {
                        model.setSaved(summary.ids, saved: false)
                    } label: {
                        Label(summary.unsaveTitle, systemImage: "bookmark.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if model.mode == .hidden {
                    if summary.canRestore {
                        Button {
                            model.restoreAlerts(summary.individuallyHiddenIDs)
                        } label: {
                            Label(summary.restoreTitle, systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                } else {
                    Button {
                        model.hideAlerts(summary.ids)
                    } label: {
                        Label(summary.hideTitle, systemImage: "eye.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    if summary.canHideByTitle {
                        Button {
                            model.reviewHideRules(summary.titleHideRules)
                        } label: {
                            Label(summary.hideByTitleTitle, systemImage: "text.badge.minus")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                    if summary.canHideByBody {
                        Button {
                            model.reviewHideRules(summary.bodyHideRules)
                        } label: {
                            Label(summary.hideByBodyTitle, systemImage: "doc.badge.minus")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                }
            }

            if model.mode != .today && model.mode != .hidden {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Follow-ups")
                        .font(.headline)

                    if summary.canMarkDone {
                        Button {
                            model.completeFollowUps(summary.openFollowUpIDs)
                        } label: {
                            Label(summary.markDoneTitle, systemImage: "checkmark.circle")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }

                    HStack(spacing: 8) {
                        ForEach(FollowUpSchedulePreset.allCases) { preset in
                            Button {
                                model.scheduleFollowUps(summary.ids, preset: preset)
                            } label: {
                                Label(preset.title, systemImage: "calendar")
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                            .help("\(summary.followUpMenuTitle) for \(preset.title)")
                        }
                    }

                    DatePicker("Due", selection: $model.due)
                    Button {
                        model.scheduleFollowUps(summary.ids, dueAt: model.due.timeIntervalSince1970)
                    } label: {
                        Label(summary.scheduleTitle, systemImage: "calendar.badge.clock")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
            }
        }
    }

    func alertDetail(_ alert: InboxEntry) -> some View {
        let tokens = themeTokens
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title.isEmpty ? "Notification" : alert.title)
                        .font(.system(size: 20, weight: .regular, design: .serif))
                    let provenanceSuffix: String = {
                        guard let badges = model.provenanceBadgesByID[alert.id],
                              badges.count > 1 || badges.contains("iPhone") else {
                            return ""
                        }
                        return " · \(badges.joined(separator: " + "))"
                    }()
                    Text("\(alert.app) · \(Date(timeIntervalSince1970: alert.capturedAt).formatted(date: .abbreviated, time: .shortened))\(provenanceSuffix)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let personID = alert.personID {
                    linkedContactPill(personID: personID, personName: alert.personName, alert: alert, tokens: tokens)
                }
            }

            alertContactBanners(alert, tokens: tokens)

            if !alert.subtitle.isEmpty { Text(alert.subtitle).textSelection(.enabled) }
            Text(alert.body.isEmpty ? "No preview was captured." : alert.body)
                .textSelection(.enabled)
            WrappingChipLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if InboxDestination.canOpen(alert.app) {
                    Button("Open in \(alert.app)") { model.open(alert) }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .help("Open the app or its inbox")
                }
                Button {
                    model.toggleOpenAlertRead(alert)
                } label: {
                    Label(
                        alert.isRead ? "Mark unread" : "Mark read",
                        systemImage: alert.isRead ? "envelope.badge" : "envelope.open"
                    )
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                Button {
                    model.edit { try $0.setFlag(alert.id, flagged: !alert.isFlagged) }
                } label: {
                    Label(
                        alert.isFlagged ? "Unflag" : "Flag",
                        systemImage: alert.isFlagged ? "flag.fill" : "flag"
                    )
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: alert.isFlagged ? .prominent : .subtle))
                .help(alert.isFlagged ? "Remove flag" : "Flag alert")

                Button {
                    model.edit { try $0.setSaved(alert.id, saved: !alert.saved) }
                } label: {
                    Label(
                        alert.saved ? "Saved" : "Save",
                        systemImage: alert.saved ? "bookmark.fill" : "bookmark"
                    )
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: alert.saved ? .prominent : .subtle))
                .help(alert.saved ? "Remove from Saved" : "Save for later")

                if model.mode != .hidden {
                    Menu {
                        Button("Hide this alert") { model.hide(.alert(alert.id)) }
                        if alert.app != "Unknown app" {
                            ForEach([InboxRuleMatch.Field.title, .body]) { field in
                                let text = field == .title ? alert.title : alert.body
                                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Button("Hide all with this \(field.rawValue)") {
                                        model.reviewHideRule(InboxRuleMatch(app: alert.app, field: field, text: text))
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Create hide rule…") {
                            model.openNewCustomHideRule(prefilledFrom: alert, knownApps: apps)
                        }
                        Button("Manage hide rules…") {
                            model.openHideRulesManager()
                        }
                    } label: {
                        Label("Hide", systemImage: "eye.slash")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Hide this alert or create a hide rule")
                }
            }
            MacAlertThreadSection(
                observationID: alert.id,
                reloadRevision: appModel.archiveThreadRefreshRevision,
                initiallyExpanded: false,
                onOpenInApp: InboxDestination.canOpen(alert.app) ? { model.open(alert) } : nil,
                loadThread: { [weak appModel] observationID in
                    guard let appModel else { return nil }
                    return try await appModel.loadArchiveThread(forObservationID: observationID)
                }
            )
            MacAlertReplySection(
                alert: alert,
                personHandles: alert.personID.map { personID in
                    let ids = model.cardID == personID ? model.identities : (model.allIdentities[personID] ?? [])
                    return ids.map { ContactChannelHandle(platform: $0.platform, identifier: $0.identifier) }
                } ?? [],
                appModel: appModel,
                reloadRevision: appModel.archiveThreadRefreshRevision,
                onReplyCompleted: { _ in
                    appModel.notifyArchiveThreadChanged()
                }
            )
            if model.mode == .hidden {
                Divider()
                Text("Hidden by").font(.headline)
                if alert.individuallyHidden {
                    Button("Undo individual hide") { model.restore(.alert(alert.id)) }
                }
                if alert.titleFiltered {
                    Button("Remove matching title rule") {
                        model.restore(.rule(InboxRuleMatch(app: alert.app, field: .title, text: alert.title)))
                    }
                }
                if alert.bodyFiltered {
                    Button("Remove matching body rule") {
                        model.restore(.rule(InboxRuleMatch(app: alert.app, field: .body, text: alert.body)))
                    }
                }
                if alert.appFiltered {
                    Button("Remove \(alert.app) app hide rule") {
                        model.restore(.rule(InboxRuleMatch(app: alert.app, field: .app, text: alert.app)))
                    }
                }
                if alert.customRuleFiltered {
                    Button("Manage custom hide rules…") {
                        model.openHideRulesManager()
                    }
                }
            }
            Divider()
            Text("Follow-up").font(.headline)
            if alert.done {
                Label("Completed", systemImage: "checkmark.circle")
            } else if let due = alert.dueAt {
                Text("Due " + Date(timeIntervalSince1970: due).formatted(date: .abbreviated, time: .shortened))
            }
            DatePicker("Due", selection: $model.due)
            Button(alert.dueAt == nil ? "Add follow-up" : (alert.done ? "Reopen follow-up" : "Reschedule")) {
                let due = model.due.timeIntervalSince1970
                model.edit { try $0.schedule(alert.id, dueAt: due) }
            }
            if let due = alert.dueAt, !alert.done {
                HStack {
                    Button("Snooze a day") {
                        let date = max(Date(timeIntervalSince1970: due), .now)
                        let next = Calendar.current.date(byAdding: .day, value: 1, to: date)
                            ?? date.addingTimeInterval(86_400)
                        model.due = next
                        model.edit { try $0.schedule(alert.id, dueAt: next.timeIntervalSince1970) }
                    }
                    Button("Mark done") { model.edit { try $0.complete(alert.id) } }
                }
            }
            Divider()
            HStack {
                Text("Calendar").font(.headline)
                Spacer()
            }
            if !model.alertCalendarLinks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.alertCalendarLinks) { link in
                        HStack(spacing: 8) {
                            Image(systemName: "calendar")
                                .font(.caption)
                                .foregroundStyle(tokens.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(link.eventTitle)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text("\(link.startDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) · \(link.calendarTitle)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                EventKitCalendarProvider.openAppleCalendarApp()
                            } label: {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help("Open Apple Calendar")
                            Button {
                                model.edit {
                                    try $0.unlinkObservationFromCalendarEvent(observationID: alert.id, key: link.key)
                                }
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Unlink calendar event")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tokens.subtleFill))
                    }
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.calendarComposerAlert = alert
                } label: {
                    Label("Schedule Event…", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                Button {
                    model.calendarLinkAlert = alert
                } label: {
                    Label("Link to Event…", systemImage: "link")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
        }
    }

    private func linkedContactPill(
        personID: String,
        personName: String,
        alert: InboxEntry,
        tokens: ThemeTokens
    ) -> some View {
        Button {
            if model.showingContactCardPopover {
                model.showingContactCardPopover = false
            } else {
                model.openContactCardPopover(for: alert)
            }
        } label: {
            HStack(spacing: 6) {
                PersonMonogram(name: personName, size: 20, tokens: tokens, prominent: true)
                Text(personName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(model.showingContactCardPopover ? tokens.selectionFill : tokens.subtleFill)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(model.showingContactCardPopover ? tokens.accent.opacity(0.6) : tokens.hairline, lineWidth: 0.75)
                    }
            }
        }
        .buttonStyle(.plain)
        .help("View or update \(personName)")
        .accessibilityLabel("Contact card for \(personName)")
        .popover(isPresented: $model.showingContactCardPopover, arrowEdge: .bottom) {
            ContactCardPopoverView(
                model: model,
                personID: personID,
                personName: personName,
                alert: alert,
                platforms: handlePlatforms(including: model.identityApp),
                tokens: tokens,
                ready: ready
            )
        }
        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
            SearchablePersonPopoverView(
                model: model,
                purpose: .linkAlert(alert),
                tokens: tokens,
                ready: ready
            )
        }
    }

    @ViewBuilder
    private func alertContactBanners(_ alert: InboxEntry, tokens: ThemeTokens) -> some View {
        if alert.personID == nil {
            let suggestion = model.dismissedSuggestionAlertIDs.contains(alert.id)
                ? nil
                : ContactSuggestions.suggest(
                    for: alert,
                    people: model.people,
                    identitiesByPerson: model.allIdentities
                )
            switch suggestion {
            case .single(let match):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 9) {
                        PersonMonogram(name: match.person.name, size: 28, tokens: tokens, prominent: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Possible match: \(match.person.name)")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(suggestionReasonText(match))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.dismissedSuggestionAlertIDs.insert(alert.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss suggestion")
                    }
                    HStack(spacing: 8) {
                        Button("Link to \(match.person.name)") {
                            model.linkAlert(alert.id, to: match.person.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        Button("Choose another…") {
                            model.openExistingPersonPopover()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                            SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                        }
                        Button("New person…") {
                            model.openNewPersonPopover(for: alert)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                            NewPersonPopoverView(
                                model: model,
                                platforms: handlePlatforms(including: model.newPersonPlatform),
                                tokens: tokens,
                                ready: ready
                            )
                        }
                    }
                }
                .padding(10)
                .notifdexSurface(.card)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.accent.opacity(0.35), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }

            case .ambiguous(let candidates):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "person.2.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(tokens.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(candidates.count) people named “\(alert.title)”")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("Choose which person sent this \(alert.app) alert.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.dismissedSuggestionAlertIDs.insert(alert.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss suggestion")
                    }
                    HStack(spacing: 8) {
                        Button("Choose person…") {
                            model.openExistingPersonPopover(prefillQuery: alert.title)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                            SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                        }
                        Button("New person…") {
                            model.openNewPersonPopover(for: alert)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                            NewPersonPopoverView(
                                model: model,
                                platforms: handlePlatforms(including: model.newPersonPlatform),
                                tokens: tokens,
                                ready: ready
                            )
                        }
                    }
                }
                .padding(10)
                .notifdexSurface(.card)

            case nil:
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Text("Not linked to a person")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button("New Person…") {
                        model.openNewPersonPopover(for: alert)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                        NewPersonPopoverView(
                            model: model,
                            platforms: handlePlatforms(including: model.newPersonPlatform),
                            tokens: tokens,
                            ready: ready
                        )
                    }
                    Button("Add to Existing…") {
                        model.openExistingPersonPopover()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                        SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .notifdexSurface(.card)
            }
        } else if let personID = alert.personID {
            let trimmedTitle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let identities = model.cardID == personID ? model.identities : (model.allIdentities[personID] ?? [])
            let canOfferHandleSave = ContactSuggestions.looksLikeIdentifier(trimmedTitle)
                && !ContactSuggestions.hasMatchingHandle(trimmedTitle, app: alert.app, in: identities)
            let showingInlineRuleBanner = alert.personRuleID == nil
                && model.inlineMatchPreview?.observationID == alert.id
                && !model.dismissedRuleBannerAlertIDs.contains(alert.id)

            if canOfferHandleSave,
               !showingInlineRuleBanner,
               !model.dismissedHandleBannerAlertIDs.contains(alert.id) {
                let platform = ContactSuggestions.defaultPlatform(for: alert.app)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Add “\(trimmedTitle)” as a \(platform) handle for \(alert.personName)?")
                        .font(.caption.weight(.medium))
                    HStack(spacing: 8) {
                        Button("Add handle") {
                            model.saveObservedHandle(for: alert, personID: personID)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        Button("Dismiss") {
                            model.dismissedHandleBannerAlertIDs.insert(alert.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .notifdexSurface(.card)
            }

            if alert.personRuleID != nil {
                Label("Linked by a matching rule", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if showingInlineRuleBanner, let preview = model.inlineMatchPreview {
                let saveHandleNow = canOfferHandleSave && model.inlineMatchAlsoSaveHandle
                VStack(alignment: .leading, spacing: 7) {
                    Text("Always link \(preview.app) alerts from “\(preview.title)” to \(preview.personName)?")
                        .font(.caption.weight(.medium))
                    Text(preview.existingCount > 0
                         ? "\(preview.existingCount) existing unlinked \(preview.existingCount == 1 ? "alert also matches" : "alerts also match")."
                         : "Applies to future alerts with this exact app and title.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if canOfferHandleSave {
                        let platform = ContactSuggestions.defaultPlatform(for: preview.app)
                        Toggle(isOn: $model.inlineMatchAlsoSaveHandle) {
                            Text("Also save “\(trimmedTitle)” as a \(platform) handle")
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.checkbox)
                    }
                    HStack(spacing: 8) {
                        if preview.existingCount > 0 {
                            Button("Existing & future") {
                                model.confirmMatch(preview, includeExisting: true, alsoSaveHandle: saveHandleNow)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                            Button("Future only") {
                                model.confirmMatch(preview, includeExisting: false, alsoSaveHandle: saveHandleNow)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        } else {
                            Button("Always link") {
                                model.confirmMatch(preview, includeExisting: false, alsoSaveHandle: saveHandleNow)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        }
                        Button("Not now") {
                            model.dismissedRuleBannerAlertIDs.insert(alert.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .notifdexSurface(.card)
            }
        }
    }

    private func suggestionReasonText(_ match: PersonSuggestion) -> String {
        switch match.reason {
        case .savedHandle(let platform):
            return "Matches saved \(platform) handle"
        case .displayName:
            let platforms = Array(Set((model.allIdentities[match.person.id] ?? []).map(\.platform))).sorted()
            if platforms.isEmpty {
                return "Matches existing display name"
            }
            return "Same display name · Saved on \(platforms.joined(separator: ", "))"
        }
    }

    func matchReview(_ preview: PersonMatchPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remember this match?").font(.title2)
            LabeledContent("App", value: preview.app)
            LabeledContent("Exact title", value: preview.title)
            LabeledContent("Link to", value: preview.personName)
            Text("Existing unlinked alerts that match: \(preview.existingCount)")
            Text("People can share a display name. Existing manual links and explicit unlinks take priority.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.matchPreview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Future only") { model.confirmMatch(preview, includeExisting: false) }
                Button("Existing and future") { model.confirmMatch(preview, includeExisting: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
#endif
