#!/usr/bin/env bash
# =============================================================================
# patch-upstream-imagebuilder.sh —— 改上游 imagebuilder.sh 里必须改的几处
# =============================================================================
#
# 【用法】
#   bash .github/scripts/patch-upstream-imagebuilder.sh <imagebuilder.sh 路径> [--strict]
#
#   --strict：只要出现「上游结构与预期不一致」的告警就以非 0 退出。
#             固件构建不带该参数（告警后继续，由后续断言兜底）；
#             upstream-check.yml 带该参数，用于提前发现上游改动。
#
# 【负责什么】
#   1. 从上游 my_packages 包列表里移除 docker / docker-compose / dockerd、
#      ttyd，以及只服务于 docker 的 containerd / runc（N1 的 eMMC 只有 8GB）。
#   2. 禁用上游 custom_packages() 里两次匿名 curl 调 GitHub API 的调用；
#      luci-app-amlogic 的两个包改由 fetch-amlogic-apk.sh 用带 token 的 gh CLI
#      预下载。
#
# 【为什么不做全局正则】
#   旧版对整份 bash 源码跑 `s/\b(docker(-compose)?|dockerd)\b\s*//g`，会把注释、
#   变量名里的 docker 一起去掉；上游调整包列表词序时匹配不上，sed 又静默变成
#   空操作。这里只处理 my_packages 赋值块内的包名 token，匹配不到时明确告警，
#   并在替换后做残留断言。
# =============================================================================

set -euo pipefail

SH="${1:?用法: $0 <imagebuilder.sh 路径> [--strict]}"
STRICT=0
if [ "${2:-}" = "--strict" ]; then
  STRICT=1
elif [ -n "${2:-}" ]; then
  echo "::error::未知参数: ${2}" >&2
  exit 1
fi

if [ ! -f "${SH}" ]; then
  echo "::error::文件不存在: ${SH}" >&2
  exit 1
fi

WARNED=0

warn() {
  echo "::warning::$*"
  WARNED=$((WARNED + 1))
}

# 定位 my_packages="..." 的起止行，后续只在这个块内删包名。
START_LINE="$(awk '/^[[:space:]]*my_packages="/ { print NR; exit }' "${SH}")"
if [ -z "${START_LINE}" ]; then
  echo "::error::${SH} 中找不到 my_packages=\"...\" 赋值块，上游结构可能已变化" >&2
  exit 1
fi
END_LINE="$(awk -v s="${START_LINE}" 'NR >= s && /"$/ { print NR; exit }' "${SH}")"
if [ -z "${END_LINE}" ]; then
  echo "::error::${SH} 中 my_packages 赋值块没有结束引号" >&2
  exit 1
fi

remove_pkg() {
  local desc="$1"
  shift
  local pkg
  for pkg in "$@"; do
    local block
    block="$(sed -n "${START_LINE},${END_LINE}p" "${SH}")"
    if grep -qE "(^|[[:space:]])${pkg}([[:space:]]|$)" <<< "${block}"; then
      # 只替换包名 token，并保留它前面的空白，避免把相邻包粘在一起。
      sed -i -E "${START_LINE},${END_LINE}s/(^|[[:space:]])${pkg}([[:space:]]|$)/\\1/g" "${SH}"
      echo "已从包列表移除 [ ${pkg} ]（${desc}）"
    else
      warn "上游 my_packages 中没有 [ ${pkg} ]（${desc}），可能已改写法，请人工复查 ${SH}"
    fi
  done
}

# ---- 1. 包列表 ----
remove_pkg "Docker 三件套" docker docker-compose dockerd
remove_pkg "TTYD 网页终端" ttyd
remove_pkg "容器运行时（只服务于 Docker）" containerd runc

# ---- 2. 禁用上游的匿名 GitHub API 调用 ----
# 上游原文是两行 curl，都形如 `curl -s ${amlogic_api}`。替换成 echo "{}"：
# 结构不变（grep 无命中 → 空列表 → for 循环自然跳过），但不再发任何请求。
#
# 注意：${amlogic_api} 是上游脚本里的字面量，必须原样出现在 sed 表达式里，
# 不能在本脚本执行时被 shell 展开。用双引号 + 反斜杠转义，语义清楚且不会触发
# ShellCheck SC2016（单引号里的 ${...} 会被报 info）。
API_CALL="curl -s \${amlogic_api}"

if grep -qF -- "${API_CALL}" "${SH}"; then
  sed -i "s|${API_CALL}|echo \"{}\"|g" "${SH}"
  echo "已禁用上游的匿名 amlogic API 下载"
else
  warn "上游脚本里没找到 [ ${API_CALL} ]，可能已改写法，请人工复查 ${SH}"
fi

# ---- 3. 收尾断言 ----
# 3a. 匿名调用必须真的消失：残留会让限流问题在十几分钟后才爆发。
if grep -q 'curl.*amlogic_api' "${SH}"; then
  echo "::error::${SH} 中仍有 curl 调用 amlogic_api，匿名 API 未能禁用" >&2
  exit 1
fi

# 3b. 包列表里不该再有 docker 三件套 / ttyd / 容器运行时。
BLOCK="$(sed -n "${START_LINE},${END_LINE}p" "${SH}")"
if grep -qE '(^|[[:space:]])(docker|docker-compose|dockerd|ttyd|containerd|runc)([[:space:]]|$)' <<< "${BLOCK}"; then
  echo "::error::${SH} 的 my_packages 中仍残留应移除的包，替换未生效" >&2
  exit 1
fi

# 3c. my_packages 的整体结构还在。防止某个替换把整段内容误伤掉。
if ! grep -qF 'make image PROFILE="" PACKAGES="${my_packages}" FILES="files"' "${SH}"; then
  warn "上游的 make image 调用形态已变化，请人工复查 ${SH}"
fi

# 3d. 改完的脚本至少要通过 bash 语法检查。
if command -v bash >/dev/null 2>&1; then
  if ! bash -n "${SH}"; then
    echo "::error::替换后 ${SH} 的 bash 语法检查失败" >&2
    exit 1
  fi
fi

echo "-----------------------------------------------"
echo "告警 ${WARNED} 处（0 表示上游结构与预期一致）"
echo "==== 替换后的包列表片段 ===="
# 末尾 || true：脚本开了 pipefail，head 提前退出会让 grep 吃到 SIGPIPE(141)。
grep -n -A1 'my_packages="' "${SH}" | head -n 6 || true

if [ "${STRICT}" -eq 1 ] && [ "${WARNED}" -gt 0 ]; then
  echo "::error::严格模式下发现 ${WARNED} 处上游结构告警，请按上面的提示检查" >&2
  exit 1
fi
