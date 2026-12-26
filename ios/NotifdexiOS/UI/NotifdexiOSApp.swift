import NotifdexCore
import SwiftUI
import UIKit

final class NotifdexiOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if canImport(CloudKit)
        if CloudKitSyncTransport().hasCloudKitEntitlement() {
            application.registerForRemoteNotifications()
        }
        #endif
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        #if canImport(CloudKit)
        guard CloudKitSyncTransport.isSyncRemoteNotification(userInfo) else {
            completionHandler(.noData)
            return
        }
        Task.detached(priority: .utility) {
            do {
                let outcome: UIBackgroundFetchResult = try await UIApplicationBackgroundTaskRunner.shared.withBackgroundTask(
                    name: "com.notifdex.ios.remote-sync"
                ) {
                    let service = try CaptureService.resolveShared()
                    do {
                        let paired = try service.isSyncPaired()
                        let autoEnabled = try service.isAutoSyncEnabled()
                        guard paired && autoEnabled else {
                            await service.coordinator.prepareForBackgroundSuspension()
                            return .noData
                        }
                        let result = try await service.runSync(using: CloudKitSyncTransport())
                        await service.coordinator.prepareForBackgroundSuspension()
                        return result.applied.hasChanges ? .newData : .noData
                    } catch {
                        await service.coordinator.prepareForBackgroundSuspension()
                        throw error
                    }
                }
                await MainActor.run { completionHandler(outcome) }
            } catch {
                await MainActor.run { completionHandler(.failed) }
            }
        }
        #else
        completionHandler(.noData)
        #endif
    }
}

@main
struct NotifdexiOSApp: App {
    @UIApplicationDelegateAdaptor(NotifdexiOSAppDelegate.self) private var appDelegate
    @State private var dependencies: AppDependencies
    @Environment(\.scenePhase) private var scenePhase
    private let initialTab: RootTabView.Tab
    private let initialSetupSection: SetupHubSection
    private let forceLightMode: Bool

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--screenshot-demo"),
           let demoService = try? CaptureService.makeScreenshotDemoService() {
            _dependencies = State(initialValue: AppDependencies(service: demoService, isScreenshotDemo: true))
            let tabValue: String? = {
                guard let idx = args.firstIndex(of: "--screenshot-tab"), idx + 1 < args.count else {
                    return nil
                }
                return args[idx + 1].lowercased()
            }()
            switch tabValue {
            case "today":
                initialTab = .today
                initialSetupSection = .capture
            case "people":
                initialTab = .people
                initialSetupSection = .capture
            case "notes":
                initialTab = .notes
                initialSetupSection = .capture
            case "sync":
                initialTab = .setup
                initialSetupSection = .sync
            case "privacy":
                initialTab = .setup
                initialSetupSection = .privacy
            case "capture":
                initialTab = .setup
                initialSetupSection = .capture
            default:
                initialTab = .inbox
                initialSetupSection = .capture
            }
            forceLightMode = !args.contains("--screenshot-dark")
            return
        }
        #endif

        _dependencies = State(initialValue: AppDependencies())
        initialTab = .inbox
        initialSetupSection = .capture
        forceLightMode = false
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                dependencies: dependencies,
                initialTab: initialTab,
                initialSetupSection: initialSetupSection
            )
            .preferredColorScheme(forceLightMode ? .light : nil)
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                dependencies.handleScenePhase(newPhase)
            }
        }
    }
}
