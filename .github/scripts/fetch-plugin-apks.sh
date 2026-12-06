#!/usr/bin/env bash
# =============================================================================
# fetch-plugin-apks.sh —— 从本仓库的插件 Release 里下载预编译好的 .apk
# =============================================================================
#
# 【用法】
#   bash .github/scripts/fetch-plugin-apks.sh <owner/repo> <输出目录> <插件名...>
#
#   例：
#   bash .github/scripts/fetch-plugin-apks.sh \
#        Biercenter/Phicomm-N1-OpenWrt \
#        "$GITHUB_WORKSPACE/plugin-apks" \
#        ZeroTier SSR-Plus Passwall
#
# 【为什么单独抽成脚本】
#   旧版的做法是用 heredoc 把一段 Python 内联进 imagebuilder.sh，再用 sed 的
#   r 命令插到某个注释锚点下面。这带来三个问题：
#
#   1. curl 只请求 Releases 的第一页（默认 30 条）。一旦 Release 超过 30 个，
#      旧插件的最新版本就会被挤出第一页，脚本开始下载到错误的版本。
#   2. "最新"是隐式假设的 —— 依赖 API 的默认排序，而不是显式比较时间。
#   3. Python 逻辑嵌在 YAML 的 heredoc 里，出问题时日志里只有一段 traceback，
#      很难定位是哪个插件、哪个请求出的问题。
#
#   本脚本改用 GitHub CLI（runner 自带），显式按 tag 前缀 + 时间倒序找最新版，
#   分页拉取，缺失时明确报错而不是静默产出一个不含插件的固件。
#
# 【tag 命名约定】
#   插件工作流（build-plugin.yml）发布的 tag 形如：
#       ZeroTier-armsr-armv8-2026.12.06-0857
#       SSR-Plus-armsr-armv8-2026.12.06-0856
#   即  <插件名>-<架构>-<日期>
# =============================================================================

set -euo pipefail

REPO="${1:?用法: $0 <owner/repo> <输出目录> <插件名...>}"
OUT_DIR="${2:?用法: $0 <owner/repo> <输出目录> <插件名...>}"
shift 2
PLUGINS=("$@")

# 固件只面向 armsr-armv8，集中在一处方便以后扩展。
ARCH_NAME="armsr-armv8"

if [ ${#PLUGINS[@]} -eq 0 ]; then
  echo "未指定任何插件，退出"
  exit 0
fi

if ! command -v gh >/dev/null 2>&1; then
  echo "::error::未找到 gh CLI，无法下载插件 apk"
  exit 1
fi

mkdir -p "${OUT_DIR}"
TOTAL=0
MISSING=()

for NAME in "${PLUGINS[@]}"; do
  echo "-----------------------------------------------"
  echo "查找插件 [ ${NAME} ] 针对 ${ARCH_NAME} 的最新 Release ..."

  # --paginate 会按 Link 头翻页，直到把所有 Release 取完，不会漏掉旧页。
  # 取全部 tag，然后本地按前缀过滤 + 取时间最新的一条。
  TAG=$(gh api --paginate "repos/${REPO}/releases?per_page=100" \
          --jq "
            [ .[]
              | select(.tag_name | startswith(\"${NAME}-${ARCH_NAME}-\"))
            ]
            | sort_by(.created_at)
            | last
            | .tag_name // empty" 2>/dev/null || true)

  if [ -z "${TAG}" ]; then
    # 容错：历史上可能有人手动建过不带架构后缀的 tag，退回"包含架构名"的宽松匹配。
    TAG=$(gh api --paginate "repos/${REPO}/releases?per_page=100" \
            --jq "
              [ .[]
                | select(.tag_name | startswith(\"${NAME}-\"))
                | select(.tag_name | contains(\"${ARCH_NAME}\"))
              ]
              | sort_by(.created_at)
              | last
              | .tag_name // empty" 2>/dev/null || true)
  fi

  if [ -z "${TAG}" ]; then
    echo "::warning::未找到 [ ${NAME} ] (${ARCH_NAME}) 的任何 Release"
    MISSING+=("${NAME}")
    continue
  fi

  echo "使用版本: ${TAG}"

  # 先数一下这个 Release 里有多少个 apk，避免下载空包。
  COUNT=$(gh release view "${TAG}" --repo "${REPO}" --json assets \
            --jq '[.assets[] | select(.name | endswith(".apk"))] | length')

  if [ "${COUNT}" -eq 0 ]; then
    echo "::warning::Release [ ${TAG} ] 里没有 apk 资产"
    MISSING+=("${NAME}")
    continue
  fi

  # --clobber 让重复下载直接覆盖，避免因文件已存在而失败。
  gh release download "${TAG}" \
    --repo "${REPO}" \
    --pattern '*.apk' \
    --dir "${OUT_DIR}" \
    --clobber

  echo "已下载 [ ${NAME} ] 的 ${COUNT} 个 apk"
  TOTAL=$((TOTAL + COUNT))
done

echo "-----------------------------------------------"
echo "apk 合计: ${TOTAL} 个"

if [ ${#MISSING[@]} -gt 0 ]; then
  # 【关键差异】旧版遇到插件缺失只打印一行提示就继续，最终产出的固件里
  # 其实没有这个插件，刷机后才发现。这里直接失败，让问题暴露在构建阶段。
  echo "::error::以下插件未找到可用的 Release: ${MISSING[*]}"
  echo "请先手动运行对应的插件编译工作流（build-zerotier / build-ssr-plus-new / build-passwall），"
  echo "或者取消勾选对应插件后重新构建固件。"
  exit 1
fi
