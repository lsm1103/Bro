import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { temp, bind, wait } from "./helpers.js";
import { openService } from "../service.js";
import { id } from "../identity.js";
import { sidebarMarker } from "../store.js";

async function setup(
  t,
  name,
  model = () => {
    throw Error("模型离线");
  },
) {
  const a = await openService(temp(t), "codex", true, model);
  t.after(() => a.net.stop());
  a.edit = (op, fields) =>
    a.control("codex", { op, fields, context: a.context });
  a.update = (kind, fields) => a.edit("update", { kind, ...fields });
  await a.edit("connect");
  await a.edit("profile", {
    kind: "onboarding",
    name,
    broName: name + "的布洛",
    visible: "true",
  });
  return a;
}

test("首次授权可跳过，问候、范围和模型故障有回复，未读按消息精确清除", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙");
  assert.equal(b.state("codex").setupStep, 2);
  await assert.rejects(b.update("setupBasics", { value: "开发" }));
  await b.update("setupBasics", { confirmed: "true", value: "开发" });
  assert.equal(b.state("codex").setupStep, 3);
  assert.deepEqual(Object.keys(b.s.fields), ["job"]);
  await b.update("setupDone");
  assert.equal(b.state("codex").setupStep, undefined);
  await bind(a.net, b.net);
  const notices = [];
  for (const w of [a, b]) w.notify = (id, kind) => notices.push(kind);
  const ask = async (question) =>
    (
      await a.chat(
        "codex",
        "test",
        "ask",
        {
          requestId: id(),
          mode: "direct",
          questions: [{ id: "bro." + b.net.me.id, question }],
        },
        2000,
      )
    ).replies[0].text;
  assert.match(await ask("你好"), /你好.*乙的布洛/);
  assert.deepEqual(notices, ["incoming", "reply"]);
  const first = b.state("codex").inbox[0];
  assert.equal(a.state("codex").unread, 1);
  assert.match(await ask("你那里有什么项目？"), /没有能向你介绍/);
  assert.match(await ask("你能回答哪些信息？"), /职位和职责/);
  assert.match(await ask("其他事情"), /暂时没能核实/);
  assert.equal(b.state("codex").unread, 4);
  await b.update("readMessages", { value: first.unread });
  const { unread, inbox } = b.state("codex");
  assert.equal(unread, 3);
  assert.ok(!inbox.some((v) => v.id === first.id));
  assert.equal(
    JSON.parse(fs.readFileSync(b.store.file)).logs.filter((v) => v.unread)
      .length,
    3,
  );
  await b.update("notifications", { enabled: "false" });
  assert.equal(b.state("codex").notifications, false);
  await b.update("readMessages", {
    value: inbox.map((v) => v.unread).join(","),
  });
  assert.equal(b.state("codex").unread, 0);
});

test("联系人投递默认关闭，开启后仅在本人选择的目录新建纯文本，重试不重复，替换目录和撤回均阻断", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙"),
    root = temp(t),
    folder = path.join(root, "收件");
  fs.mkdirSync(folder);
  fs.writeFileSync(path.join(folder, "原文件.txt"), "原文");
  await bind(a.net, b.net);
  const send = (previous = id()) =>
    a.update("sendDocument", {
      id: b.net.me.id,
      previous,
      title: "../原文件.txt",
      answer: "测试正文",
      confirmed: "true",
    });
  const raw = () =>
    a.net.ask(b.net.me.id, null, "测试正文", false, undefined, {
      documentTitle: "测试",
    });
  await assert.rejects(send, /未开启/);
  assert.match((await raw()).text, /没有开启/);
  assert.equal(b.waiting.size, 0);
  await assert.rejects(
    b.update("documentInbox", { value: folder, enabled: "true" }),
  );
  await b.update("documentInbox", {
    enabled: "true",
    value: folder,
    confirmed: "true",
  });
  await wait(() => a.directory().roles[0].acceptsDocuments);
  assert.ok(!JSON.stringify(a.directory()).includes(folder));
  const previous = id();
  assert.match((await send(previous)).replies[0].text, /已保存/);
  await send(previous);
  assert.match(
    (await a.net.ask(b.net.me.id, null, "请修改原文件.txt")).text,
    /不能直接修改/,
  );
  assert.equal(
    fs.readFileSync(path.join(folder, "原文件.txt"), "utf8"),
    "原文",
  );
  const files = fs.readdirSync(folder);
  assert.equal(files.length, 2);
  const received = files.find((x) => /^Bro-.+\.txt$/.test(x));
  assert.match(
    fs.readFileSync(path.join(folder, received), "utf8"),
    /测试正文/,
  );
  assert.deepEqual(fs.readdirSync(root), ["收件"]);
  assert.equal(b.waiting.size, 0);
  fs.renameSync(folder, folder + "原");
  fs.mkdirSync(folder);
  assert.match((await raw()).text, /没能保存/);
  await b.update("documentInbox", { enabled: "false" });
  await wait(() => !a.directory().roles[0].acceptsDocuments);
  assert.match((await raw()).text, /没有开启/);
  assert.deepEqual(fs.readdirSync(folder), []);
});

test("工作区实时通知按未读、处理中、空闲排序，未读数不泄露正文", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙");
  await bind(a.net, b.net);
  const marker = sidebarMarker(b.store.dir);
  const signal = () =>
    fs.existsSync(marker) ? fs.readFileSync(marker, "utf8") : "";
  const watch = () =>
    b.edit("detail", {
      kind: "watchInbox",
      value: b.state("codex").inboxVersion,
    });
  let finish;
  b.model = () =>
    new Promise((resolve) => {
      finish = () => resolve(JSON.stringify({ scope: "clarify" }));
    });
  assert.equal(signal(), "");
  const start = watch();
  const answer = a.net.ask(b.net.me.id, null, "手里的事情说一下？");
  assert.deepEqual(await start, { changed: true });
  assert.equal(signal(), "busy");
  assert.ok(b.state("codex").working);
  const changed = watch();
  await a.net.ask(b.net.me.id, null, "你好");
  assert.deepEqual(await changed, { changed: true });
  assert.equal(signal(), "1");
  const next = watch();
  finish();
  await answer;
  assert.deepEqual(await next, { changed: true });
  assert.equal(signal(), "2");
  assert.equal(b.state("codex").working, false);
  const [one, two] = b.state("codex").inbox;
  await b.update("readMessages", { value: one.unread });
  assert.equal(signal(), "1");
  const read = watch();
  await b.update("readMessages", { value: two.unread });
  assert.deepEqual(await read, { changed: true });
  assert.equal(signal(), "");
  assert.equal(b.store.inboxWaiters.size, 0);
});
