import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { temp, bind, invite, wait } from "./helpers.js";
import { openService } from "../service.js";
import { complete } from "../acp.js";
async function setup(t, name, model) {
  const dir = temp(t);
  const a = await openService(dir, "codex", true, model);
  t.after(() => a.net.stop());
  a.edit = (op, fields) =>
    a.control("codex", { op, fields, context: a.context });
  await a.edit("connect");
  await a.edit("profile", { name, broName: name + "的布洛", visible: "true" });
  return a;
}
test("版本、限定摘录、权限重验、会话隔离与异步答复去重", async (t) => {
  const prompts = [];
  const a = await setup(t, "小甲"),
    b = await setup(t, "小乙", async (_, prompt) => {
      prompts.push(prompt);
      return JSON.stringify(
        prompt.includes("摘录内容")
          ? { scope: "project", use: [], answer: "已看到摘录" }
          : { scope: "project", use: [1], answer: "" },
      );
    });
  await bind(a.net, b.net);
  const p = a.net.create("图书馆");
  await invite(a.net, b.net, p);
  const shared = { project: p.name, revision: p.revision };
  const {
    knowledge: [doc],
  } = await b.edit("saveNote", {
    project: p.name,
    title: "资料",
    body: "摘录内容，机密正文",
  });
  const page = await b.edit("share", {
    ...shared,
    id: doc.id,
    version: doc.version,
    member: "all",
    excerpt: "摘录内容",
  });
  assert.ok(page.grants[0].active);
  assert.ok(!JSON.stringify(page).includes("机密正文"));
  const role = a.directory().roles[0];
  const ask = {
    mode: "direct",
    requestId: "一",
    project: p.name,
    questions: [{ id: role.id, question: "资料？" }],
  };
  const result = await a.chat("codex", "会话一", "ask", ask);
  assert.ok(result.pending);
  const { session, turn } = result;
  assert.equal((await a.chat("codex", "会话一", "ask", ask)).turn, turn);
  await assert.rejects(a.chat("codex", "会话二", "thread", { session, turn }));
  await wait(() => !a.s.sessions[0].turns[0].pending);
  assert.equal(
    (await a.chat("codex", "会话一", "thread", { session, turn })).replies[0]
      .text,
    "已看到摘录",
  );
  assert.equal(prompts.length, 2);
  assert.ok(!prompts.join("").includes("机密正文"));
  fs.writeFileSync(b.store.fileOf(doc.id), "新内容");
  assert.equal(b.state("codex").grants[0].active, false);
  await b.edit("index");
  assert.equal(b.state("codex").grants[0].active, false);
  await b.edit("policy", {
    ...shared,
    work: "manual",
    purpose: "",
    other: "deny",
    files: "deny",
    personal: "deny",
  });
  for (const cancel of [false, true]) {
    const pending = a.net.ask(b.net.me.id, p.id, "请确认");
    await wait(() => b.waiting.size);
    if (cancel) await b.edit("pause", { enabled: "true" });
    else await b.edit("reply", { id: b.s.logs[0].id, answer: "同意" });
    assert.equal((await pending).status, cancel ? "denied" : "answered");
  }
  assert.equal(prompts.length, 2);
});
test("联系人字段仅明确授权后返回且模型看不到本人填写的值", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async (_, prompt) => {
      assert.ok(!prompt.includes("排班负责人"));
      return JSON.stringify({ scope: "personal", fields: ["job"], project: 0 });
    });
  await bind(a.net, b.net);
  const ask = () => a.net.ask(b.net.me.id, null, "职责");
  const pending = ask();
  await wait(() => b.waiting.size);
  const id = b.s.logs[0].id;
  assert.equal(b.s.logs[0].setup, "job");
  await b.edit("personal", {
    id,
    kind: "job",
    audience: "selected",
    members: a.net.me.id,
    value: "排班负责人",
  });
  assert.match((await pending).text, /排班负责人/);
  assert.match((await ask()).text, /排班负责人/);
  await b.edit("unbind", { id: a.net.me.id });
  await wait(() => !a.net.ready(b.net.me.id));
  await bind(a.net, b.net);
  const again = ask();
  await wait(() => b.waiting.size);
  await b.edit("reject", { id: b.s.logs[0].id });
  assert.match((await again).text, /暂时没有向你开放/);
});
test("只读模型协商，拒绝工具和可写模式", async (t) => {
  const dir = temp(t);
  const run = (mode) =>
    complete(dir, "codex", "提问", undefined, [
      process.execPath,
      "-e",
      `
 require('node:readline').createInterface({input:process.stdin}).on('line',s=>{
 const {id}=JSON.parse(s),emit=o=>console.log(JSON.stringify({jsonrpc:'2.0',...o}))
 if(id===3)emit({method:'session/update',params:{sessionId:'s',update:{sessionUpdate:'${mode === "tool" ? "tool_call" : "agent_message_chunk"}',content:{type:'text',text:'答复'}}}})
 emit({id,result:{protocolVersion:1,sessionId:'s',modes:{currentModeId:'${mode === "write" ? "write" : "read-only"}'},stopReason:'end_turn'}})
 })
 `,
    ]);
  assert.equal(await run("read"), "答复");
  await assert.rejects(run("tool"));
  await assert.rejects(run("write"));
});
test("同名项目隔离，自主咨询开关，多人同题和结论", async (t) => {
  const answer = async () =>
    JSON.stringify({ scope: "project", use: [], answer: "周四" });
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", answer),
    c = await setup(t, "丙", answer);
  await b.edit("project", { project: "同名" });
  await bind(a.net, b.net);
  await bind(a.net, c.net);
  const p = a.net.create("同名");
  await invite(a.net, b.net, p);
  await invite(a.net, c.net, p);
  assert.notEqual(b.group("同名")?.id, p.id);
  assert.equal(b.s.local.length, 2);
  const questions = a
    .directory()
    .roles.map((r) => ({ id: r.id, question: "何时？" }));
  const args = { mode: "auto", project: p.name, questions, requestId: "自动" };
  const ask = (data) => a.chat("codex", "本次", "ask", data);
  await assert.rejects(ask(args));
  await a.edit("auto", {
    project: p.name,
    revision: p.revision,
    enabled: "true",
  });
  const result = await ask(args);
  assert.equal(result.replies.length, 2);
  assert.ok(result.replies.every((r) => r.audience === "host"));
  await assert.rejects(a.chat("codex", "本次", "relay", result));
  const t2 = await ask({ ...args, requestId: "讨论", mode: "discuss" });
  assert.equal(t2.replies.length, 2);
  const done = await a.chat("codex", "本次", "finish", {
    session: t2.session,
    turn: t2.turn,
    conclusion: "两人均回复周四",
  });
  assert.equal(done.conclusion, "两人均回复周四");
});

test("隐身联系人八位码只需邀请人批准，拒绝、撤销和错误输入不建立绑定", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙");
  for (const x of [a, b]) x.net.s.visible = false;
  await assert.rejects(b.edit("useCode", { code: "123456" }));
  await a.edit("makeCode");
  await a.edit("cancelCode");
  assert.equal(a.state("codex").shortInvite.digits, "");
  const initial = await a.edit("makeCode");
  a.net.codes.offer.remaining = 1;
  await b.edit("useCode", {
    code: initial.shortInvite.digits === "00000000" ? "00000001" : "00000000",
  });
  await wait(() => !a.net.codes.offer);
  await b.edit("cancelCode");
  for (const allow of [false, true]) {
    const {
      shortInvite: { digits },
    } = await a.edit("makeCode");
    assert.match(digits, /^[0-9]{8}$/);
    await b.edit("useCode", {
      code: digits.slice(0, 4) + " " + digits.slice(4),
    });
    await wait(() => a.net.requests.length && b.net.requests.length);
    const [r] = a.state("codex").requests;
    assert.ok(r.viaCode && r.incoming && !r.code && !r.confirmed);
    assert.ok(b.state("codex").requests[0].confirmed);
    assert.equal(a.state("codex").shortInvite.digits, "");
    assert.equal(a.state("codex").contacts.length, 0);
    await assert.rejects(a.edit("confirm", { id: r.id, code: "" }));
    await a.edit(allow ? "approveCode" : "refuse", { id: r.id });
    await wait(() => !a.net.requests.length && !b.net.requests.length);
    if (!allow) assert.equal(a.state("codex").contacts.length, 0);
  }
  await wait(() => a.net.ready(b.net.me.id) && b.net.ready(a.net.me.id));
  assert.equal(a.net.s.projects.length, 0);
});

test("同会话直问按轮次取回，超时与人工确认继续原任务，不重发", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙");
  await bind(a.net, b.net);
  const role = a.directory().roles[0];
  let calls = 0,
    finish;
  a.net.ask = async (_, __, question, ___, review) => {
    calls++;
    if (question === "确认") review();
    if (question === "慢" || question === "确认")
      await new Promise((resolve) => {
        finish = resolve;
      });
    return { status: "answered", text: question + "的回复" };
  };
  const ask = (question, ms = 1000) =>
    a.chat(
      "codex",
      "甲会话",
      "ask",
      {
        mode: "direct",
        requestId: question,
        questions: [{ id: role.id, question }],
      },
      ms,
    );
  const read = ({ session, turn }) =>
    a.chat("codex", "甲会话", "thread", { session, turn });
  const first = await ask("介绍"),
    second = await ask("职业");
  assert.equal(first.pending, false);
  assert.equal(first.session, second.session);
  assert.notEqual(first.turn, second.turn);
  assert.equal(second.replies[0].text, "职业的回复");
  assert.equal((await read(first)).replies[0].text, "介绍的回复");
  for (const q of ["慢", "确认"]) {
    const ticket = await ask(q, q === "慢" ? 5 : 1000);
    assert.ok(ticket.pending);
    assert.equal(ticket.delivery, q === "慢" ? "pending" : "review");
    finish();
    await wait(() => !a.s.sessions[0].turns.at(-1).pending);
    assert.equal((await read(ticket)).replies[0].text, q + "的回复");
    assert.equal((await ask(q)).turn, ticket.turn);
  }
  assert.equal(calls, 4);
});

test("临时摘录回答原问题，创建项目和邀请不必等待回答", async (t) => {
  let resume;
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async (_, prompt) => {
      if (!prompt.includes("一次性摘录"))
        return JSON.stringify({ scope: "folder", fields: [], project: 0 });
      await new Promise((r) => (resume = r));
      return JSON.stringify({
        scope: "project",
        use: [],
        action: "answer",
        answer: "周五",
      });
    });
  await bind(a.net, b.net);
  const pending = a.net.ask(b.net.me.id, null, "需求何时上线？");
  await wait(() => b.waiting.size);
  const id = b.s.logs[0].id;
  assert.equal(b.s.logs[0].setup, "folder");
  await b.edit("reply", { id, kind: "folder", body: "一次性摘录" });
  await wait(() => resume);
  await assert.rejects(b.edit("reply", { id, kind: "folder", body: "旧请求" }));
  await b.edit("project", { project: "新需求" });
  await b.edit("invite", { project: "新需求", id: a.net.me.id });
  await wait(() => a.net.s.invites.length);
  resume();
  assert.equal((await pending).text, "周五");
  assert.ok(!JSON.stringify(b.s).includes("一次性摘录"));
  assert.equal(b.s.shares.length, 0);
});

test("从共享授权页保存也会继续原问题，暂停后旧弹窗不能授权", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async () =>
      JSON.stringify({ scope: "personal", fields: ["job"], project: 0 }),
    );
  await bind(a.net, b.net);
  const ask = () => a.net.ask(b.net.me.id, null, "你的职责？");
  const first = ask(),
    second = ask();
  await wait(() => b.waiting.size === 2);
  const grant = {
    kind: "job",
    value: "开发",
    audience: "selected",
    members: a.net.me.id,
  };
  await b.edit("personal", grant);
  for (const result of await Promise.all([first, second]))
    assert.match(result.text, /开发/);
  await b.edit("personal", { ...grant, audience: "none" });
  const pending = ask();
  await wait(() => b.waiting.size);
  const id = b.s.logs[0].id;
  await b.edit("pause", { enabled: "true" });
  assert.equal((await pending).status, "denied");
  await assert.rejects(b.edit("personal", { ...grant, id }));
  assert.equal(b.s.fields.job.audience, "none");
});

test("已建项目补充临时摘录仍需遵守本人审核", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async (_, prompt) =>
      JSON.stringify({
        scope: "project",
        use: [],
        action: prompt.includes("资料片段甲") ? "answer" : "partial",
        answer: "计划周五上线",
      }),
    );
  await bind(a.net, b.net);
  const p = b.net.create("新书");
  await invite(b.net, a.net, p);
  await b.edit("policy", {
    project: p.name,
    revision: p.revision,
    work: "review",
    files: "deny",
    personal: "deny",
    other: "deny",
    purpose: "",
  });
  const pending = a.net.ask(b.net.me.id, p.id, "什么时候上线？");
  await wait(() => b.waiting.size);
  const log = b.s.logs[0];
  assert.equal(log.setup, "folder");
  await b.edit("reply", { id: log.id, kind: "folder", body: "资料片段甲" });
  await wait(() => b.waiting.size);
  assert.equal(log.draft, "计划周五上线");
  await b.edit("reply", { id: log.id, answer: "周五" });
  assert.equal((await pending).text, "周五");
});

test("两人同时问职责，授权给一人不改变另一人的待办", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async () =>
      JSON.stringify({ scope: "personal", fields: ["job"], project: 0 }),
    ),
    c = await setup(t, "丙");
  await bind(a.net, b.net);
  await bind(c.net, b.net);
  const first = a.net.ask(b.net.me.id, null, "你的职责？"),
    second = c.net.ask(b.net.me.id, null, "你的职责？");
  await wait(() => b.waiting.size === 2);
  const key = (peer) => b.s.logs.find((x) => x.requester === peer.net.me.id).id;
  await b.edit("personal", {
    id: key(a),
    kind: "job",
    audience: "selected",
    members: a.net.me.id,
    value: "开发",
  });
  assert.match((await first).text, /开发/);
  assert.ok(b.waiting.has(key(c)));
  await b.edit("reject", { id: key(c) });
  assert.match((await second).text, /暂时没有向你开放/);
  assert.deepEqual(Object.keys(b.s.fields.job.members), [a.net.me.id]);
});

test("联系人可问范围按绑定过滤，仅列类别，语义询问不触发授权", async (t) => {
  let calls = 0;
  const a = await setup(t, "甲"),
    b = await setup(t, "乙", async () => {
      calls++;
      return JSON.stringify({ scope: "overview", fields: [], project: 0 });
    }),
    c = await setup(t, "丙");
  await bind(a.net, b.net);
  await bind(c.net, b.net);
  const ask = (sender, q = "你能回答哪些信息？") =>
    sender.net.ask(b.net.me.id, null, q);
  assert.match((await ask(a)).text, /没有向你开放/);
  await b.edit("personal", {
    kind: "job",
    audience: "selected",
    members: a.net.me.id,
    value: "模拟正文",
  });
  await b.edit("personal", { kind: "time", audience: "all" });
  const r = await ask(a);
  assert.equal(r.source, "可提问范围");
  assert.equal(r.text, "你可以问我：职位和职责、当地时间。");
  assert.equal((await ask(c)).text, "你可以问我：当地时间。");
  assert.equal(calls, 0);
  const p = a.net.create("模拟项目");
  await invite(a.net, b.net, p);
  const other = await ask(a, "有哪些类别是对我开放的呢？");
  assert.match(other.text, /共同项目/);
  assert.doesNotMatch(other.text, /模拟正文|模拟项目|设备概况/);
  assert.equal(calls, 1);
  assert.equal(b.waiting.size, 0);
});

test("删除本机项目保留知识，拒绝未确认和同名重建前的旧请求", async (t) => {
  const a = await setup(t, "甲"),
    project = "误建";
  await a.edit("project", { project });
  const {
    projects: [p],
    knowledge: [note],
  } = await a.edit("saveNote", { project, title: "保留", body: "文档正文" });
  const req = { project, version: p.deleteVersion };
  await assert.rejects(a.edit("deleteProject", req));
  req.confirmed = "true";
  const page = await a.edit("deleteProject", req);
  assert.equal(page.projects.length, 0);
  assert.equal(page.knowledge[0].project, "");
  assert.equal(a.store.body(note), "文档正文");
  await a.edit("project", { project });
  await assert.rejects(a.edit("deleteProject", req));
  assert.deepEqual(a.s.local, [project]);
});
test("只有创建者可以删除协作项目，撤销共享和待处理邀请，保留联系人", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙"),
    c = await setup(t, "丙");
  await bind(a.net, b.net);
  await bind(a.net, c.net);
  const p = a.net.create("协作"),
    project = p.name;
  const old = a.state("codex").projects[0].deleteVersion;
  await invite(a.net, b.net, p);
  const del = (s, version) =>
    s.edit("deleteProject", { project, confirmed: "true", version });
  await assert.rejects(del(b, old));
  await assert.rejects(del(a, old));
  a.net.invite(p.id, c.net.me.id);
  await wait(() => c.net.s.invites.length);
  const {
    knowledge: [doc],
  } = await a.edit("saveNote", { project, title: "资料", body: "测试文档" });
  const {
    projects: [view],
  } = await a.edit("share", {
    project,
    revision: p.revision,
    id: doc.id,
    version: doc.version,
    member: "all",
    excerpt: "测试文档",
  });
  const page = await del(a, view.deleteVersion);
  assert.equal(page.projects.length, 0);
  assert.equal(page.grants[0].active, false);
  assert.equal(page.invitations.length, 0);
  await wait(() => !b.net.project(p.id) && !c.net.s.invites.length);
  assert.ok(a.net.ready(b.net.me.id));
  assert.ok(b.s.local.includes(project));
});
