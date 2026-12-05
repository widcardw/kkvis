#!/usr/bin/env bash
# KKvis 浮层 CPU benchmark：构建/复用 Release App，用 kkdriver 合成按键，
# 按模式测进程 CPU（单核百分比），结束后恢复 UserDefaults 与原先运行的 App。
#
# 用法：
#   scripts/benchmark/benchmark.sh
#   scripts/benchmark/benchmark.sh --modes grouped,stage --duration 20 --repeat 3
#   scripts/benchmark/benchmark.sh --modes grouped --position bottomLeft
#   scripts/benchmark/benchmark.sh --app /path/to/kkvis.app --no-build
#
# 依赖：
#   - Xcode（xcodebuild / swiftc）
#   - 当前终端或 IDE 有「辅助功能」权限（kkdriver 要发 CGEvent / 用 AX）
#   - kkvis 有「输入监控」权限（App 自己的 CGEventTap）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$ROOT/scripts/benchmark/.build"
BUNDLE_ID="win.widcard.kkvis"
DEFAULTS_DOMAIN="$BUNDLE_ID"

APP=""
MODES="keycaps,grouped,stage"
DURATION=20
REPEAT=2
WIDTH=8
STEP=60
PATTERN="roll"
SINGLE=0
POSITION="bottomCenter"
PRESS_EFFECT=""
SAMPLE=0
NO_BUILD=0
EXTRA=()
DRIVER_PID=""

usage() {
    cat <<'EOF'
用法：scripts/benchmark/benchmark.sh [选项]

  --app <path>        直接使用已有的 kkvis.app（默认从源码构建 Release）
  --no-build          配合 --app 使用，跳过构建
  --modes <list>      逗号分隔：keycaps,grouped,stage（默认全部）
  --duration <秒>     每次测量的时长（默认 20）
  --repeat <次数>     每个模式重复几次，取平均（默认 2）
  --pattern <模式>    roll（默认）或 seq
  --width <n>         roll：同时按住的键数（默认 8）
  --step <毫秒>       roll：轮换间隔；seq：按键间隔（默认 60）
  --single            seq 模式下只按同一个键（默认循环 32 个键）
  --position <name>   overlay.position：bottomCenter/bottomLeft/...（默认 bottomCenter）
  --press-effect on|off  覆盖 keycapPressEffect；不传则沿用用户设置
  --set key=value     额外覆盖 UserDefaults，可重复（自动识别 bool/int/float/string）
  --sample            同时用 sample(1) 抓调用栈，保存到 .build/samples/
  -h, --help          显示本帮助

示例：
  # 默认：三种模式、8 键同时按住每 60ms 轮换、每种 20 秒 x 2
  scripts/benchmark/benchmark.sh

  # 只测 grouped，左下角 vs 居中，交替 A/B
  scripts/benchmark/benchmark.sh --modes grouped --position bottomLeft  --duration 20 --repeat 1
  scripts/benchmark/benchmark.sh --modes grouped --position bottomCenter --duration 20 --repeat 1

说明：
  - 脚本会退出正在运行的 kkvis，测量结束后恢复 UserDefaults 并重新打开原来的 App。
  - CPU 用 `ps -o cputime=` 前后差分，单位是"单核百分比"；后台负载会让绝对值波动 ±1–2 点，
    小差异请在同一会话里交替跑 A/B，而不是跨时间比较。
  - 需要 kkvis 已获得「输入监控」权限；kkdriver 会先按「开始显示」并检查浮层是否出现。
EOF
}

fail() {
    echo "错误：$*" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --app) APP="${2:-}"; shift 2 ;;
        --no-build) NO_BUILD=1; shift ;;
        --modes) MODES="${2:-}"; shift 2 ;;
        --duration) DURATION="${2:-}"; shift 2 ;;
        --repeat) REPEAT="${2:-}"; shift 2 ;;
        --width) WIDTH="${2:-}"; shift 2 ;;
        --step) STEP="${2:-}"; shift 2 ;;
        --pattern) PATTERN="${2:-}"; shift 2 ;;
        --single) SINGLE=1; shift ;;
        --position) POSITION="${2:-}"; shift 2 ;;
        --press-effect) PRESS_EFFECT="${2:-}"; shift 2 ;;
        --sample) SAMPLE=1; shift ;;
        --set) EXTRA+=("${2:-}"); shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) fail "未知参数 '$1'（--help 查看用法）" ;;
    esac
done

case "$DURATION" in ''|*[!0-9]*) fail "--duration 需要正整数" ;; esac
case "$REPEAT" in ''|*[!0-9]*) fail "--repeat 需要正整数" ;; esac
case "$WIDTH" in ''|*[!0-9]*) fail "--width 需要正整数" ;; esac
case "$STEP" in ''|*[!0-9]*) fail "--step 需要正整数" ;; esac
[ "$DURATION" -gt 0 ] || fail "--duration 需要 > 0"
[ "$REPEAT" -gt 0 ] || fail "--repeat 需要 > 0"
[ "$WIDTH" -gt 0 ] || fail "--width 需要 > 0"
[ "$STEP" -gt 0 ] || fail "--step 需要 > 0"
case "$PATTERN" in roll|seq) ;; *) fail "--pattern 只支持 roll 或 seq" ;; esac
if [ -n "$PRESS_EFFECT" ]; then
    case "$PRESS_EFFECT" in on|off) ;; *) fail "--press-effect 只支持 on 或 off" ;; esac
fi

mkdir -p "$WORK"

# MARK: - 构建

if [ -z "$APP" ]; then
    echo "==> 构建 Release（首次会编译整个工程）"
    if ! xcodebuild -project "$ROOT/kkvis.xcodeproj" -scheme kkvis -configuration Release \
        -derivedDataPath "$WORK/xcode" build > "$WORK/xcodebuild.log" 2>&1; then
        tail -40 "$WORK/xcodebuild.log" >&2
        fail "Release 构建失败（完整日志：$WORK/xcodebuild.log）"
    fi
    APP="$WORK/xcode/Build/Products/Release/kkvis.app"
elif [ "$NO_BUILD" = 0 ] && [ ! -d "$APP" ]; then
    fail "找不到 App：$APP"
fi
[ -d "$APP" ] || fail "找不到 App：$APP"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"

echo "==> 编译 kkdriver"
if ! swiftc -O "$ROOT/scripts/benchmark/kkdriver.swift" -o "$WORK/kkdriver"; then
    fail "kkdriver 编译失败"
fi

if ! "$WORK/kkdriver" --check >/dev/null; then
    fail "当前终端/IDE 没有「辅助功能」权限：系统设置 → 隐私与安全性 → 辅助功能"
fi

mkdir -p "$WORK/samples"

# MARK: - 恢复环境

RUNNING_APP=""
RUNNING_PID="$(pgrep -f 'Contents/MacOS/kkvis' | head -1 || true)"
if [ -n "$RUNNING_PID" ]; then
    RUNNING_EXEC="$(ps -o command= -p "$RUNNING_PID" | head -1 | awk '{print $1}')"
    case "$RUNNING_EXEC" in
        */Contents/MacOS/kkvis) RUNNING_APP="${RUNNING_EXEC%%/Contents/MacOS/*}" ;;
    esac
    echo "==> 关闭正在运行的 kkvis（结束后自动重新打开）"
    pkill -f 'Contents/MacOS/kkvis' >/dev/null 2>&1 || true
    sleep 0.5
fi

DEFAULTS_BACKUP="$WORK/defaults.plist"
HAVE_BACKUP=0
if defaults export "$DEFAULTS_DOMAIN" "$DEFAULTS_BACKUP" >/dev/null 2>&1 && [ -s "$DEFAULTS_BACKUP" ]; then
    HAVE_BACKUP=1
fi

cleanup() {
    if [ -n "$DRIVER_PID" ]; then
        kill "$DRIVER_PID" >/dev/null 2>&1 || true
    fi
    pkill -f 'Contents/MacOS/kkvis' >/dev/null 2>&1 || true
    if [ "$HAVE_BACKUP" = 1 ]; then
        defaults import "$DEFAULTS_DOMAIN" "$DEFAULTS_BACKUP" >/dev/null 2>&1 || true
    fi
    if [ -n "$RUNNING_APP" ] && [ -d "$RUNNING_APP" ]; then
        open -a "$RUNNING_APP" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# MARK: - 工具函数

cputime_seconds() {
    awk -v t="$1" 'BEGIN {
        n = split(t, a, /[:.]/);
        if (n == 2) printf "%.2f", a[1] * 60 + a[2];
        else if (n == 3) printf "%.2f", a[1] * 60 + a[2] + a[3] / 100;
        else printf "%.2f", a[1] * 3600 + a[2] * 60 + a[3] + a[4] / 100;
    }'
}

write_default_pair() {
    local pair="$1" key value
    key="${pair%%=*}"
    value="${pair#*=}"
    [ "$key" != "$pair" ] || fail "--set 需要 key=value：$pair"
    case "$value" in
        true|false) defaults write "$DEFAULTS_DOMAIN" "$key" -bool "$value" ;;
        *)
            if [[ "$value" =~ ^-?[0-9]+$ ]]; then
                defaults write "$DEFAULTS_DOMAIN" "$key" -int "$value"
            elif [[ "$value" =~ ^-?[0-9]+\.[0-9]+$ ]]; then
                defaults write "$DEFAULTS_DOMAIN" "$key" -float "$value"
            else
                defaults write "$DEFAULTS_DOMAIN" "$key" -string "$value"
            fi
            ;;
    esac
}

driver_args=()
if [ "$PATTERN" = "roll" ]; then
    driver_args=(roll "$WIDTH" "$STEP")
    PATTERN_LABEL="roll ${WIDTH}/${STEP}"
else
    hold="$STEP"
    [ "$hold" -gt 60 ] && hold=60
    driver_args=(seq "$STEP" "$hold")
    PATTERN_LABEL="seq ${STEP}/${hold}"
    if [ "$SINGLE" = 1 ]; then
        driver_args+=("single")
        PATTERN_LABEL="${PATTERN_LABEL} single"
    fi
fi

# MARK: - 主循环

IFS=',' read -r -a MODE_LIST <<< "$MODES"
SUMMARY=()

for mode in "${MODE_LIST[@]}"; do
    case "$mode" in keycaps|grouped|stage) ;; *) fail "未知模式 '$mode'" ;; esac
    echo
    echo "==> $mode"
    sum=0
    runs=""

    for ((run = 1; run <= REPEAT; run++)); do
        defaults write "$DEFAULTS_DOMAIN" overlay.displayStyle -string "$mode"
        defaults write "$DEFAULTS_DOMAIN" overlay.position -string "$POSITION"
        if [ -n "$PRESS_EFFECT" ]; then
            case "$PRESS_EFFECT" in
                on) defaults write "$DEFAULTS_DOMAIN" overlay.keycapPressEffect -bool true ;;
                off) defaults write "$DEFAULTS_DOMAIN" overlay.keycapPressEffect -bool false ;;
            esac
        fi
        for pair in ${EXTRA[@]+"${EXTRA[@]}"}; do
            write_default_pair "$pair"
        done

        pkill -f 'Contents/MacOS/kkvis' >/dev/null 2>&1 || true
        sleep 0.3
        open -a "$APP"

        pid=""
        for ((i = 0; i < 60; i++)); do
            pid="$(pgrep -f "$APP/Contents/MacOS/kkvis" | head -1 || true)"
            [ -n "$pid" ] && break
            sleep 0.1
        done
        [ -n "$pid" ] || fail "kkvis 没有启动：$APP"
        sleep 0.5

        log="$WORK/driver-$mode-$run.log"
        "$WORK/kkdriver" "$pid" "$((DURATION + 3))" "${driver_args[@]}" > "$log" 2>&1 &
        driver_pid=$!
        DRIVER_PID=$driver_pid

        ready=0
        for ((i = 0; i < 120; i++)); do
            if grep -q '^READY' "$log" 2>/dev/null; then
                ready=1
                break
            fi
            if ! kill -0 "$driver_pid" 2>/dev/null; then
                break
            fi
            sleep 0.05
        done
        if [ "$ready" -ne 1 ]; then
            cat "$log" >&2 || true
            fail "kkdriver 启动失败（日志：${log}）"
        fi

        # 等浮层出现：避免 App 没有「输入监控」权限时静默测到 0%。
        sleep 1
        if ! "$WORK/kkdriver" --has-overlay "$pid"; then
            cat "$log" >&2 || true
            fail "kkvis 浮层没有出现；请检查 App 的「输入监控」权限（日志：${log}）"
        fi

        c0="$(ps -o cputime= -p "$pid" | tr -d ' ')"
        sample_pid=""
        if [ "$SAMPLE" = 1 ]; then
            sample "$pid" "$DURATION" 1 -file "$WORK/samples/$mode-$run.txt" >/dev/null 2>&1 &
            sample_pid=$!
        fi
        sleep "$DURATION"
        c1="$(ps -o cputime= -p "$pid" | tr -d ' ')"
        if [ -n "$sample_pid" ]; then
            wait "$sample_pid" || true
        fi

        start_s="$(cputime_seconds "$c0")"
        end_s="$(cputime_seconds "$c1")"
        run_pct="$(awk -v a="$start_s" -v b="$end_s" -v d="$DURATION" \
            'BEGIN { printf "%.1f", (b - a) * 100 / d }')"
        sum="$(awk -v s="$sum" -v x="$run_pct" 'BEGIN { printf "%.2f", s + x }')"
        runs="${runs}${runs:+, }${run_pct}"
        printf '  run %d: %5s%%  (%.2f s / %d s)\n' "$run" "$run_pct" \
            "$(awk -v a="$start_s" -v b="$end_s" 'BEGIN { printf "%.2f", b - a }')" "$DURATION"

        driver_status=0
        wait "$driver_pid" || driver_status=$?
        DRIVER_PID=""
        if [ "$driver_status" -ne 0 ]; then
            cat "$log" >&2 || true
            fail "kkdriver 退出码 ${driver_status}（日志：${log}）"
        fi

        pkill -f 'Contents/MacOS/kkvis' >/dev/null 2>&1 || true
        sleep 0.3
    done

    avg="$(awk -v s="$sum" -v n="$REPEAT" 'BEGIN { printf "%.1f", s / n }')"
    SUMMARY+=("$(printf '%-9s %7s%%   %s' "$mode" "$avg" "$runs")")
done

echo
echo "==> 结果（进程 CPU，单核百分比；${PATTERN_LABEL}，${DURATION}s x ${REPEAT}）"
printf '%-9s %8s   %s\n' "mode" "avg CPU" "runs"
for line in ${SUMMARY[@]+"${SUMMARY[@]}"}; do
    echo "$line"
done
echo
echo "提示：后台负载会让绝对值波动 ±1–2 点；小差异请在同一会话里交替 A/B。"
