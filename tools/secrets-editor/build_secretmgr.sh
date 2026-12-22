#!/bin/sh
# build_secretmgr.sh — 构建「密钥管家.app」（2026-12-11 v2.0）
# 用法：sh build_secretmgr.sh
# 产物：本目录 密钥管家.app ＋ 安装到 /Applications/密钥管家.app
# 自检：构建后自动跑 --selftest；手工再跑 --storetest（真实链路）
# 审查修复：BE-16（备份移出 app 包、限量 10）、BE-17（安装前优雅退出旧实例）、BE-42（固定 -target）
set -eu
cd "$(dirname "$0")"

APP="密钥管家.app"
BIN_NAME="SecretManager"
DEPLOY_TARGET="arm64-apple-macos27.0"   # macOS 27 liquid glass / toolbar API（F-09 2026-12-22 对齐：LSMinimumSystemVersion 同为 27.0）
SDK_PATH=$(xcrun --show-sdk-path)

# 1) 编译（固定 target + sdk，让编译器按最低系统版本把关）
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 发布构建不传 -DDEBUG：验收解锁 MGR_UNLOCK_DELAY / acceptanceUnlock 仅在 #if DEBUG 下编译（CR 2026-12-23）。
swiftc -O -parse-as-library -target "$DEPLOY_TARGET" -sdk "$SDK_PATH" \
  -o "$APP/Contents/MacOS/$BIN_NAME" SecretManager.swift
"$APP/Contents/MacOS/$BIN_NAME" --selftest

# 2) 图标（无 AppIcon.icns 才现生成；已有则复用）
if [ ! -f AppIcon.icns ]; then
  swiftc -O -o /tmp/gen_icon_secretmgr gen_icon.swift
  /tmp/gen_icon_secretmgr
  iconutil -c icns AppIcon.iconset -o AppIcon.icns
fi
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# 右栏空态「两把钥匙」模板图（按 Passwords 实测轮廓重建，模板着色用）
cp EmptyKeysTemplate.png "$APP/Contents/Resources/EmptyKeys.png"
# 记忆总册注入器：随包携带，GUI 按 Bundle.main.resourcePath 解析（不再依赖开发机绝对路径）
cp memory_inject.sh memory_inject.py "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/memory_inject.sh"
# R11：厂商真实图标（来源登记见 VendorIcons/SOURCES.md）；只拷 png，不带源件
if [ -d VendorIcons ]; then
  for icon in VendorIcons/*.png; do
    [ -e "$icon" ] && cp "$icon" "$APP/Contents/Resources/"
  done
fi

# 3) Info.plist + PkgInfo
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
	<key>CFBundleExecutable</key><string>SecretManager</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>com.aisandbox.secretmgr</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>密钥管家</string>
	<key>CFBundleDisplayName</key><string>密钥管家</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>2.75.1</string>
	<key>CFBundleVersion</key><string>160</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key><string>27.0</string>
	<key>LSMultipleInstancesProhibited</key><true/>
	<!-- v2.73.0（用户令 2026-12-14）：agent 化——跑起来底部 Dock 不出现本 App 的瓦片。
	     不是把图标改透明，而是让 LaunchServices 从启动起就不为本进程建 Dock 瓦片；
	     窗口仍能开/切/关，菜单栏 🌍 常驻作入口（源码里另有 setActivationPolicy(.accessory) 兜底）。 -->
	<key>LSUIElement</key><true/>
	<key>CFBundleLocalizations</key>
	<array><string>en</string><string>zh_CN</string></array>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# v2.70.3：本地化声明。AppKit 自己提供的标准菜单（编辑/显示/窗口/帮助）按 lproj 选择语言，
# 缺 en.lproj 时会退回 CFBundleDevelopmentRegion=zh_CN——英文系统下菜单栏仍是中文。
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh_CN.lproj"
: > "$APP/Contents/Resources/en.lproj/Localizable.strings"
: > "$APP/Contents/Resources/zh_CN.lproj/Localizable.strings"

# 4) 签名（ad-hoc）
codesign --force -s - "$APP"

# 5) 安装前先优雅退出在跑实例（BE-17：避免旧进程继续跑旧代码）
if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
  osascript -e 'tell application id "com.aisandbox.secretmgr" to quit' 2>/dev/null || true
  i=0
  while pgrep -x "$BIN_NAME" >/dev/null 2>&1 && [ "$i" -lt 30 ]; do
    i=$((i + 1))
    sleep 0.2
  done
  # 优雅退出失败时的兜底：仍活着则强制结束（build 场景下允许，事后按需重开）
  if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
    echo "WARN: 旧实例未响应优雅退出，使用 killall 兜底"
    pkill -x "$BIN_NAME" 2>/dev/null || true
  fi
fi

# 6) 安装（备份移出 app 包并限量 10；安装后复验签名）
BK="${SECRETMGR_BACKUP_DIR:-$HOME/.config/aisandbox/binary-backups}"
mkdir -p "$BK"
if [ -f "/Applications/$APP/Contents/MacOS/$BIN_NAME" ]; then
  TS=$(date +%Y%m%d-%H%M%S)
  cp -p "/Applications/$APP/Contents/MacOS/$BIN_NAME" "$BK/$BIN_NAME.bak-$TS" 2>/dev/null || true
  ls -t "$BK"/"$BIN_NAME".bak-* 2>/dev/null | tail -n +11 | while read -r old; do rm -f -- "$old"; done
fi
mkdir -p "/Applications/$APP"
# 先清掉旧包（避免包内历史 .bak 残留，BE-16）；安装用 ditto
rm -rf "/Applications/$APP"
ditto "$APP" "/Applications/$APP"
codesign --verify --strict "/Applications/$APP" || { echo "签名校验失败"; exit 1; }
# 6.1) Spotlight 关键词（2026-12-13）：Info.plist 只声明显示名「密钥管家」，
#      Spotlight 不会把后端命令名 secretcli 当别名，搜 secretcli 找不到本应用。
#      用 kMDItemKeywords 扩展属性并重建该包索引（实测 mdfind secretcli 可命中），
#      **不改** CFBundleDisplayName/CFBundleName/可执行名，中文显示与命令行为不变。
/usr/bin/xattr -w com.apple.metadata:kMDItemKeywords '("secretcli","SecretManager")' "/Applications/$APP" 2>/dev/null || true
/usr/bin/mdimport "/Applications/$APP" >/dev/null 2>&1 || true
echo "BUILD OK → /Applications/$APP"

# 7) 构建完自动拉起（菜单栏 🌍 常驻件在应用里；构建会杀掉旧实例，不拉起就等于把菜单栏弄丢了）
#    不需要时用 NO_RELAUNCH=1 跳过
if [ "${NO_RELAUNCH:-0}" != "1" ]; then
  open "/Applications/$APP" 2>/dev/null || true
  echo "RELAUNCHED（菜单栏 🌍 已挂回）"
fi
