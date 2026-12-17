import AppKit
import SwiftUI
import BroACP
import BroStorage

enum Panel: Identifiable {
    case settings, archived, agent(AgentProfile), person, grant, record(String), note(KnowledgeDocument)

    var id: String {
        switch self {
        case .settings: "settings"
        case .archived: "archived"
        case .agent(let v): "agent." + v.id
        case .person: "person"
        case .grant: "grant"
        case .record(let v): "audit." + v
        case .note(let v): "knowledge." + v.id
        }
    }
}

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var page: Page = .chat {
        didSet {
            if page != .chat { workspaceSection = page }
            if page == .knowledge { refreshNotes() }
        }
    }
    private(set) var workspaceSection: Page = .agents
    @Published var inspectorVisible = false
    @Published private(set) var inspectedTurnID: String?
    @Published private(set) var inspectedMessageID: String?
    @Published var sidebarVisible = true
    @Published var searchVisible = false
    @Published var panel: Panel?
    @Published var errorMessage: String?
    @Published var isDemo: Bool
    @Published var codexEnabled = false
    @Published var setupHost: ACPProvider?
    var codexManagementRequested = false
    var codexControlID = UUID().uuidString
    var managedByCodex: Bool { !isDemo && codexEnabled && prefs.codexManagement == true }
    @Published var codexConnectionIssue: String?
    var codexJobs = Set<String>()
    @Published var projects: [String] = []
    @Published var people: [Person] = []
    @Published var agents: [AgentProfile] = []
    @Published var histories: [String: [ChatMessage]] = [:]
    @Published var savedSessions: [ChatSession] = []
    @Published var prefs: Preferences
    @Published var grants: [Grant] = []
    @Published var records: [ReadRecord] = []
    @Published var documents: [KnowledgeDocument] = []
    @Published var tasks: [String: Task<Void, Never>] = [:]
    @Published var statuses: [String: String] = [:]
    @Published var notification: String?
    private var notificationTask: Task<Void, Never>?
    var store: LocalStore
    let team = TeamCoordinator()
    let bro = BroDirectory()
    let updates = BroUpdates()
    let usesBro: Bool
    let loopbackPeers: Bool
    @Published var memberProject: String?
    @Published var memberEditor: MemberEditorRequest?
    let root: URL
    let rememberChoice: Bool
    var runGrants: [String: Set<String>] = [:]
    var transport: (String, ACPConfiguration) -> AsyncThrowingStream<ACPEvent, Error> = {
        ACPClient.stream(prompt: $0, configuration: $1, timeout: $1.restrictedTeamTurn == true ? 48 : 180)
    }

    init(root: URL, demo: Bool, rememberChoice: Bool = false, initialProvider: ACPProvider? = nil,
         usesBro: Bool = false, loopbackPeers: Bool = false) throws {
        self.usesBro = usesBro
        self.loopbackPeers = loopbackPeers
        self.root = root
        self.rememberChoice = rememberChoice
        let store = try LocalStore(directory: root.appendingPathComponent(demo ? "Examples" : "Workspace", isDirectory: true))
        self.store = store
        self.isDemo = demo
        self.codexEnabled = demo
        self.prefs = try FirstRun.prepare(store, demo: demo, initialProvider: initialProvider)
        try loadData(from: store, settings: prefs)
        self.codexEnabled = demo || prefs.codexManagement == true
        team.bind(self)
        if usesBro { bro.bind(self, loopback: loopbackPeers) }
    }

    private func loadData(from db: LocalStore, settings: Preferences) throws {
        let persons = try db.all(Person.self, from: .members)
        let roles = try db.all(AgentProfile.self, from: .agents)
        let projectNames = try db.all(ProjectRecord.self, from: .projects).map(\.name)
        let sessions = try db.all(ChatSession.self, from: .sessions)
        var lines = try db.all(ChatMessage.self, from: .messages)
        let grants = try db.all(Grant.self, from: .grants)
        var audits = try db.all(ReadRecord.self, from: .audits)
        guard roles.contains(where: { $0.id == settings.primaryID && $0.enabled && $0.isMine }),
              (sessions + settings.editors).contains(where: { $0.id == settings.currentID && !$0.archived }) else {
            throw BroError.message("无法找到工作区的主 Agent 或当前会话。已保留原有数据。")
        }
        // 上次退出时尚未完成的内容保留在原位置，不会在打开应用时自动重发。
        try db.transaction {
            for i in lines.indices where lines[i].isStreaming {
                lines[i].isStreaming = false
                lines[i].interrupted = true
                lines[i].text += "\n（上次回复已中断）"
                try db.put(lines[i], in: .messages, id: lines[i].id, sessionID: lines[i].sessionID)
            }
            for i in audits.indices where audits[i].finishedAt == nil {
                audits[i].finishedAt = Date()
                audits[i].outcome = "已中断"
                try db.put(audits[i], in: .audits, id: audits[i].id, sessionID: audits[i].sessionID)
            }
        }
        let notes = try db.documents()
        self.store = db
        self.prefs = settings
        self.agents = roles
        self.people = persons
        self.projects = projectNames
        self.savedSessions = sessions
        self.histories = Dictionary(grouping: lines, by: \.sessionID)
        self.grants = grants
        self.records = audits.sorted { $0.createdAt > $1.createdAt }
        self.documents = notes
    }

    var allSessions: [ChatSession] { savedSessions + prefs.editors.filter { !$0.blankEditor } }
    var sessions: [ChatSession] {
        allSessions.filter { !$0.archived && !isPlaceholder($0) }.sorted { $0.updatedAt > $1.updatedAt }
    }
    // 旧版已写入的空行只隐藏，用户主动选择清理时才从数据库移除。
    func isPlaceholder(_ s: ChatSession) -> Bool {
        s.blankEditor && histories[s.id, default: []].isEmpty && tasks[s.id] == nil &&
            !records.contains(where: { $0.sessionID == s.id })
    }
    var emptySessions: [ChatSession] { savedSessions.filter(isPlaceholder) }
    var session: ChatSession {
        prefs.editors.first { $0.id == prefs.currentID } ?? savedSessions.first { $0.id == prefs.currentID }
            ?? ChatSession(id: prefs.currentID, project: projects.first ?? "", participantIDs: [prefs.primaryID])
    }
    var messages: [ChatMessage] { histories[prefs.currentID] ?? [] }
    var availableAgents: [AgentProfile] {
        if bro.enabled { return [primary] + bro.roles(in: session.project).filter(\.enabled) }
        return agents.filter(\.enabled) + team.directoryProfiles(for: session.project).filter(\.enabled)
    }
    var primary: AgentProfile { agent(prefs.primaryID) ?? .create(for: FirstRun.owner, provider: .codex, role: "工作助手") }
    var participants: [AgentProfile] { session.participantIDs.compactMap { agent($0) } }
    var targets: [AgentProfile] {
        var seen = Set<String>()
        return session.targetIDs.compactMap { agent($0) }.filter {
            $0.enabled && (!bro.enabled || $0.isRemote || $0.id == prefs.primaryID) && seen.insert($0.id).inserted
        }
    }
    var status: String { statuses[prefs.currentID] ?? "" }
    var isRunning: Bool { tasks[prefs.currentID] != nil }
    var inspectedTurn: String? { inspectedTurnID ?? messages.last?.turnID }
    var turnMessages: [ChatMessage] {
        guard let turn = inspectedTurn else { return [] }
        return messages.filter { $0.turnID == turn }
    }
    var turnRecords: [ReadRecord] {
        guard let turn = inspectedTurn else { return [] }
        return records.filter { $0.sessionID == prefs.currentID && $0.turnID == turn }.reversed()
    }

    func openWorkspace() { page = workspaceSection }

    func pluginAllowed(_ host: ACPProvider) -> Bool {
        if host == .codex { return codexEnabled }
        return isDemo || prefs.otherPlugins?.contains(host) == true
    }

    private func cancelPluginJobs(_ host: ACPProvider) {
        for sid in codexJobs where (sessions.first { $0.id == sid }?.pluginHost ?? .codex) == host {
            tasks[sid]?.cancel()
        }
    }

    func rememberPlugin(_ host: ACPProvider, enabled: Bool) throws {
        guard !isDemo else { throw BroError.message("请先切换到个人工作区。") }
        if host == .codex { return try rememberCodex(enabled) }
        var next = prefs
        var plugins = next.otherPlugins ?? []
        if enabled { plugins.insert(host) } else { plugins.remove(host) }
        next.otherPlugins = plugins
        try store.put(next, in: .settings, id: FirstRun.settingsID)
        prefs = next
        if !enabled { cancelPluginJobs(host) }
    }

    func allowCodex(_ enabled: Bool) {
        if !enabled && !isDemo && prefs.codexManagement == true {
            guard perform({ try rememberCodex(false) }) else { return }
        }
        codexControlID = UUID().uuidString
        codexEnabled = enabled
        if !enabled {
            cancelPluginJobs(.codex)
        }
    }

    /// 由原生确认框或本机设置调用。模型工具不得自行把一次访问升级为管理权限。
    func rememberCodex(_ enabled: Bool) throws {
        guard !isDemo else { throw BroError.message("请先切换到个人工作区。") }
        if enabled, !usesBro, team.local != nil, team.local?.projectPolicy == nil {
            try team.setPolicy(ProjectPolicy())
        }
        var next = prefs
        next.codexManagement = enabled
        try store.put(next, in: .settings, id: FirstRun.settingsID)
        prefs = next
        codexControlID = UUID().uuidString
        codexEnabled = enabled
        if !enabled {
            cancelPluginJobs(.codex)
        }
    }

    func inspect(_ message: ChatMessage? = nil) {
        if let message, !messages.contains(where: { $0.id == message.id && $0.turnID == message.turnID }) { return }
        inspectedTurnID = message?.turnID
        inspectedMessageID = message?.kind == .user ? nil : message?.id
        inspectorVisible = true
    }

    func resetInspection() {
        inspectedTurnID = nil
        inspectedMessageID = nil
    }

    func toggleInspector() {
        if inspectorVisible { inspectorVisible = false }
        else { inspect() }
    }
    var grantSummary: String {
        let count = grants.filter { $0.active && $0.project == session.project }.count
        return count > 0 ? "三级共享 · \(count) 段已授权" : "未授权额外资料"
    }
    var canSend: Bool {
        guard projects.contains(session.project) || (bro.enabled && session.project.isEmpty),
              !draft.trimmed.isEmpty, !isRunning else { return false }
        switch mode {
        case .auto, .solo: return true
        case .direct: return targets.count == 1
        case .discuss: return targets.count >= 2
        }
    }

    func agent(_ id: String?, project: String? = nil) -> AgentProfile? {
        guard let id else { return nil }
        if bro.enabled && id.hasPrefix("lan.") { return bro.role(id, in: project ?? session.project) }
        if id.hasPrefix("lan.") { return team.directoryProfiles(for: project ?? session.project).first { $0.id == id } }
        return agents.first { $0.id == id }
    }

    var draft: String {
        get { session.draft }
        set {
            guard session.draft != newValue else { return }
            updateSession(session.id) { $0.draft = newValue }
        }
    }

    var mode: ChatMode {
        get { session.mode }
        set {
            updateSession(session.id) {
                $0.mode = newValue
                if [.auto, .solo].contains(newValue) { $0.targetIDs = [] }
                if newValue == .direct { $0.targetIDs = Array($0.targetIDs.prefix(1)) }
            }
        }
    }

    func toggleTarget(_ id: String) {
        guard agent(id)?.enabled == true else { return }
        updateSession(session.id) { s in
            let removing = s.targetIDs.contains(id)
            if removing { s.targetIDs.removeAll { $0 == id } }
            else { s.targetIDs.append(id); s.excludedIDs.removeAll { $0 == id } }
            if s.targetIDs.isEmpty { s.mode = .auto }
            else if s.targetIDs.count == 1 {
                if s.mode != .discuss || removing { s.mode = .direct }
            } else { s.mode = .discuss }
        }
    }

    func removeParticipant(_ id: String) {
        guard id != primary.id else { return }
        if let active = tasks[session.id] {
            active.cancel()
            announce("已停止本轮协作，避免再次发给移出的角色")
        }
        updateSession(session.id) {
            $0.participantIDs.removeAll { $0 == id }
            $0.targetIDs.removeAll { $0 == id }
            if !$0.excludedIDs.contains(id) { $0.excludedIDs.append(id) }
            if $0.mode == .discuss && $0.targetIDs.count == 1 { $0.mode = .direct }
            if $0.targetIDs.isEmpty && $0.mode != .solo { $0.mode = .auto }
        }
    }

    @discardableResult
    func perform(_ body: () throws -> Void) -> Bool {
        do { try body(); return true }
        catch { errorMessage = error.localizedDescription; return false }
    }

    func announce(_ message: String) {
        notificationTask?.cancel()
        notification = message
        notificationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.3))
            guard !Task.isCancelled else { return }
            self?.notification = nil
        }
    }

    func replaceSession(_ updated: ChatSession) {
        if let i = savedSessions.firstIndex(where: { $0.id == updated.id }) { savedSessions[i] = updated }
        else { savedSessions.append(updated) }
    }

    func updateSession(_ id: String, change: (inout ChatSession) -> Void) {
        if let i = prefs.editors.firstIndex(where: { $0.id == id }) {
            var next = prefs
            var items = next.editors
            change(&items[i])
            next.drafts = items
            if perform({ try store.put(next, in: .settings, id: FirstRun.settingsID) }) { prefs = next }
        } else if var s = savedSessions.first(where: { $0.id == id }) {
            change(&s)
            if perform({ try store.put(s, in: .sessions, id: id) }) { replaceSession(s) }
        }
    }

    @discardableResult
    private func activate(_ s: ChatSession, archiving previous: ChatSession? = nil) -> Bool {
        let saved = savedSessions.contains { $0.id == s.id }
        let wasSaved = previous.map { old in savedSessions.contains { $0.id == old.id } } ?? false
        var settings = prefs
        if let previous, !wasSaved, let index = settings.editors.firstIndex(where: { $0.id == previous.id }) {
            settings.drafts?[index] = previous
        }
        settings.select(s, saved: saved)
        guard perform({
            try store.transaction {
                if let previous, wasSaved { try store.put(previous, in: .sessions, id: previous.id) }
                if !s.project.isEmpty && !projects.contains(s.project) {
                    try store.put(ProjectRecord(name: s.project), in: .projects, id: s.project)
                }
                if saved { try store.put(s, in: .sessions, id: s.id) }
                try store.put(settings, in: .settings, id: FirstRun.settingsID)
            }
        }) else { return false }
        if let previous, wasSaved { replaceSession(previous) }
        if !s.project.isEmpty && !projects.contains(s.project) { projects.append(s.project) }
        if saved { replaceSession(s) }
        if s.id != prefs.currentID || s.project != session.project { resetInspection() }
        if s.project != session.project { memberProject = nil }
        prefs = settings
        panel = nil
        searchVisible = false
        page = .chat
        return true
    }

    func newSession(project: String? = nil) {
        let name = project?.trimmed ?? session.project
        guard !name.isEmpty || projects.isEmpty || bro.enabled else { return }
        if session.project == name && isPlaceholder(session) {
            memberProject = nil
            if session.mode != .auto || !session.targetIDs.isEmpty { mode = .auto }
            page = .chat
            searchVisible = false
            panel = nil
            return
        }
        activate(ChatSession(project: name, participantIDs: [primary.id]))
    }

    func startChat(with personID: String, project: String? = nil) {
        let name = project ?? ""
        guard bro.enabled, name.isEmpty || projects.contains(name),
              let role = bro.roles(in: name).first(where: { $0.personID == "lan." + personID && $0.enabled }) else {
            errorMessage = "对方已离线或不在这个项目中。"
            return
        }
        newSession(project: name)
        guard session.project == name, !isRunning, messages.isEmpty, draft.trimmed.isEmpty else { return }
        updateSession(session.id) {
            $0.mode = .direct
            $0.targetIDs = [role.id]
            $0.excludedIDs.removeAll { $0 == role.id }
        }
        page = .chat
    }

    func openSession(_ id: String) {
        guard var next = allSessions.first(where: { $0.id == id }) else { return }
        next.archived = false
        activate(next)
    }

    func renameSession(_ id: String, to name: String) {
        guard !name.trimmed.isEmpty else { return }
        updateSession(id) { $0.title = name.trimmed }
    }

    func archiveSession(_ id: String) {
        guard var old = allSessions.first(where: { $0.id == id }) else { return }
        guard tasks[id] == nil else { announce("请先停止这条会话中的回复"); return }
        old.archived = true
        if prefs.currentID == id {
            let next = sessions.first { $0.id != id && $0.project == old.project }
                ?? ChatSession(project: old.project, participantIDs: [primary.id])
            guard activate(next, archiving: old) else { return }
        } else {
            updateSession(id) { $0.archived = true }
        }
        team.desk.revalidate()
        announce("会话已归档，可在设置中恢复")
    }

    func setProject(_ name: String) {
        let name = name.trimmed
        guard messages.isEmpty, (!name.isEmpty || bro.enabled), name != session.project else { return }
        var s = session
        s.project = name
        s.targetIDs.removeAll { $0.hasPrefix("lan.") }
        if s.targetIDs.isEmpty && s.mode != .solo { s.mode = .auto }
        activate(s)
    }

    func search(_ query: String) -> [ChatSession] {
        let q = query.trimmed
        guard !q.isEmpty else { return sessions }
        return sessions.filter { s in
            [s.title, s.project, s.draft].contains { $0.localizedCaseInsensitiveContains(q) }
                || (histories[s.id] ?? []).contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    func switchWorkspace() {
        guard tasks.isEmpty else { errorMessage = "请等待所有会话完成或先停止回复。"; return }
        let toDemo = !isDemo
        if usesBro { bro.shutdown() }
        team.resetNetwork()
        guard perform({
            let db = try LocalStore(directory: root.appendingPathComponent(toDemo ? "Examples" : "Workspace", isDirectory: true))
            let settings = try FirstRun.prepare(db, demo: toDemo)
            try loadData(from: db, settings: settings)
        }) else {
            team.bind(self)
            if usesBro { bro.bind(self, loopback: loopbackPeers) }
            return
        }
        statuses = [:]
        runGrants = [:]
        resetInspection()
        inspectorVisible = false
        workspaceSection = .agents
        isDemo = toDemo
        memberProject = nil
        memberEditor = nil
        team.bind(self)
        if usesBro { bro.bind(self, loopback: loopbackPeers) }
        allowCodex(toDemo || prefs.codexManagement == true)
        if rememberChoice { UserDefaults.standard.set(!toDemo, forKey: "usePersonalWorkspace") }
        panel = nil
        searchVisible = false
        page = .chat
        announce(toDemo ? "已切换到离线演示" : "已切换到本机工作区")
    }

    func showSettings() { panel = .settings }
    func openAudit(_ id: String) { panel = .record(id) }

    func refreshNotes() {
        perform { try synchronizeDocuments() }
    }

    func isSaved(_ message: ChatMessage) -> Bool {
        documents.contains { $0.sourceMessageID == message.id }
    }

    func saveAsKnowledge(_ message: ChatMessage) {
        if let saved = documents.first(where: { $0.sourceMessageID == message.id }) {
            panel = .note(saved)
        } else if let s = allSessions.first(where: { $0.id == message.sessionID }) {
            let question = histories[s.id]?.first { $0.kind == .user && $0.turnID == message.turnID }
            let name = question?.broProject ?? s.project
            let title = name == s.project ? s.title : (question?.text.singleLine.shortened(36) ?? "布洛协作")
            panel = .note(KnowledgeDocument(title: title, body: message.text, project: name,
                                            source: title, sourceSessionID: s.id, sourceMessageID: message.id))
        }
    }

    func openKnowledgeDirectory() { NSWorkspace.shared.open(store.knowledgeDirectory) }
}
