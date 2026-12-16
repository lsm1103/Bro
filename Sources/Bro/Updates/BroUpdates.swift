import AppKit
import SwiftUI

struct BroUpdateSchedule {
    static let interval: TimeInterval = 6 * 60 * 60
    static let retry: TimeInterval = 15 * 60
    static let quiet: TimeInterval = 120

    static func due(last: Date?, now: Date = Date(), failed: Bool) -> Bool {
        guard let last else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 || elapsed >= (failed ? retry : interval)
    }

    static func shouldInstall(automatic: Bool, manual: Bool, blocked: Bool, inactive: TimeInterval) -> Bool {
        manual || (automatic && !blocked && inactive >= quiet)
    }
}

@MainActor
final class BroUpdates: ObservableObject {
    static let backgroundRestart = ProcessInfo.processInfo.environment["BRO_RESTART_BACKGROUND"] == "1"
    private enum Key {
        static let automatic = "bro.update.automatic"
        static let checked = "bro.update.checked"
        static let failed = "bro.update.failed"
        static let pending = "bro.update.pending"
    }

    let current = Bundle.main.bundleIdentifier == "com.tongzhuo.workspace"
        ? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版") : "开发版"
    @Published private(set) var automatic: Bool
    @Published private(set) var status = "尚未检查更新"
    @Published private(set) var checked: Date?
    @Published private(set) var busy = false
    @Published private(set) var latest = ""
    @Published private(set) var ready = false
    private let defaults: UserDefaults
    private weak var model: WorkspaceModel?
    private var timer: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var pending: BroUpdateManifest?
    private var userRequested = false
    private var blocked = ""
    private var lastInteraction = Date()
    private var editorUntil: ContinuousClock.Instant?
    private var monitor: Any?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
        checked = defaults.object(forKey: Key.checked) as? Date
        if !BroUpdateHandoff.installed { status = "开发和调试版本不会自动更新。" }
    }

    var supported: Bool {
        BroUpdateHandoff.installed && model?.isDemo == false && model?.rememberChoice == true && BroVersion(current) != nil
    }

    var info: [String: Any] {
        ["current": current, "latest": latest, "status": status, "automatic": automatic,
         "busy": busy, "supported": supported, "ready": ready, "checked": checked?.timeIntervalSince1970 ?? 0]
    }

    static func launchFailed() { _ = BroUpdateHandoff.acknowledge(false) }

    // 管理页只通知仍在编辑，既不发送输入内容也不要求收到关闭事件。
    func noteEditing(at now: ContinuousClock.Instant = .now) {
        editorUntil = now.advanced(by: .seconds(90))
    }

    func editorActive(at now: ContinuousClock.Instant = .now) -> Bool {
        editorUntil.map { now < $0 } ?? false
    }

    func start(model: WorkspaceModel) {
        self.model = model
        guard BroUpdateHandoff.installed else { return }
        _ = Self.backgroundRestart
        unsetenv("BRO_RESTART_BACKGROUND")
        let healthy = Self.healthy(model)
        let handoff = BroUpdateHandoff.acknowledge(healthy)
        guard timer == nil, model.rememberChoice else { return }
        readLastInstallation(handoff: handoff)
        if !healthy { status = "工作区或插件连接异常，已暂停安装更新。" }
        if let value = defaults.string(forKey: Key.pending), let expected = BroVersion(value),
           let installed = BroVersion(current), expected > installed, blocked != value {
            // 上次已校验出更新但用户在空闲安装前关机。重启后重新获取签名，不信任本机缓存。
            checked = nil
        }
        // 只记本应用最近一次交互的时间，不收集输入内容或全局键鼠事件。
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) {
            [weak self] event in
            self?.lastInteraction = Date()
            return event
        }
        timer = Task { [weak self] in
            while self != nil && !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func readLastInstallation(handoff: Bool) {
        struct Report: Decodable { let state, version: String }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Bro/Updates/last.json")
        guard file.resolvingSymlinksInPath().path == file.path,
              let length = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, length < 1024,
              let data = try? Data(contentsOf: file), let report = try? JSONDecoder().decode(Report.self, from: data),
              BroVersion(report.version) != nil else { return }
        if report.state == "applying" && !handoff {
            // 上次可能在市场切换或客户端启动时断电。不能把旧事务误报为已完成，也不重放其中的路径。
            blocked = report.version
            status = "上次更新未确认完成。请核对 Codex 插件，必要时重装同版安装包。"
        } else if report.version == current {
            status = "已更新到 \(current)。"
        } else if ["reverted", "plugin"].contains(report.state) {
            blocked = report.version
            status = report.state == "plugin" ? "已保留原客户端，请检查 Codex 插件状态。" : "已恢复原版本，\(blocked) 可手动重试。"
        }
    }

    private func tick() {
        guard supported, !busy else { return }
        if automatic && BroUpdateSchedule.due(last: checked, failed: defaults.bool(forKey: Key.failed)) {
            checkNow()
        } else if let pending, allowed(pending) {
            install(pending)
        }
    }

    /// 只从已验证的管理页分发。没有任何可传入的更新地址、命令或目标路径。
    func manage(_ fields: [String: String]) throws {
        guard supported else { throw BroUpdateFailure.unsupported }
        if fields["kind"] == "automatic", fields.count == 2, let value = fields["enabled"], let enabled = Bool(value) {
            setAutomatic(enabled)
        } else if fields == ["kind": "check"] {
            checkNow()
        } else if fields == ["kind": "install"], ready {
            installNow()
        } else { throw BroError.message("请刷新页面后选择可用的更新操作。") }
    }

    func setAutomatic(_ enabled: Bool) {
        guard supported, automatic != enabled else { return }
        defaults.set(enabled, forKey: Key.automatic)
        automatic = enabled
        if !enabled {
            userRequested = false
            operation?.cancel()
            status = "自动更新已关闭，可以手动检查并安装。"
        } else {
            status = "自动更新已开启，布洛会在空闲时安装。"
            tick()
        }
    }

    func checkNow() {
        guard supported, !busy, let currentVersion = BroVersion(current) else { return }
        busy = true
        ready = false
        pending = nil
        userRequested = false
        status = "正在检查更新…"
        operation = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false; self.operation = nil }
            do {
                let manifest = try await BroUpdateSource.check()
                guard !Task.isCancelled, self.supported else { return }
                self.noteAttempt(failed: false)
                self.latest = manifest.version.description
                self.defaults.set(self.latest, forKey: Key.pending)
                if manifest.version > currentVersion {
                    self.pending = manifest
                    self.ready = true
                    if self.blocked == self.latest {
                        self.status = "上一次更新未成功，可手动重试 \(self.latest)。"
                    } else {
                        self.status = self.automatic ? "发现 \(self.latest)，将在空闲时安装。" : "发现新版本 \(self.latest)。"
                    }
                } else {
                    self.status = manifest.version == currentVersion ? "已是最新版本。" : "本机版本较新，无需更新。"
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.noteAttempt(failed: true)
                self.status = (error as? BroUpdateFailure ?? .network).localizedDescription
            }
        }
    }

    private func noteAttempt(failed: Bool) {
        let time = Date()
        checked = time
        defaults.set(time, forKey: Key.checked)
        defaults.set(failed, forKey: Key.failed)
    }

    func installNow() {
        guard supported, !busy, let pending else { return }
        userRequested = true
        if allowed(pending) { install(pending) }
        else { status = "正在等待咨询和编辑完成，稍后自动继续。" }
    }

    private func allowed(_ manifest: BroUpdateManifest) -> Bool {
        guard supported, let model, userRequested || !editorActive(),
              BroUpdateSchedule.shouldInstall(automatic: automatic, manual: userRequested,
                                               blocked: blocked == manifest.version.description,
                                               inactive: Date().timeIntervalSince(lastInteraction)),
              Self.idle(model), NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.attachedSheet != nil || ($0.isVisible && $0.isSheet) }) else { return false }
        for window in NSApp.windows where window.isVisible || window.isMiniaturized {
            if let text = window.firstResponder as? NSTextView,
               text.hasMarkedText() || (text.isFieldEditor && !text.string.isEmpty) { return false }
        }
        return true
    }

    private static func healthy(_ model: WorkspaceModel) -> Bool {
        model.codexConnectionIssue == nil && !model.team.storageFailed && model.bro.issue.isEmpty &&
            !model.bro.migrating && model.team.desk.issue == nil
    }

    static func idle(_ model: WorkspaceModel) -> Bool {
        let team = model.team
        return healthy(model) && !model.isDemo && model.tasks.isEmpty && model.codexJobs.isEmpty && !model.bro.busy &&
            model.errorMessage == nil && !model.codexManagementRequested &&
            model.panel == nil && model.memberEditor == nil && !model.searchVisible &&
            !team.busy && team.waiting.isEmpty && team.pending.isEmpty &&
            team.invite.isEmpty && team.joinCode.isEmpty && team.hub?.hasActiveRoutes != true &&
            !team.desk.inbox.contains(where: { $0.finishedAt == nil })
    }

    private func install(_ update: BroUpdateManifest) {
        guard let currentVersion = BroVersion(current), update.version > currentVersion else { return }
        busy = true
        status = "正在下载并验证 \(update.version)…"
        operation = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false; self.operation = nil }
            do {
                let archive = try await BroUpdateSource.download(update)
                try Task.checkCancellation()
                guard self.allowed(update) else {
                    self.status = "等待布洛空闲后继续更新。"
                    return
                }
                self.status = "正在验证客户端和 Codex 插件…"
                let worker = try await Task.detached(priority: .utility) {
                    try BroUpdateHandoff.prepare(archive, manifest: update, current: currentVersion)
                }.value
                guard !Task.isCancelled, self.allowed(update) else {
                    worker.cancel()
                    if !Task.isCancelled { self.status = "等待布洛空闲后继续更新。" }
                    return
                }
                try worker.commit(background: !NSApp.isActive)
                self.userRequested = false
                self.pending = nil
                self.ready = false
                self.status = "正在更新布洛…"
                NSApp.terminate(nil)
            } catch {
                guard !Task.isCancelled else { return }
                if case BroUpdateFailure.network = error {
                    self.noteAttempt(failed: true)
                    self.pending = nil
                    self.ready = false
                } else {
                    self.blocked = update.version.description
                }
                self.userRequested = false
                self.status = (error as? BroUpdateFailure ?? .staging).localizedDescription
            }
        }
    }
}

struct BroUpdateSettings: View {
    @ObservedObject var updates: BroUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("布洛 \(updates.current)").font(.body.weight(.medium))
                Spacer()
                Button("检查更新") { updates.checkNow() }.disabled(!updates.supported || updates.busy)
                if updates.ready {
                    Button("立即安装") { updates.installNow() }.buttonStyle(.borderedProminent)
                        .disabled(!updates.supported || updates.busy)
                }
            }
            Toggle("空闲时自动更新", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                .toggleStyle(.switch).disabled(!updates.supported)
            Text(updates.status).font(.callout).foregroundStyle(.secondary)
            if updates.supported {
                Text("运行时每 6 小时检查一次 GitHub，更新会短暂重启布洛。已启用的 Codex 插件会同步更新。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
