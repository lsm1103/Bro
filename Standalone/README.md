# 布洛独立插件

Windows、macOS、Linux 用户只需把 [安装说明](https://raw.githubusercontent.com/lsm1103/Bro/main/install.md) 交给当前宿主。Codex 版使用已有的 Node.js 22+ 和 Codex，成品包含管理页、工具、局域网服务及 Codex 的 ACP 适配器脚本。无需安装 npm 依赖。Claude Code 另用 npm 安装它自己的适配器，Antigravity 需要本机 agy。

## 设计与交付顺序

| 阶段 | 代码与验收 |
| --- | --- |
| 合并基线 | 保留 0.8.1 成员直连和点名异步回执，重试沿用同一会话和轮次 |
| 设备与网络 | `identity.js` 管理设备签名和加密，`ledger.js` 校验项目名单、邀请和撤销，`peers.js` 通过局域网发现和 TLS 直连。两端互相创建项目、加密问答，创建者离线后成员仍可直连 |
| 工作区 | `store.js` 原子写入本机状态和 Markdown，`workspace.js` 处理管理操作，`service.js` 管理会话、知识摘录、权限、待确认答复和记录。`notifications.js` 处理系统提醒，`delivery.js` 只接收显式投递的纯文本。受限模型协议在 `acp.js` |
| 宿主接入 | `build.js` 复用仓库内的管理页、卡片、技能和图标。工具契约在 `contract.json`。Codex 通过 MCP 使用内嵌页，Antigravity 桌面端通过侧栏 Sidecar 打开同一管理页，其他宿主可使用本机浏览器管理。提供给模型的分栏地址仅限只读 |
| 分发 | `dist/bro.cjs` 同时是安装器和插件入口。`installer.js` 注册本地市场并逐文件检查缓存。安装文档固定提交和 SHA-256，Windows 测试用真实 Codex 连续安装两次并读取工具、页面和技能 |

## 运行边界

- Codex、Claude Code 和 Antigravity 共用当前系统账户的一个独立工作区，分别授权。每个聊天进程通过仅监听回环地址、需要令牌的接口连接同一后台。关闭聊天不会停止收件。默认不注册系统登录启动项，重新登录后加载插件即可启动。只要选定的宿主能被调用，原 Mac 应用无需运行。
- Windows 数据在 `%LOCALAPPDATA%\Bro\Standalone`，Mac 在 `~/Library/Application Support/Bro/Standalone`。身份密钥、联系人、授权、审计和资料依靠系统账户权限保护，不额外加密。请勿公开目录内容。原 Mac 客户端的身份和数据保留在原处，不自动迁移，已有同名配套插件时安装器会停止。两台独立设备仍须由本人绑定。
- 发现依赖本地网络的组播和 IPv4 互访。若系统询问，请本人核对网络及应用。不同子网、企业网络隔离和防火墙可能阻止发现。不要关闭安全防护。成员离线时不会收到撤销事件，重新同步后才生效。
- 自动答复使用接收方选择的已登录模型。测试连接只核验 ACP 初始化。发送真实模型请求可能产生费用。人工答复需要在「读取记录」中及时确认。个人字段默认关闭。首次引导及「共享授权 → 选择项目」明确选择的来源向所有当前和未来绑定的联系人开放。可在项目详情逐来源撤销、逐成员授权或临时确认摘录。知识库文档修改后先重新索引，再重新授权。此处的重新索引只更新由本插件管理的文档。
- 需要暂时离线时，在设置里断开局域网连接。已有用户可在设置里检查和安装更新，也可选择开启空闲自动更新。没有更新入口或其他宿主仍使用旧版时，按安装说明为相应宿主覆盖安装。多个宿主共享一个独立后台，自动更新以最后一次开启的宿主为准。移除插件请使用宿主的插件管理，先断开网络，再用同一份已校验文件运行 `node bro.cjs stop`。这些操作保留个人工作区。

## Codex 入口提醒

已连接 Codex 时，工作区只向 `codex-unread` 写入未读数（最多 100）或 `busy`，空闲时移除。入口只读取该标记，未读数量优先于正在处理。仅调整 `bro_workspace` 的标题，工具名、会话入口和资源地址保持不变。系统通知单独开关。

可见的布洛管理页通过 `bro_inspect` 等待问答状态变化，每次最多等待 8 秒，发生变化即返回。保留定时刷新处理联系人等其他变化。隐藏页面或打开表单后暂停新的等待。

MCP 服务会发送 `notifications/tools/list_changed`。已验证桌面版附带的 Codex CLI 0.180.0-alpha.5.1 重新发现工具时能读到新标题，同一会话可能仍使用缓存。由宿主决定刷新时间。隔离安装测试使用临时工作区模拟未读并在标为已读后重新检查入口。

## Antigravity 桌面端

在 Standalone 目录构建后运行 `node dist/bro.cjs install antigravity`。安装器用 `agy plugin validate --strict` 核对配置。展开 Antigravity 左栏的「插件」，打开「布洛」。没有侧栏的宿主仍可通过 `bro_open` 管理。多宿主共用后台，建议各宿主安装同一版。

- 从「我的项目 → 新建项目 → 从 Antigravity 导入」选择一个或多个项目，也可以从已有项目的「添加资料 → Antigravity 项目」关联。一个布洛项目可同时关联一个 Codex 项目和一个 Antigravity 项目，两份资料分别授权。
- 项目列表读取 `~/.gemini/config/projects`，按桌面端 `conversation_summaries.db` 中的项目 ID 匹配。需 Node.js 22.13+。仅在确认后读取对应的 `brain/<对话 ID>/.system_generated/logs/transcript.jsonl`，跳过归档、子会话、CLI 记录和工具调用。不会扫描项目文件夹。空项目可先关联，之后手动更新或启用自动更新。
- 以上本机数据格式在 macOS Antigravity 2.43.1 验证。若宿主变更索引格式，需重新核对。测试使用临时 `BRO_GEMINI_HOME`，不读取真实项目正文。

## 旧版数据迁移

此工具用于旧 Mac 上由本人明确要求的单次迁移。仅支持默认旧库 TongZhuo/Workspace、本人创建的项目和空白目标。先退出旧客户端，确认没有进行中的咨询。若有额外知识文档、共享、邀请、其他人创建的项目或非默认模型，先单独处理。请勿删除现有纯插件工作区来绕过检查。

使用 Node.js 22.13 及以上版本，在 Standalone 目录执行以下步骤。迁移和替换旧市场是两步。迁移成功后若安装失败，只重试安装。

```bash
npm ci
npm run build
node migrate-mac.js
node dist/bro.cjs install codex --replace-mac
node dist/bro.cjs status
```

迁移工具通过 SQLite 只读备份保留已提交的写前日志数据。快照和旧设备密钥备份位于 ~/Library/Application Support/Bro/MigrationBackups。不要分享此目录。迁移会校验设备公钥、原项目签名、配对关系和授权范围，转换收发记录。原始会话及旧版历史保存在旧库和快照中，不会自动发给模型。其他宿主的授权不触发安装。旧版未核验成员保留名额，不能收发项目问题。

## 开发验证

下面的命令在仓库根目录执行。构建和测试才需要 npm。开发环境的 Codex 必须支持本地插件。

```bash
cd Standalone
npm ci
npm run build
npm test
node test/install.js
# 仅在允许短暂发布虚构身份的局域网运行
node test/discovery.js
```

发布前核对成品版本、固定提交和摘要。在 Standalone 目录运行 `node sign-plugin.js`，用输出的签名声明更新公开安装文档。自动更新仅接受发布者签名的更高版本。
