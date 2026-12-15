# KKvis

> 为演示与录屏打造的 macOS 实时按键可视化工具。

KKvis 会在桌面上浮层实时显示你按下的每一个键，并支持三种不同的显示风格。它只读取按键与鼠标点击事件用于显示，**不读取、不保存任何输入内容**。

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
- **鼠标点击显示**：可显示鼠标左键、右键及左右键同时按下的图标（默认关闭，在设置中开启）。
- **菜单栏常驻**：可从系统托盘开始/停止捕获、切换显示模式、打开主界面或退出，图标随捕获状态变化。
- **显示位置**：支持九个屏幕位置锚点。
- **多显示器**：默认跟随鼠标所在屏幕（鼠标在哪块屏，按键就显示在哪块屏）；也可固定指定某块显示器，屏幕断开时自动回退主显示器。
- **中英双语界面**：界面语言可在设置中切换。
- **无沙盒限制**：以非沙盒方式运行，才能通过 `CGEventTap` 监听全局按键。

## 系统要求

- macOS 14.0 或更高版本
- Xcode 27.2（构建；工程使用 Xcode 27 项目格式，旧版 Xcode 打不开）

## 安装

从 [Releases](https://github.com/widcardw/kkvis/releases) 下载 `kkvis-<version>.zip`，解压后把 `KKvis.app` 拖到「应用程序」目录。

由于发布包未经 Apple 公证，首次打开会被 Gatekeeper 拦截。可以：

- 右键点击 App → 选择「打开」，或
- 执行 `xattr -dr com.apple.quarantine /Applications/kkvis.app`

首次使用需在「系统设置 → 隐私与安全性 → 输入监控」中允许 KKvis。

## 构建

```bash
git clone https://github.com/widcardw/kkvis.git
cd kkvis
open kkvis.xcodeproj
```

在 Xcode 中选择 `kkvis` scheme 运行。或用命令行：

```bash
xcodebuild -project kkvis.xcodeproj -scheme kkvis \
  -configuration Debug -destination 'platform=macOS' build
```

### 签名配置

仓库中的 project 保留了一个 `DEVELOPMENT_TEAM`（原作者的 Team ID），用于让原作者本机调试时
签名稳定 —— 否则每次重新编译 macOS 都会把 App 当成新程序，需要重新授予「输入监控」权限。

如果你不是原作者，**请改成自己的签名设置**，否则会因找不到对应证书而构建失败。任选其一：

- **Xcode 界面**：选中 `kkvis` target → Signing & Capabilities → 勾选 *Automatically manage signing*
  并选择你自己的 Team（没有付费账号可以用免费的 Personal Team）。
- **命令行**：构建时覆盖配置，无需改动仓库文件：

  ```bash
  xcodebuild -project kkvis.xcodeproj -scheme kkvis \
    -configuration Debug -destination 'platform=macOS' \
    CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<你的TeamID> build
  ```

  或者完全不签名（能运行，但每次重新编译都要重新授权输入监控）：

  ```bash
  xcodebuild -project kkvis.xcodeproj -scheme kkvis \
    -configuration Debug -destination 'platform=macOS' \
    CODE_SIGNING_ALLOWED=NO build
  ```

## 发布

通过发布脚本统一更新工程版本和 Git tag：脚本会把版本写入
`MARKETING_VERSION`，按 CI 使用的规则更新 `CURRENT_PROJECT_VERSION`，提交版本变更后创建对应 tag。
About 页面读取工程版本；CI 也会从同一 tag 注入相同的版本号进行构建。

在 `main` 上（工作区干净、已同步）执行：

```bash
scripts/release.sh 0.0.7
```

脚本会更新版本并提交，然后创建 `v0.0.7` 的 annotated tag，将提交和 tag 原子推送。之后：

1. 等 tag 触发的「Build」里的 **Debug 验证**通过（不打包、不上传）：<https://github.com/widcardw/kkvis/actions>
2. GitHub → Releases → *Draft a new release* → 选已有 tag `v0.0.7` → 填写说明 → **Publish release**
3. Publish 触发正式构建，自动把 `kkvis-v0.0.7.zip` 和 `checksum.txt` 上传到该 Release

用 `gh` 的话，第 1、2 步可以这样：

```bash
gh run watch --workflow build.yml
gh release create v0.0.7 --title v0.0.7 --generate-notes
```

发布前预演（不会修改文件或 Git 引用）：

```bash
scripts/release.sh 0.0.7 --dry-run
```

不要直接手工打 tag；用发布脚本可确保工程版本、About 页面与 tag 保持一致。
日常 push / PR 不会触发构建。

## 隐私

KKvis 通过 `CGEventTap` 以 `.listenOnly` 模式监听按键与鼠标点击事件，仅用于在屏幕上绘制按键/鼠标显示。所有显示内容仅存在于内存中，不会被写入磁盘或上传。

## 项目结构

| 文件 | 职责 |
| --- | --- |
| `KKVisApp.swift` | App 入口、`AppDelegate`（单窗口 / 禁全屏 / 关窗不退出） |
| `ContentView.swift` | 设置界面 |
| `InterfaceLanguage.swift` | 界面语言选择与 AppKit 侧本地化 |
| `KeyDisplayModel.swift` | 按键事件监听与三种显示模式的逻辑 |
| `KeyOverlayConfiguration.swift` | 配置结构、枚举与键帽配色主题 |
| `KeyOverlayLayout.swift` | 几何计算与屏幕解析 |
| `KeyLabel.swift` | 字体缓存与 keyCode → 字符映射 |
| `KeyOverlayController.swift` | 浮层面板（`NSPanel`）管理与视图组合 |
| `KeycapsOverlayView.swift` / `GroupedOverlayView.swift` / `StageOverlayView.swift` | 三种模式的视图 |
| `MouseClickIcon.swift` | 鼠标点击图标视图 |
| `TrackpadFingerIcon.swift` | 触摸板手指图标视图 |
| `StatusBarController.swift` | 菜单栏图标与菜单 |

更多实现约束与设计决策见 [`AGENTS.md`](./AGENTS.md)。

## 许可证

[MIT](./LICENSE)
