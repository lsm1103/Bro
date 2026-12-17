"""只使用本地测试目录和虚构数据，不连接用户工作区。"""
import http.client
from contextlib import closing
import importlib.util
import json
import pathlib
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[2]
PLUGIN = ROOT / "Codex/plugins/bro"
SPEC = importlib.util.spec_from_file_location("bro", PLUGIN / "server.py")
bro = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bro)


class ProtocolTest(unittest.TestCase):
    def test_direct_reply_stays_in_original_turn(self):
        ticket = dict(workspace="personal", session="s", turn="t", pending=True, replies=[])
        final = dict(ticket, pending=False, replies=[{"text":"已答复"}])
        with patch.object(bro.time, "sleep"), patch.object(bro, "bridge", side_effect=[ticket, final]) as query:
            self.assertEqual(bro.await_direct(ticket, "scope", None), final)
            self.assertEqual(query.call_count, 2)
            for call in query.call_args_list:
                self.assertEqual(call.args[0], dict(action="session", scope="scope", workspace="personal", session="s", turn="t"))
        with patch.object(bro.time, "sleep"), patch.object(bro, "bridge", return_value=dict(final, turn="other")) as query:
            self.assertEqual(bro.await_direct(ticket, "scope", None, 0), ticket)
            self.assertEqual(bro.await_direct(dict(ticket, delivery="review"), "scope", None)["delivery"], "review")
            query.assert_not_called()
            self.assertEqual(bro.await_direct(ticket, "scope", None), ticket)
            query.assert_called_once()

    def test_real_stdio(self):
        with subprocess.Popen([sys.executable, "-I", "-B", "-u", str(PLUGIN / "server.py")],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
            number = 0

            def rpc(method, params=None):
                nonlocal number
                number += 1
                message = {"jsonrpc": "2.0", "id": number, "method": method, "params": params or {}}
                print(json.dumps(message), file=proc.stdin, flush=True)
                response = json.loads(proc.stdout.readline())
                self.assertEqual(response["id"], number)
                self.assertNotIn("error", response)
                return response["result"]

            meta = rpc("initialize", {"protocolVersion": "2025-11-25"})
            self.assertEqual(meta["serverInfo"]["version"], bro.VERSION)
            tools = {v["name"]: v for v in rpc("tools/list")["tools"]}
            self.assertEqual(tools["bro_workspace"]["_meta"]["openai/ui"]["entrypoints"], [{"type": "global"}])
            self.assertEqual(tools["bro_thread"]["_meta"]["openai/ui"]["entrypoints"], [{"type": "thread"}])
            self.assertEqual(tools["bro_ui"]["_meta"]["ui"]["visibility"], ["app"])
            for private in ("bro_inspect", "bro_manage"):
                self.assertEqual(tools[private]["_meta"]["ui"]["visibility"], ["app"])
                self.assertNotIn("resourceUri", tools[private]["_meta"]["ui"])
            self.assertFalse(tools["bro_ask"]["annotations"]["readOnlyHint"])
            resources = {r["uri"] for r in rpc("resources/list")["resources"]}
            self.assertEqual(resources, {bro.uri(v) for v in ("answer","thread","workspace")})
            for tool in ("bro_ask","bro_thread","bro_workspace","bro_session"):
                address = tools[tool]["_meta"]["ui"]["resourceUri"]
                part = rpc("resources/read", {"uri": address})["contents"][0]
                self.assertEqual(part["mimeType"], bro.MIME)
                self.assertNotIn("%%", part["text"])
                self.assertIn("ui/initialize", part["text"])
                self.assertNotIn("fetch(", part["text"])
                self.assertNotIn("innerHTML", part["text"])
                self.assertEqual("管理我的布洛" in part["text"] or "bro_manage" in part["text"], tool == "bro_workspace")
                self.assertEqual(part["_meta"]["ui"]["csp"]["connectDomains"], [])
                if tool == "bro_ask":
                    self.assertEqual(part["_meta"]["openai/ui"]["preferredDisplayMode"], "inline")
            # 无需启动客户端即可拒绝不在协议中的路径和完整会话。
            error = rpc("tools/call", {"name": "bro_ask","arguments": {"chat": ["全部聊天"],"file":"私有路径"}})
            self.assertTrue(error["isError"])
            proc.stdin.close()
            proc.wait(timeout=3)

    def test_console_uses_private_results_and_no_chat_context(self):
        simulated = {"context":"测试管理页","doc":"私有笔记","managed":True}
        expected = {"op":"detail","context":"测试管理页","fields":{"kind":"note","id":"test"}}
        with patch.object(bro,"bridge",return_value=simulated) as mock:
            item=bro.invoke({"name":"bro_inspect","arguments":dict(expected,workspace="personal"),
                             "_meta":{"openai/session":"测试对话不应进入配置"}})
            mock.assert_called_once_with({"action":"control","control":expected,"workspace":"personal"},None)
            self.assertEqual(item["_meta"]["bro"],simulated)
            self.assertNotIn("structuredContent",item)
            self.assertNotIn("私有笔记",str(item["content"]))
            self.assertNotIn("测试管理页",str(item["content"]))
        for view in ("answer", "thread", "workspace"):
            self.assertNotIn("bro_manage",bro.render(view,local=True))

    def test_invitation_stays_in_private_ui(self):
        state = {"shortInvite": {"digits": "01234567"}}
        for op, fields in [("makeCode", {}), ("cancelCode", {}), ("useCode", {"code": "01234567"}),
                           ("approveCode", {"id": "申请"})]:
            with patch.object(bro, "bridge", return_value=state) as mock:
                args = {"op": op, "fields": fields, "context": "测试管理页"}
                item = bro.invoke({"name": "bro_manage", "arguments": dict(args, workspace="personal")})
                self.assertEqual(mock.call_args[0][0]["control"], args)
                self.assertEqual(item["_meta"]["bro"], state)
                self.assertNotIn("01234567", str(item["content"]))
                self.assertNotIn("structuredContent", item)

    def test_management_cannot_be_smuggled_in_a_chat_call(self):
        for name, args in [
             ("bro_status",{"control":{"op":"share"}}),
             ("bro_open",{"page":"team","op":"join"}),
             ("bro_ui",{"view":"workspace","op":"policy"}),
             ("bro_inspect",{"op":"share"}),
             ("bro_manage",{"op":"join","fields":{"invite":"BRO4-test"}}),
             ("bro_manage",{"op":"agent","fields":{"executable":"任意命令"}}),
             ("bro_manage",{"op":"share","fields":{"path":"任意路径"}}),
             ("bro_manage",{"op":"policy","fields":{"keywords":"不应该支持"}})]:
            with patch.object(bro,"bridge") as mock, self.assertRaises(bro.Problem):
                bro.invoke({"name":name,"arguments":args})
            mock.assert_not_called()

    def test_unconnected_console_can_ask_for_permission_without_model_access(self):
        with patch.object(bro,"bridge",side_effect=[bro.Problem("尚未允许"),{"managed":False,"workspace":"personal","consoleVersion":5,"roles":[]}]) as mock:
            result=bro.invoke({"name":"bro_workspace","arguments":{}})
            self.assertFalse(result["_meta"]["bro"]["managed"])
            self.assertEqual(mock.call_args[0][0]["control"]["op"],"state")
        with patch.object(bro,"bridge",side_effect=bro.Problem("尚未允许")) as mock:
            with self.assertRaises(bro.Problem): bro.invoke({"name":"bro_status","arguments":{}})
            self.assertEqual(mock.call_count,1)

    def test_only_session_scope_is_forwarded(self):
        self.assertIsNone(bro.scope({"openai/subject":"账号编号", "openai/organization":"组织编号"}))
        payload = {"name":"bro_workspace","arguments":{},
                   "_meta":{"openai/session":"demo-session-aaa","openai/userLocation":{"city":"不传的位置"}}}
        with patch.object(bro,"bridge",return_value={"roles":[{"name":"甲"}]}) as bridge:
            view = bro.invoke(payload)
            actual = bridge.call_args.args[0]
            self.assertCountEqual(actual, ["action","scope"])
            self.assertEqual(len(actual["scope"]),64)
            self.assertNotIn("demo-session-aaa",str(actual))
            self.assertNotIn("甲", str(view["content"]))
            self.assertEqual(view["_meta"]["bro"]["roles"][0]["name"],"甲")
        self.assertNotEqual(bro.scope({"openai/session":"demo-session-aaa"}),bro.scope({"openai/session":"demo-session-bbb"}))

    def test_disconnected_launch_is_explicit_and_only_for_fixed_pages(self):
        with patch.object(bro,"bridge",side_effect=bro.Disconnected("未连接")),patch.object(bro.subprocess,"run") as launch:
            item = bro.invoke({"name":"bro_workspace","arguments":{}})
            self.assertIn("error",item["_meta"]["bro"])
            with self.assertRaises(bro.Problem):
                bro.invoke({"name":"bro_status","arguments":{"workspace":"demo"}})
            with self.assertRaises(bro.Problem):
                bro.invoke({"name":"bro_open","arguments":{"page":"chat","session":"不可外发"}})
            with self.assertRaises(bro.Problem):
                bro.invoke({"name":"bro_open","arguments":{"page":"team?extra=value"}})
            launch.assert_not_called()
            launch.return_value.returncode=0
            bro.invoke({"name":"bro_open","arguments":{"page":"agents"}})
            launch.assert_called_once()
            self.assertEqual(launch.call_args.args[0],["/usr/bin/open","-b","com.tongzhuo.workspace","bro://agents"])

    def test_refuse_extra_parameters_before_socket(self):
        with patch.object(bro,"bridge") as bridge:
            for args in [{"workspace":"demo","scope":"其他会话"},{"workspace":"personal","role":"任意"},
                         {"workspace":"demo","session":"读取全部"},{"workspace":"自动"}]:
                with self.assertRaises(bro.Problem):
                    bro.invoke({"name":"bro_status","arguments":args})
            bridge.assert_not_called()

    def test_unix_peer_and_permissions(self):
        with tempfile.TemporaryDirectory() as root, socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as server:
            endpoint = pathlib.Path(root) / "bro.sock"
            server.bind(str(endpoint))
            server.listen(1)
            server.settimeout(3)
            received = []

            def listen():
                conn,_ = server.accept()
                with conn:
                    with conn.makefile("rb") as stream:
                        received.append(json.loads(stream.readline()))
                    conn.sendall(b'{"workspace":"demo"}\n')

            with patch.object(bro,"BRIDGE",endpoint):
                endpoint.chmod(0o666)
                with self.assertRaises(bro.Problem):
                    bro.bridge({"action":"status"})
                endpoint.chmod(0o600)
                worker = threading.Thread(target=listen)
                worker.start()
                self.assertEqual(bro.bridge({"action":"status"}), {"workspace":"demo"})
                worker.join(4)
                self.assertEqual(received,[{"action":"status"}])

    def test_untrusted_link_is_not_a_socket(self):
        with tempfile.TemporaryDirectory() as root:
            folder = pathlib.Path(root)
            private = folder/"record"
            private.write_text("内容")
            (folder/"bro.sock").symlink_to(private)
            with patch.object(bro,"BRIDGE",folder/"bro.sock"),self.assertRaises(bro.Problem):
                bro.bridge({"action":"status"})
            self.assertEqual(private.read_text(),"内容")

    def test_local_panel_rejects_offsite_and_out_of_scope(self):
        data = {"workspace":"demo","session":"only-for-bridge","turns":[{"question":"仅本页面能看"}]}
        with patch.object(bro,"bridge",return_value=data) as service:
            url = bro.fallback("thread",{"workspace":"demo","scope":"a"*64})
            p = urllib.parse.urlsplit(url)
            self.assertEqual(p.hostname,"127.0.0.1")
            self.assertFalse(p.query)
            self.assertNotIn("only-for-bridge",url)
            origin = "http://"+p.netloc
            header = {"Authorization":"Bearer "+p.fragment,"Origin":origin,"Content-Type":"application/json"}
            def run(method,path,headers,body="{}"):
                with closing(http.client.HTTPConnection(p.hostname,p.port,timeout=3)) as conn:
                    conn.request(method,path,body=body,headers=headers)
                    resp = conn.getresponse()
                    self.assertIsNone(resp.getheader("Access-Control-Allow-Origin"))
                    self.assertEqual(resp.getheader("Cache-Control"),"no-store")
                    return resp.status,resp.read().decode()
            try:
                code,shell = run("GET","/",{})
                self.assertEqual(code,200)
                self.assertNotIn("仅本页面能看",shell)
                self.assertNotIn(p.fragment,shell)
                self.assertEqual(run("GET","/notes",{})[0],404)
                self.assertEqual(run("POST","/view",{})[0],403)
                self.assertEqual(run("POST","/view",dict(header,Origin="https://example.invalid"))[0],403)
                self.assertEqual(run("POST","/view",dict(header,Host="example.invalid"))[0],403)
                self.assertEqual(run("POST","/view",dict(header,Authorization="Bearer wrong"))[0],403)
                self.assertEqual(run("POST","/open",header,'{"page":"grants"}')[0],403)
                self.assertEqual(run("POST","/ask",header)[0],403)
                code,content = run("POST","/view",header,'{"session":"unknown"}')
                self.assertEqual(code,200)
                self.assertEqual(json.loads(content)["turns"][0]["question"],"仅本页面能看")
                self.assertNotIn("only-for-bridge",content)
                self.assertEqual(service.call_args.args[0]["session"],"only-for-bridge")
            finally:
                bro.panel.PAGES[p.port].active=False
            self.assertEqual(run("POST","/view",header)[0],403)


if __name__ == "__main__":
    unittest.main()
