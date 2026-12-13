package com.magneto.feedback;

/**
 * 反馈闭环的准入门（SPEC2 §3.3 + §4 B4 验收第 5 条）。
 *
 * <p><b>为什么单独成一个类：</b>{@code StepFuzzRunner} 的静态初始化会调
 * {@code SpringUtil.getBean(ConfigProperty.class)}，没有 Spring 上下文时触碰该类即
 * {@code ExceptionInInitializerError}——现有测试树里没有任何一个文件 import 它。
 * 把准入判定抽到这里，这条最容易被写错、错了又最难发现的规则才可测。
 *
 * <p><b>为什么门控在「投影激活 + 断点步骤」上：</b>SPEC2 §3.3 的伪代码挂在"断点步骤 i"下，
 * 而"断点"是投影概念——{@code off} 模式下 {@code projection == null}，根本不存在断点步骤。
 * 验收第 5 条也明确写着"⚠️ 不得测 off 臂——off 根本不进投影/反馈路径，测它恒真、毫无意义"。
 * 若不加这个门控，off 臂的每个步骤都会进重试循环，那句话就成了假的，
 * 而且 B2/B3 已经产出的 off 臂基线可比性会被 B4 破坏。
 */
public final class FeedbackGate {

    private FeedbackGate() {
    }

    /**
     * @param feedbackEnabled  {@code config.feedback-max-retries > 0}
     * @param projectionActive 投影模式影响 fuzzing 且 ChainProjectionService 可用
     * @param breakpointStep   该步骤是断点（静态判定为断点，或单次合成失败后被 promote）。
     *                         调用方必须传入与 {@code StepRecord.breakpoint} **同一个**表达式，
     *                         否则会出现"埋点说是断点、闭环说不是"的第二套定义
     */
    public static boolean isEligible(boolean feedbackEnabled, boolean projectionActive, boolean breakpointStep) {
        return feedbackEnabled && projectionActive && breakpointStep;
    }
}
