#!/usr/bin/env python3
"""B3 深度消融的统计判定：按 (案例, 链签名) 分层的 Cochran–Mantel–Haenszel 检验。

用法：
  cmh_analysis.py --evidence experiments/dec-deep/tree \
                  --treat full --control full-noinject \
                  [--min-n 18] [--alpha 0.05] [--ci-width 0.15] \
                  [--out results.json] [--md report.md]

退出码：**0 = §5.2 前三类（达标）／2 = 「证据不足」（未达标）／1 = 分析本身失败**。
把"证据不足"和"分析崩了"分成两个码，是为了让阶段门禁能机械判定，而不是靠人读措辞。

═══════════════════════════════════════════════════════════════════════════════
为什么是 CMH 而不是配对检验（SPEC2 §5.1）
═══════════════════════════════════════════════════════════════════════════════
`util/RandomUtil.java:21` 是 `new SourceOfRandomness(new Random())`，全仓无 RNG 播种。
所以 `full` 臂的第 i 轮与 `full-noinject` 臂的第 i 轮是**两次独立运行**，按轮序号"配对"
是伪配对——11 月的"同轮次同链位配对 + Fisher/McNemar"因此站不住。CMH 只要求层内独立，
不要求跨臂配对，正好绕开这个坑。

分层变量是 **(案例, 链签名)**，不是 `chain_index`：validator 有 6 条 puring 链但只 fuzz
前 2 条，两臂的第 0 条未必是同一条链。用 index 分层会把不同的链并进同一层，而这件事
不会报错——只会让效应被稀释。链签名口径见 `chain_signature.hash_methods`（全仓唯一实现）。

═══════════════════════════════════════════════════════════════════════════════
观测单元的二值化（源码依据，不是拍脑袋）
═══════════════════════════════════════════════════════════════════════════════
步循环 `for (int i = 1; i < methodCallChain.size(); i++)`（StepFuzzRunner.java:135）
→ 长度 L 的链有 **L−1** 步；`result.setSuccessStepNum(i)`（L253）是**赋值不是累加**，
记的是最后一个成功步的下标；任一步失败即 `break`（L258）。
故 **success_step == chain_len − 1 ⟺ 整链走通**。

实测 B2 全部 150 条 (rep, 链, vul)：本规则与「len(fuzzStepList) == L−1」这条独立推导
**150/150 完全一致、0 处分歧**；走通率 43/150 = 28.7%。

反面教训：`success_step` **从不等于** `chain_len`（实测最高只到 (3,5)）。若把"走通"写成
`success_step == chain_len`，会得到全 0 —— CMH 毫无信号，而且不会报错。
`fuzzAllSuccess` 虽然在 `FuzzChainResult.java:14` 里存在，但 `JSONFuzzChainResult`
没有序列化它，report.json 里拿不到，只能这样推导。

═══════════════════════════════════════════════════════════════════════════════
统计口径（只依赖标准库：本机无 scipy / statsmodels）
═══════════════════════════════════════════════════════════════════════════════
第 i 层的 2×2 表（treat 为暴露臂）：
        走通   未走通   合计
  treat   a_i    b_i    n1_i
  ctrl    c_i    d_i    n0_i
  合计    m1_i   m0_i   N_i

CMH 统计量（含 Yates 连续性校正）：
  E_i = n1_i·m1_i/N_i        V_i = n1_i·n0_i·m1_i·m0_i / (N_i²·(N_i−1))
  χ²_CMH = (|Σ(a_i − E_i)| − 0.5)² / Σ V_i
  p = erfc(√(χ²/2))          ← χ²₁ 的上尾恒等式，无需 scipy

层加权风险差（Mantel–Haenszel RD，Sato/epiR 形式的方差）：
  w_i = n1_i·n0_i/N_i
  RD  = Σ w_i·(a_i/n1_i − c_i/n0_i) / Σ w_i
  Var = Σ w_i²·[ p1_i·q1_i/(n1_i−1) + p0_i·q0_i/(n0_i−1) ] / (Σ w_i)²
  95% CI = RD ± 1.959963984540054·√Var

单层时上式退化为裸风险差与 Yates 卡方——这是测试里的独立预言机。

**方差无定义的层（任一臂 n<2）同时退出点估计与方差**，并逐个点名告警。
只剔方差会低估不确定性，硬套公式则要么除零要么产出一个假数；两边都剔是唯一对称的处置。
实测 B2 数据里不存在这种层（每臂 3 轮），D3 每臂 20 轮更不会——这是护栏，不是常规路径。
"""
import argparse
import csv
import json
import math
import sys
from pathlib import Path

Z95 = 1.959963984540054          # 标准正态 97.5% 分位数
CASE_CONSISTENCY_FRACTION = 0.8  # §5.2「显著正向」要求 ≥4/5 案例方向一致
DEFAULT_CI_WIDTH = 0.15          # §5.2「无显著效应」要求 95% CI 宽度 < 0.15
DEFAULT_MIN_N = 18               # §5.3 某 (案例,臂) 有效 rep n<18 则整体剔除

LABEL_POSITIVE = "显著正向"
LABEL_NEGATIVE = "显著负向"
LABEL_NULL = "无显著效应"
LABEL_INSUFFICIENT = "证据不足"

CHAINS_CSV = "chains.csv"
REQUIRED_COLUMNS = ("rep", "chain_sig", "chain_len", "success_step")

# n=5 时双侧置换检验的最小可达 p 值 = 2/2⁵。写进 MD，免得读者把案例级一致性当检验用。
MIN_PERMUTATION_P_AT_N5 = 0.0625


class AnalysisError(Exception):
    """数据不足以做出任何判定（缺列、缺臂、无可用的层）。

    硬失败且不产出 JSON：一份"看起来跑通了"的空结论比报错危险得多，
    因为 RESULTS.md 会照着它写数字。
    """


def chi2_sf_1df(x):
    """自由度 1 的卡方上尾概率。χ²₁ = Z²，故 P(χ²₁>x) = P(|Z|>√x) = erfc(√(x/2))。"""
    if x <= 0:
        return 1.0
    return math.erfc(math.sqrt(x / 2.0))


def load_observations(evidence, treat, control):
    """读 <evidence>/<pair>/<arm>/chains.csv，压成 (pair, arm, rep, sig) -> 是否走通。

    观测单元是「单 rep 在单 (案例, 链签名) 上」（§5.1）。同一条链若因多个 vul_name
    出现多行，只有二值化结果一致时才合并；不一致就硬失败——那是数据有问题，
    静默取其一等于替读者做了一个没人授权的选择。
    """
    root = Path(evidence)
    pairs = sorted(
        p.name for p in root.iterdir()
        if p.is_dir() and any((p / arm / CHAINS_CSV).is_file() for arm in (treat, control)))
    if not pairs:
        raise AnalysisError(
            f"{root} 下找不到任何 <案例>/<臂>/{CHAINS_CSV}（臂名应为 {treat} 或 {control}）")

    obs = {}
    arms_seen = set()
    for pair in pairs:
        for arm in (treat, control):
            path = root / pair / arm / CHAINS_CSV
            if not path.is_file():
                continue
            arms_seen.add(arm)
            with path.open(newline="", encoding="utf-8") as fh:
                reader = csv.DictReader(fh)
                missing = [c for c in REQUIRED_COLUMNS if c not in (reader.fieldnames or [])]
                if missing:
                    raise AnalysisError(
                        f"{path}: 缺少列 {', '.join(missing)}。chain_sig 是 §5.1 的分层变量，"
                        f"由 aggregate_projection_results.py 写入；缺它就无法分层。")
                for row in reader:
                    rep = row["rep"]
                    sig = row["chain_sig"]
                    if not sig:
                        raise AnalysisError(f"{path}: rep {rep} 的 chain_sig 为空")
                    try:
                        chain_len = int(row["chain_len"])
                        success_step = int(row["success_step"])
                    except (TypeError, ValueError) as exc:
                        raise AnalysisError(
                            f"{path}: rep {rep} 的 chain_len/success_step 不是整数——{exc}")
                    key = (pair, arm, rep, sig)
                    walked = success_step == chain_len - 1
                    # 次要终点的观测值：归一化深度 = success_step / (chain_len-1)。
                    # chain_len==1 的链没有步骤，视为平凡走通（深度 1.0）。
                    depth = (1.0 if walked else 0.0) if chain_len <= 1 \
                        else success_step / (chain_len - 1)
                    value = (walked, depth)
                    if key in obs and obs[key] != value:
                        raise AnalysisError(
                            f"{path}: rep {rep} 的链 {sig} 出现了互相矛盾的观测值"
                            f"（同一链多个 vul_name 且结果不一致），无法确定观测单元")
                    obs[key] = value

    for arm in (treat, control):
        if arm not in arms_seen:
            raise AnalysisError(
                f"{root} 下没有任何案例含臂 `{arm}`（实际见到的臂: "
                f"{', '.join(sorted(arms_seen)) or '无'}）")
    return obs, pairs


def apply_min_n(obs, pairs, treat, control, min_n):
    """§5.3：某 (案例, 臂) 的有效 rep n<min_n → 该格整体剔除，不得用不等样本量硬凑。

    剔除后若某案例只剩单臂，该案例退出分层（CMH 需要层内两臂都有数据），
    案例级一致性表的分母随之变小——这一点必须写进报告，不能悄悄按 5 算。
    """
    reps = {}
    for (pair, arm, rep, _sig) in obs:
        reps.setdefault((pair, arm), set()).add(rep)

    dropped = []
    kept_cells = set()
    for pair in pairs:
        for arm in (treat, control):
            n = len(reps.get((pair, arm), ()))
            if n >= min_n:
                kept_cells.add((pair, arm))
            else:
                dropped.append({"case": pair, "arm": arm, "n": n, "min_n": min_n})

    usable = set()
    for pair in pairs:
        if (pair, treat) in kept_cells and (pair, control) in kept_cells:
            usable.add(pair)
    single_arm = []
    for pair in pairs:
        have = [a for a in (treat, control) if (pair, a) in kept_cells]
        if len(have) == 1:
            single_arm.append({"case": pair, "only_arm": have[0]})

    filtered = {k: v for k, v in obs.items() if k[0] in usable and (k[0], k[1]) in kept_cells}
    return filtered, sorted(usable), dropped, single_arm, reps


def build_strata(obs, treat, control):
    """把观测按 (案例, 链签名) 汇成 2×2 表。"""
    table = {}
    for (pair, arm, _rep, sig), (walked, depth) in obs.items():
        cell = table.setdefault((pair, sig), {"case": pair, "chain_sig": sig,
                                              "a": 0, "b": 0, "c": 0, "d": 0,
                                              "depths_treat": [], "depths_control": []})
        if arm == treat:
            cell["a" if walked else "b"] += 1
            cell["depths_treat"].append(depth)
        else:
            cell["c" if walked else "d"] += 1
            cell["depths_control"].append(depth)

    usable, thin = [], []
    for key in sorted(table):
        cell = table[key]
        n1 = cell["a"] + cell["b"]
        n0 = cell["c"] + cell["d"]
        cell["n1"] = n1
        cell["n0"] = n0
        cell["N"] = n1 + n0
        cell["m1"] = cell["a"] + cell["c"]
        cell["m0"] = cell["b"] + cell["d"]
        # 「零余量」= 二值终点在该层根本没有可测空间：两臂全走通或两臂全未走通。
        # 这类层对 CMH 贡献权重却不贡献信号，会把合并 RD 往 0 拉，并使 CI 变窄——
        # 于是 SPEC2 §5.2 的「无显著效应（确定的阴性）」可能是**测不出来**而不是真的没有效应。
        cell["zero_headroom"] = (cell["m1"] == 0 or cell["m0"] == 0)
        if n1 < 2 or n0 < 2:
            thin.append(cell)
        else:
            usable.append(cell)
    return usable, thin


def _mean(xs):
    return sum(xs) / len(xs)


def _sample_var(xs):
    """样本方差（n−1）。调用方已保证 n≥2（薄层在 build_strata 里就被剔除了）。"""
    mu = _mean(xs)
    return sum((x - mu) ** 2 for x in xs) / (len(xs) - 1)


def mh_mean_difference(strata):
    """连续性次要终点：归一化深度的层加权均值差（与 MH-RD 同一套权重与方差结构）。

    存在的理由：二值「整链走通」在真实数据上大面积退化——B2 的 18 对里 14 对两臂走通率
    完全相同，deep5 五对**全部**如此。根因是 B2 判据① 只要求 `totalSuccessStep>0`
    （有一步成功），并不保证"整链走通"有方差。主判据因此在多数层上 p=1、CI 宽度 0，
    会被 §5.2 判成「无显著效应（确定的阴性）」，而那不是确定的阴性，是没有可测空间。

    本终点保留 §5.1 观测单元的原文（"单个 rep 在单个 (案例,链签名) 上的 `success_step`"），
    只是不做二值化。**§5.2 的判定标签仍只由主判据决定**，本终点是敏感性分析。
    """
    sum_w = 0.0
    sum_w_diff = 0.0
    sum_var = 0.0
    for s in strata:
        d1, d0 = s["depths_treat"], s["depths_control"]
        n1, n0 = len(d1), len(d0)
        w = n1 * n0 / (n1 + n0)
        m1, m0 = _mean(d1), _mean(d0)
        s["depth_treat"] = m1
        s["depth_control"] = m0
        s["depth_diff"] = m1 - m0
        sum_w += w
        sum_w_diff += w * (m1 - m0)
        sum_var += (w ** 2) * (_sample_var(d1) / n1 + _sample_var(d0) / n0)
    md = sum_w_diff / sum_w
    se = math.sqrt(sum_var / (sum_w ** 2))
    return md, se, md - Z95 * se, md + Z95 * se


def cmh_test(strata):
    """返回 (chi2, p, sum_a_minus_e, sum_v)。Σ V == 0 时 χ² 定义为 0、p = 1。

    V_i == 0 只发生在 m1_i 或 m0_i 为 0（两臂全走通或全未走通）的层，此时 a_i − E_i 也必为 0，
    所以 Σ V == 0 ⟹ Σ(a−E) == 0，0/0 的正确取值就是"没有任何信息"，即 p = 1。
    """
    sum_ae = 0.0
    sum_v = 0.0
    for s in strata:
        n1, n0, N = s["n1"], s["n0"], s["N"]
        e = n1 * s["m1"] / N
        v = (n1 * n0 * s["m1"] * s["m0"]) / (N * N * (N - 1))
        s["expected"] = e
        s["variance"] = v
        sum_ae += s["a"] - e
        sum_v += v
    if sum_v <= 0:
        return 0.0, 1.0, sum_ae, sum_v
    chi2 = ((abs(sum_ae) - 0.5) ** 2) / sum_v
    return chi2, chi2_sf_1df(chi2), sum_ae, sum_v


def mh_risk_difference(strata):
    """层加权风险差 + Sato/epiR 形式的方差 + 95% CI。"""
    sum_w = 0.0
    sum_w_diff = 0.0
    sum_var = 0.0
    for s in strata:
        n1, n0, N = s["n1"], s["n0"], s["N"]
        w = n1 * n0 / N
        p1 = s["a"] / n1
        p0 = s["c"] / n0
        s["weight"] = w
        s["p_treat"] = p1
        s["p_control"] = p0
        s["rd_stratum"] = p1 - p0
        sum_w += w
        sum_w_diff += w * (p1 - p0)
        sum_var += (w ** 2) * (p1 * (1 - p1) / (n1 - 1) + p0 * (1 - p0) / (n0 - 1))
    if sum_w <= 0:
        raise AnalysisError("所有层的 MH 权重之和为 0，无法给出层加权风险差")
    rd = sum_w_diff / sum_w
    var = sum_var / (sum_w ** 2)
    se = math.sqrt(var)
    return rd, se, rd - Z95 * se, rd + Z95 * se


def case_directions(obs, cases, treat, control):
    """案例级方向：**仅描述性**，不参与判定（§5.1）。"""
    rows = []
    for case in cases:
        t_tot = t_hit = c_tot = c_hit = 0
        for (pair, arm, _rep, _sig), (walked, _depth) in obs.items():
            if pair != case:
                continue
            if arm == treat:
                t_tot += 1
                t_hit += walked
            else:
                c_tot += 1
                c_hit += walked
        p1 = t_hit / t_tot if t_tot else None
        p0 = c_hit / c_tot if c_tot else None
        rd = (p1 - p0) if (p1 is not None and p0 is not None) else None
        rows.append({"case": case, "n_treat": t_tot, "n_control": c_tot,
                     "rate_treat": p1, "rate_control": p0, "rd": rd,
                     "direction": (None if rd is None else
                                   ("正向" if rd > 0 else "负向" if rd < 0 else "无差异"))})
    return rows


def chain_selection(obs, cases, treat, control):
    """每个案例两臂各自**被 fuzz** 的链签名集合。

    B2 判据③ 比的是 puring **候选池**的集合签名，而 `--chains 2` 只 fuzz 其中 2 条。
    实测 RuoYi（22 条 puring 链、两臂候选池签名完全相同）：`off` 臂 3 轮抽中 3 条不同链、
    `full` 臂 2 条——有一条链只在 `off` 臂被 fuzz 过。候选池稳定 ≠ 被 fuzz 的子集稳定，
    而后者才是两臂真正被比较的对象。

    分层能吸收它（只在单臂出现的链变成薄层被剔除），但**吸收不等于披露**：
    这是 11 月 QLExpress「两臂跑的不是同一条链」事故的隐蔽版本，必须被报告出来。
    """
    rows = []
    for case in cases:
        t = sorted({sig for (p, arm, _r, sig) in obs if p == case and arm == treat})
        c = sorted({sig for (p, arm, _r, sig) in obs if p == case and arm == control})
        rows.append({"case": case, "sigs_treat": t, "sigs_control": c,
                     "n_sigs_treat": len(t), "n_sigs_control": len(c),
                     "subsets_match": t == c,
                     "only_treat": sorted(set(t) - set(c)),
                     "only_control": sorted(set(c) - set(t))})
    return rows


HEADROOM_LIMIT = 0.5   # 修正案 A2：零余量层占比 ≥50% 时不得判第三类


def classify(p_value, rd, ci_width, consistent, n_cases, alpha, width_threshold,
             zero_headroom_fraction=0.0):
    """§5.2 的四类标签。返回 (标签, 达标?, 备注)。

    ── 裁定 1：§5.2 的覆盖缺口 ──
    §5.2 声称四类「互斥且穷尽」，但「显著正向」要求 p<α ∧ RD>0 ∧ ≥4/5 案例一致，
    而三、四类都要求 p≥α，于是 **p<α ∧ RD>0 ∧ 案例一致性不足** 落不进任何一类。
    裁定（写进 PREREG，不留到看见数据再挑）：归入「证据不足」——它是唯一非达标的类，
    而 CMH 显著却案例方向不一致，正是"合并信号未获案例级佐证"的情形。

    ── 裁定 2：`consistent` 的口径是"不反号"而非"严格同号" ──
    传入的 consistent 把 RD=0 的案例计为一致。B2 演练（full vs off，17 案例）显示：
    总体 RD 显著时"方向一致"只有 3/17，主因不是案例互相矛盾，而是**大量案例 RD 恰为 0**
    （两臂都全走通或都不走通，即天花板/地板效应）。若把 RD=0 计为不一致，§5.2 的
    「≥4/5」在存在天花板效应时几乎不可满足，那就正好落进 §5.1 亲自拒绝过的陷阱：
      「若把它设为'与主检验冲突时以保守者为准'，等于规定任何正向结论都不可达。」
    裁定后 5 案例下「≥4/5」等价于「至多 1 个案例反号」——仍是真门槛，但不是否决权。
    严格同号口径由 `cases_consistent_strict` 一并输出；若两者会导致不同标签，
    RESULTS.md 必须写明。

    ── 裁定 6（修正案 A2）：CI 窄不等于"确定的阴性" ──
    §5.2 第三类「无显著效应」的自陈理由是"区间足够窄，**可排除**有实际意义的效应"。
    但当零余量层（两臂全走通或全未走通）占比 ≥ HEADROOM_LIMIT 时，CI 变窄的原因是
    **终点无法变动**而非效应被排除：零余量层的 Vᵢ = n1n0m1m0/(N²(N−1)) 因 m1=0 或 m0=0
    而恒为 0，对 CMH 的 p 值毫无贡献；可它的 wᵢ = n1n0/N > 0，照样进 RD 的加权并把 CI 拉窄。
    此时判第三类会得出一个"达标"的确定阴性，而同一份报告又必须说明其实测不出东西——
    内部矛盾。故改判第四类。
    实测依据：deep5 五对在 B2 的 off/full 上**全部**处于天花板或地板。

    ── 与 §5.1 的一致性 ──
    案例级门槛只能**阻止**一个正向结论、永远不会**制造**一个，所以它不违反 §5.1
    「案例级不作为假设检验」——被禁的是用它去宣布显著，不是用它做保守性刹车。
    """
    needed = CASE_CONSISTENCY_FRACTION * n_cases
    if p_value < alpha:
        if rd > 0 and consistent >= needed:
            return LABEL_POSITIVE, True, None
        if rd < 0:
            return LABEL_NEGATIVE, True, None
        reason = (f"CMH p={p_value:.4g} < {alpha} 且 RD={rd:+.4g} > 0，但案例方向一致数 "
                  f"{consistent}/{n_cases} 未达 SPEC2 §5.2 要求的 ≥{needed:g}（即 ≥4/5）。"
                  f"SPEC2 §5.2 的四类在此处不穷尽，按 PREREG 的裁定归入「证据不足」。")
        return LABEL_INSUFFICIENT, False, reason
    if ci_width < width_threshold:
        if zero_headroom_fraction < HEADROOM_LIMIT:
            return LABEL_NULL, True, None
        # ── 裁定 6（修正案 A2）：CI 窄但零余量层过半 -> 不得判第三类 ──
        reason = (
            f"CMH p≥{alpha} 且 RD 的 95% CI 宽度 {ci_width:.4f} < {width_threshold}，"
            f"但 {zero_headroom_fraction:.0%} 的层在二值终点上**零余量**"
            f"（两臂全走通或全未走通）。SPEC2 §5.2 第三类的自陈理由是「区间足够窄，"
            f"**可排除**有实际意义的效应」；而零余量层的 Vᵢ=0、对 CMH 的 p 值毫无贡献，"
            f"却因 wᵢ=n1ᵢn0ᵢ/Nᵢ>0 照样参与 RD 加权并把 CI 拉窄——"
            f"CI 窄是**终点无法变动**所致，不是效应被排除，该标签的自陈理由不成立。"
            f"按 PREREG 修正案 A2 改判「证据不足」。")
        return LABEL_INSUFFICIENT, False, reason
    return LABEL_INSUFFICIENT, False, None


def analyse(evidence, treat, control, min_n, alpha, width_threshold):
    obs, pairs = load_observations(evidence, treat, control)
    obs, cases, dropped, single_arm, reps = apply_min_n(obs, pairs, treat, control, min_n)
    if not cases:
        raise AnalysisError(
            f"没有任何案例在 --min-n {min_n} 下两臂都合格（共 {len(pairs)} 个案例）。"
            f"不得用不等样本量硬凑，请先确认批次是否跑完。")

    strata, thin = build_strata(obs, treat, control)
    if not strata:
        raise AnalysisError(
            f"{len(cases)} 个案例合格，但没有任何 (案例, 链签名) 层在两臂都有 n≥2 的观测，"
            f"CMH 与层加权 RD 都无法计算")

    chi2, p_value, sum_ae, sum_v = cmh_test(strata)
    rd, se, ci_low, ci_high = mh_risk_difference(strata)
    depth_md, depth_se, depth_lo, depth_hi = mh_mean_difference(strata)
    zero_headroom = [s for s in strata if s["zero_headroom"]]
    case_rows = case_directions(obs, cases, treat, control)
    selection = chain_selection(obs, cases, treat, control)

    # 「方向一致」的裁定：**只有反号的案例才算不一致**，RD=0（天花板/地板效应）计为一致。
    # 理由见 classify() 的 docstring 与 PREREG §裁定3；严格同号口径同时输出，两个数字都进报告。
    if rd > 0:
        consistent = sum(1 for c in case_rows if c["rd"] is not None and c["rd"] >= 0)
        consistent_strict = sum(1 for c in case_rows if c["rd"] is not None and c["rd"] > 0)
    elif rd < 0:
        consistent = sum(1 for c in case_rows if c["rd"] is not None and c["rd"] <= 0)
        consistent_strict = sum(1 for c in case_rows if c["rd"] is not None and c["rd"] < 0)
    else:
        # 总体 RD 恰为 0 时**没有受偏爱的方向可言**，严格同号口径恒为 0。
        # 不能沿用 `consistent_strict = consistent`：D3 的次要分析（full − off）5 个案例的
        # per-case RD 全部恰为 0（OmegaTester/RuoYi/elasticsearch 两臂都 0%，
        # base-starter/bean-query 两臂都 100%），那样会印出「严格同号 5/5」，
        # 而真相是**没有一个案例有方向**。它不改判定（p≥α 时 classify() 不查一致性），
        # 但夸大的方向朝有利一侧，出现在一份以如实报告为目的的文件里就是缺陷。
        consistent = sum(1 for c in case_rows if c["rd"] == 0)
        consistent_strict = 0
    headroom_fraction = len(zero_headroom) / len(strata)
    label, qualified, gap_note = classify(p_value, rd, ci_high - ci_low, consistent,
                                          len(cases), alpha, width_threshold,
                                          headroom_fraction)

    return {
        "treat": treat, "control": control, "evidence": str(evidence),
        "min_n": min_n, "alpha": alpha, "ci_width_threshold": width_threshold,
        "observation_unit": "单 rep 在单 (案例, 链签名) 上是否走通（success_step == chain_len-1）",
        "stratification": "(案例, 链签名)",
        "n_cases": len(cases), "cases": case_rows,
        "n_strata_total": len(strata) + len(thin),
        "n_strata_used": len(strata),
        "n_strata_dropped_thin": len(thin),
        "thin_strata": [{"case": t["case"], "chain_sig": t["chain_sig"],
                         "n_treat": t["n1"], "n_control": t["n0"]} for t in thin],
        "n_dropped_cells": len(dropped), "dropped_cells": dropped,
        "single_arm_cases": single_arm,
        "chain_selection": selection,
        "n_cases_subsets_mismatch": sum(1 for s in selection if not s["subsets_match"]),
        "reps_per_cell": {f"{k[0]}/{k[1]}": len(v) for k, v in sorted(reps.items())},
        "strata": [{k: s[k] for k in ("case", "chain_sig", "a", "b", "c", "d",
                                      "n1", "n0", "N", "m1", "m0", "expected", "variance",
                                      "weight", "p_treat", "p_control", "rd_stratum",
                                      "zero_headroom", "depth_treat", "depth_control",
                                      "depth_diff")}
                   for s in strata],
        "n_strata_zero_headroom": len(zero_headroom),
        "zero_headroom_fraction": headroom_fraction,
        "headroom_limit": HEADROOM_LIMIT,
        "zero_headroom_strata": [{"case": s["case"], "chain_sig": s["chain_sig"],
                                  "n_treat": s["n1"], "n_control": s["n0"],
                                  "all_walked": s["m0"] == 0} for s in zero_headroom],
        "depth_endpoint": "success_step / (chain_len - 1)，连续性次要终点（敏感性分析）",
        "depth_md": depth_md, "depth_se": depth_se,
        "depth_ci_low": depth_lo, "depth_ci_high": depth_hi,
        "depth_ci_width": depth_hi - depth_lo,
        "depth_n_strata": len(strata),
        "cmh_chi2": chi2, "p_value": p_value,
        "sum_a_minus_e": sum_ae, "sum_v": sum_v,
        "rd": rd, "se_rd": se, "ci_low": ci_low, "ci_high": ci_high,
        "ci_width": ci_high - ci_low,
        "cases_consistent": consistent,
        "cases_consistent_strict": consistent_strict,
        "case_consistency_rule": (
            f"不与总体 RD 反号的案例数 ≥ {CASE_CONSISTENCY_FRACTION:g}×n_cases"
            f"（RD=0 计为一致；严格同号口径 = {consistent_strict}，一并报告）"
            + ("；总体 RD 恰为 0，无方向可言，严格同号口径恒为 0 且**不代表案例互相矛盾**"
               if rd == 0 else "")),
        "label": label, "qualified": qualified, "gap_note": gap_note,
        "n_observations": len(obs),
    }


def render_markdown(r):
    """把判定结果渲染成 RESULTS.md 直接引用的段落。

    数字由脚本生成、不经过手抄——本项目已经两次因为凭印象写数字而出错
    （B0 的「Tests run 158」、B2 的「559 项断言」）。
    """
    L = []
    L.append(f"## CMH 分层检验：`{r['treat']}` vs `{r['control']}`")
    L.append("")
    L.append(f"- 观测单元：{r['observation_unit']}")
    L.append(f"- 分层变量：{r['stratification']}")
    L.append(f"- 数据目录：`{r['evidence']}`")
    L.append(f"- 案例数 **{r['n_cases']}**，层数 **{r['n_strata_used']}**"
             f"（另有 {r['n_strata_dropped_thin']} 层因单臂 n<2 被剔除），"
             f"观测数 **{r['n_observations']}**")
    L.append("")
    L.append("| 量 | 值 |")
    L.append("|---|---|")
    L.append(f"| CMH χ²（1 df，含 Yates 校正） | {r['cmh_chi2']:.4f} |")
    L.append(f"| **CMH p 值** | **{r['p_value']:.4g}** |")
    L.append(f"| **层加权风险差 RD** | **{r['rd']:+.4f}** |")
    L.append(f"| RD 的标准误 | {r['se_rd']:.4f} |")
    L.append(f"| **RD 的 95% CI** | **[{r['ci_low']:+.4f}, {r['ci_high']:+.4f}]**"
             f"（宽度 {r['ci_width']:.4f}） |")
    L.append(f"| 案例方向一致（不反号口径，判定用） | {r['cases_consistent']}/{r['n_cases']} |")
    L.append(f"| 案例方向一致（严格同号口径，仅披露） | "
             f"{r['cases_consistent_strict']}/{r['n_cases']}"
             + ("（总体 RD 恰为 0，**无方向可言**；此列恒为 0，"
                "**不代表案例互相矛盾**）" if r["rd"] == 0 else "") + " |")
    L.append("")
    L.append(f"### 判定：**{r['label']}**"
             f"（{'达标' if r['qualified'] else '未达标'}）")
    L.append("")
    L.append(f"判据（PREREG 预注册，α={r['alpha']}，CI 宽度阈值={r['ci_width_threshold']}，"
             f"零余量层占比阈值={r['headroom_limit']:.0%}）："
             f"p{'<' if r['p_value'] < r['alpha'] else '≥'}α；"
             f"RD={r['rd']:+.4f}{'>' if r['rd'] > 0 else '<' if r['rd'] < 0 else '='}0；"
             f"CI 宽度 {r['ci_width']:.4f}"
             f"{'<' if r['ci_width'] < r['ci_width_threshold'] else '≥'}{r['ci_width_threshold']}；"
             f"案例一致 {r['cases_consistent']}/{r['n_cases']}"
             f"（门槛 ≥{CASE_CONSISTENCY_FRACTION * r['n_cases']:g}）；"
             f"零余量层占比 {r['zero_headroom_fraction']:.0%}"
             f"（{r['n_strata_zero_headroom']}/{r['n_strata_used']}）"
             f"{'<' if r['zero_headroom_fraction'] < r['headroom_limit'] else '≥'}"
             f"{r['headroom_limit']:.0%}。")
    if r["gap_note"]:
        L.append("")
        L.append(f"> **SPEC2 §5.2 覆盖缺口的裁定**：{r['gap_note']}")
    L.append("")
    L.append("### 连续性次要终点：归一化深度（敏感性分析，**不参与判定**）")
    L.append("")
    L.append(f"终点定义：`{r['depth_endpoint']}`，即该 rep 在该链上走完了全部步骤的多大比例。"
             "用与主判据**完全相同**的分层、MH 权重与 SPEC2 §5.3 剔除规则，只是不做二值化。")
    L.append("")
    L.append("| 量 | 值 |")
    L.append("|---|---|")
    L.append(f"| 层加权深度均值差 MD | **{r['depth_md']:+.4f}** |")
    L.append(f"| MD 的标准误 | {r['depth_se']:.4f} |")
    L.append(f"| MD 的 95% CI | [{r['depth_ci_low']:+.4f}, {r['depth_ci_high']:+.4f}]"
             f"（宽度 {r['depth_ci_width']:.4f}） |")
    L.append(f"| 参与层数 | {r['depth_n_strata']}（与主判据同一批层） |")
    L.append("")
    L.append(f"**为什么必须有这一栏**：{r['n_strata_zero_headroom']}/{r['n_strata_used']} "
             "个层在二值终点上**零余量**（两臂全走通或全未走通）。这些层对 CMH 贡献权重却"
             "不贡献信号，会把合并 RD 拉向 0 并让 CI 变窄，于是 SPEC2 §5.2 的「无显著效应"
             "（确定的阴性）」有可能是**测不出来**而不是真的没有效应。"
             "根因是 B2 的入选判据① 只要求 `totalSuccessStep>0`（有一步成功），"
             "并不保证\"整链走通\"这个更严的终点有方差。")
    if r["zero_headroom_strata"]:
        L.append("")
        L.append("| 案例 | 链签名 | n(treat) | n(control) | 形态 |")
        L.append("|---|---|---|---|---|")
        for z in r["zero_headroom_strata"]:
            L.append(f"| `{z['case']}` | `{z['chain_sig']}` | {z['n_treat']} | {z['n_control']} | "
                     f"{'两臂全走通（天花板）' if z['all_walked'] else '两臂全未走通（地板）'} |")
    L.append("")
    L.append("### 案例级方向一致性（**仅描述性检查，不作为假设检验**）")
    L.append("")
    L.append("n=5 时双侧置换检验的最小可达 p 值 = 2/2⁵ = "
             f"**{MIN_PERMUTATION_P_AT_N5}** > 0.05，即无论数据多干净都永远无法显著。"
             "把它当检验用等于规定任何正向结论都不可达，故只作描述性报告（SPEC2 §5.1）。")
    L.append("")
    L.append("SPEC2 §5.2 的「≥4/5 案例方向一致」按 PREREG 裁定 2 取**不反号**口径："
             "RD 恰为 0 的案例（两臂都全走通或都不走通的天花板/地板效应）既不支持也不反对，"
             "计为一致；只有**反号**案例才算不一致。5 案例下这等价于「至多 1 个案例反号」。"
             "严格同号口径同时给出，若两者会导致不同标签，正文必须写明。")
    L.append("")
    L.append("| 案例 | n(treat) | n(control) | 走通率(treat) | 走通率(control) | RD | 方向 |")
    L.append("|---|---|---|---|---|---|---|")
    for c in r["cases"]:
        f1 = "—" if c["rate_treat"] is None else f"{c['rate_treat']:.3f}"
        f0 = "—" if c["rate_control"] is None else f"{c['rate_control']:.3f}"
        frd = "—" if c["rd"] is None else f"{c['rd']:+.3f}"
        L.append(f"| `{c['case']}` | {c['n_treat']} | {c['n_control']} | {f1} | {f0} | {frd} "
                 f"| {c['direction'] or '—'} |")
    L.append("")
    L.append("### 被 fuzz 的链子集是否两臂一致（效度威胁披露）")
    L.append("")
    L.append("B2 判据③ 比的是 puring **候选池**的集合签名，而 `--chains 2` 只 fuzz 其中 2 条，"
             "所以「候选池相同」并不蕴含「两臂被比较的是同一批链」。"
             "实测 B2 的 RuoYi（22 条 puring 链、候选池签名两臂完全相同）中，"
             "`off` 臂 3 轮抽中了 3 条不同链而 `full` 臂只有 2 条。"
             "按链签名分层会把单臂独有的链剔为薄层，但**吸收不等于披露**，故逐案例列出：")
    L.append("")
    L.append("| 案例 | 被 fuzz 的链数(treat) | 被 fuzz 的链数(control) | 子集一致 | 仅单臂出现 |")
    L.append("|---|---|---|---|---|")
    for c in r["chain_selection"]:
        only = "、".join(f"`{s}`" for s in c["only_treat"] + c["only_control"]) or "—"
        L.append(f"| `{c['case']}` | {c['n_sigs_treat']} | {c['n_sigs_control']} | "
                 f"{'✅' if c['subsets_match'] else '❌'} | {only} |")
    L.append("")
    L.append(f"共 {r['n_cases_subsets_mismatch']}/{r['n_cases']} 个案例两臂子集不一致。")
    if r["dropped_cells"]:
        L.append("")
        L.append("### §5.3 剔除记录")
        L.append("")
        L.append("| 案例 | 臂 | 有效轮数 n | 阈值 |")
        L.append("|---|---|---|---|")
        for d in r["dropped_cells"]:
            L.append(f"| `{d['case']}` | `{d['arm']}` | {d['n']} | {d['min_n']} |")
        L.append("")
        L.append("按 SPEC2 §5.3 整体剔除，**不得用不等样本量硬凑**。")
    if r["single_arm_cases"]:
        L.append("")
        L.append("只剩单臂而退出分层的案例："
                 + "、".join(f"`{s['case']}`（仅 `{s['only_arm']}`）"
                             for s in r["single_arm_cases"])
                 + "。案例级一致性表的分母已相应减小。")
    if r["thin_strata"]:
        L.append("")
        L.append("### 因单臂 n<2 而退出 CMH 与 RD 的层")
        L.append("")
        L.append("层加权 RD 的方差用无偏二项方差 p·q/(n−1)，n=1 时无定义。"
                 "只剔方差会低估不确定性，故点估计与方差**一并**剔除。")
        L.append("")
        L.append("| 案例 | 链签名 | n(treat) | n(control) |")
        L.append("|---|---|---|---|")
        for t in r["thin_strata"]:
            L.append(f"| `{t['case']}` | `{t['chain_sig']}` | {t['n_treat']} | {t['n_control']} |")
    L.append("")
    return "\n".join(L)


def warn(r):
    for c in r["chain_selection"]:
        if c["subsets_match"]:
            continue
        only_t = "、".join(f"`{s}`" for s in c["only_treat"]) or "无"
        only_c = "、".join(f"`{s}`" for s in c["only_control"]) or "无"
        print(f"WARNING: 案例 {c['case']} 两臂**被 fuzz 的链子集**不一致"
              f"（{r['treat']} {c['n_sigs_treat']} 条 vs {r['control']} {c['n_sigs_control']} 条）；"
              f"只在 {r['treat']} 臂出现: {only_t}；只在 {r['control']} 臂出现: {only_c}。"
              f"分层已把单臂独有的链剔为薄层，但这属于 11 月 QLExpress「两臂跑的不是同一条链」"
              f"的同类现象，必须在 RESULTS.md 披露", file=sys.stderr)
    for d in r["dropped_cells"]:
        print(f"WARNING: §5.3 剔除 (案例={d['case']}, 臂={d['arm']})：有效轮数 "
              f"n={d['n']} < {d['min_n']}，整格剔除、不硬凑", file=sys.stderr)
    for s in r["single_arm_cases"]:
        print(f"WARNING: 案例 {s['case']} 只剩 `{s['only_arm']}` 一臂，退出分层；"
              f"案例级一致性表分母改为 {r['n_cases']}", file=sys.stderr)
    for t in r["thin_strata"]:
        print(f"WARNING: 层 (案例={t['case']}, 链签名={t['chain_sig']}) 在某一臂只有 "
              f"n={min(t['n_treat'], t['n_control'])} 轮，RD 方差无定义 -> 同时退出 CMH 与 RD",
              file=sys.stderr)
    if r["n_strata_zero_headroom"]:
        n, tot = r["n_strata_zero_headroom"], r["n_strata_used"]
        print(f"WARNING: {n}/{tot} 个层在二值终点上**零余量**（两臂全走通或全未走通）。"
              f"这些层对 CMH 贡献权重却不贡献信号，会把合并 RD 拉向 0 并让 CI 变窄——"
              f"故本目录下的「无显著效应」可能是**测不出来**而非真的无效应，"
              f"RESULTS.md 必须同时给出连续性次要终点（归一化深度均值差 "
              f"{r['depth_md']:+.4f}，95% CI [{r['depth_ci_low']:+.4f}, {r['depth_ci_high']:+.4f}]）"
              f"并说明有多少案例本身缺乏可测空间", file=sys.stderr)
    if r["se_rd"] == 0:
        print("WARNING: RD 的标准误为 0（各层内比例全为 0 或 1），95% CI 退化为一个点；"
              "这通常意味着 fixture 或数据过于极端，解读时须知 CI 宽度不具信息量",
              file=sys.stderr)
    if r["gap_note"]:
        print(f"WARNING: {r['gap_note']}", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--evidence", required=True,
                    help="含 <案例>/<臂>/chains.csv 的目录（如 experiments/dec-deep/tree）")
    ap.add_argument("--treat", required=True, help="暴露臂（如 full）")
    ap.add_argument("--control", required=True, help="对照臂（如 full-noinject 或 off）")
    ap.add_argument("--min-n", type=int, default=DEFAULT_MIN_N,
                    help=f"§5.3 每 (案例,臂) 的最小有效轮数（默认 {DEFAULT_MIN_N}）")
    ap.add_argument("--alpha", type=float, default=0.05)
    ap.add_argument("--ci-width", type=float, default=DEFAULT_CI_WIDTH,
                    help=f"§5.2「无显著效应」的 95%% CI 宽度上限（默认 {DEFAULT_CI_WIDTH}）")
    ap.add_argument("--out", help="把完整结果写成 JSON")
    ap.add_argument("--md", help="把判定段落写成 Markdown（RESULTS.md 直接引用，避免手抄数字）")
    args = ap.parse_args()

    if not Path(args.evidence).is_dir():
        print(f"ERROR: 证据目录不存在: {args.evidence}", file=sys.stderr)
        return 1
    if args.treat == args.control:
        print(f"ERROR: --treat 与 --control 不能是同一个臂（{args.treat}）", file=sys.stderr)
        return 1

    try:
        r = analyse(args.evidence, args.treat, args.control,
                    args.min_n, args.alpha, args.ci_width)
    except AnalysisError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    warn(r)

    if args.out:
        Path(args.out).write_text(json.dumps(r, indent=2, ensure_ascii=False), encoding="utf-8")
    if args.md:
        Path(args.md).write_text(render_markdown(r), encoding="utf-8")

    print(f"[{r['treat']} vs {r['control']}] 案例 {r['n_cases']} / 层 {r['n_strata_used']}"
          f" / 观测 {r['n_observations']}")
    print(f"  CMH χ²={r['cmh_chi2']:.4f}  p={r['p_value']:.4g}")
    print(f"  RD={r['rd']:+.4f}  SE={r['se_rd']:.4f}  "
          f"95% CI=[{r['ci_low']:+.4f}, {r['ci_high']:+.4f}]  宽度={r['ci_width']:.4f}")
    print(f"  [次要终点] 归一化深度均值差 MD={r['depth_md']:+.4f}  SE={r['depth_se']:.4f}  "
          f"95% CI=[{r['depth_ci_low']:+.4f}, {r['depth_ci_high']:+.4f}]")
    print(f"  零余量层 {r['n_strata_zero_headroom']}/{r['n_strata_used']}（二值终点无可测空间）")
    print(f"  案例方向一致 {r['cases_consistent']}/{r['n_cases']}"
          f"（不反号口径，描述性；严格同号口径 cases_consistent_strict="
          f"{r['cases_consistent_strict']}）")
    print(f"  判定：{r['label']}（{'达标' if r['qualified'] else '未达标'}）")
    return 0 if r["qualified"] else 2


if __name__ == "__main__":
    sys.exit(main())
