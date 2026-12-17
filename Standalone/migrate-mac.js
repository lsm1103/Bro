// 仅供已退出旧客户端、尚无纯插件工作区的本机账户手动执行。
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { createECDH, createPrivateKey } from "node:crypto";
import { DatabaseSync } from "node:sqlite";
import { isDeepStrictEqual as same } from "node:util";
import { Store, atomic } from "./store.js";
import { check, identity, verify, statement, pin } from "./identity.js";
import { person, validCard } from "./ledger.js";

process.umask(0o077);
const root = path.join(os.homedir(), "Library/Application Support");
const base = path.join(root, "Bro"),
  old = path.join(root, "TongZhuo/Workspace");
const dest = path.join(base, "Standalone");
check(
  process.platform === "darwin" && !fs.existsSync(dest),
  "仅允许迁入空白的默认工作区",
);
const source = path.join(old, "TongZhuo.sqlite3");
function idle() {
  const processes = execFileSync("/bin/ps", ["-axo", "comm="], {
    encoding: "utf8",
  });
  check(
    !/\.app\/Contents\/MacOS\/(Bro|布洛)$/m.test(processes),
    "请先退出旧客户端",
  );
}
idle();
const backups = path.join(base, "MigrationBackups");
fs.mkdirSync(backups, { recursive: true, mode: 0o700 });
const backup = fs.mkdtempSync(path.join(backups, Date.now() + "-"));
execFileSync(
  "/usr/bin/sqlite3",
  ["-readonly", source, ".backup snapshot.sqlite3"],
  { cwd: backup },
);
const db = new DatabaseSync(path.join(backup, "snapshot.sqlite3"), {
  readOnly: true,
});
check(db.prepare("pragma integrity_check").get().integrity_check === "ok");
const read = (r) => JSON.parse(Buffer.from(r.payload).toString());
const get = (k) =>
  read(db.prepare("select payload from settings where id=?").get(k));
const b = get("bro.peers.v1"),
  d = get("bro.directory.v8"),
  w = get("workspace.v1");
check(person(b.me) && d.owner === b.me.id);
check(
  !db
    .prepare("select 1 from grants union all select 1 from knowledge_index")
    .get() &&
    !db
      .prepare(
        "select 1 from settings where id not in ('workspace.v1','bro.directory.v8','bro.peers.v1','bro.lan.v1') and id not like 'team.answer.inbox.v1.%'",
      )
      .get() &&
    [
      b.invitations,
      b.departures,
      b.retiredContacts,
      b.needsDelivery,
      b.decisions,
      d.memories,
    ].every((a) => !Object.keys(a || {}).length),
  "有需要单独处理的授权、文档或待办，已停止迁移",
);
const key = fs.readFileSync(path.join(old, "Peers/Transport/server.key"));
const ec = createECDH("prime256v1");
ec.setPrivateKey(key);
const pt = ec.getPublicKey();
check(pin(pt) === b.pin, "原设备公钥不符");
const pem = createPrivateKey({
  format: "jwk",
  key: {
    kty: "EC",
    crv: "P-256",
    x: pt.subarray(1, 33).toString("base64url"),
    y: pt.subarray(33).toString("base64url"),
    d: key.toString("base64url"),
  },
}).export({ format: "pem", type: "pkcs8" });
atomic(path.join(backup, "server.key"), key);
const stage = path.join(backup, "stage");
const store = new Store(stage),
  s = store.s;
atomic(path.join(stage, "device.pem"), pem);
check((await identity(stage, b.me.id)).pin === b.pin);
s.pin = b.pin;
s.managed = { codex: w.codexManagement === true };
for (const h of w.otherPlugins || [])
  if (["antigravity", "claude"].includes(h)) s.managed[h] = true;
s.paused = d.paused;
s.local = db
  .prepare("select payload from projects")
  .all()
  .map((r) => read(r).name);
const { me, links, projects, rosters, visible, port, awaitingMigration } = b;
Object.assign(s.net, {
  me,
  links,
  projects,
  rosters,
  visible,
  port,
  awaitingMigration,
  running: d.running,
  recent: b.recentInquiries,
});
for (const [m, l] of Object.entries(links))
  check(validCard(l.card) && m === l.card.person.id);
for (const p of projects) {
  const k = p.id,
    a = d.links[k],
    n = rosters[k];
  check(
    p.ownerID === me.id &&
      same(p.memberships, a.memberships) &&
      same(n.body.project, p) &&
      a.name === p.name,
    "项目名单或名称不一致",
  );
  verify(n.key, n.signature, statement(n.body), b.pin);
  for (const m of p.members)
    if (m.id !== me.id)
      check(
        awaitingMigration?.[k]?.includes(m.id)
          ? !links[m.id] && !n.body.cards[m.id]
          : !!links[m.id] && links[m.id].card.pin === n.body.cards[m.id]?.pin,
      );
  s.policies[k] = a.policy;
  s.auto[k] = a.autoConsult;
}
for (const [k, g] of Object.entries(d.grants)) {
  check(
    ["none", "all", "selected"].includes(g.audience) &&
      Object.entries(g.recipients).every(
        ([m, v]) => v && v === links[m]?.bindingID,
      ),
  );
  s.fields[k] = { value: g.value, audience: g.audience, members: g.recipients };
}
function log(a, incoming) {
  check(a.finishedAt, "还有待处理的咨询");
  return {
    id: a.id,
    date: a.createdAt + 978307200,
    person: incoming ? a.requesterName : a.recipient,
    project: a.project,
    question: a.question,
    direction: incoming ? "in" : "out",
    status: incoming ? a.state : a.outcome,
    answer: a.answer,
    draft: a.draft,
    material: a.sourceText,
  };
}
s.logs = [
  ...db
    .prepare(
      "select payload from settings where id like 'team.answer.inbox.v1.%'",
    )
    .all()
    .map((r) => log(read(r), true)),
  ...db
    .prepare("select payload from audits")
    .all()
    .map((r) => log(read(r), false)),
].sort((a, b) => b.date - a.date);
db.close();
store.save();
check(
  same(JSON.parse(fs.readFileSync(store.file)), JSON.parse(JSON.stringify(s))),
);
idle();
check(!fs.existsSync(dest));
fs.renameSync(stage, dest);
console.log(
  "迁移校验通过，备份位于",
  backup,
  "联系人",
  Object.keys(links).length,
  "项目",
  projects.length,
  "授权",
  Object.keys(s.fields).length,
  "记录",
  s.logs.length,
);
