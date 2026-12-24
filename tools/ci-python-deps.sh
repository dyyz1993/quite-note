#!/bin/bash
# CI 的 macOS job 里，python 校验脚本要的第三方包。入口只有这一份，workflow 里不要内联 pip。
#
# 为什么要有它（2026-12-24，CI 挪到 GitHub 托管 runner 后日志实锤）：test.yml 的护栏步骤
# 「发版同镜像的单测命令一致」跑 validate_hosted_unit_tests.py，和「校验脚本自测」跑的那批 test_validate_*.py，
# 都要 PyYAML。开发机的 python 里一直装着，所以挪过来之前没暴露；托管 macos-15 上是
# 「ModuleNotFoundError: No module named 'yaml'」。托管 macOS 的 python 是 Homebrew 的，不带 PyYAML，
# 而且是 externally-managed：直接 pip install 会被拒，要 --break-system-packages。
# 只装到 --user 目录，不动系统 site-packages；已经有了就什么都不做（开发机上跑也是空操作）。
set -euo pipefail

if python3 -c "import yaml" 2>/dev/null; then
    echo "PyYAML 已经有了：$(python3 -c 'import yaml; print(yaml.__version__)')"
    exit 0
fi

python3 -m pip --version >/dev/null 2>&1 || python3 -m ensurepip --user >/dev/null
# 装法按环境依次试，以「真能 import」为准：开发机 / 虚拟环境里 --user 可能不被允许，
# Homebrew 的 python 要 --break-system-packages。只装当前用户的 site-packages，不动系统的
for options in "--user" "--user --break-system-packages" "--break-system-packages" ""; do
    # shellcheck disable=SC2086
    if python3 -m pip install --quiet $options pyyaml 2>/dev/null && python3 -c "import yaml" 2>/dev/null; then
        break
    fi
done
python3 -c "import yaml; print('PyYAML 已安装：', yaml.__version__)"
