### 放大预算是否改变了走通结果（基线 vs 当前）

走通判据与 `cmh_analysis.py` 同源：`success_step == chain_len − 1`（`StepFuzzRunner.java:135` 的循环自 i=1 起、L253 是**赋值**而非自增）。撞预算判据：`fuzz_chain_time_ms ≥ 95% × 预算`，基线预算 60000 ms、当前预算 600000 ms（两侧各按自己的预算判定，不共用阈值）。

| 案例 | 臂 | 基线 (chain_len, success_step) 分布 | 走通 | 当前 (chain_len, success_step) 分布 | 走通 | 当前撞预算 |
|---|---|---|---|---|---|---|
| `OmegaTester__CVE-2020-13973` | off | L=4/ss=0×2, L=4/ss=2×18, L=5/ss=3×20 | 0/40 | L=4/ss=0×1, L=4/ss=2×1 | 0/2 | **未撞预算** |
| `OmegaTester__CVE-2020-13973` | full | L=4/ss=0×3, L=4/ss=2×17, L=5/ss=3×20 | 0/40 | L=4/ss=2×2 | 0/2 | **未撞预算** |
| `RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408` | off | L=3/ss=1×40 | 0/40 | L=3/ss=1×2 | 0/2 | 是 |
| `RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408` | full | L=3/ss=0×1, L=3/ss=1×39 | 0/40 | L=3/ss=1×2 | 0/2 | 是 |
| `elasticsearch-maven-plugin__CVE-2018-1002201` | off | L=5/ss=1×3, L=5/ss=3×17 | 0/20 | L=5/ss=1×1, L=5/ss=3×1 | 0/2 | 是 |
| `elasticsearch-maven-plugin__CVE-2018-1002201` | full | L=5/ss=1×20 | 0/20 | L=5/ss=1×2 | 0/2 | 是 |

**结论：放大预算未改变任何一格的走通结果。**也就是说，把逐步预算放大到基线的若干倍，没有任何一格从「走不通」变成「走通」或反之；基线预算下测不出效应，**不是因为预算不够**。

> ⚠️ 以下格子在当前预算下**未撞预算**：`OmegaTester__CVE-2020-13973`/off（均值 303,271 ms）, `OmegaTester__CVE-2020-13973`/full（均值 3,111 ms）。
> 这些格子的「行为不变」是**理所当然**的：预算本来就没卡住它们，放大预算自然也不会改变结果。它们**不能**算作「预算不是瓶颈」的证据，上面的结论只由撞了预算的格子支撑。
