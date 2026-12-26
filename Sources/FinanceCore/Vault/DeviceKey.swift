import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// A hardware-bound key-agreement key that can unwrap the ledger key.
/// Production: Secure Enclave, gated by Touch ID / Apple Watch / login password.
/// Tests: a software key with the same interface.
public protocol DeviceKeyProvider: Sendable {
    var isAvailable: Bool { get }
    /// Returns an opaque handle to persist plus the public key used to wrap.
    func makeKey() throws -> (handle: Data, publicKey: P256.KeyAgreement.PublicKey)
    func publicKey(handle: Data) throws -> P256.KeyAgreement.PublicKey
    /// Performs ECDH with the private key. With the Secure Enclave this requires user presence;
    /// pass an already-evaluated `LAContext` to avoid a second prompt.
    func sharedSecret(handle: Data, with peer: P256.KeyAgreement.PublicKey, context: LAContext?) throws -> SharedSecret
}

public struct SecureEnclaveKeyProvider: DeviceKeyProvider {
    public init() {}

    public var isAvailable: Bool { SecureEnclave.isAvailable }

    public func makeKey() throws -> (handle: Data, publicKey: P256.KeyAgreement.PublicKey) {
        var error: Unmanaged<CFError>?
        // .userPresence = Touch ID, or Apple Watch, or your login password (e.g. lid closed on an external display).
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error
        ) else {
            throw VaultError.secureEnclave(error?.takeRetainedValue().localizedDescription ?? "access control")
        }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            return (key.dataRepresentation, key.publicKey)
        } catch {
            throw VaultError.secureEnclave(error.localizedDescription)
        }
    }

    public func publicKey(handle: Data) throws -> P256.KeyAgreement.PublicKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle).publicKey
    }

    public func sharedSecret(handle: Data, with peer: P256.KeyAgreement.PublicKey, context: LAContext?) throws -> SharedSecret {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle, authenticationContext: context)
        return try key.sharedSecretFromKeyAgreement(with: peer)
    }
}

/// Software stand-in for tests (and nothing else).
public struct SoftwareKeyProvider: DeviceKeyProvider {
    public init() {}
    public var isAvailable: Bool { true }

    public func makeKey() throws -> (handle: Data, publicKey: P256.KeyAgreement.PublicKey) {
        let key = P256.KeyAgreement.PrivateKey()
        return (key.rawRepresentation, key.publicKey)
    }

    public func publicKey(handle: Data) throws -> P256.KeyAgreement.PublicKey {
        try P256.KeyAgreement.PrivateKey(rawRepresentation: handle).publicKey
    }

    public func sharedSecret(handle: Data, with peer: P256.KeyAgreement.PublicKey, context: LAContext?) throws -> SharedSecret {
        try P256.KeyAgreement.PrivateKey(rawRepresentation: handle).sharedSecretFromKeyAgreement(with: peer)
    }
}
