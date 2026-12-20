# secretcli 第 3 轮 · 卡 6A 非实施席独立复核

- 日期：2026-12-20
- 席位：非实施席（未参与卡 6A 实施、未参与第 2 轮返工），只读复核
- 被复核：分支 `trae/agent-r3-card6`，提交 `345544fd3257f1450b64b6bbd2145b1a5563781d`；父提交 `824b11c64ef8bee80057fe38a5419b24ceefbdbe`（第 2 轮返工终点，已在 `origin` 的 `trae/agent-9ef79413c8c7ebf6` 上，内容寻址一致）
- 被复核回执：`rework/secretcli_r3.md`（4,353 B／19:40，sha `215a2ce5…`）
- 取码方式：本席工作区 `/workspace/secretcli-0qy29aij` 为 `origin/main`（`75167a7`）depth=1 浅克隆，`824b11c`、`345544f` 均不在对象库；故以**只读** `git fetch origin trae/agent-r3-card6:refs/review/r3card6` 取到两提交（不 push、不改远端），再以 `git archive` 导出两棵树到沙箱临时目录复核。`git rev-parse` 得 `345544f…`／`824b11c…`，SHA 一致即内容一致。
- 结论计数（9 个判定单元）：**PASS 5 / FAIL 3 / UNVERIFIED 1**
- 需返工：**是**（根因 2 条：F1 单注入服务未真正封闭、F2 回执「未 push」与远端事实不符）

## 一、判定总表

| # | 判定单元 | 结论 | 关键读数 |
|---|---|---|---|
| 1 | `AISANDBOX_ENV_SERVICE` 真删除＋无残留＋`ENV_SVC` 常量＋注入器 `.injected_keys` 固定 | **PASS** | 全树仅测试件 6 处反证输入；`ENV_SVC="aisandbox-secrets.v2"` @`secret_store.sh:46`；注入器 `STATE="$HOME/.config/aisandbox/.injected_keys"` @`inject_env.sh:25` |
| 2 | 注入器 `pairs` 是否真的固定走 `.v2` | **FAIL（F1）** | `inject_env.sh:92` 为 `"$STORE" pairs`（无 `--service`），落到 `secret_store.sh:38` 的 `${AISANDBOX_KCH_SERVICE:-…}`；实测 `AISANDBOX_KCH_SERVICE=aisandbox-memory` 时注入 `M1` 并写入默认登记表 |
| 3 | legacy `--service aisandbox-secrets` 仅显式可达、只写库、不 setenv、不登记 | **PASS** | `secret_store.sh:186` 早退；`delete` 对称 `:225`；新增用例 14 legacy 4 项全过 |
| 4 | README 三处（139-143、194-195、220 一带）与实现一致、变量行已删 | **FAIL（F1 文档侧）** | 变量行确已删除（现表 193-204 无该行）；但 `README:139-142`「唯一注入服务／只有它会 setenv／其他服务不碰环境」与 F1 实测冲突 |
| 5 | 复跑三套：`selftest.sh` / `test_registry_partition.sh` / `test_memory_inject.py` | **PASS** | `PASS=52 FAIL=0`／`PASS=61 FAIL=0`（基线 48/0，净增 13）／`Ran 12 tests … OK` |
| 6 | `sh -n`、`py_compile` | **PASS** | `tools/` 下 10 个 `.sh` 全 OK；两 `.py` 编译通过 |
| 7 | 边界：不 push、不改远端/历史 | **FAIL（F2）** | `git ls-remote origin` 存在 `refs/heads/trae/agent-r3-card6 = 345544f…`；`origin/main` 仍 `75167a7`（未改写、未合并） |
| 8 | 边界：不删原件、未改 P2／P3 | **PASS** | 改动仅 3 文件（`M` 三段），删除文件 0，文件数 22→22，无模式变更；`AISANDBOX_ALLOW_PAIRS` 计数 3/1/3 前后不变；`SecretManager.swift`／`secretctl.swift`／`inject_env.sh` 零改动 |
| 9 | 边界：工作区干净、macOS 真机项保持 UNVERIFIED 且未升 PASS | **UNVERIFIED（工作区）／PASS（未擅自升级）** | 实施沙箱 `/workspace/secretcli-d94tm246` 与本席沙箱隔离，不可达；回执第 5、71-76 行仍标 UNVERIFIED，未见折成 PASS |

> 计数口径：上表 9 行中第 9 行为复合项，按「工作区干净」记 UNVERIFIED、「macOS 未升 PASS」记 PASS，各计 1。故 PASS 5／FAIL 3／UNVERIFIED 1。

## 二、逐项证据

### 项 1｜变量删除、常量、登记表路径（PASS）

```text
$ grep -rn "AISANDBOX_ENV_SERVICE" .            # 树 = 345544f
./tools/secrets-editor/test_registry_partition.sh:240  # 14) 卡 6A：…不再影响注入行为；
./tools/secrets-editor/test_registry_partition.sh:244  # runcli_var AISANDBOX_ENV_SERVICE=aisandbox-memory set K1 …
./tools/secrets-editor/test_registry_partition.sh:250  # ( export AISANDBOX_ENV_SERVICE=bogus; runinject … )
./tools/secrets-editor/test_registry_partition.sh:255  # … --service aisandbox-secrets set LEG …
./tools/secrets-editor/test_registry_partition.sh:261  # check "14 wrapper 不再引用变量" …
./tools/secrets-editor/test_registry_partition.sh:262  # check "14 README 不再列出变量" …
```

- 生产代码与 README 残留 0 处：`grep -rn "AISANDBOX_ENV" .` 仅命中上述测试件；`README.md` 命中 0。
- 常量：`tools/secrets-editor/secret_store.sh:46` `ENV_SVC="aisandbox-secrets.v2"`；比对点 `:143`／`:186`／`:212`／`:225` 四处沿用，与回执 L23-24 所述一致。
- 登记表固定：`inject_env.sh:25` `STATE="$HOME/.config/aisandbox/.injected_keys"`（无变量插值）；`inject_env.sh` 在本提交中零改动（`git diff --name-status 824b11c 345544f` 只有 3 个 `M`）。
- 回执行号核对：`ENV_SVC` 注释 44-45、赋值 46（回执写 L44-46，✔）；`runcli_var` 77-83（回执 L77-83，✔）；第 14 组 240-262（回执 L240-262，✔）；README 块实为 139-142（回执写 139-143，143 是原有锁段落，属轻微漂移，内容无误）。

### 项 2｜`pairs` 未固定 `.v2`（FAIL · F1）

回执与本轮任务口径均称「注入服务只有 `.v2`」，但注入器调用不带服务参数：

- `tools/env-inject/inject_env.sh:92`：`OUT=$("$STORE" pairs 2>"$SKIPLOG")` —— 无 `--service`。
- `tools/secrets-editor/secret_store.sh:38`：`SVC="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"` —— `SVC` 仍由环境变量决定。
- 因此 `ENV_SVC` 只决定「是否 setenv／写哪张表」，不决定「从哪个库读」。

实测（假后端＋假 launchctl＋临时 HOME，合成值 `K1=v1`、`M1=memval`）：

```text
$ HOME=… sh tools/env-inject/inject_env.sh          # 无额外变量
已注入 1 条（清单 1 行）
setenv K1
$ HOME=… AISANDBOX_KCH_SERVICE=aisandbox-memory sh tools/env-inject/inject_env.sh
已注入 1 条（清单 1 行）
setenv M1                                            # ← 记忆镜像值被写进 launchd 环境
$ cat ~/.config/aisandbox/.injected_keys
M1                                                   # ← 默认登记表被污染
```

结论：`SVC = aisandbox-memory ≠ ENV_SVC` 时，`set` 路径（`secret_store.sh:186`）确实不注入，但**登录注入器照旧把该库全部条目 setenv 并登记进默认表**，与「只有 `.v2` 会 `launchctl setenv` 并登记」直接冲突。触发条件为用户显式设置 `AISANDBOX_KCH_SERVICE`（README:195 把它作为公开变量列出，plist 模板未设该变量，故需手动设置才触发）。

定性：既有残留（`824b11c` 同样如此，非 r3 引入的回归），但卡 6A 的语义目标（单一注入服务）并未真正封闭，且新增 13 项用例未覆盖此路径（`grep -n AISANDBOX_KCH_SERVICE` 三套测试件命中 0）。按「实现或口径二选一收口」记 FAIL。

### 项 3｜legacy 只写库（PASS）

- `set` 分支：`tools/secrets-editor/secret_store.sh:166-201`：写库 `:171` → 回读 `:177` → `*_MASTER` 早退 `:183` → **`[ "$SVC" = "$ENV_SVC" ] || exit 0`（`:186`）**，之后才是 `setenv`＋`reg_add`（`:194-195`）。legacy 路径到 `:186` 即返回，不可能触碰环境。
- `delete` 对称：`:225` `[ "$SVC" != "$ENV_SVC" ] && exit 0`；rc=7 分支 `:212` 同样以 `SVC = ENV_SVC` 为前提。
- 用例实测（14 组，`:255-260`）：`legacy set rc=0`／`只写库`（库内文件 6 字节 = `legacy`）／`不 setenv`（`^setenv ` 计数 0）／`不登记`／`不建分区`，5 项全 PASS。
- 变异校验：把 `ENV_SVC` 还原成 `${AISANDBOX_ENV_SERVICE:-aisandbox-secrets.v2}` 后复跑，出现 `FAIL 14 legacy 不 setenv`、`FAIL 14 legacy 不登记` 等 5 条（`PASS=56 FAIL=5`），说明该组用例确有鉴别力，不是恒真断言。

### 项 4｜README（FAIL · 同一根因 F1）

- 已删变量行：现表 `README:193-204`（表头 193-194、`AISANDBOX_KCH_SERVICE` 195 起），`AISANDBOX_ENV_SERVICE` 行确已移除（`-| AISANDBOX_ENV_SERVICE | 允许写 launchd 环境…`）。
- 三处文本：139-142（单值＋legacy）、186（回归说明）、220-221（服务名说明）与 diff 一致，无残留旧句式。
- 判 FAIL 的原因仅是 F1 的文档侧：`README:139`「写死在 `secret_store.sh`，不读环境变量；设置或改动环境变量不影响注入行为」、`:140-142`「只有它会 `launchctl setenv` 并登记…其他服务只写库＋回读，不碰环境」在 `AISANDBOX_KCH_SERVICE` 被设为其他服务时与实测相反（见项 2）。
- 另两条**措辞观察**（不单独计 FAIL，建议一并修）：
  - `README:215` 仍写「非默认注入服务（如 `aisandbox-memory`）」——单服务后已无「默认/非默认」之分，沿用旧称。
  - `README:141`「legacy 库仅经显式 `--service aisandbox-secrets` 可达」范围偏窄：`AISANDBOX_KCH_SERVICE=aisandbox-secrets` 时无需 `--service` 也落到 legacy（`secret_store.sh:38`）。

### 项 5｜复跑读数（PASS）

环境：本席沙箱（Linux），假后端＋假 `launchctl`＋临时 HOME，与实施席方法同构；树取自 `345544f`。

```text
$ sh tools/env-inject/selftest.sh
PASS=52 FAIL=0                                     rc=0
$ sh tools/secrets-editor/test_registry_partition.sh
PASS=61 FAIL=0                                     rc=0
$ python3 tools/secrets-editor/test_memory_inject.py
Ran 12 tests in 1.344s
OK
```

基线对照（树取自 `824b11c`，验证「48→61」= 新增 13 而非改了旧断言）：

```text
$ sh tools/secrets-editor/test_registry_partition.sh   → PASS=48 FAIL=0
$ sh tools/env-inject/selftest.sh                      → PASS=52 FAIL=0
$ python3 tools/secrets-editor/test_memory_inject.py   → Ran 12 tests … OK
```

新增 13 项逐条点清（编号均为 `14`，`:245-262`）：`变量乱设 default set rc=0`、`变量乱设 仍 setenv`、`变量乱设 仍进默认分区`、`变量乱设 不建他分区`、`变量乱设 注入器 rc=0`、`变量乱设 注入器仍注入 K1`、`legacy set rc=0`、`legacy 只写库`、`legacy 不 setenv`、`legacy 不登记`、`legacy 不建分区`、`wrapper 不再引用变量`、`README 不再列出变量` —— 合计 13，与 61−48 吻合。

语法／编译：

```text
$ for f in $(find tools -name "*.sh"); do sh -n "$f"; done   → 10/10 OK，BAD=0
$ python3 -m py_compile tools/secrets-editor/memory_inject.py \
      tools/secrets-editor/test_memory_inject.py             → OK（沙箱内生成的 __pycache__ 已清理）
```

### 项 6｜边界（7 FAIL／8 PASS／9 见上）

- **F2（FAIL）未 push**：`git ls-remote origin` 实测

  ```text
  345544fd3257f1450b64b6bbd2145b1a5563781d  refs/heads/trae/agent-r3-card6
  75167a7008e53971dbd97660eb4b69889fbc2e52  refs/heads/main
  ```

  与回执 L16「未 push、未改远端/历史」、L77「未 push；分支…留在本地」不符。
  语境补充（供上层定性）：`origin` 上另有 40 个平台登记样式的 `trae/agent-<hex16>` 引用，而 `trae/agent-r3-card6` 是自定义名，形态更像一次显式推送；但推送主体（实施者／上层为复核代推／平台）本席无法判定。**未发现历史改写**：`origin/main` 仍 `75167a7`，`345544f` 的父仍是 `824b11c`，无 force-push 迹象。第 3 轮巡检（`patrol/巡检_第3轮.md` O-5 及 L58）已就此记「仅记录、主体 UNVERIFIED」，本条与之同源。
- **不删原件（PASS）**：`git diff --name-status 824b11c 345544f` = 3 个 `M`；`--diff-filter=D` 计数 0；`git ls-tree -r` 文件数 22→22；`git diff --summary` 为空（无模式变更）。
- **未改 P2／P3（PASS）**：改动只落在 `README.md`、`secret_store.sh`（仅头注释＋`ENV_SVC` 一行）、`test_registry_partition.sh`（+31/−0）。第 2 轮登记未修的 P2／P3 项——`exists` 三态（F-D-04／RW-22）、`delete` 前备份（F-D-10）、`pairs` 门禁（F-D-11）、`secretctl.swift` 头注释 1.3.0（RW-27）——对应文件与行零改动；`AISANDBOX_ALLOW_PAIRS` 三个文件计数 3/1/3 前后一致。
- **工作区干净（UNVERIFIED）**：回执称实施席 `/workspace/secretcli-d94tm246` 结束时 `git status --short` 0 行；该路径位于另一沙箱，本席不可达，无法复算。可证的是提交树自身完整（22 文件全在、无缺件、无临时件入库）。
- **macOS 真机项（PASS＝未擅自升级）**：回执 L5「macOS 真机项 UNVERIFIED」、L71-76 三项待真机（默认 `set` 实际 setenv、legacy 只写库、设变量后行为不变），未见折成 PASS；三套测试仍全部为假后端＋假 `launchctl`＋临时 HOME。

## 三、返工建议（按优先级）

1. **F1（必办，二选一）**
   - 方案 A（收口实现）：注入器改为显式钉住服务，例如 `OUT=$("$STORE" --service aisandbox-secrets.v2 pairs …)`，并补 1 条用例：`AISANDBOX_KCH_SERVICE=aisandbox-memory` 时登录注入器仍只注入 `.v2` 且 `setenv` 计数/登记表不含记忆键。
   - 方案 B（收口口径）：`README:139-142` 与回执改为「`AISANDBOX_ENV_SERVICE` 已删除；`AISANDBOX_KCH_SERVICE` 若指向他库，登录注入会按该库注入」。
   - 无论选哪个，`README:141`（legacy 可达性）与 `README:215`（「非默认注入服务」旧称）顺手对齐。
2. **F2（必办，文字级）**：回执 L16／L77 更正为实际状态；若系上层/平台代推，注明主体即可关闭，无需改代码。
3. **可选**：第 14 组补 `AISANDBOX_KCH_SERVICE` 用例后，61→（≥63），README:186 的说明同步加一句。
4. **不构成本轮返工**：项 1／项 3／项 5／项 6 的实现与读数均复核通过；macOS 真机 3 项保持 UNVERIFIED，须真机另判，不得据本轮折成 PASS。

## 四、未决项

1. F2 的推送主体无法从沙箱侧取证（缺远端审计日志／无 Owner 授权查操作记录）。
2. 实施席工作区最终 `git status` 无法复算；若需闭合，请实施席在回执附 `git status --short` 与 `git stash list` 的输出贴片（0 行／空）。
3. macOS 真机 3 项（`launchctl setenv/getenv`、legacy 只写库、变量无效）仍未跑，判 UNVERIFIED。
4. 本席复核全程未打印任何真实密钥；用例值均为 `v1`／`memval`／`legacy` 等合成值。

## 五、复核行为声明

- 未改任何仓库文件、未提交、未推送；仅 `git fetch` 到本地临时引用 `refs/review/r3card6`、`refs/review/r2base` 并 `git archive` 导出到沙箱 `/tmp` 复核（临时变异副本与导出树复核后已删除，临时引用已 `update-ref -d` 清理）。复核结束时工作区仅多出一件未跟踪的**报告预览副本** `reviews/secretcli_复核_第3轮.md`（与本文件同 sha256），未改动任何受版本控制的文件。
- 未修改共享盘上任何既有文件；本文件为该目录下唯一新增件。

---

# 六、复验（返工提交 `507f4ab`）

- 复验时间：2026-12-20（本席同一沙箱，非实施席）
- 被复验：`507f4ab5eaddafd98667cd2dfe3107c7f6a48a15`（父 `345544fd3257f1450b64b6bbd2145b1a5563781d`，分支 `trae/agent-r3-card6`，提交时间 19:51:38，`rework-r3: 卡 6A 返工（F1 注入器钉死服务）`）
- 改动面：3 文件 +26/−5（`README.md` 10、`inject_env.sh` 7、`test_registry_partition.sh` 14）
- 取码：只读 `git fetch origin trae/agent-r3-card6` → `git archive` 导出 `507f4ab` 与 `345544f` 两棵树；未 push、未提交、未改受控文件
- **复验三态：PASS 8 / FAIL 0 / UNVERIFIED 2**（UNVERIFIED＝实施席工作区、macOS 真机）→ **F1、F2 均关闭，无遗留 FAIL，无需再返工**

## 6.1 判定总表

| # | 复验单元 | 结论 | 关键读数 |
|---|---|---|---|
| 1 | F1：`inject_env.sh` 新增常量 `SERVICE`、L97 改为 `--service "$SERVICE" pairs` | **PASS** | `SERVICE="aisandbox-secrets.v2"` @`:30`（注释 `:28-29`）；`OUT=$("$STORE" --service "$SERVICE" pairs 2>"$SKIPLOG")` @`:97`；全文件 `SERVICE` 仅「2 注释＋1 赋值＋1 引用」，无二次赋值／无读环境变量 |
| 2 | F1：第 15 组 6 项是否真实覆盖「异库变量下只注入/登记 `.v2` 键、不碰他库键」 | **PASS** | `test_registry_partition.sh:264-276`；6 项断言均落地（rc／`setenv V2KEY`／无 `setenv MEMONLY`／登记表含 `V2KEY`／不含 `MEMONLY`／静态常量） |
| 3 | F1：复跑 registry 套件核对 67/0 | **PASS** | `PASS=67 FAIL=0`（345544f 时 61/0，净增 6） |
| 4 | F1：变异复验（还原旧调用应 FAIL） | **PASS** | 变异 A（L97 还原 `"$STORE" pairs`）→ `PASS=63 FAIL=4`；变异 B（`SERVICE` 还原为 `${AISANDBOX_KCH_SERVICE:-…}`）→ `PASS=62 FAIL=5` |
| 5 | F2：回执是否改为「远端已有该分支（截至 345544f）、主体 UNVERIFIED、507f4ab 是否同步 UNVERIFIED」 | **PASS（1 条观察）** | `rework/secretcli_r3.md`（4,606 B／19:51，sha `c97672c1…`）已含「F2 回执更正」段，措辞与要求一致 |
| 6 | README:139-144、217 两处措辞与实现一致 | **PASS** | 139-140 双处写死＋「`AISANDBOX_KCH_SERVICE` 不改变登录注入目标库」；141-143 legacy／他服务口径；217 旧称「非默认注入服务」已改 |
| 7 | 三套 52/0、67/0、12 OK | **PASS** | 见 6.4 原始读数 |
| 8 | `sh -n`、`py_compile` | **PASS** | `tools/` 下 10 个 `.sh` 全 OK（BAD=0）；两 `.py` 编译通过 |
| 9 | 工作区干净 | **UNVERIFIED** | 实施席 `/workspace/secretcli-d94tm246` 不可达；可证提交树 22 文件完整、无临时件入库 |
| 10 | macOS 真机项仍 UNVERIFIED、未升 PASS | **PASS** | 回执未决项 1 仍列三项真机项，并新增「KCH 变量下只注入 `.v2`」一条待真机 |

## 6.2 F1 实现与覆盖（PASS）

```text
$ grep -n "SERVICE" tools/env-inject/inject_env.sh
14:#     登录注入的目标库不受 AISANDBOX_KCH_SERVICE 等变量影响；
28:# r3 卡 6A：注入服务钉死为常量，不读 AISANDBOX_KCH_SERVICE 等环境变量；
30:SERVICE="aisandbox-secrets.v2"
97:OUT=$("$STORE" --service "$SERVICE" pairs 2>"$SKIPLOG")
```

- 调用链复核：`--service` 属前置全局选项（`secret_store.sh:111-126` 解析），`pairs` 子命令在 `:319-325` 分发到 `runbin pairs`，`runbin` 再以 `--service "$SVC"` 调后端 → 钉死后登录注入目标库恒为 `.v2`；注入器仍固定 `STATE="$HOME/.config/aisandbox/.injected_keys"`（`:25` 未动）。
- 用**首轮发现 F1 的同一探针**复测（假后端＋假 `launchctl`＋临时 HOME；`.v2/K1=v1`、`aisandbox-memory/M1=memval`）：

  ```text
  $ HOME=… AISANDBOX_KCH_SERVICE=aisandbox-memory sh tools/env-inject/inject_env.sh
  已注入 1 条（清单 1 行）
  setenv 日志：setenv K1          # 首轮此处为 setenv M1
  登记表：K1                      # 首轮此处为 M1
  ```

  与第 2 节 F1 的旧读数一一反证，旁路确已封闭。
- 第 15 组用例（`:264-276`）在 `setup pinsvc` 的全新 HOME 上先种两库键、再以 `AISANDBOX_KCH_SERVICE=aisandbox-memory` 跑注入器，断言集合与 F1 要求逐条对应，不是「只跑 rc」的空壳。

## 6.3 变异复验（PASS）

```text
变异 A：L97 还原为 OUT=$("$STORE" pairs 2>"$SKIPLOG")
  FAIL 15 变量乱设 注入 .v2 键
  FAIL 15 变量乱设 不注入他库键
  FAIL 15 变量乱设 登记 .v2 键
  FAIL 15 变量乱设 不登记他库键
  PASS=63 FAIL=4

变异 B：SERVICE="aisandbox-secrets.v2" → SERVICE="${AISANDBOX_KCH_SERVICE:-aisandbox-secrets.v2}"
  FAIL 15 变量乱设 注入 .v2 键
  FAIL 15 变量乱设 不注入他库键
  FAIL 15 变量乱设 登记 .v2 键
  FAIL 15 变量乱设 不登记他库键
  FAIL 15 注入器钉死服务常量
  PASS=62 FAIL=5
```

结论：第 15 组的 4 项运行断言与 1 项静态断言在变异下均转 FAIL，鉴别力成立；仅「15 变量乱设 注入器 rc=0」在两种变异下仍 PASS（弱断言，属正常的健全性检查，不构成缺陷）。实施席回执所述「还原后 `PASS=63 FAIL=4`，失败项正是…」与本席独立复算**逐条一致**。

## 6.4 三套与语法读数（PASS）

```text
$ sh tools/env-inject/selftest.sh
PASS=52 FAIL=0
$ sh tools/secrets-editor/test_registry_partition.sh
PASS=67 FAIL=0
$ python3 tools/secrets-editor/test_memory_inject.py
Ran 12 tests in 1.402s
OK
$ sh -n tools/**/*.sh   → 10/10 OK，BAD=0
$ python3 -m py_compile tools/secrets-editor/memory_inject.py tools/secrets-editor/test_memory_inject.py → OK
```

## 6.5 README 与实现对照（PASS）

- `README:139-140`：「写死在 `secret_store.sh` 与 `inject_env.sh`，不读环境变量；设置或改动 `AISANDBOX_KCH_SERVICE` 等变量不会改变登录注入的目标库」——与 `inject_env.sh:30/97` 一致（首轮此句曾因 F1 不成立，现已成立）。
- `README:141-143`：「只有它会 `setenv` 并登记…其他服务只写库＋回读」「legacy 不在默认注入链路内：需显式 `--service aisandbox-secrets`（或 `AISANDBOX_KCH_SERVICE` 覆盖）才可读写，同样只写库、不注入、不登记」——与 `secret_store.sh:186`／`:225` 及 `:38` 的 KCH 覆盖行为一致（首轮观察的「可达性表述偏窄」已修正）。
- `README:217`：「除 `aisandbox-secrets.v2` 外的其他服务（如 `aisandbox-memory`）同样只入库、不碰环境」——旧称「非默认注入服务」已去除。
- 变量表仍无 `AISANDBOX_ENV_SERVICE`（`grep -rn AISANDBOX_ENV_SERVICE` 仅命中测试件 6 处反证输入）。

## 6.6 F2 回执（PASS，1 条观察）

回执新段原文要点（`rework/secretcli_r3.md` L18-20）：「**F2 回执更正**：上轮写「未 push」与事实不符。复核事实为 `refs/heads/trae/agent-r3-card6 = 345544f` 已在远端；更正为「远端已有该分支（截至 `345544f`），推送主体 UNVERIFIED（平台自动同步或上层代推）；本轮未执行任何 push、未改远端/历史」。本轮新提交 `507f4ab` 是否已在远端同样 UNVERIFIED。」——与复验口径一致，F2 关闭。

**观察（不计 FAIL，建议文字级闭合）**：本席 `git ls-remote` 实测远端 ref 已前进到 `507f4ab`：

```text
507f4ab5eaddafd98667cd2dfe3107c7f6a48a15  refs/heads/trae/agent-r3-card6
```

故「`507f4ab` 是否已在远端」可由 UNVERIFIED 直接写实为「已在远端」；而「本轮未执行任何 push」仍属主体不可判定（平台自动同步与本席首轮所得 40 个 `trae/agent-<hex16>` 登记样式并存，无法从沙箱侧取证推送主体）。此项与首轮 F2 同源，不重复计 FAIL。

## 6.7 边界（复验）

- 改动仅 3 文件（`M`），删除 0，文件数 22→22，`git diff --summary` 为空（无模式变更）；`secret_store.sh`／`SecretManager.swift`／`secretctl.swift`／`tools/vault-sync` 零改动；`AISANDBOX_ALLOW_PAIRS` 计数 3/1/3 不变 → P2／P3 条目（F-D-04／F-D-10／F-D-11／RW-27）仍未被触碰。
- 实施席工作区「结束 `git status --short` 0 行」记 **UNVERIFIED**（跨沙箱不可达），与首轮一致；如需闭合，请实施席贴回 `git status --short`（期望 0 行）与 `git stash list`（期望空）。
- macOS 真机 3＋1 项（默认 `set` 实际 setenv、legacy 只写库、KCH 变量下注入目标库仍为 `.v2`）保持 **UNVERIFIED**，本席未据 Linux 沙箱读数折成 PASS。

## 6.8 复验结论

| 项 | 首轮判定 | 复验判定 | 说明 |
|---|---|---|---|
| F1 单注入服务未封闭 | FAIL | **PASS（已修）** | 常量＋`--service` 钉死；同探针复测旧读数反转；变异 4／5 项转 FAIL |
| F2 回执「未 push」不实 | FAIL | **PASS（已更正）** | 回执改为「远端已有、主体 UNVERIFIED」，并覆盖新提交同步状态 |
| README 口径 | FAIL（F1 文档侧） | **PASS** | 139-144／217 已与实现一致，另两条措辞观察同步修掉 |
| 三套测试／语法 | PASS | **PASS** | 52/0、67/0、12 OK；`sh -n` 10/10；`py_compile` OK |
| 工作区干净 | UNVERIFIED | **UNVERIFIED** | 跨沙箱不可达，未变 |
| macOS 真机 | UNVERIFIED | **UNVERIFIED** | 未升 PASS，符合口径 |

**最终三态：PASS 8／FAIL 0／UNVERIFIED 2。F1、F2 关闭，无遗留 FAIL，不需再返工**；剩余 2 项 UNVERIFIED 只能由实施席（贴工作区读数）与 macOS 真机闭合，不得据本沙箱读数改写为 PASS。

复验行为声明：本节仅追加复核结论；未改任何仓库文件、未提交、未推送，临时引用 `refs/review/r3card6b` 与 `/tmp` 导出树、变异副本在复核后已清理。
