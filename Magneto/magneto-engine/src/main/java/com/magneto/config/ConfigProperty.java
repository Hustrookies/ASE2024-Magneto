package com.magneto.config;

import com.magneto.feedback.ConstraintRefiner;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

import java.io.File;

@Component
@ConfigurationProperties(prefix = "config")
public class ConfigProperty {

    private String groundTruthPath = System.getProperty("user.dir") + File.separator + "groundtruth";

    private Integer maxCallChainLength = 10;

    private Integer maxGptRequestLimit = 5;

    private String outputDir = "output";

    private Integer maxPromptScope = 2;

    private Integer maxInterAnalysisScope = 2;

    private Integer maxFuzzChainNumber = 15;

    private String gptModelName = "gpt-4";

    private Long maxFuzzTime = 600000L;

    private Integer maxRetryCount = 3;

    private Boolean enableGpt = true;

    /** SPEC 3.3：off = 基线行为；classify = 只产出 projection.json；full = 跳过 + 注入 + 升级。 */
    private ProjectionMode projectionMode = ProjectionMode.OFF;

    /** SPEC 3.3：R1 透传步骤是否完全免 LLM；false 则仍走一次性 LLM 合成。 */
    private Boolean projectionSkipLlmForPassthrough = true;

    /**
     * SPEC 3.3 任务 5：按复杂度给断点步骤分级 fuzz 预算。默认关闭——
     * S5 的 off/full 对照必须只在「跳过与约束注入」一个变量上有差异，
     * 预算分级会引入第二个变量，让成功率差异无法归因。留给阶段 B 做消融。
     */
    private Boolean projectionGradeFuzzBudget = false;

    /**
     * 是否把投影约束文本注入 LLM prompt。默认开启。
     * 关掉即得到「只跳过、不注入」的消融组，用于把「跳过带来的收益」与
     * 「注入对断点步骤的影响」这两个变量分开——SPEC 5 把「约束注入干扰」
     * 列为需要能回退的风险项，回退手段就是这个开关。
     */
    private Boolean projectionInjectConstraints = true;

    /**
     * SPEC2 §3.4：断点步骤完整 fuzz 失败后的「诊断 → 精炼 → 检索 → 重试」上限。
     *
     * <p><b>0 = 完全关闭</b>，此时代码路径与基线 f18be25f 逐字节等价——B4 验收第 5 条
     * 就是拿 full 臂的 prompt 集合与 f18be25f 的快照做 diff 来验这一点的。
     *
     * <p>setter 里对负数与 null 一律 clamp 到 0：Spring 的 relaxed binding 会接受
     * config.feedback-max-retries=-5，而循环条件 r &lt;= -5 之外的行为无人能预测。
     * 在这里 clamp 比在每个调用点判负数可靠——调用点会漏。
     */
    private Integer feedbackMaxRetries = 0;

    /** SPEC2 §3.4：Experience Store 的 Top-k 检索条数。 */
    /** Top-k 检索条数的默认值（SPEC2 §3.4）。上限沿用 ConstraintRefiner.DEFAULT_MAX，不另立一份。 */
    private static final int DEFAULT_FEEDBACK_EXPERIENCE_K = 3;

    private Integer feedbackExperienceK = DEFAULT_FEEDBACK_EXPERIENCE_K;

    /**
     * SPEC2 §3.4：Experience Store 的 JSONL 位置。
     *
     * <p>null 或空串表示「落在 OUTPUT_DIR 下」，由 ExperienceStore 在运行时解析。
     * 不在这里读 GlobalConfiguration.OUTPUT_DIR：MagnetoApplication L67-72 会在 -output
     * 给定时**重新赋值** OUTPUT_DIR，任何早于该赋值的默认值都会指向错误的目录。
     */
    private String feedbackStorePath = null;

    /** SPEC2 §3.4：Constraint Refiner 单次输出的约束条数上限（防膨胀）。 */
    private Integer feedbackConstraintsMax = ConstraintRefiner.DEFAULT_MAX;

    public Integer getFeedbackMaxRetries() {
        return feedbackMaxRetries;
    }

    public void setFeedbackMaxRetries(Integer feedbackMaxRetries) {
        this.feedbackMaxRetries = (feedbackMaxRetries == null || feedbackMaxRetries < 0) ? 0 : feedbackMaxRetries;
    }

    public Integer getFeedbackExperienceK() {
        return feedbackExperienceK;
    }

    public void setFeedbackExperienceK(Integer feedbackExperienceK) {
        // null 必须回落到默认值：`config.feedback-experience-k=`（给了键、值为空）经 relaxed
        // binding 就是 null，原样存下的话 feedbackLoop() 里拆箱即 NPE，而那个 NPE 会被
        // StepFuzzRunner 的步骤级 catch(Throwable) 吃掉 → 链中断、exit 0、批次记 ok。
        this.feedbackExperienceK = (feedbackExperienceK == null) ? DEFAULT_FEEDBACK_EXPERIENCE_K
                : Math.max(1, feedbackExperienceK);
    }

    public String getFeedbackStorePath() {
        return feedbackStorePath;
    }

    public void setFeedbackStorePath(String feedbackStorePath) {
        this.feedbackStorePath = feedbackStorePath;
    }

    public Integer getFeedbackConstraintsMax() {
        return feedbackConstraintsMax;
    }

    public void setFeedbackConstraintsMax(Integer feedbackConstraintsMax) {
        this.feedbackConstraintsMax = (feedbackConstraintsMax == null) ? ConstraintRefiner.DEFAULT_MAX
                : Math.max(1, feedbackConstraintsMax);
    }

    public Boolean getProjectionInjectConstraints() {
        return projectionInjectConstraints;
    }

    public void setProjectionInjectConstraints(Boolean projectionInjectConstraints) {
        this.projectionInjectConstraints = projectionInjectConstraints;
    }

    public Boolean getProjectionGradeFuzzBudget() {
        return projectionGradeFuzzBudget;
    }

    public void setProjectionGradeFuzzBudget(Boolean projectionGradeFuzzBudget) {
        this.projectionGradeFuzzBudget = projectionGradeFuzzBudget;
    }

    public ProjectionMode getProjectionMode() {
        return projectionMode;
    }

    public void setProjectionMode(ProjectionMode projectionMode) {
        this.projectionMode = projectionMode;
    }

    public Boolean getProjectionSkipLlmForPassthrough() {
        return projectionSkipLlmForPassthrough;
    }

    public void setProjectionSkipLlmForPassthrough(Boolean projectionSkipLlmForPassthrough) {
        this.projectionSkipLlmForPassthrough = projectionSkipLlmForPassthrough;
    }

    public String getOutputDir() {
        return outputDir;
    }

    public void setOutputDir(String outputDir) {
        this.outputDir = outputDir;
    }

    public Integer getMaxInterAnalysisScope() {
        return maxInterAnalysisScope;
    }

    public void setMaxInterAnalysisScope(Integer maxInterAnalysisScope) {
        this.maxInterAnalysisScope = maxInterAnalysisScope;
    }

    public Integer getMaxPromptScope() {
        return maxPromptScope;
    }

    public void setMaxPromptScope(Integer maxPromptScope) {
        this.maxPromptScope = maxPromptScope;
    }

    public Integer getMaxFuzzChainNumber() {
        return maxFuzzChainNumber;
    }

    public void setMaxFuzzChainNumber(Integer maxFuzzChainNumber) {
        this.maxFuzzChainNumber = maxFuzzChainNumber;
    }

    public Long getMaxFuzzTime() {
        return maxFuzzTime;
    }

    public void setMaxFuzzTime(Long maxFuzzTime) {
        this.maxFuzzTime = maxFuzzTime;
    }

    public String getGroundTruthPath() {
        return groundTruthPath;
    }

    public void setGroundTruthPath(String groundTruthPath) {
        this.groundTruthPath = groundTruthPath;
    }

    public Integer getMaxCallChainLength() {
        return maxCallChainLength;
    }

    public void setMaxCallChainLength(Integer maxCallChainLength) {
        this.maxCallChainLength = maxCallChainLength;
    }

    public void setGptModelName(String gptModelName) {
        this.gptModelName = gptModelName;
    }

    public String getGptModelName() {
        return gptModelName;
    }

    public Integer getMaxGptRequestLimit() {
        return maxGptRequestLimit;
    }

    public void setMaxGptRequestLimit(Integer maxGptRequestLimit) {
        this.maxGptRequestLimit = maxGptRequestLimit;
    }

    public Integer getMaxRetryCount() {
        return maxRetryCount;
    }

    public void setMaxRetryCount(Integer maxRetryCount) {
        this.maxRetryCount = maxRetryCount;
    }

    public void setEnableGpt(Boolean enableGpt) {
        this.enableGpt = enableGpt;
    }

    public Boolean getEnableGpt() {
        return enableGpt;
    }
}
