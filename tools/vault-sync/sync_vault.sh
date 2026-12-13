#!/bin/sh
# vault-sync：iCloud 主库 → 本地只读镜像（单向，永不反向）
# 用法：sh sync_vault.sh [--quiet]
# 行为：
#   - 主库未变（sha256 与上次记录相同）时不复制；
#   - iCloud 占位文件先 brctl download，并轮询到可读（最多 20 秒）；
#   - 复制后重算 sha256 与主库比对，不一致即失败（防半截复制）；
#   - 本地镜像被改过（与上次记录不符）→ 以主库覆盖并记日志；
#   - 任何失败只写日志（600，按 1 MB 轮转），不影响主链路。
#
# 2026-12-13 全审修复（C-25）：umask 077；dataless 轮询；复制后校验；
# 失败显式落日志；日志权限 600 并按大小轮转；目录仅新建时 chmod 700。
set -eu
umask 077
SRC="${AISANDBOX_VAULT_SRC:-$HOME/.config/aisandbox/vault-src.kdbx}"
DIR="$HOME/.config/aisandbox"
DST="$DIR/vault.kdbx"
STAMP="$DIR/.vault-sync.stamp"
LOG="$DIR/vault-sync.log"
QUIET="${1:-}"
LOG_MAX=1048576

if [ ! -d "$DIR" ]; then
  mkdir -p "$DIR"
  chmod 700 "$DIR"
fi
[ -f "$LOG" ] || : > "$LOG"
chmod 600 "$LOG" 2>/dev/null || true

log(){ printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
say(){ [ "$QUIET" = "--quiet" ] || printf '%s\n' "$*"; }

# 日志轮转：超过 1 MB 即滚动一份（只保留 1 个旧档）
SZ=$(stat -f%z "$LOG" 2>/dev/null || echo 0)
if [ "$SZ" -gt "$LOG_MAX" ]; then
  mv -f "$LOG" "$LOG.1" 2>/dev/null || true
  : > "$LOG"
  chmod 600 "$LOG" 2>/dev/null || true
fi

[ -f "$SRC" ] || { log "跳过：主库不存在 $SRC"; say "主库不存在，未同步"; exit 0; }

# iCloud dataless 占位：先请求下载，再轮询到可读（最多 20 秒）
if [ ! -s "$SRC" ]; then
  /usr/bin/brctl download "$SRC" 2>/dev/null || true
  n=0
  while [ "$n" -lt 20 ] && [ ! -s "$SRC" ]; do
    sleep 1
    n=$((n+1))
  done
  if [ ! -s "$SRC" ]; then
    log "失败：主库未物化（20 秒内仍为 0 字节）"
    say "同步失败（主库未下载完成，见日志）"
    exit 1
  fi
fi

SUM=$(/usr/bin/shasum -a 256 "$SRC" | /usr/bin/awk '{print $1}')
PREV=""
[ -f "$STAMP" ] && PREV=$(cat "$STAMP" 2>/dev/null || true)

# 本地被改检测（镜像应只读）——必须先于「主库未变」早退，
# 否则主库没变而镜像被改（最常见情形）时永远发现不了，坏镜像会一直生效。
LOCALDIFF=0
if [ -f "$DST" ] && [ -n "$PREV" ]; then
  CUR=$(/usr/bin/shasum -a 256 "$DST" | /usr/bin/awk '{print $1}')
  if [ "$CUR" != "$PREV" ]; then
    LOCALDIFF=1
    log "检测到本地镜像被修改，按策略用主库覆盖（local=${CUR}）"
  fi
fi

if [ -f "$DST" ] && [ "$SUM" = "$PREV" ] && [ "$LOCALDIFF" -eq 0 ]; then
  say "主库未变，无需同步"
  exit 0
fi

TMP="$DST.tmp.$$"
trap '[ -n "${TMP:-}" ] && /bin/rm -f "$TMP"' EXIT INT TERM HUP
if ! /bin/cp "$SRC" "$TMP" 2>>"$LOG"; then
  /bin/rm -f "$TMP"
  log "失败：复制出错"
  say "同步失败（见日志）"
  exit 1
fi
/bin/chmod 600 "$TMP"
# 复制后重算 sha：与主库不一致即失败，不把半截文件换成镜像
TMP_SUM=$(/usr/bin/shasum -a 256 "$TMP" | /usr/bin/awk '{print $1}')
if [ "$TMP_SUM" != "$SUM" ]; then
  /bin/rm -f "$TMP"
  log "失败：复制后校验不一致（src=$SUM tmp=${TMP_SUM}）"
  say "同步失败（校验不一致，见日志）"
  exit 1
fi
/bin/mv -f "$TMP" "$DST" || { log "失败：替换镜像"; exit 1; }
printf '%s' "$SUM" > "$STAMP"
/bin/chmod 600 "$STAMP"
log "已同步 $SUM"
say "已同步：$SUM"
