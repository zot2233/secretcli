# 本轮收口验收记录 · acceptance_03（2026-12-20 Loop · 第 2 轮）

- 验收人：质量门禁工程师（只读复核席）
- 验收对象：R1 规格修订、R2 测试/注入器修复、决策记录 D-4/D-1/D-3
- 验收时点：2026-12-20 12:03 – 12:12 CST
- 验收依据：上一轮 `loop-20261219-final-review/final_review.md` §3.1/§3.2/§7 返工清单（R1、R2）
- 环境：Linux 6.18.5，`/bin/sh`=dash；全部探针在 `/tmp/fr2/*` 隔离副本
- 边界：未 push、未改 main/历史、未动 `gui/`；工作区仓库零写入（仅 `git log`/`rev-parse` 只读）

---

## 1. 收口验收结论表（三态）

| # | 验收项 | 口径 | 读数 | 三态 |
|---|---|---|---|---|
| A | R1 规格修订是否闭环 | §3.6 改「单列 + 文件名哈希分区 + 反查」；三条证据与实现一致；v2 原文未改 | 见 §2 | **PASS** |
| B | R2 测试修复是否闭环 | 断言非空转、旧清单迁移/清理落地、三套件全绿 | 见 §3 | **PASS** |
| C | 上一轮 FAIL 是否清零 | 2 项 minor FAIL | 0 残留 | **PASS** |
| D | 边界（0 Swift/GUI/业务语义改动） | R2 仅 2 文件；R1 0 产品代码 | diff 命中 0 | **PASS** |
| E | 决策记录核对（D-4/D-1/D-3） | 三条均已写入，D-4「保留不删」 | 见 §4 | **PASS** |
| F | macOS 4 项真机面 | here-doc / 钥匙串 / launchd / `mkdir` 锁 | 本环境不可判 | **UNVERIFIED ×4** |

**汇总：PASS 5 类 / FAIL 0 / UNVERIFIED 4 项。** Linux 面全 PASS；整体**非全 PASS**（卡 macOS 真机面）。

---

## 2. R1 验收明细

| 检查 | 命令 / 方法 | 读数 | 判定 |
|---|---|---|---|
| v2 原文未被覆盖 | `sha256sum` + `wc -c` + `ls -la` | 42,165 B / `3e641d61…9d6b`，mtime 11:18 | PASS |
| R1 文件与 handoff 一致 | `sha256sum` | `cc30371a…40ec`（49,388 B）/ `b45d9e89…f8d6`（12,736 B） | PASS |
| §3.6 文字已改 | `grep -n` + `sed -n 421,430p` | 「登记表只存一列键名」「归属由文件名表达」「反查命令 `shasum -a 256 \| cut -c1-12`」 | PASS |
| 修订范围受控 | `diff -u v2 → r1` | 5 hunk（标题/摘要/§0.4/§1/§3.6），删 7 行，其余逐字 | PASS |
| E1 harness 整行匹配 | `grep -qxF` 双行型探针 | `oneline_rc=0` / `twocol_rc=1` | PASS |
| E2 注入器吃第二列 | A/B 探针（仅登记行型不同） | A `state=[KEEPKEY] unsetenv=0`；B `state=[] unsetenv=1`（参数含 TAB） | PASS |
| E3 delete 门禁整行 | `grep -n reg_has/reg_del` | `99-100/104` 用 `grep -qxF`；`135/145` 用 `awk '$0 != k'` | PASS |
| 实现无需改动 | `git diff` 面 + `reg_add` 写入语句 | `printf '%s\n' "$1" >> "$REG"`（单列） | PASS |

**R1 判定：PASS。**

---

## 3. R2 验收明细

| 检查 | 命令 / 方法 | 读数 | 判定 |
|---|---|---|---|
| bundle 完整性 | `git bundle verify` / `list-heads` | 「可以」，2 引用同一提交 `fe57433`，含完整历史 | PASS |
| HEAD / tree | `git rev-parse HEAD HEAD^{tree}` | `fe574332…608e` / `26323ef2…d01e33` | PASS |
| 空仓 clone | `git clone <bundle>` + `status --porcelain` | 分支 `trae/agent-1e1b803160daab33`（非 detached），0 行改动 | PASS |
| 改动面 | `git diff --name-status 41e8783..fe57433` | 仅 `tools/env-inject/inject_env.sh`（21/4）、`tools/env-inject/selftest.sh`（38/1） | PASS |
| 提交结构 | `rev-list --count` / `--merges` | 1 / 0 | PASS |
| 越界命中 | `grep -cE '\.swift$\|gui/\|secret_store\.sh\|memory_inject\.py'` | 0 | PASS |
| `selftest.sh` | `sh tools/env-inject/selftest.sh` | **PASS=54 FAIL=0** | PASS |
| `test_registry_partition.sh` | `sh tools/secrets-editor/tests/test_registry_partition.sh` | **PASS=33 FAIL=0** | PASS |
| `test_memory_inject.py` | `python3 tools/secrets-editor/tests/test_memory_inject.py` | `Ran 8 tests … OK` | PASS |
| 断言条数 | `grep -c 'check "'`（41e8783 → fe57433） | 47 → 54（+7，无删例） | PASS |
| 反空转（关键） | 新 selftest × 旧注入器 | **PASS=50 FAIL=4**（11 移出清单、12 旧清单已清空、12 K6/K7 各 1） | PASS |
| 对照 | 新 selftest × 新注入器 | PASS=54 FAIL=0 | PASS |
| 迁移：有效行进分区 | 自写探针 | `partition_after=[K4\|]` | PASS |
| 迁移：失效行清出 | 同上 | `unsetenv_lines=1 -> unsetenv K6` | PASS |
| 迁移：旧清单删行 + 空 | 同上 + 纯迁移用例 | `legacy_after=[K8\|]`（快照外行保留）；纯迁移用例 `legacy_after_bytes=0` | PASS |
| 迁移：并发追加行保留 | 快照后向旧清单追加 `K8` | `K8` 保留、未被无锁删除 | PASS |
| dry-run 不触发迁移 | 代码路径核对 | `DRY=1` 时在合并段前 `exit 0` | PASS |

**R2 判定：PASS。**

---

## 4. 决策记录核对

| 决策 | 记录原文要点 | 核对方式 | 判定 |
|---|---|---|---|
| **D-4** 远端分支保留 | 分支 `trae/agent-5c5cd6c12cac454c` @ `0278cac`；仅 `integration-out/`；**「保留，不删除」**；记为「不 push」边界偏差 | `decisions.md` §D-4 逐行比对 | **已按「保留、只记录不删」写入** |
| **D-1** main 漂移 | `main` `0653c3d` → `7241f34`（28 提交，`zot`，GUI 液态玻璃单文件）；本轮基线仍 `cc112be` | `decisions.md` §D-1 | 已记录 |
| **D-3** 唯一交付线 | AIOMCP 唯一交付线 = 集成 `08f2855`；`9bc8219` 仅过程证据 | `decisions.md` §D-3 | 已记录 |
| 未执行远端删除 | 本轮未运行任何远端写命令；D-4 明示保留 | 会话动作清单 + 记录 | 成立 |
| **证据边界** | 无网络/凭据，无法读 `origin` refs | — | 「远端实态」**UNVERIFIED**；记录层面 PASS |

---

## 5. 复跑命令（第三方可逐行重放）

```sh
# 0 输入
sha256sum /trae/shared/agv2_58d7f4c13c35f42dd3be477648d260c449d3ab2c/loop-20261219-spec-v2-r1/*.md
sha256sum /trae/shared/agv2_58d7f4c13c35f42dd3be477648d260c449d3ab2c/loop-20261219-spec-v2/defect_spec_v2.md
sha256sum /trae/shared/agv2_1e1b803160daab335d3ebf8627616c2b2daff05a/loop-20261219-fix-secretcli-r2/secretcli-fix-r2.bundle

# 1 隔离 clone
git clone --quiet /trae/shared/agv2_1e1b803160daab335d3ebf8627616c2b2daff05a/loop-20261219-fix-secretcli-r2/secretcli-fix-r2.bundle /tmp/fr2/review2
cd /tmp/fr2/review2 && git bundle verify /trae/shared/agv2_1e1b803160daab335d3ebf8627616c2b2daff05a/loop-20261219-fix-secretcli-r2/secretcli-fix-r2.bundle && git status --porcelain
git diff --name-status 41e8783..fe57433

# 2 三套件
sh tools/env-inject/selftest.sh
sh tools/secrets-editor/tests/test_registry_partition.sh
python3 tools/secrets-editor/tests/test_memory_inject.py

# 3 反空转
mkdir -p /tmp/fr2/old2 && cp tools/env-inject/selftest.sh /tmp/fr2/old2/
git show 41e8783:tools/env-inject/inject_env.sh > /tmp/fr2/old2/inject_env.sh
sh /tmp/fr2/old2/selftest.sh    # 期望 PASS=50 FAIL=4
```

> 迁移/清理探针（A/B、K4/K6/K8、非默认服务）的完整脚本与输出见 `final_review_r2_evidence.log` §6、§13、§14。

---

## 6. 未决项（须带回）

| # | 未决项 | 性质 | 处置 |
|---|---|---|---|
| 1 | macOS here-doc 临时件形态（含 R2 迁移块的 `cp`/`mv`/`awk` 形态） | UNVERIFIED | macOS 真机 `dtruss`/`fs_usage` 观察 `/tmp/sh-thd.*` |
| 2 | macOS 钥匙串 / Security.framework | UNVERIFIED | 真机 `set/get/delete/exists` + `--keychain` 分区 |
| 3 | macOS launchd 注入 | UNVERIFIED | 真机登录后 `launchctl getenv` 与清理 |
| 4 | `mkdir` 锁 macOS 真机可用性 | UNVERIFIED | 真机复跑 `s_store.sh` 第 5 段、`test_registry_partition.sh` 第 3 段 |
| 5 | O-1 非默认 `AISANDBOX_KCH_SERVICE` 下迁移无默认服务门禁 | 非阻断观察（minor） | 下轮加 tag 门禁或修注释；可自愈 |
| 6 | O-2 §3.6 注入器行号随 R2 位移 | 非阻断观察（文档时效） | 下轮改用函数名定位 |
| 7 | D-4 远端分支实态 | 记录 PASS / 远端 UNVERIFIED | 有凭据会话执行 `git ls-remote --heads origin 'trae/*'` |
| 8 | L-1 `reg_other_owner` 不含旧清单；L-2 ticket/锁遗留 | 遗留（非本轮范围） | 按上轮 §7 带走 |

---

## 7. 签收

| 角色 | 结论 |
|---|---|
| 质量门禁工程师（复核席） | R1 **PASS**、R2 **PASS**、FAIL **0**、UNVERIFIED **4**（macOS）；**Linux 面全 PASS**；**本轮整体非全 PASS**，卡 macOS 真机 4 项 |
