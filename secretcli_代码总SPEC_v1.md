# secretcli 代码总 SPEC v1

只读审查产物。未修改任何源码、脚本或配置。

| 项 | 值 |
|---|---|
| 仓库 | secretcli（`zot233` 团队仓库 `secretcli`） |
| 分支 / 提交 | `trae/agent-4c9e9b12e86ae9ce` / `75167a7`（merge: v2.73／v2.74 线） |
| 代码基线 | App 2.74.0 (build 158)；后端 `secretctl 1.3.3` |
| 审查范围 | 仓库内全部源码子集：`tools/secrets-editor/`、`tools/env-inject/`、`tools/vault-sync/` |
| 审查方式 | 静态阅读 + Linux 沙箱可执行部分（shell/Python 语法、注入器自测、wrapper 打桩行为） |
| 验证环境 | Linux x86_64，无 `swiftc`、无 `Security.framework`、无钥匙串、无 `launchctl`、无 `age`、无 iCloud |
| 三态约定 | **PASS**＝已实测或可判定的确定性结论；**FAIL**＝已证实与契约不符；**UNVERIFIED**＝需 macOS 真机／需运行期证据 |

结论先行：仓库的**进程分层与错误码体系是清晰且自洽的**，注入器与 wrapper 的可离线部分实测通过；但存在
4 处已证实或可判定的契约缺口（F1–F4），以及 1 组必须回 macOS 才能定论的凭据链路（钥匙串 ACL、
`Security.framework`、`LAUTH`、`launchd`）。

---

## 0. 阅读约定

- 本文所有行号对应当前 `75167a7`。
- 「值」＝密钥明文；「条目」＝钥匙串中 `kSecClassGenericPassword` 的一条记录，由 `service + account(=键名)` 唯一确定。
- 文中的 PASS/FAIL/UNVERIFIED 只对**该项结论**负责，不推断未列出的行为。
- 涉及 `Security.framework`、`SecAccess`、`LAContext`、`launchctl`、`codesign`、iCloud `brctl` 的结论一律 UNVERIFIED。

---

## 1. 结论先行

### 1.1 已证实为 PASS 的项

| ID | 结论 | 证据 |
|---|---|---|
| P-1 | 全部 9 个 shell 脚本语法合法 | `sh -n` 全部返回 0（本沙箱实测） |
| P-2 | `memory_inject.py` 语法合法 | `python3 -m py_compile` 返回 0 |
| P-3 | 登录注入器自测 11 组 / 47 项全过 | `sh tools/env-inject/selftest.sh` → `PASS=47 FAIL=0`（假 store ＋ 假 launchctl ＋ 临时 HOME） |
| P-4 | `pairs` 内部接口门禁生效 | 无 `AISANDBOX_ALLOW_PAIRS=1` 时 rc=2 且拒绝；设 1 时透传到后端 |
| P-5 | 子命令后置全局选项被拒绝 | `secretcli list --service X` → rc=2，提示前置写法 |
| P-6 | `status` 三态映射正确 | 后端 `exists` rc=0/1/6 → wrapper rc=0(`set`)/1(`absent`)/6(`error(rc=6)`) |
| P-7 | 写入后回读失败返回专用 rc=8，不谎报成功 | 打桩 `get` rc=6 → wrapper rc=8 且提示「未注入环境」 |
| P-8 | `*_MASTER*` 键不注入环境 | 打桩验证：`set KDBX_MASTER` 只走 `set`＋回读 `get`，无 `exists`／无 `setenv` |
| P-9 | GUI 不直连 Security.framework，全部经 `secretcli` | `SecretManager.swift` 无 `SecItem*`／`SecKeychain*`／`import Security` |
| P-10 | 明文不经 argv 进入后端 | 写入走 `--stdin-file`（600 临时件）或 stdin；`get` 走 stdout |

### 1.2 已证实 / 可判定的 FAIL

| ID | 问题 | 级别 | 证据 |
|---|---|---|---|
| F1 | **钥匙串故障被误报成「条目已消失（并发删除）」**，返回 rc=9 并跳过环境注入 | 中 | 打桩 `exists` rc=6 → wrapper 输出「写入后条目已消失（并发删除），跳过环境注入」rc=9；GUI 再把 rc=9 归入「写入失败」，用户会以为没写进去，实际值已落库 |
| F2 | **GUI 子进程环境白名单丢弃 `SECRETMGR_*` 与 `AISANDBOX_KCH_SERVICE`**，README 声明的相关覆盖在 GUI 路径失效 | 中 | `SecretManager.swift:974-984` 只透传 `HOME/TMPDIR/LANG/PATH/代理`；`memory_inject.py` 依赖 `SECRETMGR_MEMORY_BOOK`、`SECRETMGR_SECRETCTL`（`memory_inject.py:11-14`），GUI 经 `runProc("/bin/sh", …)` 调它（`:2837-2846`） |
| F3 | **登录注入缺少 launchd 资产**：文档承诺「登录时注入」，仓库只提供 `vault-sync` 与 `env-export` 两个 plist 模板，无 `inject_env.sh` 的 LaunchAgent 模板 | 中 | `tools/vault-sync/*.plist.template` 仅两个；`README.md:121-128` 只给手工执行方式 |
| F4 | `add_secret.sh` 直调 `launchctl getenv`，不读 `AISANDBOX_LAUNCHCTL` 替身，与其他脚本的可测性约定不一致 | 低 | `add_secret.sh:84` |

> 说明：F1／F2 属实现与契约不一致，不是「未验证」；F3／F4 属交付物缺口。四者均**不影响**钥匙串数据本身的一致性。

### 1.3 必须回 macOS 才能定论的 UNVERIFIED

后端编译与签名、钥匙串 ACL 免弹效果、`SecAccess` 路径锚点、Touch ID／Apple Watch 门、`launchctl setenv`
实际可见性、GUI 启动即锁与 Dock-less、剪贴板 30 秒自清、`age` 导出、iCloud dataless 轮询、launchd 定时任务
—— 明细见 §9。

---

## 2. 架构与模块边界

### 2.1 组件清单

| 层 | 组件 | 语言 / 形态 | 职责 | 关键文件 |
|---|---|---|---|---|
| 入口层 | `secretcli` | POSIX sh | 白名单子命令、全局选项解析、写入后回读校验、环境注入／清理、注入清单维护 | [secret_store.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secret_store.sh) |
| 后端层 | `secretctl` | Swift + Security.framework | 钥匙串唯一读写实现（UTF-8 Data 直存）、文件锁串行化、`pairs` 全量导出、`migrate-from-login` | [secretctl.swift](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secretctl.swift) |
| 交互录入 | `add_secret.sh` | sh | 隐藏输入两次确认，值经 stdin | [add_secret.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/add_secret.sh) |
| 登录注入 | `inject_env.sh` + `selftest.sh` | sh | `pairs` → 逐条 `launchctl setenv`，逐条容错、全灭保护、失效清理 | [inject_env.sh](file:///workspace/secretcli-ukhcowhg/tools/env-inject/inject_env.sh) |
| 加密备份 | `export_secrets.sh` | sh | 全量明文入 600 临时件 → `age -r` 公钥加密 → 轮转 30 份 | [export_secrets.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/export_secrets.sh) |
| GUI | `SecretManager.swift` | SwiftUI + AppKit + LocalAuthentication | 列表／搜索／复制／显示／新增／改值／改名／多选删除；唯一后端入口 `StoreOp` | [SecretManager.swift](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/SecretManager.swift) |
| 记忆总册 | `memory_inject.py/.sh` | Python 3 + sh | ERRTAG 条目 → 独立服务 `aisandbox-memory`，逐条 base64 单行 | [memory_inject.py](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/memory_inject.py) |
| 下行同步 | `sync_vault.sh` | sh | KDBX 主库 → 本地只读镜像，sha256 校验，单向 | [sync_vault.sh](file:///workspace/secretcli-ukhcowhg/tools/vault-sync/sync_vault.sh) |
| 构建 | `build_secretctl.sh` / `build_secretmgr.sh` | sh | 固定自签身份签名；GUI 打包安装并自检 | [build_secretctl.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/build_secretctl.sh)、[build_secretmgr.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/build_secretmgr.sh) |

### 2.2 调用拓扑

```
                 ┌──────────────┐   Process.exec (env 白名单)   ┌───────────────┐  flock  ┌──────────────────┐
  SwiftUI GUI ──▶ │  secretcli   │ ────────────────────────────▶ │  secretctl    │ ──────▶ │ Security.framework│
  (StoreOp)      │  (sh 白名单)  │                                │  (Swift)      │        │ login.keychain-db │
                 └──────┬───────┘                                └───────┬───────┘        └──────────────────┘
                        │ exec export_secrets.sh                         │ pairs / list / get
                        ▼                                                ▼
                 ┌──────────────┐                                ┌───────────────┐
                 │  age 公钥加密 │                                │ inject_env.sh │──▶ launchctl setenv
                 └──────────────┘                                └───────────────┘
```

- GUI 侧子进程超时 10/30 秒，超时先 SIGTERM 子孙、2 秒后 SIGKILL（[SecretManager.swift:967-1032](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/SecretManager.swift#L967-L1032)）。
- 后端侧文件锁：读共享锁 `LOCK_SH`、写独占 `LOCK_EX`，25 秒上限（[secretctl.swift:130-163](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secretctl.swift#L130-L163)）。GUI 单次超时 30 秒 > 锁上限 25 秒，留 5 秒余量。

### 2.3 模块边界（硬约束）

| 约束 | 实现状态 |
|---|---|
| 钥匙串只允许 `secretctl` 触碰 | PASS（静态）：GUI 无 Security 导入；`memory_inject.py` 只调后端 |
| GUI 只经 `secretcli`，不直调 `secretctl` | PASS：`storePath = ~/.local/bin/secretcli`（`SecretManager.swift:15`） |
| 值不进 argv | PASS：写入用 stdin／`--stdin-file`；`get` 走 stdout。**例外**：`launchctl setenv` 只能 argv（§5.3） |
| 值不落日志 | PASS（静态）：日志只写键名／长度／状态；`SKIPREAD` 只带键名与 OSStatus |
| 不改调度层／传输层 | 本 SPEC 不涉及（secretcli 无队列／多上游概念） |

### 2.4 版本与产物

- `secretctl --version` → `secretctl 1.3.3`（[secretctl.swift:86-89](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secretctl.swift#L86-L89)）。
- GUI `CFBundleShortVersionString=2.74.0`、`CFBundleVersion=158`、`LSMinimumSystemVersion=27.0`、`LSUIElement=true`（[build_secretmgr.sh:41-69](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/build_secretmgr.sh#L41-L69)）。
- 仓库不含二进制／`.app`／图标中间产物（`.gitignore`）；`tools/secrets-editor/EmptyKeysTemplate.png` 随仓分发。

---

## 3. 钥匙串与凭据数据流

### 3.1 键空间

| 维度 | 取值 |
|---|---|
| `kSecClass` | `kSecClassGenericPassword` |
| `kSecAttrService` | 默认 `aisandbox-secrets.v2`（wrapper，`secret_store.sh:30`）；后端裸调默认 `aisandbox-secrets`（`secretctl.swift:58`）；记忆总册独立服务 `aisandbox-memory`（`memory_inject.py:13`） |
| `kSecAttrAccount` | 键名，正则 `[A-Za-z0-9_]{1,64}`（`secretctl.swift:92-99`） |
| 值 | UTF-8 `Data` 直存，禁 LF／CR／NUL，非空（`secretctl.swift:390-397`） |
| 附加 | 创建时写显式 `SecAccess`，信任「本程序安装路径」（`secretctl.swift:213-232`） |

> 服务名双默认值是**已文档化**的历史兼容（`README.md:178-179`）：`.v2` 用于免弹迁移，旧库 `aisandbox-secrets` 仍可经 `--service` 读写。任何绕过 wrapper 的裸调都落在旧库 —— 见风险 R-6。

### 3.2 写入流（`secretcli set KEY`）

```
stdin / --stdin-file(600)
   └─▶ secretctl set：去 1 个协议尾 LF → 拒 LF/CR/NUL/空 → withLock
          ├─ SecItemUpdate（命中即更新，ACL 不变）
          └─ 未命中 → SecItemAdd（service/account/data + SecAccess(安装路径)）
   └─▶ wrapper 回读 secretcli get KEY（同一 --keychain）
          ├─ 失败 → rc=8「已写入但回读失败，未注入环境」
          ├─ 键名匹配 *_MASTER* → rc=0，不注入
          ├─ exists 复查（rc≠0 一律视为「条目消失」→ rc=9）  ← F1
          └─ launchctl setenv KEY VALUE → 成功则登记 ~/.config/aisandbox/.injected_keys(600)
```

关键点：
- 写入失败码：`2` 名非法 / `3` 含换行或 NUL / `4` 输入文件不存在 / `5` 空值 / `6` 钥匙串错误。
- 重试 6 次、每次 60 ms，耗尽后返回最后一次真实 `OSStatus`（`secretctl.swift:234-267`）。
- `makeTrustedAccess` 失败时**静默降级**为默认 ACL（`:249-251`），无告警 —— 见风险 R-5。

### 3.3 读取 / 显示 / 复制流（GUI）

| 动作 | 认证门 | 后端调用 | 明文生命周期 |
|---|---|---|---|
| 列表刷新 | 锁定态直接 return | `list`（键名）＋ 逐键 `status`（并发 4，60 秒整批上限） | 不读值 |
| 显示值 | `withValueAuth`（会话级） | `get` | 写入 `rows[i].value`；失焦／锁定／改值即清空 |
| 复制值 | `withValueAuth` | `get` | 主线程写剪贴板，声明 `ConcealedType`/`TransientType`，`PasteGuard` 30 秒按 `changeCount` 自清 |
| 每次点击查看详情 | `authEveryTime`（不复用会话态） | `get` | 同上 |
| 重复 token 扫描 | `withValueAuth` | `get` 全量 | 仅内存算 SHA256，摘要不打印、不落盘 |
| 复制名字 | 无 | 无 | 仅键名 |

证据：[SecretManager.swift:1504-1524](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/SecretManager.swift#L1504-L1524)（显示）、`:1678-1701`（复制）、`:1939-1977`（会话级门）、`:1910-1937`（每次门）、`:1862-1871`（解锁只认鼠标）、`:1980-1999`（锁定清态）。

### 3.4 删除流

`secretcli delete KEY` → `secretctl delete`：
- `errSecItemNotFound` → rc=7（条目不存在）；
- 其他非 0 → rc=6（真失败），**不再与 7 混用**（`secretctl.swift:269-274`）；
- rc=0／7 后 wrapper 调 `launchctl unsetenv`，失败 rc=10（GUI 记为「成功带警告」）；
- 仅当键存在于 `.injected_keys` 时才 `unsetenv`，不碰公共变量（`secret_store.sh:130-158`）。
- GUI 删除前强制 `secretcli export` 加密备份，备份失败即中止（`SecretManager.swift:1825-1856`）。

### 3.5 改名流（字节级）

1. `validName(new)` → `existsState(new)` 三态（故障即中止，不覆盖）；
2. `get old` 原始字节（含 1 个协议 LF），非 UTF-8 直接中止；
3. 600 临时件 → `set new`；
4. `get new` 回读，**长度 + SHA256 逐字节一致**才继续；
5. `delete old`；失败返回 `.coexist` 红标，界面提供「重试删除旧键」，红标落盘 `secretmgr.coexist.json`（只含键名）。

证据：[SecretManager.swift:1193-1244](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/SecretManager.swift#L1193-L1244)、`:1743-1771`。

### 3.6 登录注入流

```
inject_env.sh（自设 AISANDBOX_ALLOW_PAIRS=1）
  └─ secretcli pairs ─▶ secretctl pairs
        逐键：键名合法性 → 读值 → 空值/非UTF-8/LF/CR/NUL 跳过（stderr 只写键名）
        rc=11 表示"部分跳过，其余已输出"
  └─ 逐行 KEY<TAB>VALUE：
        畸形行/非法键名 → 不回显，计数
        *_MASTER* → 跳过并提示
        launchctl setenv → 成功入 .injected_keys 临时表
  └─ 判定：全灭保护（0 注入且有跳过 → rc=11 且不清环境）
  └─ 失效清理：旧清单里本次没有、且不在 SKIPREAD/FAIL 的键 → unsetenv
  └─ 原子替换清单（mv），600
```

跳过分类语义（`inject_env.sh:47-52`）：`SKIPREAD`＝本轮读不到（保留旧值）；`SKIPEMPTY/SKIPUTF8/SKIPNL`＝值已失效（fail-closed 清出环境）。

### 3.7 加密备份流

`secretcli export` → `export_secrets.sh`：`list` 独立判 rc → 逐键 `get` 写入 600 临时件（单引号转义）→
`age -r <pub>` 写 `.part` 临时名 → 校验成功才 `mv` 为 `backup-YYYYMMDD.env.age` → `chmod 600` → 仅保留最近 30 份。
任何一键取值失败即中止导出（不允许不完整备份）。证据：[export_secrets.sh:54-100](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/export_secrets.sh#L54-L100)。

### 3.8 KDBX 下行同步

`sync_vault.sh`：主库不存在→rc=0 跳过；0 字节→`brctl download` 轮询 20 秒；先判「本地镜像被改」再判「主库未变」；
复制到 `.tmp` → 重算 sha256 与主库比对 → 一致才 `mv` 覆盖 → 写 stamp(600)。失败只落 `vault-sync.log`（600，1 MB 轮转）。
证据：[sync_vault.sh:41-99](file:///workspace/secretcli-ukhcowhg/tools/vault-sync/sync_vault.sh#L41-L99)。

### 3.9 记忆总册注入

`memory_inject.py`：解析 `<!-- ERRTAG id=… -->` 分段（同 id 取最后一次）→ 目标服务 `aisandbox-memory` →
逐条 base64 成单行写入（规避后端「值禁换行」）→ 已存在即跳过 → 输出 `TOTAL/INJECTED/ADDED/SKIPPED/FAILED`。
不写环境、不进备份、不混入主服务（`memory_inject.py:18-84`）。

### 3.10 状态文件与日志（全部只含键名／状态）

| 路径 | 权限 | 内容 | 写入者 |
|---|---|---|---|
| `~/.config/aisandbox/.injected_keys` | 600 | 本工具注入过的键名 | `secret_store.sh`、`inject_env.sh` |
| `~/.config/aisandbox/.secretctl.lock` | 600 | 空文件（flock 载体） | `secretctl` |
| `~/.config/aisandbox/secretmgr.meta.json` | 600 | 键名→备注／修改时间 | GUI |
| `~/.config/aisandbox/secretmgr.coexist.json` | 600 | 旧名→新名 | GUI |
| `~/.config/aisandbox/secretmgr.boot.log` | 未显式 | 锁定／解锁／策略状态 | GUI |
| `~/.config/aisandbox/secretmgr.menubar.txt` | 未显式 | 菜单栏自检戳（含 `policy=`） | GUI |
| `~/.config/aisandbox/vault-sync.log[,.1]` | 600 | 同步结果与 sha256 | `sync_vault.sh` |
| `~/.config/aisandbox/.secretmgr.gui.lock` | 600 | 单实例 flock | GUI |
| `TMPDIR/aisandbox-secretmgr-*.stdin` | 600 | 待写入值（用完即删，1 小时后清扫） | GUI |

---

## 4. 接口契约

### 4.1 `secretcli` 子命令（对外白名单）

| 子命令 | 参数 | stdout | 语义 |
|---|---|---|---|
| `list` | — | 每行一个键名 | 只列键名 |
| `get KEY` | 合法键名 | 值 + 恰好 1 个 LF | 值原文 |
| `set KEY` | stdin 或 `--stdin-file P` | 成功提示（`--quiet` 抑制） | 写库 → 回读 → 注入环境 |
| `delete KEY` / `unset` | 合法键名 | 成功提示 | 删库 → 清环境（限清单内） |
| `exists KEY` | 合法键名 | 无 | 只回退出码 |
| `status KEY` | 合法键名 | `set` / `absent` / `error(rc=N)` | 三态 |
| `has KEY` | 合法键名 | 无 | `status` 静默别名 |
| `lens` | — | `KEY<TAB>字节长度` | 值不上屏；用于 GUI 长度列 |
| `export` | **不接受任何参数** | 导出摘要 | 转调 `export_secrets.sh` |
| `pairs` | 需 `AISANDBOX_ALLOW_PAIRS=1` | `KEY<TAB>VALUE` | **内部接口**，一次输出全部明文 |
| `version` / `--version` | — | `secretctl 1.3.3` | 透传后端版本 |
| 其他 | — | — | rc=2，列可用子命令 |

### 4.2 全局选项

`--service S` / `--keychain P` / `--quiet|-q` —— **必须位于子命令之前**；后置一律 rc=2
（`secret_store.sh:51-77`，P-5 实测）。后端自身允许选项出现在任意位置（`secretctl.swift:62-77`），二者不一致，
以 wrapper 规则为准。

### 4.3 退出码矩阵

**后端 `secretctl`**（`secretctl.swift:12-15`）

| rc | 含义 |
|---|---|
| 0 | 成功 |
| 1 | 未找到 |
| 2 | 用法／键名非法 |
| 3 | 值含换行、回车或 NUL |
| 4 | 输入文件不存在 |
| 5 | 值为空 |
| 6 | 钥匙串错误（含删除失败） |
| 7 | 条目不存在／migrate 失败 |
| 11 | `pairs` 部分跳过（其余已输出） |

**包装 `secretcli`**（`secret_store.sh:17-21`）

| rc | 含义 | 备注 |
|---|---|---|
| 0 | 成功 | |
| 1 | 未找到 / `absent` | |
| 2 | 用法／键名非法／选项位置错／`pairs` 门禁 | |
| 3 / 5 | 值非法 / 空值 | 透传 |
| 6 | 钥匙串错误 | |
| 7 | 删除失败或条目不存在 / `lens` 取值失败 | |
| 8 | 已写入但回读失败 | P-7 实测 |
| 9 | 未找到 `secretctl`（127 类）／写入后条目复查失败 | **两种语义共用**，见 F1、R-1 |
| 10 | 环境变量设置或清除失败 | |
| 11 | `pairs` 部分跳过 | |
| 64 | `status`/`has` 缺参 | |

**注入器**：0 全注入；11 部分跳过／部分失败；其他＝`pairs` 硬故障原样透出（`inject_env.sh:11`）。
**导出**：0 成功；1 无条目／加密失败；6 列举失败；8 取值失败导致备份不完整；9 缺依赖（`age`／`secretcli`）。
**同步**：0 成功或跳过；1 失败（未物化／复制／校验）。
**记忆总册**：0 成功；1 有失败项；2 用法；9 总册或依赖缺失。

### 4.4 stdout / stderr 协议

- `get`：**值后恰好追加 1 个 LF**。消费方只允许剥 1 层（`stripFramingLF`，`SecretManager.swift:226-231`）；值本身不含 LF（写入时拒绝），故实际不会出现「双 LF」歧义；历史迁移条目若自带尾换行需按 UNVERIFIED 处理。
- `pairs`：`KEY<TAB>VALUE` 行协议。键名先过 `isValidKey`，值含 LF/CR/NUL 直接跳过（`secretctl.swift:344-370`）；跳过明细只写 stderr 的 `SKIPREAD/SKIPEMPTY/SKIPUTF8/SKIPNL/SKIPINVALID` 行，**永不含值**。
- `lens`：`KEY<TAB>整数字节长度`；解析失败即丢弃该行（`parseLensLine`，`:219-224`）。
- `status`：`set` / `absent` / `error(rc=N)` 三态，且 `status` **只答「条目在不在」**，不核验 launchd 环境（`secret_store.sh:160-173`），GUI 文案已同步为「在库／不在库」。

### 4.5 键名与值约束

| 约束 | 值 | 执行点 |
|---|---|---|
| 键名 | `[A-Za-z0-9_]{1,64}`，大小写敏感 | 后端 `isValidKey`；GUI `validName`（`\A…\z` 整串）；shell `case` 过滤 |
| 值长度 | ≥1 字节 | 后端 rc=5 |
| 值字符 | 禁 LF、CR、NUL；TAB 允许 | 后端 rc=3 |
| 协议尾 | `set` 只剥 1 个尾 LF | `secretctl.swift:390-392` |
| 主密码类 | 键名匹配 `*_MASTER*` 只入库、不注入 | wrapper `:111-113`、注入器 `:75` |

### 4.6 环境变量契约

| 变量 | 作用 | 默认 | 消费方 |
|---|---|---|---|
| `AISANDBOX_KCH_SERVICE` | 服务名覆盖 | `aisandbox-secrets.v2` | wrapper（**GUI 不下传**，F2） |
| `AISANDBOX_ALLOW_PAIRS` | `pairs` 门禁 | 未设＝拒绝 | wrapper |
| `AISANDBOX_LAUNCHCTL` | `launchctl` 替身 | `/bin/launchctl` | wrapper／注入器（`add_secret.sh` 未用，F4） |
| `AISANDBOX_EXPORT_DIR` | 导出目录 | `~/.config/aisandbox/exports` | `export_secrets.sh` |
| `AISANDBOX_VAULT_SRC` | 同步主库 | `~/.config/aisandbox/vault-src.kdbx` | `sync_vault.sh` |
| `AISANDBOX_TRUSTED_APP_PATH` | 覆写 ACL 信任锚路径 | 取 argv[0] 真实路径 | `secretctl`（`selfTrustPath`） |
| `SECRETMGR_SECRETCTL` / `SECRETMGR_MEMORY_BOOK` / `SECRETMGR_MEMORY_INJECT` | GUI／注入器路径覆盖 | 同级 → 默认路径 | `memory_inject.py`、GUI（**后两者在 GUI 子进程中失效**，F2） |
| `SECRETMGR_BACKUP_DIR` | 构建备份目录 | `~/.config/aisandbox/binary-backups` | 构建脚本 |
| `MGR_*` | 验收／截图／外观开关 | 全关 | GUI（**子进程不下传**，属安全设计） |

### 4.7 GUI ↔ `secretcli` 契约（`StoreOp`）

| 方法 | 调用 | 成功判定 | 失败语义 |
|---|---|---|---|
| `valueOf` | `get` | rc=0 且 UTF-8 可解码 | 返回 nil（非 UTF-8 也返回 nil，不静默变空串） |
| `existsState` | `exists` | 0/1/其他 | 三态 |
| `injectState` | `status` | 同上 | `fault(msg)` |
| `lens` | `lens` | rc=0 | 异常键名计数并提示 |
| `setKey` | `set --stdin-file` | 0 | 8/10 单列 warn；9 落 err（F1） |
| `addKey` | `exists` → `set` | 先三态查重 | 故障即中止 |
| `renameKey` | `get`→`set`→`get`→`delete` | 字节级一致 | `done`/`coexist`/`failed` |
| `backup` | `export` | 0 | 失败即中止后续删除／改值 |
| `deleteKeys` | `delete` ×N | 0/7 成功；10 成功带警告；其他失败 | 逐条记账 |

### 4.8 文件与权限契约

- 目录 `~/.config/aisandbox`：GUI／同锁创建时 `0700`（`SecretManager.swift:49-53`）；`sync_vault.sh` 仅新建时 `chmod 700`。
- 所有凭据中间件：`0600`（临时 stdin、清单、meta、coexist、stamp、日志、导出档）。
- 导出目录：`umask 077`（`export_secrets.sh:21`）。
- 构建产物签名：`secretctl` 用固定自签身份 `aisandbox-codesigning`（`build_secretctl.sh:22-31`）；GUI ad-hoc 签名（`build_secretmgr.sh:78`）。

---

## 5. 安全边界

### 5.1 信任模型

信任 **当前登录用户**，不防御同用户下的任意进程。边界外的威胁只有两类被真正考虑：**跨用户**与**明文意外外泄通道**
（argv、日志、临时文件、剪贴板、屏幕、备份）。

### 5.2 已实现的控制

| 威胁 | 控制 | 状态 |
|---|---|---|
| 值出现在 `ps` | 写入走 stdin／600 临时件；读取走 stdout | PASS（F1 无关） |
| 值出现在日志 | 只记键名／长度／OSStatus；`sha8` 仅 `--verbose` | PASS（静态） |
| 非 ASCII 值被转十六进制 | 直存 UTF-8 `Data`，不经 `/usr/bin/security` | UNVERIFIED（需真机） |
| 并发写竞争 | 后端文件锁 + 6 次重试 | UNVERIFIED（需真机钥匙串） |
| 未授权程序读条目 | 创建时写显式 `SecAccess`（信任安装路径）+ 固定自签身份 | UNVERIFIED |
| 重编后逐条弹密码 | 路径锚点替代 cdhash 锚点 | UNVERIFIED |
| 明文查看无门 | GUI `LAContext.deviceOwnerAuthentication`（Touch ID／Watch／密码），锁定即失效 | UNVERIFIED |
| 剪贴板长期驻留 | `PasteGuard` 30 秒 + `changeCount` 归属校验 + 锁定／退出清 | UNVERIFIED（需真机） |
| 备份不完整 | 任一条目取值失败即中止导出 | PASS（静态）+ UNVERIFIED（`age`） |
| 私钥与密文同处 | 仅公钥参与加密；私钥在 `~/.config/aisandbox/age.key`（600） | UNVERIFIED |
| 主密码进环境 | `*_MASTER*` 双端过滤 | PASS（P-8） |
| 注入失败清空环境 | 全灭保护 + `SKIPREAD` 豁免 | PASS（P-3 用例 3/8） |
| 启动即锁被自动解开 | `requestUnlock` 只认真实鼠标手势 | UNVERIFIED（需真机） |

### 5.3 非目标与残余窗口

1. **`launchctl setenv` 只能经 argv 传值**：同用户进程可读（`secret_store.sh:6-8` 已声明，Apple 接口限制）。
   这是本工具最大的固有暴露面，且注入是"全局"的（新启动的任何应用都能读到）。
2. **`AISANDBOX_ALLOW_PAIRS=1` 不是安全边界**：任何同用户进程都能设置它并导出全量明文；真正的边界是钥匙串 ACL 弹窗。
3. **GUI 明文显示**：`sharingType = .readOnly` 默认允许截屏／录屏（用户令，与 Passwords 一致）；`MGR_PRIVATE=1` 才置 `.none`。
4. **备注字段**：`secretmgr.meta.json` 的 note 是明文自由文本，用户可能把敏感信息写进去。
5. **`AISANDBOX_TRUSTED_APP_PATH`**：可覆写 ACL 信任锚，属"同用户自降门槛"，不构成跨用户提权。
6. **`--keychain` 指向任意钥匙串**：只校验文件存在与可打开，不限制范围（属预期能力）。
7. **debug 开关**：`MGR_UNLOCKED=1` 跳过锁定标志（不动 `valueAuthOK`），`MGR_CAPTURE`/`MGR_SNAPSHOT*` 可自动截图；均默认关闭且 GUI 子进程不下传。

### 5.4 凭据纪律核对（静态）

| 检查 | 结果 |
|---|---|
| 源码中出现 `print(value)` / 日志拼值 | 未发现 |
| 值作为命令行参数 | 未发现（唯一例外 `launchctl setenv`，在 shell 层，属已知窗口） |
| 值写入持久文件 | 仅 600 临时 stdin（`defer` 删除 + 1 小时清扫）与 600 明文导出临时件（`trap` 删除） |
| toast／错误文本回显值 | 未发现：错误文本取自 `stderr`，后端从不输出值 |
| GUI 明文缓存 | `KeyRow.value` 内存态，失焦／锁定／改值即清空 |

---

## 6. 错误处理

### 6.1 分层策略

| 层 | 策略 |
|---|---|
| 后端 `secretctl` | 硬故障 `die(msg, rc)`；`pairs` 逐条容错（单条失败不影响整轮，rc=11） |
| 包装 `secretcli` | 严格透传后端 rc；对"已写入但后续步骤失败"给专用码（8/9/10），不合并成失败或成功 |
| 注入器 | 三类计数（跳过／失败／畸形）+ 全灭保护 + 失效清理豁免 |
| GUI | 三态 `InjectState`／`ExistsState`；`list` 失败保留旧表并标 `listError`；子进程超时与管道排空超时都算失败；代次令牌作废旧结果 |
| 导出／同步 | 失败即中止，不留半截档；同步失败只落日志不影响主链路 |

### 6.2 三态与 fail-closed

- `exists` 的三态（0/1/其他）是全局地基：GUI 改名、新增查重、删除判定、`status` 都依赖它；**故障绝不折算成"不存在"**（`SecretManager.swift:1110-1122`）。
- 注入器的 `SKIPREAD` 与 `SKIPEMPTY/SKIPUTF8/SKIPNL` 语义相反：前者保留旧值，后者必须清出环境（fail-closed）。
- `status` 与 `injectState` 的命名仍为 `injected`，但含义是"条目在库"；这是**已知的语义收敛**，文案已改，代码标识符未改。

### 6.3 跳过记账口径

`pairs` 五类跳过（读失败／空值／非 UTF-8／多行／键名非法）× 注入器三类（跳过／畸形行／setenv 失败）
全部进 stderr 汇总并决定最终 rc；`rc=11` 与"明细不可读"都不得落回 0（`inject_env.sh:123-149`，P-3 用例 10）。

### 6.4 已知误报 / 误判

| 现象 | 根因 | 影响 |
|---|---|---|
| rc=9 文案「条目已消失（并发删除）」 | `exists` 非 0 一律当消失 | 钥匙串故障被误述；GUI 显示"写入失败"（F1） |
| `secretcli set` 成功但环境未注入时 rc=0 | `*_MASTER*` 分支直接 exit 0 | 预期行为，但调用方无法区分"注入"与"未注入" |
| `--storetest` 断言「set 后已注入」 | 断言用 `StoreOp.injected`＝`status`＝条目存在 | 测试名不副实：并未核验 launchd 环境（`SecretManager.swift:4015-4016`） |
| `lens` 取值失败整体 rc=7 | 逐键 `get` 聚合 | 单条 ACL 未授权即整表失败（`secret_store.sh:182-215`） |

---

## 7. 测试与验收

### 7.1 现有测试资产

| 资产 | 覆盖 | 运行环境 | 状态 |
|---|---|---|---|
| `tools/env-inject/selftest.sh` | 注入器 11 组：全成功／部分跳过／全灭／硬故障／dry-run／主密码／setenv 失败／X-02 保留／X-04 畸形行／X-03 无明细／B-1 失效清理 | 纯 sh，假 store/launchctl | **PASS 47/47（本沙箱实测）** |
| GUI `--selftest` | 纯逻辑：正则、协议解析、三态文案、表单装配、重复分组 | macOS | UNVERIFIED |
| GUI `--storetest` | 真实链路：写／读／改名／非 UTF-8／重名／清理（只用 `AIS_SELFTEST_MGR_*`） | macOS + 真钥匙串 | UNVERIFIED |
| GUI `--dupselftest` | 真库重复 token 扫描（只出键名 + sha8） | macOS + 真钥匙串 | UNVERIFIED |
| 构建期门禁 | `build_secretmgr.sh` 编译后立即 `--selftest`，失败即中断 | macOS | UNVERIFIED |
| **缺口** | `secretctl.swift`、`secret_store.sh`、`export_secrets.sh`、`sync_vault.sh`、`memory_inject.py` 均无自动化测试 | — | FAIL（覆盖率） |

### 7.2 本沙箱已执行（可复现）

```sh
# 1) 语法
for f in tools/secrets-editor/*.sh tools/env-inject/*.sh tools/vault-sync/sync_vault.sh; do sh -n "$f"; done   # 全 0
python3 -m py_compile tools/secrets-editor/memory_inject.py                                                    # 0

# 2) 注入器自测
sh tools/env-inject/selftest.sh        # PASS=47 FAIL=0

# 3) wrapper 打桩（临时目录，假 secretctl + 假 launchctl）
#    已验证：pairs 门禁、后置选项拒绝、status 三态、set rc=8、*_MASTER* 不注入、rc=9 误述
```

未执行／不可执行：任何 Swift 编译、任何 `SecItem*`、任何 `LAContext`、任何 `launchctl`、`age`、`brctl`。

### 7.3 验收口径（建议固化）

| 编号 | 验收项 | 命令 / 观察 | 通过判据 |
|---|---|---|---|
| A-1 | 后端语法与版本 | `secretctl --version` | 输出 `secretctl 1.3.3` |
| A-2 | 写入与回读 | `printf 'v' \| secretcli set T1; secretcli get T1` | rc=0，stdout=`v` |
| A-3 | 值不进 argv | 写入同时 `ps -ef \| grep -v grep \| grep 'v'` | 无命中 |
| A-4 | 空值／换行／NUL | `printf '' \| secretcli set T`、`printf 'a\nb' \| …` | rc=5 / rc=3 |
| A-5 | 键名边界 | 65 字符、`a-b`、`a b` | rc=2 |
| A-6 | 三态 | `secretcli status T`（存在／删除后／`--keychain` 指向不存在文件） | `set` / `absent` / `error(rc=6)` |
| A-7 | 注入 | `secretcli set T2` 后 `launchctl getenv T2` | 等于写入值 |
| A-8 | 主密码不注入 | `secretcli set KDBX_MASTER` 后 `launchctl getenv KDBX_MASTER` | 空 |
| A-9 | 删除清环境 | `secretcli delete T2` 后 `launchctl getenv T2` | 空 |
| A-10 | 注入器 dry-run | `sh tools/env-inject/inject_env.sh --dry-run` | rc=0，无 setenv |
| A-11 | 注入器部分跳过 | 手工让某条 ACL 拒读 | rc=11，stderr 含键名与「始终允许」提示 |
| A-12 | 备份完整性 | `secretcli export` | rc=0，产物 600，`age -d` 可还原 |
| A-13 | GUI 启动即锁 | 冷启动观察 | 无列表数据、只留解锁按钮 |
| A-14 | 解锁需真实点击 | 启动后等待 10 秒不操作 | 仍处锁定态 |
| A-15 | 剪贴板自清 | 复制值后等待 30 秒 | 剪贴板被清空且 toast 提示 |
| A-16 | 改名一致性 | GUI 改名后 `get` 新名、`exists` 旧名 | 值字节一致，旧名不存在 |

---

## 8. 已知风险与改进路线

| ID | 风险 | 级别 | 证据 | 建议 |
|---|---|---|---|---|
| R-1 | rc=9 承载两种语义（缺后端 / 条目复查失败），且把钥匙串故障说成「并发删除」 | 中 | F1 实测 | `exists` 返回 rc=6 时改报「写入后无法确认条目状态（rc=6）」，并让 GUI 单列 warn；或为"复查失败"新增 rc=12 |
| R-2 | GUI 子进程环境白名单丢 `SECRETMGR_*` / `AISANDBOX_KCH_SERVICE` | 中 | F2 | 白名单显式追加这三个键（仍排除 `AISANDBOX_ALLOW_PAIRS`、`MGR_*`） |
| R-3 | 登录注入无 LaunchAgent 模板，文档承诺与交付物不一致 | 中 | F3 | 补 `com.aisandbox.env-inject.plist.template`（`RunAtLoad`+`StartInterval`），或在 README 明确"需手工挂载" |
| R-4 | `launchctl setenv` argv 暴露 + 全局可见 | 中（受 Apple 限制） | §5.3.1 | 中期方向：不把值放环境，改为按需包装器（`exec` 前从钥匙串取）；短期至少在文档与「设置」中明示 |
| R-5 | `makeTrustedAccess` 失败静默降级默认 ACL | 中低 | `secretctl.swift:249-251` | 失败时向 stderr 打一行诊断（不含值），或 `--verbose` 下告警 |
| R-6 | 服务名双默认：裸调 `secretctl` 落旧库 `aisandbox-secrets` | 中低 | `secretctl.swift:58` vs `secret_store.sh:30` | 统一默认，或将后端默认改为 `.v2` 并保留 `--service aisandbox-secrets` 兼容 |
| R-7 | `.injected_keys` 无锁读改写（append / awk 重写） | 中低 | `secret_store.sh:34-46`、`inject_env.sh:120` | 复用 `.secretctl.lock` 或独立 flock；或把清单并入钥匙串服务元数据 |
| R-8 | `*_MASTER*` 子串匹配过宽／过窄 | 低 | `secret_store.sh:111`、`inject_env.sh:75` | 明确为后缀 `_MASTER` 或白名单后缀表，并写入契约 |
| R-9 | `requestUnlock` 只认真实鼠标 → 键盘／辅助功能用户无法解锁 | 低（可用性） | `SecretManager.swift:1862-1871` | 增加"键盘触发需二次确认"的显式通道，或用「一次性 nonce + 1 秒内有效」替代设备事件判定 |
| R-10 | README 承诺的 `withValueAuth` 30 秒有效期与实现（会话级）不符 | 低（文档） | `SecretManager.swift:1907-1910` 注释 vs `:1939-1944` | 注释改为"会话级，锁定即失效" |
| R-11 | `secretmgr.boot.log` 无轮转；`meta.json` 备注为明文 | 低 | `:150-159`、`:143-146` | 日志按大小轮转；备注字段加"请勿存放敏感信息"提示或本地加密 |
| R-12 | `lens` 逐键读值，ACL 未授权时整表失败，且 GUI 超时 30 秒 | 低 | `secret_store.sh:182-215` | 主列表已改走 `list`+`status`；`lens` 仅保留给 `--dupselftest`，可标注"仅诊断用" |
| R-13 | 无 `secretctl`／wrapper／export／sync 自动化测试 | 中 | §7.1 缺口 | 把本次沙箱用的「假后端」打法固化为 `tools/secrets-editor/selftest.sh`；真实链路留给 macOS |
| R-14 | `add_secret.sh` 不走 `AISANDBOX_LAUNCHCTL` | 低 | F4 | 改为 `LC="${AISANDBOX_LAUNCHCTL:-/bin/launchctl}"` 并复用 |
| R-15 | `export.log` / `export.err` 由 launchd 创建，权限未显式收窄 | 低 | `com.aisandbox.env-export.plist.template` | 模板加 `Umask 077`；或在脚本入口 `touch`+`chmod 600` |

改进顺序建议：R-1、R-2、R-5、R-13 → R-3、R-6、R-7 → 其余。

---

## 9. macOS 真机验证项

> 以下全部 **UNVERIFIED**（Linux 沙箱无 `swiftc`、无 `Security.framework`、无钥匙串、无 `launchctl`）。

| 编号 | 验证项 | 步骤 | 通过判据 |
|---|---|---|---|
| M-1 | 后端可编译 | `sh build_secretctl.sh` | 输出 `BUILD OK`、`identity=…`、designated requirement 行 |
| M-2 | 固定身份签名 | `codesign -dv --verbose=4 secretctl` | Authority＝自签身份；重编后 designated requirement 不变 |
| M-3 | 免弹 ACL | 写入新条目 → 重编并替换二进制 → `get` | 不弹「输入 login 钥匙串密码」 |
| M-4 | 显式 `SecAccess` 生效 | `security dump-keychain` 查看条目 ACL | 信任项含程序安装路径 |
| M-5 | 并发写 | 8 进程并发 `secretcli set` 同名/异名 | 无 `-25299` 竞争失败；锁文件 600 |
| M-6 | 非 ASCII 值 | `set` 含中文/emoji 的值后 `get` | 字节完全一致，不是十六进制 |
| M-7 | `pairs` ACL 拒读容错 | 对某条取消授权后跑注入器 | rc=11，其余条目正常注入，stderr 只含键名 |
| M-8 | `launchctl` 注入可见性 | `secretcli set T` 后新开终端 `env \| grep T` | 可见（预期），并记录 argv 暴露窗口 |
| M-9 | 登录注入 | 挂 LaunchAgent 后重新登录 | 全部非 `*_MASTER*` 键在环境；`_MASTER` 不在 |
| M-10 | 注入器全灭保护 | 全部条目取消授权后注入 | rc=11 且旧环境未被清空 |
| M-11 | GUI 启动即锁 | 冷启动 | 无受保护列表；仅解锁按钮；`secretmgr.boot.log` 记录 `locked -> true` |
| M-12 | 解锁手势闸 | 启动后 10 秒内不操作／外部 AXPress | 不自动解锁；日志记录 ignored |
| M-13 | 生物识别门 | 显示值／复制值 | 弹 Touch ID／Watch／密码；取消即不显示 |
| M-14 | 剪贴板自清 | 复制后等 30 秒；期间复制别的内容 | 前者被清；后者不被误清 |
| M-15 | 锁屏／失焦清态 | 显示值后切走窗口 | 明文立即收起 |
| M-16 | Dock-less | 运行后看 Dock／`secretmgr.menubar.txt` | 无瓦片；`policy=accessory` |
| M-17 | 自检三连 | `--selftest` / `--storetest` / `--dupselftest` | 分别 PASS；`storetest` 自造键已清理 |
| M-18 | 导出与还原 | `secretcli export` → `age -d` | rc=0；产物 600；还原内容与库一致 |
| M-19 | 导出轮转 | 连续导出 31 次 | 仅留 30 份，删除清单在 stderr |
| M-20 | KDBX 同步 | 放置主库 → `sh sync_vault.sh`；再改主库；再改镜像 | 未变跳过；变更才复制；镜像被改则以主库覆盖；无半截档 |
| M-21 | iCloud dataless | 主库为占位文件 | 触发 `brctl download`，20 秒内物化成功或明确失败 |
| M-22 | 记忆总册 | `memory_inject.sh status/apply` | `INJECTED == TOTAL`；`aisandbox-memory` 条目值可 `base64 -d` 还原 |
| M-23 | GUI 环境白名单 | 设 `SECRETMGR_MEMORY_BOOK` 指向别处后从 GUI 触发记忆注入 | 验证 F2 是否成立（当前判断：覆盖不生效） |
| M-24 | 锁文件超时 | 人为长时间占用 `.secretctl.lock` | 25 秒后报「等待文件锁超时」，GUI 30 秒超时先于/后于锁超时的实际表现 |

---

## 10. 附录：文件与关键行号索引

| 文件 | 关键位置 |
|---|---|
| [secretctl.swift](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secretctl.swift) | 参数解析 L58-89；键名校验 L92-99；锁 L130-163；ACL 锚点 L213-232；写入 L234-267；删除 L269-274；列举 L276-304；`pairs` L340-375；`set` L377-403；`migrate` L405-524 |
| [secret_store.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/secret_store.sh) | 接口与 rc 声明 L11-25；清单与替身 L30-46；全局选项 L51-77；`set` 链 L95-128；`delete` L130-158；`status`/`has` L160-180；`lens` L182-215；`export` L217-221；`pairs` L223-230 |
| [SecretManager.swift](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/SecretManager.swift) | 单实例 L44-75；剪贴板 L78-117；共存／元数据 L120-184；子进程 L967-1044；临时件 L1061-1088；`StoreOp` L1099-1273；改名 L1193-1244；三态 L21-40；解锁／认证 L1862-1999；刷新 L2004-2104；记忆注入 L2812-2849；自检 L3959-4093；入口 L4313-4475 |
| [inject_env.sh](file:///workspace/secretcli-ukhcowhg/tools/env-inject/inject_env.sh) | `pairs` 调用 L39-52；逐行注入 L58-88；全灭保护 L95-101；失效清理 L103-121；最终判定 L123-149 |
| [export_secrets.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/export_secrets.sh) | 公钥解析 L33-39；临时件 L44-47；逐键取值 L62-82；加密改名 L91-100；轮转 L102-108 |
| [sync_vault.sh](file:///workspace/secretcli-ukhcowhg/tools/vault-sync/sync_vault.sh) | dataless L43-56；本地被改检测 L62-71；复制校验 L78-98 |
| [memory_inject.py](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/memory_inject.py) | 条目解析 L18-38；存在性 L41-46；apply L61-84 |
| [add_secret.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/add_secret.sh) | 三态查重 L56-71；写入与回读 L74-85 |
| [build_secretctl.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/build_secretctl.sh) | 身份校验 L22-31 |
| [build_secretmgr.sh](file:///workspace/secretcli-ukhcowhg/tools/secrets-editor/build_secretmgr.sh) | 编译与自检 L15-19；Info.plist L41-69；签名与安装 L78-107 |
| [README.md](file:///workspace/secretcli-ukhcowhg/README.md) | 安全模型 L166-181；用法 L103-119；登录注入 L121-128 |

—— 文档结束（未修改任何代码）。
