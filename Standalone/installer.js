import fs from "node:fs";
import path from "node:path";
import { gunzipSync } from "node:zlib";
import spawn from "cross-spawn";
import { manifest, files, version } from "./protocol.js";
import { check, pin } from "./identity.js";
import { atomic } from "./store.js";
import { dir, win, stop, status } from "./daemon.js";
import { complete } from "./acp.js";

function run(cmd, args, options = {}) {
  const r = spawn.sync(cmd, args, {
    windowsHide: true,
    encoding: "utf8",
    timeout: 180000,
    ...options,
  });
  check(
    r.status === 0,
    r.error?.message || r.stderr?.slice(-500) || cmd + " 执行失败",
  );
  return r.stdout;
}
function executable(host) {
  const name = host === "antigravity" ? "agy" : host;
  const custom = process.env["BRO_" + host.toUpperCase() + "_CLI"];
  if (custom) {
    check(path.isAbsolute(custom) && fs.statSync(custom).isFile());
    return custom;
  }
  for (const d of process.env.PATH.split(path.delimiter)) {
    if (!path.isAbsolute(d)) continue;
    for (const ext of win ? [".exe", ".cmd"] : [""]) {
      const file = path.join(d, name + ext);
      if (fs.existsSync(file) && fs.statSync(file).isFile()) return file;
    }
  }
  throw Error("找不到 " + name + "，请指定宿主命令行路径");
}
function put(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  atomic(
    file,
    typeof data === "string" || Buffer.isBuffer(data)
      ? data
      : JSON.stringify(data, null, 2),
  );
}
const read = (f) => JSON.parse(fs.readFileSync(f));
function prepare(host) {
  const claude = host === "claude",
    codex = host === "codex";
  const bundle = fs.readFileSync(__filename);
  const base = path.join(dir, "plugins", host, pin(bundle).slice(0, 16));
  const dest = path.join(base, "plugins", "bro"),
    write = (f, data) => put(path.join(dest, f), data);
  const { name, description, author } = manifest;
  const file = claude ? ".claude-plugin/plugin.json" : "plugin.json";
  write(
    file,
    codex
      ? manifest
      : {
          name,
          description,
          author,
          version,
          displayName: claude ? undefined : "布洛",
          logo: claude ? undefined : "assets/logo.png",
        },
  );
  for (const f of ["assets/glyph.png", "assets/logo.png"])
    write(f, Buffer.from(files[f], "base64"));
  write("bro.cjs", bundle);
  write("THIRD_PARTY_NOTICES.txt", files.notices);
  let skill = files["skills/bro/SKILL.md"]
    .replaceAll("原生客户端", "本机工作区")
    .replaceAll("原生窗口", "本机工作区");
  if (!codex)
    skill =
      skill
        .split("用户要看本次协作时，")[0]
        .replaceAll("Codex", claude ? "Claude Code" : "Antigravity") +
      "用户要看协作时用 bro_session。绑定、邀请、授权和核对码都由本人处理。\n";
  if (claude) skill += "管理工作区时调用 bro_open。\n";
  if (host === "antigravity") {
    skill +=
      "桌面端可从左侧栏「布洛」管理工作区。若没有入口，调用 bro_open 打开本机管理页。\n";
    write("sidecars/workspace/sidecar.json", {
      command: process.execPath,
      args: [
        "../../bro.cjs",
        "sidecar",
        host,
        ...(process.env.BRO_HOME ? [dir] : []),
      ],
      display_name: "布洛",
      description: "管理联系人、项目记忆与共享授权",
      has_web_ui: true,
      ui_config: {
        display_name: "布洛",
        views: [
          {
            path: "/",
            entrypoint: "SIDECAR_UI_ENTRYPOINT_SIDEBAR",
            title: "布洛",
          },
        ],
      },
    });
  }
  write("skills/bro/SKILL.md", skill);
  const root = claude ? "${CLAUDE_PLUGIN_ROOT}" : "${PLUGIN_ROOT}";
  const server = {
    command: codex ? "node" : process.execPath,
    args: [
      root + "/bro.cjs",
      "mcp",
      host,
      ...(process.env.BRO_HOME ? [dir] : []),
    ],
  };
  if (codex) Object.assign(server, { type: "stdio", cwd: root });
  write(codex ? "mcp.json" : claude ? ".mcp.json" : "mcp_config.json", {
    $schema: codex
      ? "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json"
      : undefined,
    mcpServers: { bro: server },
  });
  if (codex)
    put(path.join(base, ".agents/plugins/marketplace.json"), files.market);
  if (claude)
    put(path.join(base, ".claude-plugin/marketplace.json"), {
      name: "bro-local",
      owner: author,
      metadata: { description: "本机布洛独立插件" },
      plugins: [{ name, description, version, source: "./plugins/bro" }],
    });
  return { base, dest };
}
function register(host, cli, { base, dest }) {
  const exec = (...args) => run(cli, ["plugin", ...args]);
  const json = (...args) => JSON.parse(exec(...args, "--json"));
  const updateOnly = process.argv.includes("--update-only");
  const codex = host === "codex",
    plugin = "bro@bro-local";
  function verify(row, folder) {
    check(
      row?.enabled &&
        row.version === version &&
        folder &&
        path.isAbsolute(folder),
      "未能验证插件版本和启用状态",
    );
    for (const f of fs.readdirSync(dest, { recursive: true })) {
      const from = path.join(dest, f),
        to = path.join(folder, f);
      if (fs.statSync(from).isFile())
        check(
          fs.lstatSync(to).isFile() &&
            fs.readFileSync(from).equals(fs.readFileSync(to)),
          "插件缓存与本次安装不一致",
        );
    }
  }
  if (host === "antigravity") {
    exec("validate", dest, "--strict");
    const current = () => json("list").find((p) => p.name === "bro");
    const old = current();
    if (updateOnly) check(old?.enabled, "原插件未启用");
    if (old)
      check(
        old.enabled &&
          old.path &&
          fs.existsSync(path.join(old.path, "bro.cjs")),
        "已有同名插件，已保留",
      );
    exec("install", dest);
    const row = current();
    verify(row, row?.path);
    return;
  }
  const list = json("marketplace", "list");
  const old = (codex ? list.marketplaces : list).find(
    (a) => a.name === "bro-local",
  );
  if (updateOnly) {
    const rows = codex
      ? json("list", "--marketplace", "bro-local").installed
      : json("list");
    check(
      old &&
        rows.some((p) => (codex ? p.pluginId : p.id) === plugin && p.enabled),
      "原插件未启用",
    );
  }
  const previous = codex
    ? old?.root || old?.marketplaceSource?.source
    : old?.path || old?.installLocation;
  if (old) {
    check(
      previous &&
        path.isAbsolute(previous) &&
        !fs.lstatSync(previous).isSymbolicLink(),
      "无法核实原有市场目录",
    );
    const market = read(
      path.join(
        previous,
        codex
          ? ".agents/plugins/marketplace.json"
          : ".claude-plugin/marketplace.json",
      ),
    );
    check(
      market.name === "bro-local" &&
        market.plugins.length === 1 &&
        market.plugins[0].name === "bro" &&
        (fs.existsSync(path.join(previous, "plugins/bro/bro.cjs")) ||
          (process.platform === "darwin" &&
            codex &&
            !updateOnly &&
            process.argv.includes("--replace-mac") &&
            path.dirname(path.dirname(previous)) ===
              path.join(path.dirname(dir), "Plugins") &&
            path.basename(previous) === "Codex" &&
            fs.existsSync(path.join(previous, "plugins/bro/server.py")) &&
            fs.existsSync(path.join(dir, "device.pem")) &&
            fs.existsSync(path.join(dir, "state.json")))),
      "已有其他同名市场或 Mac 配套插件，已保留，未切换工作区",
    );
  }
  const change =
    !previous ||
    path.relative(
      fs.realpathSync.native(previous),
      fs.realpathSync.native(base),
    ) !== "";
  if (change && old) exec("marketplace", "remove", "bro-local");
  let added = false;
  try {
    if (change) {
      exec("marketplace", "add", base);
      added = true;
    }
    if (codex) {
      const result = json("add", plugin);
      const row = json("list", "--marketplace", "bro-local").installed.find(
        (p) => p.pluginId === plugin,
      );
      verify(row, result.installedPath);
    } else {
      exec("install", plugin, "--scope", "user");
      const row = json("list").find(
        (p) => p.id === plugin && p.scope === "user",
      );
      verify(row, row?.readFromFolder || row?.installPath);
    }
  } catch (e) {
    if (added) exec("marketplace", "remove", "bro-local");
    if (old && change) {
      exec("marketplace", "add", previous);
      exec(codex ? "add" : "install", plugin);
    }
    throw e;
  }
}
export async function adapter(host) {
  if (host === "codex") {
    const cli = executable(host);
    put(path.join(dir, "codex-path.json"), { cli });
    put(
      path.join(dir, "codex-acp.mjs"),
      gunzipSync(Buffer.from(files.acp, "base64")),
    );
    put(path.join(dir, "codex-acp.LICENSE"), files.license);
  } else if (host === "claude") {
    const folder = path.join(dir, "adapters", host),
      lock = structuredClone(files.lock);
    delete lock.packages[""].dependencies["@agentclientprotocol/codex-acp"];
    put(path.join(folder, "package.json"), {
      ...lock.packages[""],
      private: true,
    });
    put(path.join(folder, "package-lock.json"), lock);
    run("npm", ["ci", "--ignore-scripts", "--no-audit", "--no-fund"], {
      cwd: folder,
    });
  }
  await complete(dir, host);
}
export async function install(host, prepareOnly) {
  const folder = prepare(host);
  if (prepareOnly) return console.log(folder.dest);
  const cli = executable(host);
  if (!process.argv.includes("--manual")) await adapter(host);
  const updating = process.argv.includes("--update-only");
  if (updating) {
    const before = await status();
    check(
      before &&
        !before.busy &&
        before.version
          .split(".")
          .reduce((a, v) => a * 1000000n + BigInt(v), 0n) <
          version.split(".").reduce((a, v) => a * 1000000n + BigInt(v), 0n),
      "请等当前操作完成，并确认安装版本高于已有版本",
    );
  }
  await stop();
  register(host, cli, folder);
  const entry = path.join(folder.dest, "bro.cjs");
  run(process.execPath, [entry, "start", host]);
  if (win && process.argv.includes("--login")) {
    const command = '"' + process.execPath + '" "' + entry + '" daemon ' + host;
    run("reg.exe", [
      "add",
      "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run",
      "/v",
      "BroStandalone",
      "/t",
      "REG_SZ",
      "/d",
      command,
      "/f",
    ]);
  }
  console.log("布洛 " + version + " 已启用，已验证插件缓存与独立后台。");
}
