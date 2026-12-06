# Backup —— 优化前的原始 workflow

这里存放 2026-12 优化**之前**的四个 workflow 原件，逐字节保留，未做任何改动。

## 内容

| 文件 | 原始路径 | 大小 |
| --- | --- | --- |
| `build-n1.yml` | `.github/workflows/build-n1.yml` | 8526 B |
| `build-passwall.yml` | `.github/workflows/build-passwall.yml` | 4406 B |
| `build-ssr-plus-new.yml` | `.github/workflows/build-ssr-plus-new.yml` | 5142 B |
| `build-zerotier.yml` | `.github/workflows/build-zerotier.yml` | 4409 B |

## 为什么放在仓库根目录的 `Backup/` 而不是 `.github/workflows/` 下

GitHub 只识别 `.github/workflows/` **这一层**的 `.yml` / `.yaml` 文件作为工作流。

如果备份也放在那个目录里，四个旧文件会和新的同名文件冲突（不可能同名），或者被当成额外的工作流出现在 Actions 列表里 —— 每个都会多出一个可以手动触发的入口，点了就会用旧逻辑跑一次，非常容易误操作。

放在 `Backup/` 下它们只是普通文本文件，不会被 GitHub 解析。

## 怎么用

万一新版工作流跑不通，想临时回到优化前的行为：

```
把 Backup/build-n1.yml          复制到 .github/workflows/build-n1.yml
把 Backup/build-passwall.yml    复制到 .github/workflows/build-passwall.yml
把 Backup/build-ssr-plus-new.yml 复制到 .github/workflows/build-ssr-plus-new.yml
把 Backup/build-zerotier.yml    复制到 .github/workflows/build-zerotier.yml
```

覆盖之后旧的三个入口恢复原状。`build-plugin.yml` 和 `lint.yml` 是新增文件，留着不会影响它们（旧入口不引用 `build-plugin.yml`），但为了干净也可以一并删掉。

`lint.yml` 会对 `.github/` 跑 actionlint，旧文件里有几处它可能会报的问题（未 pin 的 `@main`、未加引号的表达式），如果换回旧文件后 lint 变红，把 `lint.yml` 一起删掉即可。

## 注意

- 这些是快照，**不会**跟着新版一起更新。当新版稳定运行一段时间、确认不需要回退之后，可以整个目录删掉。
- 原始文件的 blob sha256 前 8 位（与 GitHub 上的版本一致）：

| 文件 | blob sha | 字节数 |
| --- | --- | --- |
| `build-n1.yml` | `15df4a45` | 8526 |
| `build-passwall.yml` | `0e5b2956` | 4406 |
| `build-ssr-plus-new.yml` | `b42ae5de` | 5142 |
| `build-zerotier.yml` | `2a5db233` | 4409 |

对应的仓库基线 commit：`52b88c889e0fbc74bc9f225b11917e9f1d868d16`
