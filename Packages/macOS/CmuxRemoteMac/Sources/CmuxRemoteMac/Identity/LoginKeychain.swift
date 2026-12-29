public import Foundation
import Security

/// The key item in the user's file-based keychain, normally the login keychain.
///
/// The newer data-protection keychain needs an entitlement that dmux is signed without.
/// No keychain is named in the queries, so reads search the user's keychain search list
/// and adds go to the default keychain. Both are normally the login keychain. The item
/// does not sync through iCloud.
///
/// ```swift
/// let keychain = LoginKeychain(service: "\(bundleIdentifier).remote-mac-key", account: "v1")
/// ```
public struct LoginKeychain: RemoteMacKeychain {
    private let service: String
    private let account: String

    /// Names the item. Nothing is read or written until ``read()`` or ``add(_:)``.
    ///
    /// - Parameters:
    ///   - service: The item's service, which differs for each installed app.
    ///   - account: The item's account, which names the version of the key.
    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    /// Reads the saved key.
    ///
    /// - Returns: The saved bytes, or nil when macOS reports no item. It can report that
    ///   for a keychain file it can't read, too.
    /// - Throws: ``RemoteMacKeyError/unavailable(_:)`` when the keychain is locked or
    ///   refuses access, or ``RemoteMacKeyError/damaged`` when the item has no bytes.
    public func read() throws -> Data? {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw RemoteMacKeyError.unavailable(status) }
        guard let key = result as? Data else { throw RemoteMacKeyError.damaged }
        return key
    }

    /// Saves a key as a new item.
    ///
    /// - Parameter key: The bytes to save.
    /// - Throws: ``RemoteMacKeyError/duplicate`` when the item exists, or
    ///   ``RemoteMacKeyError/unavailable(_:)`` when the keychain refuses.
    public func add(_ key: Data) throws {
        var attributes = item
        attributes[kSecValueData] = key
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem { throw RemoteMacKeyError.duplicate }
        guard status == errSecSuccess else { throw RemoteMacKeyError.unavailable(status) }
    }

    /// The attributes that find the item.
    private var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false
        ]
    }
}
