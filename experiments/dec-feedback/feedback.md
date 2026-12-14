## B4 反馈闭环消融（k=0 vs k=3）

证据根 `experiments/dec-feedback`｜矩阵 `experiments/dec-feedback.json`｜案例 3 个｜每格 5 轮｜臂 fb-k0 / fb-k3

### 判定

**判定：** 翻转 4/14 次（详见逐案例表）

**不劣化判定：** 不劣化（fb-k0 → fb-k3，判据 `success_step == chain_len − 1`，与 budget_analysis / cmh_analysis 同源）

⚠️ **走通判据在本批数据上失去判别力**：所有可比案例的两臂走通比例都是 0.00——没有任何一条链达到 `success_step == chain_len − 1`。因此上面的判定完全由次判据（`success_step` 深度均值）支撑，读者不应把它理解成走通率上的结论。深度逐案例对照见下表。

### ① 触发次数与 ② 翻转次数（验收第 9 条）

- 触发总数：**14**（= 各 rep `feedback-trigger-count.txt` 行数之和）
- 翻转总数：**4**（= 第 5 列为 `true` 的行数之和，即从失败翻成成功）

### 按 FailureCategory 的触发分布

5 类**全部**列出。计数为 0 的类别是「本次没观测到」，不是「没统计」——
只给触发总数会把这个差距藏起来。其中 TIMEOUT 结构上就近乎不可达：
`validateInvokeResult` 把「已到达 + 输入合法 + 超时」判成**成功**，闭环不会启动；
且 `FuzzRunner.TIME_OUT` 为 90000 ms，大于 60 s 的步预算。

| 类别 | 触发数 | 其中翻转 |
|---|---|---|
| COMPILE_ERROR | 0 | 0 |
| RUNTIME_EXCEPTION | 0 | 0 |
| TARGET_UNREACHED | 13 | 3 |
| TIMEOUT | 0 | 0 |
| REACHED_NOT_TRIGGERED | 1 | 1 |

### ③ 剔除反馈调用后的两臂 LLM 对比（验收第 9 条）

| 臂 | reps | llm-calls 均值 | SD | feedback-llm-calls 均值 | 缓存命中均值 |
|---|---|---|---|---|---|
| fb-k0 | 15 | 1.27 | 0.46 | 0.00 | 0.00 |
| fb-k3 | 15 | 1.40 | 0.51 | 2.33 | 0.07 |

两臂对比用的是 `llm-calls.txt`（**已剔除**反馈调用），不是两个计数器之和：k=3 臂的反馈调用是机制本身的成本，把它算进基线侧会让「反馈有没有让常规请求变多」这个问题被算式自己回答掉。

### 逐案例逐臂明细

| 案例 | 臂 | k | 触发 | 翻转 | llm-calls 均值 | 反馈 llm 均值 | 走通 | 走通比例 | success_step 均值 |
|---|---|---|---|---|---|---|---|---|---|
| OmegaTester__CVE-2020-13973 | fb-k0 | 0 | 0 | 0 | 1.00 | 0.00 | 0 | 0.00 | 1.60 |
| OmegaTester__CVE-2020-13973 | fb-k3 | 3 | 2 | 2 | 1.00 | 0.60 | 0 | 0.00 | 2.00 |
| RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 | fb-k0 | 0 | 0 | 0 | 1.80 | 0.00 | 0 | 0.00 | 0.80 |
| RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408 | fb-k3 | 3 | 6 | 1 | 2.00 | 3.20 | 0 | 0.00 | 1.00 |
| elasticsearch-maven-plugin__CVE-2018-1002201 | fb-k0 | 0 | 0 | 0 | 1.00 | 0.00 | 0 | 0.00 | 1.00 |
| elasticsearch-maven-plugin__CVE-2018-1002201 | fb-k3 | 3 | 6 | 1 | 1.20 | 3.20 | 0 | 0.00 | 1.20 |

### 免责注记

- 本报告不做显著性检验，也不给出 p 值或区间估计。理由：30 个 rep 分到 3 个案例、RNG 未播种（SPEC2 §1 把播种列为非目标），同一案例的两臂不是真正的配对样本，n=5 的逐案例比较也不具备区分「效应不存在」与「测量是噪声」的功效。B3 的 D4 已用 df=2 的 795,878 ms 区间宽度演示过这类检验的算术后果。因此这里只报三态的不劣化判定（不劣化 / 劣化 / 无法判定）与逐案例的原始分布。
- 缓存命中的请求不计入任何一个计数器：GPTSolver 命中 QUERY_RECORD_MAP 时直接返回，不发真实 API 请求，故 llm-calls.txt 与 feedback-llm-calls.txt 记的都是**真实请求数**，两者互斥、之和等于该 rep 的真实请求总数。命中数单列在 cache_hits 一栏，因为它影响成本却不影响请求计数，混进去会让两臂的成本对比失真（阶段 A bug #7）。
