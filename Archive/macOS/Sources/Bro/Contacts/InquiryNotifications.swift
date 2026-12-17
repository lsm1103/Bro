import AppKit
import SwiftUI
import UserNotifications

/// 通知中心只持有随机咨询编号，不包含提问、路径、摘录或授权令牌。
@MainActor
final class InquiryNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = InquiryNotifications()
    private weak var model: WorkspaceModel?
    private var windows: [String:NSWindow] = [:]

    func start(_ model: WorkspaceModel) {
        self.model = model
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options:[.alert,.sound,.badge])
            }
        }
    }

    func test() {
        guard let model else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = "布洛 · 通知测试"
            content.body = "点击返回收到的咨询。没有向联系人发送消息。"
            do {
                guard try await center.requestAuthorization(options:[.alert,.sound,.badge]) else {
                    model.announce("请在系统设置 → 通知 → 布洛中允许通知。")
                    return
                }
                try await center.add(.init(identifier:"bro.test",content:content,trigger:nil))
                model.announce("已提交测试通知，请查看通知中心。")
            } catch { model.announce("通知未送达，请检查系统通知设置。") }
        }
    }

    func post(_ id: String) {
        guard let model, !model.isDemo else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            let desk = model.team.desk
            guard desk.setups[id] != nil || desk.inbox.contains(where: { $0.id == id && $0.canReview }) else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                NSApp.requestUserAttention(.informationalRequest)
                model.announce("请在系统设置中允许布洛通知，或从读取记录处理咨询。")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "布洛有一条待确认的咨询"
            content.body = "点击查看问题，选择资料或回复。"
            content.sound = .default
            try? await center.add(.init(identifier:id, content:content, trigger:nil))
        }
    }

    func clear(_ id: String) {
        guard model != nil else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers:[id])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list,.sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await open(response.notification.request.identifier)
    }

    func open(_ id:String) {
        guard let model, !model.isDemo else { return }
        if id == "bro.test" { model.page = .audit; revealWorkspaceWindow(); return }
        guard UUID(uuidString:id) != nil else { return }
        let desk = model.team.desk
        guard let record = desk.inbox.first(where: { $0.id == id }),
              record.expiresAt > Date(), record.canReview || desk.setups[id] != nil else {
            revealWorkspaceWindow()
            model.page = .audit
            model.announce("该咨询已结束，可在读取记录中查看。")
            return
        }
        NSApp.activate(ignoringOtherApps:true)
        if let existing = windows[id] { existing.makeKeyAndOrderFront(nil); return }
        let content = TeamConsultationSheet(desk:desk,id:id,closeWindow:{ [weak self] in self?.windows[id]?.close() })
            .environmentObject(model)
        let window = NSWindow(contentViewController:NSHostingController(rootView:content))
        window.isReleasedWhenClosed = false
        window.title = "布洛 · 收到的咨询"
        window.center()
        windows[id] = window
        NotificationCenter.default.addObserver(self, selector:#selector(closed(_:)), name:NSWindow.willCloseNotification, object:window)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func closed(_ note:Notification) {
        guard let window = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self,name:NSWindow.willCloseNotification,object:window)
        windows = windows.filter { $0.value !== window }
    }
}
