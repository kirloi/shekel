import Foundation
import Security

/// The TinyPNG key lives in the login keychain, never in a preferences file.
public enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "io.github.kirloi.shekel",
        kSecAttrAccount: "TinyPNG API key",
    ]

    public static func read() -> String? {
        var request = query
        request[kSecReturnData] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty value removes the key.
    @discardableResult
    public static func write(_ value: String) -> Bool {
        let removed = SecItemDelete(query as CFDictionary)
        if value.isEmpty { return removed == errSecSuccess || removed == errSecItemNotFound }
        var item = query
        item[kSecValueData] = Data(value.utf8)
        // Never leaves this Mac, by iCloud or in a backup restored elsewhere.
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrSynchronizable] = false
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
