import Foundation
import CryptoKit
import Security

/// This record belongs only to IDeviceKit. Creating it gives no accessory permissions.
struct ControllerIdentity: CustomStringConvertible, CustomDebugStringConvertible {
    enum Failure: Error, Equatable {
        case unavailable(OSStatus), corrupt, missing, inconsistent, duplicate, invalidProof
    }
    let identifier: String
    private let signer: Curve25519.Signing.PrivateKey
    var publicKey: Data { signer.publicKey.rawRepresentation }
    var description: String { "IDeviceKit controller (private)" }
    var debugDescription: String { description }

    private init(record: Data) throws {
        guard record.count == 1 + 36 + 32, record.first == 1,
              let id = String(data: record.dropFirst().prefix(36), encoding: .utf8),
              let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id else { throw Failure.corrupt }
        identifier = id
        signer = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(record.suffix(32)))
    }

    /// Refuse to overwrite a malformed record or create a replacement on an access error.
    static func load(create: Bool, read: () throws -> Data?, insert: (Data) throws -> Void)
      throws -> (identity: Self, created: Bool) {
        if let value = try read() { return (try Self(record: value), false) }
        guard create else { throw Failure.missing }
        let key = Curve25519.Signing.PrivateKey()
        let id = UUID().uuidString.lowercased()
        var data = Data([1]) + Data(id.utf8) + key.rawRepresentation
        defer { data.resetBytes(in: 0..<data.count) }
        var created = true
        do { try insert(data) } catch Failure.duplicate { created = false }
        guard let saved = try read() else { throw Failure.missing }
        let actual = try Self(record: saved)
        if created && (actual.identifier != id || actual.publicKey != key.publicKey.rawRepresentation) {
            throw Failure.inconsistent
        }
        return (actual,created)
    }

    static func keychain(createIfMissing: Bool = false) throws -> (identity: Self, created: Bool) {
        let query: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"IDeviceKit.GoIP.Controller.v1",
            kSecAttrAccount as String:"local-controller",
            kSecUseDataProtectionKeychain as String:true,
            kSecAttrSynchronizable as String:false
        ]
        return try load(create:createIfMissing, read:{
            var lookup = query
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw Failure.unavailable(status) }
            guard let value = result as? Data else { throw Failure.corrupt }
            return value
        },insert:{ value in
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = value
            let status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { throw Failure.duplicate }
            guard status == errSecSuccess else { throw Failure.unavailable(status) }
        })
    }

    func selfCheck() throws {
        let message = Data(UUID().uuidString.utf8)
        let signature = try signer.signature(for: message)
        guard signer.publicKey.isValidSignature(signature, for: message) else { throw Failure.invalidProof }
    }

    /// Only use a switch key authenticated during legitimate enrollment.
    func trust(switchID: String, enrolledKey: Curve25519.Signing.PublicKey) throws -> GoIPTrust {
        try GoIPTrust(controllerID: identifier, signingKey: signer, switchID: switchID, trustedKey: enrolledKey)
    }
}
