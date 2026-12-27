// swift-tools-version: 5.9
import PackageDescription

#if os(macOS) || os(iOS) || os(watchOS)
// Apple SDKs supply SQLite headers and the library directly.
let sqlitePkgConfig: String? = nil
#else
let sqlitePkgConfig: String? = "sqlite3"
#endif

let package = Package(
    name: "Notifdex",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [
        .library(name: "NotifdexCore", targets: ["NotifdexCore"]),
        .library(name: "NotifdexArchive", targets: ["NotifdexArchive"]),
        .library(name: "NotifdexConnectors", targets: ["NotifdexConnectors"]),
        .executable(name: "notifdex-cli", targets: ["NotifdexCLI"]),
        .executable(name: "notifdex-mcp", targets: ["NotifdexMCP"]),
        .executable(name: "notifdex-capture", targets: ["NotifdexCapture"]),
        .executable(name: "Notifdex", targets: ["NotifdexApp"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: sqlitePkgConfig),
        .target(
            name: "NotifdexArchive",
            dependencies: ["CSQLite"],
            resources: [.copy("archive-schema.sql")]
        ),
        .target(
            name: "NotifdexCore",
            dependencies: ["CSQLite", "NotifdexArchive"],
            path: ".",
            exclude: ["AGENTS.md", "LICENSE", "README.md", "VERSION", "Resources", "Sources/CSQLite",
                      "Sources/NotifdexArchive", "Sources/NotifdexConnectors", "Sources/NotifdexLocalCollectors",
                      "Sources/NotifdexMac", "Sources/NotifdexCLI", "Sources/NotifdexMCP",
                      "Sources/NotifdexCapture", "Sources/NotifdexApp",
                      "Tests", "contract-tests", "dist", "infra", "integrations", "ios", "spec", "tools", "docs", "website"],
            sources: [
                "Sources/NotifdexCore/AgentEgressFilter.swift",
                "Sources/NotifdexCore/AgentMCPProtocol.swift",
                "Sources/NotifdexCore/AgentReadService.swift",
                "Sources/NotifdexCore/MCPAuditStore.swift",
                "Sources/NotifdexCore/AppearancePreferences.swift",
                "Sources/NotifdexCore/AppleContactsSync.swift",
                "Sources/NotifdexCore/AppSettings.swift",
                "Sources/NotifdexCore/CalendarAgenda.swift",
                "Sources/NotifdexCore/CaptureStore.swift",
                "Sources/NotifdexCore/CaptureStoreAppleContacts.swift",
                "Sources/NotifdexCore/CaptureStoreCalendar.swift",
                "Sources/NotifdexCore/CaptureStoreSync.swift",
                "Sources/NotifdexCore/CloudKitSyncTransport.swift",
                "Sources/NotifdexCore/CommunitySupportLinks.swift",
                "Sources/NotifdexCore/ContactSuggestions.swift",
                "Sources/NotifdexCore/HybridSync.swift",
                "Sources/NotifdexCore/Inbox.swift",
                "Sources/NotifdexCore/InboxPresentation.swift",
                "Sources/NotifdexCore/InboxSelection.swift",
                "Sources/NotifdexCore/KeyboardShortcutsCatalog.swift",
                "Sources/NotifdexCore/MenuBarSummary.swift",
                "Sources/NotifdexCore/NotificationRuleMatcher.swift",
                "Sources/NotifdexCore/Observation.swift",
                "Sources/NotifdexCore/OnboardingChecklist.swift",
                "Sources/NotifdexCore/PeopleDirectory.swift",
                "Sources/NotifdexCore/PersonChannels.swift",
                "Sources/NotifdexCore/PrivacyChangePlanner.swift",
                "Sources/NotifdexCore/PrivacyControlPlane.swift",
                "Sources/NotifdexCore/PrivacyRedaction.swift",
                "Sources/NotifdexCore/PrivacyRuntimeStatus.swift",
                "Sources/NotifdexCore/RelationshipNetwork.swift",
                "Sources/NotifdexCore/RelationshipTemplate.swift",
                "Sources/NotifdexCore/RelativeTimeFormat.swift",
                "Sources/NotifdexCore/StorageManagement.swift",
                "Sources/NotifdexCore/UpdateChecker.swift",
                "Sources/NotifdexCore/UtilityModalLayout.swift",
                "Sources/NotifdexCore/WatchPulseSnapshot.swift",
                "Sources/NotifdexCore/WindowChromeLayout.swift"
            ],
            resources: [
                .copy("Sources/NotifdexCore/schema.sql"), .copy("Sources/NotifdexCore/inbox-work.sql"),
                .copy("Sources/NotifdexCore/filters.sql"), .copy("Sources/NotifdexCore/person-matches.sql"),
                .copy("Sources/NotifdexCore/person-notes.sql"), .copy("Sources/NotifdexCore/flags.sql"),
                .copy("Sources/NotifdexCore/hide-rules.sql"), .copy("Sources/NotifdexCore/relationship-templates.sql"),
                .copy("Sources/NotifdexCore/workspaces.sql"), .copy("Sources/NotifdexCore/notebook.sql"),
                .copy("Sources/NotifdexCore/sync.sql"),
                .copy("Sources/NotifdexCore/sync-v13.sql"),
                .copy("Sources/NotifdexCore/relationship-network.sql"),
                .copy("Sources/NotifdexCore/calendar-links.sql"),
                .copy("templates")
            ]
        ),
        .target(name: "NotifdexConnectors", dependencies: ["NotifdexArchive"]),
        .target(name: "NotifdexLocalCollectors", dependencies: ["NotifdexArchive", "CSQLite"]),
        .target(name: "NotifdexMac", dependencies: ["NotifdexCore"]),
        .executableTarget(name: "NotifdexCLI", dependencies: ["NotifdexCore"]),
        .executableTarget(name: "NotifdexMCP", dependencies: ["NotifdexCore", "NotifdexArchive"]),
        .executableTarget(name: "NotifdexCapture", dependencies: ["NotifdexCore", "NotifdexMac"]),
        .executableTarget(name: "NotifdexApp", dependencies: ["NotifdexCore", "NotifdexMac", "NotifdexArchive", "NotifdexConnectors", "NotifdexLocalCollectors"]),
        .testTarget(name: "NotifdexCoreTests", dependencies: ["NotifdexCore", "CSQLite"]),
        .testTarget(name: "NotifdexMacTests", dependencies: ["NotifdexMac", "NotifdexCore"]),
        .testTarget(name: "NotifdexArchiveTests", dependencies: ["NotifdexArchive", "NotifdexConnectors", "CSQLite"]),
        .testTarget(name: "NotifdexConnectorsTests", dependencies: ["NotifdexConnectors", "NotifdexArchive"]),
        .testTarget(name: "NotifdexLocalCollectorsTests", dependencies: ["NotifdexLocalCollectors", "NotifdexArchive", "CSQLite"]),
        .testTarget(name: "NotifdexMCPArchiveTests", dependencies: ["NotifdexCore", "NotifdexArchive"]),
        .testTarget(name: "NotifdexArchiveIntegrationTests", dependencies: ["NotifdexCore", "NotifdexArchive", "NotifdexConnectors", "NotifdexLocalCollectors"])
    ]
)
