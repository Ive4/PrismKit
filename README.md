<p align="center">
  <a href="https://github.com/Ive4/PrismKit"><img src="docs/images/icon.png" width="128" height="128" alt="PrismKit app icon"></a>
</p>

<h1 align="center">PrismKit</h1>

<p align="center">
  <b>让 Mac 用得更顺手</b> —— 免费开源的 macOS 菜单栏小工具<br>
  <b>Make your Mac smoother to use</b> — a free, open-source macOS menu bar app<br>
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
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/keyboard-dark.png">
    <img src="docs/images/keyboard-light.png" width="720" alt="PrismKit 设置窗口：键盘页 / PrismKit settings window, keyboard page">
  </picture>
</p>

---

<a id="中文"></a>

## 中文

**PrismKit 是什么？** 一个让 Mac 用得更顺手的小工具。Mac 自带的没有、或者藏得很深的常用功能，装上就有：剪贴板历史（含跨设备端到端加密共享、纯文本转换与扫码传手机）、连按两下 Ctrl 搜文件/已开窗口与内联计算、区域与长截图贴图/录屏、每块屏幕按百分比调缩放及外接屏亮度、系统性能监控、系统级效率增强以及按需扫描的系统清理。不用学新的快捷键，也不用写任何配置。

它常驻在屏幕顶部的菜单栏（也可在设置中彻底隐藏图标），不占程序坞，不需要账号，完全免费。联网用于软件更新，以及每天最多一次的匿名装机报告（可在“设置 › 通用”关闭）。界面有简体中文和英文两种，默认跟随系统语言。

### 功能

连接多台显示器时，主动打开设置、软件更新或文件搜索，窗口会出现在鼠标指针所在的屏幕。

#### 📋 剪贴板历史（Option+V / Win+V）

- Mac 键盘按 **⌥ Option+V**，Windows 键盘按 **Win+V**（可在 **设置 › 剪贴板** 自定义呼出键，并单独设置全局「粘贴为纯文本」快捷键），也可以点菜单栏的 PrismKit 图标打开。支持单击选中 / 双击或 **Enter** 粘贴，也可开启「单击直接粘贴」「默认粘贴为纯文本」「粘贴后保留原位置」与「钉住窗口连续粘贴（**⌘T**）」。在文件搜索框里打开时，选中的文字会填进搜索框。
- 面板优先贴着文字光标或 PrismKit 的文件搜索框打开，找不到文字光标时跟随鼠标；支持拖拽调整大小并记忆尺寸与预览开关状态。面板可以向上或向下展开，搜索框始终在靠近打开位置的一侧。
- **分类、预览、大图与色彩**。按文字、链接、图片、文件、已固定或自定义分组筛选，并可设置打开面板时的默认页面。鼠标悬停弹出可交互预览卡（可移入滚动长文并划词 **⌘C** 复制 / **Enter** 粘贴）；点眼睛或按 **⌘Y** 打开侧边预览，支持单文件 Quick Look 预览、文本/代码片段预览、GIF 动图播放与暂停、**Space** 打开可缩放平移的大图浮窗，以及颜色文本（HEX / RGB / HSL）色块展示与多格式一键复制。
- **数字键快贴、编辑与贴图**。按住 **Option** 查看可见条目的编号，按 **Option+1～9** 直接粘贴对应项；**⇧Enter** 反向切换纯文本/保留格式粘贴，**⌘⇧C** 只复制；按 **⌘E** 就地修改文字或对图片二次标注编辑；按 **F3** 将图片或文字渲染为便签贴到屏幕。
- **分组、7 色备注、遮罩与撤销**。支持新建/重命名/搜索分组（**⌘G**），分组内和已固定页支持 **⌘↑/↓** 手动排序且不被自动清理或全部清除；支持 7 色备注、隐私内容遮罩（列表与搜索脱敏，粘贴不受影响）以及 **⌘Z** 撤销误删（可完整恢复文字、原图与分组）。输入 `@应用名` 可直接在搜索框内按来源应用筛选，支持空格多词组合与拼音搜索（例如 `jtb` 找到“剪贴板”）。
- **合并粘贴、智能导出、转换、快捷短语、手机互传与备份**。支持 **⌘** 逐条点选、**Shift** 区间连选或 **⌘A** 全选，可自定义合并粘贴分隔符，多选文件可一次批量粘贴；支持智能识别内容类型（JSON / CSV / HTML / SVG / 代码 / 网页快捷方式等）单条或合并保存为文件（**⌘S**）、直接拖拽条目到访达或聊天框、15 种本机文本转换（如合并 PDF 断行、JSON 格式化/压缩、Base64/URL 编解码、提取链接/邮箱、去空行及大小写/驼峰/蛇形命名切换）、图片二维码/条码识别与**本地一键抠图（去背景）**、压缩为轻量 JPG 或按 1x 尺寸复制、已固定/分组片段的动态变量展开（`{date}`、`{time}`、`{weekday}`、`{uuid}`、`{clipboard}`）及**全局快捷触发词自动展开**（如在任意输入框敲出 `;mail` 自动替换为片段并恢复原剪贴板），以及通过离线二维码或**局域网双向快传页**扫码与手机互传文字、照片与文件（也可从菜单栏「手机互传（扫码收发）」直接开启）；支持在设置里通过 ZIP 完整备份和恢复历史。
- 记录文字、图片（含保留动画帧的 GIF 动图）和 Finder 复制的文件。复制 HTTP/HTTPS 链接时可自动剥离常见追踪参数（`utm_*`、`spm`、`fbclid`、`vd_source` 等），可在设置里配置排除应用、保留天数和允许保留重复记录；自动跳过密码管理器标记为隐藏的内容，默认不联网，内容只存在你自己的电脑上。
- 历史图片上右键选 **复制图中文字**，即可复制完整识别结果；按 Enter 仍粘贴图片。
- **按图中文字找图片**：已记录的截图和图片会在本机后台识别，旧历史也会补上。按 Win+V 输入图里的文字或拼音，按 Enter 粘贴原图，按 F3 将它贴到屏幕。
- **跨设备剪贴板共享（ShunSync v1）**：可在 **设置 › 剪贴板** 按需开启，在局域网或虚拟局域网（如 Tailscale）内与多台 PrismKit 和 Win顺 端到端加密共享文字、图片、文件与文件夹，不需要账号或云端服务器。支持局域网自动发现、6 位确认码配对或群组邀请码加入；文件默认只同步清单并在角落弹出提示卡片，可一键「接收并复制」或「存到下载」按需流式传输，隐藏密码条目永不同步。菜单栏可一键暂停或恢复共享。
- 从菜单栏「暂停剪贴板记录」可暂时停止收录，已有历史仍能搜索和粘贴。恢复后从下一次复制开始记录。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
    <img src="docs/images/panel-light.png" width="400" alt="PrismKit 剪贴板历史面板，支持拼音搜索">
  </picture>
</p>

#### 截图与识别屏幕文字

- 从菜单栏点 **开始截图**，拖选区域或自动悬停识别界面元素、窗口与面板。自动选区融合视觉边缘识别与系统辅助功能探测，支持**滚轮切换层级**、**Tab** 切换仅框窗口、视觉边缘磁吸及整边拖拽缩放与翻转。按 **Enter** 或双击选区复制、**⌘S** 保存 PNG（设置默认保存目录后静默直存，**⇧⌘S** 另存为）、**⇧C** 在选区内一键 OCR 取字、**Esc** 或右键阶梯回退。按 **? / F1** 查看当前阶段快捷键浮卡，按 **H** 隐藏工具栏。
- **标注工具与快捷键**：除矩形、椭圆、箭头、直线/折线/曲线、文字、步骤序号、多边形与实心遮挡外，还提供**马赛克/高斯模糊、自由画笔、荧光笔与聚光灯**。支持 **1–9 / 0** 单键切换工具、**[** / **]** 调整粗细或强度，按住 **Shift** 锁定正方形/正圆或 15° 角度。
- 选中直线或箭头工具后，可设置箭头放在起点、终点或两端，或去掉箭头。箭头有实心、空心和开口三种样式。切回选择工具后点击已有线条，可以改样式或拖动两端。
- 在「标注样式 › 线型」里，直线工具可选折线或曲线，箭头工具可选曲线。折线单击加点，按 **Enter**、双击或右键完成，点击起点可闭合。绘制中按 **Delete** 撤回最后一个点，按 **Esc** 取消这笔。曲线拖出起终点，拖动控制点调弧度。画完后双击路径插入节点，直线和直箭头插点后可以像折线一样编辑，并保留箭头样式。单击节点再按 **Delete** 可删除，支持 **⌘Z** 撤销和 **⇧⌘Z** 重做。绘制和拖动节点或控制点时按住 **Shift**，方向每 15° 吸附一次。
- **屏幕取色**：开始截图后，把鼠标移到目标像素，放大镜会显示色块和色值。单按 **Shift** 在 **HEX、RGB、HSL** 之间切换，下次截图会沿用该格式。按 **C** 复制当前色值并退出截图。使用锚点选区或已编辑标注时，复制后可以继续编辑。
- **像素微调**：用 **WASD** 移动光标，每次 1 像素，按住 **Shift** 时每次 10 像素。框选前也可以用方向键移动光标。框选后，方向键移动选区，**Shift + 方向键**调整矩形选区的大小。
- **辅助打码、截图翻译、本地抠图、二维码识别与美化导出**：选好截图范围后，点击工具栏「辅助打码」即可在本机识别手机号、邮箱、身份证号、银行卡号（Luhn 校验）、密钥令牌与 IPv4 地址，支持实心遮挡、像素马赛克或高斯模糊及「一键全部打码」；点工具栏**截图翻译（`⇧T`）**（或通过菜单栏/全局快捷键直接开启）可框选屏幕后自动 OCR 并贴出背景适配的**译文对照贴图**，右键可随时切换原文/译文或在翻译窗口打开；点工具栏**一键抠图（去背景）**可在 macOS 14+ 本机分离前景主体并复制透明 PNG。此外还支持截图内十字**像素测量（M）**、工具栏一键**识别二维码/条码**、套用多款渐变背景预设进行**美化并复制**、**按 1x 逻辑尺寸复制**（高分屏截图粘贴不再过大）、**录屏 / GIF**（直接录制选区为 MP4 或 GIF），以及从菜单栏发起 **3 秒 / 5 秒延时截图**。
- 双击**实心遮挡**的边线插入锚点，按多边形编辑遮挡范围并沿用填充颜色。选中锚点后按 **Delete** 删除，用 **⌘Z** 撤销、**⇧⌘Z** 重做。
- 只想复制文字时，选 **识别屏幕文字**，框选后松开鼠标即可。简体、繁体中文和英文在本机识别。
- **写说明和标步骤**：选「文字标注」后点一下输入，Shift+Enter 换行，Enter 确认，双击可再改。选中文字框后，可拖动左右边框调整宽度，也可在「标注样式」里切换对齐、粗体和文字底框。选「步骤序号」后连续点击即可放置 1、2、3，双击序号可改编号。用选择工具点中标注可拖动，按 Delete 删除。删除序号时，后面的编号会自动补位。⌘Z 撤销，⇧⌘Z 重做。
- **多边形与标注样式**：用多边形标注圈出不规则区域；「锚点选区」可以沿物体轮廓逐点选取，导出的范围外透明。选区和多边形标注闭合后都能拖动锚点、双击边线插入锚点，或单击选点后按 **Delete** 删除。双击矩形或椭圆的边线可插点，分别转为多边形或闭合曲线编辑，沿用颜色和线宽。逐点绘制或拖动时，按住 **Shift** 可按 15° 吸附。选区编辑和标注按操作顺序用 **⌘Z** 撤销、**⇧⌘Z** 重做。通过「标注样式」选择颜色、线宽或文字大小。
- **尺寸预设、最近选区与历史回看**：按 **F** 或点击选区尺寸气泡可原地输入像素宽高、锁定比例或套用常用尺寸预设；再次截图时按 **R / ⇧R** 循环恢复最近 10 个选区，按 **, / .** 翻看最近截图历史。方向键移动 1 个实际像素，Shift 加方向键调整宽高。
- **长截图**：框住网页、文档或聊天记录里需要滚动的内容，点「长截图」或按 **⌘L / Ctrl+L**。等蓝框旁提示可以滚动后，用鼠标或触控板慢慢向下滚，点「完成」预览。要在长图上写说明或遮住一行，点「标注」，滚动到对应位置编辑，点「完成标注」后再复制、保存 PNG 或贴到屏幕。允许辅助功能后也可用 Enter 完成、Esc 取消。选区尽量只框正文，避开固定侧栏；如果画面中有大面积视频，先暂停播放。如果提示找不到重叠内容，往回滚一些再继续。
- **贴图**：选好截图后按 **F3** 或点「贴到屏幕」，含标注的图片会留在原处。也可从菜单栏「贴出剪贴板图片」，或在历史图片上右键贴出。拖动移动、拖角或滚轮缩放、双击恢复原始大小，Ctrl 加滚轮调透明度。右键支持贴图内 OCR 取字、**翻译图中文字 / 原文与译文切换**、**一键抠图（去背景）**、原地二次标注编辑、美化并复制、按 1x 尺寸复制、90° 旋转、水平/垂直翻转、鼠标穿透（可从菜单栏「恢复贴图交互」一键恢复）、复制、保存和关闭；支持自定义全局快捷键或通过菜单栏一键**隐藏 / 显示全部贴图**；点中贴图后按 Esc 也能关闭。
- 截图、屏幕取字、显隐全部贴图等动作均可在 **设置 › 截图** 自定义快捷键，默认留空。首次使用按系统提示允许屏幕录制。

#### 🔍 文件搜索（像 Everything）

- **连按两下 Ctrl**，屏幕上方弹出胶囊搜索框，边打字边出结果，几万个文件也是瞬间出来。搜索框开着时再连按也不会关掉，Esc 关闭。
- **支持拼音和首字母**：输入 `bg` 找到“年度报告.docx”，输入 `bwl` 找到“备忘录”，输入 `weixin` 找到“微信”。
- **按日常说法找系统功能、快捷动作、已开窗口与内联计算**：输入“耳机连不上”打开蓝牙设置、“菜单栏图标”直达控制中心菜单栏设置、“谁在占内存”打开活动监视器（输入 Windows 叫法“任务管理器”也能匹配）；还支持直接搜索并执行**系统快捷动作**（锁定屏幕、切换深色模式、隐藏/显示桌面图标、清空废纸篓确认、重启访达、推出全部外接磁盘，以及保持唤醒、演示模式、静音麦克风、显隐贴图、截图、截图翻译、手机互传与系统清理）；开启「搜索已打开窗口」可直接按标题或程序名切换已开窗口；开启「内联计算器与换算」可在搜索框内直接计算四则/百分比、转换进制（如 `0xff`）与单位（`100px to rem`）、换算 Unix 时间戳/时区/日期、预览与转换色值、转换人民币大写或生成 UUID/随机密码/Base64/URL/局域网 IP，按 Enter 直接复制结果。
- **也能搜文件内容**：txt、Markdown、CSV、JSON，代码（ts、js、py、swift、vue、html 等）、配置（yaml、xml、toml）、字幕（srt、ass、lrc），以及 Word、Excel、PowerPoint、PDF 里的文字都能搜到（跳过 node_modules、dist、build 这类生成和依赖的文件夹）；默认使用系统聚焦（Spotlight）轻量模式，零额外磁盘占用与后台读取耗电，也支持 Pages、Numbers、Keynote 等格式；如需中文短词单字索引、外接 NTFS 盘或扫描版 PDF 本机 OCR 与匹配行预览，可在「设置 › 文件搜索 › 文件内容」切到「本地索引」。默认选 **文件与功能**，按 Tab 或点击右侧可切到 **全部 / 内容 / 系统**；只有“全部”和“内容”会搜文件正文。常打开的文件会排在前面。
- **筛选文件**。输入 `报价 *.pdf !草稿` 搜 PDF，并排除文件名含“草稿”的结果。`ext:pdf,docx` 可同时选两种格式。切换到“内容”时，关键词搜正文，筛选条件仍作用于文件名。要搜索字面名称 `!重要`，输入 `"!重要"`。
- Enter 打开，Ctrl+Enter 在访达中显示。按 **⌘Y** 或点“快速查看”预览选中项，按 ↑↓ 依次查看，Esc 返回原来的搜索结果。
- 按 **Ctrl+O / ⌘O** 或点「更多操作」，打开选中结果的操作菜单（含在已安装的终端、代码编辑器中打开或复制 Shell 安全路径），用方向键选择、Enter 执行、Esc 返回。
- **拖出搜索结果**。把结果中的文件或文件夹直接拖到访达，或拖进支持接收文件的应用。按文件名和按内容搜到的结果都可以拖出。
- **展开和移动搜索面板**。点击右侧展开按钮或按 **Ctrl+E**，可多选文件类型，并叠加时间、大小和目录条件。筛选可以放在左侧或顶部。点列标题排序，滚到底自动加载更多。拖动顶部短横条或左侧放大镜移动窗口，拖动展开面板的右下角调整大小。胶囊和展开面板各自记住拖放位置，并在同一块屏幕上恢复。再次按 **Ctrl+E** 收回胶囊时会保留当前搜索，按 **⌘Y** 快速查看。
- **搜索指定目录**。在展开面板的「目录」菜单选「只搜这一次」，可临时搜索目录及子目录的文件名。要让它参与以后每次全局搜索，选「加入搜索范围」，也可以在「设置 → 文件搜索 → 搜索范围」添加或移除目录。SMB 共享请先在访达挂载；共享收录文件名，断开时标记离线，重新挂载后恢复。
- **保存筛选与同音查找**。「常用筛选」可保存目录、类型、时间、大小和排序，再用时保留当前输入的关键词。中文文件名没有字面匹配时会尝试同音，例如输入「年度报高」也能找到「年度报告」。
- **在项目里查找**。选中普通文件夹后按 **⌘F**，或右键选“在此文件夹中搜索”。输入关键词或筛选条件会搜索子文件夹，切到“内容”可查这个范围内已收录的正文。按 **Esc** 回到原来的搜索词和选中项。
- **常用项目夹**。右键点击文件夹结果，选“固定到常用项目夹”。再次连按两下 Ctrl，空白搜索页会列出这些项目。点击一项或按 Enter 进入文件夹搜索，按 Esc 回到列表。选中项目后可点“取消固定”。
- **在“打开”和“存储”窗口里找位置**。原生文件对话框打开时连按两下 **Ctrl**，可直接按 **Enter** 前往访达当前打开的文件夹。空搜索框依次列出访达当前目录、常用项目夹和最近前往的目录。也可输入关键词搜索文件或目录，再按 **Enter** 跳到对应文件夹。存储时保留已输入的文件名。
- **可以直接粘贴路径**：`art/gpt/style_reference.png` 这样的相对路径、`桌面/塔防游戏/…` 这样用访达里显示的名字写的、`~/Desktop/…` 和完整路径都行，Windows 的 `D:\资料\合同.docx`（带不带引号都行）也认，盘符不管。文件夹写得不全或不对也没关系，名字对上的文件照样列出来，路径对上得越多排得越前。输入本机目录的完整路径并在末尾加 `/` 会列出直接子项，继续打字可在这一层筛选，包括可读取但未收录的目录。普通搜索也可以混合文件夹和文件名，例如 `春季 报价单` 能找到 `春季项目/报价单.xlsx`。完整名称优先，同名时优先当前访达文件夹。
- 搜索个人文件夹、应用程序和外接硬盘（外接硬盘在后台扫描、索引持久化缓存到本地以便重连秒恢复并增量补追，跳过 Windows 系统文件夹）。点号开头的文件和文件夹也能按名称找到，例如 `.gitignore` 和 `.config`。这些文件及点号目录里的文件只收录名称。文件名索引只放在内存与本机缓存里，内容索引只存在这台电脑上，都不联网。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.png">
    <img src="docs/images/search-light.png" width="600" alt="PrismKit 文件搜索：连按两下 Ctrl 弹出搜索框，同时搜文件名和文件内容">
  </picture>
</p>

#### 🖥️ 显示器缩放、亮度与显示方案

- 每块屏幕单独选缩放，像 Windows 一样按百分比（100%、125%、150%…）选，不用去系统设置里猜“看起来像多少”。
- 只列出文字清晰的档位。2K 这类非高分屏，macOS 只给 100% 和 200% 两个清晰档位，页面上会说明。
- 每块屏幕单独选刷新率（144 Hz、120 Hz、60 Hz…），高刷屏不用再去系统设置里找。
- **外接屏亮度、音量、键盘快捷键与输入源切换**：支持通过 DDC/CI 硬件调节外接显示器亮度与音量；不支持 DDC/CI 时自动回退到软件调光（最低 25%）。指针位于外接屏时可直接用键盘亮度/音量媒体键（及 `F14`/`F15`，`⌥⇧` 精细微调）调节该屏（仅确认支持 DDC 音量的外接屏接管音量），并在设置页与菜单栏子菜单一键切换 DDC/CI 输入源（DP 1/2、HDMI 1/2/3、USB-C）。
- **显示方案一键切换**：可将当前各屏幕的缩放、HiDPI 与刷新率组合保存为「显示方案」，并从设置或菜单栏子菜单一键恢复。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/display-dark.png">
    <img src="docs/images/display-light.png" width="520" alt="PrismKit 显示器设置：每块屏幕按百分比选缩放，单独选刷新率">
  </picture>
</p>

#### 📊 性能监控

- 菜单栏默认每 5 秒显示 **CPU 和内存占用**，可在 **设置 › 监控** 按需开启 **GPU、芯片温度与实时网速**、自定义显示顺序、切换 **每 2 / 5 / 10 秒** 刷新间隔（低电量模式自动进一步放缓），或选择 **文字读数、纯图标仪表、折线走势** 样式（图标与折线样式支持合并显示 CPU 和 GPU），关闭后停止采集。
- 点菜单栏图标可展开带顺滑动效的原生监控浮窗（右上角可一键直达系统清理），查看总览、处理器（含 Apple Silicon P/E 单核柱图与 GPU 分设备占用）、内存（压力、构成与 Top 进程）、网络（活跃网卡 IP、会话流量与本机监听 TCP 端口查看/终止）及硬件（传感器温度、风扇 RPM、蓝牙外设电量、磁盘读写/容量与外接卷占用检测、电池功率与健康度）。收起浮窗后停止深度采样。
- 可按需开启 **资源与低电提醒**：CPU 持续过高、内存压力紧张或已连接蓝牙外设低于阈值时发送系统通知（同类提醒 15 分钟内不重复打扰）。全程在本机读取，不需要管理员权限。

#### 🛠️ 系统增强、系统清理与配置迁移

- **系统增强**：支持锁定默认麦克风（防止蓝牙耳机抢占 HFP 导致音质变糊）与全局麦克风静音快捷键、按应用自动切换/记忆输入法与光标旁中英状态浮标、防休眠保持亮屏（支持定时/永久、电池供电自动停止与指定应用运行时自动开启）、**一键演示/会议模式**（协同保持亮屏、隐藏全部桌面贴图、暂停剪贴板采集、隐藏桌面图标并静音/锁定麦克风，退出模式或退出程序时精确恢复进入前快照），以及防误触退出（开启后拦截单个 `⌘Q`，可选双击或长按退出并支持应用排除列表）。
- **系统清理**：可从菜单栏「系统清理…」或监控浮窗顶部/硬件页进入独立双栏清理工作台，基于开源 `tw93/Mole` 提供垃圾与缓存按应用折叠清理、应用彻底卸载、旧安装包清理、项目构建产物清理、磁盘空间分析、系统优化与 Apple Silicon 通用应用一键界面瘦身（支持一键下载到 `~/.local/bin`、默认移入废纸篓、白名单/清理记录管理及按需管理员授权，零内置 GPL 代码）。
- **隐藏图标与配置迁移**：可在 **设置 › 通用** 彻底隐藏菜单栏图标（含监控读数），并通过自定义全局快捷键打开设置；支持将全局配置、常用项目夹和常用筛选导出/导入为 JSON 快照，方便换机迁移。

所有选项都能用设置窗口顶部的**搜索框**找到（⌘F，支持拼音）。

### 下载安装

1. 到 [Releases 页面](https://github.com/Ive4/PrismKit/releases/latest) 下载 `PrismKit-版本号.dmg`。**同一个文件同时支持 Apple 芯片（M1/M2/M3/M4…）和 Intel 芯片的 Mac**，不用挑版本。
2. 双击打开 dmg，把 **PrismKit** 拖进“应用程序”文件夹。
3. 第一次打开时，macOS 会提示“无法验证开发者”。这是因为作者还没有购买苹果的开发者证书，不是程序有问题。按下面的办法打开一次，以后就不会再问：
   - 打开“系统设置 → 隐私与安全性”，拉到最下面，点 **“仍要打开”**，输入密码确认。
   - 或者在“终端”里运行：`xattr -dr com.apple.quarantine "/Applications/PrismKit.app"`
4. 按提示授权（见下一节），菜单栏出现 PrismKit 的图标就说明在运行了。

系统要求：macOS 14 Sonoma 或更新版本。

### 需要的权限

改写按键需要系统授权。PrismKit 的设置窗口会一步一步带你打开对应的设置页，授权后马上生效：

| 权限 | 用来做什么 |
|---|---|
| 辅助功能 | 触发全局快捷键、粘贴剪贴板内容、找到文字光标的位置 |
| 输入监控 | 识别当前使用的是 Windows 键盘还是 Mac 键盘 |
| 剪贴板读取 | 在后台记录剪贴板历史（在系统设置里选“始终允许”） |
| 文件和文件夹 | 第一次打开文件搜索时，系统会问能不能访问“桌面”“文稿”“下载”；点了不允许的文件夹搜不到 |
| 屏幕录制 | 首次截图、长截图或识别屏幕文字时由系统提示授权 |
| 自动化（访达，按需） | 如果访达只提供窗口标题，选择该窗口的目录后，系统可能询问是否允许 PrismKit 读取其准确位置 |
| 本地网络 | 仅开启跨设备剪贴板共享时，用于在局域网内发现并加密连接你的其他 PrismKit 和 Win顺 电脑 |

### 常见问题

**Mac 有没有像 Windows Win+V 那样的剪贴板历史？**
有。Mac 键盘按 **Option+V** 打开历史，**Command+V** 直接粘贴。Windows 键盘按 **Win+V** 打开。也可以在 **设置 › 剪贴板** 自定义呼出快捷键，或从菜单栏选择“剪贴板历史”。

**Mac 上有没有像 Everything 那样快速搜索文件的工具？**
装上 PrismKit，连按两下 Ctrl 就能搜，支持拼音首字母，不用记完整文件名。

**Mac 怎么搜 Word、Excel、PDF 里的文字？**
PrismKit 的文件搜索也能按内容搜：txt、CSV、JSON、代码、Word、Excel、PowerPoint、PDF 都支持，外接的 NTFS 硬盘也能搜，结果里直接显示匹配的那一行。

**Mac 接了两块屏幕，怎么让它们的缩放不一样？**
macOS 本来就支持每块屏幕单独设置。PrismKit 的“显示器”页把它做成了 Windows 那样的百分比，每块屏一个下拉菜单。

**收费吗？会上传我的数据吗？**
完全免费，源代码公开。检查更新时连接拾穗发布服务，下载安装包时先走第三方加速镜像（目前依次是 gh-proxy.com、ghfast.top），都不行再用 GitHub。可以在设置里关掉自动检查。每天最多一次的匿名装机报告只包含随机化的电脑标识（由机器标识加项目名做 SHA-256 得到，不可还原）、版本号、系统版本和芯片架构。可以在“设置 › 通用”里关掉“发送匿名统计”，关掉后便不再发送装机报告。剪贴板内容默认只保存在你自己的电脑上；开启跨设备共享后，数据仅在你局域网或虚拟局域网内的设备间端到端加密直传，不经过云端服务器。

**怎么更新到新版本？**
PrismKit 定期向拾穗发布服务检查有没有新版本，有的话弹出窗口，写着新版本改了什么，点“立即更新”就会先从加速镜像下载（镜像不可用时换下一个地址，最后用 GitHub 原始地址），核对大小、SHA-256 和签名，通过后装好并重新打开，设置和授权都保留。镜像是第三方，安装包是否可信完全靠这些核对：摘要不符的文件会被丢弃。所有地址都失败才会提示重试。也可以在菜单栏图标里选“检查更新…”。

**以前装的是 Mac顺 或 Win顺？**
应用已改名为 PrismKit。退出旧版后把“应用程序”里的旧版拖到废纸篓，再安装 PrismKit，权限、设置、剪贴板历史与本地索引会自动迁移，无需重新授权。

**怎么卸载？**
在菜单栏图标里选“退出”，然后把“应用程序”文件夹里的 PrismKit 拖到废纸篓。

### 反馈

遇到问题或有建议，欢迎在 [Issues](https://github.com/Ive4/PrismKit/issues) 里提出。

### 从源码编译

只需要 Command Line Tools（`xcode-select --install`），不需要 Xcode。

```bash
scripts/dev-cert.sh            # 第一次：生成开发用的签名证书（只需一次）
scripts/build-app.sh --install # 编译打包，装到“应用程序”文件夹并启动
scripts/test.sh                # 运行单元测试
scripts/check-l10n.py          # 检查界面文字是否都有英文翻译
scripts/release.sh             # 打包发布用的通用版 dmg（Apple 芯片 + Intel）
```

源码结构和设计见 [docs/architecture.md](docs/architecture.md)，需求明细见 [docs/requirements.md](docs/requirements.md)。

---

<a id="english"></a>

## English

**What is PrismKit?** PrismKit (formerly MacShun / WinShun) is a small macOS menu bar app that makes your Mac smoother to use. It adds everyday tools that macOS lacks or hides away: clipboard history (with encrypted cross-device sharing, text transforms, and QR phone share), press-Ctrl-twice file/window search and inline calculator, area/scrolling screenshots, pins and screen recording, per-display scaling and external monitor brightness, a menu bar performance monitor, system-level productivity enhancements, and on-demand system cleaning. No new shortcuts to learn and no configuration files to write.

It lives in the menu bar (or can be hidden completely in Settings), stays out of the Dock, needs no account, and is completely free. It connects to the internet for software updates and an anonymous install report at most once a day. You can turn off the report in Settings › General.

The interface is available in **English** and **Simplified Chinese**. It follows your system language, or you can pick one in Settings › General.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/keyboard-dark-en.png">
    <img src="docs/images/keyboard-light-en.png" width="720" alt="PrismKit settings window: Windows keyboard shortcuts on Mac">
  </picture>
</p>

### Features

When you open Settings, Software Update, or File Search, the window opens on the display under your pointer.

#### 📋 Clipboard history (Option+V / Win+V)

- Press **Option+V** on a Mac keyboard or **Win+V** on a Windows keyboard (customizable in **Settings › Clipboard**, alongside a standalone global **Paste as Plain Text** shortcut), or open it from the PrismKit menu bar icon. Click to select and double-click or press **Return** to paste, or enable **Click to paste**, **Paste plain text by default**, **Keep item place on paste**, and **Pin panel for continuous pasting (⌘T)**. In the file search bar, selected text goes into the query.
- The panel opens next to the text caret or the PrismKit file search bar, falling back to the pointer. It can be resized by dragging its edges and remembers its size and preview state. It opens above or below while keeping the search field closest to where it opened.
- **Filters, preview, lightbox, and colors.** Filter by text, links, images, files, pinned items, or custom groups, and choose a default tab on open. Hover opens an interactive preview card you can move into to scroll or drag-select text (**⌘C** to copy / **Return** to paste). Click the eye or press **⌘Y** for the side preview with native Quick Look for single files, text/code snippets, animated GIF play/pause, a zoomable/pannable image lightbox (**Space**), and color swatches (HEX / RGB / HSL) with one-click multi-format copy.
- **Quick paste, editing, and floating cards.** Hold **Option** to show numbers on visible rows and press **Option+1–9** to paste. Press **Shift+Return** for the alternate plain/formatted paste, **⌘⇧C** to copy, **⌘E** to edit text inline or re-annotate an image, and **F3** to float an image or render text as a floating card on screen.
- **Groups, 7-color notes, masking, and undo.** Create, rename, and jump to custom groups (**⌘G**); reorder pinned or grouped items with **⌘↑/↓** (protected from trim limits and Clear All). Add 7-color notes, mask sensitive items (hidden in list, preview, and search while still pasteable), and undo deletions with **⌘Z** (restoring text, images, and groups). Search with multi-word AND queries, inline `@app` source filters, and Chinese pinyin (e.g. `jtb` finds 剪贴板).
- **Batch paste, smart export, transforms, global snippet triggers, phone share, and ZIP backup.** Multi-select with **⌘-click**, **Shift-click**, or **⌘A**; customize the batch separator or batch-paste multiple file entries together. Smart-export items to files (**⌘S**, auto-detecting JSON, CSV, HTML, SVG, code, `.webloc`, etc., individually or merged), drag items directly into Finder or chat apps, apply 15 local text transforms (merge PDF line breaks, JSON format/minify, Base64/URL encode & decode, extract URLs/emails, trim blank lines, case conversions), decode QR/barcodes or **remove image backgrounds (local cutout)**, copy compressed JPEG or 1x logical image size, expand dynamic variables (`{date}`, `{time}`, `{datetime}`, `{weekday}`, `{uuid}`, `{clipboard}`) in pinned/grouped snippets, bind **global snippet triggers** (type a short prefix like `;mail` anywhere to auto-expand while preserving your pasteboard), share items to your phone or upload text, photos, and files back to your Mac via the **two-way LAN QR web page** (also accessible directly from the menu bar **Phone Share (QR Send & Receive)**), and back up/restore history via validated ZIP archives in Settings.
- Stores text, images (including animated GIFs), and files copied in Finder. Optionally strips common tracking parameters (`utm_*`, `spm`, `fbclid`, `vd_source`, etc.) from copied URLs, and lets you configure excluded apps, retention days, and duplicate-keeping in Settings. Automatically skips concealed password-manager entries and stays local to your Mac by default.
- Right-click an image and choose **Copy Text from Image** for the full recognized text. Enter pastes the image.
- **Find pictures by their text.** PrismKit recognizes saved clipboard images locally, including older entries. Search for a word or its pinyin, then press Enter to paste the original image or F3 to float it on screen.
- **Cross-device clipboard sharing (ShunSync v1).** Optionally enable in **Settings › Clipboard** to sync text, images, files, and folders end-to-end encrypted with other PrismKit and WinShun computers on your LAN or virtual LAN (such as Tailscale), with no account or cloud server. Supports LAN auto-discovery, 6-digit pairing, and group invite codes; files sync as manifests with a lightweight corner toast offering one-click **Receive & Copy** or **Save to Downloads** streaming transfer, and concealed password entries are never synced. Pause or resume sharing anytime from the menu bar.
- Choose **Pause Clipboard Recording** from the menu bar to pause new entries. Existing history stays available for search and paste. After resuming, recording starts with the next copy.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark-en.png">
    <img src="docs/images/panel-light-en.png" width="400" alt="PrismKit clipboard history panel (Win+V) with search">
  </picture>
</p>

#### Screenshots and text capture

- Choose **Take a Screenshot** from the menu bar to drag an area or hover-detect UI elements, panels, and windows. Auto-detection fuses pixel-based visual UI analysis with Accessibility probing, with **scroll wheel** to step through hierarchy levels, **Tab** for window-only mode, visual edge snapping, and full-edge drag resizing/flipping. Press **Enter** or double-click to copy, **⌘S** to save PNG (saves directly when a default folder is set, **⇧⌘S** for Save As), **⇧C** to OCR text inside the selection, and **Esc** or right-click to step back. Press **? / F1** for contextual shortcut hints and **H** to hide the toolbar.
- **Annotation tools and shortcuts.** Alongside rectangle, ellipse, arrow, line/polyline/curve, text, step number, polygon, and solid redaction, PrismKit includes **mosaic/blur, freehand brush, highlighter, and spotlight**. Press **1–9 / 0** to switch tools, **[ / ]** to adjust stroke width or strength, and hold **Shift** to lock squares, circles, or 15° angles.
- The line and arrow tools support arrowheads at the start, end or both ends, or a plain line. Choose filled, outlined or open arrowheads. Switch to the selection tool and click an existing line to restyle it or drag its endpoints.
- Open **Annotation Style › Line shape** to draw a polyline or curve with the line tool, or a curve with the arrow tool. Click to add polyline nodes, then press **Enter**, double-click or right-click to finish. Click the first node to close the path. While drawing, press **Delete** to remove the last node or **Esc** to cancel the stroke. Drag out a curve and adjust its curvature with the control points. Double-click a finished line, arrow, polyline or curve to insert a node. Straight lines and arrows become editable polylines and retain their arrowhead styles. Select a node and press **Delete** to remove it. Use **⌘Z** to undo and **⇧⌘Z** to redo. Hold **Shift** to snap to 15° increments while drawing or editing points.
- **Screen color picker**. Hover over a pixel to see its swatch and value in the magnifier. Tap **Shift** to cycle through **HEX, RGB and HSL**. PrismKit remembers the format for your next screenshot. Press **C** to copy the displayed value and exit. If you have a polygon selection or annotation edits, the screenshot stays open so you can keep editing.
- **Pixel adjustment**. Use **WASD** to move the pointer by one pixel, or hold **Shift** for ten. Arrow keys also move the pointer before you select an area. After selection, use the arrow keys to move it or **Shift + arrow keys** to resize a rectangular selection.
- **Redaction Assist, Capture & Translate, local cutout, barcode decode, beautifier, ruler & recording.** After selecting an area, click **Redaction Assist** to detect likely Chinese mobile numbers, email addresses, mainland ID numbers, bank cards (Luhn-verified), API tokens, and IPv4 addresses locally, with solid, pixel mosaic, or Gaussian blur redaction plus one-click **Redact All**; use **Capture & Translate (`⇧T`)** (also from menu bar or global hotkey) to OCR regions and pin an adaptive-background **translated overlay** (right-click to toggle original or open Translator), or click **Remove Background** (macOS 14+ on-device Vision foreground cutout) to copy a transparent PNG. Also supports a crosshair **Pixel Ruler (M)**, one-click **QR/barcode decode**, gradient **Beautify & Copy** presets, **Copy at 1x logical size**, **MP4 / GIF area recording**, and **3s / 5s delayed capture** from the menu bar.
- Double-click the edge of a **Solid Redaction** mark to insert a point and edit it as a filled polygon with its original color. Select a point and press **Delete** to remove it. Use **⌘Z** to undo or **⇧⌘Z** to redo.
- Choose **Copy Text from Screen** and release the mouse to copy text. Simplified Chinese, Traditional Chinese and English are recognized on the Mac.
- **Add notes and numbered steps.** Select Text and click to type. Shift+Enter inserts a line break, and Enter commits the text. Double-click a label to edit it. Drag either side of a selected text box to adjust its width and wrap the text. Use Annotation Style to change the alignment, bold weight, or background of a text box. Choose Step Number and click to place successive badges. Double-click a badge to change its number. Select a mark to move or delete it. Deleting a badge shifts the following numbers down. ⌘Z undoes a change and ⇧⌘Z redoes it.
- **Polygons and annotation styles.** Outline an irregular area with a polygon, or use Anchor Selection to select a shape with a transparent exterior. Once a selection or polygon annotation is closed, drag points to reshape it, double-click an edge to insert a point, or select a point and press **Delete** to remove it. Double-click a rectangle or ellipse edge to insert a point and edit it as a polygon or closed curve, respectively, with its original color and stroke width. Hold **Shift** to snap to 15° increments when drawing or dragging points. Undo selection edits and annotations in order with **⌘Z**, or redo with **⇧⌘Z**. Annotation Style offers color, stroke width and text size controls.
- **Size presets, recent regions, and history.** Press **F** or click the dimension badge to type exact pixel dimensions, lock aspect ratios, or apply common presets. Press **R / ⇧R** to cycle through the last 10 regions on that display, and **, / .** to browse recent captures. Arrow keys move the selection by one physical pixel, and Shift with an arrow adjusts its width or height.
- **Scrolling screenshots**: select the scrollable content of a page, document or chat and press **⌘L / Ctrl+L**. When the controls are ready, scroll slowly down inside the blue frame. Click **Finish** to review. Choose **Annotate** to mark any part of the long image, then **Done** to return to the preview and copy, save a PNG or float it. With Accessibility access, Enter finishes and Esc cancels. Select the scrolling body to avoid repeating a fixed sidebar, and pause large videos before capturing. If an overlap is lost, scroll back slightly and continue.
- **Float an image** with F3 or the Float on Screen button after making a selection. You can also float a clipboard image from the menu bar or an image entry in history. Drag to move, drag a corner or scroll to zoom, double-click for actual size, and Control-scroll for opacity. Right-click for in-pin OCR text copy, **Translate Text in Image / toggle original & translated**, **Remove Background (Cutout)**, in-place re-annotation, beautify & copy, 1x logical copy, 90° rotation, horizontal/vertical flip, click-through mode (restore anytime via **Restore Pin Interaction** in the menu bar), copy, save, or close; hide/show all pins globally from the menu bar or a custom hotkey. Also toggleable by Esc when focused.
- Capture, OCR, and toggle-all-pins shortcuts can be configured under **Settings › Capture**. Allow screen recording when prompted on first use.

#### 🔍 File search (like Everything)

- **Press Ctrl twice** to open a capsule search bar; results appear as you type, instantly even across tens of thousands of files. Pressing it again while open keeps it open; Esc closes it.
- **Pinyin search** for Chinese file and app names.
- **Find system features, quick actions, open windows, and quick calculations**: try “no sound” for Sound Output, “menu bar icons” for Control Center Menu Bar settings, or “task manager” for Activity Monitor, and run **system quick actions** directly from search results (lock screen, toggle dark mode, show/hide desktop icons, empty trash with confirmation, restart Finder, eject external drives, Keep Awake, Presentation Mode, mic mute, toggle pins, screenshot/capture translate, Phone Share, and System Cleaner). Enable **Search Open Windows** to jump directly to open windows by title or app name. Enable **Inline Calculator & Conversions** to evaluate math/percentages, convert radixes (`0xff`), units (`100px to rem`), Unix timestamps/timezones/dates, colors, Chinese RMB uppercase, or generate UUIDs/passwords/Base64/URL encoding/local IPs right in the search bar (Enter copies).
- **Searches file contents too**: text inside txt, Markdown, CSV and JSON files, code (ts, js, py, swift, vue, html…), config (yaml, xml, toml), subtitles (srt, ass, lrc), plus Word, Excel, PowerPoint and PDF (skipping generated and dependency folders like node_modules, dist and build); uses **Spotlight (Lightweight)** by default for zero extra disk or background usage (including Pages, Numbers, and Keynote), or switch to **Local Index** under **Settings › File Search › File Contents** for short Chinese queries, external NTFS drives, scanned PDF OCR, and matching line previews. Start in **Files & Features**. Press Tab to switch to **Contents**, **System**, or **All**; only Contents and All search inside files. Files you open often rank higher.
- **Filter files** with `quote *.pdf !draft` to find PDFs and exclude names containing “draft”. Use `ext:pdf,docx` for either type. In Contents, words match document text while filters apply to the file name. Quote the whole query to search for a literal name such as `"!important"`.
- Enter opens the selection and Ctrl+Enter reveals it in Finder. Press **⌘Y** or click Quick Look to preview it, use ↑↓ to browse matches, and press Esc to return to the selected result.
- Press **Ctrl+O / ⌘O** or click **More Actions** to open the selected result’s actions (including opening in detected terminals/code editors or copying POSIX shell-quoted paths). Use the arrow keys to choose an action, press **Enter** to run it, or **Esc** to return to search.
- **Drag out search results.** Drag a file or folder from the results to Finder or another app that accepts file drops. This works for both file name and content matches.
- **Expand or move the search panel**. Use **Ctrl+E** or the right-hand button to expand. Select more than one file kind and combine the selection with date, size, or folder filters. Put filters at the left or above the results. Click a column to sort and scroll to the bottom to load more. Drag the top grip to move the window or the lower-right corner to resize the expanded panel. The compact and expanded views remember their positions separately and restore them on the same display. Press **Ctrl+E** again to collapse with your current search, or **⌘Y** for Quick Look.
- **Search a specific folder**. Use **Search This Time** in the expanded panel’s Folder menu to search names in the folder and its subfolders. Choose **Add to Search Locations** to include it in future global searches. You can also manage folders in **Settings → File Search → Search Scope**. Mount SMB shares in Finder first. Added shares are indexed by name, marked offline when disconnected, and restored when remounted.
- **Save filters and find Chinese homophones**. Saved Filters recalls a folder, kind, date, size, and sort order while keeping your current query. If a Chinese file name has no literal match, search tries whole-syllable homophones.
- **Search within a project.** Select a folder and press **⌘F**, or choose **Search in This Folder** from its context menu. Words and filters apply throughout its subfolders. Choose Contents for previously indexed text. **Esc** returns to the previous query and selection.
- **Pin project folders.** Right-click a folder result and choose **Pin to Project Folders**. Press Ctrl twice to see your pins in the empty search panel. Click a folder or press Enter to search inside it, and press Esc to return to the list. Select a folder and click **Unpin** to remove its shortcut.
- **Jump to a folder in Open and Save dialogs.** With a native file dialog active, press **Ctrl twice**, then **Enter** to go to the current Finder folder. The empty search field lists the current Finder folder, pinned project folders and recently visited dialog folders in that order. You can also type to find a file or folder and press **Enter** to go to its location. The Save dialog keeps the name you entered.
- **Paste a path**: relative paths like `art/gpt/style_reference.png`, paths written with Finder's localized folder names, `~/Desktop/…` and full paths all work, and so do Windows paths like `D:\Docs\contract.docx` (quoted or not; the drive letter is ignored). If the folders are partly wrong, files with a matching name still show up, ranked by how much of the path matches. A native folder path ending in `/` lists its immediate children, even outside the index. Keep typing to filter that folder. Words can also match a mix of folder and file names: `spring quote` finds `Spring Project/Quote.xlsx`. Exact names come first, with ties favoring the current Finder folder.
- Searches your home folder, Applications and external drives (scanned in the background with a local persistent cache for fast reconnects and FSEvents catch-up; Windows system folders skipped). File name and content indexes stay on your Mac; nothing goes online.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark-en.png">
    <img src="docs/images/search-light-en.png" width="600" alt="PrismKit file search: press Ctrl twice to search file names and contents">
  </picture>
</p>

#### 🖥️ Display scaling, brightness & profiles

- Pick scaling for each screen in Windows-style percentages (100%, 125%, 150%…) instead of guessing "looks like" resolutions.
- Only sharp options are listed. For non-Retina screens such as 1440p monitors, macOS only offers 100% and 200% sharply, and the page says so.
- Pick the refresh rate for each screen (144 Hz, 120 Hz, 60 Hz…) right next to scaling.
- **External brightness, volume, keyboard hotkeys & DDC/CI input switching**: adjust external monitor brightness and volume via hardware DDC/CI (falling back to software dimming down to 25% when unsupported), control the display under the pointer with keyboard brightness/volume media keys (plus `F14`/`F15`, holding `⌥⇧` for fine steps; volume keys intercept only DDC-volume-capable external displays), and switch DDC/CI input sources (DP 1/2, HDMI 1/2/3, USB-C) from Settings or the menu bar.
- **Display profiles**: save per-display scaling, HiDPI, and refresh-rate setups and switch between them in one click from Settings or the menu bar.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/display-dark-en.png">
    <img src="docs/images/display-light-en.png" width="520" alt="PrismKit display settings: Windows-style scaling percentages and refresh rate for each screen">
  </picture>
</p>

#### 📊 Performance monitor

- See **CPU and memory usage** in the menu bar every 5 seconds by default; turn on **GPU, chip temperature, and network speed** as needed, reorder metrics, choose **Every 2 / 5 / 10 seconds** refresh intervals (slowed further in Low Power Mode), or switch between **Text, Icons, and Trend** styles in **Settings › Monitor** (icon and trend styles can combine CPU and GPU); disabled readings stop collecting.
- Click the menu bar icon to open the smooth, animated native performance popover (with a quick System Cleaner button in the header), featuring Overview, Processor (Apple Silicon P/E per-core bars and per-GPU load), Memory (pressure, breakdown, and top processes), Network (active interface IP, session traffic, and local listening TCP ports inspector/terminator), and Hardware (sensors, fan RPM, Bluetooth peripheral battery, disk capacity/I/O with volume eject-blocker diagnostics, and battery wattage/health). Closing the popover stops deep sampling.
- Enable **Resource & Low-Battery Alerts** to get local notifications on sustained high CPU, critical memory pressure, or low Bluetooth peripheral battery (with a 15-minute cooldown per alert type). All readings stay local and require no administrator privileges.

#### 🛠️ System enhancements, cleaner & config backup

- **System enhancements**: lock your default microphone (prevent Bluetooth headset HFP switching) plus global mic mute hotkey, auto-switch/remember per-app input sources with an optional caret/pointer HUD badge, Keep Awake (timed or indefinite, battery-disconnect stop, and per-app auto-awake rules), **One-Click Presentation / Meeting Mode** (coordinated Keep Awake, hide all pins, pause clipboard recording, hide desktop icons, and mute/lock mic with exact snapshot restoration on exit or app termination), and Cmd+Q Quit Guard (double-tap or hold to quit with per-app exclusions).
- **System cleaner**: open the standalone **System Cleaner** workbench from the menu bar or the performance popover header/Hardware tab to selectively clean grouped caches, completely uninstall apps, remove old installers or project build artifacts, analyze disk usage, optimize system caches, and slim universal apps directly in-app on Apple Silicon via `tw93/Mole` (auto-installs to `~/.local/bin` on demand, Trash-first safety, shared `~/.config/mole/whitelist`, cleanup history, and zero bundled GPL source code).
- **Hide icon & JSON config backup**: hide the PrismKit menu bar item completely in **Settings › General** while opening Settings via a custom global hotkey; export and import global settings, pinned folders, and saved search filters as JSON snapshots.

Every option can be found with the **search box** at the top of the settings window (⌘F).

### Download and install

1. Download `PrismKit-<version>.dmg` from the [Releases page](https://github.com/Ive4/PrismKit/releases/latest). **One universal file runs natively on both Apple Silicon (M1/M2/M3/M4…) and Intel Macs.**
2. Open the dmg and drag **PrismKit** into Applications.
3. On first launch macOS says it cannot verify the developer, because the app is not yet signed with a paid Apple Developer ID. Open it once using either method; macOS won't ask again:
   - Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
   - Or run in Terminal: `xattr -dr com.apple.quarantine "/Applications/PrismKit.app"`
4. Grant the permissions below. When the PrismKit icon appears in the menu bar, it is running.

Requires macOS 14 Sonoma or later.

### Permissions

| Permission | Why |
|---|---|
| Accessibility | Trigger global shortcuts, paste from history, find the text cursor |
| Input Monitoring | Detect whether the active keyboard uses a Windows or Mac layout |
| Pasteboard access | Record clipboard history in the background (choose "Always Allow") |
| Files and Folders | The first time you open file search, macOS asks about Desktop, Documents and Downloads; folders you deny won't be searched |
| Screen Recording | Prompted on first use of screenshots, scrolling capture, or copying text from screen |
| Automation (Finder, optional) | If Finder exposes only a window title, choosing that folder may prompt for permission to read its exact location |
| Local Network | Only used when cross-device clipboard sharing is enabled, to discover and connect over encrypted LAN links to your other PrismKit and WinShun computers |

The settings window walks you through each one, and changes take effect immediately.

### FAQ

**Is there a Win+V clipboard history for Mac?**
Yes. On a Mac keyboard, **Option+V** opens history and **Command+V** pastes. On a Windows keyboard, press **Win+V** for history. You can also customize the shortcut in **Settings › Clipboard**, or choose **Clipboard History** from the PrismKit menu bar icon.

**Is there an Everything-like file search for Mac?**
PrismKit includes one: press Ctrl twice and start typing.

**How do I search text inside Word, Excel or PDF files on a Mac?**
PrismKit's file search also matches contents of txt, CSV, JSON, code, Word, Excel, PowerPoint and PDF files, including on external NTFS drives, and shows the matching line.

**How do I use different scaling on two monitors?**
macOS supports per-display scaling; PrismKit's Displays page shows it as Windows-style percentages, one menu per screen.

**I have MacShun or WinShun installed. How do I upgrade?**
The app has been renamed PrismKit. Quit the previous version, drag it from Applications to the Trash, then install PrismKit. Permissions, settings, clipboard history and local indexes carry over, so there is nothing to grant again.

**Is it free? Does it collect data?**
Free and open source. PrismKit checks for updates through the Gleaning release service and tries third-party mirrors for installer downloads, with GitHub as the fallback. You can turn off automatic checks in Settings. The anonymous install report runs at most once a day and includes a SHA-256 hash of the machine identifier and project name, the app version, the macOS version, and the chip architecture. You can turn off install reports with “Send anonymous usage statistics” in Settings › General. Clipboard history stays local to your Mac by default; if you enable cross-device sharing, data is transferred end-to-end encrypted directly across your LAN or virtual LAN without any cloud server.

**How do I update?**
PrismKit periodically checks the Gleaning release service. When there is a new version, a window shows what's new; click Update Now to download it from an accelerated mirror (falling back to the next address, and finally to the original GitHub URL), verify its size, SHA-256 and signature, then install and reopen, keeping settings and permissions. Mirrors are third parties, so trust comes entirely from those checks: a file with a wrong digest is discarded. You only see an error to retry if every address fails. You can also choose Check for Updates… from the menu bar icon.

### Feedback

Bug reports and suggestions are welcome in [Issues](https://github.com/Ive4/PrismKit/issues).

### Build from source

Only the Command Line Tools are needed (`xcode-select --install`), not Xcode.

```bash
scripts/dev-cert.sh            # once: create a local code-signing certificate
scripts/build-app.sh --install # build, install to /Applications and launch
scripts/test.sh                # run unit tests
scripts/check-l10n.py          # check that every UI string has an English translation
scripts/release.sh             # build the universal release dmg (Apple Silicon + Intel)
```

See [docs/architecture.md](docs/architecture.md) for architecture and module details, and [docs/requirements.md](docs/requirements.md) for product requirements.

---

## LINUX DO

本项目积极参与并认可 [LINUX DO 社区](https://linux.do)。

PrismKit is proud to be part of the [LINUX DO community](https://linux.do).

## 许可证 · License

PrismKit 以 [MIT 许可证](LICENSE) 发布。Copyright © 2026 LingCore.
借用的第三方代码登记在 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

PrismKit is released under the [MIT License](LICENSE). Copyright © 2026 LingCore.

Windows 是微软公司的商标，Mac 和 macOS 是苹果公司的商标。本项目与微软、苹果没有任何关联。
Windows is a trademark of Microsoft Corporation. Mac and macOS are trademarks of Apple Inc. This project is not affiliated with Microsoft or Apple.
