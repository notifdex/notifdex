#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore
import NotifdexMac

@MainActor
struct WorkflowView<AppsContent: View, SettingsContent: View>: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var appearance: AppearanceSettings
    @StateObject var model: WorkflowModel
    @GestureState private var detailDragOffset: CGFloat = 0
    @Environment(\.notifdexAppearanceConfig) var appearanceConfig
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let worker: CaptureWorker
    let ready: Bool
    let total: Int
    let apps: [String]
    let appsView: () -> AppsContent
    let settingsView: (UtilityModalGeometry, Bool, @escaping () -> Void) -> SettingsContent

    init(
        appModel: AppModel,
        appearance: AppearanceSettings,
        worker: CaptureWorker,
        ready: Bool,
        total: Int,
        apps: [String],
        @ViewBuilder appsView: @escaping () -> AppsContent,
        @ViewBuilder settingsView: @escaping (UtilityModalGeometry, Bool, @escaping () -> Void) -> SettingsContent
    ) {
        self.appModel = appModel
        self.appearance = appearance
        _model = StateObject(wrappedValue: WorkflowModel(worker: worker, onLocalChange: { [weak appModel] in
            appModel?.notifyLocalWorkflowChanged()
        }))
        self.worker = worker
        self.ready = ready
        self.total = total
        self.apps = apps
        self.appsView = appsView
        self.settingsView = settingsView
    }

    var themeTokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    private func applyPendingDeepLink(_ link: MenuBarDeepLink?) {
        guard let link else { return }
        appModel.pendingDeepLink = nil
        appModel.dismissUtilityModal()
        switch link {
        case .inbox(let unreadOnly, let appFilter):
            model.clearUnreadRetention()
            model.mode = .inbox
            model.app = appFilter
            model.readFilter = unreadOnly ? .unread : .all
            model.person = nil
            model.search = ""
        case .today:
            model.mode = .today
            model.app = nil
            model.person = nil
            model.todayWorkspaceID = nil
            model.search = ""
        case .flagged:
            model.mode = .flagged
            model.app = nil
            model.person = nil
            model.search = ""
        case .alert(let id):
            model.clearCheckedSelection()
            model.mode = .inbox
            model.app = nil
            model.readFilter = .all
            model.person = nil
            model.search = ""
            model.selectedIDs = [id]
            model.inspectorPane.isDismissed = false
        case .appearanceStudio:
            appModel.openSettings(tab: .appearance)
        case .settings:
            appModel.openUtilityModal(.settings)
        case .privacy:
            model.mode = .privacy
        }
    }

    func handlePlatforms(including selectedPlatform: String? = nil) -> [String] {
        ContactSuggestions.availablePlatforms(
            configuredApps: appModel.state.settings?.apps ?? [],
            observedApps: apps,
            selectedPlatform: selectedPlatform
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 860
            let showsSidebar = !compact && !appModel.sidebarCollapsed
            ZStack {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(themeTokens.hairline)
                        .frame(height: 0.5)
                    HStack(alignment: .top, spacing: 0) {
                        if showsSidebar {
                            sidebar
                                .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            globalBanners
                            workflowHeader(compact: !showsSidebar)
                            if model.mode == .forYou {
                                ForYouWorkspaceView(
                                    appModel: appModel,
                                    workflowModel: model,
                                    worker: worker,
                                    ready: ready,
                                    total: total,
                                    onOpenInbox: {
                                        model.mode = .inbox
                                    },
                                    onOpenAlertInInbox: { alertID in
                                        model.clearCheckedSelection()
                                        model.mode = .inbox
                                        model.app = nil
                                        model.readFilter = .all
                                        model.person = nil
                                        model.search = ""
                                        model.selectedIDs = [alertID]
                                        model.inspectorPane.isDismissed = false
                                    }
                                )
                            } else if model.mode == .calendar {
                                CalendarWorkspaceView(
                                    appModel: appModel,
                                    worker: worker,
                                    ready: ready,
                                    total: total,
                                    onOpenAlert: { alertID in
                                        model.clearCheckedSelection()
                                        model.mode = .inbox
                                        model.app = nil
                                        model.readFilter = .all
                                        model.person = nil
                                        model.search = ""
                                        model.selectedIDs = [alertID]
                                        model.inspectorPane.isDismissed = false
                                    },
                                    onOpenPerson: { personID in
                                        model.mode = .people
                                        model.person = personID
                                        model.inspectorPane.isDismissed = false
                                    }
                                )
                            } else if model.mode == .notes {
                                notebook
                            } else if model.mode == .docs {
                                UserGuideView(onShowSetupChecklist: {
                                    appModel.reopenOnboarding()
                                    model.mode = .inbox
                                })
                            } else if model.mode == .agents {
                                AgentsWorkspaceView(appModel: appModel, worker: worker, onOpenHidden: {
                                    model.mode = .hidden
                                })
                            } else if model.mode == .privacy {
                                PrivacyWorkspaceView(appModel: appModel, onOpenAgents: {
                                    model.mode = .agents
                                })
                            } else if model.mode == .people {
                                if model.peopleDisplayMode == .list && model.people.isEmpty {
                                    peopleEmptyOnboardingView
                                } else if compact {
                                    compactContent
                                } else if model.inspectorPane.isDismissed {
                                    feed.frame(maxWidth: .infinity, maxHeight: .infinity)
                                } else if model.peopleDisplayMode == .list {
                                    HSplitView {
                                        feed.frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
                                        inspector(compact: false)
                                            .frame(minWidth: 340, idealWidth: 600)
                                    }
                                } else {
                                    HSplitView {
                                        feed.frame(minWidth: 250, idealWidth: 550)
                                        inspector(compact: false)
                                            .frame(minWidth: 280, idealWidth: 320, maxWidth: 430)
                                    }
                                }
                            } else if geometry.size.width < 700 {
                                compactContent
                            } else {
                                inboxSplit
                            }
                        }
                        .padding(.top, 14)
                        .padding(.horizontal, 22)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsSidebar)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.inspectorPane.isDismissed)
                }

                if let activeModal = appModel.activeUtilityModal {
                    let dismissAction = { appModel.dismissUtilityModal() }
                    let showsRecoveryDot = activeModal == .settings && appModel.state.recovering
                    UtilityModalOverlay(
                        kind: activeModal,
                        badgeText: activeModal == .apps && appModel.enabledAppCount > 0
                            ? "\(appModel.enabledAppCount) enabled"
                            : nil,
                        showsActivityDot: showsRecoveryDot,
                        containerSize: geometry.size,
                        onDismiss: dismissAction
                    ) { modalGeometry in
                        switch activeModal {
                        case .apps:
                            appsView()
                        case .settings:
                            settingsView(modalGeometry, showsRecoveryDot, dismissAction)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(10)
                }

                if appModel.showingKeyboardShortcuts {
                    KeyboardShortcutsModalOverlay(
                        containerSize: geometry.size,
                        onDismiss: { appModel.dismissKeyboardShortcuts() }
                    )
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(11)
                }

                if let planPresentation = appModel.pendingPrivacyPlan {
                    PrivacyChangePlanSheet(
                        appModel: appModel,
                        presentation: planPresentation
                    )
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(12)
                }

                if let syncTightenPrompt = appModel.pendingSyncTightenPrompt {
                    PrivacySyncTightenSheet(
                        appModel: appModel,
                        prompt: syncTightenPrompt
                    )
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(13)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: appModel.activeUtilityModal)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: appModel.showingKeyboardShortcuts)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.90), value: appModel.pendingPrivacyPlan?.id)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.90), value: appModel.pendingSyncTightenPrompt?.id)
        }
        .sheet(item: $model.matchPreview) { preview in
            matchReview(preview)
        }
        .sheet(item: $model.hideRulePreview) { preview in
            hideRuleReview(preview)
        }
        .sheet(isPresented: $model.showingHideRulesSheet) {
            HideRulesManagerSheet(model: model, knownApps: apps, ready: ready)
        }
        .sheet(item: $model.customRuleEditor) { editor in
            CustomHideRuleEditorSheet(model: model, editor: editor, ready: ready)
        }
        .sheet(item: $model.noteDraft) { draft in
            NoteEditor(model: model, draft: draft)
        }
        .sheet(item: $model.folderDraft) { draft in
            FolderEditor(model: model, draft: draft)
        }
        .sheet(isPresented: $model.showingNewWorkspace) {
            workspaceEditor
        }
        .sheet(isPresented: Binding(
            get: { model.appleContactsSyncSheetModel != nil },
            set: { if !$0 { model.appleContactsSyncSheetModel = nil } }
        )) {
            if let sheetModel = model.appleContactsSyncSheetModel {
                MacAppleContactsSyncSheet(
                    workflowModel: model,
                    sheetModel: sheetModel,
                    tokens: themeTokens
                ) {
                    model.appleContactsSyncSheetModel = nil
                }
            }
        }
        .sheet(item: $model.personPendingMerge) { source in
            MacMergePersonSheet(model: model, sourcePerson: source, tokens: themeTokens) {
                model.personPendingMerge = nil
            }
        }
        .alert("Remove template?", isPresented: Binding(
            get: { model.templateRemoval != nil },
            set: { if !$0 { model.templateRemoval = nil } }
        ), presenting: model.templateRemoval) { removal in
            Button("Cancel", role: .cancel) {}
            Button("Remove template", role: .destructive) { model.removeTemplate(removal) }
        } message: { removal in
            Text("Removing \(removal.definition.name) clears this person's stage and milestones.")
        }
        .sheet(item: $model.calendarComposerAlert) { alert in
            CalendarEventComposerSheet(
                initialDraft: CalendarEventDraft.suggested(from: alert, defaultCalendarID: ""),
                linkedAlert: alert,
                onCancel: { model.calendarComposerAlert = nil },
                onSaved: { created, alsoFollowUp in
                    model.calendarComposerAlert = nil
                    model.edit { store in
                        let link = CalendarEventLink(observationID: alert.id, event: created)
                        try store.linkObservationToCalendarEvent(link)
                        if alsoFollowUp {
                            try store.schedule(alert.id, dueAt: created.startDate.timeIntervalSince1970)
                        }
                    }
                }
            )
        }
        .sheet(item: $model.calendarLinkAlert) { alert in
            LinkCalendarEventSheet(
                alert: alert,
                onCancel: { model.calendarLinkAlert = nil },
                onSelect: { event in
                    model.calendarLinkAlert = nil
                    model.edit { store in
                        let link = CalendarEventLink(observationID: alert.id, event: event)
                        try store.linkObservationToCalendarEvent(link)
                    }
                }
            )
        }
        .alert("Delete person?", isPresented: Binding(
            get: { model.personToDelete != nil },
            set: { if !$0 { model.personToDelete = nil } }
        ), presenting: model.personToDelete) { person in
            Button("Cancel", role: .cancel) {}
            Button("Delete person", role: .destructive) { model.confirmDeletePerson(person) }
        } message: { person in
            Text("Deleting \(person.name) removes their handles, matching rules, and person notes. Captured notifications stay in your inbox as unlinked alerts.")
        }
        .task(id: model.query) {
            let query = model.query
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if ready { model.load(query: query) }
        }
        .onChange(of: ready) { _, visible in
            if visible { model.load(query: model.query) }
        }
        .onChange(of: total) { _, _ in
            if ready { model.load(query: model.query, reloadMetadata: false) }
        }
        .onChange(of: appModel.syncDataRevision) { _, _ in
            if ready { model.load(query: model.query) }
        }
        .onAppear {
            applyPendingDeepLink(appModel.pendingDeepLink)
        }
        .onChange(of: appModel.pendingDeepLink) { _, link in
            applyPendingDeepLink(link)
        }
        .onChange(of: model.selectedIDs) { _, newSelection in
            model.inspectorPane.noteSelectionChanged(newSelection)
            model.name = ""
            model.identifier = ""
            model.closeContactPopovers()
            model.showingAddHandleInline = false
            model.addHandleCreateMatchRule = false
            model.inlineMatchAlsoSaveHandle = true
            model.cancelRename()
            if InboxSelectionState.autoMarkReadID(
                for: newSelection,
                isCheckboxSelectionMode: false
            ) != nil {
                if let alert = model.alert {
                    model.identityApp = ContactSuggestions.defaultPlatform(for: alert.app)
                }
                let defaultDue = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
                model.due = model.alert?.dueAt.map { Date(timeIntervalSince1970: $0) } ?? defaultDue
                if ready {
                    if let alert = model.alert, !alert.isRead { model.markOpened(alert) }
                    else { model.load(query: model.query, reloadMetadata: false) }
                }
            } else if newSelection.isEmpty, ready {
                model.load(query: model.query, reloadMetadata: false)
            }
        }
        .onChange(of: showsWideInspector) { _, visible in
            if !visible { model.inboxDetailWidth = nil }
            if !visible {
                model.hoveringDivider = false
                model.draggingDivider = false
            }
        }
        .onChange(of: model.activePresentation.order) { _, _ in
            model.clearSelectionIfCollapsed()
        }
        .onChange(of: model.notebookPersonID) { _, _ in
            if ready, model.mode == .notes { model.load(query: model.query) }
        }
        .onChange(of: model.relationshipWindow) { _, _ in
            if ready, model.mode == .people { model.load(query: model.query) }
        }
        .onChange(of: model.person) { _, next in
            if next != nil {
                model.inspectorPane.isDismissed = false
            }
            if let next,
               let node = model.relationshipSnapshot?.nodes.first(where: { $0.personID == next }) {
                model.relationshipCategoryDraft = node.category
            } else {
                model.relationshipCategoryDraft = ""
            }
        }
        .onChange(of: model.mode) { previous, next in
            model.clearUnreadRetention()
            model.inspectorPane.resetForModeChange()
            appModel.inspectorAvailable = !next.isLibrary
            model.clearCheckedSelection()
            model.selected = nil
            model.search = ""
            model.identifier = ""
            model.name = ""
            model.closeContactPopovers()
            model.showingAddHandleInline = false
            model.addHandleCreateMatchRule = false
            model.inlineMatchAlsoSaveHandle = true
            model.cancelRename()
            model.resetLimit()
            if ready, previous.isLibrary || next.isLibrary { model.load(query: model.query) }
        }
        .onChange(of: appModel.inspectorToggleRequestID) { _, _ in
            model.toggleInspector()
        }
        .onChange(of: appModel.pendingAgentsWorkspaceRequestID) { _, _ in
            model.mode = .agents
        }
        .onChange(of: appModel.pendingPrivacyWorkspaceRequestID) { _, _ in
            model.mode = .privacy
        }
        .onChange(of: appModel.toggleReadRequestID) { _, _ in
            model.toggleSelectedReadState()
        }
        .onAppear {
            appModel.inspectorAvailable = !model.mode.isLibrary
        }
    }

    private var showsInspector: Bool {
        // Selection can outlive its visible row when opening an unread alert
        // or removing its flag. People also has a profile without an alert.
        (model.mode == .people || model.selected != nil) && !model.inspectorPane.isDismissed
    }

    @ViewBuilder private var globalBanners: some View {
        if let message = appModel.uiError ?? appModel.state.error {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        }
        if !appModel.state.ready {
            HStack(spacing: 10) {
                Image(systemName: "bolt.slash")
                    .foregroundStyle(.orange)
                Text("Capture worker is not running.")
                    .font(.callout)
                Spacer()
                Button("Retry starting capture") { appModel.start() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        } else if !appModel.state.permissionGranted {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(themeTokens.accent)
                Text("Allow Notifdex in Privacy & Security → Accessibility.")
                    .font(.callout)
                Spacer()
                Button("Open Accessibility Settings") { appModel.permission() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        } else if let prompt = appModel.state.pendingVisualRecoveryPrompt {
            HStack(spacing: 10) {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(themeTokens.accent)
                Text(prompt)
                    .font(.callout)
                Spacer()
                Button(appModel.recoveryPresentation.actionTitle) {
                    appModel.worker.recoverNow()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(!appModel.recoveryEnabled)
                Button("Dismiss") {
                    appModel.worker.dismissVisualRecoveryPrompt()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        }
    }

    private var collectionIndicatorColor: Color {
        if !appModel.state.ready || !appModel.state.permissionGranted || appModel.state.error != nil {
            return Color(red: 0.84, green: 0.28, blue: 0.24)
        }
        if appModel.state.settings?.paused == true {
            return Color(red: 0.82, green: 0.56, blue: 0.24)
        }
        return Color(red: 0.34, green: 0.68, blue: 0.54)
    }

    private var compactCollectionTitle: String {
        if !appModel.state.ready { return "Offline" }
        if !appModel.state.permissionGranted { return "Needs access" }
        if appModel.state.settings?.paused == true { return "Paused" }
        if appModel.state.recovering { return "Recovering…" }
        return "Live"
    }

    private var collectionStatusPopover: some View {
        let recoverySummary = appModel.recoveryPresentation
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(collectionIndicatorColor)
                    .frame(width: 7, height: 7)
                Text(appModel.state.status).font(.headline)
            }
            Text("\(appModel.state.total) saved observations")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(recoverySummary.headline)
                    .font(.callout.weight(.medium))
                Text(recoverySummary.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(appModel.state.recovering ? "Checking…" : recoverySummary.actionTitle) {
                        appModel.worker.recoverNow()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(!appModel.recoveryEnabled)

                    Button("Recovery Settings…") {
                        appModel.openSettings(tab: .recovery)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
            }
            Divider()
            Toggle("Paused", isOn: appModel.pauseBinding)
                .toggleStyle(.switch)
                .disabled(!appModel.state.ready || appModel.saving)
        }
        .padding(16)
        .frame(width: 300)
    }

    private var sidebar: some View {
        let tokens = themeTokens
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(WorkflowMode.allCases) { mode in
                if mode == .flagged || mode == .agents {
                    Spacer().frame(height: 14)
                }
                sidebarNavButton(mode, tokens: tokens)
            }

            Spacer(minLength: 16)
            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            ForEach(UtilityModalKind.allCases) { modal in
                sidebarUtilityButton(modal, tokens: tokens)
            }

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            sidebarFooter
        }
        .padding(.top, 12)
        .frame(width: CGFloat(WindowChromeState.sidebarWidth))
        .frame(maxHeight: .infinity)
        .notifdexSurface(.sidebar)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button {
                let next = !appModel.showingCollectionStatus
                if next {
                    appearance.showingStudio = false
                    appModel.dismissUtilityModal()
                }
                appModel.showingCollectionStatus = next
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(collectionIndicatorColor)
                        .frame(width: 6, height: 6)
                    Text("\(compactCollectionTitle) · \(total)")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Collection status and pause controls")
            .popover(isPresented: $appModel.showingCollectionStatus, arrowEdge: .trailing) {
                collectionStatusPopover
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

    private func sidebarNavButton(_ mode: WorkflowMode, tokens: ThemeTokens) -> some View {
        let selected = model.mode == mode && appModel.activeUtilityModal == nil
        let hovered = model.hoveredMode == mode
        return Button {
            appModel.dismissUtilityModal()
            model.mode = mode
        } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(selected ? tokens.accent : Color.clear)
                    .frame(width: 2, height: 16)
                Image(systemName: mode.symbol)
                    .font(.system(size: 14, weight: selected ? .regular : .light))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(width: 18)
                Text(mode.rawValue)
                    .font(.system(size: CGFloat(WindowChromeState.sidebarLabelFontSize), weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
                if mode == .forYou && model.forYouWaitingCount > 0 {
                    Text("\(model.forYouWaitingCount)")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? tokens.accent : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(selected ? tokens.accent.opacity(0.16) : tokens.subtleFill)
                        )
                        .accessibilityLabel("\(model.forYouWaitingCount) waiting on you")
                } else if mode == .privacy && appModel.privacyDriftReport.hasIssues {
                    Circle()
                        .fill(appModel.privacyDriftReport.hasCritical
                              ? Color(red: 0.84, green: 0.28, blue: 0.24)
                              : Color(red: 0.86, green: 0.54, blue: 0.22))
                        .frame(width: 6, height: 6)
                        .accessibilityLabel(appModel.privacyDriftReport.hasCritical ? "Critical privacy drift" : "Privacy drift warning")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background {
                if selected {
                    Rectangle().fill(tokens.selectionFill)
                } else if hovered {
                    Rectangle().fill(tokens.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.hoveredMode = mode }
            else if model.hoveredMode == mode { model.hoveredMode = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarUtilityButton(_ modal: UtilityModalKind, tokens: ThemeTokens) -> some View {
        let active = appModel.activeUtilityModal == modal
        let hovered = model.hoveredUtilityModal == modal
        return Button {
            appModel.toggleUtilityModal(modal)
        } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(active ? tokens.accent : Color.clear)
                    .frame(width: 2, height: 16)
                Image(systemName: modal.symbol)
                    .font(.system(size: 14, weight: active ? .regular : .light))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .frame(width: 18)
                Text(modal.title)
                    .font(.system(size: CGFloat(WindowChromeState.sidebarLabelFontSize), weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
                if modal == .apps && appModel.enabledAppCount > 0 {
                    Text("\(appModel.enabledAppCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else if modal == .settings && appModel.state.recovering {
                    Circle()
                        .fill(tokens.accent)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background {
                if active {
                    Rectangle().fill(tokens.selectionFill)
                } else if hovered {
                    Rectangle().fill(tokens.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.hoveredUtilityModal = modal }
            else if model.hoveredUtilityModal == modal { model.hoveredUtilityModal = nil }
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    func searchField(tokens: ThemeTokens) -> some View {
        let isPeople = model.mode == .people
        let textBinding = isPeople ? $model.peopleDirectorySearch : $model.search
        let currentQuery = isPeople ? model.peopleDirectorySearch : model.search
        let placeholder = isPeople ? "Search people, handles, tags" : "Search captured alerts"
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .light))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: textBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !currentQuery.isEmpty {
                Button {
                    if isPeople {
                        model.peopleDirectorySearch = ""
                    } else {
                        model.search = ""
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.vertical, 5)
        .frame(minWidth: 130, maxWidth: 230)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(currentQuery.isEmpty ? tokens.hairline : tokens.hairlineStrong)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private func workflowHeader(compact: Bool) -> some View {
        let tokens = themeTokens
        let showsHeaderContent = compact
            || !model.mode.isLibrary
            || model.lastHide != nil
            || model.lastBulkRead != nil
            || (model.mode == .hidden && !model.rules.isEmpty)
            || model.error != nil
        if showsHeaderContent {
            VStack(alignment: .leading, spacing: 12) {
                if compact {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Picker("View", selection: $model.mode) {
                            ForEach(WorkflowMode.allCases) { mode in
                                Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .fixedSize()
                        Spacer(minLength: 12)
                        if !model.mode.isLibrary {
                            searchField(tokens: tokens)
                        }
                        Button {
                            let next = !appModel.showingCollectionStatus
                            if next {
                                appearance.showingStudio = false
                                appModel.dismissUtilityModal()
                            }
                            appModel.showingCollectionStatus = next
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(collectionIndicatorColor)
                                    .frame(width: 5.5, height: 5.5)
                                Text(compactCollectionTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .help("Collection status and pause controls")
                        .popover(isPresented: $appModel.showingCollectionStatus, arrowEdge: .bottom) {
                            collectionStatusPopover
                        }

                        ForEach(UtilityModalKind.allCases) { modal in
                            Button {
                                appModel.toggleUtilityModal(modal)
                            } label: {
                                Image(systemName: modal.symbol)
                                    .font(.system(size: 12, weight: appModel.activeUtilityModal == modal ? .medium : .light))
                                    .foregroundStyle(appModel.activeUtilityModal == modal ? tokens.accent : Color.secondary)
                                    .padding(5)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(modal.title)
                            .help(modal.title)
                        }
                    }
                }
                if !model.mode.isLibrary { filterBar(includeSearch: !compact) }
                if let action = model.lastHide {
                    HStack {
                        Text(action.message).foregroundStyle(.secondary)
                        Button("Undo") { model.restore(action) }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            .disabled(!ready || model.busy)
                        Spacer()
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                }
                if let bulkRead = model.lastBulkRead {
                    HStack(spacing: 8) {
                        Text(bulkRead.message).foregroundStyle(.secondary)
                        Button("Undo") { model.undoLastBulkRead() }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            .disabled(!ready || model.busy)
                        Spacer()
                        Button {
                            model.dismissBulkReadUndo()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss undo banner")
                        .help("Dismiss")
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                }
                if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
    }

    private var showsWideInspector: Bool {
        !model.inspectorPane.isDismissed && showsInspector
    }

    private var inboxSplit: some View {
        GeometryReader { geometry in
            let minimumFeedWidth: CGFloat = 250
            let dividerWidth: CGFloat = 12
            let rawMaximum = min(640, geometry.size.width - minimumFeedWidth - dividerWidth)
            let maximumWidth = max(0, rawMaximum)
            let clamped = { (width: CGFloat) in min(maximumWidth, max(min(300, maximumWidth), width)) }
            let startWidth = clamped(model.inboxDetailWidth ?? maximumWidth)
            let width = clamped(startWidth - detailDragOffset)
            let dividerActive = model.hoveringDivider || model.draggingDivider

            HStack(spacing: 0) {
                feed.frame(minWidth: minimumFeedWidth, maxWidth: .infinity)
                if showsWideInspector {
                    ZStack {
                        Color.black.opacity(0.001)
                        Rectangle()
                            .fill(dividerActive ? themeTokens.accent.opacity(0.85) : themeTokens.hairline)
                            .frame(width: dividerActive ? 2 : 0.5)
                        if dividerActive {
                            Capsule(style: .continuous)
                                .fill(themeTokens.accent)
                                .frame(width: 4, height: 34)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: dividerActive)
                    .frame(width: 18)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .background {
                        ResizeCursorArea { inside in
                            model.hoveringDivider = inside
                        }
                    }
                    .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .updating($detailDragOffset) { value, offset, _ in
                            offset = value.translation.width
                        }
                        .onChanged { _ in
                            if !model.draggingDivider { model.draggingDivider = true }
                        }
                        .onEnded { value in
                            model.draggingDivider = false
                            model.inboxDetailWidth = clamped(startWidth - value.translation.width)
                        })
                    .frame(width: dividerWidth)
                    .zIndex(10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Notification detail width")
                    .accessibilityValue(Text("\(Int(width)) points"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.inboxDetailWidth = clamped(width + 24)
                        case .decrement: model.inboxDetailWidth = clamped(width - 24)
                        @unknown default: break
                        }
                    }
                    inspector(compact: false).frame(width: width)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion || model.draggingDivider ? nil : .easeInOut(duration: 0.18), value: showsWideInspector)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private var compactContent: some View {
        if model.mode == .people {
            VSplitView {
                feed.frame(minHeight: 85, idealHeight: 155)
                inspector(compact: true).frame(minHeight: 100)
            }
        } else {
            ZStack {
                // Keep the List alive while showing the inspector so going
                // back returns to the same list and scroll position.
                feed
                    .opacity(showsInspector ? 0 : 1)
                    .allowsHitTesting(!showsInspector)
                    .accessibilityHidden(showsInspector)
                if showsInspector {
                    inspector(compact: true)
                }
            }
        }
    }

    private func inspector(compact: Bool) -> some View {
        let headerTitle: String = {
            if model.alert == nil, model.isMultiSelecting { return "Selection" }
            if model.mode == .people { return "Person" }
            return "Details"
        }()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if model.mode == .people, model.alert != nil {
                    Button { model.selected = nil } label: {
                        Label("Back to person", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                } else if compact, model.mode != .people {
                    Button { model.selected = nil } label: {
                        Label("Back to alerts", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                } else {
                    Text(headerTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !compact || model.mode == .people {
                    Button {
                        model.dismissInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close info pane")
                    .help("Close info pane (Esc or ⌥⌘I)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ScrollView { detail.padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                .id(model.mode == .people ? model.selected : nil)
        }
        .onKeyPress(.escape) {
            model.dismissInspector()
            return .handled
        }
        .notifdexSurface(.inspector)
    }
}

@MainActor
private struct ResizeCursorArea: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> ResizeCursorNSView {
        let view = ResizeCursorNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ view: ResizeCursorNSView, context: Context) {
        view.onHoverChange = onHoverChange
    }
}

@MainActor
private final class ResizeCursorNSView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            window?.invalidateCursorRects(for: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Keep SwiftUI's high-priority DragGesture as the sole mouse-down receiver
        // while AppKit cursor rects and tracking areas remain active across bounds.
        nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
    }
}
#endif
