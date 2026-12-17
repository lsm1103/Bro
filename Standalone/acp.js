import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { check } from "./identity.js";

export const adapters = {
  codex: "codex-acp",
  claude: "claude-agent-acp",
  antigravity: "agy",
};
export function command(dir, provider) {
  check(Object.hasOwn(adapters, provider));
  if (provider === "antigravity")
    return [
      "agy",
      "acp",
      "--process-per-session",
      "--sandbox",
      "--disable-telemetry",
    ];
  if (provider === "codex" && fs.existsSync(path.join(dir, "codex-acp.mjs")))
    return [process.execPath, path.join(dir, "codex-acp.mjs")];
  const name = adapters[provider];
  for (const base of [
    path.join(dir, "adapters", provider),
    path.join(dir, "..", "Adapters"),
  ]) {
    const root = path.join(base, "node_modules", "@agentclientprotocol", name),
      file = path.join(root, "package.json");
    if (!fs.existsSync(file)) continue;
    const { bin } = JSON.parse(fs.readFileSync(file));
    return [
      process.execPath,
      path.join(root, typeof bin === "string" ? bin : bin[name]),
    ];
  }
  return [name];
}
export async function complete(
  dir,
  provider,
  prompt,
  signal,
  cmd = command(dir, provider),
  timeoutMs = 65000,
) {
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "bro-acp-"));
  const env = Object.fromEntries(
    Object.entries(process.env).filter(([key]) =>
      /^(HOME|USER|LOGNAME|TMPDIR|LANG|LC_ALL|LC_CTYPE|SHELL|PATH|USERPROFILE|APPDATA|LOCALAPPDATA|PROGRAMFILES|PROGRAMDATA|SYSTEMROOT|WINDIR|COMSPEC|PATHEXT|HOMEDRIVE|HOMEPATH|TEMP|TMP)$/i.test(
        key,
      ),
    ),
  );
  Object.assign(env, {
    BRO_NO_RECURSION: "1",
    INITIAL_AGENT_MODE: "read-only",
    PWD: cwd,
  });
  for (const key of ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"]) {
    const value = process.env[key] || process.env[key.toLowerCase()];
    if (value && /^https?:\/\/(localhost|127\.0\.0\.1):\d+\/?$/i.test(value))
      env[key] = value;
  }
  if (provider === "codex")
    Object.assign(env, {
      CODEX_ACP_PROMPT_SUGGESTIONS: "false",
      CODEX_CONFIG: JSON.stringify({
        sandbox_mode: "read-only",
        model_reasoning_effort: "low",
        web_search: "disabled",
        mcp_servers: {},
        features: {
          shell_tool: false,
          shell_snapshot: false,
          multi_agent: false,
          apps: false,
          memories: false,
          hooks: false,
          skill_mcp_dependency_install: false,
        },
      }),
    });
  if (provider === "codex" && fs.existsSync(path.join(dir, "codex-path.json")))
    env.CODEX_PATH = JSON.parse(
      fs.readFileSync(path.join(dir, "codex-path.json")),
    ).cli;
  const child = spawn(cmd[0], cmd.slice(1), {
    env,
    cwd,
    windowsHide: true,
    stdio: ["pipe", "pipe", "ignore"],
  });
  const closed = new Promise((resolve) => child.once("close", resolve));
  const abort = () => child.kill();
  child.on("error", () => child.stdout.destroy());
  child.stdin.on("error", abort);
  const timeout = setTimeout(abort, prompt ? timeoutMs : 15000);
  signal?.addEventListener("abort", abort);
  const write = (obj) =>
    child.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...obj }) + "\n");
  let step = 0,
    sessionId,
    text = "";
  const send = (method, params) => write({ id: ++step, method, params });
  try {
    signal?.throwIfAborted();
    send("initialize", {
      protocolVersion: 1,
      clientCapabilities: {
        fs: { readTextFile: false, writeTextFile: false },
        terminal: false,
      },
      clientInfo: { name: "bro", version: "0.8.9" },
    });
    for await (const line of createInterface({ input: child.stdout })) {
      check(line.length <= 256000);
      const { id, jsonrpc, method, params, result, error } = JSON.parse(line);
      check(jsonrpc === "2.0");
      if (method) {
        const u = params?.update;
        check(
          !/^(fs\/|terminal\/|session\/request_permission)/.test(method) &&
            !["tool_call", "tool_call_update"].includes(u?.sessionUpdate),
          "已阻止模型访问工具",
        );
        if (id !== undefined)
          write({ id, error: { code: -32601, message: "未开放该能力" } });
        if (
          step === 3 &&
          method === "session/update" &&
          params.sessionId === sessionId &&
          u.sessionUpdate === "agent_message_chunk" &&
          u.content.type === "text"
        ) {
          text += u.content.text;
          check(text.length <= 32000);
        }
        continue;
      }
      check(id === step && result && !error, "模型请求失败，请检查登录与额度");
      if (step === 1) {
        check(result.protocolVersion === 1);
        if (!prompt) return true;
        const options = { cwd, mcpServers: [] };
        if (provider === "claude")
          options._meta = {
            claudeCode: {
              options: {
                tools: [],
                strictMcpConfig: true,
                persistSession: false,
                allowDangerouslySkipPermissions: false,
              },
            },
          };
        send("session/new", options);
      } else if (step === 2) {
        sessionId = result.sessionId;
        check(sessionId);
        if (provider === "codex") {
          const modes = [
            result.modes?.currentModeId,
            ...(result.configOptions || [])
              .filter((o) => o.category === "mode")
              .map((o) => o.currentValue),
          ].filter(Boolean);
          check(
            modes.length && modes.every((v) => v === "read-only"),
            "模型未确认只读模式",
          );
        }
        send("session/prompt", {
          sessionId,
          prompt: [{ type: "text", text: prompt }],
        });
      } else {
        check(result.stopReason === "end_turn" && text.trim());
        return text;
      }
    }
    throw Error("模型连接中断，请检查适配器和宿主登录");
  } finally {
    clearTimeout(timeout);
    signal?.removeEventListener("abort", abort);
    child.stdin.destroy();
    abort();
    await closed;
    await fs.promises.rm(cwd, { recursive: true, force: true, maxRetries: 4 });
  }
}
