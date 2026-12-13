package com.magneto.feedback;

import java.util.List;

/**
 * 「带着这组约束跑一次完整 fuzz」的抽象。
 *
 * <p>把重试循环与 {@code StepFuzzRunner.fuzzing()} 隔开的唯一目的：让整条闭环控制流
 * 可以在没有 Soot、没有 classloader、没有 Spring 的情况下被单测。生产实现是一句 lambda，
 * 测试实现是一个脚本化的替身。
 *
 * @param <T> 成功时的产物类型
 */
public interface FuzzAttempt<T> {

    /**
     * @param constraints 本轮要注入 prompt 的约束（上一轮的约束 + 精炼出的增量 + 检索到的经验）
     * @return 本次尝试的结果与其留下的诊断信号；不得返回 null
     */
    AttemptOutcome<T> run(List<String> constraints) throws Exception;
}
