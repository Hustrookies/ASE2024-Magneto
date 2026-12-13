package com.magneto.feedback;

import com.magneto.fuzz.result.InvokeMethodResult;
import com.magneto.fuzz.seed.Seed;

/**
 * 一次完整 fuzz 尝试的结果，连同它留下的诊断信号。
 *
 * <p>为什么需要这个包装：{@code StepFuzzRunner.fuzzing()} 失败时返回 {@code null}，
 * 而它在返回之前已经把末次的 {@code Seed} 与 {@code InvokeMethodResult} 丢掉了
 * （L462 / L464）。SPEC2 §3.2 的 {@code diagnose(seed, result, constraints)} 需要这两样东西，
 * 所以调用方必须把它们连同结果一起交出来。
 *
 * <p>{@code result == null} 表示这次尝试失败——**这是闭环唯一使用的成功判据**。
 * 它等价于 {@code fuzzing()} 内部 L438 的 {@code validateInvokeResult} 判定，
 * 闭环不另立标准（SPEC2 §4 B4 验收第 4 条）。
 *
 * <p>因此本类**刻意不提供** {@code isSuccess()}：一个名字像成功判据、实现却是
 * {@code result != null} 的方法，正是评审时会 rightly 被怀疑成"第二套判据"的东西。
 * 调用方直接判 {@code getResult() != null}，判据只有一处、来源只有一处。
 *
 * @param <T> 成功时的产物类型；生产里是 {@code Pair<FuzzResult, Context>}
 */
public class AttemptOutcome<T> {

    private final T result;

    private final Seed lastSeed;

    private final InvokeMethodResult lastInvokeResult;

    public AttemptOutcome(T result, Seed lastSeed, InvokeMethodResult lastInvokeResult) {
        this.result = result;
        this.lastSeed = lastSeed;
        this.lastInvokeResult = lastInvokeResult;
    }

    public static <T> AttemptOutcome<T> success(T result, Seed lastSeed, InvokeMethodResult lastInvokeResult) {
        return new AttemptOutcome<>(result, lastSeed, lastInvokeResult);
    }

    public static <T> AttemptOutcome<T> failure(Seed lastSeed, InvokeMethodResult lastInvokeResult) {
        return new AttemptOutcome<>(null, lastSeed, lastInvokeResult);
    }

    public T getResult() {
        return result;
    }

    /** 末次尝试的种子；parseSeed 返回 null 时为 null，诊断器据此判 COMPILE_ERROR。 */
    public Seed getLastSeed() {
        return lastSeed;
    }

    /** 末次尝试的执行结果；一次都没执行到时为 null。 */
    public InvokeMethodResult getLastInvokeResult() {
        return lastInvokeResult;
    }
}
