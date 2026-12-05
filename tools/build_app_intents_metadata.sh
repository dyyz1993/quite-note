#!/bin/bash
# 生成「快捷指令」动作的 App Intents 元数据，放进 App 包的 Contents/Resources/Metadata.appintents。
#
# 为什么要有这个脚本（2026-12-05 立）：本 App 是 SwiftPM 编译 + build-app.sh 脚本打包，不是 Xcode 工程。
# Xcode 工程会在编译后自动跑 appintentsmetadataprocessor 产出 Metadata.appintents，「快捷指令」靠它
# 才知道这个 App 有哪些动作；SwiftPM 不会做这一步。所以 build-app.sh 在 swift build 之后、codesign
# 之前调本脚本（签名之后再往包里拷文件会让签名失效）。
#
# 用法：build_app_intents_metadata.sh <仓库根> <.app 的 Contents 目录> <架构>...
#   架构清单来自 `lipo -archs`，只用来在中间产物里找 const-vals 目录。
# 可选环境变量（tools/ci_app_store_flavor.sh 用它在别的中间产物上跑，默认不设 = 行为不变）：
#   QN_INTENTS_SEARCH_ROOT   在这个目录下找 QuiteNote.build/Objects-normal（默认仓库的 .build）
#   QN_INTENTS_BUILD_CONFIG  构建配置目录名（默认 Release；Debug 布局的中间产物传 Debug）
#
# 通用架构怎么办（2026-12-05 实测，结论：**只跑一次**，不用按架构各跑一遍再合并）：
#   - 产物是 UTF-8 JSON 文本（`file` → "Unicode text, UTF-8 text"），不是 Mach-O，`lipo` 合不了也不用合；
#   - x86_64 和 arm64 两个架构的 *.swiftconstvalues 逐字节相同（sha1 一致）——它们描述的是源码里的
#     动作和参数，和目标架构无关；
#   - 同一份输入连跑几次，extract.actionsdata 的 sha1 也会变：工具每次输出的
#     `resolvableInputTypes` 两项顺序会互换（内容一样、只是顺序），和架构无关。
#   所以通用包只生成一份，放进包里两个架构共用。
# 失败即非零退出；build-app.sh 把它当硬失败。产物在不在、动作列表空不空另由
# tools/validate_bundle_info_plist.py 断言（第二道卡点）。
#
# 输入文件（都在 SwiftPM 的中间产物里：<搜索根>/**/QuiteNote.build/<配置>/QuiteNote-p.build/Objects-normal/<arch>/，
# 2026-12-05 核对的实物：swiftbuild 布局 .build/out/Intermediates.noindex/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal）：
#   --source-file-list        模块的全部 .swift（短语 / 标题等「静态元数据」是从源码抽的）
#   --swift-const-vals-list   *.swiftconstvalues（编译器为 App Intents 单独吐出的常量：动作的参数、类型）
# 不传 --stringsdata-file：这个版本的工具它只收一个路径，而整模块优化下每个源文件各有一份 *.stringsdata；
# 2026-12-05 实测不传它动作和短语照样齐全（actions 3 个、autoShortcuts 3 条）
#
# 只给 App Intents 用的参数都写死在下面；改之前先读 build-app.sh 里调用处上方的说明。
set -euo pipefail

ROOT="$(cd "$1" && pwd)"
CONTENTS="$2"
shift 2
ARCHS=("$@")
[ ${#ARCHS[@]} -gt 0 ] || { echo "错误：没给架构（lipo -archs 的输出是空的？）"; exit 1; }

fail() { echo "错误：$*" >&2; exit 1; }

TOOL="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
[ -n "$TOOL" ] && [ -x "$TOOL" ] || fail "找不到 xcrun appintentsmetadataprocessor（需要完整的 Xcode，不只是命令行工具）"
SDK_ROOT="$(xcrun --show-sdk-path)"
TOOLCHAIN_DIR="$(dirname "$(dirname "$TOOL")")"
# 先把 xcodebuild -version 的输出整段收下来再用 bash 截取：`xcodebuild -version | awk '{…; exit}'` 在
# pipefail 下会随机把脚本静默打死（awk 读到第一行就 exit，xcodebuild 还在写第二行 → SIGPIPE → 141 → set -e）。
# 2026-12-05 实锤：同一份脚本直接跑通过、经 build-app.sh 跑两次里挂一次，日志里一个字都没有
XCODE_VERSION_LINES="$(xcodebuild -version)"
XCODE_VERSION=""
while IFS= read -r line; do
    case "$line" in
        "Xcode "*) XCODE_VERSION="${line#Xcode }"; XCODE_VERSION="${XCODE_VERSION%% *}" ;;
    esac
done <<< "$XCODE_VERSION_LINES"
[ -n "$XCODE_VERSION" ] || fail "取不到 Xcode 版本（xcodebuild -version）"
MODULE_NAME="QuiteNote"
DEPLOYMENT_TARGET="13.0"      # 与 Package.swift 的 platforms 一致
MIN_MACOS="13.0"

# 中间产物目录：只认 swiftbuild 布局（2026-12-05 核对；只按目录名找，根和配置由上面的环境变量给）
#   <搜索根>/…/QuiteNote.build/<配置>/QuiteNote-p.build/Objects-normal
# 此前注释里写的旧布局 `.build/release/QuiteNote.build/Objects-normal` 正则根本匹配不上，已删——不要照它加分支。
SEARCH_ROOT="${QN_INTENTS_SEARCH_ROOT:-$ROOT/.build}"
BUILD_CONFIG="${QN_INTENTS_BUILD_CONFIG:-Release}"
OBJECTS_DIR="$(find "$SEARCH_ROOT" -type d -name Objects-normal -path "*QuiteNote.build*" 2>/dev/null \
               | grep -E "QuiteNote\.build/${BUILD_CONFIG}/QuiteNote-p\.build/Objects-normal$" | head -n 1 || true)"
[ -n "$OBJECTS_DIR" ] || fail "在 ${SEARCH_ROOT} 下找不到 QuiteNote.build/${BUILD_CONFIG}/QuiteNote-p.build/Objects-normal（还没有 ${BUILD_CONFIG} 构建产物？）"

SOURCE_LIST="$(mktemp -t qn-intents-sources)"
trap 'rm -f "$SOURCE_LIST"' EXIT
# 路径一行一个；仓库路径里出现换行的概率为零，出现空格也没关系（这个清单按行读）
find "$ROOT/Sources/QuiteNote" -name '*.swift' -type f | LC_ALL=C sort > "$SOURCE_LIST"
[ -s "$SOURCE_LIST" ] || fail "Sources/QuiteNote 下没有 .swift"

WORK="$(mktemp -d -t qn-appintents)"
trap 'rm -rf "$WORK" "$SOURCE_LIST"' EXIT

# 只跑一次：架构清单里第一个在中间产物里有 const-vals 的
arch_dir=""
for arch in "${ARCHS[@]}"; do
    [ -d "$OBJECTS_DIR/$arch" ] && { arch_dir="$OBJECTS_DIR/$arch"; arch_used="$arch"; break; }
done
[ -n "$arch_dir" ] || fail "中间产物里没有这些架构的目录：${ARCHS[*]}（${OBJECTS_DIR}）"
case "$arch_used" in
    arm64)   triple="arm64-apple-macos$MIN_MACOS" ;;
    x86_64)  triple="x86_64-apple-macos$MIN_MACOS" ;;
    *) fail "不认识的架构：$arch_used" ;;
esac
constvals="$WORK/constvals.txt"
: > "$constvals"
while IFS= read -r f; do printf '%s\n' "$f" >> "$constvals"; done < <(find "$arch_dir" -name '*.swiftconstvalues' -type f | LC_ALL=C sort)
[ -s "$constvals" ] || fail "$arch_dir 下没有 *.swiftconstvalues（SwiftPM 布局又变了？更新本脚本的查找逻辑）"

out="$WORK/out"
# 变量后面紧跟全角字符必须写 ${VAR}：bash 3.2 会把多字节字符的首字节吞进变量名（set -u 下报 unbound variable）
echo "  appintentsmetadataprocessor（${triple}，源码 $(wc -l < "$SOURCE_LIST" | tr -d ' ') 个，const-vals $(wc -l < "$constvals" | tr -d ' ') 个；通用包也只跑这一次）..."
# 不传 --stringsdata-file：这个版本的工具它只收一个路径，而整模块优化下每个源文件各有一份 *.stringsdata；
# 2026-12-05 实测不传它动作和短语照样齐全（actions 3 个、autoShortcuts 3 条）
if ! "$TOOL" \
    --output "$out" \
    --toolchain-dir "$TOOLCHAIN_DIR" \
    --module-name "$MODULE_NAME" \
    --sdk-root "$SDK_ROOT" \
    --xcode-version "$XCODE_VERSION" \
    --platform-family "macOS" \
    --deployment-target "$DEPLOYMENT_TARGET" \
    --target-triple "$triple" \
    --source-file-list "$SOURCE_LIST" \
    --swift-const-vals-list "$constvals" \
    --force > "$WORK/log.txt" 2>&1; then
    cat "$WORK/log.txt" >&2
    fail "appintentsmetadataprocessor 失败，日志见上"
fi
cat "$WORK/log.txt" | sed 's/^/    /'

# 工具会在 --output 下面再建一层 *.appintents（实测 out/Metadata.appintents）；包里要的是 Contents/Resources/Metadata.appintents
inner="$(find "$out" -type d -name '*.appintents' | head -n 1)"
[ -n "$inner" ] && [ -d "$inner" ] || fail "工具没有产出 *.appintents 目录（日志见上）"
actions="$inner/extract.actionsdata"
[ -f "$actions" ] || { ls -la "$inner" >&2; fail "产出里没有 extract.actionsdata"; }

DEST="$CONTENTS/Resources/Metadata.appintents"
rm -rf "$DEST"
cp -R "$inner" "$DEST"
echo "  已放入 ${DEST}（$(ls "$DEST" | tr '\n' ' ')）"
