import { sidecar } from "./sidecar.js";
import { install, adapter } from "./installer.js";
import { daemon, call, stop, ensure, status, dir } from "./daemon.js";
import { serve, version } from "./protocol.js";
import { check } from "./identity.js";
import { complete, adapters } from "./acp.js";
async function main() {
  const [op, host = "codex"] = process.argv.slice(2);
  check(
    +process.versions.node.split(".")[0] >= 22,
    "需要 Node.js 22 或更高版本",
  );
  check(Object.hasOwn(adapters, host), "请选择 codex、claude 或 antigravity");
  if (op === "install" || op === "prepare")
    return install(host, op === "prepare");
  if (op === "adapter") return adapter(host);
  if (op === "sidecar" && host === "antigravity") return sidecar();
  if (op === "daemon") return daemon(host);
  if (op === "mcp") {
    if (!process.env.BRO_NO_RECURSION)
      ensure(host).catch((e) => console.error(e.message));
    return serve(host, call, dir);
  }
  if (op === "stop") return stop();
  if (op === "start") return console.log(await ensure(host));
  if (op === "status") return console.log((await status()) || "尚未运行");
  if (op === "check")
    return console.log((await complete(dir, host)) ? "适配器已连接" : "未连接");
  if (op === "open")
    return call({ host, name: "bro_open", args: { page: "agents" } });
  console.log("布洛", version);
}
main().catch((e) => {
  console.error(process.env.BRO_DEBUG ? e.stack : e.message);
  process.exit(1);
});
