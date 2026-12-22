// SPDX-License-Identifier: AGPL-3.0-only
import Darwin
import Foundation

/// Small secrets sealed by a CredentialCryptor, one file each, in an owner-only directory. Files are never
/// followed through symlinks or hard links and are replaced atomically.
final class SealedFileStore: @unchecked Sendable {
    enum Failure: Error {
        case read, write, permissions
        /// The file was read, but the cryptor couldn't open it (another Mac's key, or damaged).
        case open
    }

    static let maxFileSize = 65536

    let directory: URL
    /// Serialises all file access.
    private let lock = NSLock()
    private let cryptor: any CredentialCryptor

    init(directory: URL, cryptor: any CredentialCryptor) {
        self.directory = directory
        self.cryptor = cryptor
    }

    /// The opened contents of `name`, or nil when there is no such file.
    func load(_ name: String) throws -> Data? {
        try lock.withLock {
            let dir = try openDirectory()
            defer { close(dir) }
            guard let sealed = try read(name, in: dir) else { return nil }
            do {
                return try cryptor.open(sealed)
            } catch { throw Failure.open }
        }
    }

    /// Seal errors from the cryptor are passed through unchanged.
    func save(_ data: Data, as name: String) throws {
        let sealed = try cryptor.seal(data)
        try lock.withLock {
            let dir = try openDirectory()
            defer { close(dir) }
            try write(sealed, as: name, in: dir)
        }
    }

    func remove(_ name: String) throws {
        try lock.withLock {
            let dir = try openDirectory()
            defer { close(dir) }
            guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else { throw Failure.write }
            guard fsync(dir) == 0 else { throw Failure.write }
        }
    }

    private func openDirectory() throws -> Int32 {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch { throw Failure.permissions }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.permissions }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), fchmod(fd, 0o700) == 0 else {
            close(fd)
            throw Failure.permissions
        }
        return fd
    }

    private func read(_ name: String, in dir: Int32) throws -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.read
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_nlink == 1, fchmod(fd, 0o600) == 0
        else { throw Failure.permissions }
        guard info.st_size > 0, info.st_size <= Self.maxFileSize else { throw Failure.read }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.read(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure.read }
                offset += count
            }
        }
        return data
    }

    private func write(_ data: Data, as name: String, in dir: Int32) throws {
        guard data.count <= Self.maxFileSize else { throw Failure.write }
        let temporary = ".\(name)-\(UUID().uuidString).tmp"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.write }
        defer { close(fd); unlinkat(dir, temporary, 0) }
        guard fchmod(fd, 0o600) == 0 else { throw Failure.permissions }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure.write }
                offset += count
            }
        }
        guard fsync(fd) == 0, renameat(dir, temporary, dir, name) == 0, fsync(dir) == 0 else { throw Failure.write }
    }
}
