import Foundation
import BroACP

struct CodexMemory: Codable, Equatable {
    let id: String
    let project: String
    let count: Int
    let version: String
    let skipped: Int
    var group: String?
    var revision: String?
    func active(_ p: BroProject?) -> Bool {
        guard let p else { return false }
        return p.id == group && p.revision == revision
    }
}

extension BroDirectory {
    func authorizedMemory(_ name:String) -> CodexMemory? {
        guard enabled, let group = project(named:name) else { return nil }
        return settings.memories?.values.first { $0.project == name && $0.active(group) }
    }
}

extension CodexService {
    func history(_ f:[String:String]) async throws -> Output {
        let bro = model.bro
        guard !model.isDemo, bro.enabled, let kind = f["kind"] else { throw staleConsole }
        let id = f["id"] ?? "", name = f["project"] ?? ""
        var docs = bro.settings.memories ?? [:]
        if kind == "historySaved" {
            let rows:[Output] = docs.values.map { d in
                ["id":d.id,"project":d.project,"version":d.version,"count":d.count,"skipped":d.skipped,
                 "enabled":d.active(bro.project(named:d.project))]
            }
            return ["projects":rows]
        }
        let write = ["historyImport","historyForget","historyAuto"].contains(kind)
        if write {
            guard f["confirmed"] == "true", !bro.importingMemory else { throw BroError.message("请确认操作，等待上一个项目处理完成。") }
            bro.importingMemory = true
        }
        defer { if write { bro.importingMemory = false } }
        if kind == "historyAuto" {
            guard var doc = docs[id] else { throw staleConsole }
            if f["enabled"] == "true" {
                guard let p = bro.project(named:doc.project), p.revision == f["revision"], doc.version == f["version"] else { throw staleConsole }
                doc.group = p.id
                doc.revision = p.revision
            } else { doc.group = nil; doc.revision = nil }
            docs[id] = doc
            try bro.edit { $0.memories = docs }
            return [:]
        }
        guard ["historyList","historyThread","historyImport","historyFind","historyQuote","historyView","historyForget"].contains(kind),
              ["historyList","historyThread","historyImport"].contains(kind) || docs[id] != nil else { throw staleConsole }
        if kind == "historyImport" {
            guard TeamCheck.line(name,max:48), !name.isEmpty, (docs[id]?.project ?? name) == name,
                  !docs.values.contains(where: { $0.project == name && $0.id != id }) else {
                throw BroError.message("请使用未关联其他记忆的项目名称。")
            }
        }
        guard let node = ACPClient.resolvedExecutable(for:.init(executable:"node")),
              let script = Bundle.main.url(forResource:"history",withExtension:"cjs") else {
            throw BroError.message("请使用完整布洛应用并安装 Node.js 22.13 或更高版本。")
        }
        let context = consoleContext
        let input = ["dir":model.root.appendingPathComponent("Workspace").path,"kind":kind,"id":id,
                     "project":name,"question":f["answer"] ?? "","version":f["version"] ?? ""]
        let bytes = try JSONEncoder().encode(input)
        let raw = try await Task.detached(priority:.userInitiated) {
            let process = Process(), read = Pipe(), write = Pipe()
            process.executableURL = URL(fileURLWithPath:node)
            process.arguments = ["--no-warnings",script.path]
            process.standardOutput = read
            process.standardInput = write
            process.standardError = FileHandle.nullDevice
            process.environment = ProcessInfo.processInfo.environment.filter { ["HOME","PATH","CODEX_HOME","TMPDIR"].contains($0.key) }
            try process.run()
            try write.fileHandleForWriting.write(contentsOf:bytes)
            try write.fileHandleForWriting.close()
            let result = read.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return result
        }.value
        guard context == consoleContext, !model.isDemo, let result = try JSONSerialization.jsonObject(with:raw) as? Output else { throw staleConsole }
        if let error = result["error"] as? String { throw BroError.message(error) }
        if kind == "historyImport" {
            guard let version = result["version"] as? String, let count = result["count"] as? Int else { throw staleConsole }
            try createLocalProject(.init(op:"project",fields:["project":name]))
            docs[id] = .init(id:id,project:name,count:count,version:version,skipped:result["skipped"] as? Int ?? 0)
        }
        if kind == "historyForget" { docs[id] = nil }
        if write { try bro.edit { $0.memories = docs } }
        return result
    }
}
