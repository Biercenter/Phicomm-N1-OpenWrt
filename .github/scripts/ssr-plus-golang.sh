#!/usr/bin/env bash
# =============================================================================
# ssr-plus-golang.sh —— 把官方 packages feed 里的 golang 换成指定分支的版本
# =============================================================================
#
# 【为什么需要换】
#   OpenWrt 官方 packages feed 自带的 golang 版本偏旧，而 xray-core 与 mihomo
#   需要较新的 Go 工具链才能编过（原版固件作者用 27.x 分支验证可编）。
#
# 【用法】
#   bash .github/scripts/ssr-plus-golang.sh 27.x
#   第一个参数是 packages_lang_golang 的分支名，留空默认 27.x。
#
# 【工作目录要求】
#   必须在 OpenWrt SDK 根目录下执行（也就是包含 feeds/ 的那一层）。
#   入口工作流把它放在 pre_build_script 里，由 build-plugin.yml 保证 cwd 为 sdk_dir。
#
# 【与上游的区别】
#   原版内联写法：git clone https://github.com/sbwml/packages_lang_golang -b 27.x feeds/packages/lang/golang
#   本脚本的改动：
#     1. 加 --depth 1 —— 只要最新一次提交，省几十 MB 与十几秒
#     2. 分支参数化 —— 想换版本不用改工作流文件
#     3. 显式 set -euo pipefail —— clone 失败立刻停，而不是拖到编译阶段才报错
#     4. 事后校验 —— 确认新目录里确实有 golang 的 Makefile，防止空目录被当成成功
# =============================================================================

set -euo pipefail

GOLANG_BRANCH="${1:-27.x}"
GOLANG_REPO="https://github.com/sbwml/packages_lang_golang"
TARGET_DIR="feeds/packages/lang/golang"

echo "=============================================="
echo "替换 golang 工具链"
echo "  分支   : ${GOLANG_BRANCH}"
echo "  仓库   : ${GOLANG_REPO}"
echo "  目标   : ${TARGET_DIR}"
echo "=============================================="

# 先确认自己在 SDK 根目录，避免在错误位置静默创建一堆目录
if [ ! -d "feeds" ]; then
  echo "::error::当前目录下没有 feeds/ ，请在 OpenWrt SDK 根目录执行本脚本（当前: $(pwd)）"
  exit 1
fi

# 清掉官方版本
rm -rf "${TARGET_DIR}"

# 拉取新版（只要一层历史）
git clone --depth 1 --branch "${GOLANG_BRANCH}" "${GOLANG_REPO}" "${TARGET_DIR}"

# 校验：Ensure 目录里真的有 golang 的 Makefile，否则后面的编译会以一种
# 很难定位的方式失败（提示 "golang 相关依赖缺失"）
if [ ! -f "${TARGET_DIR}/Makefile" ]; then
  echo "::error::克隆后 ${TARGET_DIR}/Makefile 不存在，仓库结构可能已变化"
  ls -la "${TARGET_DIR}" || true
  exit 1
fi

echo "golang 工具链替换完成"
grep -m1 -E '^PKG_VERSION|GO_VERSION' "${TARGET_DIR}/Makefile" || true
