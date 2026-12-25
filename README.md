# Quite Note

[![CI](https://github.com/dyyz1993/quite-note/actions/workflows/test.yml/badge.svg)](https://github.com/dyyz1993/quite-note/actions/workflows/test.yml)
[![Release](https://img.shields.io/github/v/release/dyyz1993/quite-note)](https://github.com/dyyz1993/quite-note/releases)
![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
[![License](https://img.shields.io/badge/license-Apache%202.0%20%2B%20Commons%20Clause-blue)](#-许可证)

> macOS 原生剪切板管理器：历史记录 · AI 提炼 · 截图 / 滚动截图 · 区域录屏 · 便利贴 · 应用启动器

基于 **SwiftUI** 构建，常驻状态栏。

---

## ✨ 功能特性

### 📋 剪切板
- **历史记录**：状态栏一键唤起；搜索、固定置顶、区域 OCR 找图找文
- **悬浮球与悬浮面板**：常驻桌面速查，支持蓝牙按钮触发采集
- **应用启动器**（⌥空格）：模糊搜索、计算器、系统命令、网页搜索、文件搜索

### 🤖 AI 内容提炼
- 智能分析剪切板内容，一键生成**摘要 / 关键词 / 多语言翻译**（使用你自己配置的模型服务）

### 📸 截图与录屏
- **专业截图**：框选、标注、文字工具、放大镜、多屏幕支持
- **滚动截图**：框选后自己上下滚，实时预览拼成一张长图；往回滚也能接上（需要 macOS 14+）
- **区域录屏与快剪**：框选录制、随时切换音源、直接剪出小段
- **截图文字工具**：截好的图上直接改字，所见即所得

### 📝 便利贴
- 常驻桌面的多页便签：标题、失焦蒙层、等宽字符对齐，一键存入记录库

### ⚡ 快捷入口
- URL scheme（`quitenote://`）、「快捷指令」动作、系统「服务」菜单

### 🎨 体验细节
- 界面音效（可关）、诊断中心与卡顿自采样、LucideIcons 统一图标

## 🔒 隐私

**默认全部在本地**：剪切板数据 100% 本地存储与处理，没有任何追踪。

以下功能按需联网，其余一律不联网：

| 功能 | 联网做什么 |
|---|---|
| AI 内容提炼 | 把剪切板内容发送到**你自己配置**的模型服务（不配置、不开启就不联网） |
| 问题反馈 | 上传你自愿提交的文字和截图 |
| 检查更新 | 连接 GitHub 检查新版本 |

## 📥 安装

**系统要求**：macOS 13.0 及以上，Intel 和 Apple Silicon 通用（安装包为通用架构）；滚动截图等部分功能需要 macOS 14+。

从 [Releases](https://github.com/dyyz1993/quite-note/releases) 下载 `QuiteNote-x.x.x.dmg`，挂载后将应用拖入「应用程序」即可（已签名并公证）。也可访问官网：**https://note.dyyz1993.com**

## 🛠 构建

项目使用 **Swift Package Manager** 管理，CI 全流程由 GitHub Actions 驱动（测试 → macOS 打包 → DMG 生成 → Release 发布）：

```bash
./build-app.sh --dev   # 打包开发版 Quite Note Dev（可与正式版共存）
swift test             # 运行单元测试
```

## 📄 许可证

本项目采用 **Apache License 2.0 + Commons Clause**。这是“源码公开”许可证，不是 OSI 定义的开源协议；完整条款见 [LICENSE](LICENSE)。

- **允许**：个人和企业免费使用、修改、内部部署，以及非商业性地分发和做分支。
- **不允许**：把本项目或其衍生品作为商品出售或收费提供，包括收费上架应用商店、销售激活码 / 授权码、提供收费的托管或相关支持服务。
- **保留**：版权所有者本人不受上述限制，可以自行提供付费版本或另行授予商业授权。需要商业授权请联系作者。

第三方组件（Sparkle、Lucide）沿用各自的许可证。
