import {
  describe,
  manageSources,
  sources,
  authorize,
  permitted,
} from "./sources.js";
import { manageHistory, matchMemory } from "./history.js";
import { line, person } from "./ledger.js";
import { id, check, uuid, pin } from "./identity.js";
import { now, label } from "./store.js";
import { deliveryFolder, validateDocument } from "./delivery.js";
import { adapters } from "./acp.js";
export const fields = {
  identity: "个人介绍",
  job: "职位和职责",
  skills: "专业能力",
  status: "工作状态",
  time: "当地时间",
  device: "设备概况",
  knowledge: "个人知识",
};
export const policy = {
  work: "automatic",
  other: "deny",
  files: "deny",
  personal: "deny",
  purpose: "",
};
export class Workspace {
  context = id();
  waiting = new Map();
  constructor(store, net, model) {
    this.store = store;
    this.s = store.s;
    this.net = net;
    this.model = model;
  }
  group(name) {
    return this.net.s.projects.find((p) => label(p) === name);
  }
  // 本机项目只有名称，删除后重建同名项目也不能复用原确认。
  deletionKeys = new Map();
  deletionInfo(name, p) {
    if (!this.deletionKeys.has(name)) this.deletionKeys.set(name, id());
    const memory = Object.values(this.s.memories || {}).find(
      (d) => d.project === name,
    );
    const notes = this.s.notes
      .filter((d) => d.project === name)
      .map((d) => d.id);
    const invites = p
      ? this.net.s.invites.filter((i) => i.projectID === p.id).map((i) => i.id)
      : [];
    return {
      hasMemory: !!sources(this.s, name).length,
      deleteVersion: pin(
        JSON.stringify([
          this.deletionKeys.get(name),
          p?.id,
          p?.revision,
          sources(this.s, name),
          notes,
          invites,
        ]),
      ),
    };
  }
  active(g, m) {
    const p = this.net.project(g.pid),
      n = this.s.notes.find((n) => n.id === g.document);
    return !!(
      !g.revoked &&
      p &&
      p.memberships[this.net.me.id] === g.owner &&
      n?.version === g.version &&
      this.store.unchanged(n) &&
      ((g.member === "all" &&
        (!m || (g.members?.[m] && g.members[m] === p.memberships[m]))) ||
        ((!m || g.member === m) && p.memberships[g.member] === g.membership))
    );
  }
  audit(offset = 0) {
    return {
      total: this.s.logs.length,
      items: this.s.logs
        .slice(offset, offset + 80)
        .map(({ draft, answer, material, catalog, ...a }) => a),
    };
  }
  state(host) {
    const s = this.s,
      net = this.net,
      me = net.me,
      l = net.s;
    const base = {
      workspace: "personal",
      standalone: true,
      hostName: host,
      consoleVersion: 8,
      roles: [],
      managed: !!s.managed[host],
      pending: false,
    };
    if (!base.managed) return base;
    const row = (m, pid) => ({
      ...m,
      mine: m.id === me.id,
      online: m.id === me.id || net.ready(m.id, pid),
      awaitingVerification: net.reserved(m.id, pid),
      bound: !!l.links[m.id]?.bindingID,
      acceptsDocuments:
        net.ready(m.id) && !!net.online.get(m.id)?.acceptsDocuments,
      projects: net.common(m.id).map(label),
    });
    return {
      ...base,
      context: this.context,
      profile: {
        ...me,
        ready: person(me),
        paused: !!s.paused,
        running: !!net.server,
        visible: l.visible,
        provider: s.provider,
        providerID: s.provider,
        issue: net.issue || "",
      },
      contacts: Object.values(l.links)
        .filter((c) => c.bindingID)
        .map((c) => row(c.card.person)),
      nearby: [...net.near.values()]
        .filter((c) => !l.links[c.person.id]?.bindingID)
        .map((c) => row(c.person)),
      update: this.updates
        ? {
            ...this.updates.info,
            automatic:
              this.updates.info.automatic && host === this.updates.host,
          }
        : undefined,
      shortInvite: net.codes.state(),
      requests: net.requests.map((r) => ({
        id: r.id,
        person: r.card.person,
        code: r.code,
        viaCode: !!r.codePin,
        incoming: !r.target,
        confirmed: !!r.confirmed,
      })),
      invitations: l.invites
        .filter((i) => i.consent === undefined)
        .map((i) => ({
          ...i,
          project: i.name,
          person: l.links[i.member].card.person,
        })),
      personalFields: Object.entries(fields).map(([id, title]) => {
        const g = s.fields[id] || {},
          live = ["time", "device"].includes(id);
        return {
          id,
          title,
          live,
          detail: live
            ? id === "time"
              ? "当前时间和时区"
              : "仅系统、处理器和内存"
            : "只使用你主动填写的内容",
          value: g.value || "",
          audience: g.audience || "none",
          members: Object.keys(g.members || {}).filter(
            (m) => g.members[m] === l.links[m]?.bindingID,
          ),
        };
      }),
      projects: s.local.map((name) => {
        const p = this.group(name);
        return {
          name,
          ...describe(this, name, p),
          ...this.deletionInfo(name, p),
          id: p?.id || "",
          revision: p?.revision || "",
          mine: !p || p.ownerID === me.id,
          shared: !!p,
          ownerID: p?.ownerID,
          joinedAt: p && l.joinedAt?.[p.id],
          memberIDs: Object.keys(p?.memberships || { [me.id]: 1 }),
          members: (p?.members || [me]).map((m) => row(m, p?.id)),
          notes: s.notes.filter((n) => n.project === name).length,
          policy: s.policies[p?.id] || policy,
          autoConsult: !!s.auto[p?.id],
        };
      }),
      knowledge: s.notes.map(({ digest, ...n }) => ({
        ...n,
        shareable: !!this.group(n.project),
      })),
      grants: s.shares.map(({ excerpt, ...g }) => ({
        ...g,
        active: this.active(g),
        reason: g.revoked ? "已撤销" : "成员资格或文档已变化",
      })),
      notifications: s.notifications !== false,
      deliveryFolder: s.deliveryFolder?.root || "",
      setupStep: s.setupStep,
      inboxVersion: this.store.inboxVersion,
      working: this.store.working,
      unread: s.logs.filter((a) => a.unread).length,
      inbox: s.logs
        .filter((a) => a.unread || a.pending)
        .sort((a, b) => Number(!!b.pending) - Number(!!a.pending))
        .slice(0, 80)
        .map(
          ({
            id,
            direction,
            person,
            question,
            date,
            status,
            pending,
            setup,
            unread,
            documentTitle,
          }) => ({
            id,
            direction,
            person,
            documentTitle,
            question: (question || "").slice(0, 160),
            date,
            status,
            pending,
            setup,
            unread,
          }),
        ),
      audit: this.audit().items,
      auditTotal: s.logs.length,
      waiting: this.waiting.size,
    };
  }
  detail(f) {
    const s = this.s;
    if (f.kind === "logPage") return this.audit(Number(f.id));
    if (f.kind === "note") {
      const n = s.notes.find((n) => n.id === f.id);
      check(this.store.unchanged(n), "文件已变化，请重新索引");
      return {
        ...n,
        body: this.store.body(n),
        shareable: !!this.group(n.project),
      };
    }
    if (f.kind === "share") {
      const g = s.shares.find((g) => g.id === f.id);
      check(g);
      return { answer: g.excerpt, material: g.title };
    }
    const a = s.logs.find((a) => a.id === f.id && a.direction === f.kind);
    check(a);
    if (a.pending && a.setup === "folder") {
      const memory = matchMemory(s, a.project, a.question);
      if (memory)
        return {
          ...a,
          suggestedMemory: {
            id: memory.id,
            version: memory.version,
            project: memory.project,
          },
        };
    }
    return a;
  }
  async control(host, { op, context, fields: f = {} }) {
    const s = this.s,
      n = this.net,
      l = n.s,
      m = f.id,
      enabled = f.enabled === "true";
    if (this.updates && op !== "state") this.updates.last = Date.now();
    if (op === "state") return this.state(host);
    if (op === "connect") {
      s.managed[host] = true;
      if (s.deliveryFolder) n.changed();
      this.store.save();
      return this.state(host);
    }
    check(s.managed[host] && context === this.context, "工作区已变化，请刷新");
    if (op === "detail" && f.kind === "watchInbox")
      return this.store.waitForInbox(f.value);
    if (op === "detail") return this.detail(f);
    const p = this.group(f.project);
    const group = () => {
      check(p && p.revision === f.revision, "项目已变化，请刷新");
      return p.id;
    };
    switch (op) {
      case "disconnect":
        s.managed[host] = false;
        if (s.deliveryFolder) n.changed();
        this.context = id();
        break;
      case "profile": {
        const value = {
          id: n.me.id,
          name: f.name.trim(),
          broName: f.broName.trim(),
        };
        check(person(value), "请填写姓名和布洛名，每项最多 24 字");
        if (!person(n.me) && f.kind === "onboarding") s.setupStep = 2;
        Object.assign(n.me, value);
        l.visible = f.visible === "true";
        for (const g of l.projects.filter((g) => g.ownerID === n.me.id))
          Object.assign(
            g.members.find((a) => a.id === n.me.id),
            value,
          );
        if (n.server) n.advertise();
        else await n.start(n.local);
        n.changed();
        break;
      }
      case "network":
        l.running = enabled;
        if (enabled) await n.start(n.local);
        else n.stop();
        break;
      case "pause":
        s.paused = enabled;
        if (s.deliveryFolder) n.changed();
        break;
      case "provider":
        check(Object.hasOwn(adapters, f.provider));
        if (f.kind === "test") await this.model(f.provider);
        else s.provider = f.provider;
        break;
      case "update":
        if (f.kind === "documentInbox") {
          if (enabled) {
            check(f.confirmed === "true", "请先确认收件文件夹");
            s.deliveryFolder = deliveryFolder(f.value);
          } else delete s.deliveryFolder;
          n.changed();
          break;
        }
        if (f.kind === "sendDocument") {
          check(f.confirmed === "true" && uuid(m) && uuid(f.previous));
          validateDocument(f.title, f.answer);
          return this.chat(
            host,
            "delivery:" + f.previous,
            "ask",
            {
              mode: "direct",
              requestId: f.previous,
              questions: [
                { id: "bro." + m, question: f.answer, documentTitle: f.title },
              ],
            },
            5000,
          );
        }
        if (f.kind === "setupBasics") {
          check(
            s.setupStep === 2 && person(n.me) && f.confirmed === "true",
            "请重新打开引导",
          );
          const entries = [
            ["job", f.value?.trim()],
            ["skills", f.summary?.trim()],
            ["time", enabled],
          ];
          const chosen = entries.filter(([, value]) => value);
          check(
            chosen.every(
              ([k, v]) => !s.fields[k] && (k === "time" || v.length <= 1000),
            ),
            "资料有变化，请在共享授权里调整",
          );
          for (const [key, v] of chosen)
            s.fields[key] = {
              value: key === "time" ? "" : v,
              audience: "all",
              members: {},
            };
          s.setupStep = 3;
          break;
        }
        if (f.kind === "setupDone") {
          delete s.setupStep;
          break;
        }
        if (f.kind === "notifications") {
          s.notifications = enabled;
          break;
        }
        if (f.kind === "readMessages") {
          const seen = new Set(f.value.split(",").filter(uuid));
          for (const row of s.logs) if (seen.has(row.unread)) delete row.unread;
          break;
        }
        if (
          [
            "historyAlias",
            "historySimulate",
            "historyRead",
            "historyCorrect",
            "historyPick",
            "historyRefresh",
            "historyAttach",
            "historyContacts",
            "historyDetach",
          ].includes(f.kind)
        )
          return manageSources(this, host, f);
        if (f.kind?.startsWith("history")) return manageHistory(this, host, f);
        if (f.kind === "editing") return {};
        check(this.updates, "请重新启动独立插件");
        await this.updates.manage(host, f);
        return this.state(host);
      case "personal": {
        check(
          Object.hasOwn(fields, f.kind) &&
            ["none", "all", "selected"].includes(f.audience),
        );
        const members = {};
        if (f.audience === "selected")
          for (const key of f.members.split(",")) {
            check(uuid(key) && l.links[key]?.bindingID);
            members[key] = l.links[key].bindingID;
          }
        const w = m && this.waiting.get(m);
        if (m)
          check(
            w?.valid() &&
              w.setup === f.kind &&
              w.original === s.fields[f.kind] &&
              members[w.requester] &&
              (Object.keys(members).length === 1 ||
                f.value === w.original?.value) &&
              Object.keys(members).every(
                (key) =>
                  key === w.requester ||
                  w.original?.members?.[key] === members[key],
              ) &&
              Object.entries(w.original?.members || {}).every(
                ([key, binding]) =>
                  l.links[key]?.bindingID !== binding ||
                  members[key] === binding,
              ),
            "问题已过期或联系人已变化",
          );
        check(
          ["device", "time"].includes(f.kind) ||
            f.audience === "none" ||
            (f.value?.trim() &&
              f.value.length <= (f.kind === "knowledge" ? 4000 : 1000)),
          "请填写允许提供的内容",
        );
        s.fields[f.kind] = { members, value: f.value, audience: f.audience };
        for (const pending of this.waiting.values()) {
          if (pending.setup !== f.kind) continue;
          if (f.audience === "all" || members[pending.requester])
            pending.finish(pending.valid());
          else pending.original = s.fields[f.kind];
        }
        break;
      }
      case "makeCode":
        await n.codes.make();
        break;
      case "useCode":
        await n.codes.use(f.code);
        break;
      case "cancelCode":
        n.codes.cancel();
        break;
      case "approveCode":
        n.approveCode(m);
        break;
      case "bind":
        n.connect(n.near.get(m));
        break;
      case "confirm":
        n.confirm(m, f.code);
        break;
      case "refuse": {
        const r = n.requests.find((r) => r.id === m);
        check(r);
        r.send("declined");
        r.socket.end();
        break;
      }
      case "unbind":
        check(uuid(m) && l.links[m]?.bindingID);
        n.unbind(m);
        n.changed();
        break;
      case "project":
        check(
          line(f.project, 48) && !s.local.includes(f.project),
          "项目名重复或无效",
        );
        s.local.push(f.project);
        break;
      case "leaveAndRemove":
      case "deleteProject": {
        const name = f.project;
        check(
          f.confirmed === "true" && s.local.includes(name),
          "请确认要删除的项目",
        );
        if (op === "leaveAndRemove") {
          group();
          check(
            p.ownerID !== n.me.id && p.memberships[n.me.id],
            "只能退出自己加入的项目",
          );
        } else check(!p || p.ownerID === n.me.id, "只能删除自己创建的项目");
        check(
          !this.importing && !this.jobs?.size,
          "正在处理项目记忆，请稍后再试",
        );
        check(
          f.version === this.deletionInfo(name, p).deleteVersion,
          "项目已变化，请刷新后重新确认",
        );
        this.store.removeProjectData(name, p?.id);
        this.deletionKeys.delete(name);
        if (p) n.remove(p.id, n.me.id);
        break;
      }
      case "invite": {
        check(
          person(n.me) &&
            s.local.includes(f.project) &&
            uuid(m) &&
            l.links[m]?.bindingID,
        );
        n.invite(p ? group() : n.create(f.project).id, m);
        break;
      }
      case "accept": {
        const offer = l.invites.find((i) => i.id === m && i.incoming);
        check(
          f.confirmed === "true" &&
            offer &&
            offer.projectID === f.groupID &&
            offer.name === f.project &&
            l.links[offer.member]?.bindingID,
          "请在项目邀请中核对项目和邀请人，再确认加入",
        );
        n.decide(m, op);
        break;
      }
      case "withdraw":
      case "decline":
        n.decide(m, op);
        break;
      case "removeMember":
      case "stopProject":
      case "leaveProject": {
        const pid = group();
        check(
          (op === "leaveProject") === (p.ownerID !== n.me.id) &&
            (op !== "removeMember" || m !== n.me.id),
        );
        n.remove(pid, op === "removeMember" ? m : n.me.id);
        break;
      }
      case "auto":
        s.auto[group()] = enabled;
        break;
      case "policy": {
        const { work, other, files, personal, purpose } = f;
        check(
          ["manual", "review", "automatic"].includes(work) &&
            [other, files, personal].every((v) => ["deny", "ask"].includes(v)),
        );
        s.policies[group()] = { work, other, files, personal, purpose };
        break;
      }
      case "index":
      case "saveNote":
      case "deleteNote":
        this.store.edit(op, f);
        break;
      case "revokeShare": {
        const g = s.shares.find((a) => a.id === m);
        check(g);
        g.revoked = true;
        break;
      }
      case "share": {
        const pid = group(),
          doc = s.notes.find((a) => a.id === m),
          member = f.member;
        check(
          doc &&
            doc.project === f.project &&
            doc.version === f.version &&
            this.store.unchanged(doc) &&
            f.excerpt.trim() &&
            this.store.body(doc).includes(f.excerpt),
          "请只分享当前版本原文",
        );
        const target = p.members.find((a) => a.id === member);
        check(member === "all" || (target && member !== n.me.id));
        const old = s.shares.find((g) => g.id === f.previous);
        check(!f.previous || old?.document === m);
        check(
          !s.shares.some(
            (g) =>
              g !== old &&
              g.document === m &&
              this.active(g) &&
              (member === "all" || g.member === "all" || member === g.member),
          ),
          "已有共享",
        );
        if (old) old.revoked = true;
        s.shares.unshift({
          type: "share",
          id: id(),
          pid,
          document: m,
          title: doc.title,
          member,
          members: member === "all" ? { ...p.memberships } : undefined,
          recipient: target?.name || "授权时的项目成员",
          level: "指定摘录",
          project: f.project,
          version: f.version,
          owner: p.memberships[n.me.id],
          membership: p.memberships[member],
          excerpt: f.excerpt,
          date: now(),
        });
        break;
      }
      case "reject":
      case "reply": {
        const w = this.waiting.get(m);
        if (op === "reply" && w?.setup === "permission") {
          check(w.valid() && f.kind === "permission");
          if (f.id && f.answer === "choose") {
            w.finish("choose");
            break;
          }
          const g = n.project(w.pid),
            d = g && sources(s, label(g)).find((x) => x.id === f.value);
          check(
            d &&
              d.version === f.version &&
              w.options.some((o) => o.id === d.id && o.version === d.version) &&
              g.memberships[w.requester],
            "资料或成员已变化",
          );
          if (enabled)
            authorize(this, d, g, [
              ...new Set([
                ...g.members
                  .filter(
                    (x) => x.id !== n.me.id && permitted(d, g, x.id, n.me.id),
                  )
                  .map((x) => x.id),
                w.requester,
              ]),
            ]);
          w.finish(d.id);
          break;
        }
        const value = w?.setup
          ? w.setup === "folder" &&
            f.kind === "folder" &&
            f.body?.length <= 12000 &&
            f.body
          : f.answer;
        check(
          w && w.valid() && (op === "reject" || (value && value.trim())),
          "请求已过期或授权已变化",
        );
        if (op === "reply" && w.setup === "folder" && f.groupID) {
          const memory = s.memories?.[f.groupID];
          check(
            memory && memory.version === f.version,
            "记忆已更新或移除，请重新确认",
          );
          w.memoryName = memory.project;
        }
        w.finish(op === "reply" ? value : null);
        break;
      }
      default:
        throw Error("此操作不可用");
    }
    this.store.save();
    for (const w of this.waiting.values()) if (!w.valid()) w.finish(null);
    return this.state(host);
  }
}
