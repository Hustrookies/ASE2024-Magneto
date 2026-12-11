# B3 生产预算对照（D4）证据目录

由 `scripts/collect_screen_evidence.py` 从批跑根目录归集，**只含聚合产物**：
rep 级原始产物（report.html / projection.json / gpt-cache.json 等）与 64 MB 的
`frozen.jar` 一律不入库——要复核某个数字，用下面的 jar sha256 与 git head 重跑该 rep。

## 批次溯源

- jar sha256: `a984d49fc693187664a136fc068494d62dc9732f4c75a0ed729c5c6bfd16a08b`
- git head: `4b9de77b8e75be7362cb2ae7ecef429a723428e7`
- 批跑根目录: `runs/b3-budget`（未入库，含 rep 级原始产物）

## 实验设计

- 案例数: 3（来源 [`dataset/budget3.txt`](../../dataset/budget3.txt)，选择依据见 [`../dec-deep/PREREG.md`](../dec-deep/PREREG.md) §1.2：只有 60 s 预算真的卡住的对，把预算放大 10 倍才可能改变结果）
- 臂: off, full
- 每对每臂轮数: 2
- 总轮数: 12
- **fuzz_time: 600000 ms**（生产预算对照；`--chains 1`、硬 timeout 45 min）
- chains: 1   retry: 1   timeout: 2700 s
- 完整参数矩阵: [`../dec-budget.json`](../dec-budget.json)

## 数据口径

本目录的 off / full 两臂数字均为**本文实测**；与之对比的 Vesta 与 Mimicry (Transfer) 是**仓库录制结果，本文未独立复现**。任何跨系统对比都必须带着这条披露一起给出，口径详见 [dataset/README.md](../../dataset/README.md)。

## 内容

| 文件 | 说明 |
|---|---|
| `status.tsv` | 逐 rep 的状态与耗时（batch_runner 产出） |
| `MANIFEST` | jar sha256 + git head + 冻结时刻 |
| `cost-ledger.csv` | 烧钱闸门台账（余额读数与阈值） |
| `tree/<pair>/<arm>/summary.json` | 该臂的聚合指标 |
| `tree/<pair>/<arm>/steps.csv` | 步骤级明细 |
| `tree/<pair>/<arm>/chains.csv` | 链级明细（含 `chain_sig`，即 CMH 的分层变量） |

共归集 21 个文件。**n=12 不具任何假设检验功效，仅方向性检查**，不得据此做显著性声称；四项指标（`totalTime` / `analysisTime` / `fuzzTime` / LLM 请求数）的均值 ± 标准差见 `RESULTS.md`。
