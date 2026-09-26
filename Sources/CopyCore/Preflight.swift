import Foundation

public struct PreflightResult: Sendable {
    public var blockers: [String]
    public var conflicts: [String]
    public var requiredBytes: Int64
    public var projectedFree: Int64?
    public var canStart: Bool { blockers.isEmpty }
}
public struct Preflight {
    private let inspect: (URL) throws -> VolumeInfo
    public init(inspect: @escaping (URL) throws -> VolumeInfo = VolumeInspector().inspect) { self.inspect = inspect }
    public func check(manifest: CopyManifest, destination: URL, reservedBytes: Int64 = 0) throws -> PreflightResult {
        let volume = try inspect(destination)
        var blockers: [String] = []; var conflicts: [String] = []
        if volume.readOnly { blockers.append("目标磁盘只读") }
        if reservedBytes < 0 { blockers.append("队列空间预留无效") }
        for source in manifest.selections where PathSafety.contains(source.root, destination) {
            blockers.append("目标不能位于来源内部：\(source.root.lastPathComponent)")
        }
        let existing = try PathSafety.existingAncestor(destination)
        if !FileManager.default.isWritableFile(atPath: existing.path) { blockers.append("没有目标目录写入权限") }
        var names = Set<String>()
        for entry in manifest.entries {
            do { try PathSafety.validateRelative(entry.relativePath) }
            catch { blockers.append("无效路径：\(entry.relativePath)"); continue }
            var key = entry.relativePath.precomposedStringWithCanonicalMapping
            if !volume.caseSensitive { key = key.lowercased() }
            if !names.insert(key).inserted { blockers.append("所选文件的目标路径重名：\(entry.relativePath)") }
            if entry.kind == .unsupported { blockers.append("不支持的文件类型：\(entry.relativePath)") }
            if let maxSize = volume.maximumFileSize, entry.size > maxSize { blockers.append("超出目标文件系统单文件大小限制：\(entry.relativePath)") }
            let target = destination.appendingPathComponent(entry.relativePath)
            if PathSafety.contains(entry.sourceURL, target) { blockers.append("目标会覆盖来源：\(entry.relativePath)") }
            var current = destination
            for part in entry.relativePath.split(separator: "/") {
                current.appendPathComponent(String(part))
                if let info = try? FileFingerprint.read(current), info.0 == .unsupported {
                    blockers.append("目标含链接或特殊文件：\(entry.relativePath)"); break
                }
            }
            if let info = try? FileFingerprint.read(target), !(entry.kind == .directory && info.0 == .directory) {
                conflicts.append(entry.relativePath)
            }
        }
        let reserve = max(Int64(67_108_864), manifest.totalBytes / 100)
        let (base, overflow1) = manifest.totalBytes.addingReportingOverflow(max(0, reservedBytes))
        let (required, overflow2) = base.addingReportingOverflow(reserve)
        if overflow1 || overflow2 { blockers.append("所需容量超出可计算范围") }
        if let free = volume.immediateFree {
            if free < required { blockers.append("即时可用空间不足；可清理空间尚未释放") }
        } else { blockers.append("无法确定即时可用容量，请重新连接目标") }
        return PreflightResult(blockers: blockers, conflicts: conflicts, requiredBytes: required,
                               projectedFree: volume.immediateFree.map { $0 - base })
    }
}
