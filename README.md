# 密钥管家 / secretcli

macOS 上的个人密钥管理工具：把 API key、令牌等敏感值存进登录钥匙串，按需注入 launchd 环境变量，并提供命令行与原生 GUI 两个界面。

- **secretctl** — Swift 写的钥匙串后端（Security.framework），值以 UTF-8 Data 直存，不走 `/usr/bin/security`。
- **secretcli** — shell 统一入口（白名单子命令），封装写入后的回读校验与环境注入。
- **密钥管家.app** — SwiftUI 原生 GUI（列表 / 搜索 / 复制 / 显示 / 新增 / 改值 / 改名 / 多选删除）。
- **env-inject** — 登录时把全部密钥注入 launchd 环境；逐条容错，从不把「跳过」当成功。
- **vault-sync** — 把 KDBX 主库单向镜像到本地只读副本，带 sha256 校验与 dataless 轮询。

App 版本：2.74.0（build 158）；后端 `secretctl --version` 是独立版本轴（当前 1.3.3）。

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

推荐用 `build_secretctl.sh`：编译后用**固定自签身份**签名，钥匙串条目才有稳定的
designated requirement（否则 ad-hoc 签名绑的是每次构建都变的 cdhash，重编后逐条重弹
「输入 login 钥匙串密码」；新写入的条目还会显式绑定「程序安装路径」这一 ACL 锚点）。

```sh
cd tools/secrets-editor
sh build_secretctl.sh                     # 默认输出 ./secretctl
```

身份名默认 `aisandbox-codesigning`，可用 `SECRETCTL_SIGN_IDENTITY` 覆盖；本机没有该证书时
脚本会明确报错。只想要一个能跑的二进制、不在意弹框时，可以退回：

```sh
swiftc -O -o secretctl secretctl.swift
```

### 2. 安装命令行入口

```sh
install -m 755 secretctl          "$HOME/.local/bin/secretctl"
install -m 755 secret_store.sh    "$HOME/.local/bin/secretcli"
install -m 755 export_secrets.sh  "$HOME/.local/bin/export_secrets.sh"
```

`secretcli` 依赖同目录下的 `secretctl` 与 `export_secrets.sh`（`export` 子命令转调后者）。三者装在同一处最省事；分开装也能用——`export_secrets.sh`／`inject_env.sh`／`add_secret.sh` 会按同目录、`~/.local/bin`、`~/.config/aisandbox`、`PATH` 的候选顺序回落，全都找不到时 `export` 明确以 rc=9 失败（不再折成 2）。

### 3. GUI（可选）

```sh
sh build_secretmgr.sh
```

脚本会编译 `SecretManager.swift`、生成图标（缺 `AppIcon.icns` 时用 `gen_icon.swift` 现生成）、跑 `--selftest`、ad-hoc 签名，然后**安装到 `/Applications/密钥管家.app` 并启动**。旧实例会先被优雅退出；备份落在 `$SECRETMGR_BACKUP_DIR`（默认 `~/.config/aisandbox/binary-backups`，只留最近 10 份）。不想自动拉起时用 `NO_RELAUNCH=1`。

图标资源未随仓库分发：`gen_icon.swift` 可重新生成 `AppIcon.iconset` 与 `.icns`。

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

登录注入的 launchd 模板是 `tools/vault-sync/com.aisandbox.env-inject.plist.template`（`RunAtLoad`，日志落 `~/.config/aisandbox/env-inject.{log,err}`），安装方式同下行同步模板：

```sh
install -m 755 tools/env-inject/inject_env.sh "$HOME/.config/aisandbox/inject_env.sh"
sed "s|__HOME__|$HOME|g" tools/vault-sync/com.aisandbox.env-inject.plist.template \
  > "$HOME/Library/LaunchAgents/com.aisandbox.env-inject.plist"
launchctl bootstrap gui/$UID "$HOME/Library/LaunchAgents/com.aisandbox.env-inject.plist"
```

注入服务固定为单一值 `aisandbox-secrets.v2`（写死在 `secret_store.sh` 与 `inject_env.sh`，不读环境变量；
设置或改动 `AISANDBOX_KCH_SERVICE` 等变量不会改变登录注入的目标库）。
只有它会 `launchctl setenv` 并登记到 `~/.config/aisandbox/.injected_keys`；`--service aisandbox-memory`
等其他服务只写库＋回读，不碰环境。legacy 库 `aisandbox-secrets` 不在默认注入链路内：需显式
`--service aisandbox-secrets`（或 `AISANDBOX_KCH_SERVICE` 覆盖）才可读写，且同样只写库、不注入、不登记。
登记表按服务分区：其他服务各占 `.injected_keys.<服务名>`；`delete` 只清本分区内的名字。
登记表与注入器共用一把锁（`.injected_keys.lock`），注入器持锁「重读-清理-合并写回」，并发 `set` 的新键不会被丢。
macOS 未随系统提供 `flock(1)`，脚本在 `flock` 缺失时退回同一锁文件的 `mkdir` 原子占位实现。

### 记忆总册注入

`memory_inject.py status|apply|purge` 把记忆总册里的 `ERRTAG` 条目镜像到独立服务 `aisandbox-memory`
（值以 base64 单行存放，`secretctl --service aisandbox-memory get <ID> | base64 -d` 还原）：

- ERRTAG ID 的 `.`／`-` 归一化为 `_`；归一化后撞键＝显式冲突（rc=3，stderr 报两条 ID），不静默覆盖；
  超过 64 字节的 ID 改「前缀＋短哈希」，映射一律写 stderr；
- `apply` 以正文摘要比对，正文改动即覆盖并计 `UPDATED`；
- `list` 故障不会被折成「0 条已注入」，`status`／`apply`／`purge` 一律非 0；
- `purge` 默认先跑 `secretcli --service aisandbox-memory export` 备份，备份失败不删任何条目；
  实删数输出 `PURGED=<n>`，有删除失败 rc≠0；`--no-backup` 显式跳过备份。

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

## 回归测试

三套 harness 全部用假后端＋假 launchctl＋临时 HOME，不碰真实钥匙串／launchd：

```sh
sh   tools/env-inject/selftest.sh              # 注入器：逐条容错／全灭保护／并发合并
sh   tools/secrets-editor/test_registry_partition.sh
     # 登记表分区、共用锁与丢更新、delete 对称、export service 透传、多布局回落、plist 模板、
     # 单一注入服务（环境变量不再影响注入、legacy 服务只写库）
python3 tools/secrets-editor/test_memory_inject.py
     # ERRTAG 冲突与映射、摘要比对 UPDATED、list 故障非 0、purge 备份与计数
```

## 环境变量

| 变量 | 作用 | 默认 |
|---|---|---|
| `AISANDBOX_KCH_SERVICE` | 钥匙串服务名 | `aisandbox-secrets.v2` |
| `AISANDBOX_KCH_KEYCHAIN` | 钥匙串库路径（export 链路透传用） | 未设（系统默认） |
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
- 钥匙串条目创建时显式写入 ACL（信任本程序安装路径），配合固定自签身份，重编后不再逐条弹
  login 钥匙串密码；明文查看的认证门在 GUI 侧（`withValueAuth`，Touch ID／Apple Watch／登录密码）。
- `*_MASTER` 主密码类只入库、不注入环境；除 `aisandbox-secrets.v2` 外的其他服务（如 `aisandbox-memory`）同样只入库、不碰环境。
- 注入失败不清空已有环境（全灭保护）；本轮读不到的键保留旧值。
- 删除前先做 age 加密备份，备份成功才删。
- 临时件 600，`trap` 清理；导出目录与镜像 `umask 077`。

服务名说明：唯一注入服务固定为 `aisandbox-secrets.v2`，与旧条目（`aisandbox-secrets`）互不覆盖；
旧库用 `secretcli --service aisandbox-secrets ...` 仍可读写，但仅写库、不注入环境。

残留窗口（已知）：`launchctl setenv` 只能经 argv 传值，同用户进程可读；这是 Apple 接口限制，见 `secret_store.sh` 头注释。

## 许可

MIT，见 `LICENSE`。第三方商标与图标不在本仓库内，品牌归各厂商所有。
