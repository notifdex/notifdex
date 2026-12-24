import NotifdexCore
import SwiftUI
import UIKit

struct AlertDetailWorkflowSection: View {
    let entry: InboxEntry
    let isHiddenScope: Bool
    let store: InboxStore?
    @ObservedObject var viewModel: AppViewModel
    let onDismiss: () -> Void

    var body: some View {
        Section("Workflow Actions") {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    if let store { store.toggleRead(entry) } else { viewModel.toggleRead(entry) }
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
                    if let store { store.toggleFlag(entry) } else { viewModel.toggleFlag(entry) }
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
                    if let store { store.toggleSaved(entry) } else { viewModel.toggleSaved(entry) }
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
                if let store { store.restoreAlert(entry) } else { viewModel.restoreAlert(entry) }
                onDismiss()
            } label: {
                Label("Restore Alert", systemImage: "arrow.uturn.backward")
            }
        }
        if entry.titleFiltered {
            Button {
                let match = InboxRuleMatch(app: entry.app, field: .title, text: entry.title)
                if let store { store.removeHideRule(match) } else { viewModel.removeHideRule(match) }
                onDismiss()
            } label: {
                Label("Remove Title Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        if entry.bodyFiltered {
            Button {
                let match = InboxRuleMatch(app: entry.app, field: .body, text: entry.body)
                if let store { store.removeHideRule(match) } else { viewModel.removeHideRule(match) }
                onDismiss()
            } label: {
                Label("Remove Body Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        if entry.appFiltered {
            Button {
                let match = InboxRuleMatch(app: entry.app, field: .app, text: entry.app)
                if let store { store.removeHideRule(match) } else { viewModel.removeHideRule(match) }
                onDismiss()
            } label: {
                Label("Remove \(entry.app) App Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }

    @ViewBuilder
    private var visibleScopeButtons: some View {
        Button(role: .destructive) {
            if let store { store.hideAlert(entry) } else { viewModel.hideAlert(entry) }
            onDismiss()
        } label: {
            Label("Hide Alert", systemImage: "eye.slash")
        }

        if entry.app != "Unknown app" {
            if !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(role: .destructive) {
                    if let store {
                        store.addHideRule(app: entry.app, field: .title, text: entry.title)
                    } else {
                        viewModel.addHideRule(app: entry.app, field: .title, text: entry.title)
                    }
                    onDismiss()
                } label: {
                    Label("Hide All with This Title", systemImage: "eye.slash.fill")
                }
            }
            if !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(role: .destructive) {
                    if let store {
                        store.addHideRule(app: entry.app, field: .body, text: entry.body)
                    } else {
                        viewModel.addHideRule(app: entry.app, field: .body, text: entry.body)
                    }
                    onDismiss()
                } label: {
                    Label("Hide All with This Body", systemImage: "eye.slash.fill")
                }
            }
            Button(role: .destructive) {
                if let store {
                    store.addHideRule(app: entry.app, field: .app, text: entry.app)
                } else {
                    viewModel.addHideRule(app: entry.app, field: .app, text: entry.app)
                }
                onDismiss()
            } label: {
                Label("Hide All from \(entry.app)", systemImage: "app.badge.checkmark")
            }
        }
    }
}
