#!/bin/sh
# build_secretctl.sh — 编译 secretctl 并用「固定自签身份」签名（2026-12-13 免弹修复）
#
# 为什么必须签名：
#   钥匙串条目按「创建者的指定要求（designated requirement）」判身份。ad-hoc 签名的
#   要求是 cdhash，每次重编都变 → 每个条目重新弹「输入 login 钥匙串密码」。
#   用固定自签身份签名后，要求变成 identifier "secretctl" and certificate leaf = H"…"，
#   重编不变；配合 secretctl 创建条目时写入的显式 SecAccess（信任本程序安装路径），
#   同一路径下的新构建继续免弹。
#
# 身份不存在时的补救（一次性，需用户本人在场）：
#   security find-identity -v -p codesigning   # 应看到 aisandbox-codesigning
#   若缺失，用「钥匙串访问 → 证书助理 → 创建证书」建自签代码签名证书，命名 aisandbox-codesigning。
#   也可用 SECRETCTL_SIGN_IDENTITY 覆盖身份名。
#
# 用法：sh build_secretctl.sh [输出路径]   （默认 ./secretctl）
set -eu
cd "$(dirname "$0")"
IDENTITY="${SECRETCTL_SIGN_IDENTITY:-aisandbox-codesigning}"
OUT="${1:-secretctl}"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
  echo "缺少代码签名身份：$IDENTITY" >&2
  echo "请先在钥匙串里创建/导入该自签证书，或用 SECRETCTL_SIGN_IDENTITY 指定可用身份" >&2
  exit 1
fi

xcrun swiftc -O -o "$OUT" secretctl.swift
codesign --force -s "$IDENTITY" --identifier secretctl "$OUT"
codesign --verify --strict "$OUT" || { echo "签名校验失败" >&2; exit 1; }
DR=$(codesign -d -r- "$OUT" 2>&1 | tail -1)
echo "BUILD OK -> $OUT"
echo "identity=$IDENTITY"
echo "$DR"
