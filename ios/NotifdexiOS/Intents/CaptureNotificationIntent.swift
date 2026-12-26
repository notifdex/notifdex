import AppIntents
import Foundation
import NotifdexCore
import OSLog

/// Privacy-strict structural diagnostics for `CaptureNotificationIntent`.
/// Hard stop: NEVER logs app labels, notification titles/subtitles/bodies, sender names,
/// file paths, or raw error descriptions that could contain user data.
public enum CaptureIntentDiagnostics {
    private static let logger = Logger(subsystem: "com.notifdex.ios", category: "CaptureIntent")

    public enum OutcomeCode: String, Sendable {
        case captured
        case duplicate
        case queued
        case skippedEmpty = "skipped_empty"
        case skippedPaused = "skipped_paused"
        case skippedDisabled = "skipped_disabled"
        case skippedUnconfigured = "skipped_unconfigured"
        case failedInit = "failed_init"
        case failedIngest = "failed_ingest"

        static func from(_ outcome: CaptureOutcome) -> OutcomeCode {
            switch outcome {
            case .captured:
                return .captured
            case .duplicate:
                return .duplicate
            case .queued:
                return .queued
            case .skipped(let reason):
                switch reason {
                case .emptyPayload:
                    return .skippedEmpty
                case .capturePaused:
                    return .skippedPaused
                case .appDisabled:
                    return .skippedDisabled
                case .appNotConfigured:
                    return .skippedUnconfigured
                }
            }
        }
    }

    public static func formatLogLine(
        outcome: OutcomeCode,
        durationMs: Int,
        error: Error? = nil
    ) -> String {
        var fields: [String] = [
            "outcome=\(outcome.rawValue)",
            "duration_ms=\(max(0, durationMs))"
        ]
        if let error {
            if let storeError = error as? StoreError {
                if let op = storeError.operation, !op.isEmpty {
                    let safeOp = op.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == ":") }
                    if !safeOp.isEmpty {
                        fields.append("op=\(safeOp)")
                    }
                }
                if let code = storeError.sqliteCode {
                    let ext = storeError.sqliteExtendedCode ?? code
                    fields.append("sqlite=\(code)/\(ext)")
                } else {
                    fields.append("kind=store_error")
                }
            } else if error is CaptureStoreError {
                fields.append("kind=capture_store")
            } else {
                let nsError = error as NSError
                let safeDomain = nsError.domain.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }
                fields.append("domain=\(safeDomain.isEmpty ? "unknown" : safeDomain)")
                fields.append("code=\(nsError.code)")
            }
        }
        return fields.joined(separator: " ")
    }

    public static func record(
        outcome: OutcomeCode,
        durationMs: Int,
        error: Error? = nil,
        sink: ((String) -> Void)? = nil
    ) {
        let line = formatLogLine(outcome: outcome, durationMs: durationMs, error: error)
        if let sink {
            sink(line)
            return
        }
        // Release builds emit zero OSLog diagnostic lines to uphold Notifdex's zero-logging privacy posture.
        #if DEBUG
        if error != nil {
            logger.error("\(line, privacy: .private)")
        } else {
            logger.info("\(line, privacy: .private)")
        }
        #endif
    }
}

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
        if let captureError = error as? CaptureStoreError {
            detail = captureError.description
        } else {
            detail = SafeErrorFormatter.format(error)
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
        let message = try await UIApplicationBackgroundTaskRunner.shared.withBackgroundTask(
            name: "com.notifdex.ios.intent-capture"
        ) {
            try await Task.detached(priority: .userInitiated) {
                try Self.execute(
                    app: appValue,
                    title: titleValue,
                    subtitle: subtitleValue,
                    body: bodyValue,
                    ingestServiceProvider: { try CaptureIngestService.resolveShared() }
                )
            }.value
        }
        return .result(value: message)
    }

    public static func execute(
        app: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        receivedAt: Date = Date(),
        ingestService: CaptureIngestService
    ) throws -> String {
        try execute(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt,
            ingestServiceProvider: { ingestService },
            diagnosticSink: nil
        )
    }

    public static func execute(
        app: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        receivedAt: Date = Date(),
        service: CaptureService
    ) throws -> String {
        try execute(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt,
            ingestServiceProvider: { service.ingestService },
            diagnosticSink: nil
        )
    }

    public static func execute(
        app: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        receivedAt: Date = Date(),
        serviceProvider: () throws -> CaptureService,
        diagnosticSink: ((String) -> Void)? = nil
    ) throws -> String {
        try execute(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt,
            ingestServiceProvider: { try serviceProvider().ingestService },
            diagnosticSink: diagnosticSink
        )
    }

    public static func execute(
        app: String?,
        title: String?,
        subtitle: String?,
        body: String?,
        receivedAt: Date = Date(),
        ingestServiceProvider: () throws -> CaptureIngestService,
        fallbackSpool: PendingCaptureSpool? = nil,
        diagnosticSink: ((String) -> Void)? = nil
    ) throws -> String {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let elapsedMs: () -> Int = {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now >= startedAt else { return 0 }
            return Int((now - startedAt) / 1_000_000)
        }

        let payload = IncomingNotificationPayload(
            app: app ?? "",
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt,
            channel: .iosShortcuts,
            sourceMetadata: ["intent": "CaptureNotificationIntent"]
        )

        let ingestService: CaptureIngestService
        do {
            ingestService = try ingestServiceProvider()
        } catch {
            if SQLiteBusyClassifier.isBusy(error),
               let normalized = CaptureNormalizer.normalize(payload),
               let spool = fallbackSpool ?? (try? PendingCaptureSpool.defaultShared()) {
                do {
                    try spool.append(payload)
                    let outcome = CaptureOutcome.queued(appLabel: normalized.appLabel)
                    CaptureIntentDiagnostics.record(
                        outcome: .queued,
                        durationMs: elapsedMs(),
                        error: error,
                        sink: diagnosticSink
                    )
                    return outcome.summaryMessage
                } catch {
                    // Fall through to report the original init failure if spooling also fails.
                }
            }
            CaptureIntentDiagnostics.record(
                outcome: .failedInit,
                durationMs: elapsedMs(),
                error: error,
                sink: diagnosticSink
            )
            throw CaptureIntentError.from(error)
        }

        do {
            let outcome = try ingestService.ingest(payload)
            CaptureIntentDiagnostics.record(
                outcome: .from(outcome),
                durationMs: elapsedMs(),
                sink: diagnosticSink
            )
            return outcome.summaryMessage
        } catch {
            CaptureIntentDiagnostics.record(
                outcome: .failedIngest,
                durationMs: elapsedMs(),
                error: error,
                sink: diagnosticSink
            )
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
