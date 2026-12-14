package com.magneto.feedback;

import com.magneto.fuzz.result.InvokeMethodResult;
import com.magneto.fuzz.seed.Seed;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * 断点步骤完整 fuzz 失败后的**定长**「诊断 → 精炼约束 → 检索经验 → 重试」循环（SPEC2 §3.3）。
 *
 * <p><b>定长，不是自主编排。</b>SPEC2 §1 把 ReAct 式的 Fuzzing Supervisor 明确顺延到 1 月，
 * 理由是决策的不确定性会破坏阶段 B 统计结论的归因。这里循环次数就是 {@code maxRetries}，
 * 一次不多一次不少——{@code itGivesUpAfterExactlyMaxRetriesAttempts} 钉住这一点。
 *
 * <p><b>闭环不定义"什么算成功"。</b>唯一的判据是 {@code attempt.run(...)} 返回的
 * {@code result} 是否为 null，而生产实现里那就是 {@code StepFuzzRunner.fuzzing()} 的返回值，
 * 其内部 L438 已经用 {@code validateInvokeResult} 把过关。本类**不引用**
 * {@code ValidateResult}、不调用任何校验方法、不重新包装结果——验收第 4 条要求的就是这个。
 *
 * <p><b>异常一律冒泡。</b>{@code StepFuzzRunner} L177-184 对单次合成的异常有专门兜底，
 * 那是因为"本该验证的步骤被静默跳过"违反设计红线；这里若把异常吞掉当成"又一次失败"，
 * 就会把一个真实的工具故障记成"闭环无效"，污染验收第 10 条的措辞判定。
 * 一个说谎的阴性结论比一轮失败的 rep 贵得多。
 *
 * @param <T> 由调用方决定，本类不关心其类型——这正是它能被纯单测覆盖的原因
 */
public class FeedbackRetryLoop {

    private final int maxRetries;

    private final int experienceK;

    private final FailureDiagnoser diagnoser;

    private final ConstraintRefiner refiner;

    private final ExperienceStore store;

    private final FeedbackTriggerLog triggerLog;

    public FeedbackRetryLoop(int maxRetries, int experienceK, FailureDiagnoser diagnoser,
                             ConstraintRefiner refiner, ExperienceStore store,
                             FeedbackTriggerLog triggerLog) {
        this.maxRetries = maxRetries;
        this.experienceK = experienceK;
        this.diagnoser = diagnoser;
        this.refiner = refiner;
        this.store = store;
        this.triggerLog = triggerLog;
    }

    /**
     * @param initialConstraints 基线那轮用的约束，可为 null（关掉投影注入时就是 null）
     * @param baselineOutcome    基线尝试的结果与信号；调用方只在它失败时才调用本方法
     * @param state              就地填写 triggered / retries / lastCategory / flipped，
     *                           由调用方拷进 {@code StepRecord} 的三个 feedback_* 字段
     * @return 某次重试成功的产物（**与 attempt 返回的同一对象**），或 null
     */
    public <T> T retry(List<String> initialConstraints, String caseId, int step,
                       AttemptOutcome<T> baselineOutcome, FeedbackState state,
                       FuzzAttempt<T> attempt) throws Exception {
        // k=0 时整段短路：不诊断、不精炼、不检索、不写经验、不写触发日志、不动 state。
        // 这就是 B4 验收第 5 条「与 f18be25f 逐字节等价」的进程内证据——
        // 没有生成任何新 prompt，prompt 集合自然不可能改变。
        if (maxRetries <= 0 || baselineOutcome == null) {
            return null;
        }
        T result = baselineOutcome.getResult();
        if (result != null) {
            return result;   // 基线就成功了，不该进闭环（调用方也不会调）
        }

        Seed seed = baselineOutcome.getLastSeed();
        InvokeMethodResult invoke = baselineOutcome.getLastInvokeResult();
        List<String> constraints = initialConstraints;
        state.setTriggered(true);

        // 收尾必须放在 finally 里：attempt.run() 抛异常（askGPT 的 IOException 是现实场景）时，
        // 异常会一路传到 StepFuzzRunner 的外层 catch(Throwable)，它 break 掉整条链并**跳过**
        // if(projectionActive) 的埋点块，而 JVM 仍 exit 0、批次仍记 ok。触发日志是这条链上
        // "闭环确实跑过"唯一的落盘证据，丢了就分不清"没效果"和"没跑起来"（SPEC2 §3.3）。
        try {
            for (int r = 1; r <= maxRetries && result == null; r++) {
                FailureDiagnosis diagnosis = diagnoser.diagnose(seed, invoke, constraints);
                state.setRetries(r);
                state.setLastCategory(diagnosis.getCategory());

                List<ExperienceRecord> hints = store.retrieveTopK(diagnosis.getCategory(),
                        ExperienceStore.bandOf(diagnosis.getScore()), experienceK);
                constraints = refiner.refine(withHints(constraints, hints), diagnosis, execTraceOf(invoke));

                AttemptOutcome<T> outcome = attempt.run(constraints);
                result = outcome.getResult();
                seed = outcome.getLastSeed();
                invoke = outcome.getLastInvokeResult();

                store.record(new ExperienceRecord(caseId, step, diagnosis.getCategory(), diagnosis.getScore(),
                        constraints, result != null ? ExperienceStore.OUTCOME_SUCCESS
                                : ExperienceStore.OUTCOME_FAILURE));
            }

        } finally {
            // 触发日志每次进入分支只写一行，retries 与 flipped 是这一行的两列。
            // 行数 = 触发次数，第 5 列为 true 的行数 = 翻转次数；验收第 10 条的措辞闸门
            // 完全建立在这两个数上。抛异常时 flipped 必为 false，retries 停在出事那一轮。
            // onTrigger 内部自带 catch(Throwable)，不会覆盖原始异常。
            state.setFlipped(result != null);
            triggerLog.onTrigger(caseId, step, state.getLastCategory(), state.getRetries(), state.isFlipped());
        }
        return result;
    }

    /**
     * 把检索到的历史经验并进当前约束，**只增不剪**且去重。
     *
     * <p>去重不是优化：定长 k=3 下同一条经验会被连续检索三次，不去重的话 prompt 里
     * 会出现三行一模一样的文本，纯烧 token 还会挤掉真正的新信息（上限只有 5 条）。
     */
    private static List<String> withHints(List<String> constraints, List<ExperienceRecord> hints) {
        if (hints.isEmpty()) {
            return constraints;
        }
        Set<String> merged = new LinkedHashSet<>(constraints == null
                ? Collections.<String>emptyList() : constraints);
        for (ExperienceRecord record : hints) {
            if (record.getConstraints() != null) {
                merged.addAll(record.getConstraints());
            }
        }
        return new ArrayList<>(merged);
    }

    /** {@code InvokeMethodResult.toString()} 已含 resultStatus / throwValue / returnValue。 */
    private static String execTraceOf(InvokeMethodResult invoke) {
        return invoke == null ? "seed-not-constructed" : String.valueOf(invoke);
    }
}
