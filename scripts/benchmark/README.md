# KKvis 浮层 Benchmark

用合成按键复现"滚键盘"负载（默认 8 个键同时按住、每 60 ms 轮换），测量 kkvis 进程的 CPU。

工具由两部分组成：

- `kkdriver.swift`：合成按键驱动。按「开始显示」、隐藏设置窗口、创建不可见的 key-sink 前台窗口，按 `roll` / `seq` / `burst` 模式发键；被 Ctrl-C 时会释放所有按住的键。
- `benchmark.sh`：构建（或复用）Release App、逐个模式跑 kkdriver、用 `ps -o cputime=` 差分算 CPU、最后恢复 UserDefaults 和原先运行的 App。

## 快速开始

```bash
# 默认：三种模式，roll 8 键 / 60ms，每种 20 秒 x 2 次
scripts/benchmark/benchmark.sh

# 只测 grouped
scripts/benchmark/benchmark.sh --modes grouped

# 用已经构建好的 App，跳过编译
scripts/benchmark/benchmark.sh --app /path/to/kkvis.app --no-build
```

首次运行会在 `scripts/benchmark/.build/` 下编译 Release App 和 kkdriver；该目录已被 `.gitignore` 忽略。

## 前置权限

1. **终端 / IDE** 需要「辅助功能」权限（kkdriver 要发 `CGEvent`、用 AX 按按钮）：
   系统设置 → 隐私与安全性 → 辅助功能。
2. **kkvis** 需要「输入监控」权限（App 自己的 `CGEventTap`）：
   系统设置 → 隐私与安全性 → 输入监控。

没有权限时脚本会明确报错；`kkdriver` 会在测量前检查浮层窗口是否真的出现，不会静默测到 0%。

## 常用参数

| 参数 | 说明 |
|---|---|
| `--modes keycaps,grouped,stage` | 要测的模式（默认全部） |
| `--duration 20` | 每次测量时长（秒） |
| `--repeat 2` | 每个模式重复次数，输出平均值 |
| `--pattern roll\|seq` | 默认 `roll`（多键同时按住 + 轮换）；`seq` 是单键串行 |
| `--width 8` | roll 同时按住的键数 |
| `--step 60` | roll 轮换间隔 / seq 按键间隔（毫秒） |
| `--single` | seq 模式只按同一个键 |
| `--position bottomLeft` | 覆盖 `overlay.position`（默认 `bottomCenter`） |
| `--press-effect on\|off` | 覆盖 keycaps 按压效果 |
| `--set key=value` | 覆盖任意 UserDefaults，可重复；自动识别 bool/int/float/string |
| `--sample` | 同时用 `sample(1)` 抓调用栈，存到 `.build/samples/` |
| `--app <path>` `--no-build` | 直接使用已有 App，跳过构建 |

### 位置 A/B 示例

```bash
APP=scripts/benchmark/.build/xcode/Build/Products/Release/kkvis.app
scripts/benchmark/benchmark.sh --app "$APP" --no-build --modes grouped --position bottomLeft  --duration 20 --repeat 1
scripts/benchmark/benchmark.sh --app "$APP" --no-build --modes grouped --position bottomCenter --duration 20 --repeat 1
```

同一会话里交替跑，避免后台负载漂移。实测 grouped 在 `bottomLeft` 比 `bottomCenter` 低约 1.3 个点（14.0/13.8% vs 15.2/15.2%）：对齐方式换成 leading 后，气泡左边缘固定、只向右增长；居中模式下每次变宽左右两边都要移动。

## 输出

```
==> grouped
  run 1:  15.2%  (3.03 s / 20 s)

==> 结果（进程 CPU，单核百分比；roll 8/60，20s x 1）
mode       avg CPU   runs
grouped      15.2%   15.2
```

- 百分比是**单核**占比：0.15 ≈ 0.15 个核。
- CPU 时间来自 `ps -o cputime=` 前后差分，不依赖 Instruments。

## 测量方法与边界

每轮的流程：

1. 设置 `overlay.displayStyle` / `overlay.position` 等（只改 benchmark 需要的键）；
2. 启动 App，等主窗口出现；
3. kkdriver 按「开始显示」、关闭设置窗口、抢前台 key-sink；
4. 等 1 秒预热，确认浮层窗口存在；
5. 记录 `cputime`，保持按键 `DURATION` 秒，再记录一次；
6. 关闭 App。

结束后 `defaults import` 恢复整个 `win.widcard.kkvis` 域，并重新打开测量前正在运行的 App。

注意：

- **后台负载会让绝对值波动 ±1–2 点**（Chrome、WindowServer、Xcode 索引都会影响）。比较小差异时，务必在同一会话里交替 A/B，不要跨时间比较单次数值。
- 只测 kkvis 进程 CPU，**不含 WindowServer / GPU / 电量**；需要时配合 Activity Monitor 或 `powermetrics`。
- 合成的按键走 `.cghidEventTap`，kkdriver 会检查 key-sink 是否成为前台；如果失败会直接退出，避免把按键打进别的 App。
- kkdriver 结束时会先逐个释放按键（间隔 2ms），再等 0.8s 才退出。如果驱动释放后立刻退出，系统可能在目标 App 处理前丢掉最后一批 keyUp，看起来像“按键滞留”（实测 6 轮里有 1 轮），排查 App 侧问题时要使用带等待的驱动。
- 本工具是本地性能回归用，不适合 CI（CI 环境没有辅助功能 / 输入监控权限）。

## kkdriver 单独使用

`benchmark.sh` 会在 `.build/kkdriver` 生成可执行文件，也可以直接拿来测某个已运行的 App：

```bash
# 查辅助功能权限
scripts/benchmark/.build/kkdriver --check

# 对 pid 连续 20 秒：8 键同时按住，每 60ms 轮换
scripts/benchmark/.build/kkdriver <pid> 20 roll 8 60

# 单键串行：每 100ms 按一次、按住 60ms
scripts/benchmark/.build/kkdriver <pid> 20 seq 100 60

# 同一个键连按（用于 grouped 的 keys.count 对照）
scripts/benchmark/.build/kkdriver <pid> 20 seq 100 60 single

# 一次按 8 个键、保持 400ms，松开后停 400ms
scripts/benchmark/.build/kkdriver <pid> 20 burst 8 400 400

# 目标进程是否有浮层窗口（脚本用它做前置检查）
scripts/benchmark/.build/kkdriver --has-overlay <pid>
```

退出码：`0` 成功，`2` 无辅助功能权限，`3` App 未进入监听，`4` key-sink 未能前台，`64` 参数错误。
