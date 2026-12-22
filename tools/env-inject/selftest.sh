#!/bin/sh
# inject_env.sh 自测（假 store ＋ 假 launchctl ＋ 临时 HOME）
# 纪律：不碰真实钥匙串 aisandbox-secrets、不启真实 launchd、不读取/打印任何真实密钥值；用例值全是 v1 这类假值。
# 用法：sh selftest.sh  → 全过 exit 0，任一失败 exit 1
set -u
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
INJECT="$HERE/inject_env.sh"
BASE=$(mktemp -d "${TMPDIR:-/tmp}/inject-selftest.XXXXXX") || { echo "mktemp 失败" >&2; exit 1; }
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

prep() {
  H="$BASE/$1"
  mkdir -p "$H/.local/bin" "$H/.config/aisandbox" "$H/tmp"
  : > "$H/lc.log"
  cat > "$H/launchctl" <<'LC'
#!/bin/sh
if [ "$1" = "setenv" ] && [ "$2" = "K9" ]; then exit 1; fi
printf '%s %s' "$1" "$2" >> "$LC_LOG"; echo >> "$LC_LOG"
exit 0
LC
  chmod +x "$H/launchctl"
  cat > "$H/.local/bin/secretcli"
  chmod +x "$H/.local/bin/secretcli"
}
run() {
  HOME="$H" AISANDBOX_LAUNCHCTL="$H/launchctl" LC_LOG="$H/lc.log" TMPDIR="$H/tmp" LC_VAL="$H/lc.val" \
    EXISTS_KEYS="${EXISTS_KEYS:-}" \
    /bin/sh "$INJECT" "$@" >"$H/out" 2>"$H/err"
  RC=$?
}
# S-3 分区清单：与 inject_env.sh 同一规则现算（默认服务 aisandbox-secrets.v2、空 keychain），
# 不再指向 legacy 单列文件——inject_env.sh 会把 legacy 迁并入分区并删除旧件。
STATE_REL=".config/aisandbox/.injected_keys.$(printf '%s' 'aisandbox-secrets.v2:' | shasum -a 256 | awk '{print substr($1,1,12)}')"

# 1) 全成功：3 条注入，rc=0
prep full <<'F'
#!/bin/sh
[ "${AISANDBOX_ALLOW_PAIRS:-}" = "1" ] || { echo "pairs 门禁缺失" >&2; exit 2; }
printf 'K1\tv1\nK2\tv2\nK3\tv3\n'
exit 0
F
run
check "1 全成功 rc=0" "$(is "$RC" 0)"
check "1 全成功 setenv=3" "$(is "$(cnt '^setenv ' "$H/lc.log")" 3)"
check "1 全成功 清单=3" "$(is "$(cnt . "$H/$STATE_REL")" 3)"
check "1 全成功 无告警" "$(hasnt "跳过" "$H/err")"

# 2) 部分跳过（模拟 ACL -128）：2 条注入、2 条跳过，rc=11 且告警带键名与授权提示
prep partial <<'F'
#!/bin/sh
printf 'K4\tv4\nK5\tv5\n'
printf 'SKIPREAD\tK6\tstatus=-128\nSKIPREAD\tK7\tstatus=-128\n' >&2
echo "pairs 跳过 2 条（读取失败 2／空值 0／非 UTF-8 0），其余条目已输出" >&2
exit 11
F
run
check "2 部分跳过 rc=11" "$(is "$RC" 11)"
check "2 部分跳过 setenv=2" "$(is "$(cnt '^setenv ' "$H/lc.log")" 2)"
check "2 部分跳过 清单=2" "$(is "$(cnt . "$H/$STATE_REL")" 2)"
check "2 告警含跳过条数" "$(has "跳过 2 条" "$H/err")"
check "2 告警含键名 K6" "$(has "K6" "$H/err")"
check "2 告警含键名 K7" "$(has "K7" "$H/err")"
check "2 告警含始终允许提示" "$(has "始终允许" "$H/err")"
check "2 告警含钥匙串访问路径" "$(has "Keychain Access.app" "$H/err")"
check "2 未打印值" "$(hasnt "v4" "$H/err")"

# 3) 全灭保护：全部跳过时不得清洗已有环境（旧键必须保留、不得 unsetenv）
prep allskip <<'F'
#!/bin/sh
printf 'SKIPREAD\tK6\tstatus=-128\nSKIPREAD\tK7\tstatus=-128\nSKIPREAD\tK8\tstatus=-128\n' >&2
exit 11
F
printf 'OLDKEY\n' > "$H/$STATE_REL"
run
check "3 全跳过 rc=11" "$(is "$RC" 11)"
check "3 全跳过 setenv=0" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
check "3 全跳过 未清环境" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"
check "3 全跳过 旧清单保留" "$(has "OLDKEY" "$H/$STATE_REL")"

# 4) pairs 硬故障 rc=6：整轮中止、不覆盖已有环境
prep hardfail <<'F'
#!/bin/sh
echo "钥匙串列举失败：OSStatus -25291" >&2
exit 6
F
printf 'OLDKEY\n' > "$H/$STATE_REL"
run
check "4 硬故障 rc=6" "$(is "$RC" 6)"
check "4 硬故障 setenv=0" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
check "4 硬故障 旧清单保留" "$(has "OLDKEY" "$H/$STATE_REL")"
check "4 硬故障 透出 OSStatus" "$(has "OSStatus" "$H/err")"

# 5) --dry-run：只读数、不写环境不写清单
prep dry <<'F'
#!/bin/sh
printf 'K4\tv4\nK5\tv5\n'
printf 'SKIPREAD\tK6\tstatus=-128\n' >&2
exit 11
F
run --dry-run
check "5 dry-run rc=0" "$(is "$RC" 0)"
check "5 dry-run setenv=0" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
if [ -f "$H/$STATE_REL" ]; then check "5 dry-run 未写清单" 1; else check "5 dry-run 未写清单" 0; fi
check "5 dry-run 报跳过数" "$(has "跳过=1" "$H/out")"

# 6) 主密码类仍只入库不注入（功能不变）
prep master <<'F'
#!/bin/sh
printf 'KDBX_MASTER\tvx\nK8\tv8\n'
exit 0
F
run
check "6 主密码 rc=0" "$(is "$RC" 0)"
check "6 主密码 setenv=1" "$(is "$(cnt '^setenv ' "$H/lc.log")" 1)"
check "6 主密码 只注入 K8" "$(has "setenv K8" "$H/lc.log")"
check "6 主密码 提示跳过" "$(has "主密码" "$H/err")"

# 7) 单条 setenv 失败：其余照常注入，rc=11
prep setenvfail <<'F'
#!/bin/sh
printf 'K9\tv9\nK10\tv10\n'
exit 0
F
run
check "7 setenv 失败 rc=11" "$(is "$RC" 11)"
check "7 setenv 失败 清单=1" "$(is "$(cnt . "$H/$STATE_REL")" 1)"
check "7 setenv 失败 保留 K10" "$(has K10 "$H/$STATE_REL")"
check "7 setenv 失败 告警" "$(has "setenv 失败：K9" "$H/err")"

# 8) X-02 回归：旧清单里的键本轮被跳过，绝不能被 unsetenv，且要继续留在清单
prep preserve <<'F'
#!/bin/sh
printf 'K4\tv4\n'
printf 'SKIPREAD\tK6\tstatus=-128\n' >&2
echo "pairs 跳过 1 条（读取失败 1／空值 0／非 UTF-8 0／多行 0），其余条目已输出" >&2
exit 11
F
printf 'K4\nK6\n' > "$H/$STATE_REL"
run
check "8 跳过键 rc=11" "$(is "$RC" 11)"
check "8 跳过键 setenv=1" "$(is "$(cnt '^setenv ' "$H/lc.log")" 1)"
check "8 跳过键 未 unsetenv" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"
check "8 跳过键 仍在清单" "$(has "K6" "$H/$STATE_REL")"

# 9) X-04 回归：多行值续行（畸形行）不得回显内容，且必须非 0
prep malformed <<'F'
#!/bin/sh
printf 'K1\tpart-one\n'
printf 'abc-def==\n'
exit 0
F
run
check "9 畸形行 rc=11" "$(is "$RC" 11)"
check "9 畸形行 提示行号" "$(has "第 2 行" "$H/err")"
check "9 畸形行 不回显片段" "$(hasnt "abc-def" "$H/err")"
check "9 畸形行 首行仍注入" "$(has "setenv K1" "$H/lc.log")"

# 10) X-03 回归：pairs rc=11 但明细不可读时不得报成功
prep nodetail <<'F'
#!/bin/sh
printf 'K1\tv1\n'
exit 11
F
run
check "10 无明细 rc=11" "$(is "$RC" 11)"
check "10 无明细 提示不可读" "$(has "明细不可读" "$H/err")"
check "10 无明细 仍注入 K1" "$(has "setenv K1" "$H/lc.log")"

# 11) B-1 回归：值已失效（SKIPNL/空值/非 UTF-8）不是「读不到」，必须 fail-closed 清出旧环境
prep invalid <<'F'
#!/bin/sh
printf 'K4\tv4\n'
printf 'SKIPNL\tK6\n' >&2
echo "pairs 跳过 1 条（读取失败 0／空值 0／非 UTF-8 0／多行 1），其余条目已输出" >&2
exit 11
F
printf 'K4\nK6\n' > "$H/$STATE_REL"
run
check "11 失效值 rc=11" "$(is "$RC" 11)"
check "11 失效值 已清环境" "$(has "unsetenv K6" "$H/lc.log")"
check "11 失效值 移出清单" "$(hasnt "K6" "$H/$STATE_REL")"
check "11 失效值 分区清单存在" "$(is "$(cnt . "$H/$STATE_REL")" 1)"

# 12) S-3 迁移回归：legacy 单列清单并入分区后删除，旧键仍在库（exists 假 store 放行）则保留登记
prep migrate <<'F'
#!/bin/sh
if [ "$1" = "--quiet" ] && [ "$2" = "exists" ]; then
  case " $EXISTS_KEYS " in *" $3 "*) exit 0 ;; *) exit 1 ;; esac
fi
printf 'K1\tv1\n'
exit 0
F
printf 'OLD1\n' > "$H/.config/aisandbox/.injected_keys"
printf 'OLD2\n' > "$H/$STATE_REL"
EXISTS_KEYS="OLD1 OLD2" run
check "12 迁移 rc=0" "$(is "$RC" 0)"
check "12 迁移 legacy 已删" "$(is "$( [ -f "$H/.config/aisandbox/.injected_keys" ] && echo 1 || echo 0)" 0)"
check "12 迁移 分区含 K1" "$(has "K1" "$H/$STATE_REL")"
check "12 迁移 分区含 OLD1" "$(has "OLD1" "$H/$STATE_REL")"
check "12 迁移 分区含 OLD2" "$(has "OLD2" "$H/$STATE_REL")"
check "12 迁移 清单=3" "$(is "$(cnt . "$H/$STATE_REL")" 3)"
check "12 迁移 不误清环境" "$(is "$(cnt '^unsetenv ' "$H/lc.log")" 0)"

# 13) D-10 b64 往返：pairs 发 b64:<base64> 的多行值，注入器解码还原后 setenv 收到原始两行字节
# （本用例专用 launchctl stub：额外记录 $3 值字段，验证还原后的字节）
prep b64 <<'F'
#!/bin/sh
printf 'K1\tb64:bGluZTEKbGluZTI=\n'
exit 0
F
cat > "$H/launchctl" <<'LC'
#!/bin/sh
if [ "$1" = "setenv" ]; then
  printf '%s %s %s' "$1" "$2" "$3" >> "$LC_LOG"; echo >> "$LC_LOG"
  exit 0
fi
printf '%s %s' "$1" "$2" >> "$LC_LOG"; echo >> "$LC_LOG"
exit 0
LC
chmod +x "$H/launchctl"
run
check "13 b64 rc=0" "$(is "$RC" 0)"
check "13 b64 setenv K1" "$(has "setenv K1" "$H/lc.log")"
check "13 b64 还原首行" "$(has "^setenv K1 line1$" "$H/lc.log")"
check "13 b64 还原次行完整" "$(has "^line2$" "$H/lc.log")"
check "13 b64 清单=1" "$(is "$(cnt . "$H/$STATE_REL")" 1)"

# 14) D-10 SKIPNUL：含 NUL 值在 pairs 侧拒发，注入器按跳过计数、fail-closed 清失效旧值
prep nul <<'F'
#!/bin/sh
printf 'K4\tv4\n'
printf 'SKIPNUL\tK6\n' >&2
echo "pairs 跳过 1 条（读取失败 0／空值 0／非 UTF-8 0／含 NUL 1／键名非法 0），其余条目已输出" >&2
exit 11
F
printf 'K4\nK6\n' > "$H/$STATE_REL"
run
check "14 SKIPNUL rc=11" "$(is "$RC" 11)"
check "14 SKIPNUL 计入跳过" "$(has "K6" "$H/err")"
check "14 SKIPNUL 清失效旧值" "$(has "unsetenv K6" "$H/lc.log")"
check "14 SKIPNUL K4 保留" "$(has "setenv K4" "$H/lc.log")"

# 15) CR 2026-12-23：原文以 b64: 开头的普通值，pairs 已包成 b64:<base64>；注入器只解一层，回得到原文
PB64=$(printf 'b64:SGVsbG8=' | /usr/bin/base64 | /usr/bin/tr -d '\n')
prep b64prefix <<'F'
#!/bin/sh
exit 0
F
printf '#!/bin/sh\nprintf "K1\\tb64:%s\\n"\nexit 0\n' "$PB64" > "$H/.local/bin/secretcli"
chmod +x "$H/.local/bin/secretcli"
cat > "$H/launchctl" <<'LC'
#!/bin/sh
printf '%s %s\n' "$1" "$2" >> "$LC_LOG"
if [ "$1" = setenv ]; then printf '%s' "$3" > "$LC_VAL"; fi
exit 0
LC
chmod +x "$H/launchctl"
run
check "15 b64前缀 rc=0" "$(is "$RC" 0)"
check "15 b64前缀 setenv K1" "$(has '^setenv K1$' "$H/lc.log")"
printf 'b64:SGVsbG8=' > "$H/expect"
cmp -s "$H/expect" "$H/lc.val"; check "15 b64前缀 原文逐字节" "$(is "$?" 0)"

# 16) CR 2026-12-23：b64 解码保留值自带多个尾 LF（PEM 类凭据）
prep b64tail <<'F'
#!/bin/sh
exit 0
F
printf '%s\n' '-----BEGIN TEST KEY-----' 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' 'LINE2' '' > "$H/expect_tail"
TB64=$(/usr/bin/base64 < "$H/expect_tail" | /usr/bin/tr -d '\n')
printf '#!/bin/sh\nprintf "K1\\tb64:%s\\n"\nexit 0\n' "$TB64" > "$H/.local/bin/secretcli"
chmod +x "$H/.local/bin/secretcli"
cat > "$H/launchctl" <<'LC'
#!/bin/sh
printf '%s %s\n' "$1" "$2" >> "$LC_LOG"
if [ "$1" = setenv ]; then printf '%s' "$3" > "$LC_VAL"; fi
exit 0
LC
chmod +x "$H/launchctl"
run
check "16 b64尾LF rc=0" "$(is "$RC" 0)"
cmp -s "$H/expect_tail" "$H/lc.val"; check "16 b64尾LF 逐字节保留" "$(is "$?" 0)"

# 17) CR 2026-12-23：非法 base64 不得误解码，fail-closed 记失败并非 0
prep b64bad <<'F'
#!/bin/sh
printf 'K1\tb64:!!!not-base64!!!\n'
exit 0
F
run
check "17 非法b64 rc=11" "$(is "$RC" 11)"
check "17 非法b64 未注入" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
check "17 非法b64 报键名" "$(has 'b64 还原失败：K1' "$H/err")"

# 17b) CR 2026-12-23：语法合法但解码出 NUL 的 base64，也不得注入
prep b64nul <<'F'
#!/bin/sh
printf 'K1\tb64:AAAA\n'
exit 0
F
run
check "17b b64含NUL rc=11" "$(is "$RC" 11)"
check "17b b64含NUL 未注入" "$(is "$(cnt '^setenv ' "$H/lc.log")" 0)"
check "17b b64含NUL 报键名" "$(has 'b64 还原失败：K1' "$H/err")"

# 18) CR 2026-12-23：旧清单中的键本轮 setenv 失败，仍须保留在 STATE（不能只 continue 丢行）
prep failretain <<'F'
#!/bin/sh
printf 'K9\tv9\nK10\tv10\n'
exit 0
F
printf 'K9\n' > "$H/$STATE_REL"
run
check "18 setenv失败旧键 rc=11" "$(is "$RC" 11)"
check "18 setenv失败旧键 保留K9" "$(has '^K9$' "$H/$STATE_REL")"
check "18 setenv失败旧键 保留K10" "$(has '^K10$' "$H/$STATE_REL")"
check "18 setenv失败旧键 清单=2" "$(is "$(cnt . "$H/$STATE_REL")" 2)"
check "18 setenv失败旧键 未清K9" "$(is "$(cnt '^unsetenv K9' "$H/lc.log")" 0)"

echo "----"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]

