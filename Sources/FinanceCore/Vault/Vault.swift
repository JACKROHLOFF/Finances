import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication

/*
 Key hierarchy
 -------------
   DEK  random 256-bit key. Seals the whole ledger (AES-256-GCM). Never written to disk in the clear;
        held in memory only while unlocked.

   keys.json (not secret) holds the DEK wrapped twice:
     • Device key — a Secure Enclave P-256 key that only this Mac's Secure Enclave can use, and only
       after Touch ID / Apple Watch / login password. Wrap = ECIES: ephemeral ECDH → HKDF → AES-GCM.
     • Recovery code — ~150 random bits → PBKDF2-SHA256 → AES-GCM. For a new Mac or a lost key.

   ledger.sealed = AES.GCM(JSON(Ledger)). ledger.sealed.bak = the previous version.
*/

public enum VaultError: LocalizedError, Equatable {
    case notCreated
    case alreadyExists
    case locked
    case wrongRecoveryCode
    case noUsableDeviceKey
    case secureEnclave(String)
    case corrupt(String)

    public var errorDescription: String? {
        switch self {
        case .notCreated: "No vault has been created yet."
        case .alreadyExists: "This Mac already has Finances data, so nothing was changed. Quit and reopen the app. If this comes back, see “Start over” in the README."
        case .locked: "The vault is locked."
        case .wrongRecoveryCode: "That recovery code isn’t right."
        case .noUsableDeviceKey: "This Mac has no Touch ID key for this vault. Unlock with your recovery code, then turn on Touch ID."
        case .secureEnclave(let why): "The Secure Enclave couldn’t create a key (\(why)). Make sure the app is code-signed — see the README."
        case .corrupt(let why): "The vault file couldn’t be read: \(why)"
        }
    }
}

public struct VaultHeader: Codable, Sendable {
    public struct DeviceKey: Codable, Sendable, Identifiable {
        public var id = UUID()
        public var label: String
        public var createdAt = Date()
        public var handle: Data
        public var ephemeralPublicKey: Data
        public var wrappedKey: Data
    }

    public struct Recovery: Codable, Sendable {
        public var salt: Data
        public var iterations: Int
        public var wrappedKey: Data
    }

    public var version = 1
    public var createdAt = Date()
    public var deviceKeys: [DeviceKey]
    public var recovery: Recovery
}

/// Thread-safe: the in-memory key is guarded by a lock, files are written atomically.
public final class Vault: @unchecked Sendable {
    public let directory: URL
    public let keyProvider: any DeviceKeyProvider
    private let lockObject = NSLock()
    private var _dek: SymmetricKey?
    private var dek: SymmetricKey? {
        get { lockObject.withLock { _dek } }
        set { lockObject.withLock { _dek = newValue } }
    }

    /// Held for a whole save, so two saves never interleave their file operations.
    private let saveLock = NSLock()
    private var lastSavedRevision = 0

    public var headerURL: URL { directory.appending(path: "keys.json") }
    public var ledgerURL: URL { directory.appending(path: "ledger.sealed") }
    public var backupURL: URL { directory.appending(path: "ledger.sealed.bak") }

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Finances-Alpha", directoryHint: .isDirectory)
    }

    public init(directory: URL = Vault.defaultDirectory, keyProvider: any DeviceKeyProvider = SecureEnclaveKeyProvider()) {
        self.directory = directory
        self.keyProvider = keyProvider
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: headerURL.path) }
    public var isUnlocked: Bool { dek != nil }

    public func header() throws -> VaultHeader {
        do {
            return try JSONDecoder().decode(VaultHeader.self, from: Data(contentsOf: headerURL))
        } catch {
            throw VaultError.corrupt(error.localizedDescription)
        }
    }

    // MARK: Create

    /// Creates the vault, enrolls this Mac's Secure Enclave key, and returns the recovery code (show once).
    public func create(label: String = "This Mac") throws -> String {
        // A ledger without keys.json still counts: writing a new one would destroy data a copied-back
        // keys.json (or a backup) could open.
        guard !exists, !FileManager.default.fileExists(atPath: ledgerURL.path) else { throw VaultError.alreadyExists }
        try prepareDirectory()
        let dek = SymmetricKey(size: .bits256)
        let device = try wrapForDevice(dek, label: label)
        let (code, recovery) = try Self.makeRecovery(for: dek)
        let header = VaultHeader(deviceKeys: [device], recovery: recovery)
        self.dek = dek
        try save(Ledger())
        do {
            try writeHeader(header)
        } catch {
            try? FileManager.default.removeItem(at: ledgerURL) // the empty ledger from the line above
            self.dek = nil
            throw error
        }
        return code
    }

    // MARK: Unlock

    /// Asks for Touch ID (or Apple Watch / login password) and unwraps the ledger key with this
    /// Mac's Secure Enclave key. Runs off the main actor; pair with `open(dek:)`.
    public static func unwrapWithDevice(header: VaultHeader, provider: any DeviceKeyProvider, reason: String) async throws -> SymmetricKey {
        let context = LAContext()
        context.localizedReason = reason
        _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        return try unwrapWithDevice(header: header, provider: provider, context: context)
    }

    /// Unwraps with the device key using an already-authenticated context (or none, in tests).
    public static func unwrapWithDevice(header: VaultHeader, provider: any DeviceKeyProvider, context: LAContext?) throws -> SymmetricKey {
        var lastError: Error = VaultError.noUsableDeviceKey
        for record in header.deviceKeys {
            do {
                let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: record.ephemeralPublicKey)
                let devicePublic = try provider.publicKey(handle: record.handle)
                let secret = try provider.sharedSecret(handle: record.handle, with: ephemeral, context: context)
                let kek = deviceKEK(secret, ephemeral: ephemeral, device: devicePublic)
                let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: record.wrappedKey), using: kek, authenticating: aad("device", record.id))
                return SymmetricKey(data: raw)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// True if this Mac holds one of the vault's device keys (no prompt needed to check).
    public func hasDeviceKeyOnThisMac() -> Bool {
        guard let header = try? header() else { return false }
        return header.deviceKeys.contains { (try? keyProvider.publicKey(handle: $0.handle)) != nil }
    }

    /// Synchronous unlock with the device key (tests; the app uses the async variant).
    public func unlock(context: LAContext?) throws -> Ledger {
        try open(dek: Self.unwrapWithDevice(header: header(), provider: keyProvider, context: context))
    }

    /// Slow (PBKDF2); call off the main thread with `Vault.recoveryKEK`, then `unlock(recoveryKEK:)`.
    public func unlock(recoveryCode: String) throws -> Ledger {
        let header = try header()
        return try unlock(recoveryKEK: Self.recoveryKEK(code: recoveryCode, recovery: header.recovery))
    }

    public func unlock(recoveryKEK: SymmetricKey) throws -> Ledger {
        let header = try header()
        guard let raw = try? AES.GCM.open(AES.GCM.SealedBox(combined: header.recovery.wrappedKey), using: recoveryKEK, authenticating: Self.aad("recovery", nil))
        else { throw VaultError.wrongRecoveryCode }
        return try open(dek: SymmetricKey(data: raw))
    }

    /// Decrypts the ledger with an unwrapped key and keeps the key for saving until `lock()`.
    public func open(dek: SymmetricKey) throws -> Ledger {
        let sealed = try Data(contentsOf: ledgerURL)
        let plain: Data
        do {
            plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: dek, authenticating: Self.aad("ledger", nil))
        } catch {
            throw VaultError.corrupt("authentication failed")
        }
        let ledger = try JSONDecoder().decode(Ledger.self, from: plain)
        self.dek = dek
        return ledger
    }

    public func lock() {
        dek = nil
    }

    // MARK: Save

    /// Saves can come from two threads: the debounced background save, and the immediate one when the app
    /// locks or quits. Pass a `revision` that grows with each snapshot, and a snapshot older than what is
    /// already on disk is skipped instead of overwriting it.
    public func save(_ ledger: Ledger, revision: Int? = nil) throws {
        try saveLock.withLock {
            if let revision, revision <= lastSavedRevision { return }
            try write(ledger)
            if let revision { lastSavedRevision = revision }
        }
    }

    private func write(_ ledger: Ledger) throws {
        guard let dek else { throw VaultError.locked }
        let plain = try JSONEncoder().encode(ledger)
        let sealed = try AES.GCM.seal(plain, using: dek, authenticating: Self.aad("ledger", nil)).combined!
        let fm = FileManager.default
        if fm.fileExists(atPath: ledgerURL.path) {
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: ledgerURL, to: backupURL)
        }
        try sealed.write(to: ledgerURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledgerURL.path)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
    }

    // MARK: Key management (unlocked)

    /// Adds a Secure Enclave key for this Mac (e.g. after unlocking on a new Mac with the recovery code).
    public func enrollDevice(label: String = "This Mac") throws {
        guard let dek else { throw VaultError.locked }
        var header = try header()
        header.deviceKeys.append(try wrapForDevice(dek, label: label))
        try writeHeader(header)
    }

    public func removeDevice(_ id: UUID) throws {
        guard dek != nil else { throw VaultError.locked }
        var header = try header()
        header.deviceKeys.removeAll { $0.id == id }
        try writeHeader(header)
    }

    /// Issues a new recovery code; the old one stops working.
    public func rotateRecoveryCode() throws -> String {
        guard let dek else { throw VaultError.locked }
        var header = try header()
        let (code, recovery) = try Self.makeRecovery(for: dek)
        header.recovery = recovery
        try writeHeader(header)
        return code
    }

    // MARK: Internals

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func writeHeader(_ header: VaultHeader) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(header).write(to: headerURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: headerURL.path)
    }

    private func wrapForDevice(_ dek: SymmetricKey, label: String) throws -> VaultHeader.DeviceKey {
        let (handle, devicePublic) = try keyProvider.makeKey()
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: devicePublic)
        let kek = Self.deviceKEK(secret, ephemeral: ephemeral.publicKey, device: devicePublic)
        var record = VaultHeader.DeviceKey(label: label, handle: handle, ephemeralPublicKey: ephemeral.publicKey.x963Representation, wrappedKey: Data())
        record.wrappedKey = try AES.GCM.seal(dek.data, using: kek, authenticating: Self.aad("device", record.id)).combined!
        return record
    }

    static func deviceKEK(_ secret: SharedSecret, ephemeral: P256.KeyAgreement.PublicKey, device: P256.KeyAgreement.PublicKey) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("finance-tracker/device-kek/v1".utf8),
            sharedInfo: ephemeral.x963Representation + device.x963Representation,
            outputByteCount: 32
        )
    }

    static func aad(_ purpose: String, _ id: UUID?) -> Data {
        Data("finance-tracker/\(purpose)/v1/\(id?.uuidString ?? "")".utf8)
    }

    // MARK: Recovery code

    static let recoveryIterations = 600_000
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789") // no 0/O/1/I/L

    /// 30 characters from a 31-letter alphabet ≈ 148 bits, shown as 6 groups of 5.
    public static func generateRecoveryCode() -> String {
        var rng = SystemRandomNumberGenerator()
        let chars = (0..<30).map { _ in alphabet[Int(rng.next(upperBound: UInt32(alphabet.count)))] }
        return stride(from: 0, to: 30, by: 5).map { String(chars[$0..<$0 + 5]) }.joined(separator: "-")
    }

    public static func normalize(_ code: String) -> String {
        code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// PBKDF2-SHA256. Safe to call from any thread.
    public static func recoveryKEK(code: String, recovery: VaultHeader.Recovery) throws -> SymmetricKey {
        let password = Array(normalize(code).utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = recovery.salt.withUnsafeBytes { salt in
            password.withUnsafeBufferPointer { pw in
                pw.baseAddress!.withMemoryRebound(to: CChar.self, capacity: pw.count) { pwPtr in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwPtr, pw.count,
                                         salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(recovery.iterations),
                                         &out, out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.corrupt("PBKDF2 failed (\(status))") }
        return SymmetricKey(data: out)
    }

    static func makeRecovery(for dek: SymmetricKey, iterations: Int = recoveryIterations) throws -> (String, VaultHeader.Recovery) {
        let code = generateRecoveryCode()
        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        var recovery = VaultHeader.Recovery(salt: salt, iterations: iterations, wrappedKey: Data())
        let kek = try recoveryKEK(code: code, recovery: recovery)
        recovery.wrappedKey = try AES.GCM.seal(dek.data, using: kek, authenticating: aad("recovery", nil)).combined!
        return (code, recovery)
    }
}

extension SymmetricKey {
    var data: Data { withUnsafeBytes { Data($0) } }
}
