#!/system/bin/sh
# Keybox Auto — 安装脚本（KernelSU / Magisk 通用）

MODDIR=${0%/*}
[ -z "$MODDIR" ] && MODDIR=$(dirname "$0")

ui_print() { echo "$1"; }

ui_print "- Keybox Auto v2.2.0"
ui_print "- 初始化配置目录"

mkdir -p /data/adb/keybox_auto/backup /data/adb/keybox_auto/tmp 2>/dev/null

# 只有确实使用 Tricky Store 时才创建它的目录，避免给纯 OMK/CMK 用户留空目录
if [ -d /data/adb/modules/tricky_store ] || [ -f /data/adb/tricky_store/keybox.xml ]; then
  mkdir -p /data/adb/tricky_store 2>/dev/null
fi

CONF=/data/adb/keybox_auto/config.conf
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<'EOF'
auto=1
interval_h=24
restart_keystore=1
keep_backup=8
lite=1
proxy=
index_url=
target=auto
manufacturer_filter=prefer
renew_days=3
EOF
  ui_print "- 已写入默认配置（自动更新开启，间隔 24 小时）"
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

ui_print "- 检测更新目标"
HAS_TARGET=0
if [ -d /data/adb/modules/tricky_store ] || [ -f /data/adb/tricky_store/keybox.xml ]; then
  ui_print "  Tricky Store / TEESimulator：将写入 /data/adb/tricky_store/keybox.xml"
  HAS_TARGET=1
fi
if [ -d /data/adb/modules/oh_my_keymint ] || [ -d /data/misc/keystore/omk ]; then
  ui_print "  OMK / CMK：将写入 /data/misc/keystore/omk/keybox.xml（自动热加载）"
  HAS_TARGET=1
fi
if [ "$HAS_TARGET" = "0" ]; then
  ui_print "  未检测到 Tricky Store / OMK / CMK，默认使用 Tricky Store 路径"
fi

ui_print "- 检测现有 keybox"
if [ -f /data/adb/tricky_store/keybox.xml ]; then
  n=$(grep -c "BEGIN CERTIFICATE" /data/adb/tricky_store/keybox.xml 2>/dev/null)
  ui_print "  Tricky Store 当前证书 $n 张，将在首次更新时自动备份"
fi
if [ -f /data/misc/keystore/omk/keybox.xml ]; then
  n=$(grep -c "BEGIN CERTIFICATE" /data/misc/keystore/omk/keybox.xml 2>/dev/null)
  ui_print "  OMK / CMK 当前证书 $n 张，将在首次更新时自动备份"
fi
if [ ! -f /data/adb/tricky_store/keybox.xml ] && [ ! -f /data/misc/keystore/omk/keybox.xml ]; then
  ui_print "  未发现现成 keybox，首次更新会直接创建"
fi

ui_print "- 安装完成，重启后生效"
ui_print "- 可在管理器 WebUI 中检查/更新证书，并选择更新目标与厂商匹配策略"
