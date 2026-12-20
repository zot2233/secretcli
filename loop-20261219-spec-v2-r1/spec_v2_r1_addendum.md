# spec v2 R1 修订说明（S-3：两列 → 单列 + 反查）

- 轮次：2026-12-20 Loop · spec v2 R1（返工）
- 依据：最终独立复核 R1 —— `loop-20261219-final-review/final_review.md` §3.1（S-3 的 §3.6「两列」未照做 → FAIL minor）、§7 返工清单 R1、§8
- 修订对象：`loop-20261219-spec-v2/defect_spec_v2.md`（v2 原文，**未改动**）
- 本轮产出：`defect_spec_v2_r1.md`（修订后全文）、本文件、`SHA256SUMS`
- 边界：只改规格文字；未改产品代码、未改 `repro_v2/` 脚本、未改 `selftest.sh`、不提交、不 push、不改 main/历史、未动 `gui/` 与 Swift/动画、未写归档
- 角色分工：R2（`selftest.sh` 第 11 条断言空转）**不由本席实施**，归凭据授权工程师；本席只在 §3.6 留衔接口径

---

## 1. 输入校验（独立读数）

| 输入 | 字节 | sha256 | 说明 |
|---|---|---|---|
| `final_review.md` | 16,179 | `88e05dc74c90efecc764497c29a0074d8817a1d7ba5f6da005c83173e2a6bf0c` | R1 依据；§3.1 给出「两列打红 harness / 注入器写入垃圾变量名」两项实测 |
| `defect_spec_v2.md` | 42,165 | `3e641d6101e0953afe1cacedffbd7889021b363c4490b28ace119462e74e9d6b` | v2 原文；本轮只读，未改（与 v2 `SHA256SUMS` 一致） |
| `secretcli-fix.bundle` | 177,376 | `b8314c2ac183c73a7cf5d828f03546c49244f790af2aab0b919bd7b7d4000fed` | 克隆到 `/tmp/r1rev/sc`，分支 `trae/agent-1e1b803160daab33`，HEAD `41e8783`，`git status --porcelain` 0 行 |

复跑环境：Linux 沙箱，`/bin/sh`=dash，`shasum`/`sha256sum`/`openssl` 均存在。全部脚本只读工作副本；临时 HOME 均在 `/tmp`，退出即清理。

---

## 2. 变更清单（4 处，均为规格文字）

| # | 位置（R1 文件行） | 类型 | 摘要 |
|---|---|---|---|
| C1 | L1、L10–L16（标题＋新增「R1 修订摘要」） | 新增 | 写清依据、改动范围、定稿口径、未做项、原文保留与哈希 |
| C2 | L56（§0.4 新增第 5 条） | 新增 | 登记 R1 只改 S-3 §3.6，其余条款不动 |
| C3 | L72（§1 速览 S-3 行末列） | 改写 | 「可直接派工（补稳定性读数）」→「R1 收口：单列＋反查，与 HEAD `41e8783` 实现一致（§3.6）」 |
| C4 | L421–L493（§3.6 全段） | 重写 | 修法改「单列 + 文件名分区 + 反查命令」；补两列不可行的三条证据；验收补 `registry_key_count_after_cross_delete=1` 与默认库行为不变；新增 R1→R2 衔接与附带风险 |

未改：§0.1–§0.3、§1 其余行、§2 全部（A-1/A-4/A-5/S-4/通用）、§3.1–§3.5、§3.7–§3.8、§4–§8。`diff` 仅 5 个 hunk：新增 81 行、删除 6 行（标题 1 行、§1 速览 S-3 行 1 行、§3.6 的读数/修法/验收/环境注意 4 行）。

---

## 3. 逐段变更

### 3.1 C1：标题与「R1 修订摘要」

- **from**：`# 非 GUI 缺陷规格 v2（2026-12-19 Loop · 按质量门禁终审意见修订）`，无修订块。
- **to**：标题改为 `# 非 GUI 缺陷规格 v2 · R1 修订（2026-12-20 Loop · S-3 改「单列 + 反查」）`，并在「替代关系」段之后新增 5 条摘要：依据（final_review §3.1/§7 R1）、改动范围（只 §3.6＋两处一行）、定稿口径（单列＋反查，与 `41e8783` 一致，不要求改实现）、未做项、原文保留（42,165 B / `3e641d61…9d6b`）。
- **理由**：复核要求「spec 条款与实现一致并留痕」。留痕必须能在开头一眼看出「这是哪一轮、依据哪份复核、改了哪一段、原文在哪」，否则下一轮复核要重读全文才能确认。

### 3.2 C2：§0.4 第 5 条

- **from**：§0.4 只有 v1→v2 的 4 条。
- **to**：新增第 5 条，声明 R1 只改 S-3 §3.6（两列→单列＋反查、补 `registry_key_count_after_cross_delete=1`、加 R1→R2 衔接），S-3 的缺陷存在性/根因/级别不动。
- **理由**：§0.4 是「本轮改了什么」的索引；不加会把 R1 的改动混进 v2 的历史叙述里，违反「只新增并留痕」。

### 3.3 C3：§1 速览 S-3 行

- **from**：`| S-3 | … | P2 | FAIL | 可直接派工（补稳定性读数） |`
- **to**：`| S-3 | … | P2 | FAIL | R1 收口：单列＋反查，与 HEAD \`41e8783\` 实现一致（§3.6） |`
- **理由**：速览是派工入口；原文「可直接派工」会让实施方按两列去做，正是本轮要消除的歧义。

### 3.4 C4：§3.6 重写（核心）

| 子项 | from（v2） | to（R1） |
|---|---|---|
| 读数 | 只有修前一行 | 拆「修前（`s_store.out`）/ 修后（R1 轮复跑 HEAD）」，修后含 `registry_key_count_after_cross_delete=1` |
| 修法 | 「`REG` 按 `SVC:KC` 哈希分区（12 位十六进制），**保留 `SVC  KEY` 两列**便于排障；`inject_env.sh` 的 `STATE` 同步；读取兼容单列旧格式」 | 5 条：① 登记表只存一列键名；② 归属由 `.injected_keys.p.<sha256("SVC\tKC")[:12]>` 表达；③ 反查命令（输入/输出/示例/方向限制）；④ 旧格式只读兼容；⑤ 等价性声明（不要求改实现） |
| 两列为何不可行 | 无 | E1 harness `grep -qxF` 整行（两列 rc=1）；E2 注入器 `exists`/`unsetenv` 把第二列当变量名（A/B 探针：登记被丢弃、垃圾 `unsetenv`、rc=0 静默）；E3 `reg_has`/`reg_del` 也按整行 |
| 验收 | `unsetenv_calls_cross_service=0`、`registry_has_XSVC_KEY_after=yes`、默认 delete `unsetenv=1`、`registry_files_after_two_sets=1` | 加 `registry_key_count_after_cross_delete=1`；把默认库行为写成三项同表（`rc_delete_registered`/`unsetenv_calls_registered`/`default_service_entry_still_present_rc`＝0/1/0 不变）；补复跑入口与 selftest 用例 8 |
| 环境注意 | 「须声明由 `shasum` 承担，避免换环境二次踩坑」 | 保留 `shasum` 口径，并写明实现已内置 `shasum`→`sha256sum`→`openssl` 三路回退（`secret_store.sh:61-72`、`inject_env.sh:22-31`） |
| R2 衔接 | 无 | 新增：harness 按「旧清单 ∪ 分区」求并；旧清单失效行要有迁移/清理断言；R2 归凭据授权工程师；附空转实测 |
| 附带风险 | 无 | 新增：`reg_other_owner` 不扫旧清单（final_review §3.2 附带发现），建议随 R2 处置 |

---

## 4. 理由与最小证据

### E1 两列会打红验收 harness（规格自相矛盾）

- 口径：`repro_v2/s_store.sh:73-78` 的 `reghas` = `grep -qxF "$1" "$f"`（整行精确）；实现侧同名 helper：`tests/test_registry_partition.sh:177-183`。
- R1 轮实测：

```text
printf 'SVCKEY\n'      > oneline.txt ; grep -qxF SVCKEY oneline.txt → rc=0
printf 'svc\tSVCKEY\n' > twocol.txt  ; grep -qxF SVCKEY twocol.txt  → rc=1
```

- 结论：两列下 `registry_has_XSVC_KEY_after=yes` **物理不可达**。这与 final_review §3.1 第 1 条读数一致。

### E2 注入器会把第二列当变量名（产品面危害）

- 代码路径：`inject_env.sh:176-209`，`old` 为整行；`"$STORE" exists "$old"`（195）→ 非 0 走失效清理 → `"$LC" unsetenv "$old"`（207），且不写回 `TMP`。
- R1 轮 A/B 探针（唯一变量是登记行格式；库中 `KEEPKEY` 均存在、`pairs` 均为空）：

```text
A 单列：A_rc=0  A_state_after=[KEEPKEY|]  A_unsetenv_calls=0
B 两列：B_rc=0  B_state_after=[]          B_unsetenv_calls=1
        B 的 unsetenv 参数 = aisandbox-secrets.v2<TAB>KEEPKEY
        stderr：已清除失效环境变量：aisandbox-secrets.v2<TAB>KEEPKEY
```

- 结论：两列会让「库里确实存在」的键被当失效清出、登记被丢弃，而注入器 `rc=0` 静默成功——比 harness 打红更严重。与 final_review §3.1 第 2 条一致。

### E3 delete 门禁同样按整行

- `reg_has`（`secret_store.sh:99-108`）`grep -qxF`；`reg_del`（`145`）`awk '$0 != k'`。两列会让 delete 的登记门禁失配，只能落兜底路径，等于把 S-2 的「只清本工具登记过的名字」纪律打薄。

### E4 单列 + 反查是等价实现（可复核）

- 分区文件名与 `(SVC, KC)` 一一对应，两列承载的信息**完全冗余**；反查命令可直接复算。
- R1 轮实测（`shasum` 与 `sha256sum` 同值）：

```text
printf '%s\t%s' 'aisandbox-secrets.v2' '' | shasum -a 256 | cut -c1-12 → d4c084084eff
printf '%s\t%s' 'aisandbox-memory'     '' | shasum -a 256 | cut -c1-12 → e939a378e8c1
```

- 与实现一致：`secret_store.sh:61-72`（`reg_tag`）、`185-186`（`REG`）；`inject_env.sh:19-35`（`STATE`）。final_review §2.2 第二席独立复现的分区名 `.injected_keys.p.d4c084084eff` 同值。

### E5 行为面验收读数（R1 轮独立复跑，非引用 handoff）

`s_store.sh` 打 HEAD `41e8783`（`/tmp` 克隆）：

```text
registry_has_XSVC_KEY=yes
rc_delete_other_service=0
unsetenv_calls_cross_service=0
registry_has_XSVC_KEY_after=yes
registry_key_count_after_cross_delete=1
default_service_entry_still_present_rc=0
registry_files_after_two_sets=1  (期望 1)

D-1/D-2 不回归：rc_set_no_inject=0 / launchctl_calls=0 / registry_lines=0；
                rc_delete_unregistered=7 / unsetenv_calls_unregistered=0；
                rc_delete_registered=0 / unsetenv_calls_registered=1
S-4 不回归：writer_finished_while_injector_paused=no / registry_lines=2 / lost_update=no
配套：tests/test_registry_partition.sh 33/33；tools/env-inject/selftest.sh 47/47
```

### E6 R2 空转证据（只登记，不改）

- `selftest.sh:49-56` 的 `sfile()` 只 glob `.injected_keys.p.????????????`；`:193` 预置旧清单 `K4,K6`；`:197` 断言 `hasnt K6 "$(sfile)"`。
- R1 轮复刻（`SKIPNL K6` + 旧清单 `K4,K6`）：`partition_lines=[K4,]`、`legacy_lines=[K4,K6,]`、`unsetenv K6=1`、断言 `PASS`、`legacy_still_has_K6=yes`。
- 即：断言恒真、旧清单失效键永驻（每轮登录重复 `unsetenv`）。这与 final_review §3.2 判定一致，归 R2。

---

## 5. 未改动项（防止越界）

- v2 原文 `loop-20261219-spec-v2/defect_spec_v2.md`：未改（哈希与 v2 `SHA256SUMS` 一致）。
- `repro_v2/` 全部脚本与历史输出：未改；本轮复跑只把输出留在 `/tmp/r1rev/`，未回写共享目录。
- `selftest.sh`、`test_registry_partition.sh`、任何产品脚本：未改。
- 10 条缺陷的存在性/根因/级别，S-1/S-2 PASS 判定，9 条 FAIL 的修法（除 S-3 文字），UNVERIFIED 4 项（macOS here-doc、钥匙串、launchd、`mkdir` 锁）：全部不动。
- 未提交、未 push、未改 main/历史/归档、未动 `gui/` 与 Swift/动画。

---

## 6. 三态与闭环判定

| 项 | 判定 | 依据 |
|---|---|---|
| R1（S-3 规格文字与实现一致） | **PASS（闭环）** | §3.6 已按 final_review §3.1「推荐修法」改为单列＋反查；与 HEAD `41e8783` 逐条对得上（E4）；行为读数由 E5 独立复跑复核；v2 原文留痕（C1/本文件） |
| R1 的返工验收口径「spec 条款与实现一致并留痕」 | **满足** | 条款、理由、证据、原文哈希均在 R1 文件与本文件中 |
| R2（`selftest.sh` 第 11 条空转） | **未闭环（不在本轮范围）** | E6；R2 归凭据授权工程师；§3.6 已写明 harness 必须「旧清单 ∪ 分区」求并＋旧清单失效行迁移/清理断言 |
| macOS 4 项 | **UNVERIFIED（维持）** | 本轮无 macOS 真机；UNVERIFIED 不折算通过 |

**R1 是否闭环：是**（规格侧）。**本轮整体是否可称全 PASS：否**——R2 未闭环、macOS 4 项仍 UNVERIFIED。

---

## 7. 是否需要质量门禁复核

**建议需要，且只需一次轻量复核。** 理由：

1. R1 本身就是复核意见的返工，按 final_review §3.1「返工验收」要求「spec 条款与实现一致并留痕」，需由复核席核对文字—实现一致性，而不是由本席自证。
2. 复核只需三件事：① 对 `defect_spec_v2_r1.md` §3.6 与 HEAD `41e8783` 的 `secret_store.sh:61-72/99-150/185-189`、`inject_env.sh:19-35/167-213` 逐条对读；② 复跑 `s_store.sh` 第 3 段确认 E5 六项读数；③ 确认 v2 原文件哈希未变（`3e641d61…9d6b`）。
3. 不需重跑 A-1/A-4/A-5 与 macOS 面；R2 另行由凭据授权工程师交付后再合并复核。

**复核时须一并确认的两点**：① §3.6 的「等价实现，不要求改实现」不能被读成「S-3 降级」——行为断言一条未减；② R2 未闭环前，验收报告必须注明「移出清单」测试覆盖为空转。

---

## 8. 产物

| 文件 | 说明 |
|---|---|
| `defect_spec_v2_r1.md` | 修订后全文（v2 + 4 处变更），可直接送复核 |
| `spec_v2_r1_addendum.md` | 本文件：变更段、理由、最小证据、闭环判定、R2 接口 |
| `SHA256SUMS` | 上述两个文件的 sha256 与字节数，可离线复核未被改动 |
