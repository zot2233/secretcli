#!/usr/bin/env python3
"""memory_inject.py — 犯错库（记忆总册 ERRTAG 条目）逐条注入 aisandbox-memory。
口径：注入目标＝独立钥匙串服务 aisandbox-memory；已注入＝该条目 ID 在该服务里存在；
只经 secretctl／secretcli（应用唯一的钥匙串入口），不直连 Security API、不写环境变量、
不动 aisandbox-secrets。

r2 修复（对应第 1 轮验收 RW-09／RW-10／RW-13）：
  - ERRTAG ID 归一化：`.`／`-` → `_`；归一化后撞键的不同 ID ＝显式冲突（rc=3），绝不静默覆盖；
    超过 64 字节的 ID 改「前缀＋短哈希」，所有映射写 stderr（只含 ID，不含正文）；
  - apply 以正文摘要比对：正文变了就覆盖并计 UPDATED，镜像不再永久陈旧；
  - list／get 故障不得折成「0 条已注入」：status／apply／purge 一律非 0 并在 stderr 给诊断；
  - purge 默认先备份（secretcli --service aisandbox-memory export），备份失败不删任何条目；
    实删数输出 PURGED=<n>，有删除失败 rc≠0；--no-backup 显式跳过备份。

用法：memory_inject.py status|apply|purge [--no-backup]
退出码：0 成功；1 部分/全部条目失败；2 用法；3 ERRTAG ID 冲突；6 后端故障；
        8 备份失败；9 记忆总册或后端缺失。
"""
import base64, hashlib, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_LOCAL = os.path.join(HERE, "secretctl")
_LOCAL_WRAPPER = os.path.join(HERE, "secret_store.sh")
_KEY_RE = re.compile(r"^[A-Za-z0-9_]{1,64}$")


def _first_exec(*cands):
    for c in cands:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


# r2 RW-12：多布局回落——仓库同目录 → ~/.local/bin → PATH
BIN = os.environ.get("SECRETMGR_SECRETCTL") or _first_exec(
    _LOCAL,
    os.path.expanduser("~/.local/bin/secretctl")) or _first_exec(
    _LOCAL_WRAPPER,
    os.path.expanduser("~/.local/bin/secretcli"),
    os.path.expanduser("~/.config/aisandbox/secretcli"),
    shutil.which("secretcli")) or os.path.expanduser("~/.local/bin/secretcli")
SVC = "aisandbox-memory"
BOOK = os.environ.get("SECRETMGR_MEMORY_BOOK") or os.path.expanduser("~/.config/aisandbox/memory-book.md")
MARK = re.compile(r"^<!--\s*ERRTAG\s+id=([A-Za-z0-9_.\-]+)")


def wrapper_path():
    """备份用的 secretcli（wrapper）路径；secretctl 二进制本身没有 export 子命令。"""
    return os.environ.get("SECRETMGR_SECRETCLI") or _first_exec(
        _LOCAL_WRAPPER,
        os.path.expanduser("~/.local/bin/secretcli"),
        os.path.expanduser("~/.config/aisandbox/secretcli"),
        shutil.which("secretcli"))


def key_for(raw):
    """ERRTAG ID → 钥匙串键名（[A-Za-z0-9_]，≤64 字节）。"""
    norm = raw.replace(".", "_").replace("-", "_")
    if len(norm) > 64:
        # 超长：保留可读前缀，尾部接原文短哈希，避免截断撞键
        key = norm[:48] + "_" + hashlib.sha256(raw.encode("utf-8")).hexdigest()[:12]
    else:
        key = norm
    if not _KEY_RE.match(key):
        raise ValueError(f"无法映射为合法键名：{raw}")
    return key


def entries():
    """解析记忆总册；返回 {键名: 正文}。冲突显式 rc=3，映射写 stderr。"""
    if not os.path.exists(BOOK):
        print(f"记忆总册不存在：{BOOK}（用 SECRETMGR_MEMORY_BOOK 指定）", file=sys.stderr)
        sys.exit(9)
    cur, buf, out = None, [], []
    with open(BOOK, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            m = MARK.match(line)
            if m:
                if cur:
                    out.append((cur, "".join(buf)))
                cur, buf = m.group(1), [line]
            elif cur is not None:
                buf.append(line)
    if cur:
        out.append((cur, "".join(buf)))
    # 同一 ID 取最后一次出现（最新订正版）
    last, order = {}, []
    for raw, body in out:
        if raw not in last:
            order.append(raw)
        last[raw] = body
    mapping, by_key, conflicts = {}, {}, []
    for raw in order:
        try:
            key = key_for(raw)
        except ValueError as e:
            print(str(e), file=sys.stderr)
            sys.exit(4)
        mapping[raw] = key
        if key in by_key and by_key[key] != raw:
            conflicts.append((raw, by_key[key], key))
        else:
            by_key[key] = raw
    if conflicts:
        for a, b, key in conflicts:
            print(f"ERRTAG 冲突：id={a} 与 id={b} 归一化后同为键 {key}；请先改 ID，未写入任何条目",
                  file=sys.stderr)
        sys.exit(3)
    for raw in order:
        if mapping[raw] != raw:
            print(f"ERRTAG 映射：id={raw} → 键 {mapping[raw]}", file=sys.stderr)
    return {mapping[r]: last[r] for r in order}


def existing():
    """列举已注入键；返回 (集合, rc, 诊断)。rc≠0 时调用方必须非 0 结束，不得折成空集。"""
    try:
        r = subprocess.run([BIN, "--service", SVC, "list"], capture_output=True, text=True, timeout=120)
    except Exception as e:
        return set(), 6, f"后端列举异常：{type(e).__name__}"
    if r.returncode != 0:
        diag = [x for x in (r.stderr or "").strip().splitlines() if x.strip()]
        return set(), r.returncode, (diag[-1] if diag else "无诊断输出")
    return set(x for x in r.stdout.splitlines() if x.strip()), 0, ""


def get_value(key):
    """取已注入值（base64 单行）。返回 (值, rc)。"""
    try:
        r = subprocess.run([BIN, "--service", SVC, "get", key], capture_output=True, text=True, timeout=120)
    except Exception:
        return None, 6
    if r.returncode != 0:
        return None, r.returncode
    return r.stdout.rstrip("\n"), 0


def _digest(s):
    return hashlib.sha256(s.encode("ascii", "replace")).hexdigest()


def _set(key, payload, td):
    p = os.path.join(td, "payload.txt")
    with open(p, "w", encoding="utf-8") as f:
        f.write(payload)
    try:
        r = subprocess.run([BIN, "--service", SVC, "set", key, "--stdin-file", p],
                           capture_output=True, timeout=120)
        return r.returncode
    finally:
        try:
            os.unlink(p)
        except OSError:
            pass


def cmd_status(e):
    have, rc, diag = existing()
    if rc != 0:
        print(f"列举失败（rc={rc}）：{diag}；无法确认已注入条数", file=sys.stderr)
        return rc
    print(f"TOTAL={len(e)} INJECTED={len(set(e) & have)}")
    return 0


def cmd_apply(e):
    have, rc, diag = existing()
    if rc != 0:
        print(f"列举失败（rc={rc}）：{diag}；未写入任何条目", file=sys.stderr)
        return rc
    add = upd = skip = fail = 0
    with tempfile.TemporaryDirectory(prefix="mgr-mem.") as td:
        os.chmod(td, 0o700)
        for k, v in sorted(e.items()):
            # secretctl set 拒收含换行的值（rc=3）→ 逐条 base64 成单行存放，
            # 还原：secretctl --service aisandbox-memory get <ID> | base64 -d
            payload = base64.b64encode(v.encode("utf-8")).decode("ascii")
            if k in have:
                cur, grc = get_value(k)
                if grc != 0:
                    fail += 1
                    print(f"读取失败：{k} rc={grc}", file=sys.stderr)
                    continue
                if _digest(cur) == _digest(payload):
                    skip += 1
                    continue
            r = _set(k, payload, td)
            if r == 0:
                if k in have:
                    upd += 1
                else:
                    add += 1
            else:
                fail += 1
                print(f"注入失败：{k} rc={r}", file=sys.stderr)
    have2, rc2, diag2 = existing()
    if rc2 != 0:
        print(f"最终列举失败（rc={rc2}）：{diag2}", file=sys.stderr)
        return rc2
    print(f"TOTAL={len(e)} INJECTED={len(set(e) & have2)} ADDED={add} UPDATED={upd} "
          f"SKIPPED={skip} FAILED={fail}")
    return 0 if fail == 0 else 1


def cmd_purge(no_backup):
    have, rc, diag = existing()
    if rc != 0:
        print(f"列举失败（rc={rc}）：{diag}；未删除任何条目", file=sys.stderr)
        return rc
    if not have:
        print("PURGED=0 FAILED=0")
        return 0
    if not no_backup:
        wrapper = wrapper_path()
        if not wrapper:
            print("找不到 secretcli（无法备份）；已中止，确认可弃时用 --no-backup", file=sys.stderr)
            return 9
        try:
            r = subprocess.run([wrapper, "--service", SVC, "export"],
                               capture_output=True, text=True, timeout=600)
        except Exception as e:
            print(f"备份异常：{type(e).__name__}；未删除任何条目", file=sys.stderr)
            return 8
        if r.returncode != 0:
            msg = [x for x in (r.stderr or "").strip().splitlines() if x.strip()]
            print(f"备份失败（rc={r.returncode}），未删除任何条目"
                  f"{'：' + msg[-1] if msg else ''}；确认可弃时用 --no-backup", file=sys.stderr)
            return 8
        print(f"备份完成：service={SVC}", file=sys.stderr)
    ok = fail = 0
    for k in sorted(have):
        try:
            r = subprocess.run([BIN, "--service", SVC, "delete", k], capture_output=True, timeout=120)
            drc = r.returncode
        except Exception:
            drc = 6
        if drc == 0:
            ok += 1
        else:
            fail += 1
            print(f"删除失败：{k} rc={drc}", file=sys.stderr)
    print(f"PURGED={ok} FAILED={fail}")
    return 0 if fail == 0 else 1


def main():
    args = [a for a in sys.argv[1:]]
    no_backup = "--no-backup" in args
    args = [a for a in args if a != "--no-backup"]
    cmd = (args[0] if args else "status").lstrip("-")
    if cmd not in ("status", "apply", "purge"):
        print("用法：memory_inject.py status|apply|purge [--no-backup]", file=sys.stderr)
        return 2
    if not BIN or not os.access(BIN, os.X_OK):
        print("缺少后端 secretctl／secretcli（用 SECRETMGR_SECRETCTL 指定）", file=sys.stderr)
        return 9
    if cmd == "purge":
        return cmd_purge(no_backup)
    e = entries()
    if cmd == "status":
        return cmd_status(e)
    return cmd_apply(e)


if __name__ == "__main__":
    sys.exit(main())
