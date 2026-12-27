import Contacts
import Foundation
import NotifdexCore

enum IOSContactsAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted

    var canReadContacts: Bool {
        self == .authorized || self == .limited
    }

    var statusLabel: String {
        switch self {
        case .notDetermined: "Not connected"
        case .authorized: "Full Access"
        case .limited: "Selected Contacts Only"
        case .denied: "Access Denied"
        case .restricted: "Restricted"
        }
    }

    var lookupAuthorizationState: ContactsLookupAuthorizationState {
        switch self {
        case .notDetermined: .notDetermined
        case .authorized: .authorized
        case .limited: .limited
        case .denied: .denied
        case .restricted: .restricted
        }
    }
}

struct IOSContactsSnapshot: Equatable, Sendable {
    let contacts: [AppleContactRecord]
    let groups: [AppleContactGroup]
}

enum IOSAppleContactsService {
    static func authorizationStatus() -> IOSContactsAuthorizationState {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), status == .limited {
            return .limited
        }
        switch status {
        case .notDetermined:
            return .notDetermined
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    static func requestAccess() async -> IOSContactsAuthorizationState {
        let store = CNContactStore()
        do {
            let granted = try await store.requestAccess(for: .contacts)
            return granted ? authorizationStatus() : .denied
        } catch {
            return authorizationStatus()
        }
    }

    static func fetchSnapshot() throws -> IOSContactsSnapshot {
        let store = CNContactStore()
        let rawGroups = (try? store.groups(matching: nil)) ?? []

        var contactIDsByGroup: [String: Set<String>] = [:]
        var groupsByContactID: [String: Set<String>] = [:]
        let idOnlyKeys: [CNKeyDescriptor] = [CNContactIdentifierKey as CNKeyDescriptor]

        for group in rawGroups {
            let predicate = CNContact.predicateForContactsInGroup(withIdentifier: group.identifier)
            let members = (try? store.unifiedContacts(matching: predicate, keysToFetch: idOnlyKeys)) ?? []
            var memberIDs = Set<String>()
            for member in members {
                memberIDs.insert(member.identifier)
                groupsByContactID[member.identifier, default: []].insert(group.identifier)
            }
            contactIDsByGroup[group.identifier] = memberIDs
        }

        let groups: [AppleContactGroup] = rawGroups.map { group in
            AppleContactGroup(
                id: group.identifier,
                name: group.name,
                memberContactIDs: contactIDsByGroup[group.identifier] ?? []
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactSocialProfilesKey as CNKeyDescriptor,
            CNContactInstantMessageAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor,
        ]

        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault

        var contacts: [AppleContactRecord] = []
        try store.enumerateContacts(with: request) { cnContact, _ in
            let formatted = CNContactFormatter.string(from: cnContact, style: .fullName) ?? ""
            let phones = cnContact.phoneNumbers.map { $0.value.stringValue }
            let emails = cnContact.emailAddresses.map { $0.value as String }

            var profiles: [AppleContactSocialProfile] = cnContact.socialProfiles.compactMap { labeled in
                let service = labeled.value.service.trimmingCharacters(in: .whitespacesAndNewlines)
                let handle = labeled.value.username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !service.isEmpty, !handle.isEmpty else { return nil }
                return AppleContactSocialProfile(platform: service, handle: handle)
            }
            for im in cnContact.instantMessageAddresses {
                let service = im.value.service.trimmingCharacters(in: .whitespacesAndNewlines)
                let handle = im.value.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !service.isEmpty, !handle.isEmpty {
                    profiles.append(AppleContactSocialProfile(platform: service, handle: handle))
                }
            }

            let record = AppleContactRecord(
                id: cnContact.identifier,
                displayName: formatted,
                organizationName: cnContact.organizationName,
                phoneNumbers: phones,
                emailAddresses: emails,
                socialProfiles: profiles,
                thumbnailImageData: cnContact.thumbnailImageData,
                groupIDs: groupsByContactID[cnContact.identifier] ?? []
            )
            if record.isImportable {
                contacts.append(record)
            }
        }

        return IOSContactsSnapshot(contacts: contacts, groups: groups)
    }

    /// Lightweight fetch for the device-local Contacts lookup index (skips thumbnails and groups).
    static func fetchLookupContacts() throws -> [AppleContactRecord] {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactSocialProfilesKey as CNKeyDescriptor,
            CNContactInstantMessageAddressesKey as CNKeyDescriptor,
        ]

        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault

        var contacts: [AppleContactRecord] = []
        try store.enumerateContacts(with: request) { cnContact, _ in
            let formatted = CNContactFormatter.string(from: cnContact, style: .fullName) ?? ""
            let nickname = cnContact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = formatted.isEmpty ? nickname : formatted
            let phones = cnContact.phoneNumbers.map { $0.value.stringValue }
            let emails = cnContact.emailAddresses.map { $0.value as String }

            var profiles: [AppleContactSocialProfile] = cnContact.socialProfiles.compactMap { labeled in
                let service = labeled.value.service.trimmingCharacters(in: .whitespacesAndNewlines)
                let handle = labeled.value.username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !service.isEmpty, !handle.isEmpty else { return nil }
                return AppleContactSocialProfile(platform: service, handle: handle)
            }
            for im in cnContact.instantMessageAddresses {
                let service = im.value.service.trimmingCharacters(in: .whitespacesAndNewlines)
                let handle = im.value.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !service.isEmpty, !handle.isEmpty {
                    profiles.append(AppleContactSocialProfile(platform: service, handle: handle))
                }
            }

            let record = AppleContactRecord(
                id: cnContact.identifier,
                displayName: displayName,
                organizationName: cnContact.organizationName,
                phoneNumbers: phones,
                emailAddresses: emails,
                socialProfiles: profiles
            )
            if record.isImportable {
                contacts.append(record)
            }
        }
        return contacts
    }

    static func observeStoreChanges(
        queue: OperationQueue = .main,
        handler: @escaping @Sendable () -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .CNContactStoreDidChange,
            object: nil,
            queue: queue
        ) { _ in
            handler()
        }
    }
}
