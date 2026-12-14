# B4 反馈闭环消融（dec-feedback）证据目录

对应 SPEC2 §4 B4（12/17—12/22）与计划 D5。设计记录在 [`../dec-feedback.json`](../dec-feedback.json)，
结论与主张边界在 [`RESULTS.md`](RESULTS.md)。

**本目录只放一个批次的产物。** 这不是整洁癖：`batch_runner.sh` 收尾的批级 jar 一致性校验
（`verify_batch_jar`）会 `find "$WORKDIR" -name jar-sha256.txt` 扫遍整个目录——它必须这么做，
因为聚合脚本只吃一个 `--mode-dir`，而两臂分属不同 `mode_dir`，跨臂永远比不到，
11 月的事故正是跨臂的。代价是：把别的运行放进同一个 workdir，它们的 `jar-sha256.txt`
也会被扫进来，只要有一份用的是别的 jar，整批就会被判「不可用于跨臂比较」。
B4 的 Task 11 快照起初就放在这里，触发过这个假警报，现已搬到
[`../dec-feedback-snapshot/`](../dec-feedback-snapshot/)。

## 批次溯源

- jar sha256: `fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99`（全批 30 rep 唯一值）
- git head: `f25ed96e6328cc2642653f7da58f740381c3d027`
- 冻结副本: `frozen.jar`（64 MB，**已 gitignore**，sha256 记在 `MANIFEST`）
- 状态: `ok` 30 / `timeout` 0 / `oom` 0 / `failed` 0；墙钟合计 1.80 h；LLM 花费约 ¥0.07

## 实验设计

- 案例数: **3**（来源 [`dataset/feedback3.txt`](../../dataset/feedback3.txt)，与 D4 的 `budget3.txt` 同一批）
- 臂: **fb-k0**（`--feedback-retries 0`）/ **fb-k3**（`--feedback-retries 3`）
- 每对每臂轮数: **5**　总轮数: **30**
- `fuzz_time` **60000 ms**、`chains` **1**、`retry` **1**、硬 timeout **2700 s**
  —— 与 D3/D4 **逐参数一致**，使 `fb-k0` 臂可与 D3 的 `full` 臂直接对照
- 完整参数矩阵: [`../dec-feedback.json`](../dec-feedback.json)

**为什么是这 3 个案例（评审必问）**：闭环只在断点步骤**失败**时才触发。B2 的
`base-starter__CVE-2022-45688` 与 `bean-query__CVE-2019-10086` 在两臂都是 **100% 走通**
（天花板），拿它们做消融得到的必然是「机制未生效」——那是案例选错，不是闭环无效。
D4 的数据给出了正向依据：`elasticsearch` 的 `full` 臂在两个预算下 **22/22 轮钉在 `ss=1`**，
`RuoYi` 两臂全部 `L=3/ss=1`。这三个案例的断点步骤会真实失败，触发计数才可能 ≥1。
**代价是选择有偏**：结论不能外推到本来就能走通的案例（见 `RESULTS.md` §7）。
另外，计划里「OmegaTester 每轮每个断点步骤都必然失败」的说法**未被数据支持**——
它的 5 个 `fb-k3` rep 里有 3 个断点步骤第一次就成功、闭环合法未启动。

## 内容

| 文件 | 说明 |
|---|---|
| `MANIFEST` | **batch_runner 的状态文件**：`jar_sha256` / `source_jar_sha256` / `source_jar_path` / `frozen_jar` / `git_head` / `frozen_at`。续跑时靠它校验源 jar 未被 `mvn package` 重建。**不要**把别的证据写进这个文件——键名不匹配会让续跑校验的三个键全取空，从而静默关掉那道守卫 |
| `status.tsv` | 逐 rep 的 `rep_id / status / exit_code / seconds` |
| `batch.log` | 批次时间线与收尾校验输出 |
| `cost-ledger.csv` | 烧钱闸门台账（余额读数与阈值） |
| `feedback.json` | `feedback_analysis.py` 的机器可读输出：逐 (案例, 臂) 的触发数 / 翻转数 / 5 类分布 / 三个计数 / `success_step` 分布 / 三态不劣化判定 |
| `feedback.md` | 同上的 Markdown 片段，**原样拼进** `RESULTS.md` §4（禁手抄数字） |
| `tree/<pair>/<arm>/summary.json` | 该臂的聚合指标（`per_rep` 各 5 条） |
| `tree/<pair>/<arm>/steps.csv` | 步骤级明细，含 B4 新增的 `feedback_triggered` / `feedback_retries` / `feedback_category` 三列 |
| `tree/<pair>/<arm>/chains.csv` | 链级明细（`chain_len` / `success_step`，走通判据的输入） |
| `tree/<pair>/<arm>/rep<k>/output/feedback-trigger-count.txt` | 五列 TSV 触发日志：`caseId  step  category  retries  flipped`。**仅 `fb-k3` 且该 rep 确实触发过时存在** |
| `tree/<pair>/<arm>/rep<k>/output/experience-store.jsonl` | 每轮重试一条经验记录（`case_id` / `step` / `category` / `score` / `constraints` / `outcome`） |
| `tree/<pair>/<arm>/rep<k>/output/{llm-calls,feedback-llm-calls,feedback-cache-hits}.txt` | 两个**互斥**的真实请求计数器 + 缓存命中数 |
| `tree/<pair>/<arm>/rep<k>/output/projection-steps.jsonl` | 逐步骤埋点原始 JSONL |
| `tree/<pair>/<arm>/rep<k>/{exit-status,jar-sha256.txt,git-head.txt,application.properties}` | 逐 rep 溯源。**`application.properties` 是「这个 rep 跑的什么配置」的唯一权威记录** |

## 入库范围

**入库**：上表全部文件（432 个，约 1.1 MB），含 rep 级 `output/` 下的计数文件、触发日志、
经验库与逐步骤埋点——它们是验收第 7/8/9 条的一手证据，不入库就等于报告里的数字无法复核。

**不入库**：`run.log.gz`（30 份，>1 MB/份）、`frozen.jar`（64 MB）、以及 6 类大体积静态分析
中间产物（`projection.json` / `puring-method-call-chain.json` / `method-call-chain.json` /
`report.html` / `gpt-cache.json` / `dependency-chain.json`）。

⚠️ 仓库根的 `.gitignore` 有一条**全局** `output/` 规则，`git add <目录>` 会**静默跳过**它——
不报错、提交看起来成功、证据却不在库里。B4 的 Task 11 提交（`2f25f3d3`）就这样丢过一次
全部 rep 级证据，直到 `ac9b4595` 才补上。现在 `.gitignore` 里对本目录与
`dec-feedback-snapshot/` 有窄范围反向排除，并把大文件挡回去。**提交证据后必须正向核验
目标文件确实在提交里**（`git show --name-only` 按文件名点数），只核"不该进的没进"是不够的。

## 复核方式

```bash
# 重新聚合（严格模式，不带 --allow-partial-reps）
for arm in fb-k0 fb-k3; do for p in $(cat dataset/feedback3.txt); do
  python3 scripts/aggregate_projection_results.py \
    --mode-dir "experiments/dec-feedback/tree/$p/$arm" --mode "$arm" --reps 5
done; done

# 重新出分析（RESULTS.md §4 就是它的输出原样拼入）
python3 scripts/feedback_analysis.py --evidence experiments/dec-feedback \
  --arms fb-k0,fb-k3 --reps 5 --expect-cases 3 \
  --out experiments/dec-feedback/feedback.json --md experiments/dec-feedback/feedback.md
```

要重跑某个 rep：用 `MANIFEST` 里的 jar sha256 与 git head 检出，
`bash scripts/run_projection_experiment.sh --jar <frozen.jar> …`，参数照 `application.properties`。

> **n=5 × 3 案例不具任何假设检验功效，仅方向性描述**，不得据此做显著性声称。
> 走通判据在本批数据上**失去判别力**（两臂 `walked` 均为 0），
> 「不劣化」这个结论完全由 `success_step` 深度这一次判据支撑——详见 `RESULTS.md` §5。
