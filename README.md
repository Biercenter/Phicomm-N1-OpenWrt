# Phicomm N1 OpenWrt 固件构建

基于 [ophub/amlogic-s9xxx-openwrt](https://github.com/ophub/amlogic-s9xxx-openwrt) 的
ImageBuilder + `remake`，为 **Phicomm N1（Amlogic s905d）** 制作 OpenWrt 固件；
同时用 OpenWrt SDK 预编译 Passwall / SSR-Plus / ZeroTier 插件，固件制作时自动拉取。

## 工作流一览

| 工作流 | 触发 | 作用 |
| --- | --- | --- |
| `build-passwall.yml` | 手动 | 用 SDK 编译 `luci-app-passwall` 的 apk，发布为 Release |
| `build-ssr-plus-new.yml` | 手动 | 编译 `luci-app-ssr-plus`（含 xray-core / mihomo），发布为 Release |
| `build-zerotier.yml` | 手动 | 编译 `luci-app-zerotier`（含 zerotier 本体），发布为 Release |
| `build-plugin.yml` | 被以上三个调用 | 通用插件编译逻辑（可复用工作流） |
| `build-n1.yml` | 手动 | 制作 N1 固件 `.img.gz` 并发布 Release |
| `lint.yml` | push / PR 改 `.github/**`、手动 | actionlint + shellcheck |
| `upstream-check.yml` | 每周一 03:17 UTC、手动 | 检查上游脚本结构与 Release 是否变化 |

### 使用顺序

1. 需要哪个插件，就先手动运行对应的插件编译工作流，等它发布 Release。
2. 再运行 `build-n1.yml`，勾选需要的插件；它会自动从本仓库 Release 下载最新 apk。
3. 固件生成在 Release 中，tag 形如 `openwrt_official_amlogic_s905d_<UTC 时间戳>`。

### build-n1.yml 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `openwrt_version` | `25.12.6` | OpenWrt 版本号 |
| `with_passwall` | `false` | 是否集成 Passwall |
| `with_ssr_plus` | `true` | 是否集成 SSR-Plus |
| `with_zerotier` | `true` | 是否集成 ZeroTier |
| `ophub_ref` | `main` | ophub 仓库的分支或 commit |
| `kernel_version` | `6.18.y` | 内核，支持 `6.12.y` / `6.18.y` |
| `default_ip` | `192.168.100.1` | 固件默认管理 IP |

### 插件编译参数

三个插件工作流都保留原有 4 个参数：`sdk_url`、`arch_name`（默认 `armsr-armv8`）、
`source_branch`、`use_cache`；`build-ssr-plus-new.yml` 额外提供 `golang_branch`
（默认 `27.x`，来自 `sbwml/packages_lang_golang`）。

## 仓库结构

```
.github/
├── scripts/
│   ├── patch-upstream-imagebuilder.sh   精简上游 imagebuilder.sh（移包、禁用匿名 API、修复 Makefile ABI 解析）
│   ├── fetch-amlogic-apk.sh             用 gh CLI 下载 luci-app-amlogic
│   ├── fetch-plugin-apks.sh             按严格前缀下载本仓库插件 apk
│   └── ssr-plus-golang.sh               替换 feeds/packages/lang/golang
└── workflows/
    ├── build-plugin.yml                 可复用插件编译工作流
    ├── build-passwall.yml
    ├── build-ssr-plus-new.yml
    ├── build-zerotier.yml
    ├── build-n1.yml
    ├── lint.yml
    └── upstream-check.yml
```

## 这次优化改了什么（目的 / 影响）

### 1. 插件工作流去重（`build-plugin.yml`）
- **目的**：三个插件工作流原本约 110 行几乎逐字重复。
- **影响**：SDK 下载/缓存、feeds、defconfig、编译、收集、发布集中一处维护；
  入口工作流只保留参数和插件差异。

### 2. 消除静默失败
- **缺失包不再被吞掉**：旧版 `find ... || true` 会在没产物时照样发布空 Release；
  现在收集数量为 0 或缺少 `required_packages` 会直接失败。
- **`SSR-Plus` / `Passwall` / `ZeroTier` 的编译失败**：多核失败后改为单线程 `V=s`
  重试，仍失败则整体失败，而不是靠 `||` 吞掉错误。
- **注入锚点缺失**：`sed -i '/Download other luci-app-xxx/r ...'` 找不到锚点时会
  静默什么都不做，现在会先检查锚点并断言注入成功。
- **上游包列表**：旧版对整份 bash 源码跑正则，注释/变量名里的 docker 也会被删，
  且词序变化时静默失效；现在只在 `my_packages="..."` 块内删包名，匹配不到会告警。
  只移除 `docker / docker-compose / dockerd` 和 `ttyd`，**保留 `containerd / runc`**
  （移除它们会让固件体积少约 35MB，与历史正常版本 325MB 不一致）。
- **下载校验**：`gh release download` 后校验文件大小与容器头（gzip `1f8b` 或
  APK v3 `ADB`），排除 HTML 错误页。

### 3. 修复缓存
- **SDK 缓存 key** 按 SDK 文件名（含版本）哈希，不再把 25.12.x 的 `dl` 缓存复用到
  24.10.x；同时解压 SDK 时保留已恢复的 `sdk_dir/dl`（旧版 `rm -rf sdk_dir` 会把它删掉）。
- **feeds 不重复追加**：每次在干净 SDK 上写入。

### 4. 修复注入 / 命令注入风险
- 用户输入全部通过 `env` 传入并在 `run:` 里用环境变量引用，不再把
  `${{ github.event.inputs.* }}` 直接拼进 shell；脚本对分支、URL、IP、包名做白名单校验。

### 5. 修复死配置与收集范围
- 旧版 `build-n1.yml` 里 `build` job 没有 `permissions: contents: write`（只有注释），
  已移到工作流顶层。
- Passwall/ZeroTier 去掉了不存在的 `zh-Hans` / `zh_Hans` 语言配置；
  ZeroTier 补编了 `zerotier` 本体。
- 收集产物按 feed 名 + 包名前缀取并集，捕获 SDK 自带的 `xray-core` / `mihomo` 等。

### 6. 下载方式
- `luci-app-amlogic` 与插件 apk 改用 runner 自带的 `gh` CLI（带 token、分页），
  不再匿名请求 GitHub API（避免 60 次/小时的 IP 限流导致十几分钟后才失败）。
- 插件 Release 按 tag 前缀 `<插件名>-<架构>-` + 时间倒序选择，而不是依赖 API 默认
  排序或名称包含匹配（旧版 `if '$NAME' in release['name']` 会被别的名字误命中）。

### 7. 其它
- tag 时间戳改为 UTC 精确到秒，避免同一分钟两次构建 tag 冲突。
- `zzz-custom-settings` 增加 `#!/bin/sh`、目录不存在时安全退出、执行失败可见。
- 新增 `lint.yml`、`upstream-check.yml`、`.gitignore`、本 README。

### 8. 修复 OpenWrt 25.12.6 ImageBuilder 的 APK ABI 解析
- **现象**：`make image` 报 `openwrt:section (no such package)`，导致 step 10
  「编译 RootFS 根文件系统」失败。
- **原因**：25.12.6 官方 ImageBuilder 的 `GetABISuffix` 用 `awk -F= '{print $2}'`
  解析 `apk query --fields tags` 输出；apk 3.x 在同一行输出多个 tag 时（如
  `openwrt:abiversion=1 openwrt:section=base`），会得到 `1 openwrt:section`，
  被 `FormatPackages` 当成包名。上游已在 openwrt/openwrt#21660 修复，但
  `v25.12.6` tag / 下载站 tarball 仍是旧写法。
- **修复**：`patch-upstream-imagebuilder.sh` 在 `rebuild_firmware()` 开头注入一段
  补丁，运行时把 ImageBuilder `Makefile` 的解析改为
  `tr ' ' '\n' | grep '^openwrt:abiversion=' | cut -d= -f2`；已含新写法或找不到
  旧写法时自动跳过，并断言 `rebuild_firmware()` 锚点存在。

## 故障排查

| 现象 | 可能原因 / 处理 |
| --- | --- |
| `找不到 my_packages="..." 赋值块` | 上游改了 imagebuilder.sh 结构；查看 `upstream-check.yml` 的失败日志并更新 `patch-upstream-imagebuilder.sh` |
| `在 ... 中找不到注入锚点` | 同上，锚点 `# Download other luci-app-xxx` 被改 |
| `缺少必需包` / `没有收集到任何 apk` | 编译未产出该包或产物路径变化；看 job 日志里的 `sdk_dir/bin/packages` 结构 |
| `未找到 [ X ] (armsr-armv8) 的可用 Release` | 先运行对应插件编译工作流，或取消勾选该插件 |
| `amlogic 必需包` 失败 | `ophub/luci-app-amlogic` 的 Release 资产结构变了，检查 `fetch-amlogic-apk.sh` |
| 固件里没有插件 | 插件 Release 的 tag 必须形如 `<插件名>-armsr-armv8-<时间戳>`，且包含本体 apk |
| `openwrt:section (no such package)` | 25.12.x ImageBuilder 的 APK ABI 解析 bug；`patch-upstream-imagebuilder.sh` 会自动注入修复，若失败查看 step 10 日志确认 `rebuild_firmware()` 锚点与 Makefile 片段 |

## 回滚

所有改动都在 git 历史里，可直接回到改动前：

```bash
# 回到本次改动前的提交
git checkout 52b88c8 -- .github/workflows
# 或恢复整个仓库
git checkout 52b88c8 -- .
```

备份 tag：`ab8b9a2`（改动前快照）。

## 权限与安全

- 只使用仓库自带的 `GITHUB_TOKEN`（`contents: write`），不需要 PAT。
- `persist-credentials: false`，避免凭据留在工作区。
- 未引入任何新的第三方 Action；现有 Action 固定到具体 commit SHA。

## 本地检查

```bash
# 脚本语法与静态检查（需要 bash + shellcheck）
for s in .github/scripts/*.sh; do bash -n "$s"; shellcheck -S warning -x "$s"; done
# 工作流检查（需要 actionlint）
actionlint -color
```

## N1 兼容性说明

- 设备：Amlogic s905d，`remake -b s905d`
- 内核：默认 `6.18.y`（可选 `6.12.y`）
- 默认 IP：`192.168.100.1`
- 固件格式：`.img.gz`
- 仍使用 ophub ImageBuilder 制作 rootfs，不改变 N1 的启动/分区方式
