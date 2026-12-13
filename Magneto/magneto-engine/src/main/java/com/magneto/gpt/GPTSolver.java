package com.magneto.gpt;

import cn.hutool.core.io.file.FileWriter;
import cn.hutool.core.lang.Pair;
import cn.hutool.extra.spring.SpringUtil;
import cn.hutool.json.JSONObject;
import cn.hutool.json.JSONUtil;
import com.magneto.config.ConfigProperty;
import com.magneto.config.GlobalConfiguration;
import com.magneto.staticanalysis.MethodCall;
import lombok.extern.slf4j.Slf4j;

import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

@Slf4j
public class GPTSolver {

    public static final String FIELD_PROPERTIES_KEY = "FieldProperties";

    public static final String INPUT_PARAMETERS_KEY = "Arguments";

    private static final ConfigProperty CONFIG_PROPERTY = SpringUtil.getBean(ConfigProperty.class);

    private final GPTServer gptServer;

    private int askCount = 0;

    /**
     * 反馈 scope 标志（SPEC2 §3.4）。为真期间发出的每个真实请求都算**反馈成本**，
     * 包括重试时那次「带着精炼后的约束重新问一遍种子」的请求——它虽然不是 Diagnoser/Refiner
     * 发出的，但它是闭环引起的；若归到基线口径，k=3 臂的 llm-calls.txt 就会大于 k=0 臂，
     * 两臂成本比较重新变得无意义（阶段 A bug #7）。
     *
     * <p>调用方必须在 try/finally 里复位，否则同一 solver 后续步骤的请求会被全部误记成反馈。
     */
    private boolean feedbackScope = false;

    /**
     * 全进程真实 API 请求数（缓存命中不计）。仅在 -Dmagneto.llm.calls.metric=true 时落盘。
     *
     * <p>⚠️ B4 起语义**收窄**：不再包含反馈 scope 内的请求。反馈请求数走
     * {@link LlmCallLedger#getTotalFeedbackAskCount()}，落盘到 output/feedback-llm-calls.txt。
     * 两者互斥，之和才是真实请求总数。
     */
    public static int getTotalAskCount() {
        return LlmCallLedger.getTotalAskCount();
    }

    private static final Map<String, Pair<String, String>> QUERY_RECORD_MAP = new HashMap<>(); // prompt string ---> (prompt, answer)

    public GPTSolver() {
        ConfigProperty config = SpringUtil.getBean(ConfigProperty.class);
        this.gptServer = new GPTServer(null, config.getGptModelName());
    }

    // <prompt string, gpt answer string>
    public Pair<String, String> getGPTAnswer(MethodCall targetMethodCall, MethodCall triggeredMethodCall, StringBuilder abstractMethodPrompt) throws IOException {
        return getGPTAnswer(targetMethodCall, triggeredMethodCall, abstractMethodPrompt, null);
    }

    /**
     * @param projectedConstraints 断点步骤的投影约束，注入 prompt；null 表示不注入（基线行为）
     */
    public Pair<String, String> getGPTAnswer(MethodCall targetMethodCall, MethodCall triggeredMethodCall,
                                             StringBuilder abstractMethodPrompt, List<String> projectedConstraints) throws IOException {
        PromptGenerator generator = new PromptGenerator(targetMethodCall, triggeredMethodCall)
                .withProjectedConstraints(projectedConstraints);
        String prompt = generator.generate(abstractMethodPrompt);

        // prompt 落盘（-Dmagneto.prompt.dump=true 时）。GlobalConfiguration 只在这一处出现：
        // LlmCallLedger 刻意不引用它，否则那个类无法单测。
        LlmCallLedger.dumpPromptIfEnabled(prompt, feedbackScope, GlobalConfiguration.OUTPUT_DIR);

        // firstly get GPT answer from cache
        if (QUERY_RECORD_MAP.containsKey(prompt)) {
            LlmCallLedger.recordCacheHit(feedbackScope);
            return QUERY_RECORD_MAP.get(prompt);
        }


        String answer = null;
        if (CONFIG_PROPERTY.getEnableGpt()) {
            askCount++;
            LlmCallLedger.recordRealRequest(feedbackScope);
            answer = gptServer.askGPT(prompt);
        }

        answer = trimAnswer(answer);
        // validate the answer
        if (!validateAnswer(answer)) {
            answer = null;
        }
        return new Pair<>(prompt, answer);
    }

    /**
     * 本实例真实发出的 LLM 请求次数（缓存命中不计），用于步骤级埋点的 llm_calls。
     *
     * <p>⚠️ 这是**步骤活动量**，不是成本口径：反馈重试期间的请求也计在这里，
     * 所以 k=3 臂的 llm_calls 会大于 k=0 臂——那是应该的，一步里确实多问了几次。
     * 要比成本请读 {@code output/llm-calls.txt} 与 {@code output/feedback-llm-calls.txt}，
     * 那两个文件由 {@link LlmCallLedger} 保证互斥。
     */
    public int getAskCount() {
        return askCount;
    }

    /** 进入/离开反馈 scope。调用方必须在 try/finally 里成对使用。 */
    public void setFeedbackScope(boolean feedbackScope) {
        this.feedbackScope = feedbackScope;
    }

    public boolean isFeedbackScope() {
        return feedbackScope;
    }

    public void addGPTAnswerCache(Pair<String, String> gptAnswer) {
        String prompt = gptAnswer.getKey();
        if (!QUERY_RECORD_MAP.containsKey(prompt)) {
            QUERY_RECORD_MAP.put(prompt, gptAnswer);
        }
    }

    private String trimAnswer(String answer) {
        if (answer == null) {
            return null;
        }
        String[] split = answer.split("\n");
        StringBuilder sb = new StringBuilder();
        if (split[0].contains("```json")) {
            int i = 1;
            while (i < split.length && !split[i].contains("```")) {
                sb.append(split[i]);
                sb.append("\n");
                i++;
            }
            return sb.toString();
        } else {
            return answer;
        }
    }

    public void updateGPTServerStatus(String prompt, String answer) {
        this.gptServer.setLastUserAsk(prompt);
        this.gptServer.setLastGPTAnswer(answer);
    }

    private boolean validateAnswer(String answer) {
        if (answer == null) return false;
        try {
            JSONObject jsonObject = JSONUtil.parseObj(answer);
            return jsonObject.containsKey(FIELD_PROPERTIES_KEY) && jsonObject.containsKey(INPUT_PARAMETERS_KEY);
        } catch (Exception e) {
            return false;
        }
    }

    // e.g. Map<String, String> ---> Map
    private String getTrimTypeName(String typeName) {
        int pos = typeName.indexOf('<');
        if (pos == -1) return typeName;
        else return typeName.substring(0, pos);
    }

    public static void SaveGPTAnswerCache(File file) {
        FileWriter writer = new FileWriter(file);
        List<Map<String, String>> result = new ArrayList<>();

        for (Map.Entry<String, Pair<String, String>> entry : QUERY_RECORD_MAP.entrySet()) {
            Map<String, String> map = new HashMap<>();
            Pair<String, String> pair = entry.getValue();

            map.put("prompt", pair.getKey());
            map.put("answer", pair.getValue());
            result.add(map);
        }

        writer.write(JSONUtil.toJsonPrettyStr(result));
    }
}
