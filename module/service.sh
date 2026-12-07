#!/system/bin/sh
# Keybox Auto — 开机服务
#
# 两种模式（配置项 lite）：
#   lite=1（默认）  只做一次开机检查 + 一次吊销检测，然后退出。
#                   零常驻进程，功耗与检测面最低。
#   lite=0          常驻轮询，按 interval_h 定时检查。
#                   进程常驻（内存约 1～2 MB，sleep 期间 CPU 为 0）。

MODDIR=${0%/*}
CTL="$MODDIR/core/kbctl.sh"
CFG=/data/adb/keybox_auto
mkdir -p "$CFG" 2>/dev/null

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$CFG/keybox_auto.log" 2>/dev/null; }

# 权限自愈：安装器可能不保留 zip 内的执行位
chmod 755 "$MODDIR/core/kbctl.sh" "$MODDIR/service.sh" "$MODDIR/action.sh" 2>/dev/null

# 等开机完成（最多 6 分钟）
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 120 ]; do
  sleep 3
  i=$((i + 1))
done

# 开机后再等 40 秒，避开系统繁忙期
sleep 40

mode=$(sh "$CTL" get lite 2>/dev/null)
case "$mode" in ''|*[!0-9]*) mode=1 ;; esac

log "[service] 启动（lite=$mode）"

run_once() {
  sh "$CTL" auto > "$CFG/auto.out" 2>&1
  tail -1 "$CFG/auto.out" 2>/dev/null | while IFS= read -r l; do log "[auto] $l"; done
  sh "$CTL" crl > "$CFG/crl.out" 2>&1
  tail -1 "$CFG/crl.out" 2>/dev/null | while IFS= read -r l; do log "[crl] $l"; done
}

run_once

if [ "$mode" = "1" ]; then
  log "[service] 轻量模式：本次检查结束，退出（无常驻进程）"
  exit 0
fi

log "[service] 常驻模式：开始定时轮询"
while true; do
  iv=$(sh "$CTL" get interval_h 2>/dev/null)
  case "$iv" in ''|*[!0-9]*) iv=24 ;; esac
  sleep $((iv * 3600))
  # 运行中若被切成轻量模式则退出
  [ "$(sh "$CTL" get lite 2>/dev/null)" = "1" ] && { log "[service] 已切换轻量模式，退出"; exit 0; }
  log "[service] 定时检查（间隔 ${iv}h）"
  run_once
done
