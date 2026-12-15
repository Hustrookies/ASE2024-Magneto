# B5 中期材料与收尾 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把阶段 B（B0—B4）已经产出的证据，转成中期检查能用的一套材料——一条命令跑完的 demo、一份逐项对账的进度报告、一章可投稿口径的相关工作、一份 P2 自查表、一份 1 月清单——并让「全月总账」的四个数字由命令而不是由记忆给出。

**Architecture:** B5 不新增任何机制代码，只新增**两个工具**（字数计数器、demo 脚本）和**六份文档**。核心纪律沿用 B4：每一个写进文档的数字都必须有一条能重跑的命令支撑，因此验收检查（`scripts/tests/test_b5_acceptance.sh`）**先于**文档写出来、先红后绿；文档里凡是从证据文件转录的数字，一律标注来源路径，禁止手抄。三份 `../dec26/` 文档在 git 仓库之外（`/root/workspace/bishe` 不是仓库），验收脚本按绝对路径检查其存在与内容，不试图提交它们。

**Tech Stack:** bash（demo 脚本 + 验收测试骨架，沿用 `scripts/tests/*.sh` 的 `p/f/n` 计数惯例）、Python 3 stdlib（字数计数器）、Node + katex（已有的 `scripts/validate-katex.js`）、Markdown（全部文档）。

**Spec:** `/root/workspace/bishe/ASE2024-Magneto/SPEC2.md` —— §1（非目标，1 月清单的输入）、§4 B5（6 条验收标准）、§7（交付物清单）。上游计划：`/root/workspace/bishe/dec26/12月任务清单与实现方案.md` —— §0.3（三项基线决定）、§二 D7/D8/D9（子任务与验收指标）、§六（12/31 验收清单）、§七（顺延至 1 月，16 项）、§九（评审修订记录）、§附（与 P2 原验收标志的对照）。P1/P2 的原始定义在 `/root/workspace/bishe/docs/进展与论文计划.md` L93—115。计划与 SPEC2 冲突时以 SPEC2 为准。

## Global Constraints

以下每条都来自 SPEC2 或上游计划，逐字取值；每个任务的要求都隐含包含本节。

- 分支 `projection`；B5 基线 commit **`a4cfd2f1`**（B4 收尾）。**永远新建 commit，不 amend。**
- **本会话范围：代码理解、代码规划与编写、报告生成——不含 PPT。** D7-b（中期 PPT，15—20 页）由**朱一丁本人**完成；本计划只负责把素材与可直接粘贴的图表备齐，**不产出任何 `.pptx`**。
- **密钥铁律**：DeepSeek key 只存在于 `/root/.magneto/gpt.env`（chmod 600，仓库外），经 `MAGNETO_GPT_TOKEN` / `MAGNETO_GPT_ENDPOINT` / `MAGNETO_GPT_MODEL` 注入。任何新增脚本、文档、预期输出片段都**不得**含密钥或 endpoint 明文。`demo_midterm.sh` 必须能在没有凭证时**明确报错并退出非零**，而不是跑出一个看起来成功的空对照。
- **`/tmp` 是 1.8 GB tmpfs，占用计入内存**（12/15 曾因写满导致 Bash 工具整体失效）。demo 与任何中间产物一律落在仓库内的 `runs/` 下，**不得**写 `/tmp`。
- **磁盘**：demo 单臂产物约 63 MB（`.dummy/rt.jar` 占大头），跑完必须经 `scripts/clean_run_dir.sh` 清理或直接删除；R5 的阈值是峰值 >9 GB 即清理、>12 GB 暂停。
- **批次窗口与开发窗口互斥**（§0.6 / §3.6）：demo 会跑 JVM，执行前必须确认没有 `batch_runner.sh` 在跑。B5 期间不安排任何批次。
- **措辞纪律**（沿用 B3/B4，是本项目最反复踩的坑）：
  - B3 注入消融的判定是 **`证据不足`**（§5.2 第四类，唯一算未达标的一类），**不得**写成「阴性」或「无显著效应」，也**不得**写成有正向效应。
  - B4 的判定是 **`不劣化`**，且**必须连带披露** 30 条链 `walked` 全为 0、走通判据失去判别力、结论完全由 `success_step` 深度这一次判据支撑。**这不是「反馈提升了漏洞触发率」的证据。**
  - 无检验支撑时**禁用**方向性措辞：「显著优于」「显著劣于」「显著提升」「显著下降」。
  - 阴性/不确定结果如实报告、不包装——这是 SPEC2 §5.2 与 R7 明确要求的写法。
- **三方 baseline 数据一律为录制结果，本文不做独立复现**（§0.3 决定三）。论文表述固定为「Magneto 作者复现并随仓库发布的录制结果，本文未独立复现」。这条不写清楚是学术诚信问题。
- **数据集规模口径**：32 个漏洞（达成，>20）× **49 个客户端（差 1 未达 P2 要求的 50）** × 84 个 (客户端, 漏洞) 对。49 这个差 1 的事实**必须明示**，不得写成「50+」或「规模超额达成」（上游计划评审 I18 已就此纠正过一次）。
- **B4 的约束条数口径**（评审裁定，须向读者主动说明）：验收第 2 条的「单次输出 ≤5 条」指 `ConstraintRefiner` 单次**新增**的条数；「只增不剪」要求旧约束保留，所以合并后总长**可以 >5**（实测最长 6 条）。若按「合并后总长 ≤5」来读，本实现不达标——这个歧义必须写在报告里，不能等评审来问。
- **字数口径**（本计划定义，Task 1 实现）：论文字数 = **CJK 字符数 + 连续拉丁字母/数字串的个数**（即英文按词计），**排除** Markdown 语法标记、围栏代码块、以及「参考文献」小节。底线 3000、达成 4000、2.1—2.3 三节合计 ≥2000，全部按此口径机械判定。
- **第 2 章位置**：`docs/论文第2章-相关工作.md`（**仓库内**，与 `../docs/论文章节草稿-约束投影.md` 不同目录——后者在仓库外，SPEC2 §7 用 `../` 前缀区分）。KaTeX 校验用 `node scripts/validate-katex.js`，**0 失败**。
- **引用来源**：`/root/workspace/bishe/docs/论文摘要汇总.md`（18 篇，含 arXiv ID / 标题 / 作者 / 机构 / 时间 / 实验结果）+ 三个 baseline（Magneto ASE'24、Vesta ICSE'24、Mimicry/Transfer ISSTA'22）。**≥12 篇**。⚠️ 其中 8 篇（VFArchē、Java 跨版本评估、LiveFuzz、PoC-Adapt、PAGENT、FIKA、PoVSmith、ATTAIN、DIG、Refploit）的摘要汇总里作者字段是「（从PDF提取）」、无会议信息——**不得凭空补全**；查得到就填并记来源，查不到就在参考文献里标「作者信息未获取」并在章末说明。
- **`../dec26/` 三份文档不在版本控制内**（`/root/workspace/bishe` 不是 git 仓库）。它们是朱一丁自己的论文工作区，刻意放在工具仓库外。验收脚本按绝对路径检查，**不得**试图 `git add`。
- **两条前序验收标准至今未达标，B5 只负责披露、不负责追认**：B2 第 3 条（`exit-status=0` 的 rep 实得 **102/108** < 要求的 103，`SPEC2.md` L307 仍是 `[ ]`）与 B3 第 1 条（PREREG 的 `git log -1` 时间戳晚于首个 rep 约 **49.4 h**，L334 仍是 `[ ]`）。**不得**在 B5 的任何文档里把它们写成已达标，也不得为了让报告好看而去勾那两个框。
- **P1/P2 的状态判定以下列为准**（12/16 逐条核实，不得因为「口径调整过」而上调）：1.1 **部分**（4 类评分只落地 2 类；上下文敏感分数既未实现也未正式顺延）、1.2 **部分**（流水线完整、阈值 τ 未系统标定）、1.3 **部分**（5 案例而非 10—15；fuzz 耗时 −4% 而非 ≥40%；成功率判定为 `证据不足`，不可主张「不下降」）、1.4 **完成（口径已调整）**、1.5 **完成**（Task 3 交付后）、2.1 **达成**、2.2 **部分**、2.3 **部分**、2.4 **达成**。
- 提交纪律：每个任务结尾按本计划的 commit 步骤提交；提交证据类文件后必须**正向**核验目标文件确实在提交里（`git show --name-only` 按文件名点数）——`.gitignore` 的全局 `output/` 规则会静默吞掉 `git add <目录>`（B4 已因此丢过一次全部证据）。

## Review Focus

SPEC2 §4 B5 只写了六条交付标准，没写这六份材料会在什么条件下被使用。以下 5 类是本计划各任务的测试**没有**天然覆盖、而一个正常使用这些材料的人最可能被咬到的，按可能性排序。每一行都已把对应测试加进拥有该代码的任务。

1. **没有 LLM 凭证时 demo 必须失败得响亮。** `demo_midterm.sh` 会被拿到中期检查现场、可能在另一台机器上跑。若凭证缺失时它仍然「跑完」并打印一张两臂全 0 的对照表，现场就会展示一个空结果而没人知道为什么——这正是 B0—B4 反复出现的「负向断言空过」形态。→ 测试加在 Task 2：清空环境变量后脚本必须退出非零且 stderr 点名 `MAGNETO_GPT_TOKEN`。
2. **demo 超时必须被脚本自己发现，而不是被 stopwatch 发现。** 「≤5 min」是硬验收标准，但单次运行时长受断点步骤是否烧满预算支配（阶段 A 实测：validator 有个别断点步骤独占总时长 80%），方差极大。靠人掐表等于每次演示都赌一次。→ 测试加在 Task 2：脚本自计时长并对 `--budget` 打印 `VERDICT=PASS|FAIL`，超预算时退出非零。
3. **字数统计口径不一致会让「≥3000 字」变成一句无法复核的话。** 中文字数可以按字符、按词、含不含标点、含不含参考文献——四种口径能差出 30%。若报告声称 4200 字而评审用另一种口径数出 2800，整份材料的可信度一起受损。→ 测试加在 Task 1：口径写进脚本 docstring，并对一个已知构成的 fixture 断言精确值。
4. **进度报告里最容易被漏掉的是「未做项」与「未达标项」。** 一份逐项打勾的报告，读者只看得到勾。本阶段核实出的未完成清单有 **8 项**：P1-1.1 只落地 2/4 类评分（其中**上下文敏感分数既未实现也未正式顺延**）、P1-1.2 的阈值 τ 未系统标定、P1-1.3 三项量化目标一项未达一项无法判定、P2-2.2 的自主编排顺延、P2-2.3 的第 50 个客户端差 1、B2 验收第 3 条 102/108、B3 验收第 1 条 PREREG 时序、B3 主判定 `证据不足`。漏写任何一项就等于把「未完成」伪装成「完成」。→ 测试加在 Task 4：逐项**正向**断言这 8 项的关键词在场，断言报告出现「未做」或「部分」字样（不用负向 grep——免责句会自触发），再把所有 `证据：` 路径逐个 `[ -e ]`。
5. **1 月清单若只抄上游计划的顺延表，就会漏掉 B0—B4 执行期间新产生的顺延项。** §七 的 16 项是 12/7 写的；此后新账至少 6 条：B3/B4 共同暴露的**测量端点失效**（走通判据恒 0）、B4 的「定长 k=3 退化成 1 次真精炼 + 2 次逐字重复」与其缺失的失败路径 prompt 缓存、B3 的预注册修正案落盘约定、`groundtruth/*/pom.xml` 就地改写（并行化前必须隔离）、P1-1.1 的上下文敏感分数悬空项、以及承诺却从未存在的 `experiments/cost-ledger.csv`。清单不完整，1 月就会重新踩一遍。→ 测试加在 Task 5：断言清单同时包含 §七 的条目数下限**和**这 6 条新增项的关键词。

---

### Task 1: 论文字数计数器

**Files:**
- Create: `scripts/count_words.py`
- Test: `scripts/tests/test_count_words.sh`

**Interfaces:**
- Consumes: 无（本阶段第一个任务）。
- Produces: `python3 scripts/count_words.py [--section 2.1-2.3] <markdown 文件>`，stdout 打印 `total <n>`、`cjk <n>`、`latin_words <n>`、`sections <n>`；带 `--section A-B` 时只统计 `## A` 到 `## B`（不含）之间的正文并打印 `range_total <n>`。退出码 0 = 正常，2 = 参数/文件错误。Task 3 与 Task 7 的验收都调用它。

- [ ] **Step 1: 写失败测试 `scripts/tests/test_count_words.sh`**

沿用 `scripts/tests/` 既有骨架（`p/f/n` 计数、末尾 `run_all.sh` 汇总、`set -uo pipefail`）。至少覆盖：

```bash
# fixture：3 个中文字 + 2 个英文词 + 1 个代码块（不计）+ 1 个参考文献节（不计）
mkfixture() {
  cat > "$1" <<'EOF'
# 标题不计入正文
## 2.1 节
约束投影是关键节点识别的基础。
Constraint projection matters.
```java
int x = 1; // 代码块内的中英文都不计
```
## 2.6 小结
三个 gap。
## 参考文献
[1] VULEUT. 这一节的字全部不计。
EOF
}
```
断言：`total` 等于「CJK 字符数 + 拉丁词数」的**手算精确值**（写测试时先手算，把数字硬编码进断言）；围栏代码块内的 `int`/`x`/中英文**不计**；`## 参考文献` 之后的内容**不计**；Markdown 标记（`#`、`*`、`` ` ``、`[`、`]`）不计；`--section 2.1-2.6` 的 `range_total` 小于 `total`；文件不存在时退出码 2 且 stderr 非空。

- [ ] **Step 2: 跑测试确认 RED**

Run: `bash scripts/tests/test_count_words.sh`
Expected: FAIL —— `count_words.py` 不存在，脚本应以「找不到被测脚本」的前置失败退出（**不得**因为命令不存在而让断言静默通过；B4 有 3 次这种空过）。

- [ ] **Step 3: 实现 `scripts/count_words.py`**

Python 3 stdlib。口径按 Global Constraints：
- 逐行扫描；维护「是否在围栏代码块内」与「是否已进入参考文献节」两个状态。
- 正文行先剥掉 Markdown 语法：标题前导 `#`、粗斜体 `*`/`_`、行内代码 `` ` ``、链接保留其**显示文本**（`[文本](url)` → `文本`，url 不计）、表格分隔行（`|---|`）整行丢弃、表格竖线不计。
- CJK 计数：`unicodedata` 或码位区间判定 `一-鿿` / `㐀-䶿` / `぀-ヿ`，逐字符计。
- 拉丁词计数：`re.findall(r'[A-Za-z0-9][A-Za-z0-9\.\-_]*', line)` 的长度（`arXiv:2409.16701` 算 1 词）。
- `--section A-B`：从 `^## A` 行开始，到 `^## B` 行之前结束；小节标题行本身的文字**计入**（它是正文的一部分）。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `bash scripts/tests/test_count_words.sh && bash scripts/tests/run_all.sh`
Expected: 新测试全绿；`run_all.sh` 报告的文件数比 B4 结束时（23）多 1，失败 0。

- [ ] **Step 5: 提交**

```bash
git add scripts/count_words.py scripts/tests/test_count_words.sh
git commit -m "feat(B5): count thesis words by a stated rule, so '3000 字' is checkable"
git show --name-only --format= HEAD | grep -c 'count_words' # 期望 2
```

---

### Task 2: `scripts/demo_midterm.sh`（D7-c）

**Files:**
- Create: `scripts/demo_midterm.sh`
- Create: `scripts/tests/test_demo_midterm.sh`
- Create: `docs/demo-midterm-expected.md`（预期输出片段，**从真实运行转录**，禁手写）

**Interfaces:**
- Consumes: `scripts/run_projection_experiment.sh`（`--project/--cve/--mode/--out/--reps/--first-rep/--fuzz-time/--chains/--jar`）、`scripts/aggregate_projection_results.py`（由前者调用，产出 `<out>/<mode>/steps.csv` 与 `summary.json`）、`scripts/clean_run_dir.sh`。
- Produces: 一条命令 `bash scripts/demo_midterm.sh`，退出码 0 = 两臂都跑完且在预算内；打印的最后三行固定为 `ELAPSED=<n>s`、`BUDGET=<n>s`、`VERDICT=PASS|FAIL`。Task 7 的验收脚本调用它做 `--help` 与「无凭证」两个快检查，**不**在验收里重跑 5 分钟。

**已实测的前置数据（12/16 探针，`--skip-fuzz --chains 1`，jar `fd3dfa0f…`）：** `off` 臂静态 **55 s**、`full` 臂静态 **51 s**；`Magneto/groundtruth/` 在 CVE-2019-10086 上**未被改写**（与 CVE-2018-1002201 的 zt-zip pom 改写不同）。案例 `commons-validator__CVE-2019-10086` 在 `dataset/dataset_v1.csv` 里是 `build_status=ok` / `chain_stability=stable`，属「合格但未被选中」的 44 对之一；阶段 A 实测其断点率 **71%**、LLM 请求 **4.20 → 3.40（−19%）**、透传步骤 **2000 ms → 20 ms**——对照可见性足够。

- [ ] **Step 1: 写失败测试 `scripts/tests/test_demo_midterm.sh`**

测试**不得**真跑 5 分钟的 fuzz。用一个假的 `--jar`（一个只打印固定行就退出的 shell 脚本冒充 jar 不可行——`java -jar` 会拒绝；改用 `--dry-run`）：`demo_midterm.sh --dry-run` 只打印它**将要**执行的两条 `run_projection_experiment.sh` 命令行与后续步骤，不启动 JVM。断言：

| # | 断言 |
|---|---|
| T-D1 | 脚本存在且可执行（前置失败 `exit 1`，不得静默通过） |
| T-D2 | `--help` 退出 0 且含 `--fuzz-time`、`--budget`、`--dry-run`、`--keep` 四个选项名 |
| T-D3 | `--dry-run` 打印的两条命令里，`--mode` 分别是 `off` 和 `full`（顺序：off 在前） |
| T-D4 | `--dry-run` 的两条命令都含 `--chains 1`、`--reps 1`、以及**绝对路径**的 `--project` / `--out` / `--jar`（12/16 探针实测：相对路径会让 JVM 报 `the input project directory must be exist`，因为 JVM 的 cwd 是 rep 目录） |
| T-D5 | `--dry-run` 默认案例是 `commons-validator` + `CVE-2019-10086` |
| T-D6 | 默认 `--fuzz-time` 是 `60000`；显式传 `--fuzz-time 20000` 时命令行随之改变 |
| T-D7 | **无凭证时失败得响亮**：`env -u MAGNETO_GPT_TOKEN bash demo_midterm.sh --dry-run` 退出非零，stderr 含 `MAGNETO_GPT_TOKEN`（Review Focus 1） |
| T-D8 | `--budget` 非法值（`0`、`abc`、负数）退出 2 且 stderr 点名 `--budget` |
| T-D9 | `--dry-run` 输出含 `ELAPSED=`/`BUDGET=`/`VERDICT=` 三行的**格式说明**（真实计时只在非 dry-run 下发生） |
| T-D10 | `--dry-run` 输出含 `clean_run_dir.sh`（跑后即删是默认行为，`--keep` 才跳过） |
| T-D11 | `--dry-run` 输出含 groundtruth 复原步骤（`git checkout -- Magneto/groundtruth` 或等价的「若被改写则复原并打印」） |
| T-D12 | 脚本文件内**不含**任何形如 `sk-` 的密钥前缀，也不含 endpoint 主机名（密钥铁律） |

- [ ] **Step 2: 跑测试确认 RED**

Run: `bash scripts/tests/test_demo_midterm.sh`
Expected: 前置失败退出 1（脚本不存在）。

- [ ] **Step 3: 实现 `scripts/demo_midterm.sh`**

结构（不写完整脚本体，只钉住决策）：
- `set -uo pipefail`（**不用 `-e`**：需要在失败时仍然打印计时与复原 groundtruth）。
- 默认值：`CASE_PROJECT=Evaluation_Data/client-apps/commons-validator`、`CVE=CVE-2019-10086`、`FUZZ_TIME=60000`、`CHAINS=1`、`BUDGET=300`、`WORKDIR=runs/demo-midterm`、`JAR=runs/b4-feedback/frozen-current.jar`（B4 冻结副本，sha256 `fd3dfa0f…`；**不重新构建**）。全部路径在使用前转成绝对路径。
- 前置检查（任一失败即退出非零并说明原因）：jar 文件存在且 sha256 与 `fd3dfa0f…` 一致（不一致就打印实测值并拒绝跑——「无 stale jar」是全月总账的一条）；`MAGNETO_GPT_TOKEN` 非空；没有 `batch_runner.sh` 进程在跑（`pgrep -f batch_runner.sh`）；磁盘可用 ≥2 GB。
- `trap` 在 EXIT 上做两件事：`git status --short Magneto/groundtruth` 非空则打印差异并 `git checkout --` 复原；非 `--keep` 则 `bash scripts/clean_run_dir.sh "$WORKDIR"` 后再 `rm -rf "$WORKDIR"`。
- 主体：记 `START=$(date +%s)`，依次跑 `off`、`full`（各自 `--reps 1 --first-rep 1`），再打印对照表。
- 对照表：从两个 `steps.csv` 用 python3 内联脚本提取并**并排**打印四行——链数、断点步骤数 / 总步骤数、`llm_calls` 合计、`success_step_index`；再从两个 `summary.json` 取 `analysisTime` / `fuzzChainTime`。列名固定，便于粘贴进 PPT。
- 收尾三行：`ELAPSED=<n>s` / `BUDGET=<n>s` / `VERDICT=PASS|FAIL`；`FAIL` 时退出码 1。
- **预算决策规则（本步骤必须执行，不得跳过）**：Step 5 真跑一次。若 `ELAPSED ≤ 300`，默认值保持 `60000` 不变。若 `> 300`，把默认 `FUZZ_TIME` 降到 **40000**（与 11 月 validator 的既有配置一致，因此可与阶段 A 的记录直接对照），并在脚本头部注释与 `docs/demo-midterm-expected.md` 里写明：这会触发 `run_projection_experiment.sh:177` 的短预算告警，**告警针对的是统计判别力，demo 不做统计声称**；全月所有批次一律用 60000，demo 是唯一的例外，理由记为一条 `Ruling:`。
- `--dry-run`：把上述所有前置检查真跑一遍（凭证、jar sha、批次互斥、磁盘），然后打印将要执行的命令与步骤名，**不**启动 JVM，`ELAPSED=0`、`VERDICT=DRY_RUN`。

- [ ] **Step 4: 跑测试确认 GREEN**

Run: `bash scripts/tests/test_demo_midterm.sh`
Expected: T-D1…T-D12 全绿。

- [ ] **Step 5: 真跑一次并记录**

```bash
set -a && . /root/.magneto/gpt.env && set +a
bash scripts/demo_midterm.sh --keep 2>&1 | tee /tmp/demo-run.txt   # ⚠️ tee 的目标是 /tmp 里的小文本，合规
tail -20 /tmp/demo-run.txt
```
Expected: `VERDICT=PASS`，`ELAPSED` ≤ 300；对照表里 `full` 臂的 `llm_calls` 合计**小于** `off` 臂（阶段 A 记录为 4.20 → 3.40）。若 `ELAPSED > 300`，执行 Step 3 的预算决策规则后重跑。
记录：把真实的 `ELAPSED`、两臂 LLM 请求数、断点步骤数写进 ledger；跑完 `rm -rf runs/demo-midterm /tmp/demo-run.txt` 并 `df -h .` 确认可用空间回到跑前水平。

- [ ] **Step 6: 写 `docs/demo-midterm-expected.md`**

内容**必须从 Step 5 的真实输出转录**（`sed`/`awk` 截取，不手打数字）：①一段「这是什么 / 看什么」的说明（≤10 行）；②完整的对照表输出；③收尾三行；④「现场演示须知」——需要 `/root/.magneto/gpt.env`、需要约 4 分钟、会产生约 126 MB 中间产物并自动清理、jar 是冻结副本不会重建；⑤若 Step 5 触发了预算降级，此处写明降级理由与告警原文。

- [ ] **Step 7: 提交**

```bash
git add scripts/demo_midterm.sh scripts/tests/test_demo_midterm.sh docs/demo-midterm-expected.md
git commit -m "feat(B5): one command reproduces the validator off-vs-full contrast inside five minutes"
git show --name-only --format= HEAD | grep -c 'demo' # 期望 3
git status --short Magneto/groundtruth runs/ | grep -v run.log.gz # 期望空
```

---

### Task 3: 论文第 2 章（D8-a + D8-b）

**Files:**
- Create: `docs/论文第2章-相关工作.md`
- Modify: `scripts/tests/test_b5_acceptance.sh`（本任务只加第 3 条的检查，脚本骨架在 Task 7 建；本任务先建文件并只含第 3 条）

**Interfaces:**
- Consumes: Task 1 的 `count_words.py`；`/root/workspace/bishe/docs/论文摘要汇总.md`（18 篇）；`/root/workspace/bishe/docs/创新点与自净化分析.md`（三个创新点与 §六 的对应关系表）；`dataset/README.md` + `dataset/screen18-report.md`（三方口径差异的一手数据）；`scripts/validate-katex.js`。
- Produces: 一份 6 节的 Markdown 章节。Task 4 的进度报告把 P1-1.5 的证据指向它；Task 7 的验收脚本用 `count_words.py` 与一组 `grep` 判定它。

- [ ] **Step 1: 先写验收检查（RED）**

新建 `scripts/tests/test_b5_acceptance.sh`（沿用 `p/f/n` 骨架），本任务只填「第 3 条：第 2 章」这一段：

| 检查 | 命令形态 | 期望 |
|---|---|---|
| 文件存在且非空 | `[ -s docs/论文第2章-相关工作.md ]` | 真 |
| 全章字数 ≥3000（底线） | `count_words.py` 的 `total` | ≥3000 |
| 全章字数 ≥4000（达成） | 同上 | ≥4000 记 `p`，3000—3999 记 `n`（提示，不算失败） |
| 2.1—2.3 合计 ≥2000 | `count_words.py --section 2.1-2.4` 的 `range_total` | ≥2000 |
| 引用 ≥12 篇 | 参考文献小节里 `^\[` 或 `^<a id="ref` 行数 | ≥12 |
| 六节齐全 | `grep -c '^## 2\.[1-6]'` | 6 |
| 2.2 含三方口径差异 | 在 `## 2.2` 到 `## 2.3` 之间 `grep -c 'vesta-evaluate\|mimicry-evaluate\|录制结果'` | ≥2 |
| 2.2 含 49 客户端差 1 的明示 | 同区间 `grep -c '49'` | ≥1 |
| 2.6 列出三个 gap | `## 2.6` 之后 `grep -c 'gap\|Gap\|缺口'` | ≥3 |
| 2.6 与三个创新点一一对应 | `## 2.6` 之后 `grep -c '创新点[一二三]'` | ≥3 |
| 每节末有「与本文的关系」 | `grep -c '与本文的关系'` | ≥5（2.1—2.5） |
| 四个必比对象都在 | `grep -c 'VULEUT'`、`FIKA`、`LiveFuzz`、`PoC-Gym` 各 ≥1 | 各 ≥1 |
| 禁用方向性措辞 | `grep -cE '显著优于\|显著劣于\|显著提升\|显著下降'` | 0 |
| 未独立复现的披露在场 | `grep -c '未独立复现'` | ≥1 |
| KaTeX 0 失败 | `node scripts/validate-katex.js docs/论文第2章-相关工作.md` 退出码 | 0 |

⚠️ 三条自检纪律（B4 的核验脚本第一版在这三处都栽过，必须一开始就避开）：
- 「禁用方向性措辞」是**负向** grep，而本章可能为了驳斥而引用这些词——若出现，改写驳斥句使其不含禁词，而不是给检查加例外。
- `grep -c ... || echo 0` 会输出 `"0\n0"`，一律用 `|| true` + `${VAR:-0}`。
- 用 `grep -n` 之后再按 `^` 过滤注释是无效的（`-n` 会在行首加 `NN:`）。

- [ ] **Step 2: 跑检查确认 RED**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 3 条的全部检查 FAIL（文件不存在）。**注意**：文件不存在时 `count_words.py` 会退出 2，检查必须把这种情况记 FAIL 而不是让 `$(...)` 取空值后与 3000 比较时因语法错误而崩掉——先在脚本里做 `[ -s ]` 前置判断。

- [ ] **Step 3: 写第 2 章**

六节结构与字数分配（合计目标 ≈4600 字，留 15% 余量）：

| 节 | 标题 | 字数 | 必引 | 必含 |
|---|---|---|---|---|
| 2.1 | 依赖漏洞的可达性与可利用性分析 | ~900 | SAVANT[3]、VFArchē[4]、FIKA[13]、VULEUT[1]、Python 跨生态[8]、Java 跨版本[9] | SCA 版本匹配的两类错误（假阴/假阳）；「路径存在 ≠ 可利用」；VULEUT 32 漏洞 × 70 客户端、229/292；SAVANT 55 应用 P=83.8/R=73.8/F1=78.5 |
| 2.2 | 面向依赖漏洞的定向模糊测试与基准数据集 | ~1000 | LiveFuzz[10]、DIG[16]、PoVSmith[14] + Magneto/Vesta/Mimicry | **三方数据集口径差异**：`ours-evaluate/<客户端>/<漏洞>/` vs `vesta-evaluate`、`mimicry-evaluate` 的 `<漏洞>/<客户端>/` 反向布局；客户端路径可多级（`CarStoreApi/account/account-web`）；三方交集 = **84 对（49 客户端 × 32 漏洞）完全重合**；处置 = 一方实测 + 两方录制并披露；**49 差 1 未达 50** 的明示 |
| 2.3 | LLM 驱动的 PoC/exploit 生成与跨版本迁移 | ~900 | PoCGen[2]、PoC-Gym[6]、CVE2PoC[7]、PoCEvolve[18]、PAGENT[12]、Diffploit[5]、PoC-Adapt[11]、ATTAIN[15]、Refploit[17] | PoCGen 71%/+38pp/$0.02；PoC-Gym 338 次运行、116 通过运行时验证、**65 通过后验证**、覆盖 12 CVE；CVE2PoC 617 漏洞、SecBench.js 82.9%；PoCEvolve 26803 CVE 实证（97.1% 先修后披露、中位 18 天）；Diffploit 102 Java CVE / 689 任务 / 84.2% |
| 2.4 | LLM 智能体的自反馈闭环与经验复用 | ~700 | Diffploit[5] 迁移模块、CVE2PoC[7] 自适应优化器、ATTAIN[15]、PoC-Gym[6] 覆盖率反馈 | 方法学论点：**自主决策的不确定性会破坏消融归因**——这是本文选定长循环的理由，写成对 ReAct 式 Supervisor 的方法学批评而非否定 |
| 2.5 | 与本文方法的对比定位 | ~600 | 上述全部 + 三 baseline | 一张对比表：方法 ×（跨层触发条件保持 / 客户端现场可满足性 / 失败反馈闭环 / 输出形态）；**未独立复现**的披露 |
| 2.6 | 小结：三个 gap 与本文的三个创新点 | ~500 | — | 三个 gap 与三个创新点**一一对应**（见下） |

2.6 的三个 gap（措辞取自 `../docs/创新点与自净化分析.md` §二.3 / §三.1 / §四，不得改写其技术含义）：
- **Gap 1** → 创新点一：现有可达性分析止步于「路径存在」或「库内条件可达」，**没有把上游触发条件沿调用链逐层保持到下游断点**；Magneto 逐层由 LLM 自由构造、无约束保持，VulnSage 有约束提取但只针对单条污点路径。
- **Gap 2** → 创新点二：评估输出是二值「可达/不可达」或「能否生成 exploit」，**缺少分层、可解释的可利用性判据**，且昂贵资源被投在客户端语境下根本不可行的链上。
- **Gap 3** → 创新点三：LLM 反馈闭环以自主编排为主，**决策不确定性使消融归因困难**，且经验库缺净化机制。

每节末必须有一句以 `**与本文的关系：**` 开头的段落（验收检查按此字符串点数）。

- [ ] **Step 4: 补全参考文献元数据**

对 8 篇「（从PDF提取）」的条目（VFArchē、Java 跨版本评估、LiveFuzz、PoC-Adapt、PAGENT、FIKA、PoVSmith、ATTAIN、DIG、Refploit），用 WebSearch 按 arXiv ID 查作者与会议。**规则：只填搜索结果明确给出的字段，并记下来源 URL；查不到的字段写「作者信息未获取」，不得推测。** 全章末尾加一段「参考文献完整性说明」，列出哪些条目元数据不全、为什么（摘要汇总里就是「从PDF提取」）、以及 1 月定稿前的补全计划。

- [ ] **Step 5: KaTeX 与字数校验**

```bash
node scripts/validate-katex.js docs/论文第2章-相关工作.md
python3 scripts/count_words.py docs/论文第2章-相关工作.md
python3 scripts/count_words.py --section 2.1-2.4 docs/论文第2章-相关工作.md
```
Expected: KaTeX `失败 0`、`落单 $ 0`，退出码 0；`total ≥ 4000`（3000—3999 则继续补写，不得降低口径）；`range_total ≥ 2000`。

- [ ] **Step 6: 跑验收检查确认 GREEN**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 3 条全部 PASS（4000+ 时「达成」那行也是 `p`）。

- [ ] **Step 7: 提交**

```bash
git add docs/论文第2章-相关工作.md scripts/tests/test_b5_acceptance.sh
git commit -m "docs(B5): write related work around three gaps, with the dataset caveat up front"
git show --name-only --format= HEAD | grep -c '第2章\|test_b5' # 期望 2
```

---

### Task 4: 中期进度报告（D7-a）

**Files:**
- Create: `/root/workspace/bishe/dec26/中期进度报告.md`（**仓库外**，不提交）
- Modify: `scripts/tests/test_b5_acceptance.sh`（加第 1 条的检查）

**Interfaces:**
- Consumes: 全部 B0—B4 证据文件（见下表）；`../dec26/12月任务清单与实现方案.md` §0.3 / §九；`../docs/进展与论文计划.md` L93—115（P1/P2 原始定义）。
- Produces: 一份逐项对账的报告。Task 5（P2 自查）复用它的 P2 四行，Task 6（1 月清单）复用它的「未做项」。

- [ ] **Step 1: 先写验收检查（RED）**

在 `test_b5_acceptance.sh` 里加「第 1 条：中期进度报告」：

| 检查 | 期望 |
|---|---|
| 文件存在且非空（绝对路径 `/root/workspace/bishe/dec26/中期进度报告.md`） | 真 |
| P1 五项逐项在场：`grep -c '^### 1\.[1-5]'` | 5 |
| P2 四项逐项在场：`grep -c '^### 2\.[1-4]'` | 4 |
| 九项每项都有状态标注：`grep -cE '状态：(完成\|部分\|未做)'` | ≥9 |
| 九项每项都有证据路径：`grep -c '证据：'` | ≥9 |
| 每项证据路径**真实存在**：把 `证据：` 后面的路径抽出来逐个 `[ -e ]`（相对仓库根与相对 `/root/workspace/bishe` 两种前缀都要试） | 0 个缺失 |
| 未做/部分项都有 1 月安排：`grep -c '1 月安排'` ≥（未做+部分 的项数） | 成立 |
| 三项基线调整说明在场：`grep -c '决定一\|决定二\|决定三'` | ≥3 |
| 评审修订摘要在场：`grep -c '7 Critical\|7 个 Critical'` 且 `grep -c '11 Important\|11 个 Important'` | 各 ≥1 |
| 四项已知未完成点被**正向**点名（Review Focus 4）：`历史脆弱分数`、`自主编排`、`49`（客户端差 1）、`证据不足` 各 `grep -c` | 各 ≥1 |
| 悬空项被点名：`上下文敏感分数` 或 `调用耦合度` | ≥1 |
| 两条至今未勾选的验收标准被披露：`102/108`（B2 第 3 条）与 `PREREG`（B3 第 1 条时序） | 各 ≥1 |
| 阈值 τ 未标定被披露：`τ` 或 `阈值` + `未` | ≥1 |
| `fuzz 耗时` 的实际降幅被如实写出（−4%，**不得**写成 ≥40% 或「显著下降」） | `grep -c '4%'` ≥1 且全篇无 `显著下降` |
| B3 判定未被写成阴性或正向：`grep -c '证据不足'` ≥1，且**在 B3 那一节内**不含 `无显著效应` | 成立 |
| B4 的 `walked` 披露在场：`grep -c 'walked'` 或 `grep -c '走通'` | ≥1 |
| 约束条数口径的主动说明在场：`grep -c '单次新增'` 或 `grep -c '合并后'` | ≥1 |
| 不含 PPT 交付声称：`grep -cE '\.pptx'` | 0 |
| 不含密钥：`grep -cE 'sk-[A-Za-z0-9]'` | 0 |

- [ ] **Step 2: 跑检查确认 RED**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 1 条全部 FAIL，第 3 条仍然 GREEN（Task 3 的成果不得被本任务破坏）。

- [ ] **Step 3: 写报告**

结构（每项一节，**数字一律从证据文件转录并标注路径，禁手抄**）：

```
# 中期进度报告（截至 2026-12-16）
## 0. 摘要（≤15 行）
## 1. P1 逐项对账
### 1.1 补齐关键节点评分（上下文敏感分数 / 历史脆弱分数）   状态：部分（4 类评分只落地 2 类）
### 1.2 阈值确定与调参 + 完整流水线                        状态：部分（流水线完整，阈值 τ 未系统标定）
### 1.3 小规模实验（10—15 漏洞 × 20—30 客户端）           状态：部分（口径已调整，且未达原定量化目标）
### 1.4 数据集 V1                                          状态：完成（口径已调整，见 §3）
### 1.5 相关工作第 2 章                                    状态：完成
## 2. P2 逐项对账
### 2.1 Diagnoser / Refiner / Experience Store             状态：完成
### 2.2 ReAct Fuzzing Supervisor                           状态：部分
### 2.3 统一数据集上的完整对比                             状态：部分
### 2.4 中期检查材料                                       状态：完成（PPT 本人做）
## 3. 三项基线调整说明（0.3 决定一/二/三）
## 4. 计划评审修订摘要（第九节：7 Critical + 11 Important + 9 Minor）
## 5. 如实记录的阴性与不确定结果
## 6. 未做项与 1 月安排
## 7. 全月总账（四个数字 + 复现命令）
```

**四项状态判定的依据（12/16 逐条核实，不得因为「调整过口径」就上调）**：

- **1.1 部分（2/4）**：复杂度分数 `staticanalysis/dataflow/ComplexityAnalyzer.java`、分支分数 `staticanalysis/callgraph/BranchAnalyzer.java` 均已落地并在 `projection/ProjectionAnalyzer.java` L65—66 填入 `StepProjection`。**历史脆弱分数**顺延 1 月（`../dec26/12月任务清单与实现方案.md` L36、L554）。⚠️ **上下文敏感分数（调用耦合度）在 `main/java` 全树未找到实现，且顺延表里也没有这一条**——它只在上游的 `../docs/进展与论文计划.md` L51/L83 被标注「后两者实现待补」。**这是一处既未做也未正式顺延的悬空项**，报告必须点名，Task 5 的 1 月清单必须收编它。
- **1.2 部分**：流水线完整（8 个开关：4 投影 + 4 反馈，`config/ConfigProperty.java` L36/L39/L46/L54/L66/L72/L81/L84；702 个 rep 实跑）。但原文要求的「**阈值确定与调参**」未做：`ConfigProperty` 里 `threshold` 零命中，阈值只作为 `projection/FuzzBudget.grade(maxFuzzTime, complexityScore, threshold)` 的入参存在，**τ 的系统标定明列顺延**（上游计划 L557）。
- **1.3 部分**：原文要求「10—15 漏洞 × 20—30 客户端，**fuzz 开销下降 ≥40%、成功率不下降**」。实测：D3 只有 **5 个案例**（漏斗 84→70→62→18→17→9→5）；**LLM 请求 −36%**（3.16→2.02/轮）但 **fuzz 耗时仅 −4%**，故 `SPEC2.md` L341 明确「**不给『整体提速 X%』**」；成功率主判定为 **`证据不足`（p=1）**，**既不能主张「不下降」也不能主张「下降」**。三项量化目标一项未达、一项无法判定。
- **1.4 完成（口径已调整）**：原文要求「从约 2 万条 cve-patch 过滤 + NVD 交叉核对 + 补自有客户端」，实际改为 curate 现成 84 对（0.3 决定二）。`dataset_v1.csv` 实测 **85 行 = 表头 + 84 行、19 列**。口径调整本身已在上游计划里说明并采纳，故记「完成」，但**必须同时写明口径变了**。

**§5「如实记录的阴性与不确定结果」还必须包含两条至今在 SPEC2 里就是未勾选状态的验收标准**（12/16 核实，`SPEC2.md` L307 与 L334 均为 `[ ]`）：

- **B2 验收第 3 条未达标**：要求 `exit-status=0` 的 rep ≥103，**实得 102/108**。6 个失败轮全是 `UltraPlaytime__CVE-2023-34453`（上游 `FuzzContext.java:78` 的 `assertNotNull` 确定性失败，非资源问题）。处置是 `screen_b2.py --exclude-pair` 显式移出 cohort → 17 对 / 102 rep 全 ok，**没有**抬高 `--max-bad-reps`；该对 `off_success=0/3`，排除不改变 `deep5.txt` 组成。须进论文效度威胁。
- **B3 验收第 1 条未达标**：预注册时序的字面检查不通过——`git log -1 -- PREREG.md` 的时间戳（1797012413，12-12 02:06:53）**晚于**首个 rep 的 `application.properties` mtime（1796834698）约 **49.4 h**。首次提交 `6a42a140` 早 592 秒 ✅，问题出在修正案 A2（`4b9de77b`）、A3（`5ab6a9ad`）被写进 `PREREG.md` 本身而非独立的 `AMENDMENTS.md`，使 `git log -1` 取到的是修正案的时间。**A3 还须单独披露**：它在 D4 批次跑到 8/12 时提出，提出前已看过部分 D4 数据（8 轮墙钟 + 一份 `report.json` 全键值）。完整说明在 `experiments/dec-deep/RESULTS.md` §5.1。

每节的证据路径（**已核实存在**）：

| 项 | 证据 |
|---|---|
| 1.1 | `docs/projection-schema.md`、`docs/projection-annotation.md`、`Magneto/magneto-engine/src/main/java/com/magneto/staticanalysis/projection/`；历史脆弱分数未做 → `../dec26/12月任务清单与实现方案.md` §七 |
| 1.2 | `Magneto/magneto-engine/src/main/java/com/magneto/config/ConfigProperty.java`（`projection-mode` / `-skip-llm-for-passthrough` / `-grade-fuzz-budget` / `-inject-constraints` / 4 个 `feedback-*`）、`docs/stage-A-summary.md` §3 |
| 1.3 | `experiments/dec-screen/INDEX.md`、`experiments/dec-deep/{PREREG.md,RESULTS.md,cmh-primary.md,cmh-secondary.md}`、`experiments/dec-budget/{RESULTS.md,budget.md,mechanism.md}`、`experiments/dec-feedback/{RESULTS.md,INDEX.md}`、`../docs/论文章节草稿-约束投影.md` §6 |
| 1.4 | `dataset/{dataset_v1.csv,README.md,chain_signatures.json,screen18.txt,screen18-report.md,excluded.md,deep5.txt}`、`scripts/{build_dataset_v1.py,validate_dataset.py,chain_signature.py,backfill_dataset.py,select_screen18.py,screen_b2.py}` |
| 1.5 | `docs/论文第2章-相关工作.md`（Task 3 产出） |
| 2.1 | `Magneto/magneto-engine/src/main/java/com/magneto/feedback/`（列出实际类名与行数）、`src/test/java/com/magneto/feedback/`、`experiments/dec-feedback/MUTATIONS.md`、`experiments/dec-feedback-snapshot/EVIDENCE.md` |
| 2.2 | 同上 + `experiments/dec-feedback/RESULTS.md` §7（主张边界）；自主编排顺延 → §七 |
| 2.3 | `dataset/README.md`（三方口径表）、`dataset/dataset_v1.csv`（84 行 × 19 列，用 `wc -l` 与 `head -1 \| tr ',' '\n' \| wc -l` 现场核）、`experiments/dec-screen/INDEX.md` |
| 2.4 | `../dec26/中期进度报告.md`（本文）、`scripts/demo_midterm.sh`、`docs/demo-midterm-expected.md` |
| §7 | 四个 `cost-ledger.csv`、各批次 `MANIFEST`、各 rep 的 `application.properties` |

**§5 必须逐条写全**（这是全篇最重要的部分，漏一条就是把未完成伪装成完成）：
1. B3 注入消融判定 **`证据不足`**（§5.2 第四类，唯一未达标类）；9 个层中 8 个零余量；`walked` 恒 0 使走通判据失去判别力。
2. B4 的 **30/30 链两臂 `walked` 全为 0**，「不劣化」完全由 `success_step` 深度这一次判据支撑；**不是「反馈提升漏洞触发率」的证据**。
3. B4 的 **定长 k=3 实际是「1 次真精炼 + 2 次逐字重复」**（规则式 Refiner 一轮收敛 + 失败路径不进 prompt 缓存，重复的两次各付全款）。
4. **49 个客户端，差 1 未达 P2 要求的 50**。
5. 三方 baseline **未独立复现**，一律录制结果引用。
6. `TIMEOUT` 类别实测为 0，原因是结构性的（`validateInvokeResult` 把「已到达+输入合法+超时」判成成功，且 `FuzzRunner.TIME_OUT=90000ms` 大于 60 s 步预算），不是「没有超时发生」。
7. n=5 × 3 案例的 B4 消融**不具任何假设检验功效**，仅方向性描述。
8. 选择偏倚：B2 筛出的是「小、稳、低断点率」工程，正是 Magneto 本就表现好的区间。

- [ ] **Step 4: 现场核实每个证据路径**

```bash
cd /root/workspace/bishe/ASE2024-Magneto
grep -oE '证据：`[^`]+`' /root/workspace/bishe/dec26/中期进度报告.md | sed 's/证据：`//;s/`//' | sort -u | while read p; do
  [ -e "$p" ] || [ -e "/root/workspace/bishe/$p" ] || echo "缺失: $p"
done
```
Expected: 无输出。**任何一行「缺失」都必须修掉再继续**——这是 Review Focus 4 的机械兜底。

- [ ] **Step 5: 跑验收检查确认 GREEN**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 1 条与第 3 条全绿。

- [ ] **Step 6: 提交（只提交仓库内的验收脚本）**

```bash
git add scripts/tests/test_b5_acceptance.sh
git commit -m "test(B5): check the mid-term report's claims against files that must exist"
```

---

### Task 5: P2 验收自查 + 1 月任务清单（D9-a + D9-b）

**Files:**
- Create: `/root/workspace/bishe/dec26/P2验收自查.md`（仓库外）
- Create: `/root/workspace/bishe/dec26/1月任务清单草稿.md`（仓库外）
- Modify: `scripts/tests/test_b5_acceptance.sh`（加第 4、5 条的检查）

**Interfaces:**
- Consumes: Task 4 报告的 §2（P2 四行）与 §6（未做项）；`../dec26/12月任务清单与实现方案.md` §七（16 项顺延表）；`SPEC2.md` §1（11 条非目标）；`experiments/dec-feedback/MUTATIONS.md` 与 B4 ledger 的 deferred minors。
- Produces: 两份清单。Task 7 的验收第 4、5 条判定它们。

- [ ] **Step 1: 先写验收检查（RED）**

第 4 条（P2 自查）：文件存在非空；`grep -c '^### 2\.[1-4]'` = 4；每项有 `达成|部分|未达成` 之一（`grep -cE '判定：(达成|部分|未达成)'` ≥4）；每项有 `证据：` ≥4；**证据路径逐个 `[ -e ]` 存在**（同 Task 4 Step 4 的循环）；`grep -c '与调整后口径的差异'` ≥4；`grep -c '49'` ≥1（2.3 的差 1）；`grep -c '未独立复现\|录制结果'` ≥1；`grep -c '自主编排'` ≥1（2.2 的部分）；`grep -cE '\.pptx'` = 0。

第 5 条（1 月清单）：文件存在非空；`grep -c '^| ' ` ≥ **25**（§七 的 16 项 + SPEC2 §1 的 11 条非目标去重后仍应 ≥25 行，若去重导致少于 25 则按实际去重数下调并记 `Ruling:`）；每项有工作量估算 `grep -cE '[0-9]+ ?(h|天|人日)'` ≥ 条目数；每项有依赖列 `grep -c '依赖'` ≥1（表头含「依赖」列即可）；**Review Focus 5** —— 执行期新增项至少 6 条在场：`grep -c '走通判据\|测量端点'`、`grep -c 'prompt 缓存\|逐字重复'`、`grep -c 'RNG 播种\|真配对'`、`grep -c 'groundtruth'`（并行化前隔离）、`grep -c '上下文敏感分数\|调用耦合度'`（悬空项）、`grep -c 'AMENDMENTS'`（预注册修正案落盘约定）各 ≥1；`grep -c 'LLM 式\|规则 vs LLM'` ≥1（B4 顺延的第三臂）；`grep -c '支持度剪枝\|经验净化'` ≥1；`grep -c 'cost-ledger'` ≥1（合并台账）；B4 的 deferred minors 有归口 `grep -c 'deferred\|遗留小项'` ≥1。

- [ ] **Step 2: 跑检查确认 RED**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 4、5 条 FAIL；第 1、3 条仍 GREEN。

- [ ] **Step 3: 写 `P2验收自查.md`**

四节，每节固定四行：`原文验收标志` / `12 月实际交付` / `判定` / `证据` + 一段 `与调整后口径的差异说明`。判定取值照抄上游计划 §附（已按实测数字修正）：2.1 **达成**（Experience Store 不含净化）、2.2 **部分**（定长闭环，非自主编排）、2.3 **部分**（漏洞数 32 达成、客户端 49 差 1；四方独立复现降级为一方实测 + 两方录制）、2.4 **达成**（本会话范围不含 PPT）。**不得**因为「调整过口径」就把 2.2/2.3 改判为达成——差异说明是用来解释口径的，不是用来改判的。

- [ ] **Step 4: 写 `1月任务清单草稿.md`**

三个来源合并去重，每项一行表格：`| 项 | 来源 | 预估工作量 | 依赖 | 1 月优先级 |`
1. `../dec26/12月任务清单与实现方案.md` §七 的 **16 项**（逐条抄录，不改技术含义）。
2. `SPEC2.md` §1 非目标的 **11 条**（与 §七 大量重叠，去重后在「来源」列写两个出处）。
3. **执行期新增**（B0—B4 实际跑出来后才知道的，§七 里没有）：
   - **上下文敏感分数（调用耦合度）** —— P1-1.1 的四类评分之一，`main/java` 全树无实现，**且 §七 的顺延表里也没有这一条**：既未做也未正式顺延的悬空项。1 月必须先裁定「做」还是「正式顺延并说明为什么可以不做」。
   - **阈值 τ 的系统标定** —— §七 已有此条，但 B3 的数据给了它新的紧迫性：`证据不足` 的根因之一是二值终点缺乏可测空间，而 τ 直接决定断点率、进而决定终点余量。
   - LLM 式 `ConstraintRefiner` + 「规则 vs LLM」第三臂（B4 裁定顺延）。
   - 失败路径 prompt 缓存 / 重试间 hint 去重——可把 B4 §4.2 那笔浪费砍掉 2/3。
   - RNG 播种，使两臂成为真配对（§七 已有，但 B4 的数据让它从「方法学洁癖」升级为「测量端点重构的前置」）。
   - **测量端点重构**：走通判据在 B3（9 层中 8 层零余量）与 B4（30/30 链 `walked=0`）的数据上都失去判别力，需要换一个有判别力的终点指标。**这是 1 月最高优先级的一项**——不解决它，任何新增轮数都只是缩小一个测不出效应的置信区间。
   - **预注册修正案的落盘约定**：B3 的 A2/A3 写进 `PREREG.md` 本身，使 `git log -1` 的时序检查永久不通过。1 月若有新的预注册，修正案必须落进独立的 `AMENDMENTS.md`。
   - 并行化前隔离 `Magneto/groundtruth/*/pom.xml`（每次运行都会就地改写，12 月实测 4 个被改；安全性目前来自队列排序约定而非设计）。
   - 把 `src/main` 对 junit `TestTimedOutException` 的依赖去掉（junit 一旦挪到 test scope，`src/main` 编译不过）。
   - 支持度剪枝 + 历史脆弱分数（两者都以「共享经验库不再被清空」为前提，B4 修复轮已使其成立）。
   - 补 1 个客户端使 P2-2.3 的「50+」达标（纯工作量）。
   - **补上 `experiments/cost-ledger.csv`**（SPEC2 §7 第 3 项承诺的合并台账，实际由各批次 workdir 分散持有）—— Task 6 的 `monthly_ledger.sh` 会生成它，1 月只需沿用。
   - B4 的 7 条 deferred minors + B0 遗留的 4 条（归为一行「遗留小项」并指向 ledger/RESULTS 的具体位置）。

工作量估算口径：`h` 为净开发小时，批次机时单列并注明「需 X h 串行窗口」。依赖列写「无」或具体前置项名。

- [ ] **Step 5: 现场核实证据路径 + 跑检查确认 GREEN**

同 Task 4 Step 4 的循环，对 `P2验收自查.md` 执行；然后 `bash scripts/tests/test_b5_acceptance.sh`，期望第 1、3、4、5 条全绿。

- [ ] **Step 6: 提交**

```bash
git add scripts/tests/test_b5_acceptance.sh
git commit -m "test(B5): pin the P2 self-audit and the January list to their sources"
```

---

### Task 6: 全月总账 + 阶段 B 总结（验收第 6 条 + SPEC2 §7 第 6 项）

**Files:**
- Create: `docs/stage-B-summary.md`（仓库内，进周报）
- Create: `scripts/monthly_ledger.sh`（把四个数字的复现命令固化成一个脚本）
- Create: `experiments/cost-ledger.csv`（由 `monthly_ledger.sh` 生成——补上 SPEC2 §7 第 3 项承诺却从未存在的合并台账）
- Modify: `scripts/tests/test_b5_acceptance.sh`（加第 6 条的检查）
- Modify: `/root/workspace/bishe/开题/2026年周报-朱一丁.md`（追加 12 月段落）

**Interfaces:**
- Consumes: `runs/{b1-skipfuzz,b2-screen,b3-deep,b3-budget}/`、`experiments/dec-{screen,deep,budget,feedback}/`、各批次 `MANIFEST` 与 `status.tsv`、各 rep 的 `application.properties` 与 `jar-sha256.txt`、五个 `cost-ledger.csv`、`scripts/llm_balance.sh`。
- Produces: `bash scripts/monthly_ledger.sh` 打印四个数字各一行 `KEY=<value> VERDICT=PASS|FAIL`，并把合并台账写进 `experiments/cost-ledger.csv`；Task 7 的验收第 6 条直接调用它。

**已核实的输入数据（12/16 盘点，脚本据此写死扫描范围，不得靠猜）：**

| 批次 | workdir | MANIFEST `jar_sha256` | rep 内 distinct sha | `max-fuzz-time` 唯一值 | 台账 |
|---|---|---|---|---|---|
| B1 | `runs/b1-skipfuzz` | `a984d49f…` | 1（504 份） | **20000** | **无台账**（`--skip-fuzz` 不调 LLM，未设闸门） |
| B2 | `runs/b2-screen` | `a984d49f…` | 1（216 份） | 60000 | 12 条，9.44 → 9.27 |
| B3-D3 | `runs/b3-deep` | `a984d49f…` | 1（600 份） | 60000 | 12 条，9.26 → 8.53 |
| B3-D4 | `runs/b3-budget` | `a984d49f…` | 1（24 份） | **600000** | **仅 1 条**（无批末读数） |
| B4 | `experiments/dec-feedback` | `fd3dfa0f…` | 1（60 份） | 60000 | 3 条，8.47 → 8.42（末条停在 `reps_done=20`，批次实为 30） |

⚠️ `experiments/dec-feedback-snapshot/` 里**故意**有 2 个 distinct sha（基线臂 `377c4296…` + 三次当前臂 `fd3dfa0f…`），它**不是批次**、没有 MANIFEST，扫描范围**必须排除**它——B4 就因为它被 `verify_batch_jar` 扫进去而误报过一次。`runs/b4-feedback/` 只是两个冻结 jar 的存放处，同样不是批次。

- [ ] **Step 1: 先写验收检查（RED）**

第 6 条：`scripts/monthly_ledger.sh` 存在可执行；运行它退出码 0；stdout 含四行 `LLM_SPEND_YUAN=`、`DISK_PEAK_GB=`、`STALE_JAR_BATCHES=`、`FUZZ_TIME_WARNING_BATCHES=`；四个 `VERDICT` 全为 `PASS`；`LLM_SPEND_YUAN` 的值 ≤6；`DISK_PEAK_GB` <9；后两者 =0；`experiments/cost-ledger.csv` 被生成且含 `TOTAL` 行与 5 个批次行；脚本 stdout 含 `NOTE=` 至少 2 处（磁盘峰值是下界、B1 的 20000 ms 因 `--skip-fuzz` 不触发告警）。`docs/stage-B-summary.md` 存在非空、含 `## ` 小节 ≥6、含「如实记录」的阴性段落（`grep -c '证据不足'` ≥1 且 `grep -c '未达成\|未做\|未达标'` ≥2）、含两条未勾选的验收标准（`grep -c '102/108'` ≥1 且 `grep -c 'PREREG'` ≥1）、不含方向性禁词、不含 `.pptx`、不含密钥。周报文件里存在 12 月段落（`grep -c '2026\\.12'` ≥1）。

- [ ] **Step 2: 跑检查确认 RED**

Run: `bash scripts/tests/test_b5_acceptance.sh`
Expected: 第 6 条 FAIL；第 1、3、4、5 条仍 GREEN。

- [ ] **Step 3: 实现 `scripts/monthly_ledger.sh`**

四个数字，每个都用一手命令算出，**不读任何文档里的数字**：

1. **`LLM_SPEND_YUAN`**：起始余额取五个 `cost-ledger.csv` 里**最早**那条的 `balance_raw`（实测为 `runs/b2-screen` 的 `9.44`，2026-12-09T03:40:41；B1 无台账，`--skip-fuzz` 花费为 0），终止余额调 `scripts/llm_balance.sh` 现场查询；花费 = 差值，保留两位小数（12/16 实测应为 **¥1.04—1.05**）。同时逐批打印首末读数与已报告的花费（B2 ¥0.18 / D3 ¥0.77 / D4 ¥0.02 / B4 约 ¥0.07，合计 ¥1.04），并**显式列出两处台账不完整**：`runs/b3-budget` 只有 1 条读数（无批末读数）、`experiments/dec-feedback` 末条停在 `reps_done=20` 而批次实为 30 rep——差额 ¥0.01 归因于 B4 Task 11 那 4 次快照运行（无台账）。**若 `llm_balance.sh` 因缺凭证失败，脚本必须退出非零并点名 `MAGNETO_GPT_TOKEN`，不得把花费算成 0。**
   顺带产出 `experiments/cost-ledger.csv`：列 `batch,ledger_path,first_at,first_balance,last_at,last_balance,reported_spend_yuan,note`，每批一行 + 一行 `TOTAL`。这补上 SPEC2 §7 第 3 项与 §3.6 承诺、但 `batch_runner.sh` 实际只写进各 workdir 因而从未存在的合并台账。
2. **`DISK_PEAK_GB`**：⚠️ 全月**没有**连续磁盘监控，各 md 里**没有任何 `df -h` 输出被记录在案**，峰值无法直接测得。口径明确定义为「12 月产物的当前实测占用」= `du -sb` 于 `runs/{b1-skipfuzz,b2-screen,b3-deep,b3-budget,b4-feedback}` + `experiments/dec-{screen,deep,budget,feedback,feedback-snapshot}` 之和，换算 GB（12/16 实测各批已记录的最大单批读数为 D3 的 **674 MB**，十批合计约 **1.7 GB**）。**必须排除 11 月的 `runs/v3-*`（实测 2.2 GB，早于 12 月）**。脚本要打印一行 `NOTE=`，说明这是「跑后即删之后的残留量，是峰值的**下界**；峰值上界无法追溯，因为批次期间没有采样」——这是一处**测量缺口，必须披露而不是掩盖**。同时打印 `df -h .` 的可用空间与各批已记录读数的出处（`dataset/README.md` L182、`SPEC2.md` L317、`experiments/dec-deep/RESULTS.md` L30、`experiments/dec-budget/RESULTS.md` L23、`experiments/dec-feedback/RESULTS.md` L28）。
3. **`STALE_JAR_BATCHES`**：对**五个批次**（严格用上表的 workdir，**不得**扩到 `experiments/` 或 `runs/` 整层——`dec-feedback-snapshot` 与 `runs/b4-feedback` 会误报），读 `MANIFEST` 的 `jar_sha256`，再 `find <workdir> -name jar-sha256.txt` 取全部 rep 的实测值，比较是否**全部等于** MANIFEST 值。不等的批次数即为该值。同时打印每个批次的 distinct sha 数与 `git_head`，使「B1/B2/D3/D4 四批共用同一份 `a984d49f…`、B4 用 `fd3dfa0f…`」这个事实可见——它是三阶段数字可直接对比的前提。
4. **`FUZZ_TIME_WARNING_BATCHES`**：⚠️ 告警源码位置已从 SPEC2 记的 L90—91 **漂移到 `scripts/run_projection_experiment.sh` L176—179**，条件是 `[[ $SKIP_FUZZ -eq 0 && $FUZZ_TIME -lt 60000 ]]`。因此判据不能只看配置值，必须按告警的**实际条件**判：对五个批次，`grep -h 'config.max-fuzz-time' $(find <workdir> -name application.properties) | sort -u` 取值，再按批次是否 `--skip-fuzz` 分两类裁定——
   - **B1（`max-fuzz-time=20000`，但全程 `--skip-fuzz`）**：`SKIP_FUZZ=1` 使 L176 守卫短路，**结构上不可能打印告警**。裁定为**不计入**告警批次，但脚本必须打印一行 `NOTE=`，明写「B1 的配置值 20000 ms 低于 60 s 阈值，因 `--skip-fuzz` 不进入 fuzz 路径而不触发告警；此前无任何文档单独披露过这一点」。**不得**为了让数字好看而省略这行说明，也**不得**把 B1 计成告警批次（那会把一个结构上合规的批次说成违规）。
   - **B2 / D3 / B4（60000）与 D4（600000）**：均 ≥60000，不计入。
   另外用一手日志复核：对 7 个外层批次日志 `grep -c 'WARNING: --fuzz-time'` 必须全为 0（`runs/{b1-skipfuzz,b2-screen-r1,b2-chain,b2-pilot,b3-deep,b3-budget}.log` + `experiments/dec-feedback/batch.log`）。**不要靠 grep rep 级 `run.log` 判定**——它们已 gzip，且 Soot 会打印含任意字符串的方法签名，B4 的 OOM 检查就因此假阳性过 30/30。

输出格式固定四行 `KEY=<value> VERDICT=PASS|FAIL`，末尾一行 `OVERALL=PASS|FAIL`，任一 FAIL 则退出码 1。

- [ ] **Step 4: 跑一次并核对**

Run: `bash scripts/monthly_ledger.sh`
Expected: `OVERALL=PASS`。把四个实测值记进 ledger。**若任何一项 FAIL，先查是不是口径写错了，再查是不是数据真有问题**——不得为了让它变绿而放宽阈值（B4 就有一次是「把证据搬走」而不是「放宽刚判我不合格的闸门」，那是对的处置）。

- [ ] **Step 5: 写 `docs/stage-B-summary.md`**

结构照 `docs/stage-A-summary.md`（7 节：做成了什么 / 交付物 / 关键结果 / 过程中修掉的实质问题 / 方法上的收获 / 已知边界与顺延项 / 对汇报的建议口径），但**必须新增一节「如实记录的阴性、不确定与未达成结果」**，内容 = Task 4 §5 的 8 条 **+ 两条至今未勾选的验收标准**（B2 第 3 条 102/108 < 103；B3 第 1 条 PREREG 时序字面检查不通过）。关键结果一节只放**判定级**数字，每个数字后面跟证据路径：

| 阶段 | 判定级结果 |
|---|---|
| B0 | 脚本测试骨架 168 项断言全绿；单 rep 81 MB → 1.9 MB；基线一致性 4/4 **IDENTICAL TO BASELINE** |
| B1 | `dataset_v1.csv` 84 行 × 19 列；`build_status` ok=70 / failed=12 / oom=2；`chain_stability` stable=62；252 轮 5.3 h、LLM ¥0 |
| B2 | 108 轮 → 排除 1 对后 17 对 / 102 rep 全 ok；三判据通过 9 对，入选 **5 对**；3.9 h、¥0.18 |
| B3-D3 | 300/300 ok、11.4 h、¥0.77；主对比 CMH **p=1**、RD **+0.0063**、95% CI **[−0.0060, +0.0186]**、零余量层 **8/9** → 判定 **`证据不足`（§5.2 第四类，未达标）** |
| B3-D4 | 12/12 ok、1.90 h；四项指标 CI **全部跨越 0**；**核心结论**：预算放大 10 倍后 6 格走通数一格未变（0/6）→ D3 的「证据不足」**不是**预算不够造成的 |
| B4 | 30/30 ok、1.80 h、约 ¥0.07；触发 **14** / 翻转 **4**；判定 **`不劣化`**，但 `walked` 30/30 全 0 |

「过程中修掉的实质问题」一节写阶段 B 的 **13 次「负向断言空过」事故**（B4 一个阶段就占 7 次）与 B4 最终评审的 4 项 Important（其中两项是静默的证据丢失路径：`ExperienceStore` 会删掉用户的共享经验库、`FeedbackRetryLoop` 的触发日志写在循环之后）——这是论文效度威胁一节的现成素材，上游计划 §九 已经这样用过一次。⚠️ **B3 主判定 `证据不足` 不得引用 R7**：`SPEC2.md` L464 的 R7「无显著效应仍算达标」指的是 §5.2 **第三类**，而 D3 落在**第四类**，`experiments/dec-deep/RESULTS.md` §8.1 已明写这一区分。

- [ ] **Step 6: 追加周报段落**

在 `../开题/2026年周报-朱一丁.md` 末尾追加 `## 2026.12.7-2026.12.16` 段落，格式对齐既有的 `## 2026.11.14-2026.11.21`（小标题 1—7）。内容从 `stage-B-summary.md` 压缩，**不新写数字**。⚠️ 这个文件在仓库外，追加前先 `cp` 一份到 `/root/workspace/bishe/.周报备份-$(date +%s).md`，追加后 `diff` 确认只增加了段落、没有改动既有内容。

- [ ] **Step 7: 跑检查确认 GREEN + 提交**

```bash
bash scripts/tests/test_b5_acceptance.sh
git add scripts/monthly_ledger.sh docs/stage-B-summary.md scripts/tests/test_b5_acceptance.sh experiments/cost-ledger.csv
git commit -m "docs(B5): report stage B with its negative results, and derive the monthly totals by command"
git show --name-only --format= HEAD | grep -c 'monthly_ledger\|stage-B\|test_b5\|cost-ledger' # 期望 4
git check-ignore -v experiments/cost-ledger.csv   # 期望非零退出（即：没有被 .gitignore 挡住）
```

⚠️ 最后那行 `git check-ignore` 不是装饰：`.gitignore` 的全局 `output/` 规则曾在 B4 静默吞掉整批 rep 级证据，提交看起来成功、文件却不在库里。**提交后必须正向点数目标文件确实在提交里。**

---

### Task 7: 收尾——机械核验、勾验收框、最终评审

**Files:**
- Modify: `scripts/tests/test_b5_acceptance.sh`（补全 6 条的总览输出）
- Modify: `SPEC2.md`（勾 B5 的 6 个框，逐条附证据）
- Modify: `scripts/tests/run_all.sh`（若需要登记新测试文件）

**Interfaces:**
- Consumes: Task 1—6 的全部产出。
- Produces: 一条命令判定 B5 全部 6 条验收标准。

- [ ] **Step 1: 补全 `test_b5_acceptance.sh` 的总览**

末尾打印 `机械核验：通过 N / 失败 M / 提示 K`，并在 `M=0` 时打印 `6 条验收标准全部可勾`、否则打印 `有 M 项不达成 —— 不许勾`，退出码随之。把 Task 2 的 `test_demo_midterm.sh` 与 Task 1 的 `test_count_words.sh` 登记进 `scripts/tests/run_all.sh`（若该脚本是自动发现则确认能发现）。

- [ ] **Step 2: 跑全量核验**

```bash
bash scripts/tests/test_b5_acceptance.sh
bash scripts/tests/run_all.sh
```
Expected: 验收脚本 `失败 0`；`run_all.sh` 文件数 = B4 结束时的 23 + 3（`test_count_words.sh`、`test_demo_midterm.sh`、`test_b5_acceptance.sh`）= **26**，失败 0。

- [ ] **Step 3: 跑一次 Java 全量测试确认没有回归**

Run: `cd Magneto && mvn -o -pl magneto-engine test 2>&1 | tail -20`
Expected: **271 tests / 0 failures / 0 errors / BUILD SUCCESS**（B5 不改任何 Java 代码，所以数字必须与 B4 收尾时**完全一致**；若不一致，说明有东西被意外改动了，必须先查清）。⚠️ **不得** `mvn package`——jar sha256 必须保持 `fd3dfa0f…`，跑完用 `sha256sum runs/b4-feedback/frozen-current.jar` 复核。

- [ ] **Step 4: 勾 SPEC2 §4 B5 的 6 个框，并订正 SPEC2 里已被实测推翻的陈述**

每个框改成 `- [x]` 并在其后追加 `—— <实测结果> ；证据：<路径>`，格式对齐 B0—B4 已有的勾选注解。**只勾机械核验通过的框**；任何一条不达成就留着不勾，并在 ledger 记 `Ruling:` 说明为什么不达成以及打算怎么办。

同一提交里订正以下四处**已被 12/16 盘点推翻**的陈述（订正而不是删改——保留原文并在其后追加实测值，与 B0—B4 的注解惯例一致）：

| 位置 | 原文 | 实测 |
|---|---|---|
| `SPEC2.md` §7 第 4 项 | `com.magneto.feedback` 新包（**6 个类**） | **12 个类**（多出 `AttemptOutcome` / `FeedbackGate` / `FeedbackRetryLoop` / `FeedbackState` / `FeedbackTriggerLog` / `FuzzAttempt`——B4 为绕开 Spring 静态初始化陷阱而抽出的可测边界） |
| `SPEC2.md` L380（B4 第 11 条注解） | bash 侧 `run_all.sh` **22** 个测试文件 | **23** 个（第 23 个 `test_b4_acceptance.sh` 由 `a4cfd2f1` 与那句注解同一提交新增） |
| `SPEC2.md` L59 与 L445 | 短预算告警在 `run_projection_experiment.sh` **L90—91** | 已漂移到 **L176—179**，条件是 `[[ $SKIP_FUZZ -eq 0 && $FUZZ_TIME -lt 60000 ]]` |
| `SPEC2.md` §7 第 3 项 | `experiments/cost-ledger.csv` | 从未存在（`batch_runner.sh` 只写进各 workdir）；由 Task 6 的 `monthly_ledger.sh` 补生成 |

§7 第 2 项的 `scripts/demo_midterm.sh` 由 Task 2 交付后即为存在，无需订正，只需在勾框时确认。

- [ ] **Step 5: 提交**

```bash
git add SPEC2.md scripts/tests/test_b5_acceptance.sh scripts/tests/run_all.sh
git commit -m "test(B5): make the six acceptance criteria checkable by one command"
git show --name-only --format= HEAD
```

- [ ] **Step 6: 最终整分支评审**

用 `superpowers:requesting-code-review` 的 code-reviewer 模板，对 `a4cfd2f1..HEAD` 派一个**新鲜上下文**的评审（`general-purpose` 子代理）。给它：review package 路径、`SPEC2.md` §4 B5、本计划路径、上面的 Review Focus 五条逐字、以及 ledger 里全部 `Ruling:` 行的位置。要求它按 Critical / Important / Minor 分级，并单独列「Declined to judge」。

- [ ] **Step 7: 按评审结果处置**

Critical 与 Important 进**一轮**修复，每项先写复现测试看它红、再修到绿、最后跑全量套件；Minor 只记 ledger 的 `Final: minor (deferred):` 并进最终消息的「Deferred minors」。评审的「Declined to judge」逐条由我裁定并记 `Final: Ruling:`。**不做第二轮评审，不做第二轮修复。**

- [ ] **Step 8: 收尾**

按 `superpowers:executing-plans` 的 Finish 节：把 ledger 里全部 `Ruling:` 行按做出顺序、连同各自的「错了会怎样」，以及全部 `minor (deferred)` 行，写进给朱一丁的最终消息——**两份清单都必须穷尽**。然后处理本计划的工作区目录（`.superpowers/sdd/2026-12-16-b5-midterm-and-closeout/`）：⚠️ `.superpowers/sdd/.gitignore` 是 `*`，ledger 从未进过 git 历史，**删掉等于销毁记录而不是移交给 git**——B4 的最终裁定是保留，本计划沿用，除非朱一丁另有指示。最后走 `superpowers:finishing-a-development-branch`。

---

## Self-Review

**1. Spec coverage**（SPEC2 §4 B5 六条 + §7 交付物清单）：

| 要求 | 承载任务 |
|---|---|
| `../dec26/中期进度报告.md`（P1 5 项 + P2 4 项逐项、证据路径、未做项原因 + 1 月安排、三项基线调整、评审修订摘要） | Task 4 |
| `scripts/demo_midterm.sh`（一条命令、validator off vs full、≤5 min、附预期输出片段） | Task 2 |
| `docs/论文第2章-相关工作.md`（2.1—2.3 ≥2000 字、引用 ≥12、全章 ≥3000/≥4000、2.2 三方口径、2.6 三 gap ↔ 三创新点、KaTeX 0 失败） | Task 3（字数口径由 Task 1 提供） |
| `../dec26/P2验收自查.md` | Task 5 |
| `../dec26/1月任务清单草稿.md`（含 §1 非目标全部顺延项、每项工作量与依赖） | Task 5 |
| 全月总账（LLM ≤¥6、磁盘峰值 <9 GB、无 stale jar 批次、无 `--fuzz-time` 告警批次） | Task 6 |
| §7 第 6 项 `docs/stage-B-summary.md`（进周报、含如实记录的阴性/不确定结果与未达成项） | Task 6 |
| §7 第 3 项 `experiments/cost-ledger.csv`（承诺却从未存在） | Task 6（由 `monthly_ledger.sh` 生成） |
| §7 第 4 项「`com.magneto.feedback` 新包（6 个类）」与 L380「22 个测试文件」与 L59/L445 的告警行号——三处已被实测推翻 | Task 7 Step 4 订正 |
| §7 第 5 项 `../docs/论文章节草稿-约束投影.md` §6 回填（含选择偏倚段落） | **B3 已完成**，无需任务；Task 4 的 1.3 证据路径指向它，Task 7 Step 2 的核验顺带确认该段落仍在 |
| §7 第 2 项 `scripts/demo_midterm.sh` + `scripts/validate-katex.js` + `scripts/package.json` | demo 由 Task 2 交付；后两者 B0 已交付，Task 3 Step 5 实际调用即复核 |
| D7-b 中期 PPT | **明确不在范围内**（Global Constraints 第 2 条），Task 2 的对照表与 Task 6 的总结即为可粘贴素材 |

无缺口。

**2. Step scan**：每个 step 都是一件事且结果可核。Task 3 Step 3 给了六节的字数与必引清单而没有给正文——正文是执行者的写作，计划只钉住结构与证据。Task 2 Step 3 给了脚本的决策点而没有给脚本体。Task 6 Step 3 给了四个数字的算法与两个已知陷阱而没有给代码。

**3. Type consistency**：`count_words.py` 的输出键（`total` / `range_total`）在 Task 1 定义、Task 3 Step 1 与 Step 5 使用，一致。`demo_midterm.sh` 的收尾三行（`ELAPSED` / `BUDGET` / `VERDICT`）在 Task 2 Step 1 的 T-D9、Step 3、Step 5 与 Task 7 Step 1 使用，一致。`monthly_ledger.sh` 的四个 KEY 名在 Task 6 Step 1 与 Step 3 一致。`test_b5_acceptance.sh` 由 Task 3 创建、Task 4/5/6 追加、Task 7 补总览——每个任务都只加自己那一段，且每个任务的 Step「跑检查」都要求**前面任务的段落仍然绿**。

**4. Review Focus**：五条各自的任务内测试已就位——1 → Task 2 T-D7；2 → Task 2 T-D9 + Step 3 的预算决策规则；3 → Task 1 Step 1 的 fixture 精确断言；4 → Task 4 Step 1 的正向点名检查 + Step 4 的路径存在性循环；5 → Task 5 Step 1 的四条执行期新增项关键词检查。

**5. Proportion**：SPEC2 §4 B5 是 15 行；上游计划 D7/D8/D9 是 15 行。本计划约 300 行，主要体积在三张表（Task 3 的六节结构、Task 4 的证据路径映射、Task 6 的四个数字算法）与逐任务的验收检查清单——这些是**决策**（哪一节引哪几篇、哪个数字从哪个文件取、口径怎么定），不是正文转录。全部六份文档的正文都不在计划里。
