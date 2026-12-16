# 安装布洛 Bro 0.7.0

在日常用的 AI 应用里，发送这一句就能开始。

> 请阅读 https://raw.githubusercontent.com/lsm1103/Bro/v0.7.0/install.md ，按文档帮我在这台 Mac 安装布洛和当前应用的插件，校验后打开项目组页面，授权和入组由我自己确认。

安装完成后，你会在布洛看到「附近的项目组」。加入项目后，在原来的输入框说「用布洛看看谁在线」，再说「用布洛问小林，借阅页面的归还日期怎样显示？」。将小林换成组员姓名或布洛名字。

[下载本版内测包](https://github.com/lsm1103/Bro/releases/download/v0.7.0/Bro-0.7.0-macOS-arm64.zip) · [发布说明](https://github.com/lsm1103/Bro/releases/tag/v0.7.0) · [两台 Mac 快速上手](https://github.com/lsm1103/Bro/blob/v0.7.0/Docs/两台Mac快速上手.md)

## 给协助安装的 AI

在用户明确要求安装后，只在用户的这台 Mac 上操作。远程代码环境无法替用户安装桌面插件。先说明将安装一个本机客户端和当前应用的插件，可能还需要模型适配器。保留已有团队、个人资料和宿主配置。遇到系统许可、模型登录或入组核对，请让本人操作。

### 1. 选当前应用

只安装用户指定的宿主。用户只说「当前应用」时，按实际运行环境选一行。无法判断时问一次，在本机检测到多个应用也不要全部安装。

| 当前应用 | 下方程序里的 `host` | 安装后在哪里用 |
| --- | --- | --- |
| Codex 桌面版 | `codex` | 左栏「布洛」打开完整管理页，任意会话都能提问 |
| Claude Code | `claude` | 新会话说「用布洛打开团队」，或使用 `/bro:bro` |
| Antigravity | `antigravity` | 启用布洛插件后在会话请求使用布洛，管理操作在客户端完成 |

### 2. 检查环境

- 需要 Apple 芯片、macOS 14 及以上、系统 `/usr/bin/python3` 3.9 及以上。可用 `uname -m`、`sw_vers -productVersion`、`/usr/bin/python3 --version` 核对。缺少系统 Python 时可通过 `xcode-select --install` 请求安装 Apple 命令行工具，等待本人确认。
- 内测包约 3 MB。使用 Codex 或 Claude Code 并首次安装模型适配器时，建议另留至少 1.5 GB 空间。在一台 Apple 芯片 Mac 上从空缓存安装约用 2 分钟，两个适配器及依赖占约 758 MB，npm 缓存约 302 MB。实际用时和体积因环境而异。已有适配器会优先复用，Antigravity 直接使用本机 `agy`。
- Codex 使用桌面版自带或 PATH 中的 `codex`，需支持本地插件。Claude Code 需要 `claude plugin`，Antigravity 需要 `agy plugin`。已安装但无法找到时，检查 `~/.local/bin`、`/opt/homebrew/bin` 和 `/usr/local/bin`。缺少对应应用时先告知用户，不代装其他宿主。
- 已运行布洛时，先等咨询结束、保存编辑，再正常退出布洛。不要强制结束进程、重启用户的 AI 应用、退出团队、移除旧资料或创建新团队来完成升级。
- 这是临时签名的内测版本，未经 Apple 公证。用户或组织不认可安装来源时请停止，提供[源码构建方式](https://github.com/lsm1103/Bro#编译和验证)。不要关闭系统安全检查、移除隔离标记或使用管理员权限。

### 3. 下载、核验并安装

下面的程序默认选 Codex。在 Claude Code 中将第一行的 `codex` 改成 `claude`，在 Antigravity 中改成 `antigravity`。**只运行一次**。手动安装也可用同一段程序。请先核对[安装器源码](https://github.com/lsm1103/Bro/blob/v0.7.0/Scripts/安装布洛.command)，仅从本仓库下载固定版本。校验值不符即停止。

```bash
host=codex
/usr/bin/python3 -I -B - "$host" <<'PY'
import hashlib, pathlib, subprocess, sys, tempfile
host = sys.argv[1]
if host not in ("codex", "claude", "antigravity"):
    raise SystemExit("请选择一个支持的宿主。")
url = "https://github.com/lsm1103/Bro/releases/download/v0.7.0/Bro-0.7.0-macOS-arm64.zip"
expected = "269046ffe6f3623f9c251cde1d408b32a68d4361408d28899016cf0d59c300c1"
with tempfile.TemporaryDirectory(prefix="bro-setup-") as folder:
    work = pathlib.Path(folder)
    archive = work / "Bro.zip"
    subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "3", "--max-time", "240", "--output", archive, url], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
        raise SystemExit("布洛安装包校验失败，已停止。")
    subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, work], check=True)
    package = work / "布洛-0.7.0-团队内测"
    subprocess.run(["/bin/bash", "安装布洛.command", "--host", host], cwd=package, check=True)
PY
```

安装在当前系统用户下进行。客户端位于 `~/Applications/布洛.app`，插件文件在 `~/Library/Application Support/Bro/Plugins/`，由对应宿主命令行注册。客户端在本机保存 SQLite 和 Markdown，旧版沿用原有目录。安装程序会备份同一应用的旧版本，不替换未知的同名文件。

使用 Codex 或 Claude Code 自动答复时，若缺少适配器，安装器会尝试使用 Node.js 22 以上和 npm 按锁文件安装两个 ACP 适配器。Antigravity 直接使用 `agy acp`。模型登录、网络策略和额度由用户所在环境决定。适配器尚未就绪时可先用「我来回复」。详见[模型连接](https://github.com/lsm1103/Bro/blob/v0.7.0/Docs/ACP.md)。

### 4. 确认结果

检查安装器的成功提示，再按对应应用验证。只报告布洛是否安装、版本和连接状态，避免把其他插件清单写进聊天。

- **Codex** 打开左栏「布洛」，应看到团队成员、我的项目、我的 Agent、知识库、共享授权、读取记录和设置。若菜单尚未刷新，请在方便时重新打开 Codex。
- **Claude Code** 在 `claude plugin list --json` 中找 `bro@bro-local`，版本应为 0.7.0 且启用。打开新会话或执行 `/reload-plugins`。
- **Antigravity** 在 `agy plugin list --json` 中找名为 `bro` 的启用项，应包含技能和 MCP 服务。需要时新开会话。
- 本人确认连接后，在当前宿主用布洛的 `bro_status` 查看是否连接到个人工作区。新用户尚未入组属于正常状态。不要发送测试问题、读取历史对话、自动批准权限或索取邀请凭据。若当前会话尚未加载工具，说明需要新开会话，不能把安装成功当成已完成团队联调。

## 首次打开，由本人完成

1. 在布洛窗口点「允许并记住」。系统询问本地网络权限时选择允许。以后按 ⌘, 可单独关闭某个宿主的连接。若正在离线演示，请先切到「我的工作区」。
2. **已有团队**直接看成员和项目，保留原有配对。**新同事**在「附近的项目组」选择项目、填自己的显示名、给布洛起名，提交申请。**管理员**若还没有团队，可选「创建项目组」。
3. 双方在两分钟内通过可信渠道核对六位号码，一致才确认。只显示团队名或隐藏的项目组需管理员私发一次性邀请，在布洛界面粘贴。不要把邀请贴到 AI 对话里。
4. 本项目问题默认由 AI 直接答。其他项目、未共享文件、私人问题默认不答。知识要自己选中并确认段落后才共享，默认给当前项目全组，可改成指定同事。可随时在「共享授权」撤销，在「读取记录」核查。
5. 两台 Mac 需在能互访的局域网，主机和接收方要在线。项目主机负责转发，能接触转发正文。模型服务可能收到获准的问题和资料并消耗额度。建议先用虚构问题试用。本版支持一个团队下有多个项目，暂未开放项目外好友。

## 已有团队怎样升级

管理员和同事都安装 0.7.0。先等正在进行的咨询结束，退出旧版布洛，按上文升级。无需退出团队、删除工作区或重新配对。主机升级期间会短暂离线。保留原项目、成员和既有授权，其他本机项目仍仅自己可见。

管理员在 Mac 侧栏的项目旁点「… → 添加项目成员」，或在 Codex 的「布洛 → 我的项目 → 添加成员」勾选同事并保存。离线同事重连后同步。收到一次性邀请的申请时，管理员可以指定一个项目，也可以先选「仅加入团队」。从附近申请加入的同事进入其申请的项目。

遇到问题时请参考[两台 Mac 快速上手](https://github.com/lsm1103/Bro/blob/v0.7.0/Docs/两台Mac快速上手.md)。插件规范见 [Codex](https://developers.openai.com/plugins/build/plugins)、[Claude Code](https://code.claude.com/docs/en/plugins-reference) 和 [Antigravity](https://antigravity.google/docs/build-plugins/)。
