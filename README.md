# Phicomm N1 OpenWrt 构建仓库

用 GitHub Actions 自动完成两件事：

1. **编译插件**（Passwall / SSR-Plus / ZeroTier）→ 发布成独立 Release
2. **制作固件**（Amlogic s905d / Phicomm N1）→ 从上面的插件 Release 里取 apk 打进固件

---

## 目录结构

```
.github/
├── workflows/
│   ├── build-plugin.yml          # 【核心】可复用工作流，三个插件共用
│   ├── build-passwall.yml        # 入口：只传参数，编译 Passwall
│   ├── build-ssr-plus-new.yml    # 入口：只传参数，编译 SSR-Plus
│   ├── build-zerotier.yml        # 入口：只传参数，编译 ZeroTier
│   ├── build-n1.yml              # 固件构建（ImageBuilder + remake）
│   └── lint.yml                  # 工作流静态检查
└── scripts/
    ├── fetch-plugin-apks.sh      # 从本仓库 Release 下载插件 apk
    └── ssr-plus-golang.sh        # 替换 golang 工具链版本

Backup/                            # 优化前的原始 workflow，出问题时可临时换回
```

---

## 使用方式

### 一、编译某个插件

Actions → 选择对应工作流 → Run workflow → 填参数 → 运行。

四个参数在三个插件工作流里是一样的：

| 参数 | 说明 | 默认值 |
| --- | --- | --- |
| `sdk_url` | OpenWrt SDK 下载链接 | 25.12.6 armsr-armv8 |
| `arch_name` | 架构名，用于文件和 tag 命名 | `armsr-armv8` |
| `source_branch` | 插件源码分支 | 各插件不同 |
| `use_cache` | 是否使用下载缓存 | `true` |

产物会发布成 tag 形如 `ZeroTier-armsr-armv8-2026.12.06-0857` 的 Release。

### 二、制作固件

Actions → 制作 Phicomm N1 OpenWrt 固件 → Run workflow。

| 参数 | 说明 | 默认值 |
| --- | --- | --- |
| `openwrt_version` | OpenWrt 版本号 | `25.12.6` |
| `with_passwall` | 是否集成 Passwall | `false` |
| `with_ssr_plus` | 是否集成 SSR-Plus | `true` |
| `with_zerotier` | 是否集成 ZeroTier | `true` |
| `ophub_ref` | 上游 ophub 仓库的分支/commit/tag | `main`（始终拉最新） |
| `kernel_version` | 内核版本 | `6.18.y` |
| `default_ip` | 固件默认 LAN IP | `192.168.100.1` |
| `use_cache` | 是否使用下载缓存 | `true` |

**顺序很重要**：勾选某个插件之前，先确认该插件已有成功的 Release，否则固件构建会在「下载插件 apk」这一步明确失败。

---

## 本次优化做了什么

### 1. 三个插件工作流合并成一个可复用工作流

优化前，`build-passwall.yml` / `build-ssr-plus-new.yml` / `build-zerotier.yml` 的第 40–105 行是**逐字重复**的：检出 → 打时间戳 → 装依赖 → 缓存 → 下载并解压 SDK → 追加 feeds → feeds update/install → defconfig → 编译 → 收集 → 发布。

同一段逻辑存在三份拷贝，意味着：修一个 bug 要改三个文件，改漏一个就产生行为不一致；而且三份缓存 key 用的是同一个前缀，会互相污染。

现在抽出 `.github/workflows/build-plugin.yml`（`on: workflow_call`），三个入口文件只负责声明各自的 feeds、defconfig、编译目标。改构建逻辑只需要改一个地方。

**入门表单里的参数名、描述、默认值全部与原版一致**，已有的运行记录和书签不受影响。

### 2. 修复失效的中文语言包配置

三个工作流里都有这几行：

```yaml
CONFIG_LUCI_LANG_zh_cn=y
CONFIG_PACKAGE_luci-i18n-zerotier-zh-Hans=y
CONFIG_PACKAGE_luci-i18n-zerotier-zh_Hans=y
```

它们**全部是死配置**，不会产生任何效果。依据 luci 自身的定义（`luci.mk`）：

- `LUCI_LANG.zh_Hans=简体中文` —— 语言标识只有 `zh_Hans`，没有 `zh_cn`
- `LUCI_LC_ALIAS.zh_Hans=zh-cn` —— 翻译包名用的是别名 `zh-cn`
- 实际产物名 `luci-i18n-zerotier-zh-cn-26.328.10257.6839c87.apk` 也印证了这一点

现在改为真实存在的 `zh_Hans` / `zh-cn`。

### 3. 修复 Passwall 收集不到产物的问题

原版用 `make package/luci-app-passwall/compile` 编译。但 feeds install 之后包的路径由 `scripts/feeds` 决定，`package/feeds/<feed>/<包名>` 是它创建的**符号链接**，顶层 make 对这种写法并不总能命中 —— 这很可能是 Passwall 流水线长期 **0 个 Release** 的直接原因（旧的收集逻辑写死 `*/passwall_luci/*` 这类目录名，一旦不命中就静默产出空 Release）。

新的 `build-plugin.yml` 先试短路径 `package/<名字>`，不通再用 `find` 解析出的真实路径（`-xtype d`，能同时匹配真目录和指向目录的符号链接），两条候选都先 `-j$(nproc)` 再降级 `-j1 V=s`；全都失败才明确报错并打印 `package/feeds` 的真实结构。

收集阶段改成双通道：按 feed 目录名收集、按包名前缀收集，两路去重合并；如果最终一个文件都没有，直接失败并打印 `bin/packages` 的结构，不再产出空的 Release。

已实测：Passwall 首次成功产出 `luci-app-passwall`、`luci-i18n-passwall-zh-cn` 等 5 个 apk。

### 4. 上游 ophub 改为跟随最新代码

| 位置 | 优化前 | 优化后 |
| --- | --- | --- |
| ophub 源码 | `git clone --depth 1 ...` 跟随 main | 同样跟随 `main`（由 `ophub_ref` 控制，可临时改填 commit） |
| free-disk-space | `@main` | `@54081f1`（v1.3.1） |
| actions/checkout | `@v4` | `@11d5960`（v4） |
| actions/cache | `@v4` | `@0057852`（v4） |
| actions/upload-artifact | `@v4` | `@ea165f8`（v4） |
| action-gh-release | `@v2` | `@3bb1273`（v2） |
| golang 工具链 | 分支硬编码 `27.x` | 由 `golang_branch` 输入控制 |

ophub 上游保持跟随 `main`，这样不用盯着它更新，它修好的东西你也能第一时间拿到。代价是上游若改了 `imagebuilder.sh` 的结构，构建会失败——但这是**明确报错**，不是静默产出错固件：第 6 步精简包列表、第 8 步注入插件拷贝、第 9 步生成 uci-defaults，每一处都先断言锚点或包名存在，找不到就带着提示退出。

真出问题时的排查顺序：看日志里第一个 `::error::`，如果指向「找不到锚点」或「没找到某包列表」，说明上游改了写法；此时把 `ophub_ref` 填成一个已知可用的 commit sha（发布说明里会记录每次实际用的是哪个 commit），就能立刻锁回旧版本继续出固件，等你确认新版没问题再清空。

GitHub Actions 本身的 action 全部 pin 到 commit sha：它们是**次要依赖**，升级频率低且与固件无关，固定住可以避免某天 `@v4` 被推成不兼容的新版本。

### 5. 固件构建的其他修正

**命令注入**：旧版把 `${{ github.event.inputs.openwrt_version }}` 直接拼进 shell 命令。现在所有输入先转成 `env:` 里的环境变量，脚本只读变量，不再做字符串拼接。

**参数提前校验**：`kernel_version` 必须在 `6.12.y` / `6.18.y` 之内（remake 只认这两个），`default_ip` 必须是合法 IPv4，`openwrt_version` 必须只含数字和点。校验放在第 2 步，失败只需 1 分钟，而不是白跑 40 分钟。

**去掉 Docker/TTYD 的方式**：旧版对上游 bash 源码跑全局正则 `s/\b(docker(-compose)?|dockerd)\b\s*//g`。这会改动脚本里任何位置出现的 docker 字样（包括变量和注释）；更麻烦的是，一旦上游调整了包列表里单词的顺序，特征串匹配不上，`sed` 会静默变成空操作 —— 固件里照样带着 Docker，刷完才发现空间不够。现在改成精确替换那一段包名列表，并在匹配不到时输出 `::warning::`。

**插件 apk 的获取**：旧版用 heredoc 把一段 Python 塞进 `imagebuilder.sh`，靠 `curl` 取 Releases **第一页 30 条**判断"最新"。Release 超过 30 个之后就会下载到旧版本。现在提前用 `gh` CLI 分页拉取、显式按 tag 前缀 + 时间排序取最新，下载到 `$GITHUB_WORKSPACE/plugin-apks`，再往 `imagebuilder.sh` 插入一行纯粹的 `cp`。插件找不到 Release 时直接失败，不再静默产出缺插件的固件。

**uci-defaults 反复重跑**：旧脚本最后一条是 `[ -f "./full.sh" ] && ...`，目录不存在时返回非 0，OpenWrt 会认为脚本没跑完，于是**每次开机都重跑**。现在每步兜底，末尾显式 `exit 0`。

**产物匹配**：旧版 `sudo mv output/openwrt-*-rootfs.tar.gz ...`，通配符命中多个文件时 `mv` 会直接报错。现在取最新生成的那一个。

**Release tag 撞车**：旧 tag 精确到分钟，同一分钟内连开两次就冲突。现在追加 `-r${RUN_NUMBER}`。

**发布说明**：旧版在 YAML 里用 `${{ cond && '✔' || '❌' }}`，可读性差且容易误判（表达式返回空串时会落到后一个分支）。现在用普通 shell 生成 Markdown。

**新增**：`concurrency`（同分支不并发）、`timeout-minutes`（180 分钟兜底）、`upload-artifact`（失败时也能拿到产物和 config 排查）。

### 6. 新增基础设施

- `lint.yml` —— actionlint + shellcheck，改动 `.github/` 时自动跑，秒级反馈
- `fetch-plugin-apks.sh` / `ssr-plus-golang.sh` —— 把内联在 YAML 里的 shell 抽成独立脚本，可以单独 shellcheck、单独测试
- `Backup/` —— 优化前的四个 workflow 原件，万一新版不能用可以临时换回

---

## 出问题怎么办

**新版固件构建失败**：把 `Backup/` 里对应的 `.yml` 复制回 `.github/workflows/` 覆盖同名文件即可回到优化前的行为。`build-plugin.yml` 是新增文件，留着不影响旧的三个入口（但你覆盖回去的那三个已经不再引用它）。

**插件编译失败**：
1. 先看 `lint.yml` 是否报错
2. 再看是不是 SDK 版本和插件源码不匹配（改 `sdk_url` 或 `source_branch`）
3. SSR-Plus 的 Go 工具链问题，改 `golang_branch`

**固件构建报"未找到某个插件的 Release"**：先手动跑一次对应的插件工作流。这一步是刻意设计成失败的 —— 与其产出一个少插件的固件，不如当场报错。

---

## 注意事项

- 本仓库的 Release 是**插件源**，`build-n1` 会自动从这里取 apk。**不要随意删除插件 Release**。
- 固件构建用的是 `GITHUB_TOKEN`，插件工作流也是。没有依赖任何 PAT。
- 所有工作流都 pin 了 action 的 commit sha。升级时建议先在分支上试跑，确认没问题再合入。
