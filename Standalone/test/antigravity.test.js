import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { bind, temp } from "./helpers.js";
import { openService } from "../service.js";
import { retrieve, syncSource } from "../sources.js";
import { matchMemory } from "../history.js";

test("Antigravity 项目归属、导入确认、原话检索、回退、增量整理及混合来源删除", async (t) => {
  const home = temp(t),
    root = path.join(home, "antigravity"),
    configs = path.join(home, "config/projects");
  const previous = process.env.BRO_GEMINI_HOME;
  process.env.BRO_GEMINI_HOME = home;
  t.after(() => {
    if (previous === undefined) delete process.env.BRO_GEMINI_HOME;
    else process.env.BRO_GEMINI_HOME = previous;
  });
  fs.mkdirSync(root);
  fs.mkdirSync(configs, { recursive: true });
  for (const id of ["book", "empty", "default-cli-project", "widget"])
    fs.writeFileSync(
      path.join(configs, id + ".json"),
      JSON.stringify({
        id,
        name: id === "book" ? "图书馆" : id,
        sidecar: id === "widget" ? {} : undefined,
      }),
    );
  fs.writeFileSync(path.join(configs, "partial.json"), "{");
  const database = path.join(root, "conversation_summaries.db");
  const db = new DatabaseSync(database);
  db.exec(
    "CREATE TABLE conversation_summaries(conversation_id,project_id,title,parent_conversation_id,source,last_modified_time);CREATE TABLE conversations_fts(conversation_id,archived)",
  );
  const file = (id) =>
    path.join(root, "brain", id, ".system_generated/logs/transcript.jsonl");
  for (const id of ["main", "archive", "agent", "cli", "unrelated"]) {
    db.prepare("insert into conversation_summaries values(?,?,?,?,?,1)").run(
      id,
      id === "unrelated" ? "other" : "book",
      id,
      id === "agent" ? "main" : "",
      id === "cli" ? "CLI" : "",
    );
    db.prepare("insert into conversations_fts values(?,?)").run(
      id,
      Number(id === "archive"),
    );
    fs.mkdirSync(path.dirname(file(id)), { recursive: true });
    fs.writeFileSync(
      file(id),
      JSON.stringify({ type: "USER_INPUT", content: "不可读" }),
    );
  }
  db.close();
  const step = (step_index, type, content, extra) =>
    JSON.stringify({ step_index, type, content, ...extra }) + "\n";
  fs.writeFileSync(
    file("main"),
    step(0, "USER_INPUT", "<USER_REQUEST>新书进展</USER_REQUEST>不可读") +
      step(1, "PLANNER_RESPONSE", "已完成旧方案") +
      step(1, "GENERIC", "工具输出不可读") +
      step(2, "PLANNER_RESPONSE", "不可读", { tool_calls: [{}] }) +
      step(3, "USER_INPUT", "password=不可读") +
      step(4, "PLANNER_RESPONSE", "插图已确认", { thinking: "不可读" }),
  );
  const dir = temp(t);
  const w = await openService(dir, "antigravity", true, () =>
    assert.fail("不应调用模型"),
  );
  t.after(() => w.net.stop());
  const edit = (op, fields) =>
    w.control("antigravity", { op, context: w.context, fields });
  const request = (kind, f) => edit("update", { kind, ...f });
  const list = () => request("historyList", { display: "antigravity" });
  await assert.rejects(list);
  await edit("connect");
  const { projects, threads } = await list();
  assert.equal(projects.length, 2);
  assert.deepEqual(threads, []);
  const { id, count } = projects.find((x) => x.name === "图书馆");
  assert.equal(count, 1);
  const project = "新书",
    spec = { id, project, confirmed: "true", audience: "all" };
  await assert.rejects(request("historyImport", { id, project }));
  const imported = await request("historyImport", spec);
  assert.equal(imported.count, 1);
  const view = await request("historyView", { id });
  assert.match(view.body, /插图已确认/);
  assert.equal(view.threads[0].count, 2);
  const quoted = await request("historyQuote", { id, answer: "插图" });
  assert.match(quoted.body, /插图已确认/);
  const full = await request("historyThread", { id: view.threads[0].id });
  assert.match(full.body, /新书进展/);
  assert.doesNotMatch(view.body + full.body, /旧方案|不可读/);
  // 导入后才绑定，无需同名项目或入组，未选中的资料保持私有。
  await edit("profile", { name: "乙", broName: "乙的布洛", visible: "true" });
  const a = await openService(temp(t), "codex", true);
  t.after(() => a.net.stop());
  await a.control("codex", { op: "connect" });
  await a.control("codex", {
    op: "profile",
    context: a.context,
    fields: { name: "甲", broName: "甲的布洛", visible: "true" },
  });
  await edit("project", { project: "内部项目" });
  await bind(a.net, w.net);
  const ask = (text) => a.net.ask(w.net.me.id, null, text);
  const range = await ask("有哪些项目可以聊？");
  assert.match(range.text, /新书/);
  assert.doesNotMatch(range.text, /内部项目/);
  let prompt;
  w.model = async (_, p) => {
    prompt = p;
    return JSON.stringify({
      scope: "project",
      use: [],
      answer: "插图已确认",
      action: "answer",
    });
  };
  assert.equal((await ask("新书项目的进度怎么样？")).text, "插图已确认");
  assert.match(prompt, /插图已确认/);
  assert.doesNotMatch(prompt, /不可读|内部项目/);
  assert.equal(w.waiting.size, 0);
  let resume;
  const during = new Promise((resolve) => {
    w.model = () =>
      new Promise((r) => {
        resume = r;
        resolve();
      });
  });
  const pending = ask("新书最近完成了什么？");
  await during;
  await request("historyAttach", {
    ...spec,
    version: imported.version,
    audience: "none",
  });
  resume(
    JSON.stringify({
      scope: "project",
      use: [],
      answer: "不应发送",
      action: "answer",
    }),
  );
  assert.equal((await pending).status, "denied");
  assert.doesNotMatch((await ask("你那边有什么项目？")).text, /新书/);
  await assert.rejects(request("historyContacts", { ...spec, version: "old" }));
  await request("historyContacts", { ...spec, version: imported.version });
  assert.match((await ask("你那边有什么项目？")).text, /新书/);
  await request("historyAttach", {
    ...spec,
    version: imported.version,
    enabled: "true",
  });
  await Promise.all(w.jobs.values());
  const d = w.s.memories[id],
    source = w.state("antigravity").projects[0].sources[0];
  assert.equal(source.type, "Antigravity 项目");
  assert.deepEqual(source.members, []);
  const digest = await retrieve(w, d, "historyDigest");
  fs.appendFileSync(file("main"), step(5, "PLANNER_RESPONSE", "书签已上线"));
  await syncSource(w, d);
  const delta = await retrieve(w, d, "historyDigest", "", digest.current);
  assert.match(delta.body, /书签已上线/);
  assert.doesNotMatch(delta.body, /插图已确认/);
  const other = "p" + "0".repeat(64);
  w.s.memories[other] = { id: other, project };
  const memory = (key) => path.join(dir, "CodexMemory", key + ".json");
  fs.writeFileSync(memory(other), "{}");
  assert.equal(matchMemory(w.s, project, ""), undefined);
  const info = w.state("antigravity").projects.find((x) => x.name === project);
  assert.equal(info.sources.length, 2);
  await edit("deleteProject", {
    project,
    version: info.deleteVersion,
    confirmed: "true",
  });
  assert.deepEqual(w.s.memories, {});
  assert.ok(!fs.existsSync(memory(id)) && !fs.existsSync(memory(other)));
  assert.ok(fs.existsSync(file("main")));
  const empty = await request("historyImport", {
    ...spec,
    id: projects.find((x) => x.name === "empty").id,
  });
  assert.equal(empty.count, 0);
});
