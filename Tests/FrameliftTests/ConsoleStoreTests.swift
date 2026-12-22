// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import RemotePlay

struct ConsoleStoreTests {
    private let console = PairedConsole(id: "A1B2C3D4E5F6", nickname: "PS5", host: "192.0.2.10")
    private let credentials = ConsoleCredentials(
        accountID: Data(repeating: 0x11, count: 8), registKey: Data("fixture-regist-k".utf8),
        morning: Data(repeating: 0x33, count: 16))

    private var blob: Data { credentials.accountID + credentials.registKey + credentials.morning }

    private final class Fixture {
        let suite = testDefaultsSuite()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("framelift-consoles-\(UUID().uuidString)", isDirectory: true)
        let cryptor = TestCryptor()

        func store(cryptor: (any CredentialCryptor)? = nil) -> ConsoleStore {
            ConsoleStore(defaults: UserDefaults(suiteName: suite)!, keysDirectory: directory, cryptor: cryptor ?? self.cryptor)
        }

        func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

        func writePlaintext(_ data: Data, for id: String) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file("\(id).keys"))
        }

        deinit {
            removeTestDefaults(suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct FailingCryptor: CredentialCryptor {
        struct Unavailable: Error {}
        func seal(_ data: Data) throws -> Data { throw Unavailable() }
        func open(_ data: Data) throws -> Data { throw Unavailable() }
    }

    private struct NoSecureEnclave: CredentialCryptor {
        func seal(_ data: Data) throws -> Data { throw DeviceCredentialCryptor.Failure.unavailable }
        func open(_ data: Data) throws -> Data { throw DeviceCredentialCryptor.Failure.unavailable }
    }

    /// Seals fine but reads back something else, like a damaged sealed file.
    private struct CorruptingCryptor: CredentialCryptor {
        func seal(_ data: Data) throws -> Data { data }
        func open(_ data: Data) throws -> Data { Data(data.reversed()) }
    }

    @Test func savedPairingKeysAreSealedAndRestoredAfterRelaunch() throws {
        let fixture = Fixture()
        try fixture.store().save(console, credentials: credentials)

        let sealed = try Data(contentsOf: fixture.file("\(console.id).enc"))
        #expect(sealed.range(of: credentials.registKey) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("\(console.id).keys").path))
        let restored = try fixture.store().credentials(for: console.id)
        #expect(restored.accountID + restored.registKey + restored.morning == blob)
    }

    @Test func plaintextKeysFromAnOlderVersionAreSealedThenDeleted() throws {
        let fixture = Fixture()
        try fixture.writePlaintext(blob, for: console.id)

        let migrated = try fixture.store().credentials(for: console.id.lowercased())
        #expect(migrated.registKey == credentials.registKey)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("\(console.id).keys").path))
        #expect(try Data(contentsOf: fixture.file("\(console.id).enc")).range(of: credentials.registKey) == nil)
        #expect((try? fixture.store().credentials(for: console.id))?.morning == credentials.morning)
    }

    @Test func plaintextKeysStayWhenSealingFails() throws {
        let fixture = Fixture()
        try fixture.writePlaintext(blob, for: console.id)

        #expect((try? fixture.store(cryptor: FailingCryptor()).credentials(for: console.id))?.registKey == credentials.registKey)
        #expect(try Data(contentsOf: fixture.file("\(console.id).keys")) == blob)

        #expect((try? fixture.store().credentials(for: console.id))?.registKey == credentials.registKey)
        #expect(!FileManager.default.fileExists(atPath: fixture.file("\(console.id).keys").path))
    }

    @Test func plaintextKeysStayWhenTheSealedCopyDoesNotReadBack() throws {
        let fixture = Fixture()
        try fixture.writePlaintext(blob, for: console.id)

        #expect((try? fixture.store(cryptor: CorruptingCryptor()).credentials(for: console.id))?.registKey == credentials.registKey)
        #expect(try Data(contentsOf: fixture.file("\(console.id).keys")) == blob)
        #expect((try? fixture.store(cryptor: CorruptingCryptor()).credentials(for: console.id))?.registKey == credentials.registKey)
    }

    @Test func pairingAgainReplacesOldPlaintextKeys() throws {
        let fixture = Fixture()
        try fixture.writePlaintext(Data(repeating: 0x7F, count: 40), for: console.id)

        try fixture.store().save(console, credentials: credentials)

        #expect(!FileManager.default.fileExists(atPath: fixture.file("\(console.id).keys").path))
        #expect((try? fixture.store().credentials(for: console.id))?.registKey == credentials.registKey)
    }

    @Test func removingAConsoleDeletesBothKeyFiles() throws {
        let fixture = Fixture()
        let store = fixture.store()
        try store.save(console, credentials: credentials)
        try fixture.writePlaintext(blob, for: console.id)

        store.remove(console.id)

        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
        #expect(throws: PairingKeysError.missing) { try fixture.store().credentials(for: console.id) }
        #expect(fixture.store().consoles.isEmpty)
    }

    /// Migration Assistant or a backup brings the sealed file to a Mac whose Secure Enclave can't open it.
    @Test func keysSealedOnAnotherMacAreNotReportedAsMissing() throws {
        let fixture = Fixture()
        try fixture.store().save(console, credentials: credentials)

        #expect(throws: PairingKeysError.sealedOnAnotherMac) {
            try fixture.store(cryptor: FailingCryptor()).credentials(for: console.id)
        }
        #expect(throws: PairingKeysError.missing) { try fixture.store().credentials(for: "F0F1F2F3F4F5") }
    }

    @Test func pairingWithoutASecureEnclaveSaysSoInsteadOfBlamingStorage() {
        let fixture = Fixture()
        #expect(throws: PairingStoreError.secureEnclaveUnavailable) {
            try fixture.store(cryptor: NoSecureEnclave()).save(console, credentials: credentials)
        }
        #expect(PairingStoreError.secureEnclaveUnavailable.errorDescription?.contains("storage") == false)
        #expect(fixture.store().consoles.isEmpty)
    }

    @Test func plaintextKeysOfEveryConsoleAreSealedAtLaunchAndNoneDeleted() throws {
        let fixture = Fixture()
        let idle = "F0F1F2F3F4F5", unpaired = "0A0B0C0D0E0F"
        for id in [console.id, idle, unpaired] { try fixture.writePlaintext(blob, for: id) }

        #expect(fixture.store().sealPlaintextKeys())

        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted()
        #expect(files == ["\(unpaired).enc", "\(console.id).enc", "\(idle).enc"].sorted())
        #expect(try fixture.store().credentials(for: idle).registKey == credentials.registKey)
    }

    @Test func keysThatCannotBeSealedAtLaunchAreReported() throws {
        let fixture = Fixture()
        try fixture.writePlaintext(blob, for: console.id)

        #expect(!fixture.store(cryptor: FailingCryptor()).sealPlaintextKeys())
        #expect(try Data(contentsOf: fixture.file("\(console.id).keys")) == blob)
        #expect(fixture.store().sealPlaintextKeys())
    }

    @Test func failedSaveKeepsNoConsoleInTheList() throws {
        let fixture = Fixture()
        #expect(throws: PairingStoreError.saveFailed) {
            try fixture.store(cryptor: FailingCryptor()).save(console, credentials: credentials)
        }
        #expect(fixture.store().consoles.isEmpty)
    }
}
