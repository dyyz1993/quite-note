#!/bin/bash
# CI「App Store flavor」job 的唯一入口：带 -D APP_STORE 编译并跑全部单测，再生成并校验「快捷指令」动作的
# 元数据（脚本末尾），不上传任何产物。
#
# 为什么有这个 job（双版本护栏 #3，设计稿第 5 节）：商店版此前只在手动提审时才编译
# （app-store-upload.yml），编不过要等到下次提审才发现——上次从 11-19 一直坏到 12-01。
# 每个 PR 都编一遍商店版，坏了当天就知道。
#
# 只留这一份：test.yml 的 job 只调本脚本，workflow 里不要再内联 swift test（改了这里
# 才不会被两处拷贝漂移坑）。官网版风味的单测命令仍在 test.yml 里（unit-tests-hosted 的步骤
# 「运行全部单元测试（与 release.yml 同一条命令）」，由 tools/validate_hosted_unit_tests.py 断言，不要改那一步的文字）。
#
# 与官网版 job 的差别只有两处：加 -D APP_STORE；--scratch-path 用另一个目录
# （两套编译条件产物不同，共用一个 scratch 会互相触发全量重编）。
# `arch -arm64 /usr/bin/xcrun`：直接 `swift test` 会以 Rosetta 启动测试进程并假死
# （本机实锤，见 AGENTS.md 铁律速查）。
#
# 单测命令的形式变了就改这里，并在 PR 说明里写明——本地跑不了商店版风味（规则护栏拦
# `-D APP_STORE` 以外的裸 swift test / 高负载下的构建），靠这个 job 验证。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# 这个 job 跑在 GitHub 托管的 macos-15 上（2026-12-24 起；以前在开发机的自托管 runner 上），
# test.yml 用环境变量 QN_APP_STORE_SCRATCH_PATH 把 scratch 指到 runner 的临时目录；
# 下面这个默认值是开发机上的路径，只在本机手工跑时用得上
SCRATCH_PATH="${QN_APP_STORE_SCRATCH_PATH:-/Users/xuyingzhou/runners/qn-build/debug-tests-app-store}"

# 变量后紧跟全角字符时必须写 ${VAR}：macOS 自带的 bash 3.2 会把多字节字符的首字节吞进变量名，
# set -u 下报 "SCRATCH_PATH\xef: unbound variable"（本地验证 run 段时实锤）
echo "App Store flavor：swift test -D APP_STORE（scratch: ${SCRATCH_PATH}）"
arch -arm64 /usr/bin/xcrun swift test \
    --scratch-path "$SCRATCH_PATH" \
    -Xswiftc -D -Xswiftc APP_STORE \
    -Xswiftc -D -Xswiftc LEGACY_CI_SDK \
    -Xswiftc -Xfrontend -Xswiftc -solver-expression-time-threshold=1000

# ---- 「快捷指令」动作的元数据（App Intents）：商店版风味也生成一遍、校验一遍（几秒钟，不整包构建）----
# 为什么要有这一步（2026-12-05 评审）：产物校验 tools/validate_bundle_info_plist.py 只在 build-app.sh 打包时跑，
# 而商店版平时不打包（只在提审时），元数据这一步在 PR CI 里对商店版零覆盖。这里从本 job 自己的中间产物
# （scratch 目录下 Debug 布局的 QuiteNote.build/…/QuiteNote-p.build/Objects-normal）生成元数据，
# 放进一个临时 Contents 目录，再走同一份产物校验：三个动作都在、文案键在 en / zh-Hans 两份表里都有。
# 本机跑不了商店版风味，这一步靠 PR 的 CI 验证；任何一步失败即非零退出。
echo "App Store flavor：生成并校验 App Intents 元数据..."
SCRATCH_ROOT="$(cd "$SCRATCH_PATH" && pwd)"
TMP_INTENTS="$(mktemp -d -t qn-appstore-intents)"
trap 'rm -rf "$TMP_INTENTS"' EXIT
INTENTS_BUNDLE="$TMP_INTENTS/QuiteNote.app"
mkdir -p "$INTENTS_BUNDLE/Contents/Resources"
# 译文表照 build-app.sh 的做法拷进包：校验会查元数据里的键在两份表里都有
cp -R Sources/QuiteNote/Resources/Localization/*.lproj "$INTENTS_BUNDLE/Contents/Resources/"
python3 - "$INTENTS_BUNDLE" <<'PY'
import plistlib, sys
from pathlib import Path
# 最小的一份 Info.plist：校验看 URL scheme / LSUIElement / bundle ID / NSServices（商店版不带 Sparkle）。
# NSServices 和 build-app.sh 的 Info.plist 模板必须一致——tools/test_validate_bundle_info_plist.py 里有钉子比对两处
info = {
    "CFBundleIdentifier": "com.quitenote.app",
    "CFBundleExecutable": "QuiteNote",
    "LSUIElement": True,
    "CFBundleURLTypes": [{"CFBundleURLName": "com.quitenote.app.entry",
                          "CFBundleTypeRole": "Viewer", "CFBundleURLSchemes": ["quitenote"]}],
    "NSServices": [{
        "NSMessage": "saveSelectionToQuiteNote",
        "NSPortName": "AppDelegate",
        "NSSendTypes": ["NSStringPboardType", "public.utf8-plain-text"],
        "NSReturnTypes": [],
        "NSMenuItem": {"default": "存入 Quite Note"},
    }],
}
with open(Path(sys.argv[1]) / "Contents" / "Info.plist", "wb") as handle:
    plistlib.dump(info, handle)
PY
# 架构目录以中间产物里实际有的为准。目录的位置随工具链变：开发机的新 SwiftPM 在
# <scratch>/out/Intermediates.noindex/…，托管 macos-15 镜像上的老 SwiftPM 又是别的层级。
# 所以不猜路径：和 tools/build_app_intents_metadata.sh 同一个找法——按 App 模块的 *.swiftconstvalues
# 反推它所在的目录（2026-12-24 迁到托管 runner 时改；先前写死路径的两版在别的镜像上都找不到）。
# 中间产物有架构层（…/Objects-normal/<架构>/）时架构名就是目录名；没有架构层时那个脚本只认
# 「恰好给了一个名字」，给个占位的
discover_arch_names() {
    find "$SCRATCH_ROOT" -type f -name '*.swiftconstvalues' -path "*QuiteNote.build/Debug/*" -exec dirname {} \; 2>/dev/null \
        | while read -r dir; do basename "$dir"; done | LC_ALL=C sort -u
}
INTENTS_ARCH_NAMES="$(discover_arch_names)"
if [ -z "$INTENTS_ARCH_NAMES" ]; then
    # 单测是单架构构建：有的工具链（托管 macos-15 默认的 Xcode 16.4）只有多架构构建才写 *.swiftconstvalues
    # （2026-12-24 实测）。补一次通用架构的 Debug 构建，只为了取它；和单测的产物在 scratch 里各放各的
    echo "单测的单架构构建没有产出 *.swiftconstvalues，补一次通用架构构建来取（只有多架构构建才写它）..."
    arch -arm64 /usr/bin/xcrun swift build \
        --scratch-path "$SCRATCH_PATH" \
        --arch arm64 --arch x86_64 \
        -Xswiftc -D -Xswiftc APP_STORE \
        -Xswiftc -D -Xswiftc LEGACY_CI_SDK \
        -Xswiftc -Xfrontend -Xswiftc -solver-expression-time-threshold=1000 \
        --product QuiteNote
    INTENTS_ARCH_NAMES="$(discover_arch_names)"
fi
if [ -z "$INTENTS_ARCH_NAMES" ]; then
    echo "在 ${SCRATCH_ROOT} 下找不到 QuiteNote.build/Debug/*/*.swiftconstvalues（单测没产出中间产物？）" >&2
    echo "scratch 下的 Objects-normal 目录（排查用）：" >&2
    find "$SCRATCH_ROOT" -type d -name 'Objects-normal' 2>/dev/null | head -10 >&2
    exit 1
fi
if [ "$INTENTS_ARCH_NAMES" = "Objects-normal" ]; then
    INTENTS_ARCHS="single"
else
    INTENTS_ARCHS="$(printf '%s\n' "$INTENTS_ARCH_NAMES" | /usr/bin/grep -v '^Objects-normal$' | tr '\n' ' ')"
fi
QN_INTENTS_SEARCH_ROOT="$SCRATCH_ROOT" QN_INTENTS_BUILD_CONFIG=Debug \
    bash tools/build_app_intents_metadata.sh "$PWD" "$INTENTS_BUNDLE/Contents" $INTENTS_ARCHS
python3 tools/validate_bundle_info_plist.py "$INTENTS_BUNDLE" --edition app-store
echo "App Store flavor：App Intents 元数据校验通过"
