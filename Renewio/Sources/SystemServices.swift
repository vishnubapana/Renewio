import Foundation
import Security
import ServiceManagement

/// Minimal Keychain wrapper for storing an optional GitHub Personal Access Token.
enum KeychainStore {
    private static let service = "com.renewio.app"
    private static let githubAccount = "github-token"

    static func readGitHubToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: githubAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8)
        else { return nil }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var hasGitHubToken: Bool {
        readGitHubToken() != nil
    }

    @discardableResult
    static func saveGitHubToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return deleteGitHubToken()
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: githubAccount,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    static func deleteGitHubToken() -> Bool {
        delete(account: githubAccount)
    }

    // MARK: - Supabase security session

    private static let securityTokenAccount = "supabase-access-token"
    private static let securityRefreshAccount = "supabase-refresh-token"
    private static let securityEmailAccount = "supabase-user-email"

    static func readSecurityAccessToken() -> String? { read(account: securityTokenAccount) }
    static func saveSecurityAccessToken(_ token: String) { _ = save(account: securityTokenAccount, value: token) }
    static func deleteSecurityAccessToken() { _ = delete(account: securityTokenAccount) }

    static func readSecurityRefreshToken() -> String? { read(account: securityRefreshAccount) }
    static func saveSecurityRefreshToken(_ token: String) { _ = save(account: securityRefreshAccount, value: token) }
    static func deleteSecurityRefreshToken() { _ = delete(account: securityRefreshAccount) }

    static func readSecurityUserEmail() -> String? { read(account: securityEmailAccount) }
    static func saveSecurityUserEmail(_ email: String) { _ = save(account: securityEmailAccount, value: email) }
    static func deleteSecurityUserEmail() { _ = delete(account: securityEmailAccount) }

    static func clearSecuritySession() {
        deleteSecurityAccessToken()
        deleteSecurityRefreshToken()
        deleteSecurityUserEmail()
    }

    private static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8)
        else { return nil }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    private static func save(account: String, value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return delete(account: account)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    private static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Manages macOS Launch at Login via SMAppService.
enum LaunchAtLoginManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
