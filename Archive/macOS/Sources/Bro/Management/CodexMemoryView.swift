import SwiftUI

struct CodexMemoryView: View {
    enum Mode:String,Identifiable {
        case projects = "Codex 项目", threads = "Codex 对话", saved = "Codex 项目记忆"
        var id:String { rawValue }
    }
    private struct Row: Decodable,Identifiable {
        var id:String
        var title:String?
        var project:String?
        var count:Int?
        var name:String?
        var label:String { name ?? title ?? project ?? "" }
    }
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var bro:BroDirectory
    let mode:Mode
    var question = ""
    var choose: ((String,String,String)->Void)?
    @State private var rows = [Row]()
    @State private var selected = Set<String>()
    @State private var filter = ""
    @State private var message = ""
    @State private var busy = false
    @State private var picking = false
    @State private var preview = ""
    @State private var source:CodexMemory?
    @State private var pending:CodexMemory?
    @State private var remove = false

    private var docs:[CodexMemory] {
        (bro.settings.memories ?? [:]).values.sorted { $0.project < $1.project }
    }
    private var visible:[Row] {
        rows.filter { filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter) || $0.project?.localizedCaseInsensitiveContains(filter) == true }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(mode.rawValue).font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !message.isEmpty { Text(message).teamCaption() }
            if mode == .saved && !picking {
                library
            } else { picker }
        }
        .padding(22).frame(width:610,height:530)
        .task { if mode != .saved { load() } }
        .alert(remove ? "移除本机记忆和索引？" : "允许项目成员使用记忆？",isPresented:Binding(get:{pending != nil},set:{ if !$0 {pending = nil} }),presenting:pending) { doc in
            Button("取消",role:.cancel){}
            Button(remove ? "移除" : "允许使用") { access(doc,enabled:true,forget:remove) }
        } message:{ doc in
            Text(remove ? "保留布洛项目和 Codex 原始对话。" : "「"+doc.project+"」当前成员提问时，回答模型可参考记忆，信息不足时会查找对话原话。更新记忆或成员变动后需重新允许。")
        }
    }

    @ViewBuilder private var library:some View {
        if let doc = source {
            Button("返回项目记忆") { source = nil; preview = "";filter = "" }
            HStack {
                TextField("输入问题或关键词",text:$filter)
                Button("查原话") { view(doc,quote:true) }.disabled(filter.trimmed.isEmpty || busy)
                Button("查看记忆") { view(doc) }.disabled(busy)
            }
            ScrollView { Text(verbatim:preview).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
        } else {
            Text("选择项目后才会读取对话。记忆和索引保存在本机，默认不向同事开放。").teamCaption()
            Button("从 Codex 导入或更新") { picking = true;load() }.disabled(busy)
            List(docs,id:\.id) { doc in
                let p = bro.project(named:doc.project)
                let on = doc.active(p)
                VStack(alignment:.leading,spacing:7){
                    Text(verbatim:doc.project).fontWeight(.medium)
                    Text("\(doc.count) 条对话 · \(on ? "项目问答已开启" : "仅自己可见") · 跳过 \(doc.skipped) 条").teamCaption()
                    HStack {
                        Button("查看记忆和索引"){view(doc)}
                        if p != nil {
                            Button(on ? "停止自动使用" : "允许项目问答"){
                                if on { access(doc,enabled:false) } else { remove = false;pending = doc }
                            }
                        }
                        Button("移除",role:.destructive){remove = true;pending = doc}
                    }.buttonStyle(.borderless).disabled(busy)
                }.padding(.vertical,6)
            }
        }
    }
    @ViewBuilder private var picker:some View {
        Text(mode == .threads ? "只读取选中的对话。确认摘录后才交给回答模型。" : "读取所选项目中的全部可用对话，创建或关联同名布洛项目。在本机生成需求、要点、最近答复和索引。更新会关闭原有记忆授权。").teamCaption()
        TextField("搜索项目或对话",text:$filter)
        List(visible) { row in
            Toggle(isOn: Binding(get:{selected.contains(row.id)},set:{ on in
                if mode != .saved {selected.removeAll()}
                if on {selected.insert(row.id)} else {selected.remove(row.id)}
            })) {
                Text(verbatim:row.label).lineLimit(2)
                Text(mode == .threads ? row.project ?? "" : "\(row.count ?? 0) 条对话").teamCaption()
            }.toggleStyle(.checkbox)
        }.disabled(busy)
        HStack {
            if mode == .saved {
                Button("返回"){picking = false;filter = ""}
                Button("全选当前列表"){selected = Set(visible.map(\.id))}
            }
            Spacer()
            Button(mode == .threads ? "读取所选对话" : "允许读取并生成记忆（\(selected.count)）"){readSelection()}
                .disabled(selected.isEmpty)
        }.disabled(busy)
    }

    private func run(_ work:@escaping @MainActor () async throws -> Void) {
        guard !busy else {return}
        busy = true;message = ""
        Task { @MainActor in
            defer {busy = false}
            do {try await work()} catch {message = error.localizedDescription}
        }
    }
    private func load(){
        selected.removeAll()
        run {
            let data = try await CodexService(model:model).history(["kind":"historyList"])
            let raw = try JSONSerialization.data(withJSONObject:data[mode == .threads ? "threads" : "projects"] ?? [])
            rows = try JSONDecoder().decode([Row].self,from:raw).filter {mode == .threads || ($0.count ?? 0)>0}
            if rows.isEmpty { message = "没有找到可读取的本机记录。" }
        }
    }
    private func view(_ doc:CodexMemory,quote:Bool = false) {
        run {
            let data = try await CodexService(model:model).history(["kind":quote ? "historyQuote":"historyView","id":doc.id,"answer":filter])
            source = doc
            preview = data["body"] as? String ?? ""
            if preview.isEmpty {preview = "没有匹配的原话。"}
        }
    }
    private func access(_ doc:CodexMemory,enabled:Bool,forget:Bool = false){
        let revision = bro.project(named:doc.project)?.revision ?? ""
        run {
            _ = try await CodexService(model:model).history(["kind":forget ? "historyForget":"historyAuto","id":doc.id,
                "confirmed":"true","enabled":String(enabled),"revision":revision,"version":doc.version])
        }
    }
    private func readSelection(){
        let chosen = rows.filter {selected.contains($0.id)}
        run {
            for (i,row) in chosen.enumerated() {
                message = "正在读取 \(i+1)/\(chosen.count) · "+row.label
                let name = docs.first(where:{$0.id == row.id})?.project ?? String(row.label.prefix(48)).trimmed
                let data = try await CodexService(model:model).history(["kind":mode == .threads ? "historyThread":"historyImport",
                    "id":row.id,"answer":question,"project":name,"confirmed":"true"])
                selected.remove(row.id)
                if let choose {
                    choose(data["body"] as? String ?? "",mode == .threads ? "" : name,mode == .threads ? "" : row.id)
                    dismiss();return
                }
            }
            message = "已生成 \(chosen.count) 份项目记忆。"
            picking = false;filter = ""
        }
    }
}
