#!/usr/bin/env python3
"""D4（生产预算对照）的四项指标方向性检查——按 PREREG §1.2 与修正案 A3 的口径。

用法：
  budget_analysis.py --evidence experiments/dec-budget/tree
                     --out experiments/dec-budget/budget.json
                     --md  experiments/dec-budget/budget.md

**这个脚本存在的唯一理由是禁止手抄。** PREREG §10 明令 RESULTS.md 的数字必须由生成的
片段拼装：本项目已两次因凭印象写数字出错（B0 的"Tests run 158"、B2 的"559 项断言"）。
D4 只有 12 轮、24 个 summary.json 字段要誊，正是最容易"看一眼就写"的地方。

A3.2 裁定的估计量（**逐对配对、案例间分层**）：

    dₖ = mean(M | off, 案例 k) − mean(M | full, 案例 k)      k = 1,2,3
    D   = (d₁+d₂+d₃)/3        s_d = √(Σ(dₖ−D)²/2)          ← n−1 口径
    95% CI = D ± 4.302652729911275 · s_d/√3                 ← t(0.975, df=2)

为什么不做 6 vs 6 的两样本 Welch 区间：三个案例的 totalTime 量级本身差数倍，
合并后 SD 由**案例间差异**主导，区间宽度反映的是"选了哪三个案例"而不是"臂有没有差别"。
Welch 还会给出更窄（df≈10、t≈2.23）因而更"像有结论"的区间——A3 特意选了更宽的那个。

**D4 不得做任何显著性声称**（PREREG §9 第 4 条）。df=2 的区间说"没有功效"，
与 n=12 说"没有功效"是同一件事的两种说法，输出里两处都写。
"""
import argparse
import csv
import json
import math
import sys
from collections import Counter
from pathlib import Path

# t(0.975, df=2)。df=2 的 t 分布有闭式 CDF：F(t) = 1/2 + t/(2√(2+t²))，
# 代回可得 F(4.302652729911275) = 0.975（test_budget_analysis.sh 会验这一点）。
T_CRIT_DF2 = 4.302652729911275

# PREREG §1.2 固定：3 对 × 2 臂 × 2 轮 = 12。案例数不是自由参数——
# 它决定 df，而 df 决定 t 临界值。多一对少一对都必须硬失败，不能悄悄换个临界值。
N_PAIRS_EXPECTED = 3
REPS_PER_CELL_EXPECTED = 2
DF = N_PAIRS_EXPECTED - 1

# D4 只有 off / full 两臂。树里若混进 full-noinject（D3 的第三臂），
# 说明 --evidence 指错了目录；静默忽略会得到一份看着完整、其实比错对象的报告。
ARMS = ("off", "full")

# (报告里的名字, summary.json 的键, 单位)。顺序即 §1.2 要求的呈现顺序，
# analysisTime 紧跟 totalTime **单列**——它是投影机制的主要开销所在。
METRICS = (
    ("totalTime", "total_time_ms", "ms"),
    ("analysisTime", "analysis_time_ms", "ms"),
    ("fuzzTime", "fuzz_time_ms", "ms"),
    ("LLM 请求数", "llm_calls", "次"),
)
METRIC_KEYS = tuple(k for _label, k, _unit in METRICS)

NO_POWER_NOTE = (
    "**n=12（3 对 × 2 臂 × 2 轮）不具任何假设检验功效**，本节仅为**方向性检查**；"
    "按 PREREG §9 第 4 条，**不得**对 D4 做任何显著性声称。"
    "下面每个区间的自由度都是 df=2（n=3 对），t 临界值 4.302652729911275——"
    "区间宽是样本量的算术后果，不是数据不干净。"
)

POOLED_NOTE = (
    "合并三对的 SD 由**案例间**量级差异主导（OmegaTester / RuoYi / elasticsearch 的 "
    "`totalTime` 本就差数倍），**不代表运行间波动**；要看运行间波动请读上面逐 "
    "(案例, 臂) 的 n=2 主表。此注与聚合器里 `chain_level_pooled` 的口径一致。"
)

DEGENERATE_NOTE = (
    "三个案例的差值恰好相同（s_d=0），**区间宽度为 0**：这是 n=3 的算术后果，"
    "而不是精确性。按 PREREG A3.2 第 2 条，此时**不得**写成「下界 >0」。"
)


class BudgetError(Exception):
    """证据目录不完整或与 PREREG §1.2 的设计不符。"""


def _read_summary(path):
    if not path.is_file():
        raise BudgetError(
            f"{path} 不存在。D4 的每一格 (案例, 臂) 都必须有 summary.json；"
            f"若该格尚未聚合，先用 scripts/aggregate_projection_results.py 重跑该 mode-dir。")
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise BudgetError(f"{path} 不可解析: {exc}") from exc


def load(tree, reps_expected=REPS_PER_CELL_EXPECTED):
    """读取 3 对 × 2 臂的 summary.json，全量校验后才返回——不留半成品。"""
    if not tree.is_dir():
        raise BudgetError(f"证据目录不存在: {tree}")

    pairs = sorted(p.name for p in tree.iterdir() if p.is_dir())
    if not pairs:
        raise BudgetError(f"{tree} 下没有任何案例目录")
    if len(pairs) != N_PAIRS_EXPECTED:
        raise BudgetError(
            f"PREREG §1.2 固定 D4 为 {N_PAIRS_EXPECTED} 对，实际发现 {len(pairs)} 对: "
            f"{', '.join(pairs)}。df 由案例数决定（df = 对数 − 1 = {DF}），"
            f"对数变了 t 临界值就不成立了，故拒绝分析。")

    cells, problems = {}, []
    for pair in pairs:
        found = sorted(p.name for p in (tree / pair).iterdir() if p.is_dir())
        extra = [a for a in found if a not in ARMS]
        if extra:
            problems.append(
                f"{pair}: 出现 D4 设计之外的臂 {', '.join(extra)}（D4 只有 {' / '.join(ARMS)}）。"
                f"若这是 D3 的证据目录，--evidence 指错了。")
        missing = [a for a in ARMS if a not in found]
        if missing:
            problems.append(f"{pair}: 缺臂 {', '.join(missing)}")
            continue

        for arm in ARMS:
            summary = _read_summary(tree / pair / arm / "summary.json")
            across = summary.get("across_reps") or {}
            for _label, key, _unit in METRICS:
                block = across.get(key)
                if not isinstance(block, dict):
                    problems.append(
                        f"{pair}/{arm}: across_reps 缺 `{key}`。这一格多半是**旧聚合器**产出的"
                        f"（totalTime / analysisTime 的跨轮聚合是 B3 才加的）——"
                        f"请用当前 scripts/aggregate_projection_results.py 对该 mode-dir "
                        f"重新聚合后再跑本脚本。")
                    continue
                if block.get("n") != reps_expected:
                    problems.append(
                        f"{pair}/{arm}: `{key}` 的 n={block.get('n')}，"
                        f"PREREG §1.2 要求每对每臂 {reps_expected} 轮。"
                        f"不得用不等样本量硬凑（同 §5.3 的纪律）。")
                if block.get("mean") is None:
                    problems.append(f"{pair}/{arm}: `{key}` 的 mean 为空，该格没有可用数据")
            cells[(pair, arm)] = summary

    if problems:
        raise BudgetError(
            "D4 证据与 PREREG §1.2 的设计不符，拒绝分析（宁可不产出，也不产出一份"
            "看着完整的错报告）:\n  " + "\n  ".join(problems[:20])
            + ("\n  …" if len(problems) > 20 else ""))
    return pairs, cells


def mean(values):
    return sum(values) / len(values) if values else None


def sample_stdev(values):
    """样本标准差（n−1）。少于 2 个样本返回 None——与聚合器 stat_block 同口径。"""
    if len(values) < 2:
        return None
    mu = mean(values)
    return math.sqrt(sum((v - mu) ** 2 for v in values) / (len(values) - 1))


def paired_difference(ds):
    """A3.2：对逐对差值 dₖ 求均值与 t(df=2) 区间。

    入参 `ds` **就是报告主表里显示的那一列 dₖ**，不在这里另算一遍 a−b。
    早先的版本从 (mean_off, mean_full) 元组独立重算差值，于是显示列与统计量是两组数：
    把显示列的方向改反（变异 M6）时 D / CI 全都照旧正确，98 项断言一条不红，
    而报告会印出「dₖ = −1000 但 D = +1000」这种自相矛盾却各自自洽的组合。
    """
    D = mean(ds)
    s_d = sample_stdev(ds)
    if s_d is None:                      # 理论上到不了：对数已固定为 3
        raise BudgetError(f"案例数 {len(ds)} 不足以计算 s_d")
    half = T_CRIT_DF2 * s_d / math.sqrt(len(ds))
    # s_d == 0 -> 区间退化为一点。此时下界确实等于 D，若 D>0 常规分支会印出「下界 >0」，
    # 读起来像一个极精确的结论，其实只是三个差值恰好相同的算术巧合。A3.2 第 2 条禁止。
    degenerate = (s_d == 0)
    if degenerate:
        verdict = "退化（区间宽度为 0）"
    elif D - half > 0:
        verdict = "下界 >0"
    else:
        verdict = "跨越 0"
    return {"d_per_pair": ds, "D": D, "s_d": s_d,
            "ci_low": D - half, "ci_high": D + half, "ci_width": 2 * half,
            "df": DF, "degenerate": degenerate, "verdict": verdict}


def pooled_across_pairs(pairs, cells, arm, key, reps_expected):
    """逐臂合并三对的 n=6 描述统计（§1.2 的字面要求），取值来自 per_rep 而非 across_reps。"""
    values = []
    for pair in pairs:
        for row in cells[(pair, arm)].get("per_rep") or []:
            if row.get("exit_status") != 0:
                continue
            v = row.get(key)
            if v is not None:
                values.append(v)
    expected = len(pairs) * reps_expected
    if len(values) != expected:
        raise BudgetError(
            f"{arm} 臂合并后只有 {len(values)} 个 `{key}` 取值，应为 {expected}"
            f"（{len(pairs)} 对 × {reps_expected} 轮）。per_rep 里缺这个字段说明该 mode-dir "
            f"是旧聚合器产出的，请重新聚合。")
    return {"n": len(values), "mean": mean(values), "stdev": sample_stdev(values),
            "min": min(values), "max": max(values)}


# 「撞预算」阈值：fuzz_chain_time ≥ 95% 的逐步预算。留 5% 余量是因为 maxFuzzTime 是
# **逐步**预算、最后一步可以冲过线（实测 604154 ms 对 600000 ms 预算）。
SATURATION_FRACTION = 0.95


def _read_chains(path, what):
    if not path.is_file():
        raise BudgetError(f"{path} 不存在（{what}）——无法比较链级结果")
    with path.open(newline="", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))
    if not rows:
        raise BudgetError(f"{path} 为空（{what}）")
    for r in rows:
        for col in ("chain_len", "success_step", "fuzz_chain_time_ms"):
            if r.get(col) in (None, ""):
                raise BudgetError(f"{path}: 缺 `{col}` 的值，无法判定走通与撞预算")
    return rows


def cell_outcome(rows, budget_ms):
    """一格的链级结果。走通判据 `success_step == chain_len − 1`，与 cmh_analysis.py 同源。"""
    dist = Counter((int(r["chain_len"]), int(r["success_step"])) for r in rows)
    walked = sum(n for (clen, ss), n in dist.items() if ss == clen - 1)
    sat = sum(1 for r in rows
              if float(r["fuzz_chain_time_ms"]) >= SATURATION_FRACTION * budget_ms)
    return {"n": len(rows), "walked": walked, "walk_fraction": walked / len(rows),
            "distribution": [{"chain_len": c, "success_step": s, "count": n}
                             for (c, s), n in sorted(dist.items())],
            "n_saturated": sat, "saturated": sat == len(rows),
            "mean_fuzz_chain_time_ms":
                sum(float(r["fuzz_chain_time_ms"]) for r in rows) / len(rows)}


def mechanism(current_tree, baseline_tree, pairs, budget_ms, baseline_budget_ms):
    """D4 存在的理由：放大预算到底有没有改变走通结果（PREREG §1.2 的选样前提）。

    基线与当前用**各自**的预算判定撞线：D3 是 60 s、D4 是 600 s。共用一个阈值会让
    基线那侧的 `saturated` 全部失真（60 s 跑出的 68 s 用 600 s 的线去量，永远"未撞"），
    而这个字段是会写进 JSON 的。
    """
    cells, problems = [], []
    for pair in pairs:
        for arm in ARMS:
            base_p = baseline_tree / pair / arm / "chains.csv"
            if not base_p.is_file():
                problems.append(f"baseline 缺 {pair}/{arm}/chains.csv")
                continue
            base = cell_outcome(_read_chains(base_p, "基线"), baseline_budget_ms)
            cur = cell_outcome(_read_chains(current_tree / pair / arm / "chains.csv",
                                           "当前"), budget_ms)
            cells.append({"pair": pair, "arm": arm, "baseline": base, "current": cur,
                          "walked_baseline": base["walked"], "walked_current": cur["walked"],
                          "saturated_current": cur["saturated"],
                          "changed": base["walk_fraction"] != cur["walk_fraction"]})
    if problems:
        raise BudgetError(
            "baseline 证据不完整，拒绝对比——只比能比上的那几格，会得出一个"
            "「预算没改变任何结果」的假结论:\n  " + "\n  ".join(problems))
    changed = [c for c in cells if c["changed"]]
    return {"budget_ms": budget_ms, "baseline_budget_ms": baseline_budget_ms,
            "saturation_fraction": SATURATION_FRACTION,
            "cells": cells, "n_changed": len(changed),
            "changed_cells": [{"pair": c["pair"], "arm": c["arm"]} for c in changed],
            "verdict": "改变了至少一格" if changed else "未改变任何一格"}


def fmt_dist(cell):
    return ", ".join(f"L={d['chain_len']}/ss={d['success_step']}×{d['count']}"
                     for d in cell["distribution"])


def render_mechanism(m):
    L = ["### 放大预算是否改变了走通结果（基线 vs 当前）", "",
         "走通判据与 `cmh_analysis.py` 同源：`success_step == chain_len − 1`"
         "（`StepFuzzRunner.java:135` 的循环自 i=1 起、L253 是**赋值**而非自增）。"
         f"撞预算判据：`fuzz_chain_time_ms ≥ {m['saturation_fraction']:.0%} × 预算`，"
         f"基线预算 {m['baseline_budget_ms']} ms、当前预算 {m['budget_ms']} ms"
         "（两侧各按自己的预算判定，不共用阈值）。", "",
         "| 案例 | 臂 | 基线 (chain_len, success_step) 分布 | 走通 | "
         "当前 (chain_len, success_step) 分布 | 走通 | 当前撞预算 |",
         "|---|---|---|---|---|---|---|"]
    for c in m["cells"]:
        L.append(f"| `{c['pair']}` | {c['arm']} | {fmt_dist(c['baseline'])} "
                 f"| {c['walked_baseline']}/{c['baseline']['n']} | {fmt_dist(c['current'])} "
                 f"| {c['walked_current']}/{c['current']['n']} "
                 f"| {'是' if c['saturated_current'] else '**未撞预算**'} |")
    L.append("")
    if m["n_changed"]:
        named = ", ".join(f"`{c['pair']}`/{c['arm']}" for c in m["changed_cells"])
        L.append(f"**结论：放大预算{m['verdict']}的走通结果**——变化出现在 {named}。")
    else:
        L.append(f"**结论：放大预算{m['verdict']}的走通结果。**"
                 "也就是说，把逐步预算放大到基线的若干倍，没有任何一格从「走不通」变成「走通」"
                 "或反之；基线预算下测不出效应，**不是因为预算不够**。")
    unsat = [c for c in m["cells"] if not c["saturated_current"]]
    if unsat:
        L += ["", "> ⚠️ 以下格子在当前预算下**未撞预算**："
              + ", ".join(f"`{c['pair']}`/{c['arm']}"
                          f"（均值 {c['current']['mean_fuzz_chain_time_ms']:,.0f} ms）"
                          for c in unsat) + "。",
              "> 这些格子的「行为不变」是**理所当然**的：预算本来就没卡住它们，"
              "放大预算自然也不会改变结果。它们**不能**算作「预算不是瓶颈」的证据，"
              "上面的结论只由撞了预算的格子支撑。"]
    return "\n".join(L)


def analyse(tree, reps_expected=REPS_PER_CELL_EXPECTED):
    pairs, cells = load(tree, reps_expected)
    metrics, pooled = {}, {"off": {}, "full": {}}

    for label, key, unit in METRICS:
        per_pair = []
        for pair in pairs:
            row = {"pair": pair}
            for arm in ARMS:
                block = cells[(pair, arm)]["across_reps"][key]
                row[f"mean_{arm}"] = block["mean"]
                row[f"sd_{arm}"] = block["stdev"]
                row[f"n_{arm}"] = block["n"]
            row["d"] = row["mean_off"] - row["mean_full"]
            per_pair.append(row)
        stats = paired_difference([row["d"] for row in per_pair])
        stats.update({"label": label, "key": key, "unit": unit, "per_pair": per_pair})
        metrics[key] = stats
        for arm in ARMS:
            pooled[arm][key] = pooled_across_pairs(pairs, cells, arm, key, reps_expected)

    return {"design": {"n_pairs": N_PAIRS_EXPECTED, "reps_per_cell": reps_expected,
                       "n_reps_total": N_PAIRS_EXPECTED * len(ARMS) * reps_expected,
                       "arm_a": ARMS[0], "arm_b": ARMS[1],
                       "fuzz_time_ms": "600000（PREREG §1.2：生产预算，--chains 1）"},
            "t_crit": T_CRIT_DF2, "df": DF, "pairs": pairs,
            "metrics": metrics, "pooled": pooled}


def fmt(v, unit):
    if v is None:
        return "n/a"
    if unit == "ms":
        return f"{v:,.0f} ms（{v / 1000:.1f} s）"
    return f"{v:,.2f}"


def render_markdown(r):
    L = ["## D4 生产预算对照：四项指标的方向性检查", "",
         f"设计：{r['design']['n_pairs']} 对 × {' / '.join(ARMS)} 两臂 × "
         f"{r['design']['reps_per_cell']} 轮 = **{r['design']['n_reps_total']} 轮**；"
         f"fuzz_time = {r['design']['fuzz_time_ms']}。", "",
         f"> {NO_POWER_NOTE}", "",
         "### 主表：逐 (案例, 臂) 的均值 ± 标准差（n=2）", ""]

    for label, key, unit in METRICS:
        m = r["metrics"][key]
        L += [f"#### `{label}`（**单列**）", "",
              "| 案例 | off 均值 ± SD | full 均值 ± SD | 差值 dₖ = off − full |",
              "|---|---|---|---|"]
        for row in m["per_pair"]:
            sd_o = "n/a" if row["sd_off"] is None else f"{row['sd_off']:,.1f}"
            sd_f = "n/a" if row["sd_full"] is None else f"{row['sd_full']:,.1f}"
            L.append(f"| `{row['pair']}` | {row['mean_off']:,.1f} ± {sd_o} "
                     f"| {row['mean_full']:,.1f} ± {sd_f} | {row['d']:+,.1f} |")
        L.append("")

    L += ["### 逐对配对后的均值差与 t(df=2) 区间（PREREG A3.2）", "",
          "| 指标 | D = off−full | s_d | 95% CI | 区间宽度 | 判定句 |",
          "|---|---|---|---|---|---|"]
    for label, key, unit in METRICS:
        m = r["metrics"][key]
        L.append(f"| `{label}` | {m['D']:+,.2f} | {m['s_d']:,.2f} "
                 f"| [{m['ci_low']:+,.2f}, {m['ci_high']:+,.2f}] "
                 f"| {m['ci_width']:,.2f} | **{m['verdict']}** |")
    L += ["", f"所有区间的 df 都是 **{r['df']}**（n={r['design']['n_pairs']} 对），"
              f"t 临界值 {r['t_crit']}。逐指标判定句：", ""]
    for label, key, unit in METRICS:
        m = r["metrics"][key]
        L.append(f"- `{label}` 的 off−full 差值 95% CI 为 "
                 f"[{m['ci_low']:+,.2f}, {m['ci_high']:+,.2f}]（df=2，n=3 对），"
                 f"**{m['verdict']}**。")
        if m["degenerate"]:
            L.append(f"  - ⚠️ {DEGENERATE_NOTE}")
    L += ["", "### 合并三对的逐臂描述统计（n=6）", "",
          f"> {POOLED_NOTE}", "",
          "| 指标 | off 均值 ± SD | full 均值 ± SD |", "|---|---|---|"]
    for label, key, unit in METRICS:
        o, f = r["pooled"]["off"][key], r["pooled"]["full"][key]
        L.append(f"| `{label}`（n={o['n']}） | {fmt(o['mean'], unit)} ± "
                 f"{'n/a' if o['stdev'] is None else format(o['stdev'], ',.1f')} "
                 f"| {fmt(f['mean'], unit)} ± "
                 f"{'n/a' if f['stdev'] is None else format(f['stdev'], ',.1f')} |")
    L += ["", "---", "",
          f"> {NO_POWER_NOTE}", ""]
    return "\n".join(L)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--evidence", required=True,
                    help="dec-budget 的证据树（含 <pair>/<arm>/summary.json）")
    ap.add_argument("--reps", type=int, default=REPS_PER_CELL_EXPECTED,
                    help=f"每对每臂轮数（PREREG §1.2 固定为 {REPS_PER_CELL_EXPECTED}）")
    ap.add_argument("--out", help="把完整结果写成 JSON")
    ap.add_argument("--md", help="把报告段落写成 Markdown（RESULTS.md 直接引用，避免手抄数字）")
    ap.add_argument("--baseline", help="基线证据树（D3 的 dec-deep/tree），用于对比"
                                       "「放大预算是否改变了走通结果」")
    ap.add_argument("--budget-ms", type=int, default=600000,
                    help="当前的逐步 fuzz 预算，用于判定「撞预算」（缺省 600000，PREREG §1.2）")
    ap.add_argument("--baseline-budget-ms", type=int, default=60000,
                    help="基线（D3）的逐步 fuzz 预算（缺省 60000）；基线的撞预算判定用它，"
                         "不能与当前预算共用一个阈值")
    ap.add_argument("--mechanism-md", help="把预算对比段落写成 Markdown")
    args = ap.parse_args()

    try:
        result = analyse(Path(args.evidence), args.reps)
        if args.baseline:
            result["mechanism"] = mechanism(Path(args.evidence), Path(args.baseline),
                                            result["pairs"], args.budget_ms,
                                            args.baseline_budget_ms)
    except BudgetError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if args.mechanism_md:
        if not args.baseline:
            print("ERROR: --mechanism-md 需要同时给出 --baseline", file=sys.stderr)
            return 1
        Path(args.mechanism_md).write_text(render_mechanism(result["mechanism"]) + "\n",
                                           encoding="utf-8")
    if args.out:
        Path(args.out).write_text(json.dumps(result, indent=2, ensure_ascii=False),
                                  encoding="utf-8")
    md = render_markdown(result)
    if args.md:
        Path(args.md).write_text(md + "\n", encoding="utf-8")

    print(f"[D4] {result['design']['n_pairs']} 对 × {len(ARMS)} 臂 × {args.reps} 轮 "
          f"= {result['design']['n_reps_total']} 轮；df={result['df']}，"
          f"t 临界值 {result['t_crit']}")
    for label, key, _unit in METRICS:
        m = result["metrics"][key]
        print(f"  {label:14s} D={m['D']:+12,.2f}  s_d={m['s_d']:11,.2f}  "
              f"95% CI=[{m['ci_low']:+12,.2f}, {m['ci_high']:+12,.2f}]  {m['verdict']}")
    print(f"  ⚠️ n={result['design']['n_reps_total']} **不具**任何假设检验功效，"
          f"以上仅方向性检查，不得做任何显著性声称（PREREG §9 第 4 条）。")
    m = result.get("mechanism")
    if m:
        unsat = sum(1 for c in m["cells"] if not c["saturated_current"])
        print(f"  预算对比: 放大预算{m['verdict']}的走通结果"
              f"（{m['n_changed']}/{len(m['cells'])} 格变化；{unsat} 格未撞预算，不计入证据）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
