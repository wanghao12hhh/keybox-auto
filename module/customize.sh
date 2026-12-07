#!/system/bin/sh
# Keybox Auto — 安装脚本（KernelSU / Magisk 通用）

MODDIR=${0%/*}
[ -z "$MODDIR" ] && MODDIR=$(dirname "$0")

ui_print() { echo "$1"; }

ui_print "- Keybox Auto v1.0.0"
ui_print "- 初始化配置目录"

mkdir -p /data/adb/keybox_auto/backup /data/adb/keybox_auto/tmp 2>/dev/null
mkdir -p /data/adb/tricky_store 2>/dev/null

CONF=/data/adb/keybox_auto/config.conf
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<'EOF'
auto=1
interval_h=12
restart_keystore=1
keep_backup=8
EOF
  ui_print "- 已写入默认配置（自动更新开启，间隔 12 小时）"
else
  ui_print "- 保留已有配置"
fi

# 权限：优先用安装目标目录（$MODPATH 由管理器提供），再兜底实际路径
_fix_perm() {
  d="$1"
  [ -d "$d" ] || return 0
  chmod 755 "$d/core/kbctl.sh" 2>/dev/null
  chmod 755 "$d/service.sh" "$d/action.sh" 2>/dev/null
  chmod 644 "$d/module.prop" 2>/dev/null
  chmod -R 644 "$d/webroot" 2>/dev/null
}
_fix_perm "${MODPATH:-$MODDIR}"
_fix_perm /data/adb/modules/keybox_auto

LOG=/data/adb/keybox_auto/keybox_auto.log
echo "$(date '+%Y-%m-%d %H:%M:%S') [install] 模块安装完成" >> "$LOG"

ui_print "- 检测现有 keybox"
if [ -f /data/adb/tricky_store/keybox.xml ]; then
  n=$(grep -c "BEGIN CERTIFICATE" /data/adb/tricky_store/keybox.xml 2>/dev/null)
  ui_print "  当前证书 $n 张，将在首次更新时自动备份"
else
  ui_print "  未发现 keybox.xml，首次更新会直接创建"
fi

ui_print "- 安装完成，重启后生效"
ui_print "- 可在管理器 WebUI 中检查/更新证书"
