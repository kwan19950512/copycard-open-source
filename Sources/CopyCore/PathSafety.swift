import Foundation

public enum PathSafety {
    public static func validateRelative(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw CopyProblem.invalid("无效的相对路径：\(path)")
        }
    }
    public static func contains(_ parent: URL, _ child: URL) -> Bool {
        let a = parent.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let b = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return b.starts(with: a)
    }
    static func existingAncestor(_ url: URL) throws -> URL {
        var result = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: result.path) {
            let next = result.deletingLastPathComponent()
            guard next.path != result.path else { throw CopyProblem.invalid("找不到目标所在磁盘") }
            result = next
        }
        return result
    }
}
