#!/system/bin/sh
# ============================================================================
# Keybox Auto — 核心控制脚本
# 用法: sh kbctl.sh <命令> [参数]
#   status                     当前证书状态 (JSON)
#   list [n]                   可用来源列表 (JSON)
#   check                      检查是否有更新 (JSON)
#   update [sha|文件名]         更新（默认取最新可用）(JSON)
#   use <sha>                  使用指定条目
#   backups                    备份列表 (JSON)
#   restore <文件名>            恢复指定备份 (JSON)
#   get <键> / set <键> <值>    读写配置
#   log [n]                    最近日志 (JSON)
#   auto                       自动更新（供 service.sh 调用）
# ============================================================================

MODDIR="${MODDIR:-/data/adb/modules/keybox_auto}"
CFG=/data/adb/keybox_auto
KB=/data/adb/tricky_store/keybox.xml
BK="$CFG/backup"
LOG="$CFG/keybox_auto.log"
CONF="$CFG/config.conf"
TMP="$CFG/tmp"
IDX_URL_DEFAULT="https://evoker.qzz.io/keys.json"
BASE_URL_DEFAULT="https://evoker.qzz.io/"

mkdir -p "$CFG" "$BK" "$TMP" 2>/dev/null

# ---------- 配置 ----------
conf_init() {
  [ -f "$CONF" ] && return
  cat > "$CONF" <<'EOF'
auto=1
interval_h=24
restart_keystore=1
keep_backup=8
lite=1
proxy=
index_url=
EOF
}
conf_get() {
  conf_init
  local v
  v=$(grep -E "^$1=" "$CONF" 2>/dev/null | head -1 | cut -d= -f2-)
  [ -z "$v" ] && { case "$1" in auto) v=1;; proxy) v="";; index_url) v="";; interval_h) v=24;; restart_keystore) v=1;; keep_backup) v=8;; lite) v=1;; esac; }
  echo "$v"
}
conf_set() {
  conf_init
  local k="$1" v="$2"
  [ "$v" = '""' ] && v=""
  [ "$v" = "''" ] && v=""
  if grep -qE "^$k=" "$CONF" 2>/dev/null; then
    sed -i "s|^$k=.*|$k=$v|" "$CONF" 2>/dev/null
  else
    echo "$k=$v" >> "$CONF"
  fi
}

# ---------- 实际使用的索引地址（可被配置覆盖）----------
idx_url() {
  local u; u=$(conf_get index_url 2>/dev/null)
  [ -n "$u" ] && { echo "$u"; return; }
  echo "$IDX_URL_DEFAULT"
}
base_url() {
  local u p
  u=$(idx_url)
  p=$(printf '%s' "$u" | sed 's|/[^/]*$||')
  echo "$p/"
}

# ---------- 工具 ----------
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }
now_iso() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
json_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n'; }

fetch() {
  local url="$1" out="$2" c bb proxy
  proxy=$(conf_get proxy 2>/dev/null)

  # 有 curl 就用 curl，失败直接返回（不再逐个尝试，避免卡住）
  for c in /system/bin/curl /system/xbin/curl /vendor/bin/curl curl; do
    if [ -x "$c" ] || command -v "$c" >/dev/null 2>&1; then
      if [ -n "$proxy" ]; then
        "$c" -fsSL --max-time 6 --proxy "$proxy" -o "$out" "$url" 2>/dev/null && [ -s "$out" ] && return 0
      fi
      "$c" -fsSL --max-time 6 -o "$out" "$url" 2>/dev/null && [ -s "$out" ] && return 0
      return 1
    fi
  done

  # 没有 curl 才退回 busybox wget
  if [ -n "$proxy" ]; then
    export http_proxy="$proxy"
    export https_proxy="$proxy"
  fi
  for bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /system/bin/busybox; do
    [ -x "$bb" ] || continue
    "$bb" wget -q -T 6 -O "$out" "$url" 2>/dev/null && [ -s "$out" ] && { unset http_proxy https_proxy 2>/dev/null; return 0; }
  done
  unset http_proxy https_proxy 2>/dev/null
  return 1
}

# 快速连通性探测：curl 存在时 3 秒判定，避免长时间卡住
probe_url() {
  local u="$1" c proxy
  proxy=$(conf_get proxy 2>/dev/null)
  for c in /system/bin/curl /system/xbin/curl curl; do
    if [ -x "$c" ] || command -v "$c" >/dev/null 2>&1; then
      if [ -n "$proxy" ]; then
        "$c" -sS -m 3 --proxy "$proxy" -o /dev/null "$u" 2>/dev/null && return 0
      fi
      "$c" -sS -m 3 -o /dev/null "$u" 2>/dev/null && return 0
      return 1
    fi
  done
  return 0
}

sha256_of() {
  local f="$1"
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f" 2>/dev/null | cut -d' ' -f1; return; fi
  for bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox; do
    [ -x "$bb" ] && { "$bb" sha256sum "$f" 2>/dev/null | cut -d' ' -f1; return; }
  done
}

# ---------- 索引解析 ----------
# 索引是 JSON 数组，每项含 sha256_xml/file/filename/xml_bytes/updated_at/expires_at/green/red
# root 子对象是唯一嵌套，先用 sed 剥掉，再按 },{ 切行
idx_download() {
  # 5 分钟内重复打开面板直接复用，避免反复下载
  local idx="$CFG/keys.json"
  if [ -s "$idx" ]; then
    local age=$(( $(date +%s) - $(stat -c %Y "$idx" 2>/dev/null || echo 0) ))
    if [ "$age" -lt 300 ]; then
      cp -f "$idx" "$TMP/keys.json" 2>/dev/null
      return 0
    fi
  fi
  probe_url "$(idx_url)" || {
    [ -s "$idx" ] && return 0
    return 1
  }
  fetch "$(idx_url)" "$TMP/keys.json" && { cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null; return 0; }
  # 失败时退回缓存（不超过 7 天）
  if [ -s "$CFG/keys.json" ]; then
    local age=$(( ($(date +%s) - $(stat -c %Y "$CFG/keys.json" 2>/dev/null || echo 0)) / 3600 ))
    [ "$age" -lt 168 ] && return 0
  fi
  return 1
}

idx_rows() {
  local f="$1"
  tr -d '\r\n' < "$f" 2>/dev/null \
    | sed 's/{[[:space:]]*"sha256_xml"/\n{"sha256_xml"/g' \
    | awk '
function gv(s, key,   p, r, q) {
  p = index(s, "\"" key "\"")
  if (p == 0) return ""
  r = substr(s, p + length(key) + 2)
  p = index(r, ":")
  if (p == 0) return ""
  r = substr(r, p + 1)
  sub(/^[ \t]+/, "", r)
  if (substr(r, 1, 1) == "\"") {
    r = substr(r, 2)
    q = index(r, "\"")
    if (q == 0) return ""
    return substr(r, 1, q - 1)
  }
  if (substr(r, 1, 4) == "true") return "true"
  if (substr(r, 1, 5) == "false") return "false"
  if (match(r, /^[0-9]+/)) return substr(r, 1, RLENGTH)
  return ""
}
{
  sha = gv($0, "sha256_xml")
  if (sha == "") next
  file = gv($0, "file")
  fname = gv($0, "filename")
  upd = gv($0, "updated_at")
  expire = gv($0, "expires_at")
  g = gv($0, "green")
  r = gv($0, "red")
  co = gv($0, "chain_ok")
  km = gv($0, "key_match")
  print sha "|" file "|" fname "|" upd "|" expire "|" (g == "" ? "0" : g) "|" (r == "" ? "0" : r) "|" co "|" km
}'
}

# 当前 keybox 指纹
kb_sha() { [ -f "$KB" ] && sha256_of "$KB" || echo ""; }
kb_certs() { [ -f "$KB" ] && grep -c "BEGIN CERTIFICATE" "$KB" 2>/dev/null || echo 0; }
kb_device() {
  [ -f "$KB" ] && sed -n 's/.*DeviceID="\([^"]*\)".*/\1/p' "$KB" 2>/dev/null | head -1
}
kb_expire() {
  # 只解析与当前 sha 匹配的那一条，避免遍历整份索引
  local sha idx line
  sha=$(kb_sha)
  [ -z "$sha" ] && return
  idx="$CFG/keys.json"
  [ -s "$idx" ] || idx="$TMP/keys.json"
  [ -s "$idx" ] || return
  line=$(tr -d '\r\n' < "$idx" 2>/dev/null \
    | sed 's/{[[:space:]]*"sha256_xml"/\n{"sha256_xml"/g' \
    | grep -F "\"$sha\"" | head -1)
  [ -z "$line" ] && return
  printf '%s' "$line" | sed -n 's/.*"expires_at"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}

# 结构校验：必须是 keybox XML，且含 >=3 张证书
valid_keybox() {
  local f="$1"
  [ -s "$f" ] || return 1
  head -c 200 "$f" | grep -q "AndroidAttestation" || return 1
  grep -q "NumberOfKeyboxes" "$f" || return 1
  local n; n=$(grep -c "BEGIN CERTIFICATE" "$f" 2>/dev/null)
  [ "${n:-0}" -ge 3 ] || return 1
  grep -q "BEGIN.*PRIVATE KEY" "$f" || return 1
  return 0
}

restart_ks() {
  [ "$(conf_get restart_keystore)" = "1" ] || return 0
  local pid newpid i
  pid=$(pidof keystore2 2>/dev/null)
  [ -z "$pid" ] && { log "[ks] keystore2 未运行，跳过重启"; return 0; }

  # SIGTERM 常被忽略，直接 SIGKILL；init 会自动拉起
  kill -9 $pid 2>/dev/null
  log "[ks] 已发送 SIGKILL 给 keystore2 ($pid)"

  i=0
  while [ "$i" -lt 24 ]; do
    sleep 0.5
    newpid=$(pidof keystore2 2>/dev/null)
    if [ -n "$newpid" ] && [ "$newpid" != "$pid" ]; then
      log "[ks] keystore2 已重启：$pid → $newpid，新证书生效"
      return 0
    fi
    i=$((i + 1))
  done
  log "[ks] keystore2 12 秒内未重启，请手动重启手机"
  return 1
}

prune_backup() {
  local keep; keep=$(conf_get keep_backup)
  ls -1t "$BK"/keybox-*.xml 2>/dev/null | tail -n +$((keep + 1)) | while read -r f; do rm -f "$f"; done
}


# ---------- CRL 吊销检测 ----------
CRL_URL="https://android.googleapis.com/attestation/status"

# 取当前 keybox 在索引里的 serials（用于与 CRL 比对）
kb_serials() {
  local sha idx; sha=$(kb_sha)
  [ -z "$sha" ] && return
  idx="$CFG/keys.json"
  [ -s "$idx" ] || idx="$TMP/keys.json"
  [ -s "$idx" ] || return
  tr -d '\r\n' < "$idx" 2>/dev/null \
    | sed 's/{[[:space:]]*"sha256_xml"/\n{"sha256_xml"/g' \
    | grep -F "\"$sha\"" | head -1 \
    | sed -n 's/.*"serials"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p' \
    | tr -d ' "\r\n' | tr ',' '\n'
}

cmd_crl() {
  local force="${1:-}"
  local stamp="$CFG/last_crl"
  if [ "$force" != "force" ] && [ -f "$stamp" ]; then
    local age=$(( ($(date +%s) - $(cat "$stamp" 2>/dev/null || echo 0)) / 3600 ))
    [ "$age" -lt 24 ] && [ -s "$TMP/crl.json" ] && { crl_report; return 0; }
  fi
  if ! probe_url "$CRL_URL"; then
    printf '{"ok":false,"error":"吊销名单不可达（可能需要代理，请在设置里填代理地址）"}\n'
    return 1
  fi
  if ! fetch "$CRL_URL" "$TMP/crl.json"; then
    printf '{"ok":false,"error":"吊销名单下载失败（需要联网）"}\n'
    return 1
  fi
  local sz; sz=$(stat -c %s "$TMP/crl.json" 2>/dev/null || echo 0)
  if [ "$sz" -lt 1000 ]; then
    printf '{"ok":false,"error":"吊销名单内容异常"}\n'; return 1
  fi
  date +%s > "$stamp"
  crl_report
}

crl_report() {
  local serials rev=0 total=0 hits="" s
  serials=$(kb_serials 2>/dev/null)
  if [ -z "$serials" ]; then
    printf '{"ok":true,"checked":false,"reason":"当前证书不在索引中，无法取得序列号"}\n'
    return 0
  fi
  for s in $serials; do
    total=$((total + 1))
    if grep -qiF "\"$s\"" "$TMP/crl.json" 2>/dev/null; then
      rev=$((rev + 1))
      hits="$hits${hits:+,}\"$s\""
    fi
  done
  log "[crl] 检查 $total 张证书，命中吊销 $rev 张"
  printf '{"ok":true,"checked":true,"total":%s,"revoked":%s,"hits":[%s],"time":"%s"}\n' \
    "$total" "$rev" "$hits" "$(now_iso)"
}

# ---------- 命令实现 ----------
cmd_status() {
  conf_init
  local sha certs dev exp auto iv rs
  sha=$(kb_sha); certs=$(kb_certs); dev=$(kb_device)
  [ -s "$TMP/keys.json" ] || cp "$CFG/keys.json" "$TMP/keys.json" 2>/dev/null
  exp=$(kb_expire)
  auto=$(conf_get auto); iv=$(conf_get interval_h); rs=$(conf_get restart_keystore)
  local lastupd lastchk
  lastupd=$(grep "\[update\]" "$LOG" 2>/dev/null | tail -1 | cut -d' ' -f1-2)
  lastchk=$(grep "\[check\]" "$LOG" 2>/dev/null | tail -1 | cut -d' ' -f1-2)
  local px iu; px=$(conf_get proxy); iu=$(conf_get index_url)
  printf '{"ok":true,"path":"%s","exists":%s,"size":%s,"sha256":"%s","certs":%s,"device":"%s","expires":"%s","auto":%s,"interval_h":%s,"restart_keystore":%s,"lite":%s,"proxy":"%s","index_url":"%s","last_update":"%s","last_check":"%s","now":"%s"}\n' \
    "$KB" \
    "$([ -f "$KB" ] && echo true || echo false)" \
    "$([ -f "$KB" ] && stat -c %s "$KB" 2>/dev/null || echo 0)" \
    "$sha" "$certs" "$(json_esc "$dev")" "$(json_esc "$exp")" \
    "$auto" "$iv" "$rs" "$(conf_get lite)" \
    "$(json_esc "$px")" "$(json_esc "$iu")" \
    "$(json_esc "$lastupd")" "$(json_esc "$lastchk")" "$(now_iso)"
}

cmd_list() {
  local n="${1:-20}"
  idx_download || { printf '{"ok":false,"error":"无法获取索引，请检查网络"}\n'; return; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
  local cur; cur=$(kb_sha)
  printf '{"ok":true,"source":"evoker.qzz.io","items":['
  idx_rows "$TMP/keys.json" | head -"$n" | {
    first=1
    while IFS='|' read -r sha file fname upd exp g r co km; do
      [ -n "$sha" ] || continue
      [ "$first" = "1" ] || printf ','
      first=0
      printf '{"sha256":"%s","file":"%s","name":"%s","updated":"%s","expires":"%s","green":%s,"red":%s,"chain_ok":"%s","key_match":"%s","current":%s}' \
        "$sha" "$file" "$(json_esc "$fname")" "$upd" "$exp" "$g" "$r" "$co" "$km" \
        "$([ "$sha" = "$cur" ] && echo true || echo false)"
    done
  }
  printf ']}\n'
}

cmd_check() {
  idx_download || { printf '{"ok":false,"error":"无法获取索引"}\n'; return; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
  local cur best=""
  cur=$(kb_sha)
  local nowz; nowz=$(now_iso)
  best=$(idx_rows "$TMP/keys.json" | awk -F'|' -v now="$nowz" '$6==3 && $7==0 && $8=="true" && $9=="true" && $5>now {print $1"|"$3"|"$5; exit}')
  log "[check] 当前=$cur 最佳=$best"
  if [ -z "$best" ]; then
    printf '{"ok":true,"has_update":false,"current":"%s","error":"索引中没有合格条目"}\n' "$cur"
  else
    local bsha bname bexp
    bsha=$(echo "$best" | cut -d'|' -f1); bname=$(echo "$best" | cut -d'|' -f2); bexp=$(echo "$best" | cut -d'|' -f3)
    printf '{"ok":true,"has_update":%s,"current":"%s","latest_sha":"%s","latest_name":"%s","latest_expires":"%s"}\n' \
      "$([ "$bsha" = "$cur" ] && echo false || echo true)" "$cur" "$bsha" "$(json_esc "$bname")" "$bexp"
  fi
}

cmd_update() {
  local want="$1"
  if ! probe_url "$(idx_url)"; then
    printf '{"ok":false,"error":"索引不可达（请在设置里填代理或换索引地址）"}\n'
    return 1
  fi
  idx_download || { printf '{"ok":false,"error":"无法获取索引"}\n'; return 1; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null

  local sha file fname exp
  if [ -n "$want" ]; then
    local row
    row=$(idx_rows "$TMP/keys.json" | grep -E "^$want\||\|$want\|" | head -1)
    [ -z "$row" ] && row=$(idx_rows "$TMP/keys.json" | grep "|$want|" | head -1)
    [ -z "$row" ] && { printf '{"ok":false,"error":"索引中没有该条目"}\n'; return 1; }
    sha=$(echo "$row" | cut -d'|' -f1); file=$(echo "$row" | cut -d'|' -f2)
    fname=$(echo "$row" | cut -d'|' -f3); exp=$(echo "$row" | cut -d'|' -f5)
  else
    local nowz; nowz=$(now_iso)
    local row
    row=$(idx_rows "$TMP/keys.json" | awk -F'|' -v now="$nowz" '$6==3 && $7==0 && $8=="true" && $9=="true" && $5>now {print; exit}')
    [ -z "$row" ] && { printf '{"ok":false,"error":"索引中没有合格条目（可能全部过期/被吊销）"}\n'; return 1; }
    sha=$(echo "$row" | cut -d'|' -f1); file=$(echo "$row" | cut -d'|' -f2)
    fname=$(echo "$row" | cut -d'|' -f3); exp=$(echo "$row" | cut -d'|' -f5)
  fi

  log "[update] 目标 $fname sha=$sha"
  fetch "$(base_url)$file" "$TMP/new.xml" || { printf '{"ok":false,"error":"下载失败"}\n'; log "[update] 下载失败"; return 1; }

  local got; got=$(sha256_of "$TMP/new.xml")
  if [ "$got" != "$sha" ]; then
    printf '{"ok":false,"error":"SHA256 不匹配（期望 %s 实际 %s）"}\n' "$sha" "$got"
    log "[update] sha 不匹配 exp=$sha got=$got"
    return 1
  fi
  if ! valid_keybox "$TMP/new.xml"; then
    printf '{"ok":false,"error":"文件结构校验失败"}\n'; log "[update] 结构校验失败"; return 1
  fi

  # 备份
  if [ -f "$KB" ]; then
    local b="$BK/keybox-$(date +%Y%m%d-%H%M%S)-$(kb_sha | cut -c1-8).xml"
    cp -f "$KB" "$b" 2>/dev/null && log "[backup] $b"
  fi
  mkdir -p /data/adb/tricky_store 2>/dev/null
  cp -f "$TMP/new.xml" "$KB" || { printf '{"ok":false,"error":"写入失败"}\n'; return 1; }
  chmod 600 "$KB" 2>/dev/null
  chown root:root "$KB" 2>/dev/null
  prune_backup
  log "[update] 成功 $fname (到期 $exp) 证书 $(kb_certs) 张"
  local ks_ok=1
  restart_ks || ks_ok=0
  printf '{"ok":true,"sha256":"%s","name":"%s","expires":"%s","certs":%s,"restarted":%s,"ks_running":%s}\n' \
    "$sha" "$(json_esc "$fname")" "$exp" "$(kb_certs)" \
    "$([ "$ks_ok" = "1" ] && [ "$(conf_get restart_keystore)" = "1" ] && echo true || echo false)" \
    "$([ -n "$(pidof keystore2 2>/dev/null)" ] && echo true || echo false)"
}

cmd_backups() {
  printf '{"ok":true,"items":['
  ls -1t "$BK"/keybox-*.xml 2>/dev/null | head -20 | {
    first=1
    while IFS= read -r f; do
      [ "$first" = "1" ] || printf ','
      first=0
      printf '{"file":"%s","name":"%s","size":%s,"sha256":"%s"}' \
        "$(json_esc "$f")" "$(json_esc "$(basename "$f")")" "$(stat -c %s "$f" 2>/dev/null || echo 0)" "$(sha256_of "$f")"
    done
  }
  printf ']}\n'
}

cmd_restore() {
  local f="$1"
  [ -z "$f" ] && { printf '{"ok":false,"error":"缺少文件名"}\n'; return 1; }
  case "$f" in */*) f="$BK/$(basename "$f")";; *) f="$BK/$f";; esac
  [ -f "$f" ] || { printf '{"ok":false,"error":"备份不存在"}\n'; return 1; }
  valid_keybox "$f" || { printf '{"ok":false,"error":"备份文件结构异常"}\n'; return 1; }
  cp -f "$KB" "$BK/keybox-$(date +%Y%m%d-%H%M%S)-before-restore.xml" 2>/dev/null
  cp -f "$f" "$KB" && chmod 600 "$KB" 2>/dev/null
  log "[restore] 从 $(basename "$f") 恢复"
  restart_ks
  printf '{"ok":true,"name":"%s"}\n' "$(json_esc "$(basename "$f")")"
}

cmd_auto() {
  [ "$(conf_get auto)" = "1" ] || { echo '{"ok":true,"skipped":"auto off"}'; return; }
  local iv; iv=$(conf_get interval_h)
  local stamp="$CFG/last_auto"
  if [ -f "$stamp" ]; then
    local age=$(( ($(date +%s) - $(cat "$stamp" 2>/dev/null || echo 0)) / 3600 ))
    [ "$age" -lt "$iv" ] && { echo "{\"ok\":true,\"skipped\":\"间隔未到 ($age/$iv h)\"}"; return; }
  fi
  date +%s > "$stamp"
  local cur best
  cur=$(kb_sha)
  idx_download || { echo '{"ok":false,"error":"索引获取失败"}'; return 1; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
  local nowz; nowz=$(now_iso)
  best=$(idx_rows "$TMP/keys.json" | awk -F'|' -v now="$nowz" '$6==3 && $7==0 && $8=="true" && $9=="true" && $5>now {print $1; exit}')
  if [ -z "$best" ] || [ "$best" = "$cur" ]; then
    log "[auto] 无需更新 (cur=$cur)"
    echo '{"ok":true,"updated":false}'
    return
  fi
  cmd_update "$best" >/dev/null 2>&1
  log "[auto] 已更新到 $best"
  echo "{\"ok\":true,\"updated\":true,\"sha\":\"$best\"}"
}

cmd_log() {
  local n="${1:-40}"
  printf '{"ok":true,"lines":['
  tail -"$n" "$LOG" 2>/dev/null | {
    first=1
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      [ "$first" = "1" ] || printf ','
      first=0
      printf '"%s"' "$(json_esc "$line")"
    done
  }
  printf ']}\n'
}

# ---------- 入口 ----------
case "$1" in
  status)  cmd_status ;;
  list)    cmd_list "${2:-20}" ;;
  check)   cmd_check ;;
  update)  cmd_update "$2" ;;
  use)     cmd_update "$2" ;;
  backups) cmd_backups ;;
  restore) cmd_restore "$2" ;;
  crl)     cmd_crl "$2" ;;
  auto)    cmd_auto ;;
  log)     cmd_log "${2:-40}" ;;
  get)     conf_get "$2" ;;
  set)     conf_set "$2" "$3"; printf '{"ok":true,"%s":"%s"}\n' "$2" "$3" ;;
  *)       echo "用法: $0 status|list|check|update|use|backups|restore|auto|log|get|set" ;;
esac
