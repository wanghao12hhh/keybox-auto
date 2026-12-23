#!/system/bin/sh
# Keybox Auto — 管理器里的"操作"按钮 / action.sh
# 点击后执行一次手动更新，并把结果打印出来

MODDIR=${0%/*}
CTL="$MODDIR/core/kbctl.sh"

echo "=========================================="
echo " Keybox Auto — 手动更新"
echo "=========================================="
echo

echo "[1/3] 检查索引 ..."
CHK=$(sh "$CTL" check 2>/dev/null)
echo "    $CHK"
echo

echo "[2/3] 执行更新 ..."
UPD=$(sh "$CTL" update 2>/dev/null)
echo "    $UPD"
echo

echo "[3/3] 当前状态 ..."
sh "$CTL" status 2>/dev/null
echo
echo "完成。Tricky Store 如未生效请重启 keystore2 或手机；OMK/CMK 会自动热加载。"
