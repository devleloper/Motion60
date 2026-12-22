// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

final class PSNCredentialStore: @unchecked Sendable {
    static let standard = PSNCredentialStore(
        directory: AppIdentity.applicationSupport.appendingPathComponent("Credentials", isDirectory: true))

    enum Failure: LocalizedError {
        case read, write, permissions

        init(_ failure: SealedFileStore.Failure) {
            switch failure {
            case .read, .open: self = .read
            case .write: self = .write
            case .permissions: self = .permissions
            }
        }

        var errorDescription: String? {
            switch self {
            case .read: "Couldn't read the saved PlayStation sign-in. Try again or sign in again."
            case .write: "Couldn't save the PlayStation sign-in on this Mac. Check available storage and try again."
            case .permissions: "Couldn't protect the saved PlayStation sign-in. Check the permissions of the \(AppIdentity.storageFolderName) folder in Application Support."
            }
        }
    }

    private let files: SealedFileStore
    private let name = "psn.enc"

    var directory: URL { files.directory }

    init(directory: URL, cryptor: any CredentialCryptor = DeviceCredentialCryptor()) {
        files = SealedFileStore(directory: directory, cryptor: cryptor)
    }

    func load() throws -> PSNAuthorization? {
        guard let data = try withStoreFailures({ try files.load(name) }) else { return nil }
        do {
            return try JSONDecoder().decode(PSNAuthorization.self, from: data)
        } catch { throw Failure.read }
    }

    func save(_ authorization: PSNAuthorization) throws {
        let data = try JSONEncoder().encode(authorization)
        try withStoreFailures { try files.save(data, as: name) }
    }

    func clear() throws {
        try withStoreFailures { try files.remove(name) }
    }

    private func withStoreFailures<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let failure as SealedFileStore.Failure {
            throw Failure(failure)
        }
    }
}
