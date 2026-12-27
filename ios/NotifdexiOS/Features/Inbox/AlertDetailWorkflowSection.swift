import NotifdexCore
import SwiftUI
import UIKit

struct AlertDetailWorkflowSection: View {
    let entry: InboxEntry
    let isHiddenScope: Bool
    let store: InboxStore
    let onDismiss: () -> Void
    var onCreateHideRule: (() -> Void)? = nil
    var onManageHideRules: (() -> Void)? = nil

    var body: some View {
        Section("Workflow Actions") {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    store.toggleRead(entry)
                }
            } label: {
                Label(
                    entry.isRead ? "Mark Unread" : "Mark Read",
                    systemImage: entry.isRead ? "envelope.badge" : "envelope.open"
                )
                .contentTransition(.symbolEffect(.replace))
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    store.toggleFlag(entry)
                }
            } label: {
                Label(
                    entry.isFlagged ? "Remove Flag" : "Flag Alert",
                    systemImage: entry.isFlagged ? "flag.slash" : "flag.fill"
                )
                .contentTransition(.symbolEffect(.replace))
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    store.toggleSaved(entry)
                }
            } label: {
                Label(
                    entry.saved ? "Remove from Saved" : "Save Alert",
                    systemImage: entry.saved ? "bookmark.slash" : "bookmark.fill"
                )
                .contentTransition(.symbolEffect(.replace))
            }

            if isHiddenScope {
                hiddenScopeButtons
            } else {
                visibleScopeButtons
            }
        }
    }

    @ViewBuilder
    private var hiddenScopeButtons: some View {
        if entry.individuallyHidden {
            Button {
                store.restoreAlert(entry)
                onDismiss()
            } label: {
                Label("Restore Alert", systemImage: "arrow.uturn.backward")
            }
        }
        if entry.titleFiltered {
            Button {
                store.removeHideRule(InboxRuleMatch(app: entry.app, field: .title, text: entry.title))
                onDismiss()
            } label: {
                Label("Remove Title Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        if entry.bodyFiltered {
            Button {
                store.removeHideRule(InboxRuleMatch(app: entry.app, field: .body, text: entry.body))
                onDismiss()
            } label: {
                Label("Remove Body Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        if entry.appFiltered {
            Button {
                store.removeHideRule(InboxRuleMatch(app: entry.app, field: .app, text: entry.app))
                onDismiss()
            } label: {
                Label("Remove \(entry.app) App Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        if entry.customRuleFiltered, let onManageHideRules {
            Button {
                onManageHideRules()
            } label: {
                Label("Manage Hide Rules…", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    @ViewBuilder
    private var visibleScopeButtons: some View {
        Menu {
            Button(role: .destructive) {
                store.hideAlert(entry)
                onDismiss()
            } label: {
                Label("Hide This Alert", systemImage: "eye.slash")
            }

            if entry.app != "Unknown app" {
                if !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(role: .destructive) {
                        store.addHideRule(app: entry.app, field: .title, text: entry.title)
                        onDismiss()
                    } label: {
                        Label("Hide All with This Title", systemImage: "eye.slash.fill")
                    }
                }
                if !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(role: .destructive) {
                        store.addHideRule(app: entry.app, field: .body, text: entry.body)
                        onDismiss()
                    } label: {
                        Label("Hide All with This Body", systemImage: "eye.slash.fill")
                    }
                }
                Button(role: .destructive) {
                    store.addHideRule(app: entry.app, field: .app, text: entry.app)
                    onDismiss()
                } label: {
                    Label("Hide All from \(entry.app)", systemImage: "app.badge.checkmark")
                }
            }

            if onCreateHideRule != nil || onManageHideRules != nil {
                Divider()
            }
            if let onCreateHideRule {
                Button {
                    onCreateHideRule()
                } label: {
                    Label("Create Hide Rule…", systemImage: "plus.circle")
                }
            }
            if let onManageHideRules {
                Button {
                    onManageHideRules()
                } label: {
                    Label("Manage Hide Rules…", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        } label: {
            Label("Hide", systemImage: "eye.slash")
                .foregroundStyle(NotifdexTheme.vermilion)
        }
    }
}
