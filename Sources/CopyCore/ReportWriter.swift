import Foundation
import Darwin

public struct ReportLocations: Sendable {
    public var summary: URL
    public var details: URL
    public var mhl: URL
    public var all: [URL] { [summary, details, mhl] }
}
public struct ReportWriter {
    public init() {}
    public func write(job: TransferJob, directory: URL) throws -> ReportLocations {
        let reportFolder = try SecureDirectory(root: directory, subdirectory: "拷贝校验报告")
        let mhlFolder = try SecureDirectory(root: directory)
        let prefix = "CopyCard-" + job.id.uuidString + "-" + UUID().uuidString
        let summaryName = prefix + ".txt"; let detailName = prefix + ".json"; let mhlName = prefix + ".mhl"
        let rows = job.manifest.entries.map { entry in
            ReportRow(path: entry.relativePath, size: entry.size, kind: entry.kind.rawValue,
                      status: job.results[entry.id]?.status.rawValue ?? "pending",
                      digest: job.results[entry.id]?.digest, error: job.results[entry.id]?.message)
        } + (job.excludedEntries ?? []).map { entry in
            ReportRow(path: entry.relativePath, size: entry.fingerprint.size, kind: entry.kind.rawValue,
                      status: "excludedUnverified", digest: nil,
                      error: "用户明确排除，未复制、未校验：" + (entry.unsupportedReason ?? "不支持的文件对象"))
        }
        let details = ReportDocument(jobID: job.id, createdAt: Date(), algorithm: job.algorithm,
                                     state: job.state, files: rows)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        let heading = job.state == .completed ? job.completionLabel : "本次任务尚未全部完成，请检查下列结果"
        let text = """
        拷卡校验报告
        \(heading)
        任务：\(job.id)
        算法：\(job.algorithm == .xxh64 ? "XXH64BE" : "MD5")
        已校验文件：\(job.successfulFiles) / \(job.manifest.fileCount)
        明确排除：\(job.excludedCount) 项（未复制、未校验；不计入 MHL 校验通过清单）
        校验只证明本次复制内容一致，不证明来源视频能够播放。
        MHL 清单位于目标根目录：\(mhlName)

        """ + rows.map { "\($0.status)\t\($0.path)\t\($0.size) bytes\t\($0.digest ?? "—")\t\($0.error ?? "")" }.joined(separator: "\n") + "\n"
        try writeExclusive(try MHLWriter.document(job: job), name: mhlName, directory: mhlFolder)
        try writeExclusive(try encoder.encode(details), name: detailName, directory: reportFolder)
        try writeExclusive(Data(text.utf8), name: summaryName, directory: reportFolder)
        return ReportLocations(summary: directory.appendingPathComponent("拷贝校验报告/" + summaryName),
                               details: directory.appendingPathComponent("拷贝校验报告/" + detailName),
                               mhl: directory.appendingPathComponent(mhlName))
    }
    private func writeExclusive(_ data: Data, name: String, directory: SecureDirectory) throws {
        try directory.validate()
        let fd = openat(directory.fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixFailure() }
        defer { close(fd) }
        let io = SystemFileIO(); try io.write(fd, data: data); try io.synchronize(fd)
        try directory.validate()
    }
}

private struct ReportRow: Codable { var path: String; var size: Int64; var kind: String; var status: String; var digest: String?; var error: String? }
private struct ReportDocument: Codable { var jobID: UUID; var createdAt: Date; var algorithm: HashAlgorithm; var state: JobState; var files: [ReportRow] }
