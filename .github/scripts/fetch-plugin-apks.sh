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
#   旧版用 heredoc 把 Python 内联进 imagebuilder.sh，再用 sed r 插到注释锚点：
#     1. curl 只请求 Releases 第一页（默认 30 条），Release 多了会选到旧版本；
#     2. "最新"依赖 API 默认排序，而不是显式比较时间；
#     3. Python 嵌在 YAML 里，出错时日志只有 traceback，难定位。
#   本脚本用 GitHub CLI（runner 自带）分页拉取，按 tag 前缀与版本倒序显式选择
#   最新版本，下载后校验本体包存在且是有效 apk，缺失时明确失败。
#
# 【tag 命名约定】
#   插件工作流（build-plugin.yml）发布的 tag 形如：
#       ZeroTier-armsr-armv8-2026.12.06-0857
#       SSR-Plus-armsr-armv8-2026.12.06-0856
#       Passwall-armsr-armv8-2026.12.06-0855
#   即 <插件名>-<架构>-<日期>。
# =============================================================================

set -euo pipefail

REPO="${1:?用法: $0 <owner/repo> <输出目录> <插件名...>}"
OUT_DIR="${2:?用法: $0 <owner/repo> <输出目录> <插件名...>}"
shift 2
PLUGINS=("$@")

# 固件只面向 armsr-armv8，集中在一处方便以后扩展。
ARCH_NAME="armsr-armv8"

# 插件名 -> 必须存在的本体包名（也用于白名单校验，防止奇怪输入进入 jq 表达式）。
required_pkg_for() {
  case "$1" in
    Passwall) echo "luci-app-passwall" ;;
    SSR-Plus) echo "luci-app-ssr-plus" ;;
    ZeroTier) echo "luci-app-zerotier" ;;
    *) return 1 ;;
  esac
}

if [ ${#PLUGINS[@]} -eq 0 ]; then
  echo "未指定任何插件，退出"
  exit 0
fi

if ! command -v gh >/dev/null 2>&1; then
  echo "::error::未找到 gh CLI，无法下载插件 apk"
  exit 1
fi

# 先校验插件名，避免把非法字符拼进 jq 表达式或路径。
for NAME in "${PLUGINS[@]}"; do
  if ! required_pkg_for "${NAME}" >/dev/null; then
    echo "::error::不支持的插件名 [ ${NAME} ]（只允许 Passwall / SSR-Plus / ZeroTier）"
    exit 1
  fi
done

mkdir -p "${OUT_DIR}"
TOTAL=0
MISSING=()

# 拉取全部 Release 的 "created_at<TAB>tag" 列表，一次 API 调用供所有插件复用。
# 注意 gh 的 --paginate 是逐页套用 --jq 的，所以逐行输出再交给 sort 跨页处理。
ALL_RELEASES="$(mktemp)"
trap 'rm -f "${ALL_RELEASES}"' EXIT
if ! gh api --paginate "repos/${REPO}/releases?per_page=100" \
      --jq '.[] | "\(.created_at)\t\(.tag_name)"' > "${ALL_RELEASES}"; then
  echo "::error::无法从 GitHub API 获取 ${REPO} 的 Releases 列表"
  exit 1
fi

for NAME in "${PLUGINS[@]}"; do
  echo "-----------------------------------------------"
  echo "查找插件 [ ${NAME} ] 针对 ${ARCH_NAME} 的最新 Release ..."

  # 严格前缀匹配 <插件名>-<架构>-，再按 created_at 倒序取最新；
  # 若该 Release 缺本体包（例如发布不完整），继续尝试更早的版本。
  PKG="$(required_pkg_for "${NAME}")"
  SELECTED_TAG=""
  SELECTED_COUNT=0

  # 按时间倒序列出候选 tag（只看严格前缀）。
  CANDIDATES="$(awk -F '\t' -v prefix="${NAME}-${ARCH_NAME}-" \
                  'index($2, prefix) == 1 { print $1 "\t" $2 }' "${ALL_RELEASES}" \
                | sort -r | cut -f2)"

  while IFS= read -r CAND; do
    [ -z "${CAND}" ] && continue

    # 查看该 Release 的资产名列表，确认有 apk 且包含本体包。
    ASSETS="$(gh release view "${CAND}" --repo "${REPO}" --json assets \
                --jq '.assets[].name' </dev/null 2>/dev/null || true)"
    COUNT="$(grep -c '\.apk$' <<< "${ASSETS}" || true)"
    if [ "${COUNT}" -eq 0 ]; then
      echo "跳过 [ ${CAND} ]：没有 apk 资产"
      continue
    fi
    if ! grep -qE "^${PKG}-[^/]*\.apk$" <<< "${ASSETS}"; then
      echo "跳过 [ ${CAND} ]：缺少本体包 ${PKG}-*.apk"
      continue
    fi
    SELECTED_TAG="${CAND}"
    SELECTED_COUNT="${COUNT}"
    break
  done <<< "${CANDIDATES}"

  if [ -z "${SELECTED_TAG}" ]; then
    echo "::warning::未找到 [ ${NAME} ] (${ARCH_NAME}) 的可用 Release（需含 ${PKG}-*.apk）"
    MISSING+=("${NAME}")
    continue
  fi

  echo "使用版本: ${SELECTED_TAG}"

  # 每个插件先下载到独立临时目录，再复制到输出目录：
  # 避免不同插件的同名依赖或上一次运行的残留互相覆盖。
  TMP_DIR="$(mktemp -d)"
  if ! gh release download "${SELECTED_TAG}" \
        --repo "${REPO}" \
        --pattern '*.apk' \
        --dir "${TMP_DIR}" \
        --clobber; then
    echo "::warning::Release [ ${SELECTED_TAG} ] 下载失败"
    rm -rf "${TMP_DIR}"
    MISSING+=("${NAME}=下载失败")
    continue
  fi

  # 校验「这个插件的本体 apk 真的落地了」，而不是只看到 Release 里有一堆 apk。
  # 之前只看 COUNT>0：万一那个 Release 只剩 i18n 语言包，固件 make image 会
  # 报 no such package。
  apk_file="$(find "${TMP_DIR}" -maxdepth 1 -name "${PKG}-*.apk" -print -quit 2>/dev/null || true)"
  if [ -z "${apk_file}" ]; then
    echo "::warning::Release [ ${SELECTED_TAG} ] 里下载到 apk，但没有本体包 [ ${PKG} ]"
    rm -rf "${TMP_DIR}"
    MISSING+=("${NAME}(${PKG})")
    continue
  fi

  # 内容校验：排除下回来的是 HTML 错误页（代理返回 200 时 gh 不会报错）。
  # 与 fetch-amlogic-apk.sh 使用同一套规则：
  #   1f8b          gzip 容器
  #   414442 ("ADB") apk-tools 3.x 的 APK v3 容器（OpenWrt 24.10+ 默认格式）
  apk_size="$(stat -c %s "${apk_file}" 2>/dev/null || echo 0)"
  magic="$(head -c 3 "${apk_file}" 2>/dev/null | od -An -tx1 | tr -d ' \n' || true)"
  magic_ok=0
  case "${magic}" in
    1f8b*|414442) magic_ok=1 ;;
  esac
  if [ "${apk_size}" -lt 1024 ] || [ "${magic_ok}" -eq 0 ]; then
    echo "::error::[ ${apk_file} ] 看起来不是有效 apk（${apk_size}B，头 ${magic}）"
    rm -rf "${TMP_DIR}"
    MISSING+=("${NAME}=坏包")
    continue
  fi

  # 复制到输出目录；若已存在同名文件且内容不同，说明不同插件/版本产生冲突，
  # 静默覆盖会导致固件里拿到错误版本，直接失败。
  while IFS= read -r f; do
    [ -z "${f}" ] && continue
    base="$(basename "${f}")"
    if [ -f "${OUT_DIR}/${base}" ] && ! cmp -s "${f}" "${OUT_DIR}/${base}"; then
      echo "::error::产物冲突：[ ${base} ] 已存在且内容不同（来自 ${NAME} 的 ${SELECTED_TAG}）"
      rm -rf "${TMP_DIR}"
      exit 1
    fi
    cp -f "${f}" "${OUT_DIR}/${base}"
  done < <(find "${TMP_DIR}" -maxdepth 1 -type f -name '*.apk')

  echo "已下载 [ ${NAME} ] 的 ${SELECTED_COUNT} 个 apk（本体 $(basename "${apk_file}")，${apk_size}B）"
  TOTAL=$((TOTAL + SELECTED_COUNT))
  rm -rf "${TMP_DIR}"
done

echo "-----------------------------------------------"
echo "apk 合计: ${TOTAL} 个"

if [ ${#MISSING[@]} -gt 0 ]; then
  echo "::error::以下插件未找到可用的 Release: ${MISSING[*]}"
  echo "请先手动运行对应的插件编译工作流（build-zerotier / build-ssr-plus-new / build-passwall），"
  echo "或者取消勾选对应插件后重新构建固件。"
  exit 1
fi
