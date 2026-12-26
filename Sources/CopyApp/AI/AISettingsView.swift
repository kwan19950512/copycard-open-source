import SwiftUI
import CopyCore

struct AISettingsView: View {
    @StateObject private var model = AISettingsModel(store: KeychainStore())
    @AppStorage("hashAlgorithm") private var algorithm = HashAlgorithm.xxh64.rawValue
    @AppStorage("notificationSound") private var sound = false
    @AppStorage("concurrencyLimit") private var limit = 2
    @AppStorage("allowSharedDevice") private var sharedDevice = false
    @AppStorage("showRecentLocations") private var showRecentLocations = false
    @AppStorage("appSkin") private var appSkin = AppSkin.navy.rawValue
    @AppStorage("autoResumeInterrupted") private var autoResume = true
    @State private var showAdvanced = false
    var body: some View {
        TabView {
            copySettings
                .tabItem { Label("拷贝与校验", systemImage: "checkmark.shield") }
            interfaceSettings
                .tabItem { Label("界面", systemImage: "textformat") }
            aiSettings
                .tabItem { Label("智能整理", systemImage: "sparkles") }
        }
        .frame(width: 560, height: 330)
    }

    private var copySettings: some View {
        Form {
            Picker("校验算法", selection: $algorithm) {
                Text("XXH64BE（默认，推荐）").tag(HashAlgorithm.xxh64.rawValue)
                Text("MD5（兼容旧流程，较慢）").tag(HashAlgorithm.md5.rawValue)
            }
            Text("每次复制都会完整读回并比对；算法只影响新任务。哈希用于发现复制错误，不能替代防篡改签名。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("完成或出错时播放提示音", isOn: $sound)
            Toggle("重新打开时自动恢复被中断的任务", isOn: $autoResume)
            Text("仅恢复上次退出时仍在工作的任务，并先核对磁盘身份与空间；手动暂停的任务不会自动继续。")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("高级", isExpanded: $showAdvanced) {
                Stepper("最多同时执行 \(min(2, max(1, limit))) 项任务", value: $limit, in: 1...2)
                Toggle("允许同一物理设备同时执行多项任务", isOn: $sharedDevice)
                Text("默认关闭：对同一设备并发读写会明显降速，并在同一目标盘上增加排队压力。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: limit) { _, _ in applyConcurrency() }
        .onChange(of: sharedDevice) { _, _ in applyConcurrency() }
    }

    private var interfaceSettings: some View {
        Form {
            Picker("界面皮肤", selection: $appSkin) {
                ForEach(AppSkin.allCases) { skin in Text(skin.title).tag(skin.rawValue) }
            }.pickerStyle(.segmented)
            Text((AppSkin.named(appSkin).subtitle) + "。切换立即生效，不影响正在进行的任务；主窗口「更多」菜单里也可以切。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("在侧栏显示「最近位置」", isOn: $showRecentLocations)
            Text("默认关闭，减少侧栏干扰。关闭后仍会记录最近位置，重新开启即可看到；不会删除已有记录。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var aiSettings: some View {
        Form {
            Text("可选功能。用它按目录元数据给素材分组；只在确认后发送文件名与目录结构，不上传视频、图片或音频内容。")
                .font(.caption).foregroundStyle(.secondary)
            TextField("HTTPS 完整地址（含 /chat/completions）", text: $model.endpoint)
            TextField("模型名称", text: $model.model)
            SecureField("API 密钥（留空保留该地址已保存的密钥）", text: $model.key)
            Text("兼容 OpenAI Chat Completions 协议。更换 API 地址不会自动把旧地址的密钥带过去；费用由你的 API 账户承担。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("保存 AI 设置") { do { try model.save() } catch { model.message = error.localizedDescription } }
                if let message = model.message { Text(message).font(.caption).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
    }

    private func applyConcurrency() { AppModel.shared.perform { await $0.configureConcurrency(limit: limit, allowSharedDevice: sharedDevice) } }
}
