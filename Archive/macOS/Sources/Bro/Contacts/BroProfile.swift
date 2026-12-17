import Foundation
import Darwin

/// 联系人看见的称呼与个人问题可问的资料分开。即使已经绑定，也没有任何默认开放的个人字段。
enum BroField: String, Codable, CaseIterable, Identifiable {
    case identity, job, skills, status, time, device, knowledge
    var id: String { rawValue }
    var live: Bool { self == .time || self == .device }

    var title: String {
        switch self {
        case .identity: return "个人介绍"
        case .job: return "职位和职责"
        case .skills: return "专业能力"
        case .status: return "工作状态"
        case .time: return "当地时间"
        case .device: return "设备概况"
        case .knowledge: return "个人知识"
        }
    }

    var detail: String {
        switch self {
        case .identity: return "希望联系人怎样称呼你，你愿意介绍的个人背景。"
        case .job: return "你的职位、职责和工作方向。"
        case .skills: return "擅长的工作、技术和能提供的帮助。"
        case .status: return "本人填写的状态或方便联系的时间，不监控电脑活动。"
        case .time: return "只提供当前时间和时差，不显示城市。"
        case .device: return "只提供芯片、内存和系统版本，不含主机名、序列号或网络地址。"
        case .knowledge: return "只会使用你填在这里的文字，不会读取其他笔记或聊天。"
        }
    }

    func currentValue(at date: Date = .now) -> String {
        switch self {
        case .time:
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_CN")
            fmt.timeZone = .autoupdatingCurrent
            fmt.dateFormat = "yyyy年M月d日 HH:mm 'UTC'xxx"
            return fmt.string(from: date)
        case .device:
            var len = 0
            var cpu = "Mac"
            if sysctlbyname("machdep.cpu.brand_string", nil, &len, nil, 0) == 0, (1...128).contains(len) {
                var bytes = [CChar](repeating: 0, count: len)
                if sysctlbyname("machdep.cpu.brand_string", &bytes, &len, nil, 0) == 0, bytes.last == 0 {
                    cpu = String(cString: bytes).singleLine
                }
            }
            let info = ProcessInfo.processInfo
            let os = info.operatingSystemVersion
            return "\(cpu) · \(info.physicalMemory >> 30) GB 内存 · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        default: return ""
        }
    }
}

struct BroPersonalGrant: Codable, Equatable {
    var value = ""
    var audience = "none"
    // 联系人编号只用于显示。校验绑定轮次可以避免重新绑定后恢复昔日的定向授权。
    var recipients: [String: String] = [:]
}

struct BroProject: Identifiable, Equatable {
    var id: String
    var name: String
    var ownerID: String
    var revision: String
    var members: [PeerPerson]
    var policy: ProjectPolicy
    var autoConsult: Bool
    var mine: Bool
    var authority: String
    func includes(_ id: String) -> Bool { members.contains { $0.id == id } }
}

struct BroProjectLink: Codable, Equatable {
    var name: String
    var owner: String
    var authority: String
    var memberships: [String: String]
    var policy: ProjectPolicy
    var autoConsult = false
}

struct BroPreferences: Codable, Equatable {
    static let storageKey = "bro.directory.v8"
    var owner = ""
    var paused = false
    var running = true
    var grants: [String: BroPersonalGrant] = [:]
    var links: [String: BroProjectLink] = [:]
    var memories: [String:CodexMemory]?
    var imported = Set<String>()
    var migratedContacts = Set<String>()
    var importedOwner: String?
    var migrationDone = false
}
