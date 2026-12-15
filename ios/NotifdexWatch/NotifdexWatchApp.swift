import NotifdexCore
import SwiftUI
import WatchKit

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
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
            completionHandler(changed ? .newData : .noData)
        }
    }
}

@main
struct NotifdexWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var model = WatchAppModel.shared

    var body: some Scene {
        WindowGroup {
            WatchPulseRootView(model: model)
                .task {
                    await model.bootstrapAndSync()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            _ = await model.syncNow(reason: "foreground")
                        }
                    }
                }
        }
    }
}
