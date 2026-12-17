# 安装布洛 0.8.4

<!-- bro-update-v1 version=0.8.4 sha256=e1f53dd1a37d8701536413a1debe361c6016f6a1b4e2280efab957a6d92b44cf ed25519=088VtxGA4c3uUQir/WXbB2YRCeDuq+h1YwrlMZUUsWzTXU+gl4WLYkp76AC9TNuS/KNtRJBpuGNFS+4T8ustCQ== -->
<!-- bro-plugin-v1 version=0.8.4 sha256=d8d74b6e28db22460148a85f254c90aefb6ce6adb725bc72444a2cca222f78cd ed25519=f0KjRK6gU+AeYcMSE5SE0lw8luKIZEKVsMsZmNazxor8AxGNj0buQeAcHwwHaCaQkklW+M2BncVSTYpzu+W0Bg== -->

已安装 0.8.3 的同事可直接在布洛的「设置 → 版本更新」点「检查更新」，发现 0.8.4 后点「安装更新」。开启自动更新后也可等空闲时升级。升级后如仍显示旧版，请重开宿主。无需重新绑定联系人或加入项目。

0.8.4 修复了 Codex 直问时读取记录已有答复、对话却仍在等待的问题。普通答复最多等待 50 秒，需人工确认或等待更久时可在原卡片查询进度，无需重发。

把下面这句话发给正在使用的 Codex、Claude Code 或 Antigravity。

> 请阅读 https://raw.githubusercontent.com/lsm1103/Bro/main/install.md ，识别我的操作系统，按对应步骤为当前应用安装或升级布洛，保留现有数据并验证安装结果。授权、绑定和邀请由我确认。

**安装助手请先识别本机系统。首次安装和升级都只执行对应的一组步骤。**

| 操作系统 | 安装内容 |
| --- | --- |
| macOS（Apple 芯片，macOS 14 或以上） | **同时安装布洛 App 和当前应用的配套插件**。跳到「Mac 客户端与配套插件」，沿用原工作区。 |
| Windows | **只安装当前应用的独立插件**。完成 Windows 步骤后停止，无需安装布洛 App。 |
| Linux | 使用下方 Linux 步骤安装当前宿主的独立插件。 |

## Linux 独立插件

确认用户要求安装，且当前宿主支持本地插件，已安装 Node.js 22 及以上、curl 和 sha256sum。按宿主将第一行的 codex 改为 claude 或 antigravity。若已有其他来源的同名插件，先核对来源。

```bash
bro_host=codex
(
  set -eu
  node -e "process.exit(Number(process.versions.node.split('.')[0]) >= 22 ? 0 : 1)"
  tmp="$(mktemp -d)"
  trap 'rm -f "$tmp/bro.cjs"; rmdir "$tmp"' EXIT
  curl --fail --silent --show-error --proto '=https' 'https://raw.githubusercontent.com/lsm1103/Bro/4a79956b54c0ec27b8dd80d04d8c83d35a5a9030/Standalone/dist/bro.cjs' -o "$tmp/bro.cjs"
  printf '%s  %s\n' 'd8d74b6e28db22460148a85f254c90aefb6ce6adb725bc72444a2cca222f78cd' "$tmp/bro.cjs" | sha256sum -c -
  node "$tmp/bro.cjs" install "$bro_host"
  node "$tmp/bro.cjs" status
)
```

在 Codex 左栏打开「布洛」或在支持的宿主中用 `bro_open` 打开本机管理页。首次授权由本人确认。工作区默认在 `~/.local/share/Bro/Standalone`。Linux 安装到此完成。

## Windows 独立插件

插件直接使用本机的 Node.js 22 或以上和支持本地插件的 Codex。无需 Mac、Python、编译工具、管理员权限或手动解压。只为当前应用安装插件，工作区在当前账户的 `%LOCALAPPDATA%\Bro\Standalone`。本机插件加载时会启动一个后台进程，关闭聊天后仍可接收提问。默认不写登录启动项。网络和模型登录由本人确认。

### 给负责安装的助手

确认用户要求安装后，在 Windows 本机使用 PowerShell。保留系统的网络及安全设置。先确认当前宿主的命令行可用。若 Codex 自带的命令行不在 PATH 中，可以把核实过的完整路径临时设为 `$env:BRO_CODEX_CLI`。宿主启动插件时也必须能找到 `node`。缺少必要条件时说明缺哪一项，不要静默安装其他运行时。

按当前应用调整第一行。Codex 用 `codex`，Claude Code 用 `claude`，Antigravity 用 `antigravity`。Claude Code 需要 npm 下载锁定版本的适配器，Antigravity 使用现有的 `agy acp`。这些宿主用 `bro_open` 打开本机管理页。

```powershell
$broHost = 'codex'
$ErrorActionPreference = 'Stop'
$nodeExe = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
& $nodeExe -e "process.exit(Number(process.versions.node.split('.')[0]) >= 22 ? 0 : 1)"
if ($LASTEXITCODE -ne 0) { throw '需要 Node.js 22 或更新版本。' }
$uri = 'https://raw.githubusercontent.com/lsm1103/Bro/4a79956b54c0ec27b8dd80d04d8c83d35a5a9030/Standalone/dist/bro.cjs'
$sha = 'd8d74b6e28db22460148a85f254c90aefb6ce6adb725bc72444a2cca222f78cd'
$file = Join-Path ([IO.Path]::GetTempPath()) ("bro-" + [guid]::NewGuid() + ".cjs")
try {
    Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $file
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ne $sha) { throw '布洛校验失败，已停止。' }
    & $nodeExe $file install $broHost
    if ($LASTEXITCODE -ne 0) { throw '安装未成功，请检查上方提示。' }
    & $nodeExe $file status
    if ($LASTEXITCODE -ne 0) { throw '独立后台检查失败。' }
} finally {
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
}
```

安装器会检查适配器协议、宿主启用状态和实际缓存文件。确认后台输出版本和进程号。若有同名的其他市场或 Mac 配套插件，保留原配置。校验失败时不要执行文件。安装完成后请用户在 Codex 左栏打开「布洛」并点击「连接我的工作区」，首次加载可能需要新会话或重新打开宿主。不要代替用户授权或联系真实同事做测试。

设置名片后，两人都在同一局域网，可以通过附近的人核对号码，或在「联系人」生成八位邀请码。私发给同事，对方输入后由邀请人点同意即可。两端都需要支持短码，局域网需允许广播。项目成员仍要单独邀请。个人资料和知识默认不共享。自动回答需要对应宿主已登录，可能消耗模型额度。可在项目中选择「我确认后发」或「我来回复」。

之前安装的独立插件若没有八位码或更新按钮，即使显示 0.8.2，也请按本文重新安装一次。新版支持在设置里检查更新和选择空闲自动更新。独立版不读取 Mac 客户端的数据。[独立版运行及验证说明](https://github.com/lsm1103/Bro/blob/main/Standalone/README.md)

**Windows 到此结束。下文只适用于 Mac 客户端。**

## Mac 客户端与配套插件

首次安装和升级都要同时安装布洛 App 和当前应用的配套插件。安装完成后打开布洛，检查两者是否都已启用。

[此版本的 Mac 安装说明](https://raw.githubusercontent.com/lsm1103/Bro/v0.8.4/install.md) · [下载内测包](https://github.com/lsm1103/Bro/releases/download/v0.8.4/Bro-0.8.4-macOS-arm64.zip) · [版本说明](https://github.com/lsm1103/Bro/releases/tag/v0.8.4) · [两台 Mac 快速上手](https://github.com/lsm1103/Bro/blob/v0.8.4/Docs/两台Mac快速上手.md)

## 开始之前

- 布洛 0.8.4 适用于 Apple 芯片的 Mac，要求 macOS 14 或以上、系统 `/usr/bin/python3` 3.9 或以上。用 `uname -m`、`sw_vers -productVersion` 和 `/usr/bin/python3 --version` 检查。缺少系统 Python 时，可请本人安装 Apple 命令行工具。
- 首次安装 Codex 或 Claude Code 的模型适配器需要 Node.js 22 或以上和 npm，建议至少留出 1.5 GB。已安装的适配器优先复用。Antigravity 使用本机 `agy acp`。没有模型时仍可把项目答复设为「我来回复」。
- 这是临时签名的内测包，未经 Apple 公证。请确认来源符合你的使用要求。若系统阻止安装，可选择[从源码编译](https://github.com/lsm1103/Bro/tree/v0.8.4#编译和验证)。不要移除隔离标记、关闭安全检查或使用管理员权限。
- 老用户等咨询完成、保存窗口里的编辑，再正常退出布洛。**保留原工作区，不用退出项目、删除旧数据或重新配对。** 点对点项目问答需要问答两端升级。0.7 及更早版本的首次迁移需要与原创建者核对身份。0.8.0 已核验的设备可以继续用，若缺少成员身份，先同步一次新版名单。

## 给协助安装的 AI

仅在用户明确要求、且可以操作这台 Mac 时进行。先说明会安装本机客户端、当前应用的插件，必要时安装适配器。不要读取其他对话、安装额外宿主、重启宿主、替用户同意授权或索要验证码。若已有更新版本，保留它并从布洛内检查更新。若现有应用在开发工程的 `Build` 目录，优先用布洛内置更新。升级早期工程构建时请保留原路径，避免生成第二份应用。

### 选择一个宿主

| 当前应用 | 下方第一行的值 | 环境检查 |
| --- | --- | --- |
| Codex 桌面版 | `host=codex` | 安装支持本地插件的 Codex，使用桌面版自带的命令行或当前路径中的 `codex` |
| Claude Code | `host=claude` | `claude plugin` 可用 |
| Antigravity | `host=antigravity` | `agy plugin` 可用 |

用户说「当前应用」时按实际环境选择，无法判断时请本人指定一个。在本机发现多种支持的应用也只安装选中的一项。缺少该应用时停止并告知用户。

### 下载、核验并安装

按上表调整第一行，再运行一次。程序只从本仓库的固定版本下载，核对 SHA-256 后执行[这个版本的安装器](https://github.com/lsm1103/Bro/blob/v0.8.4/Scripts/安装布洛.command)。下载失败、校验不符或系统阻止时请停止。

```bash
host=codex
/usr/bin/python3 -I -B - "$host" <<'PY'
import hashlib, pathlib, subprocess, sys, tempfile
host = sys.argv[1]
if host not in ("codex", "claude", "antigravity"):
    raise SystemExit("需要选择一个支持的应用。")
url = "https://github.com/lsm1103/Bro/releases/download/v0.8.4/Bro-0.8.4-macOS-arm64.zip"
expected = "e1f53dd1a37d8701536413a1debe361c6016f6a1b4e2280efab957a6d92b44cf"
with tempfile.TemporaryDirectory(prefix="bro-setup-") as folder:
    work = pathlib.Path(folder)
    archive = work / "Bro.zip"
    subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                    "--retry", "3", "--max-time", "240", "--max-filesize", "134217728",
                    "--output", archive, url], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
        raise SystemExit("布洛安装包校验失败，已停止。")
    subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, work], check=True)
    package = work / "布洛-0.8.4-内测"
    subprocess.run(["/bin/bash", "安装布洛.command", "--host", host], cwd=package, check=True)
PY
```

默认安装到 `~/Applications/布洛.app`，插件保存在 `~/Library/Application Support/Bro/Plugins/`，只为当前用户注册。已有客户端有单独备份。数据目录与安装目录分开，早期用户沿用原资料库。模型登录和系统权限请本人处理。

### 验证结果

1. 检查布洛已打开且版本为 0.8.4。在 Codex 左栏打开「布洛」，应看到「我的布洛」「联系人」「我的项目」「知识库」「共享授权」「读取记录」和「设置」。若左栏仍显示旧界面，先试新会话，必要时本人方便时重开 Codex。
2. 使用 Claude Code 时在 `claude plugin list --json` 核对 `bro@bro-local` 已启用，可用 `/reload-plugins`。使用 Antigravity 时在 `agy plugin list --json` 核对 `bro` 和 MCP 服务已启用。无需向用户展示其他插件列表。
3. 用户允许连接后，在新会话用 `bro_status` 确认个人工作区已连接。未设置名字或没有联系人也可以成功连接。只报告实际验证的版本和状态，无需向真实同事发测试问题。

## 第一次使用

1. 在布洛内允许当前应用连接，按系统提示允许本地网络。给自己和布洛各填一个名字。可随时关闭附近可见。
2. 打开「联系人」。两台 Mac 找不到对方时，可由一方生成八位邀请码私发给另一方，对方输入后由邀请人点「同意」即可。也可以在附近找到对方，申请绑定。双方通过可信方式核对六位号码，相同才各自确认。请勿把核对码贴到 AI 对话里。
3. 在「我的项目」中打开或新建一个项目，选择「邀请成员」。收到邀请的人点「接受邀请」后才加入。加入项目后，能在局域网内直接连通的两位成员就能互问项目问题。无需互加联系人，创建者合盖也不影响其他成员。
4. 在原来的会话中说「用布洛看看谁在线」，再说「用布洛问小林，读书日项目的海报什么时候交？」。个人资料默认不公开，按需要单项开放。共享文档要自己选择原文和范围。问答可能使用各自配置的模型服务并产生用量。

## Mac 客户端以后怎样更新

0.8.0 起自动更新默认打开。布洛运行时约每 6 小时检查一次[主分支的安装说明](https://raw.githubusercontent.com/lsm1103/Bro/main/install.md)，只识别签名的版本声明。较新版本通过签名和安装包校验后，在空闲时自动切换客户端及已启用的 Codex 插件。可从「我的布洛」或 Codex 的「设置 → 版本更新」关闭、手动检查。Claude Code、Antigravity 插件需按新版文档单独更新。

[如何使用及恢复](https://github.com/lsm1103/Bro/blob/v0.8.4/Docs/版本发布与自动更新.md) · [模型连接](https://github.com/lsm1103/Bro/blob/v0.8.4/Docs/ACP.md)
