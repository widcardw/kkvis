#!/usr/bin/env bash
# 更新工程版本、提交版本变更、创建并推送对应 tag。
#
# 用法：
#   scripts/release.sh 0.0.7
#   scripts/release.sh 0.0.7 --dry-run
#
# About 页面从工程的 MARKETING_VERSION 读取版本；CI 会从同一个 tag
# 注入相同的 MARKETING_VERSION / CURRENT_PROJECT_VERSION。
set -euo pipefail

usage() {
    cat <<'EOF'
用法：scripts/release.sh <major.minor.patch> [--dry-run]

发布流程：校验工作区和 main 分支 → 更新工程版本 → 提交 → 创建 annotated tag
          → 原子推送提交与 tag。
--dry-run 只执行校验并显示计划，不修改文件、不提交、不创建或推送 tag。
EOF
}

fail() {
    echo "错误：$*" >&2
    exit 1
}

VERSION="${1:-}"
if [ "$VERSION" = "-h" ] || [ "$VERSION" = "--help" ] || [ -z "$VERSION" ]; then
    usage
    [ -n "$VERSION" ] && exit 0 || exit 1
fi

DRY_RUN=0
if [ "${2:-}" = "--dry-run" ]; then
    DRY_RUN=1
elif [ "$#" -gt 1 ]; then
    fail "不支持的参数 '$2'（查看 --help）"
fi

if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail "版本号需形如 0.0.7（不带 v 前缀），当前为 '$VERSION'"
fi
TAG="v$VERSION"
BUILD_NUMBER=$(awk -F. '{ printf "%d", $1 * 100 + $2 * 10 + $3 }' <<<"$VERSION")

cd "$(dirname "$0")/.."
PROJECT_FILE="kkvis.xcodeproj/project.pbxproj"
[ -f "$PROJECT_FILE" ] || fail "找不到 $PROJECT_FILE"

BRANCH=$(git rev-parse --abbrev-ref HEAD)
[ "$BRANCH" = "main" ] || fail "当前分支是 '$BRANCH'，请在 main 上发布"

if [ -n "$(git status --porcelain)" ]; then
    echo "错误：工作区有未提交改动，请先提交或清理：" >&2
    git status --short >&2
    exit 1
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    fail "tag $TAG 已存在"
fi

echo "==> 检查本地 main 是否落后远端"
git fetch --quiet origin main || fail "无法从 origin 获取 main"
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
    fail "本地 main 与 origin/main 不一致，请先 git pull / git push"
fi

REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/$TAG") || fail "无法检查远端 tag"
[ -z "$REMOTE_TAG" ] || fail "远端 tag $TAG 已存在"

if [ "$DRY_RUN" = "1" ]; then
    cat <<EOF
==> --dry-run：将执行以下操作，当前没有修改文件或 Git 引用：
    更新 $PROJECT_FILE
    MARKETING_VERSION = $VERSION
    CURRENT_PROJECT_VERSION = $BUILD_NUMBER
    提交 chore: set version to $VERSION
    创建 annotated tag $TAG
    原子推送 main 和 $TAG
EOF
    exit 0
fi

echo "==> 更新工程版本为 ${VERSION}（build ${BUILD_NUMBER}）"
python3 - "$PROJECT_FILE" "$VERSION" "$BUILD_NUMBER" <<'PY'
from pathlib import Path
import re
import sys

project_file = Path(sys.argv[1])
version, build_number = sys.argv[2:]
content = project_file.read_text()

for setting, value in (
    ("MARKETING_VERSION", version),
    ("CURRENT_PROJECT_VERSION", build_number),
):
    pattern = re.compile(
        rf"(?m)^([ \t]*{setting}[ \t]*=[ \t]*)[^;\r\n]+(;[ \t]*)$"
    )
    content, count = pattern.subn(rf"\g<1>{value}\g<2>", content)
    if count != 2:
        raise SystemExit(
            f"预期在 {project_file} 中找到 2 个 {setting} 设置，实际找到 {count}"
        )

project_file.write_text(content)
PY

git diff --check || fail "工程版本修改未通过 git diff --check"
git add "$PROJECT_FILE"
git commit -m "chore: set version to $VERSION"

echo "==> 创建 tag $TAG"
git tag -a "$TAG" -m "Release version $TAG"

echo "==> 原子推送 main 与 tag $TAG"
if ! git push --atomic origin HEAD:refs/heads/main "refs/tags/$TAG"; then
    echo "错误：推送失败；本地版本提交和 tag $TAG 已创建，请检查远端后再处理。" >&2
    exit 1
fi

REPO=$(git remote get-url origin | sed -E 's#^(git@|https://)github.com[:/]##; s#\.git$##')
cat <<EOF

==> 已推送 ${TAG}，工程 About 版本与 tag 一致。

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
