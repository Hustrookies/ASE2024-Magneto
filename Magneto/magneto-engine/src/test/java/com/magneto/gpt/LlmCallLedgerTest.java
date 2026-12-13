package com.magneto.gpt;

import org.junit.After;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

/**
 * SPEC2 §3.4 的 LLM 计数铁律：反馈相关请求写入独立文件 output/feedback-llm-calls.txt，
 * **不得混入** output/llm-calls.txt，两者无重复计数。
 *
 * 这条口径由**构造**保证而不是由约定保证：recordRealRequest 里的三元自增使每个真实请求
 * 恰好落进一个计数器。若两臂口径不同，跨臂的 LLM 成本比较就毫无意义——阶段 A 的 bug #7
 * 正是这么来的。
 *
 * 本类被测对象刻意不引用 GlobalConfiguration 与 SpringUtil：那两者的静态初始化需要 Spring
 * 上下文，一旦引用，本测试连类都加载不了。输出目录一律由调用方传入。
 */
public class LlmCallLedgerTest {

    @Rule
    public TemporaryFolder tmp = new TemporaryFolder();

    @After
    public void clearDumpProperty() {
        System.clearProperty(LlmCallLedger.PROMPT_DUMP_PROPERTY);
        LlmCallLedger.reset();
    }

    @Test
    public void aFeedbackRequestIsCountedOnlyByTheFeedbackCounter() {
        LlmCallLedger.reset();

        LlmCallLedger.recordRealRequest(false);
        LlmCallLedger.recordRealRequest(true);
        LlmCallLedger.recordRealRequest(true);

        assertEquals("llm-calls.txt 口径不得含反馈请求", 1, LlmCallLedger.getTotalAskCount());
        assertEquals("feedback-llm-calls.txt 口径", 2, LlmCallLedger.getTotalFeedbackAskCount());
        assertEquals("两口径之和必须等于真实请求总数（无重复、无遗漏）",
                3, LlmCallLedger.getTotalAskCount() + LlmCallLedger.getTotalFeedbackAskCount());
    }

    @Test
    public void countersStartAtZeroAfterReset() {
        LlmCallLedger.recordRealRequest(false);
        LlmCallLedger.recordRealRequest(true);
        LlmCallLedger.recordCacheHit(false);
        LlmCallLedger.recordCacheHit(true);

        LlmCallLedger.reset();

        assertEquals(0, LlmCallLedger.getTotalAskCount());
        assertEquals(0, LlmCallLedger.getTotalFeedbackAskCount());
        assertEquals(0L, LlmCallLedger.getCacheHitCount());
        assertEquals(0L, LlmCallLedger.getFeedbackCacheHitCount());
    }

    /**
     * 缓存命中不是真实 API 请求：不发、不计费，所以两个请求计数器都不该动。
     * 但命中数必须单独可见——否则报告里"重试跑了却没花钱"会看起来像计数漏了。
     */
    @Test
    public void cacheHitsAreCountedSeparatelyFromRealRequests() {
        LlmCallLedger.reset();

        LlmCallLedger.recordCacheHit(false);
        LlmCallLedger.recordCacheHit(true);
        LlmCallLedger.recordCacheHit(true);
        LlmCallLedger.recordRealRequest(true);

        assertEquals(1L, LlmCallLedger.getCacheHitCount());
        assertEquals(2L, LlmCallLedger.getFeedbackCacheHitCount());
        assertEquals("缓存命中不得计入真实请求", 0, LlmCallLedger.getTotalAskCount());
        assertEquals(1, LlmCallLedger.getTotalFeedbackAskCount());
    }

    @Test
    public void promptDumpIsDisabledByDefault() throws Exception {
        System.clearProperty(LlmCallLedger.PROMPT_DUMP_PROPERTY);

        File dumped = LlmCallLedger.dumpPromptIfEnabled("some prompt", false, tmp.getRoot());

        assertNull("未开启 -Dmagneto.prompt.dump 时不得落盘", dumped);
        assertFalse("未开启时连 prompts 目录都不该建出来",
                new File(tmp.getRoot(), LlmCallLedger.PROMPT_DIR_NAME).exists());
    }

    /**
     * 以 sha256(prompt) 前 16 位作文件名，使 Task 11 的「prompt 集合 diff」退化成 ls 比较：
     * 文件名集合相等即蕴含 prompt 内容集合相等。
     */
    @Test
    public void identicalPromptsMapToTheSameDumpFileName() throws Exception {
        System.setProperty(LlmCallLedger.PROMPT_DUMP_PROPERTY, "true");
        String prompt = "```java\nclass A {}\n```\nreach the vulnerable method";

        File first = LlmCallLedger.dumpPromptIfEnabled(prompt, false, tmp.getRoot());
        File second = LlmCallLedger.dumpPromptIfEnabled(prompt, false, tmp.getRoot());
        File other = LlmCallLedger.dumpPromptIfEnabled(prompt + " ", false, tmp.getRoot());

        assertEquals("同一 prompt 必须映射到同一文件名", first.getName(), second.getName());
        assertNotEquals("不同 prompt 必须映射到不同文件名", first.getName(), other.getName());
        assertEquals("落盘内容必须是 prompt 原文", prompt,
                new String(Files.readAllBytes(first.toPath()), StandardCharsets.UTF_8));
        assertEquals("同一 prompt 写两次只应留一份文件（另加 different 的那份）",
                2, new File(tmp.getRoot(), LlmCallLedger.PROMPT_DIR_NAME).listFiles().length);
    }

    /**
     * 反馈 prompt 必须与基线 prompt 分文件名，否则 Task 11 拿 k=3 的产物去和 f18be25f
     * 比时，反馈 prompt 会混进基线集合，把"k=0 与基线等价"这条判据污染掉。
     */
    @Test
    public void aFeedbackPromptIsDistinguishableFromABaselinePrompt() throws Exception {
        System.setProperty(LlmCallLedger.PROMPT_DUMP_PROPERTY, "true");
        String prompt = "identical prompt text";

        File baseline = LlmCallLedger.dumpPromptIfEnabled(prompt, false, tmp.getRoot());
        File feedback = LlmCallLedger.dumpPromptIfEnabled(prompt, true, tmp.getRoot());

        assertNotEquals("同一 prompt 在两个 scope 下必须落在不同文件", baseline.getName(), feedback.getName());
        assertTrue(baseline.getName().endsWith(".txt"));
        assertTrue(feedback.getName().endsWith(".feedback.txt"));
        assertEquals(2, new File(tmp.getRoot(), LlmCallLedger.PROMPT_DIR_NAME).listFiles().length);
    }

    /**
     * 埋点/落盘失败绝不能影响 fuzz 主流程——与 ProjectionStepLog.append 的 catch(Throwable)
     * 同一纪律。一个只读目录或磁盘满不该让整条链在重试中途崩掉，而 JVM 仍然 exit 0。
     */
    @Test
    public void anUnwritableOutputDirDoesNotPropagateTheFailure() throws Exception {
        System.setProperty(LlmCallLedger.PROMPT_DUMP_PROPERTY, "true");
        File notADirectory = tmp.newFile("i-am-a-file");

        File dumped = LlmCallLedger.dumpPromptIfEnabled("p", false, notADirectory);

        assertNull("写不进去时返回 null，不抛异常", dumped);
        assertTrue(notADirectory.isFile());
    }
}
