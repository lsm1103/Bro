import AppKit
import SwiftUI
import BroStorage
import BroACP
import Combine

@MainActor
private final class LaunchState: ObservableObject {
    @Published var model: WorkspaceModel?
    @Published var failure: String?
    private var bridge: CodexBridge?
    private var badge: AnyCancellable?

    init() { start() }

    func start() {
        do {
            let location = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            var url = LocalStore.dataRoot(in: location)
            let lastWorkspace = UserDefaults.standard.object(forKey: "usePersonalWorkspace") as? Bool
            var usePersonal = lastWorkspace ?? true
            var remember = true
            if ProcessInfo.processInfo.arguments.contains("--bro-personal"),
               UserDefaults.standard.object(forKey: "usePersonalWorkspace") == nil {
                usePersonal = true
                UserDefaults.standard.set(true, forKey: "usePersonalWorkspace")
            }
            #if DEBUG
            if Bundle.main.bundleIdentifier == "com.tongzhuo.workspace.debug" || ProcessInfo.processInfo.arguments.contains("--isolated-demo") {
                url = FileManager.default.temporaryDirectory.appendingPathComponent("Bro-Preview-\(UUID().uuidString)")
                remember = false
                usePersonal = false
            }
            #endif
            // 本机联调仅进入示例库，不覆盖用户上次选择的真实工作区。
            if ProcessInfo.processInfo.arguments.contains("--bro-demo") {
                usePersonal = false
                remember = false
            }
            let args = ProcessInfo.processInfo.arguments
            let requested = args.firstIndex(of: "--bro-setup").flatMap { index in
                args.indices.contains(index + 1) ? ACPProvider(rawValue: args[index + 1]) : nil
            }
            let active = try WorkspaceModel(root: url, demo: !usePersonal, rememberChoice: remember, initialProvider: requested, usesBro: true)
            if let requested {
                active.page = active.bro.ready ? .team : .agents
                active.setupHost = requested
            } else if !active.isDemo && !active.bro.ready {
                active.page = .agents
            }
            model = active
            DeskDelegate.workspace = active
            let invitations = active.bro.$network.map { peers in
                peers.$invitations.combineLatest(peers.$requests).map { invites, requests in
                    invites.filter(\.incoming).count + requests.filter { !$0.confirmed }.count
                }
            }.switchToLatest()
            badge = invitations.combineLatest(active.team.desk.$inbox, active.team.desk.$setups)
                .map { $0 + $1.filter(\.canReview).count + $2.count }
                .removeDuplicates()
                .sink { count in NSApp?.dockTile.badgeLabel = count > 0 ? String(count) : nil }
            if Bundle.main.bundleIdentifier == "com.tongzhuo.workspace" {
                do {
                    InquiryNotifications.shared.start(active)
                    bridge = try CodexBridge(model: active, directory: location.appendingPathComponent("Bro/Bridge"))
                } catch {
                    active.codexConnectionIssue = "Codex 连接未启动。请检查是否已有布洛在运行。"
                }
            } else {
                active.codexConnectionIssue = "调试工作区不开放 Codex 连接。"
            }
            active.updates.start(model: active)
            failure = nil
        } catch {
            BroUpdates.launchFailed()
            failure = error.localizedDescription
        }
    }
}

@MainActor
private final class DeskDelegate: NSObject, NSApplicationDelegate {
    static weak var workspace: WorkspaceModel?
    static var restore: (() -> Void)?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        if !BroUpdates.backgroundRestart { NSApplication.shared.activate(ignoringOtherApps: true) }
    }
    // 团队在线时允许关闭主窗口。显式退出布洛、停止团队服务或睡眠仍会中断连接。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard let team = Self.workspace?.team else { return true }
        if let model = Self.workspace, model.bro.enabled { return !model.bro.network.running && !model.bro.busy }
        return !(team.connected || team.busy || team.local?.resume == true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.restore?() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        Self.workspace?.cancelAll()
        Self.workspace?.bro.shutdown()
        Self.workspace?.team.resetNetwork()
    }
}

@MainActor
func revealWorkspaceWindow() {
    if let window = NSApp?.windows.first(where: { $0.canBecomeMain }) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    } else {
        DeskDelegate.restore?()
    }
    NSApp?.activate(ignoringOtherApps: true)
}

@main
struct BroApp: App {
    @NSApplicationDelegateAdaptor(DeskDelegate.self) private var delegate
    @StateObject private var state = LaunchState()

    var body: some Scene {
        Window("布洛", id: "workspace") {
            if let model = state.model {
                WorkspaceRoot(model: model)
                    .environmentObject(model)
                    .environment(\.locale, Locale(identifier: "zh_Hans_CN"))
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.largeTitle)
                    Text("无法打开本机工作区").font(.title3.bold())
                    Text(state.failure ?? "正在准备工作区").textSelection(.enabled)
                    Button("重新打开") { state.start() }
                }.padding(40).frame(minWidth: 480, minHeight: 320)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1130, height: 774)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建会话") { state.model?.newSession(project: state.model?.isDemo == true ? nil : "") }.keyboardShortcut("n")
                Button("搜索会话") { state.model?.searchVisible = true }.keyboardShortcut("f")
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { state.model?.showSettings() }.keyboardShortcut(",")
            }
            CommandMenu("工作区") {
                Button("切换侧栏") { state.model?.sidebarVisible.toggle() }
                    .keyboardShortcut("s", modifiers: [.option, .command])
                Button("布洛工作区") { state.model?.openWorkspace() }
                    .keyboardShortcut("b", modifiers: [.option, .command])
                Button("切换本次协作") { state.model?.toggleInspector() }
                    .disabled(state.model?.page != .chat)
                    .keyboardShortcut("i", modifiers: [.option, .command])
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { i, page in
                    Button(page.title) { state.model?.page = page }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                }
            }
        }
    }
}

struct WorkspaceRoot: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var phase

    var body: some View {
        WorkspaceView()
            .onAppear {
                let action = openWindow
                DeskDelegate.restore = { action(id: "workspace") }
            }
            .overlay(alignment: .top) {
                if let text = model.notification {
                    Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(DeskPalette.onButton)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(DeskPalette.button, in: Capsule())
                        .padding(.top, 44)
                        .allowsHitTesting(false)
                }
            }
            .sheet(item: $model.panel) { panel in
                PanelContent(panel: panel).environmentObject(model).modifier(WorkspaceAlert(model: model, onSheet: true))
            }
            .modifier(WorkspaceAlert(model: model, onSheet: false))
            .onOpenURL { url in
                guard let destination = NavigationLinkTarget.page(from: url) else { return }
                // 自定义 URL 只能打开已有页面，不授予权限、不改动配置、不发送问题。
                guard model.panel == nil && !model.searchVisible else { return }
                model.page = destination
                if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { openWindow(id: "workspace") }
            }
            .onChange(of: phase) { _, newValue in
                if newValue == .active && model.panel == nil { model.refreshNotes() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.cancelAll() }
    }
}

enum NavigationLinkTarget {
    static func page(from url: URL) -> Page? {
        guard ["bro", "tongzhuo"].contains(url.scheme?.lowercased()), let host = url.host, url.user == nil,
              url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        return Page(rawValue: host)
    }
}

private struct WorkspaceAlert: ViewModifier {
    @ObservedObject var model: WorkspaceModel
    let onSheet: Bool
    func body(content: Content) -> some View {
        content.alert("未能完成操作", isPresented: Binding(
            get: { model.errorMessage != nil && (model.panel != nil) == onSheet },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}
