#!/system/bin/sh
# Keybox Auto — 卸载

if [ -f /data/adb/keybox_auto/keybox_auto.log ]; then
  echo "$(date '+%Y-%m-%d %H:%M:%S') [uninstall] 模块被卸载" >> /data/adb/keybox_auto/keybox_auto.log
fi
# 保留 /data/adb/keybox_auto 下的备份与日志，方便重装后续用
exit 0
