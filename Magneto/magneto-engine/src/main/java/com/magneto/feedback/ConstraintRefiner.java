package com.magneto.feedback;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.EnumMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 按失败类别产出**增量**约束（SPEC2 §3.2）。
 *
 * <p><b>只增不剪。</b>SPEC2 §1 把「约束净化（支持度剪枝）」明确顺延到 1 月，理由是 k≤3 轮重试下
 * 每条约束的支持度证据太薄，测不出剪枝收益。所以本类**没有**支持度、置信度、剪枝或淘汰的概念，
 * 一个都没有：旧约束逐条原样保留在前，新增的追加在后。少一条、换一个顺序都算剪。
 *
 * <p><b>产出的是提示，不是取值。</b>D3/D4 的机制发现是：注入可复制的运行时取值会让模型逐字抄进
 * 种子，抹掉 fuzzer 的可变异入口（{@code the gpt answer} 里含 {@code <n>} 占位符的比例
 * off 35.0% → full-noinject 30.0% → full 10.6%）。所以这里的每条文本都是"该怎么做"的指导，
 * 不含 {@code field = "literal"} 这类可直接照抄的赋值，ConstraintRefinerTest 用正则钉住这一点。
 *
 * <p>纯函数：同一输入必给同一输出。带可变状态的 refiner 会让消融结果无法归因。
 */
public class ConstraintRefiner {

    /** SPEC2 §3.4：单次输出条数上限的默认值，防约束膨胀。 */
    public static final int DEFAULT_MAX = 5;

    /** 异常名在执行痕迹里的前缀，用作 errorMessage 为空时的兜底来源。 */
    private static final String THROW_VALUE_MARKER = "throwValue=";

    private static final Map<FailureCategory, List<String>> BASE_HINTS = baseHints();

    private final int maxNewConstraints;

    /** @param maxNewConstraints 单次新增上限；&le;0 会让闭环退化成空转，故 clamp 到 1 */
    public ConstraintRefiner(int maxNewConstraints) {
        this.maxNewConstraints = Math.max(1, maxNewConstraints);
    }

    /**
     * @param oldConstraints 当次注入的约束，可为 null（关掉投影注入时调用点传的就是 null）
     * @param d              本次失败的诊断
     * @param execTrace      末次执行痕迹（{@code InvokeMethodResult.toString()}），
     *                       仅在 errorMessage 为空时作为异常名的兜底来源
     * @return **合并后**的新列表：旧约束原样在前 + 至多 {@code maxNewConstraints} 条新增在后。
     *         入参列表不被修改。
     */
    public List<String> refine(List<String> oldConstraints, FailureDiagnosis d, String execTrace) {
        List<String> merged = new ArrayList<>(oldConstraints == null
                ? Collections.<String>emptyList() : oldConstraints);
        if (d == null || d.getCategory() == null) {
            return merged;
        }
        int oldSize = merged.size();
        // seen 同时覆盖"旧约束里已有的"与"本轮已加的"：定长 k=3 下同一个失败会被连续诊断三次，
        // 不去重的话 prompt 里会出现三行一模一样的约束，纯烧 token，还挤掉真正的新信息。
        Set<String> seen = new LinkedHashSet<>(merged);
        for (String hint : candidates(d, execTrace)) {
            if (merged.size() - oldSize >= maxNewConstraints) {
                break;
            }
            if (seen.add(hint)) {
                merged.add(hint);
            }
        }
        return merged;
    }

    private List<String> candidates(FailureDiagnosis d, String execTrace) {
        List<String> hints = new ArrayList<>();
        if (d.getCategory() == FailureCategory.RUNTIME_EXCEPTION) {
            hints.add(runtimeHint(simpleThrowableName(d.getErrorMessage(), execTrace)));
        }
        hints.addAll(BASE_HINTS.get(d.getCategory()));
        return hints;
    }

    private static String runtimeHint(String throwableName) {
        return throwableName == null
                ? "The previously generated seed raised an exception before the target method returned. "
                        + "Remove whichever input produces it and keep every other field as it was."
                : "The previously generated seed threw " + throwableName + " before the target method returned. "
                        + "Read what that exception complains about and remove whichever input produces it, "
                        + "keeping every other field as it was.";
    }

    /**
     * 从 {@code java.lang.IllegalStateException: boom} 取出 {@code IllegalStateException}。
     * 只取简单类名：整包名塞进 prompt 纯占 token，对模型没有额外信息量。
     */
    private static String simpleThrowableName(String errorMessage, String execTrace) {
        String source = errorMessage == null ? "" : errorMessage.trim();
        if (source.isEmpty()) {
            source = throwableFromTrace(execTrace);
        }
        if (source.isEmpty()) {
            return null;
        }
        int colon = source.indexOf(':');
        String type = colon > 0 ? source.substring(0, colon) : source;
        int dot = type.lastIndexOf('.');
        String simple = dot >= 0 ? type.substring(dot + 1) : type;
        simple = simple.trim();
        return simple.isEmpty() ? null : simple;
    }

    /** execTrace 形如 {@code InvokeMethodResult{resultStatus=Reached, throwValue=java.lang.X: y, …}}。 */
    private static String throwableFromTrace(String execTrace) {
        if (execTrace == null) {
            return "";
        }
        int at = execTrace.indexOf(THROW_VALUE_MARKER);
        if (at < 0) {
            return "";
        }
        String rest = execTrace.substring(at + THROW_VALUE_MARKER.length());
        int comma = rest.indexOf(',');
        String value = (comma > 0 ? rest.substring(0, comma) : rest).trim();
        // toString() 在没有异常时打印 throwValue=null，把它当成"没有信息"而不是字面量
        return value.isEmpty() || "null".equals(value) ? "" : value;
    }

    private static Map<FailureCategory, List<String>> baseHints() {
        Map<FailureCategory, List<String>> hints = new EnumMap<>(FailureCategory.class);
        hints.put(FailureCategory.COMPILE_ERROR, Arrays.asList(
                "The previously generated seed could not be constructed at all. Emit only fields and "
                        + "arguments whose declared types are visible in the code shown above.",
                "Do not invent constructors, factory methods, setters or enum constants that the shown "
                        + "source does not declare.",
                "Keep nested objects shallow: a single level of nesting is far easier to construct "
                        + "correctly than a deep object graph."));
        hints.put(FailureCategory.RUNTIME_EXCEPTION, Arrays.asList(
                "Prefer the shortest object graph that still reaches the target method, so fewer "
                        + "intermediate calls get a chance to throw.",
                "Keep the receiver and the guards on the path as they were; only the argument that "
                        + "provokes the exception should change.",
                "If the exception comes from a validation or bounds check, choose an input that sits "
                        + "comfortably inside the accepted range rather than at its edge."));
        hints.put(FailureCategory.TARGET_UNREACHED, Arrays.asList(
                "The vulnerable method was never entered. Make sure every receiver along the call path "
                        + "is non-null by the time its call site is reached.",
                "Identify the guard conditions on the path to the target method and choose inputs that "
                        + "satisfy all of them at the same time, not one at a time.",
                "Prefer building the receiver the same way the surrounding code builds it, such as "
                        + "through its factory or builder, rather than through a bare constructor."));
        hints.put(FailureCategory.TIMEOUT, Arrays.asList(
                "The previous seed ran until the per-invocation timeout. Prefer smaller and shallower "
                        + "object graphs so that a single call finishes quickly.",
                "Avoid arguments that make the callee loop or allocate heavily, such as very large "
                        + "collections or deeply nested text.",
                "Keep the receiver and the path guards as they were; only shrink the amount of data "
                        + "being processed."));
        hints.put(FailureCategory.REACHED_NOT_TRIGGERED, Arrays.asList(
                "The vulnerable method was entered but the triggering condition was not met. Vary the "
                        + "arguments that flow directly into the vulnerable call.",
                "Keep the receiver and the path guards unchanged so the call still reaches the target; "
                        + "only the payload reaching the sink should differ.",
                "Consider boundary and degenerate inputs for the vulnerable parameter, since the "
                        + "unsafe check usually fails only at an edge."));
        return Collections.unmodifiableMap(hints);
    }
}
