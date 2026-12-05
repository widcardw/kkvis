# keycaps 偶发按键滞留调研

日期：2026-12-06
范围：keycaps 模式下"个别按过的键残留在屏幕上"（调研 + 已实施修复）
附：锁屏后浮层只在一个桌面显示（按约定本轮不处理，仅在末尾记录假设）

---

## 0. 结论摘要

1. **滞留不是 SwiftUI 渲染或异步更新造成的**。残留时浮层本身渲染正常，是 `KeyDisplayModel` 里那个键还在：
   - 要么还在 `pressedKeyCodes`（keyUp 没被处理）；
   - 要么已经从 `pressedKeyCodes` 移除，但 `displayedKeys` 里还在（释放计时器没把键删掉）。
2. 本次测试复现到的残留，**都是 keyUp 丢了**：只给残留的键补发 keyUp，1 秒后（`releaseDuration`）浮层自动隐藏；如果是"计时器丢了"，补 keyUp 会被 guard 忽略，残留不会消失。
3. 能丢 keyUp 的典型条件是 **event tap 被系统禁用或在断档期间丢事件**：secure input（密码框）、锁屏/休眠/唤醒、快速用户切换、主线程长时间阻塞导致 tap timeout。App 重新启用 tap 后不会核对"哪些键其实已经松开"，于是留下幽灵按键。
4. 测试工具本身也有一个**假阳性**：kkdriver 释放最后一批键后立刻退出，系统可能丢掉最后几个 keyUp；旧版 6 轮里复现 1 轮，每次都是最后按住的 5 个键。已修复（逐个释放 + 退出前等待 0.8 秒），修复后同样压力 6/6 干净。
5. 另一个相关隐患：`setDisplayStyle` 切换模式时只清 `displayedKeys`，**不清 `pressedKeyCodes`**。所以"切显示模式能清掉残留"只是屏幕清了，pressed 里的幽灵还在。（已修复，见 4.4）
6. 测试还发现：secure input 或进程停止 1.5–4 秒后，App 的 event tap **没有恢复**（按住键也没有浮层）。这比单个键滞留更严重，建议单独修。（已修复，见 4.1/4.2）
7. 锁屏后只在桌面 1 显示，大概率是 NSPanel 的 Space 绑定问题，和本次滞留不是同一条路径。

---

## 1. keycaps 的状态流转

```
keyDown  ──> pressedKeyCodes.append(keyCode)
         └─> displayedKeys.append/update(DisplayedKey)

keyUp    ──> pressedKeyCodes.removeAll { == keyCode }
         └─> scheduleRelease(keyCode, after: releaseDuration)
                 └─> releaseWorkItems[keyCode] = DispatchWorkItem
                         └─> 到点后 expire(keyCode)
                                 └─> displayedKeys.removeAll { == keyCode }
```

由此可以推出滞留的两个必要条件：

- **keyUp 丢失**：`pressedKeyCodes` 里一直有这个键 → 不会安排释放 → 键永久留在 `displayedKeys`。
  - 之后再按同一个键：`handle` 开头的 `guard !pressedKeyCodes.contains(keyCode)` 会挡住 keyDown；
  - 但之后这个键的 keyUp 会被处理（因为 pressed 里还有），于是"过一会自己消失"。
  - 切换显示模式会清 `displayedKeys`，所以屏幕看起来被清理，但 pressed 里的幽灵还在。
- **keyUp 处理了、释放计时器没跑**：`pressedKeyCodes` 干净，`displayedKeys` 残留。
  - 下一次在"所有键都已松开"的状态下按任意键会走 `clearReleasedKeys()`，把残留一起清掉，也会表现为"过一会自己消失"。
  - 但代码里没找到可靠的丢计时器路径：主线程串行、keyDown 会取消旧 timer、`setReleaseDuration` 只在 `releaseTimes` 存在时重排；这条概率较低。

**区分两者的办法**：只给残留的键补发 keyUp。

- 补 keyUp 后（等过 `releaseDuration`）消失 → 之前是 pressed 幽灵（keyUp 丢失）。
- 补 keyUp 后仍然残留 → 是 displayed 残留（计时器/更新问题）。

---

## 2. 测试与复现

所有测试都是 Release 构建、设置窗口关闭、keycaps、`releaseDuration = 1s`。

### 2.1 受控漏 keyUp（确认症状机制）

用驱动压住 8 个键，在结束前故意漏掉部分 keyUp：

- 浮层留下这些键，后续补按的新键出现在它们右边；
- 只补发残留键的 keyUp，1.6 秒后浮层自动隐藏。

说明"漏一个 keyUp"就能完整复现用户描述的滞留形态。

### 2.2 滚键盘压力（旧驱动 vs 修复后）

压测方法：`kkdriver <pid> 10 roll 8 20`（8 键同时按住、每 20ms 轮换），结束后等 2.5 秒，用 `kkdriver --has-overlay <pid>` 判断浮层是否还活着（还活着 = 有残留）。

| 驱动版本 | 轮数 | 结果 |
|---|---:|---|
| 旧：释放后立即退出 | 6 | 第 3 轮残留 `a s d f g`（正好是最后按住的一批键） |
| 旧：释放后立即退出（另一轮） | 6 | 第 3 轮残留 `'` `[` |
| 新：逐个 keyUp 间隔 2ms + 等 0.8s 退出 | 6 | 6/6 干净 |
| 修复后的仓库驱动（同上） | 6 | 6/6 干净 |

**对旧版残留只补 keyUp 就清掉了**，证明是 keyUp 丢失、键还留在 `pressedKeyCodes`。

旧驱动的退出时序问题：它释放最后 8 个键后马上 `exit`，目标 App/系统可能还没处理完最后一批 keyUp；这属于测试工具的假阳性，不是 App 在正常运行时丢事件。已修复。

### 2.3 强制 event tap 断档

为了模拟真实环境里"tap 被系统禁用"的情况：

| 场景 | 操作 | 结果 |
|---|---|---|
| 进程停止 1.5s | `kill -STOP` → 1.5s → `kill -CONT` | 恢复后按住一个键 5s，浮层不出现 → **tap 未恢复（已用按住键复检）** |
| 进程停止 4s | 同上，4s | 结束后面板隐藏；tap 没有在"按住键期间"复检，**不作结论** |
| secure input 0.3s | `EnableSecureEventInput` → 0.3s → 关闭 | 关闭后按住键 5s，浮层不出现 → **tap 未恢复（已用按住键复检）** |
| secure input 3s | 同上，3s | 结束后面板隐藏；同样未在按住键期间复检，**不作结论** |

注意：

- SIGSTOP 是比"主线程忙"更粗暴的模拟，不能 1:1 代表用户场景；
- 但 secure input 是真实存在的（密码框、登录框），它会让系统禁用 event tap；
- 测试里 tap 甚至没有自动恢复。真实使用中如果在 secure input/锁屏期间有键按下或松开，这些事件会直接丢失；若 tap 之后恢复，丢失的 keyUp 就会留下幽灵键。

### 2.4 排除项

- **观察合并 / 33ms 节流**：控制器只在收到回调时读取 model 当前值；`expire` 会 bump `revision`；没找到"model 删了、presentation 永远不更新"的路径。
- **重复 keyCode / 数组相等**：不会；keycaps 每个 keyCode 只有一条 `DisplayedKey`。
- **释放计时器与 keyDown 的竞争**：都在主线程串行；keyDown 取消旧 timer 后，keyUp 会重新安排。
- **视图层**：残留时浮层渲染正常，模型里就是有这个键。
- **`setReleaseDuration` 重排**：只遍历 `releaseWorkItems`，理论上 releaseTimes 一定存在；未复现丢 timer。

---

## 3. 可能复现的条件（按可能性排序）

1. **secure input**：在密码框/登录框输入，或系统处于 secure input 状态时按下/松开某个键。tap 被禁用，断档期间的 keyUp 丢失。
2. **锁屏 / 休眠 / 唤醒 / 快速用户切换**：session 和 tap 会重新初始化，期间的事件可能丢失。锁屏期间按住的键在解锁后就是幽灵。
3. **主线程长时间阻塞**：面板首次创建、系统卡顿、屏幕切换、内存压力等导致 tap timeout（约 1s 无响应）。断档期间的 keyUp 丢失。
4. **开始/停止监控、切换显示模式时有键按住**：`setDisplayStyle` 只清显示、不清 `pressedKeyCodes`；停止监控会清全部。模式切换后 pressed 里可能留着幽灵。
5. **测试工具在释放后立即退出**：已修复；排查 App 问题时要用带等待的驱动。
6. **释放计时器丢失**（低概率）：目前没有可靠复现路径，保留观察。

---

## 4. 已实施的修复

本轮已按下面的方案落地（改动集中在 `kkvis/KeyDisplayModel.swift`，视图与设置界面未动）。

### 4.1 tap 断档：作废 pressed 并重建 tap

- `invalidateStateAfterTapGap()`：清 `pressedKeyCodes`，同步取消这些键的 release timer / `releaseTimes` / `pressCounts`；keycaps 下同时从 `displayedKeys` 移除；清 `lastCharacterKeyCode` 防止断档后的按键被当成连击；bump `revision`。
- `beginTapRecovery()`：断档时**不再信任旧 port**，直接 `teardownEventTap` + 重建。SIGSTOP 实测旧 port 的 `CGEvent.tapIsEnabled` 会误报 true，但收不到事件。
- 重建失败（secure input 期间）按 1s 间隔重试，前 5 次 1s、之后 10s；`stopMonitoring` 会取消。
- 测试：SIGSTOP 1.5s → 日志 `event tap gap: dropped 8 pressed keys` → 重建 → 按住键可见；面板不再残留。

### 4.2 secure input 主动探测

secure input 不会给 tap 发 disable 回调，所以新增 0.25s 健康检查：

- `IsSecureEventInputEnabled()` 从 false→true：清 pressed / keycaps 残留，标记 suppressed；
- true→false：延迟 1s 再重建（刚结束时立刻创建，系统可能给一个“报 enabled 但不来事件”的 tap）；
- 同时检查 `CGEvent.tapIsEnabled`，没有回调的静默失效也会走重建；
- 测试：0.3s secure input 能被 0.25s 轮询捕获；结束后重建，按住一个未在测试中使用过的键（36）可见。
- 限制：短于 0.25s 的 secure input 仍可能漏检；密码框通常持续更久。

### 4.3 keycaps 显示自愈 watchdog

- 只在该模式且 `displayedKeys` 非空时启动 1s 定时器；清空后自动停，不常驻。
- `reconcileDisplayedKeys()` 移除“不在 pressed、且已过 `releaseDuration`（或没有 `releaseTime`）”的键，取消残留 timer，bump `revision`。
- 正常释放仍靠原有 timer 准时删除；watchdog 只兜底“timer 丢了 / 更新丢了”的情况。
- **物理键状态对账**：对 `pressedKeyCodes` 里的键查询 `CGEventSource.keyState(.combinedSessionState, key:)`；连续两次 watchdog 都看到“抬起”才清除（pressed + displayed + 计时器），避免瞬时误判。Fn（63）不在 key state 表里、结果不可靠，已跳过。
- 代价：极端情况下最多晚 1–2s 删除；正常路径不受影响。真实按住的键经 6s 按住测试不会被误清。

### 4.4 切模式清 pressed

`setDisplayStyle` 现在同时清 `pressedKeyCodes` / `releaseTimes` / `pressCounts` / watchdog。切模式后 pressed 不再留幽灵，`clearReleasedKeys` 也能正常触发。

### 4.5 诊断

`os_log`（subsystem `win.widcard.kkvis`，category `EventTap`）记录 tap 安装/断档/secure 起止/重建/watchdog 移除。复发时可用：

```bash
log show --last 10m --predicate 'subsystem == "win.widcard.kkvis"'
```

### 4.6 回归结果

- Release 构建通过。
- benchmark（roll 8/60，10s x1）：keycaps 16.4%、grouped 15.2%、stage 13.3%，与改动前在噪声范围内。
- 空闲：1s 轮询版本测得 0.10%；0.25s 版本未单独复测（多 3 次/秒的轻量查询）。
- SIGSTOP 1.5s、secure input 0.3s 均能恢复并清掉断档期间的残留。
- 物理状态对账：按住 `a` / `⌘` 6 秒，经过 2 次以上 watchdog 仍保持显示，没有误清；正常按下/释放仍按 `releaseDuration` 显示和消失；对账后 benchmark 为 keycaps 16.1%、grouped 14.8%、stage 13.4%。
- 测试期间遇到两个测试假阴性（不是产品问题）：macOS 把主窗口恢复成关闭状态，驱动没按到“开始显示”；驱动在窗口关闭时会先等 5s 找按钮，检查时机太早会误判 tap 死。最终用不经过 AX 等待的按住键工具、换未用过的 keycode 36 复检，确认 tap 活着。

### 4.7 仍然存在的残余风险

1. keyUp 在**没有任何 tap disable / secure input 迹象**的情况下被系统静默丢弃时，现在由物理键状态对账兜底：系统状态显示已抬起、且连续两次 watchdog 都如此，就会清掉 pressed/displayed（约 2s 内）。残余风险是 `CGEventSourceKeyState` 对个别外设/键（已跳过 Fn）可能不准；如果查询结果不可靠，仍可能误留或误清。
2. secure input 用 0.25s 轮询（无通知），短于轮询窗口的 secure input 仍可能漏检。
3. 重建 tap 的瞬间可能丢 1–2 个事件（毫秒级），对按键显示可接受。

## 5. 附：锁屏后只在桌面 1 显示

按约定本轮不处理，只记录假设：

- 浮层是 `NSPanel`，`collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`，level = `.statusBar`；
- 锁屏/解锁会重建 space 和 window server 状态，panel 可能被归到旧 space，`orderFrontRegardless` 只在当前 space 生效；
- 未来可监听 `NSWorkspace.didWakeNotification`、`NSWorkspace.activeSpaceDidChangeNotification`、`NSWorkspace.didBecomeActiveNotification`，对 panel 做 `orderOut` + `orderFrontRegardless`，必要时重建 panel；
- 这条和 keycaps 滞留不是同一个问题，先分开。

---

## 6. 测试命令

```bash
# 压测：8 键同时按住，每 20ms 轮换，持续 10 秒
scripts/benchmark/.build/kkdriver <pid> 10 roll 8 20

# 等 releaseDuration 后检查浮层是否还在（还在 = 有残留）
scripts/benchmark/.build/kkdriver --has-overlay <pid>

# 只补发残留键的 keyUp（示例：' 和 [）
# 临时工具；正式排查可以给 kkdriver 加一个 up-only 模式
/tmp/upkey 39 33
```

**注意**：检查 tap 是否还活着，必须在"按住键期间"检查；等过 `releaseDuration` 后面板本来就会隐藏。

---

## 7. 一句话

> 滞留 = keyUp 没到，不是视图没刷新。event tap 一旦断档，App 需要主动作废 pressed 状态并自愈；否则那个键会一直"按着"，直到它下一次被按下/松开、切换模式或重启监听。
