import Foundation
import Security

struct DiscordCredentials: Codable, Equatable {
    let accessToken: String
    let refreshToken: String
    let expirationDate: Date
}

protocol DiscordCredentialsStoring {
    func load() throws -> DiscordCredentials?
    func save(_ credentials: DiscordCredentials) throws
    func clear() throws
}

enum DiscordCredentialsStoreError: LocalizedError {
    case keychain(OSStatus)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let description = SecCopyErrorMessageString(status, nil) as String?
            return description.map { "Keychain error: \($0)" }
                ?? "Keychain error \(status)."
        case .invalidData:
            return "The saved Discord session could not be read."
        }
    }
}

/// Discord access and refresh tokens are kept in the device Keychain rather
/// than UserDefaults. Refresh-token rotation updates the existing Keychain
/// item in one operation so the old and new token pairs are never mixed.
final class KeychainDiscordCredentialsStore: DiscordCredentialsStoring {
    private let service: String
    private let account: String
    private let defaults: UserDefaults
    private let invalidationKey: String

    init(
        service: String = "com.eli.innertubemusic.discord",
        account: String = "oauth",
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.account = account
        self.defaults = defaults
        invalidationKey = "\(service).\(account).invalidated"
    }

    func load() throws -> DiscordCredentials? {
        // This non-secret tombstone makes a local disconnect authoritative
        // even if iOS temporarily refuses the corresponding Keychain delete.
        if defaults.bool(forKey: invalidationKey) {
            _ = SecItemDelete(baseQuery as CFDictionary)
            return nil
        }

        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw DiscordCredentialsStoreError.keychain(status)
        }
        guard let data = result as? Data,
              let credentials = try? JSONDecoder().decode(
                  DiscordCredentials.self,
                  from: data
              ) else {
            throw DiscordCredentialsStoreError.invalidData
        }
        return credentials
    }

    func save(_ credentials: DiscordCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let attributes = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            attributes as CFDictionary
        )

        switch updateStatus {
        case errSecSuccess:
            defaults.removeObject(forKey: invalidationKey)
            return
        case errSecItemNotFound:
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] =
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus == errSecDuplicateItem {
                let retryStatus = SecItemUpdate(
                    baseQuery as CFDictionary,
                    attributes as CFDictionary
                )
                guard retryStatus == errSecSuccess else {
                    throw DiscordCredentialsStoreError.keychain(retryStatus)
                }
                defaults.removeObject(forKey: invalidationKey)
                return
            }
            guard addStatus == errSecSuccess else {
                throw DiscordCredentialsStoreError.keychain(addStatus)
            }
            defaults.removeObject(forKey: invalidationKey)
        default:
            throw DiscordCredentialsStoreError.keychain(updateStatus)
        }
    }

    func clear() throws {
        defaults.set(true, forKey: invalidationKey)
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DiscordCredentialsStoreError.keychain(status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
