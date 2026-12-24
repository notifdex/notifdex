import NotifdexCore
import SwiftUI
import WatchKit

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--screenshot-demo") {
            return
        }
        #endif
        WKApplication.shared().registerForRemoteNotifications()
    }

    func didReceiveRemoteNotification(
        _ userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (WKBackgroundFetchResult) -> Void
    ) {
        guard CloudKitSyncTransport.isSyncRemoteNotification(userInfo) else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            let changed = await WatchAppModel.shared.syncNow(reason: "remote_push")
            if WKApplication.shared().applicationState != .active {
                await WatchAppModel.shared.prepareForBackgroundSuspension()
            }
            completionHandler(changed ? .newData : .noData)
        }
    }
}

#if DEBUG
private enum WatchScreenshotScreen: String {
    case pulse
    case unread
    case detail
    case today
}
#endif

@main
struct NotifdexWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: WatchAppModel
    #if DEBUG
    private let screenshotScreen: WatchScreenshotScreen?
    #endif

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--screenshot-demo") {
            _model = StateObject(wrappedValue: WatchAppModel.makeScreenshotDemo())
            let screenValue: String? = {
                guard let idx = args.firstIndex(of: "--screenshot-screen"), idx + 1 < args.count else {
                    return nil
                }
                return args[idx + 1].lowercased()
            }()
            screenshotScreen = WatchScreenshotScreen(rawValue: screenValue ?? "pulse") ?? .pulse
            return
        }
        screenshotScreen = nil
        #endif
        _model = StateObject(wrappedValue: WatchAppModel.shared)
    }

    var body: some Scene {
        WindowGroup {
            rootContent
                .task {
                    await model.bootstrapAndSync()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    model.handleScenePhase(newPhase)
                }
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        #if DEBUG
        if let screen = screenshotScreen {
            switch screen {
            case .pulse:
                WatchPulseRootView(model: model)
            case .unread:
                NavigationStack {
                    WatchAlertListView(
                        model: model,
                        title: "Unread",
                        emptyMessage: "All caught up — no unread alerts.",
                        alerts: model.snapshot.unreadAlerts,
                        showAppName: true,
                        isTodayQueue: false
                    )
                }
            case .detail:
                if let first = model.snapshot.unreadAlerts.first {
                    NavigationStack {
                        WatchAlertDetailView(model: model, alert: first)
                    }
                } else {
                    WatchPulseRootView(model: model)
                }
            case .today:
                NavigationStack {
                    WatchAlertListView(
                        model: model,
                        title: "Today",
                        emptyMessage: "No open follow-ups.",
                        alerts: model.snapshot.todayAlerts,
                        showAppName: true,
                        isTodayQueue: true
                    )
                }
            }
        } else {
            WatchPulseRootView(model: model)
        }
        #else
        WatchPulseRootView(model: model)
        #endif
    }
}
