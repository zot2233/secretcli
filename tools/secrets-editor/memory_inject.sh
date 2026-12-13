#!/bin/sh
# memory_inject.sh — 犯错库注入薄壳：切片与注入逻辑都在 memory_inject.py
# （2026-12-12 修订：原 awk 版切片在含括号/反斜杠的条目上会切出坏 ID，改 Python 逐行正则）
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec /usr/bin/env python3 "$HERE/memory_inject.py" "${1:---status}"
