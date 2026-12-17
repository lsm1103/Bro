import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

test("卡片按原轮次更新，旧受理回执不会覆盖已显示的答复", async () => {
  const app = fs.readFileSync(
    new URL("../../Codex/plugins/bro/ui/app.js", import.meta.url),
    "utf8",
  );
  const root = {
    querySelector: (s) => s === ".answer" && root.card,
    replaceChildren: (node) => {
      root.card = node;
    },
  };
  const window = { addEventListener() {} };
  window.parent = window;
  const document = {
    documentElement: { dataset: { view: "answer" } },
    getElementById: () => root,
    addEventListener() {},
  };
  const context = vm.createContext({
    window,
    document,
    setTimeout() {},
    clearTimeout() {},
  });
  vm.runInContext(app, context);
  vm.runInContext("answer = d => d", context);
  const pending = {
    session: "会话",
    turn: "第二轮",
    workspace: "personal",
    pending: true,
    replies: [],
  };
  const done = { ...pending, pending: false, replies: [{ text: "已答复" }] };
  context.receive(pending);
  let result = { ...done, turn: "第一轮" };
  const checks = [];
  window.broLocalPanel = async (name, args) => {
    checks.push([name, args.view, args.session, args.turn, args.workspace]);
    return result;
  };
  await context.pollAnswer(false);
  assert.equal(root.card, pending);
  result = done;
  await context.pollAnswer(false);
  assert.equal(root.card, done);
  context.receive({ ...pending });
  assert.equal(root.card, done);
  await context.pollAnswer(false);
  assert.deepEqual(
    checks,
    Array(2).fill(["bro_ui", "answer", "会话", "第二轮", "personal"]),
  );
});
