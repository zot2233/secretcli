# 最终独立复核报告 · R2 轮（2026-12-20 Loop · 第 2 轮）

- 复核席：质量门禁工程师（只读；本轮未起第二证伪席，改由自写隔离探针复现，理由见 §0.1）
- 复核对象：**R1 规格修订**（`defect_spec_v2_r1.md` + `spec_v2_r1_addendum.md`）与 **R2 测试/注入器修复**（bundle HEAD `fe57433`，父 `41e8783`，基线 `d7fbf9c`）
- 时点：2026-12-20 12:03 – 12:12 CST（命令与读数见 `final_review_r2_evidence.log`、`acceptance_03.md`）
- 三态口径：PASS / FAIL / UNVERIFIED。**UNVERIFIED 不折算为通过**，也不用于抵扣 FAIL。
- 操作边界：未改任何业务代码、未提交、未 push、未改 main/历史、未动 `gui/` 与 Swift、未写归档；全部探针在 `/tmp/fr2` 隔离副本内，工作区仓库零写入。
- 本轮范围：**只复核 R1、R2 是否闭环**，按任务约定**不重跑 A-1～A-6 与 macOS 面**。

---

## 0. 结论先行

| 问题 | 回答 |
|---|---|
| R1（S-3 规格改「单列 + 反查」）是否闭环 | **PASS** |
| R2（`selftest.sh` 断言加固 + 旧清单一次性迁移/清理）是否闭环 | **PASS** |
| 上一轮 2 项 minor FAIL 是否仍在 | **否，均已闭环**（无残留 FAIL） |
| macOS 4 项是否仍 UNVERIFIED | **是，4/4 仍 UNVERIFIED** |
| **Linux 面是否全 PASS** | **是**（A-1～A-6、S-1/S-2、S-3/S-4/S-6/S-7 依上轮读数 + 本轮 diff 证明未被触碰；R1/R2 本轮实测全绿） |
| **本轮能否称全 PASS** | **否**。卡在 macOS 4 项 UNVERIFIED；另有 2 项**非阻断观察**（O-1、O-2） |
| 最终三态 | **R1 PASS / R2 PASS / FAIL 0 / UNVERIFIED 4** |

> §0.1 未起第二证伪席的理由：本轮两处修订均可用**确定性行为探针**独立复现（反空转 × 旧注入器、迁移四项读数、E1/E2/E3 三点证据），且两席上轮已就同一读法互证；再加一席只会重复同构探针，不增加信息量。所有读数均带命令与原始输出，可被第三方逐行重放。

---

## 1. 输入完整性 —— PASS

| 项 | 实测 | 期望 | 判定 |
|---|---|---|---|
| `defect_spec_v2_r1.md` | 49,388 B / `cc30371ac9c416ae4e40e54f32267403dfb87fd550f80e213b0ecda3ee9040ec` | 49,388 B / `cc30371a…40ec` | PASS |
| `spec_v2_r1_addendum.md` | 12,736 B / `b45d9e897136d0c6bc5d659fe495c329bda8763663812cff07f90007931cf8d6` | 12,736 B / `b45d9e89…f8d6` | PASS |
| `secretcli-fix-r2.bundle` | 179,565 B / `83e9e82727ba217f5768d51a5a994d3be35f391b097a8757c4d14c22c821b612` | 179,565 B / `83e9e827…b612` | PASS |
| 决策记录 `decisions.md` | 存在，含 D-4 / D-1 / D-3 / macOS 4 项 | 同 | PASS |

---

## 2. R1 复核 —— **PASS**

### 2.1 v2 原文件未被改动 —— PASS
`loop-20261219-spec-v2/defect_spec_v2.md` = **42,165 B / `3e641d6101e0953afe1cacedffbd7889021b363c4490b28ace119462e74e9d6b`**（`3e641d61…9d6b`），mtime 仍为 11:18，目录内 `repro_v2/`、`SHA256SUMS`、`substitution_note.md` 均未变。**原文保留成立。**

### 2.2 §3.6 已改为「单列键名 + 文件名哈希分区 + 反查命令」 —— PASS
- 第 1 条：登记表只存一列键名（依据 `secret_store.sh:118-132` 的 `reg_add`，实测写入语句为 `printf '%s\n' "$1" >> "$REG"`，**单列**）。
- 第 2 条：归属由文件名表达 `.injected_keys.p.<tag>`，`tag = sha256("SVC\tKC")[:12]`；实现 `secret_store.sh:61-72`（`reg_tag` 三路回退）、`185-186`（`REG_TAG`/`REG`）。
- 第 3 条：反查命令 `printf '%s\t%s' "$SVC" "$KC" | shasum -a 256 | cut -c1-12` 可直接执行；示例 tag `d4c084084eff` / `e939a378e8c1` 与本轮探针产出的分区文件名逐字一致。
- 第 4/5 条：旧格式只读兼容 + 等价性声明齐备；并明确「不要求改实现、不改验收 harness」。
- **修订范围实测**：`diff -u` v2 原文 → R1 版共 **5 个 hunk**（标题、R1 修订摘要、§0.4 第 5 条、§1 速览 S-3 行、§3.6 整段），删除行 **7 行**，无其它章节改动；`repro_v2/` 脚本未改。**R1 为 0 产品代码改动**（目录内只有 md 与 SHA-256 清单）。

### 2.3 三条证据与实现一致 —— PASS（本轮逐条独立复现）

| 证据 | 规格表述 | 本轮实测（fe57433 / 41e8783 同值） | 判定 |
|---|---|---|---|
| E1 | harness `reghas` 用 `grep -qxF` 整行匹配（`repro_v2/s_store.sh:73-78`，实现侧 `tests/test_registry_partition.sh:180`） | `oneline_rc=0`；两列行 `twocol_rc=1` → 两列必然打红 `registry_has_XSVC_KEY_after=yes` | **一致** |
| E2 | 注入器把第二列整行当变量名，`exists` 返 1 后 `unsetenv` 垃圾名并从新清单丢弃 | A（单列）`rc=0 state=[KEEPKEY] unsetenv=0`；B（两列）`rc=0 state=[] unsetenv=1`，`unsetenv aisandbox-secrets.v2^IKEEPKEY$`（TAB 可见），stderr「已清除失效环境变量：aisandbox-secrets.v2<TAB>KEEPKEY」 | **一致** |
| E3 | `reg_has` 用 `grep -qxF`（`secret_store.sh:99-100/104`）、`reg_del` 用 `awk '$0 != k'`（`135/145`） | 行号与语义逐条命中；两列会让 delete 登记门禁失配 | **一致** |

### 2.4 「实现无需改动」是否成立 —— PASS
`secret_store.sh`、`memory_inject.py`、`inject_env.sh` 的分区/登记语义在 R1 与 R2 之间**无功能改动**（R2 仅动旧清单迁移，不涉登记行格式）。故 R1 的「规格向已实现方案对齐、不改实现」成立。

### 2.5 R1 判定
**PASS**。规格文字、验收读数、三条证据与本轮实测逐条吻合；v2 原文未被覆盖；0 产品代码改动。

> 观察项 **O-2（非阻断）**：§3.6 中 E2 引用的 `inject_env.sh:176-209/195/207` 与 `41e8783` 精确对应；R2 在 `inject_env.sh` 头部插入 8 行后，同一逻辑在 `fe57433` 位移至 `184-217/203/215`。语义与证据不变，仅行号为 R1 时点快照。无需返工，下轮若再引用注入器行号建议以 `fe57433` 为准或改用函数名定位。

---

## 3. R2 复核 —— **PASS**

### 3.1 bundle 与工作树 —— PASS

| 项 | 实测 |
|---|---|
| `git bundle verify` | **可以**；2 个引用（`HEAD` 与 `refs/heads/trae/agent-1e1b803160daab33`，同一提交）；含完整历史；sha1 |
| HEAD / tree | `fe574332cf59155b7b1ce7e7e140c0bc1098608e` / `26323ef21e3753d54296e1016d8381b096d01e33` |
| 空仓 clone | 检出到本地分支 `refs/heads/trae/agent-1e1b803160daab33`（**非 detached HEAD**）；`status --porcelain` = **0 行** |
| 提交结构 | `41e8783..fe57433` 共 **1** 个提交，`--merges` = **0**；父提交 `41e8783`，基线 `d7fbf9c` 在链上 |
| bundle 引用面 | **不含 `main`**（未混入 main 引用） |

### 3.2 改动面 —— PASS（严格两项）

```
M  tools/env-inject/inject_env.sh     (21+/4-)
M  tools/env-inject/selftest.sh       (38+/1-)
```
`git diff --name-only 41e8783..fe57433 | grep -cE '\.swift$|(^|/)gui/|secret_store\.sh|memory_inject\.py'` = **0**。即 **0 Swift / 0 GUI / 0 `secret_store.sh` / 0 `memory_inject.py` 业务语义改动**。
`inject_env.sh` 的 21 行增量全部落在：注释、`trap` 临时件清单、`LEGACYSNAP` 快照、末尾迁移块；注入/合并/退出码逻辑（`pairs→setenv→合并→清理→mv`）未变，`--dry-run` 仍在合并段前 `exit 0`，迁移不会在 dry-run 触发。

### 3.3 三套件读数 —— PASS（本人复跑，非引用 handoff 日志）

| 套件 | 读数 | 期望 | 判定 |
|---|---|---|---|
| `tools/env-inject/selftest.sh` | **PASS=54 FAIL=0** | 54/0 | PASS |
| `tools/secrets-editor/tests/test_registry_partition.sh` | **PASS=33 FAIL=0** | 33/0 | PASS |
| `tools/secrets-editor/tests/test_memory_inject.py` | `Ran 8 tests … OK`（6.6s） | 8/8 | PASS |

断言条数 **47 → 54（+7）**：修改 1 条（第 11 条）、新增 7 条（1 条前置 + 6 条第 12 节），**无删例**。

### 3.4 反空转复现 —— PASS（关键）

| 组合 | 读数 | 判定 |
|---|---|---|
| 新 `selftest.sh` + **旧注入器**（`41e8783`） | **PASS=50 FAIL=4**，红项为 `11 失效值 移出清单（旧清单∪分区）`、`12 旧清单已清空`、`12 旧清单∪分区 无失效键 K6`、`12 …K7` | 断言**确实能打红**，非恒真 |
| 新 `selftest.sh` + 新注入器（`fe57433`） | **PASS=54 FAIL=0** | 修复有效 |

即上一轮 §3.2 指出的「第 11 条空转」已消除：断言改为「旧清单 ∪ 分区」求并，并加了「前置：旧清单确有 K6」的自检；旧注入器（不清理旧清单）在 4 项上直接打红。

### 3.5 旧清单迁移/清理四项读数 —— PASS（自写探针，独立于 selftest）

探针：旧清单预置 `K4`（有效，库里存在）+ `K6`（失效）；`exists` 回调在首轮判定时向旧清单追加 `K8`，模拟「快照后并发追加」。

| 读数 | 实测 | 判定 |
|---|---|---|
| 有效行进分区 | `partition_after=[K4\|]` | PASS |
| 失效行清出环境 | `unsetenv_lines=1 -> unsetenv K6`，stderr「已清除失效环境变量：K6」 | PASS |
| 失效行从旧清单删除 | `legacy_after=[K8\|]`（`K6` 已不在，`K4` 已迁出） | PASS |
| 并发追加行保留 | 快照外追加的 `K8` **原样保留**（只删快照内行，不做无锁删除） | PASS |
| 纯迁移用例（无并发追加，旧清单 = K4/K6/K7） | `partition=[K4\|]`、`legacy_after_bytes=0`、`unsetenv=2`（K6、K7） | PASS |

补充核验：迁移在 `mkdir` 锁持有期内完成；落盘后 `chmod 600`；`trap` 已覆盖新增临时件（`$OLDUNION.u`、`$LEGACYSNAP`、`$LEGACYSNAP.n`），无临时件泄漏。

### 3.6 R2 判定
**PASS**。改动面严格限定两文件；三套件 54/33/8 全绿；反空转已实证可打红；迁移四项读数与并发保护均达成；上一轮 §3.2 的 minor FAIL 闭环。

---

## 4. 边界核验 —— PASS

| 边界 | 实测 | 判定 |
|---|---|---|
| R2 是否 0 Swift/GUI 改动 | diff 命中 `*.swift` / `gui/` / `.png` = **0** | PASS |
| R2 是否 0 `secret_store.sh` 改动 | name-status 无该文件 | PASS |
| R2 是否 0 `memory_inject.py` 改动 | name-status 无该文件 | PASS |
| R1 是否 0 产品代码改动 | R1 目录仅 2 个 md + SHA256SUMS；无仓库/bundle 产物 | PASS |
| 未 push / 未改 main / 未改历史 | bundle 无 `main` 引用；单提交线性、无 merge；本轮无任何写远端动作 | PASS（远端实态受限于无网络，见 §5） |
| 密钥 / PII | 真实凭据 **0**；全部键名均为测试构造名（`K1…K10`、`KEEPKEY`、`XSVC_KEY`）；未打印任何密钥值；无 PII | PASS |

---

## 5. 决策记录核对 —— PASS（记录层面）

| 决策 | 记录内容 | 与任务口径 | 判定 |
|---|---|---|---|
| **D-4** 远端分支 | `trae/agent-5c5cd6c12cac454c` @ `0278cac`；内容仅 `integration-out/`（bundle + 5 patch + 清单），未改源码/main/GUI；**处置：保留，不删除**；记为「不 push」口径的边界偏差 | 「保留、只记录不删」**已写入** | PASS |
| **D-1** main 漂移 | `main` 从 `0653c3d` → `7241f34`（28 提交，作者 `zot`）；本轮基线仍 `cc112be` | 已记录 | PASS |
| **D-3** 唯一交付线 | AIOMCP 唯一交付线 = 集成 `08f2855`；`9bc8219` 仅过程证据 | 已记录 | PASS |
| 未执行远端删除 | 本轮**未执行任何远端命令**（无删除、无 push）；D-4 明示「保留不删」 | 成立 | PASS |

> **证据范围声明**：本沙箱无远端凭据/网络，无法读取 `origin` 的 refs 实态。因此「远端分支仍存在、未被删除」属**记录层面成立 + 远端实态 UNVERIFIED**，不计为已验通过；如需强证据，须在具备 GitHub 权限的会话执行 `git ls-remote --heads origin 'trae/*'`。

---

## 6. UNVERIFIED（4 项，不得写成 PASS）

| 项 | 为何本环境不能判 | 真机验证方式 | 三态 |
|---|---|---|---|
| macOS `sh`(bash 3.2) here-doc 临时件形态（`inject_env.sh` here-doc） | Linux `/bin/sh`=dash 走 pipe，观测不到 macOS temp-file 语义 | macOS `dtruss`/`fs_usage` 看 `/tmp/sh-thd.*` 创建与删除 | **UNVERIFIED** |
| macOS 钥匙串 / Security.framework 真实读写 | 无 Security.framework，全程假后端 | 真机 `set/get/delete/exists` 与 `--keychain` 分区 | **UNVERIFIED** |
| macOS launchd 注入（`launchctl setenv/unsetenv`） | 假 launchctl 记账 | 真机登录注入后 `launchctl getenv` 与清理 | **UNVERIFIED** |
| `mkdir` 锁 macOS 真机可用性（S-4） | 逻辑仅在 Linux 闭合 | 真机复跑 `s_store.sh` 第 5 段与 `test_registry_partition.sh` 第 3 段 | **UNVERIFIED** |

R2 新增的旧清单迁移块同属 `sh` + `awk`/`cp`/`mv` 语义，**其 macOS 形态一并计入第 1 项 UNVERIFIED**（真机应同时观察迁移后的 `.injected_keys` 权限与内容）。

---

## 7. 观察项与遗留（均不阻断本轮 R1/R2 判定）

| # | 观察 | 实测 | 级别 | 建议 |
|---|---|---|---|---|
| **O-1** | 非默认 `AISANDBOX_KCH_SERVICE` 下，迁移块无「默认服务」门禁；代码注释称「旧清单只由默认服务并入」，但 `LEGACY_STATE` 读取与删除均无条件 | 设 `AISANDBOX_KCH_SERVICE=aisandbox-memory` 跑注入：默认服务登记 `K4` 被 `unsetenv`（**此为 R2 前既有行为**）**并**从旧清单删除（R2 新增）；分区落到 `e939a378e8c1` | minor（非阻断） | 默认路径（无覆盖）不受影响，且下次默认登录由 `pairs` 重新注入并登记，可自愈；建议下轮在迁移块加 `[ "$REG_TAG" = <默认 tag> ]` 门禁，或把注释改为「读取与迁移均不区分服务，旧的默认服务登记以 pairs 为准自愈」 |
| **O-2** | §3.6 的注入器行号随 R2 位移 8–9 行（`176-209/195/207` → `184-217/203/215`） | 见 §2.5 | 文档时效 | 下轮引用改用函数名或 `fe57433` 行号；无需返工 |
| **L-1** | `reg_other_owner` 仍只扫 `.injected_keys.p.*`，不含旧清单 | 上轮读数成立，R2 未改该处 | 遗留 | 迁移已把有效行搬到分区，遗留面缩小；仅「迁移前一刻」的旧清单独有键仍有窗口 |
| **L-2** | `ticket_miss` 对 `tk=0` 记噪声、`TASKS[tk]` 无碰撞检查、锁超时 45s wrapper `set` 仍 rc=0 | 上轮已登记，本轮未触碰 | 遗留（AIOMCP 面） | 按上轮 §7 带走 |

---

## 8. 最终判定（逐问逐答）

1. **R1**：**PASS**（v2 原件 42,165 B/`3e641d61…9d6b` 未动；§3.6 已改「单列 + 文件名哈希分区 + 反查」；E1/E2/E3 三条证据与 `41e8783`/`fe57433` 实现逐条一致；实现无需改动；0 产品代码改动）。
2. **R2**：**PASS**（HEAD `fe57433`、tree `26323ef…`、工作树 0 行、非 detached；`41e8783..fe57433` 仅 `inject_env.sh`+`selftest.sh`；54/33/8 全绿；反空转 50/4 与 54/0 双向复现；迁移四项读数达标）。
3. **是否仍有 FAIL**：**否**。上一轮 2 项 minor FAIL（§3.1 格式偏离、§3.2 断言空转）**均已闭环**，无 major、无遗留 FAIL。
4. **macOS 4 项**：**仍 UNVERIFIED ×4**（here-doc 临时件形态、钥匙串、launchd、`mkdir` 锁）。**不得折算通过**。
5. **Linux 面是否全 PASS**：**是**——A-1～A-6（依上轮两席读数 + 本轮 `server.py`/`shim.py`/`http_transport.py` diff 未触碰）、S-1/S-2（不回归）、S-3/S-4/S-6/S-7（`secret_store.sh`/`memory_inject.py` diff 0 行 + 本轮 33/33、8/8 复跑）、R1、R2 全部 PASS。
6. **本轮能否称全 PASS**：**否**。唯一卡点为 §6 的 macOS 4 项 UNVERIFIED；另有 O-1/O-2 两项非阻断观察。**本轮的准确表述是：Linux 面全 PASS、R1/R2 闭环、整体非全 PASS（待 macOS 真机）。**
