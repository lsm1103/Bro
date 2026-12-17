import AppKit
import SwiftUI
import BroACP

struct AgentEditor: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var draft: AgentProfile
    private let original: AgentProfile
    @State private var arguments: String
    @State private var showAdvanced = false
    @State private var presets: [ACPProvider: ACPConfiguration] = [:]
    @State private var check: Check = .idle
    @State private var task: Task<Void, Never>?

    private enum Check { case idle, waiting, passed, failed(String) }

    init(agent: AgentProfile) {
        _draft = State(initialValue: agent)
        original = agent
        _arguments = State(initialValue: agent.configuration.arguments.joined(separator: "\n"))
    }

    private var current: AgentProfile? { model.agent(draft.id) }
    private var proposal: AgentProfile {
        var role = draft
        role.configuration.executable = role.configuration.executable.trimmed
        role.configuration.arguments = arguments.split(whereSeparator: \.isNewline).map(String.init)
        return role
    }
    private var affectedCount: Int {
        guard let current, current != proposal else { return 0 }
        return model.grants.filter { $0.active && $0.recipientID == draft.id }.count
    }
    private var canSave: Bool {
        model.tasks.isEmpty && !draft.role.trimmed.isEmpty && !draft.configuration.executable.trimmed.isEmpty
            && task == nil && current == original && model.primary.id == original.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("默认模型连接").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("仅在本机生效").teamCaption()
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    connection
                }
                .padding(.horizontal, 3).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 10) {
                guidance
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("取消") { cancelCheck(); model.panel = nil }
                    .keyboardShortcut(.cancelAction)
                Button(affectedCount > 0 ? "保存并撤销旧授权" : "保存") {
                    model.saveAgent(proposal, asPrimary: false)
                }
                .keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .frame(minHeight: 32)
        }
        .padding(24).frame(width: 570, height: 478)
        .onChange(of: proposal.configuration) { _, _ in cancelCheck() }
        .onDisappear { cancelCheck() }
    }

    @ViewBuilder private var guidance: some View {
        if current != original || model.primary.id != original.id {
            Text("连接已在其他位置修改。请关闭后重新打开。")
        } else if !model.tasks.isEmpty {
            Text("请等待所有回复结束，再保存模型连接。")
        } else if affectedCount > 0 {
            Text("保存后将撤销原连接的 \(affectedCount) 项本机授权。")
                .foregroundStyle(DeskPalette.warm)
        } else if draft.configuration.executable.trimmed.isEmpty {
            Text("请填写运行程序路径或恢复推荐配置。")
        } else {
            Text("仅使用你信任的程序。新连接会从下一轮对话生效。")
        }
    }

    @ViewBuilder private var connection: some View {
        AgentLine("运行程序") {
            HStack {
                AgentProviderPicker(provider: Binding(get: { draft.provider }, set: switchProvider))
                Spacer()
                Button("恢复推荐配置") { apply(draft.provider.configuration) }
                    .help("恢复执行程序、启动参数和临时工作目录")
            }
        }
        AgentLine("连接状态") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if task == nil {
                        Button("测试连接") { startCheck() }
                            .disabled(model.isDemo || draft.configuration.executable.trimmed.isEmpty)
                    } else {
                        ProgressView().controlSize(.small)
                        Button("停止") { cancelCheck() }
                    }
                    checkResult.font(.system(size: 12))
                }
                Text(model.isDemo ? "离线演示不会运行外部程序。切换到个人工作区后可测试。" :
                        "测试会启动所选程序，只进行 ACP 握手。请只选择你信任的程序。")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Divider()
        DisclosureGroup("高级连接设置", isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 14) {
                AgentLine("可执行文件") {
                    HStack {
                        TextField("程序名称或绝对路径", text: $draft.configuration.executable)
                            .accessibilityLabel("ACP 可执行文件")
                        Button("选取…") { choosePath(directory: false) }.accessibilityLabel("选取可执行文件")
                    }
                }
                AgentLine("启动参数") {
                    AgentTextArea(text: $arguments, hint: "每行一个参数，不加引号。没有参数时留空。", height: 84, code: true)
                        .accessibilityLabel("启动参数，每行一个")
                }
                AgentLine("工作目录") {
                    HStack {
                        TextField("留空，每次使用独立的临时目录", text: Binding(
                            get: { draft.configuration.workingDirectory ?? "" },
                            set: { draft.configuration.workingDirectory = $0.trimmed.isEmpty ? nil : $0 }
                        ))
                        .accessibilityLabel("工作目录")
                        Button("选取…") { choosePath(directory: true) }.accessibilityLabel("选取工作目录")
                    }
                }
            }.padding(.top, 12)
        }
    }

    @ViewBuilder private var checkResult: some View {
        switch check {
        case .idle:
            if model.isDemo {
                Text("演示模式").foregroundStyle(DeskPalette.dim)
            } else if let path = ACPClient.resolvedExecutable(for: proposal.configuration) {
                Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    .textSelection(.enabled).foregroundStyle(DeskPalette.soft)
            } else {
                Text(draft.provider.setupHint).foregroundStyle(DeskPalette.warm)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        case .waiting:
            Text("正在握手…").foregroundStyle(DeskPalette.soft)
        case .passed:
            Label("握手通过，尚未验证登录或模型调用。", systemImage: "checkmark.circle")
                .foregroundStyle(DeskPalette.success)
        case .failed(let message):
            Text(message).foregroundStyle(DeskPalette.warm)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private func switchProvider(_ provider: ACPProvider) {
        guard provider != draft.provider else { return }
        presets[draft.provider] = proposal.configuration
        draft.provider = provider
        apply(presets[provider] ?? provider.configuration)
    }

    private func apply(_ configuration: ACPConfiguration) {
        draft.configuration = configuration
        arguments = configuration.arguments.joined(separator: "\n")
    }

    private func choosePath(directory: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.allowsMultipleSelection = false
        panel.prompt = "选取"
        panel.title = directory ? "选择工作目录" : "选择 ACP 可执行文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if directory { draft.configuration.workingDirectory = url.path }
        else { draft.configuration.executable = url.path }
    }

    private func startCheck() {
        guard !model.isDemo, task == nil else { return }
        let configuration = proposal.configuration
        check = .waiting
        task = Task { @MainActor in
            do {
                try await ACPClient.probe(configuration: configuration)
                guard !Task.isCancelled else { return }
                check = .passed
            } catch {
                guard !Task.isCancelled else { return }
                check = .failed(error.localizedDescription)
            }
            task = nil
        }
    }

    private func cancelCheck() {
        task?.cancel()
        task = nil
        check = .idle
    }
}

private struct AgentLine<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).font(.system(size: 13)).foregroundStyle(DeskPalette.soft)
                .frame(width: 80, alignment: .trailing)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AgentProviderPicker: View {
    @Binding var provider: ACPProvider
    var body: some View {
        Picker("运行程序", selection: $provider) {
            ForEach(ACPProvider.allCases, id: \.self) { engine in
                Text(engine.displayName).tag(engine)
            }
        }
        .labelsHidden().fixedSize()
    }
}

private struct AgentTextArea: View {
    @Binding var text: String
    let hint: String
    let height: CGFloat
    var code = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(hint).foregroundStyle(.placeholder).padding(.horizontal, 5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .font(.system(size: 13, design: code ? .monospaced : .default))
        }
        .padding(7).frame(height: height)
        .background(DeskPalette.compose, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(DeskPalette.border))
        .alignmentGuide(.firstTextBaseline) { _ in 18 }
    }
}
