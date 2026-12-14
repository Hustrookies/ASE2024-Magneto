package com.magneto.fuzz.runner;

import cn.hutool.core.lang.Pair;
import cn.hutool.core.util.ReUtil;
import cn.hutool.extra.spring.SpringUtil;
import com.magneto.config.ConfigProperty;
import com.magneto.config.GlobalConfiguration;
import com.magneto.config.ProjectContext;
import com.magneto.config.ProjectionMode;
import com.magneto.feedback.*;
import com.magneto.fuzz.Evaluator;
import com.magneto.fuzz.FuzzAnalysis;
import com.magneto.fuzz.FuzzClassLoader;
import com.magneto.fuzz.FuzzParser;
import com.magneto.fuzz.context.Context;
import com.magneto.fuzz.context.FuzzContext;
import com.magneto.fuzz.mapper.FuzzObjectMapper;
import com.magneto.fuzz.mutate.Mutator;
import com.magneto.fuzz.result.*;
import com.magneto.fuzz.seed.Seed;
import com.magneto.fuzz.seed.SeedQueue;
import com.magneto.gpt.GPTSolver;
import com.magneto.gpt.PromptGenerator;
import com.magneto.instrument.state.StateNode;
import com.magneto.staticanalysis.MethodCall;
import com.magneto.staticanalysis.MethodCallChain;
import com.magneto.staticanalysis.projection.ChainProjection;
import com.magneto.staticanalysis.projection.ConstraintProjector;
import com.magneto.staticanalysis.projection.DirectValueMapper;
import com.magneto.staticanalysis.projection.FuzzBudget;
import com.magneto.staticanalysis.projection.ProjectionKind;
import com.magneto.staticanalysis.projection.ProjectionStepLog;
import com.magneto.staticanalysis.projection.StepProjection;
import com.magneto.staticanalysis.projection.StepRecord;
import com.magneto.staticanalysis.dataflow.ControlFlowVariableAnalysis;
import com.magneto.staticanalysis.dataflow.MethodParameterAnalysis;
import com.magneto.staticanalysis.dataflow.MethodParameterMappingAnalysis;
import com.magneto.staticanalysis.dataflow.VariableTrackingAnalysis;
import com.magneto.staticanalysis.taint.TaintField;
import com.magneto.staticanalysis.taint.TaintFlowAnalysis;
import com.magneto.staticanalysis.taint.TaintObject;
import com.magneto.staticanalysis.taint.TaintParam;
import com.magneto.testcase.model.TestcaseUnit;
import com.magneto.util.FieldUtil;
import com.magneto.util.RandomUtil;
import com.magneto.util.ReflectionUtil;
import com.magneto.util.object.ObjectUtil;
import lombok.NonNull;
import lombok.extern.slf4j.Slf4j;
import org.junit.runners.model.TestTimedOutException;

import java.io.IOException;
import java.lang.reflect.*;
import java.net.URI;
import java.util.*;
import java.util.regex.Pattern;

import static org.junit.Assert.*;

@Slf4j
public class StepFuzzRunner extends FuzzRunner {

    private static final ConfigProperty CONFIG_PROPERTY = SpringUtil.getBean(ConfigProperty.class);

    private final ProjectContext context;

    private final FuzzClassLoader instrumentedFuzzLoader;

    private final ClassLoader fuzzLoader;

    private MethodCallChain chain;

    // ---- B4 反馈闭环（SPEC2 §3.3 / §3.4）。maxRetries 默认 0，此时下面这些字段全部惰性、
    //      不产生任何文件、不改变任何 prompt，行为与基线 f18be25f 一致 ----
    private final int feedbackMaxRetries = CONFIG_PROPERTY.getFeedbackMaxRetries();

    private final boolean feedbackActive = feedbackMaxRetries > 0;

    /**
     * fuzzing() 在 feedbackActive 时写入的末次诊断信号。
     *
     * <p>为什么必须在这里捕获：fuzzing() 失败时返回 null，而它在返回之前已经把末次的
     * Seed 与 InvokeMethodResult 丢掉了。SPEC2 §3.2 的 diagnose(seed, result, constraints)
     * 需要这两样东西，不捕获的话诊断器永远只能收到 (null, null)，也就永远只会判
     * COMPILE_ERROR —— 闭环会"跑起来"但学到的是错的类别。
     */
    private Seed lastFuzzSeed;

    private InvokeMethodResult lastInvokeResult;

    /** 每 run 一份（StepFuzzRunner 在 Magneto.java L263 的链循环外构造一次），故经验能跨链积累。 */
    private FeedbackRetryLoop feedbackLoop;

    public StepFuzzRunner(ProjectContext context) {
        this.context = context;
        this.instrumentedFuzzLoader = (FuzzClassLoader) context.getInstrumentedFuzzClassLoader();
        this.fuzzLoader = context.getFuzzClassLoader();
    }

    /**
     * 把 fuzzing() 的返回值连同它刚留下的诊断信号包成 AttemptOutcome。
     *
     * <p>fuzzing() 失败时返回 null，而它在返回之前已经把末次的 Seed 与 InvokeMethodResult
     * 丢掉了——那两个字段就是为补上这一环而存在的。成功时信号也一并带上，
     * 使 AttemptOutcome 的契约（结果 + 末次信号）在两种情况下都成立。
     */
    private AttemptOutcome<Pair<FuzzResult, Context>> captureOutcome(Pair<FuzzResult, Context> result) {
        return result == null
                ? AttemptOutcome.<Pair<FuzzResult, Context>>failure(lastFuzzSeed, lastInvokeResult)
                : AttemptOutcome.success(result, lastFuzzSeed, lastInvokeResult);
    }

    /**
     * 惰性构造：k=0 时一次都不调用，于是 ExperienceStore 与 FeedbackTriggerLog
     * 都不会被创建，k=0 臂的 output/ 目录里不会多出任何文件。
     * 这也是验收第 5 条"与 f18be25f 逐字节等价"在产物层面的那一半。
     */
    private synchronized FeedbackRetryLoop feedbackLoop() {
        if (feedbackLoop == null) {
            feedbackLoop = new FeedbackRetryLoop(
                    feedbackMaxRetries,
                    CONFIG_PROPERTY.getFeedbackExperienceK(),
                    new FailureDiagnoser(),
                    new ConstraintRefiner(CONFIG_PROPERTY.getFeedbackConstraintsMax()),
                    new ExperienceStore(ExperienceStore.defaultFile(GlobalConfiguration.OUTPUT_DIR,
                            CONFIG_PROPERTY.getFeedbackStorePath()),
                            // 用户指定的共享语料库不得被清空（见 ExperienceStore 的构造器 javadoc）
                            ExperienceStore.isRunLocal(CONFIG_PROPERTY.getFeedbackStorePath())),
                    new FeedbackTriggerLog(GlobalConfiguration.OUTPUT_DIR, true));
        }
        return feedbackLoop;
    }

    @Override
    public synchronized FuzzChainResultWrapper fuzzCallChain(@NonNull MethodCallChain chain) throws IOException, ClassNotFoundException {
        this.chain = chain;

        Map<String, List<TestcaseUnit>> testcaseMap = chain.getTestcaseMap();

        FuzzChainResultWrapper fuzzChainResultWrapper = new FuzzChainResultWrapper(chain);

        // enumerate each vulnerability
        for (Map.Entry<String, List<TestcaseUnit>> entry : testcaseMap.entrySet()) { // (cve name, testcase unit)
            FuzzChainResult result = new FuzzChainResult();
            result.setFailStepNum(null);
            result.setSuccessStepNum(0);

            boolean success = true;

            String vulName = entry.getKey();

            log.info("[ {} fuzzing ]", vulName);

            List<TestcaseUnit> testcaseUnitList = entry.getValue();

            if (testcaseUnitList == null || testcaseUnitList.isEmpty()) {
                throw new RuntimeException("the testcase unit is null or empty");
            }

            // choose one testcase to fuzzing
            TestcaseUnit testcaseUnit = RandomUtil.randomChoose(testcaseUnitList);

            List<MethodCall> methodCallChain = chain.reverseChainList();

            assertTrue(methodCallChain.size() >= 2);

            log.info("[ {} context generate begin... ]", vulName);
            FuzzContext fuzzContext = new FuzzContext(instrumentedFuzzLoader, chain, testcaseUnit);
            log.info("[ {} context generate success ]", vulName);

            GPTSolver solver = new GPTSolver();

            long fuzzChainStartTime = System.currentTimeMillis();
            StringBuilder abstractMethodPrompt = new StringBuilder();

            // ---- 约束投影（SPEC 3.3）。off/classify 模式下 chainProjection 为 null，
            //      stepLog 关闭，下面的分支全部短路，行为与基线逐行一致 ----
            ProjectionMode projectionMode = CONFIG_PROPERTY.getProjectionMode();
            boolean projectionActive = projectionMode.affectsFuzzing() && context.getChainProjectionService() != null;
            ChainProjection chainProjection = projectionActive ? context.getChainProjectionService().analyze(chain) : null;
            List<StepProjection> projections = chainProjection == null ? null : chainProjection.getSteps();
            ProjectionStepLog stepLog = new ProjectionStepLog(GlobalConfiguration.OUTPUT_DIR, projectionActive);
            boolean injectConstraints = projectionActive
                    && Boolean.TRUE.equals(CONFIG_PROPERTY.getProjectionInjectConstraints());
            boolean gradeBudget = projectionActive && Boolean.TRUE.equals(CONFIG_PROPERTY.getProjectionGradeFuzzBudget());
            int budgetThreshold = gradeBudget ? FuzzBudget.medianComplexity(projections) : 0;
            // 升级状态按 CVE 独立记录，不改写 ChainProjectionService 缓存里的共享对象：
            // 同一条链可能对应多个 CVE，若就地 promote，第二个 CVE 会看到一个"天生就是断点"
            // 的步骤，既不再试运行、也无法在埋点里与静态断点区分。
            Set<Integer> promotedSteps = new HashSet<>();

            for (int i = 1; i < methodCallChain.size(); i++) {
                try {
                    MethodCall targetMethodCall = methodCallChain.get(i);
                    Class<?> targetClass = targetMethodCall.getClazz();
                    MethodCall triggeredMethodCall = methodCallChain.get(i - 1);

                    // deal with abstract object & method
                    if (!targetMethodCall.isStatic() && Modifier.isAbstract(targetClass.getModifiers())) {
                        log.info("process the abstract method: {}", targetMethodCall.getMethodSignature());

                        String prompt = processAbstractMethod(targetMethodCall, triggeredMethodCall);
                        abstractMethodPrompt.append(prompt);
                        continue;
                    }

                    FuzzAnalysis fuzzAnalysis = this.analysisMethodCallStep(targetMethodCall, triggeredMethodCall);

                    // preCheck by static analysis
                    if (!fuzzAnalysis.preCheck(targetMethodCall, triggeredMethodCall)) {
                        result.setFailStepNum(i);
                        success = false;
                        log.warn("Previous check can not trigger. Fuzzing stop on {}th step", i);
                        break;
                    }

                    // One context propagation fuzzing
                    StepProjection projection = (projections != null && i - 1 < projections.size())
                            ? projections.get(i - 1) : null;
                    long stepStartTime = System.currentTimeMillis();
                    int llmCallsBefore = solver.getAskCount();

                    boolean fuzzSkipped = false;
                    boolean upgraded = false;
                    boolean trialResult = false;
                    Pair<FuzzResult, Context> stepFuzzResult = null;

                    // 非断点步骤：直接合成 + 单次试运行，成功即跳过定向 fuzz（SPEC 3.3）
                    if (projection != null && !projection.isBreakpoint() && !promotedSteps.contains(i)) {
                        try {
                            stepFuzzResult = this.trySingleShotSynthesis(projection, fuzzAnalysis, solver, fuzzContext,
                                    targetMethodCall, triggeredMethodCall, abstractMethodPrompt);
                        } catch (Throwable t) {
                            // 单次合成路径抛异常必须等同于「试运行失败」并升级。
                            // 若让它冒泡到下面的 catch(Throwable)，整条链会被 break 掉——
                            // 那就成了「本该验证的步骤被静默跳过」，违反设计红线。
                            log.warn("[projection] step {} single-shot synthesis threw, promoting to breakpoint: {}",
                                    i, t.toString());
                            stepFuzzResult = null;
                        }
                        trialResult = stepFuzzResult != null;
                        if (trialResult) {
                            fuzzSkipped = true;
                            log.info("[projection] step {} skipped directed fuzzing, kind={}", i, projection.getKind());
                        } else {
                            // 试运行失败：升级为断点，落入下面的完整流程。正确性由这条兜底保证
                            promotedSteps.add(i);
                            upgraded = true;
                            log.info("[projection] step {} single-shot synthesis failed, promoted to breakpoint", i);
                        }
                    }

                    // 断点判定只算**一次**，准入门与埋点共用同一个表达式。
                    // 两处各写一遍的话，一旦分叉就会出现"埋点说是断点、闭环说不是"的静默不一致，
                    // 而这种不一致在数据上表现为触发数与断点数对不上，极难归因。
                    boolean breakpointStep = projection != null
                            && (projection.isBreakpoint() || promotedSteps.contains(i));
                    FeedbackState feedbackState = null;

                    if (stepFuzzResult == null) {
                        // 用 Context 里的真实值渲染约束；静态阶段那份只是占位符，注入它等于没注入
                        List<String> constraints = null;
                        if (projection != null && injectConstraints) {
                            constraints = ConstraintProjector.renderWithRuntimeValues(
                                    projection, fuzzContext.getLatestContext().getParamsValue());
                        }
                        long budget = (gradeBudget && projection != null)
                                ? FuzzBudget.grade(CONFIG_PROPERTY.getMaxFuzzTime(), projection.getComplexityScore(), budgetThreshold)
                                : CONFIG_PROPERTY.getMaxFuzzTime();

                        int tryCount = 0;
                        while (tryCount < CONFIG_PROPERTY.getMaxRetryCount() && stepFuzzResult == null) {
                            log.info("[ context propagation fuzzing start... ]");
                            stepFuzzResult = this.fuzzing(fuzzAnalysis, solver, fuzzContext,
                                    targetMethodCall, triggeredMethodCall, abstractMethodPrompt, constraints, budget);
                            tryCount++;
                            log.info("[ context propagation fuzzing end, result: {}]", (stepFuzzResult != null ? "success... " : "fail... "));
                        }

                        // ---- B4 定长反馈重试（SPEC2 §3.3）----
                        // maxRetries=0 时 FeedbackGate 直接判否，下面整段不执行：不诊断、不精炼、
                        // 不检索、不生成新 prompt、不建任何文件，路径与 f18be25f 一致。
                        if (stepFuzzResult == null
                                && FeedbackGate.isEligible(feedbackActive, projectionActive, breakpointStep)) {
                            feedbackState = new FeedbackState();
                            // lambda 只能捕获事实 final 的局部量，而 constraints 上面被赋过两次
                            final List<String> baseConstraints = constraints;
                            // 重试期间的每个真实请求都算**反馈成本**，包括这次"带着精炼约束重新问
                            // 一遍种子"的请求。它不是 Diagnoser/Refiner 发出的，但它是闭环引起的；
                            // 若归到基线口径，k=3 臂的 llm-calls.txt 就会大于 k=0 臂，
                            // 两臂成本比较重新变得无意义（阶段 A bug #7）。
                            solver.setFeedbackScope(true);
                            try {
                                stepFuzzResult = feedbackLoop().retry(baseConstraints, vulName, i,
                                        AttemptOutcome.failure(lastFuzzSeed, lastInvokeResult), feedbackState,
                                        refined -> captureOutcome(this.fuzzing(fuzzAnalysis, solver,
                                                fuzzContext, targetMethodCall, triggeredMethodCall,
                                                abstractMethodPrompt, refined, budget)));
                            } finally {
                                // 必须复位：同一个 solver 还要服务后续所有步骤，
                                // 漏掉这一句会把它们全部误记成反馈请求。
                                solver.setFeedbackScope(false);
                            }
                        }
                    }

                    if (projectionActive) {
                        StepRecord record = new StepRecord();
                        record.setChainId(chainProjection.getChainId());
                        record.setVulName(vulName);
                        record.setStep(i);
                        record.setKind(projection == null ? null : projection.getKind());
                        record.setBreakpoint(breakpointStep);
                        record.setFuzzSkipped(fuzzSkipped);
                        record.setTrialResult(trialResult);
                        record.setUpgraded(upgraded);
                        record.setStepTimeMs(System.currentTimeMillis() - stepStartTime);
                        // ⚠️ 这是**步骤活动量**，不是成本口径：k>0 时它含反馈重试的请求，
                        // 所以 k=3 臂会大于 k=0 臂——那是应该的，一步里确实多问了几次。
                        // 要比成本请读 output/llm-calls.txt 与 output/feedback-llm-calls.txt，
                        // 那两个文件由 LlmCallLedger 保证互斥、之和等于真实请求总数。
                        record.setLlmCalls(solver.getAskCount() - llmCallsBefore);
                        record.setComplexity(projection == null ? null : projection.getComplexityScore());
                        record.setBranch(projection == null ? null : projection.getBranchScore());
                        // SPEC2 §3.5 的三个新字段。未进闭环时 feedbackState 为 null，
                        // applyFeedback 把它当作全初值处理（triggered=false / retries=0 / category=null）。
                        record.applyFeedback(feedbackState);
                        stepLog.append(record);
                        log.info("[projection-step] {}", record.toJsonLine());

                        // 同步写进 FuzzResult，使 report.json 的每一步也带上投影信息
                        if (stepFuzzResult != null) {
                            FuzzResult stepResult = stepFuzzResult.getKey();
                            stepResult.setProjectionKind(record.getKind() == null ? null : record.getKind().name());
                            stepResult.setProjectionBreakpoint(record.isBreakpoint());
                            stepResult.setProjectionFuzzSkipped(record.isFuzzSkipped());
                            stepResult.setProjectionUpgraded(record.isUpgraded());
                            stepResult.setProjectionLlmCalls(record.getLlmCalls());
                        }
                    }

                    // clean the abstractMethodPrompt
                    abstractMethodPrompt.delete(0, abstractMethodPrompt.length());

                    if (stepFuzzResult != null) {
                        result.addFuzzResult(stepFuzzResult.getKey());
                        fuzzContext.addNewContext(stepFuzzResult.getValue());
                        result.setSuccessStepNum(i);
                    } else {
                        result.setFailStepNum(i);
                        success = false;
                        log.warn("fuzzing stop on {}th step", i);
                        break;
                    }
                } catch (Throwable e) {
                    log.error("StepFuzzError: ", e);
                    result.setFailStepNum(i);
                    success = false;
                    log.warn("fuzzing stop on {}th step", i);
                    break;
                }
            }

            result.setFuzzAllSuccess(success);
            result.setFuzzChainTime(System.currentTimeMillis() - fuzzChainStartTime);

            fuzzChainResultWrapper.addFuzzResult(vulName, result);
        }

        return fuzzChainResultWrapper;
    }

    // process the abstract method
    protected String processAbstractMethod(MethodCall targetMethodCall, MethodCall triggeredMethodCall) throws IOException {
        PromptGenerator generator = new PromptGenerator(targetMethodCall, triggeredMethodCall);
        return generator.generate(false);
    }

    private static final String DIRECT_SYNTHESIS_QUERY = "[projection] direct value synthesis, no LLM query";

    private static final String DIRECT_SYNTHESIS_ANSWER = "[projection] values mapped from the previous step's context";

    /**
     * 非断点步骤的单次合成（SPEC 3.3）：不进重试循环、不进变异循环，只做一次调用 + 校验。
     *
     * <ul>
     *   <li>R1 PASSTHROUGH（且 projection-skip-llm-for-passthrough=true）：完全免 LLM，
     *       由 DirectValueMapper 把上一步 Context 里 callee 的实参值直接映射进 caller 形参；</li>
     *   <li>R2 SIMPLE_DERIVATION：走一次 LLM，并把投影约束注入 prompt。</li>
     * </ul>
     *
     * 任何一步不成立都返回 null，由调用方升级为断点走完整定向 fuzz——这是不漏验证的兜底。
     */
    protected Pair<FuzzResult, Context> trySingleShotSynthesis(StepProjection projection, FuzzAnalysis fuzzAnalysis,
                                                              GPTSolver solver, FuzzContext fuzzContext,
                                                              MethodCall targetMethodCall, MethodCall triggeredMethodCall,
                                                              StringBuilder abstractMethodPrompt) throws Exception {
        boolean skipLlm = projection.getKind() == ProjectionKind.PASSTHROUGH
                && Boolean.TRUE.equals(CONFIG_PROPERTY.getProjectionSkipLlmForPassthrough());

        if (skipLlm && !DirectValueMapper.hasAnyDirectMapping(projection)) {
            log.info("[projection] step has no directly mappable argument, fall back to directed fuzzing");
            return null;
        }

        Context latestContext = fuzzContext.getLatestContext();
        FuzzObjectMapper fuzzObjectMapper = new FuzzObjectMapper(instrumentedFuzzLoader);
        FuzzParser fuzzParser = new FuzzParser(instrumentedFuzzLoader, fuzzObjectMapper);

        Seed seed;
        String query;
        String answer;

        if (skipLlm) {
            seed = fuzzParser.parseSeed(null, latestContext, targetMethodCall);
            if (seed == null) {
                log.info("[projection] null seed from context, fall back to directed fuzzing");
                return null;
            }
            if (!DirectValueMapper.apply(seed.getParamValues(), targetMethodCall.getParameterTypes(),
                    latestContext.getParamsValue(), projection)) {
                log.info("[projection] direct value mapping rejected the projected values, fall back to directed fuzzing");
                return null;
            }
            query = DIRECT_SYNTHESIS_QUERY;
            answer = DIRECT_SYNTHESIS_ANSWER;
        } else {
            List<String> constraints = Boolean.TRUE.equals(CONFIG_PROPERTY.getProjectionInjectConstraints())
                    ? ConstraintProjector.renderWithRuntimeValues(projection, latestContext.getParamsValue())
                    : null;
            Pair<String, String> gptAnswer = solver.getGPTAnswer(targetMethodCall, triggeredMethodCall,
                    abstractMethodPrompt, constraints);
            // 无论试运行成败都写入缓存：失败后紧接着的完整 fuzz 会用同一个 prompt 再问一次，
            // 那是完全重复的付费请求（maxRetryCount 次重试还会把它放大）。
            solver.addGPTAnswerCache(gptAnswer);
            seed = fuzzParser.parseSeed(gptAnswer.getValue(), latestContext, targetMethodCall);
            if (seed == null) {
                return null;
            }
            query = gptAnswer.getKey();
            answer = gptAnswer.getValue();
        }

        fixAndConnectContext(seed, latestContext, fuzzAnalysis, fuzzObjectMapper, targetMethodCall, triggeredMethodCall);

        long beginTime = System.currentTimeMillis();
        InvokeMethodResult invokeMethodResult = this.invokeMethod(seed, targetMethodCall);
        if (invokeMethodResult == null) {
            return null;
        }

        ValidateResult validateResult = validateInvokeResult(fuzzContext, invokeMethodResult);
        if (!validateResult.isSuccess()) {
            return null;
        }

        log.info("*** [projection] single-shot synthesis triggered the vulnerability: {} ===> {} ] ***",
                targetMethodCall.getMethodSubSignature(), triggeredMethodCall.getMethodSubSignature());

        if (!skipLlm) {
            solver.updateGPTServerStatus(query, answer);
        }

        return processTriggerSeed(beginTime, targetMethodCall, seed, query, answer, validateResult, invokeMethodResult);
    }

    protected Pair<FuzzResult, Context> fuzzing(FuzzAnalysis fuzzAnalysis, GPTSolver solver, FuzzContext fuzzContext,
                                                MethodCall targetMethodCall, MethodCall triggeredMethodCall, StringBuilder abstractMethodPrompt)
            throws Exception {
        return fuzzing(fuzzAnalysis, solver, fuzzContext, targetMethodCall, triggeredMethodCall, abstractMethodPrompt,
                null, CONFIG_PROPERTY.getMaxFuzzTime());
    }

    /**
     * @param projectedConstraints 投影约束，注入 prompt；null 表示不注入（与基线一致）
     * @param fuzzTimeBudget       本步变异循环的时间预算，默认 maxFuzzTime
     */
    protected Pair<FuzzResult, Context> fuzzing(FuzzAnalysis fuzzAnalysis, GPTSolver solver, FuzzContext fuzzContext,
                                                MethodCall targetMethodCall, MethodCall triggeredMethodCall, StringBuilder abstractMethodPrompt,
                                                List<String> projectedConstraints, long fuzzTimeBudget)
            throws Exception {
        // ask GPT to understand code
        Pair<String, String> gptAnswer = solver.getGPTAnswer(targetMethodCall, triggeredMethodCall, abstractMethodPrompt, projectedConstraints); // (query content, GPT answer)
        String value = gptAnswer.getValue();
        log.warn("the gpt answer: {}", value);

        // init fuzzing Seed
        Context latestContext = fuzzContext.getLatestContext();
        FuzzObjectMapper fuzzObjectMapper = new FuzzObjectMapper(instrumentedFuzzLoader);
        FuzzParser fuzzParser = new FuzzParser(instrumentedFuzzLoader, fuzzObjectMapper);

        // if the class of target method call is abstract or interface, it will return nullable seed
        Seed initSeed = fuzzParser.parseSeed(value, latestContext, targetMethodCall);

        // B4：种子构造不出来时留下的信号组合 (null, null) 就是 COMPILE_ERROR 的判据。
        // 用 feedbackActive 门控，使 k=0 时这两行完全不执行。
        if (feedbackActive) {
            lastFuzzSeed = initSeed;
            lastInvokeResult = null;
        }

        if (initSeed != null) {
            // fix seed and inject the context into seed
            fixAndConnectContext(initSeed, latestContext, fuzzAnalysis, fuzzObjectMapper, targetMethodCall, triggeredMethodCall);

            SeedQueue queue = new SeedQueue();
            queue.add(initSeed);

            // begin fuzzing
            long beginTime = System.currentTimeMillis();
            long maxFuzzTime = fuzzTimeBudget;

            while (System.currentTimeMillis() - beginTime <= maxFuzzTime) {
                // fuzz loop
                Seed seed = queue.getSeed();
                assert seed != null;

                seed.select();
                int energy = seed.getEnergy();

                for (int i = 0; i <= energy; i++) { // energy represent the mutation count
                    boolean isSelf = (i == 0);
                    Seed subSeed;

                    if (isSelf) {
                        subSeed = seed;
                        if (subSeed.getEvaluateStatus()) continue;
                    } else {
                        // mutation a new Seed
                        subSeed = Mutator.mutateSeed(seed, fuzzAnalysis, latestContext);
                    }

                    // execute the seed
                    InvokeMethodResult invokeMethodResult = this.invokeMethod(subSeed, targetMethodCall);
                    if (invokeMethodResult == null) {
                        log.warn("invokeMethodResult is null");
                        continue;
                    }

                    // B4：每轮覆盖，循环结束后留下的就是**末次**信号，正是 SPEC2 §3.3 里
                    // diagnose(seed, lastResult, constraints) 要的那两个参数。
                    if (feedbackActive) {
                        lastFuzzSeed = subSeed;
                        lastInvokeResult = invokeMethodResult;
                    }

                    // 唯一的成功判据。B4 的重试路径不另立标准：FeedbackRetryLoop 只判
                    // fuzzing() 返回的是不是 null，而 null 与否完全由这一行决定。
                    ValidateResult validateResult = validateInvokeResult(fuzzContext, invokeMethodResult);

                    if (validateResult.isSuccess()) {
                        // process the seed to context and fuzz result
                        log.info("*** [success trigger the vulnerability in library] ***");
                        log.info("[ {} ===> {} success ]", targetMethodCall.getMethodSubSignature(), triggeredMethodCall.getMethodSubSignature());

                        solver.updateGPTServerStatus(gptAnswer.getKey(), gptAnswer.getValue());
                        solver.addGPTAnswerCache(gptAnswer);
                        return processTriggerSeed(beginTime, targetMethodCall, subSeed,
                                gptAnswer.getKey(), gptAnswer.getValue(), validateResult, invokeMethodResult);
                    } else {
                        // evaluate seed
                        Evaluator.evaluateSeed(subSeed, instrumentedFuzzLoader, targetMethodCall, triggeredMethodCall, invokeMethodResult);

                        // if more interested, add seed to queue
                        if (subSeed.getSeedScore() >= seed.getSeedScore()) {
                            log.info("new seed push into queue");
                            queue.add(subSeed);
                        }
                    }
                }
            }

            return null;
        } else {
            return null;
        }
    }

    protected void fixAndConnectContext(Seed seed, Context context, FuzzAnalysis fuzzAnalysis, FuzzObjectMapper fuzzObjectMapper,
                                        MethodCall targetMethodCall, MethodCall triggeredMethodCall) {
        fixContext(seed, context, fuzzAnalysis, fuzzObjectMapper, targetMethodCall, triggeredMethodCall);
        connectContext(seed, context, fuzzAnalysis, targetMethodCall, triggeredMethodCall);
    }

    protected void fixContext(Seed seed, Context context, FuzzAnalysis fuzzAnalysis, FuzzObjectMapper fuzzObjectMapper,
                              MethodCall targetMethodCall, MethodCall triggeredMethodCall) {
        // fix seed params context
        Object[] paramValues = seed.getParamValues();
        Object[] contextParams = context.getParamsValue();
        Class<?>[] parameterTypes = targetMethodCall.getParameterTypes();

        for (int i = 0; i < paramValues.length; i++) {
            Integer pos = fuzzAnalysis.locateParamPos(targetMethodCall.getMethodSignature(), i);
            if (pos == -1) continue;

            TaintParam taintParam = fuzzAnalysis.getTaintParamFromMethodParams(targetMethodCall.getMethodSignature(), i);

            if (taintParam == null) continue;

            HashSet<String> attributes = taintParam.getAttributes();

            if (paramValues[i] == null ||
                    (parameterTypes[i] == String.class && ReUtil.isMatch(Pattern.compile(".*<(\\d+)>.*"), paramValues[i].toString()))) {
                // fix NULL situation or GPT wrong answer situation
                if (pos >= 0 && pos < contextParams.length && contextParams[pos] != null) {
                    if (parameterTypes[i].isAssignableFrom(contextParams[pos].getClass())) {
                        paramValues[i] = contextParams[pos];
                    } else if (parameterTypes[i].isAssignableFrom(Collection.class)) {
                        Collection collection = new ArrayList();
                        collection.add(contextParams[pos]);
                        paramValues[i] = collection;
                    } else {
                        Object o = ObjectUtil.newObject(parameterTypes[i]);
                        if (o != null && attributes != null) {
                            for (Field field : o.getClass().getDeclaredFields()) {
                                if (attributes.contains(field.getName())) {
                                    try {
                                        Object mappingValue = fuzzObjectMapper.mapping(contextParams[pos], field.getType());
                                        if (mappingValue != null && field.getType().isAssignableFrom(mappingValue.getClass())) {
                                            ReflectionUtil.setFieldValue(o, field.getName(), mappingValue);
                                        }
                                    } catch (Exception ignored) {
                                    }
                                }
                            }
                        }
                        paramValues[i] = o;
                    }
                }
            } else {
                // fix attribute forget situation
                if (pos >= 0 && pos < contextParams.length && contextParams[pos] != null) {
                    Object o = paramValues[i];

                    assert o != null;
                    if (attributes != null) {
                        for (Field field : o.getClass().getDeclaredFields()) {
                            if (attributes.contains(field.getName())) {
                                try {
                                    Object mappingValue = fuzzObjectMapper.mapping(contextParams[pos], field.getType());
                                    if (mappingValue != null && field.getType().isAssignableFrom(mappingValue.getClass())) {
                                        ReflectionUtil.setFieldValue(o, field.getName(), mappingValue);
                                    }
                                } catch (Exception ignored) {
                                }
                            }
                        }
                    }
                    paramValues[i] = o;
                }
            }
        }

        // fix seed object context
        Object object = seed.getObject();
        if (object != null) {
            Field[] declaredFields = object.getClass().getDeclaredFields();

            for (Field field : declaredFields) {
                field.setAccessible(true);

                String fieldSignature = FieldUtil.getFieldSignature(object.getClass(), field);
                Integer pos = fuzzAnalysis.locateParamPos(fieldSignature);
                if (pos == -1) continue;

                TaintField taintField = fuzzAnalysis.getTaintFieldFromMethodParams(fieldSignature);

                if (taintField == null) continue;

                HashSet<String> attributes = taintField.getAttributes();


                Object fieldValue = null;
                // get field value
                try {
                    fieldValue = ReflectionUtil.getFieldValue(object, field.getName());
                } catch (Exception e) {
                    continue;
                }

                if (fieldValue == null ||
                        (field.getType() == String.class && ReUtil.isMatch(Pattern.compile(".*<(\\d+)>.*"), fieldValue.toString()))) {
                    // fix NULL situation or GPT random answer situation
                    if (pos >= 0 && pos < contextParams.length && contextParams[pos] != null) {
                        if (field.getType().isAssignableFrom(contextParams[pos].getClass())) {
                            try {
                                ReflectionUtil.setFieldValue(object, field.getName(), contextParams[pos]);
                            } catch (Exception ignored) {
                            }
                        } else if (field.getType().isAssignableFrom(Collection.class)) {
                            Collection collection = new ArrayList();
                            collection.add(contextParams[pos]);
                            try {
                                ReflectionUtil.setFieldValue(object, field.getName(), collection);
                            } catch (Exception ignored) {
                            }
                        } else {
                            Object o = ObjectUtil.newObject(field.getType());
                            if (o != null && attributes != null) {
                                for (Field fieldOfField : o.getClass().getDeclaredFields()) {
                                    if (attributes.contains(fieldOfField.getName())) {
                                        try {
                                            Object mappingValue = fuzzObjectMapper.mapping(contextParams[pos], fieldOfField.getType());
                                            if (mappingValue != null && fieldOfField.getType().isAssignableFrom(mappingValue.getClass())) {
                                                ReflectionUtil.setFieldValue(o, fieldOfField.getName(), mappingValue);
                                            }
                                        } catch (Exception ignored) {
                                        }
                                    }
                                }
                            }
                            try {
                                ReflectionUtil.setFieldValue(object, field.getName(), o);
                            } catch (Exception ignored) {
                            }
                        }
                    }
                } else {
                    // fix attributes forget situation
                    if (pos >= 0 && pos < contextParams.length && contextParams[pos] != null && attributes != null) {
                        for (Field fieldOfField : fieldValue.getClass().getDeclaredFields()) {
                            if (attributes.contains(field.getName())) {
                                try {
                                    Object mappingValue = fuzzObjectMapper.mapping(contextParams[pos], fieldOfField.getType());
                                    if (mappingValue != null && fieldOfField.getType().isAssignableFrom(mappingValue.getClass())) {
                                        ReflectionUtil.setFieldValue(fieldValue, fieldOfField.getName(), mappingValue);
                                    }
                                } catch (Exception ignored) {
                                }
                            }
                        }
                        try {
                            ReflectionUtil.setFieldValue(object, field.getName(), fieldValue);
                        } catch (Exception ignored) {
                        }
                    }
                }

            }
        }
    }

    protected void connectContext(Seed seed, Context context, FuzzAnalysis fuzzAnalysis, MethodCall targetMethodCall, MethodCall triggeredMethodCall) {
        // connect context
        if (triggeredMethodCall.isStatic() || triggeredMethodCall.isConstructor()) return;

        if (targetMethodCall.getClazz().equals(triggeredMethodCall.getClazz())) {
            // if belong to the same class
            Object contextObject = context.getObject();
            Object object = seed.getObject();

            Class<?> clazz = object.getClass();

            for (Field field : clazz.getDeclaredFields()) {
                try {
                    Object fieldValue = ReflectionUtil.getFieldValue(contextObject, field.getName());
                    if (checkIsModified(fieldValue)) {
                        ReflectionUtil.setFieldValue(object, field.getName(), fieldValue);
                    }
                } catch (Throwable ignored) {
                }
            }
        } else {
            // if belong to different classes
            if (!targetMethodCall.isStatic()) {
                Object object = seed.getObject();

                assertNotNull(object);

                Class<?> clazz = object.getClass();
                for (Field field : clazz.getDeclaredFields()) {
                    if (fuzzAnalysis.isVariableSource(FieldUtil.getFieldSignature(clazz, field))) {
                        try {
                            if (field.getType().isAssignableFrom(context.getObject().getClass())) {
                                // directly set field
                                ReflectionUtil.setFieldValue(object, field.getName(), context.getObject());
                            } else if (List.class.isAssignableFrom(field.getType())) {
                                // warp with List
                                List list = (List) ObjectUtil.newObject(field.getType());
                                list.add(context.getObject());
                                ReflectionUtil.setFieldValue(object, field.getName(), list);
                            } else if (Set.class.isAssignableFrom(field.getType())) {
                                // warp with Set
                                Set set = (Set) ObjectUtil.newObject(field.getType());
                                set.add(context.getObject());
                                ReflectionUtil.setFieldValue(object, field.getName(), set);
                            }
                        } catch (Throwable ignored) {
                            log.warn("set variable field fail");
                        }
                    }
                }
                seed.setObject(object);
            }

            Object[] paramValues = seed.getParamValues();

            assertNotNull(paramValues);

            Class[] parameterTypes = targetMethodCall.getParameterTypes();

            assertEquals(parameterTypes.length, paramValues.length);

            for (int i = 0; i < paramValues.length; i++) {
                if (fuzzAnalysis.isVariableSource(targetMethodCall.getMethodSignature(), i)) {
                    try {
                        if (parameterTypes[i].isAssignableFrom(context.getObject().getClass())) {
                            // directly set field
                            paramValues[i] = context.getObject();
                        } else if (List.class.isAssignableFrom(parameterTypes[i])) {
                            // warp with List
                            List list = (List) ObjectUtil.newObject(parameterTypes[i]);
                            list.add(context.getObject());
                            paramValues[i] = list;
                        } else if (Set.class.isAssignableFrom(parameterTypes[i])) {
                            // warp with Set
                            Set set = (Set) ObjectUtil.newObject(parameterTypes[i]);
                            set.add(context.getObject());
                            paramValues[i] = set;
                        }
                    } catch (Throwable ignored) {
                        log.warn("set variable param fail");
                    }
                }
            }
            seed.setParamValues(paramValues);
        }
    }

    protected boolean checkIsModified(Object value) {
        if (value == null) {
            return false;
        }

        if (Integer.class.equals(value.getClass())) {
            return !((Integer) value).equals((int) 0);
        }

        if (Float.class.equals(value.getClass())) {
            return !((Float) value).equals((float) 0);
        }

        if (Character.class.equals(value.getClass())) {
            return !((Character) value).equals((char) 0);
        }

        if (Long.class.equals(value.getClass())) {
            return !((Long) value).equals((long) 0);
        }

        if (Byte.class.equals(value.getClass())) {
            return !((Byte) value).equals((byte) 0);
        }

        if (Short.class.equals(value.getClass())) {
            return !((Short) value).equals((short) 0);
        }

        if (Double.class.equals(value.getClass())) {
            return !((Double) value).equals((double) 0);
        }

        return true;
    }


    protected Pair<FuzzResult, Context> processTriggerSeed(long beginTime,
                                                           @NonNull MethodCall nextFuzzMethodCall,
                                                           @NonNull Seed triggerSeed,
                                                           @NonNull String gptQuery,
                                                           String gptAnswer,
                                                           @NonNull ValidateResult validateResult,
                                                           @NonNull InvokeMethodResult invokeMethodResult) {
        // process the result fuzzResult
        FuzzResult fuzzResult = new FuzzResult();
        fuzzResult.setSeed(triggerSeed);
        fuzzResult.setConsumeTime(System.currentTimeMillis() - beginTime);
        fuzzResult.setFuzzTargetObj(triggerSeed.getObject());
        fuzzResult.setFuzzArgs(triggerSeed.getParamValues());
        fuzzResult.setInvokeResult(invokeMethodResult);
        fuzzResult.setValidateThrow(validateResult.getValidateThrow());
        fuzzResult.setSuccess(validateResult.isSuccess());

        // process the new context
        Context newContext = new Context();
        newContext.setClazz(nextFuzzMethodCall.getClazz());
        newContext.setObject(triggerSeed.getObject());
        newContext.setParamsValue(triggerSeed.getParamValues());
        newContext.setGptQuery(gptQuery);
        newContext.setGptAnswer(gptAnswer);
        newContext.setMethodType(nextFuzzMethodCall.getMethodType());
        if (nextFuzzMethodCall.isMethod()) {
            newContext.setMethod(nextFuzzMethodCall.getMethod());
        } else if (nextFuzzMethodCall.isConstructor()) {
            newContext.setConstructor(nextFuzzMethodCall.getConstructor());
        } else {
            throw new RuntimeException("method type error");
        }

        return new Pair<>(fuzzResult, newContext);
    }

    private boolean checkInputValid(Object[] validInputs, Object[] inputParams) {
        if (validInputs.length != inputParams.length) return false;
        for (int i = 0; i < validInputs.length; i++) {
            if (validInputs[i] == null) {
                if (inputParams[i] != null) {
                    return false;
                }
            } else {
                if (validInputs[i] instanceof String || validInputs[i] instanceof URI) {
                    if (!Objects.equals(validInputs[i], inputParams[i])) {
                        return false;
                    }
                }
                if (validInputs[i].getClass().isPrimitive()) {
                    if (validInputs[i] != inputParams[i]) {
                        return false;
                    }
                }
            }
        }
        return true;
    }

    protected ValidateResult validateInvokeResult(FuzzContext context, InvokeMethodResult result) throws Exception {

        TestcaseUnit testcaseUnit = context.getTestcaseUnit();
        Class<?> clazz = instrumentedFuzzLoader.loadClass(testcaseUnit.getTestcaseClassName());

        Method method;
        Object testInput;

        boolean returnValueValidateStatus = false;
        boolean throwValidateStatus = false;

        // check reachable
        if (ResultStatus.NotReached.equals(result.getResultStatus())) {
            return new ValidateResult(false);
        }

        // check input valid
        if (!checkInputValid(context.getValidInput(), result.getInputParams())) {
            return new ValidateResult(false);
        }

        // check timeout
        if (result.getThrowValue() instanceof TestTimedOutException) {
            return new ValidateResult(true, new TestTimedOutException(TIME_OUT, TIME_UNIT));
        }

        Throwable validateThrow = null;
        if (testcaseUnit.isNeedValidateReturnValue()) {
            method = ReflectionUtil.getMethodByName(clazz, testcaseUnit.getValidateReturnValueMethodName());

            assert method != null;

            testInput = result.getReturnValue();
            try {
                method.invoke(clazz.newInstance(), testInput);
            } catch (InvocationTargetException e) {
                if (e.getTargetException() instanceof AssertionError) {
                    validateThrow = e.getCause();
                    returnValueValidateStatus = true;
                } else {
                    log.warn("ValidateFail: ", e.getCause());
                    return new ValidateResult(false);
                }
            }
        }

        if (testcaseUnit.isNeedValidateThrow()) {
            method = ReflectionUtil.getMethodByName(clazz, testcaseUnit.getValidateThrowMethodName());

            assert method != null;

            testInput = result.getThrowValue();
            try {
                method.invoke(clazz.newInstance(), testInput);
            } catch (InvocationTargetException e) {
                if (e.getTargetException() instanceof AssertionError) {
                    validateThrow = e.getTargetException();
                    throwValidateStatus = true;
                } else {
                    log.warn("ValidateFail: ", e.getCause());
                    return new ValidateResult(false);
                }
            }
        }

        if (testcaseUnit.isNeedValidateThrow() && testcaseUnit.isNeedValidateReturnValue()) {
            return new ValidateResult(returnValueValidateStatus && throwValidateStatus, validateThrow);
        } else if (testcaseUnit.isNeedValidateReturnValue()) {
            return new ValidateResult(returnValueValidateStatus, validateThrow);
        } else if (testcaseUnit.isNeedValidateThrow()) {
            return new ValidateResult(throwValidateStatus, validateThrow);
        } else {
            log.error("An illegal verification status has occurred");
        }

        return new ValidateResult(false);
    }

    protected InvokeMethodResult invokeMethod(Seed seed, MethodCall targetMethodCall) {
        ClassLoader currnetClassLoader = Thread.currentThread().getContextClassLoader();

        Thread.currentThread().setContextClassLoader(instrumentedFuzzLoader);
        InvokeMethodResult invokeMethodResult = new InvokeMethodResult();
        try {
            beforeInvokeMethod(); // reset the state node map

            Throwable throwable = null;
            if (targetMethodCall.isMethod()) {
                Method fuzzMethod = targetMethodCall.getMethod();
                fuzzMethod.setAccessible(true);

                throwable = new MethodInvokeWrapper(
                        () -> fuzzMethod.invoke(seed.getObject(), seed.getParamValues()), TIME_OUT, TIME_UNIT)
                        .invoke();
            } else if (targetMethodCall.isConstructor()) {
                Constructor<?> fuzzConstructor = targetMethodCall.getConstructor();
                fuzzConstructor.setAccessible(true);

                throwable = new MethodInvokeWrapper(
                        () -> fuzzConstructor.newInstance(seed.getParamValues()), TIME_OUT, TIME_UNIT)
                        .invoke();
            } else {
                throw new RuntimeException("method type error");
            }

            // log if throwable error
            if (throwable instanceof NoClassDefFoundError) {
                log.error("fuzz constructor error: ", throwable);
            }

            afterInvokeMethod(invokeMethodResult);

            // process the timeout
            if (throwable instanceof TestTimedOutException) {
                invokeMethodResult.setThrowValue(throwable);
            }
        } catch (Exception t) {
            log.error("InvokeMethodError: ", t);
            return null;
        }

        Thread.currentThread().setContextClassLoader(currnetClassLoader);
        return invokeMethodResult;
    }

    private void beforeInvokeMethod() throws Exception {
        // reset the GlobalStateTable
        Class<?> stateTableClass = instrumentedFuzzLoader.loadClass(FuzzClassLoader.STATE_TABLE_CLASS_NAME);
        Method resetMethod = stateTableClass.getDeclaredMethod("reset");
        resetMethod.invoke(null);
    }

    private void afterInvokeMethod(InvokeMethodResult result) throws Exception {
        // retrieve the stateNode to InvokeMethodResult
        MethodCall vulMethodCall = this.chain.getVulMethodCall();
        String methodSignature = vulMethodCall.getMethodSignature();

        Class<?> tableClass = instrumentedFuzzLoader.loadClass(FuzzClassLoader.STATE_TABLE_CLASS_NAME);
        Class<?> nodeClass = instrumentedFuzzLoader.loadClass(FuzzClassLoader.STATE_NODE_CLASS_NAME);

        Method getStateSetMethod = tableClass.getDeclaredMethod("getStateSet");
        Method getStateTableMethod = tableClass.getDeclaredMethod("getStateTable");
        Method getValueMethod = nodeClass.getDeclaredMethod("getValue");

        Set<String> stateSet = (Set<String>) getStateSetMethod.invoke(null);
        if (stateSet.contains(methodSignature)) {
            result.setResultStatus(ResultStatus.Reached);
        } else {
            result.setResultStatus(ResultStatus.NotReached);
        }

        Map<String, StateNode> stateNodeMap = (Map<String, StateNode>) getStateTableMethod.invoke(null);

        String returnKey = methodSignature + "#return";
        String throwKey = methodSignature + "#throw";

        Object returnStateNode = stateNodeMap.getOrDefault(returnKey, null);
        if (returnStateNode != null) {
            Object returnValue = getValueMethod.invoke(returnStateNode);
            result.setReturnValue(returnValue);
        } else {
            result.setReturnValue(null);
        }

        Object throwStateNode = stateNodeMap.getOrDefault(throwKey, null);
        if (throwStateNode != null) {
            Object throwValue = getValueMethod.invoke(throwStateNode);
            result.setThrowValue((Throwable) throwValue);
        } else {
            result.setThrowValue(null);
        }

        Integer argNum = vulMethodCall.getArgNum();
        Object[] inputParams = new Object[argNum];
        for (int i = 0; i < argNum; i++) {
            String key = vulMethodCall.getMethodSignature() + "#" + i;
            Object stateNode = stateNodeMap.get(key);
            if (stateNode != null) {
                inputParams[i] = getValueMethod.invoke(stateNode);
            } else {
                log.warn("input state node is null");
            }
        }
        result.setInputParams(inputParams);
    }

    protected FuzzAnalysis analysisMethodCallStep(MethodCall targetMethodCall, MethodCall triggeredMethodCall) {
        Set<TaintObject> cfgTaintObjects = null, mpTaintObjects = null, varTaintObjects = null;

        // taint Control-Flow-Related variables
        TaintFlowAnalysis cfgAnalysis = new ControlFlowVariableAnalysis(targetMethodCall, triggeredMethodCall);
        cfgTaintObjects = cfgAnalysis.doAnalysis();
        log.info("ControlFlowVariableAnalysis: {}", cfgTaintObjects);

        // taint Exploit-Related variables
        TaintFlowAnalysis methodAnalysis = new MethodParameterAnalysis(targetMethodCall, triggeredMethodCall);
        mpTaintObjects = methodAnalysis.doAnalysis();
        log.info("MethodParameterAnalysis: {}", mpTaintObjects);

        // Map Exploit-Related variables
        MethodParameterMappingAnalysis mapAnalysis = new MethodParameterMappingAnalysis(targetMethodCall, triggeredMethodCall);
        mapAnalysis.doAnalysis();
        Map<Integer, Set<TaintObject>> taintObjectMap = mapAnalysis.getTaintObjectMap();
        log.info("MethodParameterMappingAnalysis: {}", taintObjectMap);

        if (!targetMethodCall.getClazz().equals(triggeredMethodCall.getClazz()) && !triggeredMethodCall.isStatic()) {
            TaintFlowAnalysis variableTrackingAnalysis = new VariableTrackingAnalysis(targetMethodCall, triggeredMethodCall);
            varTaintObjects = variableTrackingAnalysis.doAnalysis();
            log.info("VariableTrackingAnalysis: {}", varTaintObjects);
        }

        // remove the Exploit-Related variables taint in cfgTaint
        for (TaintObject mpTaintObject : mpTaintObjects) {
            cfgTaintObjects.remove(mpTaintObject);
        }

        if (varTaintObjects != null) {
            for (TaintObject varTaintObject : varTaintObjects) {
                cfgTaintObjects.remove(varTaintObject);
            }
        }

        return new FuzzAnalysis(cfgTaintObjects, mpTaintObjects, taintObjectMap, varTaintObjects);
    }

}
