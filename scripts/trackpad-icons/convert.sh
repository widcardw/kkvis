#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST="$ROOT/scripts/trackpad-icons/icons.conf"
ASSETS_DIR="$ROOT/kkvis/Assets.xcassets"
MODE="auto"
POSITIONAL=()

usage() {
  cat <<'USAGE'
用法：
  scripts/trackpad-icons/convert.sh
  scripts/trackpad-icons/convert.sh 1.svg 2.svg 3.svg 4.svg

默认读取 scripts/trackpad-icons/icons.conf（每行：手指序号 + SVG 路径）。
传入 4 个 SVG 时按 1/2/3/4 指顺序覆盖 manifest。

选项：
  --manifest PATH    指定 manifest
  --assets-dir DIR   指定 Assets.xcassets 目录
  --mode MODE        auto（默认）/ template / original
                     auto：检测到多个显式颜色时自动用 original，否则 template
                     template：单色 PDF，运行时用 TrackpadFingerIconTint 上色
                     original：保留 SVG 自带颜色（黑边+白填充等）
  -h, --help         显示帮助

说明：
  - template 模式会把 currentColor 替换成白色，并把资源标记为 template；
    颜色由 App 里的 TrackpadFingerIconTint 决定。
  - original 模式不改 SVG 颜色，资源标记为 original；
    App 会自动用 .renderingMode(.original)，忽略 tint。
  - 脚本只做转换，不重绘、不改线宽或画布尺寸。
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
      [[ $# -ge 2 ]] || { echo "error: --assets-dir 需要路径" >&2; exit 2; }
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

SOURCES=("" "" "" "")

if [[ ${#POSITIONAL[@]} -gt 0 ]]; then
  if [[ ${#POSITIONAL[@]} -ne 4 ]]; then
    echo "error: 请按 1/2/3/4 指顺序传入正好 4 个 SVG" >&2
    exit 2
  fi
  for i in 0 1 2 3; do
    path="${POSITIONAL[$i]}"
    [[ "$path" = /* ]] || path="$PWD/$path"
    SOURCES[$i]="$path"
  done
else
  [[ -f "$MANIFEST" ]] || { echo "error: 找不到 manifest: $MANIFEST" >&2; exit 1; }

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    count="${line%% *}"
    path="${line#* }"

    if [[ ! "$count" =~ ^[1-4]$ ]]; then
      echo "error: manifest 行格式错误（需要 1–4 + 空格 + 路径）：$line" >&2
      exit 1
    fi
    if [[ -n "${SOURCES[$((count - 1))]}" ]]; then
      echo "warning: manifest 里 $count 指重复出现，后一条生效" >&2
    fi
    SOURCES[$((count - 1))]="$path"
  done < "$MANIFEST"
fi

# 先解析并校验 4 个源文件，避免转换到一半才发现缺文件。
for i in 0 1 2 3; do
  count=$((i + 1))
  source="${SOURCES[$i]}"
  [[ -n "$source" ]] || { echo "error: 缺少 $count 指的 SVG" >&2; exit 1; }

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

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kkvis-trackpad-icons.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
STAGING="$TMP_DIR/staging"
mkdir -p "$STAGING"

DISPLAY_SOURCES=("" "" "" "")
PDF_SIZES=("" "" "" "")
WARNED_MULTI_COLOR=""

# 先全部转换到临时目录并校验；四个都成功后再覆盖工程资源，
# 避免某个 SVG 缺失时留下部分新图标。
for i in 0 1 2 3; do
  count=$((i + 1))
  source="${SOURCES[$i]}"
  tmp_svg="$TMP_DIR/finger-${count}.svg"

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

  imageset="$STAGING/TrackpadFinger${count}.imageset"
  mkdir -p "$imageset"
  pdf="$imageset/trackpad-finger-${count}.pdf"

  rsvg-convert -f pdf -o "$pdf" "$tmp_svg"

  if [[ ! -s "$pdf" ]]; then
    echo "error: $pdf 生成失败" >&2
    exit 1
  fi

  if [[ "$MODE" == template ]]; then
    cat > "$imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "trackpad-finger-${count}.pdf",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "template"
  }
}
JSON
  else
    cat > "$imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "trackpad-finger-${count}.pdf",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "original"
  }
}
JSON
  fi

  DISPLAY_SOURCES[$i]="${source#"$ROOT/"}"
  PDF_SIZES[$i]="$(stat -f%z "$pdf" 2>/dev/null || stat -c%s "$pdf")"
done

for i in 0 1 2 3; do
  count=$((i + 1))
  target="$ASSETS_DIR/TrackpadFinger${count}.imageset"
  mkdir -p "$target"
  cp "$STAGING/TrackpadFinger${count}.imageset/trackpad-finger-${count}.pdf" "$target/"
  cp "$STAGING/TrackpadFinger${count}.imageset/Contents.json" "$target/"

  display_dir="$target"
  [[ "$display_dir" == "$ROOT/"* ]] && display_dir="${display_dir#"$ROOT/"}"
  printf "  ✓ %d 指  %s -> %s (%s bytes)\n" \
    "$count" "${DISPLAY_SOURCES[$i]}" "$display_dir" "${PDF_SIZES[$i]}"
done

if [[ "$ASSETS_DIR" == "$ROOT/kkvis/Assets.xcassets" ]]; then
  if [[ "$MODE" == original ]]; then
    preserve="true"
  else
    preserve="false"
  fi
  cat > "$ROOT/kkvis/TrackpadIconArtworkMode.swift" <<SWIFT
// Generated by scripts/trackpad-icons/convert.sh — do not edit.
// template: 单色 PDF + tint；original: 保留 SVG 自带颜色（黑边+白填充等）。
enum TrackpadIconArtworkMode {
    static let preservesColors = $preserve
}
SWIFT
  echo "  ✓ 同步 TrackpadIconArtworkMode.preservesColors = $preserve"
else
  echo "  · 使用自定义 --assets-dir，未修改 App 的 TrackpadIconArtworkMode"
fi

echo "完成（mode=${MODE}）：重新构建 App 即可看到新图标。"
