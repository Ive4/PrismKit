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
  };

  function platformIcon(os) {
    if (os === "windows") return ICONS.win;
    if (os === "linux") return ICONS.linux;
    return ICONS.mac;
  }

  const TOOLS = [
    { id: "antigravity", name: "Antigravity", count: 51, icon: ICONS.spark },
    { id: "t3code", name: "T3 Code", count: 56, icon: ICONS.all },
    { id: "alma", name: "Alma / Herdr", count: 17, icon: ICONS.term },
    { id: "codex", name: "Codex", count: 48, icon: ICONS.code },
    { id: "claude", name: "Claude Code", count: 22, icon: ICONS.term },
  ];

  const SESSIONS = [
    {
      id: "s1",
      title: "重构 PrismKit 服务发现与设备管理视图",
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
          time: "10:18",
          user: "AI 会话左栏有些按钮重复了，服务发现也占地方。把它们合并到底栏和独立的「设备管理」里。",
          assistant: "已整理为精简版工作台布局：\n\n### 主要变更\n- 左栏移除重复的状态卡与内联服务发现区块\n- 左下角保留**状态指示灯**，悬停展示网关地址、设备在线数、索引统计与服务发现状态\n- 右下角仅保留 `设备管理`、`立即同步`、`设置` 三个不重复按钮\n\n| 区域 | 调整前 | 调整后 |\n| --- | --- | --- |\n| 左栏底部 | 状态卡 + 重复按钮 | 状态灯 + 3 枚工具按钮 |\n| 服务发现 | 占用左栏滚动空间 | 统一收口到「设备管理」 |\n\n```swift\n// 蓝牙式按需扫描：默认关闭，零后台探测\ncontroller.setDiscoveryScanning(false)\n```\n\n> 提示：悬停左下角小圆点即可快速复制 `127.0.0.1:11436` 或一键跳转设备管理。",
          tools: ["read_file AISessionWorkbenchView.swift", "write_file prototypes/prismkit-ai-sessions/"],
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
          time: "10:04",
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
          time: "08:15",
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
    view: "sessions", // "sessions" | "devices"
    simState: "ok",   // "ok" | "partial" | "stopped"
    theme: "light",
    daysFilter: 0,
    nodeFilter: "all",
    toolFilter: "all",
    search: "",
    selectedSessionId: "s1",
    renderMarkdown: true,
    expandedTools: new Set(),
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
  function showToast(msg) {
    const layer = document.getElementById("toastLayer");
    layer.innerHTML = `<div class="toast"><span class="status-dot safe"></span><span>${escapeHtml(msg)}</span></div>`;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { layer.innerHTML = ""; }, 2400);
  }

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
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

  function effectiveNodes() {
    return state.registeredNodes.map((n, idx) => {
      if (state.simState === "partial" && idx === 1) {
        return { ...n, online: false };
      }
      return n;
    });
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
      `<button type="button" class="time-pill ${state.daysFilter === d ? "active" : ""}" data-days="${d}">${label}</button>`
    ).join("");
    document.querySelectorAll("[data-days]").forEach((b) => {
      b.onclick = () => { state.daysFilter = +b.dataset.days; state.view = "sessions"; renderAll(); };
    });

    // Clean registered-only device list (NO + button, NO discovery section)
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

    // Tools
    const toolRows = [
      `<button type="button" class="sb-row ${state.view === "sessions" && state.toolFilter === "all" ? "active" : ""}" data-tool="all">
        <span class="sb-row-icon">${ICONS.spark}</span>
        <span class="sb-row-title">全部工具</span>
        <span class="sb-row-trail"><span class="count-pill">${totalCount}</span></span>
      </button>`,
      ...TOOLS.map((t) => `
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

    if (state.simState === "stopped") {
      dot.className = "status-dot off";
      ring.className = "status-ring off";
      popDot.className = "status-dot off";
      popTitle.textContent = "本地检索网关 · 未开启";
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
    document.getElementById("scanCornerDot").classList.toggle("on", state.discoveryScanning);
    document.getElementById("syncIconSvg").classList.toggle("spinning", state.syncing);

    document.querySelectorAll("[data-view-jump]").forEach((b) => {
      b.classList.toggle("active", b.dataset.viewJump === state.view);
    });
  }

  function renderSessionsView(root) {
    const q = state.search.trim().toLowerCase();
    const filtered = SESSIONS.filter((s) => {
      if (state.nodeFilter !== "all" && s.nodeId !== state.nodeFilter) return false;
      if (state.toolFilter !== "all" && s.tool !== state.toolFilter) return false;
      if (state.daysFilter === 1 && s.days > 0) return false;
      if (!q) return true;
      return s.title.toLowerCase().includes(q) || s.project.toLowerCase().includes(q) || s.turns.some((t) => t.user.toLowerCase().includes(q) || t.assistant.toLowerCase().includes(q));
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
              <span class="filter-chip">${ICONS.folder}<span>全部项目</span></span>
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
            `).join("") || `<div style="padding:36px 16px;text-align:center;color:var(--text-tertiary);font-size:12px">没有匹配的会话</div>`}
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
                <button type="button" class="prism-btn secondary sm" id="copyHandoffBtn">复制跨机接力 Prompt</button>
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
                const expanded = state.expandedTools.has(key);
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
    root.querySelectorAll("[data-sid]").forEach((b) => { b.onclick = () => { state.selectedSessionId = b.dataset.sid; renderSessionsView(root); }; });
    root.querySelectorAll("[data-md]").forEach((b) => { b.onclick = () => { state.renderMarkdown = b.dataset.md === "1"; renderSessionsView(root); }; });
    root.querySelectorAll("[data-copy-code]").forEach((b) => { b.onclick = () => showToast("已复制代码块"); });
    root.querySelectorAll("[data-toggle-tools]").forEach((b) => {
      b.onclick = () => {
        const k = b.dataset.toggleTools;
        if (state.expandedTools.has(k)) state.expandedTools.delete(k); else state.expandedTools.add(k);
        renderSessionsView(root);
      };
    });
    const copyMd = document.getElementById("copyMdBtn");
    if (copyMd) copyMd.onclick = () => showToast("已复制整理版 Markdown");
    const copyHf = document.getElementById("copyHandoffBtn");
    if (copyHf) copyHf.onclick = () => showToast("已复制跨机接力 Prompt");
    const rf = document.getElementById("revealFinderBtn");
    if (rf) rf.onclick = () => showToast("已在访达显示项目目录");
  }

  function renderDevicesView(root) {
    const nodes = effectiveNodes();
    root.innerHTML = `
      <div class="devices-page">
        <div class="devices-inner">
          <div class="page-header">
            <div>
              <h1 class="page-title">设备管理</h1>
              <p class="page-sub">统一管理已注册节点与局域网 / Tailscale 服务发现（扫描默认关闭）</p>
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

            <div class="dev-row">
              <div class="dev-left">
                <div class="dev-icon-box">${ICONS.mac}</div>
                <div class="dev-info">
                  <div class="dev-title-row">
                    <span class="dev-name">Ive4的MacBook Pro</span>
                    <span class="pill neutral">本机</span>
                    <span class="pill safe">主控中心</span>
                  </div>
                  <div class="dev-sub mono">127.0.0.1:11436 · 139 条本机会话</div>
                </div>
              </div>
              <div class="dev-actions">
                <button type="button" class="prism-btn quiet sm" id="roleHintBtn">切换角色 ›</button>
              </div>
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
    document.getElementById("roleHintBtn").onclick = () => showToast("可在 PrismKit 设置 → AI 会话 中切换工作节点模式");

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
          showToast("请输入 6 位数字配对码");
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
    }, 850);
  }

  function renderAll() {
    syncSidebarAndStatus();
    const main = document.getElementById("mainArea");
    if (state.view === "devices") renderDevicesView(main);
    else renderSessionsView(main);
  }

  // Wire fixed chrome
  document.getElementById("btnDeviceManager").onclick = () => {
    state.view = state.view === "devices" ? "sessions" : "devices";
    state.popoverPinned = false;
    renderAll();
  };
  document.getElementById("btnSyncNow").onclick = triggerSync;
  document.getElementById("btnOpenSettings").onclick = () => showToast("将打开 PrismKit 系统设置 → AI 会话");
  document.getElementById("statusDotBtn").onclick = (e) => {
    e.stopPropagation();
    state.popoverPinned = !state.popoverPinned;
    syncSidebarAndStatus();
  };
  document.getElementById("statusPopover").onclick = (e) => e.stopPropagation();
  document.addEventListener("click", () => {
    if (state.popoverPinned) {
      state.popoverPinned = false;
      syncSidebarAndStatus();
    }
  });
  document.getElementById("popCopyAddrBtn").onclick = () => showToast("已复制网关地址 127.0.0.1:11436");
  document.getElementById("popOpenDevicesBtn").onclick = () => {
    state.popoverPinned = false;
    state.view = "devices";
    renderAll();
  };

  // Studio wrapper controls
  document.querySelectorAll("[data-view-jump]").forEach((b) => {
    b.onclick = () => { state.view = b.dataset.viewJump; renderAll(); };
  });
  document.querySelectorAll("[data-sim-state]").forEach((b) => {
    b.onclick = () => {
      state.simState = b.dataset.simState;
      document.querySelectorAll("[data-sim-state]").forEach((x) => x.classList.toggle("active", x === b));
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

  renderAll();
})();
