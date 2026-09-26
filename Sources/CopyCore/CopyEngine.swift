import Foundation
import Darwin

public struct CopyEngine {
    private let io: FileIO
    public init(io: FileIO = SystemFileIO()) { self.io = io }
    public func copy(entry: ManifestEntry, destination: URL, algorithm: HashAlgorithm,
                     control: TransferControl = TransferControl(),
                     onProgress: (CopyProgress) -> Void = { _ in }) async -> FileCopyResult {
        var temporary: String?
        do {
            try checkControl(control)
            try PathSafety.validateRelative(entry.relativePath)
            guard entry.kind != .unsupported else { throw CopyProblem.invalid("不支持的文件类型") }
            guard !PathSafety.contains(entry.sourceURL, destination.appendingPathComponent(entry.relativePath)) else {
                throw CopyProblem.invalid("目标不能覆盖来源")
            }
            if entry.kind == .directory {
                try validateSourceDirectory(entry)
                let directory = try SecureDirectory(root: destination, subdirectory: entry.relativePath)
                try directory.validate()
                try validateSourceDirectory(entry)
                return FileCopyResult(entryID: entry.id, status: .directoryCreated)
            }
            let components = entry.relativePath.split(separator: "/").map(String.init)
            let name = components.last!
            let directory = try SecureDirectory(root: destination, subdirectory: components.dropLast().joined(separator: "/"))
            try directory.validate()
            let source = open(entry.sourceURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard source >= 0 else { throw posixFailure() }
            defer { close(source) }
            try validateSource(source, entry)
            var existing = stat()
            let exists = fstatat(directory.fd, name, &existing, AT_SYMLINK_NOFOLLOW) == 0
            if !exists && errno != ENOENT { throw posixFailure() }
            if exists {
                guard existing.st_mode & S_IFMT == S_IFREG else {
                    return FileCopyResult(entryID: entry.id, status: .conflict, message: "目标同名对象不是普通文件")
                }
                do {
                    let sourceHash = try digest(fd: source, entry: entry, phase: .checkingExisting, control: control, onProgress: onProgress)
                    let dest = try io.openReadback(parentFD: directory.fd, name: name)
                    defer { close(dest) }
                    let before = try fingerprint(dest)
                    let targetHash = try digest(fd: dest, entry: entry, phase: .verifying, control: control, onProgress: onProgress)
                    try validateSource(source, entry)
                    try directory.validate()
                    guard try fingerprint(dest) == before else { throw CopyProblem.invalid("目标文件在校验中改变") }
                    try validateNamedFile(parent: directory.fd, name: name, expected: before)
                    if sourceHash == targetHash && before.size == entry.size {
                        return FileCopyResult(entryID: entry.id, status: .existingVerified, digest: sourceHash)
                    }
                    return FileCopyResult(entryID: entry.id, status: .conflict, message: "同名文件内容不同，未覆盖")
                } catch let interruption as Interrupted { throw interruption }
                catch { return FileCopyResult(entryID: entry.id, status: .conflict, message: error.localizedDescription) }
            }
            let tempName = ".copycard-\(entry.id.uuidString)-\(UUID().uuidString).partial"
            let out = openat(directory.fd, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw posixFailure() }
            temporary = tempName
            var outputOpen = true
            defer { if outputOpen { close(out) } }
            var hasher = StreamingHasher(algorithm: algorithm)
            var copied: Int64 = 0
            while true {
                try checkControl(control); try directory.validate()
                let bytes = try io.read(source, count: 1_048_576)
                if bytes.isEmpty { break }
                hasher.update(bytes)
                try io.write(out, data: bytes)
                copied += Int64(bytes.count)
                onProgress(CopyProgress(phase: .copying, relativePath: entry.relativePath, bytes: copied, total: entry.size))
            }
            guard copied == entry.size else { throw CopyProblem.invalid("来源大小在复制中改变") }
            try validateSource(source, entry)
            try io.synchronize(out)
            guard close(out) == 0 else { outputOpen = false; throw posixFailure() }
            outputOpen = false
            try checkControl(control)
            let readback = try io.openReadback(parentFD: directory.fd, name: tempName)
            defer { close(readback) }
            let before = try fingerprint(readback)
            let targetHash = try digest(fd: readback, entry: entry, phase: .verifying, control: control, onProgress: onProgress)
            guard hasher.finalize() == targetHash, before.size == entry.size,
                  try fingerprint(readback) == before else { throw CopyProblem.invalid("目标读回校验失败，保留临时文件") }
            try validateNamedFile(parent: directory.fd, name: tempName, expected: before)
            try validateSource(source, entry); try directory.validate(); try checkControl(control)
            try io.publish(parentFD: directory.fd, temporaryName: tempName, finalName: name)
            temporary = nil
            try directory.validate()
            try validateNamedFile(parent: directory.fd, name: name, expected: before)
            guard try fingerprint(readback) == before else { throw CopyProblem.invalid("发布后的文件发生变化，不能标记校验通过") }
            return FileCopyResult(entryID: entry.id, status: .copiedVerified, digest: targetHash)
        } catch let interruption as Interrupted {
            return FileCopyResult(entryID: entry.id, status: interruption.status, temporaryName: temporary)
        } catch {
            let status: FileCopyStatus = (error as? POSIXError)?.code == .EEXIST ? .conflict : .failed
            return FileCopyResult(entryID: entry.id, status: status, message: error.localizedDescription, temporaryName: temporary)
        }

        func digest(fd: Int32, entry: ManifestEntry, phase: TransferPhase, control: TransferControl,
                    onProgress: (CopyProgress) -> Void) throws -> String {
            var hasher = StreamingHasher(algorithm: algorithm); var count: Int64 = 0
            while true {
                try checkControl(control)
                let bytes = try io.read(fd, count: 1_048_576)
                if bytes.isEmpty { break }
                hasher.update(bytes); count += Int64(bytes.count)
                onProgress(CopyProgress(phase: phase, relativePath: entry.relativePath, bytes: count, total: entry.size))
            }
            return hasher.finalize()
        }
    }
    private struct Interrupted: Error { var status: FileCopyStatus }
    private func checkControl(_ control: TransferControl) throws {
        if let status = control.interruption { throw Interrupted(status: status) }
        if Task.isCancelled { throw Interrupted(status: .paused) }
    }
    private func fingerprint(_ fd: Int32) throws -> FileFingerprint {
        var info = stat(); guard fstat(fd, &info) == 0 else { throw posixFailure() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CopyProblem.invalid("不是普通文件") }
        return FileFingerprint.from(info)
    }
    private func validateSource(_ fd: Int32, _ entry: ManifestEntry) throws {
        guard try fingerprint(fd) == entry.fingerprint, try FileFingerprint.read(entry.sourceURL).1 == entry.fingerprint else {
            throw CopyProblem.invalid("来源文件在选择后发生变化，请重新选择")
        }
    }
    private func validateSourceDirectory(_ entry: ManifestEntry) throws {
        let (kind, value) = try FileFingerprint.read(entry.sourceURL)
        guard kind == .directory, value.device == entry.fingerprint.device, value.inode == entry.fingerprint.inode else {
            throw CopyProblem.invalid("来源目录已丢失或被替换，请重新选择")
        }
    }
    private func validateNamedFile(parent: Int32, name: String, expected: FileFingerprint) throws {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, FileFingerprint.from(info) == expected else {
            throw CopyProblem.invalid("目标文件被替换，停止发布")
        }
    }
}
