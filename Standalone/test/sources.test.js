import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { openService } from "../service.js";
import { syncSource } from "../sources.js";
import { temp, bind, invite, wait } from "./helpers.js";

async function setup(t) {
  const prompts = [];
  const model = async (_, prompt) => {
    prompts.push(prompt);
    if (prompt.startsWith("整理"))
      return JSON.stringify({
        overview: "图书馆",
        tasks: [{ name: "索引", status: "待验收" }],
      });
    if (prompt.includes("只判断问题"))
      return JSON.stringify({ scope: "folder", project: 0, fields: [] });
    const data = JSON.parse(prompt.split("\n").at(-1));
    return JSON.stringify({
      scope: "project",
      action: "answer",
      use: [],
      answer: data.context
        ? "追问了索引"
        : data.material.includes("复核")
          ? "复核完成"
          : "索引待验收",
    });
  };
  async function start(name) {
    const w = await openService(temp(t), "codex", true, model);
    t.after(() => w.net.stop());
    w.edit = (op, fields) =>
      w.control("codex", { context: w.context, op, fields });
    await w.edit("connect");
    await w.edit("profile", { name, broName: name, visible: "true" });
    return w;
  }
  const a = await start("甲"),
    b = await start("乙");
  await bind(a.net, b.net);
  const p = b.net.create("图书馆");
  await invite(b.net, a.net, p);
  const act = (kind, f = {}) =>
    b.edit("update", {
      project: p.name,
      revision: p.revision,
      confirmed: "true",
      kind,
      ...f,
    });
  const dir = temp(t),
    file = path.join(dir, "索引.md");
  fs.writeFileSync(file, "索引开发完成，尚未验收");
  fs.writeFileSync(path.join(dir, "口令.md"), "password=不可分享");
  fs.writeFileSync(path.join(dir, ".保密.md"), "不可分享");
  const attach = async (members) => {
    await act("historyAttach", {
      display: "folder",
      value: dir,
      enabled: "true",
      primary: "true",
      members,
    });
    await Promise.all(b.jobs.values());
    return b.s.inputs[0];
  };
  return { a, b, p, act, attach, file, prompts, start };
}
test("离线模拟遵守权限，点名授权、增量更新和撤销不影响原文件", async (t) => {
  const { a, b, p, act, attach, file, prompts } = await setup(t);
  const member = a.net.me.id,
    d = await attach("");
  assert.equal(d.count, 1);
  assert.match(d.brief, /待验收/);
  const simulate = () =>
    act("historySimulate", { member, answer: "进展如何？" });
  assert.match((await simulate()).answer, /暂时没有/);
  assert.equal(b.s.logs.length, 0);
  const response = a.net.ask(b.net.me.id, p.id, "最近进度？");
  await wait(() => b.waiting.size);
  const l = b.s.logs[0];
  assert.equal(l.setup, "permission");
  await b.edit("reply", {
    id: l.id,
    kind: "permission",
    enabled: "true",
    value: d.id,
    version: d.version,
  });
  assert.match((await response).text, /待验收/);
  const version = d.version;
  await syncSource(b, d);
  assert.equal(version, d.version);
  fs.writeFileSync(file, "复核完成");
  await syncSource(b, d);
  assert.notEqual(d.version, version);
  assert.equal((await simulate()).answer, "复核完成");
  assert.equal(b.s.logs.length, 1);
  assert.ok(!prompts.join("").includes("不可分享"));
  await act("historyAttach", { id: d.id, version: d.version, members: "" });
  assert.match((await simulate()).answer, /暂时没有/);
  await act("historyDetach", { id: d.id, version: d.version });
  assert.equal(b.s.inputs.length, 0);
  assert.ok(fs.existsSync(file));
});
test("显式别名、同会话追问、独立项目不混用，新成员不会继承授权", async (t) => {
  const { a, b, p, act, attach, prompts, start } = await setup(t);
  await attach(a.net.me.id);
  await b.edit("project", { project: "独立课程" });
  await assert.rejects(act("historyAlias", { value: "独立课程" }));
  await act("historyAlias", { value: "阅览室" });
  const m = b.net.me.id;
  assert.match((await a.net.ask(m, null, "阅览室进度？")).text, /索引/);
  assert.match((await a.net.ask(m, p.id, "独立课程进展")).text, /不一致/);
  const ask = async (question, scope = "窗口一") =>
    a.chat(
      "codex",
      scope,
      "ask",
      {
        requestId: question,
        project: p.name,
        mode: "direct",
        questions: [{ id: "bro." + m, question }],
      },
      3000,
    );
  assert.match((await ask("列出需求")).replies[0].text, /待验收/);
  assert.match((await ask("第一个呢")).replies[0].text, /追问/);
  assert.doesNotMatch(
    (await ask("第一个呢", "窗口二")).replies[0].text,
    /追问/,
  );
  assert.ok(
    prompts.some((x) => x.includes("列出需求") && x.includes("第一个呢")),
  );
  const c = await start("丙");
  await bind(c.net, b.net);
  await invite(b.net, c.net, p);
  const check = (member) =>
    act("historySimulate", { member, answer: "列出需求" });
  assert.match((await check(c.net.me.id)).answer, /暂时没有/);
  assert.match((await check(a.net.me.id)).answer, /待验收/);
});
test("延迟审核保留原轮次，单次许可不变成长期授权", async (t) => {
  const { a, b, p, attach } = await setup(t),
    d = await attach("");
  const ticket = await a.chat(
    "codex",
    "窗口",
    "ask",
    {
      requestId: "原问题",
      project: p.name,
      mode: "direct",
      questions: [{ id: "bro." + b.net.me.id, question: "进展？" }],
    },
    2500,
  );
  assert.equal(ticket.delivery, "review");
  const l = b.s.logs[0];
  assert.ok(l.expiry - l.date > 3500);
  await b.edit("reply", {
    id: l.id,
    kind: "permission",
    value: d.id,
    version: d.version,
  });
  await wait(() => !a.s.sessions[0].turns[0].pending);
  assert.match(
    (await a.chat("codex", "窗口", "thread", ticket)).replies[0].text,
    /索引/,
  );
  assert.deepEqual(d.access, {});
});
test("项目概览跨对话与知识摘录，新增消息增量整理，移出对话即停用", async (t) => {
  const { DatabaseSync } = await import("node:sqlite");
  // Windows 必须先关闭 SQLite，才能清理临时目录。
  let db;
  t.after(() => db?.close());
  const home = temp(t),
    sessions = path.join(home, "sessions");
  fs.mkdirSync(sessions);
  const saved = process.env.CODEX_HOME;
  process.env.CODEX_HOME = home;
  db = new DatabaseSync(path.join(home, "state_5.sqlite"));
  t.after(() => {
    if (saved === undefined) delete process.env.CODEX_HOME;
    else process.env.CODEX_HOME = saved;
  });
  db.exec(
    "create table projects(id,name,position);create table project_roots(project_id,path);create table threads(id,title,rollout_path,cwd,project_id,archived,source,updated_at);insert into projects values('alpha','资料库',1),('beta','课程',2)",
  );
  const file = (id) => path.join(sessions, id + ".jsonl");
  function append(id, text) {
    fs.appendFileSync(
      file(id),
      JSON.stringify({
        type: "response_item",
        payload: {
          type: "message",
          role: "assistant",
          content: [{ type: "output_text", text }],
        },
      }) + "\n",
    );
  }
  for (const [key, text] of [
    ["a", "新书收录完成"],
    ["b", "登记功能开发中"],
    ["c", "课程私有内容"],
  ]) {
    db.prepare("insert into threads values(?,?,?,?,?,0,'desktop',1)").run(
      key,
      key,
      file(key),
      home,
      key === "c" ? "beta" : "alpha",
    );
    append(key, text);
  }
  const { zstdCompressSync } = await import("node:zlib");
  if (zstdCompressSync) {
    fs.writeFileSync(
      file("b") + ".zst",
      zstdCompressSync(fs.readFileSync(file("b"))),
    );
    fs.unlinkSync(file("b"));
  }
  const { a, b, p, act, prompts } = await setup(t);
  const spec = { id: (await act("historyList")).projects[0].id };
  const doc = await act("historyImport", spec);
  await act("historyAttach", {
    ...spec,
    version: doc.version,
    members: a.net.me.id,
    primary: "true",
    enabled: "true",
  });
  await Promise.all(b.jobs.values());
  const d = b.s.memories[spec.id];
  assert.ok(d.brief);
  const note = (
    await b.edit("saveNote", {
      project: p.name,
      title: "计划",
      body: "验收推迟两天",
    })
  ).knowledge[0];
  await b.edit("share", {
    project: p.name,
    revision: p.revision,
    id: note.id,
    version: note.version,
    member: a.net.me.id,
    excerpt: "验收推迟两天",
  });
  const sim = () =>
    act("historySimulate", { member: a.net.me.id, answer: "正在做哪些需求？" });
  const first = await sim();
  assert.ok(first.previous);
  for (const text of ["新书收录完成", "登记功能开发中", "验收推迟两天"])
    assert.ok(prompts.at(-1).includes(text));
  const next = await act("historySimulate", {
    member: a.net.me.id,
    answer: "第一项呢？",
    previous: first.previous,
  });
  assert.match(next.answer, /追问/);
  assert.equal(b.s.logs.length, 0);
  append("a", "复核明细");
  await syncSource(b, d);
  assert.ok(prompts.at(-1).includes("复核明细"));
  assert.ok(!prompts.at(-1).includes("登记功能开发中"));
  db.exec("update threads set project_id='beta' where id='b'");
  await sim();
  assert.ok(!prompts.at(-1).includes("登记功能开发中"));
  assert.ok(!prompts.join("").includes("课程私有内容"));
  await act("historyAttach", {
    display: "thread",
    title: "另选单条",
    value: "c",
    members: "",
  });
  await Promise.all(b.jobs.values());
  assert.equal(b.s.inputs[0].count, 1);
  await sim();
  assert.ok(!prompts.at(-1).includes("课程私有内容"));
});
