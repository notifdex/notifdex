import Foundation

#if canImport(CloudKit)
import CloudKit
#if os(macOS)
import Security
#endif

/// Opt-in Apple CloudKit Private Database sync transport (`iCloud.com.notifdex.shared`).
/// Guards missing entitlements cleanly at runtime so unentitled/ad-hoc builds return a
/// descriptive `StoreError` instead of crashing inside `CKContainer`.
public final class CloudKitSyncTransport: SyncTransport, @unchecked Sendable {
    public static let defaultContainerIdentifier = "iCloud.com.notifdex.shared"
    public static let zoneName = "NotifdexSyncZone"
    public static let recordType = "NotifdexSyncBatch"
    public static let databaseSubscriptionID = "notifdex-private-db-changes"

    /// Identifies whether an incoming APNs remote notification payload belongs to Notifdex's
    /// private CloudKit sync subscription so macOS/iOS app delegates can trigger an immediate pull.
    public static func isSyncRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        if let ckNotification = CKNotification(fromRemoteNotificationDictionary: userInfo) {
            if ckNotification.subscriptionID == Self.databaseSubscriptionID {
                return true
            }
            if ckNotification.notificationType == .database || ckNotification.notificationType == .recordZone {
                return true
            }
        }
        // Fallback inspection for synthetic test payloads containing the CloudKit `"ck"` dictionary.
        if let ck = userInfo["ck"] as? [AnyHashable: Any] {
            if let qry = ck["qry"] as? [AnyHashable: Any],
               let sid = qry["sid"] as? String,
               sid == Self.databaseSubscriptionID {
                return true
            }
            if let met = ck["met"] as? [AnyHashable: Any],
               let sid = met["sid"] as? String,
               sid == Self.databaseSubscriptionID {
                return true
            }
            if ck["fet"] != nil {
                return true
            }
        }
        return false
    }

    public let containerIdentifier: String
    private let zoneID: CKRecordZone.ID

    public init(containerIdentifier: String = CloudKitSyncTransport.defaultContainerIdentifier) {
        self.containerIdentifier = containerIdentifier
        self.zoneID = CKRecordZone.ID(zoneName: Self.zoneName, ownerName: CKCurrentUserDefaultName)
    }

    /// Checks whether the running binary carries the CloudKit entitlement for `containerIdentifier`.
    public func hasCloudKitEntitlement() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let appID = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.application-identifier" as CFString,
            nil
        ) as? String
        guard let appID, !appID.isEmpty else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        )
        if let containers = value as? [String] {
            return containers.contains(containerIdentifier)
        }
        return false
        #elseif os(iOS) || os(watchOS)
        // Dev / Ad-Hoc / TestFlight builds include embedded.mobileprovision; App Store builds strip it.
        let mobileProvisionASCII: String? = {
            guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
                  let data = try? Data(contentsOf: profileURL) else {
                return nil
            }
            return String(data: data, encoding: .isoLatin1)
        }()
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        return Self.evaluateMobileEntitlement(
            containerIdentifier: containerIdentifier,
            mobileProvisionASCII: mobileProvisionASCII,
            isSimulator: isSimulator,
            hasUbiquityIdentityToken: FileManager.default.ubiquityIdentityToken != nil
        )
        #else
        return false
        #endif
    }

    internal static func evaluateMobileEntitlement(
        containerIdentifier: String,
        mobileProvisionASCII: String?,
        isSimulator: Bool,
        hasUbiquityIdentityToken: Bool
    ) -> Bool {
        if let ascii = mobileProvisionASCII {
            if ascii.contains(containerIdentifier) {
                return true
            }
            if ascii.contains("com.apple.developer.icloud-container-identifiers")
                && ascii.contains("<string>*</string>") {
                return true
            }
            return false
        }
        if !isSimulator {
            // App Store re-signing strips embedded.mobileprovision from iOS/watchOS bundles.
            // Entitlements are enforced by App Store signing and verified at archive time;
            // signed-out iCloud accounts are handled cleanly by CKContainer.accountStatus().
            return true
        }
        return hasUbiquityIdentityToken
    }

    public func checkAccountAvailable() async throws -> Bool {
        try requireEntitlement()
        let container = CKContainer(identifier: containerIdentifier)
        let status = try await container.accountStatus()
        return status == .available
    }

    /// Non-throwing live CloudKit account status probe for the Privacy Control Plane.
    public func accountStatus() async -> PrivacyCloudKitAccountStatus {
        guard hasCloudKitEntitlement() else { return .unentitled }
        let container = CKContainer(identifier: containerIdentifier)
        do {
            let status = try await container.accountStatus()
            switch status {
            case .available:
                return .available
            case .noAccount:
                return .noAccount
            case .restricted:
                return .restricted
            case .temporarilyUnavailable:
                return .temporarilyUnavailable
            case .couldNotDetermine:
                return .couldNotDetermine
            @unknown default:
                return .couldNotDetermine
            }
        } catch {
            return .couldNotDetermine
        }
    }

    /// Registers an idempotent silent-push subscription on the private CloudKit database
    /// so paired devices can be nudged when remote changes arrive.
    public func ensureDatabaseSubscription() async throws {
        try requireEntitlement()
        let container = CKContainer(identifier: containerIdentifier)
        let status = try await container.accountStatus()
        guard status == .available else { return }

        let database = container.privateCloudDatabase
        try await ensureZoneExists(in: database)

        let subscription = CKDatabaseSubscription(subscriptionID: Self.databaseSubscriptionID)
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        subscription.notificationInfo = notificationInfo
        _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
    }

    public func push(_ batch: SyncBatch) async throws {
        try requireEntitlement()
        let container = CKContainer(identifier: containerIdentifier)
        let status = try await container.accountStatus()
        guard status == .available else {
            throw StoreError(description: "Sign in to iCloud in Settings to enable Notifdex CloudKit sync.")
        }

        let database = container.privateCloudDatabase
        try await ensureZoneExists(in: database)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let rawPayload = try encoder.encode(batch)
        let payloadData = Self.encodePayloadForCloudKit(rawPayload)

        // One deterministic snapshot record per paired device prevents unbounded CloudKit record buildup.
        let recordID = CKRecord.ID(
            recordName: "device-snapshot-\(batch.senderDeviceID)",
            zoneID: zoneID
        )
        let record = CKRecord(recordType: Self.recordType, recordID: recordID)
        record["schemaVersion"] = NSNumber(value: batch.schemaVersion)
        record["senderDeviceID"] = batch.senderDeviceID as CKRecordValue
        record["exportedAt"] = NSNumber(value: batch.exportedAt)

        var temporaryAssetURL: URL?
        defer {
            if let temporaryAssetURL {
                try? FileManager.default.removeItem(at: temporaryAssetURL)
            }
        }

        if Self.shouldStorePayloadAsAsset(payloadData) {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("notifdex-sync-\(UUID().uuidString).bin")
            try payloadData.write(to: url, options: .atomic)
            temporaryAssetURL = url
            record["payloadAsset"] = CKAsset(fileURL: url)
            record["payloadJSON"] = nil
        } else {
            record["payloadJSON"] = payloadData as CKRecordValue
            record["payloadAsset"] = nil
        }

        let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        if case .failure(let saveError) = result.saveResults[recordID] {
            throw saveError
        }
    }

    private static let compressedMagic = Data("NFZ1".utf8)
    internal static let compressionThresholdBytes = 256_000
    internal static let assetStorageThresholdBytes = 700_000

    internal static func shouldStorePayloadAsAsset(_ payloadData: Data) -> Bool {
        payloadData.count >= assetStorageThresholdBytes
    }

    internal static func encodePayloadForCloudKit(_ rawJSON: Data) -> Data {
        // Compress snapshots once they exceed 256 KB so inline records stay well under CloudKit's 1 MB limit
        // and CKAsset uploads stay compact over cellular/Wi-Fi.
        guard rawJSON.count >= compressionThresholdBytes,
              let compressed = try? (rawJSON as NSData).compressed(using: .zlib) as Data,
              compressed.count + compressedMagic.count < rawJSON.count else {
            return rawJSON
        }
        var out = Data(capacity: compressedMagic.count + compressed.count)
        out.append(compressedMagic)
        out.append(compressed)
        return out
    }

    internal static func extractRecordPayloadData(from record: CKRecord) throws -> Data? {
        if let asset = record["payloadAsset"] as? CKAsset, let fileURL = asset.fileURL {
            return try Data(contentsOf: fileURL)
        }
        if let inlineData = record["payloadJSON"] as? Data {
            return inlineData
        }
        return nil
    }

    internal static func decodePayloadFromCloudKit(_ data: Data) throws -> Data {
        if data.starts(with: compressedMagic) {
            let body = data.dropFirst(compressedMagic.count)
            return try (Data(body) as NSData).decompressed(using: .zlib) as Data
        }
        return data
    }

    public func pull(since token: Data?) async throws -> SyncPullResult {
        try requireEntitlement()
        let container = CKContainer(identifier: containerIdentifier)
        let status = try await container.accountStatus()
        guard status == .available else {
            throw StoreError(description: "Sign in to iCloud in Settings to enable Notifdex CloudKit sync.")
        }

        let database = container.privateCloudDatabase
        try await ensureZoneExists(in: database)

        let previousToken: CKServerChangeToken?
        if let token {
            previousToken = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: token)
        } else {
            previousToken = nil
        }

        do {
            return try await fetchZoneChanges(in: database, since: previousToken)
        } catch let ckError as CKError where ckError.code == .changeTokenExpired {
            // Reset expired token cleanly and perform a full zone pull.
            return try await fetchZoneChanges(in: database, since: nil)
        }
    }

    private func fetchZoneChanges(in database: CKDatabase, since previousToken: CKServerChangeToken?) async throws -> SyncPullResult {
        var batches: [SyncBatch] = []
        let decoder = JSONDecoder()
        var cursor = previousToken
        var recordError: Error?
        var decodeError: Error?

        while true {
            let changes = try await database.recordZoneChanges(inZoneWith: zoneID, since: cursor)
            for modification in changes.modificationResultsByID.values {
                switch modification {
                case .success(let entry):
                    do {
                        if let rawData = try Self.extractRecordPayloadData(from: entry.record) {
                            let jsonData = try Self.decodePayloadFromCloudKit(rawData)
                            let decoded = try decoder.decode(SyncBatch.self, from: jsonData)
                            batches.append(decoded)
                        }
                    } catch {
                        decodeError = error
                    }
                case .failure(let error):
                    recordError = error
                }
            }
            cursor = changes.changeToken
            if !changes.moreComing {
                break
            }
        }

        // Never advance sync_change_token past a failed or undecodable snapshot — even when
        // another device's snapshot (e.g., this device's own record) decoded cleanly.
        if let decodeError {
            throw StoreError(
                description: "Failed to decode remote sync snapshot (\(SafeErrorFormatter.format(decodeError)))",
                operation: "cloudkit_decode_batch"
            )
        }
        if let recordError {
            throw StoreError(
                description: "Failed to fetch a remote sync snapshot (\(SafeErrorFormatter.format(recordError)))",
                operation: "cloudkit_fetch_record"
            )
        }

        batches.sort { $0.exportedAt < $1.exportedAt }
        let archivedToken = cursor.flatMap {
            try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true)
        }
        return SyncPullResult(batches: batches, nextToken: archivedToken)
    }

    private func requireEntitlement() throws {
        guard hasCloudKitEntitlement() else {
            throw StoreError(
                description: "This build does not carry the iCloud CloudKit entitlement (\(containerIdentifier)). Sign with a CloudKit provisioning profile for Team HNH4DY9A2T to enable live iCloud sync."
            )
        }
    }

    private func ensureZoneExists(in database: CKDatabase) async throws {
        do {
            _ = try await database.recordZone(for: zoneID)
        } catch {
            let zone = CKRecordZone(zoneID: zoneID)
            _ = try await database.save(zone)
        }
    }
}
#endif
