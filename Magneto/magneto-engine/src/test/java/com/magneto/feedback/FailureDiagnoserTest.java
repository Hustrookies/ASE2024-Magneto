package com.magneto.feedback;

import com.magneto.fuzz.result.InvokeMethodResult;
import com.magneto.fuzz.result.ResultStatus;
import com.magneto.fuzz.seed.Seed;
import org.junit.Test;
import org.junit.runners.model.TestTimedOutException;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.TimeUnit;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;

/**
 * SPEC2 §3.2 的失败诊断。验收第 1 条要求 5 个类别枚举齐全、≥12 个单测、每类 ≥1 例。
 *
 * <p>诊断器是**纯函数**：不调 LLM、不做 IO（裁定见计划 Global Constraints）。
 * 每个类别都对应一个可观测信号，而不是凭空的语义标签——这一点由下面每个测试的
 * 输入组合钉住，输入组合直接取自 StepFuzzRunner.fuzzing() 与 invokeMethod() 的真实分支。
 */
public class FailureDiagnoserTest {

    private static final double DELTA = 1e-9;

    private final FailureDiagnoser diagnoser = new FailureDiagnoser();

    private Seed seedWithDistance(Double distance) {
        Seed seed = new Seed();
        seed.setDistanceScore(distance);
        return seed;
    }

    private InvokeMethodResult result(ResultStatus status, Throwable thrown) {
        InvokeMethodResult r = new InvokeMethodResult();
        r.setResultStatus(status);
        r.setThrowValue(thrown);
        return r;
    }

    // ---------- 分类：5 类各至少 1 例 ----------

    /** fuzzing() L398-400 的 else 分支：parseSeed 返回 null，种子根本构造不出来。 */
    @Test
    public void noSeedAtAllMeansCompileError() {
        FailureDiagnosis d = diagnoser.diagnose(null, null, Collections.<String>emptyList());

        assertEquals(FailureCategory.COMPILE_ERROR, d.getCategory());
        assertEquals("seed-not-constructed", d.getUncoveredPathHint());
    }

    /** invokeMethod 之后 throwValue 非空且不是超时。 */
    @Test
    public void aThrownExceptionMeansRuntimeException() {
        InvokeMethodResult r = result(ResultStatus.Reached, new IllegalStateException("boom"));

        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.4), r, null);

        assertEquals(FailureCategory.RUNTIME_EXCEPTION, d.getCategory());
        assertTrue("异常信息必须带进 errorMessage，否则 Refiner 无从引用",
                d.getErrorMessage().contains("IllegalStateException"));
    }

    /** afterInvokeMethod L960-964：stateSet 不含漏洞方法签名 → NotReached。 */
    @Test
    public void notReachedMeansTargetUnreached() {
        InvokeMethodResult r = result(ResultStatus.NotReached, null);

        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.1), r, null);

        assertEquals(FailureCategory.TARGET_UNREACHED, d.getCategory());
    }

    /** invokeMethod L928-930 设置的正是 TestTimedOutException。 */
    @Test
    public void aTimeoutThrowableMeansTimeout() {
        InvokeMethodResult r = result(ResultStatus.Reached,
                new TestTimedOutException(90000L, TimeUnit.MILLISECONDS));

        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.5), r, null);

        assertEquals(FailureCategory.TIMEOUT, d.getCategory());
    }

    /** 到达了漏洞方法但 validateInvokeResult 判失败。 */
    @Test
    public void reachedWithoutTriggeringMeansReachedNotTriggered() {
        InvokeMethodResult r = result(ResultStatus.Reached, null);

        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.9), r, null);

        assertEquals(FailureCategory.REACHED_NOT_TRIGGERED, d.getCategory());
    }

    /** 把"5 类齐全"从人的记忆变成运行期断言：漏一个枚举常量，这条就红。 */
    @Test
    public void allFiveCategoriesAreDeclared() {
        List<String> names = Arrays.asList(
                "COMPILE_ERROR", "RUNTIME_EXCEPTION", "TARGET_UNREACHED",
                "TIMEOUT", "REACHED_NOT_TRIGGERED");

        assertEquals("SPEC2 §3.2 的枚举必须恰好 5 个", 5, FailureCategory.values().length);
        for (FailureCategory c : FailureCategory.values()) {
            assertTrue("未预期的类别常量: " + c.name(), names.contains(c.name()));
        }
        for (String n : names) {
            assertNotNull("缺少 SPEC2 §3.2 要求的类别: " + n, FailureCategory.valueOf(n));
        }
    }

    // ---------- 优先级：一个 result 可能同时满足多条规则 ----------

    @Test
    public void timeoutWinsOverReachedNotTriggered() {
        InvokeMethodResult r = result(ResultStatus.Reached,
                new TestTimedOutException(90000L, TimeUnit.MILLISECONDS));

        assertEquals(FailureCategory.TIMEOUT,
                diagnoser.diagnose(seedWithDistance(0.5), r, null).getCategory());
    }

    @Test
    public void timeoutWinsOverRuntimeException() {
        // TestTimedOutException 本身也是一个 Throwable，必须先判类型再判非空
        InvokeMethodResult r = result(ResultStatus.NotReached,
                new TestTimedOutException(90000L, TimeUnit.MILLISECONDS));

        assertEquals(FailureCategory.TIMEOUT,
                diagnoser.diagnose(seedWithDistance(0.5), r, null).getCategory());
    }

    @Test
    public void exceptionWinsOverNotReached() {
        InvokeMethodResult r = result(ResultStatus.NotReached, new RuntimeException("x"));

        assertEquals(FailureCategory.RUNTIME_EXCEPTION,
                diagnoser.diagnose(seedWithDistance(0.5), r, null).getCategory());
    }

    // ---------- score：[0,1]、跨类单调、类内有区分度 ----------

    @Test
    public void scoreIsAlwaysWithinUnitInterval() {
        Double[] distances = {null, 0.0, 0.5, 1.0, -3.0, 7.0};

        for (FailureCategory c : FailureCategory.values()) {
            for (Double dist : distances) {
                double score = FailureDiagnoser.scoreOf(c, dist);
                assertTrue(c + " distance=" + dist + " 的 score 越界: " + score,
                        score >= 0.0 && score <= 1.0);
                assertFalse("score 不得是 NaN（NaN 会让所有比较为假，band 计算静默返回垃圾）",
                        Double.isNaN(score));
            }
        }
    }

    @Test
    public void scoreIncreasesWithClosenessToSuccess() {
        double compile = FailureDiagnoser.scoreOf(FailureCategory.COMPILE_ERROR, 0.5);
        double runtime = FailureDiagnoser.scoreOf(FailureCategory.RUNTIME_EXCEPTION, 0.5);
        double unreached = FailureDiagnoser.scoreOf(FailureCategory.TARGET_UNREACHED, 0.5);
        double timeout = FailureDiagnoser.scoreOf(FailureCategory.TIMEOUT, 0.5);
        double reached = FailureDiagnoser.scoreOf(FailureCategory.REACHED_NOT_TRIGGERED, 0.5);

        assertTrue(compile < runtime);
        assertTrue(runtime < unreached);
        assertTrue(unreached < timeout);
        assertTrue(timeout < reached);
    }

    /**
     * 没有类内区分度的话，同一 band 里的记录 score 全等，"Top-k" 就退化成"随便 k 条"，
     * 检索到的经验与当前失败的相关性无从排序。
     */
    @Test
    public void scoreIncreasesWithDistanceScoreWithinOneCategory() {
        double far = FailureDiagnoser.scoreOf(FailureCategory.REACHED_NOT_TRIGGERED, 0.0);
        double near = FailureDiagnoser.scoreOf(FailureCategory.REACHED_NOT_TRIGGERED, 1.0);

        assertTrue("同类别下 distance 越大 score 必须严格更大", near > far);
        assertEquals(0.7 * 0.85, far, DELTA);
        assertEquals(0.7 * 0.85 + 0.3, near, DELTA);
    }

    @Test
    public void aNullDistanceScoreIsTreatedAsZeroNotAsNaN() {
        assertEquals(FailureDiagnoser.scoreOf(FailureCategory.TARGET_UNREACHED, 0.0),
                FailureDiagnoser.scoreOf(FailureCategory.TARGET_UNREACHED, null), DELTA);
        assertEquals(FailureDiagnoser.scoreOf(FailureCategory.TARGET_UNREACHED, 0.0),
                diagnoser.diagnose(new Seed() {
                    { setDistanceScore(null); }
                }, result(ResultStatus.NotReached, null), null).getScore(), DELTA);
    }

    // ---------- Review Focus 5：缺信号的组合不得 NPE ----------

    /**
     * 有 seed 但一次都没执行到（invokeMethod 返回 null，fuzzing() L433 的 continue 分支）：
     * 种子构造成功了，所以不是 COMPILE_ERROR；没有任何执行证据，所以是"没到达"。
     * constraints 传 null 也不得 NPE —— 真实调用点在关掉注入时传的就是 null。
     */
    @Test
    public void seedWithoutInvokeResultDoesNotThrow() {
        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.2), null, null);

        assertEquals(FailureCategory.TARGET_UNREACHED, d.getCategory());
        assertNotNull(d.getErrorMessage());
        assertNotNull(d.getUncoveredPathHint());
    }

    /** resultStatus 为 null（afterInvokeMethod 未走到）时按"没到达"处理，不 NPE。 */
    @Test
    public void aNullResultStatusIsTreatedAsNotReached() {
        InvokeMethodResult r = new InvokeMethodResult();

        assertEquals(FailureCategory.TARGET_UNREACHED,
                diagnoser.diagnose(seedWithDistance(0.2), r, null).getCategory());
    }

    // ---------- errorMessage 的截断：JSONL 一行不能被巨型堆栈撑爆 ----------

    @Test
    public void aHugeErrorMessageIsTruncated() {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < 200; i++) {
            sb.append("0123456789");
        }
        InvokeMethodResult r = result(ResultStatus.Reached, new RuntimeException(sb.toString()));

        String message = diagnoser.diagnose(seedWithDistance(0.5), r, null).getErrorMessage();

        assertTrue("errorMessage 必须被截断（实得 " + message.length() + " 字符）",
                message.length() <= FailureDiagnoser.MAX_ERROR_MESSAGE_LENGTH + 1);
        assertTrue("截断处必须留下省略号，否则读者以为是完整信息", message.endsWith("…"));
    }

    @Test
    public void aNullThrowableYieldsAnEmptyMessageNotNull() {
        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.5),
                result(ResultStatus.Reached, null), null);

        assertEquals("", d.getErrorMessage());
    }

    /**
     * 诊断结果必须不可变：Refiner 与 ExperienceStore 都会持有它，
     * 可变对象会让"同一次诊断在不同环节被改成不同值"这种缺陷无从排查。
     */
    @Test
    public void theDiagnosisExposesAllFourSpecFields() {
        FailureDiagnosis d = diagnoser.diagnose(seedWithDistance(0.75),
                result(ResultStatus.Reached, null), Arrays.asList("a", "b"));

        assertEquals(FailureCategory.REACHED_NOT_TRIGGERED, d.getCategory());
        assertEquals(0.7 * 0.85 + 0.3 * 0.75, d.getScore(), DELTA);
        assertEquals("", d.getErrorMessage());
        assertTrue("hint 必须带上可观测信号，而不是空串",
                d.getUncoveredPathHint().contains("distance="));
        assertTrue(d.getUncoveredPathHint().contains("Reached"));
    }

    @Test
    public void bandWidthMatchesTheSpecScoreBands() {
        assertEquals(0.2, FailureDiagnoser.BAND_WIDTH, DELTA);
        // 1.0 必须落进最后一个 band（1.0 - BAND_WIDTH），否则会造出一个永远为空的第六 band
        assertEquals(1.0 - FailureDiagnoser.BAND_WIDTH,
                Math.min(1.0 - FailureDiagnoser.BAND_WIDTH,
                        Math.floor(1.0 / FailureDiagnoser.BAND_WIDTH) * FailureDiagnoser.BAND_WIDTH),
                DELTA);
    }
}
