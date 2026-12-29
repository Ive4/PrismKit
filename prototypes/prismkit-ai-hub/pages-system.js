// PrismKit AI Hub prototype · Devices, Integrations, Settings, design notes
(() => {
  const { D, S, I, esc } = App;
  const head = (title, sub, actions = '') => `<header class="page-head"><div class="ph-text"><h1>${title}</h1><div class="page-sub">${sub}</div></div><div class="ph-actions">${actions}</div></header>`;
  const setRow = (label, desc, control, extra = '') => `<div class="set-row ${extra}"><div class="set-text"><div class="set-label">${label}</div>${desc ? `<div class="set-desc">${desc}</div>` : ''}</div><div class="set-ctl">${control}</div></div>`;

  // ======================= DEVICES =======================
  const roles = [
    ['node', '节点', '只被主控拉取；不汇聚、不开本地网关'],
    ['master', '主控', '汇聚所有节点的会话，提供本地检索网关'],
    ['multi_master', '多主', '既被拉取也主动拉取，适合两台主力机互备']
  ];
  S.devices.role = S.devices.role || 'multi_master';
  S.devices.relay = S.devices.relay ?? true;

  function devRow(d) {
    const on = App.isOnline(d);
    return `<div class="dev-row ${d.enabled ? '' : 'disabled'}">
      <span class="osbox">${I(App.osIcon(d.os), 17)}</span>
      <div class="dev-main">
        <div class="dev-name">${d.name}${on ? App.badge('在线', 'safe', 'xs dot') : App.badge('离线 3 小时', 'neutral', 'xs dot')}</div>
        <div class="dev-sub">${d.osLabel} · <span class="mono">${d.addr}</span> · ${d.via}</div>
      </div>
      <div class="dev-stat"><b class="num">${d.sessions}</b><span>条会话</span></div>
      <div class="dev-stat"><b>${on ? d.lastSync : '3 小时前'}</b><span>上次同步</span></div>
      ${App.sw(d.enabled, 'dev-toggle', `data-id="${d.id}" title="参与同步"`)}
      <button type="button" class="ibtn" data-act="dev-menu" data-id="${d.id}" data-menu aria-label="更多">${I('more', 16)}</button>
    </div>`;
  }

  function discovery() {
    const sc = S.devices.scanning;
    return `<section class="card">
      <div class="card-head"><div><div class="card-title">附近设备</div><div class="card-sub">${sc ? '正在局域网广播并探测 Tailscale 节点…' : '扫描关闭时不打开 UDP 端口，也不探测 Tailscale'}</div></div><span class="grow"></span>${sc ? '<span class="spin sm"></span>' : ''}<label class="inline-switch">扫描${App.sw(sc, 'scan-toggle')}</label></div>
      ${sc ? D.discovered.map((d) => `<div class="dev-row">
          <span class="osbox">${I(App.osIcon(d.os), 17)}</span>
          <div class="dev-main"><div class="dev-name">${d.name}</div><div class="dev-sub"><span class="mono">${d.addr}</span> · ${d.via} · 节点</div></div>
          ${d.pairing ? `<button type="button" class="btn secondary sm" data-act="pair-open" data-id="${d.id}">配对</button>` : '<span class="tert sm">对方未开启配对</span>'}
        </div>`).join('') : ''}
    </section>`;
  }

  App.pages.devices = {
    render: () => {
      const paired = D.devices.filter((d) => !d.self);
      const self = D.devices.find((d) => d.self);
      return `<div class="page">${head('设备', 'PrismSessionSync v1 · Ed25519 签名请求 · Tailscale / 局域网直连', `<button type="button" class="btn primary" data-act="pair-open">${I('plus', 14)}配对新设备</button>`)}
        <div class="page-body narrow">
          ${App.simBanner('devices')}
          <section class="card">
            <div class="card-head"><div class="card-title">本机角色</div><span class="card-sub">${self.name} · 指纹 <span class="mono">${self.fp}</span></span></div>
            <div class="roles">${roles.map(([id, t, sub]) => `
              <button type="button" class="role ${S.devices.role === id ? 'on' : ''}" data-act="role-set" data-v="${id}">
                <span class="radio ${S.devices.role === id ? 'on' : ''}"></span>
                <span class="role-title">${t}</span><span class="role-sub">${sub}</span>
              </button>`).join('')}</div>
            ${S.devices.role === 'multi_master' ? setRow('转发远端会话', '把从其他设备收到的会话再提供给对端；按上一跳过滤，不会回声', App.sw(S.devices.relay, 'relay-toggle'), 'bt') : ''}
            ${setRow('端口与网卡', `<span class="mono">节点 :37225 · 网关 127.0.0.1:11436 · 绑定 自动（全部网卡）</span>`, '<button type="button" class="btn quiet sm" data-act="settings-jump" data-v="sync">更改 ›</button>', 'bt')}
          </section>
          <section class="card">
            <div class="card-head"><div class="card-title">已配对</div><span class="card-sub">${paired.length} 台 · 增量镜像，每 15 分钟</span><span class="grow"></span><button type="button" class="btn quiet sm" data-act="sync">${I('sync', 13)}全部同步</button></div>
            ${paired.map(devRow).join('')}
          </section>
          ${discovery()}
        </div></div>`;
    }
  };

  function pairSheet(target) {
    App.openSheet(`
      <div class="sheet-head"><div><h3>配对新设备</h3><p>在对方设备的 PrismKit 或 prism-node 中打开「允许配对」，输入其显示的 6 位码</p></div><button type="button" class="btn quiet sm icon" data-act="sheet-close" aria-label="关闭">${I('x', 14)}</button></div>
      <div class="sheet-body form">
        ${target ? `<div class="src-card"><span class="osbox sm">${I(App.osIcon(target.os), 14)}</span><div><div class="src-title">${target.name}</div><div class="src-sub mono">${target.addr} · ${target.via}</div></div>${App.badge('等待配对', 'check', 'xs')}</div>`
          : `<label class="f-label" for="pairHost">地址或配对链接</label><input class="field mono" id="pairHost" placeholder="100.82.14.7:37225 或 prism-node://pair?…" autofocus>`}
        <label class="f-label">配对码</label>
        <div class="code-boxes" id="codeBoxes">${Array.from({ length: 6 }, (_, i) => `<input class="code-box" maxlength="1" inputmode="numeric" data-i="${i}" ${target && i === 0 ? 'autofocus' : ''}>`).join('')}</div>
        <div class="assist info">${I('shield', 14)}<div class="assist-text"><b>首次连接请核对指纹</b><span>配对码 5 分钟内有效，连续输错 5 次失效；之后的每个请求都带 Ed25519 签名与防重放校验。</span></div></div>
      </div>
      <div class="sheet-foot"><span class="grow"></span><button type="button" class="btn quiet" data-act="sheet-close">取消</button><button type="button" class="btn primary" data-act="pair-submit" data-id="${target ? target.id : ''}">配对</button></div>`, 500);
    const boxes = [...document.querySelectorAll('.code-box')];
    boxes.forEach((b, i) => {
      b.addEventListener('input', () => { b.value = b.value.replace(/\D/g, ''); if (b.value && boxes[i + 1]) boxes[i + 1].focus(); });
      b.addEventListener('keydown', (e) => { if (e.key === 'Backspace' && !b.value && boxes[i - 1]) boxes[i - 1].focus(); });
    });
  }

  Object.assign(App.actions, {
    'role-set': (el) => { S.devices.role = el.dataset.v; App.render(); App.toast(`本机角色已切换为「${roles.find((r) => r[0] === el.dataset.v)[1]}」，核心服务已重启`); },
    'relay-toggle': () => { S.devices.relay = !S.devices.relay; App.render(); },
    'scan-toggle': () => { S.devices.scanning = !S.devices.scanning; App.render(); },
    'dev-toggle': (el) => { const d = App.dev(el.dataset.id); d.enabled = !d.enabled; App.render(); },
    'dev-menu': (el) => {
      const d = App.dev(el.dataset.id);
      App.openMenu(el, [
        { label: '立即同步此设备', icon: 'sync', run: () => App.toast(App.isOnline(d) ? `已同步 ${d.name}` : `${d.name} 不可达，稍后自动重试`, App.isOnline(d) ? 'ok' : 'info') },
        { label: '只看此设备的会话', icon: 'chat', run: () => { S.sessions.device = d.id; App.go('sessions'); } },
        { label: '复制指纹', icon: 'copy', run: () => App.toast('已复制指纹') },
        { sep: true },
        { label: '取消配对…', icon: 'trash', danger: true, run: () => App.toast(`已取消与 ${d.name} 的配对`, 'info') }
      ], 'right');
    },
    'pair-open': (el) => pairSheet(el && el.dataset && el.dataset.id ? D.discovered.find((d) => d.id === el.dataset.id) : null),
    'pair-submit': (el) => {
      const code = [...document.querySelectorAll('.code-box')].map((b) => b.value).join('');
      if (code.length < 6) { App.toast('请输入完整的 6 位配对码', 'err'); return; }
      const t = D.discovered.find((d) => d.id === el.dataset.id) || { id: 'new' + Date.now(), name: 'new-node', os: 'linux', addr: document.getElementById('pairHost')?.value || '—', via: 'Tailscale' };
      D.devices.push({ id: t.id, name: t.name, os: t.os, osLabel: t.os === 'macos' ? 'macOS · Apple Silicon' : t.os === 'windows' ? 'Windows 11' : 'Linux', role: 'node', sessions: 0, lastSync: '刚刚', addr: t.addr, via: t.via, fp: 'e2a9 41c0 77d3 0b5f', enabled: true });
      D.discovered = D.discovered.filter((d) => d.id !== t.id);
      App.closeSheet(); App.render(); App.toast(`已与 ${t.name} 配对 · 开始首次同步`);
    },
    'settings-jump': (el) => { S.settings.section = el.dataset.v; App.go('settings'); }
  });

  // ======================= INTEGRATIONS =======================
  const cmdRow = (cmd, desc) => `<div class="cmd-row"><code class="mono">${esc(cmd)}</code><span class="tert">${desc}</span><button type="button" class="ibtn xs" data-act="copy" data-msg="已复制命令" aria-label="复制">${I('copy', 13)}</button></div>`;
  App.pages.integrations = {
    render: () => {
      const on = App.gatewayOn();
      return `<div class="page">${head('接入', '让 Agent 和脚本读取你的会话与记忆 · 只监听本机回环地址')}
        <div class="page-body narrow">
          ${App.simBanner('integrations')}
          <section class="card">
            <div class="card-head"><div class="card-title">本地检索网关</div><span class="grow"></span>${on ? App.badge('运行中', 'safe', 'dot') : App.badge('未开启', 'neutral', 'dot')}</div>
            <div class="gw">
              <div class="gw-addr"><span class="mono">http://127.0.0.1:11436</span><button type="button" class="ibtn xs" data-act="copy" data-msg="已复制网关地址" aria-label="复制">${I('copy', 13)}</button></div>
              <div class="gw-facts"><span>${I('check', 12)}仅回环访问</span><span>${I('check', 12)}拦截跨域 POST</span><span>${I('check', 12)}查询前 1.5s 并发刷新远端</span></div>
              <div class="gw-actions">${on ? `<button type="button" class="btn quiet sm" data-act="toast" data-msg="网关已重启">重启</button><button type="button" class="btn quiet sm" data-act="gateway-stop">停止</button>` : '<button type="button" class="btn primary sm" data-act="gateway-start">启动网关</button>'}</div>
            </div>
          </section>
          <section class="card">
            <div class="card-head"><div class="card-title">命令行工具</div><span class="card-sub">零 MCP 常驻开销</span><span class="grow"></span><button type="button" class="btn quiet sm" data-act="toast" data-msg="已重新安装 2 个命令到 ~/.local/bin">全部重新安装</button></div>
            ${[['prism-sessions', '会话 digest / outline / excerpt / handoff'], ['prism-memory', '记忆 context / search / propose / lint / verify-vault']].map(([n, d]) => `
              <div class="int-row"><span class="osbox sm">${I('terminal', 14)}</span><div class="int-main"><div class="mono">${n}</div><div class="tert">${d}</div></div><span class="mono tert">~/.local/bin/${n}</span>${App.badge('已安装 v1.2.0', 'safe', 'xs')}</div>`).join('')}
          </section>
          <section class="card">
            <div class="card-head"><div class="card-title">Agent Skills</div><span class="card-sub">会话 Skill 全局安装，Wiki Skill 按 Vault 项目级管理</span></div>
            <div class="int-row"><span class="osbox sm">${I('sparkles', 14)}</span><div class="int-main"><div class="mono">ai-session-digest</div><div class="loc"><span class="ok">${I('check', 11)}~/.agents/skills</span><span class="ok">${I('check', 11)}~/.gemini/config/skills</span></div></div>${App.badge('最新', 'safe', 'xs')}</div>
            <div class="int-row"><span class="osbox sm">${I('book', 14)}</span><div class="int-main"><div class="mono">llm-wiki</div><div class="loc"><span class="ok">${I('check', 11)}Vault 项目级 · .agents/skills/llm-wiki/SKILL.md</span></div></div>${App.badge('已同步', 'safe', 'xs')}<button type="button" class="btn secondary sm" data-act="toast" data-msg="已从 ive4/skills 同步到 Vault">同步</button><button type="button" class="btn quiet sm" data-act="settings-jump" data-v="runner">配置 ›</button></div>
          </section>
          <section class="card">
            <div class="card-head"><div class="card-title">试一试</div></div>
            ${cmdRow('prism-sessions digest "多主同步" --days 7 --json', 'L1 摘要')}
            ${cmdRow('prism-sessions handoff darwin:codex:s1 --last-turns 6', 'L3 接力')}
            ${cmdRow('prism-memory context --project PrismKit --max-chars 6000', 'L0 上下文')}
            ${cmdRow('prism-memory propose --kind decision --title "…" --content "…"', '投递收件箱')}
          </section>
        </div></div>`;
    }
  };
  App.actions['gateway-stop'] = () => { App.setSim('stopped'); App.toast('检索网关已停止', 'info'); };

  // ======================= SETTINGS =======================
  const SECTIONS = [
    ['general', '通用', 'gear'], ['sources', '采集与隐私', 'radar'], ['sync', '同步与网络', 'wifi'],
    ['memory', '记忆与知识库', 'book'], ['runner', '整理执行器', 'sparkles'], ['reading', '阅读与导出', 'eye']
  ];
  const sel = (opts, v) => `<select class="field sm">${opts.map((o) => `<option ${o === v ? 'selected' : ''}>${o}</option>`).join('')}</select>`;
  const seg = (opts, v) => `<div class="seg sm">${opts.map((o) => `<button type="button" class="${o === v ? 'on' : ''}" data-act="seg-local">${o}</button>`).join('')}</div>`;
  const sw = (on) => App.sw(on, 'sw-local');

  const settingsBody = {
    general: () => `
      <section class="card">${setRow('启用 AI 中枢', '关闭后停止扫描、同步与网关，已有索引保留', sw(true))}
        ${setRow('全局快捷键', '在任意应用中打开 AI 中枢', `<span class="shortcut">${App.kbd('⌥')}${App.kbd('⌘')}${App.kbd('A')}</span>`, 'bt')}
        ${setRow('命令面板快捷键', '直接打开跨会话与知识库搜索', `<span class="shortcut">${App.kbd('⌥')}${App.kbd('Space')}</span>`, 'bt')}
        ${setRow('打开时显示', '', sel(['概览', '全部会话', '收件箱', '上次所在页面'], '概览'), 'bt')}
        ${setRow('菜单栏显示待处理数', '收件箱待处理与待提交整理会以数字提示', sw(true), 'bt')}</section>`,
    sources: () => `
      <section class="card"><div class="card-head"><div class="card-title">采集的 AI 工具</div><span class="card-sub">只读扫描，不修改任何工具的数据</span></div>
        <div class="tool-grid">${D.tools.map((t) => `<div class="tool-cell ${t.disabled ? 'off' : ''}">${App.tmark(t.id)}<div class="tool-text"><div>${t.name}</div><div class="tert">${t.count ? `${t.count} 条会话` : t.disabled ? '已关闭' : '未发现数据'}</div></div>${App.sw(!t.disabled, 'sw-local')}</div>`).join('')}</div></section>
      <section class="card">${setRow('合并编排器会话', 'T3 Code、Alma 包装的 Codex / Claude 会话合并为一条，保留更完整的回合', sw(true))}
        ${setRow('脱敏密钥与令牌', '索引和跨设备传输前替换 API Key、Token、Base64 大块', sw(true), 'bt')}
        ${setRow('折叠超长工具输出', '保留工具调用摘要，正文不入索引', sw(true), 'bt')}</section>
      <section class="card"><div class="card-head"><div class="card-title">自定义来源</div><span class="grow"></span><button type="button" class="btn quiet sm" data-act="toast" data-msg="已打开文件夹选择器">${I('plus', 13)}添加目录</button></div>
        <div class="int-row"><span class="osbox sm">${I('folder', 14)}</span><div class="int-main"><div class="mono">~/Projects/**/.aider.chat.history.md</div><div class="tert">Aider · Markdown</div></div>${App.sw(false, 'sw-local')}</div>
        <div class="card-head bt"><div class="card-title">排除路径前缀</div></div>
        <div class="pad chips wrap"><span class="fchip mono">~/Work/client-secret/ ${I('x', 11)}</span><span class="fchip mono">/private/tmp/ ${I('x', 11)}</span><input class="field sm mono" placeholder="添加前缀…" style="width:180px"></div></section>`,
    sync: () => `
      <section class="card">${setRow('同步模式', '增量镜像：远端会话缓存到本机；仅实时查询：检索时临时访问远端', seg(['增量镜像', '仅实时查询'], '增量镜像'))}
        ${setRow('自动同步间隔', '', sel(['5 分钟', '15 分钟', '30 分钟', '1 小时', '手动'], '15 分钟'), 'bt')}
        ${setRow('绑定网卡', '节点服务监听的网卡；Tailscale 用户可只绑定 utun', sel(['自动（全部网卡）', 'en0 · 192.168.31.18', 'utun4 · 100.88.2.10 (Tailscale)'], '自动（全部网卡）'), 'bt')}
        ${setRow('节点端口', 'UDP 发现使用 +1 端口', '<input class="field sm mono num-in" value="37225">', 'bt')}
        ${setRow('网关端口', '仅 127.0.0.1', '<input class="field sm mono num-in" value="11436">', 'bt')}</section>`,
    memory: () => `
      <section class="card">${setRow('LLM Wiki Vault', '<span class="mono">~/Documents/Ive4-Vualt</span> · Git gitee/main', '<button type="button" class="btn secondary sm" data-act="toast" data-msg="已打开文件夹选择器">更改…</button>')}
        ${setRow('本机身份', '主力机负责每日与每周整理；辅助机只维护当日 daily', seg(['主力机', '辅助机'], '主力机'), 'bt')}
        ${setRow('设备 ID', '写入 daily 的 device_id', '<input class="field sm mono" value="mbp-m4pro" style="width:150px">', 'bt')}
        ${setRow('hot.md 行数上限', '超过上限时红线校验失败', '<span class="stepper"><button type="button" class="ibtn xs" data-act="toast" data-msg="上限 49 行">−</button><b class="num">50</b><button type="button" class="ibtn xs" data-act="toast" data-msg="上限 51 行">+</button></span>', 'bt')}
        ${setRow('启动时自动刷新索引', '', sw(true), 'bt')}</section>`,
    runner: () => `
      <section class="card">
        <div class="card-head"><div class="card-title">执行器与定时整理</div></div>
        ${setRow('执行器', '复用本机已登录的 CLI，PrismKit 不内置任何模型 API', seg(['Claude Code', 'Codex', 'Antigravity (agy)', '自定义'], 'Claude Code'))}
        <div class="pad bt"><div class="f-label">实际命令</div><code class="mono code-line">claude -p - --add-dir ~/Documents/Ive4-Vualt</code></div>
        ${setRow('定时整理', '主力机每天 22:30 运行今日整理，每周日 21:00 运行每周升维', sw(true), 'bt')}
        ${setRow('每日整理时间', '到达设定时间后 5 分钟窗口内触发一次', '<input type="time" class="field sm mono" value="22:30">', 'bt')}
        ${setRow('每周升维时间', '选择执行星期与时间', `<span style="display:flex;gap:8px;align-items:center">${sel(['周日','周一','周二','周三','周四','周五','周六'],'周日')}<input type="time" class="field sm mono" value="21:00"></span>`, 'bt')}
        ${setRow('整理后自动提交', '红线通过后自动提交；关闭时停在「审阅并提交」等待确认', sw(false), 'bt')}
        ${setRow('提交后推送到远端', '', sw(false), 'bt')}
      </section>
      <section class="card">
        <div class="card-head"><div class="card-title">Wiki 整理 Skill（Vault 项目级）</div><span class="card-sub">同步到当前 Vault 的 .agents/skills/，不会写入全局 Skill 目录</span></div>
        ${setRow('llm-wiki', '<span class="mono">.agents/skills/llm-wiki/SKILL.md</span>', `${App.badge('已同步', 'safe', 'xs')} <button type="button" class="btn quiet sm" data-act="toast" data-msg="已打开 SKILL.md">打开 SKILL.md</button>`)}
        <div class="pad bt"><div class="f-label">Skill 仓库来源</div><input class="field sm mono" value="ive4/skills" style="width:100%"></div>
        <div class="pad bt"><div class="f-label">Skill 名称</div><div style="display:flex;gap:8px;align-items:center"><input class="field sm mono" value="llm-wiki" style="flex:1"><button type="button" class="btn secondary sm" data-act="toast" data-msg="发现 3 个 Skill">扫描仓库</button><button type="button" class="btn primary sm" data-act="toast" data-msg="已同步到 Vault .agents/skills/">同步到 Vault</button></div></div>
        <div class="pad bt"><div class="f-label">自定义本地 Wiki Skill</div><div style="display:flex;gap:8px;align-items:center"><input class="field sm mono" placeholder="选择或输入本地 SKILL.md / 目录路径" style="flex:1"><button type="button" class="btn secondary sm" data-act="toast" data-msg="已打开文件选择器">选择…</button></div></div>
      </section>`,
    reading: () => `
      <section class="card">${setRow('默认渲染 Markdown', '关闭则显示原文', sw(true))}
        ${setRow('默认展开工具调用', '', sw(false), 'bt')}
        ${setRow('接力 Prompt 默认轮数', '「接力」菜单的默认范围', sel(['近 3 轮', '近 6 轮', '近 10 轮', '全部'], '近 6 轮'), 'bt')}
        ${setRow('Markdown 导出包含工具摘要', '', sw(true), 'bt')}</section>`
  };

  App.pages.settings = {
    render: () => `<div class="page">${head('设置', 'AI 中枢 · 会话、记忆与设备共用一套设置')}
      <div class="settings">
        <nav class="set-nav">${SECTIONS.map(([id, l, ic]) => `<button type="button" class="set-nav-item ${S.settings.section === id ? 'on' : ''}" data-act="set-section" data-v="${id}">${I(ic, 15)}${l}</button>`).join('')}
          <div class="set-nav-foot"><button type="button" class="link sm" data-act="toast" data-msg="已打开数据目录">打开数据目录</button><button type="button" class="link sm" data-act="toast" data-msg="核心服务已重启">重启核心服务</button></div>
        </nav>
        <div class="set-body"><h2 class="set-title">${SECTIONS.find((s) => s[0] === S.settings.section)[1]}</h2>${settingsBody[S.settings.section]()}</div>
      </div></div>`
  };

  Object.assign(App.actions, {
    'set-section': (el) => { S.settings.section = el.dataset.v; App.render(); },
    'sw-local': (el) => { const on = !el.classList.contains('on'); el.classList.toggle('on', on); el.setAttribute('aria-checked', String(on)); },
    'seg-local': (el) => el.parentElement.querySelectorAll('button').forEach((b) => b.classList.toggle('on', b === el))
  });

  // ======================= DESIGN NOTES =======================
  App.notesHTML = () => `
    <section><h3>为什么重做</h3>
      <p>记忆已经从会话窗口里的一个工具栏按钮，长成了独立的系统：收件箱、整理、红线校验、上下文注入。旧窗口的侧栏是「会话筛选器」，进入记忆、设备、设置都要先离开会话再「返回」，两套功能互相挤占。</p>
      <p>新版把窗口定义为 <b>AI 中枢</b>：侧栏只做导航，会话与记忆是平级的一等公民，并且明确它们之间的数据流向。</p></section>
    <section><h3>核心闭环</h3>
      <ol class="flow-list"><li><b>采集</b> 13 个工具 × 多台设备，只读扫描</li><li><b>会话</b> 检索、阅读、接力，<em>提炼到记忆</em></li><li><b>收件箱</b> Agent 投递的候选记忆，整理前可编辑或忽略</li><li><b>整理</b> 原料包 → Agent 编译 → 红线 → 审阅提交</li><li><b>知识库 / 上下文</b> Vault 浏览、体检，以及 Agent 实际读到的 L0</li></ol>
      <p>每一跳都可以反向追溯：笔记显示来源会话，收件箱条目链接回会话，会话显示自己是否已整理。</p></section>
    <section><h3>信息架构对照</h3>
      <table><thead><tr><th>旧位置</th><th>新位置</th></tr></thead><tbody>
        <tr><td>侧栏：时间 / 设备 / 工具筛选</td><td>会话列表头部的分段与筛选菜单</td></tr>
        <tr><td>底栏图标 → AI 记忆（4 个标签）</td><td>侧栏「记忆」组：收件箱 / 知识库 / 整理 / 上下文</td></tr>
        <tr><td>记忆 · 概览与健康</td><td>KPI 进入「概览」流水线；体检并入知识库</td></tr>
        <tr><td>记忆 · 变更与红线</td><td>「整理」第 3、4 步</td></tr>
        <tr><td>底栏图标 → 设备管理</td><td>侧栏「设备」，角色选择上移</td></tr>
        <tr><td>设置 · 网关与 CLI</td><td>侧栏「接入」（状态 + 安装）与设置·同步</td></tr>
        <tr><td>悬停状态气泡</td><td>侧栏底部常驻状态行，点击展开</td></tr>
      </tbody></table></section>
    <section><h3>快捷键</h3>
      <div class="kv notes-kv"><span>⌘K</span><span>命令面板：会话 + 知识库 + 命令</span><span>⌘1 – ⌘6</span><span>概览 / 会话 / 收件箱 / 知识库 / 整理 / 上下文</span><span>⌘F</span><span>聚焦当前页搜索</span><span>⌘R</span><span>立即同步</span><span>⌘,</span><span>设置</span><span>J / K</span><span>列表上下切换</span><span>X / A</span><span>收件箱：忽略 / 归档</span></div></section>
    <section><h3>状态覆盖</h3><p>顶栏可切换：正常、节点离线（缓存标记 + 横幅）、网关未开（CLI 回退提示）、整理中（侧栏进度、概览进度条、实时日志）、首次使用（Vault 连接引导，会话仍可用）。浅色 / 深色全部页面对齐。</p></section>
    <section><h3>需要后端配合</h3>
      <ul class="needs">
        <li><b>会话整理状态</b>：由日水位线 + 收件箱 <code>session_global_id</code> 推导「未整理 / 已提炼 / 已整理」，列表需批量返回。</li>
        <li><b>收件箱编辑</b>：新增 <code>inbox update</code>（标题、内容、类型、目标）。</li>
        <li><b>相似词条提示</b>：投递时用 FTS 对标题做相似检索，写入 <code>similar_path</code>。</li>
        <li><b>整理记录</b>：<code>runs/</code> 目录已有日志，需要列表接口（时间、执行器、结果、提交）。</li>
        <li><b>定时整理</b>：主力机 22:30 / 周日 21:00，新增调度配置。</li>
        <li><b>命令面板</b>：会话与 Vault 两个 FTS 索引并行查询后在客户端合并。</li>
      </ul></section>
    <section><h3>落地到 SwiftUI</h3>
      <ul class="needs">
        <li><code>AISessionWorkbenchView</code> 拆成导航壳 + 会话页；侧栏改为 <code>PrismSidebarRow</code> 导航。</li>
        <li><code>AIMemoryWorkbenchView</code> 的 4 个标签拆为 4 个独立页面视图。</li>
        <li><code>AISessionInWindowSettingsView</code> 的标签改为设置页内二级导航，新增「通用」「整理执行器」。</li>
        <li><code>AISessionDeviceManagerView</code> 并入设备页，角色选择从设置移入。</li>
        <li>沿用 Warm Graphite 令牌与 <code>.prism(...)</code> 按钮；不引入新颜色，图表色仅用于上下文预算条。</li>
      </ul></section>`;
})();
