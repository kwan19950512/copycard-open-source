import Foundation
import UserNotifications
import CopyCore

@MainActor final class NotificationService {
    private var notifiedBatches = Set<UUID>()
    private var notifiedProblems = Set<UUID>()
    func requestPermission() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
    func update(_ jobs: [TransferJob]) {
        for job in jobs where job.state == .needsAttention && !notifiedProblems.contains(job.id) {
            notifiedProblems.insert(job.id)
            send(title: "拷卡需要处理", message: job.message ?? "有 \(job.problemCount) 个文件未完成，请查看任务详情")
        }
        for batch in Set(jobs.compactMap(\.batchID)) where !notifiedBatches.contains(batch) {
            let group = jobs.filter { $0.batchID == batch }
            if !group.isEmpty && group.allSatisfy({ [.completed, .needsAttention, .cancelled].contains($0.state) }) {
                notifiedBatches.insert(batch)
                let excluded = group.reduce(0) { $0 + $1.excludedCount }
                send(title: "本批拷贝已结束", message: "\(group.filter { $0.state == .completed }.count) 项任务的复制范围校验通过，\(group.filter { $0.state == .needsAttention }.count) 项待处理" + (excluded > 0 ? "；另有 \(excluded) 个对象明确排除，未复制、未校验" : ""))
            }
        }
    }
    private func send(title: String, message: String) {
        let content = UNMutableNotificationContent(); content.title = title; content.body = message
        if UserDefaults.standard.bool(forKey: "notificationSound") { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
