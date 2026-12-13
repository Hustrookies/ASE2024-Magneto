package com.magneto.feedback;

import lombok.Getter;
import lombok.Setter;

/**
 * 单个步骤的反馈状态（SPEC2 §3.5 的三个 {@code feedback_*} 埋点字段 + 翻转标志）。
 *
 * <p>{@code FeedbackRetryLoop} 就地填写本对象，调用方再把它拷进 {@code StepRecord}。
 * 用一个可变 holder 而不是返回值，是因为重试循环要在**中途**记录 retries 与 lastCategory
 * （末次诊断的类别），而这些信息在循环结束时才有 flipped——两者的生命周期不一致。
 */
@Getter
@Setter
public class FeedbackState {

    /** 该步骤是否进入过重试分支。未进入时下面三个字段都保持初值。 */
    private boolean triggered;

    /** 实际重试次数。0 表示进入了分支但一次都没重试成（理论上不会发生）。 */
    private int retries;

    /** 末次诊断的失败类别。未触发时为 null，StepRecord 会把它序列化成 JSON null。 */
    private FailureCategory lastCategory;

    /** 末次重试是否把失败翻成了成功。验收第 9 条报告要求②的数据来源。 */
    private boolean flipped;

    public void reset() {
        this.triggered = false;
        this.retries = 0;
        this.lastCategory = null;
        this.flipped = false;
    }
}
