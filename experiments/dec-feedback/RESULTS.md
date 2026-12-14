# B4 反馈闭环最小版：消融结果与主张边界

对应 SPEC2 §4 B4（12/17—12/22）与计划 D5。证据目录说明见 [`INDEX.md`](INDEX.md)，
四次快照运行的原始判定见 [`../dec-feedback-snapshot/EVIDENCE.md`](../dec-feedback-snapshot/EVIDENCE.md)。

> **一句话结论**：定长反馈闭环在 30 个 rep 里触发 14 次、把 4 次失败翻成成功，
> 消除了 k=0 臂里全部 2 个"停在第 0 步"的尾部失败，代价是每 rep 平均多 2.33 次 LLM 请求。
> 但**没有任何一条链走通**，所以这不构成"反馈闭环能提升漏洞触发率"的证据；
> 它证明的是机制接通了、方向是对的、以及它当前能改变的是**深度**而不是**结局**。

---

## 1 批次溯源与质量

| 项 | 值 | 来源 |
|---|---|---|
| jar sha256（全批 30 rep 唯一值） | `fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99` | `MANIFEST`、`tree/*/*/rep*/jar-sha256.txt` |
| 基线 jar sha256（`f18be25f` + dump 补丁） | `377c42961c439f34a9e7933520970688ffc7becf6f25a694dad34fdeee711a78` | `../dec-feedback-snapshot/EVIDENCE.md` |
| git head（批次启动时） | `f25ed96e6328cc2642653f7da58f740381c3d027` | `MANIFEST` |
| 状态分布 | `ok` 30 / `timeout` 0 / `oom` 0 / `failed` 0 | `status.tsv` |
| 逐 rep `exit-status` | 30 个全为 `0` | `tree/*/*/rep*/exit-status` |
| 墙钟合计 | 6464 s = **1.80 h**（计划估 3.2 h） | `status.tsv` 第 4 列 |
| 单 rep 墙钟 min / median / max | 55 / 190 / 501 s | 同上 |
| LLM 花费 | ¥8.47 → ¥8.42，30 rep 约 **¥0.07** | `cost-ledger.csv` |
| 烧钱闸门 | ¥3.5，未触及 | 同上 |
| 短预算告警 `WARNING: --fuzz-time` | **0** 次 | `zgrep` 于 30 份 `run.log.gz` |
| OOM | **0** 次（`OutOfMemoryError` / `GC overhead limit` / `Java heap space` / `Exception in thread` 均 0 命中） | 同上 |
| 磁盘 | `experiments/dec-feedback` 127 MB（含 64 MB `frozen.jar`，已 gitignore）；快照 4.0 MB | `du -sh` |
| 严格重聚合 | 6/6 mode-dir 全部 `reps 5/5 ok`，**未**使用 `--allow-partial-reps` | `aggregate_projection_results.py` |

**关于 jar 与源码的时序（重要）**：本批 30 个 rep 全部由 sha256 `fd3dfa0f…` 的 jar 跑出，
该 jar 构建于最终评审**之前**。评审后的修复轮改动了 4 处 Java 源码
（`ExperienceStore` 的截断语义、`FeedbackRetryLoop` 的 finally 收尾、`ConfigProperty` 两个 setter 的
null/越界 clamp、`FailureCategory.TIMEOUT` 的 javadoc），因此**现在重新 `mvn package` 会得到
不同的 sha256**。这不影响本批数据的有效性——四处修复对本批**行为上是惰性的**，逐条核验如下：

| 修复 | 本批是否可能触发 | 一手证据 |
|---|---|---|
| `ExperienceStore` 共享库不截断 | 否 | 30 个 rep 的 `application.properties` 里 `--feedback-store-path` 出现 **0** 次，全部走 OUTPUT_DIR 下的运行本地默认路径，`isRunLocal` 为真，截断行为与修复前一致 |
| `FeedbackRetryLoop` 的 finally | 否 | 30 份 `run.log.gz` 里 `StepFuzzError` **0** 命中、`Exception in thread` **0** 命中，即没有任何一次 `attempt.run()` 抛异常 |
| `ConfigProperty` 的 null/越界 clamp | 否 | properties 里只有 `config.feedback-max-retries` 一个 feedback 键（值 0 或 3），`--feedback-k` / `--feedback-constraints-max` 均未传，走的是字段默认值而非 setter |
| `FailureCategory.TIMEOUT` javadoc | 否 | 纯注释 |

要复现本批数字，必须用 `MANIFEST` 记录的 sha256 与 git head 检出后重建，而不是用当前工作树直接
`mvn package`。

**关于 OOM 检查的口径**：计划里给的正则是 `OutOfMemoryError|java.lang.Error`，它在本仓库
**恒命中 30/30**——Soot 会把 Guava 与注解库的方法签名打进日志，例如
`NoSuchClassError: void <init>(java.lang.String,java.lang.Error)`，那里的 `java.lang.Error`
是**参数类型名**而不是抛出的错误。一道永远失败的检查只会被忽略，等于没有检查，
故本报告采用 `batch_runner.sh` 的 `has_oom()`（只用 `OutOfMemoryError`）作为权威口径，
它把 30 个 rep 全判为 `ok` 而非 `oom`，与上表的手工核验自洽。

**关于 55—70 s 的快速 rep**：`--fuzz-time 60000` 是**每步预算上限**，不是固定时长；
步骤提前成功就提前结束。OmegaTester `fb-k0` 的 rep4/rep5 实测 `fuzz_time_ms` 只有 9—10 s
（`analysis` 43—45 s），而烧满预算仍失败的 rep2 是 `fuzz=75 s` / `success_step=0`。
这些 rep 的 `exit-status=0`、`llm-calls=1`、`instrumented_steps=2`，是合法的成功而非空转。

**groundtruth 共享可变状态**：三次运行都会把对应 CVE 的 `Magneto/groundtruth/<CVE>/pom.xml`
里的上游版本改写成受影响版本（如 `CVE-2018-1002201` 的 zt-zip `1.9` → `1.10`）。
批次结束后已 `git checkout --` 还原并复核版本号回到 `1.9`。批跑**不在 rep 之间**还原它，
但生成器的循环顺序是 `案例 × 臂 × 轮`，同一案例的两臂相邻，且改写是幂等的（终值恒定），
故不构成两臂之间的混淆。并行化之前必须先解决这一项（见 §7）。

---

## 2 机制描述

闭环是**定长**的，不是 ReAct 式的自主编排——SPEC2 §1 把编排顺延到 1 月，理由是决策的
不确定性会让消融无法归因。一次触发严格走四步，步数上限由 `config.feedback-max-retries` 定死：

| 环节 | 实现 | 关键约束 |
|---|---|---|
| ① 诊断失败类别 | `feedback.FailureDiagnoser` | 5 类枚举，每类对应 `StepFuzzRunner` 里一个**可观测信号**；`score = 0.7×类别基分 + 0.3×distance`，纯函数 |
| ② 精炼约束 | `feedback.ConstraintRefiner` | **只增不剪**：旧约束原样在前、新增在后，`LinkedHashSet` 去重，单次上限 5 条。产出的是**指导**不是可照抄的取值（D3/D4 发现注入可复制的运行时取值会让模型逐字抄进种子，抹掉变异入口） |
| ③ 检索经验 | `feedback.ExperienceStore` | JSONL 落盘，按「类别 + 分数区间」取 Top-k（默认 3）；空库返回空列表且不抛异常 |
| ④ 重试 | `feedback.FeedbackRetryLoop` | 定长 `for r = 1..k`，每轮结束写一条经验记录与（最后一次）一行触发日志 |

**成功判据只有一处。** `StepFuzzRunner.validateInvokeResult`（L815）是全仓唯一的成功定义，
B4 的重试路径**不另立标准**：`FeedbackRetryLoop` 只判 `fuzzing()` 返回的是不是 `null`，
而 `null` 与否完全由那一行决定。`com.magneto.feedback` 包的代码行里 grep 不到
`ValidateResult` / `validateInvokeResult` / `isSuccess`（`scripts/tests/test_feedback_analysis.sh`
组 6 常驻此断言）。`AttemptOutcome` 甚至**刻意不提供** `isSuccess()` 方法——它看起来太像
第二套判据了。

**准入门**：`feedback.FeedbackGate.isEligible(feedbackEnabled, projectionActive, breakpointStep)`，
三者同时为真才进闭环。`projectionActive` 这一项是必需的：`off` 模式下 `projection == null`，
连"断点步骤"都不存在，拿 `off` 臂做对照恒真、毫无意义，而且会污染 B2/B3 已产出的 off 基线。

**k=0 的短路（进程内证据）**：`FeedbackRetryLoopTest.maxRetriesZeroShortCircuitsBeforeAnyDiagnosis`
与 `StepFuzzRunner` 侧的 `feedbackIsInactiveWhenMaxRetriesIsZero` 证明 k=0 时闭环连诊断都不启动、
`attempt.run` 调用次数为 0、触发日志一行不写。`feedbackLoop()` 是惰性构造，故 k=0 时
`ExperienceStore` 与 `FeedbackTriggerLog` **一次都不被创建**。

⚠️ **准确的说法是「k=0 臂不产生 `experience-store.jsonl` 与 `feedback-trigger-count.txt`」，
而不是「`output/` 里不会多出任何文件」**：`Magneto.java:288-300` 在
`-Dmagneto.llm.calls.metric=true` 下**无条件**写出三个计数文件，而 runner 恒开这个开关，
所以 `feedback-llm-calls.txt` 与 `feedback-cache-hits.txt` 在 k=0 臂也存在
（`f18be25f` 一个都不写）。这两个文件的值恒为 `0` / `0\n0`，是"闭环没启动"的**证据**
而不是它的副作用；`feedback_analysis.py` 甚至把它们的存在当作硬前提（缺了就报错，
因为"缺失"与"值为 0"必须可区分）。本次批次 15 个 `fb-k0` rep 全部无触发文件、
`feedback-llm-calls.txt` 全为 0，与上述一致。

---

## 3 验收第 5 条：k=0 时 prompt 集合与 `f18be25f` 等价

判据由 `scripts/compare_prompt_sets.sh` 执行，常驻测试 `scripts/tests/test_prompt_snapshot.sh`（33 断言）。

**主证据（进程内 + 代码审查，不受 RNG 影响）**

- `git diff f18be25f..HEAD -- StepFuzzRunner.java` = **111 增 / 2 删**，删掉的正是被
  `breakpointStep` 局部量取代的那两行重复表达式。
- 逐条核对后，**只有两处新增是无条件执行的**：① `boolean breakpointStep = …`，纯布尔读取
  `projection` / `promotedSteps` / `i`，无副作用，且取代的是一个语义完全相同的内联表达式；
  ② `record.applyFeedback(null)`，位于既有的 `if (projectionActive)` 埋点块内，`null` 时写三个初值。
  其余全部在 `feedbackActive` 或 `FeedbackGate.isEligible(...)` 门控之内。
- `constraints`、`budget`、`solver` 的调用序列在 k=0 下无任何改动。
- 验收第 5 条的字面范围是**断点步骤的 prompt 集合**，不含埋点：SPEC2 §4 B4 任务 3 明写
  「`StepRecord` 扩 3 个 `feedback_*` 字段」，若把 JSONL 也算进"逐字节等价"，第 5 条与任务 3 直接互斥。

**佐证（运行级 diff）**

四次真实运行，同一案例 `elasticsearch-maven-plugin__CVE-2018-1002201`、`--mode full`、
`--reps 1 --fuzz-time 60000 --chains 1 --dump-prompts`：

| 臂 | jar | prompt 文件名（= `sha256(prompt)` 前 16 位） |
|---|---|---|
| A 基线 | `377c4296…` | `6b3115c3f2cf17e2.txt` |
| B k=0 | `fd3dfa0f…` | `6b3115c3f2cf17e2.txt` |
| B′ k=0 重跑 | `fd3dfa0f…` | `6b3115c3f2cf17e2.txt` |
| C k=3 | `fd3dfa0f…` | `6b3115c3f2cf17e2.txt` + `1a1a5011e530016a.feedback.txt` |

`compare_prompt_sets.sh A B B′` → `only_in_a=0`、`only_in_b=0`、`noise_only_in_b=0`、
`noise_only_in_bprime=0`、**`verdict EQUIVALENT`**。A 与 C 的同名文件 `diff -q` **字节相同**。

**判读规则的预先登记与本次的实际走向**：RNG 未播种（§1 非目标），`PromptGenerator` 用
`fuzzContext` 的运行时取值渲染约束，而那些取值取决于 fuzzing 的随机过程，所以同一个 jar
连跑两次 prompt 集合也可能不同。因此规则是：先看同 jar 的 `diff(B, B′)`——若它已非空，
则运行间噪声足以解释 `diff(A, B)`，第 5 条不能由这条 diff 判定，改由进程内证据判定，
并把 B/B′ 的差异条数如实报出。**本次 `diff(B, B′)` 为空**，故运行级 diff 直接成立，
不需要退回主证据（主证据同样具备）。

**样本量的限度**：prompt 集合大小 = **1**。这是**范围正确**而非缺陷——该案例 step1 是
`PASSTHROUGH`（跳过 fuzzing、不问 LLM），唯一问 LLM 的就是那个失败的断点步骤 step2，
正是第 5 条要比的对象。但 n=1 的统计力度确实弱，故第 5 条的结论以进程内证据为主。

⚠️ **不得测 `off` 臂**：`off` 根本不进投影/反馈路径，测它恒真、毫无意义。本报告没有对
`off` 臂做任何 prompt diff；`off` 臂不进入反馈路径由 `FeedbackGate` 的 `projectionActive`
保证，并由 Task 10 的 M4 变异（去掉该项 → 2 个测试变红）钉住。

---

## 4 触发与翻转（验收第 9 条的三项报告要求）

以下整节由 `scripts/feedback_analysis.py` 生成，**数字未经手抄**（PREREG §10 纪律）：
`feedback.json` 是机器可读版，`feedback.md` 是下面这段的来源。

<!-- BEGIN generated: experiments/dec-feedback/feedback.md -->
<!-- 由 scripts/feedback_analysis.py 生成后原样拼入，勿手改本段。
     重新生成：python3 scripts/feedback_analysis.py --evidence experiments/dec-feedback \
       --arms fb-k0,fb-k3 --reps 5 --expect-cases 3 \
       --out experiments/dec-feedback/feedback.json --md experiments/dec-feedback/feedback.md
     然后把 feedback.md 全文替换到本标记对之间。 -->

## B4 反馈闭环消融（k=0 vs k=3）

证据根 `experiments/dec-feedback`｜矩阵 `experiments/dec-feedback.json`｜案例 3 个｜每格 5 轮｜臂 fb-k0 / fb-k3

### 判定

**判定：** 翻转 4/14 次（详见逐案例表）

**不劣化判定：** 不劣化（fb-k0 → fb-k3，判据 `success_step == chain_len − 1`，与 budget_analysis / cmh_analysis 同源）

⚠️ **走通判据在本批数据上失去判别力**：所有可比案例的两臂走通比例都是 0.00——没有任何一条链达到 `success_step == chain_len − 1`。因此上面的判定完全由次判据（`success_step` 深度均值）支撑，读者不应把它理解成走通率上的结论。深度逐案例对照见下表。

### ① 触发次数与 ② 翻转次数（验收第 9 条）

- 触发总数：**14**（= 各 rep `feedback-trigger-count.txt` 行数之和）
- 翻转总数：**4**（= 第 5 列为 `true` 的行数之和，即从失败翻成成功）

### 按 FailureCategory 的触发分布

5 类**全部**列出。计数为 0 的类别是「本次没观测到」，不是「没统计」——
只给触发总数会把这个差距藏起来。其中 TIMEOUT 结构上就近乎不可达：
`validateInvokeResult` 把「已到达 + 输入合法 + 超时」判成**成功**，闭环不会启动；
且 `FuzzRunner.TIME_OUT` 为 90000 ms，大于 60 s 的步预算。

| 类别 | 触发数 | 其中翻转 |
|---|---|---|
| COMPILE_ERROR | 0 | 0 |
| RUNTIME_EXCEPTION | 0 | 0 |
| TARGET_UNREACHED | 13 | 3 |
| TIMEOUT | 0 | 0 |
| REACHED_NOT_TRIGGERED | 1 | 1 |

### ③ 剔除反馈调用后的两臂 LLM 对比（验收第 9 条）

| 臂 | reps | llm-calls 均值 | SD | feedback-llm-calls 均值 | 缓存命中均值 |
|---|---|---|---|---|---|
| fb-k0 | 15 | 1.27 | 0.46 | 0.00 | 0.00 |
| fb-k3 | 15 | 1.40 | 0.51 | 2.33 | 0.07 |

两臂对比用的是 `llm-calls.txt`（**已剔除**反馈调用），不是两个计数器之和：k=3 臂的反馈调用是机制本身的成本，把它算进基线侧会让「反馈有没有让常规请求变多」这个问题被算式自己回答掉。

### 逐案例逐臂明细

| 案例 | 臂 | k | 触发 | 翻转 | llm-calls 均值 | 反馈 llm 均值 | 走通 | 走通比例 | success_step 均值 |
|---|---|---|---|---|---|---|---|---|---|
| OmegaTester__CVE-2020-13973 | fb-k0 | 0 | 0 | 0 | 1.00 | 0.00 | 0 | 0.00 | 1.60 |
| OmegaTester__CVE-2020-13973 | fb-k3 | 3 | 2 | 2 | 1.00 | 0.60 | 0 | 0.00 | 2.00 |
| RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 | fb-k0 | 0 | 0 | 0 | 1.80 | 0.00 | 0 | 0.00 | 0.80 |
| RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 | fb-k3 | 3 | 6 | 1 | 2.00 | 3.20 | 0 | 0.00 | 1.00 |
| elasticsearch-maven-plugin__CVE-2018-1002201 | fb-k0 | 0 | 0 | 0 | 1.00 | 0.00 | 0 | 0.00 | 1.00 |
| elasticsearch-maven-plugin__CVE-2018-1002201 | fb-k3 | 3 | 6 | 1 | 1.20 | 3.20 | 0 | 0.00 | 1.20 |

### 免责注记

- 本报告不做显著性检验，也不给出 p 值或区间估计。理由：30 个 rep 分到 3 个案例、RNG 未播种（SPEC2 §1 把播种列为非目标），同一案例的两臂不是真正的配对样本，n=5 的逐案例比较也不具备区分「效应不存在」与「测量是噪声」的功效。B3 的 D4 已用 df=2 的 795,878 ms 区间宽度演示过这类检验的算术后果。因此这里只报三态的不劣化判定（不劣化 / 劣化 / 无法判定）与逐案例的原始分布。
- 缓存命中的请求不计入任何一个计数器：GPTSolver 命中 QUERY_RECORD_MAP 时直接返回，不发真实 API 请求，故 llm-calls.txt 与 feedback-llm-calls.txt 记的都是**真实请求数**，两者互斥、之和等于该 rep 的真实请求总数。命中数单列在 cache_hits 一栏，因为它影响成本却不影响请求计数，混进去会让两臂的成本对比失真（阶段 A bug #7）。
<!-- END generated -->

### 4.1 补充：逐 rep 的 success_step 与翻转位置

`feedback.md` 给的是聚合值。下面是逐 rep 的原始序列，因为**尾部失败的消除**只有在
rep 粒度上才看得见（聚合均值会把它摊平）：

| 案例 | `chain_len` | 走通所需 `ss` | `fb-k0` 逐 rep `ss` | `fb-k3` 逐 rep `ss` |
|---|---|---|---|---|
| OmegaTester__CVE-2020-13973 | 4 | 3 | `2 0 2 2 2` | `2 2 2 2 2` |
| RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 | 3 | 2 | `0 1 1 1 1` | `1 1 1 1 1` |
| elasticsearch-maven-plugin__CVE-2018-1002201 | 5 | 4 | `1 1 1 1 1` | `1 1 2 1 1` |

- `fb-k0` 的 15 个 rep 里有 **2 个停在 `ss=0`**（OmegaTester rep2、RuoYi rep1）；
  `fb-k3` 的 15 个 rep 里 `ss=0` **一个都没有**。
- 4 次翻转全部发生在 `retries=1`（3 次）或 `retries=2`（1 次），**没有一次是第 3 轮才翻的**；
  另外 10 次是 `retries=3 flipped=false`，即跑满定长仍失败。
- 唯一的 `REACHED_NOT_TRIGGERED` 触发（RuoYi rep2 step1）翻转成功，使该 rep 从 step1 推进到
  step2，随后在 step2 以 `TARGET_UNREACHED` 失败——**推进了一步，但没有走到链尾**。
- `fb-k3` 的 15 个 rep 中 **3 个没有触发文件**（OmegaTester rep3/rep4/rep5），
  它们的 `feedback-llm-calls.txt` 均为 **0**：断点步骤第一次就成功了，闭环合法地未启动。
  `feedback_analysis.py` 对这种情形不报错，但对「有反馈请求却无触发记录」硬失败——
  后者才是不一致（`FeedbackRetryLoop.retry` 结束时必然写一行触发日志）。

### 4.2 一个实质性发现：定长 k=3 退化成「1 次真精炼 + 2 次逐字重复」

快照运行 C 里，`feedback-llm-calls.txt = 3`（3 次真实 API 请求，`feedback-cache-hits.txt`
为 `0/0`，即**零缓存命中**），但 `prompts/` 下只有 **1 个** `.feedback.txt` 文件。
文件名是 `sha256(prompt)` 前 16 位，3 个不同 prompt 必留 3 个文件，且 `PromptDumpError`
出现 0 次——所以**3 次重试问的是逐字相同的 prompt**。`experience-store.jsonl` 的 3 条记录
印证了这一点：`constraints` 列表**完全相同**（6 条 = 3 条投影约束 + 3 条 `TARGET_UNREACHED` 提示）。

机制上有两层原因，且都指向同一结果：

1. `ConstraintRefiner` 的 `BASE_HINTS` 按类别**一次性全部加入**，`LinkedHashSet` 去重使后续
   两轮无任何新增；经验检索取回的正是上一轮自己写入的同一份约束，同样被去重吃掉。
2. 第 3 轮还有一层：`score` 从 0.43 掉到 0.28（`distance` 信号变化），band 随之从 `0.4`
   落到 `0.2`，于是按「类别 + 分数区间」的检索**取不到**前两条记录（它们在 band `0.4`）。

代价：同一个问题问了 3 遍、付了 3 遍钱。`GPTSolver` 的 `QUERY_RECORD_MAP` 只由调用方在
`StepFuzzRunner:433` / `:555`（成功路径）显式填充，**失败的断点路径不进缓存**，
所以重复提问不会命中。

**这不使消融失效**：每次重试都会以全新的 RNG 重新跑一遍 `fuzzing()`，k=3 臂确实多拿了
3 轮独立的变异机会，上面的翻转就是证据。但「定长 k」并不等于「k 份不同的精炼」——
当前实现下它约等于「1 份精炼 + (k−1) 次重采样」。这一点必须与效应量一起报告，
否则读者会把 k=3 理解成三次不同的推理。1 月的 LLM 式 Refiner 才能真正产生逐轮不同的约束。

---

## 5 不劣化判据（验收第 9 条）

判据三态：`不劣化` / `劣化` / `无法判定`。**主判据**是走通比例
（`success_step == chain_len − 1`，与 `budget_analysis.py` / `cmh_analysis.py` **同源**——
`feedback_analysis.py` 直接 import `cell_outcome`，不重写，因为三处各写一遍迟早分叉，
而分叉的表现是同一批数据在两份报告里给出不同的走通比例）；两臂走通比例相等时，
**次判据**是 `success_step` 深度均值。

**本批结论：`不劣化`，但这个结论完全由次判据支撑。**

⚠️ **走通判据在本批数据上失去判别力**：三个案例、两个臂、共 30 条链，`walked` **全为 0**——
没有任何一条链达到 `success_step == chain_len − 1`（OmegaTester 需 3 实得最多 2、
RuoYi 需 2 实得最多 1、elasticsearch 需 4 实得最多 2）。两臂走通比例都是 `0.00`，
比较它得不到任何信息。`feedback_analysis.py` 把这种情形显式标为 `walk_degenerate: true`
并在 `feedback.md` 里披露，**不允许**它静默退化成一个看起来像走通率结论的「不劣化」。

真正承载结论的是深度：

| 案例 | `fb-k0` 深度均值 (sd) | `fb-k3` 深度均值 (sd) | 方向 |
|---|---|---|---|
| OmegaTester__CVE-2020-13973 | 1.60 (0.89) | 2.00 (0.00) | ↑，方差归零 |
| RuoYi…__CVE-2020-5408 | 0.80 (0.45) | 1.00 (0.00) | ↑，方差归零 |
| elasticsearch…__CVE-2018-1002201 | 1.00 (0.00) | 1.20 (0.45) | ↑，方差增大 |

三个案例的深度均值全部上升，两个案例的方差归零（尾部失败被消除）。
但 elasticsearch 的方向相反：k=0 方差为 0、k=3 方差 0.45——**闭环引入了新的变异性**，
因为它只在部分 rep 里被触发。这不是劣化（均值上升），但说明"方差归零"不是普遍规律。

**不出 p 值、不出置信区间。** 30 个 rep 分到 3 个案例、每格 n=5、RNG 未播种，
同一案例的两臂不构成真正的配对样本，任何区间检验都不具功效。B3 的 D4 已经用
df=2 的 795,878 ms 区间宽度演示过这类检验的算术后果：区间宽到任何效应都落在里面，
"不显著"于是恒真，读起来却像做了统计。`feedback_analysis.py` 在结构上不产出
`p_value` / `confidence_interval` 任何键，`test_feedback_analysis.sh` 组 5d 钉住这一点。

---

## 6 措辞合规（验收第 10 条）

验收第 10 条规定：**触发 = 0 → 只能写「机制未生效」；翻转 = 0 且触发 > 0 → 才可写「阴性」**。
两句的区别是「没跑起来」与「跑了但没用」，而在数据上两者的表现都是"没有翻转"——
人写报告时极易把前者写成后者，那会把一个接线缺陷汇报成一个科学结论，且读者无从察觉。

`feedback_analysis.py` 的 `verdict()` 是这条规则的**唯一**实现处，三态互斥：

```
triggers == 0                → 「机制未生效（触发数为 0，无法区分「无效果」与「没跑起来」；
                                 此时不得对闭环的有效性下任何结论）」
triggers > 0 and flips == 0  → 「阴性（闭环确实跑起来了 N 次，但没有一次把失败翻成成功）」
triggers > 0 and flips > 0   → 「翻转 M/N 次（详见逐案例表）」
```

**本批 `triggers = 14 > 0` 且 `flips = 4 > 0`，故走第三态**，报告用的是
「翻转 4/14 次」。「机制未生效」与「阴性」两句都**不适用**，且 `verdict()` 在结构上
不可能同时输出两句。`test_feedback_analysis.sh` 组 1 用三组 fixture 分别钉住三态，
并断言判定行**不得**出现另外两态的措辞。

一个踩过的坑值得记下：`verdict()` 第一版把"机制未生效"那句写成「…此时不得写成阴性」，
结果免责措辞里的「阴性」二字自己触发了判定行的负向断言。这与 B3 第五次空过事故
（整文件 `nohas "显著"` 被"不得做任何显著性声称"这句话触发）是同一形态。
现在三句里都不引用另外两态的措辞，负向断言也一律用 `vnohas` 限定在 `**判定：**` 那一行。

**方向性措辞**：本报告不含「显著优于 / 显著劣于 / 显著提升 / 显著下降」任何一种，
三组 fixture 都对此做了全文负向断言（组 1d，共 12 条）。理由见 §5。

---

## 7 主张边界

**本阶段能说的**

1. 定长反馈闭环**接通了**：30 rep 里触发 14 次、翻转 4 次，触发日志五列格式正确，
   类别与分数可由 `FailureDiagnoser` 的信号复算。
2. k=0 与 `f18be25f` 在断点步骤的 prompt 集合上**等价**（运行级 `EQUIVALENT` + 进程内短路证据
   + 代码审查），且 k=0 臂不产生 `experience-store.jsonl` 与 `feedback-trigger-count.txt`。
   （**不是**"不产生任何新文件"：两个计数文件在 k=0 臂也存在，值恒为 0，见 §2。）
3. 两个 LLM 计数器**互斥且完备**：四次运行的 `llm-calls + feedback-llm-calls` 都等于
   `steps.csv` 的 `llm_calls` 之和。
4. 在这 3 个案例、60 s 预算、n=5 下，k=3 **没有让走通比例变差**（两臂都是 0），
   并**提高了 `success_step` 深度均值**（三案例全部上升），消除了 k=0 臂里 2 个 `ss=0` 的尾部失败。
5. 成本是明确的：k=3 臂每 rep 平均多 **2.33** 次 LLM 请求；剔除反馈调用后两臂常规请求
   均值 1.27 vs 1.40。

**本阶段不能说的**

1. **不能说反馈闭环提升了漏洞触发率。** 30 条链走通数为 **0**，两臂都是 0。
   深度上升不等于结局改变；把 §5 的「不劣化」读成"有效"是误读。
2. **不能说效应经过了统计检验。** 无 p 值、无区间、无配对（RNG 未播种）。
   n=5 × 3 案例只支持方向性描述。
3. **不能说"定长 k 轮 = k 次不同的推理"。** 见 §4.2：当前规则式 Refiner 一轮就收敛，
   k=3 实际是 1 份精炼 + 2 次重采样，且重复提问因失败路径不进缓存而**全额付费**。
4. **不能说经验复用带来了收益。** `ExperienceStore` 只在**单次运行内**跨链/跨步骤积累：
   每个 rep 有独立的 `output/` 目录，因而有独立的 store，跨 rep 不共享。
   这是**刻意**的——共享 store 会破坏 rep 之间的独立性，而独立性是任何配对比较的前提。
   代价是"经验库越用越准"这个卖点在 B4 的数据里**完全没有被测到**。
5. **不能说约束膨胀无害或有害。** `ConstraintRefiner` 只增不剪（SPEC2 §1 把支持度剪枝
   顺延到 1 月，理由是 k≤3 轮下每条约束的支持度证据太薄），所以"约束会不会越长越坏"
   这个问题**未被测量**。本批最长约束列表是 6 条，远未触及膨胀区间。
6. **不能说这是自主编排。** 定长循环不是 ReAct；§1 把编排列为非目标，因为决策的
   不确定性会让消融无法归因。
7. **不能说 5 类失败都被观测到了。** 枚举齐全（5 类），但本批只出现 2 类：
   `TARGET_UNREACHED` 13 次、`REACHED_NOT_TRIGGERED` 1 次；`COMPILE_ERROR`、
   `RUNTIME_EXCEPTION`、`TIMEOUT` 均为 **0**。`TIMEOUT` 为 0 **不是**"预算不够"造成的，
   而是两条结构性原因：① `StepFuzzRunner.validateInvokeResult`（L946-948）对
   `TestTimedOutException` 返回 `ValidateResult(true, …)`——「已到达 + 输入合法 + 超时」
   被那个**唯一的成功判据**判成成功，`fuzzing()` 返回非 null，闭环根本不启动；
   ② `FuzzRunner.TIME_OUT = 90000 ms` **大于**本批 60 s 的步预算，单次 invoke 在预算内
   跑不到自己的超时。故 TIMEOUT 只在「超时且同时 NotReached / 输入非法」时才可能出现。
   只报触发总数会把"5 类枚举齐全"与"实际只观测到 2 类"的差距藏起来，故 `feedback.md`
   强制列出全部 5 类、未观测到的显式记 0。
8. **案例选择有偏。** 这 3 个案例是**故意**挑的"断点步骤必然失败"的对（D4 数据显示
   `elasticsearch` 22/22 轮钉在 `ss=1`）。B2 的 `base-starter` / `bean-query` 两臂都是
   100% 走通（天花板），闭环在天花板案例上触发数恒为 0，拿它们做消融只会得到
   "机制未生效"——那是案例选错，不是闭环无效。**但这同时意味着本批结果不能外推到
   那些本来就能走通的案例**：在那些案例上闭环不触发，收益必然为 0，成本也必然为 0。
   另外，计划里"OmegaTester 每轮每个断点步骤都必然失败"的说法**未被数据支持**：
   它的 5 个 `fb-k3` rep 里有 3 个断点步骤第一次就成功、闭环未启动。

**遗留到 1 月的事项**（与 SPEC2 §1 非目标一致）

- LLM 式 `ConstraintRefiner`，以及"规则式 vs LLM 式"的第三臂——这是让 k 轮真正产生
  k 份不同约束的唯一途径，也是创新点二的叙事落点。
- 失败路径的 prompt 缓存（或重试间的提示去重），可直接省掉 §4.2 里 2/3 的反馈开销。
- RNG 播种，使两臂成为真配对，才谈得上任何检验。
- `Magneto/groundtruth/` 的 pom 是跨 rep 共享的可变状态，任何并行化之前必须先隔离。
- 测量端点的重新设计：走通率在这 3 个案例上是常数 0，需要一个有判别力的主指标
  （深度、或放大预算后的走通率），否则 B 阶段的每个消融都会撞上同一堵墙。
