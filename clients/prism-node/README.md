# prism-node

零 CGO、跨平台统一 AI 会话引擎与桌面工作台（Pure Go、`CGO_ENABLED=0`），基于 `PrismSessionSync v1`（含防环路多 Master 扩展）将 macOS、Windows 与 Linux 设备上的本地 AI 编程会话统一索引、同步并暴露给本机网关、CLI 与 AI Agent Skill。

Pure-Go (`CGO_ENABLED=0`) unified cross-platform AI Sessions Hub engine & desktop workbench supporting `node`, `master`, and `multi_master` modes across macOS, Windows, and Linux.

---

## 三种运行模式 · Unified Role Modes

每个 `prism-node` 实例都可在三种角色间热切换（持久化于 `config.json`）：

| 模式 | 配置值 | Worker 服务 (`:37225` + UDP `:37226`) | 本机网关 (`127.0.0.1:11436`) | 远端发现 & 同步 | 多 Master 防环路中继 |
| --- | --- | :---: | :---: | :---: | :---: |
| **Node（节点）** | `node` | 开启 | 关闭 | 关闭 | 否 |
| **Master（主控）** | `master` | 关闭 | 开启 | 开启 | 否 |
| **多 Master 互通** | `multi_master` | 开启 | 开启 | 开启 | 可开关（默认开启） |

- **默认安全策略**：新建或旧版配置默认 `node` 模式，仅允许回环（`127.0.0.0/8`、`::1`）与 Tailscale 网段（`100.64.0.0/10`）；局域网 RFC1918 需显式启用 `allow_lan`。
- **统一 Ed25519 身份**：`node_identity.json` 保存单一密钥对，兼容双向配对签名、时间戳窗口（±60s）与 Nonce 防重放。
- **零环路多 Master 同步**：基于纯 Go SQLite WAL (`hub.sqlite`) 的 `synced_at_ms` 单调游标与 `origin_via_node_id` 来源追踪，`Worker C -> Master A <-> Master B` 拓扑下自动收敛且零回声循环。

---

## 核心特性 · Features

- **13+ AI 编程工具只读采集**：Antigravity、Claude Code、Codex、T3 Code、Alma/Herdr、Gemini CLI、OpenCode、Cursor、Windsurf、Pi、Amp、Hermes、Aider 及自定义目录；内置编排器去重与 API Key / 私钥自动脱敏。
- **纯 Go SQLite WAL + FTS5 中英文全文索引**：采用 `modernc.org/sqlite` 实现零 CGO 持久化存储与 CJK Bigram 分词，支持离线增量镜像（`incremental_mirror`）与按需实时查询（`live_query_only`）双模式。
- **蓝牙式按需服务发现（Opt-in Discovery）**：默认关闭且零后台流量；在 `master` / `multi_master` 模式下开启后自动探测局域网 UDP `:37226` 信标与 Tailscale 在线节点。
- **本机回环 HTTP 网关（`127.0.0.1:11436`）**：严格校验回环来源与防跨站 `POST`，提供 3 层渐进式披露接口：
  - `GET /v1/sessions/status`、`POST /v1/sessions/sync`
  - `GET /v1/sessions/digest` / `search`（L1 摘要与片段）
  - `GET /v1/sessions/outline`（L2 逐轮大纲）
  - `GET /v1/sessions/excerpt`、`GET /v1/sessions/handoff`（L3 定向摘录与跨机接力）
  - `GET /v1/control/health`、`POST /v1/control/open-ui`、`POST /v1/control/shutdown`（宿主控制通道）
- **跨平台 CLI 与 Agent Skill**：
  - `prism-sessions`（POSIX `~/.local/bin/prism-sessions` / Windows `%LOCALAPPDATA%\PrismNode\bin\prism-sessions.cmd`）：优先命中本机网关实现零冷启动查询，守护进程未运行时自动回退至直读 `hub.sqlite`。
  - `ai-session-digest` Skill：一键安装至 `~/.agents/skills/ai-session-digest/SKILL.md` 与 `~/.gemini/config/skills/ai-session-digest/SKILL.md`。

---

## 桌面端工作台与 macOS 薄壳架构 · Desktop Workbench & macOS Thin Shell

### Windows / Linux（原生 Gio 桌面工作台）

源码位于 `clients/prism-node/ui/`（Go 1.27+），采用 **守护进程 + 按需窗口子进程 IPC** 架构（关闭窗口即释放 100% GPU/字体内存，仅留极轻托盘守护进程）：

- **动态侧边栏导航**：按当前角色自动展示 **概览**、**会话工作台**、**设备管理**（`master`/`multi_master`）、**已授权主机**（`node`/`multi_master`）、**设置**，并在标题栏显示模式徽章。
- **概览页**：3 态角色切换、Worker (`:37225`) 与本机网关 (`127.0.0.1:11436`) 状态卡片、本机/远端会话计数、QR 二维码 + 6 位键帽配对码 + 倒计时、`prism-sessions` CLI / `ai-session-digest` Skill 一键安装卡、工具索引活性条。
- **多机会话工作台**：多节点筛选胶囊（全部节点 / 本机 / 各已配对节点）、工具筛选、时间范围（全部 / 24h / 7 天 / 30 天）、EN+CJK 全文搜索；右侧支持 Markdown 渲染 / 原文切换、代码块复制、涉及文件与元数据展示、导出 Markdown、复制接力 Prompt 与复制 CLI 大纲命令。
- **设备管理页**：蓝牙式服务发现开关 + 内联 6 位配对码直连、手动 URI / `host:port` 配对、已配对节点在线状态/启停/单节点同步/解除配对。
- **系统托盘**：展示当前角色与端口状态，一键打开工作台、立即同步全部节点、生成配对码并复制 URI、启停服务与退出。

### macOS（`PrismKit.app` 菜单栏薄壳 + 统一 Go 引擎）

在 macOS 上，`PrismKit.app` 不再维护重复的 Swift 会话扫描器与 SQLite 引擎，而是作为轻量菜单栏宿主：

1. 将统一编译的 `prism-node` / `prism-node-ui` 打包至 `PrismKit.app/Contents/Helpers/`；
2. 以 `--managed-by-prismkit --role <role> --gateway-port 11436` 启动后台引擎（不抢占系统托盘）；
3. 通过 `127.0.0.1:11436/v1/sessions/*` 监控状态与同步，通过 `POST /v1/control/open-ui` 按需唤起/聚焦桌面工作台窗口，退出时调用 `POST /v1/control/shutdown` 优雅关闭。

---

## 编译 · Build

```bash
# 1. 交叉编译 5 个平台的无头引擎 + prism-sessions CLI（输出至 clients/prism-node/dist/）
bash scripts/build-prism-node.sh

# 2. 编译桌面端 GUI（Windows amd64 纯 Go CGO_ENABLED=0 + Linux amd64；可选 --include-macos）
bash scripts/build-prism-node-ui.sh
```

---

## 快速开始 · Quick Start

### 1. 守护进程与模式切换

```bash
# 查看或切换角色模式（node / master / multi_master）
prism-node mode
prism-node mode multi_master

# 启动统一后台引擎（按角色自动启停 Worker :37225 与本机网关 127.0.0.1:11436）
prism-node daemon

# 桌面端受管模式（供 macOS PrismKit.app 或自定义菜单栏宿主调用，无托盘）
prism-node-ui --managed-by-prismkit --role multi_master --gateway-port 11436
```

### 2. 配对节点与同步

```bash
# 在被采集设备生成一次性 6 位配对码并启动服务
prism-node pair --serve

# 在 Master / Multi-Master 端通过 URI 配对并同步
prism-node nodes pair "prism-node://pair?..."
prism-node nodes ls
prism-node sync
```

### 3. CLI 与 AI Agent Skill 检索

```bash
# 一键安装 prism-sessions CLI 包装脚本与 ai-session-digest Skill
prism-node install-cli
prism-node install-skill

# 3 层渐进式会话检索（支持 --json）
prism-sessions status
prism-sessions digest --days 7
prism-sessions search "关键词" --node all --tool codex,claude
prism-sessions outline <global_id>
prism-sessions excerpt <global_id> --from 1 --to 5 --max-chars 6000
prism-sessions handoff <global_id> --last-turns 5
```

---

## 开机自启 · Auto-Start Service

```bash
prism-node service install
prism-node service status
prism-node service uninstall
```

各平台默认位置：
- **macOS**：`~/Library/LaunchAgents/io.prismkit.prism-node.plist`
- **Linux**：`~/.config/systemd/user/prism-node.service`
- **Windows**：计划任务 `PrismKitNode`（桌面端设置页勾选开机自启自动使用 `--minimized`）

---

## 数据与密钥文件 · State Files

默认数据目录（可通过 `--data-dir` 覆盖）：
- **macOS**：`~/Library/Application Support/PrismNode`
- **Windows**：`%APPDATA%\PrismNode`
- **Linux**：`$XDG_DATA_HOME/prism-node`（回退 `~/.local/share/prism-node`）

核心文件（敏感文件权限 `0600`）：
- `config.json`：角色模式、同步模式、网关/节点端口、已配对节点、主题与工具过滤规则
- `hub.sqlite`：纯 Go SQLite WAL + FTS5 会话库、扫描游标与远端同步进度
- `node_identity.json`：统一 Ed25519 密钥对与节点身份
- `pair_ticket.json`：临时配对票据（使用、过期或失败 5 次自动作废）
- `authorized_masters.json`：允许拉取本机会话的已授权主控端公钥列表

---

## 测试 · Tests

```bash
# 核心引擎（纯 Go, CGO_ENABLED=0）
cd clients/prism-node && CGO_ENABLED=0 go test -v -count=1 ./...

# 桌面端 UI 状态机与 IPC 套件
cd clients/prism-node/ui && CGO_ENABLED=0 go test -v -count=1 ./...
```
