#!/bin/sh
# memory_inject.sh — 犯错库注入薄壳：切片与注入逻辑都在 memory_inject.py
# （2026-12-12 修订：原 awk 版切片在含括号/反斜杠的条目上会切出坏 ID，改 Python 逐行正则）
# （2026-12-22 修订：全参数透传 "$@"——旧写法只传 $1，purge --all 的 --all 被静默丢弃，
#   清空逃生门经 shell 入口不可达；Python 侧无参时本就默认 --status，行为不变）
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -eq 0 ]; then set -- --status; fi
exec /usr/bin/env python3 "$HERE/memory_inject.py" "$@"
