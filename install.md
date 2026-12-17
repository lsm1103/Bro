# 布洛 0.8.8 纯插件安装说明

<!-- bro-plugin-v1 version=0.8.8 sha256=1f852f0d8f053cddea97d84ef435be7c074fa57b67520ce0a14e557df532ac95 ed25519=BxH1JhkO37TMbPNYJ5EQ16M6U9wtKCnLsWWTWlCae3KjtAHx1VVE2iO7ZbbYQqSKOe03vz7zaj+kARbJESpGDQ== -->

macOS、Windows、Linux 统一使用纯插件。Mac 客户端已停止开发，不要安装、启动、更新或移除旧 App。只为当前宿主安装插件。授权、绑定和邀请由本人确认。已有更高版本时不要降级。已安装纯插件的用户也可在「设置 → 版本更新」检查更新。

## macOS 和 Linux

macOS 上若已有旧布洛客户端数据或旧配套插件，请先确认是否迁移。需要迁移时，请按[旧版数据迁移说明](https://github.com/lsm1103/Bro/blob/v0.8.8/Standalone/README.md#旧版数据迁移)从 0.8.8 源码包执行，迁移并安装后停止。不得覆盖现有工作区或自动创建新身份替代旧身份。

确认用户要求安装，且当前宿主支持本地插件，已安装 Node.js 22 及以上、curl 和 sha256sum 或 shasum。按宿主将第一行的 codex 改为 claude 或 antigravity。若已有其他来源的同名插件，先核对来源。

```bash
bro_host=codex
(
  set -eu
  node -e "process.exit(Number(process.versions.node.split('.')[0]) >= 22 ? 0 : 1)"
  tmp="$(mktemp -d)"
  trap 'rm -f "$tmp/bro.cjs"; rmdir "$tmp"' EXIT
  curl --fail --silent --show-error --proto '=https' 'https://raw.githubusercontent.com/lsm1103/Bro/355695d729ab3469a15c3f0011a4dd7d32fa68de/Standalone/dist/bro.cjs' -o "$tmp/bro.cjs"
  if command -v sha256sum >/dev/null 2>&1; then
    verify_bro_file() { sha256sum -c -; }
  else
    verify_bro_file() { shasum -a 256 -c -; }
  fi
  printf '%s  %s\n' '1f852f0d8f053cddea97d84ef435be7c074fa57b67520ce0a14e557df532ac95' "$tmp/bro.cjs" | verify_bro_file
  node "$tmp/bro.cjs" install "$bro_host"
  node "$tmp/bro.cjs" status
)
```

在 Codex 左栏打开「布洛」或在支持的宿主中用 `bro_open` 打开本机管理页。首次授权由本人确认。macOS 工作区默认在 `~/Library/Application Support/Bro/Standalone`，Linux 默认在 `~/.local/share/Bro/Standalone`。macOS 和 Linux 安装到此完成。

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
$uri = 'https://raw.githubusercontent.com/lsm1103/Bro/355695d729ab3469a15c3f0011a4dd7d32fa68de/Standalone/dist/bro.cjs'
$sha = '1f852f0d8f053cddea97d84ef435be7c074fa57b67520ce0a14e557df532ac95'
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
