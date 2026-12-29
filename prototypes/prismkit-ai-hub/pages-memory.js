// PrismKit AI Hub prototype · Memory: Inbox, Knowledge, Distill, Context
(() => {
  const { D, S, I, esc } = App;

  const toolName = (id) => (id === 'manual' ? '手动' : App.tool(id).name);
  const toolMark = (id) => (id === 'manual' ? `<span class="tmark xs">${I('user', 10)}</span>` : App.tmark(id, 'xs'));
  const head = (title, sub, actions = '') => `<header class="page-head"><div class="ph-text"><h1>${title}</h1><div class="page-sub">${sub}</div></div><div class="ph-actions">${actions}</div></header>`;

  // ---------- first-run onboarding ----------
  function onboard(title) {
    return `<div class="page">${head(title, '需要先连接 LLM Wiki Vault')}
      <div class="page-body center">
        <section class="card onboard">
          <span class="osbox lg">${I('book', 22)}</span>
          <h3>连接你的 LLM Wiki Vault</h3>
          <p>PrismKit 在 Vault 之上维护全文索引、收件箱、水位线和红线校验。Markdown 文件仍是唯一事实来源。</p>
          <div class="pick">
            <button type="button" class="pick-row on"><span class="radio on"></span><div><div class="mono">~/Documents/Ive4-Vualt</div><div class="tert">检测到 AGENTS.md · 312 个 Markdown · Git（gitee/main）</div></div>${App.badge('推荐', 'safe', 'xs')}</button>
            <button type="button" class="pick-row"><span class="radio"></span><div><div class="mono">~/Notes/Archive</div><div class="tert">Tolaria 中登记的 Vault · 无 AGENTS.md</div></div></button>
          </div>
          <div class="ob-role"><span class="f-label">本机身份</span><div class="seg sm"><button type="button" class="on">主力机 · 负责每日与每周整理</button><button type="button">辅助机 · 仅当日 daily</button></div></div>
          <ul class="ob-points">
            <li>${I('lock', 13)}00-Raw/ 只读、Learning/ 受保护，整理后自动校验 5 条红线</li>
            <li>${I('terminal', 13)}整理复用本机已登录的 Claude Code / Codex / Antigravity (agy)，零内置 API 费用</li>
          </ul>
          <div class="ob-actions"><button type="button" class="btn secondary" data-act="copy" data-msg="已打开文件夹选择器">选择其他文件夹…</button><button type="button" class="btn primary" data-act="vault-connect">使用此 Vault</button></div>
        </section>
      </div></div>`;
  }
  App.actions['vault-connect'] = () => { App.setSim('ok'); App.toast('已连接 Vault · 索引 312 个词条'); };

  // ======================= INBOX =======================
  const IB = S.inbox;
  const ibList = () => D.inbox.filter((i) => IB.filter === 'all' || i.status === IB.filter);
  const ibCount = (st) => D.inbox.filter((i) => i.status === st).length;

  function ibRows() {
    const list = ibList();
    if (!list.length) return App.empty('inbox', IB.filter === 'pending' ? '收件箱已清空' : '没有条目', IB.filter === 'pending' ? 'Agent 在工作中调用 prism-memory propose 时会出现在这里' : '');
    return list.map((it) => `
      <button type="button" class="irow ${IB.selected === it.id && !IB.draft ? 'on' : ''} ${it.status}" data-act="inbox-select" data-id="${it.id}">
        <div class="irow-top">${App.badge(D.kinds[it.kind], 'neutral', 'xs')}${it.similar ? App.badge('可合并', 'info', 'xs') : ''}<span class="grow"></span><span class="irow-time">${it.created}</span></div>
        <div class="irow-title">${esc(it.title)}</div>
        <div class="irow-snip">${esc(it.content)}</div>
        <div class="irow-meta">${toolMark(it.by)}<span>${toolName(it.by)}</span><span class="dotsep"></span><span>${esc(it.project)}</span>${it.target ? `<span class="tert mono">→ ${esc(it.target.split('/').pop())}</span>` : ''}</div>
      </button>`).join('');
  }

  function ibEditor() {
    const it = IB.draft || D.inbox.find((x) => x.id === IB.selected);
    if (!it) return App.empty('inbox', '选择一条候选记忆', '编辑、合并或忽略；待处理条目会在下次整理时交给 Agent');
    const isNew = !!IB.draft;
    const s = it.session && D.sessions.find((x) => x.id === it.session);
    const sim = it.similar && D.notes.find((n) => n.id === it.similar);
    const st = { pending: ['check', '待处理'], applied: ['safe', '已归档'], discarded: ['neutral', '已忽略'] }[it.status];
    return `<div class="ie">
      <div class="ie-top"><span class="ie-eyebrow">${isNew ? '新建候选记忆' : `${toolName(it.by)} · ${it.created}`}</span><span class="grow"></span>${isNew ? '' : App.badge(st[1], st[0])}</div>
      <input class="ie-title" id="ieTitle" value="${esc(it.title)}" placeholder="一句话标题，例如：SQLite FTS5 中文 bigram 约定" ${isNew ? 'autofocus' : ''}>
      <div class="kind-chips" id="ieKinds">${Object.entries(D.kinds).map(([k, l]) => `<button type="button" class="chip ${k === it.kind ? 'on' : ''}" data-act="ie-kind" data-k="${k}">${l}</button>`).join('')}</div>
      <textarea class="field ie-content" rows="5" placeholder="正文内容…">${esc(it.content)}</textarea>
      <div class="f-grid3">
        <div><label class="f-label">原因 / 出处</label><input class="field" value="${esc(it.why)}" placeholder="为什么值得记住"></div>
        <div><label class="f-label">项目</label><input class="field" value="${esc(it.project)}"></div>
        <div><label class="f-label">建议目标</label><select class="field"><option>${it.target ? esc(it.target) : '自动（由整理 Agent 决定）'}</option><option>20-Memory/decisions.md</option><option>20-Memory/hot.md</option><option>新建 Wiki 词条</option></select></div>
      </div>
      ${sim ? `<div class="assist info">${I('link', 14)}<div class="assist-text"><b>知识库中已有相似词条</b><span>整理时将合并到「${esc(sim.title)}」，而不是新建词条。</span></div><button type="button" class="btn quiet sm" data-act="open-note" data-id="${sim.id}">打开词条</button></div>` : ''}
      ${s ? `<button type="button" class="src-card link-card" data-act="open-session" data-id="${s.id}">${App.tmark(s.tool, 'xs')}<div><div class="src-title">${esc(s.title)}</div><div class="src-sub">来源会话 · ${App.dev(s.device).name} · ${App.dayLabel(s.day)} ${s.time}</div></div>${I('chevronRight', 14)}</button>` : ''}
      ${it.status === 'applied' ? `<div class="assist safe">${I('checkCircle', 14)}<div class="assist-text"><b>已在昨天 22:30 的整理中编译入库</b><span>写入 ${esc(it.target || 'Daily/2026-12-28.md')}</span></div></div>` : ''}
      <div class="ie-foot">
        ${isNew ? '' : `<span class="hints">${App.kbd('J')}${App.kbd('K')} 切换 ${App.kbd('X')} 忽略 ${App.kbd('A')} 归档</span>`}
        <span class="grow"></span>
        ${isNew ? `<button type="button" class="btn quiet" data-act="inbox-cancel">取消</button><button type="button" class="btn primary" data-act="inbox-add">加入收件箱</button>`
          : it.status === 'pending' ? `<button type="button" class="btn quiet" data-act="inbox-ignore">忽略</button><button type="button" class="btn secondary" data-act="inbox-archive">标记已归档</button><button type="button" class="btn primary" data-act="toast" data-msg="已保存修改">保存修改</button>`
          : `<button type="button" class="btn secondary" data-act="inbox-reopen">恢复为待处理</button>`}
      </div>
    </div>`;
  }

  App.pages.inbox = {
    render: () => !App.vaultReady() ? onboard('收件箱') : `
      <div class="page">
        ${head('收件箱', 'Agent 工作时通过 prism-memory propose 暂存的候选记忆 · 待处理条目在下次整理时编译入库', `
          <div class="seg" role="group" aria-label="状态">
            ${[['pending', '待处理'], ['applied', '已归档'], ['discarded', '已忽略'], ['all', '全部']].map(([v, l]) => `<button type="button" class="${IB.filter === v ? 'on' : ''}" data-act="inbox-filter" data-v="${v}">${l}${v !== 'all' ? ` <span class="seg-n">${ibCount(v)}</span>` : ''}</button>`).join('')}
          </div>
          <button type="button" class="btn secondary" data-act="inbox-new">${I('plus', 14)}新建</button>`)}
        <div class="cols bordered">
          <div class="col-list" id="ibList"><div class="list-scroll pad">${ibRows()}</div></div>
          <div class="col-detail" id="ibEditor">${ibEditor()}</div>
        </div>
      </div>`,
    key: (e) => {
      const list = ibList();
      const i = list.findIndex((x) => x.id === IB.selected);
      if (e.key === 'j' || e.key === 'k') { const n = list[Math.max(0, Math.min(list.length - 1, i + (e.key === 'j' ? 1 : -1)))]; n && App.actions['inbox-select']({ dataset: { id: n.id } }); }
      if (e.key === 'x') App.actions['inbox-ignore']();
      if (e.key === 'a') App.actions['inbox-archive']();
    }
  };

  function setStatus(status, msg) {
    const it = D.inbox.find((x) => x.id === IB.selected);
    if (!it || it.status === status) return;
    const list = ibList();
    const idx = list.indexOf(it);
    it.status = status;
    const next = ibList()[Math.min(idx, ibList().length - 1)];
    if (next) IB.selected = next.id;
    App.render();
    App.toast(msg);
  }

  Object.assign(App.actions, {
    'inbox-filter': (el) => { IB.filter = el.dataset.v; IB.draft = null; const f = ibList()[0]; if (f && !ibList().some((x) => x.id === IB.selected)) IB.selected = f.id; App.render(); },
    'inbox-select': (el) => { IB.selected = el.dataset.id; IB.draft = null; document.querySelectorAll('.irow').forEach((r) => r.classList.toggle('on', r.dataset.id === IB.selected)); App.rerenderPart('ibEditor', ibEditor()); },
    'inbox-new': () => { IB.draft = { kind: 'fact', title: '', content: '', why: '', project: 'PrismKit', target: '', status: 'pending', by: 'manual' }; if (S.page === 'inbox') App.render(); },
    'inbox-cancel': () => { IB.draft = null; App.render(); },
    'inbox-add': () => {
      const title = document.getElementById('ieTitle').value.trim();
      if (!title) { App.toast('请填写标题', 'err'); return; }
      const id = 'ib' + Date.now();
      D.inbox.unshift({ ...IB.draft, id, title, kind: document.querySelector('#ieKinds .chip.on').dataset.k, content: document.querySelector('.ie-content').value, created: '刚刚' });
      IB.draft = null; IB.selected = id; IB.filter = 'pending';
      App.render(); App.toast('已加入收件箱');
    },
    'ie-kind': (el) => document.querySelectorAll('#ieKinds .chip').forEach((c) => c.classList.toggle('on', c === el)),
    'inbox-ignore': () => setStatus('discarded', '已忽略 · 不会进入整理'),
    'inbox-archive': () => setStatus('applied', '已标记为归档'),
    'inbox-reopen': () => setStatus('pending', '已恢复为待处理')
  });

  // ======================= KNOWLEDGE =======================
  const KB = S.kb;
  const layerIcon = { wiki: 'book', memory: 'user', learning: 'calendar', raw: 'archive', templates: 'doc' };
  const smartDefs = { unreviewed: ['未审校', (n) => !n.reviewed && n.layer !== 'raw'], lowconf: ['低置信度', (n) => n.confidence === 'low'], sourced: ['来自会话', (n) => n.sources.length > 0], week: ['本周更新', (n) => n.updated >= '12-23'] };

  const kbList = () => {
    if (KB.q) { const q = KB.q.toLowerCase(); return D.notes.filter((n) => (n.title + n.path + n.snippet).toLowerCase().includes(q)); }
    if (KB.smart) return D.notes.filter(smartDefs[KB.smart][1]);
    return D.notes.filter((n) => n.layer === KB.layer && (!KB.folder || n.folder === KB.folder));
  };

  function kbListHTML() {
    const list = kbList();
    const layer = D.layers.find((l) => l.id === KB.layer);
    const label = KB.q ? `全库搜索 · ${list.length} 条匹配` : KB.smart ? `${smartDefs[KB.smart][0]} · ${list.length} 条` : `${layer.dir}${KB.folder ? '/' + KB.folder : ''} · ${KB.folder ? layer.folders.find((f) => f[0] === KB.folder)[1] : layer.count} 个词条`;
    return `<div class="list-count">${label}${layer.guard && !KB.q && !KB.smart ? ` · ${I('lock', 11)} ${layer.guard}` : ''}</div>` + (list.length ? list.map((n) => `
      <button type="button" class="nrow ${KB.selected === n.id ? 'on' : ''}" data-act="kb-select" data-id="${n.id}">
        <div class="nrow-top"><span class="nrow-title">${esc(n.title)}</span>${n.reviewed ? `<span class="seal" title="已审校">${I('checkCircle', 13)}</span>` : ''}${n.confidence === 'low' ? App.badge('低置信', 'check', 'xs') : ''}</div>
        <div class="nrow-path mono">${esc(n.path)}</div>
        <div class="nrow-snip">${esc(n.snippet)}</div>
        <div class="nrow-meta"><span>${n.updated} 更新</span><span class="dotsep"></span><span>反链 ${n.inLinks}</span>${n.sources.length ? `<span class="dotsep"></span><span>${I('chat', 11)} ${n.sources.length}</span>` : ''}</div>
      </button>`).join('') : App.empty('search', '未找到匹配词条', '支持中英文，CJK 按二元组检索'));
  }

  function reader() {
    const n = D.notes.find((x) => x.id === KB.selected);
    if (!n) return App.empty('doc', '选择左侧词条', '查看正文、双向链接与来源会话');
    const layer = D.layers.find((l) => l.id === n.layer);
    const outs = D.notes.filter((x) => x.id !== n.id).slice(0, Math.min(3, n.outLinks));
    const ins = D.notes.filter((x) => x.id !== n.id && x.layer !== 'raw').slice(3, 3 + Math.min(3, n.inLinks));
    const srcs = n.sources.map((id) => D.sessions.find((s) => s.id === id)).filter(Boolean);
    return `<div class="reader">
      <div class="rd-head">
        <div class="rd-path mono">${esc(n.path.split('/').join(' / '))}</div>
        <h2>${esc(n.title)}</h2>
        <div class="rd-chips">
          ${App.badge(layer.label, 'neutral')}${App.badge(n.type, 'neutral')}
          ${n.confidence ? App.badge(`置信度 ${n.confidence}`, n.confidence === 'low' ? 'check' : 'info') : ''}
          ${n.reviewed ? App.badge(`${I('checkCircle', 11)}已审校 · 仅追加`, 'safe') : ''}
          ${layer.guard ? App.badge(`${I('lock', 11)}${layer.guard}`, 'check') : ''}
          <span class="tert">${n.lines} 行 · ${n.updated} 更新</span>
          <span class="grow"></span>
          <button type="button" class="btn secondary sm" data-act="copy" data-msg="已在 Obsidian 中打开">${I('external', 13)}在 Obsidian 打开</button>
          <button type="button" class="btn quiet sm icon" data-act="copy" data-msg="已在访达中显示" title="在访达显示" aria-label="在访达显示">${I('folder', 14)}</button>
        </div>
        <div class="rd-links">
          <div><span class="rl-label">出链 ${n.outLinks}</span>${outs.map((x) => `<button type="button" class="lchip" data-act="kb-select" data-id="${x.id}">${esc(x.title)}</button>`).join('')}${n.id === 'n5' ? '<span class="lchip broken" title="目标不存在">ShunSync 协议</span>' : ''}</div>
          <div><span class="rl-label">反链 ${n.inLinks}</span>${ins.map((x) => `<button type="button" class="lchip" data-act="kb-select" data-id="${x.id}">${esc(x.title)}</button>`).join('') || '<span class="tert">无</span>'}</div>
          ${srcs.length ? `<div><span class="rl-label">来源会话</span>${srcs.map((s) => `<button type="button" class="lchip src" data-act="open-session" data-id="${s.id}">${App.tmark(s.tool, 'xxs')}${esc(s.title)}</button>`).join('')}</div>` : ''}
        </div>
      </div>
      <article class="md rd-body">${App.md(n.body)}</article>
    </div>`;
  }

  function health() {
    const L = D.lint;
    const sevBadge = { danger: 'danger', check: 'check', info: 'info', safe: 'safe' };
    return `<div class="page-body narrow">
      <section class="health-sum">
        <div class="hs-item danger"><b>2</b><span>错误</span></div>
        <div class="hs-item check"><b>7</b><span>提醒</span></div>
        <div class="hs-item info"><b>1</b><span>待复核</span></div>
        <div class="hs-meta"><div>上次体检 ${L.checked}</div><div class="tert">确定性规则 · 0 Token · prism-memory lint</div></div>
        <button type="button" class="btn secondary sm" data-act="toast" data-msg="体检完成 · 2 错误 · 7 提醒">重新体检</button>
      </section>
      <section class="card">
        ${L.groups.map((g) => {
          const open = KB.openLint.has(g.key) && g.items.length;
          return `<div class="lint ${open ? 'open' : ''}">
            <button type="button" class="lint-head" data-act="lint-toggle" data-key="${g.key}" ${g.items.length ? '' : 'disabled'}>
              <span class="lint-ic">${g.items.length ? I('chevronRight', 12) : I('checkCircle', 14)}</span>
              <span class="lint-title">${g.title}</span>
              ${g.key === 'hot' ? '<span class="tert">38 / 50 行</span>' : ''}
              <span class="grow"></span>${App.badge(g.items.length || '通过', sevBadge[g.items.length ? g.sev : 'safe'], 'num')}
            </button>
            ${open ? `<div class="lint-items">${g.items.map(([p, m]) => {
              const note = D.notes.find((n) => n.path === p);
              return `<div class="lint-item"><span class="mono">${esc(p)}</span><span class="tert">${esc(m)}</span><span class="grow"></span>${note ? `<button type="button" class="link sm" data-act="kb-select-browse" data-id="${note.id}">打开</button>` : '<button type="button" class="link sm" data-act="copy" data-msg="已在 Obsidian 中打开">打开</button>'}</div>`;
            }).join('')}</div>` : ''}
          </div>`;
        }).join('')}
      </section>
    </div>`;
  }

  App.pages.knowledge = {
    render: () => {
      if (!App.vaultReady()) return onboard('知识库');
      const actions = `
        <div class="seg" role="group" aria-label="模式">
          <button type="button" class="${KB.mode === 'browse' ? 'on' : ''}" data-act="kb-mode" data-v="browse">浏览</button>
          <button type="button" class="${KB.mode === 'health' ? 'on' : ''}" data-act="kb-mode" data-v="health">体检 <span class="seg-n warn">9</span></button>
        </div>
        <button type="button" class="btn secondary" data-act="toast" data-msg="索引已刷新 · 312 个词条 · 用时 0.8s">${I('sync', 14)}刷新索引</button>`;
      const sub = `<span class="mono">${D.vault.path}</span> · ${I('branch', 11)} ${D.vault.branch} · ${D.vault.notes} 个词条 · 索引于 21:40`;
      if (KB.mode === 'health') return `<div class="page">${head('知识库', sub, actions)}${health()}</div>`;
      const layer = D.layers.find((l) => l.id === KB.layer);
      return `<div class="page">${head('知识库', sub, actions)}
        <div class="cols bordered">
          <div class="col-list wide">
            <div class="list-head">
              <div class="search">${I('search', 13)}<input data-search data-input="kb-q" value="${esc(KB.q)}" placeholder="搜索知识库（中英文）" spellcheck="false">${App.kbd('⌘F')}</div>
              <div class="chips scroll">
                ${D.layers.map((l) => `<button type="button" class="chip ${!KB.smart && KB.layer === l.id ? 'on' : ''}" data-act="kb-layer" data-v="${l.id}">${I(layerIcon[l.id], 12)}${l.label}<span class="chip-n">${l.count}</span></button>`).join('')}
              </div>
              <div class="chips">
                ${!KB.smart && layer.folders ? layer.folders.map(([f, c]) => `<button type="button" class="chip sub ${KB.folder === f ? 'on' : ''}" data-act="kb-folder" data-v="${f}">${f} <span class="chip-n">${c}</span></button>`).join('') : ''}
                <span class="grow"></span>
                <button type="button" class="chip drop ${KB.smart ? 'on' : ''}" data-act="kb-smart" data-menu>${I('filter', 12)}${KB.smart ? smartDefs[KB.smart][0] : '筛选'}${I('chevronDown', 11)}</button>
              </div>
            </div>
            <div class="list-scroll" id="kbList">${kbListHTML()}</div>
          </div>
          <div class="col-detail" id="kbReader">${reader()}</div>
        </div></div>`;
    }
  };

  App.inputs['kb-q'] = (v) => { KB.q = v; App.rerenderPart('kbList', kbListHTML()); };
  Object.assign(App.actions, {
    'kb-mode': (el) => { KB.mode = el.dataset.v; App.render(); },
    'kb-layer': (el) => { KB.layer = el.dataset.v; KB.folder = null; KB.smart = null; KB.q = ''; const f = kbList()[0]; if (f) KB.selected = f.id; App.render(); },
    'kb-folder': (el) => { KB.folder = KB.folder === el.dataset.v ? null : el.dataset.v; App.render(); },
    'kb-smart': (el) => App.openMenu(el, [
      { label: '不筛选', on: !KB.smart, run: () => { KB.smart = null; App.render(); } }, { sep: true },
      ...Object.entries(smartDefs).map(([k, [l, fn]]) => ({ label: l, hint: String(D.notes.filter(fn).length), on: KB.smart === k, run: () => { KB.smart = k; KB.q = ''; const f = kbList()[0]; if (f) KB.selected = f.id; App.render(); } }))
    ], 'right'),
    'kb-select': (el) => { KB.selected = el.dataset.id; document.querySelectorAll('.nrow').forEach((r) => r.classList.toggle('on', r.dataset.id === KB.selected)); App.rerenderPart('kbReader', reader()); document.getElementById('kbReader').scrollTop = 0; },
    'kb-select-browse': (el) => App.openNote(el.dataset.id),
    'lint-toggle': (el) => { const k = el.dataset.key; KB.openLint.has(k) ? KB.openLint.delete(k) : KB.openLint.add(k); App.render(); }
  });

  // ======================= DISTILL =======================
  const DS = S.distill;
  const fmtTime = (s) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;

  function stepState(n) {
    const p = DS.phase;
    if (p === 'committed') return 'done';
    if (p === 'review') return n <= 3 ? 'done' : 'active';
    if (p === 'running') return n === 1 ? 'done' : n === 2 ? 'active' : 'wait';
    return n === 1 ? 'ready' : 'wait';
  }

  function step(n, title, sub, body, badge) {
    const st = stepState(n);
    return `<li class="step ${st}">
      <div class="step-rail"><span class="step-dot">${st === 'done' ? I('check', 12) : st === 'active' && n === 2 ? '<span class="spin xs"></span>' : n}</span></div>
      <section class="card step-card">
        <div class="step-head"><div><div class="step-title">${title}</div><div class="step-sub">${sub}</div></div><span class="grow"></span>${badge}</div>
        ${body ? `<div class="step-body">${body}</div>` : ''}
      </section>
    </li>`;
  }

  function distillBody() {
    const p = DS.phase;
    const weekly = DS.mode === 'weekly';
    const runner = D.distill.runners.find((r) => r[0] === DS.runner);
    const pend = App.pendingInbox();
    const s1 = stepState(1), s2 = stepState(2), s4 = stepState(4);

    const bundle = s1 === 'done' ? `<div class="step-line">${weekly ? '7 篇 Daily · 3 条灵感种子 · log.md 最近 40 行' : `${D.distill.undistilled} 条会话 · ${pend} 条收件箱 · 2 份 Raw · 体检 9 条提醒`}</div>` : `
      <div class="bundle">
        ${weekly ? `
          <div class="b-row">${I('calendar', 14)}<span><b>7</b> 篇 Daily 笔记</span><span class="tert">12-23 → 12-29</span></div>
          <div class="b-row">${I('sparkles', 14)}<span><b>3</b> 条灵感种子</span><span class="tert">从 Daily 的「想法」小节收集</span></div>
          <div class="b-row">${I('note', 14)}<span>log.md 最近 <b>40</b> 行</span><span class="tert">用于周回顾</span></div>`
        : `
          <button type="button" class="b-row" data-act="sessions-pending">${I('chat', 14)}<span><b>${D.distill.undistilled}</b> 条未整理会话</span><span class="tert ellipsis">${D.sessions.filter((s) => s.distill === 'pending').map((s) => esc(s.title)).slice(0, 3).join(' · ')} …</span>${I('chevronRight', 13)}</button>
          <button type="button" class="b-row" data-go="inbox">${I('inbox', 14)}<span><b>${pend}</b> 条候选记忆</span><span class="tert">其中 1 条将与已有词条合并</span>${I('chevronRight', 13)}</button>
          <div class="b-row">${I('archive', 14)}<span><b>2</b> 份 00-Raw 原料</span><span class="tert">只读摄入</span></div>
          <button type="button" class="b-row" data-act="kb-health">${I('pulse', 14)}<span>体检 <b>2</b> 错误 · <b>7</b> 提醒</span><span class="tert">随原料包交给 Agent 修复</span>${I('chevronRight', 13)}</button>`}
      </div>`;

    const log = D.distill.log.slice(0, p === 'running' ? DS.logIdx : D.distill.log.length);
    const term = `<div class="term"><div class="term-head"><span>${I('terminal', 12)} ${esc(runner[2])}</span><span class="grow"></span><span class="mono">${p === 'running' ? fmtTime(DS.elapsed) : '3:12'}</span></div><pre>${log.map((l) => `<span class="${l.startsWith('›') ? 'cmd' : l.startsWith('✓') || l.includes('✓') ? 'ok' : ''}">${esc(l)}</span>`).join('\n')}${p === 'running' ? '<span class="caret"></span>' : ''}</pre></div>`;
    const agentBody = s2 === 'wait' ? `<div class="step-line tert">Agent 先读 Vault 的 AGENTS.md，按需下钻 prism-sessions outline / excerpt，只在 Vault 内写入。</div>`
      : s2 === 'active' ? term + `<div class="step-actions"><span class="tert">可以离开此页，完成后会通知你</span><span class="grow"></span><button type="button" class="btn quiet sm danger-text" data-act="distill-stop">${I('stop', 12)}停止</button></div>`
      : `<details class="log-fold"><summary>完成 · 3m12s · exit 0 · 查看日志</summary>${term}</details>`;

    const rules = `<div class="rules">${D.distill.guardrails.map(([id, t, sub]) => {
      const st = stepState(3);
      return `<div class="rule ${st}"><span class="rule-ic">${st === 'done' ? I('checkCircle', 15) : I('shield', 15)}</span><div><div class="rule-title">${t}</div><div class="rule-sub">${st === 'done' ? sub : '等待校验'}</div></div></div>`;
    }).join('')}</div>`;

    const totalAdd = D.distill.diff.reduce((a, f) => a + f.add, 0), totalDel = D.distill.diff.reduce((a, f) => a + f.del, 0);
    const review = s4 === 'wait' ? '' : p === 'committed'
      ? `<div class="assist safe">${I('checkCircle', 14)}<div class="assist-text"><b>已提交 b7d21f0 · 水位线推进到今天 21:58</b><span>${pend ? '' : '6 条收件箱已标记归档 · '}${DS.push ? '已推送到 gitee/main' : '未推送（可在设置中开启自动推送）'}</span></div><button type="button" class="btn quiet sm" data-act="distill-reset">完成</button></div>`
      : `<div class="diff-files">${D.distill.diff.map((f) => `
          <button type="button" class="df-row ${DS.openFile === f.path ? 'open' : ''}" data-act="diff-file" data-path="${esc(f.path)}">
            ${I(DS.openFile === f.path ? 'chevronDown' : 'chevronRight', 12)}<span class="mono">${esc(f.path)}</span>${f.isNew ? App.badge('新建', 'info', 'xs') : ''}<span class="grow"></span><span class="add mono">+${f.add}</span><span class="del mono">−${f.del}</span>
          </button>
          ${DS.openFile === f.path ? `<div class="diff">${(f.path === '20-Memory/decisions.md' ? D.distill.diffPreview : [['h', `@@ ${f.path} @@`], ['a', `+（原型省略 ${f.add} 行新增）`]]).map(([k, l]) => `<div class="dl ${k}">${esc(l)}</div>`).join('')}</div>` : ''}`).join('')}
        </div>
        <div class="commit">
          <input class="field" placeholder="提交说明（默认 daily: distill 2026-12-29）">
          <label class="inline-switch">${App.sw(DS.push, 'distill-push')}提交后推送到 gitee</label>
        </div>
        <div class="step-actions"><button type="button" class="btn quiet sm danger-text" data-act="distill-discard">放弃全部改动</button><span class="grow"></span><span class="tert mono">+${totalAdd} −${totalDel} · 7 个文件</span><button type="button" class="btn primary" data-act="distill-commit">提交并推进水位线</button></div>`;

    const doneBadge = (n) => stepState(n) === 'done' ? App.badge('完成', 'safe') : stepState(n) === 'active' ? App.badge('进行中', 'info') : stepState(n) === 'ready' ? App.badge('就绪', 'neutral') : '';

    return `
      <section class="card wm">
        <div class="wm-line">
          <div class="wm-pt"><span class="wm-label">水位线</span><b>${p === 'committed' ? '今天 21:58' : D.distill.watermark}</b></div>
          <div class="wm-track ${p === 'committed' ? 'done' : ''}"><i></i>${p === 'committed' ? '' : `<em>${weekly ? '近 7 天' : `${D.distill.undistilled} 条会话待整理`}</em>`}</div>
          <div class="wm-pt right"><span class="wm-label">现在</span><b>今天 21:51</b></div>
        </div>
        <div class="wm-runner">
          <span class="f-label">执行器</span>
          <button type="button" class="chip drop" data-act="runner-menu" data-menu>${I('terminal', 12)}${runner[1]}${I('chevronDown', 11)}</button>
          <code class="mono tert ellipsis">${esc(runner[2])}</code>
          <span class="grow"></span>
          <button type="button" class="btn quiet sm" data-act="copy" data-msg="已复制整理指令，可粘贴到任意 Agent 中运行">${I('copy', 13)}复制指令手动运行</button>
        </div>
      </section>
      <ol class="steps">
        ${step(1, '准备原料包', `prism-memory prepare-${weekly ? 'weekly' : 'daily'} · 确定性、0 Token`, bundle, doneBadge(1))}
        ${step(2, 'Agent 编译', `${runner[1]} 在 Vault 内编辑笔记 · 零内置 API 费用`, agentBody, doneBadge(2))}
        ${step(3, '红线校验', 'prism-memory verify-vault · 任一失败则禁止提交', rules, stepState(3) === 'done' ? App.badge('5/5 通过', 'safe') : '')}
        ${step(4, '审阅并提交', 'Git 提交后推进水位线，收件箱条目标记归档', review, doneBadge(4))}
      </ol>
      <section class="card">
        <div class="card-head"><div class="card-title">整理记录</div><span class="card-sub">每日 22:30 · 每周日 21:00（主力机）</span></div>
        <div class="runs">${D.distill.runs.map((r) => `
          <div class="run">${r.ok ? `<span class="run-ic ok">${I('checkCircle', 14)}</span>` : `<span class="run-ic err">${I('xCircle', 14)}</span>`}
            <span class="run-when">${r.when}</span>${App.badge(r.kind, 'neutral', 'xs')}<span class="tert">${r.runner} · ${r.dur}</span>
            <span class="grow"></span>${r.ok ? `<span class="tert">${r.files} 个文件 · 归档 ${r.inbox}</span><span class="mono tert">${r.commit}</span>` : `<span class="danger-text">${r.err}</span>`}
          </div>`).join('')}</div>
      </section>`;
  }

  App.pages.distill = {
    render: () => {
      if (!App.vaultReady()) return onboard('整理');
      const p = DS.phase;
      const primary = p === 'running' ? `<button type="button" class="btn secondary" data-act="distill-stop">${I('stop', 12)}停止</button>`
        : p === 'review' ? `<button type="button" class="btn primary" data-act="distill-commit">提交并推进水位线</button>`
        : p === 'committed' ? `<button type="button" class="btn secondary" disabled>${I('check', 14)}今日已整理</button>`
        : `<button type="button" class="btn primary" data-act="distill-run">${I('play', 12)}运行${DS.mode === 'weekly' ? '每周升维' : '今日整理'}</button>`;
      return `<div class="page">${head('整理', '把会话和收件箱编译进知识库 · 复用本机已登录 CLI，零内置 API 费用', `
        <div class="seg" role="group" aria-label="周期"><button type="button" class="${DS.mode === 'daily' ? 'on' : ''}" data-act="distill-mode" data-v="daily" ${p === 'running' ? 'disabled' : ''}>每日</button><button type="button" class="${DS.mode === 'weekly' ? 'on' : ''}" data-act="distill-mode" data-v="weekly" ${p === 'running' ? 'disabled' : ''}>每周</button></div>${primary}`)}
        <div class="page-body narrow">${distillBody()}</div></div>`;
    }
  };

  Object.assign(App.actions, {
    'distill-mode': (el) => { DS.mode = el.dataset.v; App.render(); },
    'runner-menu': (el) => App.openMenu(el, D.distill.runners.map(([id, l, cmd]) => ({ label: l, hint: id === 'custom' ? '' : '已登录', on: DS.runner === id, run: () => { DS.runner = id; App.render(); } }))),
    'diff-file': (el) => { DS.openFile = DS.openFile === el.dataset.path ? null : el.dataset.path; App.render(); },
    'distill-push': () => { DS.push = !DS.push; App.render(); },
    'distill-commit': () => {
      DS.phase = 'committed';
      D.inbox.forEach((i) => { if (i.status === 'pending') i.status = 'applied'; });
      D.sessions.forEach((s) => { s.distill = 'distilled'; });
      App.render();
      App.toast('已提交 b7d21f0 · 水位线推进到 21:58');
    },
    'distill-discard': () => { DS.phase = 'idle'; App.render(); App.toast('已放弃 Vault 中的未提交改动', 'info'); },
    'distill-reset': () => { App.go('home'); },
    'sessions-pending': () => { S.sessions.status = 'pending'; App.go('sessions'); }
  });

  // ======================= CONTEXT =======================
  const CHART = ['var(--chart-blue)', 'var(--chart-sky)', 'var(--chart-amber)', 'var(--chart-green)', 'var(--chart-purple)'];
  App.pages.context = {
    render: () => {
      if (!App.vaultReady()) return onboard('上下文');
      const C = D.context;
      const total = C.sections.reduce((a, s) => a + s.chars, 0);
      const preview = [
        ['个人画像', D.notes.find((n) => n.id === 'n7').body],
        ['设备与环境', D.notes.find((n) => n.id === 'n8').body],
        ['近期动态（hot）', D.notes.find((n) => n.id === 'n6').body],
        [`项目决策 · ${S.context.project}`, D.notes.find((n) => n.id === 'n1').body.split('\n\n')[0] + '\n\n> …已按预算截断（另 2 条 ADR）'],
        [`项目概述 · ${S.context.project}`, D.notes.find((n) => n.id === 'n5').body]
      ];
      return `<div class="page">${head('上下文', 'Agent 调用 prism-memory context 时读到的 L0 记忆 · 也是 ai-memory-wiki Skill 的第一步', `
        <button type="button" class="chip drop lg" data-act="ctx-project" data-menu>${I('folder', 12)}项目：${S.context.project}${I('chevronDown', 11)}</button>
        <button type="button" class="btn secondary" data-act="copy" data-msg="已复制上下文 Markdown · ${total.toLocaleString()} 字符">${I('copy', 14)}复制 Markdown</button>`)}
        <div class="page-body">
          <div class="ctx-grid">
            <div class="col">
              <section class="card">
                <div class="card-head"><div class="card-title">字符预算</div><span class="card-sub mono">--max-chars ${C.budget}</span></div>
                <div class="budget">
                  <div class="budget-num"><b>${total.toLocaleString()}</b><span>/ ${C.budget.toLocaleString()} 字符</span></div>
                  <div class="stack">${C.sections.map((s, i) => `<i style="width:${(s.chars / C.budget) * 100}%;background:${CHART[i]}" title="${esc(s.title)}"></i>`).join('')}</div>
                </div>
                ${C.sections.map((s, i) => `<div class="ctx-row"><span class="swatch" style="background:${CHART[i]}"></span><div class="ctx-main"><div>${s.title}${s.truncated ? ` ${App.badge('已截断', 'check', 'xs')}` : ''}</div><div class="mono tert">${s.path}</div></div><span class="mono tert">${s.chars.toLocaleString()}</span></div>`).join('')}
              </section>
              <section class="card">
                <div class="card-head"><div class="card-title">hot.md</div><button type="button" class="link" data-act="open-note" data-id="n6">打开 ›</button></div>
                <div class="pad">
                  <div class="meter-row"><span>38 / 50 行</span><span class="tert">上限可在设置中调整</span></div>
                  <div class="meter"><i style="width:76%"></i></div>
                  <p class="hint">已完成的事项应移出到 Wiki 或 decisions.md；整理时 Agent 会自动精简，超出上限则红线校验失败。</p>
                </div>
              </section>
              <section class="card">
                <div class="card-head"><div class="card-title">读取方</div></div>
                <div class="ctx-row"><span class="osbox sm">${I('sparkles', 13)}</span><div class="ctx-main"><div>ai-memory-wiki Skill</div><div class="tert">Claude Code · Codex · Antigravity · Gemini CLI</div></div>${App.badge('已安装', 'safe', 'xs')}</div>
                <div class="ctx-row"><span class="osbox sm">${I('terminal', 13)}</span><div class="ctx-main"><div class="mono">prism-memory context</div><div class="tert">~/.local/bin/prism-memory</div></div>${App.badge('已安装', 'safe', 'xs')}</div>
              </section>
            </div>
            <section class="card ctx-preview">
              <div class="card-head"><div class="card-title">Agent 将读到</div><span class="card-sub">按顺序拼接 · Markdown</span></div>
              <div class="md ctx-md">${preview.map(([t, b], i) => `<div class="ctx-sec"><div class="ctx-sec-head"><span class="swatch" style="background:${CHART[i]}"></span>${esc(t)}</div>${App.md(b)}</div>`).join('')}</div>
            </section>
          </div>
        </div></div>`;
    }
  };
  App.actions['ctx-project'] = (el) => App.openMenu(el, ['PrismKit', 'gleaning-web', 'Video-Generation', '不指定项目'].map((p) => ({ label: p, on: S.context.project === p, run: () => { S.context.project = p; App.render(); } })));
})();
