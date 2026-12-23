#!/system/bin/sh
# ============================================================================
# Keybox Auto — 核心控制脚本 v2.2.0
# 用法: sh kbctl.sh <命令> [参数]
#   status                     当前证书状态 (JSON)
#   list [n]                   可用来源列表 (JSON，仅通过校验的条目)
#   check                      检查是否有更新 (JSON)
#   update [sha|文件名]         更新（默认取最新可用）(JSON)
#   use <sha|文件名>            使用指定条目
#   backups                    备份列表 (JSON)
#   restore <文件名>            恢复指定备份 (JSON)
#   get <键> / set <键> <值>    读写配置
#   log [n]                    最近日志 (JSON)
#   crl [force]                吊销检测 (JSON)
#   auto                       自动更新（供 service.sh 调用）
# ============================================================================

MODDIR="${MODDIR:-/data/adb/modules/keybox_auto}"
CFG="${KBA_CFG:-/data/adb/keybox_auto}"
TS_DIR="${KBA_TS_DIR:-/data/adb/tricky_store}"
OMK_DIR="${KBA_OMK_DIR:-/data/misc/keystore/omk}"
TS_KB="$TS_DIR/keybox.xml"
OMK_KB="$OMK_DIR/keybox.xml"
BK="$CFG/backup"
LOG="$CFG/keybox_auto.log"
CONF="$CFG/config.conf"
META="$CFG/current.meta"
TMP="$CFG/tmp"
IDX_URL_DEFAULT="https://evoker.qzz.io/keys.json"
BASE_URL_DEFAULT="https://evoker.qzz.io/"
CRL_URL="https://android.googleapis.com/attestation/status"
OMK_UID=1017
OMK_GID=1017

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
target=auto
manufacturer_filter=prefer
renew_days=3
EOF
}
conf_get() {
  conf_init
  local v
  v=$(grep -E "^$1=" "$CONF" 2>/dev/null | head -1 | cut -d= -f2-)
  if [ -z "$v" ]; then
    case "$1" in
      auto) v=1 ;;
      interval_h) v=24 ;;
      restart_keystore) v=1 ;;
      keep_backup) v=8 ;;
      lite) v=1 ;;
      proxy) v="" ;;
      index_url) v="" ;;
      target) v=auto ;;
      manufacturer_filter) v=prefer ;;
      renew_days) v=3 ;;
    esac
  fi
  printf '%s\n' "$v"
}
conf_set() {
  conf_init
  local k="$1" v="$2"
  [ "$v" = '""' ] && v=""
  [ "$v" = "''" ] && v=""
  grep -v "^$k=" "$CONF" > "$CONF.tmp" 2>/dev/null
  printf '%s=%s\n' "$k" "$v" >> "$CONF.tmp" || return 1
  mv -f "$CONF.tmp" "$CONF" 2>/dev/null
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
num_or_null() { case "${1:-}" in ''|*[!0-9-]*) echo null ;; *) echo "$1" ;; esac; }
bool_or_null() { case "${1:-}" in true) echo true ;; false) echo false ;; *) echo null ;; esac; }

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

# ---------- 设备厂商 ----------
device_manufacturer() {
  local p v
  if command -v getprop >/dev/null 2>&1; then
    for p in ro.product.manufacturer ro.product.vendor.manufacturer \
             ro.product.system.manufacturer ro.product.product.manufacturer \
             ro.product.odm.manufacturer ro.product.bootimage.manufacturer; do
      v=$(getprop "$p" 2>/dev/null | tr -d '\r\n')
      [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    done
  fi
  printf '%s\n' "${KBA_MANUFACTURER:-}"
}
man_norm() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'; }
man_alias() {
  local n; n=$(man_norm "$1")
  case "$n" in
    redmi|poco) echo xiaomi ;;
    moto) echo motorola ;;
    *) echo "$n" ;;
  esac
}
dev_man_lc() { man_alias "$(device_manufacturer)"; }

# ---------- 索引解析 ----------
# 索引是 JSON 数组，每项含 sha256_xml/file/filename/xml_bytes/updated_at/expires_at/
# green/red/chain_ok/key_match/status/crl_revoked/manufacturer
# root 子对象是唯一嵌套，先用 sed 剥掉，再按 },{ 切行
idx_download() {
  local idx="$CFG/keys.json" age now
  now=$(date +%s)
  # 5 分钟内重复打开面板直接复用，避免反复下载
  if [ -s "$idx" ]; then
    age=$(( now - $(stat -c %Y "$idx" 2>/dev/null || echo 0) ))
    if [ "$age" -lt 300 ]; then
      cp -f "$idx" "$TMP/keys.json" 2>/dev/null
      return 0
    fi
  fi
  if probe_url "$(idx_url)"; then
    if fetch "$(idx_url)" "$TMP/keys.json" && [ -s "$TMP/keys.json" ]; then
      cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
      return 0
    fi
  fi
  # 失败时退回缓存（不超过 7 天）
  if [ -s "$idx" ]; then
    age=$(( (now - $(stat -c %Y "$idx" 2>/dev/null || echo 0)) / 3600 ))
    if [ "$age" -lt 168 ]; then
      cp -f "$idx" "$TMP/keys.json" 2>/dev/null
      return 0
    fi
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
  st = gv($0, "status")
  crl = gv($0, "crl_revoked")
  man = gv($0, "manufacturer")
  print sha "|" file "|" fname "|" upd "|" expire "|" (g == "" ? "0" : g) "|" (r == "" ? "0" : r) "|" co "|" km "|" st "|" crl "|" man
}'
}

# 通过校验的条目：三绿、red=0、链完整、密钥配对、索引未标记吊销/封禁/过期、未过期
# 输出：匹配标志|sha|file|filename|updated_at|expires_at|green|red|chain_ok|key_match|status|crl_revoked|manufacturer
idx_valid_rows() {
  local f="$1" nowz dev
  nowz=$(now_iso)
  dev=$(dev_man_lc)
  idx_rows "$f" | awk -F'|' -v now="$nowz" -v dev="$dev" '
    {
      if ($6 != "3" || $7 != "0") next
      if ($8 != "true" || $9 != "true") next
      if ($10 == "revoked" || $10 == "banned" || $10 == "expired") next
      if ($11 == "true") next
      if ($5 == "" || $5 <= now) next
      man = $12
      m = 1
      if (dev != "" && man != "") {
        mm = tolower(man); gsub(/[ \t]/, "", mm)
        if (mm == "redmi" || mm == "poco") mm = "xiaomi"
        if (mm == "moto") mm = "motorola"
        if (mm == dev) m = 0
      }
      print m "|" $0
    }'
}

# 单条原始行（12 字段）是否通过校验
row_is_valid() {
  printf '%s\n' "$1" | awk -F'|' -v now="$(now_iso)" 'BEGIN{v=0}
    {
      if ($6 == "3" && $7 == "0" && $8 == "true" && $9 == "true" &&
          $10 != "revoked" && $10 != "banned" && $10 != "expired" &&
          $11 != "true" && $5 != "" && $5 > now) v=1
    }
    END{exit(v ? 0 : 1)}'
}

# 选最佳候选：按厂商匹配设置排序，同组取到期时间最晚的
best_candidate() {
  local f="$1" mode rows
  mode=$(conf_get manufacturer_filter)
  rows=$(idx_valid_rows "$f")
  [ -z "$rows" ] && return 0
  case "$mode" in
    off)
      printf '%s\n' "$rows" | sort -t'|' -k6,6r | head -n 1 ;;
    strict)
      printf '%s\n' "$rows" | awk -F'|' '$1=="0"' | sort -t'|' -k6,6r | head -n 1 ;;
    *)
      printf '%s\n' "$rows" | sort -t'|' -k1,1n -k6,6r | head -n 1 ;;
  esac
}

# ---------- 当前 keybox 元数据 ----------
meta_get() {
  [ -f "$META" ] && grep -E "^$1=" "$META" 2>/dev/null | head -1 | cut -d= -f2-
}

# 把原始 12 字段索引行转成 info 行：
# expires|green|red|status|crl_revoked|manufacturer|filename|updated_at|chain_ok|key_match
row_info() {
  printf '%s\n' "$1" | awk -F'|' '{print $5"|"$6"|"$7"|"$10"|"$11"|"$12"|"$3"|"$4"|"$8"|"$9}'
}

index_file() {
  if [ -s "$CFG/keys.json" ]; then echo "$CFG/keys.json"; return; fi
  [ -s "$TMP/keys.json" ] && echo "$TMP/keys.json"
}

# 按 sha 取当前元数据：优先查最新索引（能感知后来被标吊销/封禁），
# 索引里找不到该 sha 时回退本模块写的 current.meta（索引删条目后仍可知到期）
info_line_for_sha() {
  local sha="$1" f line
  [ -z "$sha" ] && return 0
  f=$(index_file)
  if [ -n "$f" ]; then
    line=$(idx_rows "$f" | awk -F'|' -v s="$sha" '$1 == s {print; exit}')
    if [ -n "$line" ]; then row_info "$line"; return 0; fi
  fi
  if [ -f "$META" ] && [ "$(meta_get sha256)" = "$sha" ]; then
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
      "$(meta_get expires)" "$(meta_get green)" "$(meta_get red)" "$(meta_get status)" \
      "$(meta_get crl_revoked)" "$(meta_get manufacturer)" "$(meta_get filename)" "$(meta_get updated_at)" \
      "$(meta_get chain_ok)" "$(meta_get key_match)"
    return 0
  fi
}

info_is_valid() {
  printf '%s\n' "$1" | awk -F'|' -v now="$(now_iso)" 'BEGIN{v=0}
    {
      if ($1 != "" && $2 == "3" && $3 == "0" &&
          $4 != "revoked" && $4 != "banned" && $4 != "expired" &&
          $5 != "true" && $9 == "true" && $10 == "true" && $1 > now) v=1
    }
    END{exit(v ? 0 : 1)}'
}

# 剩余天数（向下取整；过期返回负数），解析失败返回空
info_days() {
  local exp now
  exp=$(printf '%s' "$1" | cut -d'|' -f1)
  [ -n "$exp" ] || return 0
  now=$(date +%s)
  awk -v ts="$exp" -v now="$now" 'BEGIN{
    y = substr(ts,1,4) + 0; mo = substr(ts,6,2) + 0; d = substr(ts,9,2) + 0
    h = substr(ts,12,2) + 0; mi = substr(ts,15,2) + 0; s = substr(ts,18,2) + 0
    yy = y; mm = mo
    if (mm <= 2) { yy = yy - 1; mm = mm + 12 }
    A = int(yy / 100); B = 2 - A + int(A / 4)
    jdn = int(365.25 * (yy + 4716)) + int(30.6001 * (mm + 1)) + d + B - 1524
    e = (jdn - 2440588) * 86400 + h * 3600 + mi * 60 + s
    diff = (e - now) / 86400
    if (diff >= 0) print int(diff)
    else if (diff != int(diff)) print int(diff) - 1
    else print int(diff)
  }'
}

# 解析 keybox 第一张证书（叶证书）的实际 notAfter（UTC ISO），失败输出空
leaf_expiry_file() {
  local f="$1"
  [ -s "$f" ] || return 0
  awk '/-----BEGIN CERTIFICATE-----/{f=1;next} /-----END CERTIFICATE-----/{if(f)exit} f{print}' "$f" 2>/dev/null \
    | tr -d ' \t\r\n' | base64 -d 2>/dev/null | od -An -tu1 -v 2>/dev/null \
    | awk '
      function tlv(p,   l, cnt, i) {
        T = b[p]; l = b[p+1]
        if (l < 128) { VL = l; VS = p + 2 }
        else { cnt = l - 128; VL = 0; for (i = 0; i < cnt; i++) VL = VL * 256 + b[p + 2 + i]; VS = p + 2 + cnt }
      }
      function skip(p) { tlv(p); return VS + VL }
      function timestr(p,   L, s, i, y, mo, d, h, mi, se) {
        tlv(p); L = VL
        s = ""
        for (i = 0; i < L; i++) s = s sprintf("%c", b[VS + i])
        if (T == 23) {
          y = substr(s,1,2) + 0; y = (y >= 50) ? 1900 + y : 2000 + y
          mo = substr(s,3,2); d = substr(s,5,2); h = substr(s,7,2); mi = substr(s,9,2); se = substr(s,11,2)
        } else {
          y = substr(s,1,4); mo = substr(s,5,2); d = substr(s,7,2); h = substr(s,9,2); mi = substr(s,11,2); se = substr(s,13,2)
        }
        return y "-" mo "-" d "T" h ":" mi ":" se "Z"
      }
      { for (i = 1; i <= NF; i++) b[n++] = $i + 0 }
      END {
        if (n < 10) exit 1
        tlv(0); if (T != 48) exit 1
        p = VS; tlv(p); if (T != 48) exit 1
        p = VS
        tlv(p); if (T == 160) p = VS + VL
        p = skip(p)          # serialNumber
        p = skip(p)          # signature
        p = skip(p)          # issuer
        tlv(p); if (T != 48) exit 1
        v = VS
        v = skip(v)          # notBefore
        print timestr(v)     # notAfter
      }' 2>/dev/null
}

iso_is_future() {
  printf '%s\n' "${1:-}" | awk -v now="$(now_iso)" 'BEGIN{v=0} { if ($0 != "" && $0 > now) v=1 } END{exit(v ? 0 : 1)}'
}

write_meta_row() {
  local row="$1" ovr_exp="${2:-}" sha exp g r st crl man fname upd co km
  sha=$(printf '%s\n' "$row" | cut -d'|' -f1)
  exp=$(printf '%s\n' "$row" | cut -d'|' -f5)
  [ -n "$ovr_exp" ] && exp="$ovr_exp"
  g=$(printf '%s\n' "$row" | cut -d'|' -f6)
  r=$(printf '%s\n' "$row" | cut -d'|' -f7)
  co=$(printf '%s\n' "$row" | cut -d'|' -f8)
  km=$(printf '%s\n' "$row" | cut -d'|' -f9)
  st=$(printf '%s\n' "$row" | cut -d'|' -f10)
  crl=$(printf '%s\n' "$row" | cut -d'|' -f11)
  man=$(printf '%s\n' "$row" | cut -d'|' -f12)
  fname=$(printf '%s\n' "$row" | cut -d'|' -f3)
  upd=$(printf '%s\n' "$row" | cut -d'|' -f4)
  (
    umask 077
    cat > "$META" <<EOF
sha256=$sha
expires=$exp
green=$g
red=$r
status=$st
crl_revoked=$crl
chain_ok=$co
key_match=$km
manufacturer=$man
filename=$fname
updated_at=$upd
saved_at=$(now_iso)
EOF
  )
}

# ---------- 目标（Tricky Store / OMK / CMK）----------
ts_installed() { [ -d "/data/adb/modules/tricky_store" ] || [ -f "$TS_KB" ] || [ -f "$TS_DIR/module.prop" ]; }
omk_installed() { [ -d "/data/adb/modules/oh_my_keymint" ] || [ -d "$OMK_DIR" ]; }

# 输出每行一个目标名
target_list() {
  local t; t=$(conf_get target)
  case "$t" in
    tricky) printf 'tricky\n' ;;
    omk) printf 'omk\n' ;;
    both) printf 'tricky\nomk\n' ;;
    *)
      if ts_installed || omk_installed; then
        ts_installed && printf 'tricky\n'
        omk_installed && printf 'omk\n'
      else
        printf 'tricky\n'
      fi
      ;;
  esac
}

primary_target() {
  local t; t=$(conf_get target)
  case "$t" in
    tricky) echo tricky; return ;;
    omk) echo omk; return ;;
    both) echo tricky; return ;;
  esac
  if [ -f "$TS_KB" ]; then echo tricky; return; fi
  if [ -f "$OMK_KB" ]; then echo omk; return; fi
  if ts_installed; then echo tricky; return; fi
  if omk_installed; then echo omk; return; fi
  echo tricky
}

target_path() {
  case "$1" in
    omk) echo "$OMK_KB" ;;
    *) echo "$TS_KB" ;;
  esac
}
primary_kb() { target_path "$(primary_target)"; }

kb_sha_of() { [ -f "$1" ] && sha256_of "$1"; }
kb_certs_of() {
  local n=0
  [ -f "$1" ] && n=$(grep -c "BEGIN CERTIFICATE" "$1" 2>/dev/null)
  [ -z "$n" ] && n=0
  echo "$n"
}
kb_device_of() {
  [ -f "$1" ] && sed -n 's/.*DeviceID="\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1
}
certs_of() { kb_certs_of "$1"; }

# 结构校验：必须是 keybox XML，且含 >=3 张证书
valid_keybox() {
  local f="$1"
  [ -s "$f" ] || return 1
  head -c 200 "$f" | grep -q "AndroidAttestation" || return 1
  grep -q "NumberOfKeyboxes" "$f" || return 1
  local n; n=$(kb_certs_of "$f")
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

# 写入 Tricky Store（保持原行为）
write_ts() {
  local src="$1"
  mkdir -p "$TS_DIR" 2>/dev/null
  cp -f "$src" "$TS_KB" || return 1
  chmod 600 "$TS_KB" 2>/dev/null
  chown root:root "$TS_KB" 2>/dev/null
  return 0
}

# 写入 OMK/CMK：原子替换（临时文件同目录 + mv）、保留所有者与 SELinux 上下文
write_omk_atomic() {
  local src="$1" dir="$OMK_DIR" dst="$OMK_KB" tmp uid gid ctx need_init=0
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir" 2>/dev/null || return 1
    need_init=1
  fi
  if [ "$need_init" = "1" ]; then
    chmod 770 "$dir" 2>/dev/null
    chown "$OMK_UID:$OMK_GID" "$dir" 2>/dev/null
    if [ -x /system/bin/restorecon ]; then /system/bin/restorecon "$dir" 2>/dev/null; fi
  fi
  tmp="$dir/.keybox.xml.tmp-$$"
  ( umask 077; cat "$src" > "$tmp" ) || { rm -f "$tmp"; return 1; }
  uid=$(stat -c %u "$dst" 2>/dev/null)
  gid=$(stat -c %g "$dst" 2>/dev/null)
  [ -z "$uid" ] && uid="$OMK_UID"
  [ -z "$gid" ] && gid="$OMK_GID"
  chown "$uid:$gid" "$tmp" 2>/dev/null || chown "$uid" "$tmp" 2>/dev/null
  chmod 600 "$tmp" 2>/dev/null
  # 先按旧文件复制 SELinux 上下文（stat %C 在 toybox 可用时）
  if [ -f "$dst" ]; then
    ctx=$(stat -c %C "$dst" 2>/dev/null)
    if [ -n "$ctx" ] && command -v chcon >/dev/null 2>&1; then
      chcon "$ctx" "$tmp" 2>/dev/null
    fi
  fi
  mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 1; }
  chmod 600 "$dst" 2>/dev/null
  chown "$uid:$gid" "$dst" 2>/dev/null || chown "$uid" "$dst" 2>/dev/null
  # 按路径的 file_contexts 重新标注（正常得到 keystore_data_file）
  if [ -x /system/bin/restorecon ]; then
    /system/bin/restorecon "$dst" 2>/dev/null
  elif command -v restorecon >/dev/null 2>&1; then
    restorecon "$dst" 2>/dev/null
  fi
  return 0
}

backup_target() {
  local tgt="$1" path ts sha b
  path=$(target_path "$tgt"); [ -f "$path" ] || return 0
  ts=$(date +%Y%m%d-%H%M%S)
  sha=$(kb_sha_of "$path" | cut -c1-8)
  case "$tgt" in
    omk) b="$BK/omk-keybox-$ts-$sha.xml" ;;
    *)   b="$BK/keybox-$ts-$sha.xml" ;;
  esac
  [ -f "$b" ] && b="${b%.xml}-2.xml"
  cp -f "$path" "$b" 2>/dev/null && log "[backup] $b"
}

prune_backup() {
  local keep; keep=$(conf_get keep_backup)
  case "$keep" in ''|*[!0-9]*) keep=8 ;; esac
  local pat
  for pat in "keybox-*.xml" "omk-keybox-*.xml"; do
    ls -1t "$BK"/$pat 2>/dev/null | tail -n +$((keep + 1)) | while IFS= read -r f; do rm -f "$f"; done
  done
}

# ---------- CRL 吊销检测 ----------
# 取当前 keybox 在索引里的 serials（用于与 CRL 比对）
kb_serials() {
  local sha f
  sha=$(kb_sha_of "$(primary_kb)")
  [ -z "$sha" ] && return
  f=$(index_file); [ -n "$f" ] || return
  tr -d '\r\n' < "$f" 2>/dev/null \
    | sed 's/{[[:space:]]*"sha256_xml"/\n{"sha256_xml"/g' \
    | grep -F "\"$sha\"" | head -n 1 \
    | sed -n 's/.*"serials"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p' \
    | tr -d ' "\r\n' | tr ',' '\n'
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

cmd_crl() {
  local force="${1:-}"
  local stamp="$CFG/last_crl"
  if [ "$force" != "force" ] && [ -f "$stamp" ]; then
    local age=$(( ($(date +%s) - $(cat "$stamp" 2>/dev/null || echo 0)) / 3600 ))
    [ "$age" -lt 24 ] && [ -s "$TMP/crl.json" ] && { crl_report; return 0; }
  fi
  if ! probe_url "$CRL_URL"; then
    printf '{"ok":false,"error":"Google CRL 吊销名单不可达：当前网络连不上 Google（可能需要代理）；这不代表证书已被吊销"}\n'
    return 1
  fi
  if ! fetch "$CRL_URL" "$TMP/crl.json"; then
    printf '{"ok":false,"error":"吊销名单下载失败（需要联网或代理）"}\n'
    return 1
  fi
  local sz; sz=$(stat -c %s "$TMP/crl.json" 2>/dev/null || echo 0)
  if [ "$sz" -lt 1000 ]; then
    printf '{"ok":false,"error":"吊销名单内容异常"}\n'; return 1
  fi
  date +%s > "$stamp"
  crl_report
}

# ---------- 命令实现 ----------
cmd_status() {
  conf_init
  local tp tkb sha certs dev info exp g r st crl man fname upd co km
  tp=$(primary_target); tkb=$(target_path "$tp")
  sha=$(kb_sha_of "$tkb")
  certs=$(kb_certs_of "$tkb")
  dev=$(kb_device_of "$tkb")
  info=$(info_line_for_sha "$sha" 2>/dev/null)
  exp=""; g=""; r=""; st=""; crl=""; man=""; fname=""; upd=""
  if [ -n "$info" ]; then
    IFS='|' read -r exp g r st crl man fname upd co km <<EOF
$info
EOF
  fi
  local valid=null days devman match=null nowz
  nowz=$(now_iso)
  if [ -n "$info" ]; then
    if info_is_valid "$info"; then valid=true; else valid=false; fi
  fi
  local leaf
  leaf=$(leaf_expiry_file "$tkb")
  if [ -n "$leaf" ]; then
    exp="$leaf"
    iso_is_future "$leaf" || valid=false
  fi
  days=$(info_days "$exp")
  devman=$(device_manufacturer)
  if [ -n "$devman" ] && [ -n "$man" ]; then
    if [ "$(man_alias "$man")" = "$(man_alias "$devman")" ]; then match=true; else match=false; fi
  fi
  local auto iv rs lite px iu tset mf rd lastupd lastchk active
  auto=$(conf_get auto); iv=$(conf_get interval_h); rs=$(conf_get restart_keystore)
  lite=$(conf_get lite); px=$(conf_get proxy); iu=$(conf_get index_url)
  tset=$(conf_get target); mf=$(conf_get manufacturer_filter); rd=$(conf_get renew_days)
  lastupd=$(grep "\[update\]" "$LOG" 2>/dev/null | tail -n 1 | cut -d' ' -f1-2)
  lastchk=$(grep "\[check\]" "$LOG" 2>/dev/null | tail -n 1 | cut -d' ' -f1-2)
  active=$(target_list | tr '\n' ',' | sed 's/,$//')
  printf '{"ok":true,"path":"%s","target":"%s","exists":%s,"size":%s,"sha256":"%s","certs":%s,"device":"%s","manufacturer":"%s","manufacturer_match":%s,"expires":"%s","green":%s,"red":%s,"status":"%s","crl_revoked":%s,"valid":%s,"days_left":%s,"device_manufacturer":"%s","auto":%s,"interval_h":%s,"restart_keystore":%s,"lite":%s,"proxy":"%s","index_url":"%s","target_setting":"%s","manufacturer_filter":"%s","renew_days":%s,"active_targets":"%s","last_update":"%s","last_check":"%s","now":"%s"}\n' \
    "$(json_esc "$tkb")" "$tp" \
    "$([ -f "$tkb" ] && echo true || echo false)" \
    "$([ -f "$tkb" ] && stat -c %s "$tkb" 2>/dev/null || echo 0)" \
    "$sha" "$certs" "$(json_esc "$dev")" "$(json_esc "$man")" "$match" \
    "$(json_esc "$exp")" "$(num_or_null "$g")" "$(num_or_null "$r")" "$(json_esc "$st")" "$(bool_or_null "$crl")" \
    "$valid" "$(num_or_null "$days")" "$(json_esc "$devman")" \
    "$auto" "$iv" "$rs" "$lite" "$(json_esc "$px")" "$(json_esc "$iu")" \
    "$tset" "$mf" "$rd" "$active" \
    "$(json_esc "$lastupd")" "$(json_esc "$lastchk")" "$nowz"
}

cmd_list() {
  local n="${1:-20}"
  case "$n" in ''|*[!0-9]*) n=20 ;; esac
  idx_download || { printf '{"ok":false,"error":"无法获取索引（网络不可达，且本地缓存超过 7 天），请检查网络或代理"}\n'; return; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
  local mode rows dev cur count
  mode=$(conf_get manufacturer_filter)
  dev=$(dev_man_lc)
  cur=$(kb_sha_of "$(primary_kb)")
  rows=$(idx_valid_rows "$TMP/keys.json")
  if [ "$mode" = "strict" ]; then rows=$(printf '%s\n' "$rows" | awk -F'|' '$1 == "0"'); fi
  if [ "$mode" = "off" ]; then
    rows=$(printf '%s\n' "$rows" | sort -t'|' -k6,6r)
  else
    rows=$(printf '%s\n' "$rows" | sort -t'|' -k1,1n -k6,6r)
  fi
  count=$(printf '%s\n' "$rows" | sed '/^$/d' | wc -l | tr -d ' ')
  printf '{"ok":true,"source":"evoker.qzz.io","count":%s,"items":[' "$count"
  local first=1
  printf '%s\n' "$rows" | head -n "$n" | while IFS='|' read -r m sha file fname upd exp g r co km st crl man; do
    [ -n "$sha" ] || continue
    [ "$first" = "1" ] || printf ','
    first=0
    local mt=null
    if [ -n "$dev" ]; then
      if [ "$m" = "0" ]; then mt=true; else mt=false; fi
    fi
    printf '{"sha256":"%s","file":"%s","name":"%s","updated":"%s","expires":"%s","green":%s,"red":%s,"chain_ok":"%s","key_match":"%s","status":"%s","crl_revoked":%s,"manufacturer":"%s","match":%s,"current":%s}' \
      "$sha" "$(json_esc "$file")" "$(json_esc "$fname")" "$(json_esc "$upd")" "$(json_esc "$exp")" \
      "$(num_or_null "$g")" "$(num_or_null "$r")" "$co" "$km" "$(json_esc "$st")" "$(bool_or_null "$crl")" \
      "$(json_esc "$man")" "$mt" "$([ "$sha" = "$cur" ] && echo true || echo false)"
  done
  printf ']}\n'
}

cmd_check() {
  idx_download || { printf '{"ok":false,"error":"无法获取索引（网络不可达），请检查网络或代理"}\n'; return; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null
  local cur cinfo cvalid=null cexp="" row
  cur=$(kb_sha_of "$(primary_kb)")
  cinfo=$(info_line_for_sha "$cur")
  if [ -n "$cinfo" ]; then
    if info_is_valid "$cinfo"; then cvalid=true; else cvalid=false; fi
  fi
  cexp=$(printf '%s' "$cinfo" | cut -d'|' -f1)
  row=$(best_candidate "$TMP/keys.json")
  if [ -z "$row" ]; then
    log "[check] 当前=$cur 无合格条目"
    printf '{"ok":true,"has_update":false,"current":"%s","current_valid":%s,"current_expires":"%s","error":"索引中没有合格条目（可能全部过期、被吊销或未通过校验）"}\n' \
      "$cur" "$cvalid" "$(json_esc "$cexp")"
    return 0
  fi
  local mflag sha file fname upd exp g r co km st crl man matched=null devman
  IFS='|' read -r mflag sha file fname upd exp g r co km st crl man <<EOF
$row
EOF
  devman=$(device_manufacturer)
  if [ -n "$devman" ] && [ -n "$man" ]; then
    if [ "$(man_alias "$man")" = "$(man_alias "$devman")" ]; then matched=true; else matched=false; fi
  fi
  local has=false; [ "$sha" != "$cur" ] && has=true
  log "[check] 当前=$cur 最佳=$sha($fname) 到期=$exp"
  printf '{"ok":true,"has_update":%s,"current":"%s","current_valid":%s,"current_expires":"%s","latest_sha":"%s","latest_name":"%s","latest_expires":"%s","latest_manufacturer":"%s","latest_match":%s,"latest_status":"%s"}\n' \
    "$has" "$cur" "$cvalid" "$(json_esc "$cexp")" "$sha" "$(json_esc "$fname")" "$exp" \
    "$(json_esc "$man")" "$matched" "$(json_esc "$st")"
}

cmd_update() {
  local want="$1"
  idx_download || { printf '{"ok":false,"error":"索引不可达（请检查网络或在设置里填代理）"}\n'; return 1; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null

  local tset; tset=$(conf_get target)
  if [ "$tset" = "omk" ] && ! omk_installed; then
    printf '{"ok":false,"error":"未检测到 OMK/CMK（%s 不存在）"}\n' "$(json_esc "$OMK_DIR")"
    return 1
  fi

  local row
  if [ -n "$want" ]; then
    row=$(idx_rows "$TMP/keys.json" | awk -F'|' -v w="$want" '$1 == w || $3 == w {print; exit}')
    if [ -z "$row" ]; then printf '{"ok":false,"error":"索引中没有该条目"}\n'; return 1; fi
    if ! row_is_valid "$row"; then
      printf '{"ok":false,"error":"该条目未通过校验（需三绿、红0、链完整、密钥配对、未吊销、未过期）"}\n'; return 1
    fi
  else
    row=$(best_candidate "$TMP/keys.json")
    if [ -z "$row" ]; then printf '{"ok":false,"error":"索引中没有合格条目（可能全部过期、被吊销或未通过校验）"}\n'; return 1; fi
    row=$(printf '%s\n' "$row" | cut -d'|' -f2-)
  fi

  local sha file fname upd exp g r co km st crl man
  IFS='|' read -r sha file fname upd exp g r co km st crl man <<EOF
$row
EOF

  # 厂商匹配：strict 模式下拒绝不匹配的条目
  local devman matched=false
  devman=$(device_manufacturer)
  if [ -n "$devman" ] && [ -n "$man" ]; then
    if [ "$(man_alias "$man")" = "$(man_alias "$devman")" ]; then matched=true; fi
  fi
  local mf; mf=$(conf_get manufacturer_filter)
  if [ "$mf" = "strict" ] && [ "$matched" != "true" ]; then
    printf '{"ok":false,"error":"证书厂商与本机不匹配（%s ≠ %s），严格模式已拒绝"}\n' \
      "$(json_esc "${man:-未知}")" "$(json_esc "${devman:-未知}")"
    return 1
  fi

  # 生效目标（排除未安装的 OMK）
  local eff="" tgt
  for tgt in $(target_list); do
    if [ "$tgt" = "omk" ] && ! omk_installed; then
      if [ "$tset" = "both" ]; then continue; fi
      printf '{"ok":false,"error":"未检测到 OMK/CMK（%s 不存在）"}\n' "$(json_esc "$OMK_DIR")"
      return 1
    fi
    eff="$eff $tgt"
  done
  eff=$(echo $eff)
  [ -z "$eff" ] && { printf '{"ok":false,"error":"没有可用的更新目标"}\n'; return 1; }

  # 所有目标都已经是同一份 keybox：不重复写入
  local need_write=0 tsha
  for tgt in $eff; do
    tsha=$(kb_sha_of "$(target_path "$tgt")")
    [ "$tsha" = "$sha" ] || need_write=1
  done
  if [ "$need_write" = "0" ]; then
    write_meta_row "$row" "$exp"
    printf '{"ok":true,"unchanged":true,"sha256":"%s","name":"%s","expires":"%s","manufacturer":"%s","targets":"%s","written":""}\n' \
      "$sha" "$(json_esc "$fname")" "$(json_esc "$exp")" "$(json_esc "$man")" "$(printf '%s' "$eff" | tr ' ' ',')"
    return 0
  fi

  log "[update] 目标 $fname sha=$sha 厂商=$man 目标=$eff"
  fetch "$(base_url)$file" "$TMP/new.xml" || { printf '{"ok":false,"error":"下载失败（证书文件）"}\n'; log "[update] 下载失败"; return 1; }

  local got; got=$(sha256_of "$TMP/new.xml")
  if [ "$got" != "$sha" ]; then
    printf '{"ok":false,"error":"SHA256 不匹配（期望 %s 实际 %s）"}\n' "$sha" "$got"
    log "[update] sha 不匹配 exp=$sha got=$got"
    return 1
  fi
  if ! valid_keybox "$TMP/new.xml"; then
    printf '{"ok":false,"error":"文件结构校验失败"}\n'; log "[update] 结构校验失败"; return 1
  fi
  # 以叶证书实际 notAfter 为准；索引元数据过期/不准时直接拒绝
  local leaf
  leaf=$(leaf_expiry_file "$TMP/new.xml")
  if [ -n "$leaf" ]; then
    if ! iso_is_future "$leaf"; then
      printf '{"ok":false,"error":"下载的证书实际已过期（到期 %s）"}\n' "$leaf"
      log "[update] 下载证书实际已过期：$leaf"
      return 1
    fi
    if [ "$(printf '%s' "$leaf" | cut -c1-19)" != "$(printf '%s' "$exp" | cut -c1-19)" ]; then
      log "[update] 索引到期 $exp 与叶证书实际到期 $leaf 不一致，采用实际值"
    fi
    exp="$leaf"
  fi

  local written="" failed="" tpath ok_count=0
  for tgt in $eff; do
    tpath=$(target_path "$tgt")
    [ "$(kb_sha_of "$tpath")" = "$sha" ] && continue
    backup_target "$tgt"
    if [ "$tgt" = "omk" ]; then
      if write_omk_atomic "$TMP/new.xml"; then
        written="$written $tgt"; ok_count=$((ok_count + 1))
      else
        failed="$failed $tgt"; log "[update] 写入 OMK 失败"
      fi
    else
      if write_ts "$TMP/new.xml"; then
        written="$written $tgt"; ok_count=$((ok_count + 1))
      else
        failed="$failed $tgt"; log "[update] 写入 Tricky Store 失败"
      fi
    fi
  done
  written=$(echo $written); failed=$(echo $failed)

  if [ "$ok_count" = "0" ]; then
    printf '{"ok":false,"error":"写入失败（%s）"}\n' "$failed"
    return 1
  fi

  write_meta_row "$row" "$exp"
  prune_backup

  # Tricky Store：按配置重启 keystore2；OMK/CMK 由它自己的 watcher 热加载
  local restarted=false ks_ok=1
  case " $written " in
    *" tricky "*)
      if [ "$(conf_get restart_keystore)" = "1" ]; then
        restart_ks || ks_ok=0
        [ "$ks_ok" = "1" ] && restarted=true
      fi
      ;;
  esac

  log "[update] 成功 $fname (到期 $exp) 证书 $(certs_of "$TMP/new.xml") 张 写入：$written"
  printf '{"ok":true,"sha256":"%s","name":"%s","expires":"%s","manufacturer":"%s","certs":%s,"targets":"%s","written":"%s","failed":"%s","restarted":%s,"ks_running":%s,"manufacturer_match":%s}\n' \
    "$sha" "$(json_esc "$fname")" "$(json_esc "$exp")" "$(json_esc "$man")" \
    "$(certs_of "$TMP/new.xml")" \
    "$(printf '%s' "$eff" | tr ' ' ',')" "$written" "$failed" \
    "$restarted" "$([ -n "$(pidof keystore2 2>/dev/null)" ] && echo true || echo false)" "$matched"
}

cmd_backups() {
  printf '{"ok":true,"items":['
  ls -1t "$BK"/keybox-*.xml "$BK"/omk-keybox-*.xml 2>/dev/null | head -n 20 | {
    first=1
    while IFS= read -r f; do
      [ "$first" = "1" ] || printf ','
      first=0
      local base tgt=tricky
      base=$(basename "$f")
      case "$base" in omk-keybox-*) tgt=omk ;; esac
      printf '{"file":"%s","name":"%s","size":%s,"sha256":"%s","target":"%s"}' \
        "$(json_esc "$f")" "$(json_esc "$base")" "$(stat -c %s "$f" 2>/dev/null || echo 0)" "$(sha256_of "$f")" "$tgt"
    done
  }
  printf ']}\n'
}

cmd_restore() {
  local f="$1" base tgt path
  [ -z "$f" ] && { printf '{"ok":false,"error":"缺少文件名"}\n'; return 1; }
  base=$(basename "$f")
  case "$base" in omk-keybox-*) tgt=omk ;; *) tgt=tricky ;; esac
  f="$BK/$base"
  [ -f "$f" ] || { printf '{"ok":false,"error":"备份不存在"}\n'; return 1; }
  valid_keybox "$f" || { printf '{"ok":false,"error":"备份文件结构异常"}\n'; return 1; }
  path=$(target_path "$tgt")
  if [ "$tgt" = "omk" ] && ! omk_installed; then
    printf '{"ok":false,"error":"未检测到 OMK/CMK，无法恢复到 OMK 目录"}\n'; return 1
  fi
  backup_target "$tgt"
  if [ "$tgt" = "omk" ]; then
    write_omk_atomic "$f" || { printf '{"ok":false,"error":"写入 OMK 失败"}\n'; return 1; }
  else
    write_ts "$f" || { printf '{"ok":false,"error":"写入失败"}\n'; return 1; }
  fi
  # 若索引中能查到这份备份，刷新元数据，避免状态退回“到期未知”
  local ifile rrow rsha
  ifile=$(index_file)
  rsha=$(kb_sha_of "$(target_path "$tgt")")
  if [ -n "$ifile" ] && [ -n "$rsha" ]; then
    rrow=$(idx_rows "$ifile" | awk -F'|' -v s="$rsha" '$1 == s {print; exit}')
    [ -n "$rrow" ] && write_meta_row "$rrow"
  fi
  log "[restore] 从 $base 恢复到 $tgt"
  local restarted=false
  if [ "$tgt" = "tricky" ] && [ "$(conf_get restart_keystore)" = "1" ]; then
    restart_ks && restarted=true
  fi
  printf '{"ok":true,"name":"%s","target":"%s","restarted":%s}\n' "$(json_esc "$base")" "$tgt" "$restarted"
}

cmd_auto() {
  [ "$(conf_get auto)" = "1" ] || { echo '{"ok":true,"skipped":"auto off"}'; return; }
  local iv; iv=$(conf_get interval_h)
  case "$iv" in ''|*[!0-9]*) iv=24 ;; esac
  local stamp="$CFG/last_auto"
  if [ -f "$stamp" ]; then
    local age=$(( ($(date +%s) - $(cat "$stamp" 2>/dev/null || echo 0)) / 3600 ))
    [ "$age" -lt "$iv" ] && { echo "{\"ok\":true,\"skipped\":\"间隔未到 ($age/$iv h)\"}"; return; }
  fi
  idx_download || { echo '{"ok":false,"error":"索引获取失败"}'; return 1; }
  cp -f "$TMP/keys.json" "$CFG/keys.json" 2>/dev/null

  local best
  best=$(best_candidate "$TMP/keys.json")
  if [ -z "$best" ]; then
    log "[auto] 无合格候选（可能全部过期、被吊销或未通过校验）"
    echo '{"ok":true,"updated":false,"reason":"no_valid_candidate"}'
    return 0
  fi
  local raw mflag bsha bfile bfname bupd bexp bg br bco bkm bst bcrl bman
  raw=$(printf '%s\n' "$best" | cut -d'|' -f2-)
  IFS='|' read -r bsha bfile bfname bupd bexp bg br bco bkm bst bcrl bman <<EOF
$raw
EOF

  local need=0 tgt tpath tsha tinfo td tman devman rd mf
  devman=$(device_manufacturer)
  rd=$(conf_get renew_days); case "$rd" in ''|*[!0-9]*) rd=3 ;; esac
  mf=$(conf_get manufacturer_filter)
  for tgt in $(target_list); do
    tpath=$(target_path "$tgt")
    if [ "$tgt" = "omk" ] && ! omk_installed; then continue; fi
    tsha=$(kb_sha_of "$tpath")
    [ "$tsha" = "$bsha" ] && continue
    if [ -z "$tsha" ]; then need=1; break; fi
    tinfo=$(info_line_for_sha "$tsha")
    if ! info_is_valid "$tinfo"; then need=1; break; fi
    td=$(info_days "$tinfo")
    case "$td" in ''|*[!0-9-]*) need=1; break ;; esac
    if [ "$td" -le "$rd" ]; then need=1; break; fi
    tman=$(printf '%s' "$tinfo" | cut -d'|' -f6)
    if [ "$mf" != "off" ] && [ -n "$devman" ] && [ -n "$tman" ] &&
       [ "$(man_alias "$tman")" != "$(man_alias "$devman")" ] &&
       [ -n "$bman" ] && [ "$(man_alias "$bman")" = "$(man_alias "$devman")" ]; then
      need=1; break
    fi
  done

  if [ "$need" = "0" ]; then
    log "[auto] 当前证书仍有效，无需更新 (cur=$bsha)"
    echo '{"ok":true,"updated":false,"reason":"current_ok"}'
    return 0
  fi

  local out
  out=$(cmd_update "$bsha" 2>&1)
  if printf '%s' "$out" | grep -q '"ok":true'; then
    date +%s > "$stamp"
    log "[auto] 已更新到 $bfname ($bsha)"
    echo "{\"ok\":true,\"updated\":true,\"sha\":\"$bsha\"}"
  else
    log "[auto] 更新失败：$out"
    echo '{"ok":false,"updated":false,"error":"更新失败"}'
  fi
}

cmd_log() {
  local n="${1:-40}"
  printf '{"ok":true,"lines":['
  tail -n "$n" "$LOG" 2>/dev/null | {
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
  set)     conf_set "$2" "$3"; printf '{"ok":true,"%s":"%s"}\n' "$2" "$(json_esc "$3")" ;;
  *)       echo "用法: $0 status|list|check|update|use|backups|restore|auto|crl|log|get|set" ;;
esac
