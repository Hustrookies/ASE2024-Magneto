package com.magneto.feedback;

import cn.hutool.core.io.FileUtil;
import lombok.extern.slf4j.Slf4j;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 经验库（SPEC2 §3.2）：JSONL 追加写 + 按「类别 + 分数区间」检索 Top-k。
 *
 * <p><b>检索一律先按类别过滤</b>，score 只在同类内排序。这是必须的：{@code scoreOf} 的权重
 * 让跨类别的 score 区间重叠（RUNTIME_EXCEPTION 的 [0.175, 0.475] 与 TARGET_UNREACHED 的
 * [0.28, 0.58]），若不先按类别过滤，一次 TARGET_UNREACHED 的失败可能检索到 RUNTIME_EXCEPTION
 * 的经验，而两者的处置建议是相反的。
 *
 * <p>写失败只 warn 不抛——与 {@code ProjectionStepLog.append} 同一纪律：埋点与经验积累
 * 绝不能影响 fuzz 主流程。一个只读目录或写满的磁盘不该让整条链在重试中途崩掉，
 * 而 JVM 仍然 exit 0、批次仍然记成 ok。
 */
@Slf4j
public class ExperienceStore {

    public static final String FILE_NAME = "experience-store.jsonl";

    public static final String OUTCOME_SUCCESS = "SUCCESS";

    public static final String OUTCOME_FAILURE = "FAILURE";

    /**
     * 本次 JVM 运行中已经清空过的文件。{@code StepFuzzRunner} 每条链构造一次协作对象，
     * 若「构造即截断」，后一条链就会擦掉前一条链积累的全部经验——那正是
     * {@code ProjectionStepLog.TRUNCATED_THIS_RUN} 当年要解决的问题（实测曾使 jsonl
     * 只剩最后一条链）。每个文件在一次运行里只清空一次。
     */
    private static final Set<File> TRUNCATED_THIS_RUN =
            Collections.newSetFromMap(new ConcurrentHashMap<File, Boolean>());

    private final File file;

    /** 等价于 {@code new ExperienceStore(file, true)}：运行本地库，本次运行首次构造时清空。 */
    public ExperienceStore(File file) {
        this(file, true);
    }

    /**
     * @param truncateEachRun 本次 JVM 运行首次构造时是否清空该文件。
     *   <b>只有运行本地库可以传 true。</b>用户用 {@code config.feedback-store-path} 指定的
     *   跨运行语料库必须传 false：照删不误的话，每次运行都会在第一个断点失败时把整个语料库
     *   清空，而且成功路径上一行日志都不打——而 SPEC2 §1 顺延到 1 月的「经验净化（支持度剪枝）」
     *   与「历史脆弱分数」全都以这个语料库**存在**为前提。调用方用 {@link #isRunLocal} 判定。
     */
    public ExperienceStore(File file, boolean truncateEachRun) {
        this.file = file;
        if (truncateEachRun && file != null && TRUNCATED_THIS_RUN.add(file.getAbsoluteFile())) {
            try {
                FileUtil.del(file);
            } catch (Throwable t) {
                log.warn("ExperienceStoreTruncateError: {}", t.toString());
            }
        } else if (!truncateEachRun && file != null) {
            log.info("Reusing existing experience store (shared location, not truncated): {}",
                    file.getAbsolutePath());
        }
    }

    /**
     * 没配 {@code feedback-store-path} 时库落在 {@code OUTPUT_DIR} 下、只属于本次运行，
     * 因此可以清空；配了路径就是用户自己的语料库，不属于本次运行，**不得删**。
     * 这也是 {@link #defaultFile} 判断"有没有配路径"的唯一一处定义。
     */
    public static boolean isRunLocal(String configuredPath) {
        return configuredPath == null || configuredPath.trim().isEmpty();
    }

    /**
     * 解析经验库位置。
     *
     * <p>{@code configuredPath} 为 null 或空白表示「落在 OUTPUT_DIR 下」——
     * {@code ConfigProperty.feedbackStorePath} 的默认值就是 null，因为
     * {@code MagnetoApplication} L67-72 会在 -output 给定时**重新赋值** OUTPUT_DIR，
     * 任何早于该赋值的默认值都会指向错误的目录。
     */
    public static File defaultFile(File outputDir, String configuredPath) {
        if (!isRunLocal(configuredPath)) {
            return FileUtil.file(configuredPath.trim());
        }
        return FileUtil.file(outputDir, FILE_NAME);
    }

    /** score 所在区间的下边界。区间宽 {@link FailureDiagnoser#BAND_WIDTH}。 */
    public static double bandOf(double score) {
        double clamped = Math.min(1.0, Math.max(0.0, Double.isNaN(score) ? 0.0 : score));
        return Math.min(topBand(), Math.floor(clamped / FailureDiagnoser.BAND_WIDTH) * FailureDiagnoser.BAND_WIDTH);
    }

    /**
     * 最后一个区间的下边界。**必须由 BAND_WIDTH 推导**而不是写死 0.8：
     * score 1.0 若不 clamp 到这里，floor(1.0/0.2)*0.2 = 1.0 会造出一个 [1.0, 1.2)
     * 的第六区间——永远为空，而最高分的那批经验再也检索不到。
     */
    public static double topBand() {
        return 1.0 - FailureDiagnoser.BAND_WIDTH;
    }

    /** 追加一条经验。写失败只 warn。 */
    public synchronized void record(ExperienceRecord record) {
        if (record == null || file == null) {
            return;
        }
        try {
            FileUtil.appendString(record.toJsonLine() + System.lineSeparator(), file, StandardCharsets.UTF_8);
        } catch (Throwable t) {
            log.warn("ExperienceStoreWriteError: {}", t.toString());
        }
    }

    /**
     * 按「类别 + 分数区间」检索至多 k 条，score 降序、并列时按写入顺序。
     *
     * <p>空库、k&le;0、文件不可读都返回**空列表**而不是 null 或异常：闭环第一轮的第一步
     * 必然没有任何历史经验，那时抛异常等于让闭环永远起不来。
     *
     * <p>每次调用都重新读文件（不做构造期快照）：记录是边跑边追加的，快照会漏掉本轮
     * 刚写进去的经验，而"用上本轮经验"正是这个库存在的意义。
     */
    public List<ExperienceRecord> retrieveTopK(FailureCategory category, double scoreBand, int k) {
        if (k <= 0 || category == null) {
            return new ArrayList<>();
        }
        double upper = scoreBand + FailureDiagnoser.BAND_WIDTH;
        List<ExperienceRecord> matched = new ArrayList<>();
        for (ExperienceRecord r : readAll()) {
            if (r.getCategory() == category && r.getScore() >= scoreBand && r.getScore() < upper) {
                matched.add(r);
            }
        }
        // readAll 已按写入顺序返回，稳定排序使并列项保持该顺序
        matched.sort(Comparator.comparingDouble(ExperienceRecord::getScore).reversed());
        return new ArrayList<>(matched.subList(0, Math.min(k, matched.size())));
    }

    /** 当前可解析的记录数。坏行（含被 kill 打断的半行）不计入。 */
    public int size() {
        return readAll().size();
    }

    public File getFile() {
        return file;
    }

    private List<ExperienceRecord> readAll() {
        List<ExperienceRecord> records = new ArrayList<>();
        if (file == null || !file.isFile()) {
            return records;
        }
        try {
            for (String line : FileUtil.readLines(file, StandardCharsets.UTF_8)) {
                ExperienceRecord r = ExperienceRecord.fromJsonLine(line);
                if (r != null) {
                    records.add(r);
                }
            }
        } catch (Throwable t) {
            log.warn("ExperienceStoreReadError: {}", t.toString());
        }
        return records;
    }
}
