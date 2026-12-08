# 触摸板手指图标源文件

当前使用的是 **黑边 + 白色填充** 的 4 个 SVG：

| 手指 | 源文件 | 说明 |
|---:|---|---|
| 1 | `one-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 2 | `two-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 3 | `three-fill-svg.svg` | 512×512，黑边 + 白填充 |
| 4 | `four-fill-svg.svg` | 512×512，黑边 + 白填充 |

`_unused/` 是早期淘汰稿，已在仓库根 `.gitignore` 忽略，只在本机留底。

## 换图标

编辑 [`scripts/trackpad-icons/icons.conf`](../scripts/trackpad-icons/icons.conf) 里的路径，
然后运行：

```bash
scripts/trackpad-icons/convert.sh
```

也可以直接按 1–4 指顺序传 4 个 SVG：

```bash
scripts/trackpad-icons/convert.sh one.svg two.svg three.svg four.svg
```

脚本默认 `--mode auto`：

- SVG 里检测到多个显式颜色（当前黑边 + 白填充就是两个颜色）→ **original**：
  保留 PDF 自带颜色，并将 `kkvis/TrackpadIconArtworkMode.swift` 写成
  `preservesColors = true`。
- 只有一个颜色（或全部是 `currentColor`）→ **template**：
  PDF 只保留 alpha，颜色由 `TrackpadFingerIconTint` 在运行时决定。

## 两种模式

- `original`：适合黑边+白填充、多色图标。App 用 `.renderingMode(.original)`，忽略 tint。
- `template`：适合单色图标。App 用 template + `TrackpadFingerIconTint` 上色：
  - `.keycapTheme(theme)`：跟随键帽深色/浅色主题
  - `.fixed(color)`：深浅主题共用一套颜色

当前图标是 original，所以 `TrackpadFingerIconTint` 不参与颜色，只保留调用参数。

详细说明与参数见 [`scripts/trackpad-icons/README.md`](../scripts/trackpad-icons/README.md)。
