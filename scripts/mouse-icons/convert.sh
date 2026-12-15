#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST="$ROOT/scripts/mouse-icons/icons.conf"
ASSETS_DIR="$ROOT/kkvis/Assets.xcassets"
MODE="auto"
POSITIONAL=()

usage() {
  cat <<'USAGE'
用法：
  scripts/mouse-icons/convert.sh
  scripts/mouse-icons/convert.sh left.svg right.svg both.svg

默认读取 scripts/mouse-icons/icons.conf（每行：left/right/both + SVG 路径）。
传入 3 个 SVG 时按 左键 / 右键 / 左右键 顺序覆盖 manifest。

选项：
  --manifest PATH    指定 manifest
  --assets-dir DIR   指定 Assets.xcassets 目录
  --mode MODE        auto（默认）/ template / original
                     auto：检测到多个显式颜色时自动用 original，否则 template
                     template：单色 PDF，运行时用图标 tint 上色
                     original：保留 SVG 自带颜色（黑边+白填充等）
  -h, --help         显示帮助

输出：
  kkvis/Assets.xcassets/MouseClickLeft.imageset
  kkvis/Assets.xcassets/MouseClickRight.imageset
  kkvis/Assets.xcassets/MouseClickBoth.imageset
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest)
      [[ $# -ge 2 ]] || { echo "error: --manifest 需要路径" >&2; exit 2; }
      MANIFEST="$2"
      shift 2
      ;;
    --assets-dir)
      [[ $# -ge 2 ]] || { echo "error: --assets-dir 需要目录" >&2; exit 2; }
      ASSETS_DIR="$2"
      shift 2
      ;;
    --mode)
      [[ $# -ge 2 ]] || { echo "error: --mode 需要 auto、template 或 original" >&2; exit 2; }
      MODE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        POSITIONAL+=("$1")
        shift
      done
      break
      ;;
    -*)
      echo "error: 未知选项 $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

[[ "$MANIFEST" = /* ]] || MANIFEST="$ROOT/$MANIFEST"
[[ "$ASSETS_DIR" = /* ]] || ASSETS_DIR="$ROOT/$ASSETS_DIR"

case "$MODE" in
  auto|template|original) ;;
  *)
    echo "error: --mode 只能是 auto、template 或 original，收到: $MODE" >&2
    exit 2
    ;;
esac
REQUESTED_MODE="$MODE"

if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "error: 找不到 rsvg-convert，请先安装 librsvg：" >&2
  echo "  brew install librsvg" >&2
  exit 1
fi

KEYS=(left right both)
SOURCES=("" "" "")

if [[ ${#POSITIONAL[@]} -gt 0 ]]; then
  if [[ ${#POSITIONAL[@]} -ne 3 ]]; then
    echo "error: 请按 左键/右键/左右键 顺序传入正好 3 个 SVG" >&2
    exit 2
  fi
  for i in 0 1 2; do
    path="${POSITIONAL[$i]}"
    [[ "$path" = /* ]] || path="$PWD/$path"
    SOURCES[$i]="$path"
  done
else
  [[ -f "$MANIFEST" ]] || { echo "error: 找不到 manifest: $MANIFEST" >&2; exit 1; }

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    key="${line%% *}"
    path="${line#* }"

    case "$key" in
      left) index=0 ;;
      right) index=1 ;;
      both) index=2 ;;
      *)
        echo "error: manifest 行格式错误（需要 left/right/both + 空格 + 路径）：$line" >&2
        exit 1
        ;;
    esac
    if [[ -n "${SOURCES[$index]}" ]]; then
      echo "warning: manifest 里 $key 重复出现，后一条生效" >&2
    fi
    SOURCES[$index]="$path"
  done < "$MANIFEST"
fi

# 先解析并校验 3 个源文件，避免转换到一半才发现缺文件。
for i in 0 1 2; do
  key="${KEYS[$i]}"
  source="${SOURCES[$i]}"
  [[ -n "$source" ]] || { echo "error: 缺少 $key 的 SVG" >&2; exit 1; }

  source="${source/#\~/$HOME}"
  [[ "$source" = /* ]] || source="$ROOT/$source"
  [[ -f "$source" ]] || { echo "error: 找不到 SVG: $source" >&2; exit 1; }
  SOURCES[$i]="$source"
done

color_count_for_file() {
  local file="$1"
  local matches
  matches="$(grep -oE '#[0-9a-fA-F]{3,8}|rgba?\([^)]*\)' "$file" 2>/dev/null || true)"
  if [[ -z "$matches" ]]; then
    echo 0
    return
  fi
  printf '%s\n' "$matches" | sed 's/[[:space:]]//g' | sort -u | wc -l | tr -d ' '
}

# auto：任意一个 SVG 含多个显式颜色就按 original 处理，
# 这样黑边+白填充不会被 template 压成单色剪影。
if [[ "$MODE" == auto ]]; then
  for source in "${SOURCES[@]}"; do
    if [[ "$(color_count_for_file "$source")" -gt 1 ]]; then
      MODE="original"
      break
    fi
  done
  if [[ "$MODE" == auto ]]; then
    MODE="template"
  fi
  printf "  · auto：检测到多色 SVG → %s\n" "$MODE"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kkvis-mouse-icons.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
STAGING="$TMP_DIR/staging"
mkdir -p "$STAGING"

DISPLAY_SOURCES=("" "" "")
ASSET_NAMES=("" "" "")
PDF_NAMES=("" "" "")
PDF_SIZES=("" "" "")
WARNED_MULTI_COLOR=""

# 先全部转换到临时目录并校验；3 个都成功后再覆盖工程资源。
for i in 0 1 2; do
  key="${KEYS[$i]}"
  source="${SOURCES[$i]}"
  case "$key" in
    left) asset="MouseClickLeft"; pdf_name="mouse-click-left.pdf" ;;
    right) asset="MouseClickRight"; pdf_name="mouse-click-right.pdf" ;;
    both) asset="MouseClickBoth"; pdf_name="mouse-click-both.pdf" ;;
  esac
  tmp_svg="$TMP_DIR/mouse-${key}.svg"

  if [[ "$MODE" == template ]]; then
    # 模板只看 alpha；currentColor 换成白色，方便预览和确认形状。
    sed 's/currentColor/#ffffff/g; s/currentcolor/#ffffff/g' "$source" > "$tmp_svg"

    # 只有显式指定 template 时，多色 SVG 才给出警告；auto 已经自动选了 original。
    if [[ "$REQUESTED_MODE" == template ]]; then
      color_count="$(color_count_for_file "$source")"
      if [[ "$color_count" -gt 1 && "$WARNED_MULTI_COLOR" != *"|$source|"* ]]; then
        WARNED_MULTI_COLOR+="|$source|"
        printf "warning: %s 含多个显式颜色；template 会压成单色。黑边+白填充请用 --mode original\n" \
          "${source#"$ROOT/"}" >&2
      fi
    fi
  else
    # original：完全保留 SVG 自带颜色，交给 Asset Catalog 和 SwiftUI 原样渲染。
    cp "$source" "$tmp_svg"
  fi

  imageset="$STAGING/${asset}.imageset"
  mkdir -p "$imageset"
  pdf="$imageset/$pdf_name"

  rsvg-convert -f pdf -o "$pdf" "$tmp_svg"

  if [[ ! -s "$pdf" ]]; then
    echo "error: $pdf 生成失败" >&2
    exit 1
  fi

  if [[ "$MODE" == template ]]; then
    rendering_intent="template"
  else
    rendering_intent="original"
  fi
  cat > "$imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "$pdf_name",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "$rendering_intent"
  }
}
JSON

  DISPLAY_SOURCES[$i]="${source#"$ROOT/"}"
  ASSET_NAMES[$i]="$asset"
  PDF_NAMES[$i]="$pdf_name"
  PDF_SIZES[$i]="$(stat -f%z "$pdf" 2>/dev/null || stat -c%s "$pdf")"
done

for i in 0 1 2; do
  target="$ASSETS_DIR/${ASSET_NAMES[$i]}.imageset"
  mkdir -p "$target"
  cp "$STAGING/${ASSET_NAMES[$i]}.imageset/${PDF_NAMES[$i]}" "$target/"
  cp "$STAGING/${ASSET_NAMES[$i]}.imageset/Contents.json" "$target/"

  display_dir="$target"
  [[ "$display_dir" == "$ROOT/"* ]] && display_dir="${display_dir#"$ROOT/"}"
  printf "  ✓ %s  %s -> %s (%s bytes)\n" \
    "${KEYS[$i]}" "${DISPLAY_SOURCES[$i]}" "$display_dir" "${PDF_SIZES[$i]}"
done

if [[ "$ASSETS_DIR" == "$ROOT/kkvis/Assets.xcassets" ]]; then
  if [[ "$MODE" == original ]]; then
    preserve="true"
  else
    preserve="false"
  fi
  cat > "$ROOT/kkvis/MouseClickIconArtworkMode.swift" <<SWIFT
// Generated by scripts/mouse-icons/convert.sh — do not edit.
// template: 单色 PDF + tint；original: 保留 SVG 自带颜色（黑边+白填充等）。
enum MouseClickIconArtworkMode {
    static let preservesColors = $preserve
}
SWIFT
  echo "  ✓ 同步 MouseClickIconArtworkMode.preservesColors = $preserve"
else
  echo "  · 使用自定义 --assets-dir，未修改 App 的 MouseClickIconArtworkMode"
fi

echo "完成（mode=${MODE}）：重新构建 App 即可看到新图标。"
