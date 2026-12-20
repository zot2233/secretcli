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
