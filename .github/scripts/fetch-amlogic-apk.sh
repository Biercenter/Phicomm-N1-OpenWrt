#!/usr/bin/env bash
# =============================================================================
# fetch-amlogic-apk.sh —— 下载 ophub/luci-app-amlogic（Amlogic 管理插件）
# =============================================================================
#
# 【用法】
#   bash .github/scripts/fetch-amlogic-apk.sh <输出目录>
#
# 【为什么需要这个脚本】
#   上游 imagebuilder.sh 的 custom_packages() 用匿名 curl 打 GitHub API 下载
#   luci-app-amlogic 与 luci-i18n-amlogic-zh-cn：
#     - 匿名额度每小时 60 次、按出口 IP 计，Actions runner 共享出口 IP，容易限流；
#     - 限流时 API 返回错误 JSON，上游 grep 抓不到 URL，for 循环一次不执行也不报错，
#       十几分钟后 make image 才报 "luci-app-amlogic (no such package)"。
#   本脚本改用 runner 自带的 gh CLI（带 GITHUB_TOKEN，额度按仓库计），分页拉取
#   全部 Release，按与上游一致的「-js 后缀 + 版本号倒序」规则选最新版本，并在
#   下载后校验必需包确实存在且是有效容器。
#
# 【tag 命名约定】
#   ophub/luci-app-amlogic 的 Release tag 形如 26.11.2801-js / 26.11.2001-js，
#   同一版本还会有一个不带 -js 的 tag，所以必须按 -js 后缀过滤。
# =============================================================================

set -euo pipefail

OUT_DIR="${1:?用法: $0 <输出目录>}"

AMLOGIC_REPO="ophub/luci-app-amlogic"

# 上游 my_packages 里硬编码这两个包，缺任意一个都会让 make image 失败。
REQUIRED_PKGS=("luci-app-amlogic" "luci-i18n-amlogic-zh-cn")

if ! command -v gh >/dev/null 2>&1; then
  echo "::error::未找到 gh CLI，无法下载 luci-app-amlogic"
  exit 1
fi

mkdir -p "${OUT_DIR}"
echo "-----------------------------------------------"
echo "查找 ${AMLOGIC_REPO} 的最新 -js Release ..."

# 选版本与上游 custom_packages() 的规则保持一致：
#     grep -oP '(?<="tag_name": ")[^"]+' | grep "\-js$" | sort -Vur | head -n1
# 刻意不用 created_at 排序：选到与上游不同的 tag 会让同一个包出现两个版本。
# 注意 gh 的 --paginate 是逐页套用 --jq 的，所以这里逐行输出 tag 再交给 sort
# 跨页处理，不能写 sort_by|last。
TAG=$(gh api --paginate "repos/${AMLOGIC_REPO}/releases?per_page=100" \
        --jq '.[] | select(.tag_name | endswith("-js")) | .tag_name' 2>/dev/null \
      | sort -V -r | head -n 1 || true)

if [ -z "${TAG}" ]; then
  echo "::error::未能从 ${AMLOGIC_REPO} 取到任何 -js Release"
  echo "可能是 GitHub API 暂时不可用，或上游改了 tag 命名约定；"
  echo "请检查 https://github.com/${AMLOGIC_REPO}/releases 后重试。"
  exit 1
fi

echo "使用版本: ${TAG}"

# 只下 apk：imagebuilder 是 APK 模式，ipk 会被上游自己 rm 掉。
# 首选两个精确 pattern，避免把 ru / zh-tw 等语言包拖下来；精确 pattern
# 依赖上游资产命名，命名一变会命中 0 个，所以失败时退回 *.apk 全量下载，
# 再靠后面的清理和校验剔除多余文件。
download_assets() {
  gh release download "${TAG}" \
    --repo "${AMLOGIC_REPO}" \
    "$@" \
    --dir "${OUT_DIR}" \
    --clobber
}

if download_assets --pattern 'luci-app-amlogic-*.apk' \
                   --pattern 'luci-i18n-amlogic-zh-cn-*.apk'; then
  echo "已按精确 pattern 下载"
else
  echo "::warning::精确 pattern 未能下载，退回 *.apk 全量下载"
  if ! download_assets --pattern '*.apk'; then
    echo "::error::连 *.apk 全量下载也失败，Release [ ${TAG} ] 可能没有 apk 资产或网络不可达"
    echo "请检查 https://github.com/${AMLOGIC_REPO}/releases/tag/${TAG}"
    exit 1
  fi
fi

# 清掉与本固件无关的 amlogic 语言包（ru / zh-tw / ...），只留 zh-cn。
# ! -name 的排除是必需的，否则会把 zh-cn 一起删掉。
find "${OUT_DIR}" -maxdepth 1 \
  -name 'luci-i18n-amlogic-*.apk' \
  ! -name 'luci-i18n-amlogic-zh-cn-*.apk' \
  -delete 2>/dev/null || true

FAILED=()
for pkg in "${REQUIRED_PKGS[@]}"; do
  apk_file="$(find "${OUT_DIR}" -maxdepth 1 -name "${pkg}-*.apk" -print -quit 2>/dev/null || true)"
  if [ -z "${apk_file}" ]; then
    FAILED+=("${pkg}=未下载")
    continue
  fi
  # 内容校验：正常 apk 至少几 KB；如果下回来的是错误页（代理/镜像返回
  # 200 + HTML），文件会很小或头部不是已知容器。
  apk_size="$(stat -c %s "${apk_file}" 2>/dev/null || echo 0)"
  if [ "${apk_size}" -lt 1024 ]; then
    FAILED+=("${pkg}=文件过小(${apk_size}B)")
    continue
  fi
  # 不能只认 gzip 魔数：OpenWrt 24.10+ 的 APK 模式使用 apk-tools 3.x 的
  # v3 容器，头部是 ASCII "ADB"(41 44 42)，不是 gzip。
  magic="$(head -c 3 "${apk_file}" | od -An -tx1 | tr -d ' \n')"
  case "${magic}" in
    1f8b*|414442) ;;
    *) FAILED+=("${pkg}=未知容器格式(头 ${magic})") ;;
  esac
done

if [ ${#FAILED[@]} -gt 0 ]; then
  echo "::error::Release [ ${TAG} ] 的必需 apk 不可用: ${FAILED[*]}"
  echo "该版本的资产结构可能已变化，请检查 https://github.com/${AMLOGIC_REPO}/releases/tag/${TAG}"
  exit 1
fi

echo "已下载 [ luci-app-amlogic ${TAG} ] 的 apk："
find "${OUT_DIR}" -maxdepth 1 -name 'luci-*amlogic*.apk' -print -exec du -h {} \;
