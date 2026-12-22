#!/usr/bin/env python3
"""memory_inject.py — 犯错库（记忆总册 ERRTAG 条目）逐条注入 aisandbox-memory。
口径：注入目标＝独立钥匙串服务 aisandbox-memory；已注入＝该条目 ID 在该服务里存在；
只经 secretctl（应用唯一的钥匙串入口），不直连 Security API、不写环境变量、不动 aisandbox-secrets。
用法：memory_inject.py status|apply|purge

2026-12-16（R-4 / R-6）：
  - existing() 返回 (集合, rc, 诊断)，列举故障不再折成「空集」——status/purge 故障非 0；
  - apply 按「正文 sha256」比对：已存在但正文变化即覆盖并计 UPDATED（旧版永不更新）；
  - purge 只报实际删除数 PURGED=<n>，失败列键名（不含值）并 rc=1；
  - ERRTAG id 归一化：`.`/`-`→`_`，超 64 字节改为「前缀＋短哈希」，不再必然注入失败。
2026-12-19（S-6 / S-7）：
  - entries() 检测归一化碰撞（A.B 与 A-B 都落到 A_B）：后来者改用「前缀_+sha256(raw)[:8]」，
    不再静默丢条，并打印「id 碰撞：… → 已分离为 …」；
  - purge 默认只删「记忆总册当前派生出的键」（have ∩ entries），非托管键只告警不删；
    确需清空整个 aisandbox-memory 服务须显式 `purge --all`（--no-backup，不可恢复）。
2026-12-23（CR）：先解析命令与 --all；`purge --all` 不依赖记忆总册存在（逃生门），
  默认 status/apply/purge 仍要求总册可读（缺失返回 9）。
"""
import base64, hashlib, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_LOCAL = os.path.join(HERE, "secretctl")
BIN = os.environ.get("SECRETMGR_SECRETCTL") or (
    _LOCAL if os.path.exists(_LOCAL) else os.path.expanduser("~/.local/bin/secretcli"))
SVC = "aisandbox-memory"
BOOK = os.environ.get("SECRETMGR_MEMORY_BOOK") or os.path.expanduser("~/.config/aisandbox/memory-book.md")
MARK = re.compile(r"^<!--\s*ERRTAG\s+id=([A-Za-z0-9_.\-]+)")
KEYMAX = 64


def norm_key(raw):
    """ERRTAG id → 钥匙串键名。`.`/`-` 归一为 `_`；超 64 字节改「前缀(55) + _ + id 的 sha256 前 8」。"""
    k = raw.replace("-", "_").replace(".", "_")
    if len(k.encode("utf-8")) > KEYMAX:
        h = hashlib.sha256(raw.encode("utf-8")).hexdigest()[:8]
        k = k[:KEYMAX - 9] + "_" + h
    return k


def valid_key(k):
    """与 secretctl.swift 的 isValidKey 同口径：仅 [A-Za-z0-9_]，1-64 字节。"""
    if not 0 < len(k.encode("utf-8")) <= KEYMAX:
        return False
    return all(c.isascii() and (c.isalnum() or c == "_") for c in k)


def entries():
    if not os.path.exists(BOOK):
        print(f"记忆总册不存在：{BOOK}（用 SECRETMGR_MEMORY_BOOK 指定）", file=sys.stderr)
        sys.exit(9)
    cur, buf, out = None, [], []
    raw_to_key = {}     # 原始 ERRTAG id → 分配后的键名（同一 raw 重复出现仍取同键、后者覆盖正文）
    key_owner = {}      # 键名 → 原始 id（碰撞检测）

    def alloc_key(raw):
        if raw in raw_to_key:
            return raw_to_key[raw]
        k = norm_key(raw)
        if k in key_owner and key_owner[k] != raw:
            base = k
            h = hashlib.sha256(raw.encode("utf-8")).hexdigest()
            cand = ""
            for n in (8, 16, 24):
                suffix = "_" + h[:n]
                cand = base[:KEYMAX - len(suffix)] + suffix
                if cand not in key_owner:
                    break
            else:
                n = 1
                while True:
                    suffix = "_" + h[:8] + str(n)
                    cand = base[:KEYMAX - len(suffix)] + suffix
                    if cand not in key_owner:
                        break
                    n += 1
            print(f"id 碰撞：{key_owner[k]} 与 {raw} → 已分离为 {base} / {cand}", file=sys.stderr)
            k = cand
        key_owner[k] = raw
        raw_to_key[raw] = k
        return k

    with open(BOOK, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            m = MARK.match(line)
            if m:
                if cur:
                    out.append((cur, "".join(buf)))
                raw = m.group(1)
                first = raw not in raw_to_key
                k = alloc_key(raw)
                # 只报键名，不含正文（R-6）
                if first and k != raw:
                    print(f"归一化条目 ID：{raw} → {k}", file=sys.stderr)
                cur, buf = k, [line]
            elif cur is not None:
                buf.append(line)
    if cur:
        out.append((cur, "".join(buf)))
    # 同 id 取最后一次出现（最新订正版）；碰撞 id 已由 alloc_key 分配不同键，不再互相覆盖
    d = {}
    for k, v in out:
        d[k] = v
    return d


def _run(args, timeout=120):
    """只经 secretctl 访问钥匙串；异常折成 rc=6 + 可读诊断，不向调用方抛栈。"""
    try:
        r = subprocess.run([BIN, "--service", SVC] + args, capture_output=True, text=True, timeout=timeout)
        return r
    except Exception as ex:  # noqa: BLE001 — 统一折成「无法确认」
        return subprocess.CompletedProcess(args, 6, "", f"调用失败：{ex}")


def existing():
    """返回 (已注入键集合, rc, 诊断)。rc≠0 表示无法确认状态，调用方不得当作「空集」。"""
    r = _run(["list"])
    if r.returncode != 0:
        return set(), r.returncode, (r.stderr.strip() or f"rc={r.returncode}")
    return set(x.strip() for x in r.stdout.splitlines() if x.strip()), 0, ""


def get_value(k):
    """取回已存值（去掉后端追加的 1 个协议尾 LF）；返回 (文本, rc, 诊断)。"""
    r = _run(["get", k])
    if r.returncode != 0:
        return None, r.returncode, (r.stderr.strip() or f"rc={r.returncode}")
    v = r.stdout
    if v.endswith("\n"):
        v = v[:-1]
    return v, 0, ""


def delete_key(k):
    """清掉注入镜像条目。

    必须带 `--no-backup`：`aisandbox-memory` 只是记忆总册的派生态，源件是
    `~/.config/aisandbox/memory-book.md`，无需再为每条做全库 age 备份。
    否则当 BIN 回落到 `~/.local/bin/secretcli`（wrapper，删除默认先备份）时，
    purge 会逐条触发全库导出备份：无 age 时 delete 直接 rc=8、一条也删不掉，
    有 age 时每条 purge 都产出一份全库归档。

    必须带 `--no-inject`（2026-12-17 D-1）：memory 是派生态，删除时不应清 launchd
    环境里同名的公共变量（wrapper 原 rc=0 分支会无条件 unsetenv）。

    `--no-backup` / `--no-inject` 由 wrapper（secret_store.sh）识别；若 BIN 是同目录
    裸 secretctl，二者作为尾部参数被安全忽略（secretctl.swift delete 只取 rest.first），
    两种布局都成立。
    """
    r = _run(["delete", k, "--no-backup", "--no-inject"], timeout=60)
    return r.returncode


def content_digest(b64text):
    """正文摘要：base64 解码后取 sha256；解不开则按原始文本取（旧格式也不会被当成一致）。"""
    try:
        raw = base64.b64decode(b64text, validate=True)
    except Exception:  # noqa: BLE001
        raw = b64text.encode("utf-8", "replace")
    return hashlib.sha256(raw).hexdigest()


def set_value(k, text, td):
    p = os.path.join(td, k + ".txt")
    # memory 镜像统一 base64 成单行存放（正文可含 LF/CR；secretctl set 仅拒 NUL，rc=3），
    # 还原：secretctl --service aisandbox-memory get <ID> | base64 -d
    with open(p, "w", encoding="utf-8") as f:
        f.write(base64.b64encode(text.encode("utf-8")).decode("ascii"))
    try:
        return _run(["set", k, "--stdin-file", p, "--no-inject"]).returncode
    finally:
        try:
            os.unlink(p)
        except OSError:
            pass


def main():
    cmd = (sys.argv[1] if len(sys.argv) > 1 else "status").lstrip("-")
    if cmd not in ("status", "apply", "purge"):
        print("用法：memory_inject.py status|apply|purge", file=sys.stderr)
        return 2
    purge_all = cmd == "purge" and "--all" in sys.argv[2:]
    # CR 2026-12-23：purge --all 是清空整个服务的逃生门，不读取/不要求记忆总册存在；
    # 默认 status/apply/purge 仍需先解析总册（缺失即 entries() rc=9）。
    e = {} if purge_all else entries()
    if cmd == "status":
        have, rc, err = existing()
        if rc != 0:
            print(f"无法确认已注入状态（list rc={rc}）：{err}", file=sys.stderr)
            return 6
        print(f"TOTAL={len(e)} INJECTED={len(set(e) & have)}")
        return 0
    if cmd == "purge":
        have, rc, err = existing()
        if rc != 0:
            print(f"无法确认已注入状态（list rc={rc}），未删除任何条目：{err}", file=sys.stderr)
            return 6
        managed = set(e)
        if purge_all:
            targets = sorted(have)
            print("purge --all：删除 aisandbox-memory 服务全部键（--no-backup，不可恢复）",
                  file=sys.stderr)
        else:
            targets = sorted(have & managed)
            unmanaged = sorted(have - managed)
            if unmanaged:
                print(f"非托管键 {len(unmanaged)} 个，未处理：{' '.join(unmanaged)}",
                      file=sys.stderr)
        purged = 0
        failed = []
        for k in targets:
            drc = delete_key(k)
            if drc == 0:
                purged += 1
            elif drc == 7:
                pass   # 本就不存在：不计入删除数，也不算失败
            else:
                failed.append((k, drc))
        have2, rc2, err2 = existing()
        if rc2 != 0:
            print(f"删除后复核失败（list rc={rc2}）：{err2}", file=sys.stderr)
            return 6
        print(f"PURGED={purged} INJECTED={len(have2)}")
        if failed:
            names = " ".join(f"{k}(rc={r})" for k, r in failed)
            print(f"删除失败的键（只有键名，不含值）：{names}", file=sys.stderr)
            return 1
        return 0
    if cmd == "apply":
        have, rc, err = existing()
        if rc != 0:
            print(f"无法确认已注入状态（list rc={rc}），未做任何写入：{err}", file=sys.stderr)
            return 6
        add = upd = skip = fail = 0
        with tempfile.TemporaryDirectory(prefix="mgr-mem.") as td:
            os.chmod(td, 0o700)
            for k, v in sorted(e.items()):
                if not valid_key(k):
                    fail += 1
                    print(f"注入失败：{k}（键名无法归一化，只报键名）", file=sys.stderr)
                    continue
                want = content_digest(base64.b64encode(v.encode("utf-8")).decode("ascii"))
                if k in have:
                    cur, grc, _ = get_value(k)
                    if grc != 0:
                        fail += 1
                        print(f"注入失败：{k} rc={grc}（回读失败，无法比对正文）", file=sys.stderr)
                        continue
                    if content_digest(cur) == want:
                        skip += 1
                        continue
                    wrc = set_value(k, v, td)
                    if wrc == 0:
                        upd += 1
                    else:
                        fail += 1
                        print(f"更新失败：{k} rc={wrc}", file=sys.stderr)
                    continue
                wrc = set_value(k, v, td)
                if wrc == 0:
                    add += 1
                else:
                    fail += 1
                    print(f"注入失败：{k} rc={wrc}", file=sys.stderr)
        have2, rc2, err2 = existing()
        injected = len(set(e) & have2) if rc2 == 0 else -1
        print(f"TOTAL={len(e)} INJECTED={injected} ADDED={add} UPDATED={upd} SKIPPED={skip} FAILED={fail}")
        if rc2 != 0:
            print(f"注入后复核失败（list rc={rc2}）：{err2}", file=sys.stderr)
            return 6
        return 0 if fail == 0 else 1
    print("用法：memory_inject.py status|apply|purge", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
