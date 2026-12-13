package com.magneto.feedback;

/**
 * 一次失败诊断的结果（SPEC2 §3.2）。**不可变**：ConstraintRefiner 与 ExperienceStore
 * 都会持有它，可变对象会让"同一次诊断在不同环节被改成不同值"这种缺陷无从排查。
 */
public class FailureDiagnosis {

    private final FailureCategory category;

    /** [0,1]，越高表示越接近成功。算法见 {@link FailureDiagnoser#scoreOf}。 */
    private final double score;

    /** 末次异常的 toString，已截断；无异常时为空串（不是 null）。 */
    private final String errorMessage;

    /** 可观测信号的摘要，不是路径覆盖分析。无种子时为 {@code seed-not-constructed}。 */
    private final String uncoveredPathHint;

    public FailureDiagnosis(FailureCategory category, double score, String errorMessage, String uncoveredPathHint) {
        this.category = category;
        this.score = score;
        this.errorMessage = errorMessage == null ? "" : errorMessage;
        this.uncoveredPathHint = uncoveredPathHint == null ? "" : uncoveredPathHint;
    }

    public FailureCategory getCategory() {
        return category;
    }

    public double getScore() {
        return score;
    }

    public String getErrorMessage() {
        return errorMessage;
    }

    public String getUncoveredPathHint() {
        return uncoveredPathHint;
    }

    @Override
    public String toString() {
        return "FailureDiagnosis{category=" + category + ", score=" + score
                + ", errorMessage='" + errorMessage + "', uncoveredPathHint='" + uncoveredPathHint + "'}";
    }
}
