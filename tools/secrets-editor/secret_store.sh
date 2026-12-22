#!/bin/sh
# 密钥仓统一读写层（2026-12-01 建；2026-12-13 全审修复）
# 实现：转调同目录 secretctl（Swift + Security.framework），值以 UTF-8 Data 直存；
#   存储层约定（CR 2026-12-23）：原始值含 LF/CR、或原文以 b64: 开头时，本层先编码为
#   b64:<base64(原始字节)> 再入库；get/lens/set 回读恰好解一层。存储中的 b64: 前缀只表示
#   该层编码，pairs 原样透出，inject_env.sh 只解一层，禁止 pairs 二次包装。
#   - 不再经 /usr/bin/security，非 ASCII 值不会被读成十六进制；
#   - 密钥读写不经进程参数（get 走 stdout、set 走 stdin/600 临时件，ps 不可见）；
#     残余窗口（2026-12-10 审查 R3 挂账）：set 后与登录注入的 launchctl setenv
#     仍把值放进 argv（仅同用户可见）；Apple 无 stdin 形式的 setenv，
#     彻底消除需专用编译注入器，未获设计前保留现行为。
#   - 写入/删除带文件锁与 6 次重试，并发安全。
#
# 对外接口（白名单，未知子命令一律拒绝）：
#   list | get KEY [--raw] | set KEY [--stdin-file P] [--no-inject] | delete KEY [--no-backup] [--no-inject] | exists KEY
#   | status KEY | has KEY | lens | export
#   内部接口：pairs（一次输出全部明文，仅登录注入器可用；须 AISANDBOX_ALLOW_PAIRS=1）
#   全局选项：--service S | --keychain P | --quiet（必须放在子命令之前）
#
# 退出码：
#   0 成功 / 1 未找到(absent) / 2 用法或键名非法 / 3 值含 NUL（LF/CR 合法；存储层以 b64: 编码）/ 5 值为空（含仅换行）
#   6 钥匙串错误（含 set 后无法确认条目状态）/ 7 删除失败或 lens 取值失败
#   8 已写入但回读失败／删除前备份失败（条目未删）
#   9 写入后条目消失（跳过注入）/ 10 环境变量设置或清除失败 / 64 status|has 缺参
#   11 pairs 部分条目被跳过（读取失败/空值/非 UTF-8/含 NUL/键名非法；其余条目已输出，不视为成功）
#
# 删除纪律（2026-12-16 R-1）：`delete` 默认先调同目录 export_secrets.sh 做 age 加密备份，
# 备份失败即 exit 8 且不删（与 README 的全局承诺一致）；批量删除可用 --no-backup 显式跳过。
# 备份同源（2026-12-16 v3fix / R-1）：备份把本进程解析后的 --service/--keychain 透传给导出脚本
# （AISANDBOX_EXPORT_SERVICE / AISANDBOX_EXPORT_KEYCHAIN），保证「备份的库＝被删的库」；
# `secretcli --service OTHER delete K1` 的归档里一定含 K1。
#
# 注入纪律（2026-12-13 P0 修复）：*_MASTER 类键只入库、不注入环境（本机无消费者，
# 主密码不得出现在同用户任意进程可读的 launchd 环境里）。
# 后端可替换：换实现只改本文件，接口名不动。
set -eu
umask 077
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BIN="$HERE/secretctl"
# 2026-12-13 免弹迁移：条目已迁到 .v2（创建时写入稳定信任 ACL，重编不再逐条弹框）
SVC="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"
KC=""
QUIET=0
# get 协议在值后恰好追加 1 个 LF；SOH 哨兵防止命令替换吞掉值自己的尾换行（CR 2026-12-23）
NL='
'
CR=$(printf '\r')
SOH=$(printf '\001')
SET_TMP=""
cleanup_set_tmp() { [ -n "$SET_TMP" ] && /bin/rm -f "$SET_TMP" 2>/dev/null || true; }
trap 'cleanup_set_tmp' EXIT
# 注入清单（2026-12-19 S-3）：按「服务:钥匙串」sha256 前 12 位分区，各服务互不覆盖；
# 默认服务同时兼容读取旧版全局单列文件 .injected_keys（迁移由 inject_env.sh 落盘时完成）。
REG_DIR="$HOME/.config/aisandbox"
LEGACY_REG="$REG_DIR/.injected_keys"
DEFAULT_SVC="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"
_svc_hash() { printf '%s' "$1" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1,1,12)}'; }
# REG 必须在解析完 --service/--keychain 之后再计算（见下方选项解析后赋值）
REG=""
LOCKDIR="$REG_DIR/.injected_keys.lock.d"
LC="${AISANDBOX_LAUNCHCTL:-/bin/launchctl}"
is_default_scope() { [ -z "$KC" ] && [ "$SVC" = "$DEFAULT_SVC" ]; }
# 与 inject_env.sh 共用的互斥锁（macOS 无 flock(1)，用 mkdir 原子性；200×0.05s 约 10 秒）
lock_reg() {
  /bin/mkdir -p "$REG_DIR" 2>/dev/null || true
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
unlock_reg() { /bin/rmdir "$LOCKDIR" 2>/dev/null || true; }
reg_has() {
  if [ -f "$REG" ] && /usr/bin/grep -qxF "$1" "$REG" 2>/dev/null; then return 0; fi
  if is_default_scope && [ -f "$LEGACY_REG" ] && /usr/bin/grep -qxF "$1" "$LEGACY_REG" 2>/dev/null; then return 0; fi
  return 1
}
reg_add() {
  if lock_reg; then
    if ! /usr/bin/grep -qxF "$1" "$REG" 2>/dev/null; then
      printf '%s\n' "$1" >> "$REG"
      /bin/chmod 600 "$REG" 2>/dev/null || true
    fi
    unlock_reg
  else
    printf '%s\n' "$1" >> "$REG" 2>/dev/null || true
    /bin/chmod 600 "$REG" 2>/dev/null || true
  fi
}
_reg_del_from() {
  [ -f "$1" ] || return 0
  /usr/bin/awk -v k="$2" '$0 != k' "$1" > "$1.$$" && /bin/mv -f "$1.$$" "$1"
  /bin/chmod 600 "$1" 2>/dev/null || true
}
reg_del() {
  if lock_reg; then
    _reg_del_from "$REG" "$1"
    if is_default_scope; then _reg_del_from "$LEGACY_REG" "$1"; fi
    unlock_reg
  else
    # P3-a（2026-12-22 主审修订）：锁失败时跳过删除只告警——降级走 _reg_del_from 的
    # awk>tmp&&mv 整表重写会吃掉并发 reg_add 降级追加（>>）的登记行，ghost 环境变量
    # 将永不清除。残留登记由下次登录注入器的失效清理兜底（键不在库即被 unsetenv 并移出清单）。
    echo "无法取得登记锁，本次跳过登记删除：$1（残留由登录注入器失效清理兜底）" >&2
  fi
}

[ -x "$BIN" ] || { echo "缺少 secretctl（未编译或路径不对）：$BIN" >&2; exit 9; }

# 前置全局选项：统一解析后再分发，防 `secretcli --quiet set K` 这类写法绕过注入链
while [ $# -gt 0 ]; do
  case "$1" in
    --service)
      [ $# -ge 2 ] || { echo "--service 缺少参数" >&2; exit 2; }
      SVC="$2"; shift 2 ;;
    --keychain)
      [ $# -ge 2 ] || { echo "--keychain 缺少参数" >&2; exit 2; }
      KC="$2"; shift 2 ;;
    --quiet|-q)
      QUIET=1; shift ;;
    *)
      break ;;
  esac
done

CMD="${1:-list}"
if [ $# -gt 0 ]; then shift; fi

# 子命令后置的全局选项一律拒绝（2026-12-13 审阅裁定 F4）：
# 后置时 wrapper 的 KC/SVC 仍为空，回读会走默认库，可能复现「写目标库读默认库」。
for _a in "$@"; do
  case "$_a" in
    --keychain|--service)
      echo "全局选项必须放在子命令之前：secretcli --keychain P $CMD ..." >&2
      exit 2 ;;
  esac
done

# 分区登记文件：把解析后的 SVC/KC 纳入文件名，各服务互不覆盖（S-3）
REG="$REG_DIR/.injected_keys.$(_svc_hash "$SVC:$KC")"

# 统一调用后端：全局选项在此拼装，调用方无需重复
runbin() {
  if [ -n "$KC" ]; then
    if [ "$QUIET" -eq 1 ]; then "$BIN" --service "$SVC" --keychain "$KC" --quiet "$@"
    else "$BIN" --service "$SVC" --keychain "$KC" "$@"; fi
  else
    if [ "$QUIET" -eq 1 ]; then "$BIN" --service "$SVC" --quiet "$@"
    else "$BIN" --service "$SVC" "$@"; fi
  fi
}

# 存储层 b64 严格解码：canonical base64 -> 原字节到 DECODED（SOH 护住尾换行）。
decode_b64_strict() {
  _db_payload=$1
  case "$_db_payload" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=]*) return 1 ;;
  esac
  _db_tmp=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/aisandbox-store-b64.XXXXXX") || return 1
  if ! printf "%s" "$_db_payload" | /usr/bin/base64 -D > "$_db_tmp" 2>/dev/null; then
    /bin/rm -f "$_db_tmp"; return 1
  fi
  _db_rt=$(/usr/bin/base64 < "$_db_tmp" 2>/dev/null | /usr/bin/tr -d "\012")
  if [ "$_db_rt" != "$_db_payload" ]; then
    /bin/rm -f "$_db_tmp"; return 1
  fi
  if /usr/bin/od -An -tx1 -v "$_db_tmp" 2>/dev/null | /usr/bin/grep -qw "00"; then
    /bin/rm -f "$_db_tmp"; return 1
  fi
  DECODED=$( { /bin/cat "$_db_tmp"; _db_crc=$?; printf "%s" "$SOH"; exit "$_db_crc"; } )
  _db_rc=$?
  /bin/rm -f "$_db_tmp"
  [ "$_db_rc" -eq 0 ] || return 1
  DECODED=${DECODED%"$SOH"}
  return 0
}

# 取存储原值并恰好还原存储层 b64 编码到 VAL。
fetch_value() {
  VAL=""
  VAL=$(runbin get "$1"; _fv_rc=$?; printf "%s" "$SOH"; exit "$_fv_rc")
  VRC=$?
  [ "$VRC" -eq 0 ] || { VAL=""; return "$VRC"; }
  VAL=${VAL%"$SOH"}
  VAL=${VAL%"$NL"}
  case "$VAL" in
    b64:*)
      if decode_b64_strict "${VAL#b64:}"; then
        VAL=$DECODED
      else
        VAL=""
        echo "值还原失败（存储的 b64 数据不合法）：$1" >&2
        return 6
      fi ;;
  esac
  return 0
}

case "$CMD" in
  list|exists|version|--version)
    runbin "$CMD" "$@"
    ;;

  get)
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli get KEY [--raw]" >&2; exit 2; }
    RAW=0
    case "${2:-}" in
      "") [ $# -eq 1 ] || { echo "usage: secretcli get KEY [--raw]" >&2; exit 2; } ;;
      --raw) [ $# -eq 2 ] || { echo "usage: secretcli get KEY [--raw]" >&2; exit 2; }; RAW=1 ;;
      *) echo "未知选项：$2（用法：secretcli get KEY [--raw]）" >&2; exit 2 ;;
    esac
    set +e
    fetch_value "$KEY"
    GRC=$?
    set -e
    [ "$GRC" -eq 0 ] || exit "$GRC"
    if [ "$RAW" -eq 1 ]; then printf "%s" "$VAL"; else printf "%s\n" "$VAL"; fi
    ;;



  set)
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli set KEY [--stdin-file P] [--no-inject]" >&2; exit 2; }
    shift
    NOINJ=0
    INFILE=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --stdin-file)
          [ $# -ge 2 ] && [ -n "${2:-}" ] || { echo "--stdin-file 缺少参数" >&2; exit 2; }
          INFILE=$2; shift 2 ;;
        --no-inject) NOINJ=1; shift ;;
        *) echo "未知选项：$1（用法：secretcli set KEY [--stdin-file P] [--no-inject]）" >&2; exit 2 ;;
      esac
    done
    # 1) 输入落 600 临时件（--stdin-file 用调用方文件）
    IN=""
    if [ -n "$INFILE" ]; then
      [ -f "$INFILE" ] || { echo "输入文件不存在：$INFILE" >&2; exit 4; }
      IN=$INFILE
    else
      SET_TMP=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/aisandbox-set.XXXXXX") || { echo "无法创建临时文件" >&2; exit 6; }
      IN=$SET_TMP
      /bin/cat > "$IN"
    fi
    # 2) NUL 检测按输入原字节（shell 变量装不下 NUL）
    NULN=$(/usr/bin/tr -d -c "\000" < "$IN" | /usr/bin/wc -c | /usr/bin/tr -d " ")
    [ "$NULN" -eq 0 ] || { echo "值不能包含 NUL 字节" >&2; exit 3; }
    # 3) 尾换行口径（W-667）：末尾 1 个 LF/CR/CRLF 先试剥；剥后内部已无 LF/CR 才按剥后值保存
    #    （单行），剥后仍有 LF/CR 则多行值原样保存（保留尾部换行）。
    set +e
    VAL=$(/bin/cat "$IN" && printf "%s" "$SOH")
    set -e
    case "$VAL" in *"$SOH") VAL=${VAL%"$SOH"} ;; *) echo "读取输入失败：$IN" >&2; exit 6 ;; esac
    _p=$VAL
    case "$_p" in *"$NL") _p=${_p%"$NL"} ;; esac
    case "$_p" in *"$CR") _p=${_p%"$CR"} ;; esac
    case "$_p" in
      *"$NL"*|*"$CR"*) ;;
      *) VAL=$_p ;;
    esac
    case "$VAL" in
      *[!$NL$CR]*) ;;
      *) echo "值不能为空" >&2; exit 5 ;;
    esac
    # 4) 存储层编码：含 LF/CR 或原文本身以 b64: 开头 -> 单行 b64:<base64(raw)>；
    #    存储中的 b64: 只表示已编码值，pairs 原样透出，注入器只解一层。
    case "$VAL" in
      *"$NL"*|*"$CR"*|b64:*)
        _enc=$(printf "%s" "$VAL" | /usr/bin/base64 | /usr/bin/tr -d "\012")
        [ -n "$_enc" ] || { echo "值编码失败" >&2; exit 6; }
        VAL="b64:${_enc}" ;;
    esac
    # 5) 写库（值经 stdin 喂给后端，不进 argv）
    set +e
    printf "%s" "$VAL" | runbin set "$KEY"
    WRC=$?
    set -e
    [ "$WRC" -eq 0 ] || exit "$WRC"
    # 6) 回读校验并解存储层编码（同一 --keychain）
    set +e
    fetch_value "$KEY"
    GRC=$?
    set -e
    if [ "$GRC" -ne 0 ]; then
      echo "已写入钥匙串，但回读失败（rc=${GRC}），未注入环境" >&2
      exit 8
    fi
    # 7) 主密码类不注入环境（P0：KDBX_MASTER 等 *_MASTER 无消费者，禁暴露）
    case "$KEY" in
      *_MASTER*) exit 0 ;;
    esac
    # 8) --no-inject：写入 + 回读校验已完成，不触环境即返回（D-1）
    if [ "$NOINJ" -eq 1 ]; then exit 0; fi
    # 9) 并发删除复查（2026-12-16 R-2：三态不再合并）
    set +e
    runbin exists "$KEY" >/dev/null 2>&1
    ERC=$?
    set -e
    if [ "$ERC" -eq 1 ]; then
      echo "写入后条目已消失（并发删除），跳过环境注入" >&2
      exit 9
    elif [ "$ERC" -ne 0 ]; then
      echo "无法确认条目状态（exists rc=${ERC}），未注入环境；请用 secretcli status 复核" >&2
      exit 6
    fi
    # 10) 注入当前环境；失败如实报 rc=10（R3 残余窗口：值经 argv，见头注释）
    if "$LC" setenv "$KEY" "$VAL"; then
      reg_add "$KEY"
    else
      lrc=$?
      echo "已写入钥匙串，但环境变量设置失败（launchctl rc=${lrc}）" >&2
      exit 10
    fi
    ;;


  delete|unset)
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli delete KEY [--no-backup] [--no-inject]" >&2; exit 2; }
    shift
    NOBK=0
    NOINJ=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --no-backup) NOBK=1; shift ;;
        --no-inject) NOINJ=1; shift ;;
        *) echo "未知选项：$1（delete 只接受 --no-backup / --no-inject）" >&2; exit 2 ;;
      esac
    done
    # 0) 删除前备份（2026-12-16 R-1 / D6）：与 README 的全局承诺一致，备份失败即不删。
    #    备份放在删除之前而不是之后，因为删除本身不可恢复。
    if [ "$NOBK" -eq 0 ]; then
      [ -f "$HERE/export_secrets.sh" ] || {
        echo "缺少 $HERE/export_secrets.sh，无法在删除前备份（确需跳过加 --no-backup）" >&2
        exit 8
      }
      set +e
      # 2026-12-16 v3fix（R-1 同源）：备份必须读「即将被删的那个库」——
      # 把本进程解析后的 SVC/KC 透传给导出脚本，否则 --service OTHER 的归档里没有 K1。
      BOUT=$(AISANDBOX_EXPORT_SERVICE="$SVC" AISANDBOX_EXPORT_KEYCHAIN="$KC" \
             /bin/sh "$HERE/export_secrets.sh" 2>&1)
      BRC=$?
      set -e
      # 导出输出只含条数/路径/是否含 MASTER，不含值；转 stderr 以免污染 delete 的 stdout 契约
      if [ -n "$BOUT" ]; then printf '%s\n' "$BOUT" >&2; fi
      [ "$BRC" -eq 0 ] || {
        echo "删除前备份失败（rc=${BRC}），已中止删除，条目未改动" >&2
        exit 8
      }
    else
      # 仅交互式使用时提示（GUI/脚本调用走管道，不往调用方 stderr 里塞噪声）
      if [ -t 1 ]; then echo "已跳过删除前备份（--no-backup）：删除不可恢复" >&2; fi
    fi
    set +e
    runbin delete "$KEY"
    DRC=$?
    set -e
    if [ "$DRC" -eq 7 ]; then
      # 条目本就不存在。P2-3：只清本工具注入清单里的名字；公共变量（系统/别家设置）一律不碰。
      if [ "$NOINJ" -eq 0 ] && reg_has "$KEY"; then
        if "$LC" unsetenv "$KEY" 2>/dev/null; then
          reg_del "$KEY"
          echo "条目本就不存在，已清除本工具注入的环境残留" >&2
        else
          echo "条目不存在，且环境变量清除失败" >&2
          exit 10
        fi
      fi
      exit 7
    fi
    [ "$DRC" -eq 0 ] || exit "$DRC"
    # D-2（2026-12-17）：与 rc=7 分支对称——只清「本工具注入清单」（REG）里的名字，
    # 绝不无条件 unsetenv，否则会误清别家/别服务设的同名公共环境变量。
    if [ "$NOINJ" -eq 1 ]; then exit 0; fi
    if reg_has "$KEY"; then
      # 环境变量清除失败如实报 rc=10（旧值残留到重启；重启后登录注入会重建）
      if "$LC" unsetenv "$KEY" 2>/dev/null; then
        reg_del "$KEY"
      else
        echo "已从钥匙串删除，但环境变量清除失败（重启后自愈）" >&2
        exit 10
      fi
    fi
    # CR 2026-12-23：登记缺失时不按「默认服务」兜底 unsetenv——未登记键可能是
    # --no-inject 写入、旧版遗留或别家/用户设置的同名公共变量；残留交给登录注入器
    # 的失效清理（只清本工具登记过的键），删除路径不得猜测归属。
    ;;

  status)
    # 只答「条目在不在」（不核验 launchctl 实际注入环境，注入状态判定在 GUI/注入器）。
    # rc 语义：0=set（存在）；1=absent（确认不存在）；2=键名非法；6=钥匙串故障；
    # 后端诊断经 stderr 原样透出（2026-12-13：不再 2>/dev/null 吞成 absent）。
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli status KEY" >&2; exit 64; }
    if runbin exists "$KEY"; then
      echo "set"; exit 0
    else
      rc=$?
      if [ "$rc" -eq 1 ]; then echo "absent"; exit 1; fi
      echo "error(rc=$rc)"; exit "$rc"
    fi
    ;;

  has)
    # status 的静默别名：只回退出码，不打印 set/absent（供脚本判存在性）
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli has KEY" >&2; exit 64; }
    runbin exists "$KEY" >/dev/null
    ;;

  lens)
    # 只报「键名+值长度」：值只在 shell 变量内转手，不上屏、不进 argv。
    # 2026-12-13：list 独立取 rc（列举故障不再报成空表）；非法历史键名跳过（无法按名读取）；
    # 合法键取值失败整体 rc=7（GUI 按失败保留旧列表，不把故障伪装成 0 长键）。
    set +e
    KEYS=$(runbin list)
    LRC=$?
    set -e
    [ "$LRC" -eq 0 ] || { echo "列举失败（rc=${LRC}），无法生成长度表" >&2; exit 6; }
    set -f
    LFAIL=0
    INVALID=0
    while IFS= read -r k; do
      [ -n "$k" ] || continue
      case "$k" in *[!A-Za-z0-9_]*) INVALID=$((INVALID+1)); continue ;; esac
      set +e
      fetch_value "$k" 2>/dev/null
      GRC=$?
      set -e
      if [ "$GRC" -eq 0 ]; then
        n=$(printf '%s' "$VAL" | wc -c | tr -d ' ')
        printf '%s\t%s\n' "$k" "$n"
      else
        LFAIL=$((LFAIL+1))
        echo "取值失败：${k}（rc=${GRC}）" >&2
      fi
    done <<EOF
$KEYS
EOF
    set +f
    # 审阅裁定 F5：非法历史键名不再完全静默，跳过条数写 stderr（rc 不变）
    [ "$INVALID" -eq 0 ] || echo "跳过非法键名 $INVALID 条（无法按名读取）" >&2
    [ "$LFAIL" -eq 0 ] || exit 7
    ;;

  export)
    # 参数一律拒绝：`secretcli export --help` 曾误触发真备份（2026-12-13 修）
    [ $# -eq 0 ] || { echo "usage: secretcli --service S export（不接受参数）" >&2; exit 2; }
    # 2026-12-16 v3fix（R-1 同源）：把解析后的 SVC/KC 透传给导出脚本；
    # 否则 `--service OTHER delete K1` 的备份读默认库，归档里没有正要删的键。
    AISANDBOX_EXPORT_SERVICE="$SVC" AISANDBOX_EXPORT_KEYCHAIN="$KC" \
      exec /bin/sh "$HERE/export_secrets.sh"
    ;;

  pairs)
    # 内部接口门禁：一次输出全部明文，只允许登录注入器（自设环境变量）调用
    [ "${AISANDBOX_ALLOW_PAIRS:-0}" = "1" ] || {
      echo "pairs 是内部接口：一次输出全部明文，仅注入器可用（AISANDBOX_ALLOW_PAIRS=1）" >&2
      exit 2
    }
    runbin pairs
    ;;

  *)
    echo "未知子命令：$CMD" >&2
    echo "可用：list|get|set|delete|status|has|lens|export|exists|version" >&2
    exit 2
    ;;
esac
