import Foundation
import Security

/// Structured, strictly non-PII errors thrown by `TokenStoreProtocol` implementations.
public enum TokenStoreError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case invalidAccountIdentifier
    case encodingFailed
    case keychainStatus(OSStatus)

    public var description: String {
        switch self {
        case .invalidAccountIdentifier:
            return "token_store_invalid_account_id"
        case .encodingFailed:
            return "token_store_encoding_failed"
        case let .keychainStatus(status):
            return "token_store_keychain_error(status=\(status))"
        }
    }

    public var errorDescription: String? { description }
}

/// Abstraction for local-only connector secret storage.
/// Production code MUST use `KeychainTokenStore`; never persist secrets in SQLite, `UserDefaults`, or CloudKit.
public protocol TokenStoreProtocol: Sendable {
    func saveToken(_ token: String, forAccountID accountID: String) throws
    func loadToken(forAccountID accountID: String) throws -> String?
    func deleteToken(forAccountID accountID: String) throws
    func listAccountIDs() throws -> [String]
}

/// Device-local Apple Keychain token store using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
/// Tokens are never synchronized via iCloud Keychain (`kSecAttrSynchronizable = false`) and never logged.
public final class KeychainTokenStore: TokenStoreProtocol, @unchecked Sendable {
    public static let defaultService = "com.notifdex.archive.connectors"

    public let service: String
    public let accessGroup: String?
    private let lock = NSLock()

    public init(service: String = KeychainTokenStore.defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func saveToken(_ token: String, forAccountID accountID: String) throws {
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }
        guard let tokenData = token.data(using: .utf8) else {
            throw TokenStoreError.encodingFailed
        }

        try lock.withLock {
            let matchQuery = baseQuery(accountID: trimmedAccount)
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: tokenData,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]

            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
            if updateStatus == errSecSuccess {
                return
            }

            if updateStatus == errSecItemNotFound {
                var addQuery = matchQuery
                addQuery[kSecValueData as String] = tokenData
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
                guard addStatus == errSecSuccess else {
                    throw TokenStoreError.keychainStatus(addStatus)
                }
                return
            }

            throw TokenStoreError.keychainStatus(updateStatus)
        }
    }

    public func loadToken(forAccountID accountID: String) throws -> String? {
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }

        return try lock.withLock {
            var query = baseQuery(accountID: trimmedAccount)
            query[kSecReturnData as String] = kCFBooleanTrue
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound {
                return nil
            }
            guard status == errSecSuccess else {
                throw TokenStoreError.keychainStatus(status)
            }
            guard let data = item as? Data, let token = String(data: data, encoding: .utf8) else {
                throw TokenStoreError.encodingFailed
            }
            return token
        }
    }

    public func deleteToken(forAccountID accountID: String) throws {
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }

        try lock.withLock {
            let query = baseQuery(accountID: trimmedAccount)
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound {
                return
            }
            throw TokenStoreError.keychainStatus(status)
        }
    }

    public func listAccountIDs() throws -> [String] {
        try lock.withLock {
            var query = baseQuery(accountID: nil)
            query[kSecReturnAttributes as String] = kCFBooleanTrue
            query[kSecMatchLimit as String] = kSecMatchLimitAll

            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return []
            }
            guard status == errSecSuccess else {
                throw TokenStoreError.keychainStatus(status)
            }
            guard let items = result as? [[String: Any]] else {
                return []
            }
            let accounts = items.compactMap { $0[kSecAttrAccount as String] as? String }
            return Array(Set(accounts)).sorted()
        }
    }

    private func baseQuery(accountID: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        if let accountID {
            query[kSecAttrAccount as String] = accountID
        }
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Thread-safe in-memory token store strictly for unit tests and previews.
public final class InMemoryTokenStore: TokenStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init(initialTokens: [String: String] = [:]) {
        self.tokens = initialTokens
    }

    public func saveToken(_ token: String, forAccountID accountID: String) throws {
        let trimmed = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }
        lock.withLock {
            tokens[trimmed] = token
        }
    }

    public func loadToken(forAccountID accountID: String) throws -> String? {
        let trimmed = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }
        return lock.withLock {
            tokens[trimmed]
        }
    }

    public func deleteToken(forAccountID accountID: String) throws {
        let trimmed = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TokenStoreError.invalidAccountIdentifier
        }
        lock.withLock {
            _ = tokens.removeValue(forKey: trimmed)
        }
    }

    public func listAccountIDs() throws -> [String] {
        lock.withLock {
            Array(tokens.keys).sorted()
        }
    }
}
