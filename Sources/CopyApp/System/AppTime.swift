import Foundation

enum AppTime {
    static func minute(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"; return formatter.string(from: date)
    }
}
