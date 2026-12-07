# 触摸板手指图标源文件

App 只使用下面 4 个文件，并转换为 `kkvis/Assets.xcassets/TrackpadFinger{1..4}.imageset` 的矢量 PDF：

| 手指 | 源文件 | 说明 |
|---:|---|---|
| 1 | `hand-finger.svg` | 24×24，stroke 2 |
| 2 | `two-fingers.svg` | 48×48，stroke 4 |
| 3 | `three.svg` | 48×48，stroke 4 |
| 4 | `four-finger-03.svg` | 24×24，已把 stroke 1.5 改为 2，与 1 指统一线宽 |

`_unused/` 是淘汰稿（`three-finger-04`、`two-finger-04`、`victory-finger-02`），
已在仓库根 `.gitignore` 忽略，只在本机留底。

重新生成 PDF（把 `currentColor` 换成白色，模板渲染只看 alpha）：

```bash
sed 's/currentColor/#ffffff/g' icon-assets/hand-finger.svg > /tmp/touch-1.svg
rsvg-convert -f pdf -o kkvis/Assets.xcassets/TrackpadFinger1.imageset/trackpad-finger-1.pdf /tmp/touch-1.svg
```

4 个 imageset 的 `Contents.json` 都设置了：

- `preserves-vector-representation: true`
- `template-rendering-intent: template`

因此深色/浅色键帽主题都能通过 `foregroundStyle` 上色。
