import Foundation
import UIKit
import enum NotifdexCore.PrivacyPolicyCodec
import enum NotifdexCore.PrivacyPolicyPlanner
import enum NotifdexCore.PrivacyPolicyProjection
import enum NotifdexCore.PrivacyPosturePreset
import enum NotifdexCore.PrivacyReconciliationAction
import enum NotifdexCore.UserDataCleanupCategory
import struct NotifdexCore.AppStorageCleanupPreview
import struct NotifdexCore.PrivacyPolicySpec
import struct NotifdexCore.StorageCleanupPreview

extension SettingsSyncStore {
    public var appleWatchSyncSummary: String {
        guard isSyncPaired else {
            return "Apple Watch stays separate until Private iCloud Sync is turned on."
        }
        let watchCount = pairedWatchDevices.count
        if watchCount > 0 {
            let label = watchCount == 1 ? "1 paired Apple Watch" : "\(watchCount) paired Apple Watches"
            return "Includes \(label). Apple Watch syncs directly through your Private iCloud account (Watch widgets cache only non-hidden summaries on your Watch)."
        }
        return "Apple Watch syncs directly through your Private iCloud account (Watch widgets cache only non-hidden summaries on your Watch)."
    }

    // MARK: - Privacy Control Plane (Issue #356)

    public func requestPrivacyPreset(_ preset: PrivacyPosturePreset) {
        let proposed = PrivacyPolicyProjection.applyingPreset(preset, to: privacyPolicySpec)
        requestPrivacySpecChange(
            proposed,
            title: "Switch to \(preset.displayTitle)",
            subtitle: preset.shortSubtitle
        )
    }

    public func requestEnableCloudKitSync() {
        var proposed = privacyPolicySpec
        proposed.cloudKitSync.enabled = true
        proposed.cloudKitSync.autoSyncEnabled = true
        requestPrivacySpecChange(
            proposed,
            title: "Enable Private Apple iCloud Sync",
            subtitle: "Review what syncs to your private iCloud container before pairing."
        )
    }

    public func requestSetAutoSyncEnabled(_ enabled: Bool) {
        var proposed = privacyPolicySpec
        proposed.cloudKitSync.autoSyncEnabled = enabled
        requestPrivacySpecChange(
            proposed,
            title: enabled ? "Enable Automatic iCloud Sync" : "Switch iCloud Sync to Manual",
            subtitle: enabled
                ? "Automatic background sync will keep paired devices up to date."
                : "Automatic background sync pauses; you can still sync manually."
        )
    }

    public func requestPrivacySpecChange(
        _ proposed: PrivacyPolicySpec,
        title: String? = nil,
        subtitle: String? = nil
    ) {
        let plan = PrivacyPolicyPlanner.plan(
            current: privacyPolicySpec,
            proposed: proposed,
            hasPreviouslySynced: privacyRuntimeStatus.hasPreviouslySynced
        )
        guard !plan.isEmpty else { return }
        if plan.requiresConfirmation {
            pendingPrivacyPlan = IOSPrivacyChangePlanPresentation(
                title: title ?? "Confirm Privacy Change",
                subtitle: subtitle ?? "Review how this change expands your data boundary.",
                plan: plan
            )
        } else {
            Task { await applyPrivacySpec(proposed) }
        }
    }

    public func confirmPendingPrivacyPlan() async {
        guard let presentation = pendingPrivacyPlan else { return }
        pendingPrivacyPlan = nil
        await applyPrivacySpec(presentation.plan.proposedSpec)
    }

    public func cancelPendingPrivacyPlan() {
        pendingPrivacyPlan = nil
    }

    public func applyPrivacySpec(_ target: PrivacyPolicySpec) async {
        if settings.paused != target.capture.paused {
            await setPaused(target.capture.paused)
        }

        if !isSyncPaired && target.cloudKitSync.enabled {
            await enableCloudKitSync(displayName: UIDevice.current.name)
            await setAutoSyncEnabled(target.cloudKitSync.autoSyncEnabled)
            onToast?("iPhone paired for Private Apple iCloud Sync.")
            onSyncStateChanged?()
        } else if isSyncPaired && !target.cloudKitSync.enabled {
            await revokeSyncDevice(settings.deviceID)
            onSyncStateChanged?()
        } else if isSyncPaired && autoSyncEnabled != target.cloudKitSync.autoSyncEnabled {
            await setAutoSyncEnabled(target.cloudKitSync.autoSyncEnabled)
            onSyncStateChanged?()
        }

        refreshPrivacyRuntimeStatus()
    }

    public func performPrivacyReconciliation(
        _ action: PrivacyReconciliationAction,
        onOpenCapture: (() -> Void)? = nil,
        onSyncNow: (() -> Void)? = nil
    ) async {
        switch action {
        case .openAppsSettings:
            onOpenCapture?()
        case .disableSync:
            await revokeSyncDevice(settings.deviceID)
            onSyncStateChanged?()
        case .retryCloudKitProbe:
            refreshPrivacyRuntimeStatus()
        case .openSystemSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        case .syncNow:
            onSyncNow?()
        case .revokePeer(let deviceID):
            await revokeSyncDevice(deviceID)
            onSyncStateChanged?()
        default:
            break
        }
    }

    // MARK: - Storage Previews, Selective Cleanup & Compaction

    public func prepareClearAllPreview(onReady: @escaping @MainActor (StorageCleanupPreview) -> Void) {
        guard !storageBusy else { return }
        setStorageBusy(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setStorageBusy(false) }
            do {
                let preview = try await self.repository.previewStorageCleanup(period: .allHistory)
                onReady(preview)
            } catch {
                self.setError(error.localizedDescription)
            }
        }
    }

    public func prepareAppCleanupPreview(
        appLabel: String,
        appLabels: [String],
        onReady: @escaping @MainActor (AppStorageCleanupPreview) -> Void
    ) {
        guard !storageBusy else { return }
        setStorageBusy(true)
        let labels = appLabels.isEmpty ? [appLabel] : appLabels
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setStorageBusy(false) }
            do {
                let raw = try await self.repository.previewAppStorageCleanup(appLabels: labels, includeProtected: false)
                let preview = AppStorageCleanupPreview(
                    appLabel: appLabel,
                    matchingLabels: raw.matchingLabels,
                    removableObservationCount: raw.removableObservationCount,
                    protectedObservationCount: raw.protectedObservationCount,
                    totalObservationCount: raw.totalObservationCount,
                    includeProtected: false
                )
                onReady(preview)
            } catch {
                self.setError(error.localizedDescription)
            }
        }
    }

    public func executeAppHistoryCleanup(appLabel: String, appLabels: [String], includeProtected: Bool) async {
        guard !storageBusy else { return }
        setStorageBusy(true)
        setStorageResultMessage(nil)
        let labels = appLabels.isEmpty ? [appLabel] : appLabels
        do {
            let outcome = try await repository.clearAppHistory(appLabels: labels, includeProtected: includeProtected)
            var msg = "Cleared \(outcome.removedObservations) \(appLabel) alert(s)"
            if outcome.preservedObservations > 0 {
                msg += " (\(outcome.preservedObservations) protected kept)"
            }
            msg += ", reclaimed \(outcome.formattedReclaimedBytes)."
            setStorageBusy(false)
            setStorageResultMessage(msg)
            await refreshStorageUsage()
        } catch {
            setStorageBusy(false)
            setError(error.localizedDescription)
        }
    }

    public func executeSampleAlertsCleanup() async {
        guard !storageBusy else { return }
        setStorageBusy(true)
        setStorageResultMessage(nil)
        do {
            let outcome = try await repository.clearSampleNotifications()
            setStorageBusy(false)
            setStorageResultMessage("Removed \(outcome.removedObservations) sample/test alert(s).")
            await refreshStorageUsage()
        } catch {
            setStorageBusy(false)
            setError(error.localizedDescription)
        }
    }

    public func executeSelectiveUserDataCleanup(_ category: UserDataCleanupCategory) async {
        guard !storageBusy else { return }
        setStorageBusy(true)
        setStorageResultMessage(nil)
        do {
            let outcome = try await repository.clearUserData(category: category)
            setStorageBusy(false)
            setStorageResultMessage("Cleared \(outcome.removedCount) \(category.title.lowercased()).")
            await refreshStorageUsage()
        } catch {
            setStorageBusy(false)
            setError(error.localizedDescription)
        }
    }

    public func compactStorageDatabase() async {
        guard !storageBusy else { return }
        setStorageBusy(true)
        do {
            let outcome = try await repository.compactDatabase()
            setStorageBusy(false)
            let msg = outcome.vacuumPerformed
                ? "Compacted database and reclaimed \(outcome.formattedReclaimedBytes)."
                : "Database was busy during compaction; no data was lost."
            setStorageResultMessage(msg)
            await refreshStorageUsage()
        } catch {
            setStorageBusy(false)
            setError(error.localizedDescription)
        }
    }

    // MARK: - Manual Test Capture

    public func simulateTestCapture(app: String, title: String, subtitle: String?, body: String) async {
        let payload = IncomingNotificationPayload(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: Date(),
            channel: .manualTest,
            sourceMetadata: ["origin_ui": "settings_simulator"]
        )
        do {
            let outcome = try await repository.ingestManualTest(payload)
            onToast?(outcome.summaryMessage)
            await reloadCoreState()
        } catch {
            setError(error.localizedDescription)
        }
    }
}
