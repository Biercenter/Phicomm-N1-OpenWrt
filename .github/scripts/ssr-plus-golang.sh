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
# =============================================================================

set -euo pipefail

GOLANG_BRANCH="${1:-27.x}"
GOLANG_REPO="https://github.com/sbwml/packages_lang_golang"
TARGET_DIR="feeds/packages/lang/golang"

# 分支名来自用户输入，虽然通过环境变量传递，仍做一次白名单校验，
# 防止奇怪字符进入 git clone 参数或日志。
if ! grep -Eq '^[A-Za-z0-9._/-]+$' <<< "${GOLANG_BRANCH}"; then
  echo "::error::非法的 golang 分支名: [ ${GOLANG_BRANCH} ]"
  exit 1
fi

echo "=============================================="
echo "替换 golang 工具链"
echo "  分支   : ${GOLANG_BRANCH}"
echo "  仓库   : ${GOLANG_REPO}"
echo "  目标   : ${TARGET_DIR}"
echo "=============================================="

# 先确认自己在 SDK 根目录，避免在错误位置静默创建一堆目录。
if [ ! -d "feeds" ]; then
  echo "::error::当前目录下没有 feeds/ ，请在 OpenWrt SDK 根目录执行本脚本（当前: $(pwd)）"
  exit 1
fi

# 清掉官方版本
rm -rf "${TARGET_DIR}"

# 拉取新版（只要一层历史）
git clone --depth 1 --branch "${GOLANG_BRANCH}" "${GOLANG_REPO}" "${TARGET_DIR}"

# 校验：确认拉下来的确实是 golang 包目录。
# 根目录通常只有 golang-package.mk / golang-values.mk 等片段，真正的 Makefile
# 在 golang/ 子目录里（golang/Makefile），所以两种位置都接受。
if [ ! -f "${TARGET_DIR}/golang/Makefile" ] && [ ! -f "${TARGET_DIR}/golang-compiler.mk" ]; then
  echo "::error::克隆后 ${TARGET_DIR} 里找不到 golang/Makefile 或 golang-compiler.mk"
  echo "目录实际内容："
  find "${TARGET_DIR}" -maxdepth 1 -mindepth 1 -printf '%f\n' 2>/dev/null | sort || true
  exit 1
fi

echo "golang 工具链替换完成"
# 打印一下版本，方便在 CI 日志里确认拿到的确实是预期那一支。
grep -m1 -E '^GO_VERSION|GO_PKG_VERSION' "${TARGET_DIR}"/golang-values.mk \
  || grep -m1 -E '^PKG_VERSION' "${TARGET_DIR}"/golang/Makefile \
  || true
