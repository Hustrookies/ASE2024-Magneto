package com.magneto.feedback;

/**
 * SPEC2 §3.2 的 5 个失败类别。
 *
 * <p>每个常量都对应 {@code StepFuzzRunner} 里一个**可观测**的信号组合，而不是凭空的语义标签。
 * 对应关系写在 {@link FailureDiagnoser#diagnose} 的判定顺序里，并由 FailureDiagnoserTest
 * 的输入组合逐个钉住。
 *
 * <p>{@link #baseScore()} 是"离成功多远"的序数编码，只用于同类别内的相对排序与分数区间检索。
 * 跨类别的 score 会重叠（例如 RUNTIME_EXCEPTION 配 distance=1.0 高于 TARGET_UNREACHED 配
 * distance=0.0），所以检索**一律先按类别过滤**，score 只在同类内比较——见
 * {@code ExperienceStore.retrieveTopK} 的说明。
 */
public enum FailureCategory {

    /** 生成的种子构造不出来（{@code FuzzParser.parseSeed} 返回 null，fuzzing() L398-400 的 else）。 */
    COMPILE_ERROR(0.00),

    /** 执行抛了异常（{@code InvokeMethodResult.getThrowValue() != null} 且不是超时）。 */
    RUNTIME_EXCEPTION(0.25),

    /** 未到达漏洞方法 Fᵢ₋₁（{@code ResultStatus.NotReached}，afterInvokeMethod L960-964）。 */
    TARGET_UNREACHED(0.40),

    /**
     * 末次执行的 {@code throwValue} 是 {@code TestTimedOutException}。
     *
     * <p><b>这个类别在实践中几乎不可达，原因有两条，都不是"预算够不够"</b>：
     * <ol>
     * <li>{@code StepFuzzRunner.validateInvokeResult}（L946-948）对 {@code TestTimedOutException}
     *     返回 {@code new ValidateResult(true, …)}——即「已到达 + 输入合法 + 超时」被那个
     *     **唯一的成功判据**判成成功，{@code fuzzing()} 返回非 null，闭环根本不启动；</li>
     * <li>{@code FuzzRunner.TIME_OUT = 90000 ms} 大于 B4 用的 60 s **步**预算，
     *     单次 invoke 在步预算内跑不到自己的超时。</li>
     * </ol>
     * 所以本类别只在「超时**且**同时 NotReached / 输入非法」时才可能被诊断出来，
     * 那种情形下超时确实是未到达的近因，标 TIMEOUT 不算误归因。保留它是为了 5 类枚举
     * 对 {@code throwValue} 的取值空间完备，而不是因为它会被观测到。
     */
    TIMEOUT(0.60),

    /** 到达了漏洞方法但没触发条件（{@code Reached} 而 validateInvokeResult 判失败）。 */
    REACHED_NOT_TRIGGERED(0.85);

    private final double baseScore;

    FailureCategory(double baseScore) {
        this.baseScore = baseScore;
    }

    public double baseScore() {
        return baseScore;
    }
}
