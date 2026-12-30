import Ajv from "ajv";
import fs from "node:fs";
import { sidebarMarker } from "./store.js";
import { createInterface } from "node:readline";
import { check, pin } from "./identity.js";
import source from "./contract.json" with { type: "json" };
export const files = ASSETS,
  manifest = JSON.parse(files["plugin.json"]),
  version = manifest.version;
const icon = "data:image/png;base64," + files["assets/glyph.png"];
const { tools, resources } = JSON.parse(
  JSON.stringify(source).replaceAll("%%ICON%%", icon),
);
const ajv = new Ajv({ ownProperties: true });
const validators = new Map(
  tools.map((t) => [t.name, ajv.compile(t.inputSchema)]),
);
const publicTools = tools
  .filter((t) =>
    [
      "bro_status",
      "bro_ask",
      "bro_open",
      "bro_session",
      "bro_finish",
      "bro_relay",
    ].includes(t.name),
  )
  .map(({ _meta, ...t }) => t);
export function validate(name, args) {
  check(
    validators.get(name)?.(args) &&
      Buffer.byteLength(JSON.stringify(args)) <= 64000,
    "请检查工具名称、字段或文字长度",
  );
}
export function html(view, local = false, readonly = false) {
  const manage = view === "workspace" && !readonly;
  const styles =
    files["ui/style.css"] + (manage ? "\n" + files["ui/manage.css"] : "");
  const scripts =
    (local
      ? "window.broSidecar = " +
        (local === "antigravity") +
        ";\n" +
        files.local +
        "\n"
      : "") +
    files["ui/app.js"] +
    (manage ? "\n" + files["ui/manage.js"] : "");
  return files["ui/index.html"]
    .replace("%%STYLE%%", () => styles)
    .replace("%%SCRIPT%%", () => scripts)
    .replaceAll("%%VERSION%%", version)
    .replace("%%VIEW%%", view)
    .replace(
      "%%TITLE%%",
      resources.find((r) => r.uri.endsWith("/" + view + ".html")).name,
    )
    .replace("%%ICON%%", icon);
}
function thread(meta, host) {
  for (const key of [
    "openai/session",
    "openai/threadId",
    "openai/conversationId",
    "threadId",
    "thread_id",
  ]) {
    const v = meta?.[key];
    if (typeof v === "string" && v.length >= 8 && v.length <= 256)
      return pin(host + "\n" + v);
  }
  return null;
}
export async function invoke(service, { host, scope, name, args }) {
  validate(name, args);
  if (["bro_manage", "bro_inspect"].includes(name))
    return service.control(host, args);
  if (
    name === "bro_workspace" ||
    (name === "bro_ui" && args.view === "workspace")
  )
    return service.state(host);
  return service.chat(
    host,
    scope,
    ["bro_session", "bro_ui"].includes(name) ? "thread" : name.slice(4),
    args,
    name === "bro_ask" ? 50000 : 0,
  );
}
export function serve(host, call, dir) {
  const codex = host === "codex",
    list = codex ? tools : publicTools;
  const write = (x) => process.stdout.write(JSON.stringify(x) + "\n");
  const marker =
    codex && !process.env.BRO_NO_RECURSION ? sidebarMarker(dir) : null;
  function suffix() {
    if (!marker) return "";
    try {
      const signal = fs.readFileSync(marker, "utf8");
      if (signal === "busy") return " ⋯";
      if (signal === "") return " · 1"; // 旧版空文件代表有未读。
      if (/^[1-9]\d?$/.test(signal)) return " · " + signal;
      if (signal === "100") return " · 99+";
    } catch {
      /* 正常状态不保存标记 */
    }
    return "";
  }
  let previous = suffix(),
    watcher;
  function onChange() {
    const next = suffix();
    if (next === previous) return;
    previous = next;
    write({ jsonrpc: "2.0", method: "notifications/tools/list_changed" });
  }
  function watch() {
    // 监听父目录以支持标记文件的原子替换，目录未建立时退回定时检查。
    function fallback() {
      watcher?.close();
      const timer = setInterval(onChange, 1000).unref();
      watcher = { close: () => clearInterval(timer) };
    }
    try {
      watcher = fs.watch(dir, { persistent: false }, (_, file) => {
        if (!file || file === "codex-unread") onChange();
      });
      watcher.on("error", fallback);
    } catch {
      fallback();
    }
    onChange();
  }
  function catalog() {
    previous = suffix();
    if (!previous) return list;
    return list.map((tool) => {
      if (tool.name !== "bro_workspace") return tool;
      const title = tool.title + previous;
      return { ...tool, title, annotations: { ...tool.annotations, title } };
    });
  }
  async function dispatch({ id, method, params = {} }) {
    if (method === "initialize")
      return {
        protocolVersion: [
          "2024-11-05",
          "2025-03-26",
          "2025-06-18",
          "2025-11-25",
        ].includes(params.protocolVersion)
          ? params.protocolVersion
          : "2025-11-25",
        serverInfo: { name: "bro", title: "布洛", version },
        capabilities: codex
          ? { tools: { listChanged: true }, resources: {} }
          : { tools: {} },
      };
    if (method === "ping") return {};
    if (method === "tools/list") return { tools: catalog() };
    if (method === "resources/list")
      return { resources: codex ? resources : [] };
    if (method === "resources/templates/list") return { resourceTemplates: [] };
    if (method === "resources/read" && codex) {
      const r = resources.find((r) => r.uri === params.uri);
      check(r);
      return {
        contents: [{ ...r, text: html(r.uri.split("/").pop().split(".")[0]) }],
      };
    }
    check(method === "tools/call", "不支持该方法");
    try {
      const { name, arguments: args = {}, _meta } = params;
      check(
        !process.env.BRO_NO_RECURSION && list.some((t) => t.name === name),
        "不允许调用此工具",
      );
      validate(name, args);
      const data =
        name === "bro_ui" && args.displayed
          ? {}
          : await call({ name, args, scope: thread(_meta, host), host });
      const hidden = [
        "bro_workspace",
        "bro_thread",
        "bro_ui",
        "bro_inspect",
        "bro_manage",
      ].includes(name);
      return {
        content: [
          {
            type: "text",
            text: hidden ? "布洛页面已响应" : JSON.stringify(data),
          },
        ],
        structuredContent: hidden ? undefined : data,
        _meta: codex ? { bro: data } : undefined,
      };
    } catch (e) {
      return { isError: true, content: [{ type: "text", text: e.message }] };
    }
  }
  const input = createInterface({ input: process.stdin });
  input.once("close", () => {
    watcher?.close();
  });
  input.on("line", (line) => {
    let req;
    try {
      req = JSON.parse(line);
    } catch {
      return;
    }
    if (req?.method === "notifications/initialized" && marker && !watcher)
      watch();
    if (req?.id === undefined) return;
    dispatch(req).then(
      (result) => write({ jsonrpc: "2.0", id: req.id, result }),
      (e) =>
        write({
          jsonrpc: "2.0",
          id: req.id,
          error: { code: -32601, message: e.message },
        }),
    );
  });
}
