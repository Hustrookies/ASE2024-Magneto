package com.magneto.feedback;

import com.magneto.fuzz.result.InvokeMethodResult;
import com.magneto.fuzz.result.ResultStatus;
import com.magneto.fuzz.seed.Seed;
import org.junit.runners.model.TestTimedOutException;

import java.util.List;

/**
 * 把一次失败的 fuzz 步骤归类（SPEC2 §3.2）。
 *
 * <p><b>纯函数：不调 LLM、不做 IO。</b>阶段 B 的裁定是 Diagnoser 与 Refiner 一律规则式，
 * 依据是 §3.2 给出的签名本身就是纯函数；这样 ≥12 个单测才有确定的 oracle，
 * 30 个 rep 的消融也不会因为模型输出的随机性而无法归因。
 *
 * <p>判定顺序是**固定的**，因为一个 result 可以同时满足多条规则（超时也是一个 Throwable，
 * 而一次超时的调用完全可能已经 Reached）。顺序：TIMEOUT → RUNTIME_EXCEPTION →
 * （result 为 null 时按 seed 是否存在二分）→ REACHED_NOT_TRIGGERED / TARGET_UNREACHED。
 * FailureDiagnoserTest 的三个优先级测试钉住这个顺序。
 */
public class FailureDiagnoser {

    /**
     * 分数区间宽度。{@code ExperienceStore.bandOf} 用它把 [0,1] 切成 5 个区间，
     * 检索时按「类别 + 区间」过滤。改这个值会同时改变区间个数，故顶 band 必须由它推导。
     */
    public static final double BAND_WIDTH = 0.2;

    /** errorMessage 的截断长度：JSONL 一行不能被一个巨型堆栈撑爆。 */
    public static final int MAX_ERROR_MESSAGE_LENGTH = 400;

    /** score = CATEGORY_WEIGHT × 类别基分 + SIGNAL_WEIGHT × distance，两者之和为 1。 */
    private static final double CATEGORY_WEIGHT = 0.7;

    private static final double SIGNAL_WEIGHT = 0.3;

    /**
     * @param seed         末次尝试的种子；{@code fuzzing()} 里 parseSeed 返回 null 时为 null
     * @param result       末次尝试的执行结果；一次都没执行到（invokeMethod 返回 null）时为 null
     * @param constraints  当次注入的约束，仅用于摘要进 hint，不参与分类
     */
    public FailureDiagnosis diagnose(Seed seed, InvokeMethodResult result, List<String> constraints) {
        FailureCategory category = classify(seed, result);
        Double distance = seed == null ? null : seed.getDistanceScore();
        double score = scoreOf(category, distance);
        return new FailureDiagnosis(category, score, messageOf(result), hintOf(seed, result, distance, constraints));
    }

    /**
     * 类别基分与 distance 的加权和，恒在 [0,1]。
     *
     * <p>选 0.7/0.3 的理由：类别是主导信号，distance 只提供类内排序。两个权重会让跨类别的
     * score 区间重叠（RUNTIME_EXCEPTION 的 [0.175, 0.475] 与 TARGET_UNREACHED 的 [0.28, 0.58]），
     * 这不构成问题，因为检索一律先按类别过滤，score 只在同类内比较。
     *
     * @param distanceScore 种子的 distance 分（Evaluator L162-173 产出，已是 [0,1]）；null 当 0 处理
     */
    public static double scoreOf(FailureCategory category, Double distanceScore) {
        double distance = distanceScore == null ? 0.0 : clamp01(distanceScore);
        return clamp01(CATEGORY_WEIGHT * category.baseScore() + SIGNAL_WEIGHT * distance);
    }

    private static FailureCategory classify(Seed seed, InvokeMethodResult result) {
        if (result == null) {
            // 种子都没构造出来 vs 构造出来了但一次都没执行到，是两件事
            return seed == null ? FailureCategory.COMPILE_ERROR : FailureCategory.TARGET_UNREACHED;
        }
        Throwable thrown = result.getThrowValue();
        if (thrown instanceof TestTimedOutException) {
            return FailureCategory.TIMEOUT;
        }
        if (thrown != null) {
            return FailureCategory.RUNTIME_EXCEPTION;
        }
        // resultStatus 为 null 意味着 afterInvokeMethod 没走到，没有任何"到达"的证据
        return ResultStatus.Reached.equals(result.getResultStatus())
                ? FailureCategory.REACHED_NOT_TRIGGERED
                : FailureCategory.TARGET_UNREACHED;
    }

    private static String messageOf(InvokeMethodResult result) {
        if (result == null || result.getThrowValue() == null) {
            return "";
        }
        String message = String.valueOf(result.getThrowValue());
        if (message.length() <= MAX_ERROR_MESSAGE_LENGTH) {
            return message;
        }
        return message.substring(0, MAX_ERROR_MESSAGE_LENGTH) + "…";
    }

    /**
     * 可观测信号的摘要，**不是**路径覆盖分析——那是本阶段之外的工作量。
     * 只把已经拿在手里的东西拼成一行，让 ConstraintRefiner 与事后报告有确定的输入。
     */
    private static String hintOf(Seed seed, InvokeMethodResult result, Double distance, List<String> constraints) {
        if (seed == null) {
            return "seed-not-constructed";
        }
        String status;
        if (result == null) {
            status = "no-result";
        } else if (ResultStatus.Reached.equals(result.getResultStatus())) {
            status = "Reached";
        } else {
            status = "NotReached";
        }
        return "distance=" + (distance == null ? 0.0 : distance)
                + ", status=" + status
                + ", constraints=" + (constraints == null ? 0 : constraints.size());
    }

    private static double clamp01(double value) {
        if (Double.isNaN(value)) {
            return 0.0;
        }
        return Math.min(1.0, Math.max(0.0, value));
    }
}
