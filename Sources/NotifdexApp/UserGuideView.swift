#if os(macOS)
import NotifdexCore
import SwiftUI

enum UserGuideTopic: String, CaseIterable, Identifiable {
    case getStarted = "Get started"
    case agentsMCP = "AI & Agents (MCP)"
    case capture = "How capture works"
    case inbox = "Inbox and follow-ups"
    case people = "People and workspaces"
    case notes = "Notes"
    case recovery = "Recovery and troubleshooting"
    case shortcuts = "Keyboard shortcuts"
    case support = "Community & Support"

    var id: String { rawValue }

    var kicker: String {
        switch self {
        case .getStarted: "Setup"
        case .agentsMCP: "Read-Only Privacy Firewall"
        case .capture: "Architecture"
        case .inbox: "Daily Triage"
        case .people: "Relationship Memory"
        case .notes: "Notebook"
        case .recovery: "Reliability"
        case .shortcuts: "Navigation"
        case .support: "Links"
        }
    }

    var summary: String {
        switch self {
        case .getStarted:
            "Get Notifdex capturing macOS and forwarded iPhone notifications in two minutes."
        case .agentsMCP:
            "Let Claude, Codex, Cursor, Antigravity, OpenClaw, or Hermes Agent query selected notifications locally—without exposing 2FA codes, banking alerts, or private messages."
        case .capture:
            "How Notifdex reads macOS Notification Center previews and deduplicates revisions."
        case .inbox:
            "Search, filter, flag, hide, and schedule follow-ups across all captured apps."
        case .people:
            "Connect notifications across apps to people, workspaces, and reusable templates."
        case .notes:
            "Personal folders and shared People Notes in one offline notebook."
        case .recovery:
            "Fix missing forwarded iPhone alerts and run Visual or Silent Background Recovery."
        case .shortcuts:
            "Press ⌘/, choose Help → Keyboard Shortcuts, or open Settings → Shortcuts anytime."
        case .support:
            "Optional external channels for questions, bug reports, and product updates."
        }
    }

    var searchableText: String {
        "\(rawValue) \(kicker) \(summary)".lowercased()
    }
}

@MainActor
final class UserGuideModel: ObservableObject {
    @Published var selectedTopic: UserGuideTopic = .getStarted
    @Published var search = ""

    var filteredTopics: [UserGuideTopic] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return UserGuideTopic.allCases }
        return UserGuideTopic.allCases.filter { $0.searchableText.contains(q) }
    }
}

@MainActor
struct UserGuideView: View {
    var onShowSetupChecklist: (() -> Void)? = nil
    @StateObject private var model = UserGuideModel()

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        HSplitView {
            tocPane
                .frame(minWidth: 185, idealWidth: 215, maxWidth: 260)
            articlePane
                .frame(minWidth: 360, maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notifdexSurface(.inboxList)
    }

    private var tocPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Text("Notifdex Guide")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 4)
                    if let onShowSetupChecklist {
                        Button("Checklist") {
                            onShowSetupChecklist()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5, weight: .medium))
                    }
                }
                TextField("Search guide…", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }
            .padding(12)

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.filteredTopics) { topic in
                        let selected = model.selectedTopic == topic
                        Button {
                            model.selectedTopic = topic
                        } label: {
                            HStack(spacing: 8) {
                                Rectangle()
                                    .fill(selected ? tokens.accent : Color.clear)
                                    .frame(width: 2, height: 14)
                                Text(topic.rawValue)
                                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selected ? tokens.selectionFill : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
        }
        .background(tokens.sidebarPlane)
    }

    private var articlePane: some View {
        let topics = model.filteredTopics
        let activeTopic = topics.contains(model.selectedTopic) ? model.selectedTopic : (topics.first ?? .getStarted)
        let currentIndex = topics.firstIndex(of: activeTopic)
        let prevTopic: UserGuideTopic? = currentIndex.flatMap { $0 > 0 ? topics[$0 - 1] : nil }
        let nextTopic: UserGuideTopic? = currentIndex.flatMap { $0 + 1 < topics.count ? topics[$0 + 1] : nil }

        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(activeTopic.kicker)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                            Text(activeTopic.rawValue)
                                .font(.title2.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            Text(activeTopic.summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        if activeTopic == .getStarted, let onShowSetupChecklist {
                            Button("Show setup checklist") {
                                onShowSetupChecklist()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        }
                    }

                    Rectangle().fill(tokens.hairline).frame(height: 0.5)

                    topicBody(for: activeTopic)
                }
                .textSelection(.enabled)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(tokens.hairline).frame(height: 0.5)

            HStack {
                if let prevTopic {
                    Button("← \(prevTopic.rawValue)") {
                        model.selectedTopic = prevTopic
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
                Spacer()
                if let nextTopic {
                    Button("\(nextTopic.rawValue) →") {
                        model.selectedTopic = nextTopic
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func topicBody(for topic: UserGuideTopic) -> some View {
        switch topic {
        case .getStarted:
            stepsList([
                "Open the Notifdex menu-bar menu and choose App Center.",
                "Grant Notifdex Accessibility access in System Settings → Privacy & Security → Accessibility.",
                "In Apps, enable the notification sources you want to collect. For a custom app, enter the label as it appears in macOS.",
                "Send yourself a test notification and check Inbox. Closing App Center leaves collection running in the menu bar."
            ])
            calloutBox(
                title: "Local-first storage",
                body: "Captured alerts, people, and notes stay in a single local SQLite database on your Mac. Open Settings → Appearance → Show data folder anytime to inspect it."
            )

        case .agentsMCP:
            calloutBox(
                title: "Default-deny & strictly read-only",
                body: "AI access is off by default and starts with 0 apps allowed. Agents open capture.db in SQLite read-only mode (PRAGMA query_only = ON) and can never send, edit, or delete notifications."
            )
            stepsList([
                "Open the Agents tab in the sidebar. Leave 'Enable read-only local agent access' off while you configure—your live preview stays active while paused.",
                "Turn on only the apps you want AI to read (e.g., Calendar, Slack, Linear). Click any allowed app row to pick exact fields (Title, Subtitle, Body) or set app-specific redaction and blocked words.",
                "Review What AI can see vs Blocked to verify exact payloads, then open Privacy Rules to set your history window (24h–All time), page size (10–100), and automatic protections.",
                "Turn on Enable read-only local agent access, click Connect Agent, pick your client (Claude Code, Codex CLI, Claude Desktop / Cursor / Antigravity, OpenClaw, or Hermes Agent), and run Test locally."
            ])
            referenceTable(
                headers: ("Protection", "What it does locally before MCP returns data"),
                rows: [
                    ("Block 2FA & login codes", "Drops 4–8 digit verification codes and authenticator apps (1Password, Authy, Duo)."),
                    ("Block banking & payments", "Drops bank apps (Chase, Amex, Mercury, etc.) and transaction alerts."),
                    ("Redact sensitive details", "Replaces magic/reset links, card numbers, and SSNs inline with [redacted]."),
                    ("Redact phones & emails", "Strips emails and phone numbers across title, subtitle, body, and search_people."),
                    ("Blocked words", "Single words (salary), multi-word with gaps (chase card), or quoted exact phrases (\"wire transfer\"). Global or per-app with per-word ignore."),
                    ("Query log", "Records every AI request (shared, redacted, blocked) in local-only mcp-audit.db (7-day rolling TTL, never synced).")
                ]
            )

        case .capture:
            paragraphsList([
                "Notifdex reads notification previews that macOS makes available through Accessibility. This can include iPhone notifications forwarded to your Mac. Notifdex stores captured alerts and notes locally. Find the database through Settings → Appearance → Show data folder.",
                "A scan can see the same banner more than once. Notifdex skips repeats of the same captured rendering and can keep a new revision when its visible content changes. The capture time is when Notifdex saw the alert. Redacted previews, missing alerts, and interruptions can leave gaps."
            ])

        case .inbox:
            stepsList([
                "Search captured alerts or filter by app and read status. Use Sort & group to arrange Inbox or Flagged. On a narrow window, use the View picker to switch destinations.",
                "Open an alert to read its captured preview. Use Flag or Save for later to find it again. Hide individual alerts or matching alerts, then use Undo or manage rules from Hidden. Hidden alerts are also excluded from AI agents.",
                "Set a due date and add a follow-up. In Today, you can reschedule, snooze, or mark a follow-up done. Open in app takes you to the source app or its inbox."
            ])

        case .people:
            paragraphsList([
                "Link an alert to an existing person or create and link a new one. Open People to see that person's linked alerts, identities, and notes. After reading a linked alert, choose Back to person to return to their profile.",
                "A person can belong to several workspaces. Person notes and linked alerts are shared across those workspaces. Use a relationship template if you want to track stages and milestones."
            ])

        case .notes:
            paragraphsList([
                "My Notes is your personal notebook. Create folders to organize notes, or leave them in Unfiled. People Notes opens the same notes you see on person profiles, so saving an edit in either place updates the shared note."
            ])

        case .recovery:
            paragraphsList([
                "If Inbox is empty, check Accessibility access (labeled Device Control and Data Access on macOS 27), the collection status, and whether the source is enabled in Apps. Confirm that macOS is showing a preview for that source.",
                "If native Mac alerts (like Messages or desktop WeChat) still work while forwarded iPhone-only apps (like Gmail or X) stop appearing in macOS Notification Center, open System Settings → Notifications → Allow notifications from iPhone and check whether those apps are missing from the list. After a Mac disk-full event or iPhone Mirroring reset, macOS can lose its synced iPhone app placeholders. Updating the missing app in the iPhone App Store—or using iPhone Settings → General → iPhone Storage → [App] → Offload App → Reinstall App (which keeps your data)—forces iOS to re-sync that app to macOS within seconds."
            ])
            calloutBox(
                title: "Visual vs. Silent Background Recovery",
                body: "Without Full Disk Access, Notifdex uses Visual Recovery (Accessibility only): open the status pill in the sidebar footer or go to Settings → Recovery and click Scan Notification Center to collect alerts still visible in Notification Center. For invisible background recovery—including rolled-up stacks without opening Notification Center—grant optional Full Disk Access under Settings → Recovery (read-only for enabled apps only)."
            )

        case .shortcuts:
            KeyboardShortcutsReferenceList()

        case .support:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(NotifdexCommunityLinks.all) { item in
                    Link(destination: item.url) {
                        HStack(spacing: 10) {
                            Image(systemName: item.systemImage)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .fontWeight(.medium)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
            }
        }
    }

    private func paragraphsList(_ paragraphs: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stepsList(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(steps.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(tokens.subtleFill, in: Circle())
                        .overlay(Circle().stroke(tokens.hairlineStrong, lineWidth: 0.5))
                    Text(steps[index])
                        .font(.system(size: 13))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.hairline, lineWidth: 0.5))
            }
        }
    }

    private func calloutBox(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(body)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tokens.accent.opacity(colorScheme == .dark ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.accent.opacity(0.24), lineWidth: 0.5))
    }

    private func referenceTable(headers: (String, String), rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(headers.0)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 170, alignment: .leading)
                Text(headers.1)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(tokens.subtleFill)

            ForEach(rows.indices, id: \.self) { idx in
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
                HStack(alignment: .top, spacing: 12) {
                    Text(rows[idx].0)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 170, alignment: .leading)
                    Text(rows[idx].1)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.hairline, lineWidth: 0.5))
    }
}
#endif
