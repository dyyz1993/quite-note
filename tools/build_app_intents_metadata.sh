#!/bin/bash
# 生成「快捷指令」动作的 App Intents 元数据，放进 App 包的 Contents/Resources/Metadata.appintents。
#
# 为什么要有这个脚本（2026-12-05 立）：本 App 是 SwiftPM 编译 + build-app.sh 脚本打包，不是 Xcode 工程。
# Xcode 工程会在编译后自动跑 appintentsmetadataprocessor 产出 Metadata.appintents，「快捷指令」靠它
# 才知道这个 App 有哪些动作；SwiftPM 不会做这一步。所以 build-app.sh 在 swift build 之后、codesign
# 之前调本脚本（签名之后再往包里拷文件会让签名失效）。
#
# 用法：build_app_intents_metadata.sh <仓库根> <.app 的 Contents 目录> <架构>...
#   架构清单来自 `lipo -archs`，只用来在中间产物里挑一个有 const-vals 的架构。
# 可选环境变量（tools/ci_app_store_flavor.sh 用它在别的中间产物上跑，默认不设 = 行为不变）：
#   QN_INTENTS_SEARCH_ROOT   在这个目录下找 QuiteNote.build/<配置>/…（默认仓库的 .build）
#   QN_INTENTS_BUILD_CONFIG  构建配置目录名（默认 Release；Debug 布局的中间产物传 Debug）
#   QN_INTENTS_DISCOVERY_ONLY=1  只找出中间产物目录并打印（自测用），不跑工具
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
# 输入文件（都在 SwiftPM 的中间产物里：<搜索根>/**/QuiteNote.build/<配置>/<某个目录>/Objects-normal/<arch>/）：
#   --source-file-list        模块的全部 .swift（短语 / 标题等「静态元数据」是从源码抽的）
#   --swift-const-vals-list   *.swiftconstvalues（编译器为 App Intents 单独吐出的常量：动作的参数、类型）
# 中间产物怎么找：按「*.swiftconstvalues 实际在哪」找，**不认中间那层目录的名字**——它随 Xcode / SwiftPM 版本变：
#   开发机 Xcode（2026-12-05 实物）：…/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal/<arch>/
#   GitHub 托管 macos-15（2026-12-05 发 1.10.0 时实锤）：同一层目录没有 -p 这类后缀
#     （LucideIcons.build/Release/LucideIcons_Module.build/…），按 QuiteNote-p.build 找直接失败，发版构建终止；
#     Dev 包和商店版风味的 CI 都跑在开发机同款 Xcode 上，所以一直到打了 tag 才暴露。
# 「Objects-normal/<arch>/文件」这一层是 Xcode 构建系统定 Swift 编译产物位置的方式，各版本一致；
# 哪天连它也变了，下面找 Objects-normal 祖先目录的那步会失败并给出看到的路径，到时再改。
# 是不是 App 模块的，看文件名（三种命名都认；前两种 2026-12-06 在开发机的中间产物里核对过，第三种在托管发版机的日志里）：
#   逐文件编译（Debug，商店版风味 job）：QuickEntryIntents.swift → QuickEntryIntents.swiftconstvalues，源文件在 Sources/QuiteNote 下；
#   整模块优化（Release，Dev 包和发版包都是）只有一份，按模块名命名，后缀随工具链版本变：
#     开发机 Xcode：<模块名>-primary.swiftconstvalues（QuiteNote-primary.swiftconstvalues）；
#     GitHub 托管 macos-15：<模块名>-master.swiftconstvalues（QuiteNote-master.swiftconstvalues）。
# 测试 target 的这些命名（<测试源文件名>.swiftconstvalues / QuiteNoteTests-primary / QuiteNoteTests-master）都不满足
# （它的中间产物和 App 模块在同一个 QuiteNote.build/<配置>/ 下面，只按路径筛不掉，见下面 ②）。
# 不传 --stringsdata-file：这个版本的工具它只收一个路径，而整模块优化下每个源文件各有一份 *.stringsdata；
# 2026-12-05 实测不传它动作和短语照样齐全（actions 3 个、autoShortcuts 3 条）
#
# 自测：tools/test_validate_app_intents_metadata.py（临时目录造两种布局的样本，含已知坏样本）。
# 只给 App Intents 用的参数都写死在下面；改之前先读 build-app.sh 里调用处上方的说明。
set -euo pipefail

ROOT="$(cd "$1" && pwd)"
CONTENTS="$2"
shift 2
ARCHS=("$@")
[ ${#ARCHS[@]} -gt 0 ] || { echo "错误：没给架构（lipo -archs 的输出是空的？）"; exit 1; }

fail() { echo "错误：$*" >&2; exit 1; }

MODULE_NAME="QuiteNote"

# ---------------------------------------------------------------------------
# 找中间产物（只读文件系统，不依赖 Xcode）：先定位一个 *.swiftconstvalues，再从它的路径倒推目录
# ---------------------------------------------------------------------------
SEARCH_ROOT="${QN_INTENTS_SEARCH_ROOT:-$ROOT/.build}"
BUILD_CONFIG="${QN_INTENTS_BUILD_CONFIG:-Release}"
# 只认 App 模块（QuiteNote）自己的 const-vals，筛两层：
# ① 路径：QuiteNoteCoreService.build / QuiteNoteSharedStorage.build 里也有 const-vals，但那是别的模块的。
#    `*QuiteNote.build/` 匹配不到它们（QuiteNote 后面紧跟的是 CoreService 而不是 .build）。
# ② 文件名：**测试 target 的中间产物和 App 模块在同一个 QuiteNote.build/<配置>/ 下面**
#    （2026-12-06 实物：…/QuiteNote.build/Debug/QuiteNoteTests-p.build/Objects-normal/<arch>/），只筛路径筛不掉。
#    那天商店版风味 job（run 47559393119）增量编译后最新的 const-vals 在测试 target 那边，被「取最新」选中——
#    里面没有一个 App Intents 符号，工具不产出目录，脚本以 find 报错收场。以前的轮次没红只是因为碰巧
#    App 模块的文件最后写。
# 同一个搜索根下可能有好几份 App 模块的（开发机的 .build/out 和 .build/apple 各一套；给测试用的 testable 副本也算）：
# 按「最新的 const-vals」从新到旧试，取第一个属于 App 模块的——刚编完的那份一定最新；
# 按路径排序可能捡到上个分支留下的旧常量，动作列表就是旧的
# 目录不存在时 find 非零退出，命令替换会把 set -e 触发成无声退出——所以收尾加 `|| true`，让下面按「没有」报错
APP_SOURCES="$(find "$ROOT/Sources/QuiteNote" -name '*.swift' -type f -exec basename {} \; 2>/dev/null | sed 's/\.swift$//' | LC_ALL=C sort -u || true)"
is_ours() {
    local stem="${1##*/}"
    stem="${stem%.swiftconstvalues}"
    # 整模块优化的那份以模块名命名；后缀随工具链变（开发机 Xcode 是 -primary，托管 macos-15 是 -master），
    # 不带后缀的也认。测试 target 的模块名多一个 Tests（QuiteNoteTests-master），不会被这里放过
    case "$stem" in
        "${MODULE_NAME}"|"${MODULE_NAME}-primary"|"${MODULE_NAME}-master") return 0 ;;
    esac
    printf '%s\n' "$APP_SOURCES" | grep -Fxq -- "$stem"
}
SAMPLE=""
SEEN_CONSTVALS=0
SEEN_COUNT=0
SEEN_SAMPLE=""
while IFS= read -r line; do
    [ -n "$line" ] || continue
    SEEN_CONSTVALS=1
    path="${line#* }"
    SEEN_COUNT=$((SEEN_COUNT + 1))
    [ -n "$SEEN_SAMPLE" ] || SEEN_SAMPLE="${path#${SEARCH_ROOT}/}"
    if is_ours "$path"; then SAMPLE="$path"; break; fi
done < <(find "$SEARCH_ROOT" -type f -name '*.swiftconstvalues' -path "*QuiteNote.build/${BUILD_CONFIG}/*" -exec stat -f '%m %N' {} + 2>/dev/null | LC_ALL=C sort -rn || true)
if [ -z "$SAMPLE" ]; then
    if [ "$SEEN_CONSTVALS" = 1 ]; then
        # 把看到的名字报出来：这台机器上的命名没见过时，靠这一行才知道该怎么认
        # （2026-12-06 实锤：前两版在托管发版机上红，第二版靠这一行才知道那边叫 -master）
        fail "${SEARCH_ROOT} 下 QuiteNote.build/${BUILD_CONFIG}/… 里的 *.swiftconstvalues 共 ${SEEN_COUNT} 份，没有一份是 App 模块的（认的是 Sources/QuiteNote 下的源文件名、${MODULE_NAME}、${MODULE_NAME}-primary / -master）；看到的最新一份是 ${SEEN_SAMPLE}"
    fi
    fail "在 ${SEARCH_ROOT} 下找不到 QuiteNote.build/${BUILD_CONFIG}/…/*.swiftconstvalues（还没有 ${BUILD_CONFIG} 构建产物？）"
fi
# 从文件往上找叫 Objects-normal 的祖先目录；找不到（布局又变了）就把两级的报出来，别静默猜一个
OBJECTS_DIR=""
probe="$(dirname "$SAMPLE")"
while [ "$probe" != "/" ] && [ "$probe" != "$(dirname "$probe")" ]; do
    if [ "$(basename "$probe")" = "Objects-normal" ]; then OBJECTS_DIR="$probe"; break; fi
    probe="$(dirname "$probe")"
done
[ -n "$OBJECTS_DIR" ] || fail "中间产物布局又变了：${SAMPLE} 的上级目录里没有 Objects-normal（更新本脚本的查找逻辑）"

# 只跑一次：架构清单里第一个在中间产物里有 const-vals 的
arch_dir=""
arch_used=""
for arch in "${ARCHS[@]}"; do
    [ -d "$OBJECTS_DIR/$arch" ] || continue
    count="$(find "$OBJECTS_DIR/$arch" -name '*.swiftconstvalues' -type f | wc -l | tr -d ' ')"
    [ "$count" -gt 0 ] && { arch_dir="$OBJECTS_DIR/$arch"; arch_used="$arch"; break; }
done
# 单架构布局（没有 <arch> 这一层，文件直接在 Objects-normal 下）：只给了一个架构时才认
if [ -z "$arch_dir" ] && [ "${#ARCHS[@]}" -eq 1 ]; then
    count="$(find "$OBJECTS_DIR" -maxdepth 1 -name '*.swiftconstvalues' -type f | wc -l | tr -d ' ')"
    [ "$count" -gt 0 ] && { arch_dir="$OBJECTS_DIR"; arch_used="${ARCHS[0]}"; }
fi
[ -n "$arch_dir" ] || fail "中间产物 ${OBJECTS_DIR} 下没有这些架构的 *.swiftconstvalues：${ARCHS[*]}（SwiftPM 布局又变了？更新本脚本的查找逻辑）"

if [ "${QN_INTENTS_DISCOVERY_ONLY:-0}" = 1 ]; then
    echo "objects_dir=${OBJECTS_DIR}"
    echo "arch_dir=${arch_dir}"
    echo "arch=${arch_used}"
    echo "sample=${SAMPLE}"
    exit 0
fi
echo "  选中的常量文件：${SAMPLE#${SEARCH_ROOT}/}"

# ---------------------------------------------------------------------------
# 跑 appintentsmetadataprocessor
# ---------------------------------------------------------------------------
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
DEPLOYMENT_TARGET="13.0"      # 与 Package.swift 的 platforms 一致
MIN_MACOS="13.0"

SOURCE_LIST="$(mktemp -t qn-intents-sources)"
trap 'rm -f "$SOURCE_LIST"' EXIT
# 路径一行一个；仓库路径里出现换行的概率为零，出现空格也没关系（这个清单按行读）
find "$ROOT/Sources/QuiteNote" -name '*.swift' -type f | LC_ALL=C sort > "$SOURCE_LIST"
[ -s "$SOURCE_LIST" ] || fail "Sources/QuiteNote 下没有 .swift"

WORK="$(mktemp -d -t qn-appintents)"
trap 'rm -rf "$WORK" "$SOURCE_LIST"' EXIT

case "$arch_used" in
    arm64)   triple="arm64-apple-macos$MIN_MACOS" ;;
    x86_64)  triple="x86_64-apple-macos$MIN_MACOS" ;;
    *) fail "不认识的架构：$arch_used" ;;
esac
constvals="$WORK/constvals.txt"
find "$arch_dir" -name '*.swiftconstvalues' -type f | LC_ALL=C sort > "$constvals"
[ -s "$constvals" ] || fail "${arch_dir} 下没有 *.swiftconstvalues"

out="$WORK/out"
# 变量后面紧跟全角字符必须写 ${VAR}：bash 3.2 会把多字节字符的首字节吞进变量名（set -u 下报 unbound variable）
echo "  appintentsmetadataprocessor（${triple}，源码 $(wc -l < "$SOURCE_LIST" | tr -d ' ') 个，const-vals $(wc -l < "$constvals" | tr -d ' ') 个；中间产物 ${arch_dir#${SEARCH_ROOT}/}；通用包也只跑这一次）..."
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
