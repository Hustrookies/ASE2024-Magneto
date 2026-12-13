package com.magneto.staticanalysis.projection;

import cn.hutool.json.JSONConfig;
import cn.hutool.json.JSONObject;
import com.magneto.feedback.FailureCategory;
import com.magneto.feedback.FeedbackState;
import lombok.Getter;
import lombok.Setter;

/**
 * SPEC 3.3 的步骤级埋点记录。每个 fuzz 步骤一行，S5 的实验脚本按行汇总成 CSV。
 *
 * 字段名固定为 SPEC 写定的 snake_case，且字段集恒定（关闭 ignoreNullValue）——
 * 改名或漏字段会静默破坏实验脚本的汇总。
 */
@Getter
@Setter
public class StepRecord {

    private static final JSONConfig JSON_CONFIG = JSONConfig.create().setIgnoreNullValue(false);

    private String chainId;

    private String vulName;

    /** reverseChainList 下标，与 StepProjection.stepIndex 一致。 */
    private int step;

    /** 静态判定结果。运行时升级不改它——kind 与 breakpoint 的差异正是阶段 B 要统计的误判样本。 */
    private ProjectionKind kind;

    private boolean breakpoint;

    /** 本步是否跳过了定向 fuzz（直接合成 + 单次试运行成功）。 */
    private boolean fuzzSkipped;

    /** 直接合成的试运行结果。未尝试时为 false。 */
    private boolean trialResult;

    /** 试运行失败后被抬升为断点。 */
    private boolean upgraded;

    private long stepTimeMs;

    /** 本步实际发生的 LLM 调用次数。跳过的步骤应为 0，这是 S5 的核心指标。 */
    private int llmCalls;

    private Integer complexity;

    private Integer branch;

    /** SPEC2 §3.5：该步骤是否进入过反馈重试分支。k=0 臂恒为 false。 */
    private boolean feedbackTriggered;

    /** SPEC2 §3.5：实际重试次数。未触发时为 0。 */
    private int feedbackRetries;

    /** SPEC2 §3.5：末次诊断的失败类别。未触发时为 null，序列化成 JSON null（不省略键）。 */
    private FailureCategory feedbackCategory;

    /**
     * 把反馈闭环的单步状态拷进 SPEC2 §3.5 的三个字段。
     *
     * <p>抽成方法而不是散在 {@code StepFuzzRunner} 的埋点块里：StepFuzzRunner 的静态初始化
     * 需要 Spring 上下文、无法单测，而"三个字段有没有拷错"恰恰是埋点最容易静默出错的地方
     * ——少拷一个，CSV 里就是恒 false / 恒 0，而聚合结果看起来完全正常。
     *
     * <p>{@code state == null} 表示这一步根本没进闭环，等价于一个全初值的 state。
     * 注意 {@code flipped} **不进** StepRecord：§3.5 只给了 3 个字段，翻转次数走
     * {@code feedback-trigger-count.txt} 的第 5 列。
     */
    public void applyFeedback(FeedbackState state) {
        if (state == null) {
            this.feedbackTriggered = false;
            this.feedbackRetries = 0;
            this.feedbackCategory = null;
            return;
        }
        this.feedbackTriggered = state.isTriggered();
        this.feedbackRetries = state.getRetries();
        this.feedbackCategory = state.getLastCategory();
    }

    public String toJsonLine() {
        JSONObject json = new JSONObject(JSON_CONFIG);
        json.set("chain_id", chainId);
        json.set("vul_name", vulName);
        json.set("step", step);
        json.set("kind", kind == null ? null : kind.name());
        json.set("breakpoint", breakpoint);
        json.set("fuzz_skipped", fuzzSkipped);
        json.set("trial_result", trialResult);
        json.set("upgraded", upgraded);
        json.set("step_time_ms", stepTimeMs);
        json.set("llm_calls", llmCalls);
        json.set("complexity", complexity);
        json.set("branch", branch);
        // SPEC2 §3.5 的三个新字段。JSON_CONFIG 关掉了 ignoreNullValue，
        // 故 feedback_category 为 null 时键仍然存在——缺键会让 CSV 汇总静默少一列。
        json.set("feedback_triggered", feedbackTriggered);
        json.set("feedback_retries", feedbackRetries);
        json.set("feedback_category", feedbackCategory == null ? null : feedbackCategory.name());
        return json.toString();
    }
}
