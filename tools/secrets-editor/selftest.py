#!/usr/bin/env python3
"""secretcli / memory_inject CR 回归（2026-12-23）

只使用临时 HOME、假 secretctl 后端、假 launchctl、假 age；不接触真实钥匙串、
真实 launchd 环境、真实 age 私钥或任何真实密钥值。
运行：python3 tools/secrets-editor/selftest.py
"""
import base64
import hashlib
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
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


FAKE_SECRETCTL = r'''#!/usr/bin/env python3
import base64, os, pathlib, sys
args = sys.argv[1:]
service = "aisandbox-secrets"
i = 0
while i < len(args):
    a = args[i]
    if a == "--service" and i + 1 < len(args):
        service = args[i + 1]; i += 2
    elif a == "--keychain" and i + 1 < len(args):
        i += 2
    elif a in ("--quiet", "-q"):
        i += 1
    else:
        break
if i >= len(args):
    sys.exit(2)
cmd = args[i]
rest = args[i + 1:]
db = pathlib.Path(os.environ["FAKE_DB"]) / service.replace("/", "_")
db.mkdir(parents=True, exist_ok=True)

def kp(k):
    return db / k

if cmd == "pairs":
    skipped = 0
    for p in sorted(db.iterdir(), key=lambda x: x.name):
        if not p.is_file():
            continue
        k = p.name
        if not k or len(k.encode()) > 64 or any(not (c.isascii() and (c.isalnum() or c == "_")) for c in k):
            sys.stderr.write("SKIPINVALID\t" + k + "\n"); skipped += 1; continue
        d = p.read_bytes()
        if not d:
            sys.stderr.write("SKIPEMPTY\t" + k + "\n"); skipped += 1; continue
        if b"\x00" in d:
            sys.stderr.write("SKIPNUL\t" + k + "\n"); skipped += 1; continue
        if b"\n" in d or b"\r" in d:
            sys.stdout.write(k + "\tb64:" + base64.b64encode(d).decode("ascii") + "\n"); continue
        try:
            s = d.decode("utf-8")
        except UnicodeDecodeError:
            sys.stderr.write("SKIPUTF8\t" + k + "\n"); skipped += 1; continue
        sys.stdout.write(k + "\t" + s + "\n")
    if skipped:
        sys.stderr.write("pairs skip=%d\n" % skipped)
        sys.exit(11)
    sys.exit(0)
if cmd == "list":
    names = sorted(p.name for p in db.iterdir() if p.is_file())
    if names:
        sys.stdout.write("\n".join(names) + "\n")
    sys.exit(0)
if cmd == "get":
    if not rest:
        sys.exit(2)
    p = kp(rest[0])
    if not p.is_file():
        sys.exit(1)
    sys.stdout.buffer.write(p.read_bytes() + b"\n")
    sys.exit(0)
if cmd == "exists":
    if not rest:
        sys.exit(2)
    sys.exit(0 if kp(rest[0]).is_file() else 1)
if cmd == "set":
    if not rest:
        sys.exit(2)
    key = rest[0]
    if "--stdin-file" in rest:
        p = rest[rest.index("--stdin-file") + 1]
        data = pathlib.Path(p).read_bytes()
    else:
        data = sys.stdin.buffer.read()
    if data.endswith(b"\n"):
        data = data[:-1]
    if b"\x00" in data:
        sys.exit(3)
    if not data:
        sys.exit(5)
    p = kp(key)
    p.write_bytes(data)
    os.chmod(p, 0o600)
    sys.exit(0)
if cmd == "delete":
    if not rest:
        sys.exit(2)
    p = kp(rest[0])
    if not p.is_file():
        sys.exit(7)
    p.unlink()
    sys.exit(0)
sys.exit(2)
'''

FAKE_LAUNCHCTL = r'''#!/bin/sh
printf '%s %s\n' "$1" "$2" >> "$LC_LOG"
if [ "$1" = setenv ]; then
  if [ -n "${FAKE_LAUNCHCTL_FAIL:-}" ] && [ "$2" = "$FAKE_LAUNCHCTL_FAIL" ]; then exit 1; fi
  printf '%s' "$3" > "$LC_VAL"
  if [ -n "${LC_VAL_DIR:-}" ]; then mkdir -p "$LC_VAL_DIR"; printf '%s' "$3" > "$LC_VAL_DIR/$2"; fi
fi
exit 0
'''

FAKE_AGE = r'''#!/bin/sh
out=""
in=""
while [ $# -gt 0 ]; do
  case "$1" in
    -r) shift 2 ;;
    -o) out="$2"; shift 2 ;;
    *) in="$1"; shift ;;
  esac
done
[ -n "$out" ] && [ -n "$in" ] || exit 2
/bin/cat "$in" > "$out"
exit 0
'''


class Harness:
    def __init__(self, base, name):
        self.root = base / name
        self.home = self.root / "home"
        self.app = self.root / "app"
        self.bin = self.root / "bin"
        self.tmp = self.root / "tmp"
        self.db = self.root / "db"
        for d in (self.home, self.app, self.bin, self.tmp, self.db):
            d.mkdir(parents=True, exist_ok=True)
        for script in ("secret_store.sh", "export_secrets.sh",
                       "memory_inject.py", "memory_inject.sh"):
            shutil.copy2(HERE / script, self.app / script)
        self._write_exec(self.app / "secretctl", FAKE_SECRETCTL)
        self.lc = self.app / "launchctl"
        self._write_exec(self.lc, FAKE_LAUNCHCTL)
        self._write_exec(self.bin / "age", FAKE_AGE)
        cfg = self.home / ".config/aisandbox"
        cfg.mkdir(parents=True, exist_ok=True)
        (cfg / "age.pub").write_text("age1selftestfake\n", encoding="utf-8")
        self.lc_log = self.root / "lc.log"
        self.lc_val = self.root / "lc.val"
        self.lc_vals = self.root / "lc_vals"
        self.lc_vals.mkdir(exist_ok=True)
        self.lc_log.write_bytes(b"")
        pybin = str(pathlib.Path(sys.executable).parent)
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.bin}:{pybin}:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": str(self.tmp),
            "FAKE_DB": str(self.db),
            "AISANDBOX_LAUNCHCTL": str(self.lc),
            "LC_LOG": str(self.lc_log),
            "LC_VAL": str(self.lc_val),
            "LC_VAL_DIR": str(self.lc_vals),
            "SECRETMGR_SECRETCTL": str(self.app / "secretctl"),
            "PYTHONIOENCODING": "utf-8",
            "PYTHONUTF8": "1",
        }

    @staticmethod
    def _write_exec(path, text):
        path.write_text(text, encoding="utf-8")
        path.chmod(0o755)

    def run_sh(self, script, args=(), stdin=b"", env_extra=None):
        env = dict(self.env)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            ["/bin/sh", str(self.app / script), *args],
            input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=env, cwd=self.app,
        )

    def put(self, service, key, value):
        d = self.db / service.replace("/", "_")
        d.mkdir(parents=True, exist_ok=True)
        p = d / key
        p.write_bytes(value)
        p.chmod(0o600)

    def keys(self, service):
        d = self.db / service.replace("/", "_")
        if not d.exists():
            return []
        return sorted(p.name for p in d.iterdir() if p.is_file())


def test_set_lens_trailing_lf(base):
    h = Harness(base, "set_lens")
    wanted = b"-----BEGIN KEY-----\nPEM=1\nTAIL\n\n"
    r = h.run_sh("secret_store.sh", ["set", "PEM_KEY"], stdin=wanted)
    check("set 多行值 rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace"))
    stored = h.db / "aisandbox-secrets.v2" / "PEM_KEY"
    stored_want = b"b64:" + base64.b64encode(wanted)
    check("set 后端存储为存储层 b64 编码", stored.is_file() and stored.read_bytes() == stored_want,
          f"stored={stored.read_bytes()[:20] if stored.is_file() else None!r} want_len={len(stored_want)}")
    val = h.lc_val.read_bytes() if h.lc_val.is_file() else b""
    check("set 注入保留多个尾 LF", val == wanted, f"len={len(val)} want={len(wanted)}")
    log = h.lc_log.read_bytes()
    check("set 调用 setenv PEM_KEY", b"setenv PEM_KEY" in log, log.decode("utf-8", "replace"))
    r = h.run_sh("secret_store.sh", ["lens"])
    check("lens 多行值 rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace"))
    want_line = f"PEM_KEY\t{len(wanted)}\n".encode()
    check("lens 报告字节长度不减尾 LF", want_line in r.stdout,
          r.stdout.decode("utf-8", "replace"))


def test_delete_scope(base):
    h = Harness(base, "delete_scope")
    service = "aisandbox-secrets.v2"
    h.put(service, "K_UNREG", b"x")
    r = h.run_sh("secret_store.sh", ["delete", "K_UNREG", "--no-backup"])
    check("delete 未登记键 rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace"))
    check("delete 未登记键 未 unsetenv", b"unsetenv K_UNREG" not in h.lc_log.read_bytes(),
          h.lc_log.read_bytes().decode("utf-8", "replace"))
    check("delete 未登记键 无兜底文案", "兜底" not in r.stderr.decode("utf-8", "replace"))
    check("delete 未登记键 已从库删", h.keys(service) == [])

    h.put(service, "K_REG", b"y")
    reg_dir = h.home / ".config/aisandbox"
    h12 = hashlib.sha256(b"aisandbox-secrets.v2:").hexdigest()[:12]
    reg = reg_dir / f".injected_keys.{h12}"
    reg.write_text("K_REG\n", encoding="utf-8")
    reg.chmod(0o600)
    h.lc_log.write_bytes(b"")
    r = h.run_sh("secret_store.sh", ["delete", "K_REG", "--no-backup"])
    check("delete 已登记键 rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace"))
    check("delete 已登记键 会 unsetenv", b"unsetenv K_REG" in h.lc_log.read_bytes(),
          h.lc_log.read_bytes().decode("utf-8", "replace"))
    check("delete 已登记键 清出登记表", "K_REG" not in reg.read_text(encoding="utf-8"))


def test_export_trailing_lf(base):
    h = Harness(base, "export")
    service = "aisandbox-secrets.v2"
    value = b"PEM=1\n$(echo BAD)\n'quoted'\nLINE\n\n"
    h.put(service, "PEM_KEY", value)
    r = h.run_sh("export_secrets.sh", [])
    check("export 备份 rc=0", r.returncode == 0, r.stderr.decode("utf-8", "replace"))
    outdir = h.home / ".config/aisandbox/exports"
    backups = sorted(outdir.glob("backup-*.env.age"))
    check("export 生成一份备份", len(backups) == 1, str(backups))
    if len(backups) == 1:
        restored = h.root / "restored.env"
        r2 = subprocess.run(
            ["/bin/sh", "-c", '. "$1"; printf "%s" "$PEM_KEY" > "$2"', "sh",
             str(backups[0]), str(restored)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=h.env,
        )
        check("export 备份可 source", r2.returncode == 0,
              r2.stderr.decode("utf-8", "replace"))
        got = restored.read_bytes() if restored.is_file() else b""
        check("export 备份逐字节保留尾 LF/引号", got == value,
              f"len={len(got)} want={len(value)}")


def test_memory_purge_all(base):
    h = Harness(base, "memory")
    service = "aisandbox-memory"
    h.put(service, "M1", b"djE=")
    h.put(service, "M2", b"djI=")
    missing = h.home / "missing-book.md"
    env = {"SECRETMGR_MEMORY_BOOK": str(missing)}
    for cmd in (["status"], ["apply"], ["purge"]):
        r = h.run_sh("memory_inject.sh", cmd, env_extra=env)
        check(f"缺书 {cmd[0]} rc=9", r.returncode == 9,
              f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:120]}")
        check(f"缺书 {cmd[0]} 报总册不存在", "记忆总册不存在" in r.stderr.decode("utf-8", "replace"))
    check("缺书 默认命令不删键", h.keys(service) == ["M1", "M2"])
    r = h.run_sh("memory_inject.sh", ["purge", "--all"], env_extra=env)
    check("缺书 purge --all rc=0", r.returncode == 0,
          f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:200]}")
    out = r.stdout.decode("utf-8", "replace")
    check("缺书 purge --all 清空全部", "PURGED=2 INJECTED=0" in out, out)
    check("缺书 purge --all 后库空", h.keys(service) == [])

    h2 = Harness(base, "memory_default")
    h2.put(service, "TEST_ONE", b"djE=")
    h2.put(service, "OTHER", b"djI=")
    book = h2.home / "book.md"
    book.write_text("<!-- ERRTAG id=TEST_ONE -->\nbody\n", encoding="utf-8")
    env2 = {"SECRETMGR_MEMORY_BOOK": str(book)}
    r = h2.run_sh("memory_inject.sh", ["status"], env_extra=env2)
    check("有书 status rc=0", r.returncode == 0 and b"TOTAL=1 INJECTED=1" in r.stdout,
          f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
    r = h2.run_sh("memory_inject.sh", ["purge"], env_extra=env2)
    check("有书 默认 purge rc=0", r.returncode == 0,
          f"rc={r.returncode} err={r.stderr.decode('utf-8', 'replace')[:200]}")
    check("有书 默认 purge 只删托管键", b"PURGED=1 INJECTED=1" in r.stdout,
          r.stdout.decode("utf-8", "replace"))
    check("有书 默认 purge 保留非托管", h2.keys(service) == ["OTHER"], str(h2.keys(service)))
    check("有书 默认 purge 告警非托管", "非托管键 1 个" in r.stderr.decode("utf-8", "replace"))


def test_secretctl_cli(base):
    swiftc = shutil.which("swiftc")
    if not swiftc:
        check("secretctl --selftest 可运行", False, "swiftc 不可用")
        return
    out = base / "secretctl-selftest"
    r = subprocess.run(
        [swiftc, "-O", "-o", str(out), str(HERE / "secretctl.swift")],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    check("secretctl swiftc 编译", r.returncode == 0, (r.stderr or "")[-500:])
    if r.returncode != 0:
        return
    r2 = subprocess.run([str(out), "--selftest"], stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True)
    check("secretctl --selftest rc=0", r2.returncode == 0, (r2.stdout + r2.stderr)[-800:])
    for line in r2.stdout.splitlines():
        print("  " + line)
    r3 = subprocess.run([str(out), "--help"], stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True)
    help_text = r3.stdout
    check("secretctl --help rc=0", r3.returncode == 0, r3.stderr)
    check("secretctl --help 退出码 3 仅 NUL", "3 值含 NUL" in help_text and "值含换行" not in help_text,
          help_text[-400:])
    check("secretctl --help 写明存储层 b64 协议",
          "存储层已编码的 b64:" in help_text and "原样透出" in help_text and "b64:<base64>" in help_text, help_text[-600:])
    check("secretctl --help set 写明多行合法",
          "LF/CR 合法" in help_text and "值禁换行" not in help_text, help_text[-500:])


def main():
    with tempfile.TemporaryDirectory(prefix="secretcli-selftest.") as td:
        base = pathlib.Path(td)
        test_set_lens_trailing_lf(base)
        test_delete_scope(base)
        test_export_trailing_lf(base)
        test_memory_purge_all(base)
        test_secretctl_cli(base)
    print("----")
    print(f"PASS={PASS} FAIL={FAIL}")
    return 0 if FAIL == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
