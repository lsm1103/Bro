import http from "node:http";
import { call } from "./daemon.js";
import { check } from "./identity.js";
import { html, validate } from "./protocol.js";

// 仅供 Antigravity 桌面端展示管理页。独立后台的凭据不进入页面。
export function sidecar() {
  const port = Number(process.env.ANTIGRAVITY_SIDECAR_WEB_PORT);
  const token = process.env.ANTIGRAVITY_SIDECAR_UI_TOKEN;
  check(
    Number.isInteger(port) && port > 0 && port < 65536 && token,
    "请从 Antigravity 桌面端打开布洛",
  );
  const page = html("workspace", "antigravity");
  http
    .createServer(async (req, res) => {
      res.setHeader("Cache-Control", "no-store");
      res.setHeader("Referrer-Policy", "no-referrer");
      res.setHeader("X-Content-Type-Options", "nosniff");
      const pathname = req.url.split("?", 1)[0];
      if (req.method === "GET" && pathname === "/") {
        res.setHeader("Content-Type", "text/html; charset=utf-8");
        return res.end(page);
      }
      res.setHeader("Content-Type", "application/json");
      if (
        req.method !== "POST" ||
        pathname !== "/api" ||
        req.headers["x-sidecar-token"] !== token ||
        req.headers["content-type"] !== "application/json"
      ) {
        res.statusCode = 403;
        return res.end(
          JSON.stringify({ error: "请从 Antigravity 重新打开布洛" }),
        );
      }
      try {
        let body = "";
        req.setEncoding("utf8");
        for await (const chunk of req) {
          body += chunk;
          check(body.length < 128000);
        }
        const { name, arguments: args } = JSON.parse(body);
        validate(name, args);
        check(
          ["bro_manage", "bro_inspect"].includes(name) ||
            (name === "bro_ui" && args.view === "workspace"),
        );
        const result = await call({ host: "antigravity", name, args });
        res.end(JSON.stringify(result));
      } catch (e) {
        res.statusCode = 400;
        res.end(JSON.stringify({ error: e.message }));
      }
    })
    .listen(port, "127.0.0.1");
}
