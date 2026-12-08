# runs/ —— 实验运行目录

本目录存放 `scripts/run_projection_experiment.sh` 与 `scripts/batch_runner.sh` 的原始运行产物。
**除本文件外全部不纳入版本控制**（见 `.gitignore` 的 `runs/*`）；结论性数据固化在 `docs/` 下。

## ⚠️ `v3-*` 批次的 `projection-steps.jsonl` 是有损的，不得直接用于统计

`runs/v3-validator`、`runs/v3-idworker`、`runs/v3-qlexpress` 三个批次产出于
**2026-11-21 03:54—04:30**，而修复"构造即截断"缺陷的 commit `5c2c92ac` 提交于
**同日 04:49:47**——也就是说，**这三个批次全部早于修复**。

按各 rep 的 `exit-status` mtime 实测（12/8 复核，此前本文写的"04:00—04:05、早约 48 分钟"
是把三批混成了一个区间，qlexpress 的实际余量要小得多）：

| 批次 | 产出区间 | 距 `5c2c92ac`(04:49:47) |
|---|---|---|
| `v3-validator` | 03:54:29 — 04:13:52 | 约 36 分钟 |
| `v3-idworker` | 04:15:10 — 04:21:24 | 约 28 分钟 |
| `v3-qlexpress` | 04:22:51 — 04:30:38 | **约 19 分钟** |

余量最小的 qlexpress 也只有 19 分钟，但结论不依赖余量大小：commit 时间就是代码生效时间，
04:30 之前跑的任何一轮用的都是**未修复**的 `ProjectionStepLog`。

缺陷的表现：`ProjectionStepLog` 在 CVE 循环内被逐链构造，而构造即截断文件，
于是 jsonl 里**只剩最后一条链**的记录。实测 `v3-validator/full` 的 5 个 rep
**全部**呈现同一形态：

| rep | `run.log` 标记行 | `projection-steps.jsonl` | 缺失 |
|---|---|---|---|
| rep1 | 5 条（chain-0 ×1 + chain-1 ×4） | 4 条（只有 chain-1） | `chain-0/step1`，kind = **PASSTHROUGH** |
| rep2 | 2 条 | 1 条 | `chain-0/step1` |
| rep3—rep5 | 各 5 条 | 各 4 条 | 同上 |

丢的恰恰是 **PASSTHROUGH**——即"完全不调 LLM、跳过定向 fuzz"的那类步骤，
正是约束投影这一创新点最核心的信号。**用这批 jsonl 算跳过率会系统性偏低。**

## 再分析这些批次时必须遵守

1. **以 `run.log` 的 `[projection-step]` 行为权威源**，不要用 jsonl。
   `scripts/aggregate_projection_results.py` 已经这么做，11 月报告的跳过／升级统计就是从日志恢复的。
2. **不要删 `run.log`**。`scripts/clean_run_dir.sh` 会把它压成 `run.log.gz`，
   聚合脚本能透明读取，压缩前后三产物（`steps.csv`/`chains.csv`/`summary.json`）sha256 逐一相同。
3. 若 `run.log` 与 `run.log.gz` 都不存在，聚合脚本**默认非零退出**而不是静默回退到 jsonl。
   确需兜底时显式加 `--allow-jsonl-fallback`，此时会对 `v3-*` 这类有损产物打印 WARNING。
4. `success_step`、LLM 请求数、fuzz 耗时来自 `output/report.json` 与 `output/llm-calls.txt`，
   **未受该缺陷影响**——受影响的只有 jsonl 派生的跳过／升级计数。

## 当前代码无此缺陷（12/7 复核）

12 月 7 日曾误把上述现象当成活缺陷重新排查，结论是**修复有效**，证据：

- 给 `ProjectionStepLog` 构造函数临时插桩后跑一轮 validator，两次构造分别输出
  `firstTime=true setSize=1` 与 `firstTime=false setSize=1`，同一 `AppClassLoader`
  ——守卫按设计生效，第二次构造**没有**截断；
- 该轮新产物的 jsonl 有 4 条记录、**含 chain-0 的 PASSTHROUGH**，与 `run.log` 标记行完全一致；
- `ProjectionStepLogTest` 5 项全绿，其中 `aSecondLogOnTheSameRunDoesNotWipeTheFirst`
  正是针对该缺陷的回归测试。

插桩代码与临时测试随后已删除，jar 重建并确认不含诊断字节码。

> 方法论教训（已写入 SPEC2 铁律）：**不要用历史产物诊断当前代码**。
> 任何基于旧运行数据的缺陷判定，都要先核对该数据的产出时间与被测代码的提交时间。

## 磁盘

单个 rep 约 82 MB，其中 **`.dummy/rt.jar` 占 61 MB**（每轮都复制一份 JDK 运行时），
`run.log` 占约 19 MB。阶段 B 全月约 700 轮，不清理需 58 GB，而本机可用磁盘约 15 GB。

聚合完成后执行：

```bash
scripts/clean_run_dir.sh runs/<实验名>       # 删 .dummy + gzip run.log
```

单个 rep 可从 82 MB 降到约 1.9 MB（实测 `v3-validator/full/rep1`：81M → 1.9M，
`run.log` 18M → `run.log.gz` 1.6M）。`output/`、`exit-status`、`application.properties`、
`jar-sha256.txt`、`git-head.txt` 一律保留——它们是聚合与一致性校验的输入。
