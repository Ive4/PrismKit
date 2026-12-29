// PrismKit AI Hub prototype · Overview + Sessions
(() => {
  const { D, S, I, esc } = App;

  const banner = (kind, icon, title, sub, actions = '') =>
    `<div class="banner ${kind}">${I(icon, 16)}<div class="banner-text"><div class="banner-title">${title}</div><div class="banner-sub">${sub}</div></div>${actions ? `<div class="banner-actions">${actions}</div>` : ''}</div>`;

  App.banner = banner;
  App.simBanner = (where) => {
    if (S.sim === 'stopped' && ['home', 'integrations', 'sessions'].includes(where))
      return banner('check', 'alert', '本地检索网关未开启', 'Agent 调用 prism-sessions / prism-memory 时会回退为直接读库，跨设备实时查询不可用。', '<button type="button" class="btn secondary sm" data-act="gateway-start">启动网关</button>');
    if (S.sim === 'partial' && ['home', 'devices', 'sessions'].includes(where))
      return banner('check', 'alert', 'vps-tokyo 已离线 3 小时', '来自该设备的 14 条会话显示为本地缓存，恢复连接后自动增量同步。', where === 'devices' ? '' : '<button type="button" class="btn quiet sm" data-go="devices">查看设备</button>');
    if (S.sim === 'novault' && where === 'home')
      return banner('info', 'book', '连接 LLM Wiki Vault 以启用记忆', '会话已可检索；连接 Vault 后才能整理、检索知识库，并向 Agent 提供上下文。', '<button type="button" class="btn primary sm" data-act="vault-connect">连接 Vault</button>');
    return '';
  };

  const sortSessions = (arr) => [...arr].sort((a, b) => a.day - b.day || b.time.localeCompare(a.time));

  const dstate = (s) => {
    if (!App.vaultReady()) return '';
    if (s.distill === 'pending') return '<span class="dstate pending">未整理</span>';
    if (s.distill === 'proposed') return `<span class="dstate proposed">已提炼 ${s.proposed.length}</span>`;
    return '<span class="dstate done">已整理</span>';
  };

  // ======================= OVERVIEW =======================
  function distillCTA() {
    const p = S.distill.phase;
    if (!App.vaultReady()) return '<button type="button" class="btn primary" data-act="vault-connect">' + I('book', 14) + '连接 Vault</button>';
    if (p === 'running') return `<button type="button" class="btn primary" data-go="distill"><span class="spin inv"></span>整理中 · ${S.distill.logIdx}/${D.distill.log.length}</button>`;
    if (p === 'review') return `<button type="button" class="btn primary" data-go="distill">${I('checkCircle', 14)}审阅并提交</button>`;
    if (p === 'committed') return `<button type="button" class="btn secondary" disabled>${I('check', 14)}今日已整理</button>`;
    return `<button type="button" class="btn primary" data-act="distill-run">${I('sparkles', 14)}今日整理</button>`;
  }

  function flow() {
    const st = App.status();
    const vr = App.vaultReady();
    const pend = App.pendingInbox();
    const stages = [
      { label: '采集', icon: 'radar', value: '9', unit: '个工具', sub: `${st.online + 1}/${st.total + 1} 台设备在线`, go: 'settings', on: true },
      { label: '会话', icon: 'chat', value: '194', unit: '条', sub: '今天 +5', go: 'sessions', on: true },
      { label: '收件箱', icon: 'inbox', value: vr ? String(pend) : '—', unit: vr ? '条待处理' : '', sub: vr ? 'Agent 工作时投递' : '未连接 Vault', go: 'inbox', on: vr, attn: vr && pend > 0 },
      { label: '知识库', icon: 'book', value: vr ? '312' : '—', unit: vr ? '个词条' : '', sub: vr ? '体检 2 错误 · 7 提醒' : '未连接 Vault', go: 'knowledge', on: vr },
      { label: '上下文', icon: 'layers', value: vr ? '5.7k' : '—', unit: vr ? '/ 6k 字符' : '', sub: vr ? 'hot.md 38/50 行' : '未连接 Vault', go: 'context', on: vr }
    ];
    const links = ['扫描', 'propose', '整理', 'context'];
    const p = S.distill.phase;
    let foot;
    if (!vr) foot = `<span>${I('info', 14)}</span><span>会话检索已就绪。连接 Vault 后，PrismKit 会在 Markdown 之上维护索引、收件箱与红线校验。</span>`;
    else if (p === 'running') foot = `<span class="spin sm"></span><span>正在整理：${esc(D.distill.log[Math.max(0, S.distill.logIdx - 1)].trim())}</span><span class="grow"></span><div class="meter slim"><i style="width:${Math.round((S.distill.logIdx / D.distill.log.length) * 100)}%"></i></div>`;
    else if (p === 'review') foot = `<span>${I('checkCircle', 14)}</span><span>整理完成：7 个文件待审阅，5/5 红线通过。</span><span class="grow"></span><button type="button" class="link" data-go="distill">去审阅 ›</button>`;
    else if (p === 'committed') foot = `<span>${I('checkCircle', 14)}</span><span>今日整理已提交 b7d21f0，水位线推进到 21:58。</span>`;
    else foot = `<span>${I('clock', 14)}</span><span>自上次整理（${D.distill.watermark}）新增 <b>${D.distill.undistilled}</b> 条会话、<b>${pend}</b> 条候选记忆、<b>2</b> 份 Raw 原料。</span><span class="grow"></span><button type="button" class="link" data-act="distill-run">运行今日整理 ›</button>`;
    return `
      <section class="flow card">
        <div class="flow-stages">
          ${stages.map((s, i) => `
            <button type="button" class="stage ${s.on ? '' : 'dim'} ${s.attn ? 'attn' : ''}" data-go="${s.go}">
              <span class="stage-label">${I(s.icon, 13)}${s.label}</span>
              <span class="stage-value"><b>${s.value}</b><small>${s.unit}</small></span>
              <span class="stage-sub">${s.sub}</span>
            </button>
            ${i < links.length ? `<span class="stage-link ${stages[i + 1].on ? '' : 'dim'}"><i></i><em>${links[i]}</em></span>` : ''}`).join('')}
        </div>
        <div class="flow-foot">${foot}</div>
      </section>`;
  }

  function attention() {
    const rows = [];
    const vr = App.vaultReady();
    const pend = App.pendingInbox();
    const p = S.distill.phase;
    if (!App.gatewayOn()) rows.push(['off', 'plug', '本地检索网关未开启', 'CLI 与 Skill 回退为直接读库', '<button type="button" class="btn secondary sm" data-act="gateway-start">启动</button>']);
    if (S.sim === 'partial') rows.push(['check', 'server', 'vps-tokyo 离线 3 小时', '14 条会话使用本地缓存', '<button type="button" class="btn quiet sm" data-go="devices">查看</button>']);
    if (vr) {
      if (p === 'review') rows.push(['info', 'sparkles', '整理完成，7 个文件待审阅', '红线 5/5 通过，提交后推进水位线', '<button type="button" class="btn primary sm" data-go="distill">审阅</button>']);
      if (pend) rows.push(['check', 'inbox', `${pend} 条候选记忆待处理`, '整理前可编辑、合并或忽略', '<button type="button" class="btn secondary sm" data-go="inbox">处理</button>']);
      if (p === 'idle') rows.push(['info', 'chat', `${D.distill.undistilled} 条会话尚未整理`, `上次整理 ${D.distill.watermark} · Claude Code`, '<button type="button" class="btn secondary sm" data-act="distill-run">整理</button>']);
      rows.push(['danger', 'link', '2 个失效双向链接', '10-Wiki/Projects/PrismKit.md 等', '<button type="button" class="btn quiet sm" data-act="kb-health">查看</button>']);
    } else {
      rows.push(['info', 'book', '尚未连接 LLM Wiki Vault', '检测到 ~/Documents/Ive4-Vualt', '<button type="button" class="btn primary sm" data-act="vault-connect">连接</button>']);
    }
    return `
      <section class="card">
        <div class="card-head"><div class="card-title">需要处理</div><span class="card-sub">${rows.length} 项</span></div>
        ${rows.map(([k, ic, t, sub, a]) => `
          <div class="arow">
            <span class="arow-ic ${k}">${I(ic, 14)}</span>
            <div class="arow-text"><div class="arow-title">${t}</div><div class="arow-sub">${sub}</div></div>
            ${a}
          </div>`).join('')}
      </section>`;
  }

  function recent() {
    const list = sortSessions(D.sessions).slice(0, 5);
    return `
      <section class="card">
        <div class="card-head"><div class="card-title">最近会话</div><button type="button" class="link" data-go="sessions">全部 194 条 ›</button></div>
        ${list.map((s) => `
          <button type="button" class="mini-row" data-act="open-session" data-id="${s.id}">
            ${App.tmark(s.tool)}
            <span class="mini-main"><span class="mini-title">${esc(s.title)}</span><span class="mini-sub">${esc(App.dev(s.device).name)} · ${esc(s.project)}</span></span>
            ${dstate(s)}
            <span class="mini-time">${s.day === 0 ? s.time : App.dayLabel(s.day)}</span>
          </button>`).join('')}
      </section>`;
  }

  function devicesMini() {
    return `
      <section class="card">
        <div class="card-head"><div class="card-title">设备</div><button type="button" class="link" data-go="devices">管理 ›</button></div>
        ${D.devices.map((d) => {
          const on = App.isOnline(d);
          return `<div class="mini-row static">
            <span class="osbox sm">${I(App.osIcon(d.os), 14)}</span>
            <span class="mini-main"><span class="mini-title">${d.name}${d.self ? ' <span class="tert">本机</span>' : ''}</span><span class="mini-sub">${on ? `${d.sessions} 条会话 · ${d.lastSync}同步` : '离线 3 小时 · 使用缓存'}</span></span>
            <span class="sdot ${on ? 'ok' : 'warn'}"></span>
          </div>`;
        }).join('')}
      </section>`;
  }

  function lastRun() {
    if (!App.vaultReady()) return '';
    const r = D.distill.runs[0];
    return `
      <section class="card">
        <div class="card-head"><div class="card-title">上次整理</div><button type="button" class="link" data-go="distill">记录 ›</button></div>
        <div class="kv pad">
          <span>时间</span><span>${r.when} · ${r.kind}</span>
          <span>执行器</span><span>${r.runner} · ${r.dur}</span>
          <span>写入</span><span>${r.files} 个文件 · 归档 ${r.inbox} 条收件箱</span>
          <span>提交</span><span class="mono">${r.commit}</span>
        </div>
      </section>`;
  }

  function activity() {
    if (!App.vaultReady()) return '';
    return `
      <section class="card">
        <div class="card-head"><div class="card-title">记忆动态</div><span class="card-sub">log.md</span></div>
        <ol class="timeline">
          ${D.activity.map(([t, x]) => `<li><span class="tl-dot"></span><span class="tl-text">${esc(x)}</span><span class="tl-time">${t}</span></li>`).join('')}
        </ol>
      </section>`;
  }

  App.pages.home = {
    render: () => `
      <div class="page">
        <header class="page-head">
          <div class="ph-text"><h1>概览</h1><div class="page-sub">12 月 29 日 周二 · 本机 mbp-m4pro · 多主模式</div></div>
          <div class="ph-actions">
            <button type="button" class="btn secondary" data-act="sync">${I('sync', 14)}立即同步</button>
            ${distillCTA()}
          </div>
        </header>
        <div class="page-body">
          ${App.simBanner('home')}
          ${flow()}
          <div class="home-grid">
            <div class="col">${attention()}${recent()}</div>
            <div class="col">${devicesMini()}${lastRun()}${activity()}</div>
          </div>
        </div>
      </div>`
  };

  // ======================= SESSIONS =======================
  const F = S.sessions;
  const filtered = () => sortSessions(D.sessions.filter((s) =>
    (F.time === 'all' || (F.time === 'today' ? s.day === 0 : s.day <= 7)) &&
    (F.device === 'all' || s.device === F.device) &&
    (F.tool === 'all' || s.tool === F.tool || s.via === F.tool) &&
    (F.project === 'all' || s.project === F.project) &&
    (F.status === 'all' || s.distill === F.status) &&
    (!F.q || (s.title + s.snippet + s.project + s.files.join(' ')).toLowerCase().includes(F.q.toLowerCase()))
  ));

  const hl = (text) => {
    const t = esc(text);
    if (!F.q) return t;
    const q = esc(F.q).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return t.replace(new RegExp(q, 'gi'), (m) => `<mark>${m}</mark>`);
  };

  const filterDefs = {
    device: { label: '设备', all: '全部设备', opts: () => D.devices.map((d) => [d.id, d.name + (d.self ? '（本机）' : '') + (App.isOnline(d) ? '' : ' · 离线')]) },
    tool: { label: '工具', all: '全部工具', opts: () => D.tools.filter((t) => t.count > 0).map((t) => [t.id, t.name, String(t.count)]) },
    project: { label: '项目', all: '全部项目', opts: () => [...new Set(D.sessions.map((s) => s.project))].map((p) => [p, p]) },
    status: { label: '整理状态', all: '全部状态', opts: () => [['pending', '未整理'], ['proposed', '已提炼到收件箱'], ['distilled', '已整理进知识库']] }
  };

  function chip(key) {
    const def = filterDefs[key];
    const v = F[key];
    const opt = def.opts().find((o) => o[0] === v);
    return `<button type="button" class="chip drop ${v !== 'all' ? 'on' : ''}" data-act="filter-menu" data-key="${key}" data-menu>${esc(opt ? opt[1].replace(/（本机）| · 离线/g, '') : def.label)}${I('chevronDown', 11)}</button>`;
  }

  function listHTML() {
    const list = filtered();
    if (!list.length) return App.empty('search', F.q ? `没有匹配「${esc(F.q)}」的会话` : '当前筛选下没有会话', '试试调整时间范围、设备或工具筛选', '<button type="button" class="btn secondary sm" data-act="filter-reset">清除筛选</button>');
    let day = -1;
    return list.map((s) => {
      const head = s.day !== day ? `<div class="list-group">${App.dayLabel(s.day)}</div>` : '';
      day = s.day;
      const d = App.dev(s.device);
      const cached = !App.isOnline(d);
      return `${head}
        <button type="button" class="srow ${F.selected === s.id ? 'on' : ''}" data-act="session-select" data-id="${s.id}" data-session="${s.id}">
          <div class="srow-top"><span class="srow-title">${hl(s.title)}</span><span class="srow-time">${s.time}</span></div>
          <div class="srow-snip">${hl(s.snippet)}</div>
          <div class="srow-meta">${App.tmark(s.tool, 'xs')}<span>${App.tool(s.tool).name}</span>${s.via ? `<span class="tert">经 ${App.tool(s.via).name}</span>` : ''}<span class="dotsep"></span><span>${d.name}</span>${cached ? '<span class="badge neutral xs">缓存</span>' : ''}<span class="grow"></span>${dstate(s)}</div>
        </button>`;
    }).join('');
  }

  const outlineSeeds = ['梳理 prism-node 多主拓扑现状', '确认 node / master / multi_master 差异', '阅读 changes 接口分页逻辑', '讨论 include_remote 参数语义', '评估 relay_remote_sessions 默认值', '检查 node_cursors 持久化', '确认 /v1/health 扩展字段'];

  function turnsOf(s) {
    if (D.turns[s.id]) return D.turns[s.id];
    return [
      { i: Math.max(1, s.turns - 1), time: s.time, user: `继续：${s.title}`, assistant: s.snippet, tools: s.files.slice(0, 2).map((f) => `read ${f}`) },
      { i: s.turns, time: s.time, user: '总结一下改动，列出涉及文件。', assistant: `已完成，涉及 ${s.files.length} 个文件：\n${s.files.map((f) => `- \`${f}\``).join('\n')}`, tools: s.files.slice(0, 3).map((f) => `edit ${f}`) }
    ];
  }

  function memLink(s) {
    if (!App.vaultReady()) return '';
    if (s.distill === 'pending')
      return `<div class="mem-link pending">${I('sparkles', 14)}<div class="ml-text"><b>尚未整理</b><span>下次「今日整理」时由 Agent 读取这条会话；也可以先手动提炼要点。</span></div><button type="button" class="btn quiet sm" data-act="distill-session">提炼要点</button></div>`;
    if (s.distill === 'proposed') {
      const items = s.proposed.map((id) => D.inbox.find((x) => x.id === id)).filter(Boolean);
      return `<div class="mem-link proposed">${I('inbox', 14)}<div class="ml-text"><b>已提炼 ${items.length} 条到收件箱</b><span class="ml-chips">${items.map((it) => `<button type="button" class="lchip" data-act="open-inbox" data-id="${it.id}">${esc(it.title)}</button>`).join('')}</span></div></div>`;
    }
    const notes = D.notes.filter((n) => n.sources.includes(s.id));
    return `<div class="mem-link done">${I('book', 14)}<div class="ml-text"><b>已整理进知识库</b><span class="ml-chips">${notes.length ? notes.map((n) => `<button type="button" class="lchip" data-act="open-note" data-id="${n.id}">${esc(n.title)}</button>`).join('') : '<span class="tert">写入 Daily/2026-12-28.md</span>'}</span></div></div>`;
  }

  function filesCard(s) {
    const all = s.files;
    const shown = F.showAllFiles ? all : all.slice(0, 3);
    return `<div class="files">
      <span class="files-label">${I('doc', 13)}涉及文件 ${all.length}</span>
      ${shown.map((f) => `<span class="fchip mono" title="${esc(f)}">${esc(f.split('/').slice(-2).join('/'))}</span>`).join('')}
      ${all.length > 3 ? `<button type="button" class="link sm" data-act="files-toggle">${F.showAllFiles ? '收起' : `展开其余 ${all.length - 3} 个`}</button>` : ''}
    </div>`;
  }

  function turnHTML(t) {
    const open = F.openTools.has(t.i);
    return `<article class="turn">
      <div class="turn-head"><span class="turn-no">第 ${t.i} 轮</span><span class="tert">${t.time}</span><span class="grow"></span>
        <span class="turn-actions">
          <button type="button" class="ibtn xs" data-act="copy" data-msg="已复制第 ${t.i} 轮" title="复制本轮">${I('copy', 13)}</button>
          <button type="button" class="ibtn xs" data-act="distill-turn" data-turn="${t.i}" title="提炼此轮到记忆">${I('sparkles', 13)}</button>
          <button type="button" class="ibtn xs" data-act="copy" data-msg="已复制从第 ${t.i} 轮起的接力 Prompt" title="从这里接力">${I('relay', 13)}</button>
        </span>
      </div>
      <div class="msg user"><span class="msg-ava">${I('user', 13)}</span><div class="msg-body">${esc(t.user)}</div></div>
      <div class="msg ai"><span class="msg-ava">${I('bot', 13)}</span><div class="msg-body md">${App.md(t.assistant)}</div></div>
      ${t.tools.length ? `<button type="button" class="tools-toggle ${open ? 'open' : ''}" data-act="tools-toggle" data-turn="${t.i}">${I('chevronRight', 12)}${t.tools.length} 个工具调用</button>
      ${open ? `<div class="tools-list">${t.tools.map((x) => `<div class="mono">${esc(x)}</div>`).join('')}</div>` : ''}` : ''}
    </article>`;
  }

  function outlineHTML(s) {
    const ts = turnsOf(s);
    const rows = [];
    for (let i = 1; i <= s.turns; i++) {
      const t = ts.find((x) => x.i === i);
      rows.push(`<div class="orow"><span class="orow-no mono">${String(i).padStart(2, '0')}</span><div class="orow-text"><div class="orow-u">${esc(t ? t.user : (s.id === 's1' ? outlineSeeds[i - 1] : `第 ${i} 轮用户提问`) || '')}</div><div class="orow-a">${esc(t ? t.assistant.replace(/[`*#\n]+/g, ' ').slice(0, 96) + '…' : '助手回复摘要 · 约 1.2k 字符')}</div></div><span class="orow-tools">${t ? t.tools.length : 2} 工具</span></div>`);
    }
    return `<div class="card outline"><div class="card-head"><div class="card-title">L2 大纲</div><span class="card-sub">与 prism-sessions outline 输出一致 · ${s.turns} 轮</span></div>${rows.join('')}</div>`;
  }

  function detailHTML() {
    const s = D.sessions.find((x) => x.id === F.selected);
    if (!s) return App.empty('chat', '选择一条会话', '查看完整对话、提炼记忆或复制跨机接力 Prompt');
    const d = App.dev(s.device);
    const ts = turnsOf(s);
    return `<div class="sd">
      <div class="sd-head">
        <div class="sd-crumb mono">${I('folder', 12)}${esc(s.project)}<span class="slash">/</span>${I('branch', 12)}${esc(s.branch)}</div>
        <h2 class="sd-title">${esc(s.title)}</h2>
        <div class="sd-meta">
          <span>${App.tmark(s.tool, 'xs')}${App.tool(s.tool).name}${s.via ? ` <span class="tert">经 ${App.tool(s.via).name}</span>` : ''}</span>
          <span>${I(App.osIcon(d.os), 13)}${d.name}${App.isOnline(d) ? '' : ' <span class="badge neutral xs">缓存</span>'}</span>
          <span>${I('chat', 13)}${s.turns} 轮</span>
          <span>${I('clock', 13)}${App.dayLabel(s.day)} ${s.time}</span>
          <span class="mono tert">${s.models.join(', ')}</span>
        </div>
        <div class="sd-actions">
          ${App.vaultReady() ? `<button type="button" class="btn primary sm" data-act="distill-session">${I('sparkles', 13)}提炼到记忆</button>` : ''}
          <button type="button" class="btn secondary sm" data-act="handoff-menu" data-menu>${I('relay', 13)}接力${I('chevronDown', 11)}</button>
          <button type="button" class="btn quiet sm" data-act="copy" data-msg="已复制整理版 Markdown">${I('copy', 13)}Markdown</button>
          <button type="button" class="btn quiet sm icon" data-act="copy" data-msg="已在访达中显示项目目录" title="在访达显示项目" aria-label="在访达显示项目">${I('folder', 14)}</button>
          <span class="grow"></span>
          <div class="seg sm" role="group" aria-label="视图">
            <button type="button" class="${F.view === 'chat' ? 'on' : ''}" data-act="session-view" data-v="chat">对话</button>
            <button type="button" class="${F.view === 'outline' ? 'on' : ''}" data-act="session-view" data-v="outline">大纲</button>
          </div>
        </div>
      </div>
      <div class="sd-body">
        ${memLink(s)}
        ${filesCard(s)}
        ${F.view === 'outline' ? outlineHTML(s) : `
          ${s.turns > ts.length ? `<div class="older"><span>显示最近 ${ts.length} 轮 · 共 ${s.turns} 轮</span><button type="button" class="link sm" data-act="copy" data-msg="已加载更早的 ${s.turns - ts.length} 轮">加载更早 ${s.turns - ts.length} 轮</button></div>` : ''}
          ${ts.map(turnHTML).join('')}`}
      </div>
    </div>`;
  }

  const timeSeg = () => `<div class="seg sm fill" role="group" aria-label="时间范围">
    ${[['all', '全部'], ['today', '今天'], ['7d', '7 天'], ['30d', '30 天']].map(([v, l]) => `<button type="button" class="${F.time === v ? 'on' : ''}" data-act="filter-time" data-v="${v}">${l}</button>`).join('')}
  </div>`;

  const renderFilters = () => `${chip('device')}${chip('tool')}${chip('project')}${chip('status')}`;

  App.pages.sessions = {
    render: () => `
      <div class="page">
        ${App.simBanner('sessions') ? `<div class="page-banner">${App.simBanner('sessions')}</div>` : ''}
        <div class="cols">
          <div class="col-list">
            <div class="list-head">
              <div class="search">${I('search', 13)}<input data-search data-input="sessions-q" value="${esc(F.q)}" placeholder="搜索会话、项目或代码片段" spellcheck="false">${App.kbd('⌘F')}</div>
              ${timeSeg()}
              <div class="chips" id="sessFilters">${renderFilters()}</div>
              <div class="list-count" id="sessCount">${filtered().length} 条结果 · 跨 3 台设备</div>
            </div>
            <div class="list-scroll" id="sessList">${listHTML()}</div>
          </div>
          <div class="col-detail" id="sessDetail">${detailHTML()}</div>
        </div>
      </div>`,
    key: (e) => {
      if (!['j', 'k', 'ArrowDown', 'ArrowUp'].includes(e.key)) return;
      e.preventDefault();
      const list = filtered();
      const i = list.findIndex((s) => s.id === F.selected);
      const n = list[Math.max(0, Math.min(list.length - 1, i + (e.key === 'j' || e.key === 'ArrowDown' ? 1 : -1)))];
      if (n) { selectSession(n.id); document.querySelector(`[data-session="${n.id}"]`)?.scrollIntoView({ block: 'nearest' }); }
    }
  };

  function refreshList() {
    App.rerenderPart('sessList', listHTML());
    App.rerenderPart('sessFilters', renderFilters());
    App.rerenderPart('sessCount', `${filtered().length} 条结果 · 跨 3 台设备`);
  }
  function selectSession(id) {
    F.selected = id; F.openTools = new Set(); F.showAllFiles = false;
    document.querySelectorAll('.srow').forEach((r) => r.classList.toggle('on', r.dataset.id === id));
    App.rerenderPart('sessDetail', detailHTML());
    document.getElementById('sessDetail').scrollTop = 0;
  }

  App.inputs['sessions-q'] = (v) => { F.q = v; refreshList(); };

  // ---------- distill-to-memory sheet ----------
  function openDistillSheet(s, turn) {
    const t = turn ? turnsOf(s).find((x) => x.i === turn) : null;
    const isS1Rule = s.id === 's1' && t && t.i === 11;
    const kind = isS1Rule || (t && /约定|规则/.test(t.user)) ? 'decision' : 'fact';
    const title = t ? (isS1Rule ? '改同步逻辑必须遵守多主防回声约定' : t.user.slice(0, 30)) : s.title;
    const content = (t ? t.assistant : s.snippet).replace(/```[\s\S]*?```/g, '').replace(/[`*#]/g, '').replace(/\n+/g, ' ').trim();
    App.openSheet(`
      <div class="sheet-head"><div><h3>提炼到记忆</h3><p>投递到收件箱，下次整理时由 Agent 编译进知识库</p></div><button type="button" class="btn quiet sm icon" data-act="sheet-close" aria-label="关闭">${I('x', 14)}</button></div>
      <div class="sheet-body form">
        <label class="f-label">类型</label>
        <div class="kind-chips" id="kindChips">${Object.entries(D.kinds).map(([k, l]) => `<button type="button" class="chip ${k === kind ? 'on' : ''}" data-act="sheet-kind" data-k="${k}">${l}</button>`).join('')}</div>
        <label class="f-label" for="dsTitle">标题</label>
        <input class="field" id="dsTitle" value="${esc(title)}" autofocus>
        <label class="f-label" for="dsContent">内容</label>
        <textarea class="field" id="dsContent" rows="4">${esc(content)}</textarea>
        <div class="f-grid">
          <div><label class="f-label" for="dsWhy">原因（可选）</label><input class="field" id="dsWhy" placeholder="为什么值得记住"></div>
          <div><label class="f-label" for="dsTarget">建议目标</label>
            <select class="field" id="dsTarget"><option>自动（由整理 Agent 决定）</option><option>20-Memory/decisions.md</option><option>10-Wiki/Projects/${esc(s.project)}.md</option><option>20-Memory/hot.md</option><option>新建 Wiki 词条</option></select></div>
        </div>
        <div class="src-card">${App.tmark(s.tool, 'xs')}<div><div class="src-title">${esc(s.title)}</div><div class="src-sub">${t ? `第 ${t.i} 轮 · ` : ''}${App.dev(s.device).name} · ${esc(s.project)} · ${App.dayLabel(s.day)} ${s.time}</div></div><span class="badge neutral xs">来源</span></div>
      </div>
      <div class="sheet-foot"><span class="tert">${App.kbd('⌘')}${App.kbd('↵')} 加入</span><span class="grow"></span><button type="button" class="btn quiet" data-act="sheet-close">取消</button><button type="button" class="btn primary" data-act="distill-submit" data-id="${s.id}">加入收件箱</button></div>`, 560);
  }
  App.openDistillSheet = openDistillSheet;

  Object.assign(App.actions, {
    'open-session': (el) => App.openSession(el.dataset.id),
    'open-inbox': (el) => App.openInbox(el.dataset.id),
    'open-note': (el) => App.openNote(el.dataset.id),
    'session-select': (el) => selectSession(el.dataset.id),
    'session-view': (el) => { F.view = el.dataset.v; App.rerenderPart('sessDetail', detailHTML()); },
    'filter-time': (el) => { F.time = el.dataset.v; document.querySelectorAll('[data-act="filter-time"]').forEach((b) => b.classList.toggle('on', b === el)); refreshList(); },
    'filter-reset': () => { Object.assign(F, { q: '', time: 'all', device: 'all', tool: 'all', project: 'all', status: 'all' }); App.render(); },
    'filter-menu': (el) => {
      const key = el.dataset.key;
      const def = filterDefs[key];
      App.openMenu(el, [
        { label: def.all, on: F[key] === 'all', run: () => { F[key] = 'all'; refreshList(); } },
        { sep: true },
        ...def.opts().map(([v, l, hint]) => ({ label: l, hint, on: F[key] === v, run: () => { F[key] = v; refreshList(); } }))
      ]);
    },
    'files-toggle': () => { F.showAllFiles = !F.showAllFiles; App.rerenderPart('sessDetail', detailHTML()); },
    'tools-toggle': (el) => { const i = +el.dataset.turn; F.openTools.has(i) ? F.openTools.delete(i) : F.openTools.add(i); App.rerenderPart('sessDetail', detailHTML()); },
    'handoff-menu': (el) => {
      const s = D.sessions.find((x) => x.id === F.selected);
      App.openMenu(el, [
        { head: '跨机接力' },
        { label: '复制接力 Prompt（近 6 轮）', icon: 'relay', run: () => App.toast('已复制接力 Prompt · 近 6 轮') },
        { label: `复制接力 Prompt（全部 ${s.turns} 轮）`, icon: 'relay', run: () => App.toast(`已复制接力 Prompt · ${s.turns} 轮`) },
        { sep: true },
        { label: '复制 L2 大纲', icon: 'note', run: () => App.toast('已复制 L2 大纲') },
        { label: '复制 CLI 命令', icon: 'terminal', hint: 'prism-sessions', run: () => App.toast('已复制 prism-sessions handoff 命令') }
      ]);
    },
    'distill-session': () => openDistillSheet(D.sessions.find((x) => x.id === F.selected)),
    'distill-turn': (el) => openDistillSheet(D.sessions.find((x) => x.id === F.selected), +el.dataset.turn),
    'sheet-kind': (el) => { document.querySelectorAll('#kindChips .chip').forEach((c) => c.classList.toggle('on', c === el)); },
    'distill-submit': (el) => {
      const s = D.sessions.find((x) => x.id === el.dataset.id);
      const title = document.getElementById('dsTitle').value.trim();
      if (!title) { App.toast('请填写标题', 'err'); return; }
      const kind = document.querySelector('#kindChips .chip.on')?.dataset.k || 'fact';
      const target = document.getElementById('dsTarget').value;
      const id = 'ib' + Date.now();
      D.inbox.unshift({ id, kind, title, status: 'pending', by: 'manual', created: '刚刚', project: s.project, session: s.id, target: target.startsWith('自动') ? '' : target,
        content: document.getElementById('dsContent').value.trim(), why: document.getElementById('dsWhy').value.trim() });
      s.proposed.push(id);
      if (s.distill === 'pending') s.distill = 'proposed';
      App.closeSheet();
      App.render();
      App.toast('已加入收件箱 · 下次整理时编译入库');
    },
    'kb-health': () => { S.kb.mode = 'health'; App.go('knowledge'); }
  });
})();
