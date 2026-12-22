#!/usr/bin/env python3
"""secretcli 存储/传输协议端到端回归（2026-12-23）

临时 HOME + 假 secretctl 后端 + 假 launchctl + 修复后的 secret_store.sh / inject_env.sh。
不接触真实钥匙串、launchd 或密钥值。
运行：python3 tools/secrets-editor/protocol_e2e.py [--wrapper PATH]
"""
import argparse
import base64
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

from selftest import Harness, HERE

INJECT_SRC = HERE.parent / "env-inject" / "inject_env.sh"
EXPORT_SRC = HERE / "export_secrets.sh"
# 可由 --inject/--export/--mcp-server 覆盖为实际部署副本（临时 HOME 下仍脱敏、假后端）
OVERRIDE = {"inject": None, "export": None, "mcp": None}
SERVICE = "aisandbox-secrets.v2"
PASS = 0
FAIL = 0


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"PASS {name}")
    else:
        FAIL += 1
        print(f"FAIL {name}" + (f" — {detail}" if detail else ""))


def prepare(base, name, wrapper_src):
    h = Harness(base, name)
    wrapper_dst = h.app / "secret_store.sh"
    shutil.copy2(wrapper_src, wrapper_dst)
    shutil.copy2(OVERRIDE["inject"] or INJECT_SRC, h.app / "inject_env.sh")
    shutil.copy2(OVERRIDE["export"] or EXPORT_SRC, h.app / "export_secrets.sh")
    txt = wrapper_dst.read_text(encoding="utf-8")
    if "PIN_SHA256" in txt:
        fake_sha = hashlib.sha256((h.app / "secretctl").read_bytes()).hexdigest()
        txt = re.sub(r'PIN_SHA256="[0-9a-f]{64}"', f'PIN_SHA256="{fake_sha}"', txt)
        wrapper_dst.write_text(txt, encoding="utf-8")
    wrapper_dst.chmod(0o700)
    cli = h.home / ".local/bin/secretcli"
    cli.parent.mkdir(parents=True, exist_ok=True)
    cli.write_text('#!/bin/sh\nexec /bin/sh "' + str(wrapper_dst) + '" "$@"\n', encoding="utf-8")
    cli.chmod(0o700)
    return h


def clear_lc(h):
    h.lc_log.write_bytes(b"")
    for p in h.lc_vals.iterdir():
        if p.is_file():
            p.unlink()


def lc_value(h, key):
    p = h.lc_vals / key
    return p.read_bytes() if p.is_file() else None


def test_roundtrip(base, wrapper_src):
    h = prepare(base, "e2e_roundtrip", wrapper_src)
    cases = [
        ("E2E_PLAIN", b"plain-value-123"),
        ("E2E_LF", b"line1\nline2"),
        ("E2E_CRLF", b"line1\r\nline2"),
        ("E2E_B64", b"b64:SGVsbG8="),
        ("E2E_B64_LF", b"b64:line1\nline2"),
    ]
    for key, val in cases:
        r = h.run_sh("secret_store.sh", ["set", key], stdin=val)
        check(f"E2E set {key} rc=0", r.returncode == 0,
              r.stderr.decode("utf-8", "replace")[:300])
        stored = h.db / SERVICE / key
        expect_stored = val
        if b"\n" in val or b"\r" in val or val.startswith(b"b64:"):
            expect_stored = b"b64:" + base64.b64encode(val)
        check(f"E2E set {key} 存储层单层编码",
              stored.is_file() and stored.read_bytes() == expect_stored,
              f"stored={stored.read_bytes()[:60] if stored.is_file() else None!r}")
        r = h.run_sh("secret_store.sh", ["get", key])
        check(f"E2E get {key} 解码原文",
              r.returncode == 0 and r.stdout == val + b"\n",
              f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
    r = h.run_sh("secret_store.sh", ["lens"])
    check("E2E lens rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace")[:300])
    for key, val in cases:
        check(f"E2E lens {key} 原值字节数", f"{key}\t{len(val)}\n".encode() in r.stdout,
              r.stdout.decode("utf-8", "replace")[:500])
    clear_lc(h)
    r = h.run_sh("inject_env.sh", [], env_extra={"AISANDBOX_KCH_SERVICE": SERVICE})
    check("E2E inject_env rc=0", r.returncode == 0,
          f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:300]}")
    log = h.lc_log.read_bytes()
    for key, val in cases:
        got = lc_value(h, key)
        check(f"E2E setenv {key} 原字节（非 b64 包装）", got == val,
              f"got={got!r} want={val!r}")
        check(f"E2E setenv 记录 {key}", f"setenv {key}".encode() in log,
              log.decode("utf-8", "replace")[:400])


def test_nul_and_invalid(base, wrapper_src):
    h = prepare(base, "e2e_nul", wrapper_src)
    r = h.run_sh("secret_store.sh", ["set", "E2E_NUL"], stdin=b"abc\x00def")
    check("E2E set 含 NUL rc=3", r.returncode == 3, f"rc={r.returncode}")
    check("E2E set 含 NUL 未入库", not (h.db / SERVICE / "E2E_NUL").exists())
    check("E2E set 含 NUL 报错含 NUL", "NUL" in r.stderr.decode("utf-8", "replace"))

    hb = prepare(base, "e2e_bad", wrapper_src)
    cli = hb.home / ".local/bin/secretcli"
    cli.write_text("""#!/bin/sh
case "$1" in
  pairs)
    printf 'GOOD_KEY\tplain-good\n'
    printf 'BAD_B64\tb64:!!!not-canonical!!!\n'
    printf 'BAD_NUL\tb64:AAAA\n'
    printf 'BAD_NOPAD\tb64:YQ\n'
    printf 'BAD_NONCANON\tb64:YR==\n'
    printf 'BAD_EMPTY\tb64:\n'
    exit 0 ;;
  *) exit 0 ;;
esac
""", encoding="utf-8")
    cli.chmod(0o700)
    clear_lc(hb)
    r = hb.run_sh("inject_env.sh", [], env_extra={"AISANDBOX_KCH_SERVICE": SERVICE})
    check("E2E 注入器非法 b64 rc=11", r.returncode == 11, f"rc={r.returncode}")
    err = r.stderr.decode("utf-8", "replace")
    for key in ("BAD_B64", "BAD_NUL", "BAD_NOPAD", "BAD_NONCANON", "BAD_EMPTY"):
        check(f"E2E 注入器非法 b64 未 setenv {key}", lc_value(hb, key) is None)
        check(f"E2E 注入器报 b64 还原失败 {key}", f"b64 还原失败：{key}" in err, err[:600])
    check("E2E 注入器仍注入合法值", lc_value(hb, "GOOD_KEY") == b"plain-good",
          repr(lc_value(hb, "GOOD_KEY")))

    hs = prepare(base, "e2e_badstore", wrapper_src)
    bad_cases = [
        ("BAD_ALPHABET", b"b64:!!!not-canonical!!!"),
        ("BAD_B64_NUL", b"b64:AAAA"),
        ("BAD_B64_NOPAD", b"b64:YQ"),
        ("BAD_B64_NONCANON", b"b64:YR=="),
        ("BAD_B64_EMPTY", b"b64:"),
    ]
    for key, raw_val in bad_cases:
        hs.put(SERVICE, key, raw_val)
        rr = hs.run_sh("secret_store.sh", ["get", key])
        check(f"E2E wrapper 拒绝非法存储 b64 {key}",
              rr.returncode != 0 and rr.stdout == b"",
              f"rc={rr.returncode} out={rr.stdout!r} err={rr.stderr!r}")
    rr = hs.run_sh("secret_store.sh", ["get", "BAD_B64_NOPAD"])
    check("E2E wrapper b64:YQ 非零且无 stdout", rr.returncode == 6 and rr.stdout == b"",
          f"rc={rr.returncode} out={rr.stdout!r}")
    rr = hs.run_sh("secret_store.sh", ["get", "BAD_B64_NONCANON"])
    check("E2E wrapper 非 canonical b64 rc=6", rr.returncode == 6 and rr.stdout == b"",
          f"rc={rr.returncode} out={rr.stdout!r}")
    rr = hs.run_sh("secret_store.sh", ["get", "BAD_B64_NUL"])
    check("E2E wrapper 解码 NUL rc=6", rr.returncode == 6 and rr.stdout == b"",
          f"rc={rr.returncode} out={rr.stdout!r}")
    rr = hs.run_sh("secret_store.sh", ["lens"])
    check("E2E lens 拒绝非法存储 b64", rr.returncode == 7 and all(
        f"{k}\t".encode() not in rr.stdout for k, _ in bad_cases),
        f"rc={rr.returncode} out={rr.stdout!r}")
    hs.put(SERVICE, "OK_B64", b"b64:YQ==")
    rr = hs.run_sh("secret_store.sh", ["get", "OK_B64"])
    check("E2E wrapper 合法 canonical b64 get 还原 a",
          rr.returncode == 0 and rr.stdout == b"a\n",
          f"rc={rr.returncode} out={rr.stdout!r}")


def test_failfile(base, wrapper_src):
    h = prepare(base, "e2e_failfile", wrapper_src)
    h.put(SERVICE, "FAIL_KEY", b"fail-value")
    h.put(SERVICE, "OK_KEY", b"ok-value")
    h12 = hashlib.sha256((SERVICE + ":").encode()).hexdigest()[:12]
    state = h.home / ".config/aisandbox" / f".injected_keys.{h12}"
    state.write_text("FAIL_KEY\nOK_KEY\n", encoding="utf-8")
    state.chmod(0o600)
    r = h.run_sh("inject_env.sh", [],
                 env_extra={"AISANDBOX_KCH_SERVICE": SERVICE, "FAKE_LAUNCHCTL_FAIL": "FAIL_KEY"})
    check("E2E FAILFILE 首轮 rc=11", r.returncode == 11, f"rc={r.returncode}")
    kept = state.read_text(encoding="utf-8").splitlines()
    check("E2E FAILFILE 保留 FAIL_KEY", "FAIL_KEY" in kept, repr(kept))
    check("E2E FAILFILE 保留 OK_KEY", "OK_KEY" in kept, repr(kept))
    check("E2E FAILFILE 成功键注入", lc_value(h, "OK_KEY") == b"ok-value")
    check("E2E FAILFILE 失败键无 setenv 值", lc_value(h, "FAIL_KEY") is None)
    check("E2E FAILFILE 记录失败调用", b"setenv FAIL_KEY" in h.lc_log.read_bytes())

    (h.db / SERVICE / "FAIL_KEY").unlink()
    clear_lc(h)
    r = h.run_sh("inject_env.sh", [], env_extra={"AISANDBOX_KCH_SERVICE": SERVICE})
    check("E2E FAILFILE 次轮 rc=0", r.returncode == 0, f"rc={r.returncode} err={r.stderr!r}")
    check("E2E FAILFILE 次轮 unsetenv 旧键", b"unsetenv FAIL_KEY" in h.lc_log.read_bytes())
    check("E2E FAILFILE 次轮清出 STATE",
          "FAIL_KEY" not in state.read_text(encoding="utf-8").splitlines())
    check("E2E FAILFILE 次轮保留正常键", lc_value(h, "OK_KEY") == b"ok-value")


def test_delete_unregistered(base, wrapper_src):
    h = prepare(base, "e2e_delete", wrapper_src)
    h.put(SERVICE, "UNREG_KEY", b"x")
    clear_lc(h)
    r = h.run_sh("secret_store.sh", ["delete", "UNREG_KEY", "--no-backup"])
    check("E2E 未登记删除 rc=0", r.returncode == 0,
          f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:200]}")
    check("E2E 未登记删除 库键消失", not (h.db / SERVICE / "UNREG_KEY").exists())
    check("E2E 未登记删除 未 unsetenv", b"unsetenv UNREG_KEY" not in h.lc_log.read_bytes(),
          h.lc_log.read_bytes().decode("utf-8", "replace"))


def test_w667_raw_trailing(base, wrapper_src):
    h = prepare(base, "e2e_w667", wrapper_src)
    cases = [
        ("E2E_TRAIL_SINGLE", b"single-line\n", b"single-line"),
        ("E2E_TRAIL_CR", b"single-line\r", b"single-line"),
        ("E2E_TRAIL_CRLF", b"single-line\r\n", b"single-line"),
        ("E2E_TRAIL_MULTI", b"line1\nline2\n", b"line1\nline2\n"),
        ("E2E_TRAIL_MULTI2", b"line1\nline2\n\n", b"line1\nline2\n\n"),
        ("E2E_TRAIL_CRLF_MULTI", b"line1\r\nline2\r\n", b"line1\r\nline2\r\n"),
    ]
    for key, raw_in, expected in cases:
        r = h.run_sh("secret_store.sh", ["set", key], stdin=raw_in)
        check(f"W667 set {key} rc=0", r.returncode == 0,
              f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:200]}")
        stored = h.db / SERVICE / key
        should_enc = b"\n" in expected or b"\r" in expected or expected.startswith(b"b64:")
        exp_store = (b"b64:" + base64.b64encode(expected)) if should_enc else expected
        check(f"W667 {key} 存储层编码正确",
              stored.is_file() and stored.read_bytes() == exp_store,
              f"got={stored.read_bytes()[:60] if stored.is_file() else None!r}")
        r = h.run_sh("secret_store.sh", ["get", key, "--raw"])
        check(f"W667 {key} get --raw 原字节",
              r.returncode == 0 and r.stdout == expected,
              f"rc={r.returncode} out={r.stdout!r} want={expected!r}")
        r = h.run_sh("secret_store.sh", ["get", key])
        check(f"W667 {key} get 默认加 1 LF",
              r.returncode == 0 and r.stdout == expected + b"\n",
              f"rc={r.returncode} out={r.stdout!r}")
    r = h.run_sh("secret_store.sh", ["lens"])
    check("W667 lens rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace")[:200])
    for key, _raw_in, expected in cases:
        check(f"W667 lens {key} 原值字节数",
              f"{key}\t{len(expected)}\n".encode() in r.stdout,
              r.stdout.decode("utf-8", "replace")[:500])
    for only in (b"\n", b"\r\n", b"\n\n"):
        r = h.run_sh("secret_store.sh", ["set", "E2E_ONLY_NL"], stdin=only)
        check(f"W667 仅换行输入 rc=5 ({only!r})", r.returncode == 5, f"rc={r.returncode}")
        check("W667 仅换行输入未入库", not (h.db / SERVICE / "E2E_ONLY_NL").exists())
    clear_lc(h)
    r = h.run_sh("inject_env.sh", [], env_extra={"AISANDBOX_KCH_SERVICE": SERVICE})
    check("W667 注入 rc=0", r.returncode == 0,
          f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:300]}")
    for key, _raw_in, expected in cases:
        check(f"W667 setenv {key} 原字节", lc_value(h, key) == expected,
              f"got={lc_value(h, key)!r} want={expected!r}")


def test_delete_backup_same_source(base, wrapper_src):
    h = prepare(base, "e2e_delete_backup", wrapper_src)
    h.put(SERVICE, "BK_KEY", b"backup-me")
    out_a = h.home / "exports-default"
    r = h.run_sh("secret_store.sh", ["delete", "BK_KEY"],
                 env_extra={"AISANDBOX_EXPORT_DIR": str(out_a)})
    check("删除前备份 默认服务 rc=0", r.returncode == 0,
          r.stderr.decode("utf-8", "replace")[:300])
    backups = sorted(out_a.glob("backup-*.env.age"))
    check("删除前备份 默认服务生成归档", len(backups) == 1, str(backups))
    if backups:
        data = backups[0].read_bytes()
        check("删除前备份 默认服务归档含被删键",
              b"BK_KEY='" in data and b"backup-me" in data, data[:300].decode("utf-8", "replace"))
    check("删除前备份 默认服务键已删", h.keys(SERVICE) == [])

    other = "aisandbox-other"
    h.put(other, "BK_OTHER", b"other-val")
    out_b = h.home / "exports-other"
    r = h.run_sh("secret_store.sh", ["--service", other, "delete", "BK_OTHER"],
                 env_extra={"AISANDBOX_EXPORT_DIR": str(out_b)})
    check("删除前备份 非默认服务 rc=0", r.returncode == 0,
          r.stderr.decode("utf-8", "replace")[:300])
    backups = sorted(out_b.glob("backup-*.env.age"))
    check("删除前备份 非默认服务生成归档", len(backups) == 1, str(backups))
    if backups:
        data = backups[0].read_bytes()
        check("删除前备份 非默认服务归档含被删键（服务透传）",
              b"BK_OTHER='" in data and b"other-val" in data,
              data[:300].decode("utf-8", "replace"))
    check("删除前备份 非默认服务键已删", h.keys(other) == [])


def test_export_source_restore(base, wrapper_src):
    h = prepare(base, "e2e_export", wrapper_src)
    cases = [
        ("E2E_EXP_PLAIN", b"export-plain"),
        ("E2E_EXP_LF", b"line1\nline2"),
        ("E2E_EXP_CRLF", b"line1\r\nline2"),
        ("E2E_EXP_B64", b"b64:SGVsbG8="),
        ("E2E_EXP_TRAIL", b"line1\nline2\n"),
    ]
    for key, val in cases:
        r = h.run_sh("secret_store.sh", ["set", key], stdin=val)
        check(f"EXPORT set {key} rc=0", r.returncode == 0,
              r.stderr.decode("utf-8", "replace")[:200])
    outdir = h.home / ".config/aisandbox/exports"
    r = h.run_sh("export_secrets.sh", [], env_extra={"AISANDBOX_EXPORT_DIR": str(outdir)})
    check("EXPORT rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace")[:400])
    backups = sorted(outdir.glob("backup-*.env.age"))
    check("EXPORT 生成一份备份", len(backups) == 1, str(backups))
    if len(backups) == 1:
        for key, val in cases:
            r2 = subprocess.run(
                ["/bin/sh", "-c", '. "$1"; printf "%s" "$' + key + '"', "sh", str(backups[0])],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=h.env,
            )
            check(f"EXPORT 整份 source 还原 {key}",
                  r2.returncode == 0 and r2.stdout == val,
                  f"rc={r2.returncode} out={r2.stdout!r} want={val!r} err={r2.stderr!r}")


def test_mcp_restore(base, wrapper_src):
    server_src = pathlib.Path(OVERRIDE["mcp"] or os.environ.get(
        "SECRETCLI_MCP_SERVER",
        str(pathlib.Path.home() / ".config/aisandbox/secretcli-mcp/server.py")))
    if not server_src.is_file():
        print(f"SKIP MCP restore: server.py not found at {server_src}")
        return
    h = prepare(base, "e2e_mcp", wrapper_src)
    cases = {
        "E2E_MCP_PLAIN": b"mcp-plain",
        "E2E_MCP_LF": b"mcp-line1\nmcp-line2",
        "E2E_MCP_B64": b"b64:SGVsbG8=",
    }
    for key, val in cases.items():
        r = h.run_sh("secret_store.sh", ["set", key], stdin=val)
        check(f"MCP set {key} rc=0", r.returncode == 0,
              r.stderr.decode("utf-8", "replace")[:200])
    # 绕过 wrapper 直接落库的合法/非法样本（模拟历史或外部写入）
    h.put(SERVICE, "E2E_MCP_CANON", b"b64:YQ==")
    h.put(SERVICE, "E2E_MCP_BAD_NOPAD", b"b64:YQ")
    h.put(SERVICE, "E2E_MCP_BAD_NONCANON", b"b64:YR==")
    h.put(SERVICE, "E2E_MCP_BAD_NUL", b"b64:AAAA")
    h.put(SERVICE, "E2E_MCP_BAD_EMPTY", b"b64:")
    h.put(SERVICE, "E2E_MCP_RAW_NUL", b"abc\x00def")
    cfg = h.home / ".config/aisandbox"
    fake_bin = cfg / "secretctl"
    shutil.copy2(h.app / "secretctl", fake_bin)
    fake_bin.chmod(0o700)
    fake_sha = hashlib.sha256(fake_bin.read_bytes()).hexdigest()
    server_copy = h.root / "mcp_server_verify.py"
    shutil.copy2(server_src, server_copy)
    stxt = server_copy.read_text(encoding="utf-8")
    stxt = re.sub(r'PIN_SHA256\s*=\s*"[0-9a-f]{64}"',
                  f'PIN_SHA256 = "{fake_sha}"', stxt, count=1)
    server_copy.write_text(stxt, encoding="utf-8")
    driver = (
        "import importlib.util, json, sys\n"
        "spec = importlib.util.spec_from_file_location('mcp_verify', sys.argv[1])\n"
        "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)\n"
        "out = {}\n"
        "for k in sys.argv[2:]:\n"
        "    try:\n"
        "        v, n = m._get_value(k)\n"
        "        out[k] = {'ok': True, 'value': v, 'bytes': n}\n"
        "    except Exception as e:\n"
        "        out[k] = {'ok': False, 'error': type(e).__name__ + ': ' + str(e)}\n"
        "print(json.dumps(out))\n"
    )
    positive = list(cases) + ["E2E_MCP_CANON"]
    negative = ["E2E_MCP_BAD_NOPAD", "E2E_MCP_BAD_NONCANON",
                "E2E_MCP_BAD_NUL", "E2E_MCP_BAD_EMPTY", "E2E_MCP_RAW_NUL"]
    r = subprocess.run(
        [sys.executable, "-B", "-c", driver, str(server_copy), *positive, *negative],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=h.env, text=True,
    )
    check("MCP _get_value rc=0", r.returncode == 0, (r.stderr or "")[-500:])
    if r.returncode == 0:
        got = json.loads(r.stdout)
        for key, val in cases.items():
            check(f"MCP 还原 {key} 原字节",
                  got.get(key, {}).get("ok") is True
                  and got[key].get("value") == val.decode("utf-8")
                  and got[key].get("bytes") == len(val),
                  f"got={got.get(key)} want={val!r}")
        check("MCP 还原 canonical b64",
              got.get("E2E_MCP_CANON", {}).get("ok") is True
              and got["E2E_MCP_CANON"].get("value") == "a"
              and got["E2E_MCP_CANON"].get("bytes") == 1,
              f"got={got.get('E2E_MCP_CANON')}")
        for key in negative:
            check(f"MCP fail-closed {key}",
                  got.get(key, {}).get("ok") is False,
                  f"got={got.get(key)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wrapper", default=str(HERE / "secret_store.sh"),
                    help="wrapper 路径（默认修复后的源码 wrapper）")
    ap.add_argument("--inject", default=None,
                    help="inject_env.sh 路径（实际部署副本验收用）")
    ap.add_argument("--export", default=None,
                    help="export_secrets.sh 路径（实际部署副本验收用）")
    ap.add_argument("--mcp-server", default=None,
                    help="secretcli-mcp/server.py 路径（实际部署副本验收用）")
    args = ap.parse_args()
    OVERRIDE["inject"] = pathlib.Path(args.inject).resolve() if args.inject else None
    OVERRIDE["export"] = pathlib.Path(args.export).resolve() if args.export else None
    OVERRIDE["mcp"] = pathlib.Path(args.mcp_server).resolve() if args.mcp_server else None
    wrapper_src = pathlib.Path(args.wrapper).resolve()
    with tempfile.TemporaryDirectory(prefix="secretcli-protocol-e2e.") as td:
        base = pathlib.Path(td)
        test_roundtrip(base, wrapper_src)
        test_nul_and_invalid(base, wrapper_src)
        test_failfile(base, wrapper_src)
        test_delete_unregistered(base, wrapper_src)
        test_w667_raw_trailing(base, wrapper_src)
        test_delete_backup_same_source(base, wrapper_src)
        test_export_source_restore(base, wrapper_src)
        test_mcp_restore(base, wrapper_src)
    print("----")
    print(f"PASS={PASS} FAIL={FAIL}")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
