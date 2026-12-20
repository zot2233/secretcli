#!/bin/sh
# 登记表分区／并发锁／删除对称／service 透传／多布局回落 回归（第 2 轮 P1：RW-07／08／11／12／14）
# 纪律：假后端＋假 launchctl＋临时 HOME；不碰真实钥匙串、不启真实 launchd、不读取任何真实密钥。
# 全部键名与值均为合成样例（K1／v1 之类）。用法：sh test_registry_partition.sh → 全过 exit 0
set -u
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WRAPPER="$HERE/secret_store.sh"
INJECT="$HERE/../env-inject/inject_env.sh"
BASE=$(mktemp -d "${TMPDIR:-/tmp}/reg-partition.XXXXXX") || { echo "mktemp 失败" >&2; exit 1; }
trap '/bin/rm -rf "$BASE"' EXIT INT TERM HUP
FAIL=0
PASS=0
check() {
  if [ "$2" = "0" ]; then PASS=$((PASS + 1)); echo "PASS $1";
  else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi
}
is() { [ "$1" = "$2" ] && echo 0 || echo 1; }
has() { /usr/bin/grep -q "$1" "$2" 2>/dev/null && echo 0 || echo 1; }
hasnt() { /usr/bin/grep -q "$1" "$2" 2>/dev/null && echo 1 || echo 0; }
cnt() { /usr/bin/grep -c "$1" "$2" 2>/dev/null | /usr/bin/tr -d " "; }

FAKE_CTL='#!/bin/sh
# 假后端：按 service 分目录存假值；不触碰真实钥匙串
set -u
DB="${FAKE_DB:?}"; LOG="${FAKE_LOG:-/dev/null}"
SVC=""
while [ $# -gt 0 ]; do
  case "$1" in
    --service) SVC="$2"; shift 2 ;;
    --keychain) shift 2 ;;
    --quiet|-q) shift ;;
    *) break ;;
  esac
done
CMD="${1:-list}"; [ $# -gt 0 ] && shift
printf "svc=%s cmd=%s args=%s\n" "${SVC:--}" "$CMD" "$*" >> "$LOG"
DIR="$DB/${SVC:-default}"; mkdir -p "$DIR"
case "$CMD" in
  version|--version) echo "fake 0.0" ;;
  list) [ -n "${FAKE_LIST_RC:-}" ] && exit "$FAKE_LIST_RC"; ls -1 "$DIR" 2>/dev/null ;;
  exists) [ -f "$DIR/$1" ] && exit 0 || exit 1 ;;
  get) [ -f "$DIR/$1" ] || exit 1; cat "$DIR/$1"; printf "\n" ;;
  set) K="$1"; shift
       if [ "${1:-}" = "--stdin-file" ]; then cp "$2" "$DIR/$K"; else cat > "$DIR/$K"; fi ;;
  delete) [ -n "${FAKE_DELETE_RC:-}" ] && exit "$FAKE_DELETE_RC"
          [ -f "$DIR/$1" ] || exit 7; rm -f "$DIR/$1" ;;
  pairs) [ -n "${FAKE_PAIRS_SLEEP:-}" ] && sleep "$FAKE_PAIRS_SLEEP"
         for f in "$DIR"/*; do [ -f "$f" ] || continue; printf "%s\t%s\n" "$(basename "$f")" "$(cat "$f")"; done ;;
  *) exit 2 ;;
esac
exit 0
'
FAKE_LC='#!/bin/sh
LOG="${LC_LOG:?}"
case "$1" in
  setenv) printf "setenv %s\n" "$2" >> "$LOG" ;;
  unsetenv) printf "unsetenv %s\n" "$2" >> "$LOG" ;;
  *) printf "%s\n" "$*" >> "$LOG" ;;
esac
exit 0
'

setup() {
  H="$BASE/$1"
  mkdir -p "$H/.local/bin" "$H/.config/aisandbox" "$H/tmp" "$H/fbin" "$H/db"
  /bin/cp "$WRAPPER" "$H/.local/bin/secretcli"
  printf '%s' "$FAKE_CTL" > "$H/.local/bin/secretctl"
  printf '%s' "$FAKE_LC" > "$H/launchctl"
  chmod +x "$H/.local/bin/secretcli" "$H/.local/bin/secretctl" "$H/launchctl"
  : > "$H/lc.log"; : > "$H/store.log"
}
runcli() {
  HOME="$H" FAKE_DB="$H/db" FAKE_LOG="$H/store.log" LC_LOG="$H/lc.log" \
    AISANDBOX_LAUNCHCTL="$H/launchctl" AISANDBOX_EXPORT_DIR="$H/exports" PATH="$H/fbin:$PATH" \
    "$H/.local/bin/secretcli" "$@"
}
# 卡 6A：带一条额外环境变量调用（形如 VAR=value），用于证明已删除的变量不再影响行为
runcli_var() {
  _kv="$1"; shift
  env "$_kv" HOME="$H" FAKE_DB="$H/db" FAKE_LOG="$H/store.log" LC_LOG="$H/lc.log" \
    AISANDBOX_LAUNCHCTL="$H/launchctl" AISANDBOX_EXPORT_DIR="$H/exports" PATH="$H/fbin:$PATH" \
    "$H/.local/bin/secretcli" "$@"
}
runinject() {
  HOME="$H" FAKE_DB="$H/db" FAKE_LOG="$H/store.log" AISANDBOX_LAUNCHCTL="$H/launchctl" \
    LC_LOG="$H/lc.log" TMPDIR="$H/tmp" PATH="$H/fbin:$PATH" /bin/sh "$INJECT" "$@"
}
REG_REL=".config/aisandbox/.injected_keys"
MEM_REG_REL=".config/aisandbox/.injected_keys.aisandbox-memory"

# 1) 默认服务：写库＋setenv＋进默认分区；其他分区不得出现
setup default
printf 'v1' > "$H/v1"
runcli set K1 --stdin-file "$H/v1"; RC=$?
check "1 默认 set rc=0" "$(is "$RC" 0)"
check "1 默认 setenv K1" "$(has '^setenv K1$' "$H/lc.log")"
check "1 默认 进默认分区" "$(has '^K1$' "$H/$REG_REL")"
if [ -f "$H/$MEM_REG_REL" ]; then check "1 默认 无他服务分区" 1; else check "1 默认 无他服务分区" 0; fi

# 2) 记忆服务：只写库回读，不 setenv、不登记（RW-07 的 S-1 回归）
printf 'mem' > "$H/vm"
runcli --service aisandbox-memory set MEMK --stdin-file "$H/vm"; RC=$?
check "2 记忆 set rc=0" "$(is "$RC" 0)"
check "2 记忆 未 setenv" "$(is "$(cnt '^setenv ' "$H/lc.log")" 1)"
check "2 记忆 不进默认分区" "$(hasnt 'MEMK' "$H/$REG_REL")"
if [ -f "$H/$MEM_REG_REL" ]; then check "2 记忆 不建分区文件" 1; else check "2 记忆 不建分区文件" 0; fi
check "2 记忆 库里有条目" "$(is "$(/usr/bin/wc -c < "$H/db/aisandbox-memory/MEMK" 2>/dev/null | /usr/bin/tr -d ' ')" 3)"
runcli --service aisandbox-memory delete MEMK > "$H/out" 2> "$H/err"; RC=$?
check "2 记忆 delete rc=0" "$(is "$RC" 0)"
check "2 记忆 delete 未 unsetenv" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"

# 3) delete rc=0 分支：未登记的同名条目不得 unsetenv（RW-07 的 S-2 回归）
: > "$H/lc.log"
printf 'x' > "$H/db/aisandbox-secrets.v2/FOREIGN"
runcli delete FOREIGN > "$H/out" 2> "$H/err"; RC=$?
check "3 未登记删除 rc=0" "$(is "$RC" 0)"
check "3 未登记删除 未 unsetenv" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"
check "3 未登记删除 提示不改环境" "$(has '不在本工具注入清单内' "$H/err")"

# 4) delete rc=0 分支：已登记条目才 unsetenv 并移出清单
printf 'v2' > "$H/v2"
runcli set K2 --stdin-file "$H/v2"
: > "$H/lc.log"
runcli delete K2; RC=$?
check "4 已登记删除 rc=0" "$(is "$RC" 0)"
check "4 已登记删除 unsetenv K2" "$(has '^unsetenv K2$' "$H/lc.log")"
check "4 已登记删除 移出清单" "$(hasnt '^K2$' "$H/$REG_REL")"

# 5) delete rc=7 分支：未登记不得 unsetenv，rc 仍为 7
: > "$H/lc.log"
runcli delete NOSUCH; RC=$?
check "5 不存在删除 rc=7" "$(is "$RC" 7)"
check "5 不存在删除 未 unsetenv" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"

# 6) RW-08 并发：注入器持锁读-改-写，窗口内 wrapper set 的键不得丢、不得被撤
setup race
mkdir -p "$H/db/aisandbox-secrets.v2"
printf 'v1' > "$H/db/aisandbox-secrets.v2/K1"
printf 'v2' > "$H/db/aisandbox-secrets.v2/K2"
printf 'OLDKEY\n' > "$H/$REG_REL"
( export FAKE_PAIRS_SLEEP=2; runinject >"$H/out" 2>"$H/err" ) &
IPID=$!
sleep 1
printf 'v9' > "$H/v9"
runcli set K9 --stdin-file "$H/v9"; SRC=$?
wait "$IPID"; IRC=$?
check "6 并发 set rc=0" "$(is "$SRC" 0)"
check "6 并发 注入器 rc=0" "$(is "$IRC" 0)"
check "6 并发 保留 K9" "$(has '^K9$' "$H/$REG_REL")"
check "6 并发 未撤 K9" "$(is "$(cnt '^unsetenv K9$' "$H/lc.log")" 0)"
check "6 并发 清 OLDKEY" "$(has '^unsetenv OLDKEY$' "$H/lc.log")"
check "6 并发 OLDKEY 移出" "$(hasnt '^OLDKEY$' "$H/$REG_REL")"
check "6 并发 清单含 K1" "$(has '^K1$' "$H/$REG_REL")"

# 7) RW-08 可移植锁路径（macOS 无 flock(1) 时的同一把锁实现）
setup portable
printf 'v3' > "$H/v3"
( export AISANDBOX_LOCK_MODE=portable; runcli set K3 --stdin-file "$H/v3" ); RC=$?
check "7 portable set rc=0" "$(is "$RC" 0)"
check "7 portable 进分区" "$(has '^K3$' "$H/$REG_REL")"
if [ -d "$H/$REG_REL.lock.d" ]; then check "7 portable 锁已释放" 1; else check "7 portable 锁已释放" 0; fi
( export AISANDBOX_LOCK_MODE=portable; runinject > "$H/out" 2> "$H/err" ); IRC=$?
check "7 portable 注入器 rc=0" "$(is "$IRC" 0)"
check "7 portable 注入器 保留 K3" "$(has '^K3$' "$H/$REG_REL")"

# 8) RW-11 export 继承 --service：备份库＝被操作库
setup export
/bin/cp "$HERE/export_secrets.sh" "$H/.local/bin/export_secrets.sh"
chmod +x "$H/.local/bin/export_secrets.sh"
printf '%s' '#!/bin/sh
out=""; in=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; -r) shift 2;; *) in="$1"; shift;; esac; done
cp "$in" "$out"
' > "$H/fbin/age"
printf '%s' '#!/bin/sh
if [ "$1" = "-f%z" ]; then /usr/bin/wc -c < "$2" | /usr/bin/tr -d " "; else exec /usr/bin/stat "$@"; fi
' > "$H/fbin/stat"
chmod +x "$H/fbin/age" "$H/fbin/stat"
printf 'age1synth\n# public key: age1synthpub\n' > "$H/.config/aisandbox/age.pub"
mkdir -p "$H/db/aisandbox-secrets.v2" "$H/db/OTHER"
printf 'v2val' > "$H/db/aisandbox-secrets.v2/V2KEY"
printf 'other' > "$H/db/OTHER/OTHERKEY"
: > "$H/store.log"
runcli export > "$H/out" 2>"$H/err"; RC=$?
check "8 默认 export rc=0" "$(is "$RC" 0)"
check "8 默认 export 用 .v2" "$(has 'svc=aisandbox-secrets.v2 cmd=list' "$H/store.log")"
: > "$H/store.log"
runcli --service OTHER export > "$H/out2" 2>"$H/err2"; RC=$?
check "8 --service export rc=0" "$(is "$RC" 0)"
check "8 --service export 透传后端" "$(has 'svc=OTHER cmd=list' "$H/store.log")"
check "8 --service export 标来源服务" "$(has '来源服务：OTHER' "$H/out2")"

# 9) RW-12 L2：export_secrets.sh 不在同目录时回落 ~/.config/aisandbox；都没有则 rc=9（不再是 2）
setup l2
/bin/cp "$HERE/export_secrets.sh" "$H/.config/aisandbox/export_secrets.sh"
chmod +x "$H/.config/aisandbox/export_secrets.sh"
printf 'age1synth\n' > "$H/.config/aisandbox/age.pub"
printf '%s' '#!/bin/sh
out=""; in=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; -r) shift 2;; *) in="$1"; shift;; esac; done
cp "$in" "$out"
' > "$H/fbin/age"
printf '%s' '#!/bin/sh
if [ "$1" = "-f%z" ]; then /usr/bin/wc -c < "$2" | /usr/bin/tr -d " "; else exec /usr/bin/stat "$@"; fi
' > "$H/fbin/stat"
chmod +x "$H/fbin/age" "$H/fbin/stat"
mkdir -p "$H/db/aisandbox-secrets.v2"
printf 'v' > "$H/db/aisandbox-secrets.v2/K1"
runcli export > "$H/out" 2>"$H/err"; RC=$?
check "9 L2 回落 export rc=0" "$(is "$RC" 0)"
/bin/rm -f "$H/.config/aisandbox/export_secrets.sh"
runcli export > "$H/out" 2>"$H/err"; RC=$?
check "9 全缺 export rc=9" "$(is "$RC" 9)"
check "9 全缺 明确报缺件" "$(has '找不到 export_secrets.sh' "$H/err")"

# 10) RW-12 L3：注入器不依赖 ~/.local/bin（wrapper 装在 ~/.config/aisandbox 也能跑）
setup l3
/bin/mv "$H/.local/bin/secretcli" "$H/.config/aisandbox/secretcli"
/bin/cp "$H/.local/bin/secretctl" "$H/.config/aisandbox/secretctl"
mkdir -p "$H/db/aisandbox-secrets.v2"
printf 'v1' > "$H/db/aisandbox-secrets.v2/K1"
runinject > "$H/out" 2>"$H/err"; RC=$?
check "10 L3 注入器 rc=0" "$(is "$RC" 0)"
check "10 L3 setenv K1" "$(has '^setenv K1$' "$H/lc.log")"

# 11) RW-11 静态：后端默认服务与 wrapper 口径一致（Swift 无法在 Linux 编译，仅静态读数）
check "11 后端默认 .v2" "$(has 'var service = "aisandbox-secrets.v2"' "$HERE/secretctl.swift")"

# 12) RW-14：env-inject plist 模板入库且指向 inject_env.sh
TPL="$HERE/../vault-sync/com.aisandbox.env-inject.plist.template"
if [ -f "$TPL" ]; then check "12 模板存在" 0; else check "12 模板存在" 1; fi
check "12 模板 Label" "$(has 'com.aisandbox.env-inject' "$TPL")"
check "12 模板 指向 inject_env.sh" "$(has 'inject_env.sh' "$TPL")"
check "12 模板 占位符" "$(has '__HOME__' "$TPL")"
check "12 模板 完整 plist" "$(has '</plist>' "$TPL")"

# 13) RW-12 静态：add_secret.sh 含 ~/.config/aisandbox 候选
check "13 add_secret 多候选" "$(has '.config/aisandbox/secretcli' "$HERE/add_secret.sh")"

# 14) 卡 6A：注入服务写死，设置/改动 AISANDBOX_ENV_SERVICE 不再影响注入行为；
#     legacy aisandbox-secrets 仅显式 --service 可达，只写库、不注入、不登记。
setup envsvc
printf 'v1' > "$H/v1"
runcli_var AISANDBOX_ENV_SERVICE=aisandbox-memory set K1 --stdin-file "$H/v1"; RC=$?
check "14 变量乱设 default set rc=0" "$(is "$RC" 0)"
check "14 变量乱设 仍 setenv" "$(has '^setenv K1$' "$H/lc.log")"
check "14 变量乱设 仍进默认分区" "$(has '^K1$' "$H/$REG_REL")"
if [ -f "$H/$MEM_REG_REL" ]; then check "14 变量乱设 不建他分区" 1; else check "14 变量乱设 不建他分区" 0; fi
: > "$H/lc.log"
( export AISANDBOX_ENV_SERVICE=bogus; runinject > "$H/out" 2> "$H/err" ); IRC=$?
check "14 变量乱设 注入器 rc=0" "$(is "$IRC" 0)"
check "14 变量乱设 注入器仍注入 K1" "$(has '^setenv K1$' "$H/lc.log")"
: > "$H/lc.log"
printf 'legacy' > "$H/vlegacy"
runcli_var AISANDBOX_ENV_SERVICE=aisandbox-secrets --service aisandbox-secrets set LEG --stdin-file "$H/vlegacy"; RC=$?
check "14 legacy set rc=0" "$(is "$RC" 0)"
check "14 legacy 只写库" "$(is "$(/usr/bin/wc -c < "$H/db/aisandbox-secrets/LEG" 2>/dev/null | /usr/bin/tr -d ' ')" 6)"
check "14 legacy 不 setenv" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
check "14 legacy 不登记" "$(hasnt '^LEG$' "$H/$REG_REL")"
if [ -f "$H/.config/aisandbox/.injected_keys.aisandbox-secrets" ]; then check "14 legacy 不建分区" 1; else check "14 legacy 不建分区" 0; fi
check "14 wrapper 不再引用变量" "$(hasnt 'AISANDBOX_ENV_SERVICE' "$WRAPPER")"
check "14 README 不再列出变量" "$(hasnt 'AISANDBOX_ENV_SERVICE' "$HERE/../../README.md")"

# 15) F1 回归：登录注入器钉死 --service aisandbox-secrets.v2；
#     AISANDBOX_KCH_SERVICE=aisandbox-memory 时不得注入该库键、不得写默认登记表。
setup pinsvc
mkdir -p "$H/db/aisandbox-secrets.v2" "$H/db/aisandbox-memory"
printf 'v2' > "$H/db/aisandbox-secrets.v2/V2KEY"
printf 'mem' > "$H/db/aisandbox-memory/MEMONLY"
( export AISANDBOX_KCH_SERVICE=aisandbox-memory; runinject > "$H/out" 2> "$H/err" ); IRC=$?
check "15 变量乱设 注入器 rc=0" "$(is "$IRC" 0)"
check "15 变量乱设 注入 .v2 键" "$(has '^setenv V2KEY$' "$H/lc.log")"
check "15 变量乱设 不注入他库键" "$(hasnt '^setenv MEMONLY$' "$H/lc.log")"
check "15 变量乱设 登记 .v2 键" "$(has '^V2KEY$' "$H/$REG_REL")"
check "15 变量乱设 不登记他库键" "$(hasnt '^MEMONLY$' "$H/$REG_REL")"
check "15 注入器钉死服务常量" "$(has 'SERVICE="aisandbox-secrets.v2"' "$INJECT")"

echo "----"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
