# 浮层指示图标源文件

目前有两组图标，均为 **黑边 + 白色填充** 的 512×512 SVG；鼠标图标另外用浅蓝色填充表示被按下的按键。

## 触摸板手指

| 手指 | 源文件 | 说明 |
|---:|---|---|
| 1 | `one-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 2 | `two-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 3 | `three-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 4 | `four-fill-svg.svg` | 512×512，黑边 + 白填充 |

`_unused/` 是早期淘汰稿，已在仓库根 `.gitignore` 忽略，只在本机留底。

## 鼠标点击

| 状态 | 源文件 | 说明 |
|---|---|---|
| 左键 | `left-click.svg` | 左键区域填充浅蓝色 |
| 右键 | `right-click.svg` | 右键区域填充浅蓝色 |
| 左右键同时 | `lr-click.svg` | 左右键区域都填充浅蓝色 |

鼠标图标的图层从下到上是：

1. 黑色鼠标外轮廓（`fill="#000000"`，实心，作为后续内部的底色与描边）；
2. 白色内部区域：未按下的按键、滚轮内部、下半部机身；
3. 被按下按键的浅蓝色填充（当前为 `#8AB4F8`）。

内部形状直接取自左右键互为镜像的干净区域（例如 `left-click.svg` 的左键区域来自
`right-click.svg` 中未加斜线的左键内部），所以去掉了旧版的斜线阴影，只保留外描边和分隔线。
想换按下颜色时，修改 SVG 里对应的 `fill="#8AB4F8"` 再运行转换脚本即可。
旧版带斜线的 SVG 备份在 `icon-assets/_unused/mouse-hatch/`（该目录被 `.gitignore` 忽略，仅本机留底）。

## 换图标

触摸板（1–4 指）：

```bash
scripts/trackpad-icons/convert.sh
```

也可以直接按 1–4 指顺序传 4 个 SVG：

```bash
scripts/trackpad-icons/convert.sh one.svg two.svg three.svg four.svg
```

鼠标（左键 / 右键 / 左右键同时按下）：

```bash
scripts/mouse-icons/convert.sh
```

也可以直接按顺序传 3 个 SVG：

```bash
scripts/mouse-icons/convert.sh left.svg right.svg both.svg
```

两个转换脚本都默认 `--mode auto`：

- SVG 里检测到多个显式颜色（当前黑边 + 白填充 + 浅蓝按下色）→ **original**：
  保留 PDF 自带颜色，并把对应的 `*IconArtworkMode.swift` 写成
  `preservesColors = true`。
- 只有一个颜色（或全部是 `currentColor`）→ **template**：
  PDF 只保留 alpha，颜色由 `OverlayIconTint` 在运行时决定。

## 两种模式

- `original`：适合黑边+白填充、多色图标。App 用 `.renderingMode(.original)`，忽略 tint。
- `template`：适合单色图标。App 用 template + `OverlayIconTint` 上色：
  - `.keycapTheme(theme)`：跟随键帽深色/浅色主题
  - `.fixed(color)`：深浅主题共用一套颜色

当前图标都是 original，所以 `OverlayIconTint` 不参与颜色，只保留调用参数。

详细说明与参数见 [`scripts/trackpad-icons/README.md`](../scripts/trackpad-icons/README.md) 和
[`scripts/mouse-icons/README.md`](../scripts/mouse-icons/README.md)。
