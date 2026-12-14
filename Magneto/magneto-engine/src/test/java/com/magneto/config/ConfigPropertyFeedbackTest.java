package com.magneto.config;

import com.magneto.feedback.ConstraintRefiner;
import org.junit.Test;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;

/**
 * SPEC2 §3.4 的四个 feedback 开关。默认值必须让闭环**完全关闭**——
 * 否则未显式配置的运行会静默偏离基线，破坏 B2/B3 已产出的 off/full 对照前提，
 * 而 B4 验收第 5 条要求的「k=0 时与 f18be25f 逐字节等价」也就无从谈起。
 */
public class ConfigPropertyFeedbackTest {

    @Test
    public void feedbackIsOffByDefault() {
        assertEquals("feedback-max-retries 默认必须 0：0 = 完全关闭，代码路径与基线等价",
                Integer.valueOf(0), new ConfigProperty().getFeedbackMaxRetries());
    }

    @Test
    public void experienceKDefaultsToThree() {
        assertEquals(Integer.valueOf(3), new ConfigProperty().getFeedbackExperienceK());
    }

    @Test
    public void constraintsMaxDefaultsToFive() {
        assertEquals("SPEC2 §3.4：Constraint Refiner 单次输出上限 5，防约束膨胀",
                Integer.valueOf(5), new ConfigProperty().getFeedbackConstraintsMax());
    }

    /**
     * 默认 null 表示「落在 OUTPUT_DIR 下」，由 ExperienceStore 在运行时解析。
     *
     * <p>不在这里读 GlobalConfiguration.OUTPUT_DIR：MagnetoApplication L67-72 会在 -output
     * 给定时**重新赋值** OUTPUT_DIR，任何早于该赋值的默认值都会指向错误的目录。
     */
    @Test
    public void storePathDefaultsToNullMeaningOutputDir() {
        assertNull(new ConfigProperty().getFeedbackStorePath());
    }

    /**
     * Spring 的 relaxed binding 会欣然接受 config.feedback-max-retries=-5，
     * bash 那边也拦不住负号。在 setter 里 clamp 比在每个调用点判负数可靠——调用点会漏，
     * 而漏掉的后果是循环条件 r <= -5 之外的分支行为无人能预测。
     */
    @Test
    public void negativeRetriesAreNormalisedToZero() {
        ConfigProperty config = new ConfigProperty();

        config.setFeedbackMaxRetries(-5);

        assertEquals("负数必须表现得和 0 一样：完全不重试",
                Integer.valueOf(0), config.getFeedbackMaxRetries());
    }

    @Test
    public void aNullRetriesValueIsNormalisedToZero() {
        ConfigProperty config = new ConfigProperty();

        config.setFeedbackMaxRetries(null);

        assertEquals(Integer.valueOf(0), config.getFeedbackMaxRetries());
    }

    @Test
    public void positiveValuesAreKeptAsGiven() {
        ConfigProperty config = new ConfigProperty();

        config.setFeedbackMaxRetries(3);
        config.setFeedbackExperienceK(7);
        config.setFeedbackConstraintsMax(2);
        config.setFeedbackStorePath("/tmp/store.jsonl");

        assertEquals(Integer.valueOf(3), config.getFeedbackMaxRetries());
        assertEquals(Integer.valueOf(7), config.getFeedbackExperienceK());
        assertEquals(Integer.valueOf(2), config.getFeedbackConstraintsMax());
        assertEquals("/tmp/store.jsonl", config.getFeedbackStorePath());
    }

    /**
     * 既有的投影开关不得被这次改动碰到：B2/B3 的 300 + 12 轮产物是在这些默认值下跑出来的，
     * 任何一个默认值漂移都会让新批次与旧批次不可比。
     */
    @Test
    public void theProjectionDefaultsAreUntouched() {
        ConfigProperty config = new ConfigProperty();

        assertEquals(ProjectionMode.OFF, config.getProjectionMode());
        assertEquals(Boolean.TRUE, config.getProjectionSkipLlmForPassthrough());
        assertEquals(Boolean.FALSE, config.getProjectionGradeFuzzBudget());
        assertEquals(Boolean.TRUE, config.getProjectionInjectConstraints());
        assertEquals(Long.valueOf(600000L), config.getMaxFuzzTime());
        assertEquals(Integer.valueOf(3), config.getMaxRetryCount());
    }

    // ---------- 最终评审 Minor #5（已升级为 Important 处理）：null 不得原样存下 ----------

    /**
     * {@code config.feedback-experience-k=}（给了键、值为空）经 Spring relaxed binding 会变成
     * {@code null}。原样存下的话，{@code feedbackLoop()} 里拆箱即 NPE，而那个 NPE 会被
     * StepFuzzRunner 的步骤级 {@code catch (Throwable)} 吃掉 → 链中断、exit 0、批次记 ok。
     * 与 setFeedbackMaxRetries 保持一致：null 回落到默认值，越界 clamp。
     */
    @Test
    public void aNullExperienceKFallsBackToTheDefault() {
        ConfigProperty c = new ConfigProperty();
        c.setFeedbackExperienceK(null);
        assertEquals(Integer.valueOf(3), c.getFeedbackExperienceK());
    }

    @Test
    public void aNullConstraintsMaxFallsBackToTheDefault() {
        ConfigProperty c = new ConfigProperty();
        c.setFeedbackConstraintsMax(null);
        assertEquals(Integer.valueOf(ConstraintRefiner.DEFAULT_MAX), c.getFeedbackConstraintsMax());
    }

    @Test
    public void anExperienceKBelowOneIsClampedToOne() {
        ConfigProperty c = new ConfigProperty();
        c.setFeedbackExperienceK(0);
        assertEquals("k<1 会让 retrieveTopK 恒返回空，闭环退化成只诊断不检索",
                Integer.valueOf(1), c.getFeedbackExperienceK());
        c.setFeedbackExperienceK(-4);
        assertEquals(Integer.valueOf(1), c.getFeedbackExperienceK());
    }

    @Test
    public void aConstraintsMaxBelowOneIsClampedToOne() {
        ConfigProperty c = new ConfigProperty();
        c.setFeedbackConstraintsMax(0);
        assertEquals(Integer.valueOf(1), c.getFeedbackConstraintsMax());
        c.setFeedbackConstraintsMax(-1);
        assertEquals(Integer.valueOf(1), c.getFeedbackConstraintsMax());
    }
}
