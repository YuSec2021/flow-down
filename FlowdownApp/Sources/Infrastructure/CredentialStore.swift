import Foundation
import Security

enum CredentialStoreError: LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
            return "Keychain 凭据操作失败：\(message)"
        }
    }
}

/// Stores sensitive credentials (e.g. Hugging Face Access Token) in macOS Keychain.
/// Credentials are never persisted in SQLite or UserDefaults.
enum CredentialStore {
    static let defaultService = "com.flowdown.app"
    static let huggingFaceAccount = "huggingface.token"

    static func saveHuggingFaceToken(
        _ token: String,
        service: String = defaultService,
        account: String = huggingFaceAccount
    ) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteHuggingFaceToken(service: service, account: account)
            return
        }

        guard let data = trimmed.data(using: .utf8) else { return }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Remove any previous entry first so attribute updates remain atomic and deterministic
        let deleteStatus = SecItemDelete(baseQuery as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            throw CredentialStoreError.unexpectedStatus(deleteStatus)
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw CredentialStoreError.unexpectedStatus(addStatus)
        }
    }

    static func loadHuggingFaceToken(
        service: String = defaultService,
        account: String = huggingFaceAccount
    ) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    static func hasHuggingFaceToken(
        service: String = defaultService,
        account: String = huggingFaceAccount
    ) -> Bool {
        loadHuggingFaceToken(service: service, account: account) != nil
    }

    static func deleteHuggingFaceToken(
        service: String = defaultService,
        account: String = huggingFaceAccount
    ) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.unexpectedStatus(status)
        }
    }
}
