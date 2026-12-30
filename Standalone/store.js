import path from "node:path";
import fs from "node:fs";
import { id, uuid, pin, check } from "./identity.js";
import { fresh, line } from "./ledger.js";
export const now = () => Date.now() / 1000;
export const label = (p) => p.alias || p.name;
export function atomic(file, data) {
  const tmp = file + "." + id();
  try {
    fs.writeFileSync(tmp, data, { mode: 0o600, flag: "wx", flush: true });
    fs.renameSync(tmp, file);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}
// 标记文件只保存未读数或工作状态。宿主枚举工具时不读取工作区正文。
export const sidebarMarker = (dir) => path.join(dir, "codex-unread");
export class Store {
  constructor(dir, provider = "codex") {
    this.dir = dir;
    this.file = path.join(dir, "state.json");
    this.docs = path.join(dir, "Knowledge");
    fs.mkdirSync(this.docs, { recursive: true, mode: 0o700 });
    this.s = fs.existsSync(this.file)
      ? JSON.parse(fs.readFileSync(this.file))
      : {
          schema: 1,
          net: fresh(),
          provider,
          managed: {},
          fields: {},
          local: [],
          notes: [],
          shares: [],
          policies: {},
          auto: {},
          logs: [],
          sessions: [],
        };
    const s = this.s;
    check(s.schema === 1, "插件版本与数据不兼容");
    for (const g of s.shares)
      if (g.member === "all" && !g.members)
        g.members = {
          ...s.net.projects.find((p) => p.id === g.pid)?.memberships,
        };
    for (const a of s.logs)
      if (a.pending || a.status === "处理中") {
        a.pending = false;
        a.status = "已中断";
      }
    for (const session of s.sessions)
      for (const t of session.turns)
        if (t.pending) {
          t.pending = false;
          t.delivery = "ended";
          t.message = "已中断，未自动重发";
        }
    this.save();
  }
  save() {
    for (const p of this.s.net.projects)
      if (!this.s.local.includes(label(p))) this.s.local.push(label(p));
    atomic(this.file, JSON.stringify(this.s));
    const logs = this.s.logs;
    const unread = logs.filter((row) => row.unread);
    const working =
      logs.some((row) => row.status === "处理中") ||
      this.s.sessions.some(
        (session) =>
          session.workspace !== "demo" && session.turns.at(-1)?.pending,
      );
    const signature = [working, unread.length, unread[0]?.unread].join(":");
    if (signature !== this.inboxSignature) {
      this.inboxSignature = signature;
      this.inboxVersion = id();
      this.working = working;
      for (const wake of this.inboxWaiters) wake();
    }
    const signal = !this.s.managed.codex
      ? ""
      : unread.length
        ? String(Math.min(100, unread.length))
        : working
          ? "busy"
          : "";
    if (signal === this.sidebarSignal) return;
    try {
      const file = sidebarMarker(this.dir);
      if (signal) atomic(file, signal);
      else fs.rmSync(file, { force: true });
      this.sidebarSignal = signal;
    } catch {
      // 消息已保存，提示文件失败时下次保存再同步。
      this.sidebarSignal = undefined;
    }
  }
  inboxWaiters = new Set();
  waitForInbox(version) {
    if (version !== this.inboxVersion) return { changed: true };
    if (this.inboxWaiters.size >= 32) return { changed: false };
    return new Promise((resolve) => {
      const wake = () => {
        clearTimeout(timer);
        this.inboxWaiters.delete(wake);
        resolve({ changed: version !== this.inboxVersion });
      };
      const timer = setTimeout(wake, 8000);
      this.inboxWaiters.add(wake);
    });
  }
  removeProjectData(name, pid) {
    const s = this.s;
    s.aliases = (s.aliases || []).filter((x) => x.name !== name);
    for (const x of s.inputs || [])
      if (x.project === name && /^p[0-9a-f]{64}$/.test(x.id))
        fs.rmSync(path.join(this.dir, "CodexMemory", x.id + ".json"), {
          force: true,
        });
    s.inputs = (s.inputs || []).filter((x) => x.project !== name);
    for (const memory of Object.values(s.memories || {})) {
      if (memory.project !== name) continue;
      check(/^[pa][0-9a-f]{64}$/.test(memory.id), "项目记忆标识无效");
      const root = path.join(this.dir, "CodexMemory");
      if (fs.existsSync(root)) {
        check(fs.lstatSync(root).isDirectory(), "请检查本机项目记忆目录");
        fs.rmSync(path.join(root, memory.id + ".json"), { force: true });
      }
      delete s.memories[memory.id];
    }
    for (const note of s.notes) if (note.project === name) note.project = "";
    if (pid) {
      for (const share of s.shares) if (share.pid === pid) share.revoked = true;
      delete s.auto[pid];
      delete s.policies[pid];
    }
    s.local = s.local.filter((n) => n !== name);
  }
  fileOf(key) {
    check(uuid(key));
    return path.join(this.docs, key + ".md");
  }
  body(n) {
    const file = this.fileOf(n.id),
      stat = fs.lstatSync(file);
    check(stat.isFile() && stat.size <= 64000, "请检查本机文档后重新索引");
    return fs.readFileSync(file, "utf8");
  }
  unchanged(n) {
    try {
      return n && pin(this.body(n)) === n.digest;
    } catch {
      return false;
    }
  }
  edit(op, f) {
    const notes = this.s.notes;
    if (op === "index") {
      for (const n of [...notes]) {
        if (!fs.existsSync(this.fileOf(n.id))) {
          notes.splice(notes.indexOf(n), 1);
          continue;
        }
        if (!this.unchanged(n)) {
          const body = this.body(n);
          Object.assign(n, {
            version: id(),
            length: body.length,
            digest: pin(body),
            updated: now(),
          });
        }
      }
      return;
    }
    let n = notes.find((n) => n.id === f.id);
    if (f.id)
      check(
        n && n.version === f.version && this.unchanged(n),
        "文档已变化，请重新索引",
      );
    if (op === "deleteNote") {
      check(n && f.confirmed === "true");
      fs.unlinkSync(this.fileOf(n.id));
      notes.splice(notes.indexOf(n), 1);
      return;
    }
    check(
      line(f.title, 120) &&
        f.body?.trim() &&
        f.body.length <= 12000 &&
        (!f.project || this.s.local.includes(f.project)),
      "请检查标题、正文和所属项目",
    );
    if (!n) n = { id: id(), project: f.project || "" };
    atomic(this.fileOf(n.id), f.body);
    Object.assign(n, {
      title: f.title,
      version: id(),
      length: f.body.length,
      digest: pin(f.body),
      updated: now(),
    });
    if (!f.id) notes.push(n);
  }
}
