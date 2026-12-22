// SPDX-License-Identifier: AGPL-3.0-only
// Paired consoles: the list and the PSN account id in UserDefaults, pairing keys sealed with the Secure Enclave in
// owner-only files under Application Support.
import Combine
import Foundation

enum PairingStoreError: LocalizedError {
    case invalidCredentials
    case secureEnclaveUnavailable
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .invalidCredentials: "The pairing data is incomplete."
        case .secureEnclaveUnavailable:
            "This Mac's Secure Enclave is unavailable (as in a virtual machine), so the pairing keys can't be stored securely."
        case .saveFailed: "Couldn't save the pairing securely on this Mac. Check available storage and try again."
        }
    }
}

/// Why a paired console has no usable keys.
package enum PairingKeysError: Error {
    case missing
    /// A sealed file is there but this Mac can't open it: it was sealed on another Mac and arrived with
    /// Migration Assistant or a backup. Only the Secure Enclave that sealed it can open it.
    case sealedOnAnotherMac
}

/// Use from the main thread (it publishes to SwiftUI).
package final class ConsoleStore: ObservableObject {
    package static let shared = ConsoleStore()

    @Published package private(set) var consoles: [PairedConsole]

    private let defaults: UserDefaults
    private let keys: SealedFileStore
    private var credentialCache: [String: ConsoleCredentials] = [:]

    init(defaults: UserDefaults = .standard, keysDirectory: URL = ConsoleStore.standardKeysDirectory,
         cryptor: any CredentialCryptor = DeviceCredentialCryptor()) {
        self.defaults = defaults
        keys = SealedFileStore(directory: keysDirectory, cryptor: cryptor)
        if let data = defaults.data(forKey: DefaultsKey.pairedConsoles),
           let list = try? JSONDecoder().decode([PairedConsole].self, from: data) {
            consoles = list
        } else {
            consoles = []
        }
    }

    package func credentials(for consoleID: String) throws(PairingKeysError) -> ConsoleCredentials {
        let id = Self.normalized(consoleID)
        if let cached = credentialCache[id] { return cached }
        let blob: Data
        if let plaintext = migratePlaintextKeys(id) { blob = plaintext } else { blob = try sealedKeys(id) }
        let credentials = ConsoleCredentials(
            accountID: blob.subdata(in: 0..<8),
            registKey: blob.subdata(in: 8..<24),
            morning: blob.subdata(in: 24..<40)
        )
        credentialCache[id] = credentials
        return credentials
    }

    package func save(_ console: PairedConsole, credentials: ConsoleCredentials) throws {
        guard credentials.isValid else { throw PairingStoreError.invalidCredentials }
        var console = console
        console.id = Self.normalized(console.id)
        var blob = Data(capacity: 40)
        blob.append(credentials.accountID)
        blob.append(credentials.registKey)
        blob.append(credentials.morning)
        do {
            try keys.save(blob, as: Self.sealedKeysName(console.id))
            try deletePlaintextKeys(console.id)
        } catch DeviceCredentialCryptor.Failure.unavailable {
            throw PairingStoreError.secureEnclaveUnavailable
        } catch { throw PairingStoreError.saveFailed }
        credentialCache[console.id] = credentials
        if let index = consoles.firstIndex(where: { $0.id == console.id }) {
            consoles[index] = console
        } else {
            consoles.append(console)
        }
        persist()
    }

    package func update(_ console: PairedConsole) {
        let id = Self.normalized(console.id)
        guard let index = consoles.firstIndex(where: { $0.id == id }) else { return }
        var console = console
        console.id = id
        guard consoles[index] != console else { return }
        consoles[index] = console
        persist()
    }

    package func remove(_ consoleID: String) {
        let id = Self.normalized(consoleID)
        try? keys.remove(Self.sealedKeysName(id))
        try? deletePlaintextKeys(id)
        credentialCache[id] = nil
        consoles.removeAll { $0.id == id }
        persist()
    }

    /// Remembered PSN account id (base64). Not secret, so it lives in UserDefaults.
    package var psnAccountIDBase64: String? {
        get { defaults.string(forKey: DefaultsKey.psnAccountID) }
        set {
            objectWillChange.send()
            if let newValue, !newValue.isEmpty { defaults.set(newValue, forKey: DefaultsKey.psnAccountID) } else { defaults.removeObject(forKey: DefaultsKey.psnAccountID) }
        }
    }

    static func normalized(_ id: String) -> String { id.uppercased() }

    private func persist() {
        guard let data = try? JSONEncoder().encode(consoles) else { return }
        defaults.set(data, forKey: DefaultsKey.pairedConsoles)
    }

    /// Readable only by this user.
    static let standardKeysDirectory = AppIdentity.applicationSupport.appendingPathComponent("Consoles", isDirectory: true)

    private static func sealedKeysName(_ id: String) -> String { "\(id).enc" }

    /// Keys from versions before encryption; save() deletes it, so when it exists it is the newest copy.
    private func plaintextKeysFile(_ id: String) -> URL { keys.directory.appendingPathComponent("\(id).keys") }

    private func sealedKeys(_ id: String) throws(PairingKeysError) -> Data {
        let loaded: Data?
        do {
            loaded = try keys.load(Self.sealedKeysName(id))
        } catch SealedFileStore.Failure.open {
            throw .sealedOnAnotherMac
        } catch {
            throw .missing
        }
        guard let blob = loaded, blob.count == 40 else { throw .missing }
        return blob
    }

    /// Seals every plaintext key file, used or not. Files of consoles missing from the paired list are sealed
    /// too, not deleted: an unreadable list would otherwise destroy keys a repaired list still needs.
    /// Any thread: it touches only the key files. Returns false when plaintext keys remain.
    package func sealPlaintextKeys() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: keys.directory.path)) ?? []
        var sealed = true
        for name in names where name.hasSuffix(".keys") {
            let id = Self.normalized(String(name.dropLast(".keys".count)))
            _ = migratePlaintextKeys(id)
            if FileManager.default.fileExists(atPath: plaintextKeysFile(id).path) { sealed = false }
        }
        return sealed
    }

    /// Seals plaintext keys from an older version. The plaintext file goes only after the sealed copy has
    /// read back identical; on any failure it stays, so the pairing keeps working and the next launch retries.
    private func migratePlaintextKeys(_ id: String) -> Data? {
        guard let blob = try? Data(contentsOf: plaintextKeysFile(id)), blob.count == 40 else { return nil }
        do {
            try keys.save(blob, as: Self.sealedKeysName(id))
            guard try keys.load(Self.sealedKeysName(id)) == blob else { return blob }
            try deletePlaintextKeys(id)
        } catch {
            Diagnostics.shared.event("pairing keys could not be encrypted; the unencrypted copy is kept")
        }
        return blob
    }

    private func deletePlaintextKeys(_ id: String) throws {
        do {
            try FileManager.default.removeItem(at: plaintextKeysFile(id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }
}
