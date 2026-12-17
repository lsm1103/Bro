import { Peers } from "../peers.js";
import { fresh } from "../ledger.js";
import { identity } from "../identity.js";
import { mkdirSync } from "node:fs";
import { createInterface } from "node:readline";
const dir = process.argv[2];
mkdirSync(dir, { recursive: true });
const s = fresh();
s.visible = true;
Object.assign(s.me, { name: "插件", broName: "测试" });
const net = new Peers(s, await identity(dir, s.me.id), () => {});
net.onAsk = () => ({ status: "answered", text: "独立插件已收到项目问题。" });
await net.start(true);
console.log(JSON.stringify(net.card));
for await (const line of createInterface({ input: process.stdin })) {
  const { action, code, member, project, question } = JSON.parse(line);
  if (action === "invite") net.invite(net.create("插件/互邀").id, member);
  if (action === "makeCode") await net.codes.make();
  if (action === "useCode") await net.codes.use(code);
  if (action === "approveCode") net.approveCode(net.requests[0].id);
  if (action === "confirm") net.confirm(net.requests[0].id, code);
  if (action === "accept") net.decide(s.invites[0].id, "accept");
  console.log(
    JSON.stringify(
      action === "ask"
        ? await net.ask(member, project, question)
        : {
            shortInvite: net.codes.state(),
            requests: net.requests.map((l) => ({ code: l.code })),
            invitations: s.invites,
          },
    ),
  );
}
net.stop();
