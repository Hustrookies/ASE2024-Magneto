package com.magneto.gpt;

import cn.hutool.core.io.FileUtil;
import cn.hutool.crypto.digest.DigestUtil;
import lombok.extern.slf4j.Slf4j;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * LLM 请求的计数与 prompt 落盘（SPEC2 §3.4 的计数铁律、§4 B4 任务 1）。
 *
 * <p>两个计数器**互斥**：{@link #recordRealRequest(boolean)} 里的三元自增使每个真实 API 请求
 * 恰好落进其中一个。这不是风格偏好——阶段 A 的 bug #7 就是两臂 LLM 口径不同，导致跨臂成本
 * 比较毫无意义；反馈闭环的 k=3 臂若把重试请求混进 {@code llm-calls.txt}，同一个 bug 会原样复发。
 *
 * <p>缓存命中单独计数而不计入请求数：{@code GPTSolver} 的 prompt 缓存命中时根本不发 API，
 * 既不计费也就不该计为请求。但命中数必须可见，否则报告里「重试跑了却没花钱」会看起来像漏计。
 *
 * <p><b>本类刻意不引用 {@code GlobalConfiguration} 与 {@code SpringUtil}</b>：那两者的静态初始化
 * 都要 {@code SpringUtil.getBean(ConfigProperty.class)}，无 Spring 上下文时触碰即
 * {@code ExceptionInInitializerError}。输出目录一律由调用方作参数传入，这样本类的口径可以被
 * 单测钉住，而不是只能靠人读代码相信它。
 */
@Slf4j
public final class LlmCallLedger {

    /** 开启 prompt 落盘的 JVM 属性。默认关闭，保证未显式开启时产物与基线一致。 */
    public static final String PROMPT_DUMP_PROPERTY = "magneto.prompt.dump";

    /** prompt 落盘的子目录名，位于 OUTPUT_DIR 下。 */
    public static final String PROMPT_DIR_NAME = "prompts";

    /** 文件名取 sha256 的前这么多位：足够避免碰撞，又短到能一眼比对。 */
    private static final int HASH_PREFIX_LENGTH = 16;

    private static final AtomicInteger TOTAL_ASK_COUNT = new AtomicInteger();

    private static final AtomicInteger TOTAL_FEEDBACK_ASK_COUNT = new AtomicInteger();

    private static final AtomicLong CACHE_HIT_COUNT = new AtomicLong();

    private static final AtomicLong FEEDBACK_CACHE_HIT_COUNT = new AtomicLong();

    private LlmCallLedger() {
    }

    /**
     * 记一次**真实发出的** API 请求。feedback 为真时只进反馈计数器，为假时只进基线计数器——
     * 两者之和恒等于真实请求总数，这就是「无重复计数」由构造保证的地方。
     */
    public static void recordRealRequest(boolean feedback) {
        if (feedback) {
            TOTAL_FEEDBACK_ASK_COUNT.incrementAndGet();
        } else {
            TOTAL_ASK_COUNT.incrementAndGet();
        }
    }

    /** 记一次 prompt 缓存命中。不是真实请求，故两个请求计数器都不动。 */
    public static void recordCacheHit(boolean feedback) {
        if (feedback) {
            FEEDBACK_CACHE_HIT_COUNT.incrementAndGet();
        } else {
            CACHE_HIT_COUNT.incrementAndGet();
        }
    }

    /** 非反馈的真实 API 请求数，即 {@code output/llm-calls.txt} 的值。 */
    public static int getTotalAskCount() {
        return TOTAL_ASK_COUNT.get();
    }

    /** 反馈 scope 内的真实 API 请求数，即 {@code output/feedback-llm-calls.txt} 的值。 */
    public static int getTotalFeedbackAskCount() {
        return TOTAL_FEEDBACK_ASK_COUNT.get();
    }

    public static long getCacheHitCount() {
        return CACHE_HIT_COUNT.get();
    }

    public static long getFeedbackCacheHitCount() {
        return FEEDBACK_CACHE_HIT_COUNT.get();
    }

    /** 仅供测试：生产代码从不调用，否则跨 rep 的计数会被抹掉。 */
    public static void reset() {
        TOTAL_ASK_COUNT.set(0);
        TOTAL_FEEDBACK_ASK_COUNT.set(0);
        CACHE_HIT_COUNT.set(0);
        FEEDBACK_CACHE_HIT_COUNT.set(0);
    }

    /**
     * 把 prompt 原文落盘，文件名取其 sha256 前 16 位。
     *
     * <p>用内容哈希作文件名是有目的的：这样一来「prompt 集合是否相等」退化成 {@code ls} 的比较，
     * 文件名集合相等即蕴含内容集合相等。B4 验收第 5 条要拿当前 jar（k=0）的 prompt 集合与
     * {@code f18be25f} 的快照做 diff，靠的就是这一点。
     *
     * <p>反馈 prompt 加 {@code .feedback} 中缀，使它不会混进基线集合污染那条 diff。
     *
     * @return 落盘的文件；未开启、或写失败时返回 {@code null}
     */
    public static File dumpPromptIfEnabled(String prompt, boolean feedback, File outputDir) {
        if (!Boolean.getBoolean(PROMPT_DUMP_PROPERTY)) {
            return null;
        }
        try {
            File dir = FileUtil.file(outputDir, PROMPT_DIR_NAME);
            String name = DigestUtil.sha256Hex(prompt.getBytes(StandardCharsets.UTF_8))
                    .substring(0, HASH_PREFIX_LENGTH)
                    + (feedback ? ".feedback.txt" : ".txt");
            File file = FileUtil.file(dir, name);
            FileUtil.writeUtf8String(prompt, file);
            return file;
        } catch (Throwable t) {
            // 落盘是纯观测，失败绝不能影响 fuzz 主流程（与 ProjectionStepLog.append 同一纪律）
            log.warn("PromptDumpError: {}", t.toString());
            return null;
        }
    }
}
