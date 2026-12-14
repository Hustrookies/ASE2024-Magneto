# B4 变异测试记录（SPEC2 §4 B4 验收第 6 条）

验收第 6 条要求「≥6 个单测 + **2 次故意变异**均被捕获」，理由是阶段 A 的 9 次变异里有 2 次
首轮未捕获、各暴露一个真实缺口——变异测试比"测试全绿"可靠，因为全绿只说明测试**没发现**问题，
而变异说明测试**能发现**问题。

B4 共做 **13 次**变异，**全部被捕获，存活 0 次**。每次都在改动后立刻 `git checkout --` /
覆盖还原，还原后复跑确认全绿，并核对 jar sha256 未变（`mvn test` 不重建 jar）。

| # | 被变异的对象 | 变异内容（= 引入的真实缺陷） | 捕获它的测试 | red |
|---|---|---|---|---|
| M1 | `LlmCallLedger.recordRealRequest` | 改成两个计数器都自增（反馈请求混进 `llm-calls.txt`，即验收第 8 条禁止的重复计数） | `aFeedbackRequestIsCountedOnlyByTheFeedbackCounter` 等 | 2 |
| M2 | `FeedbackRetryLoop` | `maxRetries <= 0` 改成 `< 0`（k=0 时闭环仍启动，推翻验收第 5 条） | `maxRetriesZeroShortCircuitsBeforeAnyDiagnosis` | 1 |
| M2b | `FeedbackRetryLoop` | 循环 `r = 1` 改成 `r = 0`（定长 off-by-one，会多跑一轮） | 循环边界相关 8 处 | 8 |
| M3 | `ConstraintRefiner` | 剪掉最后一条旧约束（约束净化偷偷溜进 B4，§1 非目标且验收第 2 条字面禁止） | `nothingIsEverRemovedOrReordered` **与** `eachRetrySeesConstraintsThatOnlyGrow`（单元层 + 运行时层两道防线都变红） | 5 |
| M4 | `FeedbackGate` | 去掉 `projectionActive`（off 臂也进反馈路径，验收第 5 条那句 ⚠️ 失效、B2/B3 的 off 基线被污染） | `anInactiveProjectionIsNeverEligible` + `theTruthTableIsExactlyTheConjunctionOfAllThree` | 2 |
| M-Q | `make_screen_queue.py` | `if spec.get("feedback_retries") is not None` 改成真值判断（`fb-k0` 的值是 **0**，会被当假而漏掉开关，properties 不再显式记录 k=0，溯源链断一环） | T-FB-1 的两条（`fb-k0 命令行含 --feedback-retries 0`、`fb-k0 命令行确实出现了该开关名`） | 2 |
| M5 | `feedback_analysis.py` `verdict()` | `if triggers == 0` 改成 `if triggers < 0`（触发 0 被写成"阴性"，直接推翻验收第 10 条） | 1a 的两条判定行断言 | 2 |
| M6 | `feedback_analysis.py` `llm_comparison` | `total_llm_calls` 改成 `sum(flat_llm) + sum(flat_fb)`（阶段 A bug #7 复发：两臂成本对比被自己的算式回答掉） | 组 3 的两条（期望 20 实得 29；差值期望 0 实得 9） | 2 |
| M7 | `feedback_analysis.py` `read_triggers` | `malformed += 1` 改成 `+= 0`（畸形行静默丢弃，触发数偏小可能把"跑起来了"误报成"机制未生效"） | 4g | 1 |
| M8 | `feedback_analysis.py` `cell` | `by_category` 只列观测到的类别（丢掉显式 0，"没观测到"与"没统计"无法区分） | 组 2 大面积连锁（KeyError） | 59 |
| M9 | `feedback_analysis.py` `non_degradation` | `if incomplete: v = DEGRADE_UNKNOWN` 改成 `DEGRADE_OK`（缺证据退化成好结果） | 5c 的两条 | 2 |
| M10 | `feedback_analysis.py` `non_degradation` | 去掉深度次判据（只比走通比例；本批两臂走通比例都是 0.00，判据空转） | 5e | 1 |
| M11 | `feedback_analysis.py` `non_degradation` | `walk_degenerate` 恒为 `False`（"走通判据失去判别力"的披露失效） | 5e / 5f 的三条 | 3 |

## 两条方法论备注

**M2 只有 1 处防线，所以补了 M2b。** 单一防线意味着那一条断言一旦写松，缺陷就直接溜过去。
M2b 证明循环边界本身有 8 处独立防线，两者合起来「k=0 不产生副作用」才不是单点。

**M3 是唯一一个同时打穿两层的变异。** `ConstraintRefiner` 的"只增不剪"既有单元层断言
（列表前缀相等），又有运行时层断言（每轮 `attempt` 看到的约束只增不减）。两层同时变红，
说明这条不变量不是靠某一处测试撑着，而是被从两个方向夹住的。

## 未捕获的变异：0

没有任何一次变异在首轮存活。B4 期间另有 **7 次「负向断言空过」**被自查发现（阶段 B 累计的第 7—13 次），
全部在 RED 阶段就补了锚点断言，未流入实现——形态都是"免责句自己触发了禁词断言"或
"文件不存在使 grep 失败被当成通过"。这类问题变异测试抓不到（它们让测试**假绿**而不是**假红**），
只能靠给每条负向断言配一个正向对照。
