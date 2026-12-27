# Quite Note UI 自动化知识库

这份文档是 Quite Note UI 回归和 Computer Use 操作的总入口。执行任何 UI 自动化前，先读本文，再查 [错题本](ui-test-error-notebook.md)。

> 仓库本地的 `AGENTS.md` 包含开发者账号、签名与发布信息，已被 `.gitignore` 忽略，不得提交。
> 如果 Agent 需要入口规则，以本文档为准；本地可继续在 `AGENTS.md` 顶部引用本文档。

> 版本复查入口：[UI 回归 Run 索引](ui-test-run-index.md)。Tag / Commit 的绿色 run、报告 artifact 和截图入口统一记录在那里。

## 快速命令

```bash
# 解析版本、选择套件、生成报告骨架，不启动应用
./tools/ui-smoke/run_ui_smoke.sh --dry-run

# 发布/Tag 全量回归（默认基线 v1.3.0）
./tools/ui-smoke/run_ui_smoke.sh --mode release --baseline v1.3.0

# 当前 WIP 显式纳入测试
./tools/ui-smoke/run_ui_smoke.sh --allow-dirty --mode full

# 按变更增量回归
./tools/ui-smoke/run_ui_smoke.sh --mode incremental --incremental-since v1.3.0

# CI 产物 + 专用测试机（本机不启动 UI）
./tools/ui-smoke/run_ui_smoke.sh --local-artifact <CI_BUILD.zip> --mode full

# CI Dev 产物：GitHub Actions artifact（或等价 CI 产物）
# 产物：QuiteNoteDev-<shortsha>.zip 和 .sha256

# 首次授权：在专用测试机上登录用户，打开「系统设置 → 隐私与安全性」，
# 为 runner shell / 终端授予辅助功能和屏幕录制权限后重启 runner。
```

报告位于 `tools/ui-smoke/runs/<run-id>/`。核心文件：

- `manifest.json`：版本、Tag、Commit、diff SHA、App 版本、系统与显示器绑定。
- `report.md` / `report.json`：人读和机器读结果。**每个用例跑完都会重写**：计划用例数没跑满之前抬头是 `IN PROGRESS`（已跑 N / 计划 M），不是结论——在测试机上直接读 runner 工作目录时别把中间快照当结果（2026-12-06 一份 9 / 11 的快照被当成过结论）。
- `timeline.jsonl`：套件执行时间线。
- `screenshots/`：关键证据和失败现场。
- `recordings/frames/` + `recordings/frames.json`：按测试步骤保存的时间线截图；优先保存 Dev App 自身前台窗口的真实渲染图。它们不代表整屏、系统弹窗或两张截图之间的交互；缺失时验收失败。
- `recordings/ui-timeline.webp`：按 `frames.json` 顺序合成的动态 WebP，方便一次查看全部截图检查点；原始 PNG 仍保留，CI 校验动图每帧可解码且帧数一致。它不是连续录屏。
- `recordings/ui-recording.mov`：系统授权可用时另存的连续录屏，不是上述截图证据链的前置条件。
- `knowledge-candidate.md`：非 PASS 时自动生成的错题本候选。

目录 `tools/ui-smoke/runs/` 和 `.ui-smoke-worktrees/` 已忽略 Git；不要把运行证据提交进仓库。

## 空闲检查提示「访达」

确认是专用测试机且设备负责人已允许操作。在 GitHub Actions 的 UI Smoke 页面选择 **Run workflow**，可单独运行两种预检。日常推送、PR 和默认的 `full` 仍走完整冒烟。

- `inspect` 仅读取键鼠是否空闲、阻塞窗口数及访达窗口类型计数。不读取窗口标题，不截图，不申请权限。
- `minimize` 只在键鼠已空闲 120 秒、访达位于前台、只有一个阻塞窗口、没有模态提示，且辅助功能和系统窗口列表的进程与位置尺寸一致时，最小化该普通窗口。不会发送键盘输入、关闭应用或确认提示。若窗口未清空，停止并核对设备状态。

两种预检都不启动 Dev 包，不上传或清理证据。预检结束后仍需回到目标 PR 的 UI Smoke，选 **Re-run failed jobs**，让原空闲检查和真机用例完整运行。

## 标准工作流

1. **触发**
   - push / PR：GitHub Actions 自动在云端构建 Dev ZIP，再调度到专用测试机执行 UI。
   - 打 `v*.*.*` Tag：自动执行发布构建；发布前手动或后续 CI 触发 `--mode release` 全量回归。
2. **构建**
   - GitHub 云端 `Build Dev UI Artifact` 产出签名 universal `QuiteNoteDev-<sha>.zip` 与 SHA-256。
   - 用户日常 Mac 与专用测试机都不承担构建，不污染任何本机 WIP。
3. **执行**
   - `Local UI Smoke on Dedicated Mac` 运行在 `xyz-mac` self-hosted runner。
   - runner 从 GitHub artifact 下载当前 Commit 的 Dev ZIP，校验 SHA-256。
   - runner 用 `--local-artifact` 解包安装到自己的隔离测试目录，使用一次性 `QN_TEST_STORAGE_ROOT` 启动 Dev App。
4. **归档**
   - 专用测试机生成 `report.json / report.md / timeline.jsonl / screenshots/ / recordings/`。
   - GitHub 把这些文件作为当前 Commit 的 artifact 保留 30 天。
5. **复查**
   - 先看 `report.md` 的 PASS/FAIL/BLOCKED；抬头还是 `IN PROGRESS` 说明没跑完，等 job 结束再读。
   - 有问题时按 `manifest.json` 锁定版本，再看 `report.json` 的失败 reason、`screenshots/`，以及 `recordings/ui-timeline.webp` 和原始 `recordings/frames.json` / PNG 证据。
   - 非 PASS 的 `knowledge-candidate.md` 需要整理进错题本。
   - 按 Tag / Commit 归档和查看时，以 [UI 回归 Run 索引](ui-test-run-index.md) 为入口。

> xyz-mac 的 Screen Recording TCC 需要绑定桌面上的 ad-hoc `QuitenoteRunnerPython.app`
> 执行链；系统自带 Apple Python 无法稳定继承该授权。CI 通过
> `--ui-python "$HOME/Desktop/QuitenoteRunnerPython.app/Contents/MacOS/Python"` 固定执行身份。
> Runner 只写入请求并等待响应；`gui_smoke_launcher.py` 由授权 GUI app 负责启动 Dev App、
> 执行 AX driver 和 `screencapture`，避免 GitHub Runner audit session 拿不到 TCC 授权。
> 常驻版通过 `tools/ui-smoke/install-quitenote-gui-launcher.sh` 安装为
> `com.quitenote.ui-smoke-launcher` LaunchAgent；它监听
> `/tmp/quitenote-ui-smoke-launcher/requests/`，并把结果原子写入 `responses/`。

## 回归策略

- 新 Tag、发布候选、`--mode release`：全量回归。
- 普通 Commit：按 `git diff --name-only` 选择增量套件。
- 无法映射的路径、构建配置变化或无最近绿色 run：自动升级全量。
- 当前工作区默认拒绝执行；只有显式 `--allow-dirty` 才测试 WIP，并把 diff 哈希写入 manifest。

路径映射只有一份：`tools/ui-smoke/operations.json` 的 `suite_info.<用例>.area`（`run_ui_smoke.sh --incremental-since` 和画廊页的「本轮重点」都读它，
改映射只改这一处；launch / cleanup 永远跑，`Package.swift`、`build-app.sh` 改了全量）：

| 变更路径（area） | 套件 |
|---|---|
| `Sources/QuiteNote/Clipboard/`、SharedStorage、CoreService | clipboard |
| `Sources/QuiteNote/Records/`、Search、FloatingPanel | flash-notes |
| AppLauncher | launcher |
| `Sources/QuiteNote/UI/SettingsTabs/`、`SettingsOverlayView.swift`、Preferences | settings |
| `Sources/QuiteNote/UI/ScreenshotV2/` | screenshot-toolbar、screenshot-text（1.11.0 起） |
| `Sources/QuiteNote/App/` | launch |

**测试机有人在用就不跑**（`tools/ui-smoke/check_host_idle.py`，写在 `run_ui_smoke.sh` 开头，CI 和手工都拦）：最近 120 秒有键鼠输入、
或屏幕上有不属于冒烟基础设施的窗口（层 0、≥ 80x40、不透明；系统弹窗 UserNotificationCenter / CoreServicesUIAgent 和通知中心的横幅 / 提醒不分层、不能白名单）就退出 3（BLOCKED），不截屏、不合成输入——整屏截图会传到公开仓库，
2026-12-03 有人在测试机上聊微信时跑的一次手工冒烟把聊天窗口拍了进去（未上传，已删）。被拦时等机器空出来 `gh run rerun <id> --failed`。
冒烟自己的合成输入也算键鼠输入，所以每轮把 `[开始, 结束]` 写进 `/tmp/quitenote-ui-smoke/last-run.json`：最近一次输入落在这个窗口（+2 秒）里就是上一轮自己的，不拦——背靠背的 CI 冒烟不会误伤；冒烟结束后有人碰了键鼠照常拦。拿不到键鼠空闲时间 / 枚举不了窗口一律按占用处理（`--ui-python` 要给带 PyObjC 的解释器）。
通知中心的横幅 / 提醒同理：它的整屏画布只要在「在屏」列表里就算占用（2026-12-05 一条「后台项目已添加」的提醒在右上角挂了至少 20 分钟、截图角上全有它，层 0 过滤没拦）。提醒挂住了先关掉再重跑：`AXPress` 对它的「关闭」按钮和自定义动作都返回 -1，要用真鼠标——指针先挪开再停进横幅（原地不动不触发悬停），点左上角露出的「关闭」（`~/.agents/projects/quite-note/e2e-sticky/dismiss_notification.py`）。

## Computer Use 最短路径

固化操作序列在 `tools/ui-smoke/operations.json`，选择器在 `tools/ui-smoke/selectors.json`。命中后不要重新探索 UI。

当前脚本的确定性验收层已经可用：

- 检查 Accessibility 权限。
- 使用 runner 传入的当前 run `--app-pid`，避免同 bundle id 残留实例干扰。
- 检查隔离存储目录。
- 用 `CGWindowList` 按当前 pid 检查真实 GUI 窗口；launch 用例同时轮询应用自身的 `AXWindows`（主面板从进程启动就在 AX 里，CGWindowList 在显示器刚唤醒时可能晚几秒才收录，2026-11-28 实测）。
- 收尾检查生产版进程未被脚本管理。

### 用例覆盖（suite 1.9.0，2026-12-05 起）

| 用例 | 断言的"看得见"证据 |
|---|---|
| launch | 至少一个应用自有窗口尺寸落在主面板区间（实测 520x640，区间 480-560 x 600-680，CG/AX 双通道）；状态栏菜单项 `剪贴板历史` 能经 AX 发现（只发现不按压，随后尽力收起菜单） |
| flash-notes | 主面板 520x640 在屏；**真鼠标依次停在左侧栏七颗类型图标上**（先点一下空桌面收掉 launch 留下的状态菜单——菜单开着会吞掉悬停事件；顺带让 Dev App 处在后台，这正是用户日常悬停面板时的状态）。每个图标三层都要过：① 名称 / 这类记录从哪来 / 点击效果三段文字是 AXStaticText（没悬停时说明卡是 `accessibilityHidden`，在树里 = 正在悬停）；② 三段文字都在左侧栏 64pt 右缘之外、停在这颗按钮那一行（±34pt）；③ 全屏截图里图标右侧那条带和「鼠标挪开」的基准帧相比变化 ≥ 200 个采样点——AX 有节点不等于画出来了（被内容区盖住 / 被裁掉时节点照样在）。最后鼠标挪回空桌面，说明文字要退出 AX 树。证据 8 张裁到面板附近的截图（`flash-notes-sidebar-hover-rest/text/link/image/screenshot/file/folder/note`），全程不点任何按钮 |
| clipboard | 760x520 面板；搜索框写入 `QNUI_SMOKE_CLIP` 后，列表里要出现 ≥ 3 条含该词的行、详情面板里能看到正文（「能搜索」是真断言，2026-12-03 起） |
| launcher | 640 宽面板在屏（高度随内容自适应：扫描中 ≈ 300+，两条结果只有 220，区间 150-800）；搜索框写入 `quite` 后，面板里要出现结果行 `Quite Note Dev` 且不再有「正在扫描应用目录…」（2026-12-03 起，冷缓存约 2.4 s 出结果）。**不能只查「面板里有文字含查询词」**——底栏 `QuiteNote · 64 个应用` 也含 quite，第一版就是这样假绿的：断言通过、截图里还在转圈 |
| settings | 经状态栏菜单 `偏好设置` 真正打开设置 overlay：头部 `偏好设置` 文本、Tab 栏按钮（AXDescription）、面板尺寸区间三样齐备；切一次 `剪贴板` Tab 并以内容标记（`启用剪贴板历史` 出现、`自动去重` 消失——记录 Tab 是默认打开的 Tab，AI Tab 已挪到「快捷入口」之后）验证切换生效；`chevron left` 关闭后断言 overlay 消失。**全程只读**：不碰任何开关、不写偏好。证据两帧：`settings-open-<ts>.png` 是打开且停稳（停在剪贴板 Tab）的样子，`settings-<ts>.png` 是关闭动画走完的样子——用例函数返回后 harness 才截后者，停稳前截到的只会是滑到一半的 overlay（2026-11-28 复核时发现） |
| quick-entry（1.8.0 起） | **快捷入口 `quitenote://` 真发一次**：用 `/usr/bin/open -a <被测 Dev 包> <url>` 把地址交给 LaunchServices——和别的 App / 脚本 / 浏览器的走法一样，所以 `CFBundleURLTypes` → `application(_:open:)` → `QuickEntryCommand.parse` → `QuickEntryService` → `RecordStore.addRecord` 整条链都在被测（进程内直接调函数不算）。`-a` 指定包是必须的：机器上可能还装着同 bundle id 的旧 Dev 包，不指定会把旧包拉起来。四段：① `save?text=QNUI_SMOKE_URL_SCHEME` 之后 6 秒内主面板 AX 树里出现含这个词的文字节点（输入框除外）、面板在屏、**App 自己的日志**（`<storage_root>/Logs/app-*.log`）里有 `URL scheme 写入记录`——日志层是用来排除「记录其实是别的路进来的」（比如剪贴板采集）；② 同一地址再发一次，提到该词的节点数不变（按内容去重；数的是列表长度不是集合，同一张卡片出现两次才算抓到）；③ `search?q=…` 之后主面板里有文本框的 AXValue 等于搜索词（事后尽力清空，不断言）；④ 打开设置、按 `快捷入口` Tab，`当前版本` / `quitenote://save?text=` / `允许其它 App 通过 URL scheme 写入` 三样文字都在 AX 树里，**只读、不拨开关**，`chevron left` 关闭。证据两帧：`quick-entry-saved-<ts>.png`（保存之后的主面板）、`quick-entry-settings-<ts>.png`（设置 → 快捷入口）。套件断言的中文文案和 App 字符串表 / 源码的一致性由 `test_evidence.py` 的 `QuickEntryAssertionTests` 盯着 |
| shortcuts-actions（1.9.0 起） | **原生「快捷指令」动作，系统认不认**——不操作界面，用系统自己的信号（2026-12-05 在 xyz-mac macOS 13.7.8 上实测定下来的）：linkd 只在 LaunchServices 报「装了 / 换了包」时才去读包里的 App Intents 元数据，读到就记 `Found static metadata file` 和 `Registering … in the metadata store`。**linkd 是按 bundle id 找包的**：机器上只要登记过同 id 的另一个带元数据的副本，对不带元数据的包登记它也会去读那个副本、照样记这两行（红证时第一次就是这样假绿的：拿加这一批之前的 main CI 产物跑，绿）。所以用例不直接登记被测包，而是把它拷一份到 `~/Library/Caches/quitenote-appintents-probe/`，bundle id 改成专用的 `com.quitenote.app.dev.appintents-probe`、临时签名（改了 Info.plist 原签名就失效了），再对这份拷贝 `lsregister -f`——全新的 id，linkd 只可能读到这份拷贝自己的元数据；用完 `lsregister -u` 注销、删目录。之后轮询 linkd 的日志（`/usr/bin/log show --start … --predicate 'process == "linkd"'`，最多 60 秒，实测 1~7 秒出），两条都要有：前者证明系统找到了 `Contents/Resources/Metadata.appintents`，后者证明动作写进了元数据库。测试机上必有的 `E … Failed to register auto shortcuts … Could not determine Siri language`（机器没设 Siri 语言，默认短语登记不上）不是判据。对已登记的包 `open -a` **不会**再触发 linkd（实测 64 秒 0 行），所以必须是 `lsregister -f`（同一个包重复登记 3/3 都再触发）。**红证实测**：main @ 1b15ca0 的通用 Dev 包 → FAIL（linkd 收到事件、`Event serviced`，两行都没有，失败信息带原始输出）；重建后的包 → PASS（5.2 秒）。失败信息带系统原始输出，原文另存 `<run_dir>/shortcuts-actions-linkd.txt`。**残留**：探针目录 `~/Library/Caches/quitenote-appintents-probe/` 和那条 `lsregister` 登记在正常 / 失败路径都由 `finally` 注销、删掉（拷贝在 `try` 里面，`ditto` 非零即报错）；只有 CI 被超时硬杀才会留下，下一轮开头会先注销、删掉，不累积。手工清理（测试机上）：`"/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" -u "$HOME/Library/Caches/quitenote-appintents-probe/Quite Note Dev.app"`，再 `rm -rf "$HOME/Library/Caches/quitenote-appintents-probe"`。**边界**：linkd 日志里登记的 bundle id 是 `<private>`，两条标记不绑定探针 id——空闲测试机的 60 秒窗口里若有别的 App Intents 应用被登记会假绿（两条标记都要求 ≥ 1 行，没有更紧的信号）。为什么不开「快捷指令」App 去搜：它的结果区是 Catalyst，辅助功能读不到大部分内容，不稳；真路径（「快捷指令」里搜到「存入闪记 / 开始截图 / 搜索闪记」三个动作）是一次性探针，见 `~/.agents/projects/quite-note/e2e-sticky/batch2_native_probe.py`，不进套件 |
| shortcuts-actions（服务菜单这一半，1.10.0 起） | **系统「服务」菜单的声明，系统认不认**——同一用例的第二段，不操作界面：`/System/Library/CoreServices/pbs -read_bundle <被测 Dev 包>`（读被测包本身，不用探针拷贝：这条命令不依赖包放在哪、LaunchServices 认不认），输出里要有 `NSMessage = saveSelectionToQuiteNote` 和菜单名「存入 Quite Note」（中文可能印成 `\U5b58\U5165` 转义，两种写法都认）；随后 `pbs -update` → `-flush` → `-dump` 只记不断言（dump 按 bundle id 去重，机器上同 id 的旧 Dev 包可能被列成别的副本；只用 `-flush` 不够，刚解出来的包 flush 完 67 秒都不在 dump 里）。**边界**：这只证明系统认 Info.plist 里的 `NSServices`，**不证明**任何 App 的「服务」子菜单里真的出现、点了真的存进去——真路径在原型 5c17772 里就没验证通过（2026-12-05 xyz-mac：`pbs` 认声明、`-dump` 里有，但「文本编辑」的右键菜单和应用菜单的「服务」子菜单里都没有，原因没证实；沙盒 / 非沙盒宿主、商店版都没分别测）。已知坏样本：没有 `NSServices` 的旧 Dev 包 `-read_bundle` 输出是空的。失败信息带系统原始输出，原文另存 `<run_dir>/shortcuts-actions-pbs.txt`。真路径验证之前，这一段绿了也不能在汇报里写成「服务菜单可用」 |
| screenshot-toolbar | 四阶段像素断言（见错题本 2026-11-27）；断言所用帧逐阶段落盘 `screenshots/screenshot-toolbar-frame-<阶段>-<ts>.png` 并画检测框（青=选中高亮、红=录制钮、黄=点击目标），Evidence 列出文件名——基线里能看到工具栏本身 |
| screenshot-toolbar（会话放回，1.7.0 起） | 截图会话开始时 App 会把主面板 / 浮球那扇窗口收起来（免得被截进画面），会话结束后必须原样回来（9b891d1 的重构删了放回的接线，截图一次浮球就再不回来）。展开态测两次（右缘、居中两次会话点「复制」之后）、浮球态测一次，每次三层：① **窗口列表**——`CGWindowList` on-screen-only 里 3 秒内重新出现同尺寸的窗口（被收起的窗口不在其中，这就是「看得见」的信号；主面板 480-560x600-680，浮球 76-84x76-84）；② **frame**——x/y/w/h 与会话前差 ≤ 1pt（不居中、模式不变；放回走 `orderFrontRegardless`，所以不断言 key 窗口、不断言 App 在前台）；③ **像素**——整屏帧裁到窗口附近：面板矩形里深色主题像素（r,g≤100、b≤115）占比 ≥ max(0.30, 标定×0.85, 标定−0.10)，浮球矩形里黄色像素（r>165、g>120、b<80、r>g>b）占比 ≥ max(0.20, 标定×0.80) 且黄色质心离窗口中心 ≤ 3pt（实测球 0.350、质心偏 0.1pt；面板可见时深色占比实测 0.990，壁纸深蓝段 0.18–0.25），标定值取自会话前的那一帧且本身必须过绝对下限（标定帧没拍到就判红，不许双双为 0 通过）。已知盲区：浮球矩形整个泡在壁纸均匀的亮黄段里时像素层分不出球（颜色一样、质心也在正中），靠窗口列表 + frame 两层兜底；CI 里球在面板中心，那里壁纸是橙红（实测黄色占比 0）。帧拿不到整屏（cua 和系统 screencapture 都没产物）也判红，不静默跳过。浮球那一步：真鼠标点面板头部黄色「缩小到浮球」（它在 64pt 侧栏右边、约面板原点 +106/+24pt，不在窗口左上角；辅助功能树按帮助文字找，找不到按像素在面板头部搜索带 x∈[+64,+200]、y∈[0,+46]pt 里找黄色小簇的质心，归档帧上实测 (754.0, 87.0)）→ 等 80x80 窗口出现且 520x640 消失 → 开会话、拖居中选区、点复制 → 三层断言 → 指针移到浮球中心**停 0.8 秒再点**，展开回主面板（展不回来即使断言全过也判红——否则下一轮在浮球态启动连坐）。不能瞬移后立刻点：浮球在后台时（App 不在前台、窗口非 key，平时就是这样）第一下点击只激活 App、到不了点击手势——2026-12-05 用探针 `ball_click_probe.py` 在平时状态和截图会话刚结束两种状态下各量了一遍：立刻点 → 球 2.5 秒不动；原地再点 → 4~5ms 展开；停 0.8 秒再点 → 4ms 展开（PR #48 冒烟 attempt 3 就是挂在这一步，三层放回断言其实都过了）。证据 `screenshots/screenshot-toolbar-restore-{panel-before,panel-1,panel-2,ball-before,ball-1,expanded}-<ts>.png`，全部裁到窗口附近 |
| screenshot-text（1.11.0 起） | **截图文字工具的关键行为**（PR #181 把编辑框改成真 `NSTextView` 之后；2026-12-09 在 xyz-mac 用探针 `screenshot_text_probe.py` 对新旧包实测定下的判据）。链路：状态菜单发起会话 → 拖**居中选区**（同 screenshot-toolbar 阶段 3/4 的 (420,300)→(760,480)，不自创——贴边选区会把主栏钳制得让 `_locate_toolbar` 的「录制钮偏移」宽度核对失败）→ 点文字组钮（高亮 +76pt，主栏变宽 234pt 核对选中真发生）→ 选区里点一下 → 轮询 3 秒等选区里出现 **AXTextArea / AXTextField 且 AXFocused**（编辑框是 AX 够得着的真文本视图——旧行为只有像素，什么都断言不了；等不到时失败信息带整棵 AX 树的文本类节点清单）。之后在 **AX 值**上断言：① 打 `你好世界` 直接进编辑框——键盘事件用 `CGEventKeyboardSetUnicodeString` 挂 Unicode 串，**不经输入法直接落字**（冒烟 driver 由 gui_smoke_launcher 起在 launcher 的 GUI 会话里，事件能到 App，2026-12-09 实测；此前「键盘到不了应用」是 cliclick `kp:esc` 这一类到不了）；② 按两下 ← 后 `AXSelectedTextRange == (2,0)`（插入点从末尾回到第 2 个字后），再打 `X` 得 `你好X世界`、插入点变 `(3,0)`——**光标是真的，字落在插入点**而不是末尾（旧实现的毛病：没有插入点，打字只能追加）；③ ⌘A 全选 = `(0,5)`；⌘C 后剪贴板 `public.utf8-plain-text == 你好X世界` 且遮罩窗口还在——**复制的是文字，会话不结束**；④ Esc 后编辑框消失、遮罩还在、AX 树里**没有**「再按一次退出」——Esc 只结束编辑、保留文字（旧实现弹「再按一次退出」，再按就整场退出）；⑤ 点光标工具钮切回去，在文字上真双击（**两次独立的 `cliclick c:`，隔 0.12 秒**，App 的双击判定只看时间和距离；不用 `cliclick dc`——它第 2 下的「抬起」在测试机上会丢，见下面「环境前提」；两次 cua click 之间隔 ~1.9 秒也不算，2026-12-09 实测）→ 编辑框重新出现且里面是落稿的 `你好X世界`。双击重新编辑会把工具切回文字工具（结束编辑不切回），所以收尾时主栏仍是变宽态：左缘锚定不动，按前面量到的变宽态录制钮左侧 45pt 点绿色「复制」钮结束会话。⌘C 会覆盖剪贴板：用例开始先把 General pasteboard 的 types + 每 type 数据存快照，结束（成败都算）原样写回。证据 `screenshots/screenshot-text-frame-{text_default,text_tool_selected,text_typed,text_select_all,text_committed,text_after_reedit}-<ts>.png`（画廊按 `screenshot-text-frame-` 前缀认领归属） |

设置界面的事实（2026-11-28 在 xyz-mac 以 a4911402 产物实测）：设置是**主面板内的 overlay**，窗口始终 520x640 不变，所以"窗口尺寸"证明不了设置打开过，必须断言内容标记；Tab 按钮暴露的是 `AXDescription`（不是 AXTitle）；关闭钮是 `chevron left`；打开设置前要先让上一轮用例遗留的启动器/剪贴板快速面板失焦收起（点一下空桌面），否则主面板被盖住。

菜单栏应用的真实用户式操作流：

1. 用当前 pid 创建 `AXUIElementCreateApplication(pid)`。
2. 读取 App 的 `AXChildren`；最后一个 `AXMenuBar` 是菜单栏 extra，不要走主菜单。
3. 读取 extra menu bar 的 `AXChildren`，取第一个 `AXMenuBarItem`。
4. 对它执行 `AXPress` 打开状态菜单。macOS 可能返回 `actionFailed`，只要后续 `AXChildren` 出现即为成功，不能把该返回码当失败。
5. 等约 300ms，读取菜单项的 `AXChildren` / `AXTitle`。
6. 按 stable title 精确匹配 `剪贴板历史` 或 `应用启动器`。
7. 对匹配的 `AXMenuItem` 执行 `AXPress`。
8. 轮询当前 pid 的窗口尺寸：Clipboard 是 `760x520`，Launcher 是 `640x498`。
9. 禁止递归遍历整棵 AX 树，也禁止用 System Events 作为主路径。设置用例的标签断言走有界深度的子树收集（`collect_ax_entries`，剪掉 AXMenu 瞬态节点），不违反本条。
10. 菜单已经开着时（例如 launch 用例发现菜单项后没关掉），不要再按菜单栏 extra——那会把菜单**关上**；先读 `AXChildren`，已有下拉就直接枚举菜单项。

场景内输入、搜索和键盘断言按 `operations.json` 继续增强。每次增强必须先接入 `selectors.json` 的稳定标识，再把实际可复用的 AX 查询回写 `operations.json`；不要在报告里散落一次性坐标。

优先级固定为：

1. `accessibilityIdentifier`
2. AX role + 稳定 label
3. 新获取窗口 frame 后的窗口相对坐标
4. 截图/模型复核，仅用于失败诊断

关键快捷键（人工路径；CI 主路径优先用菜单栏 AX 点击，热键仅做人工复核）：

- 主闪记显示/隐藏：`⌥⌘R`
- 主闪记强制居中：`⌥⌘⇧R`
- 采集剪贴板：`⌥⌘C`
- 剪贴板历史：`⇧⌘V`
- 应用启动器：`⌥Space`

主流程：

1. 在 self-hosted runner 会话中用 `open -n` 启动 worktree 内的 `Quite Note Dev.app`，记录实际 pid。
2. UI driver 必须绑定该 pid，不要按窗口标题或全局进程枚举猜。
3. 面板唤起后先等 AX 稳定，再操作输入框。
4. 剪贴板搜索即时提交，但结果仍为异步搜索；等待条件用 `search_idle`，不要固定 sleep。
5. `Esc` 语义：启动器/剪贴板先清搜索，再按一次才关闭。
6. 结束只退出 Dev 进程，绝不杀正式版 `com.quitenote.app`。

## 专用测试机执行模式

- 用户日常 Mac 不参与 UI 工作流；专用测试机只执行测试，不承担构建。
- CI 产物必须是根层为 `Quite Note Dev.app` 的 ZIP，并附带 SHA-256。
- GitHub Actions workflow 为 `.github/workflows/ui-smoke.yml`：云端构建 universal Dev ZIP，`quitenote-ui` self-hosted runner 执行本地 UI，并上传报告/截图 artifact 保留 30 天。
- GitHub 和 runner 都是主动连接 GitHub；仓库不含、也不需要公开任何局域网地址或 SSH 反向入口。
- 专用测试机使用一次性 `QN_TEST_STORAGE_ROOT`，只退出 `com.quitenote.app.dev`。
- **环境前提（套件 1.12.0 起，`run_ui_smoke.sh` 里，CI 和手工都走）**：
  - **真鼠标的守护进程 `cua-driver` 开跑前探活**（issue #235）：它没有 LaunchAgent、会自己退；退了以后所有点击 / 拖拽静默空转，冒烟不报环境坏、只是 `flash-notes` / `screenshot-toolbar` / `screenshot-text` 变红（2026-12-12 实锤：整轮 82 秒跑完）。不在就 `open -a CuaDriver` 拉起来再探，还不在判 BLOCKED。探活别写成 `… | grep -q`（这条命令吐 1.7 MB，`pipefail` 下活着也会被判成死的）
  - **被测包启动时关掉检查更新**（issue #233）：`-SUEnableAutomaticChecks NO -SUAutomaticallyUpdate NO`（NSUserDefaults 的参数域）。被测的是 `0.0.0-dev`，线上永远有更新的版本——一检查就去下正式版的包；而且 Dev 包处在「Sparkle 已发现新版本」状态时，这台机器上合成的双击会丢事件（见下一条）
  - **合成双击 = 两次独立的 `cliclick c:`，隔 0.12 秒**（issue #233）：`cliclick dc` 的第 2 下带系统标记、按下和抬起落在同一毫秒，在「Sparkle 已发现新版本」的 Dev 包旁边，这个「抬起」会在系统层丢掉——任何 App 都收不到，130 次双击丢 4～24 次；换成两次单击，同一条件下 260 个按下 / 抬起一个不丢
- 专用测试机 Python 依赖为 PyObjC 10.3.2、带 WebP 编码能力的 Pillow，无需 Xcode。
- 若专用测试机报告 `BLOCKED`，优先检查辅助功能、屏幕录制、CI 产物签名/架构。
- `recordings/ui-recording.unavailable.txt` 只代表连续录屏能力缺失；若 `frames.json`、非空窗口帧和 `ui-timeline.webp` 完整，可作为截图时间线证据通过本次回归。Release/候选若要求连续录屏，须另行检查 `.mov`；窗口帧无法证明其他应用、系统弹窗或全桌面状态。
- 当前专用测试机是 Intel Mac；CI 产物必须包含 x86_64 或 universal binary。

## 安全与权限红线

- 只使用 `com.quitenote.app.dev`。
- 必须设置一次性 `QN_TEST_STORAGE_ROOT`。
- 测试数据统一以 `QNUI_SMOKE_` 开头。
- 不修改生产配置，不读写生产剪贴板/闪记数据库。
- 不提交真实 AI 请求、蓝牙硬件、外发反馈、真实录屏保存等有副作用场景。
- Accessibility 和屏幕录制权限缺失时输出 `BLOCKED`，不要尝试绕过系统设置。

## 多屏与焦点注意点

- 面板可能出现在鼠标所在屏幕，不能假设主屏。
- 坐标操作前重新读取窗口 frame，并转换为该窗口局部坐标。
- 剪贴板面板和启动器互斥，测试前先关闭另一个。
- macOS accessory app 激活可能异步失败，等待 key window/AX 状态，不盲目重试。

## 错题本维护

非 PASS run 会生成 `knowledge-candidate.md`。人工或 Agent 确认后，把有效条目整理进 [错题本](ui-test-error-notebook.md)。

每条必须包含：

- 日期、版本/Commit、run id
- 症状
- 根因
- 修复方式
- 防复发规则
- 关联证据路径

重复问题更新原条目，不新建重复记录；已修复条目保留，用于防回归。
