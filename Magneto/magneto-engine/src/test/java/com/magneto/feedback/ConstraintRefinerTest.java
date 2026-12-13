package com.magneto.feedback;

import org.junit.Test;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.regex.Pattern;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

/**
 * SPEC2 §3.2 / §4 B4 验收第 2 条：ConstraintRefiner **只增不剪**，单次输出 ≤5 条，≥8 个单测。
 *
 * <p>"只增不剪"是字面要求：代码中不得出现支持度/剪枝字段（§1 把约束净化顺延到 1 月，
 * 理由是 k≤3 轮重试下每条约束的支持度证据太薄，测不出剪枝收益）。所以这里断言的不只是
 * "变多了"，而是**旧约束逐条原样在前**——少一条、换一个顺序都算剪。
 */
public class ConstraintRefinerTest {

    /** 可复制取值：`x = "..."` / `x = 123` / `setFoo("...")`。提示里不该出现这些。 */
    private static final Pattern COPYABLE_VALUE =
            Pattern.compile("=\\s*(\"|'|\\d|-)|\\.set[A-Z][A-Za-z0-9_]*\\(\\s*(\"|'|\\d|-)");

    private FailureDiagnosis diagnosis(FailureCategory category, String errorMessage) {
        return new FailureDiagnosis(category, FailureDiagnoser.scoreOf(category, 0.5),
                errorMessage, "distance=0.5, status=Reached, constraints=1");
    }

    private List<String> added(List<String> result, int oldSize) {
        return result.subList(oldSize, result.size());
    }

    // ---------- 只增不剪 ----------

    @Test
    public void nothingIsEverRemovedOrReordered() {
        ConstraintRefiner refiner = new ConstraintRefiner(ConstraintRefiner.DEFAULT_MAX);
        List<String> old = Arrays.asList("alpha constraint", "beta constraint");

        for (FailureCategory category : FailureCategory.values()) {
            List<String> result = refiner.refine(old, diagnosis(category, ""), "trace");

            assertTrue(category + ": 结果必须不短于输入", result.size() >= old.size());
            assertEquals(category + ": 旧约束必须逐条原样在前（少一条或换序都算剪）",
                    old, result.subList(0, old.size()));
        }
    }

    /**
     * 就地 add 会让调用方的 constraints 变量被静默改写，第二次重试就在改过的列表上再改，
     * 三轮下来约束条数是 1+2+3 的累积而不受 maxNewConstraints 约束。
     */
    @Test
    public void theInputListIsNotMutated() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);
        List<String> old = new ArrayList<>(Arrays.asList("alpha", "beta"));

        refiner.refine(old, diagnosis(FailureCategory.TARGET_UNREACHED, ""), "trace");

        assertEquals("入参列表不得被就地修改", Arrays.asList("alpha", "beta"), old);
    }

    // ---------- 单次输出上限 ----------

    @Test
    public void atMostFiveNewConstraintsByDefault() {
        ConstraintRefiner refiner = new ConstraintRefiner(ConstraintRefiner.DEFAULT_MAX);
        List<String> old = Arrays.asList("alpha");

        for (FailureCategory category : FailureCategory.values()) {
            List<String> result = refiner.refine(old, diagnosis(category, "java.lang.RuntimeException: x"),
                    "some exec trace");

            assertTrue(category + ": 新增条数超限（" + added(result, old.size()).size() + " > 5）",
                    added(result, old.size()).size() <= ConstraintRefiner.DEFAULT_MAX);
        }
        assertEquals("SPEC2 §3.4 的默认上限是 5", 5, ConstraintRefiner.DEFAULT_MAX);
    }

    /**
     * 只测默认 5 的话，把上限硬编码成 5 的实现也能全绿。
     */
    @Test
    public void theCapFollowsTheConstructorArgument() {
        List<String> old = Arrays.asList("alpha");
        FailureDiagnosis d = diagnosis(FailureCategory.REACHED_NOT_TRIGGERED, "");

        assertEquals(1, added(new ConstraintRefiner(1).refine(old, d, "t"), old.size()).size());
        assertEquals(2, added(new ConstraintRefiner(2).refine(old, d, "t"), old.size()).size());
    }

    /** 上限 <=0 会让闭环退化成空转，而触发计数照常 ≥1，报告查不出原因。clamp 到 1。 */
    @Test
    public void aNonPositiveCapIsClampedToOne() {
        List<String> old = Arrays.asList("alpha");
        FailureDiagnosis d = diagnosis(FailureCategory.COMPILE_ERROR, "");

        assertEquals(1, added(new ConstraintRefiner(0).refine(old, d, "t"), old.size()).size());
        assertEquals(1, added(new ConstraintRefiner(-7).refine(old, d, "t"), old.size()).size());
    }

    // ---------- 边界输入 ----------

    /** 真实调用点在关掉约束注入时传的就是 null（StepFuzzRunner L199）。 */
    @Test
    public void aNullOldListIsTreatedAsEmpty() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);

        List<String> result = refiner.refine(null, diagnosis(FailureCategory.TIMEOUT, ""), "trace");

        assertFalse("null 入参不得 NPE，且必须仍产出提示", result.isEmpty());
        assertTrue(result.size() <= 5);
    }

    @Test
    public void everyCategoryProducesAtLeastOneHint() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);

        for (FailureCategory category : FailureCategory.values()) {
            List<String> result = refiner.refine(new ArrayList<String>(), diagnosis(category, ""), "trace");

            assertFalse(category + ": 一个对某类别沉默的 refiner 等于该类别的重试白跑一趟",
                    result.isEmpty());
        }
    }

    // ---------- 提示而非取值 ----------

    /**
     * D3/D4 的机制发现：注入**可复制的运行时取值**会让模型逐字抄进种子，抹掉 fuzzer 的
     * 可变异入口（`the gpt answer` 里含 `<n>` 占位符的比例 off 35.0% → full 10.6%，
     * elasticsearch 走到 ss=3 的比例 off 85% → full 0%）。B4 的 refiner 是这条教训的落地点：
     * 给提示，不给取值。这条测试把那个教训变成可执行的约束。
     */
    @Test
    public void hintsAreGuidanceNotCopyableValues() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);

        for (FailureCategory category : FailureCategory.values()) {
            for (String hint : refiner.refine(new ArrayList<String>(),
                    diagnosis(category, "java.lang.IllegalStateException: boom"), "trace")) {
                assertFalse(category + ": 提示里出现了可复制取值 -> " + hint,
                        COPYABLE_VALUE.matcher(hint).find());
            }
        }
    }

    /** execTrace / errorMessage 不是摆设，要真的被用上。 */
    @Test
    public void theRuntimeExceptionHintNamesTheObservedThrowable() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);
        FailureDiagnosis d = diagnosis(FailureCategory.RUNTIME_EXCEPTION,
                "java.lang.IllegalStateException: boom");

        List<String> hints = refiner.refine(new ArrayList<String>(), d, "trace");

        assertTrue("提示必须带上观测到的异常类名，否则模型拿不到任何新信息: " + hints,
                hints.toString().contains("IllegalStateException"));
        assertFalse("不该把整包名也塞进 prompt", hints.toString().contains("java.lang.IllegalStateException"));
    }

    /** errorMessage 为空时不能拼出 "null" 这种噪声。 */
    @Test
    public void aMissingThrowableFallsBackToTheGenericHint() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);

        List<String> hints = refiner.refine(new ArrayList<String>(),
                diagnosis(FailureCategory.RUNTIME_EXCEPTION, ""), "trace");

        assertFalse(hints.isEmpty());
        assertFalse("不得把 null 字面量拼进提示: " + hints, hints.toString().contains("null"));
    }

    // ---------- 去重 ----------

    /**
     * 定长 k=3 下同一个失败会被连续诊断三次；不去重的话 prompt 里会出现三行一模一样的约束，
     * 纯烧 token，还会挤掉真正的新信息（上限是 5 条）。
     */
    @Test
    public void refiningTwiceWithTheSameDiagnosisDoesNotDuplicateTheSameHint() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);
        FailureDiagnosis d = diagnosis(FailureCategory.REACHED_NOT_TRIGGERED, "");

        List<String> once = refiner.refine(new ArrayList<String>(), d, "trace");
        List<String> twice = refiner.refine(once, d, "trace");

        Set<String> unique = new LinkedHashSet<>(twice);
        assertEquals("第二轮不得新增与已有约束完全相同的字符串", twice.size(), unique.size());
        assertEquals("第二轮应当已经没有新东西可加", once, twice);
    }

    /** 从经验库检索回来的提示可能与 refiner 自己的重合，同样不得重复。 */
    @Test
    public void hintsAlreadyPresentInTheInputAreNotAddedAgain() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);
        FailureDiagnosis d = diagnosis(FailureCategory.TARGET_UNREACHED, "");
        String existing = refiner.refine(new ArrayList<String>(), d, "trace").get(0);

        List<String> result = refiner.refine(new ArrayList<>(Arrays.asList(existing)), d, "trace");

        long occurrences = result.stream().filter(existing::equals).count();
        assertEquals("已存在的提示不该被再加一遍", 1L, occurrences);
        assertEquals("旧约束仍在最前", existing, result.get(0));
        assertTrue("其余提示仍应照常追加", result.size() > 1);
    }

    @Test
    public void theRefinerKeepsNoMutableStateBetweenCalls() {
        ConstraintRefiner refiner = new ConstraintRefiner(5);
        FailureDiagnosis d = diagnosis(FailureCategory.COMPILE_ERROR, "");

        List<String> first = refiner.refine(Arrays.asList("alpha"), d, "t");
        List<String> second = refiner.refine(Arrays.asList("alpha"), d, "t");

        assertEquals("同一输入必须给同一输出，否则消融无法归因", first, second);
    }
}
