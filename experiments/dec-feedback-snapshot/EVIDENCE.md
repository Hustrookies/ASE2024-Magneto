# experiments/dec-feedback —— B4 反馈闭环最小版（SPEC2 §4 B4）
#
# 本文件是 **Task 11 端到端验证**的证据索引（四次快照运行 + 第 5/7/8 条判定）。
#
# ⚠️ 本文件原名 MANIFEST，已改名让位：`<workdir>/MANIFEST` 是 batch_runner.sh 的**状态文件**
# （见其 L122、L149-185），它靠里面的 source_jar_sha256 / source_jar_path / jar_sha256 三个键
# 做续跑校验。Task 11 先占了这个名字、且用的是另一套键名，会让 batch_runner 走进续跑分支后
# 三个键全部取空——后果是「源 jar 被 mvn package 重建就 abort」这道守卫整批静默失效、
# 每个 rep 的 jar-sha256.txt 变成空文件、批次自己的 MANIFEST 永远不被写出。
# 既有惯例也站在 batch_runner 那边：experiments/dec-budget/MANIFEST 的内容正是它那六个键。
# 故本文件改名为 SNAPSHOT-EVIDENCE.md，MANIFEST 留给 Task 12 的批次。

## jar 冻结（SPEC2 §3.6：Maven **原地覆盖** target/magneto-engine-1.0.jar，故一律以 --jar 指向副本）

current_jar_sha256       fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99
current_jar_path         runs/b4-feedback/frozen-current.jar
current_jar_built_from   Magneto/magneto-engine/target/magneto-engine-1.0.jar @ git 9203ff1e（Task 9 Step 6 构建）
current_jar_feedback_classes 13

baseline_jar_sha256      377c42961c439f34a9e7933520970688ffc7becf6f25a694dad34fdeee711a78
baseline_jar_path        runs/b4-feedback/frozen-baseline-f18be25f.jar
baseline_jar_built_from  git f18be25f + dump-only 补丁
baseline_jar_feedback_classes 0
baseline_patch           GPTSolver.java: +1 import (GlobalConfiguration) +1 行调用 LlmCallLedger.dumpPromptIfEnabled(prompt, false, OUTPUT_DIR)；
                         LlmCallLedger.java 从 HEAD 逐字节复制（同一 sha256 命名规则，diff 才可比）；
                         全树 grep 无任何 com.magneto.feedback / FeedbackGate / FeedbackRetryLoop / feedbackScope 引用。
                         落盘是纯观测：仅在 -Dmagneto.prompt.dump=true 时写文件，不改 prompt 内容、不改控制流。

git_head                 9203ff1edafe47dd9fb0b221273eebe79704b659
baseline_git_head        f18be25fed5e1d5d8660b040fdbbeb322b2a9cee
frozen_at                2026-12-14T23:16:45+08:00
groundtruth_note         Magneto/groundtruth/ 在 f18be25f..HEAD 之间**未改动**（git diff --stat 为空），故四次运行共用同一份；
                         每次运行前均 git checkout -- Magneto/groundtruth/ 还原——运行会把
                         CVE-2018-1002201/pom.xml 的 zt-zip 版本从 1.9 改写成 1.10（跨运行共享可变状态，B3 踩过）。

## Task 11 快照运行

案例 elasticsearch-maven-plugin__CVE-2018-1002201（--project Evaluation_Data/client-apps/elasticsearch-maven-plugin）
共同参数 --mode full --reps 1 --first-rep 1 --fuzz-time 60000 --chains 1 --retry 1 --dump-prompts
产物根 experiments/dec-feedback-snapshot/<臂>/full/rep1/

| 臂 | 目录 | jar | 额外开关 | exit | 墙钟 | llm-calls | feedback-llm-calls | prompts | 触发行数 |
|---|---|---|---|---|---|---|---|---|---|
| A 基线 | baseline-f18be25f | 377c4296… | — | 0 | 128 s | 1 | 文件不存在 | 1 | 文件不存在 |
| B k=0 | current-k0 | fd3dfa0f… | 不传任何 --feedback-* | 0 | 120 s | 1 | 0 | 1 | 文件不存在 |
| B′ k=0 重跑 | current-k0-repeat | fd3dfa0f… | 同 B（同 jar 噪声对照） | 0 | 117 s | 1 | 0 | 1 | 文件不存在 |
| C k=3 | current-k3 | fd3dfa0f… | --feedback-retries 3 | 0 | 289 s | 1 | 3 | 2 | 1 |

四臂 prompt 文件名（= sha256(prompt) 前 16 位）：
  A / B / B′  6b3115c3f2cf17e2.txt                        （三者同名，且 A 与 C 的该文件 diff -q 字节相同）
  C           6b3115c3f2cf17e2.txt + 1a1a5011e530016a.feedback.txt

## 验收判定（第 5 / 7 / 8 条，判据脚本 scripts/compare_prompt_sets.sh）

第 5 条（k=0 时 full 臂断点步骤 prompt 集合与 f18be25f 快照 diff 为空）：**通过**
  compare_prompt_sets.sh A B B′ → count_a=1 count_b=1 only_in_a=0 only_in_b=0
                                  noise_only_in_b=0 noise_only_in_bprime=0 → verdict **EQUIVALENT**
  同 jar 噪声为零，故不需要退回到「进程内证据」这条备选判据（该证据同样具备，见下）。
  ⚠️ 样本量：prompt 集合大小 = 1。这是**范围正确**而非缺陷——step1 是 PASSTHROUGH 不问 LLM，
     唯一问 LLM 的就是那个失败的断点步骤（step2），正是第 5 条要比的对象；但 n=1 的统计力度
     确实弱，RESULTS.md 须如实写明。
  进程内证据（主要证据，不受 RNG 影响）：Task 8 maxRetriesZeroShortCircuitsBeforeAnyDiagnosis、
     Task 9 feedbackIsInactiveWhenMaxRetriesIsZero，加上 StepFuzzRunner 的 diff 审查
     （111 增 / 2 删；删的是被 breakpointStep 取代的重复表达式；唯一两处无条件新增是
      一个无副作用的布尔量与 record.applyFeedback(null)）。
  产物层面：experience-store.jsonl 与 feedback-trigger-count.txt **只在 C 臂存在**，
     A/B/B′ 三臂均无——k=0 时 FeedbackRetryLoop 惰性构造，一次都不触发。

第 7 条（触发计数 ≥1）：**通过**
  C 臂 output/feedback-trigger-count.txt = 1 行 5 列 TSV：
    CVE-2018-1002201	2	TARGET_UNREACHED	3	false
  无需人为故障注入：chains.csv 显示 chain_len=5 / success_step=1，即在**断点步骤 2 必然失败**
  （steps.csv: step2 breakpoint=True, trial_result=False, step_time_ms=62004）。

第 8 条（两个计数文件都存在、后者 >0、无重复计数）：**通过**
  判据不是读代码，是三数对账：llm-calls.txt + feedback-llm-calls.txt == steps.csv(projection-jsonl 行) llm_calls 之和
    A  1 + (不存在) = 1  | steps.csv 1  → MATCH
    B  1 + 0          = 1  | steps.csv 1  → MATCH
    B′ 1 + 0          = 1  | steps.csv 1  → MATCH
    C  1 + 3          = 4  | steps.csv 4  → MATCH
  C 臂 run.log 里 "the gpt answer" 出现 4 次，与 1+3 一致；feedback-cache-hits.txt = 0/0（零缓存命中）。
  k=0 两臂 feedback-llm-calls.txt = 0 且触发文件不存在（Task 6 的 disabled 分支不建文件）。

## Task 11 的实质性发现（须写进 RESULTS.md，并列入 1 月清单）

**定长 k=3 在规则式 Refiner 下退化成「1 次真精炼 + 2 次逐字重复」。**
证据：C 臂 3 次反馈请求全是真实 API 调用（feedback-cache-hits = 0），却只留下 **1 个**
.feedback.txt 文件——文件名是 sha256(prompt) 前 16 位，3 个不同 prompt 必留 3 个文件，
且 PromptDumpError 出现 0 次。experience-store.jsonl 的 3 条记录 constraints **逐字相同**
（6 条：3 条投影约束 + 3 条 TARGET_UNREACHED 提示）。
机制：BASE_HINTS 按类别一次性全部加入，LinkedHashSet 去重使后续两轮无新增；经验检索取回的
正是上一轮自己写入的同一份约束，同样被去重吃掉。第 3 轮另有一层：score 从 0.43 掉到 0.28
（distance 信号变化），band 随之从 0.4 落到 0.2，于是检索**取不到**前两条记录（它们在 band 0.4）。
代价：同一个问题问了 3 遍、付了 3 遍钱——GPTSolver 的 QUERY_RECORD_MAP 只由调用方在
StepFuzzRunner:433/555 显式填充，失败的断点路径不进缓存，所以重复问不会命中。
影响范围：消融 k=0 vs k=3 仍然测到了真实差异（失败断点步骤多拿 3 轮带全新 RNG 的 fuzz + 1 份精炼约束），
但「定长 k」并不等于「k 份不同的精炼」。跨 rep 的经验积累也**未**被本消融覆盖：
每个 rep 独立 output/ 目录 ⇒ 独立 store ⇒ 经验只在单次运行内跨链/跨步骤积累。
这是刻意的——共享 store 会破坏 rep 之间的独立性，而独立性是配对比较的前提。

## 未纳入版本控制的产物

rep 级 run.log.gz（4 臂共 ~4 MB）与 .dummy/（已由 clean_run_dir.sh 删除）按既有惯例不进 git
（experiments/ 下 tracked 的 rep 级文件数为 0）。run.log.gz 留在磁盘上供事后追查。
