#if os(macOS)
import NotifdexCore
import SwiftUI

@MainActor
struct UserGuideView: View {
    var onShowSetupChecklist: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Notifdex guide")
                            .font(.largeTitle.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Find notifications your Mac has shown, keep track of people, and follow up.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let onShowSetupChecklist {
                        Button("Show setup checklist") {
                            onShowSetupChecklist()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                }

                topic("Get started", steps: [
                    "Open the Notifdex menu-bar menu and choose App Center.",
                    "Grant Notifdex Accessibility access in System Settings → Privacy & Security → Accessibility.",
                    "In Apps, enable the notification sources you want to collect. For a custom app, enter the label as it appears in macOS.",
                    "Send yourself a test notification and check Inbox. Closing App Center leaves collection running in the menu bar."
                ])

                topic("How capture works", paragraphs: [
                    "Notifdex reads notification previews that macOS makes available through Accessibility. This can include iPhone notifications forwarded to your Mac. Notifdex stores captured alerts and notes locally. Find the database through Settings → Appearance → Show data folder.",
                    "A scan can see the same banner more than once. Notifdex skips repeats of the same captured rendering and can keep a new revision when its visible content changes. The capture time is when Notifdex saw the alert. Redacted previews, missing alerts, and interruptions can leave gaps."
                ])

                topic("Inbox and follow-ups", steps: [
                    "Search captured alerts or filter by app and read status. Use Sort & group to arrange Inbox or Flagged. On a narrow window, use the View picker to switch destinations.",
                    "Open an alert to read its captured preview. Use Flag or Save for later to find it again. Hide individual alerts or matching alerts, then use Undo or manage rules from Hidden.",
                    "Set a due date and add a follow-up. In Today, you can reschedule, snooze, or mark a follow-up done. Open in app takes you to the source app or its inbox."
                ])

                topic("People and workspaces", paragraphs: [
                    "Link an alert to an existing person or create and link a new one. Open People to see that person's linked alerts, identities, and notes. After reading a linked alert, choose Back to person to return to their profile.",
                    "A person can belong to several workspaces. Person notes and linked alerts are shared across those workspaces. Use a relationship template if you want to track stages and milestones."
                ])

                topic("Notes", paragraphs: [
                    "My Notes is your personal notebook. Create folders to organize notes, or leave them in Unfiled. People Notes opens the same notes you see on person profiles, so saving an edit in either place updates the shared note."
                ])

                topic("Recovery and troubleshooting", paragraphs: [
                    "If Inbox is empty, check Accessibility access (labeled Device Control and Data Access on macOS 27), the collection status, and whether the source is enabled in Apps. Confirm that macOS is showing a preview for that source.",
                    "If native Mac alerts (like Messages or desktop WeChat) still work while forwarded iPhone-only apps (like Gmail or X) stop appearing in macOS Notification Center, open System Settings → Notifications → Allow notifications from iPhone and check whether those apps are missing from the list. After a Mac disk-full event or iPhone Mirroring reset, macOS can lose its synced iPhone app placeholders. Updating the missing app in the iPhone App Store—or using iPhone Settings → General → iPhone Storage → [App] → Offload App → Reinstall App (which keeps your data)—forces iOS to re-sync that app to macOS within seconds.",
                    "Without Full Disk Access, Notifdex uses Visual Recovery (Accessibility only): open the status pill in the sidebar footer or go to Settings → Recovery and click Scan Notification Center to collect alerts still visible in Notification Center (opening Notification Center yourself also captures revealed alerts passively). For invisible background recovery—including rolled-up stacks without opening Notification Center—grant optional Full Disk Access under Settings → Recovery (read-only for enabled apps only). Cleared or unavailable alerts may remain missing after a scan."
                ])

                keyboardShortcutsSection

                communityAndSupportSection
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .notifdexSurface(.inboxList)
    }

    private func topic(_ title: String, paragraphs: [String] = [], steps: [String] = []) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(steps.indices, id: \.self) { index in
                Text("\(index + 1). \(steps[index])")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
    }

    private var keyboardShortcutsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Keyboard shortcuts")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Press ⌘/, choose Help → Keyboard Shortcuts, or open Settings → Shortcuts anytime.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            KeyboardShortcutsReferenceList()
        }
    }

    private var communityAndSupportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Community & Support")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Optional external channels for questions, bug reports, and product updates.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
            }
        }
    }
}
#endif
