#!/bin/sh
# export_secrets.sh — 把钥匙串 aisandbox-secrets 全部条目导出为 age 公钥加密存档
#
# 安全约定：
#   - 明文只存在于 600 临时件，写完立即由 trap 删除；
#   - 加密用公钥（age -r），无人值守也能跑；解密需私钥 ~/.config/aisandbox/age.key（600，勿入 iCloud）；
#   - 输出 600，文件名带日期；同日重复导出自动加时分后缀，不覆盖旧档；自动保留最近 30 份（删除清单写 stderr）。
#
# 2026-12-13 全审修复：list 独立取 rc（列举故障不再报成"没有条目"）；
#   OUTDIR 缺失自动创建；age 先写临时名、成功后才改名（不留半截档）；
#   非法历史键名跳过（不再让整批备份中止）；逐键错误带后端诊断；
#   启动清理 1 小时前的明文临时件残留（SIGKILL 遗留）。
#
# 还原（一行）：
#   age -d -i ~/.config/aisandbox/age.key -o ~/restore.env "~/.config/aisandbox/exports/backup-YYYYMMDD.env.age" && chmod 600 ~/restore.env
#
# 私钥丢失即无法恢复：请把 ~/.config/aisandbox/age.key 单独备份到离线介质。
#
# 2026-12-16（R-5 / R-9a）：
#   新增收件人指纹固定（$HOME/.config/aisandbox/age.pub.fingerprint，600）：首次写入，
#   之后公钥一变即 exit 9 且不产生新归档（无人值守 fail-closed），人工轮换用 AISANDBOX_AGE_ROTATE=1。
#
# 2026-12-16（v3fix / R-9a / R-1）：
#   STORE 解析改为「同目录 wrapper（secretcli）→ 同目录裸 secretctl → $HOME/.local/bin/secretcli 回落」，
#   且**每次调用都显式带 --service**：裸 secretctl 的默认服务是 legacy `aisandbox-secrets`，
#   不显式指定就会在标准三件套布局下导出旧库（空库 rc=1 / 删前备份 rc=8）。
#   服务来源：AISANDBOX_EXPORT_SERVICE（delete 备份透传）→ AISANDBOX_KCH_SERVICE → aisandbox-secrets.v2。
#   钥匙串来源：AISANDBOX_EXPORT_KEYCHAIN（delete 备份透传，可为空）。
#
# 用法：secretcli [--service S] [--keychain P] export（脚本本身不接受参数）
set -eu
umask 077
# get 协议在值后恰好追加 1 个 LF；哨兵防止命令替换吞掉值自己的尾换行（CR 2026-12-23）
NL='
'
SOH=$(printf '\001')
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SVC="${AISANDBOX_EXPORT_SERVICE:-${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}}"
KC="${AISANDBOX_EXPORT_KEYCHAIN:-}"
# R-9a：三件套装在同一处时用本目录的 wrapper（其默认服务即 .v2），不再落到裸后端。
if [ -x "$HERE/secretcli" ]; then STORE="$HERE/secretcli"
elif [ -x "$HOME/.local/bin/secretcli" ]; then STORE="$HOME/.local/bin/secretcli"
elif [ -x "$HERE/secretctl" ]; then STORE="$HERE/secretctl"
else STORE="$HOME/.local/bin/secretcli"; fi
# 统一出口：无论选中 wrapper 还是裸后端，都显式指定服务，避免读错库。
store() {
  if [ -n "$KC" ]; then "$STORE" --service "$SVC" --keychain "$KC" "$@"
  else "$STORE" --service "$SVC" "$@"; fi
}
OUTDIR="${AISANDBOX_EXPORT_DIR:-$HOME/.config/aisandbox/exports}"
AGEKEY="$HOME/.config/aisandbox/age.key"
AGEPUB="$HOME/.config/aisandbox/age.pub"
FPFILE="${AISANDBOX_AGE_FINGERPRINT:-$HOME/.config/aisandbox/age.pub.fingerprint}"
KEEP=30

[ -x "$STORE" ] || { echo "缺少 secretcli（同目录 secretctl/secretcli 与 $HOME/.local/bin/secretcli 均不可用）" >&2; exit 9; }
AGE=$(command -v age 2>/dev/null || true)
[ -n "$AGE" ] || AGE=/opt/homebrew/bin/age
[ -x "$AGE" ] || { echo "缺少 age。安装：brew install age" >&2; exit 9; }
# P3-3：加密只需要公钥。私钥搬去离线介质后，只要有 age.pub 就应能继续导出。
PUB=""
if [ -f "$AGEPUB" ]; then
  PUB=$(head -n 1 "$AGEPUB" | tr -d '[:space:]')
elif [ -f "$AGEKEY" ]; then
  PUB=$(grep -m1 '^# public key:' "$AGEKEY" | awk '{print $NF}')
fi
[ -n "$PUB" ] || { echo "缺少公钥：请把 age 公钥写入 ${AGEPUB}（或保留 ${AGEKEY}）" >&2; exit 9; }

# 收件人指纹（R-5 / D4）：sha256(规范化公钥文本)，与换行/行尾空白无关。
pub_fingerprint() {
  if command -v shasum >/dev/null 2>&1; then printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | awk '{print $1}'
  else printf '%s' "$1" | openssl dgst -sha256 | awk '{print $NF}'
  fi
}
FP=$(pub_fingerprint "$PUB")
FPOLD=""
if [ -f "$FPFILE" ]; then FPOLD=$(head -n 1 "$FPFILE" | tr -d '[:space:]'); fi
FPDIR=${FPFILE%/*}
if [ "$FPDIR" = "$FPFILE" ]; then FPDIR=.; fi
ROTATE="${AISANDBOX_AGE_ROTATE:-0}"
if [ "$ROTATE" = "1" ]; then
  mkdir -p "$FPDIR"
  printf '%s\n' "$FP" > "$FPFILE"
  chmod 600 "$FPFILE" 2>/dev/null || true
  echo "已轮换收件人指纹（旧：${FPOLD:-无}／新：${FP}）" >&2
elif [ -z "$FPOLD" ]; then
  mkdir -p "$FPDIR"
  printf '%s\n' "$FP" > "$FPFILE"
  chmod 600 "$FPFILE" 2>/dev/null || true
  echo "已固定收件人公钥指纹：${FP}（${FPFILE}，600）" >&2
elif [ "$FPOLD" != "$FP" ]; then
  echo "收件人公钥已变更：旧指纹 ${FPOLD}，新指纹 ${FP}——已中止导出，未产生新归档" >&2
  echo "若确认是人工轮换，请显式重跑：AISANDBOX_AGE_ROTATE=1 secretcli export" >&2
  exit 9
fi

# 清理超时残留（SIGKILL 遗留的明文临时件；只按本工具前缀，只清 60 分钟前的）
find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'aisandbox-plain.*' -type f -mmin +60 -exec rm -f {} \; 2>/dev/null || true

trap '[ -n "${PLAIN:-}" ] && rm -f "$PLAIN"; [ -n "${GERR:-}" ] && rm -f "$GERR"; [ -n "${OUTTMP:-}" ] && rm -f "$OUTTMP"' EXIT INT TERM HUP
PLAIN=$(mktemp "${TMPDIR:-/tmp}/aisandbox-plain.XXXXXX")
GERR=$(mktemp "${TMPDIR:-/tmp}/aisandbox-gerr.XXXXXX")
chmod 600 "$PLAIN" "$GERR"

: > "$PLAIN"
COUNT=0
FAIL=0

# 先独立列举并判 rc：列举故障不得伪装成"没有条目"
set +e
KEYS=$(store list)
LRC=$?
set -e
[ "$LRC" -eq 0 ] || { echo "列举失败（rc=${LRC}），未导出" >&2; exit 6; }

# 值一律单引号包裹（内部 ' 转义为 '\''），source/还原时空格与 $ 等元字符不被解析。
# set -f 禁 glob + while read 保键名完整；非法历史键名跳过（按名读不出来，不拖垮整批）。
set -f
while IFS= read -r k; do
  [ -n "$k" ] || continue
  case "$k" in
    *[!A-Za-z0-9_]*) echo "跳过非法键名（无法按名读取）：$k" >&2; continue ;;
  esac
  if v=$(store get "$k" 2>"$GERR"; _grc=$?; printf '%s' "$SOH"; exit "$_grc"); then
    v=${v%"$SOH"}
    v=${v%"$NL"}
    # sed 会给无尾 LF 的输入补一个 LF；先判定原值是否自带尾 LF，只在没有时去掉补的那个
    case "$v" in *"$NL") _v_endnl=1 ;; *) _v_endnl=0 ;; esac
    esc=$(printf '%s' "$v" | sed "s/'/'\\\\''/g"; _src=$?; printf '%s' "$SOH"; exit "$_src")
    esc=${esc%"$SOH"}
    [ "$_v_endnl" -eq 1 ] || esc=${esc%"$NL"}
    printf '%s=%s\n' "$k" "'$esc'" >> "$PLAIN"
    COUNT=$((COUNT+1))
  else
    FAIL=$((FAIL+1))
    echo "取值失败（未入备份）：${k}（$(head -n 1 "$GERR" 2>/dev/null)）" >&2
  fi
done <<EOF
$KEYS
EOF
set +f
# 先判失败数再判空表：全败时不得误报「没有条目」（排障口径 R1 复审 N 项）
[ "$FAIL" -eq 0 ] || { echo "有 $FAIL 把密钥取值失败，备份不完整，中止导出" >&2; exit 8; }
[ "$COUNT" -gt 0 ] || { echo "secretcli 里没有条目，未导出" >&2; exit 1; }

mkdir -p "$OUTDIR"
STAMP=$(date +%Y%m%d)
OUT="$OUTDIR/backup-$STAMP.env.age"
[ -e "$OUT" ] && OUT="$OUTDIR/backup-$STAMP-$(date +%H%M%S).env.age"
n=2
while [ -e "$OUT" ]; do OUT="$OUTDIR/backup-$STAMP-$(date +%H%M%S)-$n.env.age"; n=$((n+1)); done

# 先写临时名，成功后再改名：中途失败不留半截 .env.age
OUTTMP="$OUT.part.$$"
if ! "$AGE" -r "$PUB" -o "$OUTTMP" "$PLAIN"; then
  rm -f "$OUTTMP"
  echo "加密失败（未产生半截档）" >&2
  exit 1
fi
chmod 600 "$OUTTMP" 2>/dev/null || true
mv -f "$OUTTMP" "$OUT"
chmod 600 "$OUT" 2>/dev/null || true   # iCloud 路径上 launchd 可能无 chmod 权限，umask 077 已保证 600

# 只保留最近 KEEP 份（删除清单写 stderr，便于追溯）
TOTAL=$(ls -1 "$OUTDIR"/backup-*.env.age 2>/dev/null | wc -l | tr -d ' ')
if [ "$TOTAL" -gt "$KEEP" ]; then
  ls -1t "$OUTDIR"/backup-*.env.age 2>/dev/null | tail -n +$((KEEP+1)) | while IFS= read -r old; do
    rm -f "$old" && echo "轮转删除：$old" >&2
  done
fi

SIZE=$(stat -f%z "$OUT")
HAS_MASTER="否"
grep -q '^KDBX_MASTER=' "$PLAIN" 2>/dev/null && HAS_MASTER="是"
printf '已导出 %s 条到：%s（%s 字节，600；含 KDBX_MASTER：%s）\n' "$COUNT" "$OUT" "$SIZE" "$HAS_MASTER"
echo "还原：age -d -i $AGEKEY -o ~/restore.env \"$OUT\" && chmod 600 ~/restore.env"
