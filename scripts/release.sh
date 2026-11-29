#!/usr/bin/env bash
# 发布新版本：检查状态 → 创建 tag → 推送（含 tag）→ 提示下一步。
#
# 用法：
#   scripts/release.sh 0.0.7            # 发布 0.0.7
#   scripts/release.sh 0.0.7 --dry-run  # 只建 tag，不推送
#
# 版本号不需要改工程文件：CI 以 tag 为准注入 MARKETING_VERSION /
# CURRENT_PROJECT_VERSION（见 .github/workflows/build.yml）。
#
# CI 规则：
#   推 v* tag          → Debug 构建验证（不打包、不上传）
#   基于该 tag 建 Release → Release 构建 + ad-hoc 签名 + 打包并上传附件
set -euo pipefail

usage() {
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}

VERSION="${1:-}"
DRY_RUN=0
if [ "$VERSION" = "-h" ] || [ "$VERSION" = "--help" ] || [ -z "$VERSION" ]; then
    usage $([ -z "$VERSION" ] && echo 1 || echo 0)
fi
[ "${2:-}" = "--dry-run" ] && DRY_RUN=1

if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "错误：版本号需形如 0.0.7（不带 v 前缀），当前为 '$VERSION'" >&2
    exit 1
fi
TAG="v$VERSION"

cd "$(dirname "$0")/.."
if [ ! -f kkvis.xcodeproj/project.pbxproj ]; then
    echo "错误：不在仓库目录内（找不到 kkvis.xcodeproj）" >&2
    exit 1
fi

BRANCH=$(git rev-parse --abbrev-ref HEAD)
if [ "$BRANCH" != "main" ]; then
    echo "错误：当前分支是 '$BRANCH'，请在 main 上发布" >&2
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo "错误：工作区有未提交改动，请先提交或清理：" >&2
    git status --short >&2
    exit 1
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "错误：tag $TAG 已存在" >&2
    exit 1
fi

echo "==> 检查本地 main 是否落后远端"
git fetch --quiet origin main
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
    echo "错误：本地 main 与 origin/main 不一致，请先 git pull / git push" >&2
    exit 1
fi

echo "==> 创建 tag $TAG"
git tag -a "$TAG" -m "Release version $TAG"

if [ "$DRY_RUN" = "1" ]; then
    echo "==> --dry-run：已建 tag，未推送。确认后执行："
    echo "    git push origin $TAG"
    exit 0
fi

echo "==> 推送 tag $TAG"
git push origin "$TAG"

REPO=$(git remote get-url origin | sed -E 's#^(git@|https://)github.com[:/]##; s#\.git$##')
cat <<EOF

==> 已推送 ${TAG}。

下一步（手动）：
  1. 等 tag 触发的 Debug 验证通过：
     https://github.com/$REPO/actions
  2. 通过后创建 Release：Releases → Draft a new release
     → 选择已存在的 tag $TAG → 填标题/说明 → Publish release
  3. Publish 会触发正式构建，自动把 kkvis-$TAG.zip 和 checksum.txt
     上传到该 Release。

用 gh CLI 的话：
  gh run watch --workflow build.yml
  gh release create $TAG --title "$TAG" --generate-notes
EOF
