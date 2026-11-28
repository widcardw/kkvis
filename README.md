# kkvis

> 为演示与录屏打造的 macOS 实时按键可视化工具。

kkvis 会在桌面上浮层实时显示你按下的每一个键，并支持三种不同的显示风格。它只读取按键事件用于显示，**不读取、不保存任何输入内容**。

## 功能

### 三种显示模式

| 模式 | 说明 |
| --- | --- |
| **独立键帽** | 每个按键显示为一个独立键帽，带立体按压效果与深色/浅色两套配色。松手后停留一小段时间再淡出。 |
| **按键分组** | 按键累积成一行气泡显示（类似日志滚屏）。宽度超出设定比例后，新气泡从下方出现、旧气泡上浮，并在停止输入后停留一段时间淡出。 |
| **Stage** | 单行滚动的字符缓冲区，底部常驻显示修饰键状态，长时间无输入可自动隐藏。 |

### 其他特性

- **修饰键组合完整显示**：`⌘⇧A` 会完整显示为 `⌘⇧A`；只有 Shift 时则直接体现为字符本身（`⇧1 → !`）。
- **重复按键折叠**：连续敲击同一按键折叠为 `A×3`（可在按键分组 / Stage 模式下关闭）。
- **菜单栏常驻**：可从系统托盘开始/停止捕获、切换显示模式、打开主界面或退出。
- **显示位置**：支持九个屏幕位置锚点。
- **多显示器**：默认跟随鼠标所在屏幕（鼠标在哪块屏，按键就显示在哪块屏）；也可固定指定某块显示器（按"显示器 1/2/…"选择），屏幕断开时自动回退主显示器。
- **字体与字号**：可选择首选字体与字号，缺字时自动回退。
- **输入监控权限**：首次使用需在「系统设置 → 隐私与安全性 → 输入监控」中允许。

## 系统要求

- macOS 26.0 或更高版本
- Xcode 26 或更高版本（构建）

## 构建与运行

```bash
git clone <repo-url>
cd kkvis
open kkvis.xcodeproj
```

在 Xcode 中选择 `kkvis` scheme 运行即可。首次启动时按提示授予「输入监控」权限。

也可以用命令行构建：

```bash
xcodebuild -project kkvis.xcodeproj -scheme kkvis -configuration Debug -sdk macosx build
```

## 隐私

kkvis 通过 `CGEventTap` 以 `.listenOnly` 模式监听按键事件，仅用于在屏幕上绘制按键显示。所有显示内容仅存在于内存中，不会被写入磁盘或上传。

## 项目结构

| 文件 | 职责 |
| --- | --- |
| `KKVisApp.swift` | App 入口，单窗口 / 单实例管理 |
| `ContentView.swift` | 设置界面 |
| `KeyDisplayModel.swift` | 按键事件监听与三种显示模式的逻辑 |
| `KeyOverlayController.swift` | 浮层面板（`NSPanel`）管理与视图组合 |
| `KeyOverlayConfiguration.swift` | 配置结构、枚举与键帽配色主题 |
| `KeyOverlayLayout.swift` | 全部几何计算 |
| `KeyLabel.swift` | 字体缓存与 keyCode → 字符映射 |
| `KeycapsOverlayView.swift` / `GroupedOverlayView.swift` / `StageOverlayView.swift` | 三种模式的视图 |
| `StatusBarController.swift` | 菜单栏图标与菜单 |

更多实现细节与设计决策见 [`AGENTS.md`](./AGENTS.md)。

## 许可证

[MIT](./LICENSE)
