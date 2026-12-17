import Foundation
import BroACP

/// 仅使用系统 Python 的标准库模拟独立的标准输入输出进程，不接触网络或实际智能体。
enum FakeACP {
    static func configuration(
        _ scene: String, directory: URL? = nil, marker: URL? = nil
    ) -> ACPConfiguration {
        ACPConfiguration(executable: "/usr/bin/python3",
                         arguments: ["-I", "-S", "-u", "-c", fixture, scene, marker?.path ?? ""],
                         workingDirectory: directory?.path)
    }

    private static let fixture = #"""
import os, sys, signal, time, json
scene, marker = sys.argv[1:3]

def read():
    return json.loads(sys.stdin.buffer.readline())

def send(payload, split=False):
    data = json.dumps(dict(payload,jsonrpc="2.0"),ensure_ascii=False).encode("utf-8") + b"\r\n"
    if split:
        pivot = data.index("您".encode("utf-8"))+1
        os.write(1,data[:pivot])
        time.sleep(0.025)
        os.write(1,data[pivot:])
    else:
        sys.stdout.buffer.write(data)

def update(text,kind="agent_message_chunk",session="A",split=False):
    send({"method":"session/update","params":{"sessionId":session,"update":{"sessionUpdate":kind,
          "content":{"type":"text","text":text}}}},split)

def rpc(id,method,params):
    send({"id":id,"method":method,"params":dict(params,sessionId="A")})
    result = read()
    assert result["id"]==id and result["jsonrpc"]=="2.0"
    return result

def record(text):
    with open(marker,"a",encoding="utf-8") as f:
        print(text,file=f)

if scene == "exit":
    sys.exit(8)
request = read()
assert request["method"]=="initialize" and request["jsonrpc"]=="2.0"
assert request["params"]["protocolVersion"]==1
caps = request["params"]["clientCapabilities"]
assert caps["fs"]=={"readTextFile":False,"writeTextFile":False} and caps["terminal"]==False
if scene == "malformed":
    print("格式错误，隐私信息不可回显")
    sys.exit(0)

send({"id":request["id"],"result":{"protocolVersion":2 if scene=="version" else 1,"agentCapabilities":{}}})
if scene == "probe":
    record("握手结束" if not sys.stdin.buffer.readline() else "收到额外请求")
    sys.exit(0)
request = read()
assert request["method"]=="session/new" and request["params"]["mcpServers"]==[]
assert os.path.samefile(request["params"]["cwd"], os.getcwd()) and os.path.isabs(request["params"]["cwd"])
if scene == "auth":
    send({"id":request["id"],"error":{"code":-32000,"message":"登录失败，隐私信息不可回显"}})
    sys.exit(0)
send({"id":request["id"],"result":{"sessionId":"A"}})
if scene == "stuck":
    signal.signal(signal.SIGTERM,signal.SIG_IGN)
    record(str(os.getpid()))
    time.sleep(15)
    sys.exit(1)
request = read()
assert request["method"]=="session/prompt" and request["params"]["sessionId"]=="A"
prompt = request["params"]["prompt"]
assert len(prompt)==1 and prompt[0]["type"]=="text"
if scene == "cancel":
    signal.signal(signal.SIGTERM,signal.SIG_IGN)
    record(str(os.getpid()))
    packet = read()
    assert packet=={"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"A"}}
    record("已取消")
    time.sleep(15)
    sys.exit(1)
elif scene == "denied":
    allow = {"optionId":"0","kind":"allow_always"}
    deny = {"optionId":"1","kind":"reject_once"}
    decision = rpc(3,"session/request_permission",{"options":[allow,deny]})["result"]["outcome"]
    assert decision == {"outcome":"selected","optionId":"1"}
    result = rpc("p","session/request_permission",{"options":[allow]})
    assert result["result"]["outcome"] == {"outcome":"cancelled"}
    for method in ["fs/read_text_file","fs/write_text_file","terminal/create","extension/unsupported"]:
        response = rpc("test",method,{"path":marker,"content":"禁止写入"})
        assert response["error"]["code"]==-32601 and "result" not in response
    update("已拒绝全部请求")
elif scene == "ok":
    sys.stderr.write("日志中可能包含敏感内容"*9000)
    update("不应显示","agent_thought_chunk")
    update("不是本轮内容",session="B")
    update("您",split=True)
    update("好！")
    update(prompt[0]["text"])
elif scene == "cwd":
    update(os.getcwd())
elif scene == "length":
    update(str(len(prompt[0]["text"])))
elif scene == "truncated":
    update("不完整的回复")

stop = {"truncated":"max_tokens","cancelled":"cancelled"}.get(scene,"end_turn")
send({"id":request["id"],"result":{"stopReason":stop}})
"""#
}
