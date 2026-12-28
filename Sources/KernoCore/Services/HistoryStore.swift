import CryptoKit
import Foundation
import ImageIO
import Security
import os

/// Keeps the clipboard and translation history encrypted on disk (AES-256-GCM).
///
/// The key is derived with a private key that never leaves the Secure Enclave, so copied files and
/// backups cannot be opened on another computer. The login keychain is not used on purpose: without an
/// Apple team ID it ties an item to one exact build and asks for the password after every update.
final class HistoryStore: @unchecked Sendable {
    static let shared = HistoryStore(directory: defaultDirectory)

    /// Unit tests never touch the user's own history.
    static let defaultDirectory: URL = {
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("KernoTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.kerno.app", isDirectory: true)
    }()

    /// How long unpinned copies, and files that could not be read, are kept.
    static let lifetime: TimeInterval = 14 * 24 * 60 * 60

    enum Failure: Error { case unusableKey }

    private struct KeyFile: Codable {
        /// Secure Enclave blob (useless outside this Mac's chip), or the key itself on a Mac without one.
        var secret: Data
        /// Public half of a one-time key. Its presence marks a Secure Enclave key.
        var peer: Data?
    }

    let directory: URL
    private let keyURL: URL
    private let useEnclave: Bool
    private let cachedKey = OSAllocatedUnfairLock<SymmetricKey?>(uncheckedState: nil)
    private static let magic = Data("KRN1".utf8)
    private static let log = Logger(subsystem: "com.kerno.app", category: "history")

    init(directory: URL, useEnclave: Bool = SecureEnclave.isAvailable) {
        self.directory = directory
        self.useEnclave = useEnclave
        keyURL = directory.appendingPathComponent("History.key")
    }

    // MARK: Files

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    static func isSealed(at url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: magic.count)) == magic
    }

    func seal(_ data: Data) throws -> Data {
        guard let box = try AES.GCM.seal(data, using: key(), authenticating: Self.magic).combined else {
            throw Failure.unusableKey
        }
        return Self.magic + box
    }

    /// Files from versions without encryption are returned as they are.
    func open(_ data: Data) throws -> Data {
        guard Self.isSealed(data) else { return data }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(Self.magic.count))
        return try AES.GCM.open(box, using: key(), authenticating: Self.magic)
    }

    func read(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? open(data)
    }

    /// Never falls back to plain text: without a key nothing is written.
    func write(_ data: Data, to url: URL) throws {
        do {
            let sealed = try seal(data)
            try makeDirectory(url.deletingLastPathComponent())
            try sealed.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Self.log.error("History was not saved: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// The next save would overwrite a file that cannot be read, so a copy is kept aside.
    func decode<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let plain = try? open(data), let value = try? JSONDecoder().decode(type, from: plain) { return value }
        let copy = Self.isSealed(data) ? data : (try? seal(data)) ?? data
        try? copy.write(to: Self.damagedURL(url), options: .atomic)
        return nil
    }

    func imageSource(_ url: URL) -> CGImageSource? {
        guard let data = read(url) else { return nil }
        return CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    func removeOldDamagedFiles(now: Date = Date()) {
        for name in ["ClipboardHistory.json", "TranslationHistory.json", "History.key"] {
            let url = Self.damagedURL(directory.appendingPathComponent(name))
            guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(saved) > Self.lifetime else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func damagedURL(_ url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("damaged").appendingPathExtension(url.pathExtension)
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    // MARK: Key

    private func key() throws -> SymmetricKey {
        try cachedKey.withLockUnchecked { cached in
            if let cached { return cached }
            let key = try loadKey() ?? makeKey()
            cached = key
            return key
        }
    }

    private func loadKey() throws -> SymmetricKey? {
        guard FileManager.default.fileExists(atPath: keyURL.path) else { return nil }
        let data = try Data(contentsOf: keyURL)
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            if let file = try? JSONDecoder().decode(KeyFile.self, from: data), let key = try? Self.symmetricKey(file) {
                return key
            }
        }
        // For example a profile moved to a new Mac: its old chip is not here, so start with a new key.
        Self.log.error("The history key does not work on this Mac, a new one is made")
        try data.write(to: Self.damagedURL(keyURL), options: .atomic)
        try FileManager.default.removeItem(at: keyURL)
        return nil
    }

    private func makeKey() throws -> SymmetricKey {
        let file = try useEnclave ? Self.enclaveKeyFile() : Self.plainKeyFile()
        let key = try Self.symmetricKey(file)
        try makeDirectory(directory)
        // Complete and flushed before any history depends on it.
        let draft = directory.appendingPathComponent("History.key.new")
        try? FileManager.default.removeItem(at: draft)
        guard FileManager.default.createFile(atPath: draft.path, contents: try JSONEncoder().encode(file),
                                             attributes: [.posixPermissions: 0o600]) else { throw Failure.unusableKey }
        let handle = try FileHandle(forWritingTo: draft)
        try handle.synchronize()
        try handle.close()
        try FileManager.default.moveItem(at: draft, to: keyURL)
        if file.peer == nil {
            // This key opens the history by itself, so it must not travel in a backup together with it.
            var url = keyURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return key
    }

    private static func enclaveKeyFile() throws -> KeyFile {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil
        ) else { throw Failure.unusableKey }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let once = P256.KeyAgreement.PrivateKey()
        return KeyFile(secret: enclave.dataRepresentation, peer: once.publicKey.rawRepresentation)
    }

    private static func plainKeyFile() -> KeyFile {
        KeyFile(secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, peer: nil)
    }

    private static func symmetricKey(_ file: KeyFile) throws -> SymmetricKey {
        guard let peer = file.peer else {
            guard file.secret.count == 32 else { throw Failure.unusableKey }
            return SymmetricKey(data: file.secret)
        }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: file.secret)
        let shared = try enclave.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: peer,
                                              sharedInfo: Data("com.kerno.history".utf8), outputByteCount: 32)
    }
}
