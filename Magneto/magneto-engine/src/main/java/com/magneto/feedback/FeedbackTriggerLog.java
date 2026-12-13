package com.magneto.feedback;

import cn.hutool.core.io.FileUtil;
import lombok.extern.slf4j.Slf4j;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 反馈触发计数（SPEC2 §3.5）：每次进入重试分支追加一行到 output/feedback-trigger-count.txt。
 *
 * <p>行格式固定为五列制表符分隔：{@code caseId  step  category  retries  flipped}。
 * <b>这个格式是分析脚本的数据源，不得随意改</b>——触发次数 = 行数，翻转次数 = 第 5 列为
 * {@code true} 的行数，而验收第 10 条的措辞闸门完全建立在这两个数上：
 * 触发=0 只能写「机制未生效」，触发&gt;0 且翻转=0 才可写「阴性」。
 *
 * <p>本文件存在的理由见 SPEC2 §3.3：阶段 A 的 {@code REACHABILITY OBLIGATION} 提示因为被聚合
 * 字段掩盖，在真实运行中一次都没输出过，而那次消融就此测了一个残缺的 prompt。没有触发计数，
 * 「闭环无效果」与「闭环根本没跑起来」在数据上无法区分。
 */
@Slf4j
public class FeedbackTriggerLog {

    public static final String FILE_NAME = "feedback-trigger-count.txt";

    private static final int COLUMN_COUNT = 5;

    /**
     * 本次 JVM 运行中已经清空过的文件。StepFuzzRunner 每条链构造一次协作对象，
     * 若「构造即截断」，后一条链就会擦掉前一条链的触发记录——而那正是"闭环跑起来了"的唯一证据。
     * 守卫语义与 {@code ProjectionStepLog.TRUNCATED_THIS_RUN} 同源，但两个类各持一份，
     * 不共享：共享会让"某文件已被 step log 清过"错误地免除本类的清理。
     */
    private static final Set<File> TRUNCATED_THIS_RUN =
            Collections.newSetFromMap(new ConcurrentHashMap<File, Boolean>());

    private final File file;

    private final boolean enabled;

    public FeedbackTriggerLog(File outputDir, boolean enabled) {
        this.enabled = enabled;
        this.file = enabled ? FileUtil.file(outputDir, FILE_NAME) : null;
        if (this.file != null && TRUNCATED_THIS_RUN.add(this.file.getAbsoluteFile())) {
            try {
                FileUtil.del(this.file);
            } catch (Throwable t) {
                log.warn("FeedbackTriggerLogTruncateError: {}", t.toString());
            }
        }
    }

    /**
     * 记一次「进入了重试分支」。整个分支只记一行，不是一次重试一行——重试次数在第 4 列里。
     *
     * @param flipped 末次重试是否把失败翻成了成功（验收第 9 条报告要求②的数据来源）
     */
    public synchronized void onTrigger(String caseId, int step, FailureCategory category,
                                       int retries, boolean flipped) {
        if (!enabled || file == null) {
            return;
        }
        try {
            String[] columns = {
                    oneLine(caseId),
                    Integer.toString(step),
                    category == null ? "null" : category.name(),
                    Integer.toString(retries),
                    Boolean.toString(flipped)
            };
            FileUtil.appendString(String.join("\t", columns) + System.lineSeparator(),
                    file, StandardCharsets.UTF_8);
        } catch (Throwable t) {
            // 埋点失败绝不能影响 fuzz 主流程（与 ProjectionStepLog.append 同一纪律）
            log.warn("FeedbackTriggerLogWriteError: {}", t.toString());
        }
    }

    public File getFile() {
        return file;
    }

    public boolean isEnabled() {
        return enabled;
    }

    public int getColumnCount() {
        return COLUMN_COUNT;
    }

    /** caseId 里的制表符或换行会撑破五列格式、把一条记录拆成两行，写入前一律压成空格。 */
    private static String oneLine(String value) {
        return value == null ? "null" : value.replaceAll("[\\t\\r\\n]+", " ");
    }
}
