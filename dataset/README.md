# 统一数据集 V1

对应 [SPEC2.md](../SPEC2.md) §4 B1。本目录是阶段 B 全部实验（B2 广度筛、B3 深度消融与生产预算对照）的样本来源。

## 这是什么

`dataset_v1.csv` 收录 **84 个（客户端, 漏洞）对**，来自 49 个下游客户端工程 × 32 个上游漏洞。

选这 84 对的唯一理由是：**本系统、Vesta、Mimicry (Transfer) 三方的结果在仓库里都录全了**。
`Evaluation_Data/` 下三个 `*-evaluate` 目录各有 84 份 `result.json`，三方交集恰好也是 84——
即仓库录制的三方数据覆盖的是同一批对。只有在这个交集上，四方对比才是同一批样本上的对比。

### 三方数据口径（重要）

| 系统 | 数据来源 | 本文是否独立复现 |
|---|---|---|
| 本系统 / Magneto | **本文实测**（阶段 B 的批跑产物） | 是 |
| Mimicry (Transfer) | **仓库录制结果**（`Evaluation_Data/mimicry-evaluate/`） | **否，本文未独立复现** |
| Vesta | **仓库录制结果**（`Evaluation_Data/vesta-evaluate/`） | **否，本文未独立复现** |

Vesta 与 Mimicry 的工具本体不在本仓库内，因此这两方的数字一律按仓库里录制的
`result.json` 引用。**任何跨系统对比都必须带着这条披露一起给出**，否则会被读成
"本文复现了三个 baseline"。这一条同时写进论文第 2 章（B5）与实验章节的表注。

## 复现

```bash
# 1. 从三方 result.json + metainfo.json 生成数据集（build_status / chain_stability 为 pending）
python3 scripts/build_dataset_v1.py                    # 写 dataset/dataset_v1.csv

# 2. 生成批跑队列：84 对 × 3 次 --skip-fuzz，一批数据同时喂 build_status 与 chain_stability
python3 scripts/make_skipfuzz_queue.py --dataset dataset/dataset_v1.csv \
        --out dataset/queue-b1.tsv --reps 1                        # 先只跑 r1 量通过率
python3 scripts/make_skipfuzz_queue.py --dataset dataset/dataset_v1.csv \
        --out dataset/queue-b1-r2r3.tsv --reps 2 --first-rep 2     # 再补 r2/r3

# 3. 批跑（队列文件不入库，见下方"为什么不入库"）
scripts/batch_runner.sh --queue dataset/queue-b1.tsv --workdir runs/b1-skipfuzz \
    --jar Magneto/magneto-engine/target/magneto-engine-1.0.jar --timeout 1800

# 4. 回填两列 + 落原始签名
python3 scripts/backfill_dataset.py --dataset dataset/dataset_v1.csv \
        --batch runs/b1-skipfuzz --out dataset/dataset_v1.csv

# 5. 验收（8 条判据机械化；退出码 2 表示触发 §6 R1 而非数据错误）
python3 scripts/validate_dataset.py
```

`--skip-fuzz` 只做静态分析，**不调 LLM、不花钱**，因此本批没有烧钱闸门。

队列 TSV（`dataset/queue-*.tsv`）**不入库**：它是 `make_skipfuzz_queue.py` 从
`dataset_v1.csv` 现生成的中间产物，入库就会与生成器漂移——生成器改了而 committed
的队列还是旧的，跑出来的批次将无人能复现。真正需要留证的是 `batch_runner.sh` 写在
实验根目录的 `MANIFEST`（jar sha256 + git head）。

## 19 列的含义

| 列 | 来源 | 说明 |
|---|---|---|
| `pair_id` | 派生 | `<client_module 把 / 换成 +>__<vuln_id>`，如 `ninja+ninja-core__IO-611`。**直接用作 `batch_runner` 的 rep_id**，所以不能含 `/` |
| `client_repo` | 派生 | `client_module` 的首段 |
| `client_module` | `ours-evaluate` 路径 | 相对 `Evaluation_Data/client-apps/` 的完整路径，**可以多级**（本数据集有 32 对是多级的，最深 4 级） |
| `vuln_id` | 路径 | 即 `Magneto/groundtruth/<vuln_id>/` 的目录名，不都是 CVE 形式（如 `IO-611`、`LANG-1645`、`Zip4j-263`） |
| `upstream_ga` | `metainfo.json` | `groupId:artifactId`，共 21 个不同的上游构件 |
| `affected_versions` | `metainfo.json` | `complete_version` 列表用 `;` 拼接（最长的一格 3681 字符） |
| `vul_method_signature` | `metainfo.json` | Soot 方法签名 |
| `testcase_class` / `testcase_method` | `metainfo.json` | 见下方「多 testcase 的取值规则」 |
| `expected_throwable` | `metainfo.json` | 13 种；`null` 记为字面量 `None`（29 对），此时靠返回值校验 |
| `validate_return_value` | `metainfo.json` | `needValidateReturnValue`，31 对为 `true` |
| `ours_result` / `vesta_result` / `mimicry_result` | 三方路径 | 各自 `result.json` 的仓库相对路径。**注意三方布局方向相反**，见下 |
| `client_source_path` | 派生 | 客户端源码目录，49 个全部存在 |
| `groundtruth_path` | 派生 | 该漏洞的 groundtruth 目录（**不是** `--groundtruth` 该传的值，见下方警告） |
| `build_status` | 批跑回填 | `ok` / `failed` / `oom` / `timeout` / `skipped` |
| `chain_stability` | 批跑回填 | `stable` / `unstable`，判据见下 |
| `notes` | 生成 + 回填 | `rep_outcomes=`、`fail_reason=`、`testcase_count=` 等披露字段 |

### 三方布局方向相反

```
ours-evaluate/<客户端>/<漏洞>/result.json
vesta-evaluate/<漏洞>/<客户端>/result.json
mimicry-evaluate/<漏洞>/<客户端>/result.json
```

且客户端路径可以多级，所以归一化必须按「**首段是不是漏洞**」切分，不能按固定深度取。

⚠️ 这个方向写反了在真实数据上**也会得到 84**（三方各自都是 84 份且一一对应），
所以只有 `scripts/tests/test_build_dataset.sh` 里那个「只在 ours 出现」的 fixture
才能证明交集真的是交集。

### ⚠️ `groundtruth_path` 不是 `--groundtruth` 该传的值

`groundtruth_path` 列记的是**该漏洞的子目录**（`Magneto/groundtruth/CVE-2021-27568`），
用于溯源。而工具的 `--groundtruth` 要的是**根目录**（`Magneto/groundtruth`）：
`TestCaseService.getAllDataDir()` 列的是 ground-truth-path 的**直接子目录**，再逐个读其中的
`metainfo.json`。传成子目录会让它去 `<vuln>/src` 里找 `metainfo.json`，然后抛

```
RuntimeException: Metainfo file is not exist: .../Magneto/groundtruth/<vuln>/src
```

12/8 的试点批跑 4 轮全废在这上面。`make_skipfuzz_queue.py` 已经取父目录，并有回归测试
（T-MQ-9）守着。

### 多 testcase 的取值规则

32 个漏洞里有 **9 个带多个 testcase**（最多 5 个），其中 7 个的各 testcase 连
`vulMethodSignature` 都不同。而工具运行时是用 `RandomUtil.randomChoose(testcaseUnitList)`
**随机**挑的（见 [../docs/s5-evidence/RESULTS.md](../docs/s5-evidence/RESULTS.md) §6.3）。

数据集每对只有一行，所以必须定一个规则：

> 按 `(className, methodName)` 排序取第一个，与 `metainfo.json` 里的书写顺序无关。

选排序而不是"取文件里第一个"，是因为后者会让上游重排一次字段就静默改变数据集，
"从空目录重跑 diff 为空"这条验收也就不再成立。

被选中那个 testcase 的 `exceptedThrowable` 与 `needValidateReturnValue` 随之确定；
**共几个 testcase、以及工具实际会随机挑**，都写进 `notes`：

```
testcase_count=5; testcase_rule=sorted-by-(className,methodName)[0]; tool-picks-randomly(RandomUtil.randomChoose)
```

这意味着这 9 个漏洞的 `expected_throwable` 列只描述了多种可能之一。跑 fuzz 的实验
（B2/B3）遇到这些对时，跨轮的"配对"不是严格同条件的——这一点必须进论文的效度威胁。

## 链稳定性判据

`chain_stability` 用 **链签名集合是否相等** 判定，不用链的条数、也不用 `chain_index`：

- **条数相同不代表是同一条链**——换一条链进来、条数可以不变；
- **`chain_index` 相同更不代表**——`validator` 有 6 条 puring 链但只 fuzz 前 2 条，
  两臂的第 0 条未必对应同一条链；
- **顺序不能算进判据**——上游调用图构建启用 `set_num_threads(15)` 并发，
  [../docs/baseline-snapshot/README.md](../docs/baseline-snapshot/README.md) 就记录过
  `method-call-chain.json`「顺序不同、链集合相同」属基线既有行为。

所以 `scripts/chain_signature.py` 的口径是：

```
一条链的签名   = sha256(该链 chain 数组各方法签名以 \n 连接)[:16]
集合签名       = sha256(所有链签名排序后以 \n 连接)[:16]
chain_stability = 3 次的集合签名全部相等 ? stable : unstable
```

只取 `chain` 数组，不含 `vuls` 与 `stepScores`——后两者随运行波动，算进去会把同一条链判成不同链。

**有效签名不足 3 份时一律判 `unstable`**，不判 `stable`：只有 2 份时"集合相等"是弱证据，
而 `unstable` 的后果仅仅是该对被排除出广度筛，是保守的那一边。构建失败的对因此也记
`unstable`（枚举是封闭的），并在 `notes` 里写明 `chain_stability_undetermined(build=...)`。

3 次的原始签名落在 `chain_signatures.json`，使判定可审计。

为什么这条判据值得单独立一列：11 月的 QLExpress 案例里，同一工程同一配置重复运行，
puring 链数在 **35 / 404 / 583** 之间波动，两臂实际跑的是不同的链，于是得出
"`full` 臂 LLM 请求数反而更高"的假象（见 RESULTS.md §6.1）。`runs/v3-qlexpress`
的三个 rep 至今仍是这条判据的现成反例——`chain_signature.py` 的测试就拿它验证
"不同签名"确实能被报出来。

## `build_status` 的判定极性

取该对 3 轮里**最严重的非 ok 状态**，严重度 `oom` > `timeout` > `failed`：

- `oom` 与 `timeout` 不是"代码有问题"而是"资源不够"，它们是 SPEC2 §6 里
  **R2（3 GB 内存）与 R3（机时超预算）唯一的触发信号**。被泛化的 `failed` 掩盖掉，
  风险表就永远不会触发。
- 一轮都没跑过记 `skipped`（它没失败，它没跑）。
- 每个非 `ok` 的对都在 `notes` 里附**一行**失败原因（`fail_reason=`），按诊断价值取行：
  `Caused by:` > `Exception in thread` / `OutOfMemoryError` / `BUILD FAILURE` > `ERROR`。
  Spring 的 `ERROR` 行往往先出现，但它只说"哪一步炸了"，`Caused by` 才说"为什么炸"。

## 批跑结果（2026-12-08/09）

84 对 × 3 轮 `--skip-fuzz`，共 **252 轮**，`--mode off`、`--timeout 1800`，
全部跑在同一个冻结 jar 上（sha256 前缀 `a984d49fc6931876`，git head `f18be25f`——
即 jar 冻结时的 HEAD，其后 B0/B1 的提交没有重建 jar，故三轮代码完全一致）。

| 项 | 值 |
|---|---|
| 总机时 | **5.3 h**（均值 75 s／轮，中位 51 s，最长 545 s） |
| 磁盘峰值 | **385 MB**（边跑边清生效；不清则 252 × 82 MB ≈ 20 GB > 15 GB 可用） |
| LLM 花费 | **¥0**（`--skip-fuzz` 不调 LLM） |

### `build_status`

| 状态 | 对数 | 客户端 | 根因（取自内层日志的 `Caused by`） |
|---|---|---|---|
| `ok` | **70** | 41 个 | — |
| `failed` | 8 | CarStoreApi、axon-server-se、db、rike、son-editor | `client project package fail`——工具会对客户端跑 `mvn clean package -DskipTests`，这一步没过 |
| `failed` | 4 | JsonConfiguration、knetbuilder | `dependency tree file is not exist`——`mvn dependency:tree` 失败，见局限 1 |
| `oom` | 2 | jfinal | `OutOfMemoryError: GC overhead limit exceeded`（默认堆约 875 MB） |

**失败是完全确定的，没有一对是偶发的**：同样那 14 对三轮全败，70 对三轮全过。
所以 `build_status` 取"三轮里最严重"与取"任一轮成功"在本数据集上结论一致——
但这个规则仍然保留，因为它才是保守的那一边，而本次恰好没有偶发不代表下一批也没有。

`ok = 70 ≥ 42`，**§6 R1（构建通过率过低）未触发**，广度筛与深度消融都不需要降级。

2 个 `oom` 对未按 R2 用 `--xmx 1500m` 重试：默认堆已是物理内存的 1/4，抬到 1500 m 会把
宿主机推进 swap 拖慢整批，而 `ok=70` 本来就不缺这 2 对。按 R2 前半句记 `oom` 并排除。

### `chain_stability`

| 判定 | 对数 |
|---|---|
| `stable` | **62** |
| `unstable` | 22（= 14 个构建就没过的 + 8 个能跑但链集合跨轮不等的） |

**`ok ∩ stable = 62`，即 B2 广度筛的候选池**（只需从中选 18 对）。

能跑通但链不稳定的 8 对，三轮的链数分别是：

| pair | 三轮链数 |
|---|---|
| `wechat-ssm__CVE-2020-13956` | 748 / 680 / 476 |
| `flow__CVE-2023-43642` | 416 / 372 / 682 |
| `QLExpress__CVE-2019-10086` | 342 / 126 / 237 |
| `archivefs__CVE-2021-35516` | 17 / 78 / 44 |
| `adyen-api__CVE-2020-13956` | 50 / 8 / 43 |
| `base-starter__CVE-2022-25845` | 7 / 6 / 12 |
| `geek-framework__CVE-2022-25845` | 9 / 5 / 5 |
| `kafka-keyvalue__CVE-2020-13956` | 4 / 3 / 4 |

**`QLExpress` 正是 11 月那个假象的元凶**，这次被自己的判据抓了出来：链数在 126—342 之间
波动，两臂根本不可能跑同一条链，所以 11 月"`full` 臂 LLM 请求数反而更高"的读数无效
（见 [../docs/s5-evidence/RESULTS.md](../docs/s5-evidence/RESULTS.md) §6.1）。
注意波动不只在超大工程上：`kafka-keyvalue` 只有 3—4 条链也一样不稳。
**这条判据不是给大工程准备的特例，而是每一对都要过的筛子。**

### 候选池的多样性（B2 配额预检）

SPEC2 §4 B2 要求选出的 18 对覆盖 ≥8 个 `vuln_id`、≥3 个 `upstream_ga`、
≥3 种 `expected_throwable`（含 ≥1 个 `None`）、≥12 个 `client_repo`。
62 对的候选池本身就有：

| 维度 | 候选池内不同取值数 | B2 配额 |
|---|---|---|
| `vuln_id` | 30 | ≥8 |
| `upstream_ga` | 20 | ≥3 |
| `client_repo` | 36 | ≥12 |
| `expected_throwable` | 13（其中 `None` 20 对） | ≥3 且含 ≥1 个 `None` |

配额全部宽裕达标，B2 的选样有余地按"覆盖最多维度"来挑，不必为凑数放宽 `stable` 判据。

## `screen18.txt`：B2 广度筛的选样（12/9）

`screen18.txt` 是从 62 对的 `ok ∩ stable` 候选池里选出的 **18 对**，即 B2 那 108 轮
（18 对 × off/full 两臂 × 3 轮）的样本。生成器是 `scripts/select_screen18.py`，
选样过程与未入选清单落在 [screen18-report.md](screen18-report.md)。

```bash
python3 scripts/select_screen18.py --report dataset/screen18-report.md
```

### 规则

1. **合格池** = `build_status=ok` ∧ `chain_stability=stable` ∧ 3 轮都产出 ≥1 条链；
2. **贪心最大覆盖**：每次选「为尚未达标的维度贡献最多新取值」的对；平分时比
   「为所有维度贡献的新取值总数」，再平分按 `pair_id` 字典序；
3. 选满 18 对后**机械校验**五项配额，不达标即非零退出（不静默交付一张凑不齐多样性的表）。

「含 ≥1 个 `None`」是一项**独立**约束，不是 `expected_throwable` 种类数的一部分：
池里可以有 13 种 throwable 却一个 `None` 都没有，而 `None` 的对靠返回值校验、
走的是不同的成功判据路径，广度筛必须至少覆盖一条。

| 维度 | 配额 | 实得 |
|---|---|---|
| `vuln_id` | ≥8 | **18** |
| `upstream_ga` | ≥3 | **17** |
| `expected_throwable` | ≥3 且含 ≥1 个 `None` | **13**（含 `None` 1 对） |
| `client_repo` | ≥12 | **17** |

### 选样**不看**任何实验结果

这条是硬约束，不是风格偏好：

- 不看 fuzz 结果（`totalSuccessStep`、`report.json`、`summary.json` 等一律不读）；
- 也不看仓库录制的三方 baseline 结果（`ours_result` / `vesta_result` / `mimicry_result`）。

B2 的三判据要在**跑完之后**才算。若选样阶段就参考"这一对以前成功过"，广度筛就成了
自我实现的预言——18 对全是已知能跑通的，筛出来的 5 对自然也"能跑通"，而 B3 的
CMH 检验从选样那一刻起就带上了偏倚，且这个偏倚无法事后修正。用别人录制的 baseline
选样是同一回事的隐蔽版：那等于把 B2 的产出预设成已知答案。
`scripts/tests/test_select_screen18.sh` 的 T-SS-8 机械地禁止脚本引用结果类字段。

同理，平分不按"静态分析耗时最短"来断——那会再叠一层"偏向小而快的工程"的偏倚，
而下面局限 2 的稳定性排除已经带来同方向的偏倚了。实测合格池里单 rep 最坏
**21 min**（前两条链链长和最大 16 步 × 60 s + 静态分析 4.4 min），45 min 硬 timeout
有余量，不需要靠耗时来保安全。

### ⚠️ 跑批前就记录在案的结构性风险

`projection.json` 覆盖**全部 puring 链**而不是只被 fuzz 的那 2 条
（实测 `validator`：6 条链、28 步、20 断点 = 71.4%），所以判据②「断点率 <90%」的
分母是静态全链步数。11 月三个案例的断点率是 63.6% / 71.4% / 84.4%，可见 <90% 对
有一定规模的对是很宽松的阈值。

问题出在极小链的对上：18 对里有 **7 对的静态总步数 ≤2**，断点率只能取
0% / 50% / 100%（1 步的对只能取 0% 或 100%），判据②在这些对上由**量化**决定，
而不是由"投影有没有跳过空间"决定：

| pair | puring 链数 | 静态总步数 |
|---|---|---|
| `PLMCodeTemplate+source__CVE-2020-26217` | 1 | 1 |
| `ZingClient__Zip4j-263` | 1 | 1 |
| `base-starter__CVE-2022-45688` | 1 | 1 |
| `pdf-converter__CVE-2021-31812` | 1 | 1 |
| `Mixmicro-Components+llc-kits__CVE-2022-23596` | 1 | 2 |
| `Online_Train_Ticket_Reservation_System+Code__CVE-2021-27568` | 2 | 2 |
| `adu-test__LANG-1385` | 1 | 2 |

**没有因此改选样规则**：在看见数据前就按"预期产出率低"重选，本身就是一种结果知情的
选样，与上面那条硬约束直接冲突。按 SPEC2 原样跑完 108 轮、如实报告产出率；若通过
三判据的对不足 5 个，走 §6 R10 ②（D3 的案例数降到实际可得、**轮数保持 20 不减**），
并把这条量化事实写进 `excluded.md` 与论文的选择偏倚段落。

这段写在跑批之前，是为了让"产出率低"这件事有一个**先于数据**的解释，而不是事后
找一个听起来合理的理由。

## B2 广度筛结果（12/9）

108 轮（18 对 × off/full × 3）@60 s 实测 **3.9 h**、**¥0.18**（176 次 LLM 调用）、
**200 MB** 磁盘。逐对判据值见 [excluded.md](excluded.md)，入选的 5 对见
[deep5.txt](deep5.txt)，聚合产物见 [../experiments/dec-screen/](../experiments/dec-screen/)。

| 判据 | 结果 |
|---|---|
| ①`off` 臂 ≥2/3 轮 `totalSuccessStep>0` | 10 对通过 |
| ②断点率 <90% | 10 对通过（7 对卡在 100%） |
| ③两臂链签名集合相同 | **18 对全部通过** |
| 三条同时满足 | **9 对** → 按最大覆盖选 5 对 |

判据③全过是个有意义的结果：B1 在 `--skip-fuzz` 下测得的 `chain_stability=stable`
在真 fuzz 下依然成立，11 月 QLExpress 那类"两臂跑了不同链"的事故在**候选池层面**没有复现——
但那不是运气，是 `QLExpress__CVE-2019-10086` 本轮被判 `unstable`（链数 342/126/237）
挡在了 cohort 之外。

**但这条结论只到候选池为止，B3 勘察时发现它被写过头了（12/10 更正）**：判据③ 比的是
`puring-method-call-chain.json` 里**全部** puring 链的集合签名，而 `--chains 2` 只 fuzz
其中 2 条。**候选池相同不蕴含两臂被比较的是同一批链。**实测 `RuoYi…__CVE-2020-5408`
（22 条 puring 链，两臂候选池 `set_sig` 完全相同 = `c59a0de9a22bfe87`）：`off` 臂 3 轮
抽中了 **3** 条不同链，`full` 臂只抽中 **2** 条，其中 `3b7d8556f154c2bf` 只在 `off` 臂被 fuzz 过。

17 对里只有这 1 对出现该现象：puring 链数为 1 的 9 对天然确定；`OmegaTester`(7)、
`bean-query`(8)、`jerry-core`(5)、`tcpser4j`(24) 在 3 轮里抽中的都是同 2 条且两臂交集完整。
所以准确的表述是：**`chain_stability` 是候选池稳定性的有效预测因子，对被 fuzz 子集的
稳定性只提供了较弱的证据**（3 轮 × 17 对里 1 对失守）。QLExpress 那类事故的**隐蔽版本**
确实复现了一次，只是程度轻得多。

B3 的处置：不改设计，按链签名分层本身能吸收它（单臂独有的链成为薄层被剔除并告警），
但吸收不等于披露——`cmh_analysis.py` 会输出 `chain_selection` 诊断，逐案例列出两臂各自
被 fuzz 的链集合与仅单臂出现的签名，并给出专属 WARNING。根治办法（把 `--chains` 提到
覆盖全部 puring 链）实测需 43 h，其中 RuoYi 一对独占 31.5 h，超出窗口，故未采纳。

### 上面那段跑批前的预测，兑现了多少

预测「7 对静态总步数 ≤2 → 断点率被量化决定」，实测断点率 = 100% 而卡在判据②的
**正好也是 7 对**，但只有 5 对与预测重合：

| | 对 |
|---|---|
| 预测中且实测 100% | `Mixmicro…CVE-2022-23596`、`Online_Train…`、`PLMCodeTemplate…`、`ZingClient…`、`adu-test…` |
| 预测中但实测 **0.0%** | `base-starter`、`pdf-converter`（唯一那步不是断点） |
| 未预测到却实测 100% | `Mixmicro…CVE-2021-35516`（9 步）、`WxJava…CVE-2021-43859`（5 步） |

结论：量化效应确实存在、且是判据②的主要杀手，但「步数少 → 必然 100%」这个更强的
推断不成立。预测的方向对、强度过头——照原样记录下来，不改写成"预测准确"。

### 一对在跑批后被移出 cohort

`UltraPlaytime__CVE-2023-34453` 两臂 × 3 轮全部确定性失败于上游
`FuzzContext.getContext(FuzzContext.java:78)` 的 `assertNotNull`——testcase 执行后的
`runStateTable` 里没有该链漏洞方法 `<org.xerial.snappy.BitShuffle: byte[] shuffle(int[])>`
第 0 个参数的状态项，于是在进入任何 fuzz 步骤之前就抛 `AssertionError`。
6/6 轮同一栈、两臂一致、非资源问题、发生在阶段 A/B 均未改动的代码里。

因此本批 `exit-status=0` 的 rep 是 **102/108**，未达 SPEC2 §4 B2 的 ≥103 线
（失败 6 > 5，字面上触发 §6 R2，但 R2 的处置 `--xmx 1500m` 重试针对 OOM，此处不适用；
重跑亦无意义）。经朱一丁 12/9 确认按**接受并披露**处置：该对以
`screen_b2.py --exclude-pair '<pair>=<理由>'` 显式移出 cohort，而不是把 `--max-bad-reps`
从 5 抬到 6 让数字过关。移出后 cohort 记为 **17 对 / 102 rep 全部 ok**。
该对 `off_success=0/3`，即使留在 cohort 也过不了判据①，**排除不改变 `deep5.txt` 的组成**。

顺带一条对 B3 有用的观察：`CVE-2023-34453` 有 5 个 testcase、各对应一个不同的
`shuffle` 重载，而 `VulCallChainFinder` 的 `methodSigTestcaseUnitMap` 是**按方法签名**
索引的（`VulCallChainFinder.java:40`），所以链拿到的 testcase 列表已按签名过滤过——
"工具随机挑 testcase 会挑到不匹配的重载"这个直觉是**错的**（同样 5 testcase 的
`tcpser4j` 6 轮全过即为反证）。真正的失效点是 testcase 执行后压根没记录到那个参数的状态。
局限 3 的措辞据此收紧，见下。

## 已知局限

1. **`build_status` 测的是本机的构建环境，不只是工程本身能不能被分析。**
   Maven 3.8.1+ 默认封禁 `http://` 仓库（`maven-default-http-blocker`），而 49 个客户端里
   **27 个的 pom 声明了 http 仓库**（涉及 47 对）。声明 ≠ 一定失败，只在实际需要从该仓库
   取件时才炸——实测真正卡在 `dependency tree file is not exist` 的只有 **4 对**。
   但这 4 对的 `failed` 反映的是"2026 年的 Maven 策略 + 那些老仓库现在还在不在"，
   不是"这个客户端不适合做实验"。同理，8 对 `client project package fail` 是工具内嵌的
   `mvn clean package -DskipTests` 没过，也属于构建环境问题。
   论文里报告样本量时必须带上这一条。
2. **失败高度集中在多级客户端路径（Maven 子模块）上。**
   8 个 `client project package fail` 的对**全部**是多级路径；多级客户端通过率
   **69%（22/32）**，单级 **92%（48/52）**。子模块脱离父 pom 单独构建本来就更容易失败。
   后果是数据集会**系统性地偏向单模块工程**——这一点必须和 §6 R10 的
   "稳定性排除导致样本偏向小、稳、低断点率工程"一起写进选择偏倚段落。
   （注：先前按"pom 里有 `<parent>` 且父 pom 不在本地"这个启发式点名的 3 个客户端
   ——`Online_Train_Ticket_Reservation_System/Code`、`RuoYi-Vue-Multi-Tenant/multi-tenant-server`、
   `weblaf/modules/core`——实测**全部通过且 stable**，所以那个启发式不是有效的失败预测因子，
   此处只保留实测的通过率差异。）
3. **9 个漏洞有多个 testcase 而工具随机挑**，见上。
   B2 之后收紧这条的措辞：`StepFuzzRunner.java:105` 的 `RandomUtil.randomChoose(testcaseUnitList)`
   确实是无播种随机，但 `testcaseUnitList` 来自 `chain.getTestcaseMap()`，而
   `VulCallChainFinder.java:40` 的 `methodSigTestcaseUnitMap` 是**按漏洞方法签名**索引的——
   即链拿到的候选 testcase 已按签名过滤，不会挑到"重载不匹配"的那个
   （同样 5 个 testcase、5 个不同重载的 `tcpser4j` 6 轮全过即为反证）。
   所以跨轮不同条件的风险仍然存在（同签名的多个 testcase 之间仍会随机挑），
   但**不是**"随机挑到不匹配的重载"。原先的措辞把机制说错了，据此更正。
4. **`build_status=ok` 是在 `--skip-fuzz` 下测的，它只保证"静态分析能跑完"，不保证"这一对能被 fuzz"。**
   `--skip-fuzz` 根本不会走到 `FuzzContext`，而 B2 实测 `UltraPlaytime__CVE-2023-34453`
   （B1 记为 `ok` ∧ `stable`）在两臂 6 轮里全部在 `FuzzContext` 构造阶段就抛 `AssertionError`。
   也就是说 62 对的候选池里可能还藏着别的"静态能过、动态跑不起来"的对，B1 的筛子看不见它们。
   B2 的 18 对里只撞到 1 对（约 6%），但这个比例是从 18 对估的，置信区间很宽。
   论文里报告"可用样本量"时必须区分这两层：能静态分析的 70 对 ≠ 能 fuzz 的对数。
5. 三方 baseline 的结果是录制值，本文未独立复现，见上。
6. **`build_status` 的三轮全过／全败意味着本批没有测到偶发性。**
   这不等于偶发性不存在——它只说明"能不能构建"是确定的，而链集合的稳定性
   （`chain_stability`）在 8 个能跑通的对上确实不稳定。两者是不同层面的可复现性，
   不要混为一谈。
7. **跑批会改写版本控制里的 `Magneto/groundtruth/<vuln>/pom.xml`。**
   `TestcaseRunner.compileTestcaseProject()` 每轮都调 `POMParser.updatePOMFileVersion()`
   （`POMParser.java:44`—`71`，**写回磁盘**）把该 pom 的依赖版本改成**当前客户端声明的版本**，
   然后才编译 testcase。这是必需行为——testcase 必须在客户端实际依赖的那个版本上跑，
   否则漏洞可能根本不在场。B2 的 18 对跑完后有 **7 个 pom 被改**（其余 11 个漏洞的版本
   本来就和客户端一致）。
   对结果**没有**影响：批次严格串行，每轮都是"先改版本、再编译、再跑"，
   所以每一轮用的都是自己客户端的正确版本。
   但有两点后果必须记住：
   - **跑完批次要 `git checkout -- Magneto/groundtruth/`**，否则这些运行产物会被当成
     有意修改提交上去（工具下次运行会自己重新写对，还原没有任何代价）；
   - 这是一个**跨对共享的可变状态**：若两个客户端对同一个漏洞声明了不同版本，
     而它们的轮次交错执行，后写的会覆盖先写的。B2/B3 的队列都是"同一对的所有轮次连续排"
     且批次串行，所以安全——但这是**排序带来的安全，不是设计带来的安全**。
     1 月做并行化时必须先解决它（每对一份 groundtruth 副本，或加文件锁）。
