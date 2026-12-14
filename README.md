# 密钥管家 / secretcli

macOS 上的个人密钥管理工具：把 API key、令牌等敏感值存进登录钥匙串，按需注入 launchd 环境变量，并提供命令行与原生 GUI 两个界面。

- **secretctl** — Swift 写的钥匙串后端（Security.framework），值以 UTF-8 Data 直存，不走 `/usr/bin/security`。
- **secretcli** — shell 统一入口（白名单子命令），封装写入后的回读校验与环境注入。
- **密钥管家.app** — SwiftUI 原生 GUI（列表 / 搜索 / 复制 / 显示 / 新增 / 改值 / 改名 / 多选删除）。
- **env-inject** — 登录时把全部密钥注入 launchd 环境；逐条容错，从不把「跳过」当成功。
- **vault-sync** — 把 KDBX 主库单向镜像到本地只读副本，带 sha256 校验与 dataless 轮询。

App 版本：2.75.1（build 160）；后端 `secretctl --version` 是独立版本轴（当前 1.3.3）。

## 仓库范围

本仓库是源码子集，**不含**二进制、`.app` 构建产物、图标中间产物与第三方厂商 logo。构建方式见下。

```
tools/secrets-editor/   后端、GUI、GUI 构建脚本
tools/env-inject/       登录注入器与其自测
tools/vault-sync/       KDBX 单向下行同步 + launchd 模板
```

## 前置

- macOS 27 或更新（GUI 使用相应 SDK 的 SwiftUI API），Xcode 命令行工具
- `age`（可选，仅加密导出需要）：`brew install age`
- Python 3（可选，仅记忆总册注入器需要）

## 构建

### 1. 后端 secretctl

```sh
cd tools/secrets-editor
swiftc -O -o secretctl secretctl.swift
```

### 2. 安装命令行入口

```sh
install -m 755 secretctl          "$HOME/.local/bin/secretctl"
install -m 755 secret_store.sh    "$HOME/.local/bin/secretcli"
install -m 755 export_secrets.sh  "$HOME/.local/bin/export_secrets.sh"
```

`secretcli` 依赖同目录下的 `secretctl` 与 `export_secrets.sh`（`export` 子命令转调后者），三者必须装在同一处，否则 `secretcli export` 会以 127 失败。

### 3. GUI（可选）

```sh
sh build_secretmgr.sh
```

脚本会编译 `SecretManager.swift`、生成图标（缺 `AppIcon.icns` 时用 `gen_icon.swift` 现生成）、跑 `--selftest`、ad-hoc 签名，然后**安装到 `/Applications/密钥管家.app` 并启动**。旧实例会先被优雅退出；备份落在 `$SECRETMGR_BACKUP_DIR`（默认 `~/.config/aisandbox/binary-backups`，只留最近 10 份）。不想自动拉起时用 `NO_RELAUNCH=1`。

图标资源未随仓库分发：`gen_icon.swift` 可重新生成 `AppIcon.iconset` 与 `.icns`。

### 解锁瞬间与开屏（v2.75.x）

- 锁定启动**不等数据、不等 52pt 安全区**：`LockBoot.lockedAtLaunch` 让首帧直接给锁定页（旧行为是全透明等到 2s 兜底）。
- 锁定页整窗覆盖：工具栏整条收起、标题/计数/账户胶囊一并隐藏，遮罩向上顶满工具栏带。
- 解锁零位移：锁定态内容层补 52pt 顶距（补回工具栏收起带走的高度），解锁那帧工具栏与顶距同时归位。
- 解锁后的载入幕：`veilOn = locked || busy || rows.isEmpty`，幕未落时工具栏条目也一起隐身，避免「条目先出、内容后到」。
- 验收通道（默认关闭）：`MGR_UNLOCK_DELAY=<秒>` 启动 N 秒后程序化解锁（跳过系统认证），仅用于连拍核对解锁瞬间。

### 启动即锁与锁定态（v2.74.0）

冷启动直接进锁定态：工具栏整条收起、侧栏/列表/详情从辅助功能树摘除，只留提示与「解锁」按钮；
锁定期间**不加载**受保护列表（`refresh()` 在 `locked` 时直接返回，解锁通过后才拉 `secretcli list`）。
锁定页的「解锁」按钮不挂默认动作——实测冷启动约 7 秒后系统会激活一次默认按钮，会把锁定页直接解开。

分类或搜索一变就收敛选择：详情目标、编辑态、多选勾选都会回落到当前可见列表；某分类 0 项时列表与详情同时真空态。
验收辅助：`MGR_UNLOCKED=1` 启动即视为已解锁（只跳过锁定标志，明文查看仍要认证一次），默认关闭。

解锁只认**真实鼠标点击**：`requestUnlock()` 会先看 `NSApp.currentEvent` / `NSEvent.pressedMouseButtons`，
没有鼠标手势就直接忽略并记一行日志。原因：冷启动约 7–10 秒后系统/外部会有一次非用户来源的按钮激活
（默认按钮或 AXPress），不设这道闸时锁定页会被自动解开、启动即锁形同虚设。

### 搜索框（v2.74.0）

改用无原生放大镜的 `NSTextField`，放大镜与清除钮由 SwiftUI 侧排版：图标 → 6pt → 文字 → 清除钮，
文字不再压在图标上；`NSSearchField` 在无边框玻璃态把系统图标画进文本矩形，且 `searchTextRect`／`drawingRect`
都改不动编辑态正文，故整体替换。AX 标识仍是 `mgrSearchField`。

### Dock-less（v2.73.0）

「密钥管家.app」以 agent 身份运行：`Info.plist` 里 `LSUIElement=true`，`AppDelegate` 再显式
`NSApp.setActivationPolicy(.accessory)` 兜底。因此**运行期间底部 Dock 里没有它的瓦片**——
不是把图标改透明，而是 LaunchServices 从一开始就不为本进程建 Dock 瓦片。

窗口能力不变：能打开、能点、能键入、能关闭（关窗不退出）。入口有三个——

- 菜单栏 🌍 →「打开密钥管家窗口」（主入口）
- 终端 `open -a 密钥管家`，或 Finder／Spotlight 双击已在跑的实例（走 `applicationShouldHandleReopen`）
- 右键菜单栏 🌍 →「快捷添加密钥…」

平台代价（agent 应用的固有属性，非本改动可绕）：不占应用菜单栏、不进 ⌘Tab。
`~/.config/aisandbox/secretmgr.menubar.txt` 的自检戳会写 `policy=accessory`，可用于无 GUI 复核。

## 用法

```sh
secretcli list                 # 列出键名
secretcli get KEY              # 取值（stdout）
secretcli set KEY              # 从 stdin 写入；成功后回读校验并注入当前环境
secretcli set KEY --stdin-file P
secretcli delete KEY           # 删除并清理本工具注入的环境变量
secretcli status KEY           # set / absent / error(rc)
secretcli has KEY              # 只回退出码
secretcli lens                 # 键名 + 值长度（值不上屏）
secretcli export               # age 公钥加密备份到导出目录
```

全局选项 `--service S` / `--keychain P` / `--quiet` 必须写在子命令之前。

交互式录入用 `add_secret.sh`：隐藏输入、两次确认、值不进 argv、不落盘、不写 shell 历史。它按 `~/.local/bin/secretcli` 寻址后端，放任意位置运行即可（脚本头注释以 `~/.config/aisandbox/` 为例）。

### 登录注入

```sh
sh tools/env-inject/inject_env.sh --dry-run   # 只读校验
sh tools/env-inject/inject_env.sh
```

`pairs` 是内部接口（一次输出全部明文），只允许注入器调用；`inject_env.sh` 在内部自设 `AISANDBOX_ALLOW_PAIRS=1`，直接调用 `secretcli pairs` 才会被拒。退出码 0 全部注入，11 部分跳过或部分失败，其他为后端硬故障。

### 单向下行同步

`sync_vault.sh` 把 KDBX 主库复制到本地镜像：主库未变则跳过；iCloud 占位文件先 `brctl download` 并轮询；复制后重算 sha256 比对，不一致即失败；本地镜像被改过则以主库覆盖。

```sh
sh tools/vault-sync/sync_vault.sh
```

launchd 模板在 `tools/vault-sync/*.plist.template`。模板的 `ProgramArguments` 指向 `~/.config/aisandbox/`，先把脚本放到该目录再安装：

```sh
mkdir -p "$HOME/.config/aisandbox"
install -m 755 tools/vault-sync/sync_vault.sh           "$HOME/.config/aisandbox/sync_vault.sh"
install -m 755 tools/secrets-editor/export_secrets.sh   "$HOME/.config/aisandbox/export_secrets.sh"
sed "s|__HOME__|$HOME|g" tools/vault-sync/com.aisandbox.vault-sync.plist.template \
  > "$HOME/Library/LaunchAgents/com.aisandbox.vault-sync.plist"
```

日备份用同样方式处理 `com.aisandbox.env-export.plist.template`。若把 `AISANDBOX_VAULT_SRC` 指向别处，模板里的 `WatchPaths` 要同步改；`StartInterval` 300 秒仍会兜底轮询。

## 环境变量

| 变量 | 作用 | 默认 |
|---|---|---|
| `AISANDBOX_KCH_SERVICE` | 钥匙串服务名 | `aisandbox-secrets` |
| `AISANDBOX_ALLOW_PAIRS` | 放行 `pairs` 内部接口 | 未设（拒绝） |
| `AISANDBOX_LAUNCHCTL` | launchctl 路径（自测可替身） | `/bin/launchctl` |
| `AISANDBOX_EXPORT_DIR` | 加密导出目录 | `~/.config/aisandbox/exports` |
| `AISANDBOX_VAULT_SRC` | 下行同步的主库路径 | `~/.config/aisandbox/vault-src.kdbx` |
| `SECRETMGR_MEMORY_BOOK` | 记忆总册 Markdown 路径 | `~/.config/aisandbox/memory-book.md` |
| `SECRETMGR_SECRETCTL` | GUI 注入器使用的后端路径 | 同级 `secretctl`，否则 `~/.local/bin/secretcli` |
| `SECRETMGR_MEMORY_INJECT` | 注入器脚本路径 | App 资源目录 → 可执行文件同级 |
| `SECRETMGR_BACKUP_DIR` | 构建时二进制备份目录 | `~/.config/aisandbox/binary-backups` |

GUI 另接受一组 `MGR_*` 调试开关（抓图、强制窗口尺寸、只挂菜单栏等），默认关闭，不影响常规使用。

## 安全模型

- 值不进 argv：`set` 走 stdin 或 600 临时件；`get` 走 stdout。
- 不打印明文：`lens` 只报长度，日志只记键名与长度。
- 写入后回读校验；回读失败如实返回非 0，不谎报成功。
- `*_MASTER` 主密码类只入库、不注入环境。
- 注入失败不清空已有环境（全灭保护）；本轮读不到的键保留旧值。
- 删除前先做 age 加密备份，备份成功才删。
- 临时件 600，`trap` 清理；导出目录与镜像 `umask 077`。

残留窗口（已知）：`launchctl setenv` 只能经 argv 传值，同用户进程可读；这是 Apple 接口限制，见 `secret_store.sh` 头注释。

## 许可

MIT，见 `LICENSE`。第三方商标与图标不在本仓库内，品牌归各厂商所有。
