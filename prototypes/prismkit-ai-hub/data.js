// PrismKit AI Hub prototype · realistic mock data (mirrors AISession / AIMemory models)
window.PK_DATA = (() => {
  const tools = [
    { id: 'antigravity', name: 'Antigravity', mark: 'AG', count: 58 },
    { id: 'claude', name: 'Claude Code', mark: 'CC', count: 41 },
    { id: 'codex', name: 'Codex', mark: 'CX', count: 37 },
    { id: 't3code', name: 'T3 Code', mark: 'T3', count: 19 },
    { id: 'gemini', name: 'Gemini CLI', mark: 'GM', count: 12 },
    { id: 'cursor', name: 'Cursor', mark: 'CU', count: 9 },
    { id: 'opencode', name: 'OpenCode', mark: 'OC', count: 8 },
    { id: 'alma', name: 'Alma', mark: 'AL', count: 6 },
    { id: 'hermes', name: 'Hermes', mark: 'HM', count: 4 },
    { id: 'windsurf', name: 'Windsurf', mark: 'WS', count: 0, disabled: true },
    { id: 'pi', name: 'Pi', mark: 'PI', count: 0 },
    { id: 'amp', name: 'Amp', mark: 'AM', count: 0 },
    { id: 'aider', name: 'Aider', mark: 'AD', count: 0, disabled: true }
  ];

  const devices = [
    { id: 'mbp', name: 'mbp-m4pro', os: 'macos', osLabel: 'macOS 27.2 · Apple M4 Pro', role: 'multi_master', self: true, sessions: 139, lastSync: '刚刚', addr: '本机', fp: '9f3c a1e0 77b2 4d1e', enabled: true },
    { id: 'studio', name: 'ive4-studio', os: 'windows', osLabel: 'Windows 11 · RTX 4090', role: 'node', sessions: 41, lastSync: '2 分钟前', addr: '100.82.14.7:37225', via: 'Tailscale', fp: '51d0 8e2a c4f9 1b3d', enabled: true },
    { id: 'vps', name: 'vps-tokyo', os: 'linux', osLabel: 'Ubuntu 24.04 · 2 vCPU', role: 'node', sessions: 14, lastSync: '6 分钟前', addr: '100.101.3.22:37225', via: 'Tailscale', fp: 'c7e1 03ab 9d42 ee10', enabled: true }
  ];

  const discovered = [
    { id: 'mini', name: 'ive4-mini', os: 'macos', addr: '192.168.31.42:37225', via: '局域网', pairing: true, role: 'node' },
    { id: 'office', name: 'office-pc', os: 'windows', addr: '100.77.9.31:37225', via: 'Tailscale', pairing: false, role: 'node' }
  ];

  const sessions = [
    { id: 's1', title: '多主同步去回声：origin_via_node_id 与单调 upsert', tool: 'codex', via: 't3code', device: 'mbp', project: 'PrismKit', branch: 'main', day: 0, time: '21:12', turns: 12, models: ['gpt-5.3-codex'], distill: 'proposed', proposed: ['ib1'],
      files: ['clients/prism-node/internal/store/store.go', 'clients/prism-node/internal/store/migrate.go', 'clients/prism-node/internal/hub/hub.go', 'clients/prism-node/internal/hub/hub_test.go', 'clients/prism-node/internal/config/config.go', 'docs/superpowers/specs/2026-12-29-prismnode-unified-multimaster-design.md'],
      snippet: 'A↔B 互拉会把 C 的会话来回弹。新增 origin_via_node_id，只有内容真正变新才推进 synced_at_ms。' },
    { id: 's2', title: 'AI 中枢 UI 重新设计原型', tool: 'antigravity', device: 'mbp', project: 'PrismKit', branch: 'main', day: 0, time: '21:51', turns: 1, models: ['claude-opus-5.5'], distill: 'pending', proposed: [],
      files: ['prototypes/prismkit-ai-hub/index.html'], snippet: 'AI 会话和记忆功能在不断完善，整个 UI 要重新设计整理，先出原型。' },
    { id: 's3', title: 'Windows 下 Tailscale CLI 与 userspace 检测修复', tool: 'claude', device: 'studio', project: 'PrismKit', branch: 'main', day: 0, time: '19:40', turns: 9, models: ['claude-sonnet-5'], distill: 'proposed', proposed: ['ib2'],
      files: ['clients/prism-node/internal/protocol/tailscale_windows.go', 'clients/prism-node/internal/protocol/tailscale.go'], snippet: 'tailscale.exe 不在 PATH 时读取注册表安装路径，并识别 userspace-networking 模式。' },
    { id: 's4', title: 'Gio 设备页重构 views_devices.go', tool: 'opencode', device: 'studio', project: 'PrismKit', branch: 'main', day: 0, time: '17:05', turns: 6, models: ['kimi-k3'], distill: 'pending', proposed: [],
      files: ['clients/prism-node/ui/views_devices.go', 'clients/prism-node/ui/views_sessions.go', 'clients/prism-node/ui/theme.go'], snippet: '把设备页拆成已注册 / 附近设备两段，扫描按钮改成蓝牙式开关。' },
    { id: 's5', title: 'SQLite 批量加载会话 · GlobalID 去重', tool: 'codex', device: 'mbp', project: 'PrismKit', branch: 'main', day: 0, time: '15:22', turns: 14, models: ['gpt-5.3-codex'], distill: 'distilled', proposed: [],
      files: ['clients/prism-node/internal/store/store.go'], snippet: '分块 500 行提交，GlobalID 在内存里去重后再批量 upsert，冷启动从 9.2s 降到 1.4s。' },
    { id: 's6', title: 'Wan 2.2 5B 官方模板图端口追踪', tool: 'gemini', device: 'studio', project: 'Video-Generation', branch: '—', day: 1, time: '23:10', turns: 8, models: ['gemini-3-pro'], distill: 'proposed', proposed: ['ib6'],
      files: ['Learning/01-Projects/Video-Generation/Progress.md'], snippet: 'KSampler 的 latent 来自 EmptyHunyuanLatentVideo，帧数必须是 4n+1。' },
    { id: 's7', title: 'gleaning-web release.yml 发布流程', tool: 'claude', device: 'mbp', project: 'gleaning-web', branch: 'main', day: 1, time: '20:45', turns: 11, models: ['claude-sonnet-5'], distill: 'distilled', proposed: [],
      files: ['.github/workflows/release.yml', 'scripts/publish.ts'], snippet: '发布前必须跑 npm run check && npm test，产物上传到 Release 后再通知更新服务。' },
    { id: 's8', title: 'AIMemory verify-vault 红线规则实现', tool: 'antigravity', device: 'mbp', project: 'PrismKit', branch: 'main', day: 1, time: '16:30', turns: 18, models: ['claude-opus-5.5'], distill: 'distilled', proposed: [],
      files: ['Sources/PrismKit/AIMemory/AIMemoryVaultEngine.swift', 'Tests/PrismKitTests/AIMemoryTests.swift'], snippet: '00-Raw 只读、Learning 受保护、reviewed 仅追加、hot.md 行数上限、log.md 仅追加。' },
    { id: 's9', title: 'VPS nginx 反代与证书续期', tool: 'claude', device: 'vps', project: 'gleaning-web', branch: 'main', day: 2, time: '22:14', turns: 7, models: ['claude-sonnet-5'], distill: 'pending', proposed: [],
      files: ['/etc/nginx/sites-available/gleaning.conf'], snippet: 'certbot renew 的 deploy-hook 里 reload nginx，避免证书更新后仍使用旧证书。' },
    { id: 's10', title: '扫码互传 #k= E2EE + 6 位 PIN 审批', tool: 'codex', via: 'alma', device: 'mbp', project: 'PrismKit', branch: 'main', day: 2, time: '14:02', turns: 16, models: ['gpt-5.3-codex'], distill: 'distilled', proposed: [],
      files: ['Sources/PrismKit/Clipboard/PhoneShareCrypto.swift', 'Sources/PrismKit/Clipboard/ClipboardPhoneShare.swift'], snippet: '密钥放在 URL fragment（#k=），不经过服务器；PIN 校验后 Mac 端弹审批。' },
    { id: 's11', title: '状态栏网速三位数显示', tool: 'cursor', device: 'mbp', project: 'PrismKit', branch: 'main', day: 3, time: '11:30', turns: 5, models: ['cursor-fast'], distill: 'distilled', proposed: [],
      files: ['Sources/PrismKit/Status/NetworkSpeedItem.swift'], snippet: '固定 3 位有效数字，单位自动进位，等宽数字避免状态栏抖动。' },
    { id: 's12', title: 'Hermes 会话适配器 JSONL 解析', tool: 'hermes', device: 'studio', project: 'PrismKit', branch: 'main', day: 3, time: '09:48', turns: 4, models: ['hermes-4'], distill: 'pending', proposed: [],
      files: ['clients/prism-node/internal/adapters/hermes.go'], snippet: 'Hermes 的 sessions 目录混合 JSON 与 JSONL，按首字符判断格式。' }
  ];

  const turns = {
    s1: [
      { i: 8, time: '20:41', user: '多主模式下 A↔B 互拉，会不会把 C 的会话来回弹？帮我在 store 里加防回声。',
        assistant: '会。现在 `changes` 只按 `synced_at_ms > since` 选行：B 从 A 拉到 C 的会话后，A 再从 B 拉时又会拿回来，而且每次 upsert 都推进 `synced_at_ms`，形成回声。\n\n方案分两层：\n- **上一跳过滤**：新增 `origin_via_node_id`，`include_remote=1` 时排除 `node_id` 或 `origin_via_node_id` 等于请求方的行。\n- **单调写入**：只有内容真正变新才推进 `synced_at_ms`，相同或更旧的数据直接 no-op。',
        tools: ['read internal/store/store.go', 'read internal/hub/hub.go', 'grep "synced_at_ms" -r internal/'] },
      { i: 9, time: '20:48', user: '可以，先改 schema 和 UpsertSessions。',
        assistant: '已加列并迁移：\n```sql\nALTER TABLE sessions ADD COLUMN origin_via_node_id TEXT NOT NULL DEFAULT \'\';\n```\n`UpsertSessions(sessions, viaNodeID)` 现在比较 `(updated_at_ms, turn_count)` 与内容指纹：更旧跳过，相同 no-op，只有更新时写入，并把 `synced_at_ms` 推到 `max(now, prevMax+1)`。',
        tools: ['edit internal/store/store.go', 'edit internal/store/migrate.go', 'run go build ./... → exit 0'] },
      { i: 10, time: '20:57', user: '补一个 C→A↔B→D→A 的环形测试。',
        assistant: '新增 `TestMultiMasterCycleConverges`：4 个内存节点环形互拉 5 轮，断言每个节点会话数稳定为 3，`synced_at_ms` 第 2 轮后不再推进。\n```bash\ngo test ./internal/hub -run MultiMaster -count=1\nok   prism-node/internal/hub   0.412s\n```',
        tools: ['edit internal/hub/hub_test.go', 'run go test ./internal/hub -run MultiMaster → exit 0'] },
      { i: 11, time: '21:05', user: '把这个约定记到记忆里，后面改同步逻辑都要遵守。',
        assistant: '已通过 `prism-memory propose --kind decision` 投递到收件箱，标题「prism-node 多主同步用 origin_via_node_id 防回声」，建议合入 `20-Memory/decisions.md`。',
        tools: ['run prism-memory propose --kind decision … → ok'] },
      { i: 12, time: '21:12', user: '顺手更新 spec 第 4 节。',
        assistant: '已更新 `2026-12-29-prismnode-unified-multimaster-design.md` 第 4 节，补充过滤规则和传递收敛示例（C → A ↔ B → D → A）。',
        tools: ['edit docs/superpowers/specs/2026-12-29-prismnode-unified-multimaster-design.md'] }
    ]
  };

  const inbox = [
    { id: 'ib1', kind: 'decision', title: 'prism-node 多主同步用 origin_via_node_id 防回声', status: 'pending', by: 'codex', created: '今天 21:05', project: 'PrismKit', session: 's1', target: '20-Memory/decisions.md',
      content: '多主拓扑下 sessions 表记录上一跳 origin_via_node_id；/v1/sessions/changes 带 include_remote=1 时，排除 node_id 或 origin_via_node_id 等于请求方的行。synced_at_ms 只在内容真正变新时推进，保证环形拓扑有限步收敛。',
      why: '三台机器互拉验证后确认的约定，后续改同步逻辑必须遵守' },
    { id: 'ib2', kind: 'troubleshooting', title: 'Windows 上 tailscale.exe 不在 PATH 时的检测回退', status: 'pending', by: 'claude', created: '今天 19:36', project: 'PrismKit', session: 's3', target: '10-Wiki/Tools/Tailscale.md',
      content: '先查 PATH，再读 HKLM\\SOFTWARE\\Tailscale IPN 的 InstallDir；userspace-networking 模式下 tailscale status --json 的 TUN 为 false，需改用 100.x 地址直连。',
      why: 'ive4-studio 上踩坑 40 分钟' },
    { id: 'ib3', kind: 'fact', title: 'PrismKit SwiftUI 视图禁止 @State', status: 'pending', by: 'antigravity', created: '今天 16:12', project: 'PrismKit', session: 's8', target: '10-Wiki/Projects/PrismKit.md',
      content: '只装 Command Line Tools 时缺少 SwiftUI 宏插件，视图状态一律用 @StateObject / @ObservedObject / Binding，悬停用 HoverReader。',
      why: '仓库 AGENTS.md 约定，AI 经常违反' },
    { id: 'ib4', kind: 'concept', title: 'FTS5 中文检索：CJK 连续字符展开为 bigram', status: 'pending', by: 'codex', created: '今天 15:20', project: 'PrismKit', session: 's5', target: '10-Wiki/Concepts/SQLite-FTS5-CJK.md', similar: 'n2',
      content: 'unicode61 分词器不切中文，索引和查询时都把汉字、假名、谚文连续串展开为重叠二元组；单字查询退化为转义 LIKE。',
      why: '与已有词条高度相似，建议合并' },
    { id: 'ib5', kind: 'idea', title: '会话详情里直接「提炼到记忆」', status: 'pending', by: 'antigravity', created: '今天 21:40', project: 'PrismKit', session: 's2', target: '',
      content: '在会话详情和单轮对话上提供提炼入口，预填标题、正文与来源会话，减少手动 propose。', why: '' },
    { id: 'ib6', kind: 'entity', title: 'Wan 2.2 5B · ComfyUI 官方模板', status: 'pending', by: 'gemini', created: '昨天 23:08', project: 'Video-Generation', session: 's6', target: '10-Wiki/Tools/ComfyUI.md',
      content: '官方模板使用 EmptyHunyuanLatentVideo 生成 latent，帧数必须为 4n+1；5B 模型在 48GB 统一内存上 720p 可跑 81 帧。', why: 'VG-02 课程前置知识' },
    { id: 'ib7', kind: 'fact', title: 'gleaning-web 发布前必须跑 check + test', status: 'applied', by: 'claude', created: '昨天 20:40', project: 'gleaning-web', session: 's7', target: '10-Wiki/Projects/gleaning-web.md',
      content: 'npm run check && npm test && npm run build 全绿后才允许触发 release.yml。', why: '' },
    { id: 'ib8', kind: 'idea', title: '状态栏网速支持四位数', status: 'discarded', by: 'cursor', created: '12-26 11:28', project: 'PrismKit', session: 's11', target: '',
      content: '可选显示四位有效数字。', why: '' }
  ];

  const kinds = {
    fact: '事实/偏好', decision: '架构决策', troubleshooting: '踩坑排障', idea: '灵感', concept: '概念原理', entity: '工具/实体'
  };

  const layers = [
    { id: 'wiki', label: 'Wiki', dir: '10-Wiki', count: 186, folders: [['Concepts', 64], ['Tools', 48], ['Projects', 22], ['Troubleshooting', 52]] },
    { id: 'memory', label: 'Memory', dir: '20-Memory', count: 9 },
    { id: 'learning', label: 'Learning', dir: 'Learning', count: 71, guard: '受保护' },
    { id: 'raw', label: 'Raw', dir: '00-Raw', count: 38, guard: '只读' },
    { id: 'templates', label: 'Templates', dir: '90-Templates', count: 8 }
  ];

  const notes = [
    { id: 'n1', path: '20-Memory/decisions.md', title: '架构决策（ADR）', layer: 'memory', type: 'memory-decisions', confidence: 'high', reviewed: false, updated: '12-28', lines: 142, inLinks: 12, outLinks: 18, sources: ['s8', 's10'],
      snippet: 'ADR-014 扫码互传密钥放在 URL fragment；ADR-015 AI 会话统一由 prism-node 引擎承载…',
      body: '## ADR-015 · AI 会话统一由 prism-node 引擎承载\n- **状态**：已采纳（2026-12-29）\n- **背景**：Swift 与 Go 两套实现导致适配器重复、Windows/Linux 缺少主控能力。\n- **决定**：`clients/prism-node` 作为唯一跨平台引擎，PrismKit.app 只做薄壳。\n- **影响**：见 [[PrismNode 多主同步]]、[[Ed25519 请求签名与防重放]]。\n\n## ADR-014 · 扫码互传密钥放在 URL fragment\n- **决定**：`#k=` 片段不发往服务器，配合 6 位 PIN 与 Mac 端审批。\n- **来源**：会话「扫码互传 #k= E2EE + 6 位 PIN 审批」。' },
    { id: 'n2', path: '10-Wiki/Concepts/SQLite-FTS5-CJK.md', title: 'SQLite FTS5 中文 bigram 检索', layer: 'wiki', folder: 'Concepts', type: 'concept', confidence: 'high', reviewed: true, updated: '12-24', lines: 86, inLinks: 5, outLinks: 3, sources: ['s5'],
      snippet: 'unicode61 不切分中文；索引与查询两侧对 CJK 连续串做重叠二元组展开…',
      body: '## 要点\n- `unicode61` 分词器把连续汉字视为一个 token，子串查询无法命中。\n- 索引与查询两侧都把 CJK 连续串展开为**重叠二元组**：`多主同步` → `多主 主同 同步`。\n- 单字查询退化为转义后的 `LIKE`。\n\n## 实现\n```sql\nCREATE VIRTUAL TABLE sessions_fts USING fts5(\n  global_id UNINDEXED, title, project_name, content,\n  tokenize = \'unicode61\'\n);\n```\n\n## 关联\n[[PrismKit]] · [[prism-node]] · [[AI Sessions Hub]]' },
    { id: 'n3', path: '10-Wiki/Tools/Tailscale.md', title: 'Tailscale', layer: 'wiki', folder: 'Tools', type: 'entity', confidence: 'medium', reviewed: false, updated: '12-20', lines: 54, inLinks: 7, outLinks: 4, sources: ['s3'],
      snippet: 'WireGuard 组网；prism-node 通过 tailscale status --json 发现在线节点…',
      body: '## 用途\nprism-node 的跨网段直连通道；Opt-in 发现时读取 `tailscale status --json` 并探测 `/v1/health`。\n\n## 注意\n- macOS 使用 App Store 版本时 CLI 路径在 `/Applications/Tailscale.app/Contents/MacOS/Tailscale`。\n- Windows 安装目录见注册表 `InstallDir`。' },
    { id: 'n4', path: '10-Wiki/Concepts/Ed25519-请求签名.md', title: 'Ed25519 请求签名与防重放', layer: 'wiki', folder: 'Concepts', type: 'concept', confidence: 'high', reviewed: true, updated: '12-28', lines: 71, inLinks: 4, outLinks: 2, sources: ['s1'],
      snippet: 'prism-auth:v1 规范串 + 时间戳 ±60s + 120s nonce 缓存…',
      body: '## 规范签名串\n```text\nprism-auth:v1\\n<METHOD>\\n<TARGET>\\n<timestamp>\\n<nonce>\n```\n- 时间戳偏差 ≤ 60s，nonce 120 秒内不得复用。\n- 节点 ID = `SHA256(pub)[0..16]` 的小写十六进制。' },
    { id: 'n5', path: '10-Wiki/Projects/PrismKit.md', title: 'PrismKit', layer: 'wiki', folder: 'Projects', type: 'project', confidence: 'high', reviewed: false, updated: '12-29', lines: 118, inLinks: 21, outLinks: 26, sources: ['s2', 's8'],
      snippet: 'macOS 14+ 菜单栏效率套件；Warm Graphite 设计系统；SwiftPM + CLT 构建…',
      body: '## 概述\nmacOS 14+ 菜单栏效率套件，SwiftPM 构建，仅需 Command Line Tools。\n\n## 约定\n- 视图不使用 `@State`。\n- Bundle ID 保持 `io.github.lingcore.winshun`。\n- 相关：[[ShunSync 协议]] · [[SQLite FTS5 中文 bigram 检索]]' },
    { id: 'n6', path: '20-Memory/hot.md', title: '近期动态缓存（Hot Memory）', layer: 'memory', type: 'memory-hot', confidence: 'high', reviewed: false, updated: '12-29', lines: 38, inLinks: 2, outLinks: 6, sources: [],
      snippet: '当前推进焦点：PrismKit 实测验收、Video Generation 通关 VG-01…',
      body: '## 当前推进焦点\n- [ ] **PrismKit · 实测验收**：网速三位数、设置中心 13 个页签、扫码互传\n- [ ] **Video Generation · 通关 VG-01**：固定镜头纸船顺流而下\n- [ ] **Video Generation · 启动 VG-02**：Wan 2.2 5B 模板图\n\n## 待确认\n- 无' },
    { id: 'n7', path: '20-Memory/profile.md', title: '个人技术画像与环境配置', layer: 'memory', type: 'memory-profile', confidence: 'high', reviewed: true, updated: '12-05', lines: 64, inLinks: 3, outLinks: 2, sources: [],
      snippet: '默认中文交流，代码标识符保留英文；主力机 macOS 27.2 · M4 Pro · 48GB…',
      body: '## 工作流与沟通约定\n- 默认中文交流，代码标识符与专有名词保留英文原文。\n- 主力机 macOS 27.2 · Apple M4 Pro · 48 GB。\n- 知识管理：Obsidian（Vault 根目录）。' },
    { id: 'n8', path: '20-Memory/devices.md', title: '多设备清单与同步约定', layer: 'memory', type: 'memory-devices', confidence: 'medium', reviewed: false, updated: '12-05', lines: 47, inLinks: 2, outLinks: 1, sources: [],
      snippet: 'mbp-m4pro 主力机负责 daily 22:30 与 weekly 周日 21:00…',
      body: '## 设备总览\n- `mbp-m4pro` · 主力机 · 负责 daily (22:30) 与 weekly (周日 21:00)\n- 其他设备仅维护当日 daily' },
    { id: 'n9', path: 'Learning/01-Projects/Video-Generation/Progress.md', title: 'Video Generation · 进度', layer: 'learning', type: 'learning-progress', confidence: 'high', reviewed: true, updated: '12-15', lines: 92, inLinks: 6, outLinks: 9, sources: ['s6'],
      snippet: 'VG-01 固定镜头纸船顺流而下首轮练习；VG-02 Wan 2.2 5B 模板图…',
      body: '## 进度\n- VG-01 · 视频基础 · 进行中\n- VG-02 · ComfyUI 图 · 未开始\n\n> Learning/ 目录受保护：整理时禁止删除或重命名。' },
    { id: 'n10', path: '10-Wiki/Troubleshooting/macOS-重签名后授权丢失.md', title: 'macOS 重签名后辅助功能授权丢失', layer: 'wiki', folder: 'Troubleshooting', type: 'troubleshooting', confidence: 'low', reviewed: false, updated: '12-11', lines: 33, inLinks: 1, outLinks: 1, sources: [],
      snippet: '签名证书名称变化会让 TCC 认为是新应用，需保持 WinShun Development…',
      body: '## 现象\n重新签名后辅助功能、屏幕录制授权失效。\n\n## 原因（待复核）\nTCC 以签名要求识别应用，证书名称变化即视为新应用。' },
    { id: 'n11', path: '00-Raw/clippings/2026-12-27-karpathy-llm-wiki.md', title: 'Karpathy · LLM Wiki 架构', layer: 'raw', type: 'clipping', confidence: '', reviewed: false, updated: '12-27', lines: 210, inLinks: 0, outLinks: 0, sources: [],
      snippet: '原始剪藏，尚未摄入 Wiki…', body: '> 00-Raw/ 为只读原料区，整理时只能读取，不能修改、删除或重命名。\n\n原始剪藏正文（210 行）。' }
  ];

  const lint = {
    checked: '今天 21:40', health: 'warning',
    groups: [
      { key: 'broken', title: '失效双向链接', sev: 'danger', items: [['10-Wiki/Projects/PrismKit.md', '[[ShunSync 协议]] 不存在'], ['20-Memory/hot.md', '[[Curriculum/02-ComfyUI-Graph]] 不存在']] },
      { key: 'raw', title: '未摄入 00-Raw/', sev: 'check', items: [['00-Raw/clippings/2026-12-27-karpathy-llm-wiki.md', ''], ['00-Raw/inbox/2026-12-28-wan22-notes.md', '']] },
      { key: 'orphan', title: '孤立 Wiki 词条', sev: 'check', items: [['10-Wiki/Tools/Hermes.md', '无反链'], ['10-Wiki/Concepts/Okabe-Ito-配色.md', '无反链'], ['10-Wiki/Tools/aria2.md', '无反链']] },
      { key: 'unindexed', title: '未收录到 index.md', sev: 'check', items: [['10-Wiki/Concepts/Ed25519-请求签名.md', '']] },
      { key: 'fm', title: 'Frontmatter 不完整', sev: 'check', items: [['10-Wiki/Tools/aria2.md', '缺少 updated、confidence']] },
      { key: 'lowconf', title: '低置信度待复核', sev: 'info', items: [['10-Wiki/Troubleshooting/macOS-重签名后授权丢失.md', 'confidence: low']] },
      { key: 'hot', title: 'hot.md 行数', sev: 'safe', items: [] }
    ]
  };

  const distill = {
    watermark: '昨天 22:30', undistilled: 23, rawPending: 2,
    runners: [['claude', 'Claude Code', 'claude -p - --add-dir ~/Documents/Ive4-Vualt'], ['codex', 'Codex', 'codex exec -C ~/Documents/Ive4-Vualt -'], ['agy', 'Antigravity (agy)', 'agy --mode accept-edits --add-dir ~/Documents/Ive4-Vualt -p "<prompt>"'], ['custom', '自定义命令', 'my-agent --prompt {prompt_file} --vault {vault_path}']],
    log: [
      '› prism-memory prepare-daily --json',
      '  bundle: 23 sessions · 6 inbox · 2 raw · lint warning(9)',
      '› claude -p - --add-dir ~/Documents/Ive4-Vualt',
      '  读取 AGENTS.md 与 20-Memory/hot.md …',
      '  prism-sessions outline darwin:codex:s1 → 12 turns',
      '  合并收件箱 ib1 → 20-Memory/decisions.md（ADR-016）',
      '  合并收件箱 ib2 → 10-Wiki/Tools/Tailscale.md',
      '  合并收件箱 ib4 → 10-Wiki/Concepts/SQLite-FTS5-CJK.md（与已有词条合并）',
      '  新建 10-Wiki/Tools/ComfyUI.md',
      '  写入 Daily/2026-12-29.md（41 行）',
      '  精简 20-Memory/hot.md：38 → 37 行',
      '  追加 log.md 2 行',
      '› prism-memory verify-vault --json',
      '  ✓ 5/5 红线通过',
      '✓ 完成 · 3m12s · exit 0'
    ],
    diff: [
      { path: 'Daily/2026-12-29.md', add: 41, del: 0, isNew: true },
      { path: '20-Memory/decisions.md', add: 12, del: 0 },
      { path: '10-Wiki/Tools/Tailscale.md', add: 18, del: 2 },
      { path: '10-Wiki/Concepts/SQLite-FTS5-CJK.md', add: 6, del: 1 },
      { path: '10-Wiki/Tools/ComfyUI.md', add: 27, del: 0, isNew: true },
      { path: '20-Memory/hot.md', add: 3, del: 4 },
      { path: 'log.md', add: 2, del: 0 }
    ],
    diffPreview: [
      ['h', '@@ 20-Memory/decisions.md @@'],
      ['a', '+## ADR-016 · prism-node 多主同步用 origin_via_node_id 防回声'],
      ['a', '+- **状态**：已采纳（2026-12-29）'],
      ['a', '+- **决定**：include_remote=1 时排除 node_id / origin_via_node_id = 请求方的行；'],
      ['a', '+  synced_at_ms 只在内容真正变新时推进。'],
      ['a', '+- **来源**：会话「多主同步去回声」(darwin:codex:s1)'],
      ['c', ' '],
      ['c', ' ## ADR-015 · AI 会话统一由 prism-node 引擎承载']
    ],
    guardrails: [
      ['raw_readonly', '00-Raw/ 严格只读', '禁止修改、删除或重命名'],
      ['learning_protected', 'Learning/ 资产保护', '禁止删除或重命名'],
      ['reviewed_append_only', 'reviewed: true 仅追加', '已审校笔记只能追加内容'],
      ['hot_line_limit', 'hot.md ≤ 50 行', '整理后 37 行'],
      ['log_append_only', 'log.md 仅追加', '禁止改写历史记录']
    ],
    runs: [
      { when: '昨天 22:30', kind: '每日', runner: 'Claude Code', ok: true, files: 7, inbox: 4, dur: '3m12s', commit: 'a41c9e2' },
      { when: '12-27 22:31', kind: '每日', runner: 'Claude Code', ok: true, files: 5, inbox: 2, dur: '2m48s', commit: '7be0d13' },
      { when: '12-27 21:00', kind: '每周', runner: 'Codex', ok: true, files: 11, inbox: 0, dur: '6m05s', commit: '3f9c2aa' },
      { when: '12-26 22:30', kind: '每日', runner: 'Claude Code', ok: false, files: 0, inbox: 0, dur: '1m40s', commit: '', err: '红线：hot.md 54 行，超出上限' }
    ]
  };

  const context = {
    budget: 6000,
    sections: [
      { path: '20-Memory/profile.md', title: '个人画像', chars: 1180 },
      { path: '20-Memory/devices.md', title: '设备与环境', chars: 860 },
      { path: '20-Memory/hot.md', title: '近期动态（hot）', chars: 1540 },
      { path: '20-Memory/decisions.md', title: '项目决策 · PrismKit', chars: 1420, truncated: true },
      { path: '10-Wiki/Projects/PrismKit.md', title: '项目概述 · PrismKit', chars: 720 }
    ]
  };

  const activity = [
    ['今天 21:05', 'codex 投递「多主同步防回声」到收件箱'],
    ['今天 19:36', 'claude 投递「Tailscale 检测回退」到收件箱'],
    ['昨天 22:33', '今日整理已提交 a41c9e2 · 7 个文件'],
    ['昨天 22:30', '水位线推进到 12-28 22:30'],
    ['12-27 21:06', '每周升维已提交 3f9c2aa']
  ];

  return { tools, devices, discovered, sessions, turns, inbox, kinds, layers, notes, lint, distill, context, activity,
    vault: { path: '~/Documents/Ive4-Vualt', branch: 'main', remote: 'gitee', notes: 312 } };
})();
