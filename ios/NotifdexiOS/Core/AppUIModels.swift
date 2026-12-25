import Foundation
import NotifdexCore

enum InboxTabFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case flagged = "Flagged"
    case saved = "Saved"
    case hidden = "Hidden"

    var id: String { rawValue }
}

struct FollowUpRestorePoint: Equatable, Sendable {
    let id: Int64
    let dueAt: Double
}

enum IOSTriageUndoAction: Equatable, Sendable {
    case restoreAlerts([Int64])
    case removeHideRules([InboxRuleMatch])
    case setRead([Int64], read: Bool)
    case rescheduleFollowUps([FollowUpRestorePoint])
}

struct HybridInboxSection: Identifiable {
    let app: String?
    let items: [HybridInboxItem]
    let expanded: Bool

    var id: String { app ?? "__all__" }
}

struct SafariSheetURL: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}

struct IOSPrivacyChangePlanPresentation: Identifiable, Equatable {
    let id: UUID
    let title: String
    let subtitle: String
    let plan: PrivacyChangePlan

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        plan: PrivacyChangePlan
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.plan = plan
    }
}

enum IOSPeopleDisplayMode: String, CaseIterable, Identifiable {
    case list = "List"
    case map = "Map"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .map: "circle.hexagongrid"
        }
    }
}

enum IOSPeopleMapActivityFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case goneQuiet = "Gone quiet"
    case pinned = "Pinned"
    case needsFollowUp = "Follow-ups"

    var id: Self { self }
}

/// Classifies what an empty list screen should render so in-flight initial loads
/// and transient read errors are never masked as a fresh-install onboarding state.
enum InitialLoadEmptyState: Equatable {
    case loading
    case error(String)
    case empty

    static func resolve(
        hasCompletedInitialLoad: Bool,
        errorMessage: String?
    ) -> InitialLoadEmptyState {
        if let errorMessage, !errorMessage.isEmpty {
            return .error(errorMessage)
        }
        if !hasCompletedInitialLoad {
            return .loading
        }
        return .empty
    }
}
