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

## 已知局限

1. **`build_status` 测的是本机的构建环境，不只是工程本身能不能被分析。**
   Maven 3.8.1+ 默认封禁 `http://` 仓库（`maven-default-http-blocker`），而 49 个客户端里
   **27 个的 pom 声明了 http 仓库**（涉及 47 对）。声明 ≠ 一定失败，只在实际需要从该仓库
   取件时才炸——实测真正卡在依赖解析的只有少数几对，但这些对的 `failed` 反映的是
   "2026 年的 Maven 策略 + 那些老仓库现在还在不在"，不是"这个客户端不适合做实验"。
   论文里报告样本量时必须带上这一条。
2. **多级客户端路径多半是 Maven 子模块**，父 pom 不在本地时无法独立解析依赖
   （`Online_Train_Ticket_Reservation_System/Code`、`RuoYi-Vue-Multi-Tenant/multi-tenant-server`、
   `weblaf/modules/core` 三个已确认父 pom 缺失）。
3. **9 个漏洞有多个 testcase 而工具随机挑**，见上。
4. 三方 baseline 的结果是录制值，本文未独立复现，见上。
