#if os(macOS)
import AppKit
import NotifdexCore
import NotifdexMac
import SwiftUI

enum AgentsPreviewTab: String, CaseIterable, Identifiable {
    case canSee = "What AI can see"
    case blocked = "Blocked"
    case queries = "Query log"

    var id: String { rawValue }
}

enum AgentsQueryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case shared = "Shared"
    case redacted = "Redacted"
    case blocked = "Blocked"

    var id: String { rawValue }

    func matches(_ decision: MCPAuditDecision) -> Bool {
        switch self {
        case .all: true
        case .shared: decision == .shared
        case .redacted: decision == .redacted
        case .blocked: decision == .blocked
        }
    }
}

enum AgentsConnectClient: String, CaseIterable, Identifiable {
    case claudeCode = "Claude Code"
    case codexCLI = "Codex CLI"
    case mcpJSON = "Claude Desktop, Cursor, Antigravity (JSON)"
    case openClaw = "OpenClaw (ClawHub Skill)"
    case hermes = "Hermes Agent (Built-in Plugin)"
    case cloud = "ChatGPT & Web Assistants"

    var id: String { rawValue }
}

@MainActor
final class AgentsWorkspaceModel: ObservableObject {
    @Published var activeTab: AgentsPreviewTab = .canSee
    @Published var queryLogFilter: AgentsQueryFilter = .all
    @Published var selectedBlockedReasonKeys: Set<String> = []
    @Published var appSearch = ""
    @Published var feedSearch = ""
    @Published var expandedAppName: String? = nil
    @Published var expandedQueryIDs: Set<String> = []
    @Published var previewItems: [AgentEvaluatedItem] = []
    @Published var discoveredApps: [String] = []
    @Published var queryLog: [MCPAuditQueryRecord] = []
    @Published var showingPrivacyRules = false
    @Published var showingConnectSheet = false
    @Published var inspectingJSONItem: AgentEvaluatedItem? = nil
    @Published var globalKeywordDraft = ""
    @Published var appKeywordDrafts: [String: String] = [:]
    @Published var expandedInfoIDs: Set<String> = []
    @Published var selectedConnectClient: AgentsConnectClient = .claudeCode
    @Published var connectFeedback: String? = nil
    @Published var dryTestJSON: String? = nil
    @Published var loading = false

    func reload(appModel: AppModel, worker: CaptureWorker) {
        loading = true
        let policy = appModel.agentAccessPolicy
        let configuredApps = appModel.state.settings?.apps.map(\.name) ?? []
        let auditPath = appModel.agentAuditDatabaseURL.path

        worker.withStore({ db -> ([AgentEvaluatedItem], [String], [MCPAuditQueryRecord]) in
            let readService = NotifdexReadService(store: db, policy: policy)
            let items = try readService.previewRecent(limit: 150)
            let summaryApps = try db.appSummaries().map(\.appLabel)
            var mergedApps = Set(configuredApps)
            for app in summaryApps where !app.isEmpty { mergedApps.insert(app) }
            if let allowed = policy.allowedApps {
                for app in allowed where !app.isEmpty { mergedApps.insert(app) }
            }
            let sortedApps = mergedApps.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            let queries = (try? MCPAuditStore(path: auditPath).recentQueries(limit: 50)) ?? []
            return (items, sortedApps, queries)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.loading = false
            if case .success(let (items, apps, queries)) = result {
                self.previewItems = items
                self.discoveredApps = apps
                self.queryLog = queries
                if self.expandedQueryIDs.isEmpty, let first = queries.first {
                    self.expandedQueryIDs.insert(first.id)
                }
            }
        })
    }

    func hideNotification(_ id: Int64, appModel: AppModel, worker: CaptureWorker) {
        worker.withStore({ db in
            try db.hideAlert(id)
        }, completion: { [weak self] _ in
            self?.reload(appModel: appModel, worker: worker)
        })
    }

    func restoreNotification(_ id: Int64, appModel: AppModel, worker: CaptureWorker) {
        worker.withStore({ db in
            try db.restoreAlert(id)
        }, completion: { [weak self] _ in
            self?.reload(appModel: appModel, worker: worker)
        })
    }

    func runLocalDryTest(appModel: AppModel, worker: CaptureWorker) {
        let policy = appModel.agentAccessPolicy
        let auditPath = appModel.agentAuditDatabaseURL.path
        worker.withStore({ db -> String in
            let auditStore = try? MCPAuditStore(path: auditPath)
            let handler = AgentMCPHandler(
                store: db,
                policyProvider: { policy },
                auditStore: auditStore
            )
            let initReq: [String: Any] = [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["clientInfo": ["name": "Notifdex Local Test"]]
            ]
            if let initData = try? JSONSerialization.data(withJSONObject: initReq) {
                _ = handler.handleMessageData(initData)
            }
            let callReq: [String: Any] = [
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": [
                    "name": "list_notifications",
                    "arguments": ["limit": min(3, policy.maxLimit)]
                ]
            ]
            guard let reqData = try? JSONSerialization.data(withJSONObject: callReq),
                  let respData = handler.handleMessageData(reqData),
                  let respObj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                  let result = respObj["result"] as? [String: Any],
                  let content = result["content"] as? [[String: Any]],
                  let text = content.first?["text"] as? String else {
                return "{\"error\": \"No response from notifdex-mcp handler\"}"
            }
            if let raw = text.data(using: .utf8),
               let prettyObj = try? JSONSerialization.jsonObject(with: raw),
               let prettyData = try? JSONSerialization.data(withJSONObject: prettyObj, options: [.prettyPrinted, .sortedKeys]) {
                return String(decoding: prettyData, as: UTF8.self)
            }
            return text
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let jsonText) = result {
                self.dryTestJSON = jsonText
                self.connectFeedback = "Local test completed"
                self.reload(appModel: appModel, worker: worker)
            }
        })
    }

    func clearQueryLog(appModel: AppModel, worker: CaptureWorker) {
        let auditPath = appModel.agentAuditDatabaseURL.path
        worker.withStore({ _ in
            try MCPAuditStore(path: auditPath).clearAll()
        }, completion: { [weak self] _ in
            self?.reload(appModel: appModel, worker: worker)
        })
    }

    func toggleInfo(_ id: String) {
        if expandedInfoIDs.contains(id) {
            expandedInfoIDs.remove(id)
        } else {
            expandedInfoIDs.insert(id)
        }
    }

    func copyToClipboard(_ text: String, label: String = "Copied") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        connectFeedback = label
    }
}

@MainActor
struct AgentsWorkspaceView: View {
    @ObservedObject var appModel: AppModel
    @StateObject private var vm = AgentsWorkspaceModel()
    let worker: CaptureWorker
    var onOpenHidden: (() -> Void)? = nil

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    private var policy: AgentReadPolicy {
        appModel.agentAccessPolicy
    }

    private var canSeeItems: [AgentEvaluatedItem] {
        filterBySearch(vm.previewItems.filter { $0.decision.isAllowed })
    }

    private var allBlockedItems: [AgentEvaluatedItem] {
        filterBySearch(vm.previewItems.filter { !$0.decision.isAllowed })
    }

    private var blockedReasonSummaries: [AgentBlockReasonSummary] {
        AgentEgressEvaluator.blockReasonSummaries(for: allBlockedItems)
    }

    private var activeBlockedReasonKeys: Set<String> {
        let validKeys = Set(blockedReasonSummaries.map(\.id))
        return vm.selectedBlockedReasonKeys.intersection(validKeys)
    }

    private var blockedItems: [AgentEvaluatedItem] {
        AgentEgressEvaluator.filterBlockedItems(allBlockedItems, selectedReasonKeys: activeBlockedReasonKeys)
    }

    private func filterBySearch(_ items: [AgentEvaluatedItem]) -> [AgentEvaluatedItem] {
        let q = vm.feedSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            let e = item.item.primary
            return e.app.localizedCaseInsensitiveContains(q)
                || e.title.localizedCaseInsensitiveContains(q)
                || e.subtitle.localizedCaseInsensitiveContains(q)
                || e.body.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredApps: [String] {
        let q = vm.appSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return vm.discoveredApps }
        return vm.discoveredApps.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var allowedAppsList: [String] {
        filteredApps.filter { policy.isAppAllowed($0) }
    }

    private var offAppsList: [String] {
        filteredApps.filter { !policy.isAppAllowed($0) }
    }

    private var headerSubtitle: String {
        let count = vm.discoveredApps.filter { policy.isAppAllowed($0) }.count
        let appText = count == 1 ? "1 app allowed" : "\(count) apps allowed"
        let historyText: String
        if let h = policy.maxLookbackHours {
            historyText = h == 24 ? "24 hours" : "\(h / 24) days"
        } else {
            historyText = "All time"
        }
        return policy.enabled
            ? "\(appText) · \(historyText) · \(policy.maxLimit)/request"
            : "Paused · \(count) \(count == 1 ? "app" : "apps") configured"
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 10) {
                headerBar

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)

                HSplitView {
                    appsPane
                        .frame(minWidth: 230, idealWidth: 268, maxWidth: 330)
                    previewAndLogPane
                        .frame(minWidth: 340, maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if vm.showingPrivacyRules {
                overlayBackdrop(dismiss: { vm.showingPrivacyRules = false }) {
                    privacyRulesSheet
                }
            } else if vm.showingConnectSheet {
                overlayBackdrop(dismiss: { vm.showingConnectSheet = false }) {
                    connectSheet
                }
            } else if let item = vm.inspectingJSONItem {
                overlayBackdrop(dismiss: { vm.inspectingJSONItem = nil }) {
                    jsonInspectorSheet(for: item)
                }
            }
        }
        .onKeyPress(.escape) {
            if vm.showingPrivacyRules {
                vm.showingPrivacyRules = false
                return .handled
            }
            if vm.showingConnectSheet {
                vm.showingConnectSheet = false
                return .handled
            }
            if vm.inspectingJSONItem != nil {
                vm.inspectingJSONItem = nil
                return .handled
            }
            return .ignored
        }
        .onAppear {
            appModel.refreshAgentAccess()
            vm.reload(appModel: appModel, worker: worker)
        }
        .onChange(of: appModel.agentAccessPolicy) { _, _ in
            vm.reload(appModel: appModel, worker: worker)
        }
    }

    private func overlayBackdrop<Content: View>(
        dismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let modalSurface = colorScheme == .dark
            ? Color(red: 0.135, green: 0.14, blue: 0.15)
            : Color(red: 0.99, green: 0.99, blue: 0.995)

        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

            content()
                .background(modalSurface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(tokens.hairlineStrong, lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 26, y: 12)
                .padding(24)
        }
        .transition(.opacity)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Agents")
                    .font(.system(size: 16, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if !appModel.privacyDriftReport.items(for: .localAgent).filter({ $0.severity >= .warning }).isEmpty {
                    Button {
                        appModel.openPrivacyWorkspace()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 10.5))
                            Text("Drift")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.84, green: 0.28, blue: 0.24))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color(red: 0.84, green: 0.28, blue: 0.24).opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("Open Privacy Control Plane to reconcile drift")
                }
                Toggle("Enable read-only local agent access", isOn: Binding(
                    get: { policy.enabled },
                    set: { enabled in
                        var updated = policy
                        updated.enabled = enabled
                        if enabled, updated.allowedApps == nil {
                            updated.allowedApps = []
                        }
                        appModel.requestAgentAccessChange(
                            updated,
                            title: enabled ? "Enable Local AI / MCP Access?" : "Disable Local AI / MCP Access"
                        )
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
            }

            Divider().frame(height: 16)

            Button("Privacy Rules") {
                vm.showingPrivacyRules = true
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

            Button("Connect Agent") {
                vm.connectFeedback = nil
                vm.dryTestJSON = nil
                vm.showingConnectSheet = true
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
        }
    }

    // MARK: - Left Pane: Apps

    private var appsPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Apps")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                TextField("Filter", text: $vm.appSearch)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 118)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    appSectionHeader("Allowed", count: allowedAppsList.count)
                    if allowedAppsList.isEmpty {
                        Text("No apps allowed yet. Turn on any app below to let AI assistants read it.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                    } else {
                        ForEach(allowedAppsList, id: \.self) { appName in
                            appRow(appName, isAllowed: true)
                                .id("allowed-\(appName)")
                            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                        }
                    }

                    appSectionHeader("Off", count: offAppsList.count)
                    if offAppsList.isEmpty {
                        Text(vm.discoveredApps.isEmpty ? "No captured apps yet." : "All matching apps are allowed.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(12)
                    } else {
                        ForEach(offAppsList, id: \.self) { appName in
                            appRow(appName, isAllowed: false)
                                .id("off-\(appName)")
                            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                        }
                    }
                }
            }
        }
    }

    private func appSectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(count)")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tokens.subtleFill)
    }

    private func appRow(_ appName: String, isAllowed: Bool) -> some View {
        let override = policy.appOverride(forApp: appName) ?? AgentAppPolicyOverride()
        let editing = isAllowed && vm.expandedAppName == appName
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if isAllowed {
                    Button {
                        vm.expandedAppName = editing ? nil : appName
                    } label: {
                        HStack(spacing: 8) {
                            appBadgeIcon(appName)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(appName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                HStack(spacing: 3) {
                                    Text(override.summaryLabel)
                                        .lineLimit(1)
                                    Image(systemName: editing ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 8) {
                        appBadgeIcon(appName)
                        Text(appName)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Toggle("", isOn: Binding(
                    get: { appModel.agentAccessPolicy.isAppAllowed(appName) },
                    set: { enabled in
                        var updated = appModel.agentAccessPolicy
                        updated.setAppAllowed(appName, allowed: enabled, allKnownApps: vm.discoveredApps)
                        if !enabled, vm.expandedAppName == appName {
                            vm.expandedAppName = nil
                        }
                        appModel.requestAgentAccessChange(
                            updated,
                            title: enabled ? "Allow \(appName) for Local AI?" : "Turn Off \(appName)"
                        )
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .id("toggle-\(appName)-\(isAllowed ? "on" : "off")")
            }

            if editing {
                appInlineEditor(appName: appName, override: override)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func appInlineEditor(appName: String, override: AgentAppPolicyOverride) -> some View {
        let customFlags = override.customProtections ?? policy.protections
        let ignoredSet = Set(override.ignoredGlobalBlockedWords.map { $0.lowercased() })
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Visible fields")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    fieldToggle("Title", isOn: override.fields.title) { val in
                        updateAppOverride(appName) { $0.fields.title = val }
                    }
                    fieldToggle("Subtitle", isOn: override.fields.subtitle) { val in
                        updateAppOverride(appName) { $0.fields.subtitle = val }
                    }
                    fieldToggle("Body", isOn: override.fields.body) { val in
                        updateAppOverride(appName) { $0.fields.body = val }
                    }
                }
            }

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            HStack {
                Text("Redaction")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Redaction", selection: Binding(
                    get: { override.protectionMode },
                    set: { mode in
                        updateAppOverride(appName) {
                            $0.protectionMode = mode
                            if mode == .custom && $0.customProtections == nil {
                                $0.customProtections = policy.protections
                            }
                        }
                    }
                )) {
                    ForEach(AgentProtectionMode.allCases, id: \.self) { mode in
                        Text(mode.displayLabel).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 138)
            }

            if override.protectionMode == .custom {
                VStack(alignment: .leading, spacing: 6) {
                    customFlagToggle("Block 2FA codes", isOn: customFlags.blockOTPCodes) { val in
                        updateAppOverride(appName) {
                            var f = $0.customProtections ?? policy.protections
                            f.blockOTPCodes = val
                            $0.customProtections = f
                        }
                    }
                    customFlagToggle("Block banking alerts", isOn: customFlags.blockFinancialAlerts) { val in
                        updateAppOverride(appName) {
                            var f = $0.customProtections ?? policy.protections
                            f.blockFinancialAlerts = val
                            $0.customProtections = f
                        }
                    }
                    customFlagToggle("Redact links & cards", isOn: customFlags.redactSensitiveDetails) { val in
                        updateAppOverride(appName) {
                            var f = $0.customProtections ?? policy.protections
                            f.redactSensitiveDetails = val
                            $0.customProtections = f
                        }
                    }
                    customFlagToggle("Redact phones & emails", isOn: customFlags.redactContacts) { val in
                        updateAppOverride(appName) {
                            var f = $0.customProtections ?? policy.protections
                            f.redactContacts = val
                            $0.customProtections = f
                        }
                    }

                    Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.vertical, 2)

                    customFlagToggle("Use global blocked words", isOn: override.includeGlobalBlockedWords) { val in
                        updateAppOverride(appName) { $0.includeGlobalBlockedWords = val }
                    }

                    if override.includeGlobalBlockedWords, !policy.blockedWords.isEmpty {
                        Text("Click a global word to ignore on \(appName):")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        FlowChipsView(words: policy.blockedWords) { word in
                            let isIgnored = ignoredSet.contains(word.lowercased())
                            Button {
                                updateAppOverride(appName) {
                                    if isIgnored {
                                        $0.ignoredGlobalBlockedWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
                                    } else {
                                        $0.ignoredGlobalBlockedWords.append(word)
                                    }
                                }
                            } label: {
                                Text(word)
                                    .font(.system(size: 11.5))
                                    .strikethrough(isIgnored)
                                    .foregroundStyle(isIgnored ? .tertiary : .primary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(isIgnored ? Color.clear : tokens.subtleFill, in: RoundedRectangle(cornerRadius: 5))
                                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(tokens.hairline, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text("\(appName)-only blocked words")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)

                    if !override.blockedWords.isEmpty {
                        FlowChipsView(words: override.blockedWords) { word in
                            HStack(spacing: 4) {
                                Text(word).font(.system(size: 11.5))
                                Button {
                                    updateAppOverride(appName) {
                                        $0.blockedWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(tokens.hairline, lineWidth: 0.5))
                        }
                    }

                    HStack(spacing: 6) {
                        TextField("Add word…", text: Binding(
                            get: { vm.appKeywordDrafts[appName] ?? "" },
                            set: { vm.appKeywordDrafts[appName] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { commitAppBlockedWord(appName) }

                        Button("Add") { commitAppBlockedWord(appName) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
            Rectangle().fill(tokens.hairlineStrong).frame(width: 1.5)
        }
        .padding(.leading, 12)
    }

    private func fieldToggle(_ title: String, isOn: Bool, onChange: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { newVal in
            MainActor.assumeIsolated { onChange(newVal) }
        }))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.system(size: 12))
    }

    private func customFlagToggle(_ title: String, isOn: Bool, onChange: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { newVal in
            MainActor.assumeIsolated { onChange(newVal) }
        }))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.system(size: 12))
    }

    private func updateAppOverride(_ appName: String, mutate: (inout AgentAppPolicyOverride) -> Void) {
        var updated = policy
        var ov = updated.appOverride(forApp: appName) ?? AgentAppPolicyOverride()
        mutate(&ov)
        updated.setAppOverride(ov, forApp: appName)
        appModel.requestAgentAccessChange(updated, title: "Update \(appName) AI Access Rules")
    }

    private func commitAppBlockedWord(_ appName: String) {
        let word = (vm.appKeywordDrafts[appName] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        updateAppOverride(appName) { ov in
            if !ov.blockedWords.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                ov.blockedWords.append(word)
            }
        }
        vm.appKeywordDrafts[appName] = ""
    }

    private func appBadgeIcon(_ appName: String) -> some View {
        let initials = String(appName.prefix(2))
        return Text(initials)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(tokens.hairline, lineWidth: 0.5))
    }

    // MARK: - Right Pane: Live Preview & Query Log

    private var previewTabBar: some View {
        HStack(spacing: 2) {
            previewTabButton(.canSee, title: "What AI can see", count: canSeeItems.count, width: 146)
            previewTabButton(.blocked, title: "Blocked", count: blockedItems.count, width: 96)
            previewTabButton(.queries, title: "Query log", count: vm.queryLog.count, width: 106)
        }
        .padding(2)
        .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(tokens.hairline, lineWidth: 0.5)
        )
        .fixedSize()
    }

    private func previewTabButton(
        _ tab: AgentsPreviewTab,
        title: String,
        count: Int,
        width: CGFloat
    ) -> some View {
        let selected = vm.activeTab == tab
        return Button {
            vm.activeTab = tab
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? .primary : .secondary)
            .frame(width: width, height: 22)
            .background(
                selected
                    ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
            )
            .shadow(
                color: selected && colorScheme == .light ? Color.black.opacity(0.08) : .clear,
                radius: 1.5,
                y: 0.5
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var queryLogFilterBar: some View {
        HStack(spacing: 2) {
            ForEach(AgentsQueryFilter.allCases) { f in
                let selected = vm.queryLogFilter == f
                Button {
                    vm.queryLogFilter = f
                } label: {
                    Text(f.rawValue)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(
                            selected
                                ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .stroke(tokens.hairline, lineWidth: 0.5)
        )
        .fixedSize()
    }

    private var previewAndLogPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                previewTabBar

                Spacer(minLength: 8)

                Group {
                    if vm.activeTab == .queries {
                        queryLogFilterBar
                    } else {
                        TextField("Search", text: $vm.feedSearch)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 170)
                    }
                }
                .frame(width: 224, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            if vm.activeTab == .blocked, !blockedReasonSummaries.isEmpty {
                blockedReasonFilterBar
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
            }

            if !policy.enabled {
                HStack(spacing: 8) {
                    Text("Read-only access is paused — previewing what agents will see once you turn it on.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Turn on") {
                        var updated = policy
                        updated.enabled = true
                        if updated.allowedApps == nil { updated.allowedApps = [] }
                        appModel.requestAgentAccessChange(updated, title: "Enable Local AI / MCP Access?")
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(tokens.subtleFill)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch vm.activeTab {
                    case .canSee:
                        if canSeeItems.isEmpty {
                            emptyFeedMessage(
                                title: "No notifications match your current rules",
                                detail: "Turn on an app on the left to preview what an AI assistant will see."
                            )
                        } else {
                            ForEach(canSeeItems) { item in
                                canSeeRow(item)
                                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                            }
                        }

                    case .blocked:
                        if blockedItems.isEmpty {
                            emptyFeedMessage(
                                title: activeBlockedReasonKeys.isEmpty ? "No blocked notifications" : "No notifications match selected reasons",
                                detail: activeBlockedReasonKeys.isEmpty
                                    ? "Notifications excluded by app toggles, privacy rules, or Hide Rules appear here."
                                    : "Clear or adjust the selected blocked reason filters above to see more items."
                            )
                        } else {
                            ForEach(blockedItems) { item in
                                blockedRow(item)
                                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                            }
                        }

                    case .queries:
                        queryLogBody
                    }
                }
            }
        }
    }

    private func emptyFeedMessage(title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
    }

    private func canSeeRow(_ evaluated: AgentEvaluatedItem) -> some View {
        let entry = evaluated.item.primary
        guard case .allowed(let payload) = evaluated.decision else {
            return AnyView(EmptyView())
        }
        let allHidden = payload.title == nil && payload.subtitle == nil && payload.body == nil
        return AnyView(
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.app)
                            .font(.system(size: 12, weight: .semibold))
                        Text(RelativeTimeFormat.elapsed(since: entry.capturedAt))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        if !entry.isRead {
                            Circle().fill(tokens.accent).frame(width: 6, height: 6)
                        }
                        if allHidden {
                            Text("App & time only")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.accent)
                        } else if !payload.hiddenFields.isEmpty {
                            Text("\(payload.hiddenFields.map(\.capitalized).joined(separator: " & ")) hidden")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.accent)
                        }
                        if !payload.redactions.isEmpty {
                            Text(payload.redactions.joined(separator: ", "))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                    }

                    if allHidden {
                        Text("Notification arrived — title, subtitle, and body are hidden.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        if let title = payload.title, !title.isEmpty {
                            Text(title)
                                .font(.system(size: 13, weight: .medium))
                        }
                        if let subtitle = payload.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        if let body = payload.body {
                            if !body.isEmpty {
                                Text(body)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        } else {
                            Text("Body hidden")
                                .font(.system(size: 12).italic())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 8)

                Menu {
                    Button("View exact JSON…") {
                        vm.inspectingJSONItem = evaluated
                    }
                    if payload.body != nil {
                        Button("Hide Body for \(entry.app)") {
                            updateAppOverride(entry.app) { $0.fields.body = false }
                        }
                    }
                    Button("Hide this notification") {
                        vm.hideNotification(entry.id, appModel: appModel, worker: worker)
                    }
                    Divider()
                    Button("Turn off \(entry.app)", role: .destructive) {
                        var updated = policy
                        updated.setAppAllowed(entry.app, allowed: false)
                        appModel.updateAgentAccess(updated)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        )
    }

    private func blockReasonColor(for ruleID: String) -> Color {
        switch ruleID {
        case "filter:otp_2fa":
            return .red
        case "filter:financial":
            return .orange
        case "filter:keyword", "filter:app_keyword":
            return .purple
        case "policy:hide_rule_title", "policy:hide_rule_body", "policy:hide_rule_app", "policy:individually_hidden":
            return .indigo
        case "policy:lookback_exceeded":
            return .teal
        case "policy:not_allowlisted":
            return .secondary
        default:
            return .red
        }
    }

    private func toggleBlockedReasonFilter(_ key: String) {
        if vm.selectedBlockedReasonKeys.contains(key) {
            vm.selectedBlockedReasonKeys.remove(key)
        } else {
            vm.selectedBlockedReasonKeys.insert(key)
        }
    }

    private var blockedReasonFilterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let allSelected = activeBlockedReasonKeys.isEmpty
                    Button {
                        vm.selectedBlockedReasonKeys.removeAll()
                    } label: {
                        HStack(spacing: 4) {
                            Text("All")
                                .font(.system(size: 11, weight: allSelected ? .semibold : .medium))
                            Text("\(allBlockedItems.count)")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(allSelected ? .primary : .secondary)
                        }
                        .foregroundStyle(allSelected ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            allSelected
                                ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                : tokens.subtleFill,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                allSelected ? tokens.accent.opacity(0.45) : tokens.hairline,
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(.plain)

                    ForEach(blockedReasonSummaries) { summary in
                        let selected = activeBlockedReasonKeys.contains(summary.id)
                        let tint = blockReasonColor(for: summary.ruleID)
                        Button {
                            toggleBlockedReasonFilter(summary.id)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(tint)
                                    .frame(width: 6, height: 6)
                                Text(summary.label)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                Text("\(summary.count)")
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(selected ? .primary : .secondary)
                            }
                            .foregroundStyle(selected ? .primary : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                selected
                                    ? tint.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                    : tokens.subtleFill,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    selected ? tint.opacity(0.55) : tokens.hairline,
                                    lineWidth: 0.75
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !activeBlockedReasonKeys.isEmpty {
                Button("Clear") {
                    vm.selectedBlockedReasonKeys.removeAll()
                }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .medium))
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(tokens.subtleFill.opacity(0.55))
    }

    private func highlightedText(
        _ text: String,
        field: AgentBlockHighlightField,
        spans: [AgentBlockHighlightSpan]
    ) -> Text {
        let fieldSpans = spans
            .filter { $0.field == field && $0.range != nil }
            .sorted { lhs, rhs in
                guard let lr = lhs.range, let rr = rhs.range else { return false }
                // Apply broader spans (e.g. full-field hide rules) first so narrower matches layer on top.
                return text.distance(from: lr.lowerBound, to: lr.upperBound)
                    > text.distance(from: rr.lowerBound, to: rr.upperBound)
            }
        guard !fieldSpans.isEmpty else {
            return Text(text)
        }
        var attributed = AttributedString(text)
        let fullCount = text.count
        for span in fieldSpans {
            guard let swiftRange = span.range,
                  let attrRange = Range<AttributedString.Index>(swiftRange, in: attributed) else {
                continue
            }
            let tint = blockReasonColor(for: span.ruleID)
            let isWholeField = text.distance(from: swiftRange.lowerBound, to: swiftRange.upperBound) == fullCount
            attributed[attrRange].backgroundColor = tint.opacity(
                isWholeField
                    ? (colorScheme == .dark ? 0.18 : 0.10)
                    : (colorScheme == .dark ? 0.32 : 0.20)
            )
            attributed[attrRange].foregroundColor = colorScheme == .dark ? .white : .primary
            if !isWholeField {
                attributed[attrRange].underlineStyle = .single
            }
        }
        return Text(attributed)
    }

    private func blockedRow(_ evaluated: AgentEvaluatedItem) -> some View {
        let entry = evaluated.item.primary
        guard case .blocked(let reasons) = evaluated.decision else {
            return AnyView(EmptyView())
        }
        let highlights = AgentEgressEvaluator.blockHighlights(for: entry, reasons: reasons)
        let appHighlight = highlights.first { $0.field == .app }
        let timeHighlight = highlights.first { $0.field == .timestamp }
        let appAllowed = policy.isAppAllowed(entry.app)
        return AnyView(
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let appHighlight {
                            let tint = blockReasonColor(for: appHighlight.ruleID)
                            Text(entry.app)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(tint.opacity(colorScheme == .dark ? 0.24 : 0.14), in: RoundedRectangle(cornerRadius: 4))
                        } else {
                            Text(entry.app)
                                .font(.system(size: 12, weight: .semibold))
                        }

                        if let timeHighlight {
                            let tint = blockReasonColor(for: timeHighlight.ruleID)
                            Text(RelativeTimeFormat.elapsed(since: entry.capturedAt))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(tint.opacity(colorScheme == .dark ? 0.24 : 0.14), in: RoundedRectangle(cornerRadius: 4))
                        } else {
                            Text(RelativeTimeFormat.elapsed(since: entry.capturedAt))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    FlowChipsView(words: reasons.map(\.filterKey)) { key in
                        if let reason = reasons.first(where: { $0.filterKey == key }) {
                            let tint = blockReasonColor(for: reason.ruleID)
                            let isFiltered = activeBlockedReasonKeys.contains(key)
                            Button {
                                toggleBlockedReasonFilter(key)
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(tint)
                                        .frame(width: 5, height: 5)
                                    Text(reason.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(colorScheme == .dark ? .primary : tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    tint.opacity(
                                        isFiltered
                                            ? (colorScheme == .dark ? 0.30 : 0.18)
                                            : (colorScheme == .dark ? 0.16 : 0.09)
                                    ),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        tint.opacity(isFiltered ? 0.65 : 0.25),
                                        lineWidth: 0.75
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .help("Click to filter by \"\(reason.label)\"")
                        }
                    }

                    if !entry.title.isEmpty {
                        highlightedText(entry.title, field: .title, spans: highlights)
                            .font(.system(size: 13, weight: .medium))
                    }
                    if !entry.subtitle.isEmpty {
                        highlightedText(entry.subtitle, field: .subtitle, spans: highlights)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if !entry.body.isEmpty {
                        highlightedText(entry.body, field: .body, spans: highlights)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }

                Spacer(minLength: 8)

                if !appAllowed || entry.individuallyHidden || entry.filtered {
                    Menu {
                        if !appAllowed {
                            Button("Turn on \(entry.app)") {
                                var updated = policy
                                updated.setAppAllowed(entry.app, allowed: true)
                                appModel.requestAgentAccessChange(updated, title: "Allow \(entry.app) for Local AI?")
                            }
                        }
                        if entry.individuallyHidden {
                            Button("Unhide notification") {
                                vm.restoreNotification(entry.id, appModel: appModel, worker: worker)
                            }
                        }
                        if entry.filtered, let onOpenHidden {
                            Button("Manage Hide Rules in Hidden…") {
                                onOpenHidden()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        )
    }

    private var queryLogBody: some View {
        let filteredQueries: [(MCPAuditQueryRecord, [MCPAuditEventRecord])] = vm.queryLog.compactMap { q in
            let matching = q.events.filter { vm.queryLogFilter.matches($0.decision) }
            guard !matching.isEmpty || (vm.queryLogFilter == .all && q.events.isEmpty) else { return nil }
            return (q, matching)
        }
        return Group {
            if filteredQueries.isEmpty {
                emptyFeedMessage(
                    title: "No logged MCP queries yet",
                    detail: "When an AI client queries notifdex-mcp, every shared, redacted, and blocked decision is recorded locally in mcp-audit.db."
                )
            } else {
                ForEach(filteredQueries, id: \.0.id) { query, events in
                    queryLogRow(query, events: events)
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                }
                HStack {
                    Text("Stored locally in mcp-audit.db (7-day rolling TTL, never synced).")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Clear log") {
                        vm.clearQueryLog(appModel: appModel, worker: worker)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func queryLogRow(_ query: MCPAuditQueryRecord, events: [MCPAuditEventRecord]) -> some View {
        let expanded = vm.expandedQueryIDs.contains(query.id)
        var summaryParts: [String] = []
        if query.sharedCount > 0 { summaryParts.append("\(query.sharedCount) shared") }
        if query.redactedCount > 0 { summaryParts.append("\(query.redactedCount) redacted") }
        if query.blockedCount > 0 { summaryParts.append("\(query.blockedCount) blocked") }

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if expanded { vm.expandedQueryIDs.remove(query.id) }
                else { vm.expandedQueryIDs.insert(query.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(query.clientName)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(query.toolName)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text("(\(query.argsSummary))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(summaryParts.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("· \(RelativeTimeFormat.elapsed(since: query.occurredAt))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded, !events.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(events) { ev in
                        HStack(alignment: .top, spacing: 8) {
                            Circle()
                                .fill(ev.decision == .shared ? Color.green : ev.decision == .redacted ? Color.orange : Color.secondary)
                                .frame(width: 6, height: 6)
                                .padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(ev.appLabel) · \(ev.decision.rawValue.capitalized)")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(ev.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            if policy.isAppAllowed(ev.appLabel) {
                                Button("Turn off") {
                                    var updated = policy
                                    updated.setAppAllowed(ev.appLabel, allowed: false)
                                    appModel.updateAgentAccess(updated)
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                            }
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Privacy Rules Sheet

    private var privacyRulesSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Global privacy rules")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Applies to all allowed apps unless customized per app")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Privacy Control Plane →") {
                    vm.showingPrivacyRules = false
                    appModel.openPrivacyWorkspace()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                Button("Done") { vm.showingPrivacyRules = false }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(18)

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            ScrollView {
                HStack(alignment: .top, spacing: 24) {
                    // Column 1: Query limits & global blocked words
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Query limits")
                                .font(.system(size: 13, weight: .semibold))

                            LabeledContent("History window") {
                                Picker("History window", selection: Binding(
                                    get: { policy.maxLookbackHours ?? 0 },
                                    set: { hours in
                                        var updated = policy
                                        updated.maxLookbackHours = hours > 0 ? hours : nil
                                        appModel.requestAgentAccessChange(updated, title: "Change AI History Window")
                                    }
                                )) {
                                    Text("Last 24 hours").tag(24)
                                    Text("Last 3 days").tag(72)
                                    Text("Last 7 days").tag(168)
                                    Text("Last 30 days").tag(720)
                                    Text("All time").tag(0)
                                }
                                .labelsHidden()
                                .frame(width: 135)
                            }
                            .font(.system(size: 12.5))

                            LabeledContent("Max results per request") {
                                Picker("Max results", selection: Binding(
                                    get: { policy.maxLimit },
                                    set: { limit in
                                        var updated = policy
                                        updated.maxLimit = limit
                                        appModel.requestAgentAccessChange(updated, title: "Change AI Max Results Per Request")
                                    }
                                )) {
                                    ForEach([10, 25, 50, 100], id: \.self) { count in
                                        Text("\(count)").tag(count)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 90)
                            }
                            .font(.system(size: 12.5))

                            Text("Page size per tool call. Agents use a cursor to fetch older pages within your history window.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("Global blocked words")
                                    .font(.system(size: 13, weight: .semibold))
                                infoIconButton(id: "global-kw")
                            }

                            if vm.expandedInfoIDs.contains("global-kw") {
                                Text("Checks title, subtitle, and body (case-insensitive):\n• Single word (salary): blocks any alert containing it.\n• Multiple words (chase card): blocks when all words appear anywhere, even with gaps.\n• Quoted phrase (\"wire transfer\"): matches exact word order.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .padding(10)
                                    .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                            }

                            if policy.blockedWords.isEmpty {
                                Text("None")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.tertiary)
                            } else {
                                FlowChipsView(words: policy.blockedWords) { word in
                                    HStack(spacing: 4) {
                                        Text(word).font(.system(size: 11.5))
                                        Button {
                                            var updated = policy
                                            updated.blockedWords.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
                                            appModel.requestAgentAccessChange(updated, title: "Remove Global Blocked Word")
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                                }
                            }

                            HStack(spacing: 6) {
                                TextField("e.g. salary or \"wire transfer\"", text: $vm.globalKeywordDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .onSubmit { commitGlobalBlockedWord() }
                                Button("Add") { commitGlobalBlockedWord() }
                                    .controlSize(.small)
                            }
                        }

                        Divider()

                        HStack {
                            Text("Start fresh (default-deny)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Turn off all apps", role: .destructive) {
                                var updated = policy
                                updated.allowedApps = []
                                appModel.updateAgentAccess(updated)
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle().fill(tokens.hairline).frame(width: 0.5)

                    // Column 2: Automatic protections with (i) explainers
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Automatic protections")
                            .font(.system(size: 13, weight: .semibold))

                        protectionRuleRow(
                            id: "otp",
                            title: "Block 2FA & login codes",
                            subtitle: "Drops verification codes and authenticator alerts",
                            explanation: "Scans title, subtitle, and body locally for 4–8 digit codes paired with auth terms (code, OTP, 2FA, verification, passcode) and blocks authenticator apps (1Password, Authy, Duo). Fail-closed on errors.",
                            isOn: Binding(
                                get: { policy.protections.blockOTPCodes },
                                set: { val in
                                    var updated = policy
                                    updated.protections.blockOTPCodes = val
                                    appModel.requestAgentAccessChange(updated, title: val ? "Enable 2FA Blocking" : "Disable 2FA & Login Code Blocking?")
                                }
                            )
                        )

                        protectionRuleRow(
                            id: "financial",
                            title: "Block banking & payment alerts",
                            subtitle: "Drops bank apps, charges, and balances",
                            explanation: "Blocks alerts from recognized financial apps (Chase, Amex, Mercury, Venmo, etc.) or messages containing transaction cues (charge of $, card ending in, balance:, wire transfer).",
                            isOn: Binding(
                                get: { policy.protections.blockFinancialAlerts },
                                set: { val in
                                    var updated = policy
                                    updated.protections.blockFinancialAlerts = val
                                    appModel.requestAgentAccessChange(updated, title: val ? "Enable Banking Protection" : "Disable Banking & Payment Protection?")
                                }
                            )
                        )

                        protectionRuleRow(
                            id: "redact",
                            title: "Redact sensitive details",
                            subtitle: "Replaces login links, cards, and SSNs with [redacted]",
                            explanation: "Keeps allowed messages readable while replacing sensitive spans across title, subtitle, and body: magic/reset URLs ([link redacted]), Luhn-valid card numbers & 'card ending in' ([card redacted]), and SSNs ([number redacted]).",
                            isOn: Binding(
                                get: { policy.protections.redactSensitiveDetails },
                                set: { val in
                                    var updated = policy
                                    updated.protections.redactSensitiveDetails = val
                                    appModel.requestAgentAccessChange(updated, title: val ? "Enable Sensitive Detail Redaction" : "Disable Sensitive Detail Redaction?")
                                }
                            )
                        )

                        protectionRuleRow(
                            id: "handles",
                            title: "Redact phone numbers & emails",
                            subtitle: "Strips emails and phones from alerts and People search",
                            explanation: "Scans title, subtitle, and body to replace emails ([email redacted]) and phone numbers ([phone redacted]) regardless of which field an app puts them in, and omits linked handles from search_people.",
                            isOn: Binding(
                                get: { policy.protections.redactContacts },
                                set: { val in
                                    var updated = policy
                                    updated.protections.redactContacts = val
                                    appModel.requestAgentAccessChange(updated, title: val ? "Enable Contact Redaction" : "Disable Phone & Email Redaction?")
                                }
                            )
                        )

                        protectionRuleRow(
                            id: "synced-contacts",
                            title: "Exclude unlinked Apple Contacts from MCP",
                            subtitle: "Keeps synced Apple Contacts with no linked alerts hidden from search_people",
                            explanation: "When enabled (default), contacts synced from Apple Contacts that have no linked notifications are excluded from MCP search_people responses.",
                            isOn: Binding(
                                get: { !policy.includeSyncedContacts },
                                set: { exclude in
                                    var updated = policy
                                    updated.includeSyncedContacts = !exclude
                                    appModel.requestAgentAccessChange(updated, title: exclude ? "Exclude Unlinked Apple Contacts" : "Expose Synced Apple Contacts to MCP?")
                                }
                            )
                        )

                        Text("Note: Local redaction is defense-in-depth, not a guarantee against PII leakage or prompt injection. Notifdex cannot detect whether your AI client runs locally or sends text to a cloud LLM API.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
            }
        }
        .frame(width: 660, height: 480)
    }

    private func protectionRuleRow(
        id: String,
        title: String,
        subtitle: String,
        explanation: String,
        isOn: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title).font(.system(size: 12.5, weight: .medium))
                        infoIconButton(id: id)
                    }
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
            }
            if vm.expandedInfoIDs.contains(id) {
                Text(explanation)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func infoIconButton(id: String) -> some View {
        Button {
            vm.toggleInfo(id)
        } label: {
            Image(systemName: vm.expandedInfoIDs.contains(id) ? "info.circle.fill" : "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func commitGlobalBlockedWord() {
        let word = vm.globalKeywordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        var updated = policy
        if !updated.blockedWords.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
            updated.blockedWords.append(word)
            appModel.updateAgentAccess(updated)
        }
        vm.globalKeywordDraft = ""
    }

    // MARK: - Connect Sheet

    private var connectSheet: some View {
        let binCommand = appModel.agentMCPCommand
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect an AI client")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Read-only local MCP via \(binCommand)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { vm.showingConnectSheet = false }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(18)

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(red: 0.86, green: 0.54, blue: 0.22))
                            .padding(.top, 1)
                        Text("Local stdio boundary: notifdex-mcp runs locally on your Mac, but Notifdex cannot detect whether a connected AI client uses a local model or sends returned notification text to a cloud LLM provider. Once sent to a cloud API, text cannot be recalled.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))

                    LabeledContent("Client") {
                        Picker("Client", selection: $vm.selectedConnectClient) {
                            ForEach(AgentsConnectClient.allCases) { client in
                                Text(client.rawValue).tag(client)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 280)
                    }
                    .font(.system(size: 12.5, weight: .medium))

                    connectClientBody(command: binCommand)

                    Divider()

                    HStack(spacing: 10) {
                        Text("Binary:")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(binCommand)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Copy") { vm.copyToClipboard(binCommand, label: "Copied command") }
                            .buttonStyle(.link)
                            .font(.system(size: 12))

                        Spacer()

                        if let fb = vm.connectFeedback {
                            Text(fb)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.green)
                        }
                        Button("Test locally") {
                            vm.runLocalDryTest(appModel: appModel, worker: worker)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }

                    if let json = vm.dryTestJSON {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sample response (list_notifications)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            ScrollView([.horizontal, .vertical]) {
                                Text(json)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 150)
                            .padding(10)
                            .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 500, height: 420)
    }

    @ViewBuilder
    private func connectClientBody(command: String) -> some View {
        switch vm.selectedConnectClient {
        case .claudeCode:
            let snippet = "claude mcp add --transport stdio notifdex -- \(command)"
            connectSnippetBlock(
                hint: "Run once in Terminal:",
                code: snippet
            )

        case .codexCLI:
            let snippet = "codex mcp add notifdex -- \(command)"
            connectSnippetBlock(
                hint: "Run once in Terminal:",
                code: snippet
            )

        case .mcpJSON:
            let snippet = """
            {
              "mcpServers": {
                "notifdex": {
                  "command": "\(command)",
                  "args": []
                }
              }
            }
            """
            connectSnippetBlock(
                hint: "Paste into your client's MCP config (Claude Desktop, Cursor, Antigravity, or Windsurf):",
                code: snippet,
                footer: "Claude Desktop: ~/Library/Application Support/Claude/claude_desktop_config.json\nCursor: ~/.cursor/mcp.json"
            )

        case .openClaw:
            VStack(alignment: .leading, spacing: 10) {
                connectInfoCard(
                    title: "Install from ClawHub",
                    body: "Search for the official notifdex skill in ClawHub to connect OpenClaw automatically via notifdex-mcp (with notifdex CLI fallback)."
                )
                let crawlbar = """
                {
                  "name": "notifdex",
                  "transport": "stdio",
                  "command": "\(command)"
                }
                """
                connectSnippetBlock(
                    hint: "Or for CrawlBar, save to ~/.crawlbar/apps/notifdex.json:",
                    code: crawlbar
                )
            }

        case .hermes:
            connectInfoCard(
                title: "Built-in Hermes Agent plugin",
                body: "Notifdex is included as a built-in Hermes Agent plugin. Enable the notifdex plugin in Hermes Agent—no manual JSON configuration is needed when Notifdex is installed via Homebrew."
            )

        case .cloud:
            connectInfoCard(
                title: "Remote MCP is not available yet",
                body: "ChatGPT and web-based assistants require a remote HTTPS MCP endpoint (Streamable HTTP). Notifdex currently supports local macOS stdio clients only so your notifications stay on-device; remote MCP is tracked in #285."
            )
        }
    }

    private func connectSnippetBlock(hint: String, code: String, footer: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") { vm.copyToClipboard(code, label: "Copied") }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
            }
            Text(code)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.hairline, lineWidth: 0.5))
            if let footer {
                Text(footer)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func connectInfoCard(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(body)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.hairline, lineWidth: 0.5))
    }

    // MARK: - JSON Inspector Sheet

    private func jsonInspectorSheet(for evaluated: AgentEvaluatedItem) -> some View {
        let dto: AgentNotificationDTO
        if case .allowed(let payload) = evaluated.decision {
            dto = AgentNotificationDTO(from: evaluated.item, redacted: payload)
        } else {
            dto = AgentNotificationDTO(from: evaluated.item)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let text = (try? encoder.encode(dto)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exact JSON sent to AI")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Payload returned by notifdex-mcp")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { vm.inspectingJSONItem = nil }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(16)
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
            ScrollView {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .frame(width: 480, height: 380)
    }
}

/// Simple wrapping chip layout using SwiftUI's native `Layout` protocol (macOS 14+).
private struct FlowChipsView<Content: View>: View {
    let words: [String]
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        FlowChipsLayout(spacing: 5) {
            ForEach(words, id: \.self) { word in
                content(word)
            }
        }
    }
}

private struct FlowChipsLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
#endif
