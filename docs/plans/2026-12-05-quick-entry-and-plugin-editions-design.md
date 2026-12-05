# 快捷入口、插件与双版本：设计稿

> 状态：用户 2026-12-05 拍板——先「开门」、两版保持同一个 bundle ID、规则做成机器卡点。
> 本文是实施依据。第二步（插件）、第三步（插件商店）只到概要，落地前再细化。

## 1. 目标与已定决策

目标：让更多人用上 Quite Note——先把「进来」的路打开，再让别人能扩展它。

1. 只做 Mac。
2. 两个版本都要：**App Store 版（商店版）** 和 **官网版**，同一套代码、同一个 bundle ID（`com.quitenote.app`）。
   - 两版不能共存：装了官网版会覆盖商店版。
   - 两版的数据本来就分开放（商店版在沙盒容器里），换版看到的是空库，靠导入导出搬。
   - 设置页要显示当前是哪个版本。
3. 先做「开门」，商店版也能用。
4. App 保持免费。
5. 插件后续做：开源接入；JS/TS 或其它语言；需要时才下载 Bun 等运行时；内存极低、按需启用。
6. 写进文档还会被忘的规矩，一律做成机器卡点（校验脚本 / CI），并且先用坏样本证明它会红。

对外称呼用「App Store 版 / 官网版」。许可证是源码公开、禁转售（Apache-2.0 + Commons Clause），对外不叫「开源版」。

## 2. 现状（2026-12-05 代码实锤）

- 对外入口为零：没有 URL scheme、系统「服务」菜单、快捷指令动作、AppleScript。已有的都是内部入口（菜单栏图标、浮球、全局热键、⌥空格启动器、⇧⌘V 剪贴板面板、蓝牙按钮）。
- 两版差异 = 一个编译开关：`./build-app.sh --app-store` 加 `-D APP_STORE`。全仓 39 处 `#if APP_STORE`，分布在 11 个文件（启动器 / 在线更新 / 全局 ⌘V 监听）。
- CI 平时只编译官网版，商店版只在手动提审时编译（`app-store-upload.yml`）。上次商店版编不过，从 11-19 一直坏到 12-01 才发现。
- 反馈表单已能区分来源（dmg / appstore / dev）。
- `Info.plist` 由 `build-app.sh` 里的 heredoc 生成，两种构建共用同一份模板。
- 运行时实测（负载 82 时量的）：系统 JavaScriptCore 跑空脚本峰值 7.5 MB；Bun 1.3.11 空脚本 / 空闲 3 秒峰值 20.7 MB；Bun 发行包 39.8 MB（arm64）/ 43.5 MB（x64）。
- Apple 审核指南 2.4.5(iv)：商店版 App 不得下载或安装额外代码来增加功能（原文见 developer.apple.com/app-store/review/guidelines/）。

## 3. 路线

0. **护栏**：和第一步同一起落（第 5 节）。
1. **开门**：统一收件口 + URL scheme + 快捷指令 + 服务菜单 + 设置页「快捷入口」。
2. **插件 = 一次性脚本**（第 6 节）。
3. **插件商店 + 按需 Bun**（第 7 节）。

## 4. 第一步：开门

三个原生入口共用一个收件口。它们只是插头不同，后面是同一个插座；以后插件的「存成记录」也复用它。

### 4.1 统一收件口 `QuickEntryService`

- 位置：`Sources/QuiteNote/QuickEntry/`。
- 职责：接收外部内容 → 走现有的保存流程（`RecordStore.addRecord`，含按 hash 去重）→ 来源标记为「快捷入口：URL scheme / 快捷指令 / 服务菜单」→ 轻提示。
- 输入是纯值类型 `QuickEntryCommand`，解析逻辑是纯函数，可单测。
- 两个版本共用；不碰磁盘路径之外的任何东西；文本长度设上限（比如 100k 字符，超出截断并提示）。
- 不做删除、覆盖、导出类动作：外部入口只能「往里加」，把滥用面压到最小。

### 4.2 URL scheme `quitenote://`

| 路由 | 动作 |
|---|---|
| `save?text=…&title=…&url=…` | 存入闪记（纯链接存成链接类型） |
| `screenshot` | 开始截图（走 `ScreenshotService.shared.startScreenshot()`） |
| `search?q=…` | 打开主面板并搜索 |
| `show` | 显示主面板 |
| `history` | 打开剪贴板历史面板 |

- 支持 `x-success` / `x-cancel` 回跳：存完后打开调用方给的地址，快捷指令能回到原来的 App。回跳地址只允许 `http(s)` 和自定义 scheme，不做别的处理。
- **`x-error`（2026-12-06 加）**：解析失败或记录没能保存时，调用方给的 `x-error` 地址会收到 `errorCode=<错误码>&errorMessage=<一句话>`（百分号编码；原查询串和 fragment 保留；调用方自己写的同名参数以我们的为准）。
  调用方不用再靠超时才知道失败。失败时只回 `x-error`，绝不回 `x-success` / `x-cancel`；回跳地址自己不合法（`invalid_callback`）或地址不是 `quitenote://` 时什么都不打开。
  错误码（对外契约，定义在 `QuickEntryError.code`）：

  | errorCode | 何时发 |
  |---|---|
  | `missing_route` | 只有 `quitenote://`，没有路由 |
  | `unknown_route` | 路由不在清单里 |
  | `missing_text` | `save` 没给 `text` / `url` |
  | `invalid_parameter` | `url` 不是 http(s) 链接 |
  | `missing_query` | `search` 没带 `q` |
  | `save_failed` | 解析通过但 `addRecord` 没落库 |
  | `wrong_scheme` / `malformed_url` / `invalid_callback` | 不会发给 `x-error` |

  被设置开关拒绝的写入仍然只回 `x-cancel`；成功只回 `x-success`。
- 注册：`build-app.sh` 的 `Info.plist` 模板里加 `CFBundleURLTypes`（两种构建都带）。App 里用 `.onOpenURL` 接进来，交给 `QuickEntryCommand` 解析。
- 安全：任何 App、网页都能触发这个 scheme（浏览器会先问用户要不要打开）。只做「往里加」、文本有上限、同一内容按 hash 去重，所以最坏情况是被塞进一条垃圾记录。设置里给一个开关「允许其它 App 通过 URL scheme 写入」，默认开。

### 4.3 快捷指令动作（App Intents）

- 动作：存入闪记（文本 / 图片 / 文件参数）、搜索闪记、开始截图。`AppShortcutsProvider` 提供默认短语。
- 最低系统 macOS 13，App Intents 可用。
- **先做可行性验证**：这个 App 是 SwiftPM 编译、脚本打包，不是 Xcode 工程。快捷指令能不能发现动作，取决于包里有没有 App Intents 元数据（`Contents/Resources/Metadata.appintents`）。验证办法：构建后手动跑 `xcrun appintentsmetadataprocessor` 生成元数据并放进包里，在测试机上用「快捷指令」App 搜到 Quite Note 的动作。
- 验证不过就退一步：快捷指令里用「打开 URL」调 `quitenote://save`，功能一样，只是动作列表里不出现 Quite Note 自己的名字。
- 元数据生成步骤落在 `build-app.sh` 里（两种构建都带），和 `tools/validate_bundle_info_plist.py` 一起被产物校验覆盖。

- **实施记录（2026-12-05，第二批）**：动作落在 `Sources/QuiteNote/QuickEntry/Intents/`——`SaveToQuiteNote`（内容 / 可选标题 / 可选链接）、`SearchQuiteNote`、`StartQuiteNoteScreenshot`，
  `QuiteNoteAppShortcuts`（`@AppShortcutsBuilder`，中英各一条短语）。和原设计的出入：**没做图片 / 文件参数**，只收文字和链接（走的是 URL scheme 同一份解析，上限 / 去重 / `url` 只收 http(s) 都一致）。
  动作的 `perform()` 经 `QuickEntryRelay` 交给和 URL scheme **同一个** `QuickEntryService`（App 没启动完就等，最多 10 秒），来源标记「快捷入口：快捷指令」，受「允许其它 App 通过 URL scheme 写入」开关管。
  元数据由新脚本 `tools/build_app_intents_metadata.sh` 生成（`swift build` 之后、`codesign` 之前；两种构建都带）：
  **通用架构只跑一次**——产物是 UTF-8 JSON 文本不是 Mach-O（`lipo` 合不了），x86_64 / arm64 的 `*.swiftconstvalues` 逐字节相同，同一份输入连跑四次
  `extract.actionsdata` 的 sha1 变了三次（只是 `resolvableInputTypes` 两项顺序互换，和架构无关）。产物校验新增：`Metadata.appintents/extract.actionsdata` 在、`actions` 含三个动作、`autoShortcuts` 三条短语。
  测试机实测（xyz-mac，macOS 13.7.8，Developer ID 签名的 Dev 通用包）：`lsregister -f` 之后 linkd 日志出现 `App Intents enabled bundle(s) installed → Found static metadata file → Registering … in the metadata store`
  （同一个包重复登记 3/3 都再触发）；「快捷指令」App 里搜 Quite Note 出现「存入闪记 / 开始截图 / 搜索闪记」三个动作（截图 r6 / r7）。
  **评审后补的（2026-12-05）**：动作的标题 / 参数标题 / 描述 / `shortTitle` 改成 `LocalizedStringResource` 的键字面量，译文在 en 和 zh-Hans 两份 `Localizable.strings`
  （此前写死中文，英文系统下「快捷指令」里显示中文）；产物校验加了「元数据里的每个标题键在两份表里都有」。
  记录没存上时不再报成功（`QuickEntryError.saveFailed`：不回 `x-success`、不亮面板、给一句提示；动作抛错）。
  `perform()` 有单测了：三个动作各调一次（经 `QuickEntryRelay` 到假收件口），加上入参不合法 / 被开关拒 / 没存上 / 没装 handler 四条抛错路径；
  另有两条回归钉子——`MainApp.applicationDidFinishLaunching` 里装了 relay（读源码断言）、`QuiteNoteAppShortcuts.appShortcuts` 正好是这三个动作。
  商店版风味覆盖了元数据：CI 的「App Store flavor」job 末尾从它自己的 Debug 中间产物生成元数据并走同一份产物校验（`tools/ci_app_store_flavor.sh`）。
  `build-app.sh` 里元数据内容变了（或包的现有签名验不过）就重签，不再出现「资源换了、签名没换」。
  **没验证的**：动作在「快捷指令」App 里真跑一遍（搭快捷指令）还没做，单测覆盖的是 `perform()` 本身；默认短语在测试机上登记不上
  （linkd：`Could not determine Siri language`，机器没设 Siri 语言）；macOS 14+ 没测。
  冒烟用例 `shortcuts-actions`（套件 1.9.0）只断言 linkd 日志这两行；探针拷贝在 `try` 里，`ditto` 非零即报错并清理。

### 4.4 系统「服务」菜单

- 任何 App 里选中内容 → 右键 → 服务 → 「存入 Quite Note」。
- 实现：`Info.plist` 的 `NSServices`（`NSMessage`、`NSPortName`、发送类型：纯文本 / 富文本 / 图片）+ `NSApp.servicesProvider` + 一个接收方法，转交 `QuickEntryService`。
- 新装或改名后系统的服务列表要刷新一次（`/System/Library/CoreServices/pbs -flush_pbs`，或注销重登）。设置页「快捷入口」里给出说明。
- 文件路径类型在商店版的沙盒里拿不到，只收文本 / 富文本 / 图片；两版一致。

- **实施记录（2026-12-05，第二批）——没并进来，拆到下一个 PR**：代码（Info.plist 的 `NSServices`、`AppDelegate.saveSelectionToQuiteNote:userData:error:`、设置页说明）已经写完，
  系统也认这份声明（测试机上 `pbs -read_bundle` 列出「存入 Quite Note」；`pbs -update` 之后在 `pbs -dump` 里也有），但**真路径没走通**：用真鼠标在「文本编辑」里选中文字，
  右键菜单和应用菜单的「服务」子菜单里都只有系统自带的服务，没有「存入 Quite Note」；给 `pbs.plist` 的 `NSServicesStatus` 加 enabled 项、`lsregister -f` 之后新起「文本编辑」仍然没有。
  Chrome（非沙盒）的应用菜单里也没看到，但那次 Chrome 进程是旧的、选区状态不确定，不算实锤。当时最像的解释是「文本编辑」「便笺」是沙盒 App，沙盒 App 的服务菜单不列非沙盒 App 提供的服务——**这是推断，没证实**。
  按发版门槛（当天在测试机上真实验证过才合并）留到下一个 PR：先在 `/Applications` 装正式签名的包、注销重登后再测，并分别测沙盒 / 非沙盒宿主和商店版（沙盒提供方）。
  顺带量到的两件事：刚解出来的新包 `pbs -flush` 之后 67 秒都不在 `pbs -dump` 里，`pbs -update` 之后才有（设置页的刷新说明里要写 `-update`）；`pbs -dump` 按 bundle id 去重，机器上有同 id 的旧 Dev 包时列出来的可能是别的副本。
  原型的代码留在分支 `wip/quick-entry-services`（基于本批）。

### 4.5 设置页「快捷入口」

- 新增一个 Tab（放在「反馈」之前，图标用 Lucide）：
  - 当前版本：App Store 版 / 官网版（官网版再标 是否开发变体）。
  - 所有入口的清单，每条带一句说明。
  - 可复制的 URL 例子。
  - 「允许其它 App 通过 URL scheme 写入」开关。
  - 服务菜单的刷新说明。

### 4.6 验证

- 单测：`QuickEntryCommand` 的解析（每条路由、缺参、非法输入、超长文本）、回跳地址过滤、收件口到 `addRecord` 的参数映射。
- 冒烟：`open "quitenote://save?text=QNUI_SMOKE_URL_SCHEME"` 之后，主面板里出现这条记录（三层：AX 文本、窗口在屏、截图）。
- 服务菜单、快捷指令动作：在测试机上各实跑一次，截图逐张看。
- 两种构建都能编译、单测都过（CI）。
- 每个卡点先用坏样本证明会红（第 5 节）。

### 4.7 第一步不做的事

- Windows / Linux。
- AppleScript 脚本字典：`osascript` 里 `open location "quitenote://…"` 就够用。
- 自建插件商店服务器。
- 常驻的插件进程。
- 商店版里任何绕过 Apple 规则的做法。
- 一次性重构现有 39 处 `#if APP_STORE`：改到哪迁到哪。

## 5. 护栏：规则 → 机器卡点

校验脚本放 `tools/`，和现有的 `validate_ci_signing.py`、`validate_swiftpm_prewarm.py` 一个路数；在 `.github/workflows/test.yml` 里每次 PR 都跑。仓库目前没有 SwiftLint / swift-format 配置，这一步不引入格式类 lint（现有代码风格不统一，全量上会制造大量无关改动），只做规则卡点。

| # | 规则 | 卡点 | 怎么证明会红 |
|---|---|---|---|
| 1 | `#if APP_STORE` 只许出现在白名单文件里（能力表 + 现有 11 个） | `tools/validate_edition_guards.py` 扫 `Sources/`，白名单外的每一处都报文件和行号 | 临时在别的文件加一处 → 脚本失败 |
| 2 | 两版的差异只在能力表里声明 | `EditionCapabilities` 两套预设的单测，断言整张能力矩阵 | 改一个预设的值 → 测试失败 |
| 3 | 商店版每个 PR 都要能编译、单测要过 | `test.yml` 加第二个 job「App Store flavor」，只编译和跑单测，不上传 | 临时写一段只在商店版编不过的代码 → job 红 |
| 4 | 两版共有的入口声明不能被构建模式吃掉 | `tools/validate_bundle_info_plist.py` 对两种构建产物的 `Info.plist` 断言必需键（URL scheme、服务菜单、`LSUIElement`…） | 把 `CFBundleURLTypes` 挪进条件分支 → 校验失败 |
| 5 | URL 契约不许悄悄变 | 解析纯函数的单测 + 冒烟真发 `open` | 开发期把收件口改成空实现跑一次冒烟，确认会红（不留在仓库里） |
| 6 | 插件代码不进商店包（第二步起） | 校验脚本对商店版产物查符号；插件目录整目录只在官网版编译 | 临时把插件文件接进商店版 → 脚本失败 |
| 7 | 插件 manifest、商店索引的字段必须齐全（第二、三步起） | JSON Schema 校验 + `tools/validate_plugin_index.py` 在改索引的 PR 上跑 | 缺字段的条目 → 校验失败 |
| 8 | 版本号纪律（待办） | 定时工作流比对最新 tag 和 App Store Connect 的版本状态，商店版落后超过 14 天且不在审核中就告警 | 用历史数据回放一次 |

### 能力表 `AppEdition.swift`

- 位置：`Sources/QuiteNote/App/AppEdition.swift`，全仓唯一新增 `#if APP_STORE` 的地方。
- 内容：`enum AppEdition { case appStore, direct }`，`static let current`；`struct EditionCapabilities`（是否支持外部插件、是否能下载运行时、更新方式、对外显示名），带 `direct` / `appStore` 两套预设，`current` 按 `#if` 选一套。
- 新代码一律问 `AppEdition.current.capabilities`，不再写 `#if APP_STORE`。

## 6. 第二步：插件 = 一次性脚本（概要）

- 插件 = 一个文件夹：`manifest.json` + 入口文件（`main.js` / `main.py` / `main.sh`…）。
- 运行时：`javascript` 用系统自带的 JavaScriptCore（零下载）；`python3` / `shell` 用系统自带的；声明 `bun` 才触发下载（第三步）。
- 进程模型：**不常驻**。每次调用才起一个独立进程，把输入用 JSON 喂给 stdin，插件把结果 JSON 打到 stdout 后退出；设超时，超时直接杀。不用插件时额外内存是 0。
- 结果约定：输出里带「要 App 做什么」——复制到剪贴板 / 存成记录（复用 `QuickEntryService`）/ 打开链接 / 显示提示。
- 入口：记录卡片的操作菜单、启动器关键词、截图工具栏、浮球拖放。
- 权限：manifest 声明（联网 / 读记录 / 写剪贴板 / 执行命令），安装前展示，每个插件手动启用。
- 只在官网版提供；商店版不出现入口（能力表说了算）。

## 7. 第三步：插件商店 + 按需 Bun（概要）

- 商店 = 仓库里一个索引文件（JSON）。作者提 PR 登记，人工审核；App 的「插件」页列出索引，一键安装 / 更新 / 启停。不自建服务器。
- manifest 声明 `runtime: bun` 的插件，第一次启用时才下载 Bun：校验发行包哈希，放在 App 自己的目录里。
- 索引条目必须带：仓库地址、版本、权限清单、入口文件哈希。`tools/validate_plugin_index.py` 在改索引的 PR 上跑。
- 许可证说明：插件是独立作品，不受 Commons Clause「禁售」影响——写进插件文档（属于推断，建议找律师确认一句）。

## 8. 双版本矩阵

| 能力 | App Store 版 | 官网版 |
|---|---|---|
| 保存、搜索、截图、便签 | 有 | 有 |
| URL scheme、快捷指令、服务菜单 | 有 | 有 |
| 插件（JS、脚本） | 没有 | 有 |
| 下载 Bun、npm 插件 | 没有 | 有 |
| 更新方式 | App Store | Sparkle |
| 签名 | 商店证书 | Developer ID + 公证 |

## 9. 风险与未决

- **App Intents 元数据**：可行性验证先行，不过就退到「打开 URL」方案。
- **两版不能共存**：换版看到空库是最大的困惑来源，设置页要讲清楚怎么搬数据。
- **服务菜单的发现依赖系统刷新**：首次可能要注销重登才出现。
- **URL scheme 可被任意 App / 网页触发**：靠「只能往里加 + 长度上限 + 去重 + 开关」压风险。
- **每个功能都要多想一遍商店版**：工作量估计比单版本多一到两成（推断，没实测）。
