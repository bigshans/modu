# modu

Linux / Windows 桌面 + Android 的 RSS 阅读器。核心是两件事：**把正文干净地抓下来**，以及**整篇翻译**（原文 / 译文 / 双语对照）。

程序名 / 可执行文件叫 **modu**（跑 `./build/linux/x64/debug/bundle/modu`），界面标题是「墨读RSS」——黑白极简的界面配色，配上默认的衬线正文。设置 → 通用 → 主题色里能改强调色：选预设或填 `#RRGGBB` 色号，浅色/深色会各自压暗/提亮到对比度够 4.5:1。列表顶部的日历按钮可以按日期筛选文章：选某一天或起止日期区间（本地时区、含首尾两天），也能只选开始或结束；在弹窗里选好后点「确定」生效，筛选条件和搜索、未读、收藏可以叠加，清掉立即恢复全部。

侧栏的「AI 日报」是一个独立页面：按本地日期把当天订阅的文章分批交给 AI 压成一句话、再汇总成一份日报，日报后面可以继续追问（AI 会按需搜索当天文章或阅读某篇文章的详情）。每篇文章的一句话要点单独缓存，新增文章只总结新来的那几篇：可以只看最新（只总结新文章、不改动全天日报），也可以增量合并进现有日报；设置 → 翻译与 AI 里可以配置每批篇数、关注偏好、日报 Prompt 和「自动生成 AI 日报」开关（默认关）。

Flutter 一套 UI，抓取解析与正文提取全在 Dart 里完成，无原生依赖。正文提取参考 [Defuddle](https://github.com/kepano/defuddle) 的流水线思路重做，比原来的 readability.js 更保守、更少误删正文。

## 构建

一个脚本管两端，产物都落在 `dist/`（中间产物全在临时目录，不在仓库里留垃圾）：

```bash
./build.sh android    # 三个分 ABI 的 APK + universal APK
./build.sh arch       # flutter build linux --release + 打成 pacman 包
./build.sh all        # 两端一起

# 常用开关
./build.sh android --split        # 只要分 ABI 的
./build.sh android --universal    # 只要 universal 的
./build.sh all --suffix dev       # 版本名带 -dev，产物形如 modu-1.1.4-dev-*.apk
./build.sh arch --pkgrel 2        # Arch 包的 pkgrel
./build.sh arch --no-clean        # 跳过 flutter clean
DRY_RUN=1 ./build.sh all          # 只打印要执行的命令
```

版本号从 `pubspec.yaml` 读（`1.1.4+6` → `1.1.4`，versionCode 用 6），
PKGBUILD 里的 `pkgver` / `pkgrel` 由脚本改写，不用手动改。
Arch 包的 `pkgver` 不含 `-`，所以 `--suffix dev` 会写成 `1.1.4.dev`。

### Windows 构建

Windows 版（Flutter Windows runner + WebView2）需要在 Windows 上构建：装好
Flutter SDK 和 Visual Studio 2022（勾选「使用 C++ 的桌面开发」），然后在仓库根目录的
PowerShell 里跑：

```powershell
.\build.ps1              # 构建 release 并打包成 dist\modu-<版本>-windows-x64.zip
.\build.ps1 -Suffix dev # 产物名带 -dev
```

构建产物在 `build\windows\x64\runner\Release\`（`modu.exe` + `data\` 目录，
两者要放在一起），直接双击 `modu.exe` 即可运行。系统需要 WebView2 运行时
（Windows 11 自带；Win10 一般随 Edge 已安装）。

装了 [Inno Setup](https://jrsoftware.org/isinfo.php) 的话，`build.ps1` 还会顺手用
`packaging/windows/modu.iss` 打一个带卸载项的安装包
`dist\modu-<版本>-windows-x64-setup.exe`（装到 `%ProgramFiles%\墨读RSS`，
创建开始菜单快捷方式，可在「应用和功能」里卸载）。

注意：`build.ps1` 含中文，必须保存为 **UTF-8 带 BOM**，否则 Windows PowerShell 5.1
会按系统代码页解析报语法错误。

## 安装（Arch Linux）

```bash
./build.sh arch
sudo pacman -U dist/modu-1.1.4-1-x86_64.pkg.tar.zst
```

装完之后：命令行 `modu`，应用菜单里叫「墨读RSS」，文件都在 `/opt/modu`。

## Android 签名

正式签名的 keystore 和密码**放在仓库外面**，默认读 `~/.config/modu/key.properties`：

```properties
storeFile=/home/<user>/.config/modu/modu-release.jks
storePassword=...
keyAlias=modu
keyPassword=...
```

找不到这个文件时会自动退回 debug 签名（`flutter run --release` 仍然可用），
所以仓库里没有任何密钥，别人 clone 下来也能直接构建。

生成密钥：

```bash
keytool -genkeypair -v -storetype PKCS12 \
  -keystore ~/.config/modu/modu-release.jks -alias modu \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -storepass '<密码>' -keypass '<密码>' \
  -dname "CN=modu, O=aerian, C=CN"
```

> PKCS12 的 keyPassword 必须和 storePassword 相同，否则打包时报
> `Given final block not properly padded`。

## 跑起来

```bash
flutter run -d linux        # 桌面
flutter run -d <android-id> # 手机
```

构建产物：

```bash
./build.sh android   # 等价于 flutter build apk --release [--split-per-abi] + 归位到 dist/
./build.sh arch      # 等价于 flutter build linux --release + 打 pacman 包
```

### 代理与「换路重试」

配了代理之后，抓取不是死走代理：每次重试会**交替走代理 / 直连**（代理 → 直连 → 代理）。
国内网络下「有些站只走直连、有些站只走代理」太常见了（比如国内博客会拒绝境外出口 IP），
自动换路能覆盖大部分情况。只在网络层错误（超时、TLS 握手失败、连接被重置）时换路，
HTTP 状态码错误不换——那种换了也一样。

### RSSHub

很多站点自己不发 RSS，RSSHub 用「路由」把它变成一个订阅源。这里是这么接的：

- **设置 → RSSHub** 管实例：候选清单 + 单选一个来用。设置页只显示当前在用的那一条
  （带连通性结果），增删 / 切换 / 测速都在「管理实例」弹窗里，弹窗按来源分两组：
  - **我添加的**：自建、内网、别人给的地址，只有自己增删才会变，刷新官方列表**不会**动它；
  - **官方列表**：从官方文档的实例表格远程拉
    （[docs.rsshub.app/zh/guide/instances](https://docs.rsshub.app/zh/guide/instances)，每天对一次，只取表里第一列），
    拉不到（离线 / 文档改版）才退回内置的一份兜底。从官方列表里移出的实例记下来，刷新后不会再冒出来，
    「恢复官方列表」会把它们放回来并再跟官方对一次。自己添加的那组照样不受影响。
  两份分开存（`rsshubInstancesMine` / `rsshubInstances`），所以刷新只换官方那份。
  「测试连通性」会并发打 `/healthz` 并把结果标在每一行上。
  判定只认 **2xx**：`rsshub.app` 被 Cloudflare 拦时 `/healthz` 也回 403，以前把 403 当「通」，
  就会出现测试一片绿、拉订阅一片红的情况；现在会直接标成「被拦，换实例」。
- **粘一个网页地址就够了**：站点自己没发 RSS 时，在添加订阅里粘站点首页、直接点添加就会自动探测；
  也可以点「查找订阅源」。它会拿 RSSHub Radar 的站点规则
  （`/api/radar/rules`，上千个站点，本地缓存七天）把地址对到具体路由上，列出「这个站点能订什么」——
  比如粘 `space.bilibili.com/123456`，直接给出「哔哩哔哩 · UP 主动态 / UP 主粉丝 / 用户追番列表」。
  粘具体页面也行：`space.bilibili.com/173323339/dynamic` 这种多带一段后缀的地址，会退一步只对路径前缀，
  再拿剩下那段当提示词把「UP 主动态」排到第一位（`/video` → 「UP 主投稿」同理）。
  规则只在网页自身找不到订阅源时才去拉，第一次会下 1MB 左右；设置 → RSSHub 里有状态和「下载 / 更新」按钮。
  下载和抓订阅一样换路（配了代理先走代理，失败再直连），并且**同时试几个实例**、整体有硬截止：
  第一个给出有效规则的赢，不再挨个等超时；实例都不通时还可以点「导入」，
  直接粘 `/api/radar/rules` 的 JSON，或者粘一个能取到它的地址（会记住这个来源，之后更新优先用它）。
- 也认 `rsshub://twitter/user/xxx`、`/twitter/user/xxx`，或者某个实例下的完整地址：
  程序认出路由后拼到**当前选中的实例**上。粘进添加订阅框时会直接显示识别出的路由和实例下拉
  （可当场换实例、看到最终地址），不用去设置页。同一时刻只用一个实例，所以这里是单选而不是优先级列表。
- **不知道路由叫什么**：添加订阅里点「不知道路由？找一条并填参数」，用站点名 / 关键词 / 路由搜
  本地规则库里的路由模板；选中后表单会把 `:uid` 这类参数逐个列出来（区分必填 / 可选），
  实时预览最终路由，点「使用这个路由」就填回添加框。
- **添加就是添加，不等网络**：粘 RSSHub 路由时一个请求都不发，订阅立刻建出来，
  标题先用路由凑一个（`bilibili/user/dynamic/123` → `dynamic 123`），内容在后台拉。
  后台刷新只打选中的实例一次，**单次请求 6 秒硬超时、不换路重试**：503 / 403 / 连不上都不会卡住，
  只会把错误记在行上（警告图标），等实例恢复后刷新成功会自动改名、补内容。换实例请去 设置 → RSSHub。
- 后台刷新拉不到时不会每轮都吵：RSSHub 的订阅集体失败才提醒一次，且半小时内只提醒一次。
- 订阅里记着自己用的实例（`feeds.rsshub_base`），所以**换实例只换前缀**：
  在设置里点另一个实例，所有 RSSHub 订阅的地址、连同指着旧实例的文章链接一起挪过去，路由部分不动。
  单个订阅也可以在编辑弹窗里点一下换到别的实例。
- 路由生成的页面（比如 `/telegram/channel/*`）不是能读的文章，链接指着实例本身时就不去爬网页，直接用订阅内容。

国内直连 `rsshub.app` 常被 Cloudflare 拦，镜像存活率也参差，长期用建议自建
（`docker run -d -p 1200:1200 diygod/rsshub`），然后把 `http://127.0.0.1:1200` 放第一个。

### 第一次打开必须先做的一件事

国内网络直连不到 `translate.googleapis.com`，所以要去 **设置 → 网络 → 代理** 填本地代理（例如 `127.0.0.1:1080`），否则翻译会一直转圈。填完立刻生效，不用重启。

## 界面

- 宽屏（≥1080）三栏：订阅源 / 文章列表 / 阅读区，自动选中第一篇预览（预览不标已读）
- 中屏（≥760）两栏，点文章全屏打开
- 手机：列表 + 抽屉，点文章进入阅读页
- **更新频率可以按订阅单独设**（跟随全局 / 15 分钟 / 1 小时 / 只手动…），到期的才去拉；
  新增和编辑订阅共用同一套「更多设置」（更新频率 / 翻译 / 正文抓取 / 代理 / RSSHub 实例），默认收起，只显示一行摘要
- 订阅可以放进**文件夹**（侧栏长按订阅→移动到文件夹；文件夹可折叠、重命名、整组标已读、**拖动调整顺序**）；
  订阅管理页是**文件树**：文件夹是一级节点（可折叠、可拖动排序、带未读数/条数、右键菜单能整组标已读 / 重命名 / 删除），
  订阅缩在下面、连着一条竖线，仍然可以直接更新、编辑、换文件夹、退订
- 桌面端**常驻托盘**：点关闭不退出，托盘菜单里有「打开 / 刷新全部 / 退出」
- 正文可以**选中复制**，右上角菜单还能「复制正文 / 复制原文 + 译文」
- 两套正文都在时，工具栏出现 **订阅 / 网页** 切换（feed 给的原文 vs 去广告后的网页版）
- 快捷键：`Ctrl+N` 添加订阅，`Ctrl+R` 刷新全部

> Android 构建如果卡在 Gradle 下载依赖，是因为 `android/gradle.properties` 末尾写死了本机代理（`127.0.0.1:1080`）；换机器或代理端口不同就改那里。

## 阅读区排版

抓下来的网页是「野 HTML」，直接丢给渲染器会很难看。这里做了三件事：

1. **压平元素自带的外边距**。`HtmlWidget` 里 `p`、`h*`、`ul` 默认带 `1em` 左右的 margin，和块级 padding 叠加后段距忽大忽小。现在用 `customStylesBuilder` 把 margin/padding 全清零，节奏完全由「块间距」控制。
2. **按块类型给节奏**：段落间距 16px，标题上 22px / 下 8px，图片上下 10px，引用、代码块各自有独立的容器样式；列表用独立的项目符号列，不用 `<ul>` 默认缩进。
3. **字体可选**：设置里能切衬线 / 无衬线 / 楷体 / 系统 / 自定义。默认衬线用内置的
   **Noto Serif SC**（`assets/fonts/NotoSerifSC-*.ttf`，GB2312 常用字子集，SIL OFL 许可，
   许可证在 `assets/fonts/OFL.txt`）——Linux 原本有 Noto Serif CJK / 思源宋体，Windows 没有，
   会被系统回退成宋体（SimSun）显得很旧。缺字时再按 Noto Serif CJK / 思源宋体 / 宋体 / Georgia
   依次兜底，不会出现豆腐块。

### Windows 默认字体

Windows 上 Flutter 的中文回退字体是宋体（SimSun），整个界面看起来会很旧。所以
`lib/theme.dart` 在 `defaultTargetPlatform == TargetPlatform.windows` 时把界面主题字体设成
**Microsoft YaHei UI**（后备 Microsoft YaHei / Segoe UI / Noto Sans SC），设置里的「系统」
正文字体在 Windows 上默认也用微软雅黑 UI；其他平台保持 Flutter 默认字体。

### 图片

图片显示踩过两个坑，都修了：

1. **提取时丢图**：很多站点（含阮一峰）的图是 `<p><img src="..."></p>` 这种「段落里只有一张图」。原来的 `_addParagraph` 第一行 `if (text.isEmpty) return;` 直接把整段丢了。现在纯图片段落会生成图片块。
2. **加载被图床拦**：sspai 的 CDN 不给 `Referer` 直接 403，而 Flutter 默认 `Image.network` 既不带 Referer 也不走代理。现在统一走 `ArticleImage`（带浏览器 UA + 文章 URL 当 Referer），并用 `HttpOverrides` 让图片请求也吃代理。

加载失败会显示可点的占位（点一下复制图片链接），不再是悄无声息一片空白。

### 内容完整性

- feed 只发布一个字段时（`content` 和 `summary` 同一份且够长），判定为全文，不重复爬网页
- 带「阅读全文 / Read more」标记的一律当摘要处理
- 网页版反而比订阅内容更短时（付费墙、懒加载、反爬），**保留订阅版**并提示，不让抓取结果顶掉更好的内容
- 改动了提取逻辑会把 `contentVersion` 加一，旧的正文缓存自动作废重切（否则修好的 bug 在老文章上不生效）

另外图片强制撑满阅读宽度（`BoxFit.fitWidth` + 圆角），表格和代码块横向滚动，不会撑破版面。

视频/音频/iframe 会作为独立媒体块保留（`BlockKind.video`）：内嵌浏览器阅读模式里由浏览器直接播放，原生阅读页显示带海报的播放卡片，点击后用内嵌浏览器或系统播放器打开。

## 两个核心功能是怎么做的

### 什么时候才去爬网页

不是每篇都值得抓。`设置 → 正文` 有三档：

| 策略 | 行为 |
| --- | --- |
| 智能（默认） | feed 里已经有全文就直接用，**不发请求** |
| 总是抓原网页 | 每次都抓，正文最干净（去广告、去导航） |
| 从不抓取 | 只看 feed 给的内容，离线最快 |

「feed 有没有全文」的判断在 `feedContentIsFullArticle()`：纯文本 > 400 字，且至少是摘要的 1.5 倍——很多站点的 `content:encoded` 其实塞的是摘要，光看长度会被骗。判定为摘要时，阅读页右上角可以手动抓原文。

### 正文抓取（`lib/data/readability.dart` + `lib/data/defuddle.dart`）

参考 [Defuddle](https://github.com/kepano/defuddle) 重做的流水线（原来是 readability.js 思路）：

1. **选主容器**：按 `.post-content` / `.article-content` / `.markdown-body` / `article` / `main`… 的优先级给候选容器打优先级分，再结合字数、段落数、标点密度、图片密度、链接密度打分
2. **隐藏元素**：删掉 inline `display:none` / `visibility:hidden` / `opacity:0`、`hidden`、`aria-hidden`、Tailwind `hidden` 等（含 math / `<details>` / 正文大半容器的保护）
3. **去噪**：精确选择器（nav/footer/sidebar/share/related/comments…）+ class/id 模糊词表（带着代码块、表格、公式、脚注、`<details>`、内容容器保护，避免误删正文）
4. **打分清理**：对主容器里残留的块按链接密度、导航词、卡片网格、作者 bio 等打分，删掉非正文块
5. **内容模式**：清掉阅读时长、版权声明、分享计数、文末「相关阅读 / Related」等模板化内容
6. **标准化**：标题去重与 H1→H2、去标题锚点；代码块去复制按钮/行号并保留语言；图片懒加载/`srcset` 取最大/<picture>/noscript；布局表格展开；属性白名单清理、相对链接转绝对
7. **重试兜底**：提取结果太少时逐级放宽模糊选择器 / 隐藏元素 / 打分清理，避免把短文章删空
8. **元数据**：meta 标签 + JSON-LD schema.org（标题、作者、摘要、发布时间、站点、语言）

HTML → Markdown 转换在 `lib/data/markdown.dart`（Defuddle/Turndown 规则）：标题、列表/嵌套列表/任务列表、表格、代码围栏（带语言）、图片、figure 图注、引用、`<details>`、公式；阅读页「更多 → 复制 Markdown」可直接复制当前正文。

最后把正文切成**块**（段落 / 标题 / 引用 / 代码 / 列表 / 图片 / 表格 / 分割线）。分块是关键设计：

- 翻译以块为单位，能精确定位到第几段
- 双语模式逐段对照渲染
- 代码块和图片不参与翻译
- 译文按 (文章, 块序号, 语言) 缓存，重开不重复请求

抓取失败时有兜底链：feed 自带的 `content:encoded` → 摘要 → 提示用浏览器打开。正文抓到后缓存在 SQLite 里，之后离线可读。

### 翻译（`lib/services/translation.dart`）

引擎抽象层 + 三个实现要点：

- **Google**（默认，免 key）：`translate_a/single` 免费端点，单次请求可带多个段落（`\n\n` 分隔）；返回后如果切分数量对不上，自动退化成逐段请求。命中 429 会重试
- **LLM**（OpenAI 兼容）：DeepSeek / 通义 / 本地 Ollama 都行，质量明显更好，提示词要求保留段落分隔与行内标记
- 已经是目标语言的段落直接跳过（中译中不做无意义往返）
- 每题 3 并发，逐块回填，边翻边显示进度
- 标题单独存 `block_idx = -1` 的槽位，一起翻

## 列表性能

文章列表是**分页懒加载 + 虚拟滚动**：

- 每次只查 60 条（`ArticlesNotifier.pageSize`），滚动到距底部 800px 时预取下一页
- `ListView.separated` 只构建可见范围（`cacheExtent: 600`），250 篇和 25000 篇一样流畅
- 末尾有哨兵组件，被构建出来就说明滚到底了，顺手补一页
- 表头显示「已加载 / 总数」，一眼看出有没有加载完
- 分页与筛选、搜索共用同一套 where 条件（`Db._filters`），count 与 select 口径一致

## 单实例

桌面端是**单实例**的：再次启动不会开第二个进程，而是把已有窗口抬起来（收在托盘里也会唤回）。

实现：

- Linux：`linux/runner/my_application.cc` 里把 `G_APPLICATION_NON_UNIQUE` 换成默认 flags，
  让 `GApplication` 注册 `com.aerian.rss_reader`；`activate` 回调里窗口已存在就 `gtk_window_present`。
- Windows：`windows/runner/main.cpp` 里用命名互斥量 `com.aerian.rss_reader` 判重，
  已有实例就 `ShowWindow` + `SetForegroundWindow` 把窗口叫出来。
- Android：`android:launchMode=\"singleTop\"`。

## 托盘（桌面端）

`window_manager` 接了关闭拦截：点窗口关闭按钮收进托盘而不是退出，托盘图标（`assets/icon/tray_icon.png`）左键点回来，右键菜单有「打开墨读RSS / 刷新全部订阅 / 退出」。可以在设置里关掉这个行为。

> 依赖 `libayatana-appindicator`（Arch 上 `pacman -S libayatana-appindicator`）。

### 开机自启动 / 启动时最小化（Linux / Windows 桌面）

设置 → 通用 里有两个开关：

- **开机自动启动**：
  - Linux：写 XDG 自启动项 `~/.config/autostart/com.aerian.rss_reader.desktop`
    （按 `$XDG_CONFIG_HOME` 走），登录桌面时自动拉起。
  - Windows：写当前用户注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`
    下的 `MoDu` 值，登录时自动拉起。
- **启动时最小化到托盘**：启动命令里多带一个 `--minimized`。Linux runner
  （`linux/runner/my_application.cc`）和 Windows runner（`windows/runner/flutter_window.cpp`）
  认出这个参数后首帧不显示窗口，开机登录时一次都不会闪；手动打开不带参数，照常显示窗口。
  托盘图标照样出来，点它 / 托盘菜单「打开墨读RSS」把窗口叫回来。

Linux 上 `--minimized` 启动时会先查一下 `org.kde.StatusNotifierWatcher` 有没有宿主在听：
没有托盘的环境（比如纯 Wayland 没装 AppIndicator 扩展）就照常把窗口显示出来；Windows 上如果
建托盘失败也会把窗口显示出来，不会把窗口藏死。

Windows 平台说明：

- 内嵌网页（内嵌阅读、网页翻译）走 `webview_all` 的 Windows 实现（WebView2）。
- 桌面通知走 `flutter_local_notifications_windows`，首次弹出前会写
  `HKCU\Software\Classes\AppUserModelId\MoDu.Rss.Reader` 等注册表项来注册应用身份。
- 数据库在 `%APPDATA%\aerian\墨读RSS\rss_reader.db`（`path_provider` 的
  `getApplicationSupportDirectory`，目录名取自 exe 的 CompanyName / ProductName 版本信息）。

## 订阅的导入导出

不再内置「推荐订阅」（之前那几个是我手写的，质量参差不齐）。取而代之：

- **从 OPML 导入**：订阅管理页右上角菜单 / 添加订阅弹窗左下角 / 空列表页
- 保留文件夹结构，嵌套文件夹拼成 `父 / 子`
- 已存在的订阅跳过，不覆盖你改过的名字
- 同一个源在 OPML 里出现多次只留一条
- 导入只写库不联网，随后在后台统一更新，进度在侧栏转圈上
- **导出 OPML**：备份或搬到别的阅读器，文件夹结构原样保留

## 局域网同步

换设备 / 多端共用时，把订阅清单在局域网里传一下，不用走文件：

- **进「局域网同步」页就自动起服务**：随机端口 + 6 位口令，二维码/地址直接显示，旁边「停止」可以手动关、
  「重新开启同步服务」再拉起来；离开页面即停。
- 另一端扫码（Android / macOS 支持）或粘地址连上，**自动弹出挑选页**：
  - 发起方先拉对方的清单，同时把自己的清单 POST 到对方的 `/offer/<口令>`；
  - 挑选页只挑「收下哪些」（标「新 / 对方更新 / 已订阅」），没有「推给对方」这种选项；
  - 默认只勾会真正带来变化的，支持搜索、逐条勾、全选 / 全不选 / 只选变化；
  - 设备行上「订阅」和「内容」分开：订阅是一页，正文 / 收藏是另一页；
  - **正文**逐源选；**已读**总是合并；**收藏**是内容页里单独的开关；
  - 两边一样时页面照常出现，直说「本机都有了」。
- **两边都有一份「已连接设备 · N」**（本机主动连过的、别人连上来的都在里面，同一台按地址去重）：
  IP、几个订阅、什么时候连的。点设备才进挑选页；`×` 关掉这台、或「全部关闭」。
- **关闭是双向的**：关掉时会给对方发 `/disconnect/<口令>`，对方那边也会把这条去掉
  （对方的分享地址在递清单时用 `x-modu-share` 头带过来）。停掉服务时本机列表一起清空。
- 冲突按 `feeds.updated_at` 做 last-write-wins——标题、文件夹跟「改得更晚」的那台走。
- 可同步：订阅、文件夹、文章正文、已读状态、收藏。已读 / 收藏只取并集
  （任一端有过就算，不会把已读改回未读）；正文只在本地为空时补齐，不覆盖本机已有的。
- 每个订阅最多带最近 500 篇；**译文、代理和翻译设置不同步**；**删除也不会同步**
  （没有墓碑，分不清「对方删了」和「对方还没有」）。
- 新版本之间走 JSON 载荷；对方是老版本时自动降级成 OPML（只有订阅）。
- 明文 HTTP + 口令，只在可信局域网里用。

## 后台更新（移动端）

桌面端靠应用内的定时器（收进托盘也继续跑）。Android 上光靠进程内定时器不够——锁屏、
切后台久了系统会冻结/杀掉进程，所以交给 WorkManager：

- `lib/services/background_refresh.dart` 注册 15 分钟一次的周期任务（系统下限），
  醒来后按每个订阅自己的间隔挑出到期的才拉，拉取逻辑和手动刷新共用 `FeedService`
- 后台跑在另一个 Dart 隔离里：数据库路径由主隔离通过 `inputData` 传进去，
  不依赖 path_provider；代理、UA、开关都从库里现读
- 发现新文章发系统通知（受「订阅更新时通知」开关控制）
- 应用被杀、手机重启都不影响系统继续调度；但国产 ROM 的省电策略会额外冻结后台，
  设置页有「去放行」按钮把墨读RSS加进电池优化白名单
- 15 分钟只是「检查一次」的机会，实际何时跑由系统按电量/网络/使用习惯决定，不是精确闹钟

## 数据

SQLite（`sqlite3` + `sqlite3_flutter_libs`），位置：

- Linux：`~/.local/share/com.aerian.rss_reader/rss_reader.db`
- Windows：`%APPDATA%\aerian\墨读RSS\rss_reader.db`
- Android：应用私有目录

表：`feeds` / `articles` / `translations` / `settings`，外加 FTS5 全文索引（虚拟表建失败会退化成 LIKE，不阻断启动）。

## 目录

```
lib/
  data/      models / db / feed_parser / readability / defuddle / markdown / extractor / feed_service
  services/  translation（引擎+缓存+并发） / net（代理感知的 HTTP client） / rsshub（实例与路由） / background_refresh（Android 后台更新）
  state/     riverpod providers
  ui/        home_page（响应式三栏）/ sidebar / article_list / reader_view / settings
linux/       Linux 桌面 runner（GTK）
windows/     Windows 桌面 runner（Win32 + WebView2）
android/     Android 工程
test/
  core_test.dart   解析与正文提取的离线单测
  defuddle_test.dart  Defuddle 风格提取与 HTML→Markdown 单测
  smoke_test.dart  真网络冒烟（拉 feed、抓正文、走一次翻译）
```

## 还没做的

- OPML 导入导出
- 文件夹归类（表里留了 `folder` 字段，UI 还没做编辑入口）
- 阅读位置记忆、字号调节
- Android 离线翻译（ML Kit）；翻译引擎接口已经留好，加一个实现即可
