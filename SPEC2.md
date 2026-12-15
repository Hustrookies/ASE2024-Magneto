# SPEC2：证据规模化与反馈闭环最小版（12 月阶段 B）

> 对应计划：[12月任务清单与实现方案.md](../dec26/12月任务清单与实现方案.md) D0—D9
>
> 前置：[SPEC.md](SPEC.md)（阶段 A，S0—S5 全部验收通过）。基线 commit **`f18be25f`**，分支 `projection`。
>
> 工程：`ASE2024-Magneto/Magneto`（Java 8 + Soot 4.5.0 + Spring Boot 2.7.17）
>
> 状态：**B0—B5 全部执行完毕**（12/8—12/16）。52 条验收标准中 **49 条已勾**，
> **2 条经核实未达标、按原样留空未追认**：B2 第 3 条（成功 rep 102/108 < 103）与
> B3 第 1 条（`git log -1 -- PREREG.md` 的时间戳晚于首个 rep 约 49.4 h）；两条的处置与理由都写在该条注解内。**本文刻意不再用行号引用自己**——B5 的一次提交就把全部行号推移了 8 行，行号引用在下一次编辑后必然失效。
> 本 SPEC 由 12/7 的计划评审与实测勘察产出；代码地图中的行号在 12/16 复核时发现**一处已漂移**
> （`run_projection_experiment.sh` 的短预算告警从 L90—91 移到 L176—179），已就地订正而非改原句。
>
> 验收证据（**均已产出**）：`dataset/`（B1）、`experiments/dec-screen/`（B2）、
> `experiments/dec-deep/`（B3，含 **PREREG.md**）、`experiments/dec-budget/`（B3）、
> `experiments/dec-feedback/` 与 `experiments/dec-feedback-snapshot/`（B4）、`runs/README.md`（B0）、
> `../dec26/中期进度报告.md`、`../dec26/P2验收自查.md`、`../dec26/1月任务清单草稿.md`、
> `docs/论文第2章-相关工作.md`、`docs/stage-B-summary.md`、`scripts/demo_midterm.sh`（B5）。
> 六条 B5 标准由 `scripts/tests/test_b5_acceptance.sh` 机械核验（137 项断言），四个全月总账数字由
> `scripts/monthly_ledger.sh` 从一手文件算出。

---

## 1. 目标与非目标

**目标（阶段 B，12/7—12/31）：**

1. **把创新点一的证据做硬**——11 月只有 3 个案例、注入消融 n=5 且 p≈0.55、并跑在工具自己告警"不具判别力"的 20—40 s 预算下。阶段 B 要在 **60 s 预算**、**分层统计**、**预注册判据**下重做，规模扩到 18 对广度筛 + 5 对 × 20 轮深度消融；
2. **建成统一数据集 V1**——curate `Evaluation_Data/` 中现成的 **84 个（客户端, 漏洞）对**（49 客户端 × 32 漏洞，三方 baseline 覆盖完全重合），做构建验证与链稳定性预检；
3. **补上 11 月没做的生产预算耗时对照**——600 s 预算下的耗时/LLM 对照，回答"短预算伪影消除后收益方向是否改变"；
4. **实现反馈闭环最小可验证版**——断点步骤完整 fuzz 失败后的定长「诊断 → 精炼约束 → 检索经验 → 重试」，含触发计数与独立 LLM 计数；
5. **机时与磁盘治理**——2 核 / 3 GB 内存 / 15 GB 可用磁盘下，让 ~78 h 串行批跑与 ~700 轮产物可容纳、可续跑、可校验；
6. 中期检查材料与相关工作第 2 章。

**非目标（明确顺延至 1 月，阶段 B 不做）：**

- **ReAct 自主编排的 Fuzzing Supervisor**（动态决策 mutate/diagnose/refine/回退/终止）——决策不确定性会破坏阶段 B 统计结论的归因；阶段 B 只做**定长循环**；
- **回退到前一断点重调**——需跨步骤状态管理，且破坏分层实验设计；
- **误报提前终止**——缺误报 ground truth 标注；
- **约束净化（支持度剪枝）**——k≤3 轮重试下每条约束的支持度证据太薄，测不出剪枝收益；
- **经验净化 / 上下文净化**——依赖 Experience Store 积累足够历史；
- **三层漏斗第二层（数据流可满足性）与第三层（客户端现场可满足性）**；
- **历史脆弱分数**——依赖 Experience Store + 净化后的可信经验；
- **阈值 τ 系统标定、复杂度分级 fuzz 预算消融**（后者已实现、默认关闭，开启会给对照引入第二个变量）；
- **符号级约束表达**——阶段 A 的值级投影已支撑本月结论；
- **RNG 播种**（`RandomUtil`/`InputGenerator` 加可配置种子以获得真配对与可复现性）——阶段 B 用分层 CMH 规避伪配对问题，播种做完才能把分析升级为真配对；
- **Mimicry (Transfer) / Vesta 独立复现**——三方 baseline 数据一律按仓库录制结果引用并披露来源。

---

## 2. 代码地图（已勘察，行号对应 `f18be25f`）

| 组件 | 位置 | 与阶段 B 的关系 |
|---|---|---|
| **链循环（B4 挂载点外层）** | `Magneto.java` `fuzzVulCallChain()` L258—291；`StepFuzzRunner` 在 **L263 循环外构造一次**，链循环 L268—273 | 同一实例处理所有链 → 同 classloader、同静态字段。这一点在 B0 的埋点核实中是关键证据 |
| 输出目录准备 | `Magneto.java` `prepareOutputDir()` L65—68，仅在 `run()` L376—377 调用**一次** | 排除了"中途删除 output 目录"这一假设 |
| `OUTPUT_DIR` 定义与赋值 | `config/GlobalConfiguration.java` L22（`OUTPUT_DIR_PATH`）、L32（`OUTPUT_DIR`）；`MagnetoApplication.java` L67—72 依 `-output` 重赋值 | B0/B3 的产物路径基准；两次构造路径相同已由插桩验证 |
| **分步 fuzz 循环（B4 核心改造点）** | `fuzz/runner/StepFuzzRunner.fuzzCallChain()`：投影块 L120—134、步骤循环 L136、非断点分派 L173—195、完整 fuzz 路径 L197—216（重试循环 **L208—215**）、埋点 L218—245 | B4 的定长重试挂在 L208—215 的重试循环之后；埋点 L218—245 需扩字段 |
| 单次合成（非断点路径） | `StepFuzzRunner.trySingleShotSynthesis()` L299 | 阶段 A 已实现，B 阶段不改；其失败升级路径是 B4 重试的对照 |
| 单步 fuzz 实现 | `StepFuzzRunner.fuzzing()` 重载 L372 / L383；预算循环 **L409—411**（`while (elapsed <= maxFuzzTime)`） | **`maxFuzzTime` 是逐步预算**，单轮上界 = 断点数 × 预算 × 链数 → B3 生产预算批次必须加硬 timeout |
| 共享校验谓词 | `StepFuzzRunner.validateInvokeResult()` L815 | 阶段 A 的核心不变量："分类只决定是否搜索，不决定是否算成功"。B4 的重试路径**必须复用同一谓词**，不得新造成功判据 |
| 种子回填 / 单步污点分析 | `StepFuzzRunner.fixContext()` L474；`analysisMethodCallStep()` L1001 | B4 重试时重新合成种子复用 `fixContext` |
| 埋点落盘 | `staticanalysis/projection/ProjectionStepLog.java`：`TRUNCATED_THIS_RUN` 守卫 L26—39、`append()` L41—51（`catch(Throwable)` 吞异常仅打 warn） | B0 已核实守卫有效；`append` 静默失败的风险由 B0-a 的回退硬化在**消费端**兜住 |
| 埋点记录 | `staticanalysis/projection/StepRecord.java` L16—48（12 字段） | B4 需扩 `feedback_*` 字段 |
| 投影配置开关 | `config/ConfigProperty.java` L34—83（`projection-mode` / `-skip-llm-for-passthrough` / `-grade-fuzz-budget` / `-inject-constraints`） | B4 新增 `feedback-*` 开关，沿用同一模式（**默认关闭**） |
| 实验脚本 | `scripts/run_projection_experiment.sh`：`FUZZ_TIME` 默认 **L35 = 20000**、短预算告警 **L90—91**（**订正**：12/16 实测已漂移到 **L176—179**，条件是 `SKIP_FUZZ=0 && FUZZ_TIME<60000`）、`-output` L129、`--jar` 选项、`--skip-fuzz` | B2/B3 **必须显式传 `--fuzz-time 60000`**；`--jar` 是 B0 jar 冻结副本的挂载点 |
| 聚合脚本 | `scripts/aggregate_projection_results.py`：`run.log` 为权威源 L85—99、**jsonl 静默回退 L101—111**、`log_gpt_answers` L132—139、`step rows` 打印 L249 | B0-a 把 L101—111 的回退改为默认硬失败；B0（D6-b）需让它能读 `run.log.gz` |
| 模式对比 | `scripts/compare_modes.py` | B2/B3 沿用；11 月已修过"凭证检查放过 off 臂导致伪造 PASS"的缺陷 |
| **数据集语料** | `Evaluation_Data/ours-evaluate/<客户端>/<漏洞>/result.json`（84 份）；`vesta-evaluate`、`mimicry-evaluate` 为 **`<漏洞>/<客户端>/`反向布局**（各 84 份，三方交集 = 84） | B1 的输入。**布局方向相反 + 客户端路径可多级**，必须按各自方向归一化 |
| 漏洞元数据 | `Magneto/groundtruth/<vuln>/metainfo.json`（32 个，全部可解析）：`groupId`/`artifactId`（21 个 GA）、`complete_version`、`testcases[]`（`vulMethodSignature`、`exceptedThrowable` 13 种、`needValidateReturnValue`） | B1 schema 字段来源。**无 `vulType` 字段**（11 月计划的 schema 写错了） |
| 客户端源码 | `Evaluation_Data/client-apps/`（49 个工程，45 个 pom） | B1 构建验证对象；12/7 探针 `adyen-api` exit=0、24 链、静态 285 s |
| 预计算调用链 | `Evaluation_Data/groundtruth/<client>/{public,private}-call-chains.json`（32 个客户端有） | B1 链签名的可选第三方参照 |
| **11 月旧产物** | `runs/v3-{validator,idworker,qlexpress}/`（2.2 GB） | ⚠️ **产出于 `5c2c92ac` 修复前 19—36 分钟**（三批分别 36/28/19 min，按 `exit-status` mtime 实测），其 `projection-steps.jsonl` 仅含最后一条链；再分析必须以 `run.log` 为权威源。B0-b 须落警示文件 |

---

## 3. 总体设计

### 3.1 数据集 V1 schema 与链签名

**`dataset/dataset_v1.csv`（19 列，84 行）**

```
pair_id            = <client_module>__<vuln_id>
client_repo        路径首段（如 CarStoreApi）
client_module      完整相对路径（如 CarStoreApi/account/account-web）
vuln_id            ours-evaluate 路径末段
upstream_ga        metainfo.json 的 groupId:artifactId
affected_versions  metainfo.json 的 complete_version
vul_method_signature / testcase_class / testcase_method
expected_throwable       13 种；17 个 testcase 为 None（此时靠返回值校验）
validate_return_value    needValidateReturnValue
ours_result / vesta_result / mimicry_result    三方 result.json 相对路径（注意布局方向相反）
client_source_path / groundtruth_path
build_status       ∈ {ok, failed, oom, timeout, skipped}   ← B1 回填
chain_stability    ∈ {stable, unstable}                    ← B1 回填
notes
```

**链签名（chain signature）**：一条链的**方法签名序列的哈希**。

- 不用链的**条数**：条数相同不代表是同一条链；
- 不用 **`chain_index`**：`validator` 有 6 条 puring 链但只 fuzz 2 条，索引相同的两臂未必对应同一条链；
- 判据：同一 (客户端, 漏洞) 的 3 次 `--skip-fuzz` 运行，**链签名集合相等 → `stable`**，否则 `unstable`；
- 动机：QLExpress 的 puring 链数曾在 74/165/613/687 间波动，导致 11 月两臂实际跑的是不同的链、LLM 请求数"反而更高"的假象。

原始 3 次签名落盘到 `dataset/chain_signatures.json`，使判定可审计。

### 3.2 反馈闭环数据模型（新增 `com.magneto.feedback` 包）

```java
enum FailureCategory {
    COMPILE_ERROR,          // 生成的种子编译不过
    RUNTIME_EXCEPTION,      // 执行抛异常
    TARGET_UNREACHED,       // 未到达目标函数 Fᵢ₋₁
    REACHED_NOT_TRIGGERED,  // 到达但未触发漏洞条件
    TIMEOUT                 // 预算耗尽
}

class FailureDiagnosis {
    FailureCategory category;
    double score;               // [0,1]，越高表示越接近成功
    String errorMessage;
    String uncoveredPathHint;   // 未覆盖的代码路径摘要
}

class FailureDiagnoser {
    FailureDiagnosis diagnose(Seed seed, InvokeMethodResult result, List<String> constraints);
}

class ConstraintRefiner {
    // 只增不剪（约束净化顺延 1 月）；单次输出 ≤5 条，防膨胀
    List<String> refine(List<String> oldConstraints, FailureDiagnosis d, String execTrace);
}

class ExperienceRecord {        // Experience Store 的一行 JSONL
    String caseId; int step; FailureCategory category; double score;
    List<String> constraints; String outcome;
}

class ExperienceStore {
    void record(ExperienceRecord r);
    List<ExperienceRecord> retrieveTopK(FailureCategory c, double scoreBand, int k);  // k 默认 3；空库返回空列表不抛异常
}
```

**设计红线（继承阶段 A）**：重试路径**必须复用 `validateInvokeResult`（L815）这一共享校验谓词**。
闭环只改变"是否再试一次"，绝不改变"什么算成功"。

### 3.3 集成方式（`StepFuzzRunner.fuzzCallChain` 断点步骤内）

```
断点步骤 i（现有完整流程 L197—216）:
    result = fuzzing(..., constraints, budget)          // 原逻辑不动
    if (result == null && feedbackMaxRetries > 0):       // 默认 0 → 整段短路
        for (r = 1; r <= feedbackMaxRetries && result == null; r++):
            d = FailureDiagnoser.diagnose(seed, lastResult, constraints)
            feedbackTriggerCount++                       // ← 必须埋，见 3.5
            hints = ExperienceStore.retrieveTopK(d.category, band(d.score), k)
            constraints = ConstraintRefiner.refine(constraints, d, trace)   // ≤5 条增量
            PromptGenerator 注入 constraints + hints
            result = fuzzing(..., constraints, budget)
            ExperienceStore.record(caseId, i, d.category, d.score, constraints, outcome(result))
    // 无论是否重试，成功判据始终是 validateInvokeResult
```

**为什么必须埋 `feedbackTriggerCount`**：阶段 A 的 `REACHABILITY OBLIGATION` 提示因被聚合字段 `kind`
掩盖，**在真实运行中一次都没输出过**，而当时那次注入消融就此测了一个残缺的 prompt。
没有触发计数，"闭环无效果"与"闭环根本没跑起来"在数据上完全无法区分。

### 3.4 配置开关（`ConfigProperty` 新增）

| 配置项 | 取值 | 语义 |
|---|---|---|
| `config.feedback-max-retries` | int，默认 **0** | 断点步骤完整 fuzz 失败后的「诊断→精炼→重试」上限。**0 = 完全关闭**，此时代码路径与 `f18be25f` 逐字节等价（B4 以 `full` 臂 prompt 集 diff 为空验收） |
| `config.feedback-experience-k` | int，默认 3 | Experience Store 的 Top-k 检索条数 |
| `config.feedback-store-path` | 路径 | Experience Store 的 JSONL 位置；默认落在 `OUTPUT_DIR` 下 |
| `config.feedback-constraints-max` | int，默认 5 | Constraint Refiner 单次输出的约束条数上限（防膨胀） |

**LLM 计数口径（铁律 6 的延伸）**：Diagnoser / Refiner 产生的请求写入**独立文件**
`output/feedback-llm-calls.txt`，**不得混入** `output/llm-calls.txt`。
否则 k=3 臂会带上 k=0 臂没有的请求，重现阶段 A bug #7（两臂口径不同 → 跨臂比较无意义）。
两臂比较 LLM 成本时须先剔除反馈调用。

### 3.5 埋点扩展

`StepRecord` 在阶段 A 的 12 个字段基础上新增：

```
feedback_triggered   boolean   该步骤是否进入过重试分支
feedback_retries     int       实际重试次数
feedback_category    string    末次诊断的失败类别（未触发则 null）
```

另新增两个计数文件（每 rep 一份）：

- `output/feedback-trigger-count.txt` —— 每次进入重试分支追加一行，供"是否生效"判定；
- `output/feedback-llm-calls.txt` —— 反馈相关的真实 API 请求数。

### 3.6 实验基建（B0 交付，B1—B4 共用）

| 机制 | 设计 | 防范的事故 |
|---|---|---|
| **jar 副本冻结** | 批次启动即把 jar 复制到 `<实验根>/frozen-<实验名>.jar`（**每实验一份**，不是每 `--out` 一份），以 `--jar` 指向副本；`MANIFEST` 记 sha256 + `git rev-parse HEAD` | Maven **原地覆盖** `target/magneto-engine-1.0.jar`；B4 开发期重建会让跨夜批次静默换 jar（阶段 A 曾因此杀掉整批重跑） |
| **续跑校验** | `batch_runner.sh` 重启时比对当前 `target/*.jar` 与 `MANIFEST`，不一致**直接 abort** | 断点续跑绕过冻结 |
| **跑后即删 + gzip** | `clean_run_dir.sh`：删 `.dummy`（其中 `rt.jar` 占 61 MB/轮）、gzip `run.log`（19 MB → ~1.8 MB） | ~700 轮 × 82 MB = **58 GB > 15 GB 可用** |
| **gzip 前置条件** | **先**让 `aggregate_projection_results.py` 支持 `run.log.gz`，**再**压缩 | 否则 `run_log.exists()` 为假 → 静默走 jsonl 回退 → `summary.json` 的 `log_gpt_answers` 消失、对旧产物直接丢记录 |
| **回退硬失败** | jsonl 回退需显式 `--allow-jsonl-fallback` | 同上；把静默降级变成响亮失败 |
| **硬 timeout** | 每 rep 默认 45 min，超时标 `timeout` 而非挂死 | `maxFuzzTime` 是逐步预算，一个病态对可吃掉 3 夜 |
| **烧钱闸门** | 每 25 轮写 `experiments/cost-ledger.csv`；余额 <¥3.5 自动暂停 | LLM 余额仅 ¥9.45 |
| **批跑/开发窗口互斥** | 批次期禁全量 `mvn test`、禁抬 JVM 堆（上限 1500 m） | 2 核 / 3 GB（仅 ~1 GB 可用）下互相拖慢或 OOM，击穿"成功 rep ≥N"指标 |

---

## 4. 阶段划分与验收标准（阶段门禁）

> **门禁规则（沿用阶段 A）**：每阶段完成后产出**验收证据**（产物 + 勾选清单），由朱一丁确认通过后
> 才能开始下一阶段。任何阶段验收失败，修复后重新验收，**不得带病推进**。
>
> **阶段 B 的额外门禁**：B3 的判定规则必须在跑批前预注册并 commit（见 §5），
> 且 commit 时间须早于首个 rep——否则该阶段验收无效。
>
> **窗口互斥**（§3.6）：B1—B3 含长批次，批次运行期间只做写作与轻量分析；
> B4 的编码与全量测试排在 12/17—12/21 的净窗口。

### B0 治理与埋点硬化（12/7—12/8，~1.5 天）｜对应计划 D0 + D6

**任务：**
1. 【已完成 12/7】核实埋点完整性：确认 `projection-steps.jsonl` 丢记录是 `5c2c92ac` **修复前**旧产物的属性，当前代码无此缺陷（插桩运行 + `ProjectionStepLogTest` 5/5 绿）；
2. `aggregate_projection_results.py` 的 jsonl 回退改为默认硬失败，需显式 `--allow-jsonl-fallback`；对 `runs/v3-*` 追加"早于 `5c2c92ac`、jsonl 有损"警示；
3. `aggregate_projection_results.py` 支持 `run.log.gz`（**必须先于任何压缩**）；
4. `clean_run_dir.sh`（删 `.dummy` + gzip `run.log`）、`batch_runner.sh`（队列、断点续跑、硬 timeout、`--xmx`、烧钱闸门）、jar 副本冻结与 sha256 校验；
5. `runs/README.md` 记录 11 月旧产物有损及 12/7 核实结论；
6. `scripts/validate-katex.js` + `scripts/package.json` 入库（脱离 `/tmp`）。

**验收标准：**
- [x] 删掉某 rep 的 `run.log` 后聚合**非零退出**并打印"权威源缺失"；加 `--allow-jsonl-fallback` 后正常产出且打印原有 NOTE；对 `runs/v3-*` 执行时额外打出有损警示；*fixture（T2-a/b/c）+ 真实数据双重复验：删 `v3-validator/full/rep1` 的 run.log 后 rc=1 并打印「权威源缺失」；加开关后 NOTE + WARNING，判据为"jsonl 只覆盖 1 条链，而 report.json 记录了 2 条"*
- [x] 压缩 `run.log` 后重跑聚合，`steps.csv` / `chains.csv` / `summary.json` 三者 **sha256 与压缩前逐一相同**；*fixture 与真实 `v3-validator/full` 全部 5 个 rep 双重复验通过*
- [x] `clean_run_dir.sh` 使单 rep 从 82 MB → **≤20 MB**；gzip 后 ≤2 MB **或**压缩比 **≥10×**；*真实 `v3-validator/full/rep1`：81M → 1.9M，`run.log` 18M → `run.log.gz` 1.6M（≤2MB 达标，压缩比约 11×，刚过 10× 线——两个判据并存是必要的）*
- [x] jar 冻结三重验证：①篡改某 rep 的 `jar-sha256.txt` → 聚合非零退出并打印冲突 rep 名；②**批跑进行中 `mvn package` 覆盖 `target/*.jar`，后续 rep 的 sha256 仍与首个相同**；③**`kill` 后续跑，若 `target/*.jar` 已被重建则 abort**；*①T4b-2（点名 rep2、不产出半成品 CSV）+ T4c-18（批级：同一 workdir 出现两种 sha 即 rc=1）②T4c-6 —— 第 1 轮命令自己覆盖源 jar，第 2 轮仍见冻结 sha 与 `frozen.jar` 路径（旧版是队列跑完之后才改写、属恒真断言，评审指出后已改）③T4c-7 + T4c-17（传与不传 `--jar` 两种续跑都 abort）*
- [x] 断点续跑：6 轮队列在第 3 轮后 `kill`，重启只跑剩余 3 轮、`summary.json` 的 n=6、不产生重复 rep 目录；*T4c-2 用真实 `kill -TERM` 验证：kill 时已完成 3 轮，续跑后 status.tsv 共 6 行、6 个 rep 目录、rep_id 去重后仍为 6*
- [x] 硬 timeout：人为设 1 s timeout，该 rep 标记为 `timeout` 而非挂死；*T4c-3：`sleep 60` + `--timeout 1` → status=timeout，整体耗时 1 s，未挂死*
- [x] `--xmx 64m` 触发 OOM 时 `exit-status` 非 0 且队列标记 `oom`，**不静默跳过**；`--xmx` 上限 1500 m；*真实 JVM 实测：`MAGNETO_XMX=16m` 跑 test-tool-demo，`run.log` 首行可见 `-Xmx16m`、日志含 `OutOfMemoryError: GC overhead limit exceeded`、`exit-status=1`；标记逻辑 T4c-5（外层日志）**+ T4c-13/14（生产接线：递归查内层 `exit-status` 与内层 `run.log`）**；上限拒绝 T4c-12（`2g`/`2048m`/`abc` 均 rc≠0 且不执行任何 rep，`1500m` 接受）*
- [x] 烧钱闸门：把阈值人为调到 ¥99，批跑确实暂停并打印提示；*T4c-8：`--balance-cmd 'echo 1.23' --cost-gate 3.5` → rc≠0、提示含实际余额数字、0/3 轮执行、写出 `cost-ledger.csv`；T4c-9 余额 9.00 时正常跑完 3 轮*
- [x] `cd scripts && npm i && node validate-katex.js ../../docs/论文章节草稿-约束投影.md` 输出 **0 失败**、退出码 0，**不依赖 `/tmp`**；*T6-4 用验收标准原文命令跑真实草稿 → 0 失败、rc=0；脚本内 `grep /tmp` 无命中；katex 0.16.47 装于 `scripts/node_modules`（已 gitignore），依赖声明在 `scripts/package.json`；`\textsc` 反例 fixture 能被点名报出*
- [x] `runs/README.md` 落盘；仓库 `git status` 干净、jar 与源码一致；*README 已落盘，并把 `.gitignore` 的 `runs/` 改为 `runs/*` + `!runs/README.md`（原规则下 README 根本无法入库）；jar 与源码一致——`docs/baseline-snapshot/compare.py` 判定 **IDENTICAL TO BASELINE**（4 项全 PASS）。**`git status` 已干净**：B0（含收尾评审的修复）提交为 `47365383`，B1 工具链提交为 `d2da05f7`*

**B0 实测补充（超出清单的连带产出）：**

- 测试骨架 `scripts/tests/`（6 个文件 + `run_all.sh` + 3 个 fixture），**168 项断言全绿**（评审修复前为 116）；每个测试都先看它失败再实现（RED→GREEN），其中 T4c-10 首轮失败暴露的是测试自身的引号转义错误、已修，并补了反向验证（不传 `--xmx` 时该断言命中数为 0）证明非空过。
- Java 侧回归：`mvn -pl magneto-engine test` → **tests=161, failures=0, errors=0, skipped=0**（按 surefire-reports 的 XML 汇总；此前记的 158 是读漏了模块汇总行），BUILD SUCCESS。B0 未改 Java 代码，此项确认无连带影响。
- `.gitignore` 的 IntelliJ 段有一条 `*.js`，会把 `scripts/validate-katex.js` 静默排除（阶段 A 曾因同段的 `*.svg` 踩过同类坑）。已加 `!scripts/*.js` 负向规则，并确认 `node_modules/` 仍被排除、`git add --dry-run scripts/` 不含任何 node_modules 文件。
- `docs/s5-evidence/RESULTS.md` §6.5 追加补记：说明磁盘上 `runs/v3-*` 仍是修复前产物、再分析的四条规则、以及聚合脚本收紧后的新行为。
- `docs/baseline-snapshot/README.md` 追加说明：用脚本跑 `off` 臂做基线比对时，`key log` 会**恒定**报 1 处 `input args` 差异（脚本多传 `-vul`），这是复现命令与脚本的入参差异而非行为回归——已用 HEAD 版本脚本重跑得到逐字相同的差异证实。B1—B3 会反复用到基线比对，不写清楚会被误判成回归。

**B0 收尾评审的修复（12/8，独立上下文对抗式评审 → 3 Critical + 4 Important + 提级 4 Minor）：**

评审的严重项全部指向同一类失效——**守卫在 fixture 上有效、在生产接线上不可达**。修完后 168 项断言全绿，5 项修复各配一次变异验证（改坏一处即有测试转红）证明非空过。

| 项 | 缺陷 | 修复 |
|---|---|---|
| C1 | `status.tsv` 在生产接线下**永远报 ok**：`run_projection_experiment.sh` 把 JVM 退出码写进 `exit-status` 后自己 exit 0，而 `batch_runner.sh` 只看外层 rc、只 grep **外层** `run.log`（JVM 输出在内层）。`oom`/`failed` 两个分支对生产命令不可达，B2/B3「`exit-status=0` 的 rep ≥N」失去信号来源 | 两端都修：脚本在聚合之后按失败 rep 数非零退出；`batch_runner.sh` 递归查内层 `exit-status` 与内层 `run.log(.gz)`。T4c-13/14 + T4d-7 |
| C2 | `kill -TERM` 最长要等满 `--timeout`（生产 2700 s）才生效——bash 在前台命令期间推迟 trap；且 trap 抢在写 `status.tsv` 之前触发 | 改为后台 + `wait`（`wait` 收到被 trap 的信号立即返回），`exec timeout` 让 `$CHILD` 就是 timeout 的 pid、信号可转发；被中断的那轮**不写** `status.tsv`（写了会被 `is_done` 跳过、白丢一轮机时）。T4c-15 |
| C3 | 续跑不传 `--jar` 完全绕过冻结与 abort，静默回落到 `mvn package` 刚覆盖的新 jar | MANIFEST 读取移出 `[ -n "$JAR" ]`；不传 `--jar` 时自动沿用 `frozen.jar`，并用 MANIFEST 记下的源路径做重建校验。T4c-16/17 |
| I1 | 聚合器的 jar 一致性校验结构上不可达：`batch_runner` 从不调它，而脚本以 `--reps 1` 调（自己跟自己比），off 与 full 跨臂永不比较 | `batch_runner.sh` 收尾在整个 workdir 上递归校验所有 `jar-sha256.txt`，不一致即 rc=1。T4c-18 |
| I2 | 烧钱闸门三条 fail-open 路径：余额命令无输出→放行；输出非数字（`余额: 1.23 元`）→awk 退化成字符串比较、闸门永不触发；余额命令挂死→拖住整批 | 一律 **fail-closed**：只接受 `^[0-9]+(\.[0-9]+)?$`，取不到确定数字就暂停；余额命令加 `timeout`；`--cost-gate` 无 `--balance-cmd` 在解析期就拒绝。T4c-19/20/21 |
| I3 | `clean_run_dir.sh` 会不可逆毁掉在跑的 rep（gzip 截断正在写的日志：400 行只剩 42 行；删 `.dummy/rt.jar` 打断活 JVM），而 §6 R5 恰恰要求在批次进行中执行它 | 无 `exit-status` 的 rep 一律跳过并点名，`--force` 才强制。T4a-7/8 |
| I4 | 硬失败的诊断在一条真实分支上说谎（日志存在但无埋点行 → 报「都不存在」）；损坏 `.gz` 吐 traceback；缺 rep 时 rc=0 | 报错按实际情况分「权威源缺失」/「权威源无埋点」；捕获 `OSError/EOFError/zlib.error` 给出可照做的处置；新增 `--allow-partial-reps`，缺 rep 默认非零退出。T2-g/h/i |
| 提级 | 聚合器为治句柄泄漏改成 `list(reader)` 全量进内存：真实 18.4 MB 日志峰值 RSS **63 MB**，而 D4 的 600 s 日志更大、本机仅约 1 GB 可用 | 改回单遍流式扫描（埋点提取与 `log_gpt_answers` 计数共用一遍），同一真实日志峰值 RSS **17.2 MB**；口径不变由 T2-j + 真实 5 rep 的 sha256 逐一相同守住 |
| 提级 | `--timeout abc` 不在解析期拦下，700 轮会在一两秒内全被标 `failed` 而无提示；`--xmx 0001500m` 走 bash 八进制当 832 MB | 数值参数一律解析期校验 + `10#` 强制十进制。T4c-22 |
| 提级 | `rep_id` 无路径约束，`../evil` 会在 workdir 外建目录。**B1/B2 的队列正由多级客户端路径生成**（`ninja/ninja-core`），不是理论风险 | 拒绝空、以 `-` 开头、含 `/` 或含 `..` 的 `rep_id`；并在脚本头部写明命令字段不转义、生成方须自行校验路径字符集。T4c-23 |
| 提级 | 文档数字不实：`runs/README.md` 与 RESULTS §6.5 称三批「产出于 04:00—04:05、早约 48 分钟」，实测为 03:54—04:30、分别早 36/28/19 分钟 | 改为逐批实测区间并加表；结论（三批全部早于修复）不变，但不依赖余量大小——commit 时间就是代码生效时间 |

延后的 Minor（不影响 B1—B5 的正确性）：`validate-katex.js` 的死分支与 `lineOf` 的 O(n)；`clean_run_dir.sh` 的 `-print0` 无变异覆盖（真实行为已验证正确）；外层 `run.log` 重跑被覆盖；`cost-ledger.csv` 的 `reps_done` 续跑后从 0 重计。

### B1 数据集 V1（12/9—12/11，~3 天，含 20 h 批次）｜对应计划 D1

**任务：**
1. `scripts/build_dataset_v1.py`：递归 glob 三方 `result.json` → **按各自布局方向归一化** → 求交集（须 = 84，脚本打印自证）→ 从 `metainfo.json` 补字段 → 落 19 列 CSV；
2. `scripts/chain_signature.py`：从 `puring-method-call-chain.json` 提取每条链的方法签名序列并哈希；
3. 合并批跑：84 对 × 3 次 `--skip-fuzz`（**一批数据同时喂 `build_status` 与 `chain_stability`**，分开跑要多耗 6.7 h）；
4. `scripts/validate_dataset.py` + `dataset/README.md`（含三方口径披露表原文）。

**验收标准：**
- [x] `dataset_v1.csv` = 表头 + **84 行 × 19 列**；`client_repo`/`client_module`/`vuln_id`/`upstream_ga`/`ours_result`/`vesta_result`/`mimicry_result` 七列**零空值**；`validate_dataset.py` 退出码 0；*12 条判据全 PASS、rc=0；测试 T-BD-6（真实数据 84×19、七列零空值、pair_id 唯一且已排序且不含 `/`）+ `test_validate_dataset.sh` 23/23*
- [x] 构建脚本打印的三方交集 = **84**；*实测输出 `三方 result.json 计数: ours=84 vesta=84 mimicry=84` / `三方交集 = 84（客户端 49 个 × 漏洞 32 个）`。归一化按「首段是否为漏洞」切分而非固定深度（客户端路径最深 4 级）；方向写反在真实数据上也会得到 84，故 fixture 里专门放了一个「只在 ours 出现」的对来证明交集真的是交集（T-BD-1）*
- [x] `build_status` 84 行全部 ∈ {`ok`,`failed`,`oom`,`timeout`,`skipped`}；**`ok` ≥ 42**（不足触发 §6 R1）；每个非 `ok` 附一行失败原因；*实测 **ok=70 / failed=12 / oom=2**，`ok ≥ 42` 宽裕达标，**§6 R1 未触发**，广度筛与深度消融都不需降级。失败原因按 `Caused by:` > `Exception in thread`/OOM > `ERROR` 的优先级从**内层**日志取：8 对 `client project package fail`、4 对 `dependency tree file is not exist`、2 对 `OutOfMemoryError: GC overhead limit exceeded`。2 个 oom 未按 R2 抬堆重试（默认堆已约 875 MB，抬到 1500 m 会把宿主机推进 swap，且 ok=70 不缺这 2 对）*
- [x] `chain_stability` 全部 ∈ {`stable`,`unstable`}，判据为**链签名集合相等**；`dataset/chain_signatures.json` 落盘原始 3 次签名；*实测 **stable=62 / unstable=22**，**`ok ∩ stable = 62`** 即 B2 候选池（只需 18 对）。22 个 unstable = 14 个构建就没过的 + 8 个能跑但链集合跨轮不等的；**`QLExpress__CVE-2019-10086` 三轮链数 342/126/237，正是 11 月「full 臂 LLM 请求数反而更高」假象的元凶，这次被自己的判据抓了出来**。有效签名不足 3 份一律判 unstable（保守侧）。候选池多样性已预检 B2 四项配额：vuln_id 30 / upstream_ga 20 / client_repo 36 / expected_throwable 13（含 None 20 对），全部宽裕达标*
- [x] `chain_signature.py` 有效性验证：同一 rep 两次运行输出**相同**签名；对 `runs/v3-qlexpress` 的 3 个 rep 输出**不同**签名（该工程已知不稳定，正好当反例）；*T-CS-9（真实 `v3-validator/full/rep1` 两次运行签名相同、链数 6）+ T-CS-10（`v3-qlexpress` 三个 rep 集合签名去重后仍为 3，链数 583/35/404）。集合签名取「各链签名排序后再哈希」，变异验证：去掉 `sorted()` 则 T-CS-2 转红*
- [x] 从空目录重跑 `build_dataset_v1.py`，产出与已提交版本 **`diff` 为空**；*T-BD-4（fixture）+ T-BD-7（真实数据）双重复验 diff 为空。9 个漏洞有多 testcase，取值规则定为按 `(className, methodName)` 排序取第一个——**与 `metainfo.json` 的书写顺序无关**，否则上游重排一次字段就会让这条验收失效*
- [x] `dataset/README.md` 含三方口径表：本系统/Magneto = 本文实测；Mimicry、Vesta = **仓库录制结果，本文未独立复现**；*已落盘，并由 `validate_dataset.py` 机械校验这三个措辞是否在场（T-VD-10：删掉披露则 rc=1）*
- [x] 合并批跑在 **≤24 h** 内完成；*252 轮总机时 **5.3 h**（均值 75 s／轮，中位 51 s，最长 545 s），磁盘峰值 **385 MB**（边跑边清生效；不清则 252 × 82 MB ≈ 20 GB > 15 GB 可用），LLM 花费 **¥0**。拆成 r1（84 轮）先量通过率、再补 r2/r3（168 轮）——`--first-rep` 就是为这个拆法加的*

**B1 实测补充：**

- **试点批跑抓到一个会废掉整批 20 h 的真 bug**：`--groundtruth` 传的是漏洞子目录而非根目录，`TestCaseService.getAllDataDir()` 列的是根目录的直接子目录，于是它去 `<vuln>/src` 找 `metainfo.json` 并抛 `Metainfo file is not exist`。已修 + 回归测试 T-MQ-9。
- **回填的 `fail_reason` 一度全是废话**：外层 `run.log` 里只有 `run_projection_experiment.sh` 自己那句 `ERROR: 1/1 个 rep 的 JVM 非零退出`，而它排序在内层日志之前，逐文件比优先级就永远只拿到它（等于把 `build_status` 重说一遍）。改为**跨日志取最高优先级**后，14 个非 ok 对全部拿到真实根因。变异验证能精确复现原症状（T-BF-14）。
- **失败完全确定，无一偶发**：同样 14 对三轮全败、70 对三轮全过。`build_status` 取"三轮里最严重"与取"任一轮成功"在本数据集上结论一致，但保守规则仍保留。
- **失败高度集中在多级客户端（Maven 子模块）**：8 个 `client project package fail` 全是多级路径；多级通过率 69%（22/32）vs 单级 92%（48/52）。这会让数据集系统性偏向单模块工程，须与 R10 的稳定性偏倚一起写进 B3 的选择偏倚段落。
- 事先担心的 Maven 3.8.1+ http 仓库封禁（49 个客户端里 27 个声明了 `http://`，涉及 47 对）被数据推翻：真正卡住的只有 4 对。**声明 ≠ 失败**，只在实际要从该仓库取件时才炸——这也是"先跑 r1 量通过率再决定 r2/r3"这个拆法的价值：否则我会带着"通过率可能只有 37/84"的错误预期去设计降级方案。
- 脚本测试累计 **11 个文件 299 项断言全绿**（B1 新增 5 个文件 131 项）；`chain_signature.py`、`build_dataset_v1.py`、`make_skipfuzz_queue.py`、`backfill_dataset.py` 各自都做了变异验证（改坏一处即有指定测试转红），共 12 项变异全部被捕获。

### B2 广度筛实验（12/12—12/13，108 轮 @60 s，~13 h 批次）｜对应计划 D2

**任务：**
1. `dataset/screen18.txt`：从 `ok` ∩ `stable` 中选 18 对，满足多样性配额；
2. `experiments/dec-screen.json`：108 个 rep 的完整参数矩阵，**`fuzz_time` 字段显式为 `60000`**；
3. 批跑 off / full 两臂 × 3 轮；
4. 聚合 + 三判据筛选 → `dataset/deep5.txt` + `dataset/excluded.md`。

**验收标准：**
- [x] `screen18.txt` 18 行全部 `build_status=ok` 且 `chain_stability=stable`；覆盖 **≥8 个不同 `vuln_id`**、**≥3 个不同 `upstream_ga`**、**≥3 种不同 `expected_throwable`**（含 ≥1 个 `None`）、**≥12 个不同 `client_repo`**；*从 62 对候选池贪心最大覆盖选出，实测覆盖 **18 / 17 / 13（含 `None` 1 对）/ 17**，四项配额全部大幅超出。选样**不读任何 fuzz 结果、也不读三方录制结果**（T-SS-8 机械禁止），否则广度筛成了自我实现的预言。选样过程与 44 对未入选清单见 `dataset/screen18-report.md`*
- [x] 矩阵中 108 个 rep 的 `fuzz_time` 全部为 `60000`，**无一继承脚本默认 20000**；*`experiments/dec-screen.json` 的 108 个条目逐一为 60000。更强的保证是 `make_screen_queue.py` 对 `--fuzz-time < 60000` **拒绝生成**（变异验证：去掉该拒绝则 T-SQ-3 转红），于是"无一继承默认值"不是靠人核对，而是结构上不可能违反*
- [ ] **`exit-status=0` 的 rep ≥103**（失败/缺失 ≤5；>5 触发 §6 R2）；每个成功 rep 有 `output/report.json` 与 `output/llm-calls.txt` —— **未达标：实得 102/108，6 个失败轮全部是同一对**；*`UltraPlaytime__CVE-2023-34453` 两臂 × 3 轮全部确定性失败于上游 `FuzzContext.getContext(FuzzContext.java:78)` 的 `assertNotNull`：testcase 执行后的 `runStateTable` 里没有该链漏洞方法 `<org.xerial.snappy.BitShuffle: byte[] shuffle(int[])>` 第 0 个参数的状态项，于是在进入任何 fuzz 步骤之前就抛 `AssertionError`。6/6 轮同一栈、两臂完全一致、非资源问题（无 OOM，80—106 s 即退出）、发生在阶段 A/B 均未改动的代码里。**R2 的处置（`--xmx 1500m` 重试）针对 OOM，此处不适用；重跑亦无意义（确定性）**。经朱一丁 12/9 确认按"接受并披露"处置：该对以 `screen_b2.py --exclude-pair '<pair>=<理由>'` **显式移出 cohort**（而非把 `--max-bad-reps` 从 5 抬到 6 让数字过关），cohort 记为 **17 对 / 102 rep，全部 ok**；排除理由同时留在命令行、`dataset/excluded.md` 与本条。该对 `off_success=0/3`，即使留在 cohort 也过不了判据①，故**排除不改变 `deep5.txt` 的组成**。其余部分达标：102 个成功 rep 的 `report.json` 与 `llm-calls.txt` 齐全（`screen_b2.py` 逐个校验）。此条须进论文效度威胁*
- [x] 全批 `run.log` 中 `WARNING: --fuzz-time` 出现次数 = **0**；*`screen_b2.py` 扫全批 `run.log` 与 `run.log.gz`（含 batch_runner 的外层日志）实测 0 处；出现即非零退出并点名是哪一轮（T-SC-9）*
- [x] 全批 jar sha256 一致（B0 校验通过）；*`a984d49fc6931876…`，与 B1 同一份冻结 jar（Java 代码自 `f18be25f` 起未改），故 B1 的 `chain_stability` 结论对本批直接有效。batch_runner 收尾的批级递归校验 + `screen_b2.py` 的跨 rep 校验双重通过*
- [x] 筛出 `deep5.txt` **恰 5 对**，三判据同时满足：①`off` 臂 3 轮中 ≥2 轮 `totalSuccessStep>0` ②断点率 <90% ③**两臂链签名集合相同**；*17 对里 **9 对通过全部三判据**，按与 screen18 相同的最大覆盖口径选出 5 对（`OmegaTester__CVE-2020-13973`、`RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408`、`base-starter__CVE-2022-45688`、`bean-query__CVE-2019-10086`、`elasticsearch-maven-plugin__CVE-2018-1002201`），**5 对在 4 个维度上取值两两不同**（含 1 个 `None`）。另 4 对通过判据但因名额落选（`idworker`、`jerry-core`、`pdf-converter`、`tcpser4j`），B3 需扩样本时可直接取用、无需重跑。判据③ **18 对全部通过***
- [x] `dataset/excluded.md` 列出被排除的对与**逐条排除理由**（供 B3 披露选择偏倚）；*157 行，18 对逐对给出三判据**实测值**（`off_success=n/3`、`breakpoint_rate=x%（steps/breakpoints）`、`chain_sig` 一致性）+ 通过但落选的对单独标注为"名额限制而非判据不过" + 「跑批后排除」独立段落*
- [x] `experiments/cost-ledger.csv` 有记录且未触发暂停；*12 条记录，余额 9.44 → **9.26 元**，全程高于 ¥3.5 闸门。实测全批 **176 次 LLM 调用**（102 rep，均值 1.7 次/rep）、花费 **¥0.18**，即约 ¥0.001/次——远低于按 11 月数据估的 ¥4*

**B2 实测补充：**

- **批次实测 3.9 h、108 轮、均值 130 s／轮**（03:40:41—07:35:10），比本 SPEC 估的 ~13 h 快三倍。原因是断点步骤一旦失败即 `break` 整条链（`StepFuzzRunner.java:258`）且 `--retry` 默认 1，实际到达的步骤数远小于链长上界；预估时按"每步都跑满 60 s × 前两条链全部步数"取的是最坏界（实测最坏对 `ninja+ninja-core` 为 16 步 = 16 min）。
- **磁盘 200 MB／批**，其中 64 MB 是 `frozen.jar`（每 workdir 一份），**单 rep 清理后仅 80 KB**（`clean_run_dir.sh` 删 `.dummy/rt.jar`、gzip `run.log`，`output/` 全留）。原先按 82 MB/轮 × 700 轮 = 58 GB 的估算是**未清理**的上界，§6 R5 全程无虞。
- **判据③ 是一条有效的预测因子，但只对到「候选池」为止（12/10 更正，原表述过头）**：B1 在 `--skip-fuzz` 下测得的 `chain_stability=stable`，在真 fuzz 下 18 对**全部**保持两臂 6 轮 puring 链签名集合相等；QLExpress 那类事故在候选池层面没有复现，且那不是运气，是被 B1 的判据挡在了 cohort 之外（`QLExpress__CVE-2019-10086` 本轮 `chain_stability=unstable`，链数 342/126/237）。**但判据③ 比的是 `puring-method-call-chain.json` 里全部 puring 链，而 `--chains 2` 只 fuzz 其中 2 条，候选池相同不蕴含两臂被比较的是同一批链**：B3 勘察实测 `RuoYi…__CVE-2020-5408`（22 条 puring 链、两臂 `set_sig` 均为 `c59a0de9a22bfe87`）的 `off` 臂 3 轮抽中 **3** 条不同链、`full` 臂只 2 条，`3b7d8556f154c2bf` 仅在 `off` 臂被 fuzz 过。17 对里仅此 1 对失守（puring=1 的 9 对天然确定；`OmegaTester`(7)/`bean-query`(8)/`jerry-core`(5)/`tcpser4j`(24) 三轮抽中的都是同 2 条且两臂交集完整）。故准确表述为：`chain_stability` 是**候选池**稳定性的有效预测因子，对**被 fuzz 子集**的稳定性只提供了较弱证据，QLExpress 事故的隐蔽版本复现了 1 次。B3 不改设计（按链签名分层能吸收：单臂独有的链成为薄层被剔除并告警），但吸收≠披露，`cmh_analysis.py` 输出 `chain_selection` 诊断逐案例报出；根治办法（`--chains` 覆盖全部 puring 链）实测需 43 h、RuoYi 一对独占 31.5 h，超窗未采纳。详见 `dataset/README.md`。
- **跑批前记录的判据②风险被证实（部分）**：`dataset/README.md` 在跑批前写下"18 对里 7 对静态总步数 ≤2，断点率只能取 0/50/100%，判据②在这些对上由量化决定"。实测断点率 = 100% 而不过判据②的正好也是 **7 对**，其中 5 对与预测重合；预测里的 `base-starter`、`pdf-converter` 实测为 **0.0%**（唯一那步不是断点），未预测到的 `Mixmicro…CVE-2021-35516`（9 步）与 `WxJava…CVE-2021-43859` 实测 100%。即：量化效应确实存在且是判据②的主要杀手，但"步数少 → 必然 100%"这个更强的推断不成立。
- **`--first-rep` 是本批能跑成的前提**：聚合器要求 `rep1..repN` 同级，而 batch_runner 每个 rep 一个独立目录。加了它才能"一次调用 = 一个 rep"，使 3.9 h 的批次可在 rep 粒度续跑；否则分轮调用会各自把 `rep1` 当成全部数据，`summary.json` 永远 n=1，而 B3 的 CMH 直接吃这个 n。变异验证：聚合仍按 `--reps "$REPS"` 时 T4d-11 的 `reps_requested`/`per_rep` 双双变成 1。
- **r2/r3 的接续是条件式自动的**：r1（36 轮）跑完后由等待器机械判三条——跑满 36 轮、非 ok ≤5（§6 R2 阈值）、0 处 `--fuzz-time` 告警——全过才 `exec` r2/r3。判据写在跑批**之前**（见 `.superpowers` 账本 12/9 条目）。本次 r1 非 ok = 2 ≤ 5，判据通过故自动接续；r2/r3 又添了同对的 4 个失败，合计 6 > 5，最终由 `screen_b2.py` 在筛选阶段拦下（默认阈值下 rc=1），即上面第 3 条验收项的未达标是被机器发现而不是被人看出来的。
- **脚本测试累计 16 个文件 507 项断言全绿**（实测逐文件求和；B2 新增 5 个文件 186 项：`test_select_screen18` 42、`test_make_screen_queue` 50、`test_screen_b2` 50、`test_collect_evidence` 23、`test_llm_balance` 21）。B2 新增/改动的 6 个脚本共做了 **11 项变异验证，全部被捕获**。其中 `collect_screen_evidence.py` 的第一个变异**首轮未被捕获**，暴露出一个真实测试弱点：断言"失败"时若不同时断言"失败的方式"，实现从"优雅拒绝"退化成"崩溃"是测不出来的（两者 rc 都是 1、报错都含 pair 名）。已补三条断言（不产出半成品输出目录 / 无 Python traceback / 报错含"拒绝归集"）修复后捕获。

### B3 深度消融 + 生产预算对照（12/14—12/16，300 + 12 轮，~41 h 批次）｜对应计划 D3 + D4

**任务：**
1. **先写并 commit `experiments/dec-deep/PREREG.md`**（§5 全文 + `fuzz_time=60000` 明示）；
2. 批跑 D3：5 对 × 3 臂（`off` / `full` / `full-noinject`）× 20 轮 @60 s；
3. 批跑 D4：3 对 × 2 臂 × 2 轮 @`--fuzz-time 600000`、`--chains 1`、硬 timeout 45 min；
4. `scripts/cmh_analysis.py`：按 (案例, 链签名) 分层做 Cochran–Mantel–Haenszel 检验 + 层加权风险差 RD + 95% CI；
5. 回填 `../docs/论文章节草稿-约束投影.md` §6，并新增选择偏倚段落。

**验收标准：**
- [ ] `PREREG.md` 已 commit，且 `git log -1 --format=%ct -- experiments/dec-deep/PREREG.md`（**必须带 `-- <文件>`**，否则取到 HEAD 时间、任何后续提交都会让校验空洞通过）早于首个 rep 内 `application.properties` 的 mtime（**不用 rep 目录 mtime**——脚本 `rm -rf` 后重建，不可靠） —— **按字面读法未达标，实质满足**；*PREREG 于 `6a42a140` 入库，时间戳 **1796834106**（12-10 00:35:06）；首个 rep 的 `tree/OmegaTester__CVE-2020-13973/off/rep1/application.properties` mtime **1796834698**（00:44:58）——**首次提交早 592 秒 ✅**（注意 properties 在 `tree/<pair>/<arm>/rep1/` 下，外层 rep 工作目录里没有该文件）。但 `git log -1` 取的是**最后一次**改该文件的提交：A2（`4b9de77b`）把它推到 1796841256（12-10 02:34:16，晚 6558 秒），A3（`5ab6a9ad`）又推到 **1797012413**（12-12 02:06:53，晚 **177715 秒 ≈ 49.4 h**），故字面检查不通过。实质门禁满足——判定规则主体（PREREG §1—§10：二值化定义、分层变量、四类标签、裁定 1—5）在任何数据之前就冻结；A1/A2 分别在批次 **46/300**（`full-noinject` 完成 7 轮）与 **47/300**（8 轮）时提出，这 7—8 轮的**结果数据一条未读**（唯一读取是 prompt 里的注入标记计数，验开关生效；另一次主对比管路试跑因层不足硬失败、未输出数值），且两条修正**只朝不利方向收紧**（A1 的次要终点明确不参与判定；A2 只可能把达标的第三类降为未达标的第四类）。**A3 的情形不同、须单独说明**：它在 **D4 批次 8/12** 时提出，且提出前确实看过部分 D4 数据（`status.tsv` 8 轮墙钟 + 一份 `report.json` 全键值，为确认 `totalTime` 字段名），逐条清单见 PREREG **§A3.4**；它约束的是 D4 的**描述性估计量**，而 D4 按 §1.2 本就不得做显著性声称、不参与达标判定；A3 commit 早于批次结束 **1666 秒**，届时 12 轮里还有 3 轮根本没跑。**本可规避**：把 A1/A2/A3 写进单独的 `AMENDMENTS.md` 即可让字面检查通过，但那样会让只读 PREREG.md 的人套用未修正的规则，比字面检查失败更危险，故选择让检查失败并在 `experiments/dec-deep/RESULTS.md` §5.1 完整说明*
- [x] `PREREG.md` 含 §5 全部要素：观测单元、分层变量、主要分析、效应量、案例级一致性的**描述性**定位、四类判定标签与达标定义；*六项齐备（§2 观测单元与分层、§3 主要分析与效应量的完整公式、§4 案例级仅描述性并给出 n=5 时置换检验最小 p=0.0625 的论证、§5 四类标签照抄不改字、`fuzz_time=60000` 在 §1.1 与 §2 表格中明示）。另有 **5 条裁定**（§5.2 覆盖缺口归入「证据不足」、案例方向一致取不反号口径、**主对比定为 `full`−`full-noinject`** 而 `full`−`off` 降为次要、单臂 n<2 的薄层同时退出点估计与方差、§5.3 照原文）、**3 条效度威胁**（候选池稳定≠被 fuzz 子集稳定、天花板/地板效应、groundtruth pom 改写）、§8 跑批前已见数据披露、§9 七条明令禁止、§10 固定分析命令，以及**两条带时间戳的修正案 A1/A2**（见下条与上一条）*
- [x] D3：**`exit-status=0` 的 rep ≥290/300**；每臂每对 **n ≥ 18**；缺轮处置按 §5.3 执行（某臂某对 n<18 则整体剔除，**不得用不等样本量硬凑**）；***300/300 全部 `exit-status=0`**（无 failed / timeout / oom），11.4 h（12-10 00:44:57—12:10），均值 137 s/轮，LLM 花费 **¥0.77**（746 次真实 API 请求）。5 案例 × 3 臂 = **15 格全部 n=20**（阈值 18），§5.3 **无需剔除任何格**。三臂配置差异经实测确认只有 `projection-mode` 与 `projection-inject-constraints` 两项，`projection-grade-fuzz-budget` 三臂均取默认 `false` 故**无预算混杂*
- [x] D3：全批 `WARNING: --fuzz-time` = 0；jar sha256 一致；磁盘峰值 <9 GB；*告警 **0** 处（矩阵与队列两层校验）；jar sha256 全批唯一 `a984d49fc693187664a136fc068494d62dc9732f4c75a0ed729c5c6bfd16a08b`，与 **B2 同一份冻结副本**故两阶段数字可并列；磁盘峰值 **674 MB**（含 64 MB `frozen.jar`，单 rep 清理后约 80 KB）。跑批改写了 4 个 `Magneto/groundtruth/*/pom.xml`（CVE-2018-1002201、CVE-2020-13973、CVE-2020-5408、CVE-2022-45688），批次后已 `git checkout` 还原*
- [x] D4：12 rep 全部 `exit-status=0` 或显式 `timeout`；无任何 rep 挂死；***12/12 全 ok**（`status.tsv` 无表头，12 行状态全为 `ok`；12 个 `exit-status` 文件全为 `0`），**无一行 `timeout`**。墙钟合计 **6846 s = 1.90 h**，单轮 min 74 s / max 815 s——最长仅为 2700 s 硬 timeout 的 **30%**，不存在挂死。花费 **¥0.02**（余额 8.49→8.47），`runs/b3-budget` 共 93 MB。fuzz 时间告警 **0**、`ERROR` 行 **0**、`OutOfMemory`/`GC overhead` **0**。jar sha256 `a984d49f…` 与 B2/D3 **逐字相同**，故 60 s 与 600 s 的差异只可能来自预算。批次后已 `git checkout` 还原 4 个 `groundtruth/*/pom.xml`*
- [x] `experiments/dec-deep/RESULTS.md` 含 **CMH p 值**、**层加权 RD + 95% CI**、案例级方向一致性表（标注为描述性检查）；结论落在 §5.2 **四类互斥标签**之一，措辞与 PREREG 一致、**无事后改判据**；*399 行。**主要对比 `full`−`full-noinject`**：案例 5 / 层 9 / 观测 320，CMH χ²=0.0000、**p=1**，层加权 **RD=+0.0063**、95% CI **[−0.0060, +0.0186]**（宽度 0.0247），案例方向一致 5/5（严格同号口径 1/5）→ 落 **§5.2 第四类「证据不足」（未达标）**，`cmh_analysis.py` 退出码 **2**。**次要对比 `full`−`off`**：RD=+0.0000、p=1、零余量 9/9，同为「证据不足」。判「证据不足」而非第三类「无显著效应」是**修正案 A2** 的结果：9 层里 **8 层（89%）零余量**，其 Vᵢ 恒为 0（故 p=1）但 wᵢ>0 仍拉窄 CI，第三类自陈的「可排除有实际意义的效应」不成立。连续性次要终点（归一化深度，预注册为不参与判定）：主要 **MD=−0.0304、CI[−0.0585,−0.0023]**，次要 **MD=−0.0604、CI[−0.0815,−0.0394]**，均不含 0。数字全部由 `--md` 片段拼装、**未手抄**。§9 的七条禁止事项逐条自查均未触犯（RESULTS.md §5.2）。**机制定位**（RESULTS.md §4）：含 `<n>` 占位符的应答占比 off **35.0%**(129/369) → full-noinject **30.0%**(65/217) → full **10.6%**(21/199)，即注入使 LLM 照抄已渲染的运行时值、种子树无可变异节点（日志大量 `input state node is null`），断点步空转到预算耗尽；`elasticsearch`（L=5）到达 ss=3 的比例 off 85% → noinject 60% → **full 0%（20/20 确定）**，由此分离出「跳过改变下游上下文」与「注入抽掉搜索空间」两条独立代价*
- [x] `experiments/dec-budget/RESULTS.md` 四项指标（`totalTime` / `analysisTime` / `fuzzTime` / LLM 请求数）各含**均值 ± 标准差**，`analysisTime` **单列**；判定句形如"`totalTime` 的 off−full 差值 95% CI 为 [a,b]，下界 >0 / 跨越 0"；**明示 n=12 不具假设检验功效，仅方向性检查**；*256 行 / 16.7 KB，7 节。四项指标各含**两级**均值±标准差（逐 (案例,臂) n=2 主表 + 合并三对 n=6，后者带「SD 由案例间量级差主导」附注），`analysisTime` 有独立小节与独立区间。判定句由 `scripts/budget_analysis.py --md` 生成，四项**全部「跨越 0」**：`totalTime` D=+96,272.17 ms、CI **[−301,667.28, +494,211.61]**（宽 795,878.89）；`analysisTime` D=−3,328.50；`fuzzTime` D=+99,869.33；LLM 请求数 D=+0.83。每条都写出 **df=2、n=3 对、t=4.302652729911275**；「不具任何假设检验功效」在文首、文末与 stdout 各出现一次，且逐禁用词扫描确认全文无方向性显著措辞。**核心结论在 §3 而非 §2**：预算放大 10 倍后 **6 格走通数一格未变（0/6）**，撞了预算的 4 格（RuoYi/elasticsearch 两臂）在 60 s 与 600 s 下 `success_step` 分布**同型**，`elasticsearch` 的 `full` 臂两个预算合计 **22/22 轮钉在 ss=1** 而同案例 `off` 有 **18/22** 走到 ss=3 → **D3 的「证据不足」不是预算不够造成的**，这排除了对 D3 结论最自然的替代解释。§4 解释区间为何宽（`OmegaTester` off 臂 SD **429,599.9 > 均值 373,575.0**，即同臂两轮差近一个数量级；三个 dₖ 为 +281,226.5 / +6,131.0 / +1,459.0，s_d 几乎全由一对贡献），并说明这正是**逐对配对**的价值——粗合并会把「案例间量级差」与「该对内部双峰」混进同一个 SD。§5 报 **2,059,456 行** `input state node is null`（D3 机制在 10 倍预算下被放大，故空转不是预算不足的产物），同时**明示其限度**：该计数随空转时长而非臂变化（elasticsearch full 721 行/s > off 645，RuoYi 却 off 104 > full 93，OmegaTester full 为 0 因其只 fuzz 了 34 s），只能佐证现象存在、不能量化臂间差异。数字全部由 `--md` / `--mechanism-md` 生成后拼装；散文中的数字另用脚本对 `budget.json`/`MANIFEST`/`status.tsv` 逐条核验 **21/21**，验收标准 7 的字面要求以正则而非肉眼核验 **17/17***
- [x] 论文草稿 §6 已用 D3 数据替换 11 月 n=5 结果；**§6.6 新增选择偏倚段落**（稳定性排除导致样本偏向小、稳、低断点率工程）；`node scripts/validate-katex.js ../../docs/论文章节草稿-约束投影.md` **0 失败**；无遗留占位符；*KaTeX 实测 **186 个公式（去重 93）、失败 0、落单 `$` 0**（注：从仓库根执行时路径是 `../docs/…` 而非 `../../docs/…`）。§6.1 重写为**两轮实验**并新增 §6.1.4「分层 CMH 而非配对检验」（依据：`RandomUtil`/`InputGenerator` 全仓无播种，按轮序号配对是伪配对，故 11 月的 p≈0.55 不可解读）、§6.1.6 生产预算对照；§6.3 用 D3 的 **695 个被埋点步骤**替换 11 月的 76 个（透传跳过 193/193=100%、简单派生 121 步中 85 成功 36 升级、断点 417 步**零误跳**、红线违规 **0**）；§6.4 换成 300 轮的成本表（LLM 请求 3.16→2.02/轮即 **−36%**，分析耗时三臂无差异，fuzz 耗时仅 −4% 故**不给「整体提速 X%」**）；§6.5 全面重写为四小节（判定/连续性终点/机制/主张边界），**明确不主张「注入无效」也不主张「注入有害」**，并把方法主张限定在「分类 + 跳过」；§6.6 由四条扩为**六条**，新增（1）终点余量不足与（6）选择偏倚漏斗（84→70→62→18→17→9→5，含三处方向不一致的偏倚，其中两条偏向本文方法）；§6.7 小结改为三段式分别陈述证据强度。无遗留 TODO/占位符，11 月的 n=5 Fisher 结果与「四组配对对照均不低于基线」表述已删除*

**B3 实测补充（跑批后回填，12/12）：**

- **二值终点的口径差点写错，源码核实救了一次**：步循环是 `for (int i = 1; i < methodCallChain.size(); i++)`（`StepFuzzRunner.java:135`）→ 长度 $L$ 的链有 **$L-1$** 步；`setSuccessStepNum(i)`（L253）是**赋值不是累加**，记最后一个成功步的下标；任一步失败即 `break`（L258）。故走通判据是 **`success_step == chain_len − 1`**。实测 B2 全部 150 条 (rep,链,vul)：本式与「`len(fuzzStepList) == L−1`」两条独立推导 **150/150 一致**。而**直觉写法 `success_step == chain_len` 恒不成立**（实测最高只到 (3,5)），用了会得到全 0、CMH 毫无信号且不报错。`fuzzAllSuccess` 虽在 `FuzzChainResult.java:14`，但 `JSONFuzzChainResult` **未序列化它**，`report.json` 里拿不到。
- **链签名必须进 `chains.csv`**：§5.1 的分层变量是 (案例, **链签名**) 且明写"不是 `chain_index`"，而聚合产物原本只有 `chain_index`。已让 `aggregate_projection_results.py` 复用 `chain_signature.hash_methods`（**全仓唯一签名口径**，两处各写一遍 sha256 迟早漂移，而漂移=同一条链被判成两条=层被切碎、功效静默消失）写入 `chain_sig` 列，并对 `methodCallList` 缺失/为空**硬失败**。事前核实全部既有 `runs/` 的 204 条链条目均非空，故不误伤。变异验证：`hash_methods` 内加 `sorted()` 会被 T-CS-14 抓到——**单链签名必须顺序敏感**（A→B 与 B→A 是两条链），只有集合签名才排序。
- **判据③ 的原结论被更正**：它比的是 puring **候选池**的集合签名，而 `--chains 2` 只 fuzz 其中 2 条，**候选池稳定 ≠ 两臂被比较的是同一批链**。B2 实测 `RuoYi`（22 条 puring 链、两臂 `set_sig` 均为 `c59a0de9a22bfe87`）的 `off` 臂 3 轮抽中 3 条不同链、`full` 臂 2 条，`3b7d8556f154c2bf` 只在 `off` 臂被 fuzz 过——这是 11 月 QLExpress 事故的隐蔽版本，17 对里复现 1 次。B2 台账与 `dataset/README.md` 里"那类事故没有复现"的原话已在 `0587cdfb` 更正为"候选池层面未复现、被 fuzz 子集层面复现 1/17"。**D3 的 20 轮下未复现**（5 案例两臂链集合全部一致，`RuoYi` 三臂各抽中同样 3 条链、只是各链被抽中的轮数不同 13/17、7/3、20/20），说明那是 3 轮小样本的偶发；但"各链被抽中轮数不等"仍成立，正是必须按签名分层的理由。
- **消融有效性做了确定性验证，不是只看配置**：`application.properties` 只证明开关写进去了。改用 `PromptGenerator.java:91` 的字面标记在 `gpt-cache.json` 的 prompt 里直接数，试点三臂结果 **off=0 / full=3 / full-noinject=0**；D3 全批复核 off 0/369、full **20/20 rep 命中**、full-noinject 0。省略这步的话，一个静默失效的开关会让 11.4 h 批次产出一个"由构造保证的零效应"。
- **修正案 A1/A2 都在看见主对比数据之前提出**（批次 46/300 与 47/300，`full-noinject` 分别完成 7 与 8 轮，其结果数据一条未读）。A1 增补连续性次要终点（归一化深度，明确不参与判定）；A2 规定零余量层占比 ≥50% 时不得判第三类——依据是可算清的机制：零余量层 $V_i$ 恒为 0（对 p 值无贡献）但 $w_i>0$（照样把 CI 拉窄），故第三类自陈的"区间足够窄，可排除有实际意义的效应"不成立。两条都**只朝不利方向收紧**，A2.5 有方向自检。
- **本轮的哨兵脚本自己先骗了我一次**：验证注入标记的后台脚本用 `f.split('/')[3]` 取臂名，实际那是**案例名**（臂在 index 4），三臂被并成一行，于是 `tally.get('full')` 取空、所有判空条件短路、打印出 ✅。这是本项目第四次踩"断言空过"（前三次：B2 的 T-CE-2、T-LB-7、B3 的 T-CE-6/8 的 `nohas`）。教训：**"没报错"与"检查过了"是两件事**，判空即通过的条件必须先证明它非空。
- **`collect_screen_evidence.py` 差点删掉 PREREG.md**：它为了幂等执行 `shutil.rmtree(out)`，而 B3 的 `experiments/dec-deep/` 里已经放着 PREREG.md——归集证据会连预注册文件一起删掉，而验收标准第 1 条正靠该文件的 commit 时间戳。已把幂等语义收窄为"只清掉收集器自己产出的东西"（`d55e42e5`）。
- **`llm-calls.txt` 无尾换行的坑第二次踩**：`cat`/`paste|bc` 会把 20 个数字拼成一个巨长整数（B2 踩过一次）。一律改用 Python 逐个 `int(strip())` 求和。D3 实测 746 次调用：off 3.16 → full-noinject 2.28 → full 2.02 次/轮。
- **D4 的估计量也必须预注册（修正案 A3）**：PREREG §1.2 规定了「报什么」（四项指标均值±标准差 + 一句差值 CI），却**没规定用哪个估计量**。3 对 × 2 臂 × 2 轮的数据至少有三种都能算出「一个 95% CI」的做法，宽度差一个数量级：6 vs 6 的两样本 Welch（df≈10、t≈2.23）最窄也最「像有结论」，但它的 SD 由**案例间量级差**主导，量的是「选了哪三个案例」而不是「臂有没有差别」——这正是 §5.1 为 D3 拒绝粗合并的同一个理由。A3 选了最宽的那个：逐对配对 + t(df=2)=4.302652729911275，并规定 s_d=0 时**不得**写「下界 >0」（区间退化为一点，下界确实 >0，但那是 n=3 的算术巧合不是精确性）。A3 在 D4 批次 **8/12** 时 commit，**早于批次结束 1666 秒**，届时还有 3 轮根本没跑；已看见的 D4 数据在 §A3.4 逐条披露（含「为确认 `totalTime` 字段名而读过一份 `report.json` 全部键值」这一条）。
- **变异测试抓到两个会静默说谎的缺陷**：其一，`budget_analysis.py` 原先把表格里显示的 dₖ 与真正算 D 用的差值**各算一遍**，于是把显示列的方向改反（变异 M6）时 98 项断言一条不红，而报告会印出「dₖ=−1000」配「D=+1000」这种各自自洽却互相矛盾的组合——已改为 `paired_difference()` 直接吃显示列。其二，删掉「案例数必须为 3」的校验（M10）也全绿，因为所有 fixture 都正好 3 对；而这条校验保护的正是 t 临界值的有效性（df = 对数 − 1），把 `--evidence` 指到 D3 的 5 案例树上就会用错的临界值算出一个像样的区间。另有一条是设计缺陷而非变异：基线与当前**必须各按自己的预算**判定撞线（D3 60 s、D4 600 s），共用阈值会让 D3 那些跑了 68 s 的链被判成「未撞预算」，而这个字段会写进 JSON。三条各补了回归测试（T-BA-18 / T-BA-13 / T-BA-19）。
- **「695 步」这个最强的正面证据原先不在证据目录里**：它只存在于论文草稿 §6.3 与本清单，`experiments/dec-deep/RESULTS.md` 里没有步骤级分析这一节——而 `dec-budget/RESULTS.md` 引用它时指向的正是那份文件。已补为 **§4.4**（含可逐字复现的命令；初稿那里放的是一段只有注释的伪命令，等于假称可复现，已换掉）。**没有重编号**：SPEC2.md 与 `dataset/README.md` 按小节号引用 §5.1/§5.2/§6.1/§8.3，插入新顶层节会让这些引用集体失效。
- **`nohas` 类反向断言第五次踩坑，这次是命中免责句自己**：`budget_analysis.py` 生成的退化注记原文就写着「此时**不得**写成『下界 >0』」，于是对全文做 `nohas "下界 >0"` 会命中注记本身而误报；同理，断言「全文不得出现『显著』」会被免责句「不得做任何显著性声称」打红。修法是把涉及判定措辞的断言**限定在判定句所在行**（`verdict_lines()`），并只扫描方向性短语（显著快/慢/高于/低于/优于/劣于）。另：新测试文件的**前置检查必须是致命的**——`budget_analysis.py` 不存在时，5 个「期望非零退出」的用例会因为 python3 打不开文件而 rc≠0 从而**空过成绿**，RED 阶段看到的会是「一半通过」的假象。

### B4 反馈闭环最小版（12/17—12/22，净开发窗口 + 3.5 h 批次）｜对应计划 D5

**任务：**
1. prompt 落盘能力 + `output/feedback-llm-calls.txt` 独立计数（**先做**，它是 D5-d 验收的前提）；
2. `com.magneto.feedback` 包：`FailureCategory` / `FailureDiagnosis` / `FailureDiagnoser` / `ConstraintRefiner` / `ExperienceRecord` / `ExperienceStore`；
3. `StepFuzzRunner` L208—215 重试循环之后接入定长重试；`StepRecord` 扩 3 个 `feedback_*` 字段；
4. `config.feedback-*` 四个开关（**`feedback-max-retries` 默认 0**）；
5. 触发计数埋点 + 故障注入验证；
6. 闭环开/关消融：≥3 案例 × 2 臂（k=0 / k=3）× ≥5 轮 @60 s。

**验收标准：**（12/15 逐条机械核验，逐条机械核验由常驻测试 `scripts/tests/test_b4_acceptance.sh` 执行（`run_all.sh` 自动发现），变异记录见 `experiments/dec-feedback/MUTATIONS.md`；
结论与主张边界见 `experiments/dec-feedback/RESULTS.md`）
- [x] `FailureDiagnoser`：≥5 个类别枚举齐全；**≥12 个单测**，每类 ≥1 例 —— 5 类齐全（含 `baseScore()`）；`FailureDiagnoserTest` **19** 个 `@Test`（要求 ≥12），5 个类别在测试里各至少出现一次，含 `allFiveCategoriesAreDeclared`
- [x] `ConstraintRefiner`：**只增不剪**——代码中不得出现支持度/剪枝字段；单次输出 **≤5 条**；**≥8 个单测** —— `ConstraintRefinerTest` **13** 个；`com.magneto.feedback` 全包 grep `support|prune|evict|confidence` **0 命中**；`DEFAULT_MAX = 5`；`nothingIsEverRemovedOrReordered` 断言前缀相等
- [x] `ExperienceStore`：JSONL 落盘 + 按"类别 + 分数区间"检索 Top-k（默认 3）；**≥8 个单测**，含"空库返回空列表且不抛异常" —— `ExperienceStoreTest` **19** 个；顶 band 由 `1.0 − BAND_WIDTH` 推导而非字面量 `0.8`（Pre-flight ruling，写错会静默留下一个永远为空的区间）
- [x] 重试路径**复用 `validateInvokeResult`（L815）**，未新造成功判据（代码审查 + 单测断言）—— `com.magneto.feedback` 的**代码行**（排除 javadoc）grep `ValidateResult|validateInvokeResult|isSuccess` **0 命中**；`FeedbackRetryLoopTest` 有 **5** 处 `assertSame`；`AttemptOutcome` 刻意不提供 `isSuccess()`
- [x] `feedback-max-retries=0` 时，**`full` 臂**断点步骤的 prompt 集合与 `f18be25f` 快照 **diff 为空**（⚠️ 不得测 `off` 臂——`off` 根本不进投影/反馈路径，测它恒真、毫无意义）—— 四次真实运行（A 基线 / B k=0 / B′ k=0 重跑 / C k=3），`scripts/compare_prompt_sets.sh A B B′` 判 **`EQUIVALENT`**，且**同 jar 噪声为 0**（`noise_only_in_b=0`、`noise_only_in_bprime=0`），故不需要退回进程内证据；A 与 C 的同名 prompt 文件 `diff -q` **字节相同**。主证据仍是进程内的（`maxRetriesZeroShortCircuitsBeforeAnyDiagnosis` + `StepFuzzRunner` 的 111 增/2 删审查：只有两处无条件新增，均无行为影响）。**未对 `off` 臂做任何 diff**，快照目录里也没有 off 臂。⚠️ 样本量 n=1（该案例只有断点步骤问 LLM，范围正确但统计力度弱）
- [x] **≥6 个单测** + **2 次故意变异**均被捕获（变异测试比"测试全绿"可靠，阶段 A 9 次变异有 2 次首轮未捕获、各暴露一个真实缺口）—— `FeedbackRetryLoopTest` **15** 个；B4 共做 **13 次**变异（Task 10 的 M1/M2/M2b/M3/M4、Task 12 队列生成器的 M-Q、Task 13 对 `feedback_analysis.py` 的 M5—M11），**全部 CAUGHT，存活 0 次**；逐条记录见 `experiments/dec-feedback/MUTATIONS.md`
- [x] 触发计数：人为构造必然失败的断点步骤，`feedback-trigger-count.txt` 计数 **≥1** —— 无需人为构造：`elasticsearch` 的 `chain_len=5 / success_step=1`，即在断点步骤 2 **天然必然失败**。快照 C 臂 1 行五列（`CVE-2018-1002201  2  TARGET_UNREACHED  3  false`）；批次 fb-k3 臂共 **14** 行
- [x] 独立计数：一次 k=3 运行后 `llm-calls.txt` 与 `feedback-llm-calls.txt` 都存在且后者 >0；两者**无重复计数** —— 两者都存在、后者 = **3** > 0；**无重复计数由数据判定而非读代码**：四次运行的 `llm-calls + feedback-llm-calls` 全部等于该 rep `steps.csv` 的 `llm_calls` 之和（A 1+0=1、B 1+0=1、B′ 1+0=1、C 1+3=4，**全部 MATCH**），且 C 臂 `run.log` 里 `the gpt answer` 恰出现 4 次、`feedback-cache-hits` 为 `0/0`
- [x] 消融：配对成功率**不劣化（全 PASS）**；报告①触发次数②"从失败到成功"翻转次数③剔除反馈调用后的两臂 LLM 对比 —— 30/30 rep `ok`、0 timeout / 0 oom、全批单一 jar sha256、0 短预算告警；三态判定为 **`不劣化`**；①**14** 次触发 ②**4** 次翻转 ③剔除反馈调用后 fb-k0 均值 **1.27**(sd 0.46) vs fb-k3 **1.40**(sd 0.51)，fb-k3 另有反馈调用均值 **2.33**。⚠️ **必须连带披露**：30 条链的 `walked` **全为 0**（两臂走通比例都是 0.00），走通判据在本批数据上**失去判别力**，「不劣化」完全由次判据 `success_step` 深度均值支撑（三案例全部上升：1.60→2.00、0.80→1.00、1.00→1.20；fb-k0 有 2 个 rep 停在 `ss=0`，fb-k3 一个都没有）。**这不是"反馈提升了漏洞触发率"的证据**，详见 RESULTS.md §5/§7
- [x] **措辞约束**：触发=0 → 只能写"**机制未生效**"；翻转=0 且触发>0 → 才可写"阴性" —— 由 `feedback_analysis.py` 的 `verdict()` **单点**实现，三态互斥；本批 `triggers=14>0` 且 `flips=4>0`，故走第三态「翻转 4/14 次」，两句禁用措辞均不适用且结构上不可能同时输出。`test_feedback_analysis.sh` 组 1 用三组 fixture 分别钉住三态并断言判定行不含另外两态的措辞（负向断言用 `vnohas` 限定在判定行，避免免责句自触发——B3 第五次空过事故的形态，本阶段又在 `verdict()` 初稿和核验脚本里各复发一次，均已修）
- [x] 新增单测合计 **≥34 个**，`mvn -pl magneto-engine test` 全量绿（在净窗口内跑）—— `git diff fd6614dd..HEAD -- '*/src/test/*'` 新增 `@Test` **104** 个（要求 ≥34）；12/15 在批次结束后的净窗口内跑：**262 tests / 0 failures / 0 errors / BUILD SUCCESS**（B4 前为 158）；最终评审的修复轮又加 9 个测试，复跑为 **271 tests / 0 failures / 0 errors / BUILD SUCCESS**。两次 `mvn test` 均未重建 jar（sha256 始终为 `fd3dfa0f…`）。bash 侧 `scripts/tests/run_all.sh` **22 个测试文件 / 0 失败**（**订正**：实为 **23** 个——第 23 个 `test_b4_acceptance.sh` 由 `a4cfd2f1` 与这句注解同一提交新增；B5 收尾时为 **26** 个 / 0 失败）

### B5 中期材料与收尾（12/23—12/31）｜对应计划 D7 + D8 + D9

**任务：**
1. 12/23—12/25 **受保护时间块**（中期检查硬日期，保守假设 12/25）：进度报告 + demo 素材；PPT 由朱一丁本人完成；
2. D8 相关工作第 2 章（可在 B1—B3 批次窗口期间并行推进，纯写作不需算力）；
3. 12/26—12/31：补跑异常轮次、第 2 章定稿、P2 逐项自查、1 月计划草案。

**验收标准：**
- [x] `../dec26/中期进度报告.md`：对照 P1（5 项）+ P2（4 项）**逐项**标注 完成/部分/未做，每项附证据路径；未做项写明原因 + 1 月安排；含三项基线调整说明与评审修订摘要 —— 11269 字（修复轮后复核仍为此数量级）（`scripts/count_words.py` 口径）；判定为 **1.1 部分(2/4) / 1.2 部分 / 1.3 部分 / 1.4 完成(口径调整) / 1.5 完成 / 2.1 达成 / 2.2 部分 / 2.3 部分 / 2.4 达成**；**50 条证据路径经 `scripts/tests/test_b5_acceptance.sh` 逐个 `[ -e ]` 核验存在**；§3 三项基线调整（含决定一的代价复盘）、§4 评审修订摘要（7C+11I+9M）、§5 用 10 条列出全部阴性/不确定/未达成结果（含 B2 第 3 条与 B3 第 1 条两条**至今未勾**的标准、以及 P1-1.1 的**上下文敏感分数悬空项**——既未实现也不在 §七 顺延表里）
- [x] `scripts/demo_midterm.sh`：一条命令复现 validator 案例 off vs full 对照，**≤5 min 跑完**，附预期输出片段 —— 案例 `commons-validator__CVE-2019-10086`（`build_status=ok`/`chain_stability=stable`，阶段 A 实测断点率 71%）；三次真跑 **126 / 132 / 134 s**，脚本**自计时并打印 `VERDICT=PASS`**（超 `--budget`（默认 300 s）则 FAIL + 退出码 1，「≤5 min」由脚本自己发现而非人掐表）；默认 `--fuzz-time 60000` 与全月五个批次一致、**未触发**短预算告警，计划预留的「降到 40000」降级规则**未触发**；预期输出片段 `docs/demo-midterm-expected.md` **从真实运行转录**（非手写样例）；行为由 `scripts/tests/test_demo_midterm.sh` 的 **105 项断言**守着（含 dry-run 两臂命令构造、无凭证时响亮失败、jar sha 校验、对照表数据源、耗时方差警示）。⚠️ 三次真跑中机制类指标全稳定（LLM 请求 **1→0**、最深成功步 **1→1**、投影 28 步/20 断点），但**总耗时方向翻转**（−21% → +20% → +8%，全仓无 RNG 播种），渲染器已把方差警示印在耗时行后面并指明权威口径是 B3 的 300 轮批次
- [x] `docs/论文第2章-相关工作.md`：2.1—2.3 节 ≥2000 字、引用 ≥12 篇；全章 **≥3000 字（底线）/ ≥4000 字（达成）**；**2.2 节含三方数据集口径差异说明**；2.6 小结列出**三个 gap** 并与三个创新点一一对应；KaTeX 校验 0 失败 —— 全章 **8131 字**（超「达成」线 4000）、2.1—2.3 合计 **4084 字**、参考文献 **21 条**（元数据完整 9 条 / 只有第一作者 4 条 / 作者信息未获取 8 条）、六节齐全、2.1—2.5 每节末有「与本文的关系」、KaTeX **公式 0 / 失败 0 / 落单 `$` 0**；2.2 节写清三方布局方向相反（`ours-evaluate/<客户端>/<漏洞>/` vs `vesta-evaluate`、`mimicry-evaluate` 的 `<漏洞>/<客户端>/`）、客户端路径可多级、交集 = 84 对（**49 客户端 × 32 漏洞**）与「本文未独立复现」的分级口径；2.6 的三个 gap 与创新点一/二/三逐条对应，并如实标注**创新点二只落地了第一层**。字数口径由 `scripts/count_words.py` 固定（CJK 字符 + 拉丁词，不含标点/代码块/参考文献/链接 URL，**偏保守方向**），由 `scripts/tests/test_count_words.sh` 用**手算** fixture 钉住（25 项）。⚠️ **8 条参考文献的作者字段仍为「作者信息未获取」**，已在章末「参考文献完整性说明」逐条列明并给出 1 月补齐计划；查证过程中发现调研汇总里 FIKA 与 LiveFuzz 的**标题本身就不准确**，本章一律以查证后的标题为准
- [x] `../dec26/P2验收自查.md`：P2 四项逐条 达成/部分/未达成 + 证据路径 + 与调整后口径的差异说明 —— 四项各含「原文验收标志 / 判定 / 12 月实际交付 / 证据 / 与调整后口径的差异说明」，**26 条证据路径全部核验存在**；判定维持 12/7 §附 的原判 **2.1 达成 / 2.2 部分 / 2.3 部分 / 2.4 达成**，验收脚本用区间限定把 2.2、2.3 的判定文本断言为「部分」，防止后续修订把它们悄悄上调为「达成」；本表是 P2 判定的**权威**版本，中期报告 §2 只给一行判定并指回本表
- [x] `../dec26/1月任务清单草稿.md`：含 §1 非目标全部顺延项，每项标预估工作量与依赖 —— **29 项**（§七 16 项 + §1 的 11 条非目标去重 + **执行期新增 13 项**），六列表格（项 / 来源 / 预估工作量 / 依赖 / 优先级），33 条带工作量估算；执行期新增项含**测量端点重构**、RNG 播种、预注册修正案落盘约定（独立 `AMENDMENTS.md`）、`groundtruth/*/pom.xml` 并行化前隔离、上下文敏感分数悬空项、合并台账 `cost-ledger`、B4 的 7 条与 B0 的 4 条 deferred minors；§2 与 P3 五项逐条对接并指出 **P3-3.1「每漏洞多次运行取最优」与本文统计口径冲突**（破坏 rep 独立性、与真配对方向相反），标为需与导师确认；§3 给出四周排期与砍单顺序，明写 **#1 测量端点重构与 #2 RNG 播种不可砍**
- [x] 全月总账：LLM 花费 ≤¥6（含反馈调用）、磁盘峰值 <9 GB、无 stale jar 批次、无 `--fuzz-time` 告警批次 —— 四个数字由 `scripts/monthly_ledger.sh` **从一手文件算出**（台账余额读数 / rep 级 `jar-sha256.txt` / rep 级 `application.properties` / `du`），**不读任何 .md 里已写好的数字**；实测 `LLM_SPEND_YUAN=1.04 PASS`（余额 9.44→8.40，与逐批报告值合计 ¥1.04 **一致**，两口径互为交叉核验）、`DISK_PEAK_GB=1.53 PASS`、`STALE_JAR_BATCHES=0 PASS`（五批各自 distinct sha = 1 且等于 MANIFEST；B1/B2/D3/D4 共用 `a984d49f…`、B4 用 `fd3dfa0f…`）、`FUZZ_TIME_WARNING_BATCHES=0 PASS`、`OVERALL=PASS`。⚠️ **两项裁定必须连带读**：①**磁盘「峰值」是一处测量缺口**——全月无连续监控、各文档也无任何 `df -h` 记录在案，1.53 GB 是「跑后即删之后的残留量」即峰值的**下界**，上界无法追溯（可确定的是从未接近 9 GB，否则 §6 R5 会留下清理记录，而 R5 全月未触发）；②**B1 批次的 `max-fuzz-time` 配置值是 20000**（低于 60 s 阈值），但告警的实际条件（**L176—179**，非本文 L59/L445 所记的 L90—91）是 `SKIP_FUZZ=0 && FUZZ_TIME<60000`，B1 全程 `--skip-fuzz` 使守卫短路、**结构上不可能触发告警**，故裁定不计入告警批次，但脚本每次运行都打印这条 NOTE（此前无任何文档单独披露过，不披露会被读成漏检）。顺带补上了 §7 第 3 项承诺、却因 `batch_runner.sh` 只写各 workdir 而**从未存在**的合并台账 `experiments/cost-ledger.csv`

---

## 5. 统计判定规则（B3 跑批前预注册并 commit）

**本节存在理由**：11 月的注入消融得到 p≈0.55，事后无法区分"效应真的不存在"与"样本量不够"，
也无法区分"效应不存在"与"预算太低以致测量本身是噪声"。预注册把判据固定在看见数据之前。

### 5.1 分析单元与分层（**不使用配对检验**）

**关键事实**：`util/RandomUtil.java:21` 是 `new SourceOfRandomness(new Random())`，
`util/generator/InputGenerator.java:14` 同样，**全仓无 RNG 播种**
（grep 到的 `FuzzResult.setSeed(Seed)` 是普通 setter，与 RNG 无关）。
因此 `full` 臂的 rep *i* 与 `full-noinject` 臂的 rep *i* 是**两次独立运行**，
按 rep 序号"配对"是**伪配对**——11 月的"同轮次同链位配对 + Fisher/McNemar"因此站不住。

| 要素 | 规定 |
|---|---|
| **观测单元** | 单个 rep 在单个 (案例, 链签名) 上的 `success_step`，二值化为"该链是否走通到既定深度" |
| **分层变量** | **(案例, 链签名)**。链签名 = 方法签名序列哈希（§3.1），**不是 `chain_index`** |
| **主要分析** | **Cochran–Mantel–Haenszel 检验**，跨层合并两臂的独立样本比较 |
| **效应量** | 层加权风险差 RD + **95% CI** |
| **案例级一致性** | 5 个案例各自方向，**仅作描述性一致性检查，明确不作为假设检验** |
| **预算** | `fuzz_time = 60000` 固定，写入 PREREG 与矩阵文件 |

> **为什么案例级不能当检验用**：n=5 时双侧置换检验的最小可达 p 值 = 2/2⁵ = **0.0625 > 0.05**，
> 即无论数据多干净都永远无法显著。若把它设为"与主检验冲突时以保守者为准"，
> 等于规定任何正向结论都不可达。故降级为描述性报告，不参与判定。

### 5.2 判定标签（四类，互斥且穷尽）

| 标签 | 条件 | 达标 |
|---|---|---|
| **显著正向** | CMH p<0.05 **且** 层加权 RD>0 **且** ≥4/5 案例方向一致 | ✅ |
| **显著负向** | CMH p<0.05 **且** 层加权 RD<0 | ✅（**须报告为"注入有害"并触发回滚讨论**） |
| **无显著效应** | CMH p≥0.05 **且** RD 的 95% CI 宽度 <0.15（区间足够窄，可排除有实际意义的效应） | ✅（**确定的阴性**） |
| **证据不足** | CMH p≥0.05 **且** 95% CI 宽到同时包含有实际意义的正负效应 | ❌ 须说明是样本量还是效应量问题 |

**达标定义**：前三类任一即 B3 达标；**只有"证据不足"算未达标**。
阴性结果如实报告、不包装——11 月已这样做过一次（"有正向迹象、证据不足"），
答辩时这个诚实记录比一个包装出来的显著性更站得住。

### 5.3 缺轮处置

某 (案例, 臂) 的有效 rep **n<18** → 该 (案例, 臂) **整体剔除**并在 `RESULTS.md` 记录剔除原因，
**不得用不等样本量硬凑**。剔除后若某案例只剩单臂，该案例退出分层，案例级一致性表相应改为 x/4。

### 5.4 为什么统一 60 s 而不是沿用 11 月的 20—40 s

`scripts/run_projection_experiment.sh` L90—91（**订正**：12/16 实测已漂移到 **L176—179**）自带告警：
"短预算下断点步骤的成败接近抛硬币，成功率差异不具判别力"。
11 月的 p≈0.55 有两种解释：注入真的无效，**或预算太低导致每步成败本身是噪声**。
在同一个被工具自己判定为无判别力的预算上把轮数从 5 加到 20，只能缩小噪声的置信区间，
消不掉"测量本身在测噪声"这个质疑。**60 s 是脚本告警阈值，也是本月机时能负担的上限**
（120 s 会让 D3 从 35 h 涨到 ~70 h，超出窗口）。

---

## 6. 风险与降级路径

| 风险 | 触发信号 | 降级 |
|---|---|---|
| **R1 构建通过率过低**（最大风险：11 月只跑通 3 个客户端） | B1 完成时 `ok`<42 | 广度筛降到"全部 `ok`∩`stable`"；深度消融从 5 对降到 3 对，**轮数保持 20 不减**（轮数决定统计功效、对数决定外推性，先保功效）；中期报告明示样本量 |
| **R2 3 GB 内存导致 OOM** | B1 出现 `oom` | 该对记 `build_status=oom` 排除；其余用 `--xmx 1500m` 重试一次（**不得用 2 g**，实测仅 ~1 GB 可用）；OOM 清单进论文局限性 |
| **R3 机时超预算**（单轮均值仅基于 1 个探针案例） | B1 后再校准实测 >8 min/轮；或 B2 实际耗时 >18 h | 按序削减：**D4 整项顺延（省 6 h）→ `chain_stability` 降到 2 次重复（省 6.7 h）→ D3 降到 4 对（省 7 h）→ 最后才砍 D3 轮数且不低于 15 轮/臂** |
| **R4 LLM 余额耗尽** | `cost-ledger.csv` 余额 <¥3.5 | 闸门自动暂停；优先保 D3（统计功效核心），D4/B4 消融顺延 1 月 |
| **R5 磁盘满** | 峰值 >9 GB | 立即对已完成批次执行 `clean_run_dir.sh`；删 11 月 `runs/`（2.2 GB，结论性数据已进版本控制）；>12 GB 暂停批跑 |
| **R6 B4 开发延期** | 12/20 未通过 prompt diff 复验 | B4 消融顺延 1 月，**Diagnoser/Refiner/Store + 独立计数仍作为 P2-2.1 的部分交付**；12/21—12/22 转给 B3 回填与全量复核 |
| **R7 注入消融得到"无显著效应"** | B3 判定为 §5.2 第三类 | **仍算达标**。论文写法："在 n=300 轮、60 s 预算、CMH 分层检验下未检出效应，RD 95% CI 为 [a,b]，据此判断该机制边际贡献有限"。须与"证据不足"（第四类，未达标）严格区分 |
| **R8 中期检查日期与假设（12/25）不符** | 通知下发 | 平移 B5 的三天受保护块；若早于 12/23，进度报告提前到 12/21 与 B3 回填并行 |
| **R9 相关工作写不完** | 12/28 仍 <2000 字 | 降为"详细提纲 + 2.2/2.3 两节成文"，其余并入 1 月初稿冲刺 |
| **R10 `stable` 子集不足**（真正约束不是 `ok`，而是 `ok`∩`stable`） | B1 后 `stable`<18，或 B2 筛出 <5 对 | 分级降级：①放宽为"3 次中 ≥2 次链签名集合相同"并**记录放宽**；②仍不足则 D3 案例数降到实际可得、**轮数保持 20**；③在 B3 回填与中期报告明示"稳定性排除导致样本偏向小、稳、低断点率工程"。**不得为凑数把 `unstable` 的对混入 D3** |
| **R11 批次期开发抢资源** | 批次期间跑了全量 `mvn test` 或抬了堆 | 立即停止开发动作，让批次跑完；受影响的 rep 标记后重跑，**不得混入统计** |

---

## 7. 交付物清单（阶段 B 汇总）

1. **数据集**：`dataset/dataset_v1.csv`（84 行 × 19 列）、`dataset/chain_signatures.json`、`dataset/screen18.txt`、`dataset/deep5.txt`、`dataset/excluded.md`、`dataset/README.md`（含三方口径披露）；
2. **脚本**：`scripts/build_dataset_v1.py`、`scripts/validate_dataset.py`、`scripts/chain_signature.py`、`scripts/clean_run_dir.sh`、`scripts/batch_runner.sh`、`scripts/cmh_analysis.py`、`scripts/demo_midterm.sh`、`scripts/validate-katex.js` + `scripts/package.json`；改造 `aggregate_projection_results.py`（gzip 支持 + 回退硬失败）；
3. **实验产物**：`experiments/dec-screen/`、`experiments/dec-deep/`（含 **PREREG.md** + RESULTS.md）、`experiments/dec-budget/`、`experiments/dec-feedback/`、`experiments/cost-ledger.csv`（**订正**：该合并台账在 B0—B4 期间**从未存在**——`batch_runner.sh` 只把 `cost-ledger.csv` 写进各 workdir；已由 B5 的 `scripts/monthly_ledger.sh` 补生成，7 行 = 表头 + 5 批次 + TOTAL。另清单未列而实际产出的还有 `experiments/dec-feedback-snapshot/`，即 B4 验收第 5 条的四次 prompt 快照对照）；
4. **代码**：`com.magneto.feedback` 新包（6 个类）+ `StepFuzzRunner` 定长重试接入 + `StepRecord` 3 个新字段 + `ConfigProperty` 4 个新开关 + 独立 LLM 计数与触发计数；**≥34 个新单测**；
   > **订正（12/16 实测）**：`com.magneto.feedback` 实为 **12 个类**而非 6 个——多出的 `AttemptOutcome` / `FeedbackGate` / `FeedbackRetryLoop` / `FeedbackState` / `FeedbackTriggerLog` / `FuzzAttempt` 是为绕开 `GPTSolver:26` / `GlobalConfiguration:10` / `StepFuzzRunner:62` 的 `static final … = SpringUtil.getBean(…)` 静态初始化陷阱而抽出的可测边界（B4 最终评审的评价：「我不会抽得更多」）。其余三项与承诺一致：`StepRecord` 恰 3 个新字段、`ConfigProperty` 恰 4 个新开关、B4 新增 `@Test` **104 个**（要求 ≥34）。
5. **文档**：`runs/README.md`（旧产物有损警示）、`../dec26/中期进度报告.md`、`../dec26/P2验收自查.md`、`../dec26/1月任务清单草稿.md`、`docs/论文第2章-相关工作.md`、`../docs/论文章节草稿-约束投影.md` §6 回填（含选择偏倚段落）；
6. **阶段 B 总结**：`docs/stage-B-summary.md`（进周报，作为 12/31 汇报与中期检查的达成证据），须包含**如实记录的阴性/不确定结果**与**未达成项**。
