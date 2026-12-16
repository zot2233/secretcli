# secretcli v3 返工 — 第 3 轮独立复核报告

| 项 | 值 |
|---|---|
| 复核轮次 | 第 3 轮（上限 3 轮；FAIL 即停，不再开第 4 轮） |
| 复核席 | 质量门禁工程师（只读，不改业务代码） |
| 被复核对象 | 实施提交 `be5e3cd`（父 `75167a7`）＋ `secretcli_v3.patch` ＋ `evidence/01–05` |
| 基线 | `75167a7008e53971dbd97660eb4b69889fbc2e52` |
| 复核副本 | `/tmp/r3v`（clone 自本任务工作区，检出 `75167a7` 后 `git apply` 补丁） |
| 复核日期 | 2026-12-16（UTC 11:23–11:30 取证） |
| 复核执行结论 | **PASS**（流程完整、读数可复跑，见 §4–§7） |
| 被复核对象结论 | **FAIL**（2 项：R-9a 服务口径回归 → R-1 主路径功能阻断；R-1 备份未与被删库同源） |
| 三态口径 | 仅 PASS / FAIL / UNVERIFIED；静态证据不升 PASS；Swift/macOS 专有项保持 UNVERIFIED |

> 工具可用性声明：`code-review-lead` / `result-review-gate` / `review-verdict-ledger` 在本席工具清单中**不可用**。
> 本报告采用等价手工流程：独立副本复跑 → 逐条对验收口径 → 补充反例探针 → 双结论。
> PII 纪律：本报告与补丁/证据只出现计数与掩码，不含任何真实密钥值。

---

## 1. Spec（本轮复核的范围 / 边界 / 验收口径）

### 1.1 范围

1. 核对补丁与提交内容是否一致、能否在 `75167a7` 干净应用。
2. 独立复跑实施席声明的全部 Linux 可验读数（语法、编译、自测、harness、基线负对照、git、PII）。
3. 逐条核 R-1…R-9 与 F9–F16 的验收口径。
4. 判断 D1 / D5 / D7 未覆盖项是否属「明确接受的风险」且有文档依据。
5. 重点复核行为变化：CLI `delete` 强依赖 age、GUI 内部 delete 带 `--no-backup`、`set` rc 9/6 分流、
   记忆注入同步语义、age 指纹 TOFU；README 与实现一致性。
6. 仓库卫生：未 push / 未改远端 / 未改写历史 / 未删原件 / 补丁与 commit 一致 / 工作树干净 / 不碰 AIOMCP。

### 1.2 边界（Non-Goals）

1. 不实施、不返工、不改任何业务代码；不改仓库工作树（全部实验在 `/tmp` 副本）。
2. 不编译 Swift（沙箱无 `swiftc`/Xcode）；Swift 变更只做静态交付复核，运行结论 UNVERIFIED。
3. 不运行真实钥匙串 / launchd / codesign / iCloud / Touch ID。
4. 不评价调度层、传输层、AIOMCP 及其动画。
5. 不把「未实施」写成 PASS；不把静态证据升为 PASS；不使用第四态。
6. 真实密钥/证件号只报计数与掩码。

### 1.3 验收口径（PASS / FAIL / UNVERIFIED 判据）

| 结论 | 判据 |
|---|---|
| PASS | 有可复跑命令与读数，且满足 v2 对应条目的验收口径；纯文档项以文本命中＋句读一致为准 |
| FAIL | 可复现地不满足验收口径，或引入与 README 承诺冲突的功能回归 |
| UNVERIFIED | 依赖 macOS/Swift 运行时或本沙箱无法执行；不得以静态推断替代 |

### 1.4 可复跑命令

```sh
# 1) 干净副本 + 补丁
git clone /workspace/secretcli-4t239h4e /tmp/r3v && cd /tmp/r3v
git checkout 75167a7008e53971dbd97660eb4b69889fbc2e52
git apply --check /trae/shared/agv2_1e1b803160daab335d3ebf8627616c2b2daff05a/secretcli-r3/secretcli_v3.patch
git apply        /trae/shared/agv2_1e1b803160daab335d3ebf8627616c2b2daff05a/secretcli-r3/secretcli_v3.patch

# 2) 一键证据（本席副本，日志落 /tmp/r3-ev）
EV=/tmp/r3-ev REPO=/tmp/r3v sh /tmp/r3-ev/run_all.sh

# 3) 基线负对照
mkdir -p /tmp/base-repo && git -C /tmp/r3v archive 75167a7 | tar -x -C /tmp/base-repo
REPO=/tmp/base-repo sh /tmp/r3-ev/harness.sh

# 4) 本席补充探针（标准安装布局 / 服务口径 / 边界）
sh /trae/shared/agv2_a040becc38a96342396ab1edd9d114a1adfbd6a3/r3-secretcli-review/evidence/standard.sh
sh /trae/shared/agv2_a040becc38a96342396ab1edd9d114a1adfbd6a3/r3-secretcli-review/evidence/probe.sh
```

---

## 2. 补丁与提交一致性

| 检查 | 命令 | 读数 | 结论 |
|---|---|---|---|
| 补丁可应用 | `git apply --check` | 7 文件全部通过，rc=0 | PASS |
| 补丁完整度 | `wc -l` | 752 行 | PASS |
| 改动面 | `git diff --stat 75167a7` | 7 文件 **+337 / −63** | PASS（与声称一致） |
| 与 commit 内容一致 | 应用后 `git hash-object` 对比补丁 `index` 后像 | 7/7 全等（`9d68161/90ebe67/86d4ac4/…/69bf28e`） | PASS |
| 工作树 | 应用并本地提交后 `git status --porcelain` | 0 行 | PASS |

说明：`be5e3cd` 对象只存在于实施席沙箱，本席无法直接读取该 commit；
但补丁后像 blob 哈希与补丁 `index` 行逐文件全等，等价证明「补丁 = 该提交的文件内容」。

---

## 3. 独立复跑读数

| # | 项目 | 命令 | 读数 | 结论 |
|---|---|---|---|---|
| 1 | shell 语法 | `sh -n`（git ls-files '*.sh'） | **9/9 SYNTAX-OK** | PASS |
| 2 | Python 编译 | `python3 -m py_compile memory_inject.py` | **PY-COMPILE-OK**（3.13.5） | PASS |
| 3 | 注入器自测 | `sh tools/env-inject/selftest.sh` | **PASS=47 FAIL=0**，RC=0 | PASS |
| 4 | v3 harness | `REPO=/tmp/r3v harness.sh` | **PASS=72 FAIL=0** | PASS（但见 §5：用例盲区） |
| 5 | 基线负对照 | `REPO=/tmp/base-repo harness.sh` | **PASS=32 FAIL=40** | PASS（区分度成立） |
| 6 | git | `status / diff --stat` | 工作树 0 行；7 文件 +337/−63 | PASS |
| 7 | PII/密钥 8 类 | 只报计数 | **8/8 files_with_match=0** | PASS |
| 8 | 远端 | `git rev-parse origin/main` | `75167a7`；本仓无 `be5e3cd` | 未 push（一致） |

证据：`evidence/01-syntax-selftest.log`、`02-harness.log`、`03-git.log`、`04-scan.log`、`05-harness-baseline.log`。

---

## 4. 关键发现（FAIL）

### FAIL-1【中／功能阻断】`export_secrets.sh` 的后端解析改坏服务口径 → `secretcli delete` 在标准安装下必失败

**改动点**：`tools/secrets-editor/export_secrets.sh:29-31`

```sh
if [ -x "$HERE/secretctl" ]; then STORE="$HERE/secretctl"
elif [ -x "$HERE/secretcli" ]; then STORE="$HERE/secretcli"
else STORE="$HOME/.local/bin/secretcli"; fi
```

**冲突事实链**

- `secretctl.swift:61`：`var service = "aisandbox-secrets"`（**legacy 默认**）。
- `secret_store.sh:35`：`SVC="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"`（wrapper 默认 **.v2**）。
- `README.md:204-205`：免弹修复默认落到 `aisandbox-secrets.v2`，legacy 是另一个库。
- README 安装章节（`README.md:55-58`）把 `secretctl`、`secretcli`、`export_secrets.sh` **三者同装 `~/.local/bin`**。
- 基线 `export_secrets.sh:22` 的 `STORE="$HOME/.local/bin/secretcli"` 走 **wrapper**，服务默认 `.v2`。

v3 改为「同目录 `secretctl` 优先」，在标准安装下命中的是**裸后端**，`list/get` 不带 `--service`，
于是导出读的是 **legacy `aisandbox-secrets`**，而 wrapper/GUI/其余命令都在 `.v2`。

**独立实测（标准三件套布局，假后端按 `--service` 分库，`aisandbox-secrets.v2` 有 K1、legacy 为空）**

| 对象 | `secretcli export` | `secretcli delete K1` | 后端调用 |
|---|---|---|---|
| 基线 `75167a7` | **RC=0，归档 1 份** | **RC=0，K1 已删** | `…/secretctl --service aisandbox-secrets.v2 list` |
| v3 `be5e3cd` | **RC=1「没有条目」归档 0 份** | **RC=8「删除前备份失败」，K1 未删** | `…/secretctl list`（**无 --service**） |

读数来源：`evidence/12-standard-install.log`（完整日志）。
另：v3 单脚本安装（`~/.config/aisandbox/export_secrets.sh` + 回落 wrapper）时走 `.v2`，正常——
即「同目录 secretctl 优先」这一条恰好在唯一被文档化的安装布局下破坏主路径。
（`evidence/11-service-layout.log`）

**为何 72 项 harness 没拦住**：harness 的假后端**忽略 `--service`**，只记 argv；
H9-a 只断言「调用了 `T/secretctl`」且 rc=0（`harness.sh:383`），而实施席自己的日志里已经能看到
`secretctl|list` 没有 `--service`（`02-harness.log` H1-b 序列）。因此 **PASS=72 不能覆盖该回归**。

**影响**：`secretcli delete`（默认安装）对所有已迁移到 `.v2` 的用户**完全不可用**（rc=8，fail-closed）；
`secretcli export` 导出的是 legacy 库（空库时 rc=1，非空时导出旧数据）。
这同时使 R-9a 的「修好路径」目标与 R-1 的「删除前必有备份」目标在本轮同时落空。

**判定：R-9a = FAIL；R-1 = FAIL（主路径功能阻断）。**

---

### FAIL-2【中／备份语义失真】备份与被删库不同源：`--service` / `--keychain` 未传给备份

**事实链**

- `secret_store.sh:259-263` 的 `export` 分支：`exec /bin/sh "$HERE/export_secrets.sh"`，**不带 SVC/KC**。
- `export_secrets.sh` 只用自身默认（wrapper 的 `.v2` 或裸后端 legacy），无法感知 `delete` 的 `--service S` / `--keychain P`。
- `secret_store.sh:176` 的 `runbin delete "$KEY"` 却使用 `--service S`。

**独立实测（为隔离 FAIL-1，在临时副本上把解析顺序改为 wrapper 优先，模拟修复后的世界）**

命令：`secretcli --service OTHER delete K1`（K1 在 `OTHER`，`.v2` 仅 K2）

| 读数 | 值 |
|---|---|
| RC | **0** |
| 归档内容键名 | **`[K2]`（不含被删的 K1）** |
| 后端调用 | `… --service aisandbox-secrets.v2 list/get K2` → `… --service OTHER delete K1` |

即：**备份"成功"、删除"成功"，但被删键不在备份里**，直接违背 R-1 的「备份成功才删」语义。
README:205 明确支持 `--service aisandbox-secrets` 读写旧库，因此这不是臆造用法。

读数来源：`evidence/14-service-isolated.log`（该日志为修复假设下的隔离验证）。

**判定：R-1 附加 FAIL（备份未与被删库同源）。**

---

## 5. 逐条核验（R-1…R-9 / F9–F16）

| 编号 | 验收口径要点 | 独立读数 | 结论 |
|---|---|---|---|
| R-1 | 备份失败 rc=8 且未删；成功时 export 先于 delete；README 一致 | H1-a/b/c/d/e 全 PASS（`02-harness.log`）；但标准布局下 delete 恒 rc=8（FAIL-1），`--service` 场景备份不同源（FAIL-2） | **FAIL** |
| R-2 | exists rc 1⇒9；6⇒6 且不含「并发删除」；0⇒注入 1 次 | rc1=9 / rc6=6 / rc0=0；文案与 launchctl 次数全 PASS；补充探针 rc=7 也落 rc=6（`10-probe-edge.log`） | **PASS** |
| R-3a | 接受现状 + README 写明「本用户全部进程可读」 | `README.md:194-196,207-209` 命中 | **PASS（文档）**；macOS 实测 **UNVERIFIED** |
| R-3b | 168/181 口径自洽 | `README.md:185-186` 加「例外＝环境注入」，与 207-209 自洽 | **PASS（文档）** |
| R-4 | list 故障 status/purge 非 0；delete 故障 purge≠0 且无 PURGED=1；正文变更 UPDATED=1 | H4-a/b/c/d 全 PASS；补充探针 get 失败落 FAILED=1（非 UPDATED） | **PASS** |
| R-5 | 指纹 600；篡改 rc=9 且归档数不变；ROTATE=1 重写打印新旧 | H5-a/b/c/d 全 PASS；补充：公钥行尾空白归一化有效、指纹目录自动创建 | **PASS（机制）**；标准布局下导出本身被 FAIL-1 阻断，TOFU 已先写指纹（观察项） |
| R-6 | `.`/超长 ID 归一化；两轮幂等 | H6-a/b 全 PASS；补充：同前缀 71 字符 ID 哈希不同、长度 64、字符集合法 | **PASS** |
| R-7 | README:46 unsigned 退化警告 | `README.md:49-52` 命中；未实现自检（D5） | **PASS（文档）**；DR 语义 **UNVERIFIED** |
| R-8 | 失败不再静默；`--require-acl` 失败 rc=6 且不写库 | 静态：`secretctl.swift:235-252,269-274,520-528` 结构正确；无 `swiftc` | **UNVERIFIED** |
| R-9a | 同目录后端优先 + README 明示回落 | 字面口径 H9-a/b PASS；但服务口径错误导致主路径回归（FAIL-1） | **FAIL** |
| R-9b | README:26 改强依赖 + 用法给检测命令 | `README.md:26,127-131` 命中，「age（可选）」已消失 | **PASS（文档）** |
| F9 | 保留环境变量并标注调试用 | `README.md:179`、`secretctl.swift:221-223` | **PASS（文档/注释）** |
| F10 | 仅改注释，两条注释不再矛盾 | 两条注释已改写并交叉引用（`SecretManager.swift:1371-1375,1913-1919,1946-1952`） | **PASS（静态文本）** |
| F11 | 白名单放行两个只读路径变量 | 静态：`SecretManager.swift:984-988`；运行效果需 macOS | **UNVERIFIED** |
| F12 | 两脚本补 `umask 077`，47 项自测保持 | `secret_store.sh:31`、`inject_env.sh:14` 命中；selftest 47/47 | **PASS** |
| F12b | 新建目录 0700 | 静态：`secretctl.swift:140-143`；且仅对新建目录生效 | **UNVERIFIED** |
| F13 | `pairs --exclude-master` 且不改 rc | 静态：`secretctl.swift:368-373,400`；未接入 `inject_env.sh`（D7 接受） | **UNVERIFIED** |
| F14–F16 | 三条 README 说明 | `README.md:199,200,201` 命中 | **PASS（文档）** |

---

## 6. D1 / D5 / D7 判定（不得把未实施写成 PASS）

| 项 | 是否「明确接受的风险」 | 文档依据 | 判定 |
|---|---|---|---|
| D1（R-3a 接受现状，不改架构） | 是 | spec §1 D1、§7；README:194-196 已声明暴露范围 | 接受项；**不记 PASS**，macOS 可读性 UNVERIFIED |
| D5（R-7 仅文档，不实现签名自检） | 是 | spec §1 D5、§7；README:49-52 退化警告 | 接受项；**不记 PASS**，DR 语义 UNVERIFIED |
| D7-a：`inject_env.sh` 的 `STORE` 硬编码 | 是（未纳入 D7 范围） | spec §7 有记录；但理由「由 launchd 模板固定从 `~/.local/bin/secretcli` 调用」**表述不精确**——模板调用的是 `inject_env.sh`，硬编码在该脚本内部（`inject_env.sh:15`） | 接受项；**不记 PASS**；建议下轮修正理由措辞 |
| D7-b：`pairs --exclude-master` 未接入注入器 | 是（F13 可选部分） | spec §7 写明「会把跳过明细交给后端，令自测用例 6 失效」；selftest 47/47 保持 | 接受项；**不记 PASS** |

结论：四项均属「明确接受的风险且有文档记录」，但 D7-a 的理由表述需修正；
以上均**不构成 PASS**，也不因未实施而单独判 FAIL。

---

## 7. 行为变化与 README 一致性

| 行为变化 | 实现读数 | README | 判定 |
|---|---|---|---|
| CLI `delete` 强依赖 age | 无 age/备份失败 ⇒ rc=8 且不删（H1-a、P2）；**但默认布局下即使有 age 也 rc=8**（FAIL-1） | `README.md:26,117-118,127-131` | 文档一致；行为 FAIL（FAIL-1） |
| GUI 内部 delete 带 `--no-backup` | 4 处调用点：`SecretManager.swift:1233,1241,1266,1763`；批量删除 `1841` 先 `StoreOp.backup()`，重试删旧键 `1756` 先备份；改名链两处不备份（spec §7 已接受） | `README.md:193`「`--no-backup` 是唯一的显式豁免」 | **PASS（静态）**；运行 UNVERIFIED |
| `set` rc 9/6 分流 | 1⇒9（"已消失"）、其它非 0⇒6（"无法确认条目状态"），launchctl 未调用（H2-a/b/c、P3） | spec §4 记录 GUI 未改分支，rc=6 落 `.err` | **PASS** |
| 记忆注入「只补齐→同步」 | 正文变更 UPDATED=1、读回一致、二轮幂等（H4-c/d、P8） | README 未单列，spec §6.2 已记录 | **PASS（Linux）**；GUI 未消费 UPDATED（观察项） |
| age 指纹 TOFU | 首写 600、篡改 rc=9 且归档不变、ROTATE 重写打印新旧（H5） | `README.md:197-198,177-178` | **PASS（机制）** |
| `--service`/`--keychain` 与备份 | 备份不感知 SVC/KC（FAIL-2） | README:205 支持旧库 `--service` 读写 | **FAIL** |
| README「与 memory_inject.py 同口径」 | export 为三步解析，memory_inject 为两步（无 `HERE/secretcli`） | `README.md:61-63` | 轻微措辞不精确（非阻断） |

补充观察（非本轮阻断，建议记录）：

1. 指纹文件被清空（存在但为空）时按「首次」处理，静默重新 TOFU（`10-probe-edge.log` P5）。
2. `secretcli delete` 对不存在键：store 非空 ⇒ rc=7；store 为空 ⇒ rc=8（基线恒 rc=7，`10-probe-edge.log` P2/P2b）。
3. GUI `MemoryInject.status()/applyAll()` 不消费 rc：故障时显示 `0/0` 或 `失败 -1 条`（静态）。
4. `delete --no-backup K1`（选项前置）⇒ rc=2；README 只承诺后置写法，属预期。

---

## 8. 仓库卫生 / PII

| 检查 | 读数 | 结论 |
|---|---|---|
| 未 push / 未改远端 | 本仓 `origin/main=75167a7`；`be5e3cd` 不存在于本仓对象库 | PASS（一致） |
| 未改写历史 | 补丁单父提交，基线 `75167a7` 为祖 | PASS |
| 未删原件 | 补丁仅 7 文件增删行，无文件删除 | PASS |
| 补丁 = 提交内容 | 7/7 后像 blob 哈希全等 | PASS |
| 工作树干净 | 应用后本地提交 `status` 0 行；实施席 `03-git.log` 亦 0 行 | PASS |
| 不碰 AIOMCP 动画 | 补丁路径不含 AIOMCP | PASS |
| PII/密钥 8 类 | 全部 `files_with_match=0`（只报计数） | PASS |
| 真实值进入报告/补丁 | 未发现；本报告只含计数与掩码 | PASS |

本席未修改 `/workspace/secretcli-4t239h4e`：复核后 `HEAD=75167a7`、`git status --porcelain=0`、
分支 `trae/agent-cf28aef223990fb8` 保持不变。

---

## 9. 双结论

### 9.1 复核执行结论：**PASS**

- 补丁在干净副本上可应用，7/7 文件后像哈希与补丁一致。
- 实施席声称的 Linux 读数**全部独立复现**：`sh -n` 9/9、`py_compile` OK、selftest 47/47、
  harness 72/0、基线负对照 32/40、+337/−63、PII 8 类 0。
- 逐条核验与补充反例探针完成，读数已固化到共享盘 `evidence/`。

### 9.2 被复核对象结论：**FAIL**

- **FAIL-1**：R-9a 的 `STORE` 解析改为「同目录裸 `secretctl` 优先」，使导出落到 legacy
  `aisandbox-secrets` 而非 `.v2`；标准安装布局下 `secretcli delete` 恒 rc=8、`secretcli export` rc=1，
  **主路径功能阻断**，且与其自身 R-9a/R-1 目标相反。
- **FAIL-2**：`export`/`delete` 未把 `--service`/`--keychain` 传给备份；实测 `--service OTHER delete K1`
  返回 rc=0、删除成功，但归档只含 `.v2` 的 K2，**被删键不在备份里**，R-1 的备份承诺失真。
- 其余：R-2/R-3a/R-3b/R-4/R-5（机制）/R-6、F9/F10/F14–F16 按上表；Swift/macOS 专有项一律 UNVERIFIED；
  D1/D5/D7 属明确接受项，均未记 PASS。

---

## 10. 返工项清单（本轮 FAIL，按约定停止，不再开第 4 轮复核）

| # | 优先级 | 返工项 | 验收口径（可复跑） |
|---|---|---|---|
| 1 | 必须 | `export_secrets.sh` 的后端解析必须保留 `.v2` 服务语义：优先同目录 **`secretcli`（wrapper）**；若必须用裸 `secretctl`，则每次调用显式加 `--service "${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"` | 标准三件套（`~/.local/bin`）布局：`secretcli export` rc=0 且归档含 `.v2` 键；`secretcli delete K` rc=0 且 K 被删 |
| 2 | 必须 | 备份必须与被删库同源：`secret_store.sh` 的 `delete`→备份链路把 `SVC`/`KC` 传给 `export_secrets.sh`（参数或环境变量），或对非默认 `--service/--keychain` 的 `delete` 明确拒绝并提示 | `secretcli --service OTHER delete K1`：归档包含 K1；或 rc≠0 明确拒绝且不删除 |
| 3 | 必须 | 修 harness 盲区：假后端按 `--service` 分库；断言 `export` 的 `list/get` 带 `--service aisandbox-secrets.v2`；新增本条回归用例 | harness 在基线红、v3 修复后绿；日志可见 `--service` |
| 4 | 建议 | 修正 `README.md:61-63`「与 memory_inject.py 同口径」措辞（实际为三步 vs 两步） | 文本一致 |
| 5 | 建议 | 修正 spec §7 对 `inject_env.sh` 硬编码的理由表述（模板调用的是 `inject_env.sh`，不是 `secretcli`） | 文本一致 |
| 6 | 观察 | 记录：空指纹文件静默重 TOFU；空库删不存在键 rc=8；GUI 不消费 `memory_inject` rc | 写入下轮 findings |

> 第 1、2 项为阻断项；修复后需重新提供证据并走独立复核（按本轮约定，本轮不预开第 4 轮）。

---

## 11. 证据索引（共享盘）

目录：`/trae/shared/agv2_a040becc38a96342396ab1edd9d114a1adfbd6a3/r3-secretcli-review/evidence/`

| 文件 | 内容 |
|---|---|
| `01-syntax-selftest.log` | 本席复跑：9/9 语法、py_compile、selftest 47/47 |
| `02-harness.log` | 本席复跑：PASS=72 FAIL=0 |
| `03-git.log` | 本席副本：status 0 行、+337/−63 |
| `04-scan.log` | PII 8 类计数 0 |
| `05-harness-baseline.log` | 基线负对照：PASS=32 FAIL=40 |
| `10-probe-edge.log` | 边界探针（空库删除、指纹清空、ROTATE、get 失败、norm_key 等） |
| `11-service-layout.log` | 服务口径探针（裸后端 vs wrapper） |
| `12-standard-install.log` | **FAIL-1 决定性读数**：基线与 v3 的标准布局对比 |
| `13-service-false-backup.log` | `--service` 场景备份不含被删键 |
| `14-service-isolated.log` | 隔离 FAIL-2（模拟修复 FAIL-1 后） |
| `*.sh` | 上述探针脚本（只读仓库，全部在临时 HOME 内） |
