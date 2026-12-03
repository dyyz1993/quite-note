# QuiteNote Mac App Store 上架进度表

> 真值文档。每完成一项就更新本文件的日期和勾选状态；发布相关的账号凭据明细见桌面
> `QuiteNote-App-Store-发布信息汇总.md`（不进仓库）。构建操作手册见
> [app-store-release.md](app-store-release.md)，商店文案素材见
> [app-store-metadata-draft.md](app-store-metadata-draft.md)。

**最近更新：2026-12-03（1.8.0 已提审，等待 Apple 审核；过审后自动发布。同日 DMG 渠道已发 1.8.1，商店未追）**

> ✅ **2026-12-01 01:35 1.8.0 已提审**（审核提交 `e3f985a4-0570-4685-b9a0-4e00263f8f2b`，版本与提交项均 `READY_FOR_REVIEW`；2026-12-03 API 回读确认）。**过审后自动上架**：版本记录用 API 新建时 `releaseType` 默认是 `MANUAL`（过审后会卡在「等待开发者发布」），2026-12-03 已 PATCH 成 `AFTER_APPROVAL`（与 1.1.0 一致）——**以后用 API 建版本记录，建完顺手改 releaseType**。

> 🚀 **2026-12-01 商店版本追平 1.8.0（DMG 渠道同版本号）**：构建 `1.8.0 (10)` 已上传 ASC 并处理 VALID（Delivery `1b68a3f3`），已关联到新建的 1.8.0 版本记录（`PREPARE_FOR_SUBMISSION`，zh-Hans What's New 已写）。（提审这一步已于 2026-12-01 完成，见上。）这次追平暴露并修掉三个只有商店构建才暴露的问题：① `appInsertionIndex` 的 switch 未加 `APP_STORE` 条件编译（11-19 起商店版就编不过）；② `UpdateManager` 缺 `import AppKit`；③ **Sparkle.framework 不能留在商店包里**——Package.swift 无条件链接它（SwiftPM 无法按配置排除依赖），它的嵌套可执行文件（Updater.app / Installer.xpc / Downloader.xpc）没有自己的 provisioning profile，ASC 按 90061/90334/90885 拒收。修法：`build-app.sh` 在 APP_STORE 模式把主二进制的 Sparkle LC_LOAD_DYLIB 改成 WEAK 并删除框架（商店代码路径从不触碰 Sparkle，运行时行为不变；dyld 实测可加载）。构建号注意：ASC 按 appId 全渠道历史最大值校验（1.1.0 用了 7，1.3.3(8) 本地构建没上传过不算），CFBundleVersion 要传纯数字。工具：`tools/asc_next_180.py`（localize / attach-build / status）
> ⛔ **「提交审核」已实测为 API 硬性禁区（2026-12-01，别再试）**：`POST /v1/appStoreVersionSubmissions` 用两个 key（4NXJ8HL7K9 / R86ZK7YK3P，均为 App Manager 职能）都返回 403，错误原文 `The resource 'appStoreVersionSubmissions' does not allow 'CREATE'. Allowed operation is: DELETE`——**API 对提审端点只留了"撤回"权限**，网页这一步可以自动化（2026-12-01 实测可行）：先用 System Events 的 AX 把窗口列出来找到带登录态的那个（Chrome AppleScript 列不到任务组窗口），按「窗口原点 + 视口坐标 + 浏览器 chrome 高度」换算成屏幕坐标，再用 Quartz `CGEventPost` 发系统级点击；xbrowser bridge 的 `mouse` 对后台 tab 会被 Chrome 静默丢弃，cliclick 在副屏上坐标有偏移，别用。xcrun 的 altool / notarytool 也只覆盖"上传包"和"公证"，没有提审能力。其他一切（建版本记录、元数据、What's New、关联构建、撤回）API 都能做。

> 当前状态：`1.8.0`（构建 `1.8.0 (10)`）2026-12-01 已提审，等待 Apple 审核，过审后自动发布。此前版本 `1.1.0`（构建 `1.1.0 (7)`，2026-09-15）与 `1.0`（构建 `1.0.0 (5)`）均 READY_FOR_SALE；中国区在售。2026-09-03 已创建供应范围并仅启用中国大陆（`CHN`）；App Store Connect 回读为 `AVAILABLE`，中国区公开商店查询已返回 Quite Note，价格为免费。其余 174 个地区保持关闭，新增地区不会自动开放。

> 🎉 **2026-09-15 1.1.0 当日过审上架（READY_FOR_SALE）**：早 5:08 上传构建 `1.1.0 (7)` → 中午 ASC 网页自动化提交审核（必填项"此版本的新增内容"补齐）→ 下午撤回审核补传 5 张新营销截图（豆包 AI 生成/PIL 合成，2560×1600，合计 8/10 张）→ 傍晚重新提交 → 晚间过审，中国区商店已展示 1.1.0。发布说明为中性文案（"优化了整体使用体验…"），下版本建议改具体。
> 🔧 **同日 ASC API 工具固化为常驻脚本 `tools/asc-api.py`**（ES256 JWT 零依赖；`versions`/`shots`/`get` 三命令；凭据默认值内置，Issuer 完整值见桌面《5-CI-CD配置指南.md》——旧 `/tmp/asc/api.py` 已随重启丢失，勿再引用）。状态查询一条命令替代整个浏览器流程，本次过审结论即由 API 确认。

> 🧪 **2026-09-13 本地预检（未上传、未提交）**：已生成 App Store 构建 `1.3.3 (8)`，并在编译期移除了启动器中的系统命令、全目录文件检索和终止其他 App 功能；225 项测试、签名、pkg 和最终二进制审计均通过。下一次实际提审前仍需按最终版本做一次干净环境冒烟测试。

> 🚀 **2026-08-21 经 ASC API（key 4NXJ8HL7K9）自动完成**：版本页元数据（描述/关键词/推广文本/URL）、副标题+隐私政策 URL、usesIdfa=false、年龄分级问卷（全无 → 4+）、审核备注（完整权限用途口径）、3 张 2560×1600 截图上传并处理 COMPLETE（旧的 2 张 1280×800 已删除）。构建 1.0.0 已关联。审核联系人系用户此前已填（许映洲/+8613751880018）。
> ✅ **2026-08-21 提交前检查单 5 缺口已清 4**（经 API）：出口合规（build `usesNonExemptEncryption=false`）、主类别（PRODUCTIVITY）、定价（免费，base USA，`appPricePoint` 关系名是踩坑点）、内容版权（本就已有 `© 2026 QuiteNote`，刷新即消）。年龄分级生效 FOUR_PLUS。
> ⛔ **仅剩 1 项必须网页做**：**App 隐私**（隐私营养标签问卷不在公开 REST API，且要求管理职能用户）——ASC 网页 → QuiteNote → 左栏「App 隐私」→ 开始填写 → 选 **「不从此 App 收集数据」**（Data Not Collected）→ 发布。之后版本页「添加以供审核」→ 提交即齐。JWT 工具在 `/tmp/asc/api.py`（ASC_ISSUER_ID=18f47979-…）。

> 📁 **提审资料总览（含电话/版权/文案定稿/问卷答案/审核备注）**：`app-store-submission/README-提交总览.md`（目录已 gitignore，不进仓库）；商店截图在 `app-store-submission/screenshots/final/`。

## 一句话状态

打包 → 签名 → pkg → 上传 → Apple 处理 → 审核 → 地区供应全链路已打通；
**Quite Note 1.1.0 已在中国大陆 App Store 免费上架（2026-09-15，当日提审当日过审）；1.8.0 已于 2026-12-01 提审，等待审核（过审自动发布）。**

## 已完成 ✅

| 项目 | 状态 | 说明 / 时间 |
|---|---|---|
| Apple Distribution 应用签名证书 | ✅ | 钥匙串 `3rd Party Mac Developer Application: xu yingzhou (B45VZCNYU3)`（系统也认 Apple Distribution 名称），2026-08-18 |
| Mac Installer Distribution 打包证书 | ✅ | 钥匙串 `3rd Party Mac Developer Installer: xu yingzhou (B45VZCNYU3)`，2027-08 到期 |
| App ID + App Store Provisioning Profile | ✅ | `B45VZCNYU3.com.quitenote.app`，profile 已装 `~/Library/MobileDevice/Provisioning Profiles/QuiteNote_Mac_App_Store.provisionprofile`，有效期至 2027-08-18 |
| App Store Connect 应用记录 | ✅ | ASC App ID `6802559186` |
| ASC 上传凭据（API Key） | ✅ | `~/.appstoreconnect/private_keys/`，上传用 Developer 团队密钥（Issuer ID 不进仓库） |
| 沙盒 entitlements | ✅ | `QuiteNote-AppStore.entitlements`：sandbox + 网络客户端 + 音频输入 + 用户选择目录 + app-scope bookmark；**没有**全局 Downloads 目录权限 |
| 一键打包脚本 | ✅ | `./build-app-store.sh <版本> [--upload]`（构建→签名→pkg→可选上传）；`build-app.sh --app-store` 可本地沙盒验证 |
| 沙盒代码适配 | ✅ | commit `f9e68b5`（书签存储 + 隐私合规）+ `6404fc2`（附件/截图/录屏保存目录全部安全书签化）；最低系统 12.0→13.0，补齐权限用途描述 |
| 隐私合规 | ✅ | AI 日志不记录 API key 片段；AI 新装默认关；设置页明确数据外发文案 |
| 隐私政策网站上线上 | ✅ | https://quitenote-privacy.pages.dev/（中英双语，2026-08-18 生效） |
| pkg 构建验证 | ✅ | `QuiteNote-1.0.0-macOS.pkg` 双签名校验通过 |
| **上传 App Store Connect** | ✅ | 2026-08-18，Delivery UUID `29b15c46-d246-440f-bef4-2d38a1371b5b`，Apple 处理结果 `VALID`，构建状态 `APP_STORE_ELIGIBLE` |
| **拒审修复构建 4 上传并重提** | ✅ | 2026-08-26，Delivery UUID `15a5a371-9b31-42ee-8454-78732b09b5e5`；构建 4 `VALID`，已替换构建 2，审核备注已更新，Submission 状态 `WAITING_FOR_REVIEW` |
| **拒审修复构建 5 构建与上传** | ✅ | 2026-08-28：移除 Downloads 权限；最终签名 `.app` 回读确认该权限不存在；123 tests 全绿。已上传至 App Store Connect（Delivery UUID 已记录于上传日志），等待 Apple 处理。 |
| **拒审修复构建 5 关联并重提** | ✅ | 2026-08-28：Apple 处理状态 `VALID`；原提交中 build 4 已精确替换为 build 5，审核项已恢复为 `READY_FOR_REVIEW`，原 Submission 已重新提交并回读为 `WAITING_FOR_REVIEW`。 |
| **App Review 通过** | ✅ | 版本 1.0 / 构建 5 已获批，版本状态为可分发。 |
| **中国大陆供应范围** | ✅ | 2026-09-03：通过 App Store Connect API v2 创建全部 175 个地区的供应记录，仅 `CHN` 设为可用；最终回读 `contentStatuses=[AVAILABLE]`，中国区公开查询返回免费版本 1.0。 |
| **1.8.0 追平版构建上传** | ✅ | 2026-12-01，构建 `1.8.0 (10)`，Delivery `1b68a3f3-7d02-443b-a50b-332fbc3997b6`，Apple 处理 `VALID`，已关联版本记录 `7eb352b5-167e-46a4-be3d-be71a6b5a1d1` |
| **1.8.0 提交审核** | ✅ | 2026-12-01 01:35，审核提交 `e3f985a4-0570-4685-b9a0-4e00263f8f2b`，状态 `READY_FOR_REVIEW`；`releaseType` 于 2026-12-03 由 `MANUAL` 改为 `AFTER_APPROVAL`（API 建记录的默认值是手动发布） |

## 首次上架完成情况

1. ✅ **macOS 截图**：3 张 2560×1600 已生成于 `app-store-submission/screenshots/final/`（2026-08-21，**Dev 变体（隔离库）+ 精选示例记录**合成，无生产数据/隐私问题——像素级验证过素材来源）。重制方法见资料总览第 7 节。
2. ✅ **版本页元数据**：文案已填写（副标题/关键词/推广文本/描述/版权 `© 2026 xu yingzhou`）。
3. ✅ **App 隐私问卷**（App Privacy）：已按开发者不收集数据口径发布，隐私政策网址为 pages.dev 地址。
4. ✅ **年龄分级 + 出口合规问卷**：已完成（4+ / 出口合规豁免）。
5. ✅ **审核联系信息**：姓名/邮箱/电话（+86 137 5188 0018）已定稿；App 无登录，无需提供账号。审核备注（Review Notes）也已拟好（资料总览第 3 节）。
6. ✅ **在版本页选择构建**：最终审核构建为 `1.0.0 (5)`。
7. ✅ **提审并通过**：原 Submission 经修复后通过审核；2026-09-03 完成中国大陆供应设置并验证公开商店结果。

## 提审前建议的验证（非阻塞，但强烈建议）

- ✅ **悬浮球还原动画崩溃（已修复，2026-08-21）**：曾三次触发 `NSGenericException "Update Constraints in Window pass"`（crash-1787244990 / 1787248218 / 1787248582）。根因：「SwiftUI 内容过渡动画（withAnimation）」与「窗口逐帧 resize」并发时，NSHostingView 会把过渡期理想尺寸经 updateAnimatedWindowSize 回写窗口，约束循环闪退。**最终定版修复**（经 6 版动画迭代后落在 commit 9aa0a7a + 4c362b5）：展开=纯窗口生长动画（0.25s easeInEaseOut）+ 内容瞬时切换（不包 withAnimation/transition）+ `isAnimatingWindowFrame` 标志抑制动画期间逐帧写 UserDefaults。⚠️ 注意：`FloatingBallController` 是无引用死代码（真路径在 `FloatingPanelController.restoreFromBall`），别改错文件。全套 103 测试绿。
- ⬜ **沙盒 pkg 实机冒烟**：`pkgutil --expand` 或直接安装 `QuiteNote-1.0.0-macOS.pkg`，过一遍核心链路：
  - 剪贴板记录 + 搜索（NSPasteboard 轮询，沙盒可用）
  - 截图选区 + 标注 + OCR（ScreenCaptureKit + TCC，沙盒下需实测授权弹窗行为）
  - 区域录屏 + 快剪导出（SCK 系统声 / 麦克风 entitlement 已带）
  - 全局快捷键（Carbon RegisterEventHotKey，沙盒可用）；直接粘贴是可选功能，未授权辅助功能时必须先复制并允许用户手动按 ⌘V
  - 保存目录选择（安全书签，二次启动仍可写）
  - AI 摘要（network.client 已带，用户自配接口）
- ⬜ **失败项要有降级**：任一权限被拒时功能要优雅降级而不是崩溃/假死（审核会拔权限测试）。
- ⬜ **审核应对口径**：屏幕录制/剪贴板仅在本机处理、不上传服务器；App 启动不会请求辅助功能或打开系统设置；仅用户主动点「直接粘贴」才可选择前往授权。AI 功能默认关闭且用户自配第三方接口（隐私政策已如此声明）。

## 版本号策略（两渠道并行）

| 渠道 | 身份 | 当前版本 | 说明 |
|---|---|---|---|
| 官网/GitHub DMG | Developer ID + 公证 | 1.8.1（2026-12-03 发版） | `./build-release.sh <版本>` |
| Mac App Store | Apple Distribution + 沙盒 | 1.8.0（审核中） | `./build-app-store.sh <版本> [--upload]` |

2026-12-01 起两渠道版本号保持一致（1.8.0）。2026-12-03 DMG 渠道先发了 1.8.1（悬停浮球按 ⌘V 存图片的修复），商店仍是审核中的 1.8.0，**1.8.1 没有提审**；商店不必为这一处修复单独追审，下次提审时追到当时的最新版本即可。商店版后续发版：`./build-app-store.sh <版本> --upload` → 等 Apple 处理到 `VALID` → 用 `tools/asc-api.py` / `tools/asc_next_180.py` 同款步骤建版本记录（**建完把 `releaseType` 改成 `AFTER_APPROVAL`**）、写 What's New、关联构建 → 网页「添加以供审核」+「提交」（可按上面 12-01 的方法自动点）。

## 常用命令

```bash
# 打 App Store 包（产物 QuiteNote-<版本>-macOS.pkg）
./build-app-store.sh 1.0.0

# 打包并直接上传 App Store Connect（需 ~/.appstoreconnect/private_keys/ 的 key）
ASC_KEY_ID="..." ASC_ISSUER_ID="..." ./build-app-store.sh 1.0.0 --upload

# 校验
pkgutil --check-signature QuiteNote-1.0.0-macOS.pkg
codesign --verify --strict --verbose=2 "Quite Note.app"
codesign --display --entitlements :- "Quite Note.app"   # 应含 com.apple.security.app-sandbox
```

## 审核被拒的常见预案

- **2.4.5 硬件兼容性**：拒绝屏幕录制/辅助功能后启动 App 不能假死或跳转系统设置；截图触发时才展示屏幕录制引导，直接粘贴触发时才说明辅助功能为可选权限，并始终保留手动 ⌘V 降级路径。
- **2.3 准确元数据**：截图必须来自真实 App 界面，不夸大 AI 能力。
- **5.1.1 隐私**：隐私问卷与实际行为一致——剪贴板/截图默认仅本机，AI 明确可选且外发地址用户自配。
- **4.2 最小化功能**：菜单栏工具已多见，风险低；描述里强调"本地优先的剪贴板/截图/录屏效率工具"。
