# 阶段 B 总结（12 月）：证据规模化与反馈闭环最小版

> 对应 `SPEC2.md`（B0—B5 六阶段）与 `../dec26/12月任务清单与实现方案.md`（D0—D9）。
> 分支 `projection`，阶段基线 `f18be25f`（阶段 A 末尾）。
> 逐项对账见 `../dec26/中期进度报告.md` 与 `../dec26/P2验收自查.md`；本文件是进周报的阶段总结。
>
> **本文的一条纪律与阶段 A 相同：** 阴性结果、不确定结果、未达成项一律如实写。
> 第 6 节整节就是这个用途，它比前 5 节加起来更重要。

---

## 1. 做成了什么

阶段 A（11 月）交付的是**机制**：约束投影分析器 + Magneto 流水线集成，在 3 个案例上跑通。
阶段 B（12 月）交付的是**证据与治理**——把机制放到一个能支撑论文第 5 章的实验规模上，
并把「测出来的数字可信」这件事本身做成可机械核验的东西。

六件事：

1. **治理地基**（B0）：聚合脚本的回退从「静默降级」改成「默认硬失败」并支持 `run.log.gz`；单 rep 从 81 MB 压到 1.9 MB（约 43×），使全月 702 轮在 15 GB 可用磁盘里装得下；jar 冻结副本 + 批级一致性校验；11 月旧产物的有损警示落盘。
2. **统一数据集 V1**（B1）：84 个（客户端, 漏洞）对 = 49 客户端 × 32 漏洞，三方录制结果完全重合；252 轮构建验证与链稳定性预检，`build_status` ok=70 / failed=12 / oom=2，`chain_stability` stable=62。
3. **广度筛**（B2）：108 轮 @60 s，用三条判据（off 臂能成功 ∧ 断点率 <90% ∧ 链签名集合稳定）从 17 对里筛出 5 对深度子集，并逐对写下排除理由。
4. **深度注入消融 + 生产预算对照**（B3）：**预注册**判据（(案例, 链签名) 分层的 CMH 检验 + 四类互斥穷尽标签），300 轮 @60 s 三臂对照，外加 12 轮 @600 s 的生产预算方向性检查。
5. **反馈闭环最小版**（B4）：`com.magneto.feedback` 新包 12 个类，断点步骤完整 fuzz 失败后的定长「诊断 → 精炼约束 → 检索经验 → 重试」，含触发计数与**独立的**反馈 LLM 计数；30 轮开/关消融。
6. **中期材料**（B5）：进度报告、P2 自查、1 月清单、论文第 2 章（8131 字 / 21 条引用 / KaTeX 0 失败）、一条命令 2 分半跑完的 demo，以及把「全月总账」四个数字固化成脚本的 `monthly_ledger.sh`。

## 2. 交付物

**脚本（12 月新增 19 个 + 3 个既有脚本的改造）**：`build_dataset_v1.py`、`validate_dataset.py`、`chain_signature.py`、`backfill_dataset.py`、`select_screen18.py`、`screen_b2.py`、`make_skipfuzz_queue.py`、`make_screen_queue.py`、`batch_runner.sh`、`clean_run_dir.sh`、`collect_screen_evidence.py`、`cmh_analysis.py`、`budget_analysis.py`、`feedback_analysis.py`、`compare_prompt_sets.sh`、`llm_balance.sh`、`validate-katex.js` + `package.json`、`count_words.py`、`demo_midterm.sh`、`monthly_ledger.sh`；改造 `aggregate_projection_results.py`（gzip 支持 + 回退硬失败）、`run_projection_experiment.sh`（冻结 jar + 反馈开关 + prompt 落盘 + `--retry ≥1` 守卫）、`compare_modes.py`。

**测试**：`scripts/tests/` 共 **26 个** `test_*.sh` + `run_all.sh` + fixtures；Java 侧 **271 tests / 0 failures / 0 errors**（阶段 A 末尾为 158，B0 后 161，B4 中 262，B4 修复轮后 271）。

**实验产物**：`experiments/dec-screen/`、`dec-deep/`（含 **PREREG.md**）、`dec-budget/`、`dec-feedback/`、`dec-feedback-snapshot/`，各含 `INDEX.md` / `MANIFEST` / `status.tsv` / `cost-ledger.csv` / 聚合表与机器可读 JSON；合并台账 `experiments/cost-ledger.csv`。

**文档**：`runs/README.md`（旧产物有损警示）、`dataset/README.md`（含三方口径披露表）、`dataset/excluded.md`、`docs/论文第2章-相关工作.md`、`docs/demo-midterm-expected.md`、`../dec26/中期进度报告.md`、`../dec26/P2验收自查.md`、`../dec26/1月任务清单草稿.md`；`../docs/论文章节草稿-约束投影.md` §6 已回填（§6.6 效度威胁由四条扩为六条，新增选择偏倚漏斗段落）。

**验收状态**：B0 10/10、B1 8/8、B2 **7/8**、B3 **7/8**、B4 11/11、B5 6/6——**合计 51 条中 49 条已勾**（`grep -c '^- \[x\]' SPEC2.md` = 49、`'^- \[ \]'` = 2）。两条未勾的见第 6 节。

## 3. 关键结果

只列**判定级**数字，每个都跟证据路径。

| 阶段 | 判定级结果 | 证据 |
|---|---|---|
| B0 | 脚本测试骨架 168 项断言全绿（**B0 当时 6 个测试文件的历史值**，今天的 27 个文件复现不出这个数）；单 rep 81 MB → 1.9 MB；与基线对照 **4/4 IDENTICAL TO BASELINE**；KaTeX 0 失败 | 两项数字的一手记录都在 `SPEC2.md` §4 B0 的验收注解里（第 1 条记 4/4 PASS、第 8 条记 168 项）；判据定义与注意事项见 `docs/baseline-snapshot/README.md`，判定脚本是 `docs/baseline-snapshot/compare.py`；瘦身见 `scripts/clean_run_dir.sh` |
| B1 | `dataset_v1.csv` **84 行 × 19 列**；ok=70 / failed=12 / oom=2；stable=62；252 轮 5.3 h，LLM ¥0 | `dataset/dataset_v1.csv`、`dataset/README.md` |
| B2 | 108 轮 → 排除 1 对后 **17 对 / 102 rep 全 ok**；三判据通过 9 对，入选 **5 对**；3.9 h、¥0.18 | `experiments/dec-screen/INDEX.md`、`dataset/screen18-report.md`、`dataset/excluded.md` |
| B3-D3 | **300/300 ok**、11.4 h、¥0.77（746 次请求）。主对比 CMH **p=1**（χ²=0.0000）、层加权 **RD=+0.0063**、95% CI **[−0.0060, +0.0186]**（宽 0.0247）、**9 层中 8 层（89%）零余量** → 判定 **`证据不足`** | `experiments/dec-deep/PREREG.md`、`RESULTS.md`、`cmh-primary.md` |
| B3-D4 | **12/12 ok**、无一行 timeout、1.90 h（最长 815 s，仅占 2700 s 硬 timeout 的 30%）。四项指标 95% CI **全部跨越 0**。**核心结论：预算放大 10 倍后 6 个格子的走通数一格未变（0/6）** | `experiments/dec-budget/RESULTS.md`、`budget.md` |
| B4 | **30/30 ok**、1.80 h、约 ¥0.07。触发 **14** 次 / 翻转 **4** 次，判定 **`不劣化`**；剔除反馈调用后 fb-k0 LLM 均值 1.27（sd 0.46）vs fb-k3 1.40（sd 0.51） | `experiments/dec-feedback/RESULTS.md`、`feedback.md` |
| B4 等价性 | k=0 臂断点步骤的 prompt 集合与基线 `f18be25f` 判定 **EQUIVALENT**、同 jar 噪声 **0**；三数对账四次运行**全 MATCH** | `experiments/dec-feedback-snapshot/EVIDENCE.md` |
| B5 | 全月 **702 rep / 约 24.3 h 串行机时**（计划估 78 h）；LLM **¥1.04**（阈值 ¥6）；stale jar 批次 **0**；`--fuzz-time` 告警批次 **0** | `scripts/monthly_ledger.sh`、`experiments/cost-ledger.csv` |

**B3 的机制性发现（比消融判定本身更有价值）**：模型返回 `<n>` 占位符（「我不知道该填什么」）的比例，
off 臂 **35.0%**（129/369）→ 不注入约束的 full 臂 **30.0%**（65/217）→ 完整 full 臂 **10.6%**（21/199）。
这是约束注入在**机制层面确实起了作用**的直接证据，即使它在二值终点上测不出效应。
`elasticsearch` 案例到达 `ss=3` 的比例：off 85% → noinject 60% → **full 0%（20/20）**。
见 `experiments/dec-deep/RESULTS.md` §4 与 `experiments/dec-budget/mechanism.md`。

**B4 的深度变化**：三案例最深成功步均值全部上升（1.60→2.00、0.80→1.00、1.00→1.20），
fb-k0 有 2 个 rep 停在 `ss=0`、fb-k3 一个都没有；4 次翻转全部发生在 `retries=1`（3 次）或 `retries=2`（1 次）。

## 4. 过程中修掉的实质问题

### 4.1 「负向断言空过」：阶段 B 共 19 次

这是本阶段**最重要的一条方法学收获**，也是论文「威胁有效性」一节的现成素材。
形态是：一条断言看起来通过了，实际是因为**它检查的东西根本不存在**——文件缺失被当成 0、
空目录被当成「无差异」、免责句自己触发了禁词检查、`grep -c` 在计数为 0 时**同时**打印 0 并返回 1
而使 `|| echo 0` 输出 `"0\n0"`、`grep -n` 加了行号前缀后 `^` 锚点永不匹配。

分布：B0—B4 共 13 次、**B5 又 6 次**（合计 19 次）。B5 的六次很典型，其中四次是最终评审或修复轮自己抓出来的：

- `test_b5_acceptance.sh` 数自己的占位符时，`grep -c '尚未填充'` 把**这行 grep 命令自己**也数了进去（实得 6、实际 5），于是打印出「只覆盖 0 / 6 条」。
- demo 的耗时方差警示用全文 `grep '单次|方差'` 断言，结果被**另一行**（「最深成功步」的说明里本来就有「单次 demo 回答不了」）满足，耗时行一个警示都没有也照样绿。改成 `grep -A4 '^→ 总耗时'` 把范围钉在耗时行及其后续说明之后才真正红。
- **最严重的一次**：`test_demo_midterm.sh` 的 T-D19 是**专门为了防这类事故而写的那条测试**——它用 `has '$WORK/tbl' '\b4\b'` 断言「表里出现 off 臂的 LLM 请求数 4」。但 `\b4\b` 命中的是耗时行 `16.4` 里的那个 4（`.` 是非词字符，词边界成立）。最终评审把两臂 `llm_calls` 改成 7 再跑，**14 条断言全部仍然 PASS**，而表里 LLM 那一行明明写着 7。修法是改成按行取单元格再断言，并用「把 fixture 的 4 改成 7 必须变红」做变异验证。
- `test_b5_acceptance.sh` 里用了 `has`/`absent` 两个助手，而它们是**另一个测试文件**的助手、本文件没有定义 → `command not found`，那两条断言静默消失。
- 台账 TOTAL 行的校验写成 `grep '1\.04'`，而 TOTAL 行第 7 列（逐批报告值合计）本身就是 `1.04`——于是一份「末次余额 8.42、差额 1.02 元」的**坏台账也能通过**。改成锚定差额字段 `首末余额之差=1\.04元`。
- `test_monthly_ledger.sh` 的 `mkbatch` 用 `${3:-60000}`，而 T-ML-3 要造一个「properties 缺失」的批次、显式传空串——`:-` 把空串当成未设而回落到 60000，于是 properties 照样被写出来，**测的其实是正常路径**。改成 `${3-60000}`。

另有一处**同形态但不是断言**的 fail-open：`monthly_ledger.sh` 的 `--fuzz-time` 判据在批次目录里**一份 `application.properties` 都没有**时，`for v in $VALS` 零次循环 → 打印「全部 ≥60000」并判 PASS。本项目「跑后即删」是常态（`clean_run_dir.sh`、§6 R5 明写「删 11 月 runs/」），所以证据消失是会发生的事。已改为 fail-closed，并与同一脚本里 stale-jar 判据（对空集是响亮失败的）语义对齐。

**教训**：每条负向或存在性断言都要配一个**正向锚**——先断言「被检查的东西确实在场且非空」，
再断言「它不含 X」。只核「不该进的没进」是不够的，必须同时核「该进的进了」。

### 4.2 一次真实的证据丢失

B4 的 Task 11 提交（`2f25f3d3`）报告成功（31 文件 / 756 行），实际**一个 rep 级证据文件都没进库**：
仓库根的 `.gitignore` 有一条**全局** `output/` 规则，`git add <目录>` 会**静默跳过**被忽略的路径——
不报错、提交看起来成功。而当时的 ledger 里写着「证据已提交」，**那句话在补提交 `ac9b4595` 之前是假的**。

修复：`.gitignore` 加窄范围反向排除 + 把大文件挡回去；并立下规矩——**提交证据后必须正向核验
目标文件确实在提交里**（`git show --name-only` 按文件名点数）。B5 的每次提交都照此执行。

### 4.3 B4 最终评审的 4 项 Important（全部核实为真并已修）

其中两项是**静默的证据丢失路径**，共同特征是「JVM 仍然 exit 0、批次仍然记成 ok，但记录没了」：

- `ExperienceStore` 会**删掉用户指定的共享经验库**：用 `--feedback-store-path` 指向跨运行语料库（让经验累积的最自然用法）时，每次运行第一个断点失败就把它整个清空，而成功路径上一行日志都不打——顺带堵死了 1 月的「经验净化」与「历史脆弱分数」（两者都以语料库**存在**为前提）。
- `FeedbackRetryLoop` 的触发日志写在循环**之后**：`attempt.run()` 抛异常时日志不落盘，异常传到 `StepFuzzRunner` 外层 `catch(Throwable)`（它 `break` 且在埋点块之后），链中断、埋点跳过。「闭环跑过了」的唯一落盘证据就此消失。

另两项是论文证据里能被 `ls` 或读十行代码证伪的话：RESULTS.md 说 k=0 时「`output/` 里不会多出任何文件」（实际无条件写三个计数文件），以及把 `TIMEOUT=0` 归因于 60 s 预算（真实原因是 `validateInvokeResult` 把「已到达 + 输入合法 + 超时」判成**成功**，且 `FuzzRunner.TIME_OUT=90000 ms` 本来就大于步预算）。

另有 3 条 Minor 按**效应**升级为 Important 处理：`--arms` 顺序颠倒会静默把「劣化」判成「不劣化」、`--retry 0` 会让诊断器读到上一步的陈旧信号并把错误类别写进经验库、两个 setter 不 clamp null 会 NPE 后被步骤级 catch 吞成 `ok`。

### 4.4 一道差点被放宽的闸门

B4 批次 30/30 跑完后，`batch_runner.sh` 的批级 jar 一致性校验报了
`ERROR: jar 不一致 —— snapshot/baseline-f18be25f/.../jar-sha256.txt = 377c4296…`，
并判定整批「不可用于跨臂比较」。手工核验：30 个 rep 全是 `fd3dfa0f…`，
整个 workdir 里唯一不同的那份**正是 Task 11 故意构建的基线 jar**。

处置是**把我的证据搬出批次 workdir**（`experiments/dec-feedback/snapshot/` → `experiments/dec-feedback-snapshot/`），
**不是放宽那道刚判我不合格的闸门**。放宽扫描范围会让「批次期间有人 `mvn package`」这个真实事故重新不可见。
`monthly_ledger.sh` 的 jar 扫描范围因此严格限定在五个批次 workdir，并把这条理由写进注释。

## 5. 方法上的收获（对论文写作直接有用）

1. **预注册的价值不在「显著」，在于它让「不显著」变得可解释。** B3 拿到 p=1 之后能明确说「这是第四类证据不足，不是第三类确定的阴性」，靠的是判据在看数据之前就写死了四类互斥穷尽的标签和 RD 方向闸门。11 月的 p≈0.55 之所以难受，是因为事后无法区分「效应不存在」与「样本量不够」。
2. **「测不出」有三种原因，必须逐个排除。** B3 排除了「预算太低」（D4 放大 10 倍、6 格走通数一格未变）和「样本太少」（n=300），剩下的是「终点本身没有可测空间」。这个排除过程本身就是一个可写的结果。
3. **伪配对要用分层规避，不能用序号硬配。** 全仓无 RNG 播种，`full` 臂的 rep *i* 与 `full-noinject` 臂的 rep *i* 是两次独立运行；`chain_index` 相同也不代表同一条链。改用 (案例, **链签名**) 分层的 CMH 检验。
4. **案例级不能当假设检验用。** n=5 时双侧置换检验的最小可达 p = 2/2⁵ = 0.0625 > 0.05，即无论数据多干净都永远无法显著。若把它设为「与主检验冲突时以保守者为准」，等于规定任何正向结论都不可达。故降级为描述性一致性检查。
5. **计数器要从构造上互斥，而不是靠约定。** `LlmCallLedger` 用一个显式 scope 标志把 `llm-calls.txt` 与 `feedback-llm-calls.txt` 切开，`setFeedbackScope` 括在 `finally` 里；再用「两个计数器之和 == `steps.csv` 的 `llm_calls` 之和」做三数对账，四次运行全 MATCH。重复计数在结构上不可能发生，而不是「这次没发生」。
6. **等价性要测在会变的臂上。** prompt 集合等价性原本测 `off` 臂——而 off 不进投影路径，**恒真、毫无意义**。改测 `full` 臂 retries=0，并加两次重复运行来分离「同 jar 噪声」与「真实差异」。
7. **可测性抽取要停在必要处。** 为绕开 `static final ConfigProperty CONFIG_PROPERTY = SpringUtil.getBean(...)` 的静态初始化陷阱，只抽出了 `LlmCallLedger`、`FeedbackGate`、`StepRecord.applyFeedback` 三处。最终评审的评价是「我不会抽得更多」。
8. **单次运行的耗时不能当主张。** demo 三次真跑，机制类指标（LLM 请求 1→0、最深成功步 1→1、投影 28 步/20 断点）完全稳定，总耗时方向却从 −21% 翻到 +20% 再到 +8%。渲染器现在把这段警示直接印在耗时行后面。

## 6. 如实记录的阴性、不确定与未达成结果

**本节是全篇最重要的部分。** 一份只列成绩总结，读者看不到边界在哪里。

### 6.1 两条验收标准至今未达标且未勾选

1. **B2 验收第 3 条**（`SPEC2.md` §4 B2 验收第 3 条）：要求 `exit-status=0` 的 rep ≥103，**实得 102/108**。6 个失败轮全部来自同一对 `UltraPlaytime__CVE-2023-34453`，是上游 `FuzzContext.getContext` 里 `assertNotNull` 的**确定性失败**（6/6 轮同一栈、两臂完全一致、无 OOM、80—106 s 即退出），发生在阶段 A/B 均未改动的代码里。处置是用 `screen_b2.py --exclude-pair` 显式移出 cohort（命令行参数与 `dataset/excluded.md` 双处留痕），**没有**通过抬高 `--max-bad-reps` 让它变绿。该对 `off_success=0/3`，即使留在 cohort 里也过不了判据①，**故排除不改变 `deep5.txt` 的组成**。
2. **B3 验收第 1 条**（`SPEC2.md` §4 B3 验收第 1 条）：预注册时序的字面检查不通过——`git log -1 -- PREREG.md` 的时间戳晚于首个 rep 的 `application.properties` mtime 约 **49.4 h**。**首次提交 `6a42a140` 早于首个 rep 592 秒 ✅**，问题出在修正案 A2（`4b9de77b`）、A3（`5ab6a9ad`）被写进 `PREREG.md` 本身而非独立的 `AMENDMENTS.md`。**A3 还须单独披露：它在 D4 批次跑到 8/12 时提出，提出前已看过部分 D4 数据**（8 轮墙钟 + 一份 `report.json` 的全键值）。

### 6.2 主判定是「证据不足」，且 R7 的降级不适用

B3 注入消融落在 §5.2 四类判定标签的**第四类「证据不足」——唯一算未达标的一类**。

⚠️ **最容易被误引的一处**：`SPEC2.md` §6 的风险项 R7 写「注入消融得到『无显著效应』**仍算达标**」。
**R7 指的是第三类**（p≥0.05 **且** RD 的 95% CI 宽度 <0.15，即区间足够窄、可排除有实际意义的效应——那是「确定的阴性」）。
本次 CI 为 [−0.0060, +0.0186]，宽度 0.0247 **确实 <0.15**，但**9 个层中 8 个（89%）零余量**，
`cmh_analysis.py` 因此返回 rc=**2** 并判为第四类。把「证据不足」说成「无显著效应」是本轮最需要防的一次措辞滑坡，
`experiments/dec-deep/RESULTS.md` §8.1 已明写这一区分。

**根因不是样本量、也不是预算**：D4 把每步预算放大 10 倍后 6 个格子的走通数一格未变（0/6）。
根因指向**二值终点本身在这批案例上没有可测空间**——`success_step == chain_len − 1` 要求整链走完，
而这批案例在两臂都从未走完过。这是设计疏漏（B2 判据①的口径与最终测量终点不一致），
**「测量端点重构」已列为 1 月最高优先级**。

### 6.3 反馈闭环的「不劣化」不等于「有效」

30 条链的走通数（`walked`）在两臂**都是 0**，走通判据在本批数据上完全失去判别力，
「不劣化」这个结论**全部由次判据（最深成功步深度）支撑**。
**这不是「反馈提升了漏洞触发率」的证据**，只是「反馈没有让情况变坏、且深度有上升迹象」的证据。
n=5 × 3 案例**不具任何假设检验功效**，仅方向性描述，不得据此做显著性声称。

另有四条边界：**5 类失败枚举只观测到 2 类**（`TIMEOUT=0` 是结构性的，不是「没超时」）；
**跨 rep 的经验积累完全未被测到**（每 rep 独立经验库，刻意如此以保独立性）；
**约束膨胀的有害/无害未测量**（Refiner 只增不剪，本批最长 6 条）；
**prompt 等价性的样本量是 n=1**（范围正确但统计力度弱）。

### 6.4 定长 k=3 实际是「1 次真精炼 + 2 次逐字重复」

3 次反馈请求全是真实 API 调用（缓存命中 0），却只留下 **1 个** `.feedback.txt`；
经验库 3 条记录的约束列表**逐字相同**。规则式精炼器一轮就把该类别的基础提示加完了，
`LinkedHashSet` 去重挡住后续增长，检索到的又是上一轮自己写进去的约束；
而**失败路径不进入 prompt 缓存**，所以重复的两次各付了一次全款。
消融本身仍有效（每次重试都带新的随机数重新 fuzz），但这笔浪费必须披露。

### 6.5 选择偏倚：样本偏向「本文方法不容易见效」的工程

B2 的三判据留下的天然是**小、稳、低断点率**的工程，而这正是 Magneto 原版本来就表现好的区间。
漏斗 84 → 70 → 62 → 18 → 17 → 9 → 5 的三级偏倚中**有两条偏向本文方法的反面**。
已在 `../docs/论文章节草稿-约束投影.md` §6.6 新增的外部效度段落中披露。

### 6.6 其他未达成与测量缺口

- **P1-1.1 四类评分只落地 2 类**；其中「上下文敏感分数（调用耦合度）」在 `main/java` 全树**无实现**，
  且 §七 的 16 项顺延表里**也没有这一条**——既未做也未正式顺延的**悬空项**（朱一丁 12/16 裁定如实标注并排期 1 月）。
- **P1-1.2 阈值 τ 未系统标定**：`ConfigProperty` 中检索 `threshold` 零命中。
- **P1-1.3 三项量化目标一项未达、一项无法判定**：5 案例（非 10—15）；LLM 请求 −36% 但 **fuzz 耗时仅 −4%**（原期望 ≥40%），故 `SPEC2.md` §4 B3 验收标准中「论文草稿 §6 已回填」那条的注解 明确规定**不给「整体提速 X%」的声称**；成功率主判定为证据不足，**既不能主张「不下降」也不能主张「下降」**。
- **P2-2.3 客户端 49，差 1 未达「50+」**；四方独立复现降级为「一方实测 + 两方录制并披露来源」；**图一张未出**（只产出了表与机器可读 JSON）。
- **磁盘峰值是一处测量缺口**：全月无连续监控、各文档里也没有任何 `df -h` 输出被记录在案。
  现报告的 1.53 GB 是「跑后即删之后的残留量」，是峰值的**下界**，上界无法追溯。
  可确定的是从未接近 9 GB——否则 §6 R5 的清理动作会留下记录，而 R5 全月未触发。
- **两处成本台账不完整**：`runs/b3-budget/cost-ledger.csv` 只有 1 条读数（无批末读数）；
  `experiments/dec-feedback/cost-ledger.csv` 末条停在 `reps_done=20` 而批次实为 30 rep。
  B4 Task 11 的 4 次快照运行没有台账。两个口径（首末余额差 ¥1.04 / 逐批合计 ¥1.04）互为交叉核验。
- **`SPEC2.md` §7 承诺的合并台账 `experiments/cost-ledger.csv` 此前从未存在**（`batch_runner.sh` 只写各 workdir），已由 `monthly_ledger.sh` 补生成。
- **`input state node is null` 在 D4 的日志里出现 2,059,456 行**。`experiments/dec-budget/RESULTS.md` §5 报告了这个数字并明示其限度：该计数随空转时长变化、不随臂变化，因此**不能**用作臂间对比的证据。
- **跑批会就地改写版本控制内的 `Magneto/groundtruth/*/pom.xml`**（12 月实测改过 4 个）。当前安全性来自队列排序约定而非设计，**并行化之前必须解决**。
- **B1 批次的 `max-fuzz-time` 配置值是 20000 ms**（低于 60 s 阈值），因全程 `--skip-fuzz` 使告警守卫短路而**结构上不可能触发告警**。此前无任何文档单独披露过这一点，容易被读成漏检；`monthly_ledger.sh` 现在每次都打印这条 NOTE。

## 7. 对 12/31 汇报与中期检查的建议口径

1. **先讲证据规模的跨越，再讲判定。** 从 n=3 案例 / p≈0.55 / 20—40 s（工具自己告警「不具判别力」）到 n=300 / 预注册判据 / 60 s + 600 s 双预算。这是本月最实的进展，且不依赖结论方向。
2. **主动报「证据不足」，并说明它不是「无效」。** 配一句话：D4 把预算放大 10 倍、走通数一格未变，所以问题不在预算也不在样本量，而在终点指标——1 月的第一件事是换终点。这个「排除法」讲出来比藏起来更有说服力。
3. **机制层面的证据可以正面讲**：`<n>` 占位符应答率 35.0% → 30.0% → 10.6%（off → 不注入 → 完整），这是约束注入确实改变了模型行为的直接证据；单步量级上透传步骤 2000 ms → 20 ms、1 次 LLM 请求 → 0 次。
4. **反馈闭环讲「不劣化 + 4 次翻转 + 14 次触发」，并立刻补上 walked 全 0 的披露。** 别等人问。
5. **49 个客户端就说 49**，别写「50+」或「规模超额达成」——评审项 I18 已经就这个纠正过一次。
6. **三方 baseline 一律说「录制结果、本文未独立复现」**。这条披露已前置到论文第 2 章 §2.2，并由 `scripts/validate_dataset.py` 机械校验其在场。
7. **治理成果值得单独一页**：702 rep / 24.3 h / ¥1.04 / 0 stale jar / 0 告警，且四个数字都能用 `bash scripts/monthly_ledger.sh` 当场重算。这比任何形容词都能说明实验是可复核的。
8. **中期检查的 PPT 由本人完成**（本会话范围不含 PPT）。可直接粘贴的素材：`bash scripts/demo_midterm.sh` 一条命令 2 分半跑完 off vs full 对照，输出的对照表已按显示宽度对齐、最后一列直接印数据来源；预期输出见 `docs/demo-midterm-expected.md`。**建议把 demo 的耗时方差警示一起放进 PPT**——现场只放一张「full 更快」的表，下一次演示就可能被自己的表反驳。

## 8. 复核方式

```bash
cd ASE2024-Magneto
bash scripts/monthly_ledger.sh                # §3 最后一行的四个数字（需先 source 凭证）
bash scripts/tests/test_b5_acceptance.sh      # B5 六条验收标准的机械核验
bash scripts/tests/run_all.sh                 # 26 个脚本测试
bash scripts/tests/test_b4_acceptance.sh      # B4 十一条验收标准（60 项）
bash scripts/demo_midterm.sh --dry-run        # demo 的前置检查与将执行的命令（不启动 JVM）
python3 scripts/count_words.py docs/论文第2章-相关工作.md
node scripts/validate-katex.js docs/论文第2章-相关工作.md
cd Magneto && mvn -o -pl magneto-engine test  # 271 tests / 0 failures（约 3 min，勿在批次期跑）
```
