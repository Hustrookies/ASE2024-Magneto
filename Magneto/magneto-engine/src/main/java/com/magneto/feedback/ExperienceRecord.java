package com.magneto.feedback;

import cn.hutool.json.JSONConfig;
import cn.hutool.json.JSONObject;
import cn.hutool.json.JSONUtil;
import lombok.extern.slf4j.Slf4j;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * Experience Store 的一行 JSONL（SPEC2 §3.2）。
 *
 * <p>字段名与 {@code StepRecord} 同一套纪律：snake_case、字段集恒定（关闭 ignoreNullValue），
 * 改名或漏字段会静默破坏按名取列的分析脚本。
 */
@Slf4j
public class ExperienceRecord {

    private static final JSONConfig JSON_CONFIG = JSONConfig.create().setIgnoreNullValue(false);

    private final String caseId;

    private final int step;

    private final FailureCategory category;

    private final double score;

    private final List<String> constraints;

    private final String outcome;

    public ExperienceRecord(String caseId, int step, FailureCategory category, double score,
                            List<String> constraints, String outcome) {
        this.caseId = caseId;
        this.step = step;
        this.category = category;
        this.score = score;
        this.constraints = constraints == null
                ? Collections.<String>emptyList()
                : Collections.unmodifiableList(new ArrayList<>(constraints));
        this.outcome = outcome;
    }

    /**
     * 从一行 JSONL 还原。
     *
     * <p>任何解析异常都返回 {@code null} 而不抛：硬 timeout 是在 kill 语义下生效的，JVM 可能在
     * 写到一半时被杀，留下一行没有结尾的 JSON。读库若因此抛异常，"检索经验"就从降级变成致命。
     */
    public static ExperienceRecord fromJsonLine(String line) {
        if (line == null) {
            return null;
        }
        String trimmed = line.trim();
        if (trimmed.isEmpty()) {
            return null;
        }
        try {
            JSONObject json = JSONUtil.parseObj(trimmed);
            FailureCategory category = FailureCategory.valueOf(json.getStr("category"));
            List<String> constraints = new ArrayList<>();
            if (json.getJSONArray("constraints") != null) {
                constraints.addAll(json.getJSONArray("constraints").toList(String.class));
            }
            return new ExperienceRecord(json.getStr("case_id"), json.getInt("step", 0), category,
                    json.getDouble("score", 0.0), constraints, json.getStr("outcome"));
        } catch (Throwable t) {
            log.warn("ExperienceRecordParseError: {}", t.toString());
            return null;
        }
    }

    public String toJsonLine() {
        JSONObject json = new JSONObject(JSON_CONFIG);
        json.set("case_id", caseId);
        json.set("step", step);
        json.set("category", category == null ? null : category.name());
        json.set("score", score);
        json.set("constraints", constraints);
        json.set("outcome", outcome);
        return json.toString();
    }

    public String getCaseId() {
        return caseId;
    }

    public int getStep() {
        return step;
    }

    public FailureCategory getCategory() {
        return category;
    }

    public double getScore() {
        return score;
    }

    public List<String> getConstraints() {
        return constraints;
    }

    public String getOutcome() {
        return outcome;
    }

    @Override
    public String toString() {
        return toJsonLine();
    }
}
