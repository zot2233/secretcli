#!/usr/bin/env python3
"""memory_inject.py 回归（第 2 轮 P1：RW-09／RW-10／RW-13）。

纪律：假后端（临时目录存假值）＋临时 HOME；不读真实钥匙串、不启动任何服务、
不打印任何真实值；用例里的 ID／正文全是合成样例。
用法：python3 test_memory_inject.py [-v]  → 全过 exit 0
"""
import base64
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "memory_inject.py")
FAKE_CTL = r'''#!/bin/sh
# 假后端：按 service 分目录存假值，只记命令不记值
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
printf "svc=%s cmd=%s\n" "${SVC:--}" "$CMD" >> "$LOG"
DIR="$DB/${SVC:-default}"; mkdir -p "$DIR"
case "$CMD" in
  list) [ -n "${FAKE_LIST_RC:-}" ] && exit "$FAKE_LIST_RC"; ls -1 "$DIR" 2>/dev/null ;;
  get) [ -f "$DIR/$1" ] || exit 1; cat "$DIR/$1"; printf "\n" ;;
  set) K="$1"; shift; if [ "${1:-}" = "--stdin-file" ]; then cp "$2" "$DIR/$K"; else cat > "$DIR/$K"; fi ;;
  delete) [ -n "${FAKE_DELETE_RC:-}" ] && exit "$FAKE_DELETE_RC"
          [ -f "$DIR/$1" ] || exit 7; rm -f "$DIR/$1" ;;
  *) exit 2 ;;
esac
exit 0
'''
FAKE_WRAPPER = r'''#!/bin/sh
# 假 secretcli：只证明 purge 备份调用与 service 透传
printf "%s\n" "$*" >> "${WRAP_LOG:?}"
[ "${FAKE_EXPORT_RC:-0}" -eq 0 ] || exit "${FAKE_EXPORT_RC}"
case "$1 $2" in
  "--service aisandbox-memory") ;;
  *) echo "service 未透传" >&2; exit 2 ;;
esac
exit 0
'''


class MemoryInjectTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="mem-test.")
        self.home = os.path.join(self.tmp, "home")
        self.bin = os.path.join(self.tmp, "bin")
        self.db = os.path.join(self.tmp, "db")
        os.makedirs(self.home)
        os.makedirs(self.bin)
        os.makedirs(self.db)
        self.book = os.path.join(self.tmp, "book.md")
        self.store_log = os.path.join(self.tmp, "store.log")
        self.wrap_log = os.path.join(self.tmp, "wrap.log")
        self.ctl = os.path.join(self.bin, "secretctl")
        self.wrapper = os.path.join(self.bin, "secretcli")
        for path, body in ((self.ctl, FAKE_CTL), (self.wrapper, FAKE_WRAPPER)):
            with open(path, "w", encoding="utf-8") as f:
                f.write(body)
            os.chmod(path, 0o755)
        self.env = dict(os.environ)
        self.env.update({
            "HOME": self.home,
            "FAKE_DB": self.db,
            "FAKE_LOG": self.store_log,
            "WRAP_LOG": self.wrap_log,
            "SECRETMGR_SECRETCTL": self.ctl,
            "SECRETMGR_SECRETCLI": self.wrapper,
            "SECRETMGR_MEMORY_BOOK": self.book,
            "PATH": "/usr/bin:/bin",
        })
        for k in ("FAKE_LIST_RC", "FAKE_DELETE_RC", "FAKE_EXPORT_RC"):
            self.env.pop(k, None)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    # ---- 辅助 ----
    def write_book(self, text):
        with open(self.book, "w", encoding="utf-8") as f:
            f.write(text)

    def run_cli(self, *args, extra_env=None, script=None):
        env = dict(self.env)
        env.update(extra_env or {})
        return subprocess.run([sys.executable, script or SCRIPT] + list(args),
                              capture_output=True, text=True, env=env, timeout=180)

    def memdir(self):
        return os.path.join(self.db, "aisandbox-memory")

    def memkeys(self):
        d = self.memdir()
        return sorted(os.listdir(d)) if os.path.isdir(d) else []

    def put_mem(self, key, value):
        d = self.memdir()
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, key), "w", encoding="utf-8") as f:
            f.write(value)

    def get_mem(self, key):
        with open(os.path.join(self.memdir(), key), "r", encoding="utf-8") as f:
            return f.read()

    # ---- RW-09：ID 归一化 ----
    def test_errtag_conflict_is_explicit(self):
        self.write_book("<!-- ERRTAG id=A_B -->\nB1\n<!-- ERRTAG id=A-B -->\nB2\n")
        r = self.run_cli("status")
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertIn("A-B", r.stderr)
        self.assertIn("A_B", r.stderr)
        self.assertIn("冲突", r.stderr)
        self.assertNotIn("TOTAL=", r.stdout)

    def test_dot_id_maps_explicitly(self):
        self.write_book("<!-- ERRTAG id=X.Y -->\nBODY-DOT\n")
        r = self.run_cli("apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("X.Y", r.stderr)
        self.assertIn("X_Y", r.stderr)
        self.assertEqual(self.memkeys(), ["X_Y"])
        self.assertEqual(base64.b64decode(self.get_mem("X_Y")).decode(), "<!-- ERRTAG id=X.Y -->\nBODY-DOT\n")

    def test_overlong_id_maps_to_prefix_hash(self):
        raw = "L" + "o" * 80 + "ng"
        self.write_book(f"<!-- ERRTAG id={raw} -->\nBODY-LONG\n")
        r = self.run_cli("apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        keys = self.memkeys()
        self.assertEqual(len(keys), 1, keys)
        self.assertLessEqual(len(keys[0]), 64)
        self.assertTrue(keys[0].startswith("Lo"))
        self.assertIn(raw, r.stderr)
        self.assertIn(keys[0], r.stderr)

    def test_same_id_last_wins(self):
        self.write_book("<!-- ERRTAG id=DUP -->\nOLD\n<!-- ERRTAG id=DUP -->\nNEW\n")
        r = self.run_cli("apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(base64.b64decode(self.get_mem("DUP")).decode(),
                         "<!-- ERRTAG id=DUP -->\nNEW\n")

    # ---- RW-13：摘要比对／UPDATED／故障非 0 ----
    def test_apply_idempotent_then_updates_body(self):
        self.write_book("<!-- ERRTAG id=E1 -->\nBODY-V1\n")
        r1 = self.run_cli("apply")
        self.assertEqual(r1.returncode, 0, r1.stderr)
        self.assertIn("ADDED=1", r1.stdout)
        r2 = self.run_cli("apply")
        self.assertEqual(r2.returncode, 0, r2.stderr)
        self.assertIn("SKIPPED=1", r2.stdout)
        self.assertIn("UPDATED=0", r2.stdout)
        self.write_book("<!-- ERRTAG id=E1 -->\nBODY-V2\n")
        r3 = self.run_cli("apply")
        self.assertEqual(r3.returncode, 0, r3.stderr)
        self.assertIn("UPDATED=1", r3.stdout)
        self.assertIn("ADDED=0", r3.stdout)
        self.assertIn("BODY-V2", base64.b64decode(self.get_mem("E1")).decode())

    def test_list_fault_is_nonzero_everywhere(self):
        self.write_book("<!-- ERRTAG id=E2 -->\nBODY\n")
        self.put_mem("E2", base64.b64encode(b"<!-- ERRTAG id=E2 -->\nBODY\n").decode())
        for cmd in ("status", "apply", "purge"):
            r = self.run_cli(cmd, extra_env={"FAKE_LIST_RC": "6"})
            self.assertEqual(r.returncode, 6, f"{cmd}: {r.stdout} {r.stderr}")
            self.assertIn("列举失败", r.stderr)
            self.assertNotIn("INJECTED=0", r.stdout)
        self.assertEqual(self.memkeys(), ["E2"])

    # ---- RW-10：purge 备份／计数／失败语义 ----
    def test_purge_backs_up_then_counts(self):
        for k in ("P1", "P2"):
            self.put_mem(k, "x")
        other = os.path.join(self.db, "aisandbox-secrets.v2")
        os.makedirs(other, exist_ok=True)
        open(os.path.join(other, "OTHER"), "w").close()
        r = self.run_cli("purge")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("PURGED=2", r.stdout)
        self.assertEqual(self.memkeys(), [])
        self.assertTrue(os.path.exists(os.path.join(other, "OTHER")))
        with open(self.wrap_log, encoding="utf-8") as f:
            log = f.read()
        self.assertIn("--service aisandbox-memory export", log)

    def test_purge_backup_failure_keeps_entries(self):
        self.put_mem("P1", "x")
        r = self.run_cli("purge", extra_env={"FAKE_EXPORT_RC": "8"})
        self.assertEqual(r.returncode, 8, r.stdout + r.stderr)
        self.assertIn("未删除任何条目", r.stderr)
        self.assertEqual(self.memkeys(), ["P1"])
        self.assertNotIn("PURGED=1", r.stdout)

    def test_purge_delete_failure_is_nonzero(self):
        for k in ("P1", "P2"):
            self.put_mem(k, "x")
        r = self.run_cli("purge", extra_env={"FAKE_DELETE_RC": "6"})
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("PURGED=0", r.stdout)
        self.assertIn("FAILED=2", r.stdout)
        self.assertIn("删除失败", r.stderr)
        self.assertEqual(len(self.memkeys()), 2)

    def test_purge_no_backup_skips_export(self):
        self.put_mem("P1", "x")
        r = self.run_cli("purge", "--no-backup")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("PURGED=1", r.stdout)
        self.assertFalse(os.path.exists(self.wrap_log) and os.path.getsize(self.wrap_log) > 0)

    def test_purge_without_wrapper_refuses(self):
        self.put_mem("P1", "x")
        iso = os.path.join(self.tmp, "iso")
        os.makedirs(iso)
        iso_script = os.path.join(iso, "memory_inject.py")
        shutil.copy(SCRIPT, iso_script)
        r = self.run_cli("purge", extra_env={
            "SECRETMGR_SECRETCLI": "",
            "HOME": os.path.join(self.tmp, "empty-home"),
        }, script=iso_script)
        self.assertEqual(r.returncode, 9, r.stdout + r.stderr)
        self.assertIn("--no-backup", r.stderr)
        self.assertEqual(self.memkeys(), ["P1"])

    def test_usage_error(self):
        r = self.run_cli("bogus")
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
