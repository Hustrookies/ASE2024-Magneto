package com.magneto.feedback;

import com.magneto.fuzz.result.InvokeMethodResult;
import com.magneto.fuzz.result.ResultStatus;
import com.magneto.fuzz.seed.Seed;
import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

/**
 * SPEC2 §3.3 的定长重试循环。
 *
 * <p>本类被测对象是**泛型**的（{@code T} 在测试里就是 {@code String}），所以整条闭环控制流
 * 可以在没有 Soot、没有 classloader、没有 Spring 的情况下被测——这是把它从 StepFuzzRunner
 * 里抽出来的全部理由。
 *
 * <p>最关键的一条是 {@link #itReturnsTheVeryObjectTheAttemptProduced}：它用 assertSame 钉住
 * 验收第 4 条「重试路径复用 validateInvokeResult，未新造成功判据」。闭环只判断
 * 「attempt 返回的是不是 null」，而 attempt 内部（即 StepFuzzRunner.fuzzing → validateInvokeResult）
 * 才是决定"什么算成功"的唯一地方。
 */
public class FeedbackRetryLoopTest {

    @Rule
    public TemporaryFolder tmp = new TemporaryFolder();

    private CountingDiagnoser diagnoser;
    private RecordingRefiner refiner;
    private ExperienceStore store;
    private FeedbackTriggerLog triggerLog;

    /**
     * 本测试的固定诊断分数与它所在的 band。
     * 基线信号是 distance=0.5 + Reached + 无异常 → REACHED_NOT_TRIGGERED，
     * score = 0.7×0.85 + 0.3×0.5 = 0.745，落在 [0.6, 0.8) 这个 band。
     * 检索用的 band 必须由它算出来：写死 0.8 会一条都检索不到，而那条测试断言的是
     * "contains"，检索不到时它会假红而不是假绿——但预置经验的那个测试会假绿。
     */
    private static final double BASELINE_SCORE =
            FailureDiagnoser.scoreOf(FailureCategory.REACHED_NOT_TRIGGERED, 0.5);
    private static final double BASELINE_BAND = ExperienceStore.bandOf(BASELINE_SCORE);

    /** 末次尝试留下的信号：Reached 但未触发，即 REACHED_NOT_TRIGGERED。 */
    private AttemptOutcome<String> failedBaseline() {
        Seed seed = new Seed();
        seed.setDistanceScore(0.5);
        InvokeMethodResult result = new InvokeMethodResult();
        result.setResultStatus(ResultStatus.Reached);
        return AttemptOutcome.failure(seed, result);
    }

    @Before
    public void setUp() {
        diagnoser = new CountingDiagnoser();
        refiner = new RecordingRefiner(ConstraintRefiner.DEFAULT_MAX);
        store = new ExperienceStore(new File(tmp.getRoot(), "store.jsonl"));
        triggerLog = new FeedbackTriggerLog(tmp.getRoot(), true);
    }

    private FeedbackRetryLoop loop(int maxRetries) {
        return new FeedbackRetryLoop(maxRetries, 3, diagnoser, refiner, store, triggerLog);
    }

    private List<String> triggerLines() throws IOException {
        File f = triggerLog.getFile();
        return f == null || !f.isFile()
                ? Collections.<String>emptyList()
                : Files.readAllLines(f.toPath(), StandardCharsets.UTF_8);
    }

    // ---------- k=0 短路：验收第 5 条的进程内证据 ----------

    /**
     * 这是"k=0 时与 f18be25f 逐字节等价"的**进程内**证据：闭环连诊断都没启动，
     * attempt 一次都没被调用，触发日志一行都没写，state 完全没被动过。
     * 没有新 prompt 被生成，所以 prompt 集合不可能改变。
     */
    @Test
    public void maxRetriesZeroShortCircuitsBeforeAnyDiagnosis() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList("should-never-be-used"));
        FeedbackState state = new FeedbackState();

        String result = loop(0).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, attempt);

        assertNull(result);
        assertEquals("诊断器一次都不该被调用", 0, diagnoser.calls);
        assertEquals("精炼器一次都不该被调用", 0, refiner.calls);
        assertEquals("attempt 一次都不该被调用", 0, attempt.calls);
        assertEquals("经验库一条都不该写", 0, store.size());
        assertTrue("触发日志一行都不该写", triggerLines().isEmpty());
        assertFalse("state 不该被动过", state.isTriggered());
        assertEquals(0, state.getRetries());
        assertNull(state.getLastCategory());
        assertFalse(state.isFlipped());
    }

    /** Review Focus 3：负数必须与 0 的观测行为完全一致，不能多出任何一条分支。 */
    @Test
    public void aNegativeMaxRetriesBehavesExactlyLikeZero() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList("x"));
        FeedbackState state = new FeedbackState();

        String result = loop(-5).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, attempt);

        assertNull(result);
        assertEquals(0, diagnoser.calls);
        assertEquals(0, attempt.calls);
        assertTrue(triggerLines().isEmpty());
        assertFalse(state.isTriggered());
    }

    // ---------- 定长语义 ----------

    @Test
    public void itStopsAsSoonAsAnAttemptSucceeds() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, "SUCCESS-2"));
        FeedbackState state = new FeedbackState();

        String result = loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, attempt);

        assertEquals("SUCCESS-2", result);
        assertEquals("第 2 次成功就该停，不该跑满 3 次", 2, attempt.calls);
        assertEquals(2, state.getRetries());
        assertTrue("从失败翻成成功", state.isFlipped());
        assertTrue(state.isTriggered());
    }

    @Test
    public void itGivesUpAfterExactlyMaxRetriesAttempts() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, null, null));
        FeedbackState state = new FeedbackState();

        String result = loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, attempt);

        assertNull(result);
        assertEquals("定长就是定长：不多跑一次也不少跑一次", 3, attempt.calls);
        assertEquals(3, state.getRetries());
        assertFalse(state.isFlipped());
    }

    /**
     * 验收第 4 条的核心。assertSame 证明闭环没有对结果做任何再校验、再包装、再判定：
     * 「什么算成功」只由 attempt 内部（StepFuzzRunner.fuzzing → validateInvokeResult L815）决定。
     * 若这里换成 assertEquals，一个把结果重新包装或重新判定的实现也能通过——那就等于新造了成功判据。
     */
    @Test
    public void itReturnsTheVeryObjectTheAttemptProduced() throws Exception {
        final String sentinel = new String("the-exact-object");
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.<String>asList(null, sentinel));
        FeedbackState state = new FeedbackState();

        String result = loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, attempt);

        assertSame("必须是 attempt 产出的那个对象本身，不是副本也不是重新判定的结果",
                sentinel, result);
    }

    // ---------- 约束只增不剪在运行时的表现 ----------

    @Test
    public void eachRetrySeesConstraintsThatOnlyGrow() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, null, null));
        List<String> initial = Arrays.asList("alpha", "beta");

        loop(3).retry(initial, "CVE-X", 2, failedBaseline(), new FeedbackState(), attempt);

        assertEquals(3, attempt.received.size());
        assertEquals("第一次重试必须以初始约束为前缀", initial,
                attempt.received.get(0).subList(0, initial.size()));
        for (int i = 1; i < attempt.received.size(); i++) {
            List<String> previous = attempt.received.get(i - 1);
            List<String> current = attempt.received.get(i);
            assertTrue("第 " + (i + 1) + " 次重试的约束必须不短于上一次",
                    current.size() >= previous.size());
            assertEquals("第 " + (i + 1) + " 次重试必须以上一次的全部约束为前缀（只增不剪）",
                    previous, current.subList(0, previous.size()));
        }
    }

    @Test
    public void eachRetrySeesAtMostMaxNewConstraints() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, null, null));
        List<String> initial = Arrays.asList("alpha");

        loop(3).retry(initial, "CVE-X", 2, failedBaseline(), new FeedbackState(), attempt);

        int previousSize = initial.size();
        for (List<String> seen : attempt.received) {
            assertTrue("单次新增不得超过 refiner 的上限 5（实得 " + (seen.size() - previousSize) + "）",
                    seen.size() - previousSize <= ConstraintRefiner.DEFAULT_MAX);
            previousSize = seen.size();
        }
    }

    // ---------- 触发计数：验收第 7 条与措辞闸门（第 10 条）的数据源 ----------

    /**
     * SPEC2 §3.5 是"每次进入重试分支追加一行"，不是一次重试一行。
     * 行数 = 触发次数，第 5 列为 true 的行数 = 翻转次数；验收第 10 条的措辞闸门
     * 完全建立在这两个数上，写错一处就会把"阴性"报成"机制未生效"或反之。
     */
    @Test
    public void oneTriggerWritesExactlyOneLineCarryingTheFinalOutcome() throws Exception {
        loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(),
                new FeedbackState(), new ScriptedAttempt(Arrays.asList(null, null, null)));
        List<String> afterFailure = triggerLines();
        assertEquals("三次重试全失败也只写一行", 1, afterFailure.size());
        assertEquals("false", afterFailure.get(0).split("\t", -1)[4]);

        // 换一套 store / triggerLog。必须换**子目录**而不是同名文件：
        // TRUNCATED_THIS_RUN 守卫按绝对路径去重，同一 JVM 内同一文件只清空一次
        // （那正是守卫的语义），沿用同名文件会把上一段的那一行一起算进来。
        File second = tmp.newFolder("second");
        store = new ExperienceStore(new File(second, "store.jsonl"));
        triggerLog = new FeedbackTriggerLog(second, true);
        loop(3).retry(Arrays.asList("alpha"), "CVE-Y", 3, failedBaseline(),
                new FeedbackState(), new ScriptedAttempt(Arrays.asList(null, "OK")));
        List<String> afterFlip = triggerLines();
        assertEquals(1, afterFlip.size());
        String[] columns = afterFlip.get(0).split("\t", -1);
        assertEquals("CVE-Y", columns[0]);
        assertEquals("3", columns[1]);
        assertEquals("末次诊断的类别必须落进第 3 列", "REACHED_NOT_TRIGGERED", columns[2]);
        assertEquals("实际重试次数落进第 4 列", "2", columns[3]);
        assertEquals("翻转必须落进第 5 列", "true", columns[4]);
    }

    // ---------- 经验库：写与读都要真的发生 ----------

    @Test
    public void experienceIsRecordedOncePerRetryAttempt() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, null, null));

        loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), new FeedbackState(), attempt);

        assertEquals("SPEC2 §3.3 的 record 在循环体内，每轮一条", 3, store.size());
        List<ExperienceRecord> all = store.retrieveTopK(FailureCategory.REACHED_NOT_TRIGGERED,
                BASELINE_BAND, 10);
        assertEquals(3, all.size());
        for (ExperienceRecord r : all) {
            assertEquals("CVE-X", r.getCaseId());
            assertEquals(2, r.getStep());
            assertEquals("全失败时每条经验的 outcome 都是 FAILURE",
                    ExperienceStore.OUTCOME_FAILURE, r.getOutcome());
        }
    }

    @Test
    public void aFlippedRetryIsRecordedAsASuccess() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, "OK"));

        loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), new FeedbackState(), attempt);

        List<ExperienceRecord> all = store.retrieveTopK(FailureCategory.REACHED_NOT_TRIGGERED,
                BASELINE_BAND, 10);
        assertEquals(2, all.size());
        // 检索按 score 降序，两条 score 相同则按写入顺序，故末条是成功的那次
        assertEquals(ExperienceStore.OUTCOME_FAILURE, all.get(0).getOutcome());
        assertEquals(ExperienceStore.OUTCOME_SUCCESS, all.get(1).getOutcome());
    }

    /**
     * 钉住"检索"不是装饰：如果 retrieveTopK 的结果被算出来又丢掉，
     * 前面所有测试都不会发现，而闭环会退化成"只诊断不学习"。
     */
    @Test
    public void retrievedExperienceReachesTheRefinerBeforeTheNextAttempt() throws Exception {
        store.record(new ExperienceRecord("CVE-OLD", 1, FailureCategory.REACHED_NOT_TRIGGERED,
                BASELINE_SCORE, Arrays.asList("a lesson learned earlier"),
                ExperienceStore.OUTCOME_SUCCESS));
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList(null, null, null));

        loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), new FeedbackState(), attempt);

        assertFalse(refiner.seenOld.isEmpty());
        assertTrue("检索到的历史经验必须并进了喂给精炼器的约束里: " + refiner.seenOld.get(0),
                refiner.seenOld.get(0).contains("a lesson learned earlier"));
        assertTrue("它也必须真的到了 prompt 那一侧（即 attempt 收到的约束里）: " + attempt.received.get(0),
                attempt.received.get(0).contains("a lesson learned earlier"));
    }

    /** 检索不到任何经验时（第一轮第一步的常态）不得抛异常，也不得往约束里塞空串。 */
    @Test
    public void anEmptyStoreDoesNotBreakTheLoop() throws Exception {
        ScriptedAttempt attempt = new ScriptedAttempt(Collections.<String>singletonList(null));

        String result = loop(1).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(),
                new FeedbackState(), attempt);

        assertNull(result);
        assertEquals(1, attempt.calls);
        assertFalse("不得往约束里塞 null 或空串", attempt.received.get(0).contains(""));
        assertFalse(attempt.received.get(0).contains(null));
    }

    // ---------- 异常必须冒泡 ----------

    /**
     * 为什么不吞掉：StepFuzzRunner L177-184 对单次合成的异常有专门兜底，那是因为
     * "本该验证的步骤被静默跳过"违反设计红线。这里若把异常吞掉当成"又一次失败"，
     * 就会把一个真实的工具故障记成"闭环无效"，污染验收第 10 条的措辞判定——
     * 一个说谎的阴性结论比一轮失败的 rep 贵得多。
     */
    @Test
    public void anAttemptThatThrowsPropagatesRatherThanBeingSwallowed() throws Exception {
        FuzzAttempt<String> throwing = constraints -> {
            throw new IOException("the fuzzing call itself broke");
        };
        FeedbackState state = new FeedbackState();

        try {
            loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), state, throwing);
            fail("attempt 抛出的异常必须冒泡，不得被当成又一次失败");
        } catch (IOException expected) {
            assertTrue(expected.getMessage().contains("the fuzzing call itself broke"));
        }
        assertTrue("已经进过重试分支这件事仍要如实记下", state.isTriggered());
    }

    /** 诊断器抛异常同样必须冒泡——理由同上。 */
    @Test
    public void aDiagnoserThatThrowsPropagates() throws Exception {
        FailureDiagnoser broken = new FailureDiagnoser() {
            @Override
            public FailureDiagnosis diagnose(Seed seed, InvokeMethodResult result, List<String> constraints) {
                throw new IllegalStateException("diagnoser blew up");
            }
        };
        FeedbackRetryLoop loop = new FeedbackRetryLoop(3, 3, broken, refiner, store, triggerLog);

        try {
            loop.retry(Arrays.asList("alpha"), "CVE-X", 2, failedBaseline(), new FeedbackState(),
                    new ScriptedAttempt(Collections.<String>singletonList(null)));
            fail("诊断器抛出的异常必须冒泡");
        } catch (IllegalStateException expected) {
            assertTrue(expected.getMessage().contains("diagnoser blew up"));
        }
    }

    /** 基线就成功时不该进闭环（调用方本来也不会调，但契约要写清楚）。 */
    @Test
    public void aSuccessfulBaselineIsReturnedWithoutRetrying() throws Exception {
        Seed seed = new Seed();
        AttemptOutcome<String> baseline = AttemptOutcome.success("already-ok", seed, null);
        ScriptedAttempt attempt = new ScriptedAttempt(Arrays.asList("never"));
        FeedbackState state = new FeedbackState();

        String result = loop(3).retry(Arrays.asList("alpha"), "CVE-X", 2, baseline, state, attempt);

        assertSame("already-ok", result);
        assertEquals(0, attempt.calls);
        assertFalse("没进重试分支就不算触发", state.isTriggered());
        assertTrue(triggerLines().isEmpty());
    }

    // ---------- 测试替身 ----------

    private static class CountingDiagnoser extends FailureDiagnoser {
        int calls = 0;

        @Override
        public FailureDiagnosis diagnose(Seed seed, InvokeMethodResult result, List<String> constraints) {
            calls++;
            return super.diagnose(seed, result, constraints);
        }
    }

    private static class RecordingRefiner extends ConstraintRefiner {
        final List<List<String>> seenOld = new ArrayList<>();
        int calls = 0;

        RecordingRefiner(int max) {
            super(max);
        }

        @Override
        public List<String> refine(List<String> oldConstraints, FailureDiagnosis d, String execTrace) {
            calls++;
            seenOld.add(new ArrayList<>(oldConstraints == null
                    ? Collections.<String>emptyList() : oldConstraints));
            return super.refine(oldConstraints, d, execTrace);
        }
    }

    /** 脚本化的 attempt：script 里 null 表示这次失败，非 null 表示成功并返回该对象。 */
    private static class ScriptedAttempt implements FuzzAttempt<String> {
        final List<List<String>> received = new ArrayList<>();
        private final List<String> script;
        int calls = 0;

        ScriptedAttempt(List<String> script) {
            this.script = script;
        }

        @Override
        public AttemptOutcome<String> run(List<String> constraints) {
            received.add(new ArrayList<>(constraints));
            if (calls >= script.size()) {
                throw new AssertionError("attempt 被调用了 " + (calls + 1)
                        + " 次，超出脚本长度 " + script.size() + "——定长循环跑过头了");
            }
            String value = script.get(calls++);
            Seed seed = new Seed();
            seed.setDistanceScore(0.5);
            InvokeMethodResult result = new InvokeMethodResult();
            result.setResultStatus(ResultStatus.Reached);
            return value == null
                    ? AttemptOutcome.<String>failure(seed, result)
                    : AttemptOutcome.success(value, seed, result);
        }
    }

    // ---------- 最终评审 Important #2：attempt 抛异常时触发日志与 state 不得丢 ----------

    /**
     * attempt 抛异常（{@code askGPT} 的 IOException 是现实场景）时，触发日志仍必须落一行。
     *
     * <p>否则异常会一路传到 {@code StepFuzzRunner} 的外层 {@code catch (Throwable)}，
     * 它 {@code break} 掉整条链并**跳过** {@code if (projectionActive)} 的埋点块，
     * 而 JVM 仍然 exit 0、批次仍然记 ok —— "闭环跑过了"这个事实在数据上彻底消失。
     * 那正是触发计数器存在要消除的歧义（SPEC2 §3.3）：分不清"没效果"和"没跑起来"。
     */
    @Test
    public void aThrowingAttemptStillWritesTheTriggerLine() throws Exception {
        FeedbackRetryLoop loop = loop(3);
        try {
            loop.retry(Collections.singletonList("base"), "CVE-X", 2, failedBaseline(),
                    new FeedbackState(),
                    (FuzzAttempt<String>) constraints -> { throw new IOException("askGPT failed"); });
            fail("异常必须原样向上抛，不能被吞掉");
        } catch (IOException expected) {
            // 期望：调用方仍能感知失败
        }

        List<String> lines = Files.readAllLines(triggerLog.getFile().toPath(), StandardCharsets.UTF_8);
        assertEquals("触发日志必须恰好一行", 1, lines.size());
        String[] cols = lines.get(0).split("\t", -1);
        assertEquals("五列格式不变", 5, cols.length);
        assertEquals("CVE-X", cols[0]);
        assertEquals("2", cols[1]);
        assertEquals("抛异常时不许谎报翻转", "false", cols[4]);
    }

    @Test
    public void aThrowingAttemptStillLeavesAnUsableState() throws Exception {
        FeedbackRetryLoop loop = loop(3);
        FeedbackState state = new FeedbackState();
        try {
            loop.retry(Collections.singletonList("base"), "CVE-X", 2, failedBaseline(), state,
                    (FuzzAttempt<String>) constraints -> { throw new IOException("boom"); });
            fail("异常必须向上抛");
        } catch (IOException expected) {
            // 期望
        }

        assertTrue("state 必须记着闭环启动过", state.isTriggered());
        assertEquals("retries 停在抛异常的那一轮", 1, state.getRetries());
        assertFalse("没成功就不许标成翻转", state.isFlipped());
        assertEquals("类别必须已填好，埋点才有东西可拷", FailureCategory.REACHED_NOT_TRIGGERED,
                state.getLastCategory());
    }
}
