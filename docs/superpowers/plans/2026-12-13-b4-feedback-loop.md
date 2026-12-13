# B4 反馈闭环最小版 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在断点步骤的完整 fuzz 失败之后接入一条**定长**「诊断 → 精炼约束 → 检索经验 → 重试」闭环，并让它在数据上可证伪：默认 `k=0` 时代码路径与基线 `f18be25f` 逐字节等价，`k=3` 时触发次数、翻转次数、反馈 LLM 成本三项都能独立测出来。

**Architecture:** 全部反馈逻辑放进新包 `com.magneto.feedback`，不依赖 Soot / classloader / Spring，因此可纯单测；`StepFuzzRunner` 只做三件事——捕获 `fuzzing()` 丢弃的诊断信号、在断点步骤失败后把控制权交给 `FeedbackRetryLoop`、把 3 个新字段写进 `StepRecord`。重试的成功判据**不是新写的**：`FeedbackRetryLoop` 只检查 `fuzzing()` 返回值是否为 null，而 `fuzzing()` 内部 L438 已经用 `validateInvokeResult` 把过关，所以"什么算成功"在整个闭环里只有一处定义。LLM 成本用 `GPTSolver` 上的一个显式 scope 标志切成两个互斥计数器，从构造上排除重复计数。

**Tech Stack:** Java 8 + Spring Boot 2.7.17 + hutool（`FileUtil` / `JSONUtil` / `Pair`）+ JUnit 4（vintage engine）；治理与分析脚本 Python 3 stdlib + bash；批跑沿用 `batch_runner.sh` + `run_projection_experiment.sh` + `aggregate_projection_results.py`。

**Spec:** `/root/workspace/bishe/ASE2024-Magneto/SPEC2.md` —— §1（非目标）、§2（代码地图）、§3.2（数据模型）、§3.3（集成方式）、§3.4（配置开关与 LLM 计数铁律）、§3.5（埋点扩展）、§3.6（实验基建）、§4 B4（11 条验收标准）。计划与 SPEC 冲突时以 SPEC 为准。

## Global Constraints

以下每条都来自 SPEC2，逐字取值；每个任务的要求都隐含包含本节。

- 分支 `projection`；B4 基线 commit **`fd6614dd`**（B3 收尾）。对照基线 commit **`f18be25f`**（阶段 A 末尾，验收第 5 条的 prompt 快照来自它）。
- **`config.feedback-max-retries` 默认 `0`**（int）。0 = 完全关闭，此时代码路径与 `f18be25f` 逐字节等价。
- `config.feedback-experience-k` 默认 **3**（int）；`config.feedback-constraints-max` 默认 **5**（int）；`config.feedback-store-path` 默认 **空/null → 落在 `OUTPUT_DIR` 下**。
- `ConstraintRefiner` **只增不剪**：代码中**不得出现**支持度（support）/剪枝（prune）字段或方法；单次输出 **≤5 条**。
- `ExperienceStore`：JSONL 落盘 + 按「类别 + 分数区间」检索 Top-k（默认 3）；**空库返回空列表且不抛异常**。
- `FailureDiagnoser`：`FailureCategory` **5 个类别枚举齐全**（`COMPILE_ERROR` / `RUNTIME_EXCEPTION` / `TARGET_UNREACHED` / `REACHED_NOT_TRIGGERED` / `TIMEOUT`）。
- 重试路径**必须复用 `validateInvokeResult`（`StepFuzzRunner.java:815`）**，不得新造成功判据。
- LLM 计数铁律（§3.4）：反馈相关请求写入 `output/feedback-llm-calls.txt`，**不得混入** `output/llm-calls.txt`；两者**无重复计数**。
- 埋点：`StepRecord` 在阶段 A 的 **12 个字段**基础上新增 **恰好 3 个** —— `feedback_triggered`(boolean) / `feedback_retries`(int) / `feedback_category`(string，未触发则 null)。字段名 snake_case，字段集恒定（`ignoreNullValue(false)`）。
- 计数文件：`output/feedback-trigger-count.txt`（每次进入重试分支追加一行）、`output/feedback-llm-calls.txt`（每 rep 一份）。
- 措辞约束（验收第 10 条）：**触发=0 → 只能写「机制未生效」**；**翻转=0 且触发>0 → 才可写「阴性」**。两者不可互换。
- 消融规模：**≥3 案例 × 2 臂（k=0 / k=3）× ≥5 轮 @60 s**，即 ≥30 rep；`--fuzz-time 60000` 显式传，**不得**继承 `run_projection_experiment.sh` 的默认 20000。
- 新增 Java 单测合计 **≥34 个**；`mvn -pl magneto-engine test` 全量绿，且**只在净开发窗口内跑**（§3.6 批跑/开发窗口互斥）。
- **≥6 个单测 + ≥2 次故意变异均被捕获**（验收第 6 条；本计划安排 4 次变异）。
- 密钥铁律：DeepSeek key 只存在于 `/root/.magneto/gpt.env`（chmod 600，仓库外），经 `MAGNETO_GPT_TOKEN` / `MAGNETO_GPT_ENDPOINT` / `MAGNETO_GPT_MODEL` 注入；`run_projection_experiment.sh` 刻意**不**把 token 写进生成的 `application.properties`。任何新增脚本都不得把密钥落进受版本控制的文件。
- 非目标（§1，B4 **不做**）：ReAct 自主编排、回退到前一断点重调、误报提前终止、约束净化（支持度剪枝）、经验净化 / 上下文净化、历史脆弱分数、RNG 播种。阶段 B 只做**定长循环**。
- **裁定（朱一丁 2026-12-13 确认）：`FailureDiagnoser` 与 `ConstraintRefiner` 一律规则式实现，不调 LLM。** 依据是 §3.2 给出的两个签名都是纯函数（无 LLM 参数）；§3.4「Diagnoser / Refiner 产生的请求」按此读作"闭环引起的请求"，即重试时那次带精炼约束重新问种子的调用。后果必须写进 RESULTS.md：`feedback-llm-calls.txt` 只计重试的重新提问，闭环的"智能"成分落在**定长反馈 + 经验检索**上，不在 LLM 自我精炼上；创新点二的叙事据此定位。LLM 式 Refiner 与"规则 vs LLM"第三臂均**顺延 1 月**。
- 提交纪律：**永远新建 commit，不 amend**。每个任务结尾按本计划的 commit 步骤提交。

## Review Focus

SPEC2 是愿景文档：它写清了闭环要做什么，但没写清它会在什么输入下被使用。以下 5 类输入/失效模式是本计划各任务的测试**没有**天然覆盖、而一个正常使用这份软件的人最可能被咬到的，按可能性排序。每一行都已把对应测试加进拥有该代码的任务。

1. **埋点写盘失败绝不能杀死 fuzz 主流程。** `ProjectionStepLog.append()` 用 `catch(Throwable)` + warn 兜住；`ExperienceStore` 与 `FeedbackTriggerLog` 若照抄"直接抛"，一个只读目录或磁盘满就会让整条链在重试中途崩掉，而 exit code 仍是 0 —— 批次会被记成 ok。→ 测试加在 Task 4（store）与 Task 7（trigger log）。
2. **JSONL 最后一行被截断。** 硬 timeout（2700 s）是在 `kill` 的语义下生效的，JVM 可能在 `appendString` 写到一半时被杀，留下一行没有结尾的 JSON。下一次读库若因此抛异常，"检索经验"就从降级变成致命。→ 测试加在 Task 4。
3. **`feedback-max-retries` 被配成负数或荒谬大值。** Spring 的 relaxed binding 会欣然接受 `config.feedback-max-retries=-5`；bash 算术里 `-5` 也能一路传进来。负数必须表现得和 0 一样（完全不重试），而不是让循环条件 `r <= -5` 之外再出现别的分支。→ 测试加在 Task 2（配置解析）与 Task 8（循环短路）。
4. **重试的 prompt 撞上 `GPTSolver.QUERY_RECORD_MAP` 缓存。** 该 map 是 `static`、以完整 prompt 字符串为 key（`GPTSolver.java:40,62-64`）。若精炼后的约束恰好生成出与之前某次完全相同的 prompt，这次请求就是缓存命中：**不发 API、不计费、两个计数器都不加**。一个读报告的人会以为"重试跑了但没花钱"是 bug。语义上缓存命中确实不是真实请求，所以计数器不加是对的 —— 但触发计数必须照加，且这件事必须写在报告里而不是藏在代码里。→ 测试加在 Task 1（计数器语义）；Task 13 的报告模板必须披露命中数。
5. **`diagnose(null, null, …)` 与 `diagnose(seed, null, …)` 的边界。** `fuzzing()` 在 `parseSeed` 返回 null 时（L400 的 else 分支）既没有 seed 也没有 invoke result；而 `invokeMethod` 自己返回 null 时（L433）有 seed 无 result。这两种"缺信号"必须分别落到 `COMPILE_ERROR` 与一个非 NPE 的类别上，且 score/hint 字段都要有确定值 —— 诊断器在重试路径上每轮都会被调用，一次 NPE 就等于整条链断掉。→ 测试加在 Task 3。

---

## File Structure

**新建（Java，`Magneto/magneto-engine/src/main/java/com/magneto/feedback/`）：**

| 文件 | 职责（单一） |
|---|---|
| `FailureCategory.java` | 5 值枚举 + 每类的 `baseScore()` 序数编码 |
| `FailureDiagnosis.java` | 不可变值对象：category / score / errorMessage / uncoveredPathHint |
| `FailureDiagnoser.java` | 纯函数 `(Seed, InvokeMethodResult, List<String>) → FailureDiagnosis`，无 LLM、无 IO |
| `ConstraintRefiner.java` | 纯函数：按类别产出**提示性**（非可复制取值）约束，只增不剪，单次 ≤max 条 |
| `ExperienceRecord.java` | JSONL 一行的模型 + `toJsonLine()` / `fromJsonLine()` |
| `ExperienceStore.java` | JSONL 追加写 + 按「类别 + 分数区间」Top-k 检索；写失败只 warn |
| `FeedbackTriggerLog.java` | `feedback-trigger-count.txt` 的追加写（含触发/重试数/类别/末次结果四列） |
| `FeedbackState.java` | 单步的可变状态holder：triggered / retries / lastCategory / flipped |
| `AttemptOutcome.java` | 一次 fuzz 尝试的结果 + 该次尝试留下的诊断信号（seed / invokeResult） |
| `FuzzAttempt.java` | 函数式接口：给定约束跑一次完整 fuzz，返回 `AttemptOutcome<T>` |
| `FeedbackRetryLoop.java` | 定长重试的**全部**控制流；泛型 `<T>`，不 import 任何 fuzz 结果类型 |

**新建（Java 测试，`…/src/test/java/com/magneto/`）：** `feedback/FailureDiagnoserTest.java`、`feedback/ConstraintRefinerTest.java`、`feedback/ExperienceStoreTest.java`、`feedback/FeedbackTriggerLogTest.java`、`feedback/FeedbackRetryLoopTest.java`、`config/ConfigPropertyFeedbackTest.java`、`gpt/LlmCallLedgerTest.java`。

**修改（Java）：** `config/ConfigProperty.java`（+4 开关）、`staticanalysis/projection/StepRecord.java`（+3 字段）、`gpt/GPTSolver.java`（feedback scope + 独立计数器 + prompt 落盘）、`Magneto.java`（写 `feedback-llm-calls.txt`）、`fuzz/runner/StepFuzzRunner.java`（信号捕获 + 挂载重试 + 埋点扩字段）。

**修改（Java 测试）：** `staticanalysis/projection/StepRecordTest.java`（字段集断言必然先 RED）。

**新建 / 修改（脚本）：** `scripts/run_projection_experiment.sh`（+5 个选项）、`scripts/make_screen_queue.py`（+2 个臂）、`scripts/feedback_analysis.py`（消融分析 + 措辞闸门）、`scripts/tests/test_feedback_analysis.sh`、`scripts/tests/test_runner_feedback_flags.sh`、`scripts/tests/test_queue_feedback_arms.sh`、`scripts/tests/test_prompt_snapshot.sh`。

**证据目录：** `experiments/dec-feedback/`（SPEC2 页首已预留路径）。

---

## Task 1: 独立 LLM 计数 + prompt 落盘（GPTSolver / Magneto）

SPEC2 B4 任务 1 明确要求**先做**这一项，因为验收第 5 条（`f18be25f` prompt 快照 diff 为空）没有 prompt 落盘就无法测量，验收第 8 条（两个计数文件无重复计数）没有独立计数器就无法成立。

**Files:**
- Create: `Magneto/magneto-engine/src/main/java/com/magneto/gpt/LlmCallLedger.java`
- Modify: `Magneto/magneto-engine/src/main/java/com/magneto/gpt/GPTSolver.java`
- Modify: `Magneto/magneto-engine/src/main/java/com/magneto/Magneto.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/gpt/LlmCallLedgerTest.java`

> **裁定（计划缺陷，执行期修正）**：原计划把计数器与落盘方法直接放在 `GPTSolver` 上并单测其静态方法。**这行不通** —— `GPTSolver.java:26` 有 `private static final ConfigProperty CONFIG_PROPERTY = SpringUtil.getBean(ConfigProperty.class);`，任何对 `GPTSolver` 类的触碰都会触发类初始化，而没有 Spring 上下文时 `SpringUtil.getBean` 抛 NPE → `ExceptionInInitializerError`。实测佐证：现有测试树里**没有任何一个文件** import `GPTSolver` 或 `GlobalConfiguration`（`GPTServerConfigTest` 测的是 `GPTServer.resolveAccessToken`，一个被刻意抽出来的静态纯函数）。
> **修正**：把计数与落盘抽到新类 `com.magneto.gpt.LlmCallLedger`，**不依赖 Spring、不依赖 `GlobalConfiguration`**；输出目录由调用方作参数传入。这与阶段 A 把 `resolveAccessToken` 抽成静态纯函数是同一个手法、同一个理由。`GPTSolver` 只做委托。代价：多一个类；收益：验收第 8 条（无重复计数）第一次变成可单测的。

**Interfaces:**
- Consumes: 无（本任务是 B4 的第一块，不依赖其他任务）。
- Produces（后续任务依赖的确切签名，全部在 `LlmCallLedger` 上）:
  - `static LlmCallLedger.recordRealRequest(boolean feedback) → void`（**恰好一个**计数器自增）
  - `static LlmCallLedger.recordCacheHit(boolean feedback) → void`
  - `static LlmCallLedger.getTotalAskCount() → int`（只计非反馈的真实 API 请求）
  - `static LlmCallLedger.getTotalFeedbackAskCount() → int`（只计反馈 scope 内的真实 API 请求）
  - `static LlmCallLedger.getCacheHitCount() → long` / `getFeedbackCacheHitCount() → long`（Review Focus 4 的披露来源）
  - `static LlmCallLedger.reset() → void`（仅供测试；生产不调用）
  - `static LlmCallLedger.PROMPT_DUMP_PROPERTY = "magneto.prompt.dump"`、`static LlmCallLedger.PROMPT_DIR_NAME = "prompts"`
  - `static LlmCallLedger.dumpPromptIfEnabled(String prompt, boolean feedback, File outputDir) → File`（未开启返回 `null`；写失败只 warn 并返回 `null`）
  - `GPTSolver.setFeedbackScope(boolean)` / `isFeedbackScope()`（实例级）
  - `static GPTSolver.getTotalAskCount()` 保留为**薄委托**（`Magneto.java:286` 现有调用点不必改），javadoc 注明语义已收窄为"不含反馈请求"

- [ ] **Step 1: 写失败测试 —— 两个计数器互斥且不重复计数**

`LlmCallLedgerTest.java`，6 个 `@Test`。`LlmCallLedger` 无 Spring 依赖、无 `GlobalConfiguration` 依赖，所以可以像 `GPTServerConfigTest` 测 `resolveAccessToken` 那样直接测静态方法 —— **这正是把它抽出来的全部理由**。落盘测试用 JUnit 4 的 `TemporaryFolder` rule 把目录作参数传进去。

```java
@Rule public TemporaryFolder tmp = new TemporaryFolder();

@Test public void aFeedbackRequestIsCountedOnlyByTheFeedbackCounter() {
    LlmCallLedger.reset();
    LlmCallLedger.recordRealRequest(false);
    LlmCallLedger.recordRealRequest(true);
    LlmCallLedger.recordRealRequest(true);
    assertEquals("llm-calls.txt 口径不得含反馈请求", 1, LlmCallLedger.getTotalAskCount());
    assertEquals("feedback-llm-calls.txt 口径", 2, LlmCallLedger.getTotalFeedbackAskCount());
    assertEquals("两口径之和必须等于真实请求总数（无重复、无遗漏）",
                 3, LlmCallLedger.getTotalAskCount() + LlmCallLedger.getTotalFeedbackAskCount());
}

@Test public void countersStartAtZeroAfterReset()
    // reset() 之后两个请求计数器与两个缓存命中计数器都是 0

@Test public void cacheHitsAreCountedSeparatelyFromRealRequests()
    // Review Focus 4：recordCacheHit(false) ×1、recordCacheHit(true) ×2、recordRealRequest(true) ×1
    // → getCacheHitCount()==1、getFeedbackCacheHitCount()==2、
    //   getTotalAskCount()==0（缓存命中不是真实请求，一个都不该加）、
    //   getTotalFeedbackAskCount()==1
    // 这条钉住"命中不计费也不计数"的语义：命中数单独披露，而不是混进请求数

@Test public void promptDumpIsDisabledByDefault()
    // 不设 -Dmagneto.prompt.dump 时 dumpPromptIfEnabled(prompt, false, tmp.getRoot())
    // 必须返回 null，且 tmp 下不出现 prompts 目录

@Test public void identicalPromptsMapToTheSameDumpFileName() throws Exception
    // System.setProperty(PROMPT_DUMP_PROPERTY, "true")，@After 里 clearProperty
    // 同一 prompt 两次 → 返回的 File 同名、目录里只有一份、内容等于 prompt 原文
    // 不同 prompt → 不同文件名
    // 这是 Task 11「prompt 集合 diff」能成立的前提：集合比较退化成 ls 比较，
    // 内容相等由文件名（sha256 前 16 位）蕴含

@Test public void aFeedbackPromptIsDistinguishableFromABaselinePrompt() throws Exception
    // dumpPromptIfEnabled(同一 prompt, true, dir) 与 (…, false, dir) 必须落在**不同文件名**上
    //（后缀 .feedback.txt vs .txt）。否则 Task 11 的 diff 会把反馈 prompt 混进基线集合，
    // 让"k=0 与 f18be25f 等价"这条判据被 k=3 的产物污染

@Test public void anUnwritableOutputDirDoesNotPropagateTheFailure()
    // Review Focus 1 的同源纪律：outputDir 传一个**文件**而非目录
    // → dumpPromptIfEnabled 返回 null 且不抛
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=LlmCallLedgerTest 2>&1 | tail -20`
Expected: 编译失败，`cannot find symbol: class LlmCallLedger`。**必须是"符号不存在"这类失败**，不是断言值不符 —— 后者说明测试在测已有行为。

- [ ] **Step 3: 实现 `LlmCallLedger`，并让 `GPTSolver` 委托给它**

新建 `com/magneto/gpt/LlmCallLedger.java`：`@Slf4j`、私有构造、全静态。四个计数器 `AtomicInteger TOTAL_ASK_COUNT / TOTAL_FEEDBACK_ASK_COUNT`、`AtomicLong CACHE_HIT_COUNT / FEEDBACK_CACHE_HIT_COUNT`。`recordRealRequest(boolean feedback)` 的函数体就是一句三元自增 —— **恰好一个**计数器加，这是"无重复计数"由构造保证的地方，不要写成两个 if。`dumpPromptIfEnabled(String prompt, boolean feedback, File outputDir)`：`Boolean.getBoolean(PROMPT_DUMP_PROPERTY)` 为假直接 `return null`；否则目录 `FileUtil.file(outputDir, PROMPT_DIR_NAME)`，文件名 `DigestUtil.sha256Hex(prompt).substring(0,16) + (feedback ? ".feedback.txt" : ".txt")`（`cn.hutool.crypto.digest.DigestUtil` 在 hutool-all 5.8.23 里，已确认存在），`FileUtil.writeUtf8String(prompt, file)`，整段包 `try { … } catch (Throwable t) { log.warn("PromptDumpError: {}", t.toString()); return null; }`。类 javadoc 写明：本类**刻意不引用** `GlobalConfiguration` 与 `SpringUtil`，因为那两者的静态初始化需要 Spring 上下文，会让本类无法单测；输出目录一律由调用方传入。

改 `GPTSolver.java`：
- 删掉 L33-38 的 `TOTAL_ASK_COUNT` 与 `getTotalAskCount()`，换成薄委托 `public static int getTotalAskCount() { return LlmCallLedger.getTotalAskCount(); }`，javadoc 注明**语义已收窄**：不含反馈请求；成本口径请看 `output/llm-calls.txt` 与 `output/feedback-llm-calls.txt`（两者互斥）。
- 新增 `private boolean feedbackScope = false;` + `setFeedbackScope(boolean)` / `isFeedbackScope()`。
- L62-64 的缓存命中分支：先 `LlmCallLedger.recordCacheHit(feedbackScope);` 再 return。
- L59 之后、缓存查询之前插入 `LlmCallLedger.dumpPromptIfEnabled(prompt, feedbackScope, GlobalConfiguration.OUTPUT_DIR);` —— **`GlobalConfiguration` 只在这一处出现**，留在 `GPTSolver`（它本来就已经 Spring 耦合），不进 ledger。
- L69-70 的 `askCount++; TOTAL_ASK_COUNT.incrementAndGet();` 换成 `askCount++; LlmCallLedger.recordRealRequest(feedbackScope);`。`askCount`（实例级，喂 `StepRecord.llm_calls`）**两种 scope 都加**：步骤级 `llm_calls` 度量的是"这一步一共问了几次 LLM"，与成本口径是两件事。这一点必须写进 `getAskCount()` 的 javadoc，否则下一个人会把它当成本指标用。

`Magneto.java` L283-288：在写 `llm-calls.txt` 的同一个 `if (Boolean.getBoolean("magneto.llm.calls.metric"))` 块里追加写 `feedback-llm-calls.txt`（`LlmCallLedger.getTotalFeedbackAskCount()`）与 `feedback-cache-hits.txt`（两行：非反馈命中数、反馈命中数）。三个文件同一开关、同一目录，口径可互相校验。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=LlmCallLedgerTest 2>&1 | tail -20`
Expected: PASS，6/6。

- [ ] **Step 5: 跑既有 GPT 相关测试确认无回归**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=GPTServerConfigTest 2>&1 | tail -20`
Expected: PASS。`getTotalAskCount()` 的语义收窄了（不再含反馈请求），但 B4 之前没有任何反馈请求，故既有行为不变 —— 这一步是去**证明**它，不是去假设它。

- [ ] **Step 6: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/gpt/LlmCallLedger.java \
        Magneto/magneto-engine/src/main/java/com/magneto/gpt/GPTSolver.java \
        Magneto/magneto-engine/src/main/java/com/magneto/Magneto.java \
        Magneto/magneto-engine/src/test/java/com/magneto/gpt/LlmCallLedgerTest.java
git commit -m "feat(B4): split feedback LLM calls into their own counter, and make prompts diffable"
```

---

## Task 2: 四个 `config.feedback-*` 开关

**Files:**
- Modify: `Magneto/magneto-engine/src/main/java/com/magneto/config/ConfigProperty.java`
- Modify: `scripts/run_projection_experiment.sh`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/config/ConfigPropertyFeedbackTest.java`
- Test: `scripts/tests/test_runner_feedback_flags.sh`

**Interfaces:**
- Consumes: 无。
- Produces:
  - `ConfigProperty.getFeedbackMaxRetries() → Integer` / `setFeedbackMaxRetries(Integer)`，默认 **0**
  - `ConfigProperty.getFeedbackExperienceK() → Integer` / setter，默认 **3**
  - `ConfigProperty.getFeedbackStorePath() → String` / setter，默认 **`null`**（null/空 = 用 `OUTPUT_DIR`）
  - `ConfigProperty.getFeedbackConstraintsMax() → Integer` / setter，默认 **5**
  - `run_projection_experiment.sh` 新选项：`--feedback-retries N`、`--feedback-k N`、`--feedback-store-path P`、`--feedback-constraints-max N`、`--dump-prompts`

- [ ] **Step 1: 写失败测试 —— 默认值必须让闭环关闭**

`ConfigPropertyFeedbackTest.java`，5 个 `@Test`，照 `ConfigPropertyProjectionTest` 的写法（`new ConfigProperty()` 直接读默认值，不起 Spring）：

```java
@Test public void feedbackIsOffByDefault() {
    assertEquals("默认必须 0：否则未显式配置的运行会静默偏离基线，"
               + "破坏 B2/B3 的 off/full 对照前提", Integer.valueOf(0),
               new ConfigProperty().getFeedbackMaxRetries());
}
@Test public void experienceKDefaultsToThree()      { /* == 3 */ }
@Test public void constraintsMaxDefaultsToFive()    { /* == 5 */ }
@Test public void storePathDefaultsToNullMeaningOutputDir() { assertNull(…); }
@Test public void negativeRetriesAreNormalisedToZero() {
    // Review Focus 3：setFeedbackMaxRetries(-5) 之后 getter 必须返回 0。
    // 在 setter 里 clamp，比在每个调用点判负数可靠——调用点会漏。
    ConfigProperty c = new ConfigProperty(); c.setFeedbackMaxRetries(-5);
    assertEquals(Integer.valueOf(0), c.getFeedbackMaxRetries());
}
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ConfigPropertyFeedbackTest`
Expected: 编译失败，`cannot find symbol: method getFeedbackMaxRetries`。

- [ ] **Step 3: 实现四个开关**

在 `ConfigProperty.java` 的 `projectionInjectConstraints` 之后加 4 个私有字段（含 javadoc 引用 SPEC2 §3.4 的表格语义）与显式 getter/setter（本类没用 Lombok，沿用既有手写风格）。`setFeedbackMaxRetries` 内 clamp：`this.feedbackMaxRetries = (v == null || v < 0) ? 0 : v;`。`feedbackStorePath` 默认 `null`，javadoc 写明"null 或空串表示落在 `GlobalConfiguration.OUTPUT_DIR` 下，由 `ExperienceStore` 解析；不在这里读 OUTPUT_DIR，因为 `MagnetoApplication` L67-72 会在 `-output` 给定时**重新赋值** OUTPUT_DIR，早于该赋值的默认值会是错的"。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ConfigPropertyFeedbackTest`
Expected: PASS，5/5。

- [ ] **Step 5: 写失败测试 —— runner 把开关写进 application.properties**

`scripts/tests/test_runner_feedback_flags.sh`，照 `scripts/tests/` 既有骨架（自带 fixture、自清理、`ok`/`bad` 计数、末尾 `exit`）。**不真跑 JVM**：用 `--skip-fuzz` 且把 `java` 换成桩的方式成本高，改为直接断言脚本的 `--help` 输出与参数校验行为，再加一个"生成的 properties 内容"测试 —— 做法是给 `run_projection_experiment.sh` 传 `--skip-fuzz` 与一个假的 `--jar`（指向 `/bin/true`），让它跑到写 properties 那一步。若该路径不可达，退而用 `bash -x` 抓取重定向内容。**实现者需在 Step 5 先确认可达性再选做法，并把选择写进测试文件头部注释。**

必测 6 项：
1. `--feedback-retries 3` → properties 含 `config.feedback-max-retries=3`；
2. 不传任何 `--feedback-*` → properties **不含** `config.feedback-` 前缀的任何行（这样 k=0 臂的 properties 与今天的字节一致，是"逐字节等价"证据链的一环）；
3. `--feedback-retries abc` → exit 2 且 stderr 点名该选项（照 L85-90 既有的非负整数校验模式）；
4. `--feedback-retries -1` → exit 2（bash 的 `*[!0-9]*` 模式会放过 `-1`，必须显式挡）；
5. `--feedback-k 0` → exit 2（Top-0 检索无意义）；
6. `--dump-prompts` → 传给 java 的 JVM_OPTS 含 `-Dmagneto.prompt.dump=true`（断言 run.log 头部的 `# cmd:` 行）。

另加 1 项负向断言：**生成的 properties 里不得出现 token**。用行级断言，不用整文件 `nohas` —— 阶段 B 已五次栽在"文件不存在或匹配到免责注记里的被禁措辞，导致负向断言空过"上。helper 必须先判文件存在、再判有内容，否则 `bad` 并报"断言无意义"。

- [ ] **Step 6: 跑测试确认 RED**

Run: `bash scripts/tests/test_runner_feedback_flags.sh`
Expected: FAIL（`unknown option: --feedback-retries`，exit 2）。

- [ ] **Step 7: 实现 runner 选项**

`run_projection_experiment.sh`：
- 变量默认：`FEEDBACK_RETRIES=""`、`FEEDBACK_K=""`、`FEEDBACK_STORE_PATH=""`、`FEEDBACK_CONSTRAINTS_MAX=""`、`DUMP_PROMPTS=0`（**空串而非 0** 作"未指定"的哨兵，这样"不传就不写 property"可实现）。
- `case` 分支加 5 个选项；`-h|--help` 无需改（它打印头部注释块，所以下一步要更新头部用法注释）。
- 校验：`FEEDBACK_RETRIES` / `FEEDBACK_K` / `FEEDBACK_CONSTRAINTS_MAX` 若非空，必须是**纯数字**（`case "$v" in ''|*[!0-9]*) … exit 2`），且 `FEEDBACK_K ≥ 1`、`FEEDBACK_CONSTRAINTS_MAX ≥ 1`。`FEEDBACK_RETRIES` 允许 0。
- properties 块（L142-154）在 `INJECT` 那行之后追加：
  ```bash
  [[ -n "$FEEDBACK_RETRIES" ]]         && echo "config.feedback-max-retries=$FEEDBACK_RETRIES"
  [[ -n "$FEEDBACK_K" ]]               && echo "config.feedback-experience-k=$FEEDBACK_K"
  [[ -n "$FEEDBACK_STORE_PATH" ]]      && echo "config.feedback-store-path=$FEEDBACK_STORE_PATH"
  [[ -n "$FEEDBACK_CONSTRAINTS_MAX" ]] && echo "config.feedback-constraints-max=$FEEDBACK_CONSTRAINTS_MAX"
  ```
- `JVM_OPTS`（L127）：`[[ $DUMP_PROMPTS -eq 1 ]] && JVM_OPTS+=("-Dmagneto.prompt.dump=true")`。
- 头部用法注释补 5 个选项的说明，并写明：**`--feedback-retries > 0` 只在 `--mode full` 下有意义**（Task 8 会把闭环限定在投影激活的断点步骤上；`off` 臂不进反馈路径，故验收第 5 条禁止拿 `off` 臂做 diff）。

- [ ] **Step 8: 跑测试确认 GREEN**

Run: `bash scripts/tests/test_runner_feedback_flags.sh`
Expected: PASS，全部断言绿。

- [ ] **Step 9: 跑全量 bash 测试确认无回归**

Run: `bash scripts/tests/run_all.sh`
Expected: 末行 `全部通过`，失败 0 个。`run_projection_experiment.sh` 被多个既有测试间接依赖，这一步是必须的。

- [ ] **Step 10: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/config/ConfigProperty.java \
        Magneto/magneto-engine/src/test/java/com/magneto/config/ConfigPropertyFeedbackTest.java \
        scripts/run_projection_experiment.sh scripts/tests/test_runner_feedback_flags.sh
git commit -m "feat(B4): add the four feedback switches, off by default"
```

---

## Task 3: `FailureCategory` + `FailureDiagnosis` + `FailureDiagnoser`（≥12 单测）

**Files:**
- Create: `Magneto/magneto-engine/src/main/java/com/magneto/feedback/FailureCategory.java`
- Create: `…/feedback/FailureDiagnosis.java`
- Create: `…/feedback/FailureDiagnoser.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/feedback/FailureDiagnoserTest.java`

**Interfaces:**
- Consumes: `com.magneto.fuzz.seed.Seed`（`getDistanceScore() → Double`）、`com.magneto.fuzz.result.InvokeMethodResult`（`getResultStatus()` / `getThrowValue()`）、`com.magneto.fuzz.result.ResultStatus`（`NotReached` / `Reached`）、`org.junit.runners.model.TestTimedOutException`（**注意包名**：不是 `org.junit.TestTimedOutException`；`StepFuzzRunner.java:49` 已 import 它，L837/L928 用它判 timeout，诊断器必须认同一个类型）。
- Produces:
  - `enum FailureCategory { COMPILE_ERROR, RUNTIME_EXCEPTION, TARGET_UNREACHED, TIMEOUT, REACHED_NOT_TRIGGERED }`，含 `double baseScore()`：`0.00 / 0.25 / 0.40 / 0.60 / 0.85`（按"离成功多远"排序，见 Step 3 的评分公式）
  - `FailureDiagnosis(FailureCategory category, double score, String errorMessage, String uncoveredPathHint)` + 四个 getter；**不可变**
  - `FailureDiagnoser.diagnose(Seed seed, InvokeMethodResult result, List<String> constraints) → FailureDiagnosis`（**无 LLM、无 IO、纯函数**）
  - `static FailureDiagnoser.scoreOf(FailureCategory c, Double distanceScore) → double`
  - `static FailureDiagnoser.BAND_WIDTH = 0.2`

- [ ] **Step 1: 写失败测试 —— 5 类各 ≥1 例，共 13 个 `@Test`**

`Seed` 与 `InvokeMethodResult` 都有公开无参构造 + setter，**不需要 Mockito**（用真对象，符合 TDD 纪律"测真代码不测 mock"）。`Seed` 的 `distanceScore` 默认 `.0`（`Seed.java:35`），用 `setDistanceScore(Double)` 设值。

```java
// —— 分类：5 类各至少 1 例（验收第 1 条要求"每类 ≥1 例"）——
@Test public void noSeedAtAllMeansCompileError()
    // diagnose(null, null, List.of()) → COMPILE_ERROR
    // 这是 fuzzing() L400 else 分支（parseSeed 返回 null）留下的信号组合
@Test public void aThrownExceptionMeansRuntimeException()
    // result.setThrowValue(new IllegalStateException("boom")) → RUNTIME_EXCEPTION
@Test public void notReachedMeansTargetUnreached()
    // result.setResultStatus(ResultStatus.NotReached) → TARGET_UNREACHED
@Test public void aTimeoutThrowableMeansTimeout()
    // result.setThrowValue(new TestTimedOutException(90000L, TimeUnit.MILLISECONDS)) → TIMEOUT
    //（90000L/MILLISECONDS 就是 FuzzRunner.TIME_OUT/TIME_UNIT 的真实取值，StepFuzzRunner 继承之）
    // 必须优先于 RUNTIME_EXCEPTION 判定：timeout 也是一个 throwValue
@Test public void reachedWithoutTriggeringMeansReachedNotTriggered()
    // resultStatus=Reached，throwValue=null → REACHED_NOT_TRIGGERED
@Test public void allFiveCategoriesAreDeclared()
    // assertEquals(5, FailureCategory.values().length) + 逐个断言名字
    // 这条把"枚举齐全"从人的记忆变成编译期之外的运行期断言

// —— 优先级：一个 result 可能同时满足多条规则，顺序必须固定 ——
@Test public void timeoutWinsOverRuntimeException()
    // throwValue=TestTimedOutException 且 resultStatus=Reached → TIMEOUT（不是 REACHED_NOT_TRIGGERED）
@Test public void exceptionWinsOverNotReached()
    // throwValue=IllegalStateException 且 resultStatus=NotReached → RUNTIME_EXCEPTION

// —— score：[0,1]、单调、类内有区分度 ——
@Test public void scoreIsAlwaysWithinUnitInterval()
    // 5 类 × distance ∈ {null, 0.0, 0.5, 1.0} 全组合，断言 0.0 ≤ score ≤ 1.0
@Test public void scoreIncreasesWithClosenessToSuccess()
    // 同一 distance=0.5 下：COMPILE_ERROR < RUNTIME_EXCEPTION < TARGET_UNREACHED
    //                    < TIMEOUT < REACHED_NOT_TRIGGERED
@Test public void scoreIncreasesWithDistanceScoreWithinOneCategory()
    // REACHED_NOT_TRIGGERED，distance 0.0 vs 1.0 → 后者 score 严格更大
    // 没有类内区分度的话，Top-k 检索在同一 band 里全是并列，"Top"无从谈起
@Test public void aNullDistanceScoreIsTreatedAsZeroNotAsNaN()
    // seed=null（或 distanceScore=null）时 score 必须是确定值，不得是 NaN
    // NaN 会让所有比较为假，band 计算静默返回垃圾

// —— Review Focus 5：缺信号的组合不得 NPE ——
@Test public void seedWithoutInvokeResultDoesNotThrow()
    // diagnose(new Seed(), null, null) → 必须返回一个 diagnosis，类别为 TARGET_UNREACHED
    //（有 seed 说明构造成功，但一次都没执行到 → 没到达目标）
    // constraints 传 null 也不得 NPE
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FailureDiagnoserTest`
Expected: 编译失败，`package com.magneto.feedback does not exist`。

- [ ] **Step 3: 实现三个类**

`FailureCategory`：5 个常量 + `baseScore()`（`switch` 返回上述 5 个常量值）。javadoc 逐条写明每个类别对应的**可观测信号**（不是凭空的语义）：

| 类别 | 观测信号（来自 `fuzzing()` / `invokeMethod()`） |
|---|---|
| `COMPILE_ERROR` | `parseSeed` 返回 null（L398-400 的 else）→ seed 与 result 双双为 null。SPEC2 的"生成的种子编译不过"在本工具里的可观测形态就是**种子构造不出来** |
| `RUNTIME_EXCEPTION` | `result.getThrowValue() != null` 且不是 `TestTimedOutException` |
| `TIMEOUT` | `result.getThrowValue() instanceof TestTimedOutException`（`invokeMethod` L928-930 设置的正是它） |
| `TARGET_UNREACHED` | `result.getResultStatus() == NotReached`（`afterInvokeMethod` L960-964 用 stateSet 判定） |
| `REACHED_NOT_TRIGGERED` | `resultStatus == Reached` 而 `validateInvokeResult` 判失败 —— 到达了漏洞方法但没触发条件 |

⚠️ **`TIMEOUT` 在 60 s 预算下可能一次都观测不到，这不是缺陷，但必须事先说出来**：单次 invoke 的超时是 `FuzzRunner.TIME_OUT = 90000L` ms（`TimeUnit.MILLISECONDS`），而 B4 消融的**逐步** fuzz 预算是 60000 ms。预算检查发生在种子之间（L411 的 `while`），所以单次 invoke 确实能跑到 90 s 才被 `MethodInvokeWrapper` 掐断 —— 但只有在某次 invoke 真的超过 90 s 时才会产生 `TestTimedOutException`。因此 `TIMEOUT` 类别很可能在 30 个 rep 里计数为 0。**Task 13 的报告必须按类别列出触发数的分布**（而不是只给总数），否则"5 类枚举齐全"与"实际只观测到 3 类"之间的差距会被藏起来。类别齐全是**代码**要求（验收第 1 条），观测齐全不是 —— 这两件事不能混为一谈。

**判定顺序必须是 TIMEOUT → RUNTIME_EXCEPTION → （result 为 null 时）COMPILE_ERROR / TARGET_UNREACHED → REACHED_NOT_TRIGGERED**，因为一个 result 可以同时带 throwValue 和 Reached。顺序写死在 `diagnose` 里并由 Step 1 的两个优先级测试钉住。

`score` 公式（确定、可测、类内有区分度）：
```
distance = (seed == null || seed.getDistanceScore() == null) ? 0.0 : clamp01(seed.getDistanceScore())
score    = clamp01( 0.7 × category.baseScore() + 0.3 × distance )
```
`clamp01(x) = Math.min(1.0, Math.max(0.0, x))`。选 0.7/0.3 的理由写进 javadoc：类别是主导信号（跨类别不可比，检索时先按类别过滤），distance 只提供类内排序；权重必须让类别间距（最小 0.7×0.15=0.105）在 distance 满量程（0.3）下仍可被区分 —— 而它确实会重叠，所以**检索一律先按类别过滤，score 只在同类内排序**，重叠不构成问题。这句话必须写在 `ExperienceStore.retrieveTopK` 的 javadoc 里（Task 4）。

`errorMessage`：`result == null || result.getThrowValue() == null ? "" : throwValue.toString()`，**截断到 400 字符**（JSONL 一行不能被一个巨型堆栈撑爆；截断处追加 `"…"`）。
`uncoveredPathHint`：不是真的路径分析（那是 §1 非目标之外的新工作量），而是把**已有信号**摘要成一行：`"distance=<d>, seedScore=<s>, status=<Reached|NotReached|no-seed>"`。`seed == null` 时为 `"seed-not-constructed"`。javadoc 必须明说这是信号摘要而非路径覆盖，免得下一个人把它当覆盖率用。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FailureDiagnoserTest`
Expected: PASS，13/13（**≥12，满足验收第 1 条**）。

- [ ] **Step 5: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/feedback/FailureCategory.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/FailureDiagnosis.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/FailureDiagnoser.java \
        Magneto/magneto-engine/src/test/java/com/magneto/feedback/FailureDiagnoserTest.java
git commit -m "feat(B4): classify a failed fuzz step into five observable failure categories"
```

---

## Task 4: `ExperienceRecord` + `ExperienceStore`（≥8 单测）

**Files:**
- Create: `…/feedback/ExperienceRecord.java`
- Create: `…/feedback/ExperienceStore.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/feedback/ExperienceStoreTest.java`

**Interfaces:**
- Consumes: `FailureCategory`、`FailureDiagnoser.BAND_WIDTH`（Task 3）；`cn.hutool.core.io.FileUtil`、`cn.hutool.json.JSONUtil`（与 `StepRecord` / `ProjectionStepLog` 同一套 JSON 工具，避免引第二个 JSON 库）；`com.magneto.config.GlobalConfiguration.OUTPUT_DIR`。
- Produces:
  - `ExperienceRecord(String caseId, int step, FailureCategory category, double score, List<String> constraints, String outcome)` + 六个 getter + `String toJsonLine()` + `static ExperienceRecord fromJsonLine(String line)`（解析失败返回 `null`，不抛）
  - `ExperienceStore(File file)`；`static File defaultFile(File outputDir, String configuredPath)`
  - `void record(ExperienceRecord r)`（写失败只 `log.warn`）
  - `List<ExperienceRecord> retrieveTopK(FailureCategory c, double scoreBand, int k)`
  - `static double bandOf(double score)`
  - `int size()`（已加载的记录数；供测试与报告用）
  - `static ExperienceStore.OUTCOME_SUCCESS = "SUCCESS"` / `OUTCOME_FAILURE = "FAILURE"` / `FILE_NAME = "experience-store.jsonl"`

- [ ] **Step 1: 写失败测试 —— 10 个 `@Test`**

用 JUnit 的 `TemporaryFolder` rule 作 store 目录（**不要**写进仓库或 `/tmp` 固定名，测试必须可并行、可重跑）。

```java
@Test public void anEmptyStoreReturnsAnEmptyListWithoutThrowing()
    // 验收第 3 条点名的用例：文件不存在 → retrieveTopK 返回 isEmpty()，不抛异常
    // 这是闭环第一次运行时必然遇到的状态；抛异常就等于"闭环永远起不来"
@Test public void aRecordedEntryIsRetrievableByCategoryAndBand()
    // record(caseId="CVE-X", step=2, REACHED_NOT_TRIGGERED, 0.85, ["a"], SUCCESS)
    // retrieveTopK(REACHED_NOT_TRIGGERED, bandOf(0.85), 3) → 1 条，字段逐个相等
@Test public void retrievalFiltersByCategory()
    // 同类别同 band 各 1 条 + 另一类别 1 条 → 只返回同类别那条
@Test public void retrievalFiltersByScoreBand()
    // 同类别，score 0.10 与 0.90 → bandOf 不同 → 各查各的，互不返回
@Test public void topKLimitsTheResultSize()
    // 同类别同 band 写 5 条，k=3 → 返回 3 条
@Test public void topKOrdersByScoreDescending()
    // 同类别同 band，score 0.81/0.85/0.83 → 返回顺序 0.85, 0.83, 0.81
    //（band 宽 0.2，三者同 band；"Top"必须有确定的排序，否则 k 截断掉的是随机三条）
@Test public void recordsSurviveAReopenOfTheSameFile()
    // 写 2 条 → new ExperienceStore(同一 file) → size()==2 且可检索
    // JSONL 的意义就在跨构造持久；只在内存里存的话本类没有存在价值
@Test public void aTruncatedLastLineIsSkippedRatherThanFatal()
    // Review Focus 2：手工写一行合法 JSON + 一行被截断的 `{"case_id":"X","ste`
    // → retrieveTopK 返回那 1 条合法的，不抛异常
    // 硬 timeout 是在 kill 语义下生效的，半行 JSON 是真实会发生的产物
@Test public void anUnwritableFileDoesNotPropagateTheFailure()
    // Review Focus 1：store 指向一个不可写路径（如一个已存在的**目录**）
    // → record() 不抛（只 warn），retrieveTopK 仍返回空列表
    // 埋点失败绝不能杀死 fuzz 主流程——ProjectionStepLog.append 的同一纪律
@Test public void bandOfMapsScoresToFiveFixedBands()
    // bandOf(0.0)=0.0, bandOf(0.19)=0.0, bandOf(0.2)=0.2, bandOf(0.85)=0.8, bandOf(1.0)=0.8
    // 1.0 必须 clamp 到最后一个 band 0.8，否则会造出一个空的第六 band
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ExperienceStoreTest`
Expected: 编译失败，`cannot find symbol: class ExperienceStore`。

- [ ] **Step 3: 实现两个类**

`ExperienceRecord.toJsonLine()`：照 `StepRecord` 的写法 —— `JSONConfig.create().setIgnoreNullValue(false)`，字段名 snake_case（`case_id` / `step` / `category` / `score` / `constraints` / `outcome`），字段集恒定。`fromJsonLine(String)`：整段 `try { … } catch (Throwable t) { return null; }`，任何解析异常都返回 `null`（这是 Step 1 第 8 个测试要求的语义）。

`ExperienceStore`：
- 构造时**不**读文件（惰性）：`retrieveTopK` 才读，因为一个 rep 内会多次检索，而记录是边跑边追加的，构造期快照会漏掉本轮新写的经验。
- 复用 `ProjectionStepLog` 的 `TRUNCATED_THIS_RUN` 守卫模式：`private static final Set<File> TRUNCATED_THIS_RUN = Collections.newSetFromMap(new ConcurrentHashMap<>());`，构造时 `if (TRUNCATED_THIS_RUN.add(file.getAbsoluteFile())) FileUtil.del(file);`。理由与 `ProjectionStepLog.java:21-25` 的注释同源 —— `StepFuzzRunner` 每链构造一次，"构造即截断"会擦掉前一条链的经验；而同一 JVM 内只清一次，既避免同目录重跑翻倍，又不丢本轮记录。
- `record`：`synchronized`，`FileUtil.appendString(r.toJsonLine() + System.lineSeparator(), file, UTF_8)`，整体 `try/catch(Throwable)` → `log.warn("ExperienceStoreWriteError: {}", t.toString())`。
- `retrieveTopK(c, band, k)`：`k <= 0` → 返回 `Collections.emptyList()`；文件不存在 → 同样返回空列表；逐行 `fromJsonLine`，`null` 的行**跳过**；过滤 `category == c && score >= band && score < band + BAND_WIDTH`；按 `score` 降序、并列时按读入顺序升序（`List` 稳定排序即可）；`subList(0, min(k, size))` 后**复制成新的 `ArrayList`** 返回（不要返回 subList 视图，它持有整个 backing list）。整段 `try/catch(Throwable)` → warn + 返回空列表。
- `bandOf(score)`：`Math.min(0.8, Math.max(0.0, Math.floor(clamp01(score) / BAND_WIDTH) * BAND_WIDTH))`。
- `defaultFile(outputDir, configuredPath)`：`configuredPath` 非空白 → `FileUtil.file(configuredPath)`（绝对或相对都按 `FileUtil` 语义）；否则 `FileUtil.file(outputDir, FILE_NAME)`。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ExperienceStoreTest`
Expected: PASS，10/10（**≥8，满足验收第 3 条**）。

- [ ] **Step 5: 跑 `ProjectionStepLogTest` 确认守卫模式无回归**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ProjectionStepLogTest`
Expected: PASS。两个类各自持有**独立**的 `TRUNCATED_THIS_RUN`（不共享静态集合）—— 共享会让"某文件已被 step log 清过"错误地免除 store 的清理。

- [ ] **Step 6: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/feedback/ExperienceRecord.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/ExperienceStore.java \
        Magneto/magneto-engine/src/test/java/com/magneto/feedback/ExperienceStoreTest.java
git commit -m "feat(B4): persist step-level experience as JSONL and retrieve it by category and score band"
```

---

## Task 5: `ConstraintRefiner`（只增不剪，单次 ≤5 条，≥8 单测）

**Files:**
- Create: `…/feedback/ConstraintRefiner.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/feedback/ConstraintRefinerTest.java`

**Interfaces:**
- Consumes: `FailureDiagnosis`、`FailureCategory`（Task 3）。
- Produces:
  - `ConstraintRefiner(int maxNewConstraints)`（`<= 0` 时 clamp 到 1；javadoc 注明 SPEC2 §3.4 的默认是 5）
  - `List<String> refine(List<String> oldConstraints, FailureDiagnosis d, String execTrace)` —— 返回**合并后**的新列表（`old` 原样在前 + 至多 `maxNewConstraints` 条新增在后）；**永不修改入参列表**
  - `static ConstraintRefiner.DEFAULT_MAX = 5`

- [ ] **Step 1: 写失败测试 —— 9 个 `@Test`**

```java
@Test public void nothingIsEverRemovedOrReordered()
    // 验收第 2 条的"只增不剪"：refine(["a","b"], d, t) 的前两个元素必须**逐个相等**于 "a","b"
    // 断言 subList(0,2).equals(List.of("a","b"))，而不只是断言 size 变大
@Test public void theInputListIsNotMutated()
    // 传一个 ArrayList，refine 之后断言它仍是 ["a","b"]
    // 就地 add 会让调用方的 constraints 变量被静默改写，第二次重试就在改过的列表上再改
@Test public void atMostFiveNewConstraintsByDefault()
    // 5 类各跑一次，断言 result.size() - old.size() <= 5
@Test public void theCapFollowsTheConstructorArgument()
    // new ConstraintRefiner(2) → 新增 ≤2 条
    // 只测默认 5 的话，把 maxNewConstraints 硬编码成 5 的实现也能全绿
@Test public void aNullOldListIsTreatedAsEmpty()
    // refine(null, d, t) → 返回只含新增项的列表，不 NPE
    // 真实调用点会传 null：full 臂关掉注入时 constraints 就是 null（StepFuzzRunner L199）
@Test public void everyCategoryProducesAtLeastOneHint()
    // 5 类各断言新增 ≥1 条 —— 一个对某类别沉默的 refiner 等于该类别的重试白跑一趟
@Test public void hintsAreGuidanceNotCopyableValues()
    // 关键设计断言：新增的每条都**不得**形如 `field = <literal>` / `setX("...")`。
    // 用正则扫描：不含 '=' 后跟引号或数字字面量，不含 "setValue"/"=\""。
    // 为什么值得一条测试：D3/D4 的机制发现是——注入**可复制的运行时取值**会让模型
    // 逐字抄进种子，抹掉 fuzzer 的可变异入口（`the gpt answer` 里含 `<n>` 占位符的比例
    // off 35.0% → full 10.6%）。B4 的 refiner 是这条教训的落地点：给提示，不给取值。
@Test public void theRuntimeExceptionHintNamesTheObservedThrowable()
    // d.errorMessage = "java.lang.IllegalStateException: boom"
    // → 新增提示里含 "IllegalStateException"（execTrace/errorMessage 不是摆设，要真的用上）
@Test public void refiningTwiceWithTheSameDiagnosisDoesNotDuplicateTheSameHint()
    // refine 的输出再喂回 refine（同类别同 diagnosis）→ 第二次不得新增与第一次**完全相同**的字符串
    // 定长 k=3 下同一个失败会连续诊断三次；不去重的话 prompt 里会出现三行一模一样的约束，
    // 纯烧 token 且挤掉真正的新信息
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ConstraintRefinerTest`
Expected: 编译失败，`cannot find symbol: class ConstraintRefiner`。

- [ ] **Step 3: 实现 `ConstraintRefiner`**

内部结构：一个 `private static final Map<FailureCategory, List<String>> BASE_HINTS`，每类 2—3 条**英文提示**（与 `PromptGenerator` L91-95 既有约束文本同语言，prompt 里混语言会削弱指令效力）。文本要求：全部是"该怎么做"的指导，**不含任何具体取值**。每类的第一条固定，其余按 `execTrace` / `errorMessage` 里能提取到的信息追加（如异常简单类名）。

`refine` 的实现要点：
- `old == null` → 视为 `Collections.emptyList()`；结果用 `new ArrayList<>(old)` 起手（这一步就保证了"不改入参"和"原样在前"）。
- 新增项来自 `BASE_HINTS.get(d.getCategory())`，**跳过已在 `old` 或已在本轮新增里出现过的字符串**（`LinkedHashSet` 去重，保持顺序），最多取 `maxNewConstraints` 条。
- `RUNTIME_EXCEPTION` 分支：从 `d.getErrorMessage()` 用 `indexOf(':')` 取异常类简单名（`lastIndexOf('.') + 1` 去包名），拼进一条提示；`errorMessage` 为空则退回通用提示。
- **不得出现**任何名为 `support` / `confidence` / `prune` / `evict` 的字段、方法或局部变量（验收第 2 条是字面要求，Task 9 的变异 M4 与 Task 13 的结构断言都会去查）。javadoc 里引用 SPEC2 §1 非目标"约束净化（支持度剪枝）顺延 1 月"，说明为什么这里刻意没有支持度概念。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ConstraintRefinerTest`
Expected: PASS，9/9（**≥8，满足验收第 2 条**）。

- [ ] **Step 5: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/feedback/ConstraintRefiner.java \
        Magneto/magneto-engine/src/test/java/com/magneto/feedback/ConstraintRefinerTest.java
git commit -m "feat(B4): refine constraints additively, emitting hints rather than copyable values"
```

---

## Task 6: `FeedbackTriggerLog` + `FeedbackState`（≥6 单测）

**Files:**
- Create: `…/feedback/FeedbackTriggerLog.java`
- Create: `…/feedback/FeedbackState.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/feedback/FeedbackTriggerLogTest.java`

**Interfaces:**
- Consumes: `FailureCategory`（Task 3）；`FileUtil`、`GlobalConfiguration.OUTPUT_DIR`。
- Produces:
  - `FeedbackTriggerLog(File outputDir, boolean enabled)`；`static FeedbackTriggerLog.FILE_NAME = "feedback-trigger-count.txt"`
  - `void onTrigger(String caseId, int step, FailureCategory category, int retries, boolean flipped)` —— 追加**一行**，制表符分隔五列：`caseId  step  category  retries  flipped`
  - `File getFile()`
  - `FeedbackState`：可变 holder，字段 `boolean triggered` / `int retries` / `FailureCategory lastCategory` / `boolean flipped`，各配 getter/setter，外加 `void reset()`
- 供 Task 13 消费的行格式（**这是报告的数据源，格式一旦定下不得随意改**）：
  - 触发次数 = 行数；翻转次数 = 第 5 列为 `true` 的行数。

- [ ] **Step 1: 写失败测试 —— 7 个 `@Test`**

```java
@Test public void aDisabledLogWritesNothingAndReturnsNullFile()
    // new FeedbackTriggerLog(dir, false) → getFile()==null，onTrigger 不建文件
    // k=0 臂必须一个字节都不产生，否则"与基线等价"的证据里会多出文件
@Test public void oneTriggerAppendsExactlyOneLine()
    // 两次 onTrigger → 文件恰好 2 行（不是 1 行也不是 4 行）
@Test public void theLineCarriesAllFiveTabSeparatedColumns()
    // onTrigger("CVE-X", 2, REACHED_NOT_TRIGGERED, 3, true)
    // → split("\t") 长度 5，逐个等于 "CVE-X","2","REACHED_NOT_TRIGGERED","3","true"
@Test public void aReopenInTheSameJvmDoesNotDoubleTruncate()
    // 复用 ProjectionStepLog 的守卫语义：同一 outputDir 构造两次、各 onTrigger 一次 → 2 行
    // StepFuzzRunner 每条链构造一次，"构造即截断"会擦掉前一条链的触发记录，
    // 而触发计数正是验收第 7 条与措辞闸门（第 10 条）的唯一数据源
@Test public void anUnwritableDirectoryDoesNotPropagateTheFailure()
    // Review Focus 1：outputDir 指向一个**文件**而非目录 → onTrigger 不抛（只 warn）
@Test public void aNullCategoryIsWrittenAsTheLiteralNull()
    // onTrigger(..., null, 0, false) → 第 3 列为 "null"，不得抛 NPE
    // 诊断器理论上不会返回 null 类别，但埋点不能因为上游意外就崩掉主流程
@Test public void feedbackStateStartsUntouchedAndResetsClean()
    // 新 FeedbackState：triggered=false, retries=0, lastCategory=null, flipped=false
    // 设过值再 reset() → 回到上述初值
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FeedbackTriggerLogTest`
Expected: 编译失败，`cannot find symbol: class FeedbackTriggerLog`。

- [ ] **Step 3: 实现两个类**

`FeedbackTriggerLog` 直接照 `ProjectionStepLog` 的结构写（`enabled` 短路、`TRUNCATED_THIS_RUN` 守卫、`synchronized appendString`、`catch(Throwable)` + warn）。差异只有两点：行内容是五列 TSV 而非 JSON；文件名是 `feedback-trigger-count.txt`。javadoc 里注明"行数即触发次数，是区分『闭环无效果』与『闭环根本没跑起来』的唯一信号 —— SPEC2 §3.3 记录了阶段 A 的 `REACHABILITY OBLIGATION` 提示因被聚合字段掩盖而**一次都没输出过**，那次消融因此测的是一个残缺的 prompt"。

`FeedbackState` 是纯数据类，无逻辑，Lombok `@Getter @Setter` 与 `StepRecord` 一致；`reset()` 手写。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FeedbackTriggerLogTest`
Expected: PASS，7/7。

- [ ] **Step 5: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/feedback/FeedbackTriggerLog.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/FeedbackState.java \
        Magneto/magneto-engine/src/test/java/com/magneto/feedback/FeedbackTriggerLogTest.java
git commit -m "feat(B4): count feedback triggers on disk, so 'no effect' and 'never ran' stay distinguishable"
```

---

## Task 7: `StepRecord` 扩 3 个 `feedback_*` 字段

**Files:**
- Modify: `…/staticanalysis/projection/StepRecord.java`
- Test: `…/src/test/java/com/magneto/staticanalysis/projection/StepRecordTest.java`

**Interfaces:**
- Consumes: `FailureCategory`（Task 3）。
- Produces:
  - `StepRecord.setFeedbackTriggered(boolean)` / `isFeedbackTriggered()`
  - `StepRecord.setFeedbackRetries(int)` / `getFeedbackRetries()`
  - `StepRecord.setFeedbackCategory(FailureCategory)` / `getFeedbackCategory()`
  - `toJsonLine()` 新增三个 key：`feedback_triggered` / `feedback_retries` / `feedback_category`（后者未触发时为 JSON `null`，**不得省略**）

- [ ] **Step 1: 先改既有测试，让它 RED**

`StepRecordTest.emitsExactlyTheFieldsSpecifiedByTheSpec` 断言的是**精确字段集**（`assertEquals(expected, json.keySet())`），所以加字段必然让它失败 —— 这正是 TDD 想要的入口，不要去放宽那条断言。改法：

```java
Set<String> expected = new HashSet<>(Arrays.asList(
        "chain_id", "vul_name", "step", "kind", "breakpoint", "fuzz_skipped",
        "trial_result", "upgraded", "step_time_ms", "llm_calls", "complexity", "branch",
        // SPEC2 §3.5：阶段 A 的 12 个字段之上恰好新增 3 个，不多不少。
        // 多一个字段就会让 steps.csv 的列集漂移，而聚合器与 cmh_analysis.py 按名取列。
        "feedback_triggered", "feedback_retries", "feedback_category"));
```
并把该测试的断言消息改成 `"埋点字段集必须与 SPEC2 §3.5 完全一致（12 + 3）"`。

再加 4 个新 `@Test`：
```java
@Test public void anUntouchedStepReportsFeedbackAsZeroAndNull()
    // 不 set 任何 feedback 字段 → feedback_triggered=false, feedback_retries=0,
    // feedback_category 这个 key **存在**且值为 null
    // k=0 臂的每一步都是这个形态；key 缺失会让 CSV 汇总静默少一列
@Test public void aTriggeredStepCarriesItsRetriesAndLastCategory()
    // set(true) / set(3) / set(REACHED_NOT_TRIGGERED) → 三列逐个相等，类别序列化成枚举名
@Test public void feedbackFieldsDoNotDisturbTheStageAFields()
    // 设过 feedback 字段后，重读 12 个旧字段仍与 record() 里的值一致
    // 防的是"加字段时手滑改错 key 名"这类静默破坏
@Test public void theRecordIsStillASingleLine()
    // 复用既有的 oneLinePerRecordWithNoEmbeddedNewline 断言，但作用在带 feedback 字段的记录上
    // category 或 errorMessage 若混进换行，按行汇总就废了
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=StepRecordTest`
Expected: FAIL —— `cannot find symbol: method setFeedbackTriggered`（新增的 4 个测试编译失败），且 `emitsExactlyTheFieldsSpecifiedByTheSpec` 若已能编译则断言失败。**两种失败都算 RED**，但要读清是哪一种。

- [ ] **Step 3: 实现三个字段**

`StepRecord.java`：加 3 个私有字段（`boolean feedbackTriggered` / `int feedbackRetries` / `FailureCategory feedbackCategory`，各带引用 SPEC2 §3.5 的 javadoc）；`toJsonLine()` 末尾按顺序追加
```java
json.set("feedback_triggered", feedbackTriggered);
json.set("feedback_retries", feedbackRetries);
json.set("feedback_category", feedbackCategory == null ? null : feedbackCategory.name());
```
`kind` 字段已有 `kind == null ? null : kind.name()` 的先例（L55），照抄该模式。`JSON_CONFIG` 的 `ignoreNullValue(false)` 保证 null 也成列。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=StepRecordTest`
Expected: PASS，10/10（原 6 + 新 4）。

- [ ] **Step 5: 确认聚合器不受影响**

Run: `bash scripts/tests/test_aggregator_sources.sh && bash scripts/tests/run_all.sh`
Expected: 两者末行均为通过。`aggregate_projection_results.py` 的权威源是 `run.log`，jsonl 只是回退；但 `steps.csv` 的列集会随字段增加而变宽，这一步是去证明没有哪个脚本按固定列数读它。**若真有脚本按列序号读 steps.csv，本步骤会暴露它，修脚本而不是回退字段。**

- [ ] **Step 6: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/staticanalysis/projection/StepRecord.java \
        Magneto/magneto-engine/src/test/java/com/magneto/staticanalysis/projection/StepRecordTest.java
git commit -m "feat(B4): record per-step feedback activity in the existing instrumentation"
```

---

## Task 8: `FeedbackRetryLoop` —— 定长重试的全部控制流

这是 B4 的核心。刻意做成**泛型**（`<T>` = 一次 fuzz 尝试的返回类型），使 `com.magneto.feedback` 不 import `FuzzResult` / `Context` / `Pair`，从而能在没有 Soot、没有 classloader、没有 Spring 的情况下单测整条重试路径。

**Files:**
- Create: `…/feedback/AttemptOutcome.java`
- Create: `…/feedback/FuzzAttempt.java`
- Create: `…/feedback/FeedbackRetryLoop.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/feedback/FeedbackRetryLoopTest.java`

**Interfaces:**
- Consumes: `FailureDiagnoser`（Task 3）、`ConstraintRefiner`（Task 5）、`ExperienceStore` / `ExperienceRecord`（Task 4）、`FeedbackTriggerLog` / `FeedbackState`（Task 6）、`Seed` / `InvokeMethodResult`。
- Produces:
  - `AttemptOutcome<T>(T result, Seed lastSeed, InvokeMethodResult lastInvokeResult)` + 三个 getter；`result == null` 表示这次尝试失败
  - `interface FuzzAttempt<T> { AttemptOutcome<T> run(List<String> constraints) throws Exception; }`
  - `FeedbackRetryLoop(int maxRetries, int experienceK, FailureDiagnoser diagnoser, ConstraintRefiner refiner, ExperienceStore store, FeedbackTriggerLog triggerLog)`
  - `<T> T retry(List<String> initialConstraints, String caseId, int step, AttemptOutcome<T> baselineOutcome, FeedbackState state, FuzzAttempt<T> attempt) throws Exception`
    —— 返回成功的 `T`，或 `null`；`state` 被就地填写（triggered / retries / lastCategory / flipped）

- [ ] **Step 1: 写失败测试 —— 11 个 `@Test`（本任务即验收第 6 条的"≥6 个单测"主体）**

测试用 `AttemptOutcome<String>`，`T = String`：成功就是某个非 null 字符串，失败就是 `null`。`FuzzAttempt` 用一个记录调用次数与所用约束的**手写脚本化 double**（不用 Mockito：需要断言"第 n 次收到了什么约束"，手写 double 更直白，也避免 mock 掩盖真实行为）。

```java
@Test public void maxRetriesZeroShortCircuitsBeforeAnyDiagnosis()
    // 最重要的短路测试：new FeedbackRetryLoop(0, …).retry(…) →
    //   返回 null；diagnose 调用次数 0；refine 调用次数 0；attempt.run 调用次数 0；
    //   triggerLog 一行都没写；state.triggered == false
    // 这就是 k=0 臂"与 f18be25f 逐字节等价"的**进程内**证据：闭环连诊断都没启动，
    // 自然不可能生成任何新 prompt
@Test public void aNegativeMaxRetriesBehavesExactlyLikeZero()
    // Review Focus 3：new FeedbackRetryLoop(-5, …) 与 0 的观测行为完全一致
@Test public void itStopsAsSoonAsAnAttemptSucceeds()
    // 脚本：第 1 次失败、第 2 次成功 → 返回第 2 次的结果，attempt.run 恰好 2 次，
    // state.retries == 2，state.flipped == true
@Test public void itGivesUpAfterExactlyMaxRetriesAttempts()
    // 全失败、maxRetries=3 → attempt.run 恰好 3 次（不是 4 次、不是 2 次），返回 null，
    // state.retries == 3，state.flipped == false
@Test public void itReturnsTheVeryObjectTheAttemptProduced()
    // 验收第 4 条的核心：用 assertSame 断言返回值与 double 里那个成功对象是**同一个引用**
    // 这证明闭环没有对结果做任何再校验、再包装、再判定——
    // "什么算成功"只由 attempt 内部（即 fuzzing() → validateInvokeResult）决定
@Test public void eachRetrySeesConstraintsThatOnlyGrow()
    // 记录每次 attempt.run 收到的约束列表；断言后一次的前缀等于前一次
    //（只增不剪在**运行时**的表现，Task 5 只在单元层面测过）
@Test public void eachRetrySeesAtMostMaxNewConstraints()
    // maxNewConstraints=5 时，相邻两次约束数之差 ≤5
@Test public void oneTriggerWritesExactlyOneLineCarryingTheFinalOutcome()
    // 3 次重试全失败 → triggerLog 恰好 1 行，第 5 列 flipped=false
    // 再跑一个第 2 次成功的场景 → 1 行，flipped=true
    // "每次进入重试分支追加一行"（SPEC2 §3.5）：是每次**进入分支**一行，不是每次重试一行
@Test public void experienceIsRecordedOncePerRetryAttempt()
    // 3 次重试 → store.size() == 3，且第 3 条的 outcome 是末次尝试的结果
    //（SPEC2 §3.3 的 record 在循环体内，每轮一条）
@Test public void retrievedExperienceIsPassedToTheRefinerBeforeTheNextAttempt()
    // 预先往 store 里塞同类别同 band 的 2 条；断言 refiner 收到的 hints 参数含这 2 条的约束
    // 这条钉住"检索"不是装饰：如果 retrieveTopK 的结果被算出来又丢掉，前面的测试全都不会发现
@Test public void anAttemptThatThrowsPropagatesRatherThanBeingSwallowed()
    // attempt.run 抛 IOException → retry 也抛 IOException，state.triggered 仍为 true
    // 为什么**不**吞掉：StepFuzzRunner L177-184 对单次合成的异常有专门的兜底注释，
    // 说明"异常冒泡会 break 整条链"是已知陷阱。但那里兜底是为了"本该验证的步骤被静默跳过"；
    // 这里若吞掉异常并把结果当成"又一次失败"，就会把一个真实的工具故障
    // 记成"闭环无效"，污染验收第 10 条的措辞判定。宁可让这一轮 failed，
    // 也不要一个说谎的阴性结论。
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FeedbackRetryLoopTest`
Expected: 编译失败，`cannot find symbol: class FeedbackRetryLoop`。

- [ ] **Step 3: 实现三个类**

`AttemptOutcome<T>`：不可变，三个 final 字段 + getter。加一个静态工厂 `static <T> AttemptOutcome<T> failure(Seed s, InvokeMethodResult r)` 与 `static <T> AttemptOutcome<T> success(T result, Seed s, InvokeMethodResult r)`，让调用点自解释。

`FuzzAttempt<T>`：单方法函数式接口。

`FeedbackRetryLoop.retry` 的控制流（**这是 SPEC2 §3.3 伪代码的直译，逐行对应**）：
```
if (maxRetries <= 0) return null;                       // 整段短路，k=0 时一个副作用都没有
T result = baselineOutcome.getResult();                  // 调用方已经把基线尝试的结果传进来
if (result != null) return result;                       // 基线就成功了，不进闭环
Seed seed = baselineOutcome.getLastSeed();
InvokeMethodResult invoke = baselineOutcome.getLastInvokeResult();
List<String> constraints = initialConstraints;
state.setTriggered(true);
triggerLog 的行要等循环结束才知道 flipped，所以先攒着
for (int r = 1; r <= maxRetries && result == null; r++) {
    FailureDiagnosis d = diagnoser.diagnose(seed, invoke, constraints);
    state.setRetries(r);
    state.setLastCategory(d.getCategory());
    List<ExperienceRecord> hints = store.retrieveTopK(d.getCategory(),
                                                      ExperienceStore.bandOf(d.getScore()), experienceK);
    constraints = refiner.refine(withHints(constraints, hints), d, execTraceOf(invoke));
    AttemptOutcome<T> outcome = attempt.run(constraints);
    result = outcome.getResult();
    seed = outcome.getLastSeed();
    invoke = outcome.getLastInvokeResult();
    store.record(new ExperienceRecord(caseId, step, d.getCategory(), d.getScore(),
                                      constraints, result != null ? OUTCOME_SUCCESS : OUTCOME_FAILURE));
}
state.setFlipped(result != null);
triggerLog.onTrigger(caseId, step, state.getLastCategory(), state.getRetries(), state.isFlipped());
return result;
```
两个私有 helper：
- `withHints(constraints, hints)`：把检索到的经验记录的 `constraints` 展平、按 `LinkedHashSet` 去重后**追加**到 `constraints` 之后（同样只增不剪）。上限仍由 `refiner` 的 cap 管，这里不再设第二个上限 —— 两个上限会让"≤5 条"的验收变得说不清是哪个在起作用。
- `execTraceOf(invoke)`：`invoke == null ? "seed-not-constructed" : String.valueOf(invoke)`（`InvokeMethodResult.toString()` 已含 resultStatus / throwValue / returnValue）。

**触发计数的行只在循环结束后写一次**（Step 1 的第 8 个测试钉住）。`maxRetries <= 0` 时**不写**任何行、不动 `state`（第 1 个测试钉住）。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FeedbackRetryLoopTest`
Expected: PASS，11/11。

- [ ] **Step 5: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/feedback/AttemptOutcome.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/FuzzAttempt.java \
        Magneto/magneto-engine/src/main/java/com/magneto/feedback/FeedbackRetryLoop.java \
        Magneto/magneto-engine/src/test/java/com/magneto/feedback/FeedbackRetryLoopTest.java
git commit -m "feat(B4): run a fixed-length diagnose-refine-retrieve-retry loop that never redefines success"
```

---

## Task 9: 把闭环挂进 `StepFuzzRunner`

**Files:**
- Modify: `Magneto/magneto-engine/src/main/java/com/magneto/fuzz/runner/StepFuzzRunner.java`
- Test: `Magneto/magneto-engine/src/test/java/com/magneto/fuzz/runner/StepFuzzRunnerFeedbackWiringTest.java`

**Interfaces:**
- Consumes: Task 1—8 的全部产出；`StepFuzzRunner.fuzzing(...)`（L383 的 8 参重载）、`CONFIG_PROPERTY`（静态字段，L122 已在用）、`GlobalConfiguration.OUTPUT_DIR`（L126 已在用）。
- Produces:
  - `protected final boolean feedbackActive`（构造时从 `CONFIG_PROPERTY.getFeedbackMaxRetries() > 0` 求得）
  - `protected Seed lastFuzzSeed` / `protected InvokeMethodResult lastInvokeResult`（`fuzzing()` 在 `feedbackActive` 时写入的诊断信号）
  - `protected FeedbackRetryLoop feedbackLoop()`（惰性构造并缓存的访问器；**名字统一为 `feedbackLoop()`**，Step 3(c) 按此调用）
  - `protected boolean feedbackEligible(boolean projectionActive, StepProjection p, boolean promoted)`
  - `protected AttemptOutcome<Pair<FuzzResult, Context>> captureOutcome(Pair<FuzzResult, Context> result)`（把 `fuzzing()` 的返回值连同刚捕获的信号包成 `AttemptOutcome`）

- [ ] **Step 1: 写失败测试 —— 4 个 `@Test`，钉住"接线"而非"闭环逻辑"**

闭环逻辑已在 Task 8 被 11 个测试覆盖；本任务要测的是**接线是否正确**，即 `StepFuzzRunner` 有没有在正确的条件下把控制权交出去、有没有把状态写回埋点。`StepFuzzRunner` 的构造函数要 `ProjectContext`，起真上下文成本极高，所以测试**只针对抽出来的两个纯函数式 helper**：

```java
@Test public void feedbackIsInactiveWhenMaxRetriesIsZero()
    // 用一个只覆写构造路径的最小子类，断言 feedbackMaxRetries=0 → feedbackActive == false
@Test public void feedbackIsOnlyEligibleOnBreakpointStepsOfAnActiveProjection()
    // 断言 eligibility 谓词：
    //   projectionActive=false（off / classify 模式）        → false
    //   projection=null                                      → false
    //   projection.isBreakpoint()=false 且未被 promote        → false
    //   projection.isBreakpoint()=true                       → true
    //   projection.isBreakpoint()=false 但 promotedSteps 含 i → true
    // 把它抽成 protected boolean feedbackEligible(boolean projectionActive, StepProjection p,
    //                                              boolean promoted) 才能这样测
@Test public void aCapturedOutcomeCarriesTheSignalsFuzzingWouldOtherwiseDiscard()
    // captureOutcome(null) 在 lastFuzzSeed/lastInvokeResult 已设的情况下，
    // 返回的 AttemptOutcome 里两个信号与设进去的**同一引用**
    // 这条钉住 §3.2 里 diagnose(seed, result, …) 的两个参数真的有来源：
    // fuzzing() 现在返回 null 就把 seed 和 invokeResult 全丢了（L462/L464），
    // 不捕获的话 Task 3 的诊断器永远只能收到 (null, null) → 一律 COMPILE_ERROR
@Test public void feedbackStateIsCopiedIntoTheStepRecord()
    // 给定一个填好的 FeedbackState，断言写进 StepRecord 的三个字段一一对应；
    // 未触发时 feedback_category 必须是 null 而不是 "null" 字符串
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=StepFuzzRunnerFeedbackWiringTest`
Expected: 编译失败，`cannot find symbol: variable feedbackActive` / `method feedbackEligible`。

- [ ] **Step 3: 实现接线（4 处改动，都要最小化）**

**(a) 捕获诊断信号。** `fuzzing()`（L383 重载）内：
- L398 之后、`if (initSeed != null)` 之前：`if (feedbackActive) { lastFuzzSeed = initSeed; lastInvokeResult = null; }` —— `initSeed == null` 时这就是 `COMPILE_ERROR` 的信号组合。
- L436 之后（即 `invokeMethodResult != null` 已确定）、L438 之前：`if (feedbackActive) { lastFuzzSeed = subSeed; lastInvokeResult = invokeMethodResult; }` —— 每次尝试都覆盖，循环结束后留下的就是**末次**信号，正是 §3.3 里 `lastResult` 的语义。
- 两处都用 `if (feedbackActive)` 包住：k=0 时这两行不执行，`fuzzing()` 的行为与 `f18be25f` 完全一致（写一个私有字段本身不影响 prompt，但门控让"逐字节等价"的论证不必去讨论字段写的可观测性）。

**(b) eligibility 谓词。** 新增
```java
protected boolean feedbackEligible(boolean projectionActive, StepProjection p, boolean promoted) {
    return feedbackActive && projectionActive && p != null && (p.isBreakpoint() || promoted);
}
```
**为什么门控在"投影激活的断点步骤"上（这是一条裁定，必须写进 commit message 与 RESULTS.md）**：SPEC2 §3.3 的伪代码挂在"断点步骤 i"下，而"断点"是投影概念 —— `off` 模式下 `projection == null`，根本不存在断点步骤。验收第 5 条也明确写"⚠️ 不得测 `off` 臂——`off` 根本不进投影/反馈路径"。若不加这个门控，`off` 臂的每个步骤都会进重试循环，那句话就成了假的，而且 B2/B3 的 `off` 臂基线可比性会被 B4 破坏。门控条件与 L224-225 埋点里 `breakpoint` 的算法**逐字一致**（`projection != null && (projection.isBreakpoint() || promotedSteps.contains(i))`），避免出现"埋点说是断点、闭环说不是"的第二套定义。

**(c) 挂载重试。** 在 L216（`if (stepFuzzResult == null) { … }` 块的右花括号）**之前**、L215 的 `while` 循环之后插入：
```java
if (stepFuzzResult == null && feedbackEligible(projectionActive, projection, promotedSteps.contains(i))) {
    FeedbackState fbState = new FeedbackState();
    solver.setFeedbackScope(true);
    try {
        stepFuzzResult = feedbackLoop().retry(
                constraints, vulName, i, captureOutcome(null), fbState,
                refined -> this.fuzzing(fuzzAnalysis, solver, fuzzContext, targetMethodCall,
                                        triggeredMethodCall, abstractMethodPrompt, refined, budget));
    } finally {
        solver.setFeedbackScope(false);
    }
    feedbackStateForRecord = fbState;   // 供 (d) 使用
}
```
`solver.setFeedbackScope(true/false)` 的 try/finally 是关键：**重试期间 `fuzzing()` 发出的每一个真实请求都算反馈成本**，包括那次"带着精炼约束重新问一遍种子"的请求。它不是 Diagnoser/Refiner 发出的，但它是闭环引起的；若不归到反馈口径，k=3 臂的 `llm-calls.txt` 就会大于 k=0 臂，两臂成本比较重新变成阶段 A bug #7（两臂口径不同 → 跨臂比较无意义）。`finally` 必须复位，否则同一 `solver` 后续步骤的所有请求都会被误记成反馈。

`feedbackLoop()` 惰性构造并缓存在一个字段上（`ExperienceStore` / `FeedbackTriggerLog` / `ConstraintRefiner` 都是每 run 一份，不能每步新建 —— 每步新建 `ExperienceStore` 会触发 Task 4 的截断守卫逻辑反复走，且丢掉本轮已积累的经验）。`ExperienceStore` 的文件用 `ExperienceStore.defaultFile(GlobalConfiguration.OUTPUT_DIR, CONFIG_PROPERTY.getFeedbackStorePath())`。

**(d) 埋点扩字段。** L218-245 的 `if (projectionActive)` 块内，在 `record.setBranch(...)` 之后加：
```java
record.setFeedbackTriggered(feedbackStateForRecord != null && feedbackStateForRecord.isTriggered());
record.setFeedbackRetries(feedbackStateForRecord == null ? 0 : feedbackStateForRecord.getRetries());
record.setFeedbackCategory(feedbackStateForRecord == null ? null : feedbackStateForRecord.getLastCategory());
```
`feedbackStateForRecord` 是每轮步骤循环开头声明的局部变量（与 L167-170 的 `fuzzSkipped` / `upgraded` / `trialResult` / `stepFuzzResult` 同一处），初值 `null`。

**(e) `StepRecord.llm_calls` 的口径注记。** L230 的 `record.setLlmCalls(solver.getAskCount() - llmCallsBefore)` **不改**：它继续度量"这一步一共问了几次 LLM"，k=3 时含重试请求。在 L230 上方加一行注释指明：成本口径请看 `output/llm-calls.txt` 与 `output/feedback-llm-calls.txt`（两者互斥），`llm_calls` 是步骤活动量、不是成本。不写这行注释，Task 13 的报告读者会把两个数当成一回事。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=StepFuzzRunnerFeedbackWiringTest`
Expected: PASS，4/4。

- [ ] **Step 5: 跑 magneto-engine 全量测试**

Run: `cd Magneto && mvn -q -pl magneto-engine test`
Expected: BUILD SUCCESS，0 failures / 0 errors。**必须在净开发窗口内跑**（§3.6）；跑之前用 `pgrep -af batch_runner` 确认没有批次在跑。这一步同时是验收第 11 条的前半句。记录测试总数（应为 158 + B4 新增 ≥34）。

- [ ] **Step 6: 打包并核对 jar**

Run: `cd Magneto && mvn -q -pl magneto-engine -am package -DskipTests && sha256sum magneto-engine/target/magneto-engine-1.0.jar`
Expected: BUILD SUCCESS，打印出 sha256（记进 ledger；Task 11/12 要用同一个 jar，且 `batch_runner.sh` 会冻结它）。
⚠️ Maven **原地覆盖** `target/magneto-engine-1.0.jar`（§3.6）。Task 11 与 Task 12 之间**不得**再执行 `mvn package`，否则跨批次静默换 jar。

- [ ] **Step 7: Commit**

```bash
git add Magneto/magneto-engine/src/main/java/com/magneto/fuzz/runner/StepFuzzRunner.java \
        Magneto/magneto-engine/src/test/java/com/magneto/fuzz/runner/StepFuzzRunnerFeedbackWiringTest.java
git commit -m "feat(B4): wire the feedback loop into breakpoint steps only, leaving k=0 byte-identical"
```

---

## Task 10: 变异测试（验收第 6 条：≥2 次故意变异均被捕获）

阶段 A 的 9 次变异有 2 次首轮未捕获、各暴露一个真实缺口；B3 的变异测试抓到 3 个会**静默说谎**的缺陷（表格显示的 `dₖ` 与算 `D` 用的差值各算一遍、"案例数必须为 3"的校验删掉也全绿、基线与当前共用撞预算阈值）。本任务安排 **4 次**变异，每次都要求先看到"变异后测试变红"，否则说明该变异点没有测试覆盖 —— 那就是一个真实缺口，补测试而不是放弃变异。

**Files:**
- Modify（临时，逐次还原）: `GPTSolver.java`、`FeedbackRetryLoop.java`、`ConstraintRefiner.java`、`StepFuzzRunner.java`
- Test: 不新建；本任务是对既有测试的**强度检验**

**Interfaces:**
- Consumes: Task 1—9 的全部测试。
- Produces: ledger 里的 4 条变异记录（变异点 / 预期捕获它的测试名 / 实际变红的测试数 / 结论）。

- [ ] **Step 1: 建立基线 —— 确认全绿**

Run: `cd Magneto && mvn -q -pl magneto-engine test 2>&1 | tail -20`
Expected: BUILD SUCCESS，0 failures。**先有绿的基线，"变红"才有意义。**

- [ ] **Step 2: 变异 M1 —— 把成本计数器的互斥性打破**

改 `LlmCallLedger.recordRealRequest`：把三元表达式改成**两个计数器都自增**（`TOTAL_ASK_COUNT.incrementAndGet(); TOTAL_FEEDBACK_ASK_COUNT.incrementAndGet();` 之前保留原逻辑的 shape）。这模拟"反馈请求混进了 `llm-calls.txt`"，即验收第 8 条禁止的重复计数。
Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=LlmCallLedgerTest 2>&1 | tail -25`
Expected: FAIL，`aFeedbackRequestIsCountedOnlyByTheFeedbackCounter` 变红（它断言了两口径之和 == 3，重复计数会得到 5）。
还原：`git checkout -- Magneto/magneto-engine/src/main/java/com/magneto/gpt/LlmCallLedger.java`，重跑确认回到 GREEN。

- [ ] **Step 3: 变异 M2 —— 把 k=0 的短路拿掉**

改 `FeedbackRetryLoop.retry`：把 `if (maxRetries <= 0) return null;` 改成 `if (maxRetries < 0) return null;`。这模拟"k=0 时闭环仍然启动"，会让 k=0 臂产生额外 prompt 与触发行，直接推翻验收第 5 条。
Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=FeedbackRetryLoopTest 2>&1 | tail -25`
Expected: FAIL，`maxRetriesZeroShortCircuitsBeforeAnyDiagnosis` 变红。
⚠️ 若**只有**那一个测试变红，说明"k=0 不产生副作用"这件事只有一处防线。此时**追加**一个变异 M2b：把 `for (int r = 1; r <= maxRetries …)` 改成 `r = 0`，确认 `itGivesUpAfterExactlyMaxRetriesAttempts` 也变红（off-by-one 是定长循环最典型的缺陷）。把 M2b 的结果一并记进 ledger。
还原并重跑确认 GREEN。

- [ ] **Step 4: 变异 M3 —— 让 refiner 剪掉一条旧约束**

改 `ConstraintRefiner.refine`：把 `new ArrayList<>(old)` 起手改成 `new ArrayList<>(old.subList(0, Math.max(0, old.size() - 1)))`（丢掉最后一条）。这模拟"约束净化"偷偷溜进 B4 —— 而它是 §1 明确的非目标，且验收第 2 条字面要求"只增不剪"。
Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=ConstraintRefinerTest,FeedbackRetryLoopTest 2>&1 | tail -25`
Expected: FAIL，`nothingIsEverRemovedOrReordered` 变红；`eachRetrySeesConstraintsThatOnlyGrow` **也**应变红（运行时层面的第二道防线）。
若第二个没变红，说明 Task 8 的那个测试用的是"前缀相等"的弱断言而 fixture 恰好只有 1 条约束 —— 补 fixture 到 ≥2 条，让它真的能捕获。
还原并重跑确认 GREEN。

- [ ] **Step 5: 变异 M4 —— 把 eligibility 门控放宽到所有模式**

改 `StepFuzzRunner.feedbackEligible`：删掉 `projectionActive &&` 这一项。这模拟"off 臂也进反馈路径"，正是验收第 5 条那句 ⚠️ 警告要防的事（拿 off 臂做 diff 恒真、毫无意义），而且会破坏 B2/B3 的 off 臂可比性。
Run: `cd Magneto && mvn -q -pl magneto-engine test -Dtest=StepFuzzRunnerFeedbackWiringTest 2>&1 | tail -25`
Expected: FAIL，`feedbackIsOnlyEligibleOnBreakpointStepsOfAnActiveProjection` 变红（它的第一个 case 就是 `projectionActive=false → false`）。
还原并重跑确认 GREEN。

- [ ] **Step 6: 结构断言 —— 代码里不得出现支持度/剪枝概念**

验收第 2 条是**字面**要求（"代码中不得出现支持度/剪枝字段"），用 grep 机械地查，而不是靠人读。
Run:
```bash
grep -rniE "support|prune|prun|evict|confidence" \
  Magneto/magneto-engine/src/main/java/com/magneto/feedback/ && echo "❌ 出现了被禁概念" || echo "✅ 无支持度/剪枝字段"
```
Expected: `✅ 无支持度/剪枝字段`（grep 无匹配 → 退出码非 0 → 走 `||` 分支）。
⚠️ **负向断言的空过陷阱**：阶段 B 已五次栽在"文件不存在或匹配到免责注记里的被禁措辞，导致负向断言空过"。所以本步骤必须**先**确认目录存在且非空：
```bash
n=$(find Magneto/magneto-engine/src/main/java/com/magneto/feedback -name '*.java' | wc -l)
[ "$n" -ge 6 ] || { echo "❌ feedback 包只有 $n 个文件，断言无意义"; exit 1; }
```
SPEC2 §3.2 列了 6 个类，加上本计划新增的 5 个协作类共 11 个 —— 用 `>= 6` 作下界，既挡住"目录不存在"，又不因后续增类而脆。
把这两条 grep 断言**写进 `scripts/tests/test_feedback_analysis.sh`**（Task 13 建），使其进入 `run_all.sh` 的常驻回归，而不是只在本任务跑一次。

- [ ] **Step 7: 把 4 次变异的结果写进 ledger**

每次一行：`Mutation M<n>: <变异点> → <预期捕获的测试> 变红 <k> 个 — <结论>`。若有任何一次变异**没有**被捕获，那不是"变异选得不好"，而是一个真实缺口：补测试直到它变红，再记 ledger。**本任务完成的判据是 4 次变异全部被捕获，不是 4 次变异全部执行过。**

- [ ] **Step 8: 确认工作区干净且全绿**

Run: `cd Magneto && git status --porcelain && mvn -q -pl magneto-engine test 2>&1 | tail -5`
Expected: `git status` 输出为空（所有变异都已还原，无残留改动）；BUILD SUCCESS。
**这一步不可省**：变异测试最大的风险是把某个变异留在树里提交上去。

---

## Task 11: 端到端验证 —— prompt 快照 diff、触发计数、独立计数（验收第 5 / 7 / 8 条）

一个任务里跑三次真实运行，因为它们共享同一套准备（jar 冻结、凭证注入、案例选择），而三条验收标准恰好各由其中一次运行的产物回答。

**Files:**
- Create: `scripts/tests/test_prompt_snapshot.sh`（把 diff 判据变成可重跑的脚本）
- Create: `experiments/dec-feedback/snapshot/`（证据目录）
- Modify: `scripts/clean_run_dir.sh`（若 `prompts/` 需要特殊处理，见 Step 6）

**Interfaces:**
- Consumes: Task 9 Step 6 打出的 jar（sha256 记在 ledger）；`f18be25f`；`dataset/dataset_v1.csv`。
- Produces:
  - `experiments/dec-feedback/snapshot/baseline-f18be25f/<case>/prompts/`（基线快照）
  - `experiments/dec-feedback/snapshot/current-k0/<case>/prompts/`（当前 jar，k=0）
  - `experiments/dec-feedback/snapshot/current-k3/<case>/{prompts,output/feedback-trigger-count.txt,output/feedback-llm-calls.txt,output/llm-calls.txt}`
  - `scripts/tests/test_prompt_snapshot.sh`（常驻回归）

- [ ] **Step 1: 选案例 —— 必须选**会失败**的案例，不能沿用 D3 的五个**

用 `dataset/budget3.txt` 的三个案例（与 D4 同一批）：
```
OmegaTester__CVE-2020-13973
RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408
elasticsearch-maven-plugin__CVE-2018-1002201
```
**为什么不选 D3 的五个**：`base-starter__CVE-2022-45688` 与 `bean-query__CVE-2019-10086` 在 D3 里两臂都是 **100% 走通**（天花板）。闭环只在断点步骤**失败**时才触发，天花板案例的触发次数恒为 0 —— 拿它们做消融，得到的必然是"机制未生效"，而那是案例选错，不是闭环无效。D4 的数据给出了正向证据：`elasticsearch` 的 `full` 臂在两个预算下 **22/22 轮钉在 ss=1**，`RuoYi` 两臂全部 `L=3/ss=1`，`OmegaTester` 全部 `ss≤2`（链长 4—5）—— 三个案例**每一轮的每个断点步骤都必然失败**，触发计数一定 ≥1。
把这条选择理由写进 `experiments/dec-feedback/RESULTS.md`（Task 13），因为"为什么是这三个案例"是评审必问的问题。

- [ ] **Step 2: 建 `f18be25f` 的 dump-only 基线 jar**

```bash
rm -rf /tmp/mag-f18be25f && mkdir -p /tmp/mag-f18be25f
git archive f18be25f | tar -x -C /tmp/mag-f18be25f
```
然后**只**把 Task 1 的 prompt 落盘补丁应用到这份源码上（`GPTSolver.dumpPromptIfEnabled` + 在 `generate` 之后调用它）。**不得**带入任何 feedback 代码 —— 这份 jar 的作用是代表"`f18be25f` 的 prompt 集合"，任何行为改动都会让 diff 失去意义。落盘是纯观测：它只在 `Boolean.getBoolean("magneto.prompt.dump")` 为真时写文件，不改 prompt 内容、不改控制流。

```bash
cd /tmp/mag-f18be25f/Magneto && mvn -q -pl magneto-engine -am package -DskipTests
sha256sum magneto-engine/target/magneto-engine-1.0.jar   # 记进 ledger 与 MANIFEST
```
磁盘核算：这份构树约 205 MB（与主树 `target/` 同量级），当前可用 11 GB，跑完 Task 11 立即 `rm -rf /tmp/mag-f18be25f` 释放。
⚠️ 用 `git archive` 而不是 `git worktree add`：worktree 会在主仓库的 `.git/worktrees/` 留下注册项，而这是一次性的构建；archive 出来的树是自包含的，删掉即净。

- [ ] **Step 3: 跑三次单 rep 运行（同一案例、同一 `full` 模式、60 s 预算）**

只对 **`elasticsearch-maven-plugin__CVE-2018-1002201`** 做快照对比（一个案例足以回答"prompt 集合是否改变"，三个案例只是把机时与花费乘三；`run_projection_experiment.sh` 的 `--reps 1`）。凭证从 `/root/.magneto/gpt.env` 注入，**不得**写进任何受版本控制的文件。

| # | jar | mode | 关键开关 | 目的 |
|---|---|---|---|---|
| A | `f18be25f` + dump 补丁 | `full` | `--dump-prompts --reps 1 --fuzz-time 60000 --chains 1` | 基线 prompt 集合 |
| B | Task 9 的 jar | `full` | 同上，**不传**任何 `--feedback-*` | k=0（默认关闭）的 prompt 集合 |
| C | Task 9 的 jar | `full` | 同上 + `--feedback-retries 3 --dump-prompts` | 触发计数 / 独立计数 / 反馈 prompt |

三次都通过 `run_projection_experiment.sh` 跑，产物落在 `experiments/dec-feedback/snapshot/{baseline-f18be25f,current-k0,current-k3}/`。每次跑完记 `exit-status`（必须 0）、墙钟、`output/llm-calls.txt` 与 `output/feedback-llm-calls.txt` 的值。

- [ ] **Step 4: 判定验收第 5 条 —— prompt 集合 diff**

```bash
diff <(ls experiments/dec-feedback/snapshot/baseline-f18be25f/*/output/prompts/ | sort) \
     <(ls experiments/dec-feedback/snapshot/current-k0/*/output/prompts/ | sort)
```
Expected: **无输出**（diff 为空）。文件名是 `sha256(prompt)` 前 16 位，所以"文件名集合相等"蕴含"prompt 内容集合相等"。

⚠️ **这条 diff 有可能因为 B4 之外的原因非空，必须事先想清楚怎么判读**：`PromptGenerator` L200-202 的 `renderWithRuntimeValues` 用 `fuzzContext.getLatestContext().getParamsValue()` 渲染约束，而 paramsValue 取决于 fuzzing 的随机过程（`RandomUtil.randomChoose` L105 选 testcase、`Mutator.mutateSeed` 变异），**RNG 未播种**（§1 非目标）。所以同一个 jar 连跑两次，prompt 集合也可能不同。判读规则（**必须写进 RESULTS.md**）：
1. 先跑一次 **B′ = 与 B 完全相同的第二次运行**（同 jar、同开关）。若 `diff(B, B′)` 已非空，则**同 jar 的运行间噪声**就足以解释 `diff(A, B)`，此时验收第 5 条不能由这条 diff 判定，改由 Step 5 的进程内证据 + 代码审查判定，并把 B/B′ 的差异条数如实报出来。
2. 若 `diff(B, B′)` 为空而 `diff(A, B)` 非空，那是**真实的 B4 引入的差异**，必须逐条查明并修复，不得含糊过去。
3. 无论哪种情况，都要把非空 diff 的**具体条目**贴进 RESULTS.md，而不是只写"存在差异"。

- [ ] **Step 5: 判定验收第 5 条的进程内证据（不依赖 RNG 的那一半）**

Task 8 的 `maxRetriesZeroShortCircuitsBeforeAnyDiagnosis` 与 Task 9 的 `feedbackIsInactiveWhenMaxRetriesIsZero` 已经在进程内证明：k=0 时闭环**连诊断都没启动**，`attempt.run` 调用次数为 0，触发日志一行不写。加上 Step 4 的代码审查（`git diff f18be25f..HEAD -- Magneto/magneto-engine/src/main/java/com/magneto/fuzz/runner/StepFuzzRunner.java` 逐行确认所有新增代码都在 `feedbackActive` / `feedbackEligible` 门控之内），这构成验收第 5 条的**主要**证据；Step 4 的运行级 diff 是佐证。这个主次关系要写清楚 —— 运行级 diff 受 RNG 影响，进程内证据不受。

Run: `git diff f18be25f..HEAD --stat -- Magneto/magneto-engine/src/main/java/com/magneto/fuzz/runner/StepFuzzRunner.java`
把 diff 全文读一遍，逐条确认：L136-216 之间**没有**任何在无门控情况下改变 `constraints`、`budget`、`solver` 调用序列的改动。

- [ ] **Step 6: 判定验收第 7 条（触发计数 ≥1）与第 8 条（独立计数、无重复）**

```bash
# 第 7 条：人为构造必然失败的断点步骤 —— elasticsearch 的 full 臂在 D4 里 22/22 轮卡在 ss=1，
# 即步骤 2 之后必然失败，无需额外"构造"，这就是天然必然失败的断点步骤
wc -l < experiments/dec-feedback/snapshot/current-k3/*/output/feedback-trigger-count.txt
cat      experiments/dec-feedback/snapshot/current-k3/*/output/feedback-trigger-count.txt
```
Expected: 行数 **≥1**，且五列格式正确（`caseId  step  category  retries  flipped`）。
```bash
# 第 8 条：两个计数文件都存在且后者 >0
for f in llm-calls.txt feedback-llm-calls.txt feedback-cache-hits.txt; do
  p=$(ls experiments/dec-feedback/snapshot/current-k3/*/output/$f 2>/dev/null)
  [ -n "$p" ] && echo "$f = $(cat "$p" | tr '\n' ' ')" || echo "❌ $f 不存在"
done
```
Expected: `feedback-llm-calls.txt` **> 0**；`llm-calls.txt` 存在且 ≥0。
**无重复计数的判据**（不是靠读代码，是靠数据）：`llm-calls.txt + feedback-llm-calls.txt` 必须等于该 rep 的 `steps.csv` 里 `llm_calls` 列之和。三者对不上就说明有请求没被任何计数器捕获，或被两个都捕获。把这三个数写进 RESULTS.md。
再核对 k=0 那次运行（B）：`feedback-llm-calls.txt` 必须为 **0**，且 `feedback-trigger-count.txt` **不存在**（Task 6 的 disabled 分支不建文件）。若它存在但为空，说明门控漏了 —— 修，不要改判据。

- [ ] **Step 7: 把 diff 判据固化成常驻测试**

`scripts/tests/test_prompt_snapshot.sh`：自带 fixture（两个临时目录，各放几个假 prompt 文件），断言比较脚本的逻辑 —— 包括 Step 4 的判读规则 1（同 jar 两次运行的噪声必须被识别出来并报出条数）。**不要**让这个测试去跑 JVM（那会让 `run_all.sh` 从秒级变成小时级）；它测的是判据本身。

- [ ] **Step 8: 清理与记录**

```bash
rm -rf /tmp/mag-f18be25f          # 释放 ~205 MB
du -sh experiments/dec-feedback/snapshot/
```
把三份运行的 sha256、墙钟、`exit-status`、三个计数值、diff 结论写进 ledger，并在 `experiments/dec-feedback/` 下建 `MANIFEST`（照 `dec-budget/MANIFEST` 的格式：jar_sha256 / source_jar_sha256 / git_head）。
⚠️ 运行会改写 `Magneto/groundtruth/` 下的 pom（B3 踩过）。跑完立即 `git status --porcelain Magneto/groundtruth/`，若有改动 `git checkout -- Magneto/groundtruth/` 还原，并确认还原后的版本号与提交值一致。

- [ ] **Step 9: Commit**

```bash
git add scripts/tests/test_prompt_snapshot.sh experiments/dec-feedback/MANIFEST
git commit -m "test(B4): pin the prompt-set equivalence claim, and record what the three runs showed"
```

---

## Task 12: 消融批跑（3 案例 × 2 臂 × 5 轮 @60 s = 30 rep）

**Files:**
- Modify: `scripts/make_screen_queue.py`（`ARM_SPECS` 加两个臂）
- Modify: `scripts/clean_run_dir.sh`（仅在需要时，见 Step 5）
- Test: `scripts/tests/test_queue_feedback_arms.sh`
- Create: `dataset/feedback3.txt`、`experiments/dec-feedback.json`（矩阵，入版本控制）、`experiments/queue-b4.tsv`（执行指令，**不入库**）

**Interfaces:**
- Consumes: `run_projection_experiment.sh --feedback-retries`（Task 2）、`batch_runner.sh`、`aggregate_projection_results.py`。
- Produces:
  - `ARM_SPECS["fb-k0"] = {"mode": "full", "tag": "fb-k0", "no_inject": False, "feedback_retries": 0}`
  - `ARM_SPECS["fb-k3"] = {"mode": "full", "tag": "fb-k3", "no_inject": False, "feedback_retries": 3}`
  - 既有四个臂的 spec 各加 `"feedback_retries": None`（None = 不传该开关，properties 与今天字节一致）
  - 矩阵每 rep 多一个键 `"feedback_retries"`
  - `experiments/dec-feedback/tree/<pair_id>/<arm>/rep<k>/{summary.json,steps.csv,chains.csv,output/…}`

- [ ] **Step 1: 写失败测试 —— 队列生成器的新臂**

`scripts/tests/test_queue_feedback_arms.sh`，照既有 bash 测试骨架。必测 7 项：
1. `--arms fb-k0,fb-k3` 生成的队列里，`fb-k3` 的命令行含 `--feedback-retries 3`，`fb-k0` 的含 `--feedback-retries 0`；
2. `fb-k0` 与 `fb-k3` 的 `--mode` 都是 `full`、`--tag` 分别等于臂名（`tree/<pair>/<arm>` 布局成立的前提）；
3. 矩阵 JSON 里每个 rep 都有 `feedback_retries` 键，值与臂一致；
4. 既有臂（`off`/`full`/`full-noinject`）的命令行**不含** `--feedback-retries`（回归守卫：给老臂加上这个开关会改变 B2/B3 产物的 properties，破坏可复现性）；
5. `--fuzz-time` 仍强制 ≥60000（`MIN_FUZZ_TIME` 的既有守卫不被新臂绕过）；
6. rep_id 格式为 `<pair_id>--<arm>--r<k>`，且 `pair_id` 含 `__` 时不会被误切分（B3 踩过：`OmegaTester__CVE-2020-13973` 用 `split("__",1)` 会在错误边界断开）；
7. 生成 3 案例 × 2 臂 × 5 轮时，队列恰好 **30 行**、矩阵恰好 30 个 rep。

- [ ] **Step 2: 跑测试确认 RED**

Run: `bash scripts/tests/test_queue_feedback_arms.sh`
Expected: FAIL（`fb-k0` 不在 `ARM_SPECS` 里 → 生成器报未知臂）。

- [ ] **Step 3: 实现新臂**

`make_screen_queue.py`：
- `ARM_SPECS` 加两条（见 Interfaces），并给既有四条补 `"feedback_retries": None`。
- `build()` 的 `switch` 构造处（L167-171）加：
  ```python
  if spec.get("feedback_retries") is not None:
      switch.append(f"--feedback-retries {spec['feedback_retries']}")
  ```
  用 `is not None` 而不是真值判断：`fb-k0` 的值是 **0**，`if spec[...]` 会把它当成假而**漏掉开关** —— 那 k=0 臂就变成"没传开关"，虽然行为相同（默认就是 0），但 properties 文件不再显式记录 k=0，溯源链断了一环。**这是一个极易犯且测试第 1 项能捕获的错误。**
- `matrix_reps.append({...})` 里加 `"feedback_retries": spec.get("feedback_retries")`。
- 更新模块 docstring：说明 B4 复用了 B2/B3 的生成器，以及为什么两个新臂的 `mode` 都是 `full`（闭环挂在投影激活的断点步骤上，见 Task 9 Step 3(b) 的裁定）。
- 新增 `--feedback-k` / `--feedback-constraints-max` 透传选项（默认不传），使消融能改 Top-k 而不必改代码。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `bash scripts/tests/test_queue_feedback_arms.sh && bash scripts/tests/run_all.sh`
Expected: 前者全绿；后者末行 `全部通过`。

- [ ] **Step 5: 确认清理脚本会保留新产物**

`clean_run_dir.sh` 只删 `.dummy` 并 gzip `run.log`（L37、L77），`output/` 整个保留，所以 `feedback-trigger-count.txt` / `feedback-llm-calls.txt` / `experience-store.jsonl` / `prompts/` 都会留下。**但 `prompts/` 的体积要核算**：每个 prompt 是若干份源码拼接，量级 5—50 KB；一个 rep 约 10—40 个 prompt → ≤2 MB/rep → 30 rep ≤60 MB。可接受，**不需要**改 `clean_run_dir.sh`。
Run: `du -sh experiments/dec-feedback/snapshot/current-k3/*/output/prompts/ 2>/dev/null`
用 Task 11 那次真实运行的体积 × 30 外推，把算式与结论写进 ledger。**若外推 >1 GB，改为只在 `fb-k3` 臂开 `--dump-prompts`，或不开**（消融分析不需要 prompt 正文，只需要触发计数与翻转数）。

- [ ] **Step 6: 生成队列与矩阵**

```bash
printf '%s\n' OmegaTester__CVE-2020-13973 \
  RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 \
  elasticsearch-maven-plugin__CVE-2018-1002201 > dataset/feedback3.txt
python3 scripts/make_screen_queue.py \
  --screen dataset/feedback3.txt --arms fb-k0,fb-k3 --reps 5 --first-rep 1 \
  --fuzz-time 60000 --chains 1 --retry 1 --timeout 2700 \
  --queue experiments/queue-b4.tsv --matrix experiments/dec-feedback.json \
  --experiment dec-feedback --spec-ref "SPEC2.md §4 B4"
wc -l experiments/queue-b4.tsv     # 必须 30
```
`--chains 1` 与 `--retry 1` 与 D3/D4 一致，使 `fb-k0` 臂与 D3 的 `full` 臂**逐参数可比** —— 这是"k=0 没有让基线漂移"的最强证据，也让 D4 的机制结论可以直接引用。
⚠️ 矩阵入库、队列不入库（B1 起的纪律：队列是从数据集现生成的中间产物，入库就会与生成器漂移）。

- [ ] **Step 7: 跑批前的四项检查**

```bash
pgrep -af batch_runner          # 必须为空：批跑/开发窗口互斥（§3.6）
df -h /root/workspace | tail -1 # 可用 ≥5 GB
bash scripts/llm_balance.sh     # 余额 ≥¥3.5（烧钱闸门阈值）
sha256sum Magneto/magneto-engine/target/magneto-engine-1.0.jar  # 必须等于 Task 9 Step 6 记的值
```
**jar 一致性这一项不可省**：Task 9 之后若有人跑过 `mvn package`，jar 已被原地覆盖，批次会静默换 jar（阶段 A 因此报废过一整批）。`batch_runner.sh --jar` 会冻结副本并在续跑时校验，但**首次**给 `--jar` 之前必须自己核对。

- [ ] **Step 8: 启动批次（后台，硬 timeout 2700 s，烧钱闸门 ¥3.5）**

```bash
source /root/.magneto/gpt.env
nohup bash scripts/batch_runner.sh \
  --queue experiments/queue-b4.tsv --workdir experiments/dec-feedback \
  --jar Magneto/magneto-engine/target/magneto-engine-1.0.jar \
  --timeout 2700 --cost-gate 3.5 --cost-every 10 \
  > experiments/dec-feedback/batch.log 2>&1 &
```
**机时预算核算**（写进 ledger，用于判断是否需要缩减）：以 D4 的实测为基，60 s 预算下每 rep ≈ `analysisTime` + `60 s × 尝试的步骤数`。
- `fb-k0`：OmegaTester ≈ 55+180 = 235 s；RuoYi ≈ 158+120 = 278 s；elasticsearch ≈ 47+240 = 287 s → 5 轮 × 800 s ≈ **4000 s**
- `fb-k3`：每个失败步骤多 3 × 60 s。OmegaTester ≈ 415 s；RuoYi ≈ 458 s；elasticsearch ≈ 647 s → 5 轮 × 1520 s ≈ **7600 s**
- 合计 ≈ **11600 s ≈ 3.2 h**，与 SPEC2 给的 3.5 h 批次预算吻合。
⚠️ 若 elasticsearch 有 2 个以上步骤失败，`fb-k3` 侧会涨到 ~1000 s/rep，总时长逼近 4.5 h。**这仍在可接受范围内**（每 rep 都远低于 2700 s 硬 timeout），不要为此削减轮次 —— 5 轮是验收下限。

- [ ] **Step 9: 批次收尾核验（照 B3 的纪律，逐项做，不抽样）**

```bash
# 1. 30/30 状态
awk -F'\t' 'NR>1{c[$2]++} END{for(k in c) print k, c[k]}' experiments/dec-feedback/status.tsv
#    Expected: ok 30（timeout / oom / failed 都必须为 0；有则逐 rep 查 run.log 定位）
# 2. 每个 rep 的 exit-status 都是 0
find experiments/dec-feedback/tree -name exit-status -exec cat {} \; | sort | uniq -c
# 3. jar sha256 全批一致
find experiments/dec-feedback/tree -name jar-sha256.txt -exec cat {} \; | sort -u
# 4. 无短预算告警、无 ERROR、无 OOM（run.log 已 gzip，必须用 zgrep —— B3 曾因用 grep -rl 而静默得到 0）
zgrep -c "WARNING: --fuzz-time" experiments/dec-feedback/tree/*/*/rep*/run.log.gz
zgrep -lE "OutOfMemoryError|java.lang.Error" experiments/dec-feedback/tree/*/*/rep*/run.log.gz
# 5. 30 个 rep 的 fuzz_time 全部为 60000，无一继承默认 20000（查矩阵，不查日志）
python3 -c "import json;m=json.load(open('experiments/dec-feedback.json'));r=m['reps'] if isinstance(m,dict) else m;print(len(r), set(x['fuzz_time'] for x in r), set(x['feedback_retries'] for x in r))"
# 6. 触发计数与反馈计数在每个 fb-k3 rep 里都存在
for d in experiments/dec-feedback/tree/*/fb-k3/rep*; do
  [ -s "$d/output/feedback-trigger-count.txt" ] || echo "❌ 无触发行: $d"
  [ -f "$d/output/feedback-llm-calls.txt" ]     || echo "❌ 无反馈计数: $d"
done
# 7. 每个 fb-k0 rep 都**不该**有触发计数文件
for d in experiments/dec-feedback/tree/*/fb-k0/rep*; do
  [ -e "$d/output/feedback-trigger-count.txt" ] && echo "❌ k=0 却产生了触发行: $d"
done
```
任何一项不满足 → **不要**继续 Task 13，先定位。一个 `❌ 无触发行` 的 rep 意味着验收第 7 条在该 rep 上不成立，而验收第 10 条的措辞闸门会因此把结论从"阴性"降级成"机制未生效"—— 这是本阶段最贵的一个失效模式。

- [ ] **Step 10: 严格重聚合**

```bash
for arm in fb-k0 fb-k3; do for p in $(cat dataset/feedback3.txt); do
  python3 scripts/aggregate_projection_results.py \
    --mode-dir "experiments/dec-feedback/tree/$p/$arm" --mode "$arm" --reps 5
done; done
```
**不带** `--allow-partial-reps`：批次收尾的严格聚合就是要把"没跑满 5 轮"抓出来（`run_projection_experiment.sh` L182-190 的注释解释了为什么跑批期间必须带、收尾时必须不带）。
Expected: 6 个 mode-dir 各产出 `summary.json`（n=5）与 `steps.csv`。

- [ ] **Step 11: 还原 groundtruth pom 并核对工作区**

```bash
git status --porcelain Magneto/groundtruth/ && git checkout -- Magneto/groundtruth/
git status --porcelain     # 除 experiments/ 与 dataset/feedback3.txt 外应为空
```

- [ ] **Step 12: Commit**

```bash
git add scripts/make_screen_queue.py scripts/tests/test_queue_feedback_arms.sh \
        dataset/feedback3.txt experiments/dec-feedback.json \
        experiments/dec-feedback/MANIFEST experiments/dec-feedback/status.tsv \
        experiments/dec-feedback/cost-ledger.csv
git commit -m "feat(B4): run the k=0 vs k=3 ablation on the three cases that actually fail"
```
（`tree/` 下的原始产物按 B2/B3 的惯例选择性入库：`summary.json` / `steps.csv` / `chains.csv` / 两个计数文件 / `MANIFEST` / `status.tsv` 入库，`run.log.gz` 与 `prompts/` 视体积决定，并把决定写进 `experiments/dec-feedback/INDEX.md`。）

---

## Task 13: 消融分析工具 + `experiments/dec-feedback/RESULTS.md`（验收第 9 / 10 条）

**Files:**
- Create: `scripts/feedback_analysis.py`
- Create: `scripts/tests/test_feedback_analysis.sh`
- Create: `experiments/dec-feedback/{INDEX.md,feedback.json,feedback.md,RESULTS.md}`

**Interfaces:**
- Consumes: `experiments/dec-feedback/tree/<pair>/<arm>/rep<k>/` 下的 `summary.json`、`output/feedback-trigger-count.txt`、`output/llm-calls.txt`、`output/feedback-llm-calls.txt`、`output/feedback-cache-hits.txt`、`output/report.json`；`experiments/dec-feedback.json`（矩阵）。
- Produces:
  - CLI：`--evidence <dir> --arms fb-k0,fb-k3 --reps 5 --out feedback.json --md feedback.md [--expect-cases N] [--expect-arms N]`
  - `feedback.json`：逐 (案例, 臂) 的触发数 / 翻转数 / 三个计数 / `success_step` 分布
  - `feedback.md`：可直接拼进 RESULTS.md 的 Markdown 片段（**禁止手抄数字**，B3 的 PREREG §10 纪律）
  - 硬失败（`FeedbackError`，不产出任何文件）：臂数 ≠2、案例数 ≠ `--expect-cases`、某 rep 缺 `summary.json`、缺计数文件、n ≠ `--reps`

- [ ] **Step 1: 写失败测试 —— `scripts/tests/test_feedback_analysis.sh`（≥18 断言）**

照 `scripts/tests/test_budget_analysis.sh` 的骨架（B3 的 151 断言版本），包括三条已付学费的纪律：
- **致命前置条件**：`feedback_analysis.py` 不存在时 `bad` + `exit 1`。否则所有"期望非零退出"的用例都会因为 python3 打不开文件而**空过为绿**（B3 实测踩过）。
- **行级负向断言**：`nohas` 必须先判文件存在再 grep；判定句的负向断言用 `verdict_lines` 把范围限定在判定行，因为免责注记会**引用**被禁止的措辞（B3 第五次空过事故：整文件 `nohas "显著"` 被"不得做任何显著性声称"这句话自己触发）。
- **独立 oracle**：均值/计数用 `statistics` 或纯 Python 重算一遍，不复用被测代码的函数。

必测组：
1. **措辞闸门（验收第 10 条，最高优先级）**：
   - fixture 触发=0 → `feedback.md` 的判定行**必须**含「机制未生效」，且**不得**含「阴性」；
   - fixture 触发>0 且翻转=0 → 判定行**必须**含「阴性」，且**不得**含「机制未生效」；
   - fixture 触发>0 且翻转>0 → 判定行含翻转数，**两个**禁用措辞都不出现；
   - 三种 fixture 都不得出现方向性措辞（显著优于 / 显著劣于 / 显著提升 / 显著下降）—— 30 rep 分 3 案例、无 RNG 播种（§1 非目标），不构成配对检验，任何显著性声称都是假的。
2. **计数**：触发数 == `feedback-trigger-count.txt` 的行数之和；翻转数 == 第 5 列为 `true` 的行数之和（用 fixture 手工构造，含一行 `flipped=true` 与两行 `false`，断言翻转数 ==1 而不是 3）；**按类别的分布必须列出全部 5 类**，fixture 只出现 2 类时另外 3 类的计数必须是显式的 0 而不是缺失的 key（缺失会让"没观测到"与"没统计"无法区分）。
3. **LLM 三项对比（验收第 9 条第③项）**：输出必须含 k=0 与 k=3 的 `llm-calls.txt` 均值（**已剔除反馈调用**）、k=3 的 `feedback-llm-calls.txt` 均值、以及缓存命中数。断言"剔除反馈调用后的两臂对比"用的确实是 `llm-calls.txt` 而**不是** `llm-calls + feedback-llm-calls`（这正是阶段 A bug #7 的复发点）。
4. **硬失败**：臂数 1 或 3 → 非零退出且点名；某 rep 缺 `summary.json` → 非零退出且点名该 rep 路径；n=4 而 `--reps 5` → 非零退出（不静默用 n=4 出统计）。
5. **不劣化判据（验收第 9 条）**：逐案例比较两臂的 `success_step` 均值与走通比例，输出「不劣化 / 劣化 / 无法判定」三态之一。**不得**输出 p 值或置信区间 —— 5 轮 × 3 案例、无播种，任何区间检验都不具功效（B3 的 D4 已经用 df=2 的 795,878 ms 区间宽度演示过这件事的算术后果）。
6. **结构断言（Task 10 Step 6 移交给本文件常驻）**：`com.magneto.feedback` 下无 `support|prune|evict|confidence`；先断言该目录 ≥6 个 `.java` 文件，否则报"断言无意义"。

- [ ] **Step 2: 跑测试确认 RED**

Run: `bash scripts/tests/test_feedback_analysis.sh`
Expected: FAIL，且**第一条**失败是"`feedback_analysis.py` 存在"（致命前置条件生效，脚本 `exit 1`）。

- [ ] **Step 3: 实现 `feedback_analysis.py`**

stdlib only（与 `cmh_analysis.py` / `budget_analysis.py` 同纪律）。结构：
- 常量：`EXPECTED_ARMS = 2`、`SATURATION_*` 不需要、`VERDICT_NOT_EFFECTIVE = "机制未生效"`、`VERDICT_NEGATIVE = "阴性"`、`NO_SIGNIFICANCE_NOTE`（解释为什么不出 p 值：30 rep / 3 案例 / 无 RNG 播种 → 不构成配对，且 §1 把播种列为非目标）、`CACHE_HIT_NOTE`（Review Focus 4 的披露：缓存命中不是真实请求，故不计入任一计数器；命中数单列）。
- `read_triggers(path) -> list[dict]`：逐行 split `\t`，**列数 ≠5 的行跳过并计数**（跳过的行数必须报出来，不能静默丢），返回 `{case_id, step, category, retries, flipped}`。
- `read_counts(path) -> int`：文件不存在 → 硬失败（不是 0）；内容为空 → 0。
- `cell(rows, arm) -> dict`：逐 (案例, 臂) 汇总 —— 触发数、翻转数、**按 `FailureCategory` 的触发数分布（5 类全列，计数为 0 的也要出现，理由见 Task 3 Step 3 的 ⚠️）**、`llm_calls` 均值 ± SD、`feedback_llm_calls` 均值、缓存命中、`success_step` 分布（复用 `budget_analysis.cell_outcome` 的走通判据 `success_step == chain_len − 1`，**同源**，理由见 `experiments/dec-budget/mechanism.md` 开头那段：`StepFuzzRunner.java:135` 的循环自 i=1 起、L253 是赋值而非自增）。
- `verdict(triggers, flips) -> str`：**三态互斥**，按验收第 10 条实现
  ```
  triggers == 0                    → "机制未生效（触发数为 0，无法区分『无效果』与『没跑起来』）"
  triggers > 0 and flips == 0      → "阴性（闭环确实跑起来了 N 次，但没有一次把失败翻成成功）"
  triggers > 0 and flips > 0       → "翻转 M/N 次（详见逐案例表）"
  ```
  这个函数是验收第 10 条的**唯一**实现处，Step 1 的三组 fixture 直接钉它。
- `render_markdown(...)`：输出主表（逐案例逐臂）+ 三项对比 + 判定句 + 两段免责注记（`NO_SIGNIFICANCE_NOTE`、`CACHE_HIT_NOTE`）。所有数字从 `feedback.json` 走，**不得**在 Markdown 里手写任何数值（PREREG §10 的纪律，B3 已因此避免过一处手抄错误）。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `bash scripts/tests/test_feedback_analysis.sh`
Expected: PASS，≥18 断言全绿。

- [ ] **Step 5: 对真实数据出分析**

```bash
python3 scripts/feedback_analysis.py --evidence experiments/dec-feedback \
  --arms fb-k0,fb-k3 --reps 5 --expect-cases 3 \
  --out experiments/dec-feedback/feedback.json \
  --md  experiments/dec-feedback/feedback.md
cat experiments/dec-feedback/feedback.md
```
Expected: 无异常退出；`feedback.md` 的判定句与 `feedback.json` 的 `triggers` / `flips` 数值自洽。
**读一遍再往下走**：如果判定句是「机制未生效」，说明有 rep 的触发计数为 0，回 Task 12 Step 9 定位，**不要**改判据让它变好看。

- [ ] **Step 6: 写 `experiments/dec-feedback/RESULTS.md`**

照 `experiments/dec-budget/RESULTS.md`（256 行 / 7 节）的结构，7 节：
1. **溯源与质量**：jar sha256（三份运行的 + 批次的）、git HEAD、30/30 状态、0 timeout / 0 oom、墙钟、花费（`cost-ledger.csv`）、磁盘占用、0 短预算告警；`INDEX.md` 与 `MANIFEST` 的关系。
2. **机制描述**：闭环的四个环节各由哪个类实现、成功判据为何只有一处（`validateInvokeResult`）、k=0 短路的进程内证据（引 Task 8/9 的测试名）。
3. **验收第 5 条：prompt 集合等价性** —— 主证据（进程内 + 代码审查）、佐证（运行级 diff）、以及 RNG 未播种导致的运行间噪声的如实披露（Task 11 Step 4 的判读规则 1/2/3，含 B′ 那次运行的差异条数）。
4. **触发与翻转（拼 `feedback.md`）** —— 三项报告要求逐条落实：①触发次数 ②翻转次数 ③剔除反馈调用后的两臂 LLM 对比。**另需按 `FailureCategory` 列出触发数的分布**（Task 3 Step 3 的 ⚠️：`TIMEOUT` 在 60 s 预算下很可能为 0，只给总数会把"5 类枚举齐全"与"实际只观测到 3 类"的差距藏起来）。
5. **不劣化判据** —— 逐案例 `success_step` 分布对照，三态判定，明确写出"不出 p 值"及其算术理由。
6. **措辞合规** —— 引用验收第 10 条，说明本报告用的是哪一句、为什么另一句被 `feedback_analysis.py` 的闸门挡住；把 `verdict()` 的三态贴出来。
7. **声称边界** —— 本阶段能说什么、不能说什么。**必须包含**：定长循环不是 ReAct 编排（§1 非目标）；只增不剪，故"约束膨胀是否有害"未被测量；经验库在单 rep 内积累，跨 rep 不共享（每 rep 独立 OUTPUT_DIR），故"经验复用收益"未被测量；无 RNG 播种，故两臂不是真配对。

- [ ] **Step 7: 逐条核验 11 条验收标准**

写一个一次性的核验脚本（**不入库**，放 `/tmp`），对每条验收标准做**机械**检查，而不是人读一遍就打勾。至少覆盖：
- 第 1 条：`grep -c "@Test" FailureDiagnoserTest.java` ≥12；`FailureCategory.values().length == 5`（由 `allFiveCategoriesAreDeclared` 保证）；
- 第 2 条：`grep -c "@Test" ConstraintRefinerTest.java` ≥8；结构 grep 无 `support|prune|evict|confidence`；
- 第 3 条：`grep -c "@Test" ExperienceStoreTest.java` ≥8；含空库用例（grep 测试方法名）；
- 第 4 条：`grep -rn "validateInvokeResult\|ValidateResult" com/magneto/feedback/` **必须为空**（feedback 包里没有第二套成功判据）；`grep -c "assertSame" FeedbackRetryLoopTest.java` ≥1；
- 第 5 条：引 Task 11 的结论；确认报告里**没有**拿 `off` 臂做 diff（`grep -c "off 臂" RESULTS.md` 的每处出现都必须是那句 ⚠️ 警告本身）；
- 第 6 条：ledger 里 ≥2 条 `Mutation M` 记录，每条都写了"变红 k 个"且 k ≥1；新增单测 ≥6（`FeedbackRetryLoopTest` 11 个已足）；
- 第 7 条：`wc -l` 触发计数文件 ≥1；
- 第 8 条：两个文件都存在、`feedback-llm-calls.txt` > 0、三数相加自洽；
- 第 9 条：`feedback.md` 含三项报告要求；
- 第 10 条：判定句用词与 `triggers`/`flips` 的实际值匹配（正则）；
- 第 11 条：新增单测合计 ≥34（`git diff fd6614dd..HEAD -- '*/src/test/*' | grep -c "^+.*@Test"`），`mvn -pl magneto-engine test` 全绿。
把 11 条的结果（达成 / 未达成 / 按设计留空并披露）逐条写进 SPEC2 §4 B4 的清单，**未达成的一条都不许勾**。

- [ ] **Step 8: 全量测试**

Run: `bash scripts/tests/run_all.sh && cd Magneto && mvn -q -pl magneto-engine test 2>&1 | tail -10`
Expected: bash 侧末行 `全部通过`、失败 0；Java 侧 BUILD SUCCESS、0 failures。记录两者的断言/测试总数进 ledger。

- [ ] **Step 9: Commit**

```bash
git add scripts/feedback_analysis.py scripts/tests/test_feedback_analysis.sh \
        experiments/dec-feedback/RESULTS.md experiments/dec-feedback/INDEX.md \
        experiments/dec-feedback/feedback.json experiments/dec-feedback/feedback.md \
        SPEC2.md
git commit -m "docs(B4): report the feedback ablation, with the wording gate enforced by the tool"
```

---

## Self-Review

**1. Spec coverage —— SPEC2 §4 B4 的 6 项任务与 11 条验收标准逐条对到任务：**

| SPEC2 B4 任务 | 计划任务 |
|---|---|
| 1. prompt 落盘 + `feedback-llm-calls.txt` 独立计数（**先做**） | Task 1（排在第一位，正是为此） |
| 2. `com.magneto.feedback` 六个类 | Task 3（Diagnoser/Diagnosis/Category）、Task 4（Record/Store）、Task 5（Refiner）；SPEC 未列的 5 个协作类见 File Structure |
| 3. `StepFuzzRunner` L208-215 之后接入定长重试 + `StepRecord` 扩 3 字段 | Task 8（控制流）、Task 9（接线）、Task 7（埋点） |
| 4. 四个 `config.feedback-*` 开关（`max-retries` 默认 0） | Task 2 |
| 5. 触发计数埋点 + 故障注入验证 | Task 6（埋点）、Task 11 Step 6（故障注入验证） |
| 6. 闭环开/关消融 ≥3 案例 × 2 臂 × ≥5 轮 @60 s | Task 12 |

| 验收标准 | 计划任务 |
|---|---|
| 1 `FailureDiagnoser` ≥5 类 + ≥12 单测 | Task 3（13 个 `@Test`，含 `allFiveCategoriesAreDeclared`） |
| 2 `ConstraintRefiner` 只增不剪 + ≤5 条 + ≥8 单测 | Task 5（9 个）+ Task 10 Step 6 结构 grep + Task 13 Step 7 机械核验 |
| 3 `ExperienceStore` JSONL + Top-k + ≥8 单测含空库 | Task 4（10 个，第 1 个就是空库） |
| 4 复用 `validateInvokeResult`，未新造成功判据 | Task 8 Step 1 的 `itReturnsTheVeryObjectTheAttemptProduced`（`assertSame`）+ Task 13 Step 7 的"feedback 包里 grep 不到 `ValidateResult`" |
| 5 k=0 时 `full` 臂 prompt 集与 `f18be25f` diff 为空（不得测 off 臂） | Task 11（Step 4 运行级 + Step 5 进程内 + 代码审查）；off 臂不进入由 Task 9 Step 3(b) 的 eligibility 门控保证、Task 10 M4 变异钉住 |
| 6 ≥6 单测 + ≥2 次变异均被捕获 | Task 8（11 个）+ Task 10（4 次变异，含 M2b 共 5 次机会） |
| 7 触发计数 ≥1 | Task 11 Step 6 |
| 8 两个计数文件都存在、后者 >0、无重复计数 | Task 1（构造上互斥）+ Task 11 Step 6（三数相加自洽）+ Task 10 M1 |
| 9 消融：不劣化（全 PASS）+ 三项报告 | Task 12（批跑）+ Task 13（`feedback_analysis.py` 的三态不劣化判定与三项报告） |
| 10 措辞约束（触发=0 → 只能写"机制未生效"） | Task 13 Step 3 的 `verdict()` + Step 1 的三组 fixture |
| 11 新增单测 ≥34 + `mvn -pl magneto-engine test` 全绿 | 分布：Task 1(6) + Task 2(5) + Task 3(13) + Task 4(10) + Task 5(9) + Task 6(7) + Task 7(4) + Task 8(11) + Task 9(4) = **69**，远超 34；全量绿在 Task 9 Step 5 与 Task 13 Step 8 各跑一次 |

**无遗漏。** §3.5 的"两个计数文件（每 rep 一份）"由 Task 6（trigger）与 Task 1（feedback-llm-calls）分别落实；§3.4 的"两臂比较 LLM 成本时须先剔除反馈调用"由 Task 13 Step 1 测试组 3 钉住。

**2. Step scan —— 每个步骤都能让实现者写出恰好一样东西：**
每个测试步骤给了测试名 + 关键断言（不是"写测试"）；每个代码步骤给了确切签名 + 文件 + SPEC 钉死的值（不是函数体）；每个验证步骤给了命令 + 意味通过的输出。三处刻意给了实现自由度并说明理由：Task 2 Step 5（runner 测试的可达性做法，要求实现者先确认再选并写进注释）、Task 5 Step 3（提示文本的具体措辞，只约束"是指导不是取值"）、Task 13 Step 6（RESULTS.md 的行文，只约束 7 节的必含内容）。Task 8 Step 3 给了控制流伪代码，因为它是 SPEC2 §3.3 伪代码的直译，而"触发日志写一次还是每轮写一次""缓存命中算不算反馈请求"这两处若不给就会有两种合理实现。

**3. Type consistency —— 跨任务的签名核对：**
- `FeedbackRetryLoop.retry(...)` 的 6 个参数在 Task 8 定义、Task 9 Step 3(c) 调用：`constraints, vulName, i, captureOutcome(null), fbState, lambda` —— 类型依次为 `List<String>, String, int, AttemptOutcome<Pair<FuzzResult,Context>>, FeedbackState, FuzzAttempt<Pair<FuzzResult,Context>>`，一致。
- `AttemptOutcome` 的泛型参数 `<T>` 在 Task 8 的测试里是 `String`、在 Task 9 里是 `Pair<FuzzResult, Context>` —— 这是刻意的设计，不是不一致。
- `ExperienceStore.bandOf` / `BAND_WIDTH` 在 Task 3 声明 `BAND_WIDTH`、Task 4 实现 `bandOf` 并使用它、Task 8 调用 `bandOf` —— 常量归属在 Task 3（`FailureDiagnoser.BAND_WIDTH`），Task 4 的 `bandOf` 引用它。已在 Task 4 的 Interfaces 里写明 Consumes 关系。
- `FeedbackTriggerLog.onTrigger` 的 5 个参数在 Task 6 定义、Task 8 Step 3 调用 —— 顺序 `(caseId, step, category, retries, flipped)` 一致。
- `LlmCallLedger.recordRealRequest(boolean)` 在 Task 1 定义，由 `GPTSolver.getGPTAnswer` 调用；Task 9 只用 `GPTSolver.setFeedbackScope`，不直接调 ledger —— 无跨任务冲突。`GPTSolver.getTotalAskCount()` 保留为薄委托，`Magneto.java:286` 的既有调用点不必改。
- `StepRecord` 的三个 setter 名（`setFeedbackTriggered` / `setFeedbackRetries` / `setFeedbackCategory`）在 Task 7 定义、Task 9 Step 3(d) 调用 —— 一致。

**4. Review Focus —— 5 条都已把测试加进拥有该代码的任务：**
1（埋点写失败不杀主流程）→ Task 4 `anUnwritableFileDoesNotPropagateTheFailure` + Task 6 `anUnwritableDirectoryDoesNotPropagateTheFailure`；
2（JSONL 半行）→ Task 4 `aTruncatedLastLineIsSkippedRatherThanFatal`；
3（负数/荒谬 retries）→ Task 2 `negativeRetriesAreNormalisedToZero` + Task 8 `aNegativeMaxRetriesBehavesExactlyLikeZero`；
4（prompt 缓存命中）→ Task 1 `promptDumpIsDisabledByDefault` 之外的计数器语义测试 + `getCacheHitCount`/`getFeedbackCacheHitCount` 产出，披露落在 Task 13 的 `CACHE_HIT_NOTE`；
5（null seed / null result 边界）→ Task 3 `aNullDistanceScoreIsTreatedAsZeroNotAsNaN` + `seedWithoutInvokeResultDoesNotThrow`。

**5. Proportion —— 计划 1400+ 行 vs SPEC2 §4 B4 约 25 行 + §3.2—3.5 约 60 行。**
比例偏大，但代码块占比不高：全文只有 Task 8 Step 3 一处给了控制流伪代码（理由见上），其余代码块都是**测试断言**与**确切签名**，这正是"实现者无法独自决定的部分"。篇幅主要来自三处 SPEC2 没写、但不写就会做错的内容：验收第 5 条在 RNG 未播种下的判读规则（Task 11 Step 4）、案例为什么必须选会失败的三个（Task 12 Step 1）、以及阶段 B 已付过学费的五条纪律（负向断言空过、致命前置条件、独立 oracle、禁手抄数字、jar 原地覆盖）。这些不是代码转录，是避免重犯的错误清单。

**已修正的问题**：初稿曾把 `ConstraintRefiner.refine` 的返回值理解为"只返回新增项"，与 §3.3 的 `constraints = ConstraintRefiner.refine(constraints, d, trace)`（赋值回 constraints）矛盾 —— 已在 Task 5 明确为"返回合并后的列表"，并用 `nothingIsEverRemovedOrReordered` 断言前缀相等来钉住。初稿还曾把 `diagnose` 的 `score` 设计成纯类别序数编码，导致同一 band 内全是并列、"Top-k"无从排序 —— 已在 Task 3 改为 `0.7×base + 0.3×distance`，并加 `scoreIncreasesWithDistanceScoreWithinOneCategory` 钉住类内区分度。
