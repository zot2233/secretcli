#!/bin/sh
# aisandbox 密钥注入器（2026-12-13 P1-6 逐条容错版）
# 只调 secretcli pairs（本脚本自设 AISANDBOX_ALLOW_PAIRS=1 门禁）。登录时把全部密钥注入 launchd 环境：
#   - 逐条容错：pairs rc=11 表示「部分条目被跳过（读取失败/空值/非 UTF-8/含 NUL）」——已读到的条目照常注入，
#     跳过的键名汇总到 stderr 并回 11，绝不把跳过当成功；
#   - 存储层 b64 与多行值（CR 2026-12-23）：secret_store.sh 把原始含 LF/CR 或原文以 b64: 开头的值
#     编码为 b64:<base64(raw)> 入库；pairs 原样透出该行（仅直接存储值含 LF/CR 时追加 b64: 包装）。
#     本脚本严格校验 canonical base64 并只解一层，非法/含 NUL 载荷 fail-closed；其余值仍是 KEY<TAB>VALUE；
#   - pairs 硬故障（钥匙串列举/锁故障等）整轮中止，不覆盖已有环境；
#   - 一条都没注入成功时中止且不清洗已有环境（防止「登录后一把密钥都不在」）；
#   - 单条 setenv 失败计数并回 11；注入清单 .injected_keys（600，只存键名）供删除时限定范围；
#   - 本次 setenv 失败的键不再被「失效清理」误清出环境（P3-5）；值按首个 TAB 切分，首尾 TAB 不再被吃；
#   - --dry-run：只读校验、不写环境不写清单，用于自测。
# 退出码：0 全部注入；11 部分跳过或部分失败（stderr 有明细）；其他＝pairs 硬故障原样透出。
# 纪律：不打印任何密钥值；不动钥匙串 ACL；不代点「始终允许」。
set -u
umask 077
STORE="$HOME/.local/bin/secretcli"
REG_DIR="$HOME/.config/aisandbox"
SVC_STATE="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"
# S-3：与 secret_store.sh 同一分区规则（登录注入器固定用默认服务、空 keychain）
_sha12() { printf '%s' "$1" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1,1,12)}'; }
STATE="$REG_DIR/.injected_keys.$(_sha12 "$SVC_STATE:")"
LEGACY_STATE="$REG_DIR/.injected_keys"
LOCKDIR="$REG_DIR/.injected_keys.lock.d"
TAB=$(printf '\t')
SOH=$(printf '\001')   # 哨兵字节：接在还原结果尾部，护住 $() 会吞掉的结尾换行
LC="${AISANDBOX_LAUNCHCTL:-/bin/launchctl}"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

[ -x "$STORE" ] || { echo "缺少 secretcli：$STORE" >&2; exit 1; }
AISANDBOX_ALLOW_PAIRS=1
export AISANDBOX_ALLOW_PAIRS

# pairs 的 stderr 只含键名与 OSStatus（SKIPREAD/SKIPEMPTY/SKIPUTF8/SKIPNUL/SKIPNL/SKIPINVALID 行），不含值
# （SKIPNUL＝2026-12-20 在役协议的含 NUL 类别；SKIPNL 为旧版多行拒发类别，保留识别以兼容旧二进制）
SKIPLOG="${TMPDIR:-/tmp}/aisandbox-pairs.$$"
( umask 077; : > "$SKIPLOG" ) || { echo "无法创建临时文件：$SKIPLOG" >&2; exit 1; }
B64TMP=$(mktemp "${TMPDIR:-/tmp}/aisandbox-b64.XXXXXX") || { echo "无法创建 b64 临时文件" >&2; exit 1; }
/bin/chmod 600 "$B64TMP" 2>/dev/null || true

/bin/mkdir -p "$REG_DIR" 2>/dev/null || true
TMP="$STATE.$$"
FAILFILE="$STATE.fail.$$"
# X-02（2026-12-13 推送前审查）：本次被 pairs 跳过的键单独记账，失效清理必须豁免它们——
# 读不到只是本轮读不到，环境里上一次注入的旧值仍然有效，不得 unsetenv。
SKIPFILE="$STATE.skip.$$"
LOCKED=0
cleanup_files() {
  /bin/rm -f "$TMP" "$FAILFILE" "$SKIPFILE" "$SKIPLOG" "$B64TMP" \
             "${STATE}.prev.$$" "${STATE}.prev.$$.u" 2>/dev/null || true
  if [ "${LOCKED:-0}" -eq 1 ]; then /bin/rmdir "$LOCKDIR" 2>/dev/null || true; fi
}
trap cleanup_files EXIT INT TERM HUP
: > "$TMP"
: > "$FAILFILE"
: > "$SKIPFILE"

# 与 secret_store.sh 的 reg_add/reg_del 共用一把 mkdir 锁（macOS 无 flock(1)）
lock_state() {
  _n=0
  while ! /bin/mkdir "$LOCKDIR" 2>/dev/null; do
    _n=$((_n + 1))
    if [ "$_n" -ge 200 ]; then
      if [ -z "$(/usr/bin/find "$LOCKDIR" -mmin -2 2>/dev/null)" ]; then
        /bin/rmdir "$LOCKDIR" 2>/dev/null || true
        _n=0
        continue
      fi
      return 1
    fi
    /bin/sleep 0.05 2>/dev/null || /bin/sleep 1
  done
  return 0
}

OUT=$("$STORE" pairs 2>"$SKIPLOG")
PRC=$?
if [ "$PRC" -ne 0 ] && [ "$PRC" -ne 11 ]; then
  echo "密钥读取失败（pairs rc=${PRC}），本次注入中止（不覆盖已有环境）" >&2
  /bin/cat "$SKIPLOG" >&2 2>/dev/null || true
  exit "$PRC"
fi

SKIPN=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"||$1=="SKIPEMPTY"||$1=="SKIPUTF8"||$1=="SKIPNUL"||$1=="SKIPNL"||$1=="SKIPINVALID"{n++} END{print n+0}' "$SKIPLOG" 2>/dev/null || echo 0)
SKIPR=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"{n++} END{print n+0}' "$SKIPLOG" 2>/dev/null || echo 0)
SKIPPED=$(/usr/bin/awk -F"$TAB" '$1=="SKIPREAD"||$1=="SKIPEMPTY"||$1=="SKIPUTF8"||$1=="SKIPNUL"||$1=="SKIPNL"||$1=="SKIPINVALID"{printf "%s ", $2}' "$SKIPLOG" 2>/dev/null || true)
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
  # 2026-12-20 多行值 / 存储层 b64：pairs 输出的 b64:<base64> 是唯一编码层，这里严格解恰好一层还原原字节。
  # 还原结果尾部接哨兵，护住 $() 会吞掉的结尾换行（PEM 等多行凭据的结尾换行属于内容）；解码失败按 setenv 失败记账。
  case "$val" in
    b64:*)
      payload=${val#b64:}
      bad=0
      case "$payload" in
        ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=]*) bad=1 ;;
      esac
      if [ "$bad" -eq 0 ] && ! printf '%s' "$payload" | /usr/bin/base64 -D > "$B64TMP" 2>/dev/null; then
        bad=1
      fi
      if [ "$bad" -eq 0 ]; then
        rt=$(/usr/bin/base64 < "$B64TMP" 2>/dev/null | /usr/bin/tr -d '\012')
        [ "$rt" = "$payload" ] || bad=1
      fi
      if [ "$bad" -eq 0 ] && /usr/bin/od -An -tx1 -v "$B64TMP" 2>/dev/null | /usr/bin/grep -qw '00'; then
        bad=1
      fi
      if [ "$bad" -ne 0 ]; then
        echo "b64 还原失败：$key" >&2
        printf '%s\n' "$key" >> "$FAILFILE"
        continue
      fi
      dec=$( { /bin/cat "$B64TMP"; _crc=$?; printf '%s' "$SOH"; exit "$_crc"; } )
      DRC=$?
      if [ "$DRC" -ne 0 ]; then
        echo "b64 还原失败：$key" >&2
        printf '%s\n' "$key" >> "$FAILFILE"
        continue
      fi
      dec=${dec%"$SOH"}
      if [ -z "$dec" ]; then
        echo "b64 还原后为空值，未注入：$key" >&2
        printf '%s\n' "$key" >> "$FAILFILE"
        continue
      fi
      val=$dec
  esac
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

# S-4：落盘与 wrapper 的 reg_add/reg_del 共用同一把锁；持锁内「读旧表 → 合并 → 清理 →
# 写新表」，不再用 mv 整表覆盖并发追加的登记行（登记丢失会让 ghost 环境变量永不清除）。
if ! lock_state; then
  echo "无法取得注入清单锁（${LOCKDIR}），本次不覆盖清单（环境已设置，下次登录重试）" >&2
  exit 11
fi
LOCKED=1

PREV="${STATE}.prev.$$"
: > "$PREV"
# 旧版全局单列清单只属于默认服务：并入后由本脚本一次性迁移，删旧件防双写来源
if [ -f "$LEGACY_STATE" ]; then /bin/cat "$LEGACY_STATE" >> "$PREV" 2>/dev/null || true; fi
if [ -f "$STATE" ]; then /bin/cat "$STATE" >> "$PREV" 2>/dev/null || true; fi
if [ -s "$PREV" ]; then
  /usr/bin/awk '!seen[$0]++' "$PREV" > "$PREV.u" && /bin/mv -f "$PREV.u" "$PREV"
fi

# 清理上次有、这次没有的环境残留；本轮 setenv 失败的键保留，留待下次或手动清理
if [ -s "$PREV" ]; then
  while IFS= read -r old; do
    [ -n "$old" ] || continue
    if /usr/bin/grep -qxF "$old" "$TMP" 2>/dev/null; then continue; fi
    if /usr/bin/grep -qxF "$old" "$FAILFILE" 2>/dev/null; then
      # CR 2026-12-23：旧键本轮 setenv 失败仍必须留在新清单里，供下次重试/清理兜底。
      printf '%s\n' "$old" >> "$TMP"
      continue
    fi
    # X-02：本轮读不到的键保留旧环境，并继续留在清单里（下次仍可被判为「已注入」）
    if /usr/bin/grep -qxF "$old" "$SKIPFILE" 2>/dev/null; then
      printf '%s\n' "$old" >> "$TMP"
      continue
    fi
    # 本轮 pairs 明确跳过的键（空值/非 UTF-8/多行/非法）：维持 fail-closed，清出环境
    if /usr/bin/awk -F"$TAB" -v k="$old" '$2==k{f=1} END{exit f?0:1}' "$SKIPLOG" 2>/dev/null; then
      "$LC" unsetenv "$old" 2>/dev/null || true
      echo "已清除失效环境变量：$old" >&2
      continue
    fi
    # 并发窗口：pairs 快照之后 wrapper 新写入的键不在本轮注入结果里，但库里有——
    # 向 store 复核，仍在库就保留登记（wrapper 已 setenv），确实不在才按失效清理。
    if "$STORE" --quiet exists "$old" >/dev/null 2>&1; then
      printf '%s\n' "$old" >> "$TMP"
      continue
    fi
    "$LC" unsetenv "$old" 2>/dev/null || true
    echo "已清除失效环境变量：$old" >&2
  done < "$PREV"
fi

if [ -s "$TMP" ]; then
  /usr/bin/awk '!seen[$0]++' "$TMP" > "$TMP.u" && /bin/mv -f "$TMP.u" "$TMP"
fi
/bin/mv -f "$TMP" "$STATE"
/bin/chmod 600 "$STATE" 2>/dev/null || true
# 一次性迁移：旧单列登记已并入分区 STATE，删旧文件避免两个写者互踩
if [ -f "$LEGACY_STATE" ]; then /bin/rm -f "$LEGACY_STATE" 2>/dev/null || true; fi
/bin/rm -f "$PREV" "$PREV.u" 2>/dev/null || true
/bin/rmdir "$LOCKDIR" 2>/dev/null || true
LOCKED=0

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
