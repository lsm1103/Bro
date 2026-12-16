# 连接本机智能体

在 Mac 客户端的「我的布洛 → 更改连接」中选择默认模型和运行程序。保存前可点「测试连接」，它会启动选中的程序，完成 ACP v1 版本协商后退出。布洛这一步不会主动登录、创建模型会话或发送业务问题。只测试自己信任的程序。

## 准备环境

| 运行程序 | 可执行文件 | 启动参数 | 建议 |
| --- | --- | --- | --- |
| Codex | `codex-acp` | 留空 | 先在终端中登录 Codex，再使用 [Codex 适配器](https://github.com/agentclientprotocol/codex-acp)。 |
| Claude Code | `claude-agent-acp` | 留空 | 先在终端中登录 Claude Code，再使用 [Claude 适配器](https://github.com/agentclientprotocol/claude-agent-acp)。 |
| Antigravity | `agy` | `acp`、`--process-per-session`、`--sandbox`、`--disable-telemetry` | 先运行 `agy acp --help` 确认支持，然后在终端中登录。参考 [Google 官方说明](https://antigravity.google/docs/ide/extensions/acp/)。 |

安装了普通 `codex` 和 `claude` 命令后，仍需要相应的 ACP 适配器。项目的安装脚本使用 Node.js 22 或更新版本，在用户目录安装锁定版本的两个适配器，不替换全局命令。安装和检查都从 `Bro` 目录执行。

```sh
bash Scripts/install-adapters.sh
python3 Scripts/check-acp.py
```

适配器位于 `~/Library/Application Support/Bro/Adapters/node_modules/.bin`。布洛也会查找环境变量 PATH、用户常用目录、Homebrew 和部分 Node 版本管理器目录。若终端能执行而图形应用提示未找到，请把可执行文件改成实际绝对路径。路径含空格时直接填路径，不加引号。启动参数每行一个，留空工作目录会使用临时空目录。

升级前位于 `~/Library/Application Support/TongZhuo/Adapters` 的两个适配器仍可被识别。安装脚本会比较依赖锁文件，检查版本一致时沿用现有安装。在已经配置过的设备上无需重复下载。

## 会话和授权

布洛负责保存整场会话。一个人只设置一个默认模型。参与同一场协作的不同同事可以各用自己的模型。每次调用建立一个独立进程和临时 ACP 会话，应用按当轮授权传入文字。布洛不自动恢复通用智能体的历史对话。新配置只对后续调用生效。

- 用 [ACP v1 标准输入输出](https://agentclientprotocol.com/protocol/v1/transports) 交换 JSON 消息，依次发送 `initialize`、`session/new`、`session/prompt`。只显示本轮可见文字。停止时尝试发送 `session/cancel`，并回收未退出的进程。可参考 [协议会话与取消机制](https://agentclientprotocol.com/protocol/v1/prompt-turn)。
- 布洛不向智能体开放本机文件和终端接口。收到授权请求时，选择单次拒绝或取消。每轮默认最长 180 秒，握手测试默认最长 10 秒。
- 标准的 Codex 适配器须返回只读模式后才会收到问题。Claude 适配器会收到关闭内置工具、仅使用明确指定的 MCP 服务、不保存本轮会话的 [Claude Agent SDK 选项](https://code.claude.com/docs/en/agent-sdk/typescript)。Antigravity 的预设参数会启用终端沙盒。
- **边界**　外部程序具有自己的权限、登录状态、日志和数据保留设置。上述规则限制布洛转交的内容，不能审计第三方程序自行进行的全部读写，也无法撤回已经发出的文本。自定义程序可能具有不同的能力。使用真实工作资料前，请确认该程序和模型服务符合组织要求。

## 局域网项目问答

项目 AI 每次使用新的临时目录，按本人的默认模型选用标准 ACP 适配器和默认启动参数。第一步只把项目名、可选职责、角色名、子问题和匹配共享范围的标题送入模型。需要材料时，第二步使用通过复核的连续原文作答。每步最长等待 48 秒，无法判断范围或连接失败时请本人接手。明确指定项目并设置「我来回复」时不调用项目回答模型。

已绑定的联系人省略项目时，如果双方有可用的共同项目或已开放的个人项，布洛可先用模型根据问题和共同项目名判断范围。这个步骤不会附带个人资料值。程序收到分类结果后重新核对权限，只有授权的个人字段能直接组成答复。选择项目后再进入该项目的流程。

布洛不把个人的工作原则、已有对话和工作目录附加到这些请求。项目问答会拒绝 ACP 文件、权限、终端和工具请求。对 Codex 额外请求只读模式并关闭命令工具、联网搜索和提示建议。外部命令行客户端可能加载自身配置，以上约束不能当作操作系统级隔离。

对于 macOS 已启用且指向本机回环地址的静态 HTTP 或 HTTPS 代理，布洛会向内置适配器传递该代理及例外列表。不修改系统配置，不复制代理密码或自动代理脚本。网络可用性仍以实际调用结果为准。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| 显示已找到程序，但握手失败 | 检查绝对路径、每行参数和 Node 版本。避免把普通终端命令当作 ACP 服务。 |
| 握手成功，提问提示登录 | 握手只验证协议版本。请先在对应终端工具完成登录，再重新提问。 |
| 阻止发送给 Codex | 检查适配器版本，确认当前账户允许使用只读模式。 |
| 未得到完整回复 | 检查超时、登录状态、请求额度和模型限制。中断不会由通信层自动重试。 |

运行 `swift test --filter BroACPTests` 可执行离线回归测试。测试使用系统 Python 模拟 ACP 进程，不依赖真实账号或模型。
