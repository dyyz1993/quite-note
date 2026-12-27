# Quite Note UI 自动化错题本

用于长期沉淀 UI 回归、Computer Use 操作和 macOS 权限相关的踩坑。新增条目前先搜索是否已有同类问题。

## 模板

```markdown
## YYYY-MM-DD · 简短问题名

- Version / Commit / Run:
- Symptom:
- Root cause:
- Fix:
- Prevention:
- Evidence:
- Status: fixed / open / obsolete
```

## 已知问题

### 2026-10-19 · Dev artifact 在专用 runner 的首次下载副本哈希不符

- Version / Commit / Run: 2451d26e2f430c2e52738b613fd9503c1b394059 / 39262438516 attempt 1
- Symptom: `Verify artifact` 的 `shasum -a 256 --check` 报 `computed checksum did NOT match`；UI 测试尚未启动。
- Root cause: GitHub 原始 artifact 另行下载到开发机后 SHA-256 与随包清单完全匹配，ZIP 完整可解压；专用 runner 首次下载副本损坏，具体传输层原因未证实。
- Fix: 保留 SHA-256 硬门禁，重跑失败的 UI job；attempt 2 校验通过且 UI 8/8、WebP 视觉证据门禁全绿。
- Prevention: 不绕过哈希；若同类问题重复出现，再为 artifact 下载增加受控重试与下载副本哈希诊断。
- Evidence: GitHub run 39262438516 attempt 1/2；`QuiteNoteUI-2451d26e2f430c2e52738b613fd9503c1b394059`。
- Status: transient, monitor

### 2026-10-18 · xyz-mac Screen Recording 授权丢失导致录屏验收失败

- Version / Commit / Run: 551c8bd8da9594786c761b92793f101885752444 / 39135127430
- Symptom: AX smoke 全部场景 PASS，`screencapture -v` 返回 `capture error`；run 生成 `recordings/ui-recording.unavailable.txt`，CI 的 Require video evidence 步骤按预期失败。
- Root cause: xyz-mac 当前 GUI 会话中 runner Python 会话 `CGPreflightScreenCaptureAccess() == false`，用户 TCC 库中已无 Screen Recording 授权记录；疑似系统更新/权限重置后授权丢失。
- Interim fix: UI 回归使用 `recordings/frames.json` + Dev App 自绘的非空窗口帧作为连续录屏降级证据；CI 校验帧内容尺寸和每步证据，且人工目检关键面板。见绿色 run `39245202816`。这只能证明 App 窗口画面，不能当整屏录屏。
- Final fix: 在 xyz-mac 登录会话为 runner 使用的 `actions-runner-quitenote/externals/node24/bin/node`（以及 runner 子进程可用的 `screencapture` 执行链）重新授予 Screen Recording，重启 `quitenote-ui-xyz` LaunchAgent 后复测，恢复非空 `recordings/ui-recording.mov`。
- Prevention: 录屏证据链现在作为 CI 硬门禁；录屏能力缺失不能被 report PASS 掩盖。
- Evidence: run artifact `QuiteNoteUI-551c8bd8.../recordings/ui-recording.unavailable.txt` 与 GitHub run `39135127430`。
- Status: open

> 2026-10-19 更新：窗口截图现可合成为 `recordings/ui-timeline.webp`，不依赖 Screen Recording TCC；本条只跟踪可选的连续整屏录屏能力，不再阻塞截图时间线回归。

### 2026-10-19 · GUI launcher 响应文件名与当前 driver 脱节

- Version / Commit / Run: 68982b8 / 39235611588；990d0c0 / 39241779657
- Symptom: 第一轮 8 个 UI 场景全 PASS，但 runner 等待 `*.response.json` 超时；下一轮响应成功，报告仍引用不存在的旧截图路径，视觉证据门禁失败。
- Root cause: launcher 把 `*.request.claim` 的 stem 写成 `*.request.response.json`；修名后又从常驻安装目录导入旧 `computer_use_smoke.py`，未运行当前 checkout 的 fallback 逻辑。
- Fix: 响应文件名按请求 ID 生成；每个请求显式传当前 checkout 的 driver 路径，launcher 动态加载。录屏失败时由隔离 Dev App 自绘可见前台面板 PNG，并验证帧索引。
- Prevention: 回归报告的证据路径必须指向存在的非空图片；目检剪贴板和启动器帧，不能只看 UI assertion PASS。
- Evidence: run `39235611588` 的报告和错名响应文件；run `39241779657` 的 PASS 报告与空 `recordings/`；后续绿色 run 见索引。
- Status: fixed by `47a2765` / green run `39245202816`；Screen Recording 授权问题仍按上条 open 跟踪

### 2026-10-15 · runner 工作区下载 artifact 后被误判为 dirty

- Version / Commit / Run: a73380e / 38774784730
- Symptom: GitHub artifact 下载到仓库根目录后，`run_ui_smoke.sh` 认为 checkout 是 dirty，尚未创建 run 目录即退出。
- Root cause: `actions/download-artifact` 默认写入工作区；下载的 ZIP/sha256 属于未跟踪文件，触发 runner 的 WIP 防护。
- Fix: artifact 固定下载到 `$RUNNER_TEMP/ui-artifact`，保持 Git checkout clean。
- Prevention: CI 中所有临时安装包、证书和报告输入不得写入仓库根目录；必须放在 `$RUNNER_TEMP` 或专用 ignored 目录。
- Evidence: run `38774784730` 的 `Verify artifact` PASS，`Run UI smoke` 在 dirty 检查处 exit 2。
- Status: fixed

### 2026-10-15 · artifact 目录导致 sha256 相对路径校验失败

- Version / Commit / Run: e61a908 / 38776352245
- Symptom: ZIP 已下载到 `$RUNNER_TEMP/ui-artifact`，但校验提示 `QuiteNoteDev-...zip: No such file or directory`。
- Root cause: `.sha256` 中的文件名是相对路径；`shasum --check` 在仓库工作目录执行，而不是在 artifact 目录执行。
- Fix: `cd "$RUNNER_TEMP/ui-artifact"` 后按 basename 校验。
- Prevention: 校验清单必须和清单引用的相对路径在同一工作目录执行。
- Evidence: run `38776352245` 的 `Verify artifact` 日志。
- Status: fixed

### 2026-10-15 · Apple Git 不支持 describe 同时带 dirty 和 ref

- Version / Commit / Run: 5a042d5 / 38778021033
- Symptom: clean checkout 中解析元数据时报 `fatal: option '--dirty' and commit-ishes cannot be used together`。
- Root cause: 新旧 Git 行为差异；xyz-mac 的 Apple Git 2.39 拒绝 `git describe --dirty <commit>`。
- Fix: dirty 后缀只从工作区 describe 获取；clean/指定 ref 场景使用 `git describe --tags --always <commit>`。
- Prevention: runner 脚本不能依赖最新本机 Git 的宽松参数组合；跨机器命令先用目标 macOS 自带 Git 验证。
- Evidence: run `38778021033` 的 `Run UI smoke from prebuilt artifact` 日志。
- Status: fixed

### 2026-10-15 · Bash 数组字符串被误传成一个 suite

- Version / Commit / Run: 4267f8d / ui-20261015-175138-4267f8d0
- Symptom: 报告出现 `unknown suite: launch flash-notes clipboard launcher settings devcore cleanup`，七个 suite 被拼成一个参数。
- Root cause: 本地执行分支把数组写成 `"${SUITES[*]}"`，展开为单个字符串；远端 SSH 分支没有此问题。
- Fix: Python `argparse nargs='+'` 场景必须传 `"${SUITES[@]}"`。
- Prevention: 每次新增本地/远端双路径时，用 `bash -x` 或日志确认数组展开语义保持一致。
- Evidence: run artifact `QuiteNoteUI-4267f8d0.../report.json`。
- Status: fixed

### 2026-10-15 · self-hosted runner 服务缺少屏幕录制授权

- Version / Commit / Run: 4267f8d / ui-20261015-175138-4267f8d0
- Symptom: `screencapture` 连续输出 `could not create image from display`，同时 `permissions.accessibility` BLOCKED。
- Root cause: LaunchAgent runner 与此前 SSH Python 进程的 TCC 身份不同；runner 服务身份尚未被授予当前 GUI 会话的辅助功能/屏幕录制权限。
- Fix: 在 xyz-mac 登录会话中打开「系统设置 → 隐私与安全性」，为 runner 相关 shell / 终端授予辅助功能和屏幕录制；重启 runner 后复测。
- Prevention: 更换执行身份（SSH → LaunchAgent/self-hosted runner）必须重新验证 TCC；旧的授权不能证明新身份可用。
- Evidence: run artifact 截图 `screenshots/permissions-accessibility-1792086705.png`。
- Status: open

### 2026-10-16 · xyz-mac runner 屏幕录制二次授权

- Version / Commit / Run: 8d59a6b / 38829176703
- Symptom: Accessibility 已 PASS，但截图仍报 `could not create image from display`。
- Root cause: 用户为 runner node 重新勾选 Screen Recording 后，TCC 状态已变为 allowed=2，但 runner 进程未完全继承新授权状态。
- Fix: 重启 `quitenote-ui-xyz` LaunchAgent 后复测；窗口枚举与截图能力恢复。
- Prevention: Screen Recording 授权变更后必须重启 runner；验证要看真实 `screencapture` / `CGWindowList`，不能只读 TCC 数据库。
- Evidence: TCC `kTCCServiceScreenCapture=2`；重启后 `38831421667` 起窗口可见。
- Status: fixed

### 2026-10-16 · self-hosted runner 无法用 open 启动 Dev App

- Version / Commit / Run: 7a899b1 / ui-20261015-233220-7a899b18
- Symptom: runner 记录到 app pid 并创建了隔离存储，但后续 Python 会话立即找不到 Quite Note Dev 进程；手工排查发现进程已退出。
- Root cause: LaunchAgent 服务会话中 `open` 是异步启动，pid 捕获与进程生命周期不稳定；同时脚本用 `Foundation.NSWorkspace` 查找进程，该符号实际在 AppKit 中。
- Fix: 直接 fork/exec `$APP/Contents/MacOS/QuiteNoteDev`，保留 stdout/stderr，并继续传递 `QN_TEST_STORAGE_ROOT`；Python 从 `AppKit.NSWorkspace` 读取进程列表。
- Prevention: UI runner 不要依赖 `open` 的 LaunchServices 状态；执行身份切换后必须用真实 runner 会话做首跑验证，而不是只看 pid。
- Evidence: run `38781096843` attempt 3 的 app log 和 `report.json`。
- Status: fixed

### 2026-10-16 · NSWorkspace 返回了残留 Dev 实例 pid

- Version / Commit / Run: 0304bf8 / ui-20261015-235010-0304bf87
- Symptom: runner 子进程 pid `86389` 正常运行并有 GUI window，但 Python 通过 `NSWorkspace` 找到的是手工排查遗留的 pid `85233`，导致窗口列表为空。
- Root cause: 专用机此前手工验证留下一个同 bundle id Dev 实例；`NSWorkspace` 只返回第一个匹配，且未优先使用 runner 直接启动的 pid。
- Fix: runner 把 `$TEST_PID` 通过 `--app-pid` 传给 Python；AX、窗口和流程检查都使用这个确定的当前 run 子进程。
- Prevention: 手工调试 Dev App 后必须退出该实例；自动化运行必须绑定自身 fork/exec 得到的 pid，不能依赖全局进程枚举。
- Evidence: xyz-mac 上 `app.pid=86389`，`NSWorkspace` 返回 `85233`。
- Status: fixed

### 2026-10-16 · runner SessionCreate 隔离导致窗口不可枚举

- Version / Commit / Run: c74c76a / ui-20261016-004024-c74c76a4
- Symptom: Dev App 有启动日志和 WindowServer order-front 记录，但 Python `CGWindowListCopyWindowInfo` 看不到该 pid 的任何窗口。
- Root cause: `svc.sh install` 生成的 LaunchAgent 带 `SessionCreate=1`，runner 被放进独立 audit session；子进程 UI 与当前登录 GUI 会话隔离。
- Fix: 移除该 runner LaunchAgent 的 `SessionCreate`，重启 LaunchAgent，使其在当前 `gui/501` 登录会话中运行。
- Prevention: macOS UI runner 不能继承 `SessionCreate=1`；迁移 runner 后必须验证“真实 GUI window 可枚举”，仅凭进程/pid 不算通过。
- Evidence: `launchctl print gui/501/...quitenote-ui-xyz` 的 `asid` 与登录会话；run 截图无 App 窗口。
- Status: fixed

### 2026-10-16 · self-hosted runner 中 System Events 查询挂起

- Version / Commit / Run: 010df88 / ui-20261016-010539-010df885
- Symptom: AppleScript 通过 System Events 激活进程、点击菜单或发送按键时稳定超时。
- Root cause: System Events 需要跨进程枚举/控制目标 GUI 进程；在该 runner 服务身份下即使 AX trust 为 true 也会挂起。
- Fix: 面板热键改用 Quartz `CGEventPost` 直发；进程激活用 `NSWorkspace.activateWithOptions`；不再依赖 System Events 作为主路径。
- Prevention: UI runner 的主操作路径优先使用 AX API/CGEvent，System Events 只能作为诊断 fallback；每次必须设置短 timeout 并保留截图。
- Evidence: run `38833585020` 与后续 CGEvent 修复 run。
- Status: fixed

### 2026-10-16 · System Events 不可靠但全局热键也不触发

- Version / Commit / Run: ad1d95a / 38836400666
- Symptom: 改用 Quartz `CGEventPost` 发送 `⇧⌘V` 和 `⌥Space` 后命令执行成功，但 Clipboard / Launcher 面板仍未出现。
- Root cause: 全局热键依赖 Carbon 注册与窗口服务状态；在 self-hosted runner 的启动上下文中，合成键盘事件未触发应用注册的 global hotkey。继续沿“模拟快捷键”路径调试会偏离真实人工点击路径。
- Fix: 改为真实用户式菜单操作：AX 定位菜单栏 extra → 打开状态菜单 → 按 `AXTitle` 点击 `剪贴板历史` / `应用启动器`。
- Prevention: 用户可点击菜单项时，CI 主路径应优先模拟菜单点击；快捷键只能作为辅助路径或人工复核，不得因实现方便而引入 App 测试入口。
- Evidence: run `38836400666` 的 clipboard / launcher `RuntimeError`。
- Status: fixed

### 2026-10-16 · 状态菜单 AXPress 返回 actionFailed 但菜单已打开

- Version / Commit / Run: 5c9d1c5 / 38839634717
- Symptom: Clipboard 场景报 `AX press failed: -25204`，但后续 Launcher 场景能打开同一个状态菜单。
- Root cause: 对 transient menu extra 执行 `AXPress` 时，macOS 可返回 `actionFailed`；这并不代表菜单未展开，不能用单次返回码判断结果。
- Fix: 捕获状态菜单打开阶段的 AX press 错误，等待 300ms 后以 `AXChildren` 是否出现作为打开判据；菜单项本身的 `AXPress` 仍严格检查。
- Prevention: AX action 返回码必须按控件类型分类处理；transient menu open 需要用后续树状态验收，不能把 `-25204` 一律当失败。
- Evidence: 手工 AX 实测 `AXPress=-25204` 后 `AXChildren` 正常暴露；修复 run `38840392166` 全绿。
- Status: fixed

### 2026-10-16 · AX API 导入在 Python 命名空间中不稳定

- Version / Commit / Run: e26634e / 38839073990
- Symptom: 手工验证可用的 `AXUIElementPerformAction` 在 runner 中报 `NameError`。
- Root cause: PyObjC 的部分 `ApplicationServices` 符号由构造函数局部 import 后未可靠进入模块全局命名空间；跨进程环境与手工 `runpy` 验证不同。
- Fix: 在实际调用处局部导入 `AXUIElementPerformAction`，避免依赖构造函数 import 的副作用。
- Prevention: PyObjC API 必须在使用点显式 import；不要假设构造函数局部 import 会把符号提升为全局可见。
- Evidence: run `38839073990`。
- Status: fixed

### 2026-10-15 · 菜单栏应用没有常规窗口

- Version / Commit / Run: Quite Note Dev
- Symptom: Computer Use 初次连接时看不到主窗口，误以为应用未启动。
- Root cause: App 是 `LSUIElement` 菜单栏应用，默认常驻浮球，未展开时不一定暴露可操作主窗口。
- Fix: 先通过 bundle id/进程确认运行，再用 `⌥⌘⇧R` 强制显示并居中；必要时双击浮球展开。
- Prevention: 不要用“必须有常规窗口”判断启动成功；先检查进程，再检查 AX/CGWindow。
- Evidence: 本地 Computer Use 实测。
- Status: fixed

### 2026-10-15 · 多屏截图坐标容易错位

- Version / Commit / Run: Quite Note Dev
- Symptom: 截图区域和实际面板内容不一致，容易误判 UI 缺失。
- Root cause: CGWindow 返回逻辑坐标，`screencapture` 输出物理像素，且主屏和副屏 origin 不同。
- Fix: 每次操作前重新读取窗口 frame；截图换算为物理坐标；失败时保存全屏截图再裁剪。
- Prevention: 禁止把上一次窗口坐标当作稳定选择器。
- Evidence: 本地 Computer Use 实测。
- Status: fixed

### 2026-10-15 · 本机 UI 自动化抢焦点影响日常使用

- Version / Commit / Run: efd41dc / 697c350
- Symptom: 在用户日常使用的 Mac 上执行 UI 用例会弹面板、抢占键盘焦点和剪贴板，干扰正常工作。
- Root cause: UI 自动化与用户交互共享同一 GUI 会话；macOS Accessibility/AppleScript 无法完全避免焦点影响。
- Fix: 迁移到 专用测试机；本机只构建/下载 CI 产物并控制 SSH，不启动 App UI。
- Prevention: 交互式 UI 用例必须通过 `--remote "$QN_UI_REMOTE_HOST"` 执行；本机只允许 dry-run、静态检查和单元测试。
- Evidence: `docs/ui-test-knowledge.md` 远程执行模式。
- Status: fixed

### 2026-10-16 · self-hosted runner 下载了错误 CPU 架构

- Version / Commit / Run: runner v2.338.0 / xyz-mac
- Symptom: 在 Intel `xyz-mac` 执行 `Runner.Listener` 报 `Bad CPU type in executable`。
- Root cause: 首次复制的是 arm64 runner 包；该机器没有 Rosetta 可用。
- Fix: 下载 `actions-runner-osx-x64-2.338.0.tar.gz`，校验 SHA-256 后安装到独立目录 `~/actions-runner-quitenote`。
- Prevention: 安装前必须核对 `uname -m` 与发行包架构；不得复用/修改其它项目的 `~/actions-runner`。
- Evidence: GitHub runner 列表中 `quitenote-ui-xyz` 为 online，标签包含 `x86_64`。
- Status: fixed

### 2026-10-15 · 远端 UI 冒烟遍历 AX 菜单树导致挂起

- Version / Commit / Run: f707fa5
- Symptom: 在专用测试机上递归遍历应用 AX 树查找 TextField 时长时间无响应，尤其是启动器和面板切换场景。
- Root cause: NSStatusItem / 菜单相关的 AX 树会瞬时包含大量菜单节点，SSH 场景下遍历成本和时序不稳定。
- Fix: 冒烟层先用 CGWindow 判定固定尺寸浮层面板出现，再按需做 AX 细粒度断言；剪贴板与启动器均改为面板可见性快速判定。
- Prevention: 远端 UI 冒烟优先用窗口尺寸/层级做确定性面板存在性检查，避免递归遍历大 AX 树；AX 只用于输入和关键控件断言。
- Evidence: 本地 run `ui-20261015-120913-f707fa55`；远端修复后 `clipboard/launcher/cleanup` PASS。
- Status: fixed

### 2026-10-21 · 测试机屏幕录制月度重验与 SwiftUI 离屏取图限制（screenshot-toolbar E2E）
- 版本/Commit: codex/screenshot-toolbar-fix @ 0235bca；run ui-20261021-130554-0235bcac
- Symptom: screenshot-toolbar 场景时通时阻——同一代码一轮出真帧跑断言，一轮纯色图 BLOCKED。
- Root cause: ① macOS 15+ 屏幕录制"月度重验"：重验窗口期内每个 App/驱动**新会话首次抓屏**都弹系统确认，无人值守即挂起；CI 每轮重启 Dev App = 每轮可能触发。② macOS 26 SwiftUI hosting 内容**离屏取图四路径全灭**：cacheDisplay 纯背景 / CGWindowListCreateImage 纯黑 / layer.render 纯背景 / SCK 需 App 授权（受①制约）。③ 输入合成坐标空间：cliclick 吃逻辑 pt，cua 吃截图像素——换输入通道必须同步去掉缩放（本轮实锤：×2 坐标全打飞，红钮 1332→1332 假阴性）。
- Fix/现状: 场景取图纯色时 raise BlockedError 报 BLOCKED 而非 FAIL（981fbb7）；取图成功时像素断言链已验证可用（ui-20261021-124850：按钮检测/断言逻辑/流程时序全通过）。
- Prevention: ① 测试机取图只依赖"人点过确认的窗口期"，跑长 E2E 前先 `cua-driver call get_desktop_state` 探测一次；② 新增输入通道时核对坐标空间（逻辑 pt vs 像素）；③ SwiftUI 窗口的像素证据优先 ScreenCaptureKit（App 自身授权），离屏渲染路径一律不可信。
- Evidence: runs/ui-20261021-124850-d012ec21（成功样本）、ui-20261021-130554-0235bcac（BLOCKED 样本）

## 2026-11-20 · screenshot-toolbar 套件五连修后管线全通（遗留 6pt 标定 → 2026-11-25 随脆弱阶段退役后用例转绿）


**已修（807f3fd/4922d1b，全部有现场图实证）**：① 3901435 误删的截图会话触发行（一个月结构性必败）；② decode 红钮分支被简化丢弃（KeyError 'R'）；③ app 证据通道 Retina 2880px 未归一化（管线按 1366px 标定，几何全翻倍）；④ 工具栏锚定"最左蓝簇"被 Dock 污染（改工作区红蓝同行配对取最上）；⑤ /tmp/qn-manual 目录自建。取证主通道已切到 app 自身 UIEvidenceCaptureService（零 TCC 依赖，cua/screencapture 降级兜底——两外部通道 11-20 实锤同时无产物）。

**~~遗留~~ 已于 2026-11-25 转绿（下面的归因当时是错的，保留原文作教训）**：11-20 判断为"stage1 `暗带右端 1438 > 1432`——cua drag 选区投递偏差大，须改 cliclick 并按新版工具栏重标，修前视为 KNOWN-FAIL"。
**真因（11-25 查明）**：用例根本没跑到那一步——10-29 的提交 63774d0 删掉了脆弱的二级栏像素标定和它的 `find_sub` 实现，却漏删了一个调用点，用例每次都以 `NameError: find_sub is not defined` 失败。"暗带 1438" 是更早一轮的现象，被当成了长期阻塞项。补删调用点后（c0d3649）stage1/2 实测 `默认带右端 1168→撑开 1174 均屏内` PASS，9/9 全绿。
**教训**：红灯持续了四周没人核对"它到底为什么红"——KNOWN-FAIL 一旦挂久就成了免检牌。**挂 KNOWN-FAIL 时必须附上"最近一次确认根因的日期和证据"，超过两周的红灯要重新取证而不是沿用旧结论。** cua 拖拽偏差这个现象本身可能仍存在，但它不阻塞冒烟，需要时再作为独立任务取证。

## 2026-11-25 · 便利贴专项 E2E：自定义 driver 走 launcher 队列（一次性验证，未接入套件）

- Symptom: 便利贴修复后要在 xyz-mac 上做界面级验证（热键、便签输入、换底色、旧库升级、设置页新标签），现有套件没有这些场景；ssh 直连做不了 AX。
- Root cause / 通道事实:
  1. ssh 会话里 osascript 界面脚本化报 -1719、从 ssh 启动受信 Python 做 AX 报 -25211——只有常驻 launcher 的图形会话有辅助功能权限。
  2. 往 `/tmp/quitenote-ui-smoke-launcher/requests/` 写请求（`run_dir` / `app_path`(.app 目录) / `storage_root` / `run_id` / `driver_path` / `suites` / `evidence`），launcher 会先用 driver 同目录的 `seed_clipboard_history.py` 灌剪贴板库、再 Popen 启动 App（print 日志在 `app.stdout.log`）、以 `--run-dir --app-pid …` 调 driver 的 `main()`，结束时 SIGTERM 掉 App（stdout 缓冲会丢）。
  3. driver 里 `NSWorkspace.frontmostApplication()` / `runningApplications()` 返回陈旧值：焦点判定用系统级 AX（`AXUIElementCreateSystemWide` → `AXFocusedApplication` → `AXUIElementGetPid`），按 pid 取应用用 `NSRunningApplication.runningApplicationWithProcessIdentifier_`。
  4. App 刚启动时状态栏图标可能还没建好（菜单栏 extra 的 `AXChildren` 为空），要等 0.5s 重试。
  5. SwiftUI 按钮在设置页里是暴露 AXTitle 的，`.help()` 文本走 AXHelp，ScrollView 的纵向滚动条可以直接设 `AXValue` 滚动。
  6. 部署 Dev 包时 `rsync` 的远端路径带空格没转义 → **静默没传输**；而测试机上原有的旧 Dev 包同样是通用架构、签名有效，`lipo` / `codesign --verify` 全过——验证被假阳性骗过，跑了一轮旧二进制。正解：`tar -cf - | ssh … tar -xf -`，部署后比对二进制 SHA-256。
- Fix / Prevention: 自定义 driver + 通用提交脚本归档在开发机 `~/.agents/projects/quite-note/e2e-sticky/`（见其 README）。以后部署到测试机一律比哈希；`strings` 不认 UTF-8，不能用中文字面量判断二进制新旧。
- Evidence: xyz-mac 上五场景（旧库自动迁移 → Finder 里 ⌘⇧N 归还 → ⌥⇧⌘N 新建 → 输入并换底色 → 保存到记录）、设置页「便利贴」标签、旧版本打开新库的回滚验证，均有全屏截图。

## 2026-11-25 · 便利贴 E2E：断言 20/20 全过，截图里底色按钮却根本没画出来

- Symptom: 全功能验证 20/20 通过之后逐张看截图：工具栏右下角该有"便签底色"按钮的位置是空的；设置页「默认颜色」的六个圆点在深色卡片上几乎分不清彼此。
- Root cause:
  1. SwiftUI `Menu` + `.menuStyle(.borderlessButton)` 的 label **画不出 SwiftUI 图形**（`Circle`），只画得出 `Image`——同一排的"文字颜色"按钮看得见，因为 `LucideView` 内部就是 `Image(nsImage:)`。
  2. 把 label 换成图片后按钮出现了，但**选完菜单项按钮图标一直半亮**（约 35–50%），等几秒、打字、重新悬停都不恢复，再开一次菜单才恢复。真鼠标的点击-点击、按下-拖动-松开，以及辅助功能按压三条路径都复现。
  3. 断言验证的是"控件存在、能点、点了有效、值写进去了"，验证不了"画没画出来、人眼找不找到"。
  4. **诊断过程本身也是错题**：第一次把原因判成"默认深蓝的圆点压在深色工具栏上没对比度"，据此改了色板、做了双色色块，部署后才被实拍打脸（换成亮色环照样看不见）。
- Fix / Prevention:
  - 底色按钮改成自绘控件 `StickyNoteColorButton`（`NSViewRepresentable` + `NSMenu.popUp(positioning:at:in:)`），自己画、自己弹菜单。`popUp` 的 `at` 是菜单**顶边**在视图坐标系（原点左下）的位置，不是菜单左下角——第一次给 `(0, bounds.height + gap)` 菜单朝下弹、盖住了工具栏。
  - 全功能验证加了「底色按钮可见」一步：截按钮位置数色环像素（修之前实测 0，修之后 230 左右）；另写六色探针逐个底色截图。
  - **先实拍、再下结论；每次改动前后都拍。** 断言全过之后必须逐张看真实截图。菜单类控件除了辅助功能按压，必须用真鼠标再测点击-点击和按下-拖动-松开。
- Evidence: `~/.agents/projects/quite-note/e2e-sticky/screenshots/2026-11-25-final/`（构建 `30615546e6c2…`：全功能 21/21、六色探针、真鼠标按压日志、五场景、降级/再升级回环）。

## 2026-11-25 · 便利贴 E2E 环境的坑：launcher 模块缓存 / 便签偏好残留 / 合成点击瞬移 / 截图色彩配置

- Symptom: 四个互不相干的现象——(a) 改了辅助模块里的函数并拷到测试机，跑起来仍报 `ImportError: cannot import name`；(b) 一启动就恢复出 7 张叠在一起的便签，探针全程在操作被盖住的窗口，选色全部"失败"；(c) 真点击打开菜单后，再点菜单项选不中；(d) 像素量里青色色环量到 0，其余五色正常。
- Root cause:
  1. `gui_smoke_launcher` 是**常驻进程**：driver 文件本身每次用 `spec_from_file_location` 重新加载，但 driver 里 `import` 的辅助模块留在它的 `sys.modules` 缓存里，下次运行直接复用旧模块对象。
  2. 便签数据存在 dev 变体 UserDefaults 的 `StickyNotes` 里；提交脚本只重建隔离数据库，不清偏好。前几轮探针各建过一张便签，全部跨运行残留。
  3. 合成点击是"瞬移"：没有 `mouseMoved` 事件，菜单高亮不跟着走，随后的点击落空、把菜单点没了。
  4. `screencapture` 出的 PNG 带显示器 ICC 配置，读到的色值整体漂移（青色的红通道实测 123，色板是 88），±18 的逐通道容差不够。
- Fix / Prevention:
  1. 探针类 driver 在 import 前 `sys.modules.pop("sticky_full_e2e_driver", None)`；driver 必须暴露 `main()`（launcher 调 `module.main`）。
  2. `submit_generic.sh` 每次开跑前（App 没在运行时）重置 `StickyNotes` / `stickyNoteShortcut` / `stickyNoteShortcutFlags` / `stickyNoteDefaultColor`；`QN_KEEP_ROOT=1` 的回退验证不动它们。
  3. 点菜单项之前先发 `mouseMoved` 到目标位置。
  4. 判据不比色值：比"通道大小关系"（哪些通道最高、哪些最低）+ 饱和度 + 亮度。
  5. 另两个小的：菜单跟踪模式下连按 ESC 关不干净（状态栏菜单高亮卡住、面板打不开），点一下空桌面最稳；迁移验证里读 schema 要轮询（App 做迁移比 driver 的第一次查询晚，固定先读一次会误报"没有底色列"）。
- Evidence: 同上目录；`submit_generic.sh` / `run_driver.sh` 的注释里有对应说明。

## 2026-11-27 · screenshot-toolbar 用例自最早基线起一直在空转：蓝钮认错、坐标差 2 倍、ESC 到不了应用

- Symptom: 套件 9/9 PASS，但取证里"默认态"和"点文字组后"两张阶段截图字节相同（md5 一致）。逐项复核后是三处问题叠在一起，`1.2.0-1b95ec15` 到 `1.2.0-b5506c29` 每一轮的结论都是同一句"默认带右端 1168→撑开 1168 均屏内"。
- Root cause:
  1. `decode` 的蓝色阈值 `b > 185` 恰好漏掉选中工具组的高亮（`themeOverlaySelected` 实测 (60,89,184)），蓝簇只剩主栏右侧的蓝色钉图钮；"点文字组（蓝钮 + 76pt）"于是点在复制和录制之间。
  2. cua 桌面坐标的单位是主显示器的**原生像素**（测试机 Retina：2880px / 1440pt = 2），脚本按旧的 `1366 / 1440` 换算，拖拽和点击的落点只有预期的一半——"贴右缘的选区"一直拖在屏幕中间（实测发 (1117,285)→(1326,455)，落在逻辑 (558,143)→(662,226)）。cua 自己的回执写得很清楚：`desktop-pixel (1440,1074) → screen-point (720,537)`。
  3. 冒烟环境里键盘事件到不了应用：测试机 11-25 以来每轮冒烟的应用日志都是"截图会话开始 1 次、结束 0 次"，`cliclick kp:esc` 从没关掉过会话，一直靠 cleanup 结束进程。**截图遮罩的键盘链路（ESC / ⌘C）至今没有任何 UI 覆盖。**
  4. 暗带右端量到的是工具栏背后深色窗口的边缘（1168 = "闪记"窗口的右缘），和主栏无关，"均屏内"的断言恒真。
- Fix / Prevention:
  - 蓝阈值按实测色重定（`b > 160 and r < 80 and 70 < g < 150`）；坐标换成 `_cua_px_per_pt()`（读主显示器显示模式的像素宽 / 点宽）。
  - 找工具栏不再靠红簇配对：候选蓝簇里，"录制钮在高亮右侧 534pt（默认态）或 692pt（变宽后）"且图上颜色对得上的才算数。录制钮直接比色、不走聚类——主栏压在橙红色壁纸上时，录制钮会和壁纸连成一簇被整簇丢弃。
  - 用例改成四阶段：右缘选区点文字组（贴边让位 234pt）、屏幕中间选区点文字组（不允许位移）。断言"换工具后选中高亮还在点击处"，这才是"主栏左缘锚定"的像素证据；中间选区那一段才能区分旧行为"重新居中"（高亮会左移 117pt）。
  - 结束会话走鼠标点「复制」（录制钮左侧 45pt），不依赖 ESC。套件版本升到 1.2.1。
  - 冒烟里凡是"两张阶段截图字节相同"都要当异常查，不能只看 PASS。
- Evidence: 测试机手工运行 `ui-20261127-061015-75b51750` / `ui-20261127-061438-75b51750`（连过两轮，数值逐位一致）：右缘 874→640（预期 641）、居中 370→370；应用日志里两个会话都有"截图会话结束"。四张阶段截图逐张看过：中间选区下主栏左缘不动，颜色 + 尺寸控件从右侧长出。

## 2026-11-28 · launch/settings 用例空转修复：设置是 overlay 不是窗口、AX 菜单关不掉、CGWindowList 迟滞

- Version / Commit / Run: ci/smoke-visible-assertions @ be80b80；测试机 lab run `ui-20261128-005849-be80b806`（9/9 PASS）+ 红证 `red-090311-a/b`、`red-proof-090227`
- Symptom: settings 用例 PASS 但基线截图里是启动器面板（从未打开过设置）；launch PASS 的截图里可以什么面板都没有。
- Root cause / 通道事实（xyz-mac，a4911402 产物实测）:
  1. **设置是主面板内的 overlay**（FloatingRootView 换内容），窗口始终 520x640——"找到窗口"永远为真，证明不了设置打开过；必须断言内容（头部 `偏好设置` 静态文本、Tab 按钮、每 Tab 独有的内容标记）。
  2. **Tab 按钮暴露 AXDescription 而非 AXTitle**；关闭钮是 `chevron left`（Lucide 图标 desc）；面板头部齿轮 desc=`settings`（showSettings 的 toggle，可当关闭 fallback）。
  3. **上一轮用例遗留的启动器/剪贴板快速面板会盖住主面板**（全套件顺序里 settings 在 launcher 之后）；快速面板失焦即收起，点一下空桌面让位即可，主面板不会因失焦收起（基线截图里 Finder 前台时面板一直在）。
  4. **AX 打开的状态栏瞬态菜单关不掉**：对菜单栏 extra 再 AXPress 一次并不总是收起（实测 `close_status_menu` 返回 False，菜单留到了 flash-notes 截图里）；无害（后续 clipboard 复用同一菜单反而成功），但截图里有菜单——凡断言"面板可见"的截图先看有没有无关 UI 叠加。
  5. **CGWindowList 对刚启动/刚唤醒的面板有迟滞**：launch 时 AXWindows 已报 520x640，CGWindowList 只有状态图标（34x24），几秒后才收录；窗口断言双通道轮询（CG 优先、AX 兜底）。
  6. **手动经 launcher 队列跑 driver 必须预写 `run/manifest.json`（至少 storage_root）**，否则 `ensure_manifest` 兜底到 `/tmp/quitenote-ui-manual`，launch 用例败在存储检查（红证第一轮就是这么红错地方的）。
- Fix / Prevention:
  - launch：双通道轮询 8s 找 480-560x600-680 窗口 + `status_menu_item("剪贴板历史")` 只发现不按压；`status_menu_item` 改成"先读下拉，已开就不再按 extra"（避免把菜单按关）。
  - settings：状态栏菜单打开 → 头部/Tab/尺寸三断言 → AXPress `剪贴板` Tab → 内容标记（`启用剪贴板历史` 出现且 `AI 自动提炼…` 消失）→ `chevron left` 关闭 → overlay 消失断言（齿轮 fallback）。只看不改，不碰任何开关。
  - screenshot-toolbar：`_snap_overlay` 把归一化帧落盘 `screenshots/screenshot-toolbar-frame-<阶段>-<ts>.png`，`_annotate_toolbar_frame` 画框标数（PIL 默认字体没有 CJK，label 只用 ASCII）。
  - 新断言一律先红后绿：坏样本单测（错误尺寸区间、不含目标的窗口列表、无标记的树、notes 视图树）+ 测试机 sabotage 红跑（改坏 `MAIN_PANEL_WIDTH_RANGE` → settings 红 "panel=None"；改坏 `CLIPBOARD_TAB_MARKER` → 见下轮记录）。
- Evidence: 测试机 `~/qn-smoke-lab/tools/ui-smoke/runs/ui-20261128-005849-be80b806/`（report 9/9、settings 截图 = 偏好设置 overlay + 剪贴板 Tab 选中、四张带标注的工具栏帧）；红证 `/Users/xyz/QuitenoteUITest/runs/red-proof-090227/`（settings FAIL: header=True panel=None）。

## 2026-11-28 · 更新圆环 E2E：unzip 掉 AppleDouble 破坏 seal、Sparkle 错误弹窗不进 AXWindows、无签名 appcast 在解压阶段才失败

- Version / Commit / Run: feat/update-progress-badge @ e80daba（产物 = PR merge commit 28f99d16，` QuiteNoteDev-28f99d16-universal.zip`）；测试机三轮手工 driver，run-20261128-112835 / -113157 / -113426（归档 `~/.agents/projects/quite-note/e2e-update/`）
- Symptom: ① CI 产物 zip 解压后 `codesign --deep --strict` 报 "unsealed contents present in the root directory of an embedded framework / sealed resource is missing"，看似包坏了；② 验证"下载结束 Sparkle 显示什么"时，错误 alert 在像素里已在屏（整屏截图可见 "An er…" 片段），driver 按 pid 轮询 AXWindows 却连续 25s 抓不到任何窗口，launcher 随即 SIGTERM 把 alert 带走；③ appcast item 不写 `sparkle:edSignature`，预期"下载前被拒"或"下载完报签名错误"，实际日志里迟迟没有 abort。
- Root cause / 通道事实:
  1. `unzip` 解压 macOS zip 会在包里落 AppleDouble `._*` 文件，它们不在代码签名的 resource seal 里 → seal 校验失败。**不是包坏**：`find "<App>.app" -name "._*" -delete` 后 `codesign --deep --strict` 通过。`tar -cf - | ssh … tar -xf -`（deploy.sh 老路）不会产生这些文件。
  2. Sparkle 2.10 的 post-download 结果 alert（NSAlert）**不出现在应用元素的 AXWindows 列表里**（25s × 17 次轮询皆空，主面板同时在列表里作对照），但三条替代通道全部可用：`AXFocusedWindow` / `AXMainWindow` 属性能取到窗口元素（可 walk 出按钮和静态文本全文）；`CGWindowListCopyWindowInfo` 按 owner pid 能看到 frame（含 layer）；`AXUIElementCopyElementAtPosition` 打在 CG frame 中心也能命中窗口元素。**只轮询 AXWindows 会把 Sparkle 的结果弹窗整个漏掉。**
  3. 无签名 item：Sparkle 2.10 **不在下载前拒绝**，12MB 完整下载完才失败；签名校验回退到 "Apple Code Signing 等价"路径，要先解开归档，所以报错落在解压："An error occurred while extracting the archive. Please try again later."（alert 标题 "Update Error!"，唯一按钮 "Cancel Update"）。且 `updater:didAbortWithError:` 的 NSLog 比 alert 在屏**晚约 40s**（alert 11:35:03 已在屏，`[Sparkle] 检查中止` 11:35:45.373）——"还没有 abort 日志"不等于"没有出错"。
  4. 时序：Sparkle 下载进度窗口关闭后，错误 alert 约 1~2s 才出现；driver 若在"窗口全消失"时就收尾，launcher 会 SIGTERM 掉 App 把 alert 带走（第一轮就是这样错过 C 的）。要给下载结束后的结果窗口留 ≥25s 的观察窗。
- Fix / Prevention:
  - 解压 CI zip 后（或部署前）一律 `find "<App>.app" -name "._*" -delete`，再 `codesign --deep --strict` 复验；校验完比二进制 SHA-256（本次 `032858422cca…`），别拿"codesign 过"判断是不是新包（旧包签名同样有效）。
  - 检测宿主进程内的系统弹窗（Sparkle/NSAlert 等）用三通道合并：AXWindows + `AXFocusedWindow`/`AXMainWindow` + CGWindowList(按 pid)，按 frame 去重；读弹窗内容优先 focused window 的子树（按钮 AXTitle、静态文本 AXValue），比截屏可靠且不受遮挡影响（本次 alert 大半被 520x640 主面板盖住，全文是 AX 读出来的）。
  - 更新类 E2E 的本地源不需要签名也不会被提前拒——流程能完整走到下载，正好适合验证下载 UI；失败断言别盯着"签名"字样，实际报 extraction。
  - driver 侦测"下载结束"后必须继续轮询结果窗口（本driver：最长 25s、每 1.5s 一帧），确认 alert 处理完（AXPress 其按钮）再收尾，避免 launcher 的 SIGTERM 抢在取证前面。
- Evidence: `~/.agents/projects/quite-note/e2e-update/`（README 有三轮时间线与清理清单；screenshots/2026-11-28-run3/ 有 baseline 无按钮 → 蓝色上箭头 → 圆环 20/45/70/95% → Update Error! alert → 关闭后回 idle 的全套裁片与整屏，及 driver/app/server 日志）

## 2026-12-03 · 手工冒烟把测试机上的微信聊天窗口拍进了证据；占用闸门只放在 workflow 里拦不住手工跑

- Version / Commit / Run: xyz-mac lab（`~/qn-lab`，产物 `QuiteNoteDev-125b51a6-universal.zip`）run `ui-20261203-03*` 三轮，当时测试机有人开着微信聊天
- Symptom: 冒烟报告 PASS、截图里是别人的聊天窗口；整屏截图作为证据会上传到公开仓库。此前只把「有人在用就不跑」写成 `ui-smoke.yml` 的一步，手工在 lab 里跑 `run_ui_smoke.sh` 根本不经过它
- Root cause: 闸门放错层——冒烟的入口是脚本不是 workflow。另外判断「有人在用」不能只看前台应用（人离开后前台停在微信是常态），要三路信号：IOHIDSystem 的 `HIDIdleTime`（最近 120 秒有键鼠输入）+ `CGWindowList` 层 0 的非基础设施窗口 + 前台应用（只作补充说明）
- Fix / Prevention:
  - `tools/ui-smoke/check_host_idle.py`（纯函数 `decide`，15 条单测、三组变异红跑）写进 `run_ui_smoke.sh` 开头，`--dry-run` 以外一律先过闸；拿不到键鼠空闲时间 / 枚举不了窗口按占用处理（退出 3 = BLOCKED）。workflow 里那一步保留（更早失败、`::error` 带重跑命令）
  - 涉隐私的截图当场删（测试机 `~/qn-lab/tools/ui-smoke/runs/ui-*`、`/tmp/quitenote-ui-smoke/ui-*` 和本地 /tmp），没有上传
  - 2026-12-03 补：系统弹窗（TCC 麦克风授权框）挂在层 8，按「层 0」过滤漏掉了——它在屏上挂了 14 分钟、跨了两轮冒烟，截图里全有它。`UserNotificationCenter` / `CoreServicesUIAgent` 的窗口现在任何层都算占用且不能白名单
  - 坑：冒烟自己的合成输入也会重置 `HIDIdleTime`，刚跑完一轮的 2 分钟内重跑会被自己拦。CI 的测试机 runner 是串行的，两轮冒烟背靠背时第二轮必被误拦 → `run_ui_smoke.sh` 把每轮 `[开始, 结束]` 写进 `/tmp/quitenote-ui-smoke/last-run.json`，闸门只把落在这个窗口（+2 秒）内的输入当成上一轮自己的
- Evidence: 闸门在 lab 真实流程里的输出 `测试机空闲：前台=访达 键鼠空闲=160s 屏幕上没有别的应用窗口`（run `ui-20261203-041441`，9/9）；红跑时 `{"free": false, …, "reasons": ["39 秒前还有键鼠输入"]}`

## 2026-12-03 · 启动器「能搜索」第一版假绿：底栏「QuiteNote · 0 个应用」命中了「含 quite」，截图里还在转圈

- Version / Commit / Run: suite 1.5.0 开发中，lab run `ui-20261203-035847-125b51a6`（PASS 但截图是「正在扫描应用目录…」）
- Symptom: 断言写的是「面板里有文字含查询词」且排除搜索框，report 写 `search quite → 1 result text(s): QuiteNote · 0 个应用`，看截图才发现结果区是空的；接着改判据后又全部 FAIL：`panel nodes: (面板窗口不在 AX 树里…)`
- Root cause:
  1. 底栏统计 `QuiteNote · N 个应用` 也含查询词，"文字含 quite"证明不了出了结果
  2. 启动器面板高度随内容自适应：扫描中 ≈ 300+，两条搜索结果只有 **220**；旧区间 300-800 把结果态筛掉了，于是「结果一出来」反而找不到面板（探针逐秒 dump 实锤：t=0 扫描中 15 节点，t=1 起 `AXDialog:(400,168,640,220)`）
  3. 结果态下面板在 `AXWindows` 里（AXDialog），命中测试兜底只是兜底；冷缓存约 2.4 s 出结果，热缓存 0.2 s
- Fix / Prevention: 结果行必须出现被测应用自己的名字（`Quite Note Dev`），且面板里不再有「正在扫描」；面板尺寸区间改 `620-660 x 150-800`；最长等 10 s；失败信息带全部节点和窗口尺寸。红跑：查询词改成 `zzqqxx` → FAIL 并列出「没有找到匹配 "zzqqxx" 的应用」
- Evidence: lab run `ui-20261203-041057` / `-041441` 的 `launcher-*.png` = 「搜索结果 2 个应用：Quite Note Dev / QuickTime Player」

## 2026-12-03 · `$VAR（`：macOS 自带 bash 3.2 在 UTF-8 locale 下把全角括号当成变量名的一部分

- Symptom: `pages.yml` 的 Locate 步骤本地原样执行时报 `line 16: RUN_ID（: unbound variable`（`set -u` 下直接失败）；`build-app.sh` 里 `（MD5: $SOURCE_HASH）` 不报错，但打印出来 MD5 是空的、全角括号变成乱码
- Root cause: `/bin/bash` 3.2.57 把 ≥ 0x80 的字节当作合法变量名字符（`legal_variable_char`），`LC_ALL=C` 时正常、`en_US.UTF-8` / `zh_CN.UTF-8` 时都吞；zsh 和 Linux 上的 bash 5 没这个问题（CI 上同一行跑过），所以只有本机复跑 workflow run 段时才炸
- Fix / Prevention: 变量后面紧跟非 ASCII 字符（中文、全角标点）一律写 `${VAR}`；已修 `pages.yml` 1 处、`build-app.sh` 3 处。写 workflow 的 run 段时中文提示里的变量都加花括号
- Evidence: `LC_ALL=en_US.UTF-8 /bin/bash -c 'X=abc; echo "（MD5: $X），"'` → `（MD5: <乱码>，`；加花括号后原样打印

## 2026-12-05 · 悬停说明冒烟（套件 1.6.0）：状态菜单吞悬停事件、按钮的 AX 范围并进了说明卡、通知中心的提醒挂屏而闸门没拦

- Version / Commit / Run: feat/sidebar-hover-label @ 1e200fd → 25a5f43；测试机手工 run（经 `gui_smoke_launcher` 队列提交 driver）`/tmp/qn-sidebar-hover/runs/{probe,red-old,green-new,green3,axprobe2,selected}`
- Symptom:
  1. 状态菜单开着时，真鼠标停在左侧栏图标上，高亮和悬停说明都不出来；
  2. `sidebar filter button '筛选纯文本' is not inside the left column: frame=[670, 118, 183.7, 46]`——按钮的无障碍范围宽 184pt；
  3. 四轮手工冒烟的每张截图右上角都有一条「后台项目已添加」的提醒，占用闸门一直报空闲。
- Root cause / 通道事实（xyz-mac 实测）:
  1. launch 用例把状态菜单留在展开状态（见 11-28 条第 4 点）；**菜单开着时菜单跟踪循环吃掉悬停事件**。对菜单栏 extra 再 AXPress 收不掉菜单，但**点一下空桌面（x=40、屏幕中线）能收掉**——顺带让 Dev App 退到后台，而 `onHover` 在 App 处于后台时照常触发，这正是用户日常悬停面板的状态。
  2. `.accessibilityLabel` 写在 `.background { 说明卡 }` 之后时，按钮这个无障碍元素的范围 = 图标 ∪ 右侧的说明卡（卡片 `accessibilityHidden` / opacity 0 时也照样并进去）。顺序调过来（先 `accessibilityLabel` 再 `.background`）范围就只在图标上：未悬停 20×20、悬停时 41.8×41.8（高亮底）。冒烟的悬停点因此不能取 AX 范围的中心（那落在记录列表上），取侧边栏的水平中心。
  3. 通知中心的横幅 / 提醒画在一块整屏透明画布上（层 23）；提醒在屏时画布出现在 `kCGWindowListOptionOnScreenOnly` 列表里（owner 名随系统语言变，中文系统是「通知中心」），关掉后就不在屏。闸门原来只看层 0。
  4. 旧包（f1fbac9c）上系统 `.help` tooltip 其实会出：0.4s 没有、2.5s 有（CGWindowList 多一个 103 层的 57×18pt 小窗，贴在光标下方）。慢 + 小，用户一直没注意到——不是不工作。
- Fix / Prevention:
  - flash-notes：先点空桌面收菜单（AX 轮询确认下拉消失，3 秒没收掉就报错），再逐个图标悬停；悬停点 = `sidebar_filter_geometry()`（侧边栏水平中心 + 按钮垂直中心）。
  - `check_host_idle.py`：`BANNER_OWNERS = {"NotificationCenter", "通知中心"}` 的窗口不分层、只要在屏就算占用。真机红证：`osascript -e 'display notification …'` 的横幅在屏时闸门输出 `通知中心的通知横幅（1 个）`，横幅自动消失后不再计。
  - 提醒挂住了的关法（三步实测）：提醒节点上的自定义动作按不动（`AXUIElementCopyActionNames` 给出的是 `"Name:关闭\nTarget:0x0\nSelector:(null)"` 整串，返回 -1）；悬停后露出的 `AXButton:关闭` 的 AXPress 同样返回 -1；**真鼠标点「关闭」才行**——指针先挪开再停进横幅（原地不动不触发悬停），按钮的 AX 帧不一定拿得到，拿不到就点横幅左上角 (x+4.5, y+4)。别点正文，会打开「登录项」系统设置。脚本：`~/.agents/projects/quite-note/e2e-sticky/dismiss_notification.py`。
  - 这条提醒的来源是 `com.quitenote.runner-proxy-watch`（`/bin/zsh` 起的 LaunchAgent）：macOS 13 把新登记的后台项目报成「“zsh”是可在后台运行的项目」。
  - 手工经 launcher 队列连跑：手工提交脚本不写 `last-run.json`，上一轮的合成输入会让闸门拦 2 分钟（等就行，别伪造标记）；按名字 `import computer_use_smoke` 会拿到 launcher 缓存的旧模块（`sys.modules.pop` + 把自己的目录插到 `sys.path` 最前）；driver 刚启动时面板可能还没进 CGWindowList / AXWindows，要先轮询。
- Evidence: `probe-report.json`（tooltip 窗口 0.4s 无 / 2.5s 有；七颗按钮 20×20、间距 48）；`red-old`（flash-notes FAIL：`not in AX tree`）；`green3`（7/7，像素采样 6669–7337，八张截图逐张看过）；`axprobe2`（按钮范围 20×20、悬停 41.8×41.8，说明卡三段文字 x=728 起）；`selected`（点一下「截图」后卡片显示「已筛选 · 再点取消」、按钮名变「取消筛选截图」）

## 2026-12-05 · 会话放回冒烟（套件 1.7.0）的绿证四连坑：runner 下载断流、并行任务撞闸门、后台浮球第一下点击被吃、占用闸门自测读了真记录

- Version / Commit / Run: fix/floating-ball-restore-after-screenshot @ 4d8548f → cad4958；UI Smoke run 47498425970（attempt 1–3）、47506727200（cad4958，PASS）；红证 run 47498354367（`ci/red-proof` @ 6fb2771，FAIL 于 panel-1）；测试机 lab run `lab-20261205-174428` / `-174734`（探针 `ball_click_probe.py`）、`lab-20261205-175037`（修后 `screenshot-toolbar` PASS）
- Symptom:
  1. attempt 1 死在 Set up job：`Failed to download archive 'https://codeload.github.com/actions/download-artifact/…' after 3 attempts`（每次 `Error while copying content to a stream`）
  2. attempt 2 被占用闸门拒：`34 秒前还有键鼠输入`——并行的可行性验证任务在闸门判空闲后不到 30 秒提交了 driver
  3. attempt 3 真跑了：panel-1 / panel-2 / ball-1 三层放回断言全过，挂在收尾 `收尾展开浮球失败: 点浮球中心后主面板没有回来; cgwindows=[… 80x80 …]`
  4. 同一天 PR #50 的冒烟 job 紧跟在本 PR 的冒烟后面跑，「Test screenshot evidence tooling」判 `test_idle_seconds_flag_is_honoured … AssertionError: 0 != 3`
- Root cause:
  1. 测试机 runner 走开发机 Clash（`192.168.0.4:7890`）下载 action；开发机负载上百时（当天 1 分钟负载到过 207）流会断。纯基础设施。
  2. 「闸门判空闲」只说明此刻没人用；两条任务各自看到空闲就动手，30 秒后就在同一块屏幕上合成输入。
  3. **后台浮球的第一下点击只激活 App**（macOS 13 实测）：浮球在后台时（App 不在前台、窗口非 key——平时就是这样用它的）cua 瞬移到球心立刻点 → 球 2.5 秒不动；原地再点 → 4~5ms 展开；指针停 0.8 秒（悬停 300ms 自动聚焦之后）再点 → 4ms 展开。平时状态和截图会话刚结束两种状态结果相同，所以和修复无关。这个收尾步骤此前从没在 CI 里被执行到（红证在 panel-1 就失败，绿证前三次都没真跑起来）。
  4. `check_host_idle.main()` 读机器上真实的 `last-run.json`，而 `test_check_host_idle._main` 只 mock 了前台 / 空闲秒数 / 外来窗口，没 mock `last_run_window`：上一轮冒烟刚结束不到 200 秒时，「200 秒前的输入」落在上一轮的时间窗里，被当成它自己的合成输入忽略 → 期望 3 得到 0。开发机上没有这份记录，本地永远绿。
- Fix / Prevention:
  1. 基础设施红：`gh run rerun <id> --failed`（复用 Dev 产物），别动代码。
  2. 并行任务共用测试机由主任务排程：一个任务在用，另一个只许等 `Runner.Worker` 为空 **且** 主任务发话。
  3. `_expand_ball` 先 `_move_cursor` 到球心、停 `BALL_EXPAND_HOVER_SECONDS`（0.8）再点；`test_ball_expand_hovers_before_it_clicks` 钉住顺序、落点、间隔（先点后移 / 只停 0.2 秒都会红）。产品侧待办：让后台浮球接受第一下点击（`acceptsFirstMouse`）。
  4. `_main` 默认把 `last_run_window` 隔离成 None（要测记录的逻辑显式传 `own_run`），新增回归用例「机器上有一份盖住 200 秒前的记录也不许读」（去掉隔离它就以 `0 != 3` 失败）；`main()` 按模块变量查记录路径，测试才能把它指到临时文件。
  5. 新加的冒烟步骤要先把「能走到它」的包真跑一遍：lab 里用 CI 产物跑单个用例（`submit_smoke.sh <run> <storage> "<app>" <driver> full <用例>`），对坏包看红、对好包看绿。CI 产物在测试机 `~/QuitenoteUITest/artifacts/QuiteNoteDev-<sha8>-universal.zip`——**PR 的包按 PR 的 merge commit 命名**（`refs/pull/N/merge`），不是分支头。
- Evidence: run 47498425970 各 attempt 的 job 日志；探针两轮 `PROBE` 行（A-instant expanded=False 2510~2524ms → A2/B expanded=True 4~5ms）；`/tmp/quitenote-ui-smoke/ui-20261205-100423-98e7d411/Logs/app-2026-12-05.log`（cad4958 那轮：三次放回同 frame、前台 `activatePreviousApp → com.apple.finder`、0 条 `[Hang]` / `[ERROR]`）；run 47506825070 的工具自测日志

## 2026-12-05 · `test_evidence.py` 直接运行时后 14 个用例静默不跑：`__main__` 块后面又加了测试类

- Version / Commit / Run: main @ 71e5ee0（来自 6fb2771，套件 1.7.0）；本地复跑，不涉及测试机
- Symptom: `python3 tools/ui-smoke/test_evidence.py` → `Ran 24 tests … OK`；`python3 -m unittest discover -s tools/ui-smoke -p 'test_*.py'` → 38 个
- Root cause: 6fb2771 把 `ScreenshotRestoreAssertionTests` 加在 `if __name__ == "__main__": unittest.main()` 之后。脚本模式走到那里就收工，后面的类还没定义；CI 用的是 `unittest discover`（导入模块，不执行 `__main__` 块）所以一直是绿的——换一种跑法就空转
- Fix / Prevention: `__main__` 块挪回文件末尾；钉子 `test_main_block_is_last_so_script_mode_runs_every_test`（块后面再出现 class / def 就红，已实测）。给这个文件加测试类一律加在 `__main__` 块之前
- Evidence: 改前脚本模式 24 个 / discover 38 个；改后 39 / 39

## 2026-12-06 · 冒烟报告里的 `(cleared)` 不属实：AX 写值返回成功、SwiftUI 搜索框没变；同一张截图的提示条我还把小字看错了

- Version / Commit / Run: main @ 7dc9a53（run 47532910363，`ui-20261205-150841-7dc9a538`）和 v1.10.0 发版提交 e54df6e（run 47540168245，`ui-20261205-161123-e54df6ee`），两轮都是 11/11 PASS；修法 PR #58
- Symptom:
  1. 报告写 `quitenote://search → query in the main search field (cleared)`，我把「事后已清空」抄进了归档行和汇报。实际 `QNUI_SMOKE_URL_SCHEME` 从那一步起一直留在搜索框里，直到本轮结束——`quick-entry`、`screenshot-toolbar` 各帧、`cleanup` 截图里都是它。
  2. 归档行里写「`quick-entry-saved` 右上角有一条『已复制到剪贴板』提示，哪一步触发的没查清」。实际那一条是「✓ 已自动创建新记录」。
- Root cause:
  1. `driver.set_value(ref, "")`（`AXUIElementSetAttributeValue(kAXValueAttribute)`）返回成功，界面没变。为什么没变没查（推测和焦点有关：写入时搜索框是不是第一响应者没量过）。脚本调完就按「调过」写成 cleared——报告里的这个词是「我调了 set_value」，不是「字段真的是空的」。两轮 88 张截图我「逐张看过」，但没注意搜索框里的残词：断言都过，眼睛只看了断言关心的区域。
  2. 提示条那句话是看 2000 px 宽的预览图读出来的（绿底白字缩到十几像素高），没有回到原图（2880×1800）裁切确认。裁切放大后两轮都是「✓ 已自动创建新记录」——`RecordStore` 建记录后发的 success 提示，根本没有「不明触发」这回事。
- Fix / Prevention:
  1. 清空改成回读后再报：值不再等于 token 才写 `cleared`，否则写 `left as is (the field still holds the query)`（`clear_search_field`；自测 `test_search_field_clear.py`，坏样本就是「写入成功但界面没变」；去掉回读会红）。**搜索框本身还是清不掉**——截图里搜索框右侧有系统自带的清除钮，下一步改成按它。
  1b. **回读的位置也错过一次（PR #58 头 `174bce89`，run 47548006935）**：写完 0.3 秒就回读，读到的是空的，报告写 `(cleared)`；同一轮几秒后的 `quick-entry-1796498163.png` 里搜索词又在了——AX 写入让搜索框空了一下，SwiftUI 下一轮重绘把它画了回去。所以回读放在设置页开完关完之后（`search_field_clear_outcome`），自测的坏样本二就是「写完为空、随后搜索词回来」。头 `c1f2763` 的冒烟（run 47560237481）报告写 `left as is`，截图对得上。**「读一下」不等于「验证过」：还要想清楚读完之后界面会不会再变。**（账本 ERR-20261206-011）
  2. 报告里的事实性措辞（cleared / removed / closed）必须来自回读。要写进归档行 / 汇报的「截图里看到什么」，凡是小字（提示条、菜单项、状态栏），回到原分辨率裁切放大再确认（`sips -c <高> <宽> --cropOffset <y> <x>`），缩略图只用来看构图。
  3. 从这台开发机下载 Actions 产物要走代理：2026-12-06 00:37 直连 `gh run download`（153 MB）约 1 MB/分钟，加 `HTTPS_PROXY=http://192.168.0.29:7891` 后 27 秒下完。要读 App 日志 / 原图时别硬等直连。
- Evidence: 两轮的 `quick-entry-saved` 裁切图；`screenshot-toolbar-restore-expanded.png`（搜索框里是 token、右侧有清除钮）；PR #58 的红证输出（`'cleared' != 'left as is (the field still holds the query)'`）；账本 ERR-20261206-002 / LRN-20261206-002

## 2026-12-06 · 我在测试机上手动跑探针的那一小时：三个 CI 冒烟被占用闸门拒掉，还把别人的 Chrome 当成自己起的杀了

- Version / Commit / Run: PR #58 头 `2600e99`（run 47548006935）、PR #60 头 `6ca9209`（run 47548517519）、PR #57 头 `6ade752`（run 47547842061）；三个冒烟 job 都失败在 `Refuse to run while the test Mac is in use`，重排后 heartbeat / testfix 两轮转绿
- Symptom:
  1. 01:55、01:58、02:03 落到测试机的三个冒烟 job 全部在占用闸门那一步退出。同一时段我正在测试机上跑「服务菜单」探针（r1–r16）。
  2. 01:44 我用 `pgrep -x "Google Chrome"` 找到两个进程逐个 SIGTERM，以为那是探针 r1 起的 Chrome。其中一个 PID 比当时的新进程小四万，是别人早就起着的。
- Root cause:
  1. **估算了队列时长就当成保证**。我看到冒烟的构建 job 还排在开发机上，判断「落到测试机至少 45 分钟后」，于是一直在测试机上做实验。实际构建比预想快；而 `submit_smoke.sh` 每次提交都会 `caffeinate -u -d`（闸门把算作用户活动），探针的窗口也在屏上——闸门必红。
  2. **占用闸门只看屏幕和键鼠**（`check_host_idle.py`），看不见无头浏览器、后台自动化和别的 ssh 会话。闸门通过只说明「没人在屏幕上」，不说明机器空着。当时另一个会话正经 ssh 在测试机上跑 `tools/scoop-figure-test.mjs` + 无头 Chrome，`~/browser-machine` 也在按需起带界面 Chrome。
  3. **按进程名找 PID 再杀，本质还是按名字杀**。探针的 Chrome 阶段收尾要「退掉自己起的 Chrome」，我的做法是按名字搜，没有「启动前记一份、收尾只动差集」。
  4. 拿 Chrome 当探针宿主：`open -a "Google Chrome"` / `activate` 会打到已经在跑的实例上（r1 在别人实例里开了窗、敲了字；r2 的 ⌘N 被别的 App 吃掉，那句话敲进了文本编辑的新文稿）。
- Fix / Prevention:
  1. 三个 run `gh run rerun --failed` 重排；测试机上的收尾（删探针建的 workflow、清手写的 pbs 偏好、关掉误建的文本编辑文稿）等 CI 冒烟清空后再做。
  2. `~/.agents/projects/quite-note/e2e-sticky/submit_smoke.sh` 的闸门加两道：测试机上还有**别的 ssh 会话**、或有 **Chrome 主进程**在跑，都不提交（确定这次的 driver 不碰 Chrome 时用 `QN_ALLOW_CHROME=1` 自己担保）；`QN_GATE_ONLY=1` 只过闸门。
  3. 新增 `submit_when_clear.sh`（开发机上跑）：等「UI Smoke」没有排队 / 在跑的 run——构建 job 还在开发机上排着时也算——再经 ssh 提交。
  4. 探针不再拿 Chrome 当宿主，改用「终端」（`.command` 脚本打印一行字再 sleep → ⌘A → 真鼠标右键，全程不敲键盘）。收尾要结束进程时，只动「启动前后 PID 差集」里的，并核对启动时间晚于自己的启动时刻。
  5. 动手前先读测试机的记忆 / 文档：Chrome 属于 browser-machine 这件事 12-05 就记下了，我没看。
- Evidence: 三个 job 的失败步骤日志（`check_host_idle.py --json` 之后紧跟 BLOCKED）；测试机上 Chrome 60125 的父进程是 `~/browser-machine/…/dist/machine/server.js`；账本 ERR-20261206-006 / 007、LRN-20261206-006；`~/.agents/projects/quite-note/e2e-sticky/README.md` 的 `batch2_native_probe.py` 行

## 2026-12-06 · 我把测试机的 pbs 偏好「原样写回」成了字符串：Chrome 崩 7 次、访达 1 次，主干冒烟里 Dev 包一开状态菜单就崩

- Version / Commit / Run: main @ db44b81（run 47565015883 第一次，`ui-20261205-203348-db44b812`；重跑 `ui-20261205-204046-db44b812` PASS）
- Symptom:
  1. `clipboard` 过了以后 `launcher` 报 `status menu dropdown did not open`，接着 `settings`（IndexError）、`quick-entry`（`windows=[]`）、`screenshot-toolbar`（主面板不可见）连着红——Dev 包已经不在了。
  2. App 自己的崩溃捕获：`NSInvalidArgumentException — -[__NSCFString objectForKey:]: unrecognized selector sent to instance`，栈在 `-_NSServiceEntry applyServicesPreferences:` → `getServiceEntries` → `+[NSSpellChecker sharedSpellChecker]` → 状态菜单弹出。
  3. 同一时段测试机上 Chrome 崩了 7 次（04:26:14–04:33:35，崩溃线程都在 `+[NSSpellChecker sharedSpellChecker]`，是别的会话的自动化在反复拉起）、访达崩了 1 次（04:34:39，主队列上的未捕获 Obj-C 异常，疑似同因）。
- Root cause:
  1. 为了拍「还没勾选」的设置页卡片，我把 pbs 偏好 `NSServicesStatus` 里 Dev App 那一条取出来、拍完写回。写回脚本备份时用了 `json.dump(value, default=str)`——字典不能 JSON 序列化，被转成了一段描述文本；还原时这段**文本**被当成值写了回去。
  2. AppKit 填「服务」菜单时对每一条调 `objectForKey:`，遇到字符串就抛异常；pbs 是全系统 App 共用的，所以崩的不只是被测包。
  3. 还原后的核对只比了键名（`sorted(after.keys())`），我据此报了「已原样还原」。
- Fix / Prevention:
  1. 用 CFPreferences + `NSNumber` 按原始类型（布尔 / 整数）写回，`defaults export pbs -` + plistlib 逐项核对类型，`pbs -flush`；`gh run rerun --failed` 只重跑冒烟 job，重跑 PASS。
  2. 第一次修又踩了一层：`defaults write … -dict-add "$KEY" "{ k = 1; }"` 这种旧式 plist 文本把 `1` 写成**字符串**，形状对了类型还是错的——布尔 / 整数别靠文本。
  3. 系统共用的偏好不为取证临时改，先找只读的办法（读偏好、`pbs -dump_plist`、看菜单项）。真要改：备份用 `defaults export <domain> -` 存 plist 文件，还原后逐项比**类型和值**；放行前让一个真实 App 把相关菜单打开一次。
  4. 冒烟里 App 一开状态菜单就崩、栈里有 `NSServiceEntry` / `objectForKey:`，先查 `defaults export pbs -` 的形状，别当成产品缺陷去追。
- Evidence: 这一轮运行目录里的 `Logs/crash-1796502868.log`；`~/Library/Logs/DiagnosticReports/.Google Chrome-2026-12-06-04{2614,2711,2928,3021,3054,3128,3335}.ips`、`Finder-2026-12-06-043444.ips`、`QuiteNoteDev-2026-12-06-043429.ips`；账本 ERR-20261206-015

## 2026-12-06 · 冒烟的中间快照抬头就是 PASS（9 / 11 被我当成了结论）

- Version / Commit / Run: main @ db44b81 重跑（run 47565015883，`ui-20261205-204046-db44b812`）
- Symptom: 04:42 我在 runner 工作目录读到 `report.md` 抬头 `Result: **PASS**`、表里 9 个用例，就报了「重跑 PASS」。那时 `screenshot-toolbar` 还在跑，最终报告 04:43 才齐（11 个用例，结论碰巧也是 PASS）。
- Root cause: `Run.write()` 每个用例跑完都重写 `report.md` / `report.json`，抬头按「目前已经跑过的」算——跑到一半永远是 PASS。`run_ui_smoke.sh` 开头写的 `Result: **RUNNING**` 被第一次重写盖掉了。我的记忆里还写着「run 一开始 1~2 分钟后就能读 report.md」。
- Fix / Prevention:
  1. `Run` 记下这一轮计划的用例数：没跑满之前抬头写 `Result: **IN PROGRESS**（已跑 N / 计划 M 个用例…）`，`report.json` 的 `status` 同样是 `IN PROGRESS`；driver 收尾把计划清掉，之后写出的才是结论（PR #60，`test_report_progress.py` 6 条；红证：只加参数不加逻辑时中间快照的抬头是 PASS）。
  2. 在测试机上直接读 runner 工作目录时：抬头不是结论就等 job 结束；或者数行数够不够计划用例数。
- Evidence: 04:42 读到的报告 9 行 / 2779 字节、04:43 的 11 行 / 3974 字节；`docs/ui-test-knowledge.md` 的「复查」一节补了这句

## 2026-12-06 · 单独跑 `quick-entry` 时 `quitenote://` 送不到；「滚进内容区」只看标题，拍到的是半张卡

- Version / Commit / Run: PR #60 分支头 `46fdbc9` → `374dec4`，测试机 lab r5 / r6 / r7（`launch + quick-entry`，仓库 driver）
- Symptom:
  1. r5：`quitenote://save: QNUI_SMOKE_URL_SCHEME not in the main panel AX tree within 6 s`，App 日志里没有收件行；失败帧里状态菜单开着。
  2. r6：用例绿了，`quick-entry-services-card` 那一帧只拍到「服务菜单要勾选一次」的标题和两行说明——状态标签、「打开系统设置」按钮、步骤都还在 footer 底下。而这一帧要留的证据就是那个状态。
- Root cause:
  1. `launch` 把状态菜单留着（报告里一直写着 "menu stays open; later suites tolerate it"）；`smoke_quick_entry` 开头只收启动器 / 剪贴板速查面板，不收状态菜单。菜单开着的时候交给 App 的地址没有送达（机制没有单独验证，现象是对照出来的：不收菜单红、收了绿）。全量顺序里 flash-notes 先点过空桌面，所以 CI 上一直是绿的，只有单独跑才撞得上。
  2. 第一版 `scroll_entry_into_view` 的停条件是「标题的 frame 落在内容区里」。卡片的内容都在标题下面，标题刚进来时卡片下半截还在 footer 底下。
- Fix / Prevention:
  1. `_close_status_menu(driver, reason)`：菜单开着就点一下空桌面（和悬停说明同一个点）并等它收掉；`quick-entry` 第一步调它，报告里如实写 `closed the status menu an earlier case left open`。`test_close_status_menu.py` 4 条。
  2. `scroll_entry_into_view` 多一个 `bottom()`（同一条内容里最下面要看见的元素）：标题和它都在内容区里才算到；页面滚不动（连续两轮位置不变）就停，按当时的位置判；一直取不到 `bottom` 就只按标题判断。`quick-entry` 传的是状态标签（没有标签时是同一行的按钮），滚完再核一次它的下沿。`test_scroll_into_view.py` 5 → 10 条；红证：旧逻辑在同一页面上 0 次滚动就返回，状态行下沿 772（内容区到 633）。
  3. r7 的帧是整张卡片：报告 `title y=413pt, status row bottom y=539pt`。**「元素进了内容区」要说清楚是元素的哪一部分**——要让人看见的东西是哪一行，就拿那一行做判据。
  4. lab 的占用闸门比项目的 CI 闸门严（多查别的 ssh 会话和 Chrome 进程）。用户的口径是「只有无头自动化在跑 = 测试机是空的」；确认邻居都是 `--headless`、屏幕上没有它们的窗口、这一次的 driver 不碰 Chrome 之后，用 `QN_ALLOW_SSH=1 QN_ALLOW_CHROME=1` 自己担保放行，别死等（这次为它等了 20 多分钟）。
- Evidence: lab r5 `quick-entry-1796503701.png`（菜单开着）、r6 `quick-entry-services-card-1796505362.png`（半张卡）、r7 `quick-entry-services-card-1796506210.png`（整张卡）

## 2026-12-06 · 系统权限弹窗挡住 CI 冒烟 4 个多小时：闸门拦得对，授权框不能替用户点

- Version / Commit / Run: main @ 943ce3f（run 47573838032；attempt 1 被拦，重排后 attempt 2 PASS）
- Symptom: 05:35 起测试机屏幕上挂着 universalAccessAuthWarn（「node 想要录制此电脑的屏幕和音频」，是别的会话的 node 进程申请屏幕录制触发的系统框，按钮「打开系统设置」「拒绝」）。落到测试机的冒烟 job 全部被占用闸门拦下（「屏幕上有别的应用的窗口」），`gh run rerun --failed` 也白排——弹窗一直在屏上。
- Root cause: 这台机器多方共用，任何进程第一次要屏幕录制都会弹这个框并挂在屏上；闸门只认「屏幕上有没有别的窗口」，分不清是授权框还是别人在用。
- Fix / Prevention:
  1. **授权框不替用户点**：给不给某个 node 进程录屏权是用户的决定，点「拒绝」会写进 TCC（要 `tccutil reset` 才能撤）。我在 09:23 前只做了只读查看（读窗口按钮和文字确认是什么框），然后等用户经屏幕共享（`vnc://192.168.0.9`）自己点了「拒绝」。
  2. 用户点掉后重跑也不是立即过：关弹窗那一下算键鼠输入，闸门有 120 秒冷却；接着屏幕上又留着微信窗口，继续拦。最终 09:48:55 三项全过（空闲 >120s、屏幕无别的窗口、runner 空闲）才重排成功。
  3. 排队等测试机的 watcher 用 `check_host_idle.py --json` 只读轮询即可，不用改闸门；被拦的 run 用 `gh run rerun <id> --failed`（复用 Dev 产物，只重跑冒烟 job）。
- Evidence: run 47573838032 attempt 1 的 job 日志（`foreign_windows: {universalAccessAuthWarn: 1}`，exit 3）；attempt 2 报告 `ui-20261206-014945-943ce3fa` PASS；弹窗文字经 AX 只读读取

## 2026-12-09 · 文字工具探针：在「全选的文字」上做合成点击，App 进了拖放跟踪会话（键盘 / 取证通道全哑）

- Version / Commit / Run: main 当时的 Dev 包（构建参数 `4f9ef609`）/ 手工探针 `screenshot_text_probe.py`，测试机 lab `red-a`
- Symptom: 旧文字工具里按回车（旧实现 = 整段全选）后用 cua 在选中的文字上点一下，之后 Esc ×6、⌘C 都关不掉截图会话；App 自己的 `UIEvidenceCaptureService` 不再回帧（`evidence frame not written`）；看门狗每秒照常 `orderFrontRegardless`（统一日志里 `order window` 一秒一条），文件日志里没有 `[Hang]`，下一阶段的状态菜单也打不开
- Root cause: **推断**（没抓到调用栈）：鼠标按在全选的文字上时 AppKit 会准备文字拖放，合成点击的按下 / 抬起之间让它进了拖放跟踪循环（eventTracking 一类的模式）——默认模式的定时器不跑、键盘事件不派发，`.common` 模式的看门狗定时器照跑，所以"活着但不响应"
- Fix: 探针 `finish()` 在键盘关不掉时用真鼠标点工具栏「复制」钮（一下点击就解开了跟踪循环）；会话已经关了的步骤不再请求取证帧
- Prevention: 要点进文字框之前先把选区收掉（按一下 →）；写探针时合成点击别落在"全选的文字"上
- Evidence: 测试机 `/tmp/qn-text-lab/runs/red-a`（易失）；`driver.stdout.log` 里 `SUMMARY {"caret": "closed-by-esc", "multiline": "STILL-OPEN", "keys": "STILL-OPEN"}`
- Status: open（根因是推断；真实用户的点击会不会踩到没验证）

## 2026-12-09 · 测试机上 `log` 不是 `/usr/bin/log`：zsh 内建同名，查统一日志连查三次都是 0 行

- Version / Commit / Run: 手工排查上一条时
- Symptom: `ssh xyz-mac 'log show --predicate …'` 连查三次都 0 行，换成不带条件、`--info --debug` 也是 0 行（stderr 被我丢了，看不到报错）
- Root cause: zsh 有内建命令 `log`（列登录用户），`log show …` 报 `too many arguments`
- Fix: 写全路径 `/usr/bin/log`
- Prevention: 远端 zsh 里调系统工具一律写全路径（`log` 这类有内建同名的）；排查用的查询命令不要把 stderr 丢掉——"查到 0 行"和"命令没跑成"要分得开
- Evidence: 同一条命令换成 `/usr/bin/log` 后正常返回（`process == "QuiteNoteDev"` + `subsystem == "com.quitenote.app"`）
- Status: fixed

## 2026-12-10 · 别的会话跑批结束后测试机「没人却被占」：Chrome 更新器的「已损坏」警告框关不完，加两条通知权限提示

- Version / Commit / Run: v1.13.0 发版后补跑冒烟时（main `127063e` 的 UI Smoke、发版轮的派发都被占用闸门拒）
- Symptom: `check_host_idle.py` 一直报「屏幕上有别的应用的窗口：通知中心的通知横幅（1 个）、CoreServicesUIAgent（1 个）」，可机器上键鼠空闲 11 个小时、别的会话的脚本进程全都退了。等待器 11:29 抓到闸门一次短暂放行去重跑冒烟，落到测试机时又被拒
- Root cause: 两样残留。① Chrome 当天 10:20 自动更新了 `GoogleUpdater`，系统在它拉起 `Helpers/launcher` 时弹「“GoogleUpdater”已损坏，无法打开」，十来个 Chrome 实例各排着一次请求——警告框点掉一个立刻来下一个（包的签名和公证其实是好的）；② 那个会话跑的带界面 App（`ego lite`）留下两条通知权限提示（允许 / 不允许）和一条「后台项目已添加」提醒，App 退出后不会自己收
- Fix: 用户批准后——把 `~/Library/Application Support/Google/GoogleUpdater` 挪到桌面备份，Chrome 两分钟后自己重建、不再弹；三条通知只做「关闭」（没有替它选允许或不允许）
- Prevention: 闸门报「有别的窗口」又明明没人时，先跑只读的 `~/.agents/projects/quite-note/e2e-sticky/dump_foreign_windows.py` 看清是什么，再分「谁的 / 是不是权限提示 / 会不会自己消失」；带允许 / 不允许的问用户，不替点。警告框点掉一个来一个时别硬点：`/usr/bin/log show --last 10m --predicate 'eventMessage CONTAINS "Security policy would not allow process"'` 看被拒绝的是哪个文件、谁在排队，把源头挪走再点。等待脚本要求闸门连续 2 分钟放行才触发
- Evidence: issue #192；清理前后 `check_host_idle.py` 的输出；`dump_foreign_windows.py` 的两份窗口清单
- Status: fixed

## 2026-12-11 · 验「默认下载目录」时探针 driver 去列 ~/Downloads：系统给 launcher 弹授权框，launcher 整个卡死

- Version / Commit / Run: 录屏改造最终树的 Dev 包（`app-d84a54a1`），批 b12（`firstrun`）
- Symptom: driver 停在「clock window shown」之后不再输出，launcher（所有冒烟和探针的执行器）6 分钟不接活；屏幕上有一个 `UserNotificationCenter` 的 260×212 弹窗（被主面板挡住大半）
- Root cause: driver 跑在 launcher 的 Python 进程里，这个进程没有「下载文件夹」的权限——`Path.glob("~/Downloads/*.mp4")` 一 `opendir()` 系统就弹授权框，调用一直等到有人点。事先只给被测的 Dev 包写了授权，没想过「核对文件在不在」的 driver 自己也要权限
- Fix: cua 点了「不允许」（不授任何权限、收自己的副作用；没有替用户点「允许」），按 PID 结束被测 App，driver 走 AppDied 正常退出；被清掉的导出目录偏好用 `lab_prefs.sh import-domain` 整个域导入回去。探针 `files_in` 遇到 `~/Downloads`、`~/Desktop`、`~/Documents` 直接当空的，那几个目录里的文件由开发机经 ssh 核对
- Prevention: 自动化 driver 不要去列系统的受保护目录；给某个 App 授权隐私项时先问「核对的那个进程有没有权限」。launcher 卡住先 `sample <launcher pid>` 看主线程停在哪（这次停在 `__opendir2 → open`），再用 cua 截一帧看是什么框
- Evidence: 账本 ERR-20261211-011；`sample-launcher-stuck.txt`；`look-2026-12-11/peek-dialog.png`
- Status: fixed

## 2026-12-11 · 开着麦克风录屏：界面能动、按钮能点、热键能触发，但「准备录制…」永远不变成计时

- Version / Commit / Run: main `127063e`（v1.13.0）和录屏改造的包都复现；测试机 macOS 13.7.8，内置麦克风 44.1 kHz 双声道；批 b11 / b14
- Symptom: 起录时麦克风就开着 → 红框和控制条出来了，一直「准备录制…」，「采集已起流」永远不来、起流超时也不报；录到一半点「麦克风」→ 按钮亮了没声音；再按停止 → 一直「正在保存…」。`sample` 里主线程闲在 run loop、采集流还在送帧——看着不像卡死
- Root cause: `V2MicrophoneRecorder` 在输入节点上装 tap 时写死 48k 单声道；AVAudioEngine 要求 tap 的采样率和设备一致，不一样 `installTap` 就抛 ObjC 异常（`required condition is false: format.sampleRate == hwFormat.sampleRate`）。异常出在主 actor 的 `Task` 里，Swift 接不住：任务没按正常路径结束，执行器一直认为它还在跑，之后主 actor 上的 `Task` / `async` 全部排队不动；AppKit 事件、定时器、SwiftUI 刷新走 run loop 照常工作。起流超时的看门狗也是主 actor 任务，一样轮不到
- Fix: PR #228——tap 按设备的硬件格式装，在内部队列上用 `AVAudioConverter` 转成 48k 单声道（issue #227）
- Prevention: **「按了没反应 / 收不了尾，但界面还能动」先想「主 actor 被堵」，不是「主线程卡死」**：给每一步落日志（起录：等权限 → 起流 → 开麦 → 已起流；停止：让采集流停 → 已停 → 写文件尾 → 写完），看缺哪一行；主 actor 上的 `Task` 里调会抛 ObjC 异常的 API（AVFAudio / AVFoundation 的 `installTap`、`AVAssetWriter` 的 `add` 等）之前先核对前置条件。依赖设备的能力（麦克风、摄像头）开发机上能跑不算数，要在采样率不一样的机器上真录一段
- Evidence: issue #227（三种写法的对照小程序）；账本 ERR-20261211-013；`look-2026-12-11/lab-records/`（卡住时的线程采样：主线程在 `mach_msg` 等事件）
- Status: fixed

## 2026-12-11 · 修完麦克风录进去的还是静音：launcher 拉起的 App，麦克风权限被算在 launcher 的 Python 头上

- Version / Commit / Run: 带 PR #228 的包（`app-micfix-12cae31`），批 b11
- Symptom: 起录、开麦、停止全通了，成片里麦克风轨是 48k 单声道、长度也对，但整条是数字静音（最大 −91 dB）；同一个 ssh 会话里跑的独立小程序却能采到环境噪声
- Root cause: launcher（`gui_smoke_launcher.py`）用 `Popen` 拉起 Dev 包，系统把麦克风权限判给责任进程——launcher 的 Python（`com.apple.python3`），它在隐私库里的那一行是「拒绝」→ coreaudiod 不报错、直接给静音。tccd 的日志写得很清楚：`Handling access request to kTCCServiceMicrophone, from Sub:{com.apple.python3}Resp:{…} ReqResult(Auth Right: Denied (User Consent))`
- Fix: 验证时把那一行临时改成允许（`mic_for_runner_remote.sh on`），验完改回拒绝（`off`），两次都按 PID 重启 tccd。改完麦克风轨里开麦后的提示音落在原时间点（偏移 +0.31 秒 = afplay 的起播延迟）
- Prevention: 在测试机上验「App 真的用到了某个隐私权限」时，查 `/usr/bin/log show --predicate 'process == "tccd"'` 里那一条请求的 `Sub / Resp` 是谁——不一定是被测的 App。另外给 App 写授权行要带 csreq（App 的 designated requirement 编出来），只写三列有的项不认
- Evidence: 账本 ERR-20261211-013；`look-2026-12-11/b11-micfix-real.log`
- Status: fixed（验证方法）；launcher 的拉起方式没动

## 2026-12-11 · v1.14.0 发版：release.yml 派发的 pages.yml 部署失败，`gh run rerun` 又撞上自己的旧产物

- Version / Commit / Run: release run 48687446777 → pages.yml 48688580660（第 1、2 次尝试都失败）→ 新派发 48689237097 成功
- Symptom: 发版 job 走到「部署 GitHub Pages」失败（DMG、Release、appcast 推送都已成功），手机收到一条「发布失败」；`gh run rerun 48688580660 --failed` 之后还是失败
- Root cause: 第 1 次 `actions/deploy-pages` 报 `No artifacts named "github-pages" were found for this workflow run`（上一步明明刚上传成功——GitHub 那边取产物元数据抽了一下，githubstatus 全绿）；第 2 次是 rerun 自己的锅：重跑会再上传一份同名产物，deploy-pages 报 `Multiple artifacts named "github-pages" … Artifact count is 2`
- Fix: `gh workflow run pages.yml --ref main` 新派发一次（成功）；`verify-release.sh 1.14.0` 36 项全过；补推一条手机通知说明刚才的「失败」是误报
- Prevention: pages.yml 这种「上传产物 → 部署」的 workflow 失败了**别 rerun，重新 `workflow_dispatch`**；release.yml 的结论要看是哪一步红——只有 Pages 那一步红时不用重发版本
- Evidence: release run 48687446777 第 13 步日志；pages run 48688580660 / 48689237097；`look-2026-12-11/verify-release-1.14.0.log`
- Status: fixed

## 2026-12-11 · 冒烟 `screenshot-text` 间歇挂：其实是两件事——合成的双击丢了「抬起」（测试环境），编辑框首次聚焦落空（产品）

- Version / Commit / Run: main `9b852f34`（v1.14.0 tag）的 tag 轮冒烟 run 48687430123，两次执行（13:43 / 14:24）都挂在 `screenshot-text`；同一棵树上午 3 轮全过、v1.13.0（`b3e7d35a`）13:49 一轮全过
- Symptom: 两种红法。**①** 打字、⌘C、Esc 落稿都正常，落稿后「切回光标工具 → 双击文字重新编辑」没打开（App 日志只有一次落稿，前后四张整屏截图逐字节相同）。**②** 新建文字框后编辑框在辅助功能树里，但 3 秒多一直 `focused=False`
- Root cause（2026-12-12 在测试机上循环复现 + 带诊断日志的包，实测）:
  - **① 是合成输入在系统层丢了事件**：`cliclick dc` 第 2 下的「鼠标抬起」没到任何 App——App 级的本地事件监视器（`NSApp.sendEvent` 之前）只见到了第 2 下的「按下」；0.3 秒后读 `NSEvent.pressedMouseButtons` 仍是 1。和被点击的是哪个 App 无关（对一个无关的 AppKit 小窗连发双击，130 次丢 4～24 次）。触发条件是被测的 Dev 包处在「Sparkle 已发现新版本」的状态：不触发更新检查 260 个按下 0 丢；只让 `curl` 下载同一个包 0 丢；下载期间被测 App 主线程采样 84%～93% 空闲。**机制没查清**。App 自己的双击判定要等第二次手势结束（靠「抬起」），所以只当成了单击
  - **② 是产品缺陷**：首次聚焦那一下跑在编辑框被放进窗口之前，兜底又要等 SwiftUI 再刷新一次（issue #236）
  - 更正：本条第一版写的「会话层没成为 key 窗口、主面板压在遮罩上」不成立——主面板层级 26 在遮罩（1000）下面；观测里 App 一直活跃、会话面板一直是 key
- Fix: ① 冒烟里的双击改成两次独立的 `cliclick c:`（隔 0.12 秒；同一干扰条件下 260 个按下 / 抬起一个不丢），同时被测包启动时关掉检查更新（套件 1.12.0）。② 见 issue #236
- Prevention: **间歇性的冒烟失败先在测试机上循环复现、逐层加观测**（探针侧的焦点状态 → App 里的点击处理 → App 级 / 面板级的鼠标事件），拿数字分清是测试环境、探针判定还是产品；不要凭一帧截图就写根因（本条第一版就是这么错的）。冒烟里被测的 Dev 包不去检查更新：线上永远有比 `0.0.0-dev` 新的版本，一检查就去下正式版的包，还给测试机引入和被测功能无关的干扰
- Evidence: issue #233、#236 的评论（每个数字标了实测 / 未定）；探针与实验脚本在本机 `~/.agents/projects/quite-note/e2e-release/focus-233/`
- Status: ① fixed（套件 1.12.0）；② fixed（issue #236）

## 2026-12-12 · 真鼠标的守护进程（cua-driver）不在：冒烟不报环境坏，三个靠鼠标的用例静默变红

- Version / Commit / Run: v1.14.0 的 Dev 包（`9b852f34`）在测试机手工跑整套用例，2026-12-12 00:46（守护进程不在）与 00:52（拉起来之后）
- Symptom: `flash-notes`、`screenshot-toolbar`、`screenshot-text` 全红，其余全过，整轮 82 秒跑完（正常约 3 分钟）；占用闸门放行，run 的结论是 FAIL 而不是 BLOCKED。拉起守护进程后同一套命令 12/12 全过
- Root cause: `cua-driver` 守护进程自己退了（`cua-driver call get_desktop_state` 报 `Cua Driver daemon is not running on …/cua-driver.sock`）。`_drag_overlay` / `_click_overlay` 只调用不查回执，点击和拖拽静默空转，后面的断言才红；工具链里没有任何地方检查它活着，它也没有 LaunchAgent
- Fix: `run_ui_smoke.sh` 开跑前探活，不在就 `open -a CuaDriver` 拉起来再探，还不在判 BLOCKED；driver 里 `_cua_check` 查回执，守护进程不在抛 `BlockedError`（套件 1.12.0，issue #235）
- Prevention: 依赖的守护进程开跑前探活，**探活别写成 `… | grep -q`**（这条命令吐 1.7 MB，`grep -q` 一匹配就关管道，命令吃 SIGPIPE，`pipefail` 下活着也判成死的）；回执要查，别让工具坏了变成产品用例变红。守护进程不在时跑出来的那几轮不作数
- Evidence: issue #235（两轮对照的逐项耗时）；账本 ERR-20261210-004 的复发记录
- Status: fixed（套件 1.12.0）

## 2026-12-25 · 冒烟 runner 没了之后恢复：注册卡在「already configured」，闸门被一条看不见的「后台项目已添加」挡住
- Symptom: 仓库里没有任何自托管 runner（#261 之后），冒烟 job 一直不排队。在 xyz-mac 上重新注册时 `config.sh` 报 `Cannot configure the runner because it is already configured`；注册好以后 `check_host_idle.py` 一直报「屏幕上有别的应用的窗口：通知中心的通知横幅（1 个）」，而 `screencapture` 截出来的屏幕是干净的
- Root cause: ① 旧注册的凭据有四份文件（`.runner`、`.credentials`、`.credentials_rsaparams`、`.runner_migrated`），只挪开前两份不够；② 通知中心在屏的整屏画布背后是一条 `BTMNotificationAgent` 的固定提醒（「后台项目已添加 — GoogleUpdater」，Chrome 的更新器留下的），**ssh 里的 `screencapture` 没有屏幕录制权限时只拍得到桌面和菜单栏，别的进程的窗口一律拍不到**——截图干净不等于屏幕干净；通知中心的辅助功能树在 Ventura 上是 `AXOpaqueProviderGroup`，也读不到内容
- Fix: 四份文件全挪开再注册，`./svc.sh start` 起服务，`gh variable set UI_SMOKE_ENABLED --body true`；看真实屏幕改用 `cua-driver call get_desktop_state`（驱动有屏幕录制权限），确认是那条提醒后点掉它（会打开「系统设置 → 登录项」，再退出），等 120 秒输入计时过了闸门放行（#262）
- Prevention: 闸门报「通知中心的横幅」而截图里看不见时，先用驱动截图或系统日志（`log show --predicate 'process == "NotificationCenter"'` 里的 `displaying as alert`）确认是什么，别信 ssh 的 `screencapture`；**优先用现成的 `peek_notification.py` / `close_background_item_notice.py`**，别点横幅本体
- Evidence: #262；账本 ERRORS.md 的 2026-12-25 段；`~/.agents/docs/gha-selfhosted-runner.md`
- Status: fixed

## 2026-12-25 · 冒烟 12/12 全过，job 却报「GUI smoke launcher did not finish」
- Symptom: PR #259 的冒烟 report.md 是 PASS、12 条全过，`run_ui_smoke.sh` 以 BLOCKED 退出
- Root cause: 等启动器回执的时限写死 300 秒。测试机当时被别的会话拿去编 Rust（4 核负载 5~8、交换区 1.3G），整套跑了 338 秒（`screenshot-toolbar` 一条就 124 秒），回执比时限晚 38 秒写出来
- Fix: 等待改成看进度——时间线文件在长就接着等，最多 `QN_SMOKE_MAX_WAIT`（默认 1200 秒）；`QN_SMOKE_STALL`（默认 300 秒）没有新动静才算卡住（PR #259 的 `88ad18c`）
- Prevention: 冒烟「超时」先看测试机负载和 `timeline.jsonl` 的相邻间隔，是机器慢就别动套件；等待别的进程干活时别用固定秒数，看它的进度
- Evidence: run 51664430296（红的那一轮，报告 PASS）；run 51669756120（修后 12/12）
- Status: fixed

## 2026-12-25 · 为了新按钮改的冒烟常量，在 macOS 13 的测试机上直接红
- Symptom: 恢复冒烟后的第一轮，`screenshot-toolbar`、`screenshot-text` 都报「主栏右端出屏（录制钮 1332）」，画面其实是对的
- Root cause: 工具栏新加了滚动截图钮（#258），我把 `RECORD_TO_RIGHT_EDGE` 从 99 改成 145；但那个钮只在 macOS 14+ 显示，测试机是 macOS 13.7.8，工具栏里没有它。改的时候冒烟没地方跑，我也没把这条标成「没验」
- Fix: 常量按系统版本取值（macOS 13 是 99，14+ 是 145，PR #259 的 `47785d2`）
- Prevention: 改冒烟里按像素量的常量，要么当场在测试机上跑那一条，要么在提交说明和汇报里写明「没验」；按钮 / 菜单项带系统版本条件的，先看目标机器的版本
- Evidence: 账本 ERR-20261225-003
- Status: fixed


## 2026-12-27 · 键鼠已空闲两天，UI 冒烟仍在访达窗口检查处退出

- 现象　#276 至 #279 的真机作业都在启动应用前退出。最后一次输入落在上一轮冒烟结束时，窗口列表持续报告一个「访达」窗口。此时没有运行目录、截图或用例报告。
- 核对　[只读预检](https://github.com/dyyz1993/quite-note/actions/runs/52183305898)通过已获授权的测试 GUI 应用读取窗口计数，确认前台为访达，有一个普通窗口可最小化，未发现模态提示。直接在 runner 的 shell 下读取辅助功能信息得不到同样的授权状态。
- 处理　经设备负责人授权，[手动最小化](https://github.com/dyyz1993/quite-note/actions/runs/52183522505)前再次核对键鼠空闲时间、前台进程及窗口位置和尺寸。最小化后复查外部窗口为零，等满两分钟后，[原工作流](https://github.com/dyyz1993/quite-note/actions/runs/51971443244/job/161367283321)通过空闲检查。
- 预防　先确认目标执行器。遇到系统提示、多个窗口、身份不明或近期输入时，交由设备负责人处理。不要把「访达」直接加入放行列表。预检不产生 UI 截图，也不计为一次通过的冒烟。
