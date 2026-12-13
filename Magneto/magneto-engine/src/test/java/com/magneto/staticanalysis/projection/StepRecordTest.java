package com.magneto.staticanalysis.projection;

import cn.hutool.json.JSONObject;
import cn.hutool.json.JSONUtil;
import com.magneto.feedback.FailureCategory;
import org.junit.Test;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

/**
 * SPEC 3.3 的步骤级埋点。字段名固定为 SPEC 写定的 snake_case——
 * S5 的 run_projection_experiment.sh 直接按这些名字汇总 CSV，改名会静默破坏实验脚本。
 */
public class StepRecordTest {

    private StepRecord record() {
        StepRecord r = new StepRecord();
        r.setChainId("chain-3");
        r.setVulName("CVE-2019-10086");
        r.setStep(4);
        r.setKind(ProjectionKind.CONDITIONAL_SELECT);
        r.setBreakpoint(true);
        r.setFuzzSkipped(false);
        r.setTrialResult(false);
        r.setUpgraded(false);
        r.setStepTimeMs(1234L);
        r.setLlmCalls(2);
        r.setComplexity(37);
        r.setBranch(1);
        return r;
    }

    @Test
    public void emitsExactlyTheFieldsSpecifiedByTheSpec() {
        JSONObject json = JSONUtil.parseObj(record().toJsonLine());

        Set<String> expected = new HashSet<>(Arrays.asList(
                "chain_id", "vul_name", "step", "kind", "breakpoint", "fuzz_skipped",
                "trial_result", "upgraded", "step_time_ms", "llm_calls", "complexity", "branch",
                // SPEC2 §3.5：阶段 A 的 12 个字段之上**恰好**新增 3 个，不多不少。
                // 多一个字段就会让 steps.csv 的列集漂移，而聚合器与 cmh_analysis.py 按名取列。
                "feedback_triggered", "feedback_retries", "feedback_category"));

        assertEquals("埋点字段集必须与 SPEC2 §3.5 完全一致（12 + 3）", expected, json.keySet());
    }

    @Test
    public void carriesTheStepValues() {
        JSONObject json = JSONUtil.parseObj(record().toJsonLine());

        assertEquals("chain-3", json.getStr("chain_id"));
        assertEquals("CVE-2019-10086", json.getStr("vul_name"));
        assertEquals(4, json.getInt("step").intValue());
        assertEquals("CONDITIONAL_SELECT", json.getStr("kind"));
        assertEquals(Boolean.TRUE, json.getBool("breakpoint"));
        assertEquals(Boolean.FALSE, json.getBool("fuzz_skipped"));
        assertEquals(1234L, json.getLong("step_time_ms").longValue());
        assertEquals(2, json.getInt("llm_calls").intValue());
        assertEquals(37, json.getInt("complexity").intValue());
        assertEquals(1, json.getInt("branch").intValue());
    }

    @Test
    public void aSkippedStepIsRecordedAsSuch() {
        StepRecord r = record();
        r.setKind(ProjectionKind.PASSTHROUGH);
        r.setBreakpoint(false);
        r.setFuzzSkipped(true);
        r.setTrialResult(true);
        r.setLlmCalls(0);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());

        assertEquals(Boolean.TRUE, json.getBool("fuzz_skipped"));
        assertEquals(Boolean.TRUE, json.getBool("trial_result"));
        assertEquals(0, json.getInt("llm_calls").intValue());
    }

    @Test
    public void anUpgradedStepIsDistinguishableFromANativeBreakpoint() {
        StepRecord r = record();
        r.setKind(ProjectionKind.PASSTHROUGH);
        r.setBreakpoint(true);
        r.setUpgraded(true);
        r.setFuzzSkipped(false);
        r.setTrialResult(false);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());

        assertTrue(json.getBool("upgraded"));
        assertTrue(json.getBool("breakpoint"));
        assertEquals("kind 记录静态判定，不随运行时升级改变", "PASSTHROUGH", json.getStr("kind"));
    }

    @Test
    public void oneLinePerRecordWithNoEmbeddedNewline() {
        String line = record().toJsonLine();

        assertFalseMsg(line.contains("\n"), "埋点必须是单行 JSON，否则无法按行汇总");
        assertTrue(line.startsWith("{") && line.endsWith("}"));
    }

    @Test
    public void missingScoresSerialiseAsNullRatherThanBeingDropped() {
        StepRecord r = record();
        r.setComplexity(null);
        r.setBranch(null);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());

        assertTrue(json.containsKey("complexity"));
        assertTrue(json.containsKey("branch"));
    }

    /**
     * k=0 臂的每一步都是这个形态：三个键都必须在，且 feedback_category 是 JSON null
     * 而不是缺失的键。缺键会让 CSV 汇总静默少一列，而 JSON_CONFIG 关掉 ignoreNullValue
     * 正是为了保证这一点。
     */
    @Test
    public void anUntouchedStepReportsFeedbackAsZeroAndNull() {
        JSONObject json = JSONUtil.parseObj(record().toJsonLine());

        assertEquals(Boolean.FALSE, json.getBool("feedback_triggered"));
        assertEquals(0, json.getInt("feedback_retries").intValue());
        assertTrue("feedback_category 这个键必须存在（值为 null）",
                json.containsKey("feedback_category"));
        // hutool 把 JSON null 读成 JSONNull 实例而非 Java null，故用 getStr 取值判空，
        // 并直接断言序列化文本里键确实以 null 出现——缺键与 null 值是两件事。
        assertNull("未触发时类别必须是 null", json.getStr("feedback_category"));
        assertTrue("序列化文本里 feedback_category 必须以 null 出现，而不是被省略",
                record().toJsonLine().contains("\"feedback_category\":null"));
    }

    @Test
    public void aTriggeredStepCarriesItsRetriesAndLastCategory() {
        StepRecord r = record();
        r.setFeedbackTriggered(true);
        r.setFeedbackRetries(3);
        r.setFeedbackCategory(FailureCategory.REACHED_NOT_TRIGGERED);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());

        assertEquals(Boolean.TRUE, json.getBool("feedback_triggered"));
        assertEquals(3, json.getInt("feedback_retries").intValue());
        assertEquals("类别序列化成枚举名，与 kind 字段同一口径",
                "REACHED_NOT_TRIGGERED", json.getStr("feedback_category"));
    }

    /** 防的是"加字段时手滑改错既有 key 名"这类静默破坏。 */
    @Test
    public void feedbackFieldsDoNotDisturbTheStageAFields() {
        StepRecord r = record();
        r.setFeedbackTriggered(true);
        r.setFeedbackRetries(2);
        r.setFeedbackCategory(FailureCategory.TIMEOUT);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());

        assertEquals("chain-3", json.getStr("chain_id"));
        assertEquals("CVE-2019-10086", json.getStr("vul_name"));
        assertEquals(4, json.getInt("step").intValue());
        assertEquals("CONDITIONAL_SELECT", json.getStr("kind"));
        assertEquals(Boolean.TRUE, json.getBool("breakpoint"));
        assertEquals(1234L, json.getLong("step_time_ms").longValue());
        assertEquals(2, json.getInt("llm_calls").intValue());
        assertEquals(37, json.getInt("complexity").intValue());
        assertEquals(1, json.getInt("branch").intValue());
    }

    /** 类别名或错误信息若混进换行，按行汇总就废了。 */
    @Test
    public void aFeedbackRecordIsStillASingleLine() {
        StepRecord r = record();
        r.setFeedbackTriggered(true);
        r.setFeedbackRetries(1);
        r.setFeedbackCategory(FailureCategory.RUNTIME_EXCEPTION);

        String line = r.toJsonLine();

        assertFalseMsg(line.contains("\n"), "带 feedback 字段的埋点仍必须是单行 JSON");
        assertTrue(line.startsWith("{") && line.endsWith("}"));
    }

    /**
     * 拷贝逻辑抽成 StepRecord 的方法而不是散在 StepFuzzRunner 里，是因为 StepFuzzRunner
     * 的静态初始化需要 Spring 上下文、无法单测；而"三个字段有没有拷错"恰恰是
     * 埋点最容易静默出错的地方（少拷一个，CSV 里就是恒 false / 恒 0）。
     */
    @Test
    public void anUntouchedFeedbackStateCopiesAsZeroAndNull() {
        StepRecord r = record();

        r.applyFeedback(new com.magneto.feedback.FeedbackState());

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());
        assertEquals(Boolean.FALSE, json.getBool("feedback_triggered"));
        assertEquals(0, json.getInt("feedback_retries").intValue());
        assertNull(json.getStr("feedback_category"));
    }

    @Test
    public void aFeedbackStateIsCopiedFieldByFieldIntoTheRecord() {
        StepRecord r = record();
        com.magneto.feedback.FeedbackState state = new com.magneto.feedback.FeedbackState();
        state.setTriggered(true);
        state.setRetries(3);
        state.setLastCategory(FailureCategory.TIMEOUT);
        state.setFlipped(true);

        r.applyFeedback(state);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());
        assertEquals("triggered 必须拷进 feedback_triggered", Boolean.TRUE, json.getBool("feedback_triggered"));
        assertEquals("retries 必须拷进 feedback_retries", 3, json.getInt("feedback_retries").intValue());
        assertEquals("lastCategory 必须拷进 feedback_category", "TIMEOUT", json.getStr("feedback_category"));
    }

    /** flipped 不进 StepRecord（SPEC2 §3.5 只给了 3 个字段），它走 feedback-trigger-count.txt。 */
    @Test
    public void theFlipFlagIsNotSmuggledIntoTheStepRecord() {
        StepRecord r = record();
        com.magneto.feedback.FeedbackState state = new com.magneto.feedback.FeedbackState();
        state.setTriggered(true);
        state.setRetries(1);
        state.setFlipped(true);

        r.applyFeedback(state);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());
        assertEquals("字段集必须仍是 12 + 3", 15, json.keySet().size());
        assertFalseMsg(json.containsKey("feedback_flipped"), "不得私自增加第 4 个 feedback 字段");
    }

    /** null state 表示这一步根本没进闭环，必须等价于一个全初值的 state。 */
    @Test
    public void aNullFeedbackStateIsTreatedAsUntouched() {
        StepRecord r = record();

        r.applyFeedback(null);

        JSONObject json = JSONUtil.parseObj(r.toJsonLine());
        assertEquals(Boolean.FALSE, json.getBool("feedback_triggered"));
        assertEquals(0, json.getInt("feedback_retries").intValue());
        assertNull(json.getStr("feedback_category"));
    }

    private static void assertFalseMsg(boolean condition, String message) {
        assertEquals(message, false, condition);
    }
}
