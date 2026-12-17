<p align="center">
  <a href="https://github.com/Ive4/PrismKit"><img src="docs/images/icon.png" width="128" height="128" alt="PrismKit app icon"></a>
</p>

<h1 align="center">PrismKit</h1>

<p align="center">
  <b>让 Mac 用得更顺手</b> —— 免费开源的 macOS 效率与系统工具套件<br>
  <b>Make your Mac smoother to use</b> — a free, open-source macOS productivity &amp; system utility suite<br>
  <sub>原名 Mac顺（MacShun）/ Win顺（WinShun）· formerly MacShun / WinShun</sub>
</p>

<p align="center">
  <a href="https://github.com/Ive4/PrismKit/releases/latest"><img src="https://img.shields.io/github/v/release/Ive4/PrismKit?label=%E4%B8%8B%E8%BD%BD%20Download" alt="Download"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-blue" alt="Apple Silicon and Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT"></a>
  <a href="https://linux.do"><img src="https://img.shields.io/badge/LINUX%20DO-%E7%A4%BE%E5%8C%BA%20Community-1f1f1f" alt="LINUX DO 社区"></a>
</p>

<p align="center">
  <a href="#中文">中文</a> · <a href="#english">English</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png">
    <img src="docs/images/settings-light.png" width="760" alt="PrismKit 设置中心：三大分组 15 个原生效率与系统模块">
  </picture>
</p>

---

<a id="中文"></a>

## 中文

**PrismKit 是什么？** 一个专为 macOS 打造的免费开源菜单栏工具箱，把日常高频但分散或系统隐藏的效率工具融于一身：剪贴板历史（含跨设备加密共享、快捷短语自动展开与扫码传手机）、连按两下 Ctrl 极速搜文件/系统设置/已开窗口与内联计算、截图标注/长截图/贴图与独立 MP4/GIF 录屏、多引擎翻译与截图翻译、双栏系统清理工作台、5 分页系统监控与风扇调速、状态三合一菜单栏控制、每块屏幕按百分比调缩放与外接屏 DDC 亮度音量，以及麦克风锁定、按应用切输入法、防休眠、演示模式与防误触 `⌘Q` 等系统增强。

它常驻在屏幕顶部菜单栏（也可在设置中彻底隐藏图标），不占程序坞，无需账号与复杂配置，默认完全本地运行；支持简体中文与英文，界面随系统外观自动切换浅色/深色。

### 15 个核心模块一览

| 分组 | 包含模块 |
|---|---|
| **效率工具** | 截图（标注 / 长图 / 贴图 / 辅助打码 / 抠图） · 录屏与 GIF · 剪贴板历史（手机互传 / 跨设备共享） · 文件搜索（计算器 / 快捷动作 / 窗口切换） · 多引擎翻译 · 输入法切换与指示浮标 |
| **设备与监控** | 显示器（百分比缩放 / 刷新率 / 外接屏 DDC / 方案） · 麦克风锁定与静音 · 性能监控（5 分页浮窗 / 风扇调速 / 提醒） · 状态三合一（音频 / Wi-Fi / 蓝牙 / 电池） |
| **系统** | 系统清理工作台（11 个清理与分析模块） · 防休眠 · 演示/会议模式 · 防误触退出（`⌘Q`） · 通用与配置迁移 |

打开设置、软件更新或文件搜索窗口时，都会自动出现在鼠标指针当前所在的显示器上。所有设置项都能在设置侧栏顶部的**搜索框**里按名称或拼音找到（**⌘F**）。

---

### 功能详解

#### 📋 剪贴板历史、快捷短语、手机互传与跨设备共享

- **顺手呼出与多种粘贴模式**：Mac 键盘按 **⌥ Option+V**、Windows 键盘按 **Win+V**（可在 **设置 › 剪贴板** 自定义呼出键，并单独设置全局「粘贴为纯文本」快捷键），或直接从菜单栏打开。面板优先贴着文字光标或文件搜索框展开并记住大小；支持单击选中 / 双击或 **Enter** 粘贴，也可开启「单击直接粘贴」「默认纯文本粘贴」「粘贴后保留原位置」「钉住窗口连续粘贴（**⌘T**）」与「**Option+1～9** 数字快贴」。**⇧Enter** 反向切换纯文本/保留格式，**⌘⇧C** 仅复制，**⌘E** 就地改字或图片二次标注，**F3** 将图片或文字直接贴到屏幕。
- **分组管理、7 色备注、隐私遮罩与全景预览**：支持筛选文字、链接、图片、文件、已固定与自定义分组（**⌘G** 快速跳转/新建，**⌘↑/↓** 手动排序且不被自动清理或全部清除）；支持 7 色备注、单条隐私内容遮罩（列表、预览与搜索脱敏，粘贴不受影响）与 **⌘Z** 删除撤销。搜索框支持空格多词、拼音首字母与 `@应用名` 行内筛选；悬停可进入交互式预览卡并划词复制，点眼睛或 **⌘Y** 开启侧边预览（单文件原生 Quick Look、代码/长文、GIF 动图播放暂停、颜色文本 HEX/RGB/HSL 色块一键切换复制），按 **Space** 打开可缩放平移的大图浮窗。
- **智能导出、转换、快捷短语与手机双向快传**：支持 **⌘/Shift/⌘A** 多选并按自定义分隔符合并粘贴，支持智能识别格式（JSON/CSV/HTML/SVG/代码等）保存为文件（**⌘S**）或直接拖到访达/聊天框；内置 15 种本地文本转换（合并 PDF 断行、JSON 格式化/压缩、Base64/URL 编解码、提取链接/邮箱、大小写与命名风格转换等）、图片二维码/条码识别、**本地一键抠图（去背景）**、轻量 JPG 与 1x 尺寸复制，以及 ZIP 完整备份/恢复。固定或分组片段支持动态变量（`{date}`、`{time}`、`{datetime}`、`{weekday}`、`{uuid}`、`{clipboard}`）及**全局快捷触发词**（在任意非密码输入框敲出 `;mail` 自动展开片段并保留原剪贴板）。此外，短文本可直接生成离线二维码，图片、文件与长文本可开启**局域网双向快传网页**扫码与手机互传。
- **图像 OCR 搜图与隐私保护**：自动记录文字（可选剥离 `utm_*`、`spm`、`fbclid`、`vd_source` 等追踪参数）、静态图、保留动画帧的 GIF 与文件引用；后台本地识别图片内文字，支持输入图中关键词或拼音直接搜出原图；自动跳过密码管理器标记为隐藏的内容与指定排除应用；菜单栏可随时**暂停剪贴板记录**。
- **跨设备剪贴板共享（ShunSync v1）**：在 **设置 › 剪贴板 › 跨设备共享** 按需开启，在局域网或虚拟局域网（如 Tailscale）内与多台 PrismKit 和 Win顺 电脑端到端加密（X25519 + AES-256-GCM）直传文字、图片、文件与文件夹，无需账号或云端服务器。支持局域网自动发现、6 位码配对与群组邀请码；文件默认只同步清单并在角落弹出提示卡片按需接收。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
    <img src="docs/images/panel-light.png" width="420" alt="PrismKit 剪贴板历史面板，支持分组、彩色备注、颜色识别与拼音搜索">
  </picture>
</p>

#### 🔍 文件搜索、系统动作与内联计算（连按两下 Ctrl）

- **全盘秒级搜索、拼音与同音回退**：连按两下 **Ctrl** 弹出胶囊搜索框（开着时再连按保持前置，**Esc** 关闭），个人目录、应用与外接硬盘（含本地缓存断点续追与 SMB 共享）瞬间出结果；支持拼音首字母、中文字词同音回退、**⌘F** 目录内搜索、固定「常用项目夹」、直接粘贴路径（包括访达本地化路径或 Windows 路径）与拖出文件；支持在检测到的终端或代码编辑器中打开及复制 Shell 安全路径（**Ctrl+O / ⌘O**）。按 **Ctrl+E** 展开多栏面板叠加类型/时间/大小/目录筛选并保存「常用筛选」。
- **默认零占用搜文件内容**：支持 txt、Markdown、CSV、JSON、代码、配置、字幕及 Word / Excel / PowerPoint / PDF 等文档正文；默认使用系统聚焦（Spotlight）轻量模式，零额外磁盘与后台耗电；需要中文短词单字索引、外接 NTFS 盘或扫描版 PDF 本机 OCR 与匹配行预览时，可在设置切为「本地索引」。按 **Tab** 在文件与功能 / 全部 / 内容 / 系统间切换，**⌘Y** 快速查看，**Ctrl+Enter** 在访达中显示。
- **系统口语搜索、17 项快捷动作、已开窗口与内联计算器**：输入“耳机连不上”直达蓝牙设置、“谁在占内存”打开活动监视器；可直接搜索并执行**系统快捷动作**（锁屏、深色模式、隐显桌面图标、清空废纸篓、重启访达、推出全部外接盘、保持唤醒、演示模式、静音麦克风、显隐贴图、截图、长截图、取色、录屏、截图翻译、手机互传与系统清理）；支持搜索并切换当前已打开的应用窗口，以及在搜索框直接算四则/百分比、转进制（`0xff`）、换算单位（`100px to rem`）/时区/时间戳/色值/人民币大写或生成 UUID/密码/Base64/局域网 IP（按 Enter 复制）。
- **原生打开/存储对话框跳转**：在任意应用的“打开”或“存储”面板中连按两下 **Ctrl**，可直接跳到访达当前窗口目录、常用项目夹或搜索到的文件夹（保留已输入文件名）。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.png">
    <img src="docs/images/search-light.png" width="620" alt="PrismKit 文件搜索：连按两下 Ctrl 同时搜索文件名、文件内容、系统设置与快捷动作">
  </picture>
</p>

#### 📸 截图、标注、贴图与独立录屏 / GIF

- **智能选区与微信风分组工具栏**：支持全局快捷键、菜单栏「开始截图」或「更多屏幕工具」（3/5 秒延时、长截图、屏幕取字、截图翻译、识别二维码、屏幕取色、像素标尺、录制全屏、贴出剪贴板图片）。自动识别融合视觉边缘与辅助功能窗口层级（滚轮切换层级、**Tab** 切换仅框窗口、视觉边缘磁吸、**WASD**/方向键像素微调、**R/⇧R** 循环恢复最近 10 个选区、**,/.** 翻看最近截图历史、**F** 输入精确宽高/锁比例/尺寸预设、**?/F1** 快捷键浮卡、**H** 隐藏工具栏）。主工具栏将矩形/椭圆/多边形/聚光灯、箭头/直线/折线/曲线、画笔/荧光笔、马赛克/高斯模糊/实心遮挡/辅助打码归类合并，再点当前工具可收起二级栏，点「更多工具」网格按钮直达拓展工具，附带即时悬停提示气泡。
- **辅助打码、取色、抠图、美化与长截图**：支持 400Hz 放大镜实时取色（**Shift** 切 HEX/RGB/HSL，**C** 复制）、像素测量标尺（**M**）、选区内一键 OCR（**⇧C**）、**截图翻译（⇧T）**、本地 Vision **一键抠图（去背景）**、二维码识别、渐变背景预设**美化并复制**、**按 1x 逻辑尺寸复制**，以及本机快速识别手机号/邮箱/身份证号/银行卡号/密钥令牌/IPv4 的**辅助打码**。按 **⌘L / Ctrl+L** 进入连续滚动**长截图**并支持在预览阶段滚动二次标注。
- **桌面悬浮贴图**：按 **F3** 将截图或剪贴板图文贴在桌面置顶（拖动、缩放、双击还原、Ctrl+滚轮调透明），右键支持贴图内 OCR、译文/原文切换、一键抠图、二次标注、扫码、美化、旋转翻转与鼠标穿透（菜单栏可一键恢复或显隐全部贴图）。
- **独立「录屏与 GIF」模块**：已从截图中拆分为独立配置与控制模块，支持区域选区与当前屏全屏录制 MP4（30 / 60 FPS）或 GIF 动图（10 / 12 / 15 FPS，30 / 60 / 120 秒上限），支持浮窗内临时切换格式与鼠标指针开关，设置默认保存目录后停止即直存并自动将视频/GIF 文件复制到剪贴板。

#### 🌐 多引擎翻译

- **四条全场景入口**：提供可钉住的独立悬浮翻译窗口（支持自动语种双向判断、音标、简明词典释义与语音朗读）、文件搜索框输入 `fy ` 或 `翻译 ` 即时内联翻译（如 `fy->ja 你好`，Enter 直接复制译文）、任意应用选中文字后右键显示轻量「翻译」浮钮及系统右键“使用 PrismKit 翻译”服务，以及区域**截图翻译（`⇧T`）**（本机 OCR 按段落聚合后贴出背景适配的译文对照浮层，右键可随时切换原文/译文）。
- **免配置开箱即用 + 7 大专业与大模型接口**：内置 3 个免配置免费通道（内置多源自动切换、必应网页翻译、Google 翻译多节点），并支持接入百度翻译、腾讯翻译（TMT）、有道智云、阿里云机器翻译、彩云小译、DeepL API（支持 DeepLX 等自定义代理）以及 OpenAI 兼容接口（内置 OpenAI、DeepSeek、硅基流动与本地 Ollama 一键预设）。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/translation-dark.png">
    <img src="docs/images/translation-light.png" width="540" alt="PrismKit 多引擎翻译窗口：支持自动识别、音标词典、朗读与引擎切换">
  </picture>
</p>

#### 🧹 系统清理工作台

- **一站式 11 模块工作台**：从菜单栏「系统清理…」、监控浮窗顶部或设置进入双栏工作台（完全基于开源 [`tw93/Mole`](https://github.com/tw93/Mole) CLI 与原生极速并发引擎，未安装时支持一键部署到 `~/.local/bin`，零内置 GPL 源码）：
  - **智能扫描**：并行汇总系统垃圾、语言缓存、旧安装包与系统维护状态并生成 Bento 总览，同时后台预扫项目构建产物。
  - **系统垃圾 & 语言缓存**：双栏按应用与分类折叠展示，支持 Rust、Go、Node.js、Python、Swift/Xcode、Java/JVM、Flutter、C/C++、Ruby、PHP、.NET、Zig 与 Homebrew 等 **13 类开发生态**可重建缓存，具备跨模块路径去重与「推荐选项」预设。
  - **聊天清理**：专项清理微信、企业微信、QQ / QQ NT、钉钉、飞书、Telegram、iMe、Discord 与 Slack 的缓存及媒体副本，**严格保护聊天数据库与登录态**，并在需要时引导完全磁盘访问权限。
  - **大文件定位、旧安装包、构建产物与 Git Worktree**：高并发检索主目录超大陈旧文件（支持阈值/分类/最久未动排序）、Downloads/桌面残留 `.dmg`/`.pkg`/`.xip` 安装包，以及项目构建产物与已合并干净/失效 Git Worktree（移除后自动 `git worktree prune`）。
  - **应用彻底卸载、卸载残留、空间透镜、系统维护与通用应用瘦身**：完整联动扫出应用相关数据与已卸载孤立残留；交互式钻取磁盘空间占用；一键刷新缩略图/图标/DNS 缓存；在 Apple Silicon Mac 上为通用二进制应用并发剥离无用的 x86_64 切片并验签重装，释放大块磁盘空间。
- **透明解读与废纸篓优先安全策略**：全模块每条路径均带「`?`」按钮，提供毫秒级本机知识库用途解读与可选脱敏联网检索/AI 询问词生成；默认采用**移入废纸篓**安全策略（同卷大批量原子移入加速），切换永久删除需二次确认，完整复用 `~/.config/mole/whitelist` 白名单与清理历史。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/cleaner-dark.png">
    <img src="docs/images/cleaner-light.png" width="760" alt="PrismKit 系统清理工作台：智能扫描总览与 11 个专业清理分析模块">
  </picture>
</p>

#### 📊 性能监控与风扇控制

- **轻量菜单栏指标与自定义样式**：默认每 5 秒在菜单栏显示 CPU 与内存占用，可按需开启 GPU、芯片平均温度与实时网速，支持自定义显示顺序、切换 **2 / 5 / 10 秒**刷新间隔（低电量模式自动放缓）及 **文字读数、纯图标仪表、折线走势** 三种样式（图表样式支持合并 CPU 与 GPU）；关闭即停采样，永久隐藏 PrismKit 图标占位。
- **5 分页实时监控浮窗**：点击菜单栏展开原生聚合浮窗（右上角直达系统清理）：
  - **总览**：60 点实时走势、负载均值、按应用聚合的 Top 资源进程（支持按 CPU / 内存 / 流量切换与安全终止）、当前网卡与硬件状态摘要，以及 **3 档 + 自动（低/中/高/自动）AppleSMC 风扇调速**（首次手动调速按需授权一次）。
  - **处理器 / 内存 / 网络 / 硬件**：Apple Silicon P/E 逐核柱图与 GPU 分设备占用、内存压力与 Swap 构成、活跃网卡 IP 一键复制、默认展开的流量占用排行与本机监听 TCP 端口查看/终止、传感器细项与风扇 RPM、已连接蓝牙外设电量、磁盘容量与读写，支持**外接盘安全推出与占用进程一键排查终止**、电池充放电功率与健康度。收起浮窗立即停止深度采样。
- **阈值通知提醒**：按需开启 CPU 持续过高、内存压力紧张或蓝牙外设低电量系统通知（同类提醒 15 分钟内不重复打扰）。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark.png">
    <img src="docs/images/performance-light.png" width="380" alt="PrismKit 性能监控浮窗：总览曲线、风扇转速控制、网络 IP 与应用资源排行">
  </picture>
</p>

#### 🎛️ 状态三合一（Status Trio）

- **单图标掌控网络、电池与音量**：可在菜单栏选择「**独立图标**」或「**融入监控栏**」（支持与监控指标混排顺序），提供**圆环三合一**与**紧凑胶囊**两种矢量样式及尺寸/配色模式（使用蓝牙音频时可优先高亮耳机图标）。
- **直接滚轮调音与四合一控制浮窗**：鼠标悬停在三合一图标上直接滚动滚轮调节系统输出音量（可选 2% / 5% / 10% 步进与顶部胶囊 HUD 提示），**⌥+左键**或鼠标中键一键静音；独立图标模式下左键展开四合一控制面板，随时调节音量与切换输出/输入设备、开关 Wi-Fi / 复制 IPv4 / 扫描连接附近网络、查看或连断蓝牙设备及电量、掌握电池充放电与循环健康度（融入监控栏时自动共用监控浮窗）。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/status-trio-dark.png">
    <img src="docs/images/status-trio-light.png" width="360" alt="PrismKit 状态三合一控制浮窗：音频设备切换、Wi-Fi、蓝牙外设电量与电池信息">
  </picture>
</p>

#### 🖥️ 显示器缩放、外接屏亮度与显示方案

- **Windows 百分比选清晰缩放与高刷**：每块显示器独立按 100%、125%、150%… 选择文字不发虚的清晰 HiDPI 缩放档位（2K 等非高分屏清晰说明可用档位），并在同页直接切换 144 Hz / 120 Hz / 60 Hz 刷新率。
- **外接屏 DDC/CI 亮度音量、媒体键接管与输入源切换**：支持通过硬件 DDC/CI 调节外接显示器亮度与音量（不支持 DDC/CI 时自动回退最低 25% 软件遮罩调光）；指针移到哪块外接屏上，键盘亮度/音量键（及 `F14`/`F15`，配合 `⌥⇧` 微调）就控制哪块屏；支持一键切换显示器信号输入源（DP 1/2、HDMI 1/2/3、USB-C）与保存/恢复多屏「显示方案」。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/display-dark.png">
    <img src="docs/images/display-light.png" width="760" alt="PrismKit 显示器设置：按百分比选清晰缩放、刷新率、外接屏亮度与多屏显示方案">
  </picture>
</p>

#### 🛠️ 系统增强与配置迁移

- **默认麦克风锁定与全局闭麦**：锁定偏好的输入设备，阻止蓝牙耳机接通时自动切入低音质 HFP 通话模式；支持设置全局快捷键一键静音/恢复收音并弹出不抢焦点的胶囊提示。
- **按应用切换输入法与指示浮标**：支持为代码编辑器、终端或聊天软件固定输入法，或自动记忆每个应用上次使用的输入法；可选在文字光标或鼠标旁显示轻量中英输入法状态浮标。
- **防休眠保持亮屏与一键演示/会议模式**：支持定时或永久保持亮屏（可选电池供电时自动停止，或指定应用运行时自动开启）；**演示/会议模式**可一键联动保持亮屏、隐藏全部桌面贴图、暂停剪贴板记录、隐藏桌面图标并静音/锁定麦克风，退出模式或退出 PrismKit 时自动精确还原进入前状态。
- **防误触退出、隐藏菜单栏图标与 JSON 迁移**：开启后可拦截单个 `⌘Q`（双击或长按 0.5 秒才退出，支持应用排除列表）；支持在 **设置 › 通用** 彻底隐藏顶部菜单栏图标（搭配自定义全局快捷键打开设置）以及将全局设置、常用项目夹与常用筛选导出/导入为带校验的 JSON 快照。

---

### 下载安装

1. 前往 [Releases 页面](https://github.com/Ive4/PrismKit/releases/latest) 下载 `PrismKit-版本号.dmg`。**同一个通用安装包同时原生支持 Apple 芯片（M1/M2/M3/M4…）与 Intel Mac**。
2. 双击打开 DMG，将 **PrismKit** 拖入「应用程序」文件夹。
3. 首次打开时，因暂未购买付费 Apple Developer ID 签名公证证书，macOS 会提示“无法验证开发者”。按任一方法放行一次即可：
   - 打开 **系统设置 › 隐私与安全性**，拉到底部点击 **仍要打开** 并输入密码确认。
   - 或在终端执行：`xattr -dr com.apple.quarantine "/Applications/PrismKit.app"`
4. 启动后打开 PrismKit 设置即可一键引导授权（如已有旧版 Mac顺 / Win顺，退出旧版并删除后安装 PrismKit，所有权限、设置与历史会自动沿用）。

系统要求：**macOS 14 Sonoma 或更新版本**。

### 权限说明

PrismKit 会在设置窗口内按需逐步引导打开对应权限页，授予后立即生效（绝不擅自要求不需要的系统权限）：

| 权限 | 用途与触发时机 |
|---|---|
| 辅助功能 | 触发全局快捷键、粘贴剪贴板内容、寻找文字光标位置、防误触 `⌘Q` 与部分窗口控制 |
| 输入监控 | 区分当前输入来自 Mac 键盘还是 Windows 键盘以适配快捷键检测 |
| 剪贴板读取 | 在后台记录剪贴板历史（在系统设置选择“始终允许”） |
| 文件和文件夹 | 首次使用文件搜索时按需请求“桌面 / 文稿 / 下载”等访问权（拒绝的目录不检索） |
| 屏幕录制 | 首次使用截图、长截图、取字、截图翻译或录屏时由系统提示 |
| 自动化（访达，按需） | 文件对话框跳转或需读取访达精确路径时按需请求 |
| 本地网络（按需） | 仅开启跨设备剪贴板共享（ShunSync）或扫码手机互传临时网页时使用 |
| 定位服务（按需） | 仅在状态三合一页面主动点击授权后读取当前连接的 Wi-Fi 名称（SSID），不收集位置信息 |
| 蓝牙（按需） | 仅开启状态三合一控制浮窗并查看/连接已配对蓝牙设备时访问 |
| 完全磁盘访问（按需） | 仅使用系统清理模块扫描 Safari、废纸篓或聊天软件容器等系统保护目录时按需引导 |
| 系统通知（按需） | 仅在性能监控设置开启「资源与低电提醒」后请求发送本地告警通知 |

### 常见问题与隐私

**从 Mac顺 / Win顺 升级需要注意什么？**
应用已正式更名为 PrismKit，保持同一应用标识与本地数据自动迁移。退出旧版并把“应用程序”里的旧版移到废纸篓，再安装 PrismKit，原有的权限、设置、剪贴板历史与本地索引都会自动保留。

**是否免费？会联网上传我的文件或剪贴板吗？**
完全免费且源代码开放。PrismKit 默认所有工作都在本机离线完成，**绝不上传任何剪贴板记录、文件内容、键盘记录或位置信息**。仅以下明确由你开启或触发的操作会访问网络：
- **软件更新**：向拾穗发布服务查询更新并经镜像或 GitHub 下载校验后的安装包（可在设置关闭自动检查）。
- **可选匿名统计**：每天最多一次，只发送不可还原的随机化机器标识哈希、应用版本、系统版本与芯片架构（可在 **设置 › 通用** 关闭）。
- **跨设备共享与手机互传**：仅在你的局域网或虚拟局域网内端到端加密直传，不经过任何云端服务器。
- **按需触发的工具联网**：主动点击翻译（可选内置/必应/Google、第三方 API 或纯本地 Ollama）、系统清理首次一键安装 `tw93/Mole`，或路径解读弹窗点击联网查询。

**如何自动或手动更新？**
PrismKit 定期检查新版本并在发现更新时展示双语更新说明，点击「立即更新」后自动从镜像或 GitHub 下载，强制核对文件大小、SHA-256 摘要与同一张代码签名证书，全部一致才会原地替换重启并保留一切设置与授权。也可以随时在菜单栏选择「检查更新…」。

**如何卸载？**
从菜单栏点击「退出 PrismKit」，将「应用程序」中的 PrismKit 拖入废纸篓即可。

### 从源码编译

仅需 Xcode Command Line Tools（`xcode-select --install`），无需完整 Xcode：

```bash
scripts/dev-cert.sh            # 首次：生成本地开发签名证书（只需执行一次）
scripts/build-app.sh --install # 编译打包并安装启动到 /Applications/PrismKit.app
scripts/test.sh                # 运行全部单元测试
scripts/check-l10n.py          # 检查中英文界面文案对齐与格式占位符
scripts/readme-shots.sh        # 使用模拟数据离屏重新生成 docs/images 全部双语双主题截图
scripts/release.sh             # 打包通用版发布镜像 dist/PrismKit-<版本>.dmg
```

架构设计与模块详情见 [docs/architecture.md](docs/architecture.md)，产品规格见 [docs/requirements.md](docs/requirements.md)。

---

<a id="english"></a>

## English

**What is PrismKit?** PrismKit (formerly MacShun / WinShun) is a free, open-source macOS menu bar utility suite that brings together the everyday productivity and system tools macOS leaves out or hides away: clipboard history (with LAN end-to-end encrypted cross-device sync, global snippet trigger expansion, and two-way QR phone share), press-`Ctrl`-twice file/system/window search and inline calculator, annotated/scrolling screenshots, floating pins, and standalone MP4/GIF screen recording, multi-engine & screenshot translation, a dual-pane System Cleaner workbench, a 5-tab Performance Monitor with AppleSMC fan control, Status Trio menu bar quick controls, Windows-style per-display scaling & external DDC/CI brightness/volume, plus microphone locking, per-app input switching, Keep Awake, Presentation Mode, and `⌘Q` Quit Guard.

It lives quietly in your menu bar (or can be hidden completely in Settings), stays out of the Dock, requires no account or config files, adapts automatically to Light and Dark appearances, and supports both **English** and **Simplified Chinese**.

### 15 Core Modules at a Glance

| Group | Modules |
|---|---|
| **Productivity** | Capture (Annotate / Scroll / Pins / Redaction / Cutout) · Recording & GIF · Clipboard History (Phone Share / Cross-Device Sync) · File Search (Calculator / Quick Actions / Windows) · Translation · Input Source |
| **Devices & Monitor** | Displays (HiDPI % / Refresh Rate / External DDC / Profiles) · Microphone Lock & Mute · Monitor (5-Tab Popover / Fan Control / Alerts) · Status Trio (Audio / Wi-Fi / Bluetooth / Battery) |
| **System** | System Cleaner (11 Cleanup & Analysis Tools) · Keep Awake · Presentation Mode · Quit Guard (`⌘Q`) · General & Config Backup |

Whenever you open Settings, Software Update, or File Search, it appears on the display under your pointer. Every option is searchable (including pinyin) at the top of the Settings sidebar (**⌘F**).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark-en.png">
    <img src="docs/images/settings-light-en.png" width="760" alt="PrismKit Settings: 15 native productivity, device, and system modules organized across three groups">
  </picture>
</p>

---

### Features

#### 📋 Clipboard History, Global Snippets, Phone Share & Sync

- **Fast recall & flexible pasting.** Press **Option+V** on Mac keyboards or **Win+V** on Windows keyboards (customizable in **Settings › Clipboard**, along with a standalone global **Paste as Plain Text** hotkey), or open from the menu bar. Panels anchor near the text caret or File Search bar and remember their size. Supports single-click paste, plain-text default, keep-item-place on paste, continuous pinned pasting (**⌘T**), **Option+1–9** quick paste, **Shift+Return** alternate paste, **⌘⇧C** copy-only, **⌘E** inline text edit or image re-annotation, and **F3** to float text or images on screen.
- **Groups, 7-color notes, masking & rich previews.** Filter by text, links, images, files, pinned items, or custom groups (**⌘G** quick jump/create, **⌘↑/↓** manual ordering protected from auto-trim and Clear All). Add 7-color notes, mask sensitive items in previews/lists/search while keeping them pasteable, and undo deletes with **⌘Z**. Search with multi-word AND queries, inline `@app` source filters, and Chinese pinyin. Hover for an interactive scrollable card, press **⌘Y** for native Quick Look / animated GIF playback / HEX-RGB-HSL color swatches, or **Space** for a zoomable lightbox.
- **Smart export, transforms, snippet triggers & two-way Phone Share.** Multi-select with **⌘/Shift/⌘A** for batch paste with custom separators, smart-export files (**⌘S**, auto-detecting JSON/CSV/HTML/SVG/code/etc.), or drag entries directly out. Includes 15 local text transforms, QR/barcode decoding, **on-device background cutout**, lightweight JPEG / 1x logical image copy, and validated ZIP backups. Pinned/grouped text supports dynamic variables (`{date}`, `{time}`, `{datetime}`, `{weekday}`, `{uuid}`, `{clipboard}`) and **global snippet triggers** (type a short prefix like `;mail` anywhere outside password fields to expand while restoring your pasteboard). Send text via offline QR or open the **two-way LAN QR web page** to exchange text, photos, and files with your phone.
- **Local image OCR search & privacy.** Records text (optionally stripping tracking params like `utm_*`, `spm`, `fbclid`, `vd_source`), images, animated GIFs, and Finder files. Recognizes text inside images locally in the background so you can search pictures by text, automatically skips concealed password-manager entries and excluded apps, and lets you pause recording anytime from the menu bar.
- **Cross-device clipboard sharing (ShunSync v1).** Optionally enable in **Settings › Clipboard › Cross-Device Sync** to share text, images, files, and folders end-to-end encrypted (X25519 + AES-256-GCM) across your LAN or virtual LAN (e.g., Tailscale) with other PrismKit and WinShun Macs—no cloud server or account needed. Supports LAN auto-discovery, 6-digit pairing, group invite codes, and on-demand file streaming.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark-en.png">
    <img src="docs/images/panel-light-en.png" width="420" alt="PrismKit clipboard history panel with groups, color notes, swatches, and search">
  </picture>
</p>

#### 🔍 File Search, System Quick Actions & Inline Calculator (Double-Tap Ctrl)

- **Instant file & path search.** Press **Ctrl twice** to summon the capsule search bar across your home folder, Applications, external drives (with persistent local index cache & FSEvents catch-up), and mounted SMB shares. Supports Chinese pinyin and homophone fallback, **⌘F** folder-scoped search, Pinned Project Folders, pasting relative/Finder/Windows paths, drag-out results, and **Ctrl+O / ⌘O** actions to open in detected terminals or code editors or copy shell-safe paths. Press **Ctrl+E** to expand multi-column filtering and Saved Filters.
- **Lightweight full-text search.** Searches contents of txt, Markdown, CSV, JSON, code, configs, subtitles, Word, Excel, PowerPoint, and PDF documents. Defaults to **Spotlight (Lightweight)** for zero extra disk or background overhead; switch to **Local Index** in Settings when you need external NTFS drives, short CJK token matching, or scanned PDF OCR with line snippets. Press **Tab** to switch scopes, **⌘Y** for Quick Look, and **Ctrl+Enter** to reveal in Finder.
- **Natural-language System Settings, 17 Quick Actions, Open Windows & Inline Calculator.** Jump to system panes by describing what you want, run **17 System Quick Actions** directly (Lock Screen, Dark Mode, Desktop Icons, Empty Trash, Restart Finder, Eject External Drives, Keep Awake, Presentation Mode, Mic Mute, Toggle Pins, Capture/Scroll/Color/Record/Translate, Phone Share, System Cleaner), switch between open windows, or evaluate math/percentages, radixes (`0xff`), units (`100px to rem`), timestamps/dates/timezones, colors, and UUID/password/Base64/URL/local-IP generators inline (Enter copies).
- **Native Open/Save dialog jump.** Double-tap **Ctrl** inside any native Open or Save panel to jump straight to the active Finder folder, pinned project folders, or any searched directory while preserving your typed filename.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark-en.png">
    <img src="docs/images/search-light-en.png" width="620" alt="PrismKit file search: double-tap Ctrl to search file names, document contents, system settings, and quick actions">
  </picture>
</p>

#### 📸 Screenshots, Annotations, Pins & Standalone Recording / GIF

- **Smart selection & collapsible grouped toolbar.** Trigger via custom hotkeys, **Take a Screenshot**, or **More Screen Tools** (3s/5s delay, scrolling capture, screen OCR, capture & translate, QR decode, color picker, pixel ruler, fullscreen record, float clipboard image). Auto-selection blends pixel edge detection with Accessibility hierarchy (**scroll wheel** levels, **Tab** window-only mode, visual snapping, **WASD**/arrow pixel nudges, **R/⇧R** last-10 region recall, **,/.** recent capture history, **F** exact dimension & ratio presets, **?/F1** shortcut card, **H** hide toolbar). The grouped toolbar merges shapes, lines/arrows/polylines/curves, brushes/highlighters, and redaction tools with non-activating hover tooltips and a **More Tools** grid drawer.
- **Redaction Assist, Color Picker, Cutout, Beautifier & Scrolling Capture.** Includes a 400Hz color magnifier (**Shift** cycles HEX/RGB/HSL, **C** copies), Pixel Ruler (**M**), selection OCR (**⇧C**), **Capture & Translate (`⇧T`)**, on-device Vision **Remove Background** cutout, QR decoding, gradient **Beautify & Copy** presets, **1x logical size copy**, and local **Redaction Assist** for phone numbers, emails, ID numbers, bank cards (Luhn-checked), API tokens, and IPv4 addresses. Press **⌘L / Ctrl+L** for scrolling capture with live preview annotation.
- **Floating Screen Pins.** Press **F3** to pin selections or clipboard items above all windows (drag, zoom, double-click for actual size, Control-scroll opacity), with right-click OCR, translate/original toggle, background cutout, re-annotation, rotation/flip, click-through mode, and global hide/show pins.
- **Dedicated Recording & GIF module.** Decoupled into its own module and Settings page for area or fullscreen capture to **MP4 (30 / 60 FPS)** or **GIF (10 / 12 / 15 FPS, 30 / 60 / 120s limit)**, with instant cursor-capture toggles in the pre-record overlay, optional direct folder save, and automatic clipboard copy on finish.

#### 🌐 Multi-Engine Translation

- **Four seamless entry points.** Use the pinnable floating translator window (auto source/target reversal, phonetics, concise dictionary definitions, speech playback), inline **`fy ` / `翻译 ` search-bar translation** (Enter copies), selection right-click pill & macOS Service, and **Capture & Translate (`⇧T`)** which aggregates OCR paragraphs into a background-matched translated overlay (right-click to flip original/translated).
- **Zero-config built-in + 7 API & LLM engines.** Ships with 3 key-free engines (**Built-in auto-fallback**, **Bing**, **Google** multi-mirror), plus Baidu, Tencent TMT, Youdao, Aliyun, Caiyun, DeepL / DeepLX, and **OpenAI-compatible** models (one-click presets for OpenAI, DeepSeek, SiliconFlow, and local **Ollama**).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/translation-dark-en.png">
    <img src="docs/images/translation-light-en.png" width="540" alt="PrismKit multi-engine translation window with auto language detection, phonetics, dictionary, and provider switcher">
  </picture>
</p>

#### 🧹 System Cleaner Workbench

- **11-module dual-pane workbench.** Open from the menu bar, performance popover, or Settings—powered by open-source [`tw93/Mole`](https://github.com/tw93/Mole) CLI (auto-deploys on demand to `~/.local/bin`, zero bundled GPL source) and native parallel scanners:
  - **Smart Scan**: parallel Bento overview across system junk, dev caches, old installers, and maintenance checks while pre-scanning project build artifacts.
  - **System Junk & Dev Caches**: collapsible grouped cleanup covering **13 developer ecosystems** (Rust, Go, Node.js, Python, Swift/Xcode, Java/JVM, Flutter, C/C++, Ruby, PHP, .NET, Zig, Homebrew) with cross-module deduplication and Recommended presets.
  - **Chat App Cleaner**: safely trims media caches and temp copies for WeChat, WeCom, QQ / QQ NT, DingTalk, Feishu, Telegram, iMe, Discord, and Slack while **strictly protecting chat databases and login sessions**.
  - **Large Files, Old Installers, Build Artifacts & Git Worktrees**: scans large stale files, leftover `.dmg`/`.pkg`/`.xip` installers, project build directories, and merged/stale Git worktrees (with automatic `git worktree prune`).
  - **Uninstaller, App Leftovers, Space Lens, Maintenance & App Slimmer**: deep app removal plus orphaned `~/Library` residue detection, interactive disk tree drill-down, thumbnail/icon/DNS cache maintenance, and concurrent Mach-O `arm64` binary slimming on Apple Silicon Macs.
- **Inline explanations & Trash-first safety.** Every path offers an inline **`?` Path Inspector** with instant local explanations and optional sanitized web lookup; defaults to **Move to Trash** (with high-speed atomic same-volume moves), shared `~/.config/mole/whitelist`, and cleanup history.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/cleaner-dark-en.png">
    <img src="docs/images/cleaner-light-en.png" width="760" alt="PrismKit System Cleaner workbench showing Smart Scan overview and 11 cleanup modules">
  </picture>
</p>

#### 📊 Performance Monitor & Fan Control

- **Lightweight menu bar telemetry.** Shows CPU and memory every 5 seconds by default; toggle GPU, average chip temperature, and live network speed, reorder metrics, choose **2 / 5 / 10 second** intervals (automatically slowed in Low Power Mode), and switch between **Text, Icons, and Trend** styles (combining CPU & GPU in chart modes). Disabled items stop sampling immediately.
- **5-tab live popover.** Click the menu bar to open the popover (with a quick System Cleaner shortcut in the header): **Overview** (60-point charts, top CPU/Memory/Network apps, **3-level + Auto AppleSMC fan speed control**), **Processor** (Apple Silicon P/E per-core bars & per-GPU load), **Memory** (pressure, breakdown & Swap), **Network** (one-click IPv4 copy, session traffic, per-app traffic ranking & listening TCP port inspector/terminator), and **Hardware** (sensors, fan RPM, Bluetooth device battery, disk I/O, **external drive safe eject & blocker diagnostics**, battery power & health). Deep sampling stops when closed.
- **Threshold alerts.** Optional local notifications for sustained high CPU, critical memory pressure, or low Bluetooth device battery (15-minute cooldown per alert).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark-en.png">
    <img src="docs/images/performance-light-en.png" width="380" alt="PrismKit Performance Monitor popover with live trends, fan control, network IP, and top resource processes">
  </picture>
</p>

#### 🎛️ Status Trio

- **Network, Battery & Volume in one icon.** Display Status Trio as a **Standalone** menu bar item or **Integrated with Monitor Bar** (customizable position), choosing between **Ring** or **Capsule** vector styles, sizes, and adaptive color modes (prioritizing Bluetooth audio headphones when active).
- **Scroll-wheel volume & 4-in-1 quick control popover.** Scroll over the menu bar icon to adjust output volume (2% / 5% / 10% steps with top capsule HUD) and **Option+click** or middle-click to mute. Standalone mode opens a 4-in-1 popover for audio volume & device switching, Wi-Fi toggle / IPv4 copy / nearby network scanning & joining, Bluetooth device pairing/battery, and battery power/cycle health (integrated mode shares the monitor popover cleanly).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/status-trio-dark-en.png">
    <img src="docs/images/status-trio-light-en.png" width="360" alt="PrismKit Status Trio popover for audio devices, Wi-Fi, Bluetooth battery, and power details">
  </picture>
</p>

#### 🖥️ Display Scaling, External Brightness & Profiles

- **Windows-style sharp HiDPI percentages & refresh rates.** Pick crisp scaling percentages (100%, 125%, 150%…) and refresh rates (144 Hz / 120 Hz / 60 Hz) independently for every screen—non-Retina displays explain clearly why only 100% and 200% stay sharp.
- **External DDC/CI brightness/volume, media keys & input switching.** Adjust external monitors via hardware DDC/CI (falling back to software dimming down to 25% when unsupported), control whichever external display is under your pointer with keyboard brightness/volume keys (plus `F14`/`F15` and `⌥⇧` fine steps), switch DDC/CI inputs (DP 1/2, HDMI 1/2/3, USB-C), and save/restore multi-display profiles in one click.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/display-dark-en.png">
    <img src="docs/images/display-light-en.png" width="760" alt="PrismKit Display Settings: per-screen HiDPI percentages, refresh rates, external brightness, and display profiles">
  </picture>
</p>

#### 🛠️ System Enhancements & Config Backup

- **Default Microphone Lock & global mute.** Prevent Bluetooth headsets from switching to low-quality HFP call mode and bind a global mic mute hotkey with non-stealing capsule HUD feedback.
- **Per-app Input Source switching & indicator HUD.** Pin input sources per app or remember the last used input source automatically, with an optional caret/pointer language HUD badge.
- **Keep Awake & One-Click Presentation / Meeting Mode.** Timed or indefinite Keep Awake with battery-disconnect stop and per-app auto-awake rules; Presentation Mode coordinates Keep Awake, hiding all pins, pausing clipboard capture, hiding desktop icons, and muting/locking your mic—restoring the exact pre-presentation snapshot on exit.
- **Cmd+Q Quit Guard, hide menu bar icon & JSON migration.** Guard against accidental `⌘Q` (double-tap or 0.5s hold with per-app exclusions), hide the menu bar icon completely (opening Settings via custom hotkey), and export/import global settings, pinned folders, and saved search filters as validated JSON snapshots.

---

### Download and Install

1. Download `PrismKit-<version>.dmg` from the [Releases page](https://github.com/Ive4/PrismKit/releases/latest). **One universal dmg runs natively on both Apple Silicon (M1/M2/M3/M4…) and Intel Macs.**
2. Open the dmg and drag **PrismKit** into **Applications**.
3. Because PrismKit is not signed with a paid Apple Developer ID yet, open it once using either method on first launch:
   - Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**.
   - Or run in Terminal: `xattr -dr com.apple.quarantine "/Applications/PrismKit.app"`
4. Follow the guided permission setup in Settings. (Upgrading from MacShun / WinShun? Quit the old app, move it to Trash, and launch PrismKit—permissions, settings, clipboard history, and local indexes carry over automatically.)

Requires **macOS 14 Sonoma or later**.

### Permissions

PrismKit guides you step by step in Settings and only requests optional permissions when you choose to use the corresponding feature:

| Permission | Purpose & When Requested |
|---|---|
| Accessibility | Global hotkeys, pasting from history, caret positioning, `⌘Q` Quit Guard, and window actions |
| Input Monitoring | Distinguish between Mac and Windows keyboards for shortcut matching |
| Pasteboard access | Record clipboard history in the background (choose "Always Allow") |
| Files and Folders | Requested on first File Search for Desktop, Documents, and Downloads (denied folders are excluded) |
| Screen Recording | Prompted on first screenshot, scrolling capture, screen OCR, translate overlay, or screen recording |
| Automation (Finder, optional) | Requested when resolving exact Finder folder paths for file dialog jump |
| Local Network (optional) | Only used when ShunSync cross-device sharing or Phone Share LAN web transfer is active |
| Location (optional) | Only requested when you explicitly authorize SSID display for the active Wi-Fi network in Status Trio |
| Bluetooth (optional) | Only accessed when opening the Status Trio popover to inspect/connect paired Bluetooth devices |
| Full Disk Access (optional) | Guided on demand in System Cleaner only when scanning protected containers like Safari, Trash, or chat apps |
| Notifications (optional) | Only requested when enabling Resource & Low-Battery Alerts in Monitor settings |

### FAQ & Privacy

**Upgrading from MacShun or WinShun?**
The app is renamed **PrismKit** while retaining the same bundle identifier and local storage migration. Quit the previous version, drag it from Applications to Trash, and install PrismKit—permissions, settings, clipboard history, and indexes remain intact.

**Is PrismKit free? Does it upload my personal data?**
Yes, 100% free and MIT-licensed open source. Everything runs locally by default—**your clipboard history, files, keystrokes, and location are never uploaded**. Network requests only occur for explicit features you keep enabled or invoke:
- **Updates**: queries the Gleaning release feed and downloads verified packages via mirrors or GitHub (auto-checks can be turned off).
- **Optional anonymous install count**: sent at most once daily with a non-reversible SHA-256 machine hash, app version, OS version, and chip arch (can be disabled in **Settings › General**).
- **Cross-device sync & Phone Share**: direct end-to-end encrypted LAN/virtual-LAN transfers with zero cloud servers.
- **On-demand tools**: user-triggered translation (key-free/API engines or purely local Ollama), on-demand `tw93/Mole` CLI deployment, or manual web lookup in Path Inspector.

**How do updates work?**
When a new release is available, click **Update Now** to download from an accelerated mirror (falling back to GitHub), verify exact byte size, SHA-256 digest, and identical code-signing certificate, then replace in place and relaunch with all settings and permissions preserved.

**How do I uninstall?**
Choose **Quit PrismKit** from the menu bar icon and move `PrismKit.app` from Applications to the Trash.

### Build from Source

Requires only Xcode Command Line Tools (`xcode-select --install`):

```bash
scripts/dev-cert.sh            # once: create local code-signing certificate
scripts/build-app.sh --install # build, install to /Applications/PrismKit.app, and launch
scripts/test.sh                # run unit tests
scripts/check-l10n.py          # verify ZH/EN localization keys and format specifiers
scripts/readme-shots.sh        # regenerate all bilingual light/dark docs/images screenshots
scripts/release.sh             # build universal release dmg (Apple Silicon + Intel)
```

See [docs/architecture.md](docs/architecture.md) for architecture details and [docs/requirements.md](docs/requirements.md) for product requirements.

---

## LINUX DO

本项目积极参与并认可 [LINUX DO 社区](https://linux.do)。

PrismKit is proud to be part of the [LINUX DO community](https://linux.do).

## 许可证 · License

PrismKit 以 [MIT 许可证](LICENSE) 发布。Copyright © 2026 LingCore.
借用的第三方代码登记在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

PrismKit is released under the [MIT License](LICENSE). Copyright © 2026 LingCore.
Windows is a trademark of Microsoft Corporation. Mac and macOS are trademarks of Apple Inc. This project is not affiliated with Microsoft or Apple.
