# B3 深度消融（D3）证据目录

由 `scripts/collect_screen_evidence.py` 从批跑根目录归集，**只含聚合产物**：
rep 级原始产物（report.html / projection.json / gpt-cache.json 等）与 64 MB 的
`frozen.jar` 一律不入库——要复核某个数字，用下面的 jar sha256 与 git head 重跑该 rep。

## 批次溯源

- jar sha256: `a984d49fc693187664a136fc068494d62dc9732f4c75a0ed729c5c6bfd16a08b`
- git head: `f3be122d815875caf95884e0823c0d964aacfa03`
- 批跑根目录: `runs/b3-deep`（未入库，含 rep 级原始产物）

## 实验设计

- 案例数: 5（来源 [`dataset/deep5.txt`](../../dataset/deep5.txt)，由 B2 三判据 + 最大覆盖筛出，落选与排除理由见 [`dataset/excluded.md`](../../dataset/excluded.md)）
- 臂: off, full, full-noinject
- 每对每臂轮数: 20
- 总轮数: 300
- **fuzz_time: 60000 ms**（60 s 逐步骤预算，与 B2 同口径；为什么不沿用 11 月的 20—40 s 见 SPEC2 §5.4）
- chains: 2   retry: 1   timeout: 2700 s
- 完整参数矩阵: [`../dec-deep.json`](../dec-deep.json)

## 数据口径

本目录的 off / full / full-noinject 三臂数字均为**本文实测**；与之对比的 Vesta 与 Mimicry (Transfer) 是**仓库录制结果，本文未独立复现**。任何跨系统对比都必须带着这条披露一起给出，口径详见 [dataset/README.md](../../dataset/README.md)。

## 内容

| 文件 | 说明 |
|---|---|
| `status.tsv` | 逐 rep 的状态与耗时（batch_runner 产出） |
| `MANIFEST` | jar sha256 + git head + 冻结时刻 |
| `cost-ledger.csv` | 烧钱闸门台账（余额读数与阈值） |
| `tree/<pair>/<arm>/summary.json` | 该臂的聚合指标 |
| `tree/<pair>/<arm>/steps.csv` | 步骤级明细 |
| `tree/<pair>/<arm>/chains.csv` | 链级明细（含 `chain_sig`，即 CMH 的分层变量） |

共归集 48 个文件。判定规则见 [`PREREG.md`](PREREG.md)（**跑批前已 commit、事后不得修改**），统计结果见 `RESULTS.md`。分析命令固定在 PREREG.md §10。
