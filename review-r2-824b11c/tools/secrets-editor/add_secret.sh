#!/bin/sh
# add_secret.sh — 用隐藏输入把一条 API key 写入密钥仓（统一入口：secretcli）
#
# 安全约定：
#   - 值不回显、不进 argv（经 stdin 传给 secretcli）、不落盘、不写 shell 历史；
#   - 写成功后由 secretcli 后端注入 launchctl，新启动的应用立即可读
#     （*_MASTER 类主密码除外：只入库、不注入环境）；
#   - 不产生任何临时文件。
#
# 2026-12-13 全审修复：非交互终端直接拒绝（防 EOF 刷屏）；status 三态判定
# （钥匙串故障不再折成"不存在"而误覆盖）；键名放开小写并限 1-64 位；
# stty 有 trap 兜底恢复；写后回读失败如实报 rc=8。
#
# 用法：sh ~/.config/aisandbox/add_secret.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# r2 RW-12：多布局回落——~/.local/bin → ~/.config/aisandbox → 同目录 wrapper → PATH
STORE=""
for _c in "$HOME/.local/bin/secretcli" "$HOME/.config/aisandbox/secretcli" \
          "$HERE/secret_store.sh"; do
  if [ -x "$_c" ]; then STORE="$_c"; break; fi
done
if [ -z "$STORE" ]; then STORE=$(command -v secretcli 2>/dev/null || true); fi

[ -n "$STORE" ] && [ -x "$STORE" ] || { echo "缺少 secretcli（已查 ~/.local/bin、~/.config/aisandbox、同目录、PATH）" >&2; exit 9; }
[ -t 0 ] || { echo "需要交互终端（stdin 不是终端时拒绝，避免空读刷屏）" >&2; exit 2; }

valid_name() {
  case "$1" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
  [ "${#1}" -le 64 ] || return 1
  return 0
}

trap 'stty echo 2>/dev/null || true' EXIT INT TERM HUP

# 1) 条目名（变量名）
while :; do
  printf '变量名（字母/数字/下划线，1-64 位，如 OPENAI_API_KEY）：'
  if ! IFS= read -r NAME; then echo "读取失败（EOF），退出" >&2; exit 2; fi
  if valid_name "$NAME"; then break; fi
  echo "  名字不合法：只允许 A-Z a-z 0-9 下划线，1-64 位" >&2
done

# 2) 值（隐藏两次）
while :; do
  printf '值（隐藏输入）：'
  stty -echo 2>/dev/null || true
  if ! IFS= read -r V1; then stty echo 2>/dev/null || true; printf '\n'; echo "读取失败（EOF），退出" >&2; exit 2; fi
  stty echo 2>/dev/null || true
  printf '\n'
  printf '再输入一次确认：'
  stty -echo 2>/dev/null || true
  if ! IFS= read -r V2; then stty echo 2>/dev/null || true; printf '\n'; echo "读取失败（EOF），退出" >&2; exit 2; fi
  stty echo 2>/dev/null || true
  printf '\n'
  [ -n "${V1:-}" ] || { echo "  值不能为空" >&2; continue; }
  [ "$V1" = "$V2" ] || { echo "  两次不一致，重新输入" >&2; continue; }
  break
done
unset V2

# 3) 已存在则先问是否覆盖（三态：0=存在 1=不存在 其他=无法确认→中止）
set +e
"$STORE" status "$NAME" >/dev/null 2>&1
SRC=$?
set -e
case "$SRC" in
  0)
    printf '变量 %s 已存在，覆盖？(y/N)：' "$NAME"
    if ! IFS= read -r ANS; then echo "读取失败（EOF），已取消" >&2; unset V1; exit 2; fi
    case "$ANS" in
      y|Y) : ;;
      *) echo "已取消，未改动"; unset V1; exit 0 ;;
    esac
    ;;
  1) : ;;
  *) echo "无法确认条目是否存在（rc=${SRC}），已中止以免误覆盖" >&2; unset V1; exit 6 ;;
esac

# 4) 写入（值经 stdin，不进 argv；store 内部完成钥匙串写入 + launchctl setenv）
printf '%s' "$V1" | "$STORE" set "$NAME" >/dev/null
unset V1

# 5) 读回校验：只报长度与环境变量长度（读回失败如实报，不谎报成功）
set +e
VAL=$("$STORE" get "$NAME" 2>/dev/null)
GRC=$?
set -e
[ "$GRC" -eq 0 ] || { echo "已写入，但回读失败（rc=${GRC}）；请用 secretcli status 复核" >&2; exit 8; }
LEN=$(printf '%s' "$VAL" | wc -c | tr -d ' ')
ENVLEN=$(launchctl getenv "$NAME" | tr -d '\n' | wc -c | tr -d ' ')
unset VAL

# C-55：不再打印 sha256 前缀（低熵口令可被离线校验部分指纹），只报长度与环境长度
printf '已写入钥匙串：%s（长度 %s，环境变量长度 %s）\n' "$NAME" "$LEN" "$ENVLEN"
