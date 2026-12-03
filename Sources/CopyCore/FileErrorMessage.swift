import Foundation
import Darwin

/// Turns Foundation/POSIX file errors into a short Chinese explanation the user can act on.
public enum FileErrorMessage {
    public static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case CocoaError.fileReadNoPermission.rawValue, CocoaError.fileWriteNoPermission.rawValue:
                return "没有访问这个位置的权限。请在系统设置中允许拷卡访问，或选择其他位置。"
            case CocoaError.fileReadNoSuchFile.rawValue, CocoaError.fileNoSuchFile.rawValue:
                return "这个位置不存在，可能已被移动、推出或删除。"
            case CocoaError.fileWriteFileExists.rawValue:
                return "已有同名文件或文件夹，请换一个名称。"
            case CocoaError.fileWriteOutOfSpace.rawValue:
                return "磁盘空间不足。"
            default: break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            if underlying.domain == NSPOSIXErrorDomain, let text = posix(underlying.code) { return text }
        }
        if ns.domain == NSPOSIXErrorDomain, let text = posix(ns.code) { return text }
        if let posixError = error as? POSIXError, let text = posix(Int(posixError.code.rawValue)) { return text }
        return error.localizedDescription
    }
    private static func posix(_ code: Int) -> String? {
        switch code {
        case Int(ENOENT): return "文件或文件夹不存在，可能已被移动、推出或删除。"
        case Int(EACCES), Int(EPERM): return "没有访问这个位置的权限。请在系统设置中允许拷卡访问，或选择其他位置。"
        case Int(ENOTDIR): return "这个位置不是文件夹。"
        case Int(ENOSPC): return "磁盘空间不足。"
        default: return nil
        }
    }
}
