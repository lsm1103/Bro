#!/usr/bin/python3
"""布洛的本机 MCP 服务。只经私有套接字调用客户端，不读取聊天文件或数据库。"""
import base64
import importlib.util
import hashlib
import json
import os
import pathlib
import socket
import stat
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

ROOT = pathlib.Path(__file__).resolve().parent
HOST = (ROOT / "host.txt").read_text().strip() if (ROOT / "host.txt").is_file() else "codex"
HOST_NAME = {"codex": "Codex", "claude": "Claude Code", "antigravity": "Antigravity"}[HOST]
if HOST == "codex":
    spec = importlib.util.spec_from_file_location("bro_panel", ROOT / "panel.py")
    panel = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(panel)
manifest = ROOT / (".claude-plugin/plugin.json" if HOST == "claude" else "plugin.json")
VERSION = json.loads(manifest.read_text())["version"]
BRIDGE = pathlib.Path.home() / "Library/Application Support/Bro/Bridge/bro.sock"
MIME = "text/html;profile=mcp-app"
VIEWS = {"workspace": "布洛", "thread": "本次协作", "answer": "布洛答复"}
ICON = "data:image/png;base64," + base64.b64encode((ROOT / "assets/glyph.png").read_bytes()).decode()
ICONS = [{"src": ICON, "mimeType": "image/png", "sizes": ["32x32"]}]
LIMIT = 2 * 1024 * 1024
LOCK = threading.Lock()
PENDING = {}


def observe(event=None):
    """仅联调时启用。预先创建的私有文件在一小时内只记录页面类型和阶段。"""
    marker = BRIDGE.parent / "ui-test.log"
    try:
        with os.fdopen(os.open(marker, os.O_NOFOLLOW | os.O_WRONLY | os.O_APPEND | os.O_NONBLOCK), "w") as out:
            info = os.fstat(out.fileno())
            if (info.st_uid != os.getuid() or not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077
                    or info.st_nlink != 1 or info.st_size > 32768 or time.time() - info.st_birthtime > 3600):
                return False
            if event:
                out.write(time.strftime("%H:%M:%S ") + VERSION + " " + event + "\n")
            return True
    except (OSError, AttributeError):
        return False


def uri(view):
    return "ui://bro/v" + VERSION + "/" + view + ".html"


def obj(properties=None, *required):
    schema = {"type": "object", "additionalProperties": False, "properties": properties or {}}
    if required:
        schema["required"] = list(required)
    return schema


def string(description, limit=100):
    return {"type": "string", "description": description, "minLength": 1, "maxLength": limit}


def choices(*values):
    return {"type": "string", "enum": list(values)}


def tool(name, title, description, schema, view=None, entry=None, private=False, reads=True):
    attrs = {"readOnlyHint": reads, "destructiveHint": False, "openWorldHint": False}
    row = {"name": name, "title": title, "description": description, "inputSchema": schema,
           "annotations": dict(attrs, title=title)}
    if view or private:
        ui = {"visibility": ["app"] if private else ["model", "app"]}
        row["_meta"] = {"ui": ui}
        if view:
            ui["resourceUri"] = uri(view)
            row["_meta"]["openai/outputTemplate"] = uri(view)
        if entry:
            row["icons"] = ICONS
            row["_meta"]["openai/ui"] = {"entrypoints": [{"type": entry}]}
    return row


SESSION = string("仅复用当前对话中布洛返回的会话标识，不要猜测。")
TURN = string("本次提问返回的轮次标识。")
WORKSPACE = choices("demo", "personal")
PAGE = choices("chat", "agents", "team", "projects", "knowledge", "grants", "audit")
BASE = {"workspace": WORKSPACE, "session": SESSION}
FOLLOW = dict(BASE, turn=TURN)
QUESTION = obj({"id": string("当前目录中对应同事的编号", 160), "question": string("可单独发给这位同事的子问题", 2000)}, "id", "question")
ASK = dict(BASE, project=string("共同的项目名。直问绑定联系人时可省略。"), mode=choices("direct", "auto", "discuss"),
           requestId=string("本轮独立编号，同次重试必须复用", 80),
           questions={"type": "array", "minItems": 1, "maxItems": 3, "items": QUESTION})
LINK = obj({"from": string("来源角色编号"), "to": string("接收角色编号"), "quote": string("原答复的连续片段", 240)},
           "from", "to", "quote")
CONTROL_FIELDS = {k: {"type": "string", "maxLength": n, "minLength":0} for k, n in {
    "id":200,"name":96,"display":96,"address":280,"kind":36,"version":128,"code":12,"previous":64,
    "broName":96,"visibility":16,"members":12000,"revision":40,"groupID":40,
    "audience":16,"visible":5,"value":4000,
    "project":160,"confirmation":96,"confirmed":5,"enabled":5,"primary":5,"title":180,
    "excerpt":12000,"member":100,"answer":2000,"summary":240,"body":12000,"provider":40,
    "skills":600,"soul":5000,"work":16,"other":16,"files":16,"personal":16,"purpose":600}.items()}


def control_schema(*operations):
    return obj({"workspace":WORKSPACE,"op":choices(*operations),
                "context":string("本次布洛管理页标识", 100), "fields":obj(CONTROL_FIELDS)}, "op")


TOOLS = [
    tool("bro_workspace", "布洛", "打开布洛工作区。", obj(), "workspace", "global", True),
    tool("bro_thread", "布洛 · 本次协作", "在当前会话侧栏查看布洛协作。", obj(), "thread", "thread", True),
    tool("bro_ui", "刷新布洛", "仅供布洛组件读取本机目录或当前会话。", obj(
        dict(BASE, turn=TURN, view=choices("thread", "workspace", "answer"),
             displayed=choices("inline", "fullscreen", "other")), "view"), private=True),
    tool("bro_inspect", "布洛页面详情", "仅供用户在布洛管理页查看资料和记录。", control_schema("state","detail"), private=True),
    tool("bro_manage", "管理我的布洛", "仅由用户在布洛管理页点击操作。", control_schema(
        "connect","disconnect","project","saveNote","deleteNote","agent","index","create","discover","join",
        "provider","makeCode","useCode","cancelCode","approveCode",
        "profile","personal","bind","confirm","refuse","unbind","invite","accept","decline","withdraw","removeMember","update",
        "applyNearby","confirmNearby","visibility","broName","projectMembers","stopProject","leaveProject",
        "cancelJoin","copyInvite","cancelInvite","decide","remove","leave","network","pause","auto","publish",
        "share","policy","revokeShare","revokeRule","revokeLocal","reply","reject"), private=True, reads=False),
    tool("bro_status", "布洛工作伙伴", "查看我的布洛、联系人和共同项目。每人一个入口。direct 为真时可直问联系人，canAskIn 为当前可提问的共同项目，autoProjects 为允许自主咨询的项目。",
         obj({"workspace": WORKSPACE})),
    tool("bro_ask", "向布洛提问", "pending=true 表示已受理，不要重发。当前对话主持，只发必要的子问题。direct 本轮明确点名一人。联系人直问可省略项目，未绑定成员只问共同项目。auto 限允许自主咨询的项目。discuss 明确邀请两三人同题。每轮独立选择项目。",
         obj(ASK, "workspace", "mode", "requestId", "questions"), "answer", reads=False),
    tool("bro_relay", "定向核对", "只在当前自主咨询中转述可转述的原话，每个收件人最多一次。",
         obj(dict(FOLLOW, links={"type": "array", "minItems": 1, "maxItems": 2, "items": LINK}),
             "workspace", "session", "turn", "links"), "answer", reads=False),
    tool("bro_finish", "记录主持结论", "只把当前 Codex 面向用户的最终简短结论记入对应布洛轮次。点名直接回复已保存。",
         obj(dict(FOLLOW, conclusion=string("最终结论，不含整段对话或内部推理", 4000)),
             "workspace", "session", "turn", "conclusion"), reads=False),
    tool("bro_session", "查看本次协作", "查看本对话的布洛协作。指定 turn 只查询该轮最新状态和答复，无需重发。",
         obj(FOLLOW, "workspace", "session"), "thread"),
    tool("bro_panel", "打开布洛分栏", "用户要看右侧分栏且没有宿主原生入口时，取得仅限本机的临时地址。仅用 open_in_codex 的右侧浏览器展示，不转发链接。",
         obj(dict(BASE, view=choices("thread", "workspace")), "workspace", "view")),
    tool("bro_open", "在布洛中打开", "打开本机布洛。可前往会话、我的布洛、联系人、项目、知识库、共享授权或读取记录。仅导航。",
         obj(dict(BASE, page=PAGE), "page"), reads=False),
]
if HOST != "codex":
    VIEWS = {}
    TOOLS = [t for t in TOOLS if t["name"] in {
        "bro_status", "bro_ask", "bro_relay", "bro_finish", "bro_session", "bro_open"
    }]
    for t in TOOLS:
        t.pop("_meta", None)
        t["description"] = t["description"].replace("Codex", HOST_NAME)
SCHEMAS = {t["name"]: t["inputSchema"] for t in TOOLS}


class Problem(Exception):
    pass


class Disconnected(Problem):
    pass


def validate(schema, value):
    kind = schema["type"]
    if kind == "object":
        if type(value) is not dict or set(value) - set(schema["properties"]) or set(schema.get("required", [])) - set(value):
            raise Problem("请按工具要求填写参数。")
        for key, item in value.items():
            validate(schema["properties"][key], item)
    elif kind == "array":
        if type(value) is not list or not schema["minItems"] <= len(value) <= schema["maxItems"]:
            raise Problem("参与人数或摘录数量不符合限制。")
        for item in value:
            validate(schema["items"], item)
    elif kind == "string":
        if type(value) is not str or (schema.get("minLength", 1) and not value.strip()) or len(value) > schema.get("maxLength", 120) or "\x00" in value:
            raise Problem("文本参数为空或太长。")
        if "enum" in schema and value not in schema["enum"]:
            raise Problem("请使用已定义的参数值。")


def scope(meta):
    # 只接受明确表示对话的宿主字段。进程、工作目录、用户和最近一次调用都不能证明对话身份。
    for name in ("openai/session", "openai/threadId", "openai/conversationId", "threadId", "thread_id"):
        identity = meta.get(name)
        if isinstance(identity, str) and 8 <= len(identity) <= 256:
            prefix = "bro.thread.1:" if HOST == "codex" else "bro.thread.1:" + HOST + ":"
            return hashlib.sha256((prefix + identity).encode()).hexdigest()
    return None


def bridge(data, pending=None):
    try:
        for path, check in ((BRIDGE.parent, stat.S_ISDIR), (BRIDGE, stat.S_ISSOCK)):
            info = path.lstat()
            if not check(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                raise Problem("本机连接的所有者或文件权限有误，请重新启动布洛。")
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(165)
            if pending is not None:
                with LOCK:
                    if pending not in PENDING:
                        raise Problem("请求已取消。")
                    PENDING[pending] = sock
            sock.connect(str(BRIDGE))
            payload = dict(data, consoleVersion=8) if data.get("action") in ("control", "workspace") else data
            sock.sendall(json.dumps(payload, ensure_ascii=False).encode() + b"\n")
            with sock.makefile("rb") as stream:
                raw = stream.readline(LIMIT + 1)
            if not raw or len(raw) > LIMIT:
                raise Problem("布洛连接中断或结果过长，请在客户端检查本轮记录。")
            result = json.loads(raw)
            if result.get("error"):
                raise Problem(result["error"])
            return result
    except (FileNotFoundError, ConnectionRefusedError):
        raise Disconnected("请打开本机布洛，在设置中允许本机 " + HOST_NAME + " 连接。")
    except socket.timeout:
        raise Problem("本次等待已超时，请先查看布洛中的记录，勿重复发送。")
    except (OSError, ValueError):
        raise Problem("本机连接异常。请检查布洛是否正在运行。")


def result_text(data):
    # 保留给无组件宿主的最小文字答复，不包含原始模型提示或授权原文。
    if data.get("delivery"):
        return data["recipient"] + " · " + data["message"]
    if "replies" in data:
        lines = ["离线演示" if data.get("workspace") == "demo" else "布洛"]
        for reply in data["replies"]:
            source = reply.get("teamSource") or "Agent"
            lines.append(reply["label"] + " · " + source + "\n" + reply["text"])
        if data.get("missing"):
            lines.append("未回复  " + "、".join(data["missing"]))
        if data.get("conclusion"):
            lines.append(HOST_NAME + " · 主持\n" + data["conclusion"])
        return "\n\n".join(lines)
    return data.get("message") or "布洛已连接"


def fallback(view, payload):
    query = dict(payload, action=view)
    if view == "workspace":
        query.pop("session", None)
    initial = bridge(query)
    if view == "thread":
        if not initial.get("session"):
            raise Problem("当前会话还没有布洛记录。请先在本对话里问一位同事。")
        query["session"] = initial["session"]

    def read(page):
        try:
            if page:
                return bridge(dict(query, action="open", page=page))
            # 浏览器仅能打开此页面绑定的协作。真正的会话令牌保留在进程内。
            result = dict(bridge(query))
            if "session" in result:
                result["session"] = "active"
            return result
        except Problem as e:
            return {"error": str(e)}

    shell = render(view, local=True)
    return panel.serve(view, shell, read)


def await_direct(data, scope_id, pending, budget=50):
    # 仅查询原会话的原轮次。即使读取中断，也不能重新发送已受理的问题。
    refs = {k: data.get(k) for k in ("workspace", "session", "turn")}
    if not all(refs.values()):
        return data
    deadline = time.monotonic() + budget
    while data.get("pending") and data.get("delivery") != "review":
        if time.monotonic() >= deadline:
            break
        time.sleep(min(1, max(0, deadline - time.monotonic())))
        try:
            result = bridge(dict(refs, action="session", scope=scope_id), pending)
        except Problem:
            break
        if any(result.get(k) != v for k, v in refs.items()):
            break
        data = result
    return data


def invoke(params, pending=None):
    name, args = params.get("name"), params.get("arguments", {})
    if name not in SCHEMAS:
        raise Problem("没有这个布洛工具。")
    validate(SCHEMAS[name], args)
    if name in ("bro_inspect", "bro_manage"):
        # 管理工具仅向应用组件开放。控制数据只放在 _meta 内，不作为聊天内容或模型工具返回。
        control = {k: args[k] for k in ("op","context","fields") if k in args}
        control.setdefault("fields", {})
        payload = {"action":"control", "control":control}
        if "workspace" in args:
            payload["workspace"] = args["workspace"]
        if len(json.dumps(payload,ensure_ascii=False).encode()) > 64000:
            raise Problem("内容过长，请缩短后保存。")
        result = bridge(payload, pending)
        return {"content":[{"type":"text","text":"布洛页面已响应"}], "_meta":{"bro":result}}
    meta = params.get("_meta") or {}
    command = name[4:]
    if name == "bro_ui":
        if args.get("displayed"):
            observe("mounted " + args["view"] + " " + args["displayed"])
            return {"content": [{"type": "text", "text": "已显示"}]}
        command = "workspace" if args["view"] == "workspace" else "thread"
    payload = {k: v for k, v in args.items() if k != "view"}
    payload.update(action=command, scope=scope(meta))
    if HOST == "codex" and name == "bro_ask" and args["mode"] == "direct":
        payload["background"] = True
    if HOST != "codex":
        payload["pluginHost"] = HOST
    if name == "bro_panel":
        observe("panel " + args["view"])
        url = fallback(args["view"], payload)
        return {"content": [{"type": "text", "text": "仅用于本机分栏，不要展示、保存或转发此地址。" + url}],
                "structuredContent": {"url": url, "expiresInMinutes": 45}}
    private = name in ("bro_workspace", "bro_thread", "bro_ui")
    try:
        data = bridge(payload, pending)
        if payload.get("background") and data.get("pending"):
            data = await_direct(data, payload["scope"], pending)
        if private and command == "workspace" and data.get("managed") is True:
            data = bridge({"action":"control", "control":{"op":"state","fields":{}}}, pending)
    except Problem as e:
        if (isinstance(e, Disconnected) and name == "bro_open" and
                "session" not in args and args["page"] != "chat"):
            # 只响应明确的页面导航。知识原文、会话标识和提问不进入系统 URL。
            try:
                result = subprocess.run(["/usr/bin/open","-b","com.tongzhuo.workspace","bro://"+args["page"]],
                                        stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,
                                        stderr=subprocess.DEVNULL,timeout=5)
            except (OSError, subprocess.TimeoutExpired):
                raise Problem("请先在本机启动布洛。")
            if result.returncode:
                raise Problem("未能找到布洛。请先打开一次正式版客户端。")
            return {"content":[{"type":"text","text":"已请求打开布洛，连接后请刷新页面。"}]}
        if not private:
            raise
        data = {"error": str(e)}
        if command == "workspace" and not isinstance(e, Disconnected):
            try:
                data = bridge({"action":"control", "control":{"op":"state","fields":{}}}, pending)
            except Problem:
                pass
    if name in ("bro_workspace", "bro_thread", "bro_ask", "bro_session", "bro_relay", "bro_status", "bro_finish"):
        observe("called " + name)
    ui_meta = {"bro": data}
    if data.get("workspace") == "demo" and observe():
        ui_meta["broInspect"] = True
    if private:
        return {"content": [{"type": "text", "text": "布洛"}], "_meta": ui_meta}
    if name == "bro_status":
        data["threadLinked"] = bool(payload["scope"])
    text = result_text(data)
    # 有些宿主仅传递 content。给主持人保留必要的结构化定位信息。
    if name in ("bro_status", "bro_session"):
        text = json.dumps(data, ensure_ascii=False)
    elif name in ("bro_ask", "bro_relay"):
        refs = {k: data[k] for k in ("session", "turn", "mode", "pending", "delivery") if k in data}
        refs["relay"] = [r["id"] for r in data["replies"] if r.get("audience") == "selected"]
        text += "\n\n" + json.dumps(refs, ensure_ascii=False)
    response = {"content": [{"type": "text", "text": text}], "structuredContent": data}
    if HOST == "codex":
        response["_meta"] = ui_meta
    return response


def resource(view):
    return {"uri": uri(view), "name": VIEWS[view], "mimeType": MIME,
            "_meta": {"openai/ui": {"availableDisplayModes": ["inline", "fullscreen"],
                                    "preferredDisplayMode": "inline" if view == "answer" else "fullscreen"},
                      "ui": {"prefersBorder": view == "answer",
                             "csp": {"connectDomains": [], "resourceDomains": []}}}}


def render(view, local=False):
    page = (ROOT / "ui/index.html").read_text()
    styles = (ROOT / "ui/style.css").read_text()
    scripts = (ROOT / "ui/app.js").read_text()
    if view == "workspace" and not local:
        styles += "\n" + (ROOT / "ui/manage.css").read_text()
        scripts += "\n" + (ROOT / "ui/manage.js").read_text()
    page = page.replace("%%STYLE%%", styles)
    if local:
        scripts = (ROOT / "ui/local.js").read_text() + "\n" + scripts
    page = page.replace("%%SCRIPT%%", scripts).replace("%%VERSION%%", VERSION)
    return page.replace("%%VIEW%%", view).replace("%%TITLE%%", VIEWS[view]).replace("%%ICON%%", ICON)


def dispatch(req):
    method = req.get("method")
    params = req.get("params") or {}
    if method == "initialize":
        requested = params.get("protocolVersion")
        version = requested if requested in ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25") else "2025-11-25"
        return {"protocolVersion": version, "capabilities": {"tools": {}, "resources": {}} if VIEWS else {"tools": {}},
                "serverInfo": {"name": "bro", "title": "布洛", "version": VERSION, "icons": ICONS}}
    if method == "ping":
        return {}
    if method == "tools/list":
        observe("inventory")
        return {"tools": TOOLS}
    if method == "resources/list":
        return {"resources": [resource(view) for view in VIEWS]}
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "resources/read":
        for view in VIEWS:
            if params.get("uri") == uri(view):
                observe("read " + view)
                return {"contents": [dict(resource(view), text=render(view))]}
        raise ValueError("找不到对应的布洛页面。")
    if method == "tools/call":
        try:
            return invoke(params, req["id"])
        except Problem as exc:
            return {"isError": True, "content": [{"type": "text", "text": str(exc)}]}
    raise KeyError(method)


def reply(req):
    response = {"jsonrpc": "2.0", "id": req.get("id")}
    try:
        response["result"] = dispatch(req)
    except KeyError:
        response["error"] = {"code": -32601, "message": "不支持此方法。"}
    except ValueError:
        response["error"] = {"code": -32602, "message": "请求参数无效。"}
    except Exception:
        response["error"] = {"code": -32603, "message": "处理失败，请检查本机布洛。"}
    with LOCK:
        if req["id"] in PENDING:
            PENDING.pop(req["id"])
            print(json.dumps(response, ensure_ascii=False, separators=(",", ":")), flush=True)


def cancel(key):
    with LOCK:
        sock = PENDING.pop(key, None)
        if sock:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def main():
    with ThreadPoolExecutor(max_workers=6) as worker:
        for raw in sys.stdin.buffer:
            try:
                req = json.loads(raw)
                if not isinstance(req, dict) or not isinstance(req.get("id"), (int, str, type(None))):
                    continue
                if req.get("method") == "notifications/cancelled":
                    cancel(req.get("params", {}).get("requestId"))
                if "id" not in req:
                    continue
                with LOCK:
                    PENDING[req["id"]] = None
                if req.get("method") == "tools/call":
                    worker.submit(reply, req)
                else:
                    reply(req)
            except (ValueError, TypeError, AttributeError):
                continue
        for key in list(PENDING):
            cancel(key)


if __name__ == "__main__":
    main()
