import test from "node:test";
import assert from "node:assert/strict";
import { temp, bind, wait } from "./helpers.js";
import { openService } from "../service.js";

async function setup(t, name) {
  const a = await openService(temp(t), "codex", true, async () =>
    JSON.stringify({ scope: "folder", fields: [], project: 0 }),
  );
  t.after(() => a.net.stop());
  a.edit = (op, fields) =>
    a.control("codex", { op, context: a.context, fields });
  await a.edit("connect");
  await a.edit("profile", { name, broName: name + "的布洛", visible: "true" });
  return a;
}
test("绑定、提到私有项目、发出邀请及待确认期间继续提问均不加入项目", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙"),
    project = "甲的私有项目";
  await a.edit("project", { project });
  await a.edit("project", { project: "另一项目" });
  await bind(a.net, b.net);
  const role = a.directory().roles[0];
  assert.deepEqual(b.s.local, []);
  const question = "甲的私有项目的需求怎么做？";
  const ask = async () => {
    const pending = a.net.ask(b.net.me.id, null, question);
    await wait(() => b.waiting.size === 1);
    const log = b.s.logs[0];
    assert.equal(log.setup, "folder");
    await b.edit("reject", { id: log.id });
    assert.equal((await pending).status, "answered");
    assert.deepEqual(b.s.local, []);
    assert.equal(b.net.common(a.net.me.id).length, 0);
  };
  await ask();
  await assert.rejects(
    a.chat("codex", "隔离测试", "ask", {
      requestId: "一",
      project,
      mode: "direct",
      questions: [{ id: role.id, question }],
    }),
  );
  assert.equal(b.net.s.invites.length, 0);
  await a.edit("invite", { project, id: b.net.me.id });
  await wait(() => b.net.s.invites.length === 1);
  await ask();
  assert.equal(b.net.s.invites[0].consent, undefined);
  await b.edit("decline", { id: b.net.s.invites[0].id });
  await wait(() => !a.net.s.invites.length && !b.net.s.invites.length);
  assert.deepEqual(b.s.local, []);
  await a.edit("invite", {
    project,
    revision: a.group(project).revision,
    id: b.net.me.id,
  });
  await wait(() => b.net.s.invites.length === 1);
  const offer = b.net.s.invites[0];
  await assert.rejects(b.edit("accept", { id: offer.id }));
  await assert.rejects(
    b.edit("accept", {
      id: offer.id,
      groupID: offer.projectID,
      project: "其他项目",
      confirmed: "true",
    }),
  );
  assert.equal(offer.consent, undefined);
  await b.edit("accept", {
    id: b.net.s.invites[0].id,
    confirmed: "true",
    groupID: a.group(project).id,
    project,
  });
  await wait(() => b.net.ready(a.net.me.id, a.group(project).id));
  assert.deepEqual(b.s.local, [project]);
  assert.ok(b.state("codex").projects[0].joinedAt);
  await a.edit("stopProject", { project, revision: a.group(project).revision });
  await wait(() => !b.group(project));
  assert.equal(b.state("codex").projects[0].shared, false);
  assert.deepEqual(b.s.local, [project]);
  const local = b.state("codex").projects[0];
  assert.equal(local.members.length, 1);
  await b.edit("deleteProject", {
    project,
    version: local.deleteVersion,
    confirmed: "true",
  });
  assert.deepEqual(b.s.local, []);
  assert.ok(b.net.ready(a.net.me.id));
});

test("离线退出并移除只清理本人，再次连接不会重新加入", async (t) => {
  const a = await setup(t, "甲"),
    b = await setup(t, "乙"),
    project = "协作项目";
  await bind(a.net, b.net);
  const p = a.net.create(project);
  a.net.invite(p.id, b.net.me.id);
  await wait(() => b.net.s.invites.length === 1);
  await b.edit("accept", {
    id: b.net.s.invites[0].id,
    confirmed: "true",
    groupID: p.id,
    project,
  });
  await wait(() => b.net.ready(a.net.me.id, p.id));
  const fields = {
    project,
    revision: p.revision,
    confirmed: "true",
    version: b.state("codex").projects[0].deleteVersion,
  };
  await assert.rejects(b.edit("deleteProject", fields));
  await assert.rejects(
    a.edit("leaveAndRemove", {
      ...fields,
      version: a.state("codex").projects[0].deleteVersion,
    }),
  );
  a.net.stop();
  await wait(() => !b.net.ready(a.net.me.id));
  await assert.rejects(
    b.edit("leaveAndRemove", { ...fields, confirmed: "false" }),
  );
  await b.edit("leaveAndRemove", fields);
  assert.deepEqual(b.s.local, []);
  assert.equal(b.net.project(p.id), undefined);
  assert.equal(b.net.s.joinedAt?.[p.id], undefined);
  await a.net.start(true);
  await wait(() => a.net.ready(b.net.me.id) && !p.memberships[b.net.me.id]);
  assert.equal(p.members.length, 1);
  assert.deepEqual(b.s.local, []);
  assert.equal(a.group(project), p);
  await a.edit("deleteProject", {
    project,
    confirmed: "true",
    version: a.state("codex").projects[0].deleteVersion,
  });
  assert.deepEqual(a.s.local, []);
});
