#!/bin/sh
# 密钥仓统一读写层（2026-12-01 建；2026-12-13 全审修复）
# 实现：转调同目录 secretctl（Swift + Security.framework），值以 UTF-8 Data 直存：
#   - 不再经 /usr/bin/security，非 ASCII 值不会被读成十六进制；
#   - 密钥读写不经进程参数（get 走 stdout、set 走 stdin/600 临时件，ps 不可见）；
#     残余窗口（2026-12-10 审查 R3 挂账）：set 后与登录注入的 launchctl setenv
#     仍把值放进 argv（仅同用户可见）；Apple 无 stdin 形式的 setenv，
#     彻底消除需专用编译注入器，未获设计前保留现行为。
#   - 写入/删除带文件锁与 6 次重试；注入登记表（.injected_keys）与登录注入器
#     共用同一把锁（r2 修复 RW-08），登记表的读-改-写不再丢并发更新。
#
# 对外接口（白名单，未知子命令一律拒绝）：
#   list | get KEY | set KEY [--stdin-file P] | delete KEY | exists KEY
#   | status KEY | has KEY | lens | export
#   内部接口：pairs（一次输出全部明文，仅登录注入器可用；须 AISANDBOX_ALLOW_PAIRS=1）
#   全局选项：--service S | --keychain P | --quiet（必须放在子命令之前）
#
# 服务口径（r2 修复 RW-07／RW-11；r3 卡 6A：接受单注入服务）：
#   - 注入服务固定为 aisandbox-secrets.v2（ENV_SVC 常量写死，不读环境变量）；只有它会
#     launchctl setenv 并写入注入登记表；其他服务（记忆镜像 aisandbox-memory 等）只写库＋回读，
#     不碰环境；legacy 库 aisandbox-secrets 仅经显式 --service 可达，同样只写库、不注入；
#   - 登记表按服务分区：注入服务＝~/.config/aisandbox/.injected_keys，
#     其他服务＝~/.config/aisandbox/.injected_keys.<服务名>；delete 只清本分区内的名字。
#
# 退出码：
#   0 成功 / 1 未找到(absent) / 2 用法或键名非法 / 3 值含换行 / 5 值为空
#   6 钥匙串错误 / 7 删除失败或 lens 取值失败 / 8 已写入但回读失败
#   9 写入后条目消失（跳过注入）或找不到 export_secrets.sh / 10 环境变量设置或清除失败
#   64 status|has 缺参 / 11 pairs 部分条目被跳过（读取失败/空值/非 UTF-8；其余条目已输出）
#
# 注入纪律（2026-12-13 P0 修复）：*_MASTER 类键只入库、不注入环境（本机无消费者，
# 主密码不得出现在同用户任意进程可读的 launchd 环境里）。
# 后端可替换：换实现只改本文件，接口名不动。
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BIN="$HERE/secretctl"
# 2026-12-13 免弹迁移：条目已迁到 .v2（创建时写入稳定信任 ACL，重编不再逐条弹框）
SVC="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"
# 导出链路透传用（r2 RW-11）：未显式 --keychain 时允许由环境带入同一把库
KC="${AISANDBOX_KCH_KEYCHAIN:-}"
QUIET=0
LC="${AISANDBOX_LAUNCHCTL:-/bin/launchctl}"
REG_DIR="$HOME/.config/aisandbox"
# 唯一注入服务（r3 卡 6A）：常量写死，不读环境变量；设置/改动同名变量不影响注入行为。
# 只有它写 launchd 环境与登记表（r2 RW-07：记忆镜像等其他服务不再污染环境）。
ENV_SVC="aisandbox-secrets.v2"

# 登记表锁（r2 RW-08）：与 inject_env.sh 共用同一把锁。
# macOS 未随系统提供 flock(1)，故优先用 flock，缺失时退回 mkdir 原子占位（同一锁文件语义）。
# AISANDBOX_LOCK_MODE=portable 可强制走可移植路径（供 Linux 回归用例覆盖）。
LOCK_HELD=0
lock_acquire() {
  mkdir -p "$REG_DIR" 2>/dev/null || true
  if [ "${AISANDBOX_LOCK_MODE:-auto}" != "portable" ] && command -v flock >/dev/null 2>&1; then
    exec 9>>"$LOCK" || return 1
    if flock -w 20 9 2>/dev/null; then LOCK_HELD=1; return 0; fi
    exec 9>&-
    return 1
  fi
  _n=0
  while [ "$_n" -lt 200 ]; do
    if mkdir "$LOCK.d" 2>/dev/null; then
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

# 注入清单：只记本工具真正注入过的键名（P2-3：删除时只清清单内的名字，绝不碰公共变量）
# REG/LOCK 在解析 --service 之后按分区计算，函数取调用时的值。
reg_has() { [ -f "$REG" ] && /usr/bin/grep -qxF "$1" "$REG" 2>/dev/null; }
reg_add() {
  reg_has "$1" && return 0
  if ! lock_acquire; then
    echo "登记表加锁失败（20 秒超时：$LOCK），本次未登记：$1" >&2
    return 0
  fi
  reg_has "$1" || printf '%s\n' "$1" >> "$REG"
  /bin/chmod 600 "$REG" 2>/dev/null || true
  lock_release
}
reg_del() {
  if ! lock_acquire; then
    echo "登记表加锁失败（20 秒超时：$LOCK），未从清单移除：$1" >&2
    return 0
  fi
  if [ -f "$REG" ]; then
    /usr/bin/awk -v k="$1" '$0 != k' "$REG" > "$REG.$$" && /bin/mv -f "$REG.$$" "$REG"
    /bin/chmod 600 "$REG" 2>/dev/null || true
  fi
  lock_release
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

# 登记表分区（r2 RW-07）：默认注入服务沿用原文件名，其他服务各占一份，delete 只清本分区。
SVC_TAG=$(printf '%s' "$SVC" | /usr/bin/tr -c 'A-Za-z0-9._-' '_')
if [ "$SVC" = "$ENV_SVC" ]; then
  REG="$REG_DIR/.injected_keys"
else
  REG="$REG_DIR/.injected_keys.$SVC_TAG"
fi
LOCK="$REG_DIR/.injected_keys.lock"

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

case "$CMD" in
  list|get|exists|version|--version)
    runbin "$CMD" "$@"
    ;;

  set)
    KEY="${1:-}"
    [ -n "$KEY" ] || { echo "usage: secretcli set KEY [--stdin-file P]" >&2; exit 2; }
    # 1) 写库（值经 stdin / 600 临时件，不进 argv）
    set +e
    runbin set "$@"
    WRC=$?
    set -e
    [ "$WRC" -eq 0 ] || exit "$WRC"
    # 2) 回读校验（同一 --keychain）：失败＝已写入但回读失败，专用 rc=8，不再谎报写入失败
    set +e
    VAL=$(runbin get "$KEY")
    GRC=$?
    set -e
    [ "$GRC" -eq 0 ] || { echo "已写入钥匙串，但回读失败（rc=${GRC}），未注入环境" >&2; exit 8; }
    # 3) 主密码类不注入环境（P0：KDBX_MASTER 等 *_MASTER 无消费者，禁暴露）
    case "$KEY" in
      *_MASTER*) exit 0 ;;
    esac
    # 3.5) r2 RW-07：只有默认注入服务写环境与登记表；记忆镜像等其他服务只写库＋回读
    [ "$SVC" = "$ENV_SVC" ] || exit 0
    # 4) 并发删除复查：条目已消失则跳过注入，避免把已删密钥写回环境
    if ! runbin exists "$KEY" >/dev/null 2>&1; then
      echo "写入后条目已消失（并发删除），跳过环境注入" >&2
      exit 9
    fi
    # 5) 注入当前环境；失败如实报 rc=10（R3 残余窗口：值经 argv，见头注释）
    #    P3-2：rc 必须在命令后立即取，写在 if ! 里面恒为 0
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
    [ -n "$KEY" ] || { echo "usage: secretcli delete KEY" >&2; exit 2; }
    set +e
    runbin delete "$@"
    DRC=$?
    set -e
    if [ "$DRC" -eq 7 ]; then
      # 条目本就不存在。P2-3：只清本工具注入清单里的名字；公共变量（系统/别家设置）一律不碰。
      if [ "$SVC" = "$ENV_SVC" ] && reg_has "$KEY"; then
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
    # r2 RW-07：与 rc=7 分支对称——只有登记表命中才 unsetenv，避免误清同名公共变量。
    if [ "$SVC" != "$ENV_SVC" ]; then
      exit 0
    fi
    if reg_has "$KEY"; then
      # 环境变量清除失败如实报 rc=10（旧值残留到重启；重启后登录注入会重建）
      if "$LC" unsetenv "$KEY" 2>/dev/null; then
        reg_del "$KEY"
      else
        echo "已从钥匙串删除，但环境变量清除失败（重启后自愈）" >&2
        exit 10
      fi
    else
      echo "条目不在本工具注入清单内，未改动环境变量：$KEY" >&2
    fi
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
      raw=$(runbin get "$k" 2>/dev/null)
      GRC=$?
      set -e
      if [ "$GRC" -eq 0 ]; then
        n=$(printf '%s' "$raw" | wc -c | tr -d ' ')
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
    [ $# -eq 0 ] || { echo "usage: secretcli export（不接受参数）" >&2; exit 2; }
    # r2 RW-12：多布局回落——同目录 / ~/.local/bin / ~/.config/aisandbox 依次找导出脚本；
    # 找不到时明确非 0（rc=9），不再由 /bin/sh 报「cannot open」折成 rc=2。
    EXPORT_SH=""
    for _c in "$HERE/export_secrets.sh" "$HOME/.local/bin/export_secrets.sh" \
              "$HOME/.config/aisandbox/export_secrets.sh"; do
      if [ -f "$_c" ]; then EXPORT_SH="$_c"; break; fi
    done
    [ -n "$EXPORT_SH" ] || {
      echo "找不到 export_secrets.sh（已查同目录、~/.local/bin、~/.config/aisandbox）" >&2
      exit 9
    }
    # r2 RW-11：service／keychain 全链路透传——备份库必须是被操作的那个库
    AISANDBOX_KCH_SERVICE="$SVC"
    export AISANDBOX_KCH_SERVICE
    if [ -n "$KC" ]; then AISANDBOX_KCH_KEYCHAIN="$KC"; export AISANDBOX_KCH_KEYCHAIN; fi
    exec /bin/sh "$EXPORT_SH"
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
