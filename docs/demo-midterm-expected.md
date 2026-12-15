# `scripts/demo_midterm.sh` 的预期输出

对应 SPEC2.md §4 B5 验收第 2 条：「一条命令复现 validator 案例 off vs full 对照，**≤5 min 跑完**，附预期输出片段」。

本文件里的**每一段输出都是从真实运行转录的**，不是手写的样例。转录来源：12/16 03:11—03:14 的一次真跑（当月第三次），
jar sha256 `fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99`。

## 1. 这是什么、看什么

一条命令：

```bash
set -a && . /root/.magneto/gpt.env && set +a     # 凭证只从环境读，脚本内不含密钥
bash scripts/demo_midterm.sh
```

它在 `commons-validator__CVE-2019-10086` 这一个案例上，用**同一份冻结 jar、同一个 60 s 步预算、同一条链**，
先跑 `off`（Magneto 原版行为）再跑 `full`（约束投影打开），然后打印一张并排对照表并自检时长。

看三件事，按可信度从高到低：

1. **投影分类直方图**（28 个步骤 → 20 个断点）——静态分析的结果，确定性的，重复运行不变。
2. **LLM 真实请求数 1 → 0**——机制性的：那一步被投影判为 `PASSTHROUGH`，种子由投影约束直接实例化，
   根本不进变异循环，因此不问模型。三次真跑都是 1 → 0。
3. **三项耗时**——⚠️ **单次运行读数，方向不可当主张**。见第 4 节。

## 2. 开头（前置检查与将要执行的命令）

> 下面这段转录来自 12/16 的第三次真跑，那次带了 `--keep`（为了保留产物以便核对），
> 所以末尾多一行「`--keep` 已指定：产物将保留，不删除」。**按 §1 的命令（不带 `--keep`）跑，
> 这一行会换成「跑后即删：clean_run_dir.sh 压缩日志并删 .dummy，然后整目录删除 / 已删除 …」。**
> 其余内容逐字相同。

```text
 中期检查 demo：约束投影 off vs full
════════════════════════════════════════════════════════════
 案例      : commons-validator / CVE-2019-10086
 jar       : /root/workspace/bishe/ASE2024-Magneto/runs/b4-feedback/frozen-current.jar
 jar sha256: fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99
 fuzz 预算 : 60000 ms/步 × 1 条链
 产物目录  : /root/workspace/bishe/ASE2024-Magneto/runs/demo-midterm
 时长预算  : 300 s

 前置检查：凭证 ✓  jar sha ✓  无批次在跑 ✓  磁盘可用 10164 MB ✓

 将要执行（off 在前——先有基线，对照才有方向）：
CMD=bash /root/workspace/bishe/ASE2024-Magneto/scripts/run_projection_experiment.sh --project /root/workspace/bishe/ASE2024-Magneto/Evaluation_Data/client-apps/commons-validator --cve CVE-2019-10086 --mode off --out /root/workspace/bishe/ASE2024-Magneto/runs/demo-midterm --reps 1 --first-rep 1 --fuzz-time 60000 --chains 1 --retry 1 --jar /root/workspace/bishe/ASE2024-Magneto/runs/b4-feedback/frozen-current.jar
CMD=bash /root/workspace/bishe/ASE2024-Magneto/scripts/run_projection_experiment.sh --project /root/workspace/bishe/ASE2024-Magneto/Evaluation_Data/client-apps/commons-validator --cve CVE-2019-10086 --mode full --out /root/workspace/bishe/ASE2024-Magneto/runs/demo-midterm --reps 1 --first-rep 1 --fuzz-time 60000 --chains 1 --retry 1 --jar /root/workspace/bishe/ASE2024-Magneto/runs/b4-feedback/frozen-current.jar

 收尾：调 clean_run_dir.sh 压缩并删 .dummy，再删整个产物目录；
       若运行改写了 Magneto/groundtruth 下的 pom.xml，用 git checkout -- 复原。
       --keep 已指定：产物将保留，不删除。
```

（下面两行 `CMD=` 是脚本打印的、它自己将要执行的完整命令；`--project` / `--out` / `--jar` 一律是绝对路径，
因为运行脚本把 JVM 的工作目录设成了 rep 目录，相对路径会指向别处——12/16 探针实测过这个坑，
报的是 `the input project directory must be exist`。）

## 3. 对照表与自检（原样转录）

```text
 off vs full 对照（同一份冻结 jar、同一案例、同一预算）
════════════════════════════════════════════════════════════
指标                off（原版）   full（约束投影）   来源
-----------------------------------------------------------------------------
fuzz 的链数         1             1                  report.json fuzzChainList
该链的方法数        2             2                  report.json methodCallList
投影分析的步骤总数  —             28                 summary.json per_rep（仅 full 臂做投影）
  其中断点步骤      —             20                 summary.json per_rep
本次实跑的埋点步骤  —             1                  summary.json per_rep
LLM 真实请求数      1             0                  output/llm-calls.txt → summary.json per_rep
静态分析耗时 (s)    47.3          55.4               summary.json per_rep.analysis_time_ms
fuzz 阶段耗时 (s)   13.7          10.2               summary.json per_rep.fuzz_time_ms（report.json 顶层 fuzzTime）
总耗时 (s)          61.2          65.9               summary.json per_rep.total_time_ms
最深成功步          1             1                  summary.json per_rep.total_success_step

投影分类直方图（full 臂，全部 puring 链的 28 个步骤）：
  PASSTHROUGH            1
  SIMPLE_DERIVATION      7
  COMPLEX_CONSTRUCTION   6
  UNKNOWN                14

→ LLM 真实请求 1 → 0（少 1 次，−100%）。这一项是**机制性**的：被投影判为可跳过的
  步骤，其种子由投影约束直接实例化、根本不进变异循环，因此与随机性无关，重复运行间稳定。
→ 最深成功步 1 → 1：**持平**。省掉 LLM 请求的同时没有牺牲走到的深度——这是单次 demo
  能负责的那一半主张；深度是否真能增加，得由 B3/B4 的批次数据回答。单次运行、全仓无 RNG
  播种，这张表答不了那一半。
→ 总耗时 61.2 s → 65.9 s（+8%）。⚠️ 表中三项耗时（静态分析 / fuzz 阶段 / 总耗时）都是
  **单次运行**读数：全仓无 RNG 播种（RandomUtil / InputGenerator 都是裸 new Random()），
  方差大于效应——12/16 同一配置连跑两次，这一项从 −21% 翻到了 +20%。耗时的权威口径是
  B3 的 300 轮批次（experiments/dec-deep/RESULTS.md），不是这张表。演示时请把这句一起念出来。

ELAPSED=134s
BUDGET=300s
VERDICT=PASS
```

两臂耗时：[off] 完成，耗时 65 s；[full] 完成，耗时 69 s。

## 4. 三次真跑的实测：机制类指标稳定，耗时类指标会翻向

同一配置（`--fuzz-time 60000 --chains 1`、同一份 jar）在 12/16 连跑三次：

| 指标 | 第一次 | 第二次 | 第三次（本文件转录的这次） | 稳定？ |
|---|---|---|---|---|
| LLM 真实请求（off→full） | 1 → 0 | 1 → 0 | 1 → 0 | ✅ 机制性 |
| 最深成功步 | 1 → 1 | 1 → 1 | 1 → 1 | ✅ |
| 投影步骤 / 断点 | 28 / 20 | 28 / 20 | 28 / 20 | ✅ 静态分析确定性 |
| 总耗时（off→full） | 66.1 → 52.6 s（**−21%**） | 56.7 → 67.8 s（**+20%**） | 61.2 → 65.9 s（**+8%**） | ❌ **方向翻转** |
| 脚本自检 ELAPSED | 126 s | 132 s | 134 s | ✅ 均远低于 300 s |

**这张表是演示时最该讲的一页。** 全仓无 RNG 播种（`RandomUtil` 与 `InputGenerator` 都是裸 `new Random()`），
单次运行的耗时方差大于机制效应本身。渲染器已经把这段警示直接印在耗时行后面，就是为了避免现场只放一张
「full 更快」的表、下一次演示却被自己的表反驳。耗时的权威口径是 B3 的 300 轮批次
（`experiments/dec-deep/RESULTS.md`），不是这张表。

三次都稳定的是**机制类**指标：投影分类是静态分析的确定性结果；LLM 请求数从 1 降到 0 是因为那一步被判为
`PASSTHROUGH` 而跳过、根本不进变异循环，与随机性无关。这两项才是 demo 能负责的主张。

## 5. 现场演示须知

- **凭证**：必须先 `set -a && . /root/.magneto/gpt.env && set +a`。缺 `MAGNETO_GPT_TOKEN` 时脚本会
  **非零退出并在 stderr 点名该变量**，且不会打印任何 `CMD=` 行或 `VERDICT=PASS`——不会用一张两臂全 0
  的空表冒充成功。
- **时长**：约 2 分半（三次实测 126 / 132 / 134 s）。脚本自计时并打印 `VERDICT=PASS|FAIL`，
  超过 `--budget`（默认 300 s）判 FAIL 并以退出码 1 结束——「≤5 min」由脚本自己发现，不靠人掐表。
- **花费**：约 **0.001 元/次**（off 臂 1 次真实请求、full 臂 0 次）。单价依据：B2 批次 ¥0.18 / 176 次请求、D3 批次 ¥0.77 / 746 次请求，均约 ¥0.001/次（见 `experiments/dec-screen/cost-ledger.csv` 与 `experiments/dec-deep/RESULTS.md` §1）。
- **磁盘**：中间产物约 129 MB（大头是每 rep 复制一份的 `.dummy/rt.jar`）。默认跑完调
  `scripts/clean_run_dir.sh` 压缩日志并删 `.dummy`，再整目录删除；加 `--keep` 才保留。
- **jar**：用 B4 的冻结副本 `runs/b4-feedback/frozen-current.jar`，**不重新构建**。脚本会校验 sha256，
  不符就拒跑并打印实测值——全月的结论都建立在「同一份冻结 jar」上，sha 变了就无法与任何已记录数字比较。
- **groundtruth**：运行可能就地改写版本控制内的 `Magneto/groundtruth/<vuln>/pom.xml`（12 月实测改过 4 个）。
  脚本退出时自动用 `git checkout --` 复原其中的 pom.xml 并打印改了什么；非 pom.xml 的改动**只警告不触碰**
  （那可能是人正在编辑的东西）。本案例（CVE-2019-10086）三次真跑均未触发改写。
- **不想真跑**：`--dry-run` 把全部前置检查真跑一遍、把两条命令原样打印，但不启动 JVM、不产生 rep 产物；
  `--render-table <产物目录>` 只对已有产物重印对照表，**不需要凭证**（纯后处理）。

## 6. 关于预算的说明

默认 `--fuzz-time 60000`，与 12 月全部五个批次一致，因此**不会**触发 `run_projection_experiment.sh`
的短预算告警（该告警在 L176—179，条件是 `SKIP_FUZZ=0 且 FUZZ_TIME<60000`）。计划里预留了
「若 ELAPSED 超过 300 s 就把默认预算降到 40000」的降级规则；三次实测最长 134 s，
**降级规则未触发**，默认值保持 60000。

## 7. 对照表的数字从哪来（现场被追问时的答案）

表格最后一列直接印了每个指标的来源。要点：

- **LLM 真实请求数**取自 `output/llm-calls.txt`，经 `aggregate_projection_results.py` 汇总进
  `summary.json` 的 `per_rep[].llm_calls`。这是「真实 API 请求数」口径，**缓存命中不计**，所有模式同一口径。
- **三项耗时**取自 `summary.json` 的 `per_rep[].analysis_time_ms / fuzz_time_ms / total_time_ms`。
  其中 `fuzz_time_ms` 来自 `report.json` 的顶层 `fuzzTime`（整个 fuzz 阶段），与逐链的
  `fuzzChainList[].fuzzResultMap[*].fuzzChainTime`（本案例 off 臂为 1985 ms）**是两个不同口径，不矛盾**。
- **不读 `steps.csv` 求和**。第一版实现正是这么做的，而 `steps.csv` 混了两种行——`projection-jsonl`
  （逐步埋点，只有 full 臂才产生）与 `report-json`（链级汇总，两臂都有）——结果打出来是一张
  「两臂 LLM 都是 0、耗时都是 0」的空表，看起来跑完了、其实什么都没测到。这个缺陷由
  `scripts/tests/test_demo_midterm.sh` 的 T-D19 用一个故意放了矛盾值 999 的 fixture 钉住。
- **off 臂的投影类指标显示 `—` 而不是 `0`**：off 模式不进投影路径，「off 臂找到 0 个断点」是一个
  不存在的测量结果，显示 0 会被误读成真的测到了 0。
