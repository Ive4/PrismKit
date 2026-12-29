# prism-node

零依赖跨平台伴随节点（100% Go 标准库、`CGO_ENABLED=0`），用于把 Windows / Linux / 其他 macOS 设备上的本地 AI 编程会话安全同步到 PrismKit 主机（`PrismSessionSync v1`）。

Zero-dependency cross-platform companion worker (100% Go stdlib, `CGO_ENABLED=0`) that syncs local AI coding sessions from Windows, Linux, or secondary macOS machines to a PrismKit master hub over Tailscale (`PrismSessionSync v1`).

---

## 功能特性 · Features

- **只读采集**：支持 Antigravity、Claude Code、Codex、T3 Code、Alma/Herdr、Gemini CLI、OpenCode、Cursor、Windsurf、Pi、Amp、Hermes、Aider。
- **纯 Go SQLite 读取**：内置只读 SQLite3 B-Tree 解析器（含 `.sqlite-wal` 已提交帧叠加），无 CGO 依赖；必要时自动回退至 `sqlite3 -readonly -json`。
- **安全与隐私**：
  - 默认仅允许本机回环（`127.0.0.0/8`、`::1`）与 Tailscale 网段（`100.64.0.0/10`、`fd7a:115c:a1e0::/48`）；RFC1918 局域网需显式开启 `--allow-lan`。
  - Ed25519 双向配对签名（5 分钟一次性 6 位配对码，连续失败 5 次自动作废）。
  - 请求级 Ed25519 签名 + 时间戳校验（±60s）+ 120s Nonce 防重放。
  - 默认脱敏 API Key（`sk-`、`ghp_`、`github_pat_`、`AKIA`、`xox*-`、`Bearer ` 等）并折叠超长工具输出与 Base64 噪声。
- **编排器去重**：自动将 T3 Code / Alma 会话与其底层 Codex / Claude 会话合并，保留完整轮次与 `via_orchestrator` 标记。

---

## 编译 · Build

```bash
# 从仓库根目录交叉编译 5 个平台二进制（输出至 clients/prism-node/dist/）
bash scripts/build-prism-node.sh
```

产物列表：
- `prism-node-darwin-arm64`
- `prism-node-darwin-amd64`
- `prism-node-windows-amd64.exe`
- `prism-node-linux-amd64`
- `prism-node-linux-arm64`
- `SHA256SUMS.txt`

---

## 快速开始 · Quick Start

### 1. 检查本地可采集会话 · Scan Local Sessions

```bash
prism-node scan
prism-node scan --tool codex,claude --days 7 --json
```

### 2. 生成一次性配对码并启动 · Pair via Tailscale

```bash
# 自动检测 Tailscale 100.64.x.x IP，生成 300s 有效的一次性 6 位配对码并启动服务
prism-node pair --serve

# 如需手动指定地址或允许局域网测试
prism-node pair --host 100.64.0.10 --port 37225 --ttl 300 --allow-lan --serve
```

在 PrismKit 主机的 **AI 会话工作台 → + 关联节点** 中粘贴输出的 `prism-node://pair?...` URI，或选择自动发现的 Tailscale 节点并输入 6 位配对码。

### 3. 日常运行与已配对主机管理 · Serve & Masters

```bash
# 启动监听（默认 0.0.0.0:37225，默认仅放行回环与 Tailscale IP）
prism-node serve

# 查看 / 吊销已授权的主控端
prism-node masters ls
prism-node masters revoke <master_id>
prism-node masters revoke --all
```

---

## 开机自启 · Auto-Start Service

```bash
# 安装 / 卸载 / 查看状态
prism-node service install
prism-node service status
prism-node service uninstall
```

各平台默认位置：
- **macOS**：`~/Library/LaunchAgents/io.prismkit.prism-node.plist`（LaunchAgent）
- **Linux**：`~/.config/systemd/user/prism-node.service`（systemd user service）
- **Windows**：计划任务 `PrismKitNode`（`schtasks /Create /SC ONLOGON`）

### Windows 部署示例

```powershell
# 1. 将 prism-node-windows-amd64.exe 重命名为 prism-node.exe 并放入 %LOCALAPPDATA%\PrismNode\
# 2. 注册登录自启
.\prism-node.exe service install
# 3. 首次配对（另开终端或在当前终端生成配对码）
.\prism-node.exe pair --ttl 300
```

### Linux 部署示例

```bash
chmod +x prism-node-linux-amd64
sudo mv prism-node-linux-amd64 /usr/local/bin/prism-node
prism-node service install
prism-node pair --ttl 300
```

---

## 数据与密钥文件 · State Files

默认数据目录（可通过 `--data-dir` 覆盖）：
- **macOS**：`~/Library/Application Support/PrismNode`
- **Windows**：`%APPDATA%\PrismNode`
- **Linux**：`$XDG_DATA_HOME/prism-node`（回退 `~/.local/share/prism-node`）

文件权限均为 `0600`：
- `node_identity.json`：节点 Ed25519 密钥对与元信息
- `pair_ticket.json`：临时配对票据（配对成功、过期或失败 5 次后自动删除）
- `authorized_masters.json`：已授权主控端公钥列表

---

## 测试 · Tests

```bash
cd clients/prism-node
go test -v ./...
```
