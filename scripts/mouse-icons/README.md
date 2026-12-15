# 鼠标点击图标转换

App 里的鼠标点击图标不是直接读 SVG，而是：

```text
SVG 源文件
  → rsvg-convert 生成矢量 PDF
  → kkvis/Assets.xcassets/MouseClick{Left,Right,Both}.imageset
  → Asset Catalog（template 或 original）
  → SwiftUI 根据 MouseClickIconArtworkMode 选择 template tint 或 .original
```

## 两种资源模式

| 模式 | PDF | Contents.json | App 渲染 |
|---|---|---|---|
| `template` | 颜色替换为白色，只用 alpha | `template-rendering-intent: template` | `.renderingMode(.template)` + `OverlayIconTint` |
| `original` | 保留 SVG 自带颜色 | `template-rendering-intent: original` | `.renderingMode(.original)`，忽略 tint |

当前图标是**黑边 + 白色填充 + 按下按键的浅蓝色填充**，必须用 `original`；template 会把这些颜色压成同一个 alpha，变成单色剪影。

## 自动模式

默认就是 `auto`：

- 任意一个 SVG 里检测到多个显式颜色（`#000000` + `#FFFFFF` 等）→ `original`
- 否则 → `template`

转换成功后，脚本会同步 `kkvis/MouseClickIconArtworkMode.swift`：

```swift
enum MouseClickIconArtworkMode {
    static let preservesColors = true   // original
}
```

`MouseClickIcon` 默认读取这个值，所以 App 和资源不会错配。

## 换图标的步骤

```bash
# 1) 默认方式：读取 icons.conf（left/right/both + SVG 路径）
scripts/mouse-icons/convert.sh

# 2) 直接传 3 个 SVG（左键/右键/左右键顺序）
scripts/mouse-icons/convert.sh left.svg right.svg both.svg

# 3) 强制单色 template（会警告多色 SVG）
scripts/mouse-icons/convert.sh --mode template left.svg right.svg both.svg

# 4) 强制原色 original
scripts/mouse-icons/convert.sh --mode original left.svg right.svg both.svg

# 5) 只输出到临时目录预览，不覆盖工程资源、不改 App 模式
scripts/mouse-icons/convert.sh --assets-dir /tmp/mouse-icons left.svg right.svg both.svg
```

## 说明

- 脚本会先把 3 个 SVG 全部转换到临时目录并校验，三个都成功后才覆盖工程资源；某个文件缺失时不会留下半套新图标。
- 使用默认资源目录时，脚本会同时更新 `MouseClickIconArtworkMode.swift`；使用 `--assets-dir` 预览时不会改 App 模式。
- **SVG 必须是透明背景**。带背景矩形会在 original/template 下都变成实心块。
- 脚本不会重绘、不会统一线宽或画布尺寸；视觉重量仍由 SVG 自身决定。
- `MouseClickIcon` 有一个 `preservesColors` 参数，默认取生成的 `MouseClickIconArtworkMode.preservesColors`；单个调用点可以覆盖。
- 即使源 SVG 没变，重新生成后 PDF 也可能因为 rsvg 内部对象编号产生二进制差异；只要渲染一致就正常。
- `rsvg-convert` 来自 librsvg：`brew install librsvg`。
