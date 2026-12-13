#!/usr/bin/env python3
"""memory_inject.py — 犯错库（记忆总册 ERRTAG 条目）逐条注入 aisandbox-memory。
口径：注入目标＝独立钥匙串服务 aisandbox-memory；已注入＝该条目 ID 在该服务里存在；
只经 secretctl（应用唯一的钥匙串入口），不直连 Security API、不写环境变量、不动 aisandbox-secrets。
用法：memory_inject.py status|apply|purge
"""
import base64, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_LOCAL = os.path.join(HERE, "secretctl")
BIN = os.environ.get("SECRETMGR_SECRETCTL") or (
    _LOCAL if os.path.exists(_LOCAL) else os.path.expanduser("~/.local/bin/secretcli"))
SVC = "aisandbox-memory"
BOOK = os.environ.get("SECRETMGR_MEMORY_BOOK") or os.path.expanduser("~/.config/aisandbox/memory-book.md")
MARK = re.compile(r"^<!--\s*ERRTAG\s+id=([A-Za-z0-9_.\-]+)")


def entries():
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
                cur, buf = m.group(1).replace("-", "_"), [line]
            elif cur is not None:
                buf.append(line)
    if cur:
        out.append((cur, "".join(buf)))
    # 同 id 取最后一次出现（最新订正版），并保证 ID 唯一
    d = {}
    for k, v in out:
        d[k] = v
    return d


def existing():
    try:
        r = subprocess.run([BIN, "--service", SVC, "list"], capture_output=True, text=True, timeout=120)
        return set(x for x in r.stdout.splitlines() if x.strip())
    except Exception:
        return set()


def main():
    cmd = (sys.argv[1] if len(sys.argv) > 1 else "status").lstrip("-")
    e = entries()
    if cmd == "status":
        have = existing()
        print(f"TOTAL={len(e)} INJECTED={len(set(e) & have)}")
        return 0
    if cmd == "purge":
        for k in sorted(existing()):
            subprocess.run([BIN, "--service", SVC, "delete", k], capture_output=True, timeout=60)
        print(f"PURGED=1 INJECTED={len(existing())}")
        return 0
    if cmd == "apply":
        have = existing()
        add = skip = fail = 0
        with tempfile.TemporaryDirectory(prefix="mgr-mem.") as td:
            os.chmod(td, 0o700)
            for k, v in sorted(e.items()):
                if k in have:
                    skip += 1
                    continue
                p = os.path.join(td, k + ".txt")
                # secretctl set 拒收含换行的值（rc=3）→ 逐条 base64 成单行存放，
                # 还原：secretctl --service aisandbox-memory get <ID> | base64 -d
                with open(p, "w", encoding="utf-8") as f:
                    f.write(base64.b64encode(v.encode("utf-8")).decode("ascii"))
                r = subprocess.run([BIN, "--service", SVC, "set", k, "--stdin-file", p],
                                   capture_output=True, timeout=120)
                os.unlink(p)
                if r.returncode == 0:
                    add += 1
                else:
                    fail += 1
                    print(f"注入失败：{k} rc={r.returncode}", file=sys.stderr)
        print(f"TOTAL={len(e)} INJECTED={len(set(e) & existing())} ADDED={add} SKIPPED={skip} FAILED={fail}")
        return 0 if fail == 0 else 1
    print("用法：memory_inject.py status|apply|purge", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
