package com.magneto.feedback;

import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

/**
 * SPEC2 §3.2 / §4 B4 验收第 3 条：JSONL 落盘 + 按「类别 + 分数区间」检索 Top-k（默认 3），
 * 且**空库返回空列表不抛异常**。
 *
 * <p>"空库不抛"是验收点名要测的用例，因为它是闭环第一次运行时必然遇到的状态：
 * 第一轮第一步没有任何历史经验可检索。若那时抛异常，闭环就永远起不来。
 */
public class ExperienceStoreTest {

    private static final double DELTA = 1e-9;

    @Rule
    public TemporaryFolder tmp = new TemporaryFolder();

    private ExperienceRecord record(String caseId, int step, FailureCategory category,
                                    double score, String outcome, String... constraints) {
        return new ExperienceRecord(caseId, step, category, score,
                new ArrayList<>(Arrays.asList(constraints)), outcome);
    }

    private File storeFile() {
        return new File(tmp.getRoot(), "experience-store.jsonl");
    }

    // ---------- 验收点名的用例 ----------

    @Test
    public void anEmptyStoreReturnsAnEmptyListWithoutThrowing() {
        ExperienceStore store = new ExperienceStore(storeFile());

        List<ExperienceRecord> hits = store.retrieveTopK(
                FailureCategory.REACHED_NOT_TRIGGERED, 0.8, 3);

        assertNotNull("空库必须返回列表对象，不是 null", hits);
        assertTrue("空库必须返回空列表", hits.isEmpty());
        assertEquals(0, store.size());
        assertFalse("只读一次空库不该把文件建出来", storeFile().exists());
    }

    // ---------- 检索语义 ----------

    @Test
    public void aRecordedEntryIsRetrievableByCategoryAndBand() {
        ExperienceStore store = new ExperienceStore(storeFile());

        store.record(record("CVE-X", 2, FailureCategory.REACHED_NOT_TRIGGERED, 0.85,
                ExperienceStore.OUTCOME_SUCCESS, "vary the argument that flows into the sink"));

        List<ExperienceRecord> hits = store.retrieveTopK(FailureCategory.REACHED_NOT_TRIGGERED,
                ExperienceStore.bandOf(0.85), 3);

        assertEquals(1, hits.size());
        ExperienceRecord r = hits.get(0);
        assertEquals("CVE-X", r.getCaseId());
        assertEquals(2, r.getStep());
        assertEquals(FailureCategory.REACHED_NOT_TRIGGERED, r.getCategory());
        assertEquals(0.85, r.getScore(), DELTA);
        assertEquals(ExperienceStore.OUTCOME_SUCCESS, r.getOutcome());
        assertEquals(Arrays.asList("vary the argument that flows into the sink"), r.getConstraints());
    }

    @Test
    public void retrievalFiltersByCategory() {
        ExperienceStore store = new ExperienceStore(storeFile());
        // 两条同类别同分数，一条不同类别但同分数：类别必须是硬过滤条件
        store.record(record("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "a"));
        store.record(record("CVE-X", 2, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "b"));
        store.record(record("CVE-X", 3, FailureCategory.TIMEOUT, 0.40, "FAILURE", "c"));

        List<ExperienceRecord> hits = store.retrieveTopK(FailureCategory.TARGET_UNREACHED,
                ExperienceStore.bandOf(0.40), 3);

        assertEquals("TIMEOUT 那条 score 相同也不该被检索到", 2, hits.size());
        for (ExperienceRecord r : hits) {
            assertEquals(FailureCategory.TARGET_UNREACHED, r.getCategory());
        }
    }

    @Test
    public void retrievalFiltersByScoreBand() {
        ExperienceStore store = new ExperienceStore(storeFile());
        store.record(record("CVE-X", 1, FailureCategory.RUNTIME_EXCEPTION, 0.10, "FAILURE", "low"));
        store.record(record("CVE-X", 2, FailureCategory.RUNTIME_EXCEPTION, 0.90, "FAILURE", "high"));

        assertEquals(1, store.retrieveTopK(FailureCategory.RUNTIME_EXCEPTION,
                ExperienceStore.bandOf(0.10), 3).size());
        assertEquals(1, store.retrieveTopK(FailureCategory.RUNTIME_EXCEPTION,
                ExperienceStore.bandOf(0.90), 3).size());
        assertEquals("0.10 与 0.90 必须落在不同 band", ExperienceStore.bandOf(0.10), 0.0, DELTA);
        assertEquals(0.8, ExperienceStore.bandOf(0.90), DELTA);
    }

    @Test
    public void topKLimitsTheResultSize() {
        ExperienceStore store = new ExperienceStore(storeFile());
        for (int i = 0; i < 5; i++) {
            store.record(record("CVE-X", i, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "c" + i));
        }

        // 记录 score 一律 0.40，故 band 必须是 bandOf(0.40)=0.4；
        // 传 0.2 会落进 [0.2,0.4) 这个不含 0.40 的区间而检索不到任何东西。
        double band = ExperienceStore.bandOf(0.40);
        assertEquals(0.4, band, DELTA);
        assertEquals(3, store.retrieveTopK(FailureCategory.TARGET_UNREACHED, band, 3).size());
        assertEquals("k 是调用方给的，默认 3 由 ConfigProperty 负责，不是本类的硬编码",
                5, store.retrieveTopK(FailureCategory.TARGET_UNREACHED, band, 99).size());
        assertTrue("k<=0 返回空列表而不是全部", store
                .retrieveTopK(FailureCategory.TARGET_UNREACHED, band, 0).isEmpty());
    }

    /**
     * 没有确定排序的话，k 截断掉的是哪几条完全取决于文件顺序，"Top-k" 就名不副实。
     */
    @Test
    public void topKOrdersByScoreDescending() {
        ExperienceStore store = new ExperienceStore(storeFile());
        // 三条同 band（0.8 ≤ score < 1.0），写入顺序故意不是降序
        store.record(record("CVE-X", 1, FailureCategory.REACHED_NOT_TRIGGERED, 0.81, "FAILURE", "worst"));
        store.record(record("CVE-X", 2, FailureCategory.REACHED_NOT_TRIGGERED, 0.85, "SUCCESS", "best"));
        store.record(record("CVE-X", 3, FailureCategory.REACHED_NOT_TRIGGERED, 0.83, "FAILURE", "middle"));

        List<ExperienceRecord> hits = store.retrieveTopK(FailureCategory.REACHED_NOT_TRIGGERED, 0.8, 3);

        assertEquals(3, hits.size());
        assertEquals(0.85, hits.get(0).getScore(), DELTA);
        assertEquals(0.83, hits.get(1).getScore(), DELTA);
        assertEquals(0.81, hits.get(2).getScore(), DELTA);
    }

    @Test
    public void recordsSurviveAReopenOfTheSameFile() {
        ExperienceStore first = new ExperienceStore(storeFile());
        first.record(record("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "a"));
        first.record(record("CVE-X", 2, FailureCategory.TIMEOUT, 0.60, "FAILURE", "b"));

        // 同一路径再构造一次：TRUNCATED_THIS_RUN 守卫必须让它**不**清空文件。
        // StepFuzzRunner 每条链构造一次，"构造即截断"会擦掉前一条链积累的全部经验。
        ExperienceStore second = new ExperienceStore(storeFile());

        assertEquals(2, second.size());
        assertEquals(1, second.retrieveTopK(FailureCategory.TARGET_UNREACHED, 0.4, 3).size());
        assertEquals(1, second.retrieveTopK(FailureCategory.TIMEOUT, 0.6, 3).size());
    }

    // ---------- Review Focus 2：JSONL 最后一行被截断 ----------

    /**
     * 硬 timeout 是在 kill 语义下生效的，JVM 可能在 appendString 写到一半时被杀，
     * 留下一行没有结尾的 JSON。下一次读库若因此抛异常，"检索经验"就从降级变成致命。
     */
    @Test
    public void aTruncatedLastLineIsSkippedRatherThanFatal() throws Exception {
        ExperienceStore store = new ExperienceStore(storeFile());   // 先构造，消耗掉截断守卫
        String good = record("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "a").toJsonLine();
        Files.write(storeFile().toPath(),
                (good + System.lineSeparator() + "{\"case_id\":\"CVE-Y\",\"ste").getBytes(StandardCharsets.UTF_8));

        List<ExperienceRecord> hits = store.retrieveTopK(FailureCategory.TARGET_UNREACHED, 0.4, 3);

        assertEquals("合法的那条必须仍能检索到", 1, hits.size());
        assertEquals("CVE-X", hits.get(0).getCaseId());
        assertEquals("半行 JSON 不计入 size", 1, store.size());
    }

    @Test
    public void blankLinesAreSkipped() throws Exception {
        ExperienceStore store = new ExperienceStore(storeFile());
        String good = record("CVE-X", 1, FailureCategory.TIMEOUT, 0.60, "FAILURE", "a").toJsonLine();
        Files.write(storeFile().toPath(),
                (System.lineSeparator() + good + System.lineSeparator() + "   " + System.lineSeparator())
                        .getBytes(StandardCharsets.UTF_8));

        assertEquals(1, store.size());
        assertEquals(1, store.retrieveTopK(FailureCategory.TIMEOUT, 0.6, 3).size());
    }

    // ---------- Review Focus 1：写失败绝不能杀死主流程 ----------

    @Test
    public void anUnwritableFileDoesNotPropagateTheFailure() throws Exception {
        // 父路径是一个**文件**，于是 store 的路径根本建不出来
        File blocker = tmp.newFile("i-am-a-file");
        ExperienceStore store = new ExperienceStore(new File(blocker, "experience-store.jsonl"));

        store.record(record("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "a"));

        assertEquals("写不进去时 size 为 0，但不抛", 0, store.size());
        assertTrue("检索同样返回空列表而不是抛异常",
                store.retrieveTopK(FailureCategory.TARGET_UNREACHED, 0.4, 3).isEmpty());
        assertTrue(blocker.isFile());
    }

    // ---------- band 划分 ----------

    @Test
    public void bandOfMapsScoresToFiveFixedBands() {
        assertEquals(0.0, ExperienceStore.bandOf(0.00), DELTA);
        assertEquals(0.0, ExperienceStore.bandOf(0.19), DELTA);
        assertEquals(0.2, ExperienceStore.bandOf(0.20), DELTA);
        assertEquals(0.4, ExperienceStore.bandOf(0.55), DELTA);
        assertEquals(0.6, ExperienceStore.bandOf(0.79), DELTA);
        assertEquals(0.8, ExperienceStore.bandOf(0.85), DELTA);
    }

    /**
     * score 1.0 必须 clamp 进最后一个 band。否则 floor(1.0/0.2)*0.2 = 1.0，
     * 会造出一个 [1.0, 1.2) 的第六 band —— 永远为空，而高分记录再也检索不到。
     */
    @Test
    public void aPerfectScoreStaysInTheLastBand() {
        assertEquals(1.0 - FailureDiagnoser.BAND_WIDTH, ExperienceStore.bandOf(1.0), DELTA);
        assertEquals(0.0, ExperienceStore.bandOf(-5.0), DELTA);
        assertEquals("顶 band 必须由 BAND_WIDTH 推导，不是写死的 0.8",
                1.0 - FailureDiagnoser.BAND_WIDTH, ExperienceStore.topBand(), DELTA);
    }

    // ---------- JSONL 往返 ----------

    @Test
    public void aRecordSurvivesAJsonRoundTrip() {
        ExperienceRecord original = record("CVE-2018-1002201", 3, FailureCategory.REACHED_NOT_TRIGGERED,
                0.745, ExperienceStore.OUTCOME_SUCCESS, "hint one", "hint two");

        ExperienceRecord parsed = ExperienceRecord.fromJsonLine(original.toJsonLine());

        assertNotNull(parsed);
        assertEquals(original.getCaseId(), parsed.getCaseId());
        assertEquals(original.getStep(), parsed.getStep());
        assertEquals(original.getCategory(), parsed.getCategory());
        assertEquals(original.getScore(), parsed.getScore(), DELTA);
        assertEquals(original.getOutcome(), parsed.getOutcome());
        assertEquals(original.getConstraints(), parsed.getConstraints());
    }

    @Test
    public void aRecordSerialisesAsOneLineWithNoEmbeddedNewline() {
        String line = record("CVE-X", 1, FailureCategory.COMPILE_ERROR, 0.0, "FAILURE",
                "a hint with\na newline in it").toJsonLine();

        assertFalse("JSONL 一行一条记录，嵌入换行会让按行读取错位", line.contains("\n"));
        assertTrue(line.startsWith("{") && line.endsWith("}"));
    }

    @Test
    public void malformedJsonParsesToNullRatherThanThrowing() {
        assertNull(ExperienceRecord.fromJsonLine("not json at all"));
        assertNull(ExperienceRecord.fromJsonLine(""));
        assertNull(ExperienceRecord.fromJsonLine(null));
        assertNull("缺 category 字段的行无法归类，按坏行处理",
                ExperienceRecord.fromJsonLine("{\"case_id\":\"X\",\"step\":1}"));
    }

    // ---------- 路径解析 ----------

    @Test
    public void aNullStorePathResolvesUnderTheOutputDir() {
        File resolved = ExperienceStore.defaultFile(tmp.getRoot(), null);

        assertEquals(new File(tmp.getRoot(), ExperienceStore.FILE_NAME), resolved);
    }

    @Test
    public void aBlankStorePathAlsoResolvesUnderTheOutputDir() {
        assertEquals(new File(tmp.getRoot(), ExperienceStore.FILE_NAME),
                ExperienceStore.defaultFile(tmp.getRoot(), "   "));
    }

    @Test
    public void anExplicitStorePathWins() {
        assertEquals(new File("/tmp/elsewhere/store.jsonl"),
                ExperienceStore.defaultFile(tmp.getRoot(), "/tmp/elsewhere/store.jsonl"));
    }

    @Test
    public void outcomesAreTheTwoSpecifiedConstants() {
        assertEquals("SUCCESS", ExperienceStore.OUTCOME_SUCCESS);
        assertEquals("FAILURE", ExperienceStore.OUTCOME_FAILURE);
        assertEquals("experience-store.jsonl", ExperienceStore.FILE_NAME);
    }

    // ---------- 最终评审 Important #1：用户指定的共享经验库不得被删 ----------

    /**
     * {@code config.feedback-store-path} 指向一个跨运行累积的语料库时，构造器**不得**删它。
     * "构造即截断"只对 OUTPUT_DIR 下的默认位置成立——那里每次运行本来就该是干净的。
     * 对用户显式指定的路径照删不误，等于每次运行都把语料库清空，而 SPEC2 §1 顺延到 1 月的
     * 「经验净化（支持度剪枝）」与「历史脆弱分数」全都以这个语料库存在为前提。
     * 触发方式恰恰是最自然的用法：--feedback-store-path /data/all-experience.jsonl。
     */
    @Test
    public void aSharedStorePathIsAppendedToRatherThanDeleted() throws Exception {
        File shared = new File(tmp.getRoot(), "shared-corpus.jsonl");
        Files.write(shared.toPath(),
                (record("CVE-OLD", 1, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "old").toJsonLine()
                        + System.lineSeparator()).getBytes(StandardCharsets.UTF_8));

        ExperienceStore store = new ExperienceStore(shared, false);
        store.record(record("CVE-NEW", 2, FailureCategory.TARGET_UNREACHED, 0.40, "FAILURE", "new"));

        assertEquals("旧记录必须还在（共享库只追加，不清空）", 2, store.size());
        assertEquals(2, store.retrieveTopK(FailureCategory.TARGET_UNREACHED, 0.4, 5).size());
    }

    @Test
    public void theRunLocalStoreIsStillTruncatedOnFirstConstruction() throws Exception {
        File local = new File(tmp.getRoot(), "run-local.jsonl");
        Files.write(local.toPath(),
                (record("CVE-OLD", 1, FailureCategory.TIMEOUT, 0.60, "FAILURE", "old").toJsonLine()
                        + System.lineSeparator()).getBytes(StandardCharsets.UTF_8));

        ExperienceStore store = new ExperienceStore(local, true);

        assertEquals("运行本地库必须被清空，否则上一次运行的经验会混进这一次", 0, store.size());
    }

    @Test
    public void isRunLocalIsTrueOnlyWhenNoPathIsConfigured() {
        assertTrue("不配路径 = 落在 OUTPUT_DIR 下 = 属于本次运行", ExperienceStore.isRunLocal(null));
        assertTrue("空白串等同于没配", ExperienceStore.isRunLocal("   "));
        assertFalse("配了路径就是用户自己的语料库，不属于本次运行，不得删",
                ExperienceStore.isRunLocal("/data/all-experience.jsonl"));
    }
}
