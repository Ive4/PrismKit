// PrismKit AI Hub prototype · shell, state, router, overlays
(() => {
  const D = window.PK_DATA;
  const I = window.ICON;
  const $ = (s, r = document) => r.querySelector(s);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  const S = {
    sim: 'ok',
    page: 'home',
    sessions: { q: '', time: 'all', device: 'all', tool: 'all', project: 'all', status: 'all', selected: 's1', view: 'chat', openTools: new Set(), showAllFiles: false },
    inbox: { filter: 'pending', selected: 'ib1', draft: null },
    kb: { mode: 'browse', layer: 'wiki', folder: null, smart: null, q: '', selected: 'n2', openLint: new Set(['broken']) },
    distill: { mode: 'daily', phase: 'idle', logIdx: 0, runner: 'claude', openFile: '20-Memory/decisions.md', push: false, timer: null, elapsed: 0 },
    context: { project: 'PrismKit' },
    devices: { scanning: false },
    settings: { section: 'general' },
    syncing: false,
    statusOpen: false
  };

  const App = (window.App = { D, S, I, esc, $, pages: {}, actions: {}, inputs: {} });

  // ---------- helpers ----------
  App.tool = (id) => D.tools.find((t) => t.id === id) || { id, name: id, mark: '··' };
  App.tmark = (id, cls = '') => `<span class="tmark ${cls}" title="${esc(App.tool(id).name)}">${esc(App.tool(id).mark)}</span>`;
  App.dev = (id) => D.devices.find((d) => d.id === id);
  App.osIcon = (os) => ({ macos: 'laptop', windows: 'desktop', linux: 'server' }[os] || 'laptop');
  App.isOnline = (d) => d.self || !(S.sim === 'partial' && d.id === 'vps');
  App.gatewayOn = () => S.sim !== 'stopped';
  App.vaultReady = () => S.sim !== 'novault';
  App.pendingInbox = () => D.inbox.filter((i) => i.status === 'pending').length;
  App.dayLabel = (d) => ['今天', '昨天', '周日 12-27', '周六 12-26'][d] || '更早';
  App.badge = (text, kind = 'neutral', extra = '') => `<span class="badge ${kind} ${extra}">${text}</span>`;
  App.kbd = (k) => `<span class="kbd">${k}</span>`;
  App.sw = (on, act, extra = '') => `<button type="button" class="switch ${on ? 'on' : ''}" role="switch" aria-checked="${on}" data-act="${act}" ${extra}><span></span></button>`;
  App.empty = (icon, title, sub, actions = '') => `<div class="empty">${I(icon, 26)}<div class="empty-title">${title}</div>${sub ? `<div class="empty-sub">${sub}</div>` : ''}${actions ? `<div class="empty-actions">${actions}</div>` : ''}</div>`;

  function inline(s) {
    return esc(s)
      .replace(/`([^`]+)`/g, '<code>$1</code>')
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/\[\[([^\]]+)\]\]/g, '<a class="wikilink">$1</a>')
      .replace(/^\[ \] /, '<span class="task"></span>');
  }
  App.md = (src) => {
    const lines = String(src || '').split('\n');
    let out = '', para = [], list = null, i = 0;
    const fp = () => { if (para.length) { out += `<p>${inline(para.join(' '))}</p>`; para = []; } };
    const fl = () => { if (list) { out += `<ul>${list.map((x) => `<li>${inline(x)}</li>`).join('')}</ul>`; list = null; } };
    while (i < lines.length) {
      const l = lines[i];
      if (l.startsWith('```')) {
        fp(); fl();
        const lang = l.slice(3).trim() || 'text';
        const buf = []; i++;
        while (i < lines.length && !lines[i].startsWith('```')) { buf.push(lines[i]); i++; }
        i++;
        out += `<div class="code"><div class="code-head"><span>${esc(lang)}</span><button type="button" class="code-copy" data-act="toast" data-msg="已复制代码块">${I('copy', 12)}复制</button></div><pre>${esc(buf.join('\n'))}</pre></div>`;
        continue;
      }
      const h = l.match(/^(#{1,4})\s+(.*)/);
      if (h) { fp(); fl(); const n = Math.min(h[1].length + 2, 5); out += `<h${n}>${inline(h[2])}</h${n}>`; i++; continue; }
      const li = l.match(/^\s*[-*]\s+(.*)/);
      if (li) { fp(); (list ||= []).push(li[1]); i++; continue; }
      const q = l.match(/^>\s?(.*)/);
      if (q) { fp(); fl(); out += `<blockquote>${inline(q[1])}</blockquote>`; i++; continue; }
      if (!l.trim()) { fp(); fl(); i++; continue; }
      fl(); para.push(l); i++;
    }
    fp(); fl();
    return out;
  };

  // ---------- status ----------
  App.status = () => {
    const remotes = D.devices.filter((d) => !d.self && d.enabled);
    const online = remotes.filter(App.isOnline).length;
    if (!App.gatewayOn()) return { lvl: 'off', title: '检索网关未开启', sub: 'CLI 将回退为直接读库', online, total: remotes.length };
    if (online < remotes.length) return { lvl: 'warn', title: `${remotes.length - online} 台设备离线`, sub: '离线设备使用本地缓存', online, total: remotes.length };
    return { lvl: 'ok', title: '网关运行中', sub: `${online + 1}/${remotes.length + 1} 在线 · ${S.syncing ? '同步中…' : '2 分钟前'}`, online, total: remotes.length };
  };

  // ---------- sidebar ----------
  const NAV = [
    { items: [{ id: 'home', label: '概览', icon: 'grid', key: '1' }] },
    { label: '会话', items: [{ id: 'sessions', label: '全部会话', icon: 'chat', key: '2' }] },
    { label: '记忆', items: [
      { id: 'inbox', label: '收件箱', icon: 'inbox', key: '3' },
      { id: 'knowledge', label: '知识库', icon: 'book', key: '4' },
      { id: 'distill', label: '整理', icon: 'sparkles', key: '5' },
      { id: 'context', label: '上下文', icon: 'layers', key: '6' }
    ] },
    { label: '连接', items: [
      { id: 'devices', label: '设备', icon: 'devices' },
      { id: 'integrations', label: '接入', icon: 'plug' }
    ] }
  ];

  function navTrail(id) {
    if (id === 'sessions') return `<span class="nav-num">${D.sessions.length > 0 ? 194 : 0}</span>`;
    if (id === 'inbox' && App.vaultReady()) { const n = App.pendingInbox(); return n ? `<span class="nav-count">${n}</span>` : ''; }
    if (id === 'knowledge' && App.vaultReady()) return `<span class="nav-dot check" title="体检有 9 条提醒"></span>`;
    if (id === 'distill' && App.vaultReady()) {
      if (S.distill.phase === 'running') return `<span class="spin sm"></span>`;
      if (S.distill.phase === 'review') return `<span class="nav-count info">待提交</span>`;
      if (S.distill.phase !== 'committed') return `<span class="nav-num">${D.distill.undistilled}</span>`;
    }
    if (id === 'devices') { const off = D.devices.filter((d) => !App.isOnline(d)).length; return off ? `<span class="nav-dot check" title="${off} 台离线"></span>` : ''; }
    if (id === 'integrations' && !App.gatewayOn()) return `<span class="nav-dot off" title="网关未开启"></span>`;
    return '';
  }

  App.renderSide = () => {
    const st = App.status();
    $('#side').innerHTML = `
      <div class="tl" aria-hidden="true"><span></span><span></span><span></span></div>
      <div class="brand">
        <div class="brand-mark" aria-hidden="true"><svg viewBox="0 0 1024 1024" width="32" height="32"><defs><clipPath id="hub-brand-hex-ring"><path clip-rule="evenodd" d="M 470.4 236 Q 512 212 553.6 236 L 730.2 338 Q 771.8 362 771.8 410 L 771.8 614 Q 771.8 662 730.2 686 L 553.6 788 Q 512 812 470.4 788 L 293.8 686 Q 252.2 662 252.2 614 L 252.2 410 Q 252.2 362 293.8 338 Z M 512 396 L 411.5 570 L 612.5 570 Z"/></clipPath><linearGradient id="hub-brand-session" x1="252" y1="260" x2="540" y2="520" gradientUnits="userSpaceOnUse"><stop stop-color="#00F2F5"/><stop offset=".36" stop-color="#00C4FF"/><stop offset="1" stop-color="#0064FF"/></linearGradient><linearGradient id="hub-brand-device" x1="650" y1="240" x2="720" y2="740" gradientUnits="userSpaceOnUse"><stop stop-color="#1864FF"/><stop offset=".48" stop-color="#2121F2"/><stop offset="1" stop-color="#1408B8"/></linearGradient><linearGradient id="hub-brand-memory" x1="740" y1="620" x2="290" y2="710" gradientUnits="userSpaceOnUse"><stop stop-color="#8B2CFF"/><stop offset=".52" stop-color="#5A0EE0"/><stop offset="1" stop-color="#25068C"/></linearGradient><linearGradient id="hub-brand-core" x1="512" y1="466" x2="512" y2="536" gradientUnits="userSpaceOnUse"><stop stop-color="#00C4FF"/><stop offset="1" stop-color="#5A0EE0"/></linearGradient><linearGradient id="hub-brand-porcelain" x1=".45" y1="0" x2=".55" y2="1"><stop stop-color="#FFFFFF"/><stop offset=".44" stop-color="#F8FAFF"/><stop offset="1" stop-color="#E5E9F6"/></linearGradient><linearGradient id="hub-brand-rim" x1=".4" y1="0" x2=".6" y2="1"><stop stop-color="#DEE5F3"/><stop offset=".31" stop-color="#F1F4FF"/><stop offset=".84" stop-color="#D4D9E7"/><stop offset="1" stop-color="#B6BDD3"/></linearGradient></defs><rect x="64" y="64" width="896" height="896" rx="213.333" fill="url(#hub-brand-rim)"/><rect x="72.5333" y="72.5333" width="878.933" height="878.933" rx="204.8" fill="url(#hub-brand-porcelain)"/><g transform="translate(-51.2 -51.2) scale(1.1)"><g clip-path="url(#hub-brand-hex-ring)"><rect width="1024" height="1024" fill="url(#hub-brand-device)"/><path fill="url(#hub-brand-memory)" d="M 512 512 L 612.5 570 L 813.5 918 L 100 918 L 100 530 L 430 530 Z"/><path fill="url(#hub-brand-session)" d="M 512 396 L 713 48 L 100 48 L 100 570 L 411.5 570 L 512 512 Z"/></g><path fill="url(#hub-brand-core)" d="M 506.5 475.53 Q 512 466 517.5 475.53 L 546.34 525.47 Q 551.84 535 540.84 535 L 483.16 535 Q 472.16 535 477.66 525.47 Z"/></g></svg></div>
        <div><div class="brand-title">AI 中枢</div><div class="brand-sub">会话 · 记忆 · 设备</div></div>
      </div>
      <button type="button" class="side-search" data-act="palette">${I('search', 13)}<span>搜索或执行命令</span>${App.kbd('⌘K')}</button>
      <nav class="nav">
        ${NAV.map((g) => `
          <div class="nav-group">
            ${g.label ? `<div class="nav-label">${g.label}</div>` : ''}
            ${g.items.map((it) => `
              <button type="button" class="nav-item ${S.page === it.id ? 'on' : ''}" data-go="${it.id}" title="${it.label}${it.key ? ` (⌘${it.key})` : ''}">
                ${I(it.icon, 16)}<span class="nav-text">${it.label}</span>${navTrail(it.id)}
              </button>`).join('')}
          </div>`).join('')}
      </nav>
      <div class="side-foot">
        <button type="button" class="status-btn ${st.lvl}" data-act="status-toggle" aria-expanded="${S.statusOpen}">
          <span class="sdot ${st.lvl}"></span>
          <span class="status-text"><span class="status-title">${st.title}</span><span class="status-sub">${st.sub}</span></span>
        </button>
        <button type="button" class="ibtn ${S.syncing ? 'spinning' : ''}" data-act="sync" title="立即同步 (⌘R)" aria-label="立即同步">${I('sync', 16)}</button>
        <button type="button" class="ibtn ${S.page === 'settings' ? 'on' : ''}" data-go="settings" title="设置 (⌘,)" aria-label="设置">${I('gear', 16)}</button>
      </div>`;
  };

  // ---------- router ----------
  App.render = () => {
    App.renderSide();
    const p = App.pages[S.page];
    $('#main').innerHTML = p ? p.render() : '';
    p && p.after && p.after();
    renderStatusPop();
  };
  App.go = (page) => {
    if (!App.pages[page]) return;
    S.page = page;
    S.statusOpen = false;
    closeMenu();
    App.render();
    $('#main').scrollTop = 0;
  };
  App.rerenderPart = (id, html) => { const el = document.getElementById(id); if (el) el.innerHTML = html; };

  App.openSession = (id) => { S.sessions.selected = id; S.sessions.openTools = new Set(); App.go('sessions'); const el = document.querySelector(`[data-session="${id}"]`); el && el.scrollIntoView({ block: 'nearest' }); };
  App.openNote = (id) => { const n = D.notes.find((x) => x.id === id); if (!n) return; S.kb.mode = 'browse'; S.kb.selected = id; S.kb.layer = n.layer; S.kb.folder = null; S.kb.smart = null; S.kb.q = ''; App.go('knowledge'); };
  App.openInbox = (id) => { const it = D.inbox.find((x) => x.id === id); if (!it) return; S.inbox.selected = id; S.inbox.filter = it.status; S.inbox.draft = null; App.go('inbox'); };

  // ---------- toast ----------
  App.toast = (msg, kind = 'ok') => {
    const wrap = $('#toastWrap');
    const el = document.createElement('div');
    el.className = `toast ${kind}`;
    el.innerHTML = `${I(kind === 'err' ? 'xCircle' : kind === 'info' ? 'info' : 'checkCircle', 15)}<span>${esc(msg)}</span>`;
    wrap.appendChild(el);
    requestAnimationFrame(() => el.classList.add('in'));
    setTimeout(() => { el.classList.remove('in'); setTimeout(() => el.remove(), 220); }, 2400);
  };

  // ---------- menu popover ----------
  let menuItems = null;
  function closeMenu() { const m = $('#menuPop'); m && m.remove(); menuItems = null; }
  App.closeMenu = closeMenu;
  App.openMenu = (anchor, items, align = 'left') => {
    closeMenu();
    menuItems = items;
    const win = $('#win').getBoundingClientRect();
    const r = anchor.getBoundingClientRect();
    const el = document.createElement('div');
    el.id = 'menuPop';
    el.className = 'menu-pop';
    el.innerHTML = items.map((it, idx) => it.sep ? '<div class="menu-sep"></div>' : it.head ? `<div class="menu-head">${esc(it.head)}</div>` : `
      <button type="button" class="menu-item ${it.danger ? 'danger' : ''}" data-menu-idx="${idx}">
        <span class="menu-check">${it.on ? I('check', 13) : it.icon ? I(it.icon, 14) : ''}</span>
        <span class="menu-label">${esc(it.label)}</span>${it.hint ? `<span class="menu-hint">${esc(it.hint)}</span>` : ''}
      </button>`).join('');
    $('#win').appendChild(el);
    const w = el.offsetWidth, h = el.offsetHeight;
    let left = align === 'right' ? r.right - win.left - w : r.left - win.left;
    let top = r.bottom - win.top + 6;
    if (top + h > win.height - 8) top = r.top - win.top - h - 6;
    left = Math.max(8, Math.min(left, win.width - w - 8));
    el.style.left = `${left}px`;
    el.style.top = `${top}px`;
  };

  // ---------- sheet ----------
  App.openSheet = (html, width = 540) => {
    $('#overlayRoot').innerHTML = `<div class="scrim" data-act="sheet-close"></div><div class="sheet" role="dialog" aria-modal="true" style="width:${width}px">${html}</div>`;
    const f = $('#overlayRoot .sheet [autofocus]');
    f && setTimeout(() => f.focus(), 30);
  };
  App.closeSheet = () => { $('#overlayRoot').innerHTML = ''; };

  // ---------- status popover ----------
  function renderStatusPop() {
    const old = $('#statusPop');
    old && old.remove();
    if (!S.statusOpen) return;
    const st = App.status();
    const el = document.createElement('div');
    el.id = 'statusPop';
    el.className = 'status-pop';
    el.innerHTML = `
      <div class="sp-head"><span class="sdot ${st.lvl}"></span><span>${st.title}</span></div>
      <div class="kv">
        <span>检索网关</span><span class="mono">${App.gatewayOn() ? '127.0.0.1:11436' : '未开启'}</span>
        <span>本机角色</span><span>多主（服务 + 拉取）</span>
        <span>设备</span><span>${st.online + 1} / ${st.total + 1} 在线</span>
        <span>会话索引</span><span class="mono">本机 139 · 远端 55</span>
        <span>上次同步</span><span>${S.syncing ? '同步中…' : '2 分钟前'}</span>
      </div>
      <div class="sp-foot">
        ${App.gatewayOn() ? '' : '<button type="button" class="btn primary sm" data-act="gateway-start">启动网关</button>'}
        <button type="button" class="btn quiet sm" data-go="devices">设备</button>
        <button type="button" class="btn quiet sm" data-go="integrations">接入</button>
      </div>`;
    $('#win').appendChild(el);
  }

  // ---------- global actions ----------
  App.syncNow = () => {
    if (S.syncing) return;
    S.syncing = true; App.renderSide(); renderStatusPop();
    setTimeout(() => {
      S.syncing = false; App.renderSide(); renderStatusPop();
      const st = App.status();
      App.toast(st.lvl === 'warn' ? `已同步 ${st.online + 1} 台设备 · vps-tokyo 不可达` : '已同步 3 台设备 · 新增 2 条会话', st.lvl === 'warn' ? 'info' : 'ok');
    }, 1300);
  };

  App.startDistill = () => {
    if (!App.vaultReady()) { App.toast('请先连接 LLM Wiki Vault', 'info'); return; }
    const d = S.distill;
    clearInterval(d.timer);
    d.phase = 'running'; d.logIdx = 0; d.elapsed = 0;
    d.timer = setInterval(() => {
      d.logIdx++; d.elapsed += 13;
      if (d.logIdx >= D.distill.log.length) { clearInterval(d.timer); d.timer = null; d.phase = 'review'; App.toast('整理完成 · 5/5 红线通过，等待你审阅提交'); }
      if (S.page === 'distill' || S.page === 'home') App.render(); else App.renderSide();
    }, 520);
    App.render();
  };
  App.stopDistill = () => { clearInterval(S.distill.timer); S.distill.timer = null; S.distill.phase = 'idle'; App.toast('已停止外部 Agent，Vault 未提交改动已保留', 'info'); App.render(); };

  Object.assign(App.actions, {
    toast: (el) => App.toast(el.dataset.msg || '已完成'),
    copy: (el) => App.toast(el.dataset.msg || '已复制'),
    sync: () => App.syncNow(),
    palette: () => App.openPalette(),
    'status-toggle': () => { S.statusOpen = !S.statusOpen; App.renderSide(); renderStatusPop(); },
    'sheet-close': () => App.closeSheet(),
    'gateway-start': () => { setSim('ok'); App.toast('检索网关已启动 · 127.0.0.1:11436'); },
    'distill-run': () => { if (S.page !== 'distill') S.page = 'distill'; App.startDistill(); },
    'distill-stop': () => App.stopDistill()
  });

  // ---------- command palette ----------
  const P = { q: '', idx: 0, items: [] };
  function paletteItems(q) {
    const k = q.trim().toLowerCase();
    const m = (s) => !k || s.toLowerCase().includes(k);
    const cmds = [
      { g: '命令', icon: 'sparkles', label: '运行今日整理', hint: '整理', run: () => { S.page = 'distill'; App.startDistill(); } },
      { g: '命令', icon: 'sync', label: '立即同步全部设备', hint: '⌘R', run: App.syncNow },
      { g: '命令', icon: 'plus', label: '新建记忆条目', hint: '收件箱', run: () => { App.go('inbox'); App.actions['inbox-new'](); } },
      { g: '命令', icon: 'devices', label: '配对新设备', hint: '设备', run: () => { App.go('devices'); App.actions['pair-open'](); } },
      { g: '命令', icon: 'layers', label: '复制当前上下文 Markdown', hint: '上下文', run: () => App.toast('已复制上下文 Markdown · 5,720 字符') },
      { g: '命令', icon: 'gear', label: '打开设置', hint: '⌘,', run: () => App.go('settings') }
    ].filter((c) => m(c.label));
    const sess = D.sessions.filter((s) => m(s.title + s.project + s.snippet)).slice(0, k ? 6 : 4)
      .map((s) => ({ g: '会话', icon: 'chat', label: s.title, hint: `${App.tool(s.tool).name} · ${App.dayLabel(s.day)} ${s.time}`, run: () => App.openSession(s.id) }));
    const notes = App.vaultReady() ? D.notes.filter((n) => m(n.title + n.path + n.snippet)).slice(0, k ? 6 : 3)
      .map((n) => ({ g: '知识库', icon: 'doc', label: n.title, hint: n.path, run: () => App.openNote(n.id) })) : [];
    const inbox = App.vaultReady() && k ? D.inbox.filter((i) => m(i.title + i.content)).slice(0, 4)
      .map((i) => ({ g: '收件箱', icon: 'inbox', label: i.title, hint: D.kinds[i.kind], run: () => App.openInbox(i.id) })) : [];
    return k ? [...sess, ...notes, ...inbox, ...cmds] : [...cmds.slice(0, 3), ...sess, ...notes];
  }
  function renderPaletteList() {
    P.items = paletteItems(P.q);
    if (P.idx >= P.items.length) P.idx = Math.max(0, P.items.length - 1);
    let g = null;
    const html = P.items.length ? P.items.map((it, i) => {
      const head = it.g !== g ? `<div class="pal-group">${it.g}</div>` : '';
      g = it.g;
      return `${head}<button type="button" class="pal-item ${i === P.idx ? 'on' : ''}" data-pal="${i}">${I(it.icon, 15)}<span class="pal-label">${esc(it.label)}</span><span class="pal-hint">${esc(it.hint || '')}</span></button>`;
    }).join('') : `<div class="pal-empty">没有匹配「${esc(P.q)}」的会话、词条或命令</div>`;
    App.rerenderPart('palList', html);
    const on = $('#palList .pal-item.on');
    on && on.scrollIntoView({ block: 'nearest' });
  }
  App.openPalette = () => {
    P.q = ''; P.idx = 0;
    $('#overlayRoot').innerHTML = `<div class="scrim light" data-act="sheet-close"></div>
      <div class="palette" role="dialog" aria-label="搜索或执行命令">
        <div class="pal-input">${I('search', 16)}<input id="palInput" placeholder="搜索会话、知识库词条、收件箱，或输入命令…" autocomplete="off" spellcheck="false">${App.kbd('esc')}</div>
        <div class="pal-list" id="palList"></div>
        <div class="pal-foot"><span>${App.kbd('↑')}${App.kbd('↓')} 选择</span><span>${App.kbd('↵')} 打开</span><span class="grow"></span><span>会话与知识库共用一个索引入口</span></div>
      </div>`;
    renderPaletteList();
    const inp = $('#palInput');
    inp.focus();
    inp.addEventListener('input', () => { P.q = inp.value; P.idx = 0; renderPaletteList(); });
    inp.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowDown') { e.preventDefault(); P.idx = Math.min(P.idx + 1, P.items.length - 1); renderPaletteList(); }
      else if (e.key === 'ArrowUp') { e.preventDefault(); P.idx = Math.max(P.idx - 1, 0); renderPaletteList(); }
      else if (e.key === 'Enter') { e.preventDefault(); runPal(P.idx); }
    });
  };
  function runPal(i) { const it = P.items[i]; if (!it) return; App.closeSheet(); it.run(); }

  // ---------- sim + theme ----------
  function setSim(sim) {
    S.sim = sim;
    document.querySelectorAll('#simSeg button').forEach((b) => b.classList.toggle('on', b.dataset.sim === sim));
    if (sim === 'running') { App.render(); App.startDistill(); return; }
    if (S.distill.phase === 'running') { clearInterval(S.distill.timer); S.distill.phase = 'idle'; }
    App.render();
  }
  App.setSim = setSim;

  // ---------- events ----------
  document.addEventListener('click', (e) => {
    const t = e.target;
    const pal = t.closest('[data-pal]');
    if (pal) { runPal(+pal.dataset.pal); return; }
    const mi = t.closest('[data-menu-idx]');
    if (mi) { const it = menuItems && menuItems[+mi.dataset.menuIdx]; closeMenu(); it && it.run && it.run(); return; }
    if (!t.closest('#menuPop') && !t.closest('[data-menu]')) closeMenu();
    if (S.statusOpen && !t.closest('#statusPop') && !t.closest('[data-act="status-toggle"]')) { S.statusOpen = false; renderStatusPop(); App.renderSide(); }

    const sim = t.closest('[data-sim]');
    if (sim) { setSim(sim.dataset.sim); return; }
    const th = t.closest('[data-theme-set]');
    if (th) {
      document.documentElement.dataset.theme = th.dataset.themeSet;
      document.querySelectorAll('#themeSeg button').forEach((b) => b.classList.toggle('on', b === th));
      return;
    }
    const go = t.closest('[data-go]');
    if (go) { App.closeSheet(); App.go(go.dataset.go); return; }
    const act = t.closest('[data-act]');
    if (act && App.actions[act.dataset.act]) { e.preventDefault(); App.actions[act.dataset.act](act, e); }
  });

  document.addEventListener('input', (e) => {
    const el = e.target.closest('[data-input]');
    if (el && App.inputs[el.dataset.input]) App.inputs[el.dataset.input](el.value, el);
  });
  document.addEventListener('change', (e) => {
    const el = e.target.closest('[data-change]');
    if (el && App.actions[el.dataset.change]) App.actions[el.dataset.change](el, e);
  });

  document.addEventListener('keydown', (e) => {
    const mod = e.metaKey || e.ctrlKey;
    const typing = /INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName || '');
    if (e.key === 'Escape') {
      if ($('#menuPop')) closeMenu();
      else if ($('#overlayRoot').innerHTML) App.closeSheet();
      else if (S.statusOpen) { S.statusOpen = false; App.render(); }
      else if ($('#drawer').classList.contains('open')) toggleDrawer(false);
      return;
    }
    if (mod && e.key.toLowerCase() === 'k') { e.preventDefault(); $('#palInput') ? App.closeSheet() : App.openPalette(); return; }
    if (mod && /^[1-6]$/.test(e.key)) { e.preventDefault(); App.go(['home', 'sessions', 'inbox', 'knowledge', 'distill', 'context'][+e.key - 1]); return; }
    if (mod && e.key === ',') { e.preventDefault(); App.go('settings'); return; }
    if (mod && e.key.toLowerCase() === 'r') { e.preventDefault(); App.syncNow(); return; }
    if (mod && e.key.toLowerCase() === 'f') { const f = $('#main [data-search]'); if (f) { e.preventDefault(); f.focus(); f.select(); } return; }
    if (!mod && !typing && !$('#overlayRoot').innerHTML) {
      const p = App.pages[S.page];
      p && p.key && p.key(e);
    }
  });

  function toggleDrawer(open) {
    const d = $('#drawer');
    d.classList.toggle('open', open);
    d.setAttribute('aria-hidden', String(!open));
    $('#notesBtn').setAttribute('aria-expanded', String(open));
    if (open && App.notesHTML) $('#drawerBody').innerHTML = App.notesHTML();
  }

  document.addEventListener('DOMContentLoaded', () => {
    $('#notesBtn').addEventListener('click', () => toggleDrawer(!$('#drawer').classList.contains('open')));
    $('#drawerClose').addEventListener('click', () => toggleDrawer(false));
    const hash = location.hash.replace('#', '');
    const [page, theme, sim] = hash.split('/');
    if (theme === 'dark') { document.documentElement.dataset.theme = 'dark'; document.querySelectorAll('#themeSeg button').forEach((b) => b.classList.toggle('on', b.dataset.themeSet === 'dark')); }
    if (page && App.pages[page]) S.page = page;
    if (sim) setSim(sim); else App.render();
  });
})();
