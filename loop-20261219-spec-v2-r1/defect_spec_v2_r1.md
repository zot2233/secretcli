# 非 GUI 缺陷规格 v2 · R1 修订（2026-12-20 Loop · S-3 改「单列 + 反查」）

审查主体：代码评审工程师（只读评审席）
产物性质：**缺陷 spec only**。未改任何产品代码、未提交、未 push、未改归档、未动 `gui/`、未动 Swift/动画。
三态口径：PASS / FAIL / UNVERIFIED。本文件不使用「基本通过」「应该没问题」等中间态；UNVERIFIED 不折算为通过。

**替代关系：本会话替代 `6b2616b6b9da593acbd25624` 的 v2 续跑**（该续跑 4042 启动失败、无结果）。
本目录只新增，不覆盖 v1：读取 `/trae/shared/agv2_58d7f4c13c35f42dd3be477648d260c449d3ab2c/loop-20261219-spec/`，写入 `loop-20261219-spec-v2/`。

## R1 修订摘要（2026-12-20）

- **依据**：最终独立复核 R1（`loop-20261219-final-review/final_review.md` §3.1、§7 返工清单 R1）。
- **改动范围**：只改 **§3.6 S-3**（修法文字、为什么不能两列、验收读数、R1→R2 衔接），另在 §0.4 与 §1 速览各同步一行；**其余条款逐字保留 v2**。
- **定稿口径**：S-3 采用「登记表单列键名 + 文件名哈希分区 + 反查命令」，与 HEAD `41e8783` 的实现一致；**不要求改实现、不改验收 harness**。
- **未做**：未改产品代码、未改 `repro_v2/` 脚本、未改 `selftest.sh`、不提交、不 push、不改 main/历史、未动 `gui/` 与 Swift/动画、未写归档。
- **原文保留**：v2 原文件 `loop-20261219-spec-v2/defect_spec_v2.md` 未改（42,165 B，sha256 `3e641d61…9d6b`）；逐段变更与理由见同目录 `spec_v2_r1_addendum.md`。

---

## 0. 输入、基线与修订摘要

### 0.1 输入校验（独立读数）

| 输入 | 字节 | sha256 | 与任务给定是否一致 |
|---|---|---|---|
| v1 spec `loop-20261219-spec/defect_spec.md` | 31,279 | `9701a6abd862d780175b9aae4fb9ebd20b714738f5e6f4b360767d0f40f2d9dd` | 一致（`9701a6ab…d9dd`） |
| 质量门禁终审 `loop-20261219-spec-review/spec_review.md` | 32,908 | `958cc55bfdfd853593233329299728745f1ce1eee4d867d3f079b718545c4d81` | 一致（`958cc55b…4d81`） |
| 基线锁定 `loop-20261219-lock/lock_report.md` | 15,993 | `ad8df988577e7297acd3a6b95313687d658a06ca18c2dbd86d8142856f96f3a4` | 一致 |

### 0.2 本轮基线（用户已定，不改）

| 仓库 | 起点 | 校验 | 说明 |
|---|---|---|---|
| aio-mcp-server | `cc112befae2fc5a52c5c056c3bb06c5c47213e94` | 代码等价 `151841b`；`git diff --name-only 151841b cc112be` 仅 2 个 `.patch`，代码零差异 | 审查面 `server.py` 5879 行、`shim.py` 305 行、`http_transport.py` 1020 行 |
| secretcli | `d7fbf9c89d514a5624a6b0e26e8fa0c1d3eb8f06` | 父 `a05300f`、基线 `75167a7`；`status --porcelain` 0 行 | 审查面 `secret_store.sh` 302 行、`inject_env.sh` 151 行、`memory_inject.py` 224 行 |

复跑环境：Linux 沙箱，Python 3.13.5，`/bin/sh`=dash。两仓均以 bundle 克隆到独立工作副本（`/tmp/v2repo/aiomcp` 分支 `rev-cc112be`、`/tmp/v2repo/secretcli` 分支 `rev-d7fbf9c`），非 detached HEAD，工作树 0 行改动；全部脚本对工作副本只读。

### 0.3 基线漂移待核（**新增**）

本轮**继续锁 `d7fbf9c` / `cc112be`**，不切换。以下漂移只读核过，记录待下轮决定，不影响本 spec 的行号与读数。

| # | 仓库 | 只读读数（2026-12-20） | 是否在本轮改动面 | 待核动作 |
|---|---|---|---|---|
| B1 | secretcli | 远端分支 `refs/heads/trae/agent-1e1b803160daab33` 已到 `03b7c42828f4c57a7643a3c71145e2e1ed136bd6`；`git rev-list --count d7fbf9c..03b7c42` = **3**，`behind` = 0。三提交：`0d29b8e` v2.75.0、`fbaee45` v2.75.1（开屏/锁定页）、`03b7c42` merge(dockless-lsuielement)（12-18 三仓全分支合并） | **否**。`git diff --stat d7fbf9c 03b7c42` 仅 3 个文件：`README.md`、`tools/secrets-editor/SecretManager.swift`、`tools/secrets-editor/build_secretmgr.sh`；**未触碰** `secret_store.sh`/`inject_env.sh`/`memory_inject.py` | 下轮若把基线切到 `03b7c42`：上述 3 个文件不在本 spec 的缺陷面，S-1/S-2/S-3/S-4/S-6/S-7 的 `file:line` **预计不变**，但仍须按 0.2 的双端点方法重跑一遍行号与 `status`；该 3 提交含 Swift/GUI 面，切换前需先确认「零 GUI/Swift 改动」口径是否被打破 |
| B2 | aio-mcp-server | 远端 `refs/heads/main` 现为 `7241f34ff38aed281392f4a45d5d3de7af608b26`，**与任务给定的 `0653c3d` 不一致**；`0653c3d..main` = 28 个提交，其中 `cc112be..main` = **24** 个提交；`main..cc112be` = 0（main 已包含 `cc112be`） | **否**（本轮起点仍是 `cc112be`），但 `cc112be..main` 的 diff **命中 `server.py`、`shim.py`**，并新增 `gui/*`、`tests/test_backend_loop_20261217.py` 等 | **本轮不得按 main 实施**。下轮若改基线到 main：A-1/A-2/A-3/A-4/A-5/A-6 的行号、`failed`/`ticket`/`stop` 相关代码均需重新定位与复跑；A-1/A-4/A-5 的验收脚本必须先在 main 上重出修前读数 |

**结论**：B1 属「远端领先但未触碰审查面」，风险可控；B2 属「main 已前移且触碰审查面」，是本轮之后最大的行号风险源。两项均不构成本轮 spec 的 FAIL，但**不得在回执里写成「基线无漂移」**。

### 0.4 v1 → v2 修订范围

1. **A-1、A-4、A-5、S-4、通用（shell 脚本自包含）**：按终审 §6 放行条件逐项闭环（§2）。
2. **终审次要项同批修订**：S-2 补 `196`；A-5 行号 `471→494`、`4114→3205-3214`/`4130`；A-1「另有 7 处」改为实测口径；§1 速览补 UNVERIFIED 行；S-6 落点 `61-66→45-66`；S-7 补 `--all` 用例并写明与 S-6 的读数耦合。
3. **新增**：§0.3 基线漂移待核；§7 复现资产与修后模拟读数（`repro_v2/sim_fixed/`）。
4. **保持不动**：10 条缺陷的存在性判定、根因、级别；A-2/A-3/A-6/S-1/S-2/S-3 的修法；`gui/`、`build_gui.sh`、SwiftUI/动画、`SecretManager.swift` 一律不读改（仅对 A-5 的 GUI 消费方做只读签名计数，用于证明「随机 int 零改动」）。
5. **R1（2026-12-20，本轮）**：只改 **S-3 的 §3.6**——把「保留 `SVC KEY` 两列」改为「登记表单列键名 + `SVC:KC` 哈希分区文件名 + 反查命令」，补 `registry_key_count_after_cross_delete=1`，并新增 R1→R2 衔接；其余条款（含 S-3 的缺陷存在性、根因、级别）不动。

---

## 1. 结论速览

| ID | 缺陷 | 位置 | 级别 | 缺陷状态 | v2 spec 可执行性 |
|---|---|---|---|---|---|
| A-1 | `Upstream.stop()` 固定以 `UPSTREAM_DOWN` 结清排队任务，停用/急停/吊销的具体原因永远到不了调用方 | server.py:1965/1981 | P1 | FAIL | 已重写修法与验收（§2.1） |
| A-2 | 取消落在 reserve→submit 窗口时，`Scheduler.submit` 把原因抹成 `cancelled` | server.py:780-785 | P2 | FAIL | 可直接派工 |
| A-3 | hub 不可达时，带 id 的请求既无终答也无错误帧 | shim.py:161-199 | P1 | FAIL | 可直接派工 |
| A-4 | 同 id 重试的合法终答被 `failed` 表丢弃；`failed` 无连接维度 | shim.py:68/91/169/245-258 | P2 | FAIL | 已改为「连接+id」键控并补 M1（§2.2） |
| A-5 | ticket 全局单调可枚举、无归属校验：任一客户端可遍历他人完整工具结果 | server.py:60/548-553/3579/3614/3705 | P2（隐私） | FAIL | 已改判「随机 int + 审计」，零 GUI 改动（§2.3） |
| A-6 | HTTP `POST`+`progressToken` 的 SSE 分支每请求泄漏 1 个 Outbox 写线程 | http_transport.py:472-480 | P3 | FAIL | 可直接派工 |
| S-1 | D-1 复核：memory 镜像经 wrapper 写入已不污染 launchd env / `.injected_keys` | secret_store.sh:106-150 | — | PASS | 复核成立 |
| S-2 | D-2 复核：`delete` rc=0 分支已改为「仅清本工具登记过的名字」 | secret_store.sh **196 与 211** | — | PASS | 复核成立（行号已补 196） |
| S-3 | 注入登记表未按 `--service`/`--keychain` 分区 | secret_store.sh:42/211 | P2 | FAIL | R1 收口：单列＋反查，与 HEAD `41e8783` 实现一致（§3.6） |
| S-4 | D-2 门禁 + 注入器整表重写 ⇒ 登记丢失后「库里已删、环境仍在」且永不自愈 | secret_store.sh:211 / inject_env.sh:121 | P2 | FAIL | 已补确定性并发用例与分层读数（§2.4） |
| S-6 | ERRTAG id 归一化碰撞（`A.B`/`A-B`→`A_B`）静默丢条 | memory_inject.py:25-31,**45-66** | P3 | FAIL | 可直接派工（落点已澄清） |
| S-7 | `purge` 删除范围＝该服务全部键，且 `--no-backup` 不可恢复 | memory_inject.py:158-165 | P2 | FAIL | 可直接派工（补 `--all` 用例） |
| — | macOS `sh`（bash 3.2）here-doc 临时件形态（`inject_env.sh:87-89`） | inject_env.sh:87-89 | 观测项 | **UNVERIFIED** | 需 macOS 真机；本轮不得判 PASS/FAIL |

**汇总**：FAIL 10、PASS 2、**UNVERIFIED 1**。10 条 FAIL 的修前读数均已由 `repro_v2/` 独立复跑并核对：`a2`/`a3`/`a6`/`s_vault_disproved` 与 v1 **逐字节一致**（`s_vault` 仅时间戳）；`a1`/`a4`/`a5`/`s_store` 因按终审意见重写脚本，**原读数项一致、读数项有扩展**（新增断言与分层读数，见 §2/§7.2）。

**本轮是否已有足够 spec 进入实施：是**。A-1/A-4/A-5/S-4 的修法与验收已按终审意见重写，并用「修后模拟」验证验收可达（§7.3，模拟只打在 `/tmp` 临时副本上，不是产品代码）。唯一保留项是 UNVERIFIED 的 macOS here-doc 形态与 S-4 锁的 macOS 真机复核。

---

## 2. 五项门禁闭环（门禁意见 → 修法 → 验收读数）

### 2.1 A-1：停机原因被固定文案覆盖

**门禁意见（终审 §2 A-1 / §6-1）**：v1 复现脚本仍是「先 `up.stop()` 再 `cancel_pool(specific)`」的旧调用序；按 v1 修法 1 透传后，job 已被默认原因结清并移出排队桶，后面的 specific `cancel_pool` 命中 0，脚本**永远不会翻转**。另：「`Upstream.stop` 另有 7 处调用」措辞自相矛盾；`AioServer.stop()` 标 5665，实际 `u.stop()` 在 5666。

**修法（产品代码，下一步实施）**

1. `Upstream.stop(self, reason="UPSTREAM_DOWN")`（server.py:1965），把 `reason` 透传给 `sched.cancel_pool(self.name, reason)`（1981）。
2. 三个调用点改为直传原因，并**删除其后重复的 `cancel_pool`**：
   - 4924 `up.stop("UPSTREAM_DISABLED")`，删除 4926；
   - 5020 `u.stop("KILL_SWITCH")`，删除 5022；
   - 5096 `up.stop("OAUTH_REVOKED")`，删除 5097。
3. `Upstream.stop` **共 7 处调用**（`grep -n "up\.stop()\|u\.stop()" server.py` → 4351、4376、4907、4924、5020、5096、5666）：其中 4 处保持默认（4351、4376、4907、5666），3 处改传具体原因（4924、5020、5096）。签名带默认值即可零改动其余 4 处。
4. `AioServer.stop()`（5654）内的 `u.stop()`（5666）保持默认，退出语义仍为 `UPSTREAM_DOWN`；如需区分可显式传 `"HUB_SHUTDOWN"`，本轮不做。
5. **不要**给 `Scheduler._cancel_jobs_locked`（910）加「覆盖已取消 job 的 state」逻辑——会让先到的原因被后到的覆盖，制造新的不确定顺序。

**复现脚本（v2，已重写调用序）**：`repro_v2/a1_f5_e2e.py`。只保留 `up.stop(reason)`；不再调用 `cancel_pool(specific)`；断言 `job.state == reason` 且 `_cancel_outcome(job)["code"] == reason`。修前代码上 `stop()` 不收参数，脚本以 `stop_accepts_reason=False` 记录并退回旧签名，不抛栈。

**验收读数（修前，`repro_v2/a1_f5_e2e.out`）**

```
caller_reason=UPSTREAM_DISABLED
  stop_accepts_reason=False
  job.state='UPSTREAM_DOWN'  expect='UPSTREAM_DISABLED'  state_match=False
  code='UPSTREAM_DOWN'  expect='UPSTREAM_DISABLED'  code_match=False
（KILL_SWITCH / OAUTH_REVOKED 同形）
SUMMARY states=['UPSTREAM_DOWN'] codes=['UPSTREAM_DOWN'] all_match=False
VERDICT: BUG PRESENT (具体原因被固定文案覆盖)
```

**验收读数（修后，模拟 `repro_v2/sim_fixed/a1_fixed.out`）**

```
stop_accepts_reason=True
job.state='UPSTREAM_DISABLED'/'KILL_SWITCH'/'OAUTH_REVOKED'  state_match=True
code 同值  code_match=True
SUMMARY states=['KILL_SWITCH','OAUTH_REVOKED','UPSTREAM_DISABLED'] all_match=True
VERDICT: fixed (具体原因直传到调用方)
```

**收口口径**：修前基线来自 v1 旧脚本（`loop-20261219-spec/repro/a1_f5_e2e.py|.out`，不会翻转）；修后验收必须用 v2 脚本。**两者调用序不同，不是同一份脚本的简单回归**；拿 v1 旧脚本做修后回归会永远红。

---

### 2.2 A-4：同 id 重试被 `failed` 表吞掉

**门禁意见（终审 §2 A-4 / §6-2）**：v1 修法 2 的判据「`self.pending.get(rid) is not s` 且 `rid not in failed` 才 drop」把 M1 场景判反了——`sendall` 抛 `OSError` 时同一连接已由 `fail_pending` 回过 `-32000`，该 socket 仍可读，迟到的真终答会因 `pending=None`、`rid in failed` 被**投递**，客户端对同一 id 收到「错误帧 + 真终答」双终态。`failed` 现结构是 `rid → time`，没有连接维度，与「只约束同一连接」的意图对不上。

**修法（产品代码，下一步实施）**

1. `Bridge.__init__`（68）保持 `OrderedDict`，但值改为「(时间, socket)」：
   - `fail_pending`（91）：`self.failed[rid] = (time.time(), sock)`。
2. `send_line` 在 `self.pending[rid] = s`（169）之前同步 `self.failed.pop(rid, None)`——同一 id 的新一次投递视为新请求。
3. `read_loop`（245-258）的 drop 判据改为按连接键控：

```python
ent = failed.get(rid)
if ent is not None and ent[1] is s:      # 同一连接上已回过错误帧 → 丢弃迟到真终答
    drop = True
    failed.pop(rid, None)
elif self.pending.get(rid) is s:          # 当前挂载连接的正常终答
    self.pending.pop(rid, None)
elif self.pending.get(rid) is not None:   # 旧连接迟到帧，新连接同 id 仍在等
    drop = True
```

4. **不要**删除 `failed`；它仍是 M1 的唯一防线。也不要退化成「只看 `rid in failed`」（v1 现状）或「只看 pending」。

**复现/验收脚本（v2，双用例）**：`repro_v2/a4_shim2.py`
- **用例 1（重试，应投递）**：假 hub 第 1 条连接静默断开，客户端用同一 id 重发，第 2 条连接回 `RETRY_OK`。修后应 `stdout_frames=2`、第 2 帧为 result、`error_frames=1`。
- **用例 2（M1 反向，应丢弃）**：用真 `Bridge.read_loop` + `socketpair`；先 `fail_pending` 写错误帧，再从**同一 socket** 送入迟到真终答。修后应 `stdout_frames=1`、`late_frame_delivered=False`、`drop_logged=True`。

**验收读数（修前，`repro_v2/a4_shim2.out`）**

```
CASE retry: stdout_frames=2 delivered=False error_frames=2
CASE retry: stderr_tail=['aio-mcp shim: dropped stale terminal frame for already-failed id']
CASE m1: stdout_frames=1 late_frame_delivered=False error_frames=1 drop_logged=True
CHECK retry_delivered=False (期望 True)
CHECK m1_single_terminal=True (期望 True，回归守卫)
VERDICT: BUG PRESENT (同 id 重试的终答被 failed 表丢弃)
```

**验收读数（修后，模拟 `repro_v2/sim_fixed/a4_fixed.out`）**

```
CASE retry: stdout_frames=2 delivered=True error_frames=1
CASE m1: stdout_frames=1 late_frame_delivered=False error_frames=1 drop_logged=True
CHECK retry_delivered=True
CHECK m1_single_terminal=True
VERDICT: fixed
```

**修法反例的判别力（模拟 `repro_v2/sim_fixed/a4_badfix_m1_regression.out`）**：把 v1 修法 2 的判据原样建模后，用例 1 变绿，但用例 2 变红：

```
CHECK retry_delivered=True
CHECK m1_single_terminal=False
CASE m1: stdout_frames=2 late_frame_delivered=True
VERDICT: BUG PRESENT (M1 回归：同连接迟到真终答被投递，出现双终态)
```

即：M1 用例确实能挡住终审指出的错误修法，而不是形式断言。

**真值表（v2 定稿）**

| 用例 | 现行 | v1 修法 2 | v2 修法 |
|---|---|---|---|
| 已回错误帧，**同连接**迟到真终答（M1） | 丢弃 | **投递（错）** | **丢弃** |
| 已回错误帧，**新连接**重试拿到真终答（A-4） | 丢弃 | 投递 | **投递** |
| 无 failed，当前挂载连接返回 | 投递 | 投递 | 投递 |
| 旧连接迟到帧，新连接同 id 在等 | 丢弃 | 丢弃 | 丢弃 |

---

### 2.3 A-5：ticket 可枚举，跨连接读取

**门禁意见（终审 §2 A-5 / §2.1 / §6-3）**：v1 的 conn_ctx 归属绑定有四处硬伤——裸 POST 的 `_job_connection_id` 返回 `None`（2698-2712），守卫短路；裸 POST 的 `session_id` 恒为 `None`，`None == None` 恒真；绑定会打断 `gui/AIOMCPManager.swift:4176` 的 `fetchTaskResult(_ ticket: Int)` 跨连接读取（GUI 不在本轮改动面）；v1 脚本用字面量 `"ok"`、不传 conn_ctx，永远不会产出 `client_B_state=forbidden`。终审明确：**改用随机不可枚举 int ticket，保留跨连接可读**，而不是用功能回归换隐私。

**修法（产品代码，下一步实施）**

1. `new_ticket()`（548-553）由自增改为随机 int，保持 `int` 类型：

```python
def new_ticket():
    global TICKET
    with TICKET_LOCK:
        TICKET = secrets.randbelow((1 << 53) - 1) + 1
        return TICKET      # 53 位上限：JSON/Swift NSNumber 均可精确表示
```

   如需严格防碰撞，可在 `TICKET_LOCK` 内维护 `issued` 集合并重试；**不要**在持 `TICKET_LOCK` 时访问 `TASKS`（避免锁序反转）。
2. **不动** `_task_status`/`_task_result`/`_cancel` 的签名（3579/3614/3705），**不加** `conn_ctx` 参数、**不做**归属拒绝；`process_message`（4015）→ `handle_call`（4130）的现有传参链路不变。
3. 审计：`_task_result` 的 missing 分支（`if not j:`）增加 `self.logger.emit("ticket_miss", ticket=tk)`，语义是「携带 ticket 但 ticket 未命中」，用于发现扫描；`_task_status` 不加（避免正常轮询噪声）。
4. GUI/日志/`TASKS`/`aio_cancel` **零改动**：`gui/AIOMCPManager.swift:4176` 的 `fetchTaskResult(_ ticket: Int)` 与 `:199` 的 `let ticket: Int?` 保持 `Int`；日志按 `bootID#ticket` 合并只要求进程内唯一，随机 int 仍唯一；`TASKS` 键类型仍是 int；`aio_cancel(ticket)` 只做 `TASKS.get`。
5. 明确**不做**的事：不加 `client_B_state=forbidden` 一类归属读数；不把「同连接迟到真终答」从丢弃改投递（A-4 的 M1 不受影响）。

**复现/验收脚本（v2，重写）**：`repro_v2/a5_ticket_scope.py`
- 真实 `structuredContent.state`（不再用字面量）；
- 连号枚举：`1..200` 逐个读，统计命中 victim 结果的次数；
- 随机性：1000 次 `new_ticket()` 的 `span`、是否严格连号、重复数、类型；
- 裸 POST / SSE 会话各一条经 `handle_call` 的真实分派断言；
- 20 个不存在 ticket 的 `ticket_miss` 审计计数；
- GUI 消费方签名只读断言（`fetchTaskResult(_ ticket: Int)` 是否存在）。

**验收读数（修前，`repro_v2/a5_ticket_scope.out`）**

```
cross_conn_A=ok state=done chars=83
cross_conn_B=ok state=done chars=83
enum_window=200 enum_hits=1
ticket_sample=1000 span=999 consecutive=True dups=0
ticket_type_int=True
tasks_keys_all_int=True
bare_post_read=ok state=done
sse_session_read=ok state=done
ticket_miss_probes=20 ticket_miss_records=0
gui_fetchTaskResult_ticket_Int=yes
CHECK enum_hits_zero=False
CHECK span_ge_2^40=False
CHECK not_consecutive=False
CHECK miss_audit_20=False
VERDICT: BUG PRESENT (ticket 可枚举/无审计，横向读取通道仍开放)
```

**验收读数（修后，模拟 `repro_v2/sim_fixed/a5_fixed.out`）**

```
cross_conn_A=ok state=done chars=83
cross_conn_B=ok state=done chars=83
enum_window=200 enum_hits=0
ticket_sample=1000 span=8996960955760135 consecutive=False dups=0
（span 为随机值，每次运行不同；判据是 `span >= 2^40`，见 CHECK 行）
ticket_type_int=True
bare_post_read=ok state=done
sse_session_read=ok state=done
ticket_miss_probes=20 ticket_miss_records=20
gui_fetchTaskResult_ticket_Int=yes
CHECK enum_hits_zero=True
CHECK span_ge_2^40=True
CHECK not_consecutive=True
CHECK no_dups=True
CHECK cross_read_kept=True
CHECK bare_post_ok=True
CHECK sse_ok=True
CHECK ticket_type_int=True
CHECK miss_audit_20=True
VERDICT: fixed
```

**口径说明（必须保留，不得被读成「全绿」）**：
- 「跨连接互读」**不是本轮要消除的缺陷**，而是保留的既有语义（GUI/重连/裸 POST 依赖它）。本轮消除的是「连号枚举即可遍历」。
- 票据仍是 bearer 能力凭证：谁拿到 ticket 仍能读。随机化把暴力枚举成本抬到 2^53 量级；审计 `ticket_miss` 用于发现扫描。**不得**据此判 A-5 降级为「已知设计」。
- 3 条客户端分支（unix 同/异连接、裸 POST、SSE 会话）均有可执行断言；修后全部 `ok`，证明零功能回归。

---

### 2.4 S-4：登记丢失后环境永不清除（含并发根因）

**门禁意见（终审 §2 S-4 / §6-4）**：v1 第 4 段是人工 `grep -vx` 删行，只证明「登记已丢 ⇒ 不再 unsetenv」的**后果**，没有复现「注入器整表重写覆盖并发追加」的**并发根因**；唯一翻转读数 `unsetenv_calls_for_ghost=1` 来自修法 3（delete 兜底），与修法 1/2 无关，属假绿。修法 1 的 `flock -x 9` 在 macOS（BSD userland）默认没有 `flock(1)`，与本仓 `secretctl.swift:146-167` 的 `flock(2)` 不一致。

**根因（已复核，行号准确）**
- `secret_store.sh:42` 单一全局 `REG`；`45-49` `reg_add` 是「查-追加」，无锁；`50-54` `reg_del` 是「awk 过滤 + mv」。
- `inject_env.sh:121` `mv -f "$TMP" "$STATE"` 整表替换；`STATE`（16）与 `REG` 同一文件；`104-119` 清理循环基于本轮 `pairs` 快照。
- 并发窗口：注入器已读 `pairs` 快照、尚未 `mv` 时，另一进程 `set` 完成入库并 `reg_add` 追加；随后 `mv` 用旧快照覆盖 → 追加行丢失。丢失后 `delete` 在 `rc=0` 分支被 `reg_has` 门禁挡住（211），环境永不清除。

**修法（产品代码，下一步实施；三层必须分开归因）**

1. **锁层（并发互斥）**：`secret_store.sh` 的 `reg_add/reg_del` 与 `inject_env.sh` 的「pairs 快照 → 读 STATE → 清理 → mv」共用一把 **`mkdir` 原子锁**（目录 `$HOME/.config/aisandbox/.injected_keys.lock.d`，自旋 + 30s 超时 + EXIT trap 释放）。macOS/Linux 均可用，**不用 shell `flock(1)`**；若坚持 `flock(2)`，须新增一个跨平台 helper（Swift 侧沿用 `secretctl.swift:146-167` 的 `open(O_CREAT|O_RDWR,0600)+flock`）并在上述两个调用点显式调用。**不要复用 `.secretctl.lock`**：secretctl 自己会持锁最长 25s，注入器/wrapper 抢同一把锁有死等风险。
   - 锁序说明：`set` 的 `runbin set/get/exists`（内部用 `.secretctl.lock`）都在 `reg_add` 之前完成并释放，不存在「同时反向持有两把锁」。
2. **合并层（读-合并-写）**：`inject_env.sh` 在 `pairs` 之后、失效清理之前，对 `STATE` 中不在 `TMP` 的键做一次判定——若 `secretcli exists <key>`（同一 `--service/--keychain`）返回 0（库里仍存在），说明是本轮快照之后新增的登记，追加进 `TMP`；返回 1 才按失效键清理。这样既保住并发新增，又不会把 `OLD_KEY` 这类真失效键永久保留。**合并必须先于清理**，否则并发新键会被当成失效键 `unsetenv`。
3. **兜底层（delete 清理）**：`delete` 在 `runbin delete` **之前**先取 `PRE_EXISTS=$(runbin exists "$KEY")`；删除 `rc=0` 后：
   - `reg_has` 为真 → 维持现状（unsetenv + reg_del）；
   - `reg_has` 为假且 `PRE_EXISTS=0` → 仍 `unsetenv`（幂等，失败只告警，不改删除 rc）；
   - `reg_has` 为假且 `PRE_EXISTS=1` → **绝不** unsetenv（本就不存在，如 `PUBLIC_OTHER`），保住 D-2 结论。
   这修正了 v1 修法 3「无条件兜底」会误清公共变量的洞。

**复现脚本（v2，自包含 + 确定性并发）**：`repro_v2/s_store.sh`
- 第 5 段用假后端时序钩子 `FAKE_PAUSE_CMD=pairs` 让注入器在「已读库快照、未整表重写」处暂停；此时另一进程 `set CONC_KEY` 完成入库 + `reg_add`，再放行注入器 → 确定性复现丢行。**没有修改产品脚本，也没有依赖 `sleep` 撞运气**。
- 分层读数：`lost_update`（合并层）、`writer_finished_while_injector_paused`（锁层）、`unsetenv_calls_for_ghost`（兜底层）。

**验收读数（修前，`repro_v2/s_store.out`）**

```
===== S-4c：登记丢失后 delete 的兜底清理读数（只归因修法 3，不证并发根因）
registry_has_GHOST_before=yes
registry_has_GHOST_after=no
rc_delete_ghost=0
unsetenv_calls_for_ghost=0
store_entry_remaining_rc=1

===== S-4a/S-4b：确定性并发丢登记
injector_paused_at_pairs=yes
writer_finished_while_injector_paused=yes  (锁层读数：修后应为 no)
injector_rc=0
registry_files=1
registry_lines=1  (期望 2：MIRROR_KEY + CONC_KEY，无丢行/无重复)
registry_has_MIRROR_KEY=yes
registry_has_OLD_KEY=no
registry_has_CONC_KEY=no
registry_dup_CONC_KEY=0
store_has_CONC_KEY_rc=0
unsetenv_calls_for_CONC=1
lost_update=yes
```

**验收读数（修后，三种单层模拟，`repro_v2/sim_fixed/`）**

| 读数 | 修前 | 只加锁（`s_store_lock.out`） | 只合并（`s_store_merge.out`） | 只兜底（`s_store_fallback.out`） | 归因 |
|---|---|---|---|---|---|
| `lost_update` | yes | **no** | **no** | yes | 锁层或合并层 |
| `registry_lines` | 1 | **2** | **2** | 1 | 锁层/合并层 |
| `registry_has_CONC_KEY` | no | **yes** | **yes** | no | 锁层/合并层 |
| `registry_dup_CONC_KEY` | 0 | **1** | **1** | 0 | 锁层/合并层 |
| `unsetenv_calls_for_CONC` | 1 | **0** | **0** | 1 | 锁层/合并层（合并在清理前） |
| `writer_finished_while_injector_paused` | yes | **no** | yes | yes | **仅锁层** |
| `unsetenv_calls_for_ghost` | 0 | 0 | 0 | **1** | **仅兜底层** |
| `unsetenv_calls_unregistered`（D-2 回归守卫） | 0 | 0 | 0 | **0** | 兜底限定 `PRE_EXISTS=0` |

**收口要求**：
- 并发根因的验收必须同时看 `lost_update=no` 与 `registry_lines=2`；单看 `unsetenv_calls_for_ghost=1` 视为假绿（终审已点名）。
- 「锁层」与「合并层」各自有独立读数：若只做合并，`writer_finished_while_injector_paused` 仍为 `yes`，不得声称锁层已修；若只做锁，兜底层仍 `0`，不得声称自愈已修。推荐三层同批实施。
- **macOS 真机分工**：`mkdir` 锁在 POSIX 上应可用，但本轮只在 Linux 沙箱实测 → **macOS 侧为 UNVERIFIED**，需真机复跑 `s_store.sh` 第 5 段；`flock(2)` helper 路线同样需真机。Linux 读数只证明逻辑闭合，不代表 macOS 已验。

---

### 2.5 通用：shell 复现脚本不可直接执行

**门禁意见（终审 §3 / §6-5）**：`repro/s_store.sh:11` 与 `repro/s_memory.sh:8` 硬编码 `cp /tmp/spec/repro/fake_secretctl.py`，原样执行会 `not found`（`rc=127`），与 spec §0「可直接执行」矛盾。

**修法（v2 已落地）**
- `SELF=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)`，假后端改为 `cp "$SELF/fake_secretctl.py"`；`sh s_store.sh <repo>` / `sh s_memory.sh <repo>` 从任意 cwd 原样可跑。
- 两个 shell 脚本统一 `set -u`；开头 `need_file` 自检（假后端、`secret_store.sh`、`inject_env.sh`、`memory_inject.py`、`python3`），缺件即 `SELF-CHECK FAILED` 退出 9。
- Python 脚本统一加 `<repo>/server.py|shim.py|http_transport.py` 存在性自检。
- 新增 `repro_v2/run_all.sh`：一次跑全部 9 个用例并把原始输出落到 `*.out`，末尾汇总 `VERDICT`/关键读数。
- 登记文件读取改为「发现式」helper（兼容修前单文件 `.injected_keys` 与 S-3 修后的分区文件），并排除 `.lock`/`.skip.*`/`.fail.*`/`.$$` 临时件，避免 S-3 修好后脚本读数反而全废。

**验收读数（修前，`repro_v2/run_all.log`）**

```
AIOMCP=/tmp/v2repo/aiomcp
SECRETCLI=/tmp/v2repo/secretcli
OUT=.../repro_v2
a1 rc=0 ... s_vault rc=0
a1_f5_e2e.out              VERDICT: BUG PRESENT (具体原因被固定文案覆盖)
a2_f5_race.out             VERDICT: BUG PRESENT (submit 把具体原因抹成 cancelled，终答退化为 CANCELLED)
a3_shim1.out               VERDICT: BUG PRESENT (带 id 请求在 hub 不可达时无终帧)
a4_shim2.out               CHECK retry_delivered=False ... CHECK m1_single_terminal=True ... VERDICT: BUG PRESENT
a5_ticket_scope.out        VERDICT: BUG PRESENT (ticket 可枚举/无审计，横向读取通道仍开放)
a6_http_outbox_leak.out    VERDICT: BUG PRESENT (每请求泄漏 1 个 Outbox 写线程...)
s_store.out                lost_update=yes  (库里有、登记丢了 ⇒ 并发丢登记复现)
s_memory.out               （S-6/S-7 读数见 §3.8/§3.9）
s_vault_disproved.out      VERDICT: fixed
```

自包含验证：在 `/` 与 `/tmp` 两个 cwd 各原样执行 `sh <abs>/s_store.sh <repo>`、`sh <abs>/s_memory.sh <repo>`，均无 `not found`，读数与 `repro_v2/*.out` 一致。

---

## 3. 其余缺陷条目（保留，按终审意见微调）

> 以下条目的缺陷存在性、根因与修法在终审中判 PASS；本 v2 只补终审点名的引用/落点问题，不重做条款。修前读数均与 v1 `repro/*.out` 逐字节一致（`a2`/`a3`/`a6`/`s_vault` 已 `diff` 验证）。

### 3.1 A-2（P2，FAIL）取消窗口内原因被抹成 `cancelled`

- 复现：`python3 repro_v2/a2_f5_race.py <repo>`；读数与 v1 完全一致（`state_after_submit='cancelled'`、`_cancel_outcome=None`、`VERDICT: BUG PRESENT`）。
- 根因：`server.py:780-785` 无条件写 `job.state="cancelled"`；`_cancel_outcome`（2936）把 `cancelled` 当无原因。
- 修法：`Scheduler.submit` 仅在 `job.state == "queued"` 时写 `cancelled`；其余保留取消方写入的具体原因。
- 验收：`state_after_submit` 为具体原因，`_cancel_outcome` 返回对应 `code`；显式 `aio_cancel` 仍写 `cancelled`（1105/1147），`_task_result`（3662 附近）判据不变。

### 3.2 A-3（P1，FAIL）hub 不可达时带 id 请求无终帧

- 复现：`timeout 150 python3 repro_v2/a3_shim1.py <repo>`（约 38s）；读数与 v1 一致：`stdout_frames=0`、`terminal_frame_for_id7=False`、`VERDICT: BUG PRESENT`。
- 根因：`shim.py:161-199` 的 `break` 路径 `s is None`，`194`/`197-198` 两个 `if` 均不成立。
- 修法：在 194 之前补「无连接终答」帧（`-32000`），`write_stdout` 自带 `stdout_lock`；不登记 `failed`。
- 验收：`stdout_frames=1`、`terminal_frame_for_id7=True`；无 id 通知不产帧。文案建议与既有 `-32000` 前缀统一（非阻断）。

### 3.3 A-6（P3，FAIL）HTTP POST-SSE 每请求泄漏 Outbox 写线程

- 复现：`timeout 90 python3 repro_v2/a6_http_outbox_leak.py <repo>`；读数与 v1 一致：`leaked=20`、`after_transport_stop=20`。
- 根因：`http_transport.py:472-480` 的 `use_sse` 分支缺 `events.close()`；`do_GET` 的 `finally`（596-598）已对称。
- 修法：`use_sse` 收尾包 `try/finally`，`finally: events.close()`（放在 `wait_empty` 之后）。
- 验收：`leaked=0`（允许 ≤2 抖动）、`transport.stop()` 后为 0、SSE 帧数不变。
- 终审非阻断提示：`close()` 会清队列且不计 `_dropped`；`wait_empty` 超时后建议补一条 drop 审计，避免「关连接」变成新的静默丢帧。

### 3.4 S-1（PASS）D-1 复核

- 读数（`repro_v2/s_store.out` 第 1 段）：`rc_set_no_inject=0`、`launchctl_calls=0`、`registry_lines=0`、`rc_set_plain=0`、`launchctl_calls_after_plain=1`、`registry_has_PUB_KEY=yes`。
- 结论：`secret_store.sh:109-128` 先扫 `--no-inject` 再 `exit 0`，注入与 `reg_add` 不可达；裸后端只取 `rest.first`，多余参数忽略。**闭合，PASS 成立**。

### 3.5 S-2（PASS）D-2 复核（行号已补 196）

- 读数（第 2 段）：`rc_delete_unregistered=7`、`unsetenv_calls_unregistered=0`、`rc_delete_registered=0`、`unsetenv_calls_registered=1`。
- 结论：闭合。**门禁在 196 与 211 两处**：`196`（rc=7 分支 `if [ "$NOINJ" -eq 0 ] && reg_has "$KEY"`）与 `211`（rc=0 分支 `if reg_has "$KEY"`）。v1 只写 211 不准确，v2 已改。
- 副作用的 S-4 兜底见 §2.4。

### 3.6 S-3（P2，FAIL）登记表未按 service/keychain 分区

- 修前读数（第 3 段，`repro_v2/s_store.out`，基线 `d7fbf9c`）：`registry_has_XSVC_KEY=yes`、`rc_delete_other_service=0`、`unsetenv_calls_cross_service=1`、`registry_has_XSVC_KEY_after=no`、`registry_key_count_after_cross_delete=0`、`default_service_entry_still_present_rc=0`。
- 修后读数（R1 轮独立复跑 `s_store.sh` 打 HEAD `41e8783`）：`unsetenv_calls_cross_service=0`、`registry_has_XSVC_KEY_after=yes`、`registry_key_count_after_cross_delete=1`、`default_service_entry_still_present_rc=0`、`registry_files_after_two_sets=1`。
- 根因：`secret_store.sh:42` 单一全局 `REG`；`38-39` 的 `SVC`/`KC` 从不参与文件名；`inject_env.sh:16` 指向同一文件。

**修法（R1 定稿，已由 `41e8783` 实施，实现不再改动）**

1. **登记表只存一列键名**：一行一个键名，与 S-3 之前的旧格式逐行一致；**不写 service/keychain 列**。依据 `secret_store.sh:46-51` 的分区纪律注释与 `118-150` 的 `reg_add`/`reg_del`。
2. **归属由文件名表达**：`$HOME/.config/aisandbox/.injected_keys.p.<tag>`，`tag = sha256("SVC\tKC")[:12]`（12 位十六进制）。实现见 `secret_store.sh:61-72`（`reg_tag`，`shasum`→`sha256sum`→`openssl` 三路回退）与 `185-186`（`REG_TAG`/`REG` 赋值）；注入器同规则，见 `inject_env.sh:19-35`（`STATE`）。
3. **反查命令（service/keychain → 分区文件）**：

```sh
# 输入：SVC = 全局选项 --service 的值（默认 aisandbox-secrets.v2）
#       KC  = 全局选项 --keychain 的值（默认空串）
# 输出：12 位十六进制 tag；对应分区文件 = $HOME/.config/aisandbox/.injected_keys.p.<tag>
printf '%s\t%s' "$SVC" "$KC" | shasum -a 256 | cut -c1-12
```

实测示例（R1 轮，Linux 沙箱，`shasum` 与 `sha256sum` 同值）：

| SVC | KC | 输出 tag | 分区文件 |
|---|---|---|---|
| `aisandbox-secrets.v2` | （空） | `d4c084084eff` | `.injected_keys.p.d4c084084eff` |
| `aisandbox-memory` | （空） | `e939a378e8c1` | `.injected_keys.p.e939a378e8c1` |

**方向限制**：哈希单向，只能「服务 → 分区」，不能由分区文件名反推服务；排障时按候选 `SVC`/`KC` 重算比对。Linux 若 `shasum` 缺失，实现会自动回退 `sha256sum`/`openssl`，结果一致。

4. **旧格式只读兼容**：旧全局单文件 `.injected_keys` 只由默认服务（`SVC=DEFSVC` 且 `KC` 为空）只读并入，见 `secret_store.sh:55/103-106/187-189`、`inject_env.sh:34-35/172-173`。
5. **等价性声明（R1 必须写明）**：「单列键名 + 分区文件名 + 反查命令」是本缺陷的**等价实现**，与「两列」相比不丢任何排障信息（`SVC`/`KC` 与文件名一一对应），且**不要求修改实现**，验收 harness 口径亦不变。

**为什么不能保留 `SVC KEY` 两列（最小证据）**

- **E1 验收 harness 整行匹配，两列必然打红**：`repro_v2/s_store.sh:73-78` 的 `reghas` 是 `grep -qxF "$1" "$f"`（整行精确），实现侧同名 helper 见 `tests/test_registry_partition.sh:177-183`。R1 轮实测：

```text
printf 'SVCKEY\n'        > oneline.txt ; grep -qxF SVCKEY oneline.txt → rc=0
printf 'svc\tSVCKEY\n'   > twocol.txt  ; grep -qxF SVCKEY twocol.txt  → rc=1
```

即两列会让 §3.6 自己点名的验收项 `registry_has_XSVC_KEY_after=yes` 在物理上不可能成立（`final_review.md` §3.1 已给出同一读数）。
- **E2 注入器把第二列当变量名**：`inject_env.sh:176-209` 逐行读取旧登记，`old` 是整行；`"$STORE" exists "$old"`（195）拿到 `aisandbox-secrets.v2\tKEEPKEY` 返回 1，随后 `"$LC" unsetenv "$old"`（207）以含 TAB 的垃圾名清环境，并把该登记从新清单丢弃。R1 轮 A/B 探针（仅登记行格式不同，库中 `KEEPKEY` 均存在）：

```text
A 单列：A_rc=0  state_after=[KEEPKEY|]   unsetenv=0
B 两列：B_rc=0  state_after=[]           unsetenv=1  参数=aisandbox-secrets.v2<TAB>KEEPKEY
        stderr：已清除失效环境变量：aisandbox-secrets.v2<TAB>KEEPKEY
```

两列会让「库里确实存在」的键被当作失效键清出，且注入器 `rc=0` 静默成功。
- **E3 delete 门禁同样按整行**：`reg_has`（`secret_store.sh:99-108`）用 `grep -qxF`、`reg_del`（`145`）用 `awk '$0 != k'`；两列会让 delete 的登记门禁失配，只能依赖兜底路径清理。

**判定**：两列与验收 harness、注入器合并层、delete 门禁三处互斥，且其承载的信息与文件名**完全冗余**；故 R1 定稿为「单列 + 反查」。这属于**规格文字向已实现方案对齐**，不是降低验收标准（行为断言一条未减）。

**验收（R1 口径，全部为行为读数，不依赖登记行格式）**

| 读数 | 修前 | 期望（R1） |
|---|---|---|
| `unsetenv_calls_cross_service` | 1 | **0** |
| `registry_has_XSVC_KEY_after` | no | **yes** |
| `registry_key_count_after_cross_delete` | 0 | **1** |
| 默认库行为不变：`rc_delete_registered` / `unsetenv_calls_registered` / `default_service_entry_still_present_rc` | 0 / 1 / 0 | **0 / 1 / 0**（不变） |
| `registry_files_after_two_sets` | 1 | **1**（同一 HOME 连续两次 set 不得新增第二个分区文件） |

- 复跑入口：`sh repro_v2/s_store.sh <repo>` 第 3 段；配套 `tests/test_registry_partition.sh`（R1 轮 33/33）、`tools/env-inject/selftest.sh`（R1 轮 47/47）。
- 旧格式兼容断言：默认服务下旧 `.injected_keys` 仍只读生效（`selftest.sh` 用例 8「跳过键仍在清单」PASS）。
- 环境注意：分区哈希用 `shasum -a 256`（macOS 自带）；实现已内置 `shasum`→`sha256sum`→`openssl` 回退（`secret_store.sh:61-72`、`inject_env.sh:22-31`），Linux 复跑无需额外声明，但验收报告仍应写明实际命中的工具。

**R1 → R2 衔接（一行口径，必须带上）**

验收 harness 读取登记时必须按「**旧清单 `.injected_keys` ∪ 分区 `.injected_keys.p.*`**」求并，且对旧清单里的失效行给出迁移/清理断言（产品侧一次性迁移，或显式登记「旧清单只读、永不清理」并删除该断言）；**R2 由凭据授权工程师另行修 `selftest.sh`，不在本 R1 规格改动范围**。现状证据：`selftest.sh:49-56` 的 `sfile()` 只扫分区、`:193` 把 `K6` 预置进旧清单、`:197` 的 `hasnt K6 "$(sfile)"` 因此恒真——R1 轮探针复刻该场景得 `partition_lines=[K4,]`、`legacy_lines=[K4,K6,]`、断言 `PASS`、`legacy_still_has_K6=yes`。R2 未闭环前，S-3 行为读数仍成立，但「移出清单」一项的测试覆盖为空转，验收报告须注明。

**附带风险（不计入 R1，建议随 R2 处置）**：`reg_other_owner`（`secret_store.sh:110-117`）只扫 `.injected_keys.p.*`，不含旧清单；仅旧清单登记的键被别家服务 `delete` 时仍走兜底 `unsetenv`，跨服务保护对升级遗留登记不生效（`final_review.md` §3.2 附带发现）。

### 3.7 S-6（P3，FAIL）ERRTAG id 归一化碰撞

- 读数（`repro_v2/s_memory.out` 第 1 段）：`TOTAL=2`、两条归一行、`ADDED=2`、注入键 `A_B,C_3,`。
- 根因：`memory_inject.py:25-31` 把 `.`/`-` 都映射为 `_`；`63-66` `d[k]=v` 后者覆盖前者，无碰撞检测。
- **落点澄清（终审）**：`out` 里存的是已归一化的 `(k, v)`，`raw` 在 `63-66` 已不可得；实施必须先改 **45-66** 把 `raw` 带出（如 `out.append((k, raw, v))`），再在写 dict 前判重，按「前缀 + `_` + sha256(raw)[:8]」重新分配键。仅按 `61-66` 定位会找不到 `raw`。
- 验收：`TOTAL=3`、`ADDED=3`、注入键 `A_B,A_B_<hash8>,C_3`；不碰撞用例读数不变；输出 `可清理：A_B` 但不自动删。

### 3.8 S-7（P2，FAIL）`purge` 删除范围越界

- 读数（第 2 段）：`before_purge=A_B,C_3,MANUAL_NOTE,`、`PURGED=3`、`after_purge=`（手工条目一并被删）。
- 根因：`memory_inject.py:158` 的 `have` 来自整服务 `existing()`；`delete_key` 带 `--no-backup`（113）不可恢复。
- 修法：`targets = sorted(set(have) & set(e))`；`have - set(e)` 只打印「非托管键 n 个」到 stderr；显式 `--all` 才清空并声明不可恢复。
- 验收：第 2 段 `PURGED=2`、`after_purge=MANUAL_NOTE,`、stderr 报「非托管键 1 个」；**第 3 段（新增 `--all`）** `before_purge_all=A_B,C_3,MANUAL_NOTE,`、`PURGED=3`、`after_purge_all=`、`all_flag_acknowledged=yes`（修前为 `no`，因为 `--all` 尚未实现）。
- **读数耦合（终审）**：`PURGED` 依赖 `entries()` 的键数。S-6 未修时 `entries()` 只有 2 个键（`A_B` 碰撞），S-7 的「非 --all」期望是 `PURGED=2`；若 S-6 先修好，`entries()` 变 3 键，S-7 的 `PURGED` 期望需重新推导（会变 3）。实施顺序不同会红，spec 在此显式登记。

---

## 4. 已排除项（本轮查过、不作为缺陷）

| 项 | 检查方式 | 结论 |
|---|---|---|
| `sync_vault.sh` 镜像被删后不恢复（最初假设） | `repro_v2/s_vault.sh`（仅替换 macOS 绝对路径，diff 逐行可见） | **不成立**：`sync_vault.sh:73` 早退条件含 `[ -f "$DST" ]`，第 3 轮 `dst_exists_after=yes`，`VERDICT: fixed`。**无缺陷**。 |
| HTTP/SSE 面 F1/F3 准入与 list_changed | 读 `http_transport.py:373-620`、`server.py:4117-4126` | 连接级槽位 + 会话级 `call_slots` 齐备。**PASS** |
| Bearer 令牌比较 | `http_transport.py:249-259` | `hmac.compare_digest`，非 `==`。**PASS** |
| `ping` 不支持的上游被反复重启 | `server.py:5569-5584` | 已按 `-32601` 永久停探。**PASS** |
| 上游超时被误判为进程死亡而重启 | `server.py:1911-1962` | 硬超时保留进程 + `timeout_pending` + 迟到补取。**PASS** |
| `project` 工具子进程 env 泄漏中枢 token | `server.py:2534-2549` | 剔除 `AIO_MCP_TOKEN`/`AIO_MCP_HTTP_TOKEN_REF`/`*_SECRET`。**PASS**（`*_API_KEY` 随 env 传子进程属既有设计） |
| HTTP 面可调 `admin/kill_switch` 等写方法 | `server.py:4153-4172`、`4727` | 仅 Bearer 持有者可写；默认 bind `127.0.0.1`（5633）。**已知设计** |

---

## 5. 边界表与 UNVERIFIED

| 项 | 处理 |
|---|---|
| `gui/`、`build_gui.sh`、SwiftUI/动画、`SecretManager.swift` | 不在审查面，未改。仅 A-5 做只读签名计数：`fetchTaskResult(_ ticket: Int)`（gui:4176）、`let ticket: Int?`（gui:199），用于证明随机 int 零改动。 |
| secretcli 相对 main 的历史 Swift 差异（`fd2b32c`，+70/−25） | 遗留项，不在本轮改动面；不列缺陷、不要求回滚。 |
| secretcli 远端 `03b7c42` 的 3 个提交 | 见 §0.3 B1：含 Swift/README/build 脚本，不含本 spec 审查面文件；本轮不切换。 |
| AIOMCP 远端 main `7241f34` | 见 §0.3 B2：已前移 24 个提交且命中 `server.py`/`shim.py`；本轮不按 main 实施。 |
| `auth.py`、`accept.py`、`deploy_support.py`、`process_tools.json` | 未纳入本轮审查面；如需覆盖请单开。 |
| macOS `sh`（bash 3.2）here-doc 临时件形态（`inject_env.sh:87-89`） | **UNVERIFIED**：Linux 沙箱是 dash（pipe 实现），无法观测 macOS 的 temp-file 实现；不得判 PASS/FAIL。真机观测：`dtruss`/`fs_usage` 看 `/tmp/sh-thd.*` 创建与删除时机。 |
| S-4 的 `mkdir` 锁 / `flock(2)` helper 在 macOS 的可用性 | **UNVERIFIED**：逻辑在 Linux 实测闭合，macOS 需真机复跑第 5 段。 |
| 凭据/隐私 | 全篇只报键名、长度、退出码、计数；A-5 结果只比长度（`chars=83`）与是否命中，不打印正文；脚本用 `TOKEN-…`/`v1` 等假值。PII/密钥只报计数与掩码。 |

---

## 6. 三态汇总、实施顺序与复跑入口

### 6.1 三态

- **FAIL（10）**：A-1、A-2、A-3、A-4、A-5、A-6、S-3、S-4、S-6、S-7。
- **PASS（2）**：S-1、S-2（D-1/D-2 复核确认闭环）。
- **UNVERIFIED（1）**：macOS here-doc 临时件形态；另有 S-4 的 macOS 锁实现为子项 UNVERIFIED（同一行计，不重复计数）。**UNVERIFIED 不是通过**。

### 6.2 实施顺序建议

`A-1 + A-3`（P1，用户可感知的错因/丢帧）→ `A-2 + A-4`（协议一致性；A-4 必须带 M1 用例）→ `S-3 + S-4`（同批，三层分开验收）→ `A-5`（随机 ticket + 审计，零 GUI 改动）→ `S-7 + S-6`（注意 `PURGED` 耦合）→ `A-6`。

### 6.3 复跑入口（按条指定，不用「同一脚本翻绿」作统一口径）

| 条目 | 修前基线 | 修后验收入口 | 期望翻转 |
|---|---|---|---|
| A-1 | v1 旧脚本（`loop-20261219-spec/repro/a1_f5_e2e.out`） | `repro_v2/a1_f5_e2e.py` | `stop_accepts_reason=True`、三项 `state_match/code_match=True`、`all_match=True` |
| A-4 | `repro_v2/a4_shim2.out`（本脚本修前） | 同一 v2 脚本 | `retry_delivered=True`、`m1_single_terminal=True` |
| A-5 | `repro_v2/a5_ticket_scope.out` | 同一 v2 脚本 | `enum_hits=0`、`span≥2^40`、`miss_audit_20=True` |
| S-4 | `repro_v2/s_store.out` 第 5 段 | 同一 v2 脚本 | `lost_update=no`、`registry_lines=2`、`writer_finished_while_injector_paused=no`、`unsetenv_calls_for_ghost=1` |
| 其余 | v1 `repro/*.out` | v1 脚本（`a2/a3/a6/s_memory/s_vault`） | 按 §3 各条读数 |

> 注意：A-1 的修前/修后**调用序不同**（v1 旧脚本「stop 后补 cancel_pool」在修后也不会翻转），因此 A-1 的修后回归必须用 `repro_v2/a1_f5_e2e.py`；其余条目可用 v2 脚本对修前/修后分别产出读数。S-4 的三种单层模拟仅用于证明「分层归因」，产品实施应三层同批。

---

## 7. 复现资产（`repro_v2/`）

### 7.1 脚本

| 文件 | 覆盖 | 说明 |
|---|---|---|
| `a1_f5_e2e.py` | A-1 | 新调用序 + `state/code == reason` 断言 |
| `a2_f5_race.py` | A-2 | 与 v1 一致（加自检） |
| `a3_shim1.py` | A-3 | 与 v1 一致（加自检） |
| `a4_shim2.py` | A-4 | 重试用例 + M1 同连接迟到用例 |
| `a5_ticket_scope.py` | A-5 | 随机化/枚举/裸 POST/SSE/审计/GUI 签名 |
| `a6_http_outbox_leak.py` | A-6 | 与 v1 一致（加自检） |
| `s_store.sh` | S-1/S-2/S-3/S-4 | 自包含 + `set -u` + 自检 + 确定性并发 + 分层读数 |
| `s_memory.sh` | S-6/S-7 | 自包含 + `set -u` + 自检 + `--all` 用例 |
| `s_vault.sh` | 排除项 | 与 v1 一致（加 `set -u`/自检） |
| `fake_secretctl.py` | 测试替身 | 增加 `FAKE_PAUSE_CMD/FAKE_PAUSED/FAKE_GO` 时序钩子 |
| `run_all.sh` | 全部 | 一键复跑并把原始输出落到 `*.out` |

### 7.2 原始输出（修前，Linux 沙箱）

`a1_f5_e2e.out`、`a2_f5_race.out`、`a3_shim1.out`、`a4_shim2.out`、`a5_ticket_scope.out`、`a6_http_outbox_leak.out`、`s_store.out`、`s_memory.out`、`s_vault_disproved.out`、`run_all.log`。
- `a2/a3/a6/s_vault` 与 v1 输出 **逐字节一致**（`s_vault` 仅时间戳不同）。
- `a1/a4/a5/s_store` 因脚本按终审重写，读数项扩展，但原读数项（`UPSTREAM_DOWN`、两帧同 id 错误、`len=83` 可互读、S-1/S-2/S-3 段、S-4c 漏清）与 v1 一致。

### 7.3 修后模拟输出（只证明验收可达，不是产品代码）

`sim_fixed/` 下的输出由 `/tmp` 临时副本产出，补丁只打在临时副本，**未触碰任何被审仓库**：

| 文件 | 模拟内容 | 关键读数 |
|---|---|---|
| `a1_fixed.out` | `stop(reason)` 透传 | `all_match=True`、`VERDICT: fixed` |
| `a4_fixed.out` | `failed=(time,sock)` + 投递时清旧记录 + 按连接判 drop | `retry_delivered=True`、`m1_single_terminal=True`、`fixed` |
| `a4_badfix_m1_regression.out` | 故意采用 v1 修法 2 的错误判据 | `m1_single_terminal=False`、`VERDICT: BUG PRESENT (M1 回归…)` |
| `a5_fixed.out` | `secrets.randbelow(2^53)` + `ticket_miss` 审计 | `enum_hits=0`、`span≥2^40`（随机值）、`miss_records=20`、`fixed` |
| `s_store_lock.out` | 仅 mkdir 锁 | `lost_update=no`、`registry_lines=2`、`writer_blocked=no` |
| `s_store_merge.out` | 仅读-合并-写 | `lost_update=no`、`registry_lines=2`、`writer_blocked=yes` |
| `s_store_fallback.out` | 仅 delete 兜底（`PRE_EXISTS` 限定） | `unsetenv_calls_for_ghost=1`、`unsetenv_calls_unregistered=0`、`lost_update=yes` |

---

## 8. 声明

- 只读：两仓以 bundle 独立克隆到 `/tmp`，`status --porcelain` 0 行；未修改任何被审仓库文件，未提交、未 push、未改 main/历史、未动 `gui/` 与 Swift/动画。
- 全部修前读数由 `repro_v2/` 独立复跑产出，并与 v1 记录逐项比对；差异仅限本轮按终审意见重写的脚本项。
- 3 处「修法—验收可达性」有实测支撑：A-1/A-4/A-5 的修后模拟输出见 §7.3；S-4 的锁/合并/兜底各有独立读数，未用兜底读数冒充并发根因已修。
- UNVERIFIED 未写成通过：macOS here-doc 形态、S-4 的 macOS 锁可用性均明确标注需真机。
- 基线漂移已记录：secretcli `03b7c42`（+3，未触碰审查面）、AIOMCP main `7241f34`（`cc112be` 之后 +24，命中 `server.py`/`shim.py`）；本轮不切换，下轮须复核行号。
