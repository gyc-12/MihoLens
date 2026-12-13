#!/usr/bin/env bash

set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 <tag> <version> [output_path]" >&2
  exit 1
fi

tag="$1"
version="$2"
output_path="${3:-release.md}"
source_branch="${SOURCE_BRANCH:-main}"

if [[ -z "${GITHUB_REPOSITORY:-}" ]]; then
  echo "GITHUB_REPOSITORY is required" >&2
  exit 1
fi

commit_sha="$(git rev-parse --short HEAD)"
commit_subject="$(git log -1 --pretty=%s)"
commit_date="$(git log -1 --date=iso-strict --pretty=%cd)"
repo_url="https://github.com/${GITHUB_REPOSITORY}"
download_base="${repo_url}/releases/download/${tag}"

cat >"$output_path" <<EOF
## Beta 预览

MihoLens 是基于 mihomo 的原生 macOS 菜单栏应用，支持代理管理、分流规则、网络检测和流量统计。适用于 macOS 13 及以上。首次使用请导入配置或订阅，应用不会读取其他客户端的数据。

将应用拖入「应用程序」后打开。预览版使用临时签名，未经过 Apple 公证。下载前请确认来源，校验文件与 DMG 同目录时可运行 \`shasum -a 256 -c 文件名.dmg.sha256\`。

该构建由 GitHub Actions 在 \`${source_branch}\` 分支手动触发生成。

- 发布标签：\`${tag}\`
- 版本号：\`${version}\`
- 提交：\`${commit_sha}\` ${commit_subject}
- 提交时间：${commit_date}

### 📥 下载地址 (Downloads)

请根据您的 Mac 处理器芯片选择对应的版本下载（普通用户建议下载带有 **[内置内核]** 的版本）：

| 🖥 平台架构 (Architecture) | 📦 内置 Mihomo 内核 (默认推荐) | 🛠️ 无内核纯净版 (适合高阶用户) |
| :--- | :--- | :--- |
| ![Apple Silicon](https://img.shields.io/badge/Apple_Silicon-M系列芯片-0071E3?style=flat-square&logo=apple&logoColor=white) | [MihoLens-${version}-apple-silicon.dmg](${download_base}/MihoLens-${version}-apple-silicon.dmg) | [MihoLens-${version}-apple-silicon-no-core.dmg](${download_base}/MihoLens-${version}-apple-silicon-no-core.dmg) |
| ![Intel](https://img.shields.io/badge/Intel-x86__64-0071C5?style=flat-square&logo=intel&logoColor=white) | [MihoLens-${version}-intel.dmg](${download_base}/MihoLens-${version}-intel.dmg) | [MihoLens-${version}-intel-no-core.dmg](${download_base}/MihoLens-${version}-intel-no-core.dmg) |
EOF
