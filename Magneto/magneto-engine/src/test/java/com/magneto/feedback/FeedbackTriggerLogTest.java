package com.magneto.feedback;

import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

/**
 * SPEC2 §3.5 的触发计数埋点，以及 §4 B4 验收第 7 条（计数 ≥1）与第 10 条（措辞闸门）的数据源。
 *
 * <p>这个文件存在的理由是 SPEC2 §3.3 记下的那次事故：阶段 A 的 {@code REACHABILITY OBLIGATION}
 * 提示因为被聚合字段 {@code kind} 掩盖，**在真实运行中一次都没输出过**，而那次注入消融就此
 * 测了一个残缺的 prompt。没有触发计数，「闭环无效果」与「闭环根本没跑起来」在数据上完全无法区分——
 * 而验收第 10 条恰恰要求这两者用不同的措辞报告。
 */
public class FeedbackTriggerLogTest {

    @Rule
    public TemporaryFolder tmp = new TemporaryFolder();

    private List<String> lines(File file) throws Exception {
        return Files.readAllLines(file.toPath(), StandardCharsets.UTF_8);
    }

    @Test
    public void aDisabledLogWritesNothingAndReturnsNullFile() {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), false);

        log.onTrigger("CVE-X", 2, FailureCategory.TARGET_UNREACHED, 3, true);

        assertNull("关闭时 getFile() 必须是 null", log.getFile());
        assertFalse("关闭时一个字节都不该产生：k=0 臂的产物必须与基线一致",
                new File(tmp.getRoot(), FeedbackTriggerLog.FILE_NAME).exists());
    }

    @Test
    public void oneTriggerAppendsExactlyOneLine() throws Exception {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), true);

        log.onTrigger("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 1, false);
        log.onTrigger("CVE-X", 2, FailureCategory.TIMEOUT, 3, true);

        assertEquals("每次进入重试分支追加一行（不是一次重试一行）", 2, lines(log.getFile()).size());
    }

    /**
     * 这五列的格式是 Task 13 分析脚本的数据源：触发次数 = 行数，翻转次数 = 第 5 列为 true 的行数。
     * 格式一旦定下就不能改，否则报告会静默算错。
     */
    @Test
    public void theLineCarriesAllFiveTabSeparatedColumns() throws Exception {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), true);

        log.onTrigger("CVE-2018-1002201", 3, FailureCategory.REACHED_NOT_TRIGGERED, 2, true);

        String[] columns = lines(log.getFile()).get(0).split("\t", -1);
        assertEquals("列数必须是 5", 5, columns.length);
        assertEquals("CVE-2018-1002201", columns[0]);
        assertEquals("3", columns[1]);
        assertEquals("REACHED_NOT_TRIGGERED", columns[2]);
        assertEquals("2", columns[3]);
        assertEquals("true", columns[4]);
    }

    /**
     * StepFuzzRunner 每条链构造一次协作对象。若"构造即截断"，后一条链就会擦掉前一条链的
     * 触发记录——而触发计数是验收第 7 条与措辞闸门的**唯一**数据源，擦掉就等于把
     * "闭环跑起来了"的证据删了。守卫语义与 ProjectionStepLog.TRUNCATED_THIS_RUN 同源。
     */
    @Test
    public void aReopenInTheSameJvmDoesNotDoubleTruncate() throws Exception {
        new FeedbackTriggerLog(tmp.getRoot(), true)
                .onTrigger("CVE-X", 1, FailureCategory.COMPILE_ERROR, 1, false);

        FeedbackTriggerLog second = new FeedbackTriggerLog(tmp.getRoot(), true);
        second.onTrigger("CVE-Y", 2, FailureCategory.TIMEOUT, 2, true);

        assertEquals("两次构造共两次触发 -> 必须留下 2 行", 2, lines(second.getFile()).size());
    }

    /**
     * 埋点失败绝不能影响 fuzz 主流程。一个只读目录或写满的磁盘不该让整条链在重试中途崩掉，
     * 而 JVM 仍然 exit 0、批次仍然记成 ok——那会让一整批数据看起来"干净"却是残缺的。
     */
    @Test
    public void anUnwritableDirectoryDoesNotPropagateTheFailure() throws Exception {
        File blocker = tmp.newFile("i-am-a-file");
        FeedbackTriggerLog log = new FeedbackTriggerLog(blocker, true);

        log.onTrigger("CVE-X", 1, FailureCategory.TARGET_UNREACHED, 1, false);

        assertTrue("写不进去也不该抛异常，且不该把那个文件删掉", blocker.isFile());
    }

    /** 诊断器理论上不会返回 null 类别，但埋点不能因为上游意外就崩掉主流程。 */
    @Test
    public void aNullCategoryIsWrittenAsTheLiteralNull() throws Exception {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), true);

        log.onTrigger("CVE-X", 1, null, 0, false);

        String[] columns = lines(log.getFile()).get(0).split("\t", -1);
        assertEquals(5, columns.length);
        assertEquals("null", columns[2]);
    }

    /** caseId 含制表符或换行会撑破五列格式，必须在写入前替换掉。 */
    @Test
    public void aCaseIdContainingWhitespaceCannotBreakTheColumnLayout() throws Exception {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), true);

        log.onTrigger("CVE-X\tinjected\nsecond-line", 1, FailureCategory.TIMEOUT, 1, false);

        List<String> all = lines(log.getFile());
        assertEquals("换行不得把一条记录拆成两行", 1, all.size());
        assertEquals("制表符不得凭空多出一列", 5, all.get(0).split("\t", -1).length);
    }

    @Test
    public void feedbackStateStartsUntouchedAndResetsClean() {
        FeedbackState state = new FeedbackState();

        assertFalse(state.isTriggered());
        assertEquals(0, state.getRetries());
        assertNull(state.getLastCategory());
        assertFalse(state.isFlipped());

        state.setTriggered(true);
        state.setRetries(3);
        state.setLastCategory(FailureCategory.REACHED_NOT_TRIGGERED);
        state.setFlipped(true);

        state.reset();

        assertFalse("reset 之后必须回到初值", state.isTriggered());
        assertEquals(0, state.getRetries());
        assertNull(state.getLastCategory());
        assertFalse(state.isFlipped());
    }

    @Test
    public void theFileNameIsTheOneTheSpecFixes() {
        assertEquals("feedback-trigger-count.txt", FeedbackTriggerLog.FILE_NAME);
    }

    @Test
    public void anEnabledLogResolvesItsFileUnderTheOutputDir() {
        FeedbackTriggerLog log = new FeedbackTriggerLog(tmp.getRoot(), true);

        assertEquals(new File(tmp.getRoot(), FeedbackTriggerLog.FILE_NAME), log.getFile());
        assertFalse("构造时不该建文件——没触发过的步骤不该留下空产物", log.getFile().exists());
    }
}
