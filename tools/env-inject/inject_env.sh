#!/bin/sh
# aisandbox 密钥注入器（2026-12-13 P1-6 逐条容错版）
# 只调 secretcli pairs（本脚本自设 AISANDBOX_ALLOW_PAIRS=1 门禁）。登录时把全部密钥注入 launchd 环境：
#   - 逐条容错：pairs rc=11 表示「部分条目被跳过（读取失败/空值/非 UTF-8）」——已读到的条目照常注入，
#     跳过的键名汇总到 stderr 并回 11，绝不把跳过当成功；
#   - pairs 硬故障（钥匙串列举/锁故障等）整轮中止，不覆盖已有环境；
#   - 一条都没注入成功时中止且不清洗已有环境（防止「登录后一把密钥都不在」）；
#   - 单条 setenv 失败计数并回 11；注入清单 .injected_keys（600，只存键名）供删除时限定范围；
#   - 本次 setenv 失败的键不再被「失效清理」误清出环境（P3-5）；值按首个 TAB 切分，首尾 TAB 不再被吃；
#   - r2 RW-08：清单更新与 wrapper 的 reg_add/reg_del 共用同一把锁（.injected_keys.lock），
#     注入器持锁「读-改-写」并在写回前重读登记表——并发 set 的新键不再被整表替换丢掉、
#     也不会被失效清理 unsetenv；
#   - r3 卡 6A：pairs 显式钉 `--service aisandbox-secrets.v2`（常量，不读环境变量），
#     登录注入的目标库不受 AISANDBOX_KCH_SERVICE 等变量影响；
#   - --dry-run：只读校验、不写环境不写清单，用于自测。
# 退出码：0 全部注入；11 部分跳过或部分失败（stderr 有明细）；其他＝pairs 硬故障原样透出。
# 纪律：不打印任何密钥值；不动钥匙串 ACL；不代点「始终允许」。
set -u
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# r2 RW-12：多布局回落——.local/bin → ~/.config/aisandbox → 同目录 wrapper → PATH
STORE=""
for _c in "$HOME/.local/bin/secretcli" "$HOME/.config/aisandbox/secretcli" \
          "$HERE/../secrets-editor/secret_store.sh"; do
  if [ -x "$_c" ]; then STORE="$_c"; break; fi
done
if [ -z "$STORE" ]; then STORE=$(command -v secretcli 2>/dev/null || true); fi
STATE="$HOME/.config/aisandbox/.injected_keys"
# r3 卡 6A：注入服务钉死为常量，不读 AISANDBOX_KCH_SERVICE 等环境变量；
# 否则登录注入会被环境变量带到别的库，把别的库键 setenv 并写进默认 .injected_keys。
SERVICE="aisandbox-secrets.v2"
LOCK="$STATE.lock"
TAB=$(printf '\t')
LC="${AISANDBOX_LAUNCHCTL:-/bin/launchctl}"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

[ -n "$STORE" ] && [ -x "$STORE" ] || { echo "缺少 secretcli（已查 ~/.local/bin、~/.config/aisandbox、仓库同目录、PATH）" >&2; exit 1; }
AISANDBOX_ALLOW_PAIRS=1
export AISANDBOX_ALLOW_PAIRS

# 登记表锁（r2 RW-08）：与 secret_store.sh 的 reg_add/reg_del 必须同一把锁、同一算法。
# macOS 无 flock(1)：优先 flock，缺失时退回 mkdir 原子占位；AISANDBOX_LOCK_MODE=portable 可强制后者。
LOCK_HELD=0
lock_acquire() {
  /bin/mkdir -p "$(dirname "$STATE")" 2>/dev/null || true
  if [ "${AISANDBOX_LOCK_MODE:-auto}" != "portable" ] && command -v flock >/dev/null 2>&1; then
    exec 9>>"$LOCK" || return 1
    if flock -w 20 9 2>/dev/null; then LOCK_HELD=1; return 0; fi
    exec 9>&-
    return 1
  fi
  _n=0
  while [ "$_n" -lt 200 ]; do
    if /bin/mkdir "$LOCK.d" 2>/dev/null; then
      printf '%s\n' "$$" > "$LOCK.d/pid" 2>/dev/null || true
      LOCK_HELD=2
      return 0
    fi
    _p=$(/bin/cat "$LOCK.d/pid" 2>/dev/null || true)
    if [ -n "$_p" ] && ! kill -0 "$_p" 2>/dev/null; then
      /bin/rm -rf "$LOCK.d" 2>/dev/null || true
      continue
    fi
    _n=$((_n + 1))
    sleep 0.1 2>/dev/null || sleep 1
  done
  return 1
}
lock_release() {
  case "${LOCK_HELD:-0}" in
    1) flock -u 9 2>/dev/null || true; exec 9>&- ;;
    2) /bin/rm -rf "$LOCK.d" 2>/dev/null || true ;;
  esac
  LOCK_HELD=0
}

# pairs 的 stderr 只含键名与 OSStatus（SKIPREAD/SKIPEMPTY/SKIPUTF8/SKIPNL/SKIPINVALID 行），不含值
SKIPLOG="${TMPDIR:-/tmp}/aisandbox-pairs.$$"
( umask 077; : > "$SKIPLOG" ) || { echo "无法创建临时文件：$SKIPLOG" >&2; exit 1; }

TMP="$STATE.$$"
FAILFILE="$STATE.fail.$$"
# X-02（2026-12-13 推送前审查）：本次被 pairs 跳过的键单独记账，失效清理必须豁免它们——
# 读不到只是本轮读不到，环境里上一次注入的旧值仍然有效，不得 unsetenv。
SKIPFILE="$STATE.skip.$$"
# r2 RW-08：进入 pairs 之前的登记表快照。失效清理只针对快照内的键；
# 并发 set 在窗口内新加的键不在快照里，必须原样保留。
SNAP="$STATE.snap.$$"
CUR="$STATE.cur.$$"
NEW="$STATE.new.$$"
trap '/bin/rm -f "$TMP" "$FAILFILE" "$SKIPFILE" "$SNAP" "$CUR" "$NEW" "$NEW.$$" "$SKIPLOG"' EXIT INT TERM HUP
: > "$TMP"
: > "$FAILFILE"
: > "$SKIPFILE"
if [ -f "$STATE" ]; then /bin/cp "$STATE" "$SNAP" 2>/dev/null || : > "$SNAP"; else : > "$SNAP"; fi

OUT=$("$STORE" --service "$SERVICE" pairs 2>"$SKIPLOG")
PRC=$?
if [ "$PRC" -ne 0 ] && [ "$PRC" -ne 11 ]; then
  echo "密钥读取失败（pairs rc=${PRC}），本次注入中止（不覆盖已有环境）" >&2
  /bin/cat "$SKIPLOG" >&2 2>/dev/null || true
  exit "$PRC"
fi

SKIPN=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"||$1=="SKIPEMPTY"||$1=="SKIPUTF8"||$1=="SKIPNL"||$1=="SKIPINVALID"{n++} END{print n+0}' "$SKIPLOG" 2>/dev/null || echo 0)
SKIPR=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"{n++} END{print n+0}' "$SKIPLOG" 2>/dev/null || echo 0)
SKIPPED=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"||$1=="SKIPEMPTY"||$1=="SKIPUTF8"||$1=="SKIPNL"||$1=="SKIPINVALID"{printf "%s ", $2}' "$SKIPLOG" 2>/dev/null || true)
# B-1（增量复审）：只豁免「本轮读不到」的 SKIPREAD——它的旧值仍然有效；
# SKIPEMPTY/SKIPUTF8/SKIPNL 表示值已失效（清空/二进制/多行），必须 fail-closed 清出环境。
/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"{print $2}' "$SKIPLOG" > "$SKIPFILE" 2>/dev/null || true

N=0
INJ=0
SKIPM=0
SKIPI=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  N=$((N + 1))
  key=${line%%"$TAB"*}
  if [ "$key" = "$line" ]; then
    # 无 TAB＝畸形行（多行值的续行、被截断的记录等）。绝不回显内容：只报行号与长度。
    SKIPI=$((SKIPI + 1))
    echo "跳过畸形行（第 ${N} 行，长度 ${#line}）：内容已隐去" >&2
    continue
  fi
  val=${line#*"$TAB"}
  case "$key" in
    *[!A-Za-z0-9_]*)
      # 键名不合法时同样不回显（该「键」可能是上一条多行值的片段）
      SKIPI=$((SKIPI + 1))
      echo "跳过非法键名（第 ${N} 行，长度 ${#key}）：内容已隐去" >&2
      continue ;;
    *_MASTER*) echo "跳过主密码类键（不注入环境）：$key" >&2; SKIPM=$((SKIPM + 1)); continue ;;
  esac
  [ -n "$val" ] || continue
  if [ "$DRY" -eq 1 ]; then INJ=$((INJ + 1)); continue; fi
  if "$LC" setenv "$key" "$val"; then
    printf '%s\n' "$key" >> "$TMP"
    INJ=$((INJ + 1))
  else
    echo "setenv 失败：$key" >&2
    printf '%s\n' "$key" >> "$FAILFILE"
  fi
done <<EOF
$OUT
EOF

if [ "$DRY" -eq 1 ]; then
  echo "dry-run：pairs=$N 可注入=$INJ 跳过=${SKIPN}（读取失败 ${SKIPR}）主密码类=$SKIPM 畸形或非法键=${SKIPI}（未写环境、未写清单）"
  exit 0
fi

# 全灭保护：确有跳过/失败且一条都没注入成功时，才中止且不覆盖已有环境。
# B-3（增量复审）：空库（N=0、rc=0）不是故障——走正常清理，把旧环境与旧清单清空。
if [ "$INJ" -eq 0 ] && { [ "$SKIPN" -gt 0 ] || [ "$SKIPI" -gt 0 ] || [ "$PRC" -eq 11 ]; }; then
  echo "本次 0 条注入成功（pairs 跳过 ${SKIPN} 条，rc=${PRC}），中止且不覆盖已有环境" >&2
  [ -n "$SKIPPED" ] && echo "被跳过：${SKIPPED}" >&2
  exit 11
fi

# r2 RW-08：与 wrapper 共用同一把锁，持锁「重读登记表 → 失效清理 → 合并写回」。
# 旧实现直接用本轮注入结果整表替换，窗口内并发 set 的键会被丢掉，随后还被 unsetenv。
if ! lock_acquire; then
  echo "登记表加锁失败（20 秒超时：$LOCK），本次不清理环境、不写清单" >&2
  exit 11
fi
if [ -f "$STATE" ]; then /bin/cp "$STATE" "$CUR" 2>/dev/null || : > "$CUR"; else : > "$CUR"; fi
/bin/cp "$CUR" "$NEW" 2>/dev/null || : > "$NEW"

# 失效清理：只动「进入 pairs 前的快照」里、本轮既未注入也未跳过、且当前仍在清单中的键。
# 并发新增的键不在快照里，天然豁免，绝不会被 unsetenv。
while IFS= read -r old; do
  [ -n "$old" ] || continue
  # X-02：本轮读不到的键保留旧环境，并继续留在清单里（下次仍可被判为「已注入」）
  if /usr/bin/grep -qxF "$old" "$SKIPFILE" 2>/dev/null; then continue; fi
  if /usr/bin/grep -qxF "$old" "$TMP" 2>/dev/null; then continue; fi
  if /usr/bin/grep -qxF "$old" "$FAILFILE" 2>/dev/null; then continue; fi
  # 已被并发删除/改名移出清单的键不再动环境
  if ! /usr/bin/grep -qxF "$old" "$NEW" 2>/dev/null; then continue; fi
  "$LC" unsetenv "$old" 2>/dev/null || true
  /usr/bin/awk -v k="$old" '$0 != k' "$NEW" > "$NEW.$$" && /bin/mv -f "$NEW.$$" "$NEW"
  echo "已清除失效环境变量：$old" >&2
done < "$SNAP"

# 本轮注入成功的键并入重读后的清单（去重；失败/跳过的键保持原状）
while IFS= read -r k; do
  [ -n "$k" ] || continue
  /usr/bin/grep -qxF "$k" "$NEW" 2>/dev/null || printf '%s\n' "$k" >> "$NEW"
done < "$TMP"

/bin/mv -f "$NEW" "$STATE"
/bin/chmod 600 "$STATE" 2>/dev/null || true
lock_release

FAILN=0
if [ -s "$FAILFILE" ]; then
  FAILN=$(/usr/bin/wc -l < "$FAILFILE" | /usr/bin/tr -d ' ')
fi
# X-03／X-05：权威退出码 PRC=11 与畸形/非法键计数都必须进最终判定，
# 不允许「明细不可读」或「只跳过非法键」时落回 rc=0 谎报成功。
if [ "$SKIPN" -gt 0 ] || [ "$FAILN" -gt 0 ] || [ "$SKIPI" -gt 0 ] || [ "$PRC" -eq 11 ]; then
  echo "注入完成但不完整：成功 ${INJ} 条／跳过 ${SKIPN} 条／畸形或非法键 ${SKIPI} 条／setenv 失败 ${FAILN} 条" >&2
  if [ "$PRC" -eq 11 ] && [ "$SKIPN" -eq 0 ]; then
    echo "pairs 报部分跳过（rc=11），但跳过明细不可读：${SKIPLOG}" >&2
  fi
  if [ "$SKIPI" -gt 0 ]; then
    echo "${SKIPI} 行协议记录畸形或键名非法，已跳过且不回显内容。" >&2
  fi
  if [ "$SKIPN" -gt 0 ]; then
    echo "被跳过的键（未注入，不含值）：${SKIPPED}" >&2
    if [ "$SKIPR" -gt 0 ]; then
      echo "${SKIPR} 条密钥因钥匙串授权缺失被跳过，请在钥匙串访问中对这些条目点「始终允许」。" >&2
      echo "路径：钥匙串访问 /System/Applications/Utilities/Keychain Access.app → 登录 → 服务 aisandbox-secrets → 选中条目 → 右键「显示简介」→「访问控制」→ 勾选「允许所有应用程序访问此项目」（或加入 secretctl 后点「始终允许」）。" >&2
    fi
  fi
  if [ "$FAILN" -gt 0 ]; then
    echo "setenv 失败的键已留在清单里，下次登录重试前不会被失效清理误清。" >&2
  fi
  exit 11
fi
echo "已注入 $INJ 条（清单 $(/usr/bin/wc -l < "$STATE" | /usr/bin/tr -d ' ') 行）"
exit 0
