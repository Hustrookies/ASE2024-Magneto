package com.magneto.feedback;

import org.junit.Test;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

/**
 * 准入门的真值表。这是 B4 里最容易被写错、错了又最难发现的一条规则：
 * 门开太宽，off 臂也会进重试循环，验收第 5 条的那句 ⚠️ 警告就成了假的，
 * 而 B2/B3 已产出的 off 臂基线可比性被破坏；门关太紧，k=3 臂一次都不触发，
 * 报告只能写「机制未生效」而查不出原因。
 */
public class FeedbackGateTest {

    @Test
    public void onlyAnEnabledLoopOnAnActiveProjectionBreakpointIsEligible() {
        assertTrue(FeedbackGate.isEligible(true, true, true));
    }

    /** k=0 时三个条件的另外两项是什么都无所谓——这是验收第 5 条的进程内证据。 */
    @Test
    public void aDisabledLoopIsNeverEligible() {
        assertFalse(FeedbackGate.isEligible(false, true, true));
        assertFalse(FeedbackGate.isEligible(false, true, false));
        assertFalse(FeedbackGate.isEligible(false, false, true));
        assertFalse(FeedbackGate.isEligible(false, false, false));
    }

    /**
     * off / classify 模式下 projectionActive 为假。此时即使把 --feedback-retries 调到 3，
     * 也不该有任何步骤进入重试——否则「不得测 off 臂」这条就失去意义。
     */
    @Test
    public void anInactiveProjectionIsNeverEligible() {
        assertFalse(FeedbackGate.isEligible(true, false, true));
        assertFalse(FeedbackGate.isEligible(true, false, false));
    }

    /**
     * full 模式下的非断点步骤走的是 trySingleShotSynthesis 的跳过路径，
     * 它失败会被 promote 成断点（那时 breakpointStep 为真）；没被 promote 的
     * 非断点步骤不该进重试循环。
     */
    @Test
    public void aNonBreakpointStepIsNeverEligible() {
        assertFalse(FeedbackGate.isEligible(true, true, false));
    }

    /** 穷举 8 种组合：与"三个条件全为真"逐位比对，任何一项松动都会在这里暴露。 */
    @Test
    public void theTruthTableIsExactlyTheConjunctionOfAllThree() {
        for (int bits = 0; bits < 8; bits++) {
            boolean enabled = (bits & 4) != 0;
            boolean active = (bits & 2) != 0;
            boolean breakpoint = (bits & 1) != 0;

            assertEquals("组合 enabled=" + enabled + " active=" + active + " breakpoint=" + breakpoint,
                    enabled && active && breakpoint,
                    FeedbackGate.isEligible(enabled, active, breakpoint));
        }
    }
}
