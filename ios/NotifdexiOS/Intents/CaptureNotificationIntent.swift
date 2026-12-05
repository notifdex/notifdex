import AppIntents
import Foundation
import NotifdexCore

public struct CaptureIntentError: Error, LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }

    public var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }

    public static func from(_ error: Error) -> CaptureIntentError {
        if let existing = error as? CaptureIntentError {
            return existing
        }
        let detail: String
        if let storeError = error as? StoreError {
            detail = storeError.diagnosticSummary
        } else if let captureError = error as? CaptureStoreError {
            detail = captureError.message
        } else {
            detail = error.localizedDescription
        }
        return CaptureIntentError(
            message: "Notifdex couldn't save this notification (\(detail)). Open Notifdex or try again."
        )
    }
}

public struct CaptureNotificationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Capture Notification"
    public static let description = IntentDescription(
        "Saves an incoming iOS notification (App, Title, Subtitle, Body) into Notifdex.",
        categoryName: "Capture"
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "App", description: "The source app name from the Notification trigger.", default: nil)
    public var app: String?

    @Parameter(title: "Title", description: "Optional notification title.", default: nil)
    public var title: String?

    @Parameter(title: "Subtitle", description: "Optional notification subtitle.", default: nil)
    public var subtitle: String?

    @Parameter(title: "Body", description: "Optional notification body text.", default: nil)
    public var body: String?

    public static var parameterSummary: some ParameterSummary {
        Summary("Capture \(\.$app) alert · Title \(\.$title) · Subtitle \(\.$subtitle) · Body \(\.$body)")
    }

    public init() {}

    public init(app: String?, title: String? = nil, subtitle: String? = nil, body: String? = nil) {
        self.app = app
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let appValue = app
        let titleValue = title
        let subtitleValue = subtitle
        let bodyValue = body
        let message = try await Task.detached(priority: .userInitiated) {
            try Self.execute(
                app: appValue,
                title: titleValue,
                subtitle: subtitleValue,
                body: bodyValue,
                service: .shared
            )
        }.value
        return .result(value: message)
    }

    public static func execute(
        app: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        receivedAt: Date = Date(),
        service: CaptureService
    ) throws -> String {
        let payload = IncomingNotificationPayload(
            app: app ?? "",
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt,
            channel: .iosShortcuts,
            sourceMetadata: ["intent": "CaptureNotificationIntent"]
        )
        do {
            let outcome = try service.ingest(payload)
            return outcome.summaryMessage
        } catch {
            throw CaptureIntentError.from(error)
        }
    }
}

public struct NotifdexAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureNotificationIntent(),
            phrases: [
                "Capture a notification in \(.applicationName)",
                "Log a notification with \(.applicationName)"
            ],
            shortTitle: "Capture Notification",
            systemImageName: "tray.and.arrow.down.fill"
        )
    }
}
