// SPDX-License-Identifier: MIT
(function () {
  const ICONS = {
    key: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><circle cx="8.5" cy="12" r="4.2"/><path d="M12.7 12h7.8M17.5 12v3.5M20.5 12v3"/></svg>`,
    copy: `<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="11" height="11" rx="2.2"/><path d="M6.5 15h-.7A1.8 1.8 0 014 13.2V5.8A1.8 1.8 0 015.8 4h7.4A1.8 1.8 0 0115 5.8v.7"/></svg>`,
    refresh: `<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M20 7.5A8 8 0 105.2 16.5"/><path d="M20 3.5v4h-4"/></svg>`,
    search: `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><circle cx="10.8" cy="10.8" r="6.2"/><path d="M15.4 15.4L20 20"/></svg>`,
    folder: `<svg viewBox="0 0 24 24" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 7.2A2 2 0 015.5 5.2h4l2.1 2.6h6.9a2 2 0 012 2V17a2 2 0 01-2 2h-13a2 2 0 01-2-2V7.2z"/></svg>`,
    shield: `<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l7.5 3.2v5.6c0 4.4-3.1 7.8-7.5 9.2-4.4-1.4-7.5-4.8-7.5-9.2V6.2L12 3z"/><path d="M8.8 12.1l2.2 2.2 4.4-4.5"/></svg>`,
    check: `<svg viewBox="0 0 24 24" width="11" height="11" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12.6l4.8 4.8L19.2 7.2"/></svg>`,
  };

  const TOOL_LIST = [
    ["antigravity", "Antigravity", 12],
    ["codex", "Codex", 9],
    ["claude", "Claude Code", 6],
    ["t3code", "T3 Code", 14],
    ["alma", "Alma / Herdr", 4],
    ["cursor", "Cursor", 5],
    ["windsurf", "Windsurf", 0],
    ["gemini", "Gemini CLI", 3],
    ["opencode", "OpenCode", 0],
    ["pi", "Pi", 0],
    ["amp", "Amp", 0],
    ["hermes", "Hermes", 0],
    ["aider", "Aider", 2],
  ];

  const SESSIONS = [
    {
      id: "pc:codex:c1",
      tool: "codex",
      via: "t3code",
      title: "修复 Windows 托盘与 UDP 自动发现信标",
      project: "PrismKit",
      path: "D:\\Projects\\PrismKit",
      branch: "feat/prism-node-ui",
      updated: "刚刚",
      turns: [
        { role: "User", text: "给 PC 端 `PrismNode` 增加 UDP `:37226` 发现响应，并支持 **Markdown** 代码块渲染。" },
        {
          role: "Assistant",
          text: "已完成以下改动：\n\n### 核心实现\n- 新增 `internal/protocol/discovery.go`，响应 `prism-node-probe` 探测包\n- 配对窗口开启时自动提频至 **5 秒** 广播一次\n\n```go\nresponder := protocol.NewDiscoveryResponder()\n_ = responder.Start(protocol.DiscoveryUDPPort, provider)\n```\n\n> 关闭 Mac 端「服务发现」开关后，主控端会立刻停止扫描并释放 UDP Socket。",
        },
      ],
    },
    {
      id: "pc:claude:a2",
      tool: "claude",
      via: "",
      title: "优化 SQLite WAL 只读叠加解析",
      project: "prism-node",
      path: "D:\\Projects\\PrismKit\\clients\\prism-node",
      branch: "main",
      updated: "18 分钟前",
      turns: [
        { role: "User", text: "T3 Code 打开时如何安全读取未 checkpoint 的 WAL 帧？" },
        {
          role: "Assistant",
          text: "纯 Go 解析器先校验 `salt1`/`salt2`，仅叠加 `dbSizeAfterCommit > 0` 的已提交帧，不会修改源数据库。\n\n```go\nif frame.Salt1 != header.Salt1 || frame.DbSize == 0 {\n    continue\n}\n```",
        },
      ],
    },
    {
      id: "pc:cursor:u3",
      tool: "cursor",
      via: "",
      title: "重构配对 URI 与 6 位一次性票据",
      project: "infra-tools",
      path: "D:\\Work\\infra-tools",
      branch: "dev",
      updated: "2 小时前",
      turns: [
        { role: "User", text: "如果局域网没有 Tailscale 怎么快速联调？" },
        { role: "Assistant", text: "在设置里开启 **允许局域网 (RFC1918) 访问**，支持热切换，无需重启监听。" },
      ],
    },
    {
      id: "pc:antigravity:g4",
      tool: "antigravity",
      via: "",
      title: "跨设备 FTS5 中文二元分词验证",
      project: "PrismKit",
      path: "D:\\Projects\\PrismKit",
      branch: "main",
      updated: "昨天",
      turns: [
        { role: "User", text: "单字中文查询和通配符 `%` 会不会误匹配？" },
        { role: "Assistant", text: "单字 CJK 自动回退到转义 `LIKE` 多词查询，已通过回归用例验证。" },
      ],
    },
    {
      id: "pc:gemini:m5",
      tool: "gemini",
      via: "",
      title: "编写 Linux systemd --user 自启服务",
      project: "dotfiles",
      path: "/home/ive4/dotfiles",
      branch: "main",
      updated: "3 天前",
      turns: [
        { role: "User", text: "让 GUI 程序开机默认最小化到托盘。" },
        { role: "Assistant", text: "已支持 `InstallWithArgs` 写入 `--minimized --data-dir` 启动参数。" },
      ],
    },
    {
      id: "pc:aider:d6",
      tool: "aider",
      via: "",
      title: "清理历史日志与 API Key 脱敏规则",
      project: "api-gateway",
      path: "D:\\Work\\api-gateway",
      branch: "release",
      updated: "5 天前",
      turns: [
        { role: "User", text: "把 `AIza` / `glpat` / PEM 私钥也纳入脱敏。" },
        { role: "Assistant", text: "已补充正则并保持 UTF-8 rune 安全截断。" },
      ],
    },
  ];

  const state = {
    page: "overview",
    serverRunning: true,
    port: 37225,
    nodeName: "WORKSTATION-PC",
    autoStart: true,
    autoServe: true,
    minimizeToTray: true,
    allowLAN: false,
    hostOverride: "",
    pairTTL: 300,
    dedup: true,
    redact: true,
    theme: "light",
    enabledTools: new Set(TOOL_LIST.map((t) => t[0])),
    customDirs: ["D:\\Work\\my-aider-repo"],
    excludedPaths: ["D:\\Private\\secrets"],
    pairActive: true,
    pairCode: "482913",
    pairRemaining: 294,
    masters: [
      { id: "c04608d7bd088b57", name: "Ive4的MacBook Pro", fp: "c04608d7bd088b5764e4298a8673954a", paired: "今天 09:12" },
      { id: "88a12f4c19be0031", name: "Mac Studio", fp: "88a12f4c19be0031d9a2231c0fa77c12", paired: "3 天前" },
    ],
    search: "",
    toolFilter: "all",
    daysFilter: 0,
    renderMarkdown: true,
    selectedSessionId: SESSIONS[0].id,
  };

  let toastTimer = null;
  function showToast(msg) {
    const layer = document.getElementById("toastLayer");
    layer.innerHTML = `<div class="toast"><span class="status-dot safe"></span><span>${escapeHtml(msg)}</span></div>`;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { layer.innerHTML = ""; }, 2600);
  }

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  function groupFP(fp) {
    return String(fp).replace(/(.{4})/g, "$1 ").trim();
  }

  function formatMMSS(sec) {
    const m = String(Math.floor(sec / 60)).padStart(2, "0");
    const s = String(sec % 60).padStart(2, "0");
    return `${m}:${s}`;
  }

  function renderInline(text) {
    let out = escapeHtml(text);
    out = out.replace(/`([^`]+)`/g, `<code class="md-inline-code">$1</code>`);
    out = out.replace(/\*\*([^*]+)\*\*/g, `<strong>$1</strong>`);
    out = out.replace(/\*([^*\n]+)\*/g, `<em>$1</em>`);
    return out;
  }

  function renderMarkdown(raw) {
    const lines = String(raw).replace(/\r\n/g, "\n").split("\n");
    let html = "";
    let i = 0;
    let codeIdx = 0;
    while (i < lines.length) {
      const trimmed = lines[i].trim();
      if (trimmed.startsWith("```")) {
        const lang = trimmed.slice(3).trim() || "code";
        i++;
        const buf = [];
        while (i < lines.length && !lines[i].trim().startsWith("```")) {
          buf.push(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        const codeText = buf.join("\n");
        html += `<div class="md-code-block"><div class="md-code-head"><span>${escapeHtml(lang)}</span><button type="button" class="prism-btn quiet sm" style="height:22px;padding:0 8px;font-size:10.5px" data-copy-code="${codeIdx++}">${ICONS.copy}<span>复制</span></button></div><pre>${escapeHtml(codeText)}</pre></div>`;
        continue;
      }
      if (!trimmed) { i++; continue; }
      if (/^#{1,6}\s+/.test(trimmed)) {
        const text = trimmed.replace(/^#{1,6}\s+/, "");
        html += `<h3>${renderInline(text)}</h3>`;
        i++; continue;
      }
      if (trimmed.startsWith(">")) {
        const q = [];
        while (i < lines.length && lines[i].trim().startsWith(">")) {
          q.push(lines[i].trim().replace(/^>\s?/, ""));
          i++;
        }
        html += `<blockquote>${renderInline(q.join(" "))}</blockquote>`;
        continue;
      }
      if (/^[-*+]\s+/.test(trimmed)) {
        const items = [];
        while (i < lines.length && /^[-*+]\s+/.test(lines[i].trim())) {
          items.push(`<li>${renderInline(lines[i].trim().replace(/^[-*+]\s+/, ""))}</li>`);
          i++;
        }
        html += `<ul>${items.join("")}</ul>`;
        continue;
      }
      if (/^---+$/.test(trimmed)) {
        html += `<hr>`;
        i++; continue;
      }
      const p = [];
      while (i < lines.length) {
        const t = lines[i].trim();
        if (!t || t.startsWith("```") || t.startsWith("#") || t.startsWith(">") || /^[-*+]\s+/.test(t)) break;
        p.push(renderInline(lines[i]));
        i++;
      }
      html += `<p>${p.join("<br>")}</p>`;
    }
    return `<div class="md-body">${html}</div>`;
  }

  function makeFakeQRSvg(seedStr) {
    let h = 2166136261;
    for (let i = 0; i < seedStr.length; i++) {
      h ^= seedStr.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    const n = 21;
    const isFinder = (r, c) =>
      (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7);
    let rects = "";
    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; c++) {
        let on = false;
        if (isFinder(r, c)) {
          const lr = r >= n - 7 ? r - (n - 7) : r;
          const lc = c >= n - 7 ? c - (n - 7) : c;
          on = lr === 0 || lr === 6 || lc === 0 || lc === 6 || (lr >= 2 && lr <= 4 && lc >= 2 && lc <= 4);
        } else {
          h = Math.imul(h ^ (r * 31 + c), 1103515245) + 12345;
          on = ((h >>> 16) & 1) === 1;
        }
        if (on) rects += `<rect x="${c}" y="${r}" width="1" height="1"/>`;
      }
    }
    return `<svg viewBox="0 0 ${n} ${n}" width="116" height="116" fill="#2E2D2B" shape-rendering="crispEdges">${rects}</svg>`;
  }

  function pairURI() {
    const host = state.hostOverride.trim() || `100.64.12.8:${state.port}`;
    return `prism-node://pair?host=${encodeURIComponent(host)}&id=9f3a12bc&name=${encodeURIComponent(state.nodeName)}&os=windows&fp=9f3a12bc4409de8123456789abcdef01&code=${state.pairCode}`;
  }

  function syncChrome() {
    document.getElementById("sidebarHostMeta").textContent = state.nodeName;
    document.getElementById("navSessionCount").textContent = String(SESSIONS.length);
    document.getElementById("navMasterCount").textContent = String(state.masters.length);
    const dot = document.getElementById("podDot");
    const tDot = document.getElementById("trayDot");
    dot.className = "status-dot " + (state.serverRunning ? "safe" : "off");
    tDot.className = dot.className;
    document.getElementById("podStatusText").textContent = state.serverRunning ? "运行中" : "已停止";
    document.getElementById("podPortText").textContent = `:${state.port}`;
    document.getElementById("trayStatusLabel").textContent = `PrismNode · ${state.serverRunning ? `运行中 :${state.port}` : "已停止"}`;
    document.getElementById("podSubText").textContent = "TS 100.64.12.8";
    document.getElementById("podLanBadge").style.display = state.allowLAN ? "inline-flex" : "none";
    document.getElementById("podToggleServerBtn").textContent = state.serverRunning ? "停止" : "启动";
    document.getElementById("trayToggleItem").textContent = state.serverRunning ? "停止节点服务" : "启动节点服务";
    document.querySelectorAll(".nav-row").forEach((el) => {
      el.classList.toggle("active", el.dataset.page === state.page);
    });
  }

  function renderOverview(root) {
    const totalScanned = TOOL_LIST.reduce((acc, t) => acc + (state.enabledTools.has(t[0]) ? t[2] : 0), 0);
    const detectedCount = TOOL_LIST.filter((t) => state.enabledTools.has(t[0]) && t[2] > 0).length;
    const maxCount = Math.max(1, ...TOOL_LIST.map((t) => t[2]));
    const uri = pairURI();
    const pct = Math.max(0, Math.min(100, (state.pairRemaining / state.pairTTL) * 100));

    root.innerHTML = `
      <div class="page-header">
        <div>
          <h1 class="page-title">概览与配对</h1>
          <p class="page-sub">支持局域网 UDP 自动发现与 Tailscale 配对，无需手动输入命令行</p>
        </div>
        <button class="prism-btn primary md" id="genPairBtn">${ICONS.key}<span>${state.pairActive ? "刷新配对码" : "生成配对码"}</span></button>
      </div>

      <div class="metrics-grid">
        <div class="metric-card">
          <div class="metric-label">节点服务</div>
          <div class="metric-value" style="font-size:20px"><span class="status-dot ${state.serverRunning ? "safe" : "off"}"></span><span>${state.serverRunning ? "运行中" : "已停止"}</span></div>
          <div class="metric-hint mono">0.0.0.0:${state.port} · 142 req</div>
        </div>
        <div class="metric-card">
          <div class="metric-label">已索引会话</div>
          <div class="metric-value mono">${totalScanned}</div>
          <div class="metric-hint">${detectedCount} / ${TOOL_LIST.length} 个工具检测到记录</div>
        </div>
        <div class="metric-card">
          <div class="metric-label">已授权主机</div>
          <div class="metric-value mono">${state.masters.length}</div>
          <div class="metric-hint">Ed25519 双向验签</div>
        </div>
      </div>

      <div class="card">
        <div class="card-head">
          <span class="card-head-left">${ICONS.key}<span>配对二维码与一次性票据</span></span>
          ${state.pairActive
            ? `<span class="pill safe mono">有效期 <span id="pairCountdown">${formatMMSS(state.pairRemaining)}</span></span>`
            : `<span class="pill neutral">当前未开放配对</span>`}
        </div>
        <div class="card-body">
          ${state.pairActive ? `
            <div class="pair-grid">
              <div class="qr-box">${makeFakeQRSvg(state.pairCode)}</div>
              <div style="flex:1;min-width:0">
                <div class="digit-row">
                  ${state.pairCode.split("").map((d, i) => `${i === 3 ? `<span class="digit-gap"></span>` : ""}<span class="digit-keycap">${d}</span>`).join("")}
                </div>
                <div class="progress-track" style="margin:10px 0 12px">
                  <div class="progress-fill" id="pairProgress" style="width:${pct}%"></div>
                </div>
                <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap">
                  <button class="prism-btn primary sm" id="copyUriBtn">${ICONS.copy}<span>复制配对 URI</span></button>
                  <button class="prism-btn secondary sm" id="copyCodeBtn">复制配对码</button>
                  <button class="prism-btn quiet sm" id="revokePairBtn">关闭配对</button>
                </div>
                <div class="pair-uri">${escapeHtml(uri)}</div>
              </div>
            </div>
          ` : `
            <div class="pair-empty">
              <div class="icon-badge-lg">${ICONS.key}</div>
              <div>
                <div style="font-weight:500;color:var(--text-primary)">在 Mac 端打开「服务发现」即可自动找到本节点</div>
                <div style="font-size:12px;color:var(--text-secondary);margin-top:2px">生成一次性 6 位配对码后，Mac 端只需输入配对码或粘贴 URI 即可完成双向授权。</div>
              </div>
            </div>
          `}
        </div>
      </div>

      <div class="card">
        <div class="card-head">
          <span>本地 AI 工具采集状态</span>
          <span class="card-head-right">
            <span class="card-head-meta">${detectedCount} / ${TOOL_LIST.length} 已检测</span>
            <button class="prism-btn quiet sm" id="rescanOverviewBtn">${ICONS.refresh}<span>重新扫描</span></button>
          </span>
        </div>
        <div class="card-body" style="padding:16px">
          <div class="tools-grid">
            ${TOOL_LIST.map(([id, name, cnt]) => {
              const on = state.enabledTools.has(id);
              const active = on && cnt > 0;
              const barW = active ? Math.max(8, (cnt / maxCount) * 100) : 0;
              return `<div class="tool-tile ${active ? "active" : ""} ${on ? "" : "off"}">
                <div class="tool-tile-top">
                  <span class="status-dot ${active ? "safe" : "muted"}"></span>
                  <span class="tool-tile-name">${name}</span>
                  <span class="tool-count">${on ? cnt : "已停用"}</span>
                </div>
                <div class="progress-track sm"><div class="progress-fill ${active ? "" : "muted"}" style="width:${barW}%"></div></div>
              </div>`;
            }).join("")}
          </div>
        </div>
      </div>
    `;
    document.getElementById("genPairBtn").onclick = () => {
      state.pairCode = String(Math.floor(100000 + Math.random() * 900000));
      state.pairRemaining = state.pairTTL;
      state.pairActive = true;
      showToast("已生成新的一次性配对码");
      render();
    };
    const copyCode = document.getElementById("copyCodeBtn");
    if (copyCode) copyCode.onclick = () => showToast(`已复制配对码 ${state.pairCode}`);
    const copyUri = document.getElementById("copyUriBtn");
    if (copyUri) copyUri.onclick = () => showToast("已复制 prism-node:// 配对 URI");
    const rev = document.getElementById("revokePairBtn");
    if (rev) rev.onclick = () => { state.pairActive = false; showToast("已关闭当前配对窗口"); render(); };
    document.getElementById("rescanOverviewBtn").onclick = () => showToast("已重新扫描本地 13 个 AI 工具目录");
  }

  function renderSessions(root) {
    const q = state.search.trim().toLowerCase();
    const filtered = SESSIONS.filter((s) => {
      if (state.toolFilter !== "all" && s.tool !== state.toolFilter) return false;
      if (!q) return true;
      return s.title.toLowerCase().includes(q) || s.project.toLowerCase().includes(q) || s.turns.some((t) => t.text.toLowerCase().includes(q));
    });
    const active = filtered.find((s) => s.id === state.selectedSessionId) || filtered[0];

    root.innerHTML = `
      <div class="sessions-page">
        <div class="page-header" style="margin-bottom:12px">
          <div>
            <h1 class="page-title">本地会话预览</h1>
            <p class="page-sub">匹配 ${filtered.length} 条脱敏会话 · 支持 Markdown 渲染与代码块复制</p>
          </div>
          <button class="prism-btn secondary sm" id="sessScanBtn">${ICONS.refresh}<span>立即刷新</span></button>
        </div>

        <div class="sessions-toolbar">
          <div class="search-box">
            ${ICONS.search}
            <input class="search-input" id="sessSearch" placeholder="搜索标题、项目或对话正文…" value="${escapeHtml(state.search)}">
          </div>
          <div class="studio-segmented compact">
            ${[[0, "全部"], [1, "今日"], [7, "7 天"], [30, "30 天"]].map(([d, lbl]) =>
              `<button class="seg-btn ${state.daysFilter === d ? "active" : ""}" data-days="${d}">${lbl}</button>`
            ).join("")}
          </div>
        </div>

        <div class="tool-strip">
          ${["all", "antigravity", "codex", "claude", "t3code", "alma", "cursor", "gemini", "aider"].map((t) =>
            `<button class="chip-btn ${state.toolFilter === t ? "active" : ""}" data-tool="${t}">${t === "all" ? "全部工具" : t}</button>`
          ).join("")}
        </div>

        <div class="sessions-split">
          <div class="session-list">
            ${filtered.map((s) => `
              <button class="session-item ${active && active.id === s.id ? "active" : ""}" data-sid="${s.id}">
                <div class="session-item-title">${escapeHtml(s.title)}</div>
                <div class="session-item-meta">
                  <span class="pill info xs">${s.via ? `${s.via} → ${s.tool}` : s.tool}</span>
                  <span>${escapeHtml(s.project)}</span>
                  <span class="mono" style="margin-left:auto">${s.updated}</span>
                </div>
              </button>
            `).join("") || `<div style="padding:24px;text-align:center;color:var(--text-tertiary)">没有匹配的会话</div>`}
          </div>
          <div class="session-detail">
            ${active ? `
              <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px">
                <div style="min-width:0">
                  <div style="font-size:15.5px;font-weight:600;line-height:1.3">${escapeHtml(active.title)}</div>
                  <div style="font-size:10.5px;color:var(--text-secondary);margin-top:4px" class="mono">${escapeHtml(active.path)} · ${active.branch}</div>
                </div>
                <div class="studio-segmented compact" style="flex-shrink:0">
                  <button class="seg-btn ${state.renderMarkdown ? "active" : ""}" data-md-mode="1">Markdown</button>
                  <button class="seg-btn ${!state.renderMarkdown ? "active" : ""}" data-md-mode="0">原文</button>
                </div>
              </div>
              <div style="display:flex;gap:6px;margin-top:10px;padding-bottom:12px;border-bottom:1px solid var(--border-subtle)">
                <button class="prism-btn primary sm" id="copyMdBtn">${ICONS.copy}<span>复制 Markdown</span></button>
                <button class="prism-btn secondary sm" id="copyHandoffBtn">接力 Prompt</button>
              </div>
              ${active.turns.map((t, idx) => `
                <div class="turn-wrap">
                  <div class="turn-head">
                    <span class="pill neutral xs mono">#${idx + 1}</span>
                    <span class="mono" style="font-size:10px;color:var(--text-tertiary)">09:3${idx}</span>
                  </div>
                  <div class="turn-bubble ${t.role === "User" ? "user" : "assistant"}">
                    <div class="turn-role">${t.role === "User" ? "用户" : "助手"}</div>
                    ${state.renderMarkdown ? renderMarkdown(t.text) : `<pre class="turn-raw">${escapeHtml(t.text)}</pre>`}
                  </div>
                </div>
              `).join("")}
            ` : `<div style="color:var(--text-tertiary);padding-top:40px;text-align:center">选择左侧会话查看内容</div>`}
          </div>
        </div>
      </div>
    `;
    const input = document.getElementById("sessSearch");
    input.oninput = (e) => { state.search = e.target.value; renderSessions(root); const n = document.getElementById("sessSearch"); n.focus(); n.setSelectionRange(n.value.length, n.value.length); };
    root.querySelectorAll("[data-tool]").forEach((b) => { b.onclick = () => { state.toolFilter = b.dataset.tool; renderSessions(root); }; });
    root.querySelectorAll("[data-days]").forEach((b) => { b.onclick = () => { state.daysFilter = +b.dataset.days; renderSessions(root); }; });
    root.querySelectorAll("[data-md-mode]").forEach((b) => { b.onclick = () => { state.renderMarkdown = b.dataset.mdMode === "1"; renderSessions(root); }; });
    root.querySelectorAll("[data-sid]").forEach((b) => { b.onclick = () => { state.selectedSessionId = b.dataset.sid; renderSessions(root); }; });
    root.querySelectorAll("[data-copy-code]").forEach((b) => { b.onclick = () => showToast("已复制代码块"); });
    document.getElementById("sessScanBtn").onclick = () => showToast("会话预览已刷新");
    const mdBtn = document.getElementById("copyMdBtn");
    if (mdBtn) mdBtn.onclick = () => showToast("已复制整理版 Markdown");
    const hfBtn = document.getElementById("copyHandoffBtn");
    if (hfBtn) hfBtn.onclick = () => showToast("已复制跨机接力 Prompt");
  }

  function renderMasters(root) {
    root.innerHTML = `
      <div class="page-header">
        <div>
          <h1 class="page-title">已授权主机</h1>
          <p class="page-sub">只有下方列表中的 Mac 主控端可通过 Ed25519 签名读取本机会话</p>
        </div>
        ${state.masters.length ? `<button class="prism-btn destructive sm" id="revokeAllBtn">吊销全部</button>` : ""}
      </div>
      <div class="card">
        <div class="card-head">
          <span>授权列表（${state.masters.length} 台）</span>
          <span class="pill safe mono">authorized_masters.json · 0600</span>
        </div>
        ${state.masters.length ? state.masters.map((m) => `
          <div class="s-row">
            <div style="display:flex;align-items:center;gap:12px;min-width:0">
              <div class="icon-badge-md">${ICONS.shield}</div>
              <div style="min-width:0">
                <div style="display:flex;align-items:center;gap:8px">
                  <span class="s-title" style="font-weight:600">${escapeHtml(m.name)}</span>
                  <span class="pill safe xs mono">Ed25519</span>
                </div>
                <div class="s-sub mono">${groupFP(m.fp)}  ·  ${m.paired}</div>
              </div>
            </div>
            <div style="display:flex;gap:6px;flex-shrink:0">
              <button class="prism-btn quiet sm" data-copy-fp="${m.fp}">${ICONS.copy}<span>复制指纹</span></button>
              <button class="prism-btn secondary sm" data-revoke="${m.id}">吊销权限</button>
            </div>
          </div>
        `).join("") : `
          <div class="empty-center">
            <div class="icon-badge-lg">${ICONS.shield}</div>
            <div style="font-size:14px;font-weight:600;margin:12px 0 4px">暂无已授权主机</div>
            <div style="font-size:12px;color:var(--text-secondary);margin-bottom:14px">在 Mac 端开启「服务发现」并完成一次配对码验证后，主控端会显示在此处</div>
            <button class="prism-btn primary md" id="emptyPairBtn">${ICONS.key}<span>前往生成配对码</span></button>
          </div>
        `}
      </div>
    `;
    const all = document.getElementById("revokeAllBtn");
    if (all) all.onclick = () => { state.masters = []; showToast("已吊销全部授权主机"); render(); };
    const ep = document.getElementById("emptyPairBtn");
    if (ep) ep.onclick = () => { state.page = "overview"; state.pairActive = true; state.pairRemaining = state.pairTTL; render(); };
    root.querySelectorAll("[data-copy-fp]").forEach((b) => { b.onclick = () => showToast("已复制公钥指纹"); });
    root.querySelectorAll("[data-revoke]").forEach((b) => {
      b.onclick = () => {
        state.masters = state.masters.filter((m) => m.id !== b.dataset.revoke);
        showToast("已吊销该主机授权");
        render();
      };
    });
  }

  function switchHTML(key, val) {
    return `<button type="button" class="switch ${val ? "on" : ""}" data-switch="${key}" aria-pressed="${val}"></button>`;
  }

  function renderSettings(root) {
    root.innerHTML = `
      <div class="page-header">
        <div>
          <h1 class="page-title">常规设置</h1>
          <p class="page-sub">所有配置自动保存到 config.json（0600 权限），无需使用命令行</p>
        </div>
        <button class="prism-btn secondary sm" id="openDataDirBtn">${ICONS.folder}<span>打开数据目录</span></button>
      </div>

      <div class="card">
        <div class="card-head"><span>通用与托盘行为</span><span class="card-head-meta">config.json · 0600</span></div>
        <div class="s-row">
          <div><div class="s-title">节点显示名称</div><div class="s-sub">在 Mac 端 PrismKit 侧栏与服务发现列表中展示</div></div>
          <input class="s-input" id="nodeNameInput" value="${escapeHtml(state.nodeName)}">
        </div>
        <div class="s-row">
          <div><div class="s-title">开机自启动</div><div class="s-sub">Windows 计划任务 / Linux systemd --user（带 --minimized）</div></div>
          ${switchHTML("autoStart", state.autoStart)}
        </div>
        <div class="s-row">
          <div><div class="s-title">启动时自动开启同步服务</div><div class="s-sub">打开客户端即监听节点端口与局域网发现信标</div></div>
          ${switchHTML("autoServe", state.autoServe)}
        </div>
        <div class="s-row">
          <div><div class="s-title">关闭窗口时最小化到系统托盘</div><div class="s-sub">后台保持只读同步服务运行</div></div>
          ${switchHTML("minimizeToTray", state.minimizeToTray)}
        </div>
        <div class="s-row">
          <div><div class="s-title">外观主题</div><div class="s-sub">Warm Graphite 浅色 / 深色</div></div>
          <div class="studio-segmented compact">
            <button class="seg-btn ${state.theme === "light" ? "active" : ""}" data-app-theme="light">浅色</button>
            <button class="seg-btn ${state.theme === "dark" ? "active" : ""}" data-app-theme="dark">深色</button>
          </div>
        </div>
      </div>

      <div class="card">
        <div class="card-head"><span>网络与配对安全</span><span class="card-head-meta">UDP :37226 信标</span></div>
        <div class="s-row">
          <div><div class="s-title">监听端口</div><div class="s-sub">默认 37225（修改后自动重启服务）</div></div>
          <input class="s-input port" id="portInput" value="${state.port}">
        </div>
        <div class="s-row">
          <div><div class="s-title">允许局域网 (RFC1918) 访问</div><div class="s-sub">默认仅放行本机回环与 Tailscale（100.64.0.0/10）</div></div>
          ${switchHTML("allowLAN", state.allowLAN)}
        </div>
        <div class="s-row">
          <div><div class="s-title">配对链接地址覆盖（可选）</div><div class="s-sub">留空自动检测 Tailscale IP</div></div>
          <input class="s-input" id="hostOverrideInput" placeholder="100.x.y.z" value="${escapeHtml(state.hostOverride)}">
        </div>
        <div class="s-row">
          <div><div class="s-title">配对码有效期</div><div class="s-sub">单次有效，连续错 5 次自动作废</div></div>
          <div class="studio-segmented compact">
            ${[[180, "3 分钟"], [300, "5 分钟"], [600, "10 分钟"]].map(([sec, lbl]) =>
              `<button class="seg-btn ${state.pairTTL === sec ? "active" : ""}" data-ttl="${sec}">${lbl}</button>`
            ).join("")}
          </div>
        </div>
      </div>

      <div class="card">
        <div class="card-head"><span>采集与隐私脱敏</span><button class="prism-btn quiet sm" id="rebuildCacheBtn">${ICONS.refresh}<span>清空缓存并重建</span></button></div>
        <div class="s-row">
          <div><div class="s-title">编排器会话自动去重</div><div class="s-sub">自动合并 T3 Code / Alma 与底层 Codex / Claude</div></div>
          ${switchHTML("dedup", state.dedup)}
        </div>
        <div class="s-row">
          <div><div class="s-title">自动脱敏 API Key 与私钥</div><div class="s-sub">同步前遮蔽 sk-、ghp_、AIza、Bearer Token 与 PEM 私钥</div></div>
          ${switchHTML("redact", state.redact)}
        </div>
        <div class="check-grid">
          ${TOOL_LIST.map(([id, name, cnt]) => {
            const on = state.enabledTools.has(id);
            return `<div class="check-tile ${on ? "checked" : ""}" data-tool-tile="${id}">
              <span class="check-box">${on ? ICONS.check : ""}</span>
              <span class="check-name">${name}</span>
              ${cnt > 0 ? `<span class="check-count">${cnt}</span>` : ""}
            </div>`;
          }).join("")}
        </div>
        <div class="s-row" style="flex-direction:column;align-items:stretch;gap:8px">
          <div style="display:flex;justify-content:space-between;align-items:center">
            <div class="s-title">自定义日志目录（Aider 等）</div>
            <div style="display:flex;gap:6px">
              <input class="s-input" id="newCustomDir" placeholder="D:\\Repo">
              <button class="prism-btn secondary sm" id="addCustomDirBtn">添加</button>
            </div>
          </div>
          <div class="tag-list">
            ${state.customDirs.map((d, i) => `<div class="tag-row"><span>${escapeHtml(d)}</span><button class="prism-btn quiet sm" data-rm-custom="${i}">移除</button></div>`).join("")}
          </div>
        </div>
        <div class="s-row" style="flex-direction:column;align-items:stretch;gap:8px">
          <div style="display:flex;justify-content:space-between;align-items:center">
            <div class="s-title">排除路径前缀</div>
            <div style="display:flex;gap:6px">
              <input class="s-input" id="newExclDir" placeholder="D:\\Private">
              <button class="prism-btn secondary sm" id="addExclDirBtn">添加</button>
            </div>
          </div>
          <div class="tag-list">
            ${state.excludedPaths.map((d, i) => `<div class="tag-row"><span>${escapeHtml(d)}</span><button class="prism-btn quiet sm" data-rm-excl="${i}">移除</button></div>`).join("")}
          </div>
        </div>
      </div>
    `;

    document.getElementById("openDataDirBtn").onclick = () => showToast("已打开 %APPDATA%\\PrismNode");
    document.getElementById("rebuildCacheBtn").onclick = () => showToast("已清空缓存并重新扫描");
    document.getElementById("nodeNameInput").onchange = (e) => { state.nodeName = e.target.value.trim() || "WORKSTATION-PC"; syncChrome(); showToast("已保存节点名称"); };
    document.getElementById("portInput").onchange = (e) => { const n = parseInt(e.target.value, 10); if (n >= 1024 && n <= 65535) { state.port = n; syncChrome(); showToast(`端口已更新为 ${n}`); } };
    document.getElementById("hostOverrideInput").onchange = (e) => { state.hostOverride = e.target.value.trim(); showToast("已保存地址覆盖"); };

    root.querySelectorAll("[data-switch]").forEach((btn) => {
      btn.onclick = () => {
        const k = btn.dataset.switch;
        state[k] = !state[k];
        showToast("设置已保存");
        render();
      };
    });
    root.querySelectorAll("[data-app-theme]").forEach((btn) => {
      btn.onclick = () => {
        state.theme = btn.dataset.appTheme;
        document.documentElement.dataset.theme = state.theme;
        document.querySelectorAll("[data-theme-set]").forEach((t) => t.classList.toggle("active", t.dataset.themeSet === state.theme));
        render();
      };
    });
    root.querySelectorAll("[data-ttl]").forEach((btn) => {
      btn.onclick = () => { state.pairTTL = parseInt(btn.dataset.ttl, 10); showToast("已更新配对有效期"); render(); };
    });
    root.querySelectorAll("[data-tool-tile]").forEach((tile) => {
      tile.onclick = () => {
        const id = tile.dataset.toolTile;
        if (state.enabledTools.has(id)) state.enabledTools.delete(id); else state.enabledTools.add(id);
        renderSettings(root);
        showToast("已更新采集工具列表");
      };
    });
    document.getElementById("addCustomDirBtn").onclick = () => {
      const v = document.getElementById("newCustomDir").value.trim();
      if (v) { state.customDirs.push(v); render(); }
    };
    root.querySelectorAll("[data-rm-custom]").forEach((b) => { b.onclick = () => { state.customDirs.splice(+b.dataset.rmCustom, 1); render(); }; });
    document.getElementById("addExclDirBtn").onclick = () => {
      const v = document.getElementById("newExclDir").value.trim();
      if (v) { state.excludedPaths.push(v); render(); }
    };
    root.querySelectorAll("[data-rm-excl]").forEach((b) => { b.onclick = () => { state.excludedPaths.splice(+b.dataset.rmExcl, 1); render(); }; });
  }

  function render() {
    syncChrome();
    const root = document.getElementById("pageCanvas");
    if (state.page === "overview") renderOverview(root);
    else if (state.page === "sessions") renderSessions(root);
    else if (state.page === "masters") renderMasters(root);
    else renderSettings(root);
  }

  document.querySelectorAll(".nav-row").forEach((b) => {
    b.onclick = () => { state.page = b.dataset.page; render(); };
  });
  document.getElementById("podToggleServerBtn").onclick = () => {
    state.serverRunning = !state.serverRunning;
    showToast(state.serverRunning ? "节点服务已启动" : "节点服务已停止");
    render();
  };
  document.getElementById("podScanBtn").onclick = () => showToast("已完成本地会话增量扫描");

  document.querySelectorAll("[data-os-set]").forEach((b) => {
    b.onclick = () => {
      document.documentElement.dataset.os = b.dataset.osSet;
      document.querySelectorAll("[data-os-set]").forEach((x) => x.classList.toggle("active", x === b));
    };
  });
  document.querySelectorAll("[data-theme-set]").forEach((b) => {
    b.onclick = () => {
      state.theme = b.dataset.themeSet;
      document.documentElement.dataset.theme = state.theme;
      document.querySelectorAll("[data-theme-set]").forEach((x) => x.classList.toggle("active", x === b));
      if (state.page === "settings") render();
    };
  });

  const trayBtn = document.getElementById("toggleTrayBtn");
  const trayPopup = document.getElementById("trayPreview");
  trayBtn.onclick = () => {
    const open = trayPopup.classList.toggle("open");
    trayBtn.setAttribute("aria-expanded", String(open));
  };
  trayPopup.querySelectorAll("[data-tray]").forEach((b) => {
    b.onclick = () => {
      const act = b.dataset.tray;
      if (act === "show") { state.page = "overview"; render(); showToast("已唤起主窗口"); }
      else if (act === "pair") { state.pairCode = String(Math.floor(100000 + Math.random() * 900000)); state.pairRemaining = state.pairTTL; state.pairActive = true; state.page = "overview"; render(); showToast("已生成配对码并复制 URI"); }
      else if (act === "toggle") { state.serverRunning = !state.serverRunning; render(); showToast(state.serverRunning ? "服务已启动" : "服务已停止"); }
      else if (act === "scan") showToast("正在后台扫描本地会话…");
      else if (act === "quit") showToast("演示模式：正式版将退出托盘并停止服务");
    };
  });
  document.querySelectorAll("[data-win-action]").forEach((b) => {
    b.onclick = () => {
      if (b.dataset.winAction === "close") {
        trayPopup.classList.add("open");
        showToast("已最小化到系统托盘，服务继续运行");
      }
    };
  });

  setInterval(() => {
    if (state.pairActive && state.pairRemaining > 0) {
      state.pairRemaining--;
      const el = document.getElementById("pairCountdown");
      if (el) el.textContent = formatMMSS(state.pairRemaining);
      const bar = document.getElementById("pairProgress");
      if (bar) bar.style.width = `${Math.max(0, (state.pairRemaining / state.pairTTL) * 100)}%`;
      if (state.pairRemaining === 0) { state.pairActive = false; if (state.page === "overview") render(); }
    }
  }, 1000);

  render();
})();
