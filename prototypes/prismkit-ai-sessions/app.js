// SPDX-License-Identifier: MIT
(function () {
  const ICONS = {
    all: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l8 4.5-8 4.5-8-4.5L12 3z"/><path d="M4 12l8 4.5 8-4.5"/><path d="M4 16.5L12 21l8-4.5"/></svg>`,
    mac: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4.5" width="18" height="12" rx="2"/><path d="M1.5 19h21"/></svg>`,
    win: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="7" height="7" rx="1"/><rect x="13" y="4" width="7" height="7" rx="1"/><rect x="4" y="13" width="7" height="7" rx="1"/><rect x="13" y="13" width="7" height="7" rx="1"/></svg>`,
    linux: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="16" height="6" rx="1.5"/><rect x="4" y="14" width="16" height="6" rx="1.5"/><circle cx="8" cy="7" r="0.8"/><circle cx="8" cy="17" r="0.8"/></svg>`,
    spark: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8L12 3z"/></svg>`,
    code: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M8 7l-5 5 5 5M16 7l5 5-5 5M13.5 5l-3 14"/></svg>`,
    term: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="2.5"/><path d="M7.5 9.5L10.5 12l-3 2.5M12.5 14.5h4"/></svg>`,
    search: `<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><circle cx="10.8" cy="10.8" r="6.2"/><path d="M15.4 15.4L20 20"/></svg>`,
    copy: `<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="11" height="11" rx="2"/><path d="M6.5 15h-.7A1.8 1.8 0 014 13.2V5.8A1.8 1.8 0 015.8 4h7.4A1.8 1.8 0 0115 5.8v.7"/></svg>`,
    folder: `<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 7.2A2 2 0 015.5 5.2h4l2.1 2.6h6.9a2 2 0 012 2V17a2 2 0 01-2 2h-13a2 2 0 01-2-2V7.2z"/></svg>`,
    refresh: `<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M20 7.5A8 8 0 105.2 16.5"/><path d="M20 3.5v4h-4"/></svg>`,
    radar: `<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="2"/><path d="M16.2 7.8a6 6 0 010 8.4M7.8 16.2a6 6 0 010-8.4"/><path d="M19.1 4.9a10 10 0 010 14.2M4.9 19.1a10 10 0 010-14.2"/></svg>`,
    check: `<svg viewBox="0 0 16 16" width="10" height="10" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M3.2 8.2l3 3 6.6-6.6"/></svg>`,
    trash: `<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M4 4l8 8M12 4l-8 8"/></svg>`,
    warn: `<svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3.5L2.5 20h19L12 3.5z"/><path d="M12 9.5v4.5M12 17h.01"/></svg>`,
  };

  function platformIcon(os) {
    if (os === "windows") return ICONS.win;
    if (os === "linux") return ICONS.linux;
    return ICONS.mac;
  }

  // Exact 13 tools from AISessionToolCatalog (excluding custom)
  const TOOL_CATALOG = [
    { id: "antigravity", name: "Antigravity", count: 51, detected: true, icon: ICONS.spark },
    { id: "claude", name: "Claude Code", count: 22, detected: true, icon: ICONS.term },
    { id: "codex", name: "Codex", count: 48, detected: true, icon: ICONS.code },
    { id: "t3code", name: "T3 Code", count: 56, detected: true, icon: ICONS.all },
    { id: "alma", name: "Alma / Herdr", count: 17, detected: true, icon: ICONS.term },
    { id: "gemini", name: "Gemini CLI", count: 0, detected: false, icon: ICONS.spark },
    { id: "opencode", name: "OpenCode", count: 0, detected: false, icon: ICONS.code },
    { id: "cursor", name: "Cursor", count: 0, detected: false, icon: ICONS.code },
    { id: "windsurf", name: "Windsurf", count: 0, detected: false, icon: ICONS.spark },
    { id: "pi", name: "Pi", count: 0, detected: false, icon: ICONS.all },
    { id: "amp", name: "Amp", count: 0, detected: false, icon: ICONS.spark },
    { id: "hermes", name: "Hermes", count: 0, detected: false, icon: ICONS.term },
    { id: "aider", name: "Aider", count: 0, detected: false, icon: ICONS.term },
  ];

  const NETWORK_INTERFACES = [
    { name: "", title: "自动（全部网卡）", badge: "0.0.0.0", badgeKind: "neutral", monospacedBadge: true, right: "优先 Tailscale", up: true, linkLocal: false },
    { name: "utun4", title: "Tailscale", badge: "Tailscale", badgeKind: "safe", monospacedBadge: false, right: "100.64.12.2", up: true, linkLocal: false },
    { name: "en0", title: "Wi-Fi", badge: "局域网", badgeKind: "info", monospacedBadge: false, right: "192.168.1.18", up: true, linkLocal: false },
    { name: "bridge0", title: "Thunderbolt Bridge", badge: "当前离线", badgeKind: "check", monospacedBadge: false, right: "169.254.10.2（仅链路本地）", up: false, linkLocal: true },
  ];

  const SESSIONS = [
    {
      id: "s1",
      title: "重构 AI 会话独立设置与主设置边界",
      nodeId: "local",
      nodeName: "本机",
      platform: "macos",
      tool: "antigravity",
      via: "",
      project: "PrismKit",
      path: "/Users/ive4/Projects/PrismKit",
      branch: "main",
      updated: "刚刚",
      days: 0,
      turns: [
        {
          index: 1,
          time: "17:02",
          user: "现在很多 AI 会话设置都堆在 PrismKit 主设置里，不太合理。把功能设置收回到 AI 会话独立窗口里，先出一版可交互原型。",
          assistant: "已完成设置边界重构：\n\n### 职责划分\n- **PrismKit 主设置 → AI 会话（精简后）**：仅保留总开关、启动入口、全局快捷键、菜单栏快捷入口与只读状态概览。\n- **AI 会话独立窗口 → 设置（`⌘,`）**：内置 4 个分页：`采集与隐私`、`网关与 CLI`、`同步与网络`、`阅读与导出`。\n- **AI 会话独立窗口 → 设备管理**：专注已注册设备、服务发现与手动配对；去掉重复的绑定网卡卡片，改为跳到 `设置 → 同步与网络`。\n\n| 配置项 | 调整前 | 调整后 |\n| --- | --- | --- |\n| 13 个 AI 工具 / 脱敏 / 去重 / 排除路径 | PrismKit 主设置 | AI 会话 → 采集与隐私 |\n| 网关端口 / 自动启动 / CLI 与 Skill | PrismKit 主设置 | AI 会话 → 网关与 CLI |\n| 节点角色 / 同步策略 / 绑定网卡 | 分散在两处 | AI 会话 → 同步与网络 |\n| 全局快捷键 / 总开关 / 菜单栏 | PrismKit 主设置 | 保留在 PrismKit 主设置 |\n\n```swift\n// 点击右下角齿轮按钮或按下 ⌘, 打开窗口内设置\nui.activeMode = .settings\n```\n\n> 点击顶栏「PrismKit 主设置（精简后）」可以直观对比两端瘦身后的状态联动。",
          tools: ["read_file AISessionSettingsView.swift", "read_file AISessionWorkbenchView.swift", "write_file prototypes/prismkit-ai-sessions/"],
        },
        {
          index: 2,
          time: "17:06",
          user: "阅读和导出相关的设置也补上，先标记哪些是新增建议。",
          assistant: "已在 `设置 → 阅读与导出` 中补充以下选项，并以「新增建议」徽章标识：\n- 默认对话渲染格式（Markdown / 纯文本原文）\n- 工具调用摘要默认状态（折叠 / 展开）\n- 跨机接力 Prompt 默认轮次（3 / 5 / 10 / 全部）\n- 导出 Markdown 包含元数据头 / 工具调用摘要",
          tools: ["update prototypes/prismkit-ai-sessions/app.js"],
        },
        {
          index: 3,
          time: "17:09",
          user: "在原型里切换这些设置能直接看到效果吗？",
          assistant: "可以。所有视图共享同一份状态：切换渲染格式、工具摘要默认展开状态、接力 Prompt 轮次、启用工具、网关端口/开关、节点角色和绑定网卡都会实时同步到「会话」「设备」「状态灯悬停卡」与「PrismKit 主设置」。",
          tools: ["verify node --check app.js"],
        },
      ],
    },
    {
      id: "s2",
      title: "修复 Windows 托盘与 UDP :37226 信标响应",
      nodeId: "win-ws",
      nodeName: "WORKSTATION-PC",
      platform: "windows",
      tool: "codex",
      via: "t3code",
      project: "prism-node",
      path: "D:\\Projects\\PrismKit\\clients\\prism-node",
      branch: "feat/ui",
      updated: "12 分钟前",
      days: 0,
      turns: [
        {
          index: 1,
          time: "16:50",
          user: "让 Windows 端启动监听后能被 Mac 端「服务发现」自动探测到。",
          assistant: "已实现纯 Go 零依赖 `DiscoveryResponder`，监听 UDP `:37226` 并立即单播回复 `prism-node-probe` 探测包。\n\n```go\nresponder := protocol.NewDiscoveryResponder()\n_ = responder.Start(protocol.DiscoveryUDPPort, provider)\n```",
          tools: ["create discovery.go", "test go test -race ./internal/protocol/..."],
        },
      ],
    },
    {
      id: "s3",
      title: "优化 Linux systemd --user 托盘自启动参数",
      nodeId: "linux-dev",
      nodeName: "ubuntu-dev",
      platform: "linux",
      tool: "claude",
      via: "",
      project: "dotfiles",
      path: "/home/ive4/dotfiles",
      branch: "main",
      updated: "2 小时前",
      days: 0,
      turns: [
        {
          index: 1,
          time: "14:58",
          user: "开机后静默启动到托盘，不要弹出主窗口。",
          assistant: "已为 `InstallWithArgs` 写入 `--minimized --data-dir` 参数，Linux 端通过 StatusNotifierItem 常驻托盘。",
          tools: ["edit service.go"],
        },
      ],
    },
    {
      id: "s4",
      title: "验证 FTS5 中文二元分词与单字回退",
      nodeId: "local",
      nodeName: "本机",
      platform: "macos",
      tool: "alma",
      via: "",
      project: "PrismKit",
      path: "/Users/ive4/Projects/PrismKit",
      branch: "main",
      updated: "昨天",
      days: 1,
      turns: [
        {
          index: 1,
          time: "昨天 21:40",
          user: "单字中文查询会不会匹配不到？",
          assistant: "不会。长度 < 2 的中文词会自动回退到转义 `LIKE` 精确匹配。",
          tools: ["test AISessionComprehensiveTests"],
        },
      ],
    },
  ];

  const NEARBY_POOL = [
    {
      id: "disc-win2",
      nodeName: "WIN-LAPTOP-02",
      platform: "windows",
      hostPort: "192.168.1.42:37225",
      source: "局域网 UDP",
      pairingOpen: true,
    },
    {
      id: "disc-homelab",
      nodeName: "homelab-linux",
      platform: "linux",
      hostPort: "100.64.18.21:37225",
      source: "Tailscale",
      pairingOpen: true,
    },
    {
      id: "disc-macmini",
      nodeName: "Mac-mini",
      platform: "macos",
      hostPort: "192.168.1.88:37225",
      source: "Bonjour",
      pairingOpen: false,
    },
  ];

  const state = {
    context: "standalone",        // "standalone" | "prismkit-settings"
    view: "sessions",             // "sessions" | "devices" | "settings"
    settingsTab: "sources",       // "sources" | "gateway" | "network" | "reading"
    simState: "ok",               // "ok" | "partial" | "stopped"
    theme: "light",
    notesOpen: false,

    // Master / PrismKit-level system integration
    enabled: true,
    openShortcut: "⌃⌥A",
    isRecordingShortcut: false,
    showInMenuBar: true,

    // Sessions filters & detail state
    daysFilter: 0,
    nodeFilter: "all",
    toolFilter: "all",
    projectFilter: "all",
    projectMenuOpen: false,
    search: "",
    selectedSessionId: "s1",
    renderMarkdown: true,
    defaultToolsExpanded: false,
    expandedTools: new Set(),
    showAllFiles: false,

    // Reading & Export preferences (proposed)
    handoffTurns: 5,
    exportIncludeFrontmatter: true,
    exportIncludeToolSummary: true,

    // Sources & Privacy settings
    deduplicateOrchestrators: true,
    redactSecrets: true,
    enabledTools: TOOL_CATALOG.map((t) => t.id),
    customSources: [
      { id: "cs1", name: "Aider 历史日志", dir: "/Users/ive4/Projects/.aider-chats", enabled: true },
    ],
    excludedPathPrefixes: ["/Users/ive4/private-notes"],
    newExcludedPath: "",
    rebuildingIndex: false,

    // Gateway & CLI settings
    gatewayAutoStart: true,
    gatewayPort: 11436,
    cliInstalled: true,
    skillInstalled: true,

    // Role, Sync & Network settings
    roleMode: "master_hub",       // "master_hub" | "worker_node"
    workerPort: 37225,
    activePairCode: null,
    activePairURI: null,
    syncMode: "incremental_mirror", // "incremental_mirror" | "live_query_only"
    autoSyncIntervalMinutes: 15,
    bindInterface: "",

    // Device Manager state
    discoveryScanning: false,
    pairingExpandId: null,
    pairingCodeDraft: "",
    manualOpen: false,
    manualURI: "",
    manualCode: "",
    popoverPinned: false,
    syncing: false,
    lastSyncLabel: "2 分钟前",
    registeredNodes: [
      {
        id: "win-ws",
        nodeName: "WORKSTATION-PC",
        platform: "windows",
        hostPort: "100.64.12.8:37225",
        online: true,
        enabled: true,
        cachedCount: 34,
        lastSync: "2 分钟前",
      },
      {
        id: "linux-dev",
        nodeName: "ubuntu-dev",
        platform: "linux",
        hostPort: "100.64.12.19:37225",
        online: true,
        enabled: true,
        cachedCount: 21,
        lastSync: "5 分钟前",
      },
    ],
    discoveredNodes: [],
  };

  let toastTimer = null;
  function showToast(msg, tone = "safe") {
    const targetId = state.context === "prismkit-settings" ? "pkToastLayer" : "toastLayer";
    const layer = document.getElementById(targetId);
    const other = document.getElementById(targetId === "toastLayer" ? "pkToastLayer" : "toastLayer");
    if (other) other.innerHTML = "";
    if (!layer) return;
    const dotClass = tone === "warn" ? "warn" : (tone === "off" ? "off" : "safe");
    layer.innerHTML = `<div class="toast"><span class="status-dot ${dotClass}"></span><span>${escapeHtml(msg)}</span></div>`;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { layer.innerHTML = ""; }, 2400);
  }

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  function clampPort(raw, fallback) {
    const n = parseInt(raw, 10);
    if (Number.isNaN(n)) return fallback;
    return Math.min(Math.max(n, 1024), 65535);
  }

  function getSelectedInterfaceInfo() {
    return NETWORK_INTERFACES.find((x) => x.name === state.bindInterface) || NETWORK_INTERFACES[0];
  }

  function getBindInterfaceSummary() {
    const info = getSelectedInterfaceInfo();
    if (!info.name) return "自动（全部网卡）";
    if (!info.up) return `${info.name} · 当前离线`;
    return `${info.name} · ${info.right}`;
  }

  function getRoleTitle() {
    return state.roleMode === "worker_node" ? "工作节点" : "主控中心";
  }

  function getSyncIntervalLabel(mins) {
    if (mins === 0) return "仅手动";
    return `每 ${mins} 分钟`;
  }

  function getHandoffLabel() {
    if (state.handoffTurns === 0) return "复制跨机接力（全部回合）";
    return `复制跨机接力（近 ${state.handoffTurns} 轮）`;
  }

  function effectiveNodes() {
    return state.registeredNodes.map((n, idx) => {
      if (state.simState === "partial" && idx === 1) {
        return { ...n, online: false };
      }
      return n;
    });
  }

  function renderInline(text) {
    let out = escapeHtml(text);
    out = out.replace(/`([^`]+)`/g, `<code class="md-inline-code">$1</code>`);
    out = out.replace(/\*\*([^*]+)\*\*/g, `<strong>$1</strong>`);
    return out;
  }

  function renderMarkdown(raw) {
    const lines = String(raw).replace(/\r\n/g, "\n").split("\n");
    let html = "";
    let i = 0;
    while (i < lines.length) {
      const t = lines[i].trim();
      if (t.startsWith("```")) {
        const lang = t.slice(3).trim() || "code";
        i++;
        const buf = [];
        while (i < lines.length && !lines[i].trim().startsWith("```")) {
          buf.push(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        html += `<div class="md-code-block"><div class="md-code-head"><span class="mono">${escapeHtml(lang)}</span><button type="button" class="prism-btn quiet sm" style="height:22px;padding:0 8px;font-size:10.5px" data-copy-code="1">${ICONS.copy}<span>复制</span></button></div><pre>${escapeHtml(buf.join("\n"))}</pre></div>`;
        continue;
      }
      if (!t) { i++; continue; }
      if (/^#{1,6}\s+/.test(t)) {
        html += `<h3>${renderInline(t.replace(/^#{1,6}\s+/, ""))}</h3>`;
        i++; continue;
      }
      if (t.includes("|") && i + 1 < lines.length && lines[i + 1].includes("---")) {
        const splitRow = (line) => line.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());
        const headers = splitRow(t);
        i += 2;
        const rows = [];
        while (i < lines.length && lines[i].trim().includes("|")) {
          rows.push(splitRow(lines[i]));
          i++;
        }
        html += `<table class="md-table"><thead><tr>${headers.map((h) => `<th>${renderInline(h)}</th>`).join("")}</tr></thead><tbody>${rows.map((r) => `<tr>${r.map((c) => `<td>${renderInline(c)}</td>`).join("")}</tr>`).join("")}</tbody></table>`;
        continue;
      }
      if (t.startsWith(">")) {
        const q = [];
        while (i < lines.length && lines[i].trim().startsWith(">")) {
          q.push(lines[i].trim().replace(/^>\s?/, ""));
          i++;
        }
        html += `<blockquote>${renderInline(q.join(" "))}</blockquote>`;
        continue;
      }
      if (/^[-*]\s+/.test(t)) {
        const items = [];
        while (i < lines.length && /^[-*]\s+/.test(lines[i].trim())) {
          items.push(`<li>${renderInline(lines[i].trim().replace(/^[-*]\s+/, ""))}</li>`);
          i++;
        }
        html += `<ul>${items.join("")}</ul>`;
        continue;
      }
      const p = [];
      while (i < lines.length) {
        const lt = lines[i].trim();
        if (!lt || lt.startsWith("```") || lt.startsWith("#") || lt.startsWith(">") || /^[-*]\s+/.test(lt) || (lt.includes("|") && i + 1 < lines.length && lines[i + 1].includes("---"))) break;
        p.push(renderInline(lines[i]));
        i++;
      }
      html += `<p>${p.join("<br>")}</p>`;
    }
    return `<div class="md-body">${html}</div>`;
  }

  function generateWorkerPairTicket() {
    const code = String(Math.floor(100000 + Math.random() * 900000));
    const iface = getSelectedInterfaceInfo();
    const hostIP = iface.name && iface.up ? iface.right : "100.64.12.2";
    state.activePairCode = code;
    state.activePairURI = `prism-node://pair?host=${hostIP}:${state.workerPort}&code=${code}&role=worker`;
    showToast("已生成 5 分钟一次性配对码");
  }

  function syncStudioChrome() {
    document.querySelectorAll("[data-context-set]").forEach((b) => {
      b.classList.toggle("active", b.dataset.contextSet === state.context);
    });
    const inWin = document.getElementById("inWindowSwitcher");
    if (inWin) inWin.hidden = state.context !== "standalone";

    document.querySelectorAll("[data-view-jump]").forEach((b) => {
      b.classList.toggle("active", b.dataset.viewJump === state.view);
    });
    document.querySelectorAll("[data-sim-state]").forEach((b) => {
      b.classList.toggle("active", b.dataset.simState === state.simState);
    });

    const standaloneWin = document.getElementById("standaloneWindow");
    const pkWin = document.getElementById("prismkitSettingsWindow");
    standaloneWin.hidden = state.context !== "standalone";
    pkWin.hidden = state.context !== "prismkit-settings";

    const notesBtn = document.getElementById("toggleNotesBtn");
    const drawer = document.getElementById("notesDrawer");
    drawer.classList.toggle("open", state.notesOpen);
    drawer.setAttribute("aria-hidden", String(!state.notesOpen));
    notesBtn.setAttribute("aria-expanded", String(state.notesOpen));
  }

  function syncSidebarAndStatus() {
    const nodes = effectiveNodes();
    const onlineRemote = nodes.filter((n) => n.enabled && n.online).length;
    const enabledRemote = nodes.filter((n) => n.enabled).length;
    const remoteCached = nodes.reduce((s, n) => s + (n.enabled ? n.cachedCount : 0), 0);
    const localCount = 139;
    const totalCount = localCount + remoteCached;

    document.getElementById("sidebarSubtitle").textContent = `${onlineRemote + 1} 台设备在线 · ${totalCount} 条会话`;

    // Time grid
    const timeOpts = [[0, "全部"], [1, "今日"], [7, "近 7 天"], [30, "近 30 天"]];
    document.getElementById("timeGrid").innerHTML = timeOpts.map(([d, label]) =>
      `<button type="button" class="time-pill ${state.view === "sessions" && state.daysFilter === d ? "active" : ""}" data-days="${d}">${label}</button>`
    ).join("");
    document.querySelectorAll("[data-days]").forEach((b) => {
      b.onclick = () => { state.daysFilter = +b.dataset.days; state.view = "sessions"; renderAll(); };
    });

    // Registered devices list
    const devRows = [
      `<button type="button" class="sb-row ${state.view === "sessions" && state.nodeFilter === "all" ? "active" : ""}" data-node="all">
        <span class="sb-row-icon">${ICONS.all}</span>
        <span class="sb-row-title">全部设备</span>
        <span class="sb-row-trail"><span class="count-pill">${totalCount}</span></span>
      </button>`,
      `<button type="button" class="sb-row ${state.view === "sessions" && state.nodeFilter === "local" ? "active" : ""}" data-node="local">
        <span class="sb-row-icon">${ICONS.mac}</span>
        <span class="sb-row-title">本机</span>
        <span class="sb-row-trail"><span class="status-dot sm safe"></span><span class="count-pill">${localCount}</span></span>
      </button>`,
      ...nodes.map((n) => `
        <button type="button" class="sb-row ${state.view === "sessions" && state.nodeFilter === n.id ? "active" : ""}" data-node="${n.id}">
          <span class="sb-row-icon">${platformIcon(n.platform)}</span>
          <span class="sb-row-title">${escapeHtml(n.nodeName)}</span>
          <span class="sb-row-trail">
            <span class="status-dot sm ${!n.enabled ? "off" : (n.online ? "safe" : "warn")}"></span>
            <span class="count-pill">${n.cachedCount}</span>
          </span>
        </button>
      `),
    ];
    document.getElementById("deviceList").innerHTML = devRows.join("");
    document.querySelectorAll("[data-node]").forEach((b) => {
      b.onclick = () => { state.nodeFilter = b.dataset.node; state.view = "sessions"; renderAll(); };
    });

    // Enabled tools only (live-synced with Settings -> Sources!)
    const activeTools = TOOL_CATALOG.filter((t) => state.enabledTools.includes(t.id) && (t.detected || t.count > 0));
    if (state.toolFilter !== "all" && !activeTools.some((t) => t.id === state.toolFilter)) {
      state.toolFilter = "all";
    }
    const toolRows = [
      `<button type="button" class="sb-row ${state.view === "sessions" && state.toolFilter === "all" ? "active" : ""}" data-tool="all">
        <span class="sb-row-icon">${ICONS.spark}</span>
        <span class="sb-row-title">全部工具</span>
        <span class="sb-row-trail"><span class="count-pill">${totalCount}</span></span>
      </button>`,
      ...activeTools.map((t) => `
        <button type="button" class="sb-row ${state.view === "sessions" && state.toolFilter === t.id ? "active" : ""}" data-tool="${t.id}">
          <span class="sb-row-icon">${t.icon}</span>
          <span class="sb-row-title">${t.name}</span>
          <span class="sb-row-trail"><span class="count-pill">${t.count}</span></span>
        </button>
      `),
    ];
    document.getElementById("toolList").innerHTML = toolRows.join("");
    document.querySelectorAll("[data-tool]").forEach((b) => {
      b.onclick = () => { state.toolFilter = b.dataset.tool; state.view = "sessions"; renderAll(); };
    });

    // Bottom status dot & hover popover
    const dot = document.getElementById("statusDot");
    const ring = document.getElementById("statusRing");
    const popDot = document.getElementById("popHeadDot");
    const popTitle = document.getElementById("popHeadTitle");

    if (state.simState === "stopped" || !state.enabled) {
      dot.className = "status-dot off";
      ring.className = "status-ring off";
      popDot.className = "status-dot off";
      popTitle.textContent = !state.enabled ? "AI 会话已停用" : "本地检索网关 · 未开启";
    } else if (state.simState === "partial") {
      dot.className = "status-dot warn";
      ring.className = "status-ring warn";
      popDot.className = "status-dot warn";
      popTitle.textContent = "部分节点离线（使用本地缓存）";
    } else {
      dot.className = "status-dot safe";
      ring.className = "status-ring";
      popDot.className = "status-dot safe";
      popTitle.textContent = "本地检索网关 · 运行中";
    }

    document.getElementById("popGatewayAddr").textContent = `127.0.0.1:${state.gatewayPort}`;
    document.getElementById("popRoleMode").textContent = getRoleTitle();
    document.getElementById("popBindInterface").textContent = getBindInterfaceSummary();
    document.getElementById("popDevicesOnline").textContent = `${onlineRemote} / ${enabledRemote} 远端在线`;
    document.getElementById("popLastSync").textContent = state.syncing ? "同步中…" : state.lastSyncLabel;
    document.getElementById("popIndexCounts").textContent = `本机 ${localCount} · 远端 ${remoteCached}`;
    document.getElementById("popDiscoveryState").textContent = state.discoveryScanning
      ? `扫描中 · 发现 ${state.discoveredNodes.length} 台附近节点`
      : "已关闭 · 仅管理已注册";
    document.getElementById("popPinHint").textContent = state.popoverPinned ? "已固定 · 点击空白收起" : "悬停预览";

    document.getElementById("statusAnchor").classList.toggle("pinned", state.popoverPinned);
    document.getElementById("statusDotBtn").classList.toggle("open", state.popoverPinned);
    document.getElementById("btnDeviceManager").classList.toggle("active", state.view === "devices");
    document.getElementById("btnOpenSettings").classList.toggle("active", state.view === "settings");
    document.getElementById("scanCornerDot").classList.toggle("on", state.discoveryScanning);
    document.getElementById("syncIconSvg").classList.toggle("spinning", state.syncing);
  }

  // MARK: - View 1: Sessions Workbench

  function renderSessionsView(root) {
    const q = state.search.trim().toLowerCase();
    const projects = Array.from(new Set(SESSIONS.map((s) => s.project)));
    const filtered = SESSIONS.filter((s) => {
      if (!state.enabledTools.includes(s.tool)) return false;
      if (state.nodeFilter !== "all" && s.nodeId !== state.nodeFilter) return false;
      if (state.toolFilter !== "all" && s.tool !== state.toolFilter) return false;
      if (state.projectFilter !== "all" && s.project !== state.projectFilter) return false;
      if (state.daysFilter === 1 && s.days > 0) return false;
      if (!q) return true;
      return (
        s.title.toLowerCase().includes(q) ||
        s.project.toLowerCase().includes(q) ||
        s.turns.some((t) => t.user.toLowerCase().includes(q) || t.assistant.toLowerCase().includes(q))
      );
    });
    const active = filtered.find((s) => s.id === state.selectedSessionId) || filtered[0];

    root.innerHTML = `
      <div class="sessions-split">
        <div class="session-list-col">
          <div class="list-col-head">
            <div class="search-box">
              ${ICONS.search}
              <input class="search-input" id="sessSearch" placeholder="搜索会话、项目或代码片段…" value="${escapeHtml(state.search)}">
              <span class="keycap">⌘F</span>
            </div>
            <div class="list-col-meta">
              <div class="project-dropdown-wrap">
                <button type="button" class="filter-chip" id="projectMenuBtn" aria-expanded="${state.projectMenuOpen}">
                  ${ICONS.folder}
                  <span>${escapeHtml(state.projectFilter === "all" ? "全部项目" : state.projectFilter)}</span>
                  <span style="font-size:9px;opacity:.8">▾</span>
                </button>
                ${state.projectMenuOpen ? `
                  <div class="dropdown-menu" id="projectDropdownMenu" role="menu">
                    <button type="button" class="dropdown-item ${state.projectFilter === "all" ? "active" : ""}" data-proj="all">
                      <span>全部项目</span><span class="mono" style="font-size:10.5px">${SESSIONS.length}</span>
                    </button>
                    <div class="dropdown-sep"></div>
                    ${projects.map((p) => {
                      const cnt = SESSIONS.filter((s) => s.project === p).length;
                      return `<button type="button" class="dropdown-item ${state.projectFilter === p ? "active" : ""}" data-proj="${escapeHtml(p)}">
                        <span>${escapeHtml(p)}</span><span class="mono" style="font-size:10.5px">${cnt}</span>
                      </button>`;
                    }).join("")}
                  </div>
                ` : ""}
              </div>
              <span class="result-count">${filtered.length} 条结果</span>
            </div>
          </div>
          <div class="session-cards-scroll">
            ${filtered.map((s) => `
              <button type="button" class="session-card ${active && active.id === s.id ? "active" : ""}" data-sid="${s.id}">
                <div class="sc-top">
                  <span class="sc-title">${escapeHtml(s.title)}</span>
                  <span class="sc-time">${s.updated}</span>
                </div>
                <div class="sc-badges">
                  <span class="pill ${s.via ? "info" : "neutral"}">${s.via ? `${s.via} → ${s.tool}` : s.tool}</span>
                  <span class="pill neutral">${escapeHtml(s.nodeName)}</span>
                </div>
                <div class="sc-meta">
                  <span>${escapeHtml(s.project)}</span>
                  <span class="mono">${escapeHtml(s.branch)}</span>
                  <span class="sc-meta-turns">${s.turns.length} 轮</span>
                </div>
              </button>
            `).join("") || `<div style="padding:36px 16px;text-align:center;color:var(--text-tertiary);font-size:12px">没有匹配的会话（检查搜索词或「设置 → 采集与隐私」中已启用工具）</div>`}
          </div>
        </div>

        <div class="detail-pane">
          ${active ? `
            <div class="detail-header">
              <h1 class="detail-title">${escapeHtml(active.title)}</h1>
              <div class="detail-badges">
                <span class="pill ${active.via ? "info" : "neutral"}">${active.via ? `${active.via} → ${active.tool}` : active.tool}</span>
                <span class="pill neutral">${escapeHtml(active.nodeName)}</span>
                <span class="pill safe">${escapeHtml(active.branch)}</span>
                <span style="font-size:11px;color:var(--text-tertiary)">${active.turns.length} 轮对话 · 更新于 ${active.updated}</span>
              </div>
              <div class="detail-path mono">${ICONS.folder}<span>${escapeHtml(active.path)}</span></div>
              <div class="detail-actions">
                <button type="button" class="prism-btn primary sm" id="copyMdBtn">${ICONS.copy}<span>复制整理 Markdown</span></button>
                <button type="button" class="prism-btn secondary sm" id="copyHandoffBtn">${escapeHtml(getHandoffLabel())}</button>
                <button type="button" class="prism-btn secondary sm" id="revealFinderBtn">${ICONS.folder}<span>在访达显示项目</span></button>
                <div style="flex:1"></div>
                <div class="studio-segmented">
                  <button type="button" class="seg-btn ${state.renderMarkdown ? "active" : ""}" data-md="1">Markdown</button>
                  <button type="button" class="seg-btn ${!state.renderMarkdown ? "active" : ""}" data-md="0">原文</button>
                </div>
              </div>
            </div>
            <div class="turns-scroll">
              ${active.turns.map((t) => {
                const key = `${active.id}:${t.index}`;
                const expanded = state.defaultToolsExpanded ? !state.expandedTools.has(`hide:${key}`) : state.expandedTools.has(key);
                return `
                  <article class="turn-card">
                    <div class="turn-meta">
                      <span style="font-weight:600;color:var(--text-secondary)">第 ${t.index} 轮</span>
                      <span class="mono">${t.time}</span>
                    </div>
                    <div class="turn-user">
                      <div class="turn-role-label">用户</div>
                      ${state.renderMarkdown ? renderMarkdown(t.user) : `<pre class="turn-raw">${escapeHtml(t.user)}</pre>`}
                    </div>
                    <div class="turn-assistant">
                      <div class="turn-role-label asst">助手</div>
                      ${state.renderMarkdown ? renderMarkdown(t.assistant) : `<pre class="turn-raw">${escapeHtml(t.assistant)}</pre>`}
                    </div>
                    ${t.tools.length ? `
                      <div>
                        <button type="button" class="prism-btn secondary sm" style="height:24px;font-size:11px" data-toggle-tools="${key}">
                          ${expanded ? "▾" : "▸"} 工具调用摘要（${t.tools.length} 项）
                        </button>
                        ${expanded ? `<div style="margin-top:6px;display:flex;flex-direction:column;gap:3px">${t.tools.map((x) => `<div class="mono" style="font-size:10.5px;padding:4px 8px;border-radius:6px;background:var(--surface-base);color:var(--text-secondary)">${escapeHtml(x)}</div>`).join("")}</div>` : ""}
                      </div>
                    ` : ""}
                  </article>
                `;
              }).join("")}
            </div>
          ` : `<div style="margin:auto;color:var(--text-tertiary)">选择一条会话查看内容</div>`}
        </div>
      </div>
    `;

    const input = document.getElementById("sessSearch");
    input.oninput = (e) => {
      state.search = e.target.value;
      renderSessionsView(root);
      const next = document.getElementById("sessSearch");
      next.focus();
      next.setSelectionRange(next.value.length, next.value.length);
    };

    const projBtn = document.getElementById("projectMenuBtn");
    if (projBtn) {
      projBtn.onclick = (e) => {
        e.stopPropagation();
        state.projectMenuOpen = !state.projectMenuOpen;
        renderSessionsView(root);
      };
    }
    const projMenu = document.getElementById("projectDropdownMenu");
    if (projMenu) projMenu.onclick = (e) => e.stopPropagation();
    root.querySelectorAll("[data-proj]").forEach((b) => {
      b.onclick = () => {
        state.projectFilter = b.dataset.proj;
        state.projectMenuOpen = false;
        renderSessionsView(root);
      };
    });

    root.querySelectorAll("[data-sid]").forEach((b) => {
      b.onclick = () => { state.selectedSessionId = b.dataset.sid; renderSessionsView(root); };
    });
    root.querySelectorAll("[data-md]").forEach((b) => {
      b.onclick = () => { state.renderMarkdown = b.dataset.md === "1"; renderSessionsView(root); };
    });
    root.querySelectorAll("[data-copy-code]").forEach((b) => {
      b.onclick = () => showToast("已复制代码块");
    });
    root.querySelectorAll("[data-toggle-tools]").forEach((b) => {
      b.onclick = () => {
        const k = b.dataset.toggleTools;
        if (state.defaultToolsExpanded) {
          const hideKey = `hide:${k}`;
          if (state.expandedTools.has(hideKey)) state.expandedTools.delete(hideKey);
          else state.expandedTools.add(hideKey);
        } else {
          if (state.expandedTools.has(k)) state.expandedTools.delete(k);
          else state.expandedTools.add(k);
        }
        renderSessionsView(root);
      };
    });

    const copyMd = document.getElementById("copyMdBtn");
    if (copyMd) {
      copyMd.onclick = () => {
        const parts = [];
        if (state.exportIncludeFrontmatter) parts.push("元数据头");
        if (state.exportIncludeToolSummary) parts.push("工具摘要");
        showToast(parts.length ? `已复制 Markdown（含${parts.join("、")}）` : "已复制精简版 Markdown");
      };
    }
    const copyHf = document.getElementById("copyHandoffBtn");
    if (copyHf) {
      copyHf.onclick = () => {
        const scope = state.handoffTurns === 0 ? "全部回合" : `最近 ${state.handoffTurns} 轮`;
        showToast(`已复制跨机接力 Prompt（${scope}）`);
      };
    }
    const rf = document.getElementById("revealFinderBtn");
    if (rf) rf.onclick = () => showToast("已在访达显示项目目录");
  }

  // MARK: - View 2: Device Manager (Focused on Devices & Pairing)

  function renderDevicesView(root) {
    const nodes = effectiveNodes();
    const ifaceInfo = getSelectedInterfaceInfo();
    const isWorker = state.roleMode === "worker_node";

    root.innerHTML = `
      <div class="devices-page">
        <div class="devices-inner">
          <div class="page-header">
            <div>
              <h1 class="page-title">设备管理</h1>
              <p class="page-sub">专注已注册节点与服务发现配对；节点角色与绑定网卡统一收口至「设置 → 同步与网络」</p>
            </div>
            <div class="page-header-actions">
              <button type="button" class="prism-btn quiet md" id="backToSessionsBtn">‹ 返回会话</button>
              <button type="button" class="prism-btn secondary md" id="syncAllDevicesBtn">${ICONS.refresh}<span>同步全部</span></button>
            </div>
          </div>

          <!-- Card 1: Registered Devices -->
          <div class="card">
            <div class="card-head">
              <span class="card-head-left"><span>本机与已注册设备</span></span>
              <span class="pill neutral mono">${nodes.length + 1} 台</span>
            </div>

            <div>
              <div class="dev-row">
                <div class="dev-left">
                  <div class="dev-icon-box">${ICONS.mac}</div>
                  <div class="dev-info">
                    <div class="dev-title-row">
                      <span class="dev-name">Ive4的MacBook Pro</span>
                      <span class="pill neutral">本机</span>
                      <span class="pill ${isWorker ? "info" : "safe"}">${getRoleTitle()}</span>
                      <span class="pill ${!ifaceInfo.up ? "check" : "neutral"} mono">${escapeHtml(getBindInterfaceSummary())}</span>
                      <span class="pill neutral">${escapeHtml(getSyncIntervalLabel(state.autoSyncIntervalMinutes))}</span>
                    </div>
                    <div class="dev-sub mono">127.0.0.1:${state.gatewayPort} · 139 条本机会话</div>
                  </div>
                </div>
                <div class="dev-actions">
                  <button type="button" class="prism-btn quiet sm" id="goRoleNetBtn">角色与网络 ›</button>
                </div>
              </div>

              ${isWorker ? `
                <div class="local-worker-strip">
                  <div style="font-size:12px;color:var(--text-secondary)">
                    <strong style="color:var(--text-primary)">工作节点模式已开启</strong> · 监听端口 <span class="mono">:${state.workerPort}</span>
                    ${state.activePairCode ? ` · 当前配对码 <span class="mono" style="font-weight:700;color:var(--text-primary)">${state.activePairCode}</span>` : ""}
                  </div>
                  <div style="display:flex;gap:6px">
                    <button type="button" class="prism-btn primary sm" id="devGenPairCodeBtn">${state.activePairCode ? "刷新配对码" : "生成 5 分钟配对码"}</button>
                    ${state.activePairURI ? `<button type="button" class="prism-btn secondary sm" id="devCopyPairUriBtn">复制 URI</button>` : ""}
                  </div>
                </div>
              ` : ""}
            </div>

            ${nodes.map((n) => `
              <div class="dev-row">
                <div class="dev-left">
                  <div class="dev-icon-box">${platformIcon(n.platform)}</div>
                  <div class="dev-info">
                    <div class="dev-title-row">
                      <span class="dev-name">${escapeHtml(n.nodeName)}</span>
                      <span class="pill ${!n.enabled ? "neutral" : (n.online ? "safe" : "check")}">
                        ${!n.enabled ? "已暂停" : (n.online ? "在线" : "离线缓存")}
                      </span>
                    </div>
                    <div class="dev-sub mono">${escapeHtml(n.hostPort)} · ${n.cachedCount} 条缓存 · 上次同步 ${n.lastSync}</div>
                  </div>
                </div>
                <div class="dev-actions">
                  <button type="button" class="prism-btn secondary sm" data-sync-one="${n.id}" ${!n.enabled ? "disabled" : ""}>同步</button>
                  <button type="button" class="switch sm ${n.enabled ? "on" : ""}" data-toggle-node="${n.id}" title="启用或暂停同步" aria-pressed="${n.enabled}"></button>
                  <button type="button" class="prism-btn danger-quiet sm" data-remove-node="${n.id}">解除关联</button>
                </div>
              </div>
            `).join("")}
          </div>

          <!-- Card 2: Bluetooth-style Service Discovery -->
          <div class="card">
            <div class="card-head">
              <span class="card-head-left">${ICONS.radar}<span>服务发现</span></span>
              <div class="card-head-right">
                ${state.discoveryScanning ? `<button type="button" class="prism-btn quiet sm" id="rescanDiscBtn">${ICONS.refresh}<span>重新探测</span></button>` : ""}
                <span style="font-size:11.5px;font-weight:500;color:${state.discoveryScanning ? "var(--safe-text)" : "var(--text-tertiary)"}">${state.discoveryScanning ? "正在扫描" : "已关闭"}</span>
                <button type="button" class="switch ${state.discoveryScanning ? "on" : ""}" id="toggleDiscoveryBtn" aria-pressed="${state.discoveryScanning}" aria-label="开启服务发现扫描"></button>
              </div>
            </div>

            ${!state.discoveryScanning ? `
              <div class="discovery-empty">
                <div class="dev-icon-box" style="color:var(--text-tertiary)">${ICONS.radar}</div>
                <div>
                  <div style="font-weight:500;color:var(--text-primary)">已关闭服务发现，不进行任何后台探测</div>
                  <div style="font-size:11.5px;color:var(--text-secondary);margin-top:2px">仅管理上方已注册设备。开启右上角开关后，将自动扫描局域网（Bonjour / UDP :37226）与 Tailscale 在线节点。</div>
                </div>
              </div>
            ` : state.discoveredNodes.length === 0 ? `
              <div class="discovery-empty">
                <div class="dev-icon-box">${ICONS.radar}</div>
                <div>正在探测附近节点，请确认目标设备已启动 PrismNode…</div>
              </div>
            ` : state.discoveredNodes.map((dn) => `
              <div>
                <div class="dev-row">
                  <div class="dev-left">
                    <div class="dev-icon-box">${platformIcon(dn.platform)}</div>
                    <div class="dev-info">
                      <div class="dev-title-row">
                        <span class="dev-name">${escapeHtml(dn.nodeName)}</span>
                        <span class="pill neutral">${dn.source}</span>
                        ${dn.pairingOpen ? `<span class="pill safe">等待配对</span>` : ""}
                      </div>
                      <div class="dev-sub mono">${escapeHtml(dn.hostPort)} · ${dn.platform}</div>
                    </div>
                  </div>
                  <div class="dev-actions">
                    <button type="button" class="prism-btn ${state.pairingExpandId === dn.id ? "secondary" : "primary"} sm" data-open-pair="${dn.id}">
                      ${state.pairingExpandId === dn.id ? "收起" : "配对"}
                    </button>
                  </div>
                </div>
                ${state.pairingExpandId === dn.id ? `
                  <div class="inline-pair-box">
                    <span style="font-size:12px;color:var(--text-secondary);font-weight:500">输入目标设备显示的 6 位配对码</span>
                    <input class="code-input mono" id="inlineCodeInput" maxlength="6" placeholder="000000" value="${escapeHtml(state.pairingCodeDraft)}">
                    <button type="button" class="prism-btn primary sm" id="confirmInlinePairBtn">确认配对</button>
                  </div>
                ` : ""}
              </div>
            `).join("")}
          </div>

          <!-- Card 3: Collapsible Manual Pairing Fallback -->
          <div class="card">
            <button type="button" class="card-head collapsible ${state.manualOpen ? "open" : ""}" id="toggleManualBtn" aria-expanded="${state.manualOpen}">
              <span class="card-head-left"><span>手动关联（通过配对 URI 或 IP 地址）</span></span>
              <span style="font-size:12px;color:var(--text-tertiary)">${state.manualOpen ? "▾" : "›"}</span>
            </button>
            ${state.manualOpen ? `
              <div class="manual-body">
                <div class="manual-row">
                  <input class="uri-input mono" id="manualUriInput" placeholder="prism-node://pair?... 或 100.x.y.z:37225" value="${escapeHtml(state.manualURI)}">
                  <button type="button" class="prism-btn secondary sm" id="pasteUriBtn">粘贴</button>
                </div>
                <div class="manual-row">
                  <span style="font-size:12px;color:var(--text-secondary)">6 位配对码</span>
                  <input class="code-input mono" id="manualCodeInput" maxlength="6" placeholder="可留空" value="${escapeHtml(state.manualCode)}">
                  <div style="flex:1"></div>
                  <button type="button" class="prism-btn primary md" id="submitManualPairBtn">关联并开始同步</button>
                </div>
              </div>
            ` : ""}
          </div>
        </div>
      </div>
    `;

    document.getElementById("backToSessionsBtn").onclick = () => { state.view = "sessions"; renderAll(); };
    document.getElementById("syncAllDevicesBtn").onclick = triggerSync;
    document.getElementById("goRoleNetBtn").onclick = () => {
      state.view = "settings";
      state.settingsTab = "network";
      renderAll();
    };

    const devGenBtn = document.getElementById("devGenPairCodeBtn");
    if (devGenBtn) devGenBtn.onclick = () => { generateWorkerPairTicket(); renderDevicesView(root); };
    const devCopyUriBtn = document.getElementById("devCopyPairUriBtn");
    if (devCopyUriBtn) devCopyUriBtn.onclick = () => showToast("已复制配对 URI");

    root.querySelectorAll("[data-sync-one]").forEach((b) => {
      b.onclick = () => {
        const n = state.registeredNodes.find((x) => x.id === b.dataset.syncOne);
        if (n) { n.lastSync = "刚刚"; showToast(`已同步 ${n.nodeName}`); renderAll(); }
      };
    });
    root.querySelectorAll("[data-toggle-node]").forEach((b) => {
      b.onclick = () => {
        const n = state.registeredNodes.find((x) => x.id === b.dataset.toggleNode);
        if (n) { n.enabled = !n.enabled; showToast(n.enabled ? `已启用 ${n.nodeName}` : `已暂停 ${n.nodeName}`); renderAll(); }
      };
    });
    root.querySelectorAll("[data-remove-node]").forEach((b) => {
      b.onclick = () => {
        const id = b.dataset.removeNode;
        state.registeredNodes = state.registeredNodes.filter((x) => x.id !== id);
        if (state.nodeFilter === id) state.nodeFilter = "all";
        showToast("已解除设备关联");
        renderAll();
      };
    });

    document.getElementById("toggleDiscoveryBtn").onclick = () => {
      state.discoveryScanning = !state.discoveryScanning;
      state.pairingExpandId = null;
      if (state.discoveryScanning) {
        const registeredHosts = new Set(state.registeredNodes.map((n) => n.hostPort));
        state.discoveredNodes = NEARBY_POOL.filter((d) => !registeredHosts.has(d.hostPort)).map((d) => ({ ...d }));
        showToast("已开启服务发现扫描（Bonjour / UDP / Tailscale）");
      } else {
        state.discoveredNodes = [];
        showToast("已关闭服务发现，停止全部后台探测");
      }
      renderAll();
    };
    const rescan = document.getElementById("rescanDiscBtn");
    if (rescan) rescan.onclick = () => showToast("已重新探测局域网与 Tailscale 节点");

    root.querySelectorAll("[data-open-pair]").forEach((b) => {
      b.onclick = () => {
        const id = b.dataset.openPair;
        state.pairingExpandId = state.pairingExpandId === id ? null : id;
        state.pairingCodeDraft = "482913";
        renderDevicesView(root);
        const inp = document.getElementById("inlineCodeInput");
        if (inp) inp.focus();
      };
    });
    const codeInp = document.getElementById("inlineCodeInput");
    if (codeInp) codeInp.oninput = (e) => { state.pairingCodeDraft = e.target.value.replace(/\D/g, "").slice(0, 6); };
    const confirmBtn = document.getElementById("confirmInlinePairBtn");
    if (confirmBtn) {
      confirmBtn.onclick = () => {
        if (state.pairingCodeDraft.length !== 6) {
          showToast("请输入 6 位数字配对码", "warn");
          return;
        }
        const target = state.discoveredNodes.find((d) => d.id === state.pairingExpandId);
        if (!target) return;
        state.registeredNodes.push({
          id: target.id,
          nodeName: target.nodeName,
          platform: target.platform,
          hostPort: target.hostPort,
          online: true,
          enabled: true,
          cachedCount: 18,
          lastSync: "刚刚",
        });
        state.discoveredNodes = state.discoveredNodes.filter((d) => d.id !== target.id);
        state.pairingExpandId = null;
        showToast(`已配对并添加 ${target.nodeName}`);
        renderAll();
      };
    }

    document.getElementById("toggleManualBtn").onclick = () => {
      state.manualOpen = !state.manualOpen;
      renderDevicesView(root);
    };
    const pasteBtn = document.getElementById("pasteUriBtn");
    if (pasteBtn) pasteBtn.onclick = () => { state.manualURI = "prism-node://pair?host=100.64.22.9:37225&code=913520"; renderDevicesView(root); };
    const submitManual = document.getElementById("submitManualPairBtn");
    if (submitManual) submitManual.onclick = () => showToast("演示模式：正式版将执行 Ed25519 双向验签配对");
  }

  // MARK: - View 3: In-Window AI Sessions Settings (NEW)

  function renderSettingsView(root) {
    const tabs = [
      { id: "sources", label: "采集与隐私" },
      { id: "gateway", label: "网关与 CLI" },
      { id: "network", label: "同步与网络" },
      { id: "reading", label: "阅读与导出" },
    ];

    let bodyHTML = "";
    if (state.settingsTab === "sources") bodyHTML = renderSettingsSourcesTab();
    else if (state.settingsTab === "gateway") bodyHTML = renderSettingsGatewayTab();
    else if (state.settingsTab === "network") bodyHTML = renderSettingsNetworkTab();
    else bodyHTML = renderSettingsReadingTab();

    root.innerHTML = `
      <div class="settings-page">
        <div class="settings-inner">
          <div class="page-header">
            <div>
              <h1 class="page-title">AI 会话设置</h1>
              <p class="page-sub">独立维护采集范围、检索网关、跨机网络与阅读导出偏好；仅总开关与全局热键保留在 PrismKit 主设置</p>
            </div>
            <div class="page-header-actions">
              <button type="button" class="prism-btn quiet md" id="settingsBackBtn">‹ 返回会话</button>
            </div>
          </div>

          <div class="settings-tabs" role="tablist" aria-label="AI 会话设置分类">
            ${tabs.map((t) => `
              <button type="button" class="settings-tab-btn ${state.settingsTab === t.id ? "active" : ""}" data-stab="${t.id}" role="tab" aria-selected="${state.settingsTab === t.id}">
                <span>${t.label}</span>
              </button>
            `).join("")}
          </div>

          ${bodyHTML}
        </div>
      </div>
    `;

    document.getElementById("settingsBackBtn").onclick = () => { state.view = "sessions"; renderAll(); };
    root.querySelectorAll("[data-stab]").forEach((b) => {
      b.onclick = () => { state.settingsTab = b.dataset.stab; renderSettingsView(root); };
    });

    if (state.settingsTab === "sources") bindSettingsSourcesTab(root);
    else if (state.settingsTab === "gateway") bindSettingsGatewayTab(root);
    else if (state.settingsTab === "network") bindSettingsNetworkTab(root);
    else bindSettingsReadingTab(root);
  }

  function renderSettingsSourcesTab() {
    const enabledCount = state.enabledTools.length;
    return `
      <!-- Card 1: Deduplication & Privacy -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>去重与隐私保护</span></span>
        </div>
        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">编排器会话自动去重</span>
            <span class="setting-sub">自动合并 T3 Code / Alma 与底层 Codex / Claude 重复会话，保留更完整回合</span>
          </div>
          <div class="setting-control">
            <button type="button" class="switch ${state.deduplicateOrchestrators ? "on" : ""}" id="toggleDedup" aria-pressed="${state.deduplicateOrchestrators}" aria-label="编排器会话自动去重"></button>
          </div>
        </div>
        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">自动脱敏 API Key 与密钥</span>
            <span class="setting-sub">入库与同步前自动遮蔽 sk-、ghp_、AKIA、Bearer Token 与常见密码字段</span>
          </div>
          <div class="setting-control">
            <button type="button" class="switch ${state.redactSecrets ? "on" : ""}" id="toggleRedact" aria-pressed="${state.redactSecrets}" aria-label="自动脱敏 API Key 与密钥"></button>
          </div>
        </div>
      </div>

      <!-- Card 2: Enabled AI Tools (13) -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left">
            <span>已启用的 AI 编程工具</span>
            <span class="pill neutral mono">${enabledCount} / ${TOOL_CATALOG.length}</span>
          </span>
          <div class="card-head-right">
            <button type="button" class="prism-btn quiet sm" id="toolsSelectAllBtn">全选</button>
            <button type="button" class="prism-btn secondary sm" id="toolsOnlyDetectedBtn">仅已检测</button>
          </div>
        </div>
        <div class="setting-row stack">
          <div class="tool-grid">
            ${TOOL_CATALOG.map((tool) => {
              const checked = state.enabledTools.includes(tool.id);
              return `
                <button type="button" class="tool-chip ${checked ? "checked" : ""}" data-toggle-tool="${tool.id}" aria-pressed="${checked}">
                  <span class="tool-check">${checked ? ICONS.check : ""}</span>
                  <span class="tool-chip-name">${escapeHtml(tool.name)}</span>
                  <span class="tool-chip-right">
                    ${tool.detected ? `<span class="pill safe" style="font-size:9.5px;padding:1px 5px">已检测</span>` : ""}
                    ${tool.count > 0 ? `<span class="mono" style="font-size:10.5px;color:var(--text-tertiary)">${tool.count}</span>` : ""}
                  </span>
                </button>
              `;
            }).join("")}
          </div>
          <span class="setting-sub">取消勾选后，该工具会话会立即从左侧工具栏与检索结果中隐藏。</span>
        </div>
      </div>

      <!-- Card 3: Custom Dirs, Excluded Prefixes & SQLite Index -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>目录与本地索引</span></span>
        </div>

        <div class="setting-row stack">
          <div style="display:flex;align-items:center;justify-content:space-between;gap:10px">
            <div class="setting-row-meta">
              <span class="setting-title">自定义会话目录</span>
              <span class="setting-sub">补充扫描 Aider 等自定义位置的对话日志</span>
            </div>
            <button type="button" class="prism-btn secondary sm" id="addCustomDirBtn">添加目录…</button>
          </div>
          <div class="path-list">
            ${state.customSources.length === 0 ? `<span class="setting-sub" style="color:var(--text-tertiary)">尚未添加自定义目录</span>` : state.customSources.map((src) => `
              <div class="path-item">
                <button type="button" class="switch sm ${src.enabled ? "on" : ""}" data-toggle-csrc="${src.id}" aria-pressed="${src.enabled}" aria-label="启用 ${escapeHtml(src.name)}"></button>
                <div class="path-item-info">
                  <div class="path-item-name">${escapeHtml(src.name)}</div>
                  <div class="path-item-dir mono">${escapeHtml(src.dir)}</div>
                </div>
                <button type="button" class="prism-btn quiet sm icon-only" data-remove-csrc="${src.id}" title="移除">${ICONS.trash}</button>
              </div>
            `).join("")}
          </div>
        </div>

        <div class="setting-row stack">
          <div class="setting-row-meta">
            <span class="setting-title">排除路径前缀</span>
            <span class="setting-sub">命中前缀的项目目录不会入库或跨机同步</span>
          </div>
          <div style="display:flex;gap:8px">
            <input class="setting-input grow mono" id="newExcludedInput" placeholder="例如 /Users/ive4/private-repo" value="${escapeHtml(state.newExcludedPath)}">
            <button type="button" class="prism-btn secondary sm" id="addExcludedBtn">添加</button>
            <button type="button" class="prism-btn quiet sm" id="browseExcludedBtn">浏览…</button>
          </div>
          ${state.excludedPathPrefixes.length ? `
            <div class="path-list">
              ${state.excludedPathPrefixes.map((p, idx) => `
                <div class="path-item" style="padding:6px 10px">
                  <span style="color:var(--text-tertiary);font-size:11px">⊘</span>
                  <span class="path-item-dir mono" style="flex:1">${escapeHtml(p)}</span>
                  <button type="button" class="prism-btn quiet sm icon-only" data-remove-excl="${idx}" title="移除">${ICONS.trash}</button>
                </div>
              `).join("")}
            </div>
          ` : ""}
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">本地 SQLite 索引</span>
            <span class="setting-sub mono">~/Library/Application Support/PrismKit/AISessions/hub.sqlite · 18.4 MB · 194 条</span>
          </div>
          <div class="setting-control">
            <button type="button" class="prism-btn quiet sm" id="openIndexDirBtn">打开目录</button>
            <button type="button" class="prism-btn secondary sm" id="rebuildIndexBtn" ${state.rebuildingIndex ? "disabled" : ""}>${state.rebuildingIndex ? "重建中…" : "重建本地索引"}</button>
          </div>
        </div>
      </div>
    `;
  }

  function bindSettingsSourcesTab(root) {
    document.getElementById("toggleDedup").onclick = () => {
      state.deduplicateOrchestrators = !state.deduplicateOrchestrators;
      showToast(state.deduplicateOrchestrators ? "已开启编排器会话自动去重" : "已关闭编排器会话自动去重");
      renderSettingsView(root);
    };
    document.getElementById("toggleRedact").onclick = () => {
      state.redactSecrets = !state.redactSecrets;
      showToast(state.redactSecrets ? "已开启 API Key 与密钥自动脱敏" : "已关闭自动脱敏，请留意隐私风险", state.redactSecrets ? "safe" : "warn");
      renderSettingsView(root);
    };
    document.getElementById("toolsSelectAllBtn").onclick = () => {
      state.enabledTools = TOOL_CATALOG.map((t) => t.id);
      showToast("已启用全部 13 个 AI 编程工具");
      renderAll();
    };
    document.getElementById("toolsOnlyDetectedBtn").onclick = () => {
      state.enabledTools = TOOL_CATALOG.filter((t) => t.detected).map((t) => t.id);
      showToast("已切换为仅启用本机检测到的 5 个工具");
      renderAll();
    };
    root.querySelectorAll("[data-toggle-tool]").forEach((b) => {
      b.onclick = () => {
        const id = b.dataset.toggleTool;
        if (state.enabledTools.includes(id)) {
          state.enabledTools = state.enabledTools.filter((x) => x !== id);
        } else {
          state.enabledTools = [...state.enabledTools, id];
        }
        renderAll();
      };
    });
    document.getElementById("addCustomDirBtn").onclick = () => {
      const id = `cs-${Date.now()}`;
      state.customSources.push({ id, name: "本地实验目录", dir: "/Users/ive4/Work/ai-sandbox", enabled: true });
      showToast("已添加自定义会话目录");
      renderSettingsView(root);
    };
    root.querySelectorAll("[data-toggle-csrc]").forEach((b) => {
      b.onclick = () => {
        const item = state.customSources.find((x) => x.id === b.dataset.toggleCsrc);
        if (item) { item.enabled = !item.enabled; renderSettingsView(root); }
      };
    });
    root.querySelectorAll("[data-remove-csrc]").forEach((b) => {
      b.onclick = () => {
        state.customSources = state.customSources.filter((x) => x.id !== b.dataset.removeCsrc);
        showToast("已移除自定义目录");
        renderSettingsView(root);
      };
    });
    const exclInput = document.getElementById("newExcludedInput");
    exclInput.oninput = (e) => { state.newExcludedPath = e.target.value; };
    const addExcl = () => {
      const v = state.newExcludedPath.trim();
      if (!v) return;
      if (!state.excludedPathPrefixes.includes(v)) {
        state.excludedPathPrefixes.push(v);
        showToast("已添加排除路径前缀");
      }
      state.newExcludedPath = "";
      renderSettingsView(root);
    };
    document.getElementById("addExcludedBtn").onclick = addExcl;
    exclInput.onkeydown = (e) => { if (e.key === "Enter") addExcl(); };
    document.getElementById("browseExcludedBtn").onclick = () => {
      const sample = "/Users/ive4/Documents/confidential";
      if (!state.excludedPathPrefixes.includes(sample)) {
        state.excludedPathPrefixes.push(sample);
        showToast("已通过目录选择器添加排除路径");
        renderSettingsView(root);
      } else {
        showToast("该示例路径已在排除列表中", "warn");
      }
    };
    root.querySelectorAll("[data-remove-excl]").forEach((b) => {
      b.onclick = () => {
        state.excludedPathPrefixes.splice(+b.dataset.removeExcl, 1);
        showToast("已移除排除路径");
        renderSettingsView(root);
      };
    });
    document.getElementById("openIndexDirBtn").onclick = () => showToast("已在访达打开 AISessions 索引目录");
    document.getElementById("rebuildIndexBtn").onclick = () => {
      state.rebuildingIndex = true;
      renderSettingsView(root);
      setTimeout(() => {
        state.rebuildingIndex = false;
        state.lastSyncLabel = "刚刚";
        showToast("已完成本地 SQLite 索引重建");
        renderAll();
      }, 900);
    };
  }

  function renderSettingsGatewayTab() {
    const running = state.simState !== "stopped" && state.enabled;
    const addr = `http://127.0.0.1:${state.gatewayPort}`;
    return `
      <!-- Card 1: Local Search Gateway -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>本地检索网关</span></span>
          <span class="pill ${running ? "safe" : "neutral"}">${running ? "运行中" : "未启动"}</span>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">网关监听地址</span>
            <span class="setting-sub mono">${addr} · 仅监听回环地址，供本地 CLI 与 Agent 零开销检索</span>
          </div>
          <div class="setting-control">
            <button type="button" class="prism-btn secondary sm" id="gwCopyAddrBtn">复制地址</button>
            <button type="button" class="prism-btn ${running ? "secondary" : "primary"} sm" id="gwToggleRunBtn">${running ? "停止网关" : "启动网关"}</button>
          </div>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">随 PrismKit 自动启动本地网关</span>
            <span class="setting-sub">开启后 CLI 与 AI Skill 可直接通过本地 HTTP 检索会话</span>
          </div>
          <div class="setting-control">
            <button type="button" class="switch ${state.gatewayAutoStart ? "on" : ""}" id="toggleGwAutoStart" aria-pressed="${state.gatewayAutoStart}" aria-label="自动启动本地网关"></button>
          </div>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">网关监听端口</span>
            <span class="setting-sub">默认 11436，合法范围 1024–65535</span>
          </div>
          <div class="setting-control">
            <input class="setting-input port mono" id="gwPortInput" type="number" min="1024" max="65535" value="${state.gatewayPort}">
          </div>
        </div>
      </div>

      <!-- Card 2: CLI & Skill Deployment -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>CLI 与 Agent Skill 部署</span></span>
          <button type="button" class="prism-btn primary sm" id="deployCliSkillBtn">一键部署 / 重新部署</button>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">prism-sessions CLI</span>
            <span class="setting-sub mono">/usr/local/bin/prism-sessions</span>
          </div>
          <span class="pill ${state.cliInstalled ? "safe" : "check"}">${state.cliInstalled ? "已安装" : "未安装"}</span>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">ai-session-digest Skill</span>
            <span class="setting-sub mono">~/.gemini/config/skills/ai-session-digest/SKILL.md</span>
          </div>
          <span class="pill ${state.skillInstalled ? "safe" : "check"}">${state.skillInstalled ? "已安装" : "未安装"}</span>
        </div>

        <div class="setting-row stack">
          <span class="setting-title" style="font-size:12px;color:var(--text-secondary)">三层渐进式检索命令示例</span>
          <div class="cmd-list">
            ${[
              "prism-sessions digest --days 7",
              `prism-sessions search "SwiftUI" --json`,
              "prism-sessions outline <global_id>",
              `prism-sessions handoff <global_id> --last-turns ${state.handoffTurns === 0 ? 5 : state.handoffTurns}`,
            ].map((cmd) => `
              <div class="cmd-row">
                <span class="cmd-text mono">${escapeHtml(cmd)}</span>
                <button type="button" class="prism-btn quiet sm icon-only" data-copy-cmd="${escapeHtml(cmd)}" title="复制命令">${ICONS.copy}</button>
              </div>
            `).join("")}
          </div>
        </div>
      </div>
    `;
  }

  function bindSettingsGatewayTab(root) {
    document.getElementById("gwCopyAddrBtn").onclick = () => showToast(`已复制网关地址 http://127.0.0.1:${state.gatewayPort}`);
    document.getElementById("gwToggleRunBtn").onclick = () => {
      state.simState = state.simState === "stopped" ? "ok" : "stopped";
      showToast(state.simState === "stopped" ? "已停止本地检索网关" : "已启动本地检索网关", state.simState === "stopped" ? "off" : "safe");
      renderAll();
    };
    document.getElementById("toggleGwAutoStart").onclick = () => {
      state.gatewayAutoStart = !state.gatewayAutoStart;
      renderSettingsView(root);
    };
    const portInput = document.getElementById("gwPortInput");
    portInput.onchange = (e) => {
      state.gatewayPort = clampPort(e.target.value, 11436);
      showToast(`网关端口已更新为 ${state.gatewayPort}`);
      renderAll();
    };
    document.getElementById("deployCliSkillBtn").onclick = () => {
      state.cliInstalled = true;
      state.skillInstalled = true;
      showToast("CLI 与 Skill 已部署完成");
      renderSettingsView(root);
    };
    root.querySelectorAll("[data-copy-cmd]").forEach((b) => {
      b.onclick = () => showToast(`已复制：${b.dataset.copyCmd}`);
    });
  }

  function renderSettingsNetworkTab() {
    const isWorker = state.roleMode === "worker_node";
    const ifaceInfo = getSelectedInterfaceInfo();

    return `
      <!-- Card 1: Local Node Role -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>本机节点角色</span></span>
        </div>
        <div class="setting-row stack">
          <div class="role-grid">
            <button type="button" class="role-card ${!isWorker ? "active" : ""}" data-set-role="master_hub">
              <span class="radio-dot ${!isWorker ? "selected" : ""}"></span>
              <div>
                <div class="role-card-title">主控中心（Master Hub）</div>
                <div class="role-card-sub">汇聚本机与其他已配对节点的会话，提供本地 FTS5 检索与 Skill 网关</div>
              </div>
            </button>
            <button type="button" class="role-card ${isWorker ? "active" : ""}" data-set-role="worker_node">
              <span class="radio-dot ${isWorker ? "selected" : ""}"></span>
              <div>
                <div class="role-card-title">工作节点（Worker Node）</div>
                <div class="role-card-sub">作为受控端点向主控 Mac 提供 Ed25519 加密只读会话同步</div>
              </div>
            </button>
          </div>
        </div>

        ${isWorker ? `
          <div class="setting-row">
            <div class="setting-row-meta">
              <span class="setting-title">子节点监听端口</span>
              <span class="setting-sub">默认 37225，供主控 Mac 配对与拉取增量会话</span>
            </div>
            <div class="setting-control">
              <input class="setting-input port mono" id="workerPortInput" type="number" min="1024" max="65535" value="${state.workerPort}">
            </div>
          </div>

          <div class="setting-row stack">
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px">
              <div class="setting-row-meta">
                <span class="setting-title">一次性配对票据</span>
                <span class="setting-sub">生成 5 分钟有效的 6 位配对码与 Ed25519 配对链接</span>
              </div>
              <button type="button" class="prism-btn primary sm" id="netGenPairCodeBtn">${state.activePairCode ? "重新生成" : "生成 5 分钟配对码"}</button>
            </div>
            ${state.activePairCode ? `
              <div class="pair-code-box">
                <div class="pair-code-top">
                  <span style="font-size:11.5px;color:var(--text-secondary);font-weight:600">配对码</span>
                  <span class="pair-code-value mono">${state.activePairCode}</span>
                  <span class="pill safe">5 分钟有效</span>
                  <div style="flex:1"></div>
                  <button type="button" class="prism-btn secondary sm" id="netCopyPairUriBtn">复制配对 URI</button>
                </div>
                <div class="pair-uri-text mono">${escapeHtml(state.activePairURI)}</div>
              </div>
            ` : ""}
          </div>
        ` : ""}
      </div>

      <!-- Card 2: Sync Policy & Cadence -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>同步策略与关联设备</span></span>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">多节点同步策略</span>
            <span class="setting-sub">${state.syncMode === "incremental_mirror" ? "增量镜像：远端离线时仍可检索本地缓存" : "实时查询：按需向在线节点拉取摘要"}</span>
          </div>
          <div class="setting-control">
            <select class="setting-select" id="syncModeSelect" aria-label="多节点同步策略">
              <option value="incremental_mirror" ${state.syncMode === "incremental_mirror" ? "selected" : ""}>增量镜像（推荐）</option>
              <option value="live_query_only" ${state.syncMode === "live_query_only" ? "selected" : ""}>仅实时查询</option>
            </select>
          </div>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">自动同步间隔</span>
            <span class="setting-sub">控制后台定时拉取远端增量会话的频率</span>
          </div>
          <div class="setting-control">
            <select class="setting-select" id="syncIntervalSelect" aria-label="自动同步间隔">
              <option value="5" ${state.autoSyncIntervalMinutes === 5 ? "selected" : ""}>每 5 分钟</option>
              <option value="15" ${state.autoSyncIntervalMinutes === 15 ? "selected" : ""}>每 15 分钟</option>
              <option value="30" ${state.autoSyncIntervalMinutes === 30 ? "selected" : ""}>每 30 分钟</option>
              <option value="60" ${state.autoSyncIntervalMinutes === 60 ? "selected" : ""}>每 60 分钟</option>
              <option value="0" ${state.autoSyncIntervalMinutes === 0 ? "selected" : ""}>仅手动</option>
            </select>
          </div>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">已关联远程设备</span>
            <span class="setting-sub">当前已关联 ${state.registeredNodes.length} 台设备；配对、服务发现与启停请前往「设备管理」</span>
          </div>
          <button type="button" class="prism-btn secondary sm" id="netGoDevicesBtn">管理设备 ›</button>
        </div>
      </div>

      <!-- Card 3: Network Interface Binding (Single Source of Truth!) -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>绑定网卡</span></span>
          <button type="button" class="prism-btn quiet sm" id="refreshIfacesBtn">${ICONS.refresh}<span>刷新网卡</span></button>
        </div>
        <div class="setting-row stack">
          <span class="setting-sub">指定监听、配对与服务发现使用的网卡（支持多张 Tailscale / 局域网网卡间手动选择；从设备管理页迁入此处统一配置）</span>
          <div class="iface-list">
            ${NETWORK_INTERFACES.map((iface) => {
              const selected = state.bindInterface === iface.name;
              const badgeCls = iface.badgeKind === "safe" ? "safe" : (iface.badgeKind === "info" ? "info" : (iface.badgeKind === "check" ? "check" : "neutral"));
              return `
                <button type="button" class="iface-row ${selected ? "selected" : ""}" data-select-iface="${iface.name}" aria-pressed="${selected}">
                  <span class="radio-dot ${selected ? "selected" : ""}"></span>
                  <span class="iface-title">${escapeHtml(iface.title)}${iface.name ? ` · ${escapeHtml(iface.name)}` : ""}</span>
                  <span class="pill ${badgeCls} ${iface.monospacedBadge ? "mono" : ""}">${escapeHtml(iface.badge)}</span>
                  <span class="iface-right ${iface.name ? "mono" : ""}">${escapeHtml(iface.right)}</span>
                </button>
              `;
            }).join("")}
          </div>
          ${!ifaceInfo.up ? `
            <div class="warn-banner" role="alert">
              <span style="flex-shrink:0;margin-top:1px">${ICONS.warn}</span>
              <div>
                <strong>当前绑定网卡未就绪</strong>
                <span>${escapeHtml(ifaceInfo.name)} 当前处于离线或仅链路本地状态（${escapeHtml(ifaceInfo.right)}），建议切换为「自动（全部网卡）」或 Tailscale 网卡。</span>
              </div>
            </div>
          ` : ""}
        </div>
      </div>
    `;
  }

  function bindSettingsNetworkTab(root) {
    root.querySelectorAll("[data-set-role]").forEach((b) => {
      b.onclick = () => {
        state.roleMode = b.dataset.setRole;
        showToast(state.roleMode === "worker_node" ? "已切换为工作节点模式" : "已切换为主控中心模式");
        renderAll();
      };
    });
    const wp = document.getElementById("workerPortInput");
    if (wp) {
      wp.onchange = (e) => {
        state.workerPort = clampPort(e.target.value, 37225);
        showToast(`子节点监听端口已更新为 ${state.workerPort}`);
        renderAll();
      };
    }
    const genBtn = document.getElementById("netGenPairCodeBtn");
    if (genBtn) genBtn.onclick = () => { generateWorkerPairTicket(); renderSettingsView(root); };
    const copyUri = document.getElementById("netCopyPairUriBtn");
    if (copyUri) copyUri.onclick = () => showToast("已复制配对 URI");

    document.getElementById("syncModeSelect").onchange = (e) => {
      state.syncMode = e.target.value;
      showToast(state.syncMode === "incremental_mirror" ? "已切换为增量镜像策略" : "已切换为仅实时查询");
      renderSettingsView(root);
    };
    document.getElementById("syncIntervalSelect").onchange = (e) => {
      state.autoSyncIntervalMinutes = +e.target.value;
      showToast(`自动同步间隔：${getSyncIntervalLabel(state.autoSyncIntervalMinutes)}`);
      renderAll();
    };
    document.getElementById("netGoDevicesBtn").onclick = () => {
      state.view = "devices";
      renderAll();
    };
    document.getElementById("refreshIfacesBtn").onclick = () => {
      showToast("已刷新本机网卡列表");
    };
    root.querySelectorAll("[data-select-iface]").forEach((b) => {
      b.onclick = () => {
        state.bindInterface = b.dataset.selectIface;
        showToast(`已绑定网卡：${getBindInterfaceSummary()}`);
        renderAll();
      };
    });
  }

  function renderSettingsReadingTab() {
    return `
      <!-- Card 1: Reading Experience (Proposed) -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left">
            <span>会话阅读体验</span>
            <span class="pill proposed">新增建议</span>
          </span>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">默认对话渲染格式</span>
            <span class="setting-sub">切换后实时同步「会话」详情区，仍可在详情栏临时切换</span>
          </div>
          <div class="inline-seg">
            <button type="button" class="${state.renderMarkdown ? "active" : ""}" data-def-md="1">Markdown 渲染</button>
            <button type="button" class="${!state.renderMarkdown ? "active" : ""}" data-def-md="0">纯文本原文</button>
          </div>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">工具调用摘要默认状态</span>
            <span class="setting-sub">进入会话时工具调用列表是默认折叠还是直接展开</span>
          </div>
          <div class="inline-seg">
            <button type="button" class="${!state.defaultToolsExpanded ? "active" : ""}" data-def-tools="0">默认折叠</button>
            <button type="button" class="${state.defaultToolsExpanded ? "active" : ""}" data-def-tools="1">默认展开</button>
          </div>
        </div>
      </div>

      <!-- Card 2: Export & Handoff (Proposed) -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left">
            <span>导出与跨机接力</span>
            <span class="pill proposed">新增建议</span>
          </span>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">跨机接力 Prompt 默认轮次</span>
            <span class="setting-sub">同步更新「会话」详情按钮文案与默认截取轮数</span>
          </div>
          <select class="setting-select" id="handoffTurnsSelect" aria-label="跨机接力 Prompt 默认轮次">
            <option value="3" ${state.handoffTurns === 3 ? "selected" : ""}>最近 3 轮</option>
            <option value="5" ${state.handoffTurns === 5 ? "selected" : ""}>最近 5 轮（默认）</option>
            <option value="10" ${state.handoffTurns === 10 ? "selected" : ""}>最近 10 轮</option>
            <option value="0" ${state.handoffTurns === 0 ? "selected" : ""}>全部回合</option>
          </select>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">导出 Markdown 包含元数据头</span>
            <span class="setting-sub">在顶部附加工具、项目路径、分支、设备名与更新时间</span>
          </div>
          <button type="button" class="switch ${state.exportIncludeFrontmatter ? "on" : ""}" id="toggleExportMeta" aria-pressed="${state.exportIncludeFrontmatter}" aria-label="包含元数据头"></button>
        </div>

        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">导出 Markdown 包含工具调用摘要</span>
            <span class="setting-sub">在每轮对话末尾附带该轮执行过的工具调用清单</span>
          </div>
          <button type="button" class="switch ${state.exportIncludeToolSummary ? "on" : ""}" id="toggleExportTools" aria-pressed="${state.exportIncludeToolSummary}" aria-label="包含工具调用摘要"></button>
        </div>
      </div>

      <!-- Card 3: System Integration Pointer -->
      <div class="card">
        <div class="card-head">
          <span class="card-head-left"><span>系统级集成</span></span>
        </div>
        <div class="setting-row">
          <div class="setting-row-meta">
            <span class="setting-title">总开关与全局快捷键由 PrismKit 统一托管</span>
            <span class="setting-sub">当前快捷键 <span class="mono">${escapeHtml(state.openShortcut || "未设置")}</span> · 避免与截图、翻译、下载等全局热键冲突</span>
          </div>
          <button type="button" class="prism-btn secondary sm" id="jumpToPkSettingsBtn">前往 PrismKit 设置 ›</button>
        </div>
      </div>
    `;
  }

  function bindSettingsReadingTab(root) {
    root.querySelectorAll("[data-def-md]").forEach((b) => {
      b.onclick = () => {
        state.renderMarkdown = b.dataset.defMd === "1";
        showToast(state.renderMarkdown ? "默认渲染：Markdown" : "默认渲染：纯文本原文");
        renderSettingsView(root);
      };
    });
    root.querySelectorAll("[data-def-tools]").forEach((b) => {
      b.onclick = () => {
        state.defaultToolsExpanded = b.dataset.defTools === "1";
        state.expandedTools.clear();
        showToast(state.defaultToolsExpanded ? "工具摘要将默认展开" : "工具摘要将默认折叠");
        renderSettingsView(root);
      };
    });
    document.getElementById("handoffTurnsSelect").onchange = (e) => {
      state.handoffTurns = +e.target.value;
      showToast(`接力 Prompt 默认截取：${state.handoffTurns === 0 ? "全部回合" : `最近 ${state.handoffTurns} 轮`}`);
      renderSettingsView(root);
    };
    document.getElementById("toggleExportMeta").onclick = () => {
      state.exportIncludeFrontmatter = !state.exportIncludeFrontmatter;
      renderSettingsView(root);
    };
    document.getElementById("toggleExportTools").onclick = () => {
      state.exportIncludeToolSummary = !state.exportIncludeToolSummary;
      renderSettingsView(root);
    };
    document.getElementById("jumpToPkSettingsBtn").onclick = () => {
      state.context = "prismkit-settings";
      renderAll();
    };
  }

  // MARK: - Slimmed PrismKit Main Settings Window Preview

  function renderPrismKitSettingsView() {
    const groups = [
      { title: "效率工具", items: ["截图", "录屏", "剪贴板", "文件搜索", "翻译", "压缩与解压", "输入法", "下载工具", "本地模型", "AI 会话"] },
      { title: "设备与监控", items: ["显示器", "麦克风", "监控", "电池与充电", "状态三合一"] },
      { title: "系统", items: ["防休眠", "演示模式", "防误触", "通用"] },
    ];
    document.getElementById("pkSidebarList").innerHTML = groups.map((g) => `
      <div class="pk-sidebar-group">
        <div class="sb-section-label">${g.title}</div>
        ${g.items.map((item) => `
          <div class="pk-sidebar-item ${item === "AI 会话" ? "active" : "dim"}">
            <span>${item}</span>
          </div>
        `).join("")}
      </div>
    `).join("");

    const nodes = effectiveNodes();
    const onlineRemote = nodes.filter((n) => n.enabled && n.online).length;
    const running = state.simState !== "stopped" && state.enabled;
    const totalCount = 139 + nodes.reduce((s, n) => s + (n.enabled ? n.cachedCount : 0), 0);

    const canvas = document.getElementById("pkSettingsCanvas");
    canvas.innerHTML = `
      <div class="pk-inner">
        <div class="page-header" style="align-items:center">
          <div>
            <h1 class="page-title">AI 会话</h1>
            <p class="page-sub">系统级入口与全局热键；详细功能配置已下沉至 AI 会话独立窗口</p>
          </div>
          <div class="setting-control">
            <span style="font-size:12px;color:var(--text-secondary)">${state.enabled ? "已启用" : "已停用"}</span>
            <button type="button" class="switch ${state.enabled ? "on" : ""}" id="pkMasterToggle" aria-pressed="${state.enabled}" aria-label="启用 AI 会话"></button>
          </div>
        </div>

        <div class="${state.enabled ? "" : "pk-disabled-block"}">
          <!-- Card 1: Launch Entrypoints -->
          <div class="card">
            <div class="card-head">
              <span class="card-head-left"><span>快捷入口</span></span>
            </div>
            <div class="setting-row">
              <div class="setting-row-meta">
                <span class="setting-title">AI 会话工作台</span>
                <span class="setting-sub">独立窗口检索跨设备会话、管理节点与配置全部 AI 会话参数</span>
              </div>
              <div class="setting-control">
                <button type="button" class="prism-btn secondary sm" id="pkOpenDevicesBtn">设备管理</button>
                <button type="button" class="prism-btn primary sm" id="pkOpenWorkbenchBtn">打开工作台</button>
              </div>
            </div>
          </div>

          <!-- Card 2: System Integration (Hotkeys + Menu Bar) -->
          <div class="card">
            <div class="card-head">
              <span class="card-head-left"><span>系统集成</span></span>
            </div>
            <div class="setting-row">
              <div class="setting-row-meta">
                <span class="setting-title">打开 AI 会话工作台快捷键</span>
                <span class="setting-sub">全局热键，保留在此处以统一检测与截图、翻译、下载等功能的冲突</span>
              </div>
              <div class="setting-control">
                <button type="button" class="keycap-recorder mono ${state.isRecordingShortcut ? "recording" : ""}" id="pkShortcutBtn">
                  ${state.isRecordingShortcut ? "请按下快捷键…" : escapeHtml(state.openShortcut || "点击录制")}
                </button>
                ${state.openShortcut ? `<button type="button" class="prism-btn quiet sm icon-only" id="pkClearShortcutBtn" title="清除">${ICONS.trash}</button>` : ""}
              </div>
            </div>
            <div class="setting-row">
              <div class="setting-row-meta">
                <span class="setting-title">在菜单栏显示 AI 会话子菜单</span>
                <span class="setting-sub">快速打开工作台、立即同步或复制 digest 命令</span>
              </div>
              <button type="button" class="switch ${state.showInMenuBar ? "on" : ""}" id="pkMenuBarToggle" aria-pressed="${state.showInMenuBar}" aria-label="在菜单栏显示 AI 会话"></button>
            </div>
          </div>

          <!-- Card 3: Slim Read-Only Runtime Overview -->
          <div class="card">
            <div class="card-head">
              <span class="card-head-left"><span>当前状态概览</span></span>
              <span class="pill neutral">只读</span>
            </div>
            <div class="setting-row stack">
              <div class="pk-overview-grid">
                <div class="pk-stat-tile">
                  <span class="pk-stat-label">本地检索网关</span>
                  <span class="pk-stat-value mono">
                    <span class="status-dot ${running ? "safe" : "off"}"></span>
                    <span>${running ? `:${state.gatewayPort}` : "未运行"}</span>
                  </span>
                </div>
                <div class="pk-stat-tile">
                  <span class="pk-stat-label">节点角色 / 网卡</span>
                  <span class="pk-stat-value">${getRoleTitle()} · <span class="mono" style="font-size:11.5px;color:var(--text-secondary)">${escapeHtml(getBindInterfaceSummary())}</span></span>
                </div>
                <div class="pk-stat-tile">
                  <span class="pk-stat-label">已索引会话</span>
                  <span class="pk-stat-value mono">${totalCount} 条（${state.enabledTools.length} 个工具）</span>
                </div>
                <div class="pk-stat-tile">
                  <span class="pk-stat-label">远端节点在线</span>
                  <span class="pk-stat-value mono">${onlineRemote} / ${state.registeredNodes.length} 台</span>
                </div>
              </div>
            </div>
            <div class="card-footer-note" style="display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap">
              <span>采集工具、脱敏去重、排除路径、网关端口、CLI/Skill、节点角色、绑定网卡与阅读导出设置已移至独立窗口。</span>
              <button type="button" class="prism-btn secondary sm" id="pkOpenInWindowSettingsBtn">打开 AI 会话设置 ›</button>
            </div>
          </div>
        </div>
      </div>
    `;

    document.getElementById("pkMasterToggle").onclick = () => {
      state.enabled = !state.enabled;
      showToast(state.enabled ? "已启用 AI 会话功能" : "已停用 AI 会话功能", state.enabled ? "safe" : "off");
      renderAll();
    };
    document.getElementById("pkOpenWorkbenchBtn").onclick = () => {
      state.context = "standalone";
      state.view = "sessions";
      renderAll();
    };
    document.getElementById("pkOpenDevicesBtn").onclick = () => {
      state.context = "standalone";
      state.view = "devices";
      renderAll();
    };
    document.getElementById("pkOpenInWindowSettingsBtn").onclick = () => {
      state.context = "standalone";
      state.view = "settings";
      state.settingsTab = "sources";
      renderAll();
    };
    document.getElementById("pkMenuBarToggle").onclick = () => {
      state.showInMenuBar = !state.showInMenuBar;
      showToast(state.showInMenuBar ? "已在菜单栏显示 AI 会话子菜单" : "已从菜单栏隐藏 AI 会话子菜单");
      renderPrismKitSettingsView();
    };
    document.getElementById("pkShortcutBtn").onclick = () => {
      state.isRecordingShortcut = !state.isRecordingShortcut;
      if (!state.isRecordingShortcut && !state.openShortcut) state.openShortcut = "⌃⌥A";
      renderPrismKitSettingsView();
    };
    const clr = document.getElementById("pkClearShortcutBtn");
    if (clr) {
      clr.onclick = () => {
        state.openShortcut = "";
        state.isRecordingShortcut = false;
        showToast("已清除全局快捷键");
        renderPrismKitSettingsView();
      };
    }
  }

  // MARK: - Redesign Notes Drawer

  function renderNotesDrawer() {
    document.getElementById("notesBody").innerHTML = `
      <div class="notes-section">
        <h3>核心设计原则</h3>
        <p><strong>系统级归 PrismKit，功能级归独立窗口。</strong></p>
        <p>PrismKit 主设置只负责跨模块共享的系统资源（总开关、全局热键冲突检测、菜单栏入口与只读状态概览）；AI 会话本身的高频与深层配置全部下沉到 AI 会话窗口的「设置（⌘,）」中，形成自闭环。</p>
      </div>

      <div class="notes-section">
        <h3>设置项迁移清单（现版 → 新版）</h3>
        <table class="migration-table">
          <thead>
            <tr>
              <th>设置项</th>
              <th>新归属</th>
              <th>变更</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>总开关 / 打开工作台</td>
              <td>PrismKit 主设置</td>
              <td>保留</td>
            </tr>
            <tr>
              <td>全局快捷键（冲突检测）</td>
              <td>PrismKit 主设置</td>
              <td>保留</td>
            </tr>
            <tr>
              <td>菜单栏显示子菜单</td>
              <td>PrismKit 主设置</td>
              <td><span class="pill proposed">新增建议</span></td>
            </tr>
            <tr>
              <td>13 个 AI 工具开关 / 去重 / 脱敏</td>
              <td>AI 会话 → 采集与隐私</td>
              <td>迁入窗口</td>
            </tr>
            <tr>
              <td>自定义目录 / 排除路径 / 重建索引</td>
              <td>AI 会话 → 采集与隐私</td>
              <td>迁入窗口</td>
            </tr>
            <tr>
              <td>网关端口 / 自启 / CLI &amp; Skill</td>
              <td>AI 会话 → 网关与 CLI</td>
              <td>迁入窗口</td>
            </tr>
            <tr>
              <td>节点角色 / Worker 配对码</td>
              <td>AI 会话 → 同步与网络</td>
              <td>迁入窗口</td>
            </tr>
            <tr>
              <td>同步策略 / 自动同步间隔</td>
              <td>AI 会话 → 同步与网络</td>
              <td>迁入窗口</td>
            </tr>
            <tr>
              <td>绑定网卡（单选卡片）</td>
              <td>AI 会话 → 同步与网络</td>
              <td>从设备页收敛</td>
            </tr>
            <tr>
              <td>默认渲染 / 工具摘要 / 接力轮次 / 导出项</td>
              <td>AI 会话 → 阅读与导出</td>
              <td><span class="pill proposed">新增建议</span></td>
            </tr>
            <tr>
              <td>已注册设备 / 服务发现 / 手动配对</td>
              <td>AI 会话 → 设备管理</td>
              <td>职责更纯粹</td>
            </tr>
          </tbody>
        </table>
      </div>

      <div class="notes-section">
        <h3>键盘快捷键（原型可试用）</h3>
        <p><span class="keycap">⌘,</span> 或 <span class="keycap">Ctrl+,</span> 打开窗口内设置</p>
        <p><span class="keycap">⌘F</span> 或 <span class="keycap">Ctrl+F</span> 聚焦会话搜索</p>
        <p><span class="keycap">Esc</span> 关闭说明抽屉或返回会话视图</p>
      </div>
    `;
  }

  function triggerSync() {
    if (state.syncing) return;
    state.syncing = true;
    syncSidebarAndStatus();
    setTimeout(() => {
      state.syncing = false;
      state.lastSyncLabel = "刚刚";
      state.registeredNodes.forEach((n) => { if (n.enabled) n.lastSync = "刚刚"; });
      showToast("已完成全部已注册节点同步");
      renderAll();
    }, 800);
  }

  function renderAll() {
    syncStudioChrome();
    syncSidebarAndStatus();
    const main = document.getElementById("mainArea");
    if (state.view === "devices") renderDevicesView(main);
    else if (state.view === "settings") renderSettingsView(main);
    else renderSessionsView(main);
    renderPrismKitSettingsView();
  }

  // Wire fixed chrome
  document.getElementById("btnDeviceManager").onclick = () => {
    state.view = state.view === "devices" ? "sessions" : "devices";
    state.popoverPinned = false;
    renderAll();
  };
  document.getElementById("btnSyncNow").onclick = triggerSync;
  document.getElementById("btnOpenSettings").onclick = () => {
    state.view = state.view === "settings" ? "sessions" : "settings";
    state.popoverPinned = false;
    renderAll();
  };
  document.getElementById("statusDotBtn").onclick = (e) => {
    e.stopPropagation();
    state.popoverPinned = !state.popoverPinned;
    syncSidebarAndStatus();
  };
  document.getElementById("statusPopover").onclick = (e) => e.stopPropagation();
  document.addEventListener("click", () => {
    let changed = false;
    if (state.popoverPinned) { state.popoverPinned = false; changed = true; }
    if (state.projectMenuOpen) { state.projectMenuOpen = false; changed = true; }
    if (changed) renderAll();
  });
  document.getElementById("popCopyAddrBtn").onclick = () => showToast(`已复制网关地址 127.0.0.1:${state.gatewayPort}`);
  document.getElementById("popOpenDevicesBtn").onclick = () => {
    state.popoverPinned = false;
    state.view = "devices";
    renderAll();
  };
  document.getElementById("popOpenSettingsBtn").onclick = () => {
    state.popoverPinned = false;
    state.view = "settings";
    renderAll();
  };

  // Studio header controls
  document.querySelectorAll("[data-context-set]").forEach((b) => {
    b.onclick = () => { state.context = b.dataset.contextSet; renderAll(); };
  });
  document.querySelectorAll("[data-view-jump]").forEach((b) => {
    b.onclick = () => { state.view = b.dataset.viewJump; state.context = "standalone"; renderAll(); };
  });
  document.querySelectorAll("[data-sim-state]").forEach((b) => {
    b.onclick = () => {
      state.simState = b.dataset.simState;
      renderAll();
    };
  });
  document.querySelectorAll("[data-theme-set]").forEach((b) => {
    b.onclick = () => {
      state.theme = b.dataset.themeSet;
      document.documentElement.dataset.theme = state.theme;
      document.querySelectorAll("[data-theme-set]").forEach((x) => x.classList.toggle("active", x === b));
    };
  });
  document.getElementById("toggleNotesBtn").onclick = () => {
    state.notesOpen = !state.notesOpen;
    syncStudioChrome();
  };
  document.getElementById("closeNotesBtn").onclick = () => {
    state.notesOpen = false;
    syncStudioChrome();
  };

  // Keyboard shortcuts
  document.addEventListener("keydown", (e) => {
    if (state.context === "prismkit-settings" && state.isRecordingShortcut) {
      if (e.key === "Escape") {
        state.isRecordingShortcut = false;
        renderPrismKitSettingsView();
        return;
      }
      if (!["Meta", "Control", "Alt", "Shift"].includes(e.key)) {
        e.preventDefault();
        const mods = [];
        if (e.ctrlKey) mods.push("⌃");
        if (e.altKey) mods.push("⌥");
        if (e.shiftKey) mods.push("⇧");
        if (e.metaKey) mods.push("⌘");
        if (mods.length > 0) {
          state.openShortcut = mods.join("") + e.key.toUpperCase();
          state.isRecordingShortcut = false;
          showToast(`已更新全局快捷键为 ${state.openShortcut}`);
          renderPrismKitSettingsView();
        }
        return;
      }
    }

    const mod = e.metaKey || e.ctrlKey;
    if (mod && e.key === ",") {
      e.preventDefault();
      state.context = "standalone";
      state.view = "settings";
      renderAll();
      return;
    }
    if (mod && e.key.toLowerCase() === "f") {
      e.preventDefault();
      state.context = "standalone";
      state.view = "sessions";
      renderAll();
      const inp = document.getElementById("sessSearch");
      if (inp) inp.focus();
      return;
    }
    if (e.key === "Escape") {
      if (state.notesOpen) {
        state.notesOpen = false;
        syncStudioChrome();
      } else if (state.popoverPinned || state.projectMenuOpen) {
        state.popoverPinned = false;
        state.projectMenuOpen = false;
        renderAll();
      } else if (state.context === "standalone" && state.view !== "sessions") {
        state.view = "sessions";
        renderAll();
      }
    }
  });

  renderNotesDrawer();
  renderAll();
})();
