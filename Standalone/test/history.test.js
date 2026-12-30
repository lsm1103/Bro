import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { temp, bind, invite, wait } from "./helpers.js";
import { execFileSync } from "node:child_process";
import { openService } from "../service.js";
test("只读 Codex 目录，本机记忆优先，缺失信息回查原文，授权与项目成员及版本绑定", async (t) => {
  // Windows 在 SQLite 文件仍被占用时无法删除目录。先释放资源，再执行 temp 的清理。
  let db, a, b;
  t.after(() => {
    a?.net.stop();
    b?.net.stop();
    db?.close();
  });
  const base = temp(t),
    home = path.join(base, "codex"),
    sessions = path.join(home, "sessions");
  fs.mkdirSync(sessions, { recursive: true });
  const before = process.env.CODEX_HOME;
  process.env.CODEX_HOME = home;
  t.after(() => {
    if (before === undefined) delete process.env.CODEX_HOME;
    else process.env.CODEX_HOME = before;
  });
  db = new DatabaseSync(path.join(home, "state_5.sqlite"));
  db.exec(
    "create table projects(id,name,position);create table project_roots(project_id,path);create table threads(id,title,rollout_path,cwd,project_id,archived,source,updated_at);insert into projects values('book','新书',1),('other','另一个项目',2);insert into project_roots values('book','/book')",
  );
  function add(id, pid, lines) {
    const file = path.join(sessions, "rollout-" + id + ".jsonl");
    db.prepare("insert into threads values(?,?,?,?,?,0,'vscode',1)").run(
      id,
      id,
      file,
      "/book",
      pid,
    );
    fs.writeFileSync(
      file,
      lines
        .map(([role, text]) =>
          JSON.stringify({
            type: "response_item",
            payload: {
              type: "message",
              role,
              content: [
                { type: role === "user" ? "input_text" : "output_text", text },
              ],
            },
          }),
        )
        .join("\n"),
    );
  }
  add("thread1", null, [
    ["user", "新书印刷需求"],
    ["assistant", "印刷厂识别码为紫藤九号"],
    ["assistant", "已确认印刷周五完成"],
    ["developer", "隐藏文本"],
    ["user", "token=不可分享"],
  ]);
  add("thread2", "book", [
    ["user", "检查插图"],
    ["assistant", "插图已完成"],
  ]);
  add("thread3", "other", [
    ["user", "不应出现"],
    ["assistant", "其他项目专属"],
  ]);
  const prompts = [];
  b = await openService(
    path.join(base, "b"),
    "codex",
    true,
    async (_, prompt) => {
      if (prompt.includes("只判断问题"))
        return JSON.stringify({ scope: "folder", fields: [], project: 0 });
      prompts.push(prompt);
      const found = prompt.includes("紫藤九号");
      return JSON.stringify({
        scope: "project",
        use: [],
        action: found ? "answer" : "partial",
        answer: found ? "编号是紫藤九号" : "资料不足",
      });
    },
  );
  a = await openService(path.join(base, "a"), "codex", true);
  const edit = (s, op, fields = {}) =>
    s.control("codex", { op, fields, context: s.context });
  for (const [s, name] of [
    [a, "甲"],
    [b, "乙"],
  ]) {
    await edit(s, "connect");
    await edit(s, "profile", {
      name,
      broName: name + "的布洛",
      visible: "true",
    });
  }
  const request = (kind, f = {}) => edit(b, "update", { kind, ...f });
  const list = await request("historyList");
  assert.equal(list.projects[0].count, 2);
  const id = list.projects[0].id;
  const spec = { id, project: "新书", confirmed: "true" };
  await assert.rejects(
    request("historyImport", { ...spec, confirmed: "false" }),
  );
  const doc = await request("historyImport", spec);
  assert.equal(doc.count, 2);
  const view = await request("historyView", { id });
  assert.match(view.body, /对话索引/);
  assert.doesNotMatch(view.body, /紫藤九号|隐藏文本|不可分享|其他项目专属/);
  assert.match(
    (await request("historyThread", { id: "thread1", answer: "识别码" })).body,
    /紫藤九号/,
  );
  assert.ok(!JSON.stringify(b.state("codex")).includes("插图已完成"));
  await bind(a.net, b.net);
  const oneTime = a.net.ask(b.net.me.id, null, "新书的印刷厂识别码是什么？");
  await wait(() => b.waiting.size);
  const log = b.detail({ id: b.s.logs[0].id, kind: "in" });
  assert.equal(log.suggestedMemory.id, id);
  assert.equal(prompts.length, 0);
  const preview = await request("historyPreview", {
    id,
    version: doc.version,
    answer: log.question,
  });
  assert.ok(preview.body.length);
  assert.equal(prompts.length, 0);
  await assert.rejects(
    edit(b, "reply", {
      id: log.id,
      kind: "folder",
      groupID: id,
      version: "旧版",
      body: preview.body,
    }),
  );
  await edit(b, "reject", { id: log.id });
  assert.match((await oneTime).text, /暂时没有/);
  assert.equal(prompts.length, 0);
  const p = b.net.create("新书");
  await invite(b.net, a.net, p);
  await request("historyAuto", {
    ...spec,
    version: doc.version,
    revision: p.revision,
    enabled: "true",
  });
  const answer = await a.net.ask(b.net.me.id, p.id, "印刷厂识别码是什么？");
  assert.equal(answer.text, "编号是紫藤九号");
  assert.equal(prompts.length, 2);
  assert.ok(!prompts[0].includes("紫藤九号"));
  assert.ok(prompts[1].includes("紫藤九号"));
  assert.ok(!prompts.join("").includes("不可分享"));
  await request("historyPreview", {
    id,
    version: doc.version,
    answer: "印刷厂",
  });
  assert.equal((await request("historySaved")).projects[0].enabled, true);
  const routed = await a.net.ask(
    b.net.me.id,
    null,
    "新书的印刷厂识别码是什么？",
  );
  assert.equal(routed.text, "编号是紫藤九号");
  assert.equal(b.waiting.size, 0);
  db.exec("update threads set project_id='other' where id='thread1'");
  assert.equal(
    (await request("historyQuote", { id, answer: "识别码" })).body,
    "",
  );
  await request("historyImport", spec);
  assert.equal((await request("historySaved")).projects[0].enabled, false);
  await request("historyForget", spec);
  assert.equal((await request("historySaved")).projects.length, 0);
  await request("historyImport", spec);
  const project = b.state("codex").projects[0];
  assert.equal(project.hasMemory, true);
  await edit(b, "deleteProject", {
    project: project.name,
    version: project.deleteVersion,
    confirmed: "true",
  });
  assert.equal((await request("historySaved")).projects.length, 0);
  assert.ok(!fs.existsSync(path.join(base, "b", "CodexMemory", id + ".json")));
  assert.ok(fs.existsSync(path.join(sessions, "rollout-thread1.jsonl")));
});

test(
  "读取带 Windows 扩展路径前缀的 Codex 对话",
  { skip: process.platform !== "win32" },
  (t) => {
    const base = temp(t),
      home = path.join(base, "codex"),
      sessions = path.join(home, "sessions"),
      memory = path.join(base, "memory");
    fs.mkdirSync(sessions, { recursive: true });
    const db = new DatabaseSync(path.join(home, "state_5.sqlite"));
    try {
      db.exec(
        "create table projects(id,name,position);create table project_roots(project_id,path);create table threads(id,title,rollout_path,cwd,project_id,archived,source,updated_at);insert into projects values('synthetic','合成项目',1)",
      );
      const id = "thread-extended";
      const file = path.join(sessions, "rollout-" + id + ".jsonl");
      fs.writeFileSync(
        file,
        JSON.stringify({
          type: "response_item",
          payload: {
            type: "message",
            role: "user",
            content: [{ type: "input_text", text: "合成需求" }],
          },
        }),
      );
      db.prepare(
        "insert into threads(id,title,rollout_path,cwd,project_id,archived,source,updated_at) values(?,?,?,?,?,0,'vscode',1)",
      ).run(id, id, "\\\\?\\" + path.resolve(file), "C:\\work", "synthetic");
      const run = (kind, fields = {}) =>
        JSON.parse(
          execFileSync(
            process.execPath,
            [
              "--no-warnings",
              "-e",
              fs.readFileSync(
                new URL("../../Resources/history.cjs", import.meta.url),
                "utf8",
              ),
            ],
            {
              input: JSON.stringify({ dir: memory, kind, ...fields }),
              encoding: "utf8",
              env: { ...process.env, CODEX_HOME: home },
              windowsHide: true,
            },
          ),
        );
      const list = run("historyList");
      const project = list.projects.find((p) => p.name === "合成项目");
      assert.ok(project);
      const result = run("historyImport", {
        id: project.id,
        project: "合成项目",
        confirmed: "true",
      });
      assert.equal(result.error, undefined);
      assert.equal(result.count, 1);
      assert.equal(result.skipped, 0);
      // 相邻的同名前缀目录仍在授权范围外，即使文件名和对话 ID 都匹配。
      const outside = path.join(home, "sessions-other", path.basename(file));
      fs.mkdirSync(path.dirname(outside));
      fs.copyFileSync(file, outside);
      db.prepare("update threads set rollout_path=? where id=?").run(
        path.toNamespacedPath(outside),
        id,
      );
      assert.match(
        run("historyImport", {
          id: project.id,
          project: "合成项目",
          confirmed: "true",
        }).error,
        /没有可读取的对话正文/,
      );
    } finally {
      db.close();
    }
  },
);
