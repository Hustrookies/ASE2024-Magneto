#!/usr/bin/env python3
"""B4 反馈闭环消融分析（SPEC2 §4 B4 验收第 9 / 10 条）。

stdlib only，与 cmh_analysis.py / budget_analysis.py 同纪律。

**本脚本存在的理由是验收第 10 条那两句措辞的区别**：

    触发数 = 0            →  只能写「机制未生效」
    触发数 > 0 且翻转 = 0  →  才可以写「阴性」

两者在数据上的表现都是"没有一次把失败翻成成功"，但含义相反：前者是**没跑起来**
（接线缺陷、开关没生效、案例选错），后者是**跑起来了但没用**（一个真实的阴性结论）。
人写报告时把前者写成后者，就会把一个 bug 汇报成一个科学结论，而且读者无从察觉。
所以判定句由 verdict() 单点产出，Markdown 里不允许出现第二个判定来源，
scripts/tests/test_feedback_analysis.sh 用三组 fixture 把它钉死。

**不出 p 值、不出置信区间**：30 个 rep 分到 3 个案例、RNG 未播种（SPEC2 §1 把播种
列为非目标），两臂不构成真正的配对样本。B3 的 D4 已经用 df=2 的 795,878 ms 区间宽度
演示过这种检验的算术后果——区间宽到任何效应都落在里面，"不显著"于是恒真。

用法：
  feedback_analysis.py --evidence experiments/dec-feedback
                       [--matrix experiments/dec-feedback.json]
                       [--arms fb-k0,fb-k3] [--reps 5] [--expect-cases 3] [--expect-arms 2]
                       --out feedback.json --md feedback.md
"""
import argparse
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
# 走通判据 `success_step == chain_len − 1` 必须与 budget_analysis / cmh_analysis **同源**：
# 三个脚本各自写一遍迟早分叉，而分叉的表现是同一批数据在两份报告里给出不同的走通比例，
# 事后无从归因。故直接导入，不重写。_read_chains 是私有名，但"同一份校验逻辑只有一份实现"
# 比命名惯例重要。
from budget_analysis import BudgetError, _read_chains, cell_outcome  # noqa: E402

EXPECTED_ARMS = 2
TRIGGER_COLUMNS = 5
DEFAULT_BUDGET_MS = 60000

# SPEC2 §3.2 的 FailureCategory。5 类**全部**列出，未观测到的显式记 0：
# 缺失的 key 会让"没观测到这一类"与"根本没统计这一类"无法区分，而 60 s 预算下
# TIMEOUT 很可能是 0——只给总数的话，"5 类枚举齐全"与"实际只观测到 3 类"的差距就被藏起来了。
ALL_CATEGORIES = ("COMPILE_ERROR", "RUNTIME_EXCEPTION", "TARGET_UNREACHED",
                  "TIMEOUT", "REACHED_NOT_TRIGGERED")

VERDICT_NOT_EFFECTIVE = "机制未生效"
VERDICT_NEGATIVE = "阴性"
VERDICT_FLIPPED = "翻转"

DEGRADE_OK = "不劣化"
DEGRADE_WORSE = "劣化"
DEGRADE_UNKNOWN = "无法判定"

SUMMARY_NAME = "summary.json"
CHAINS_NAME = "chains.csv"
TRIGGER_FILE = "feedback-trigger-count.txt"
LLM_FILE = "llm-calls.txt"
FEEDBACK_LLM_FILE = "feedback-llm-calls.txt"
CACHE_FILE = "feedback-cache-hits.txt"

NO_SIGNIFICANCE_NOTE = (
    "本报告不做显著性检验，也不给出 p 值或区间估计。理由：30 个 rep 分到 3 个案例、"
    "RNG 未播种（SPEC2 §1 把播种列为非目标），同一案例的两臂不是真正的配对样本，"
    "n=5 的逐案例比较也不具备区分「效应不存在」与「测量是噪声」的功效。"
    "B3 的 D4 已用 df=2 的 795,878 ms 区间宽度演示过这类检验的算术后果。"
    "因此这里只报三态的不劣化判定（不劣化 / 劣化 / 无法判定）与逐案例的原始分布。")

CACHE_HIT_NOTE = (
    "缓存命中的请求不计入任何一个计数器：GPTSolver 命中 QUERY_RECORD_MAP 时直接返回，"
    "不发真实 API 请求，故 llm-calls.txt 与 feedback-llm-calls.txt 记的都是**真实请求数**，"
    "两者互斥、之和等于该 rep 的真实请求总数。命中数单列在 cache_hits 一栏，"
    "因为它影响成本却不影响请求计数，混进去会让两臂的成本对比失真（阶段 A bug #7）。")


class FeedbackError(Exception):
    """证据不完整或不符合设计。抛出时**不写任何输出文件**——半成品报告比没有报告更危险。"""


def _mean(values):
    # 一律返回 float：statistics.mean 在全整数输入时返回 int，会让同一列里
    # 出现 "1" 与 "1.20" 两种格式，读者无法一眼看出它们是同一个量
    return float(statistics.mean(values)) if values else None


def _sd(values):
    # stdev 需要 n≥2；n=1 时返回 None 而不是 0，因为"没有离散度信息"与"离散度为 0"不是一回事
    return statistics.stdev(values) if len(values) >= 2 else None


def read_int_file(path, what):
    """读一个只含整数的计数文件。

    文件不存在 → 硬失败（不是 0）。llm-calls.txt / feedback-llm-calls.txt 由 Magneto.java
    在 -Dmagneto.llm.calls.metric=true 时无条件写出（runner 恒开这个开关），缺了就说明
    这个 rep 根本没跑完；把它当 0 会让"没跑"伪装成"跑完且零成本"。
    文件存在但内容为空 → 0（那是合法的"没有请求"）。
    """
    if not path.is_file():
        raise FeedbackError(f"{path} 不存在（{what}）——该 rep 可能没跑完，不能当作 0")
    text = path.read_text(encoding="utf-8").strip()
    if not text:
        return 0
    try:
        return int(text.splitlines()[0].strip())
    except ValueError as exc:
        raise FeedbackError(f"{path} 不是整数（{what}）: {text!r}") from exc


def read_int_list(path):
    """feedback-cache-hits.txt 是多行（总命中 / 反馈命中）。缺失按全 0 处理：
    它只在 k>0 或 metric 开关打开时才写，缺失不代表 rep 失败。"""
    if not path.is_file():
        return []
    out = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            out.append(int(line))
        except ValueError:
            continue
    return out


def read_triggers(path):
    """读五列 TSV 的触发日志。

    列数 ≠5 的行**跳过并计数**，不静默丢：返回的 malformed 会一路写进 JSON 与 Markdown。
    静默丢行的代价是触发数偏小，而触发数正是验收第 10 条措辞闸门的输入——
    少算到 0 就会把"跑起来了"误报成"机制未生效"。
    """
    if not path.is_file():
        return [], 0
    rows, malformed = [], 0
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.rstrip("\n")
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != TRIGGER_COLUMNS:
            malformed += 1
            continue
        rows.append({"case_id": parts[0], "step": parts[1], "category": parts[2],
                     "retries": parts[3], "flipped": parts[4].strip().lower() == "true"})
    return rows, malformed


def verdict(triggers, flips):
    """验收第 10 条的**唯一**实现处。三态互斥。

    ⚠️ 三句里都**不得引用**另外两态的措辞（连"不得写成阴性"这种免责说法也不行）：
    判定行的负向断言是逐字面匹配的，免责句里出现被禁词就会自己触发断言。
    B3 第五次空过事故正是这个形态（整文件 nohas「显著」被"不得做任何显著性声称"触发）。
    为什么另一态被挡住，写在 RESULTS.md 的措辞合规一节，不写在这一行里。
    """
    if triggers == 0:
        return (f"{VERDICT_NOT_EFFECTIVE}（触发数为 0，无法区分「无效果」与「没跑起来」；"
                f"此时不得对闭环的有效性下任何结论）")
    if flips == 0:
        return (f"{VERDICT_NEGATIVE}（闭环确实跑起来了 {triggers} 次，"
                f"但没有一次把失败翻成成功）")
    return f"{VERDICT_FLIPPED} {flips}/{triggers} 次（详见逐案例表）"


def load_matrix(path):
    if not path.is_file():
        raise FeedbackError(f"矩阵 {path} 不存在——无法判断哪个臂启用了反馈"
                            f"（k>0 的臂缺触发文件是硬失败，k=0 的臂缺触发文件是正常的）")
    try:
        matrix = json.loads(path.read_text(encoding="utf-8"))
    except ValueError as exc:
        raise FeedbackError(f"矩阵 {path} 不可解析: {exc}") from exc
    reps = matrix.get("reps") or []
    retries = {}
    budget = DEFAULT_BUDGET_MS
    for r in reps:
        arm = r.get("arm")
        if arm is not None:
            retries[arm] = r.get("feedback_retries")
        if r.get("fuzz_time"):
            budget = int(r["fuzz_time"])
    return retries, budget


def cell(evidence, pair, arm, reps, feedback_retries, budget_ms):
    """一格 (案例, 臂) 的全部证据。任何一项缺失都硬失败并点名路径。"""
    arm_dir = evidence / "tree" / pair / arm
    summary_path = arm_dir / SUMMARY_NAME
    if not summary_path.is_file():
        raise FeedbackError(
            f"{summary_path} 不存在。每一格 (案例, 臂) 都必须先由 "
            f"aggregate_projection_results.py 聚合出 summary.json。")
    try:
        summary = json.loads(summary_path.read_text(encoding="utf-8"))
    except ValueError as exc:
        raise FeedbackError(f"{summary_path} 不可解析: {exc}") from exc
    per_rep = summary.get("per_rep") or []
    if len(per_rep) != reps:
        raise FeedbackError(
            f"{summary_path}: per_rep 有 {len(per_rep)} 条，而 --reps 要求 {reps}。"
            f"不静默按 n={len(per_rep)} 出统计——那会让「没跑满」伪装成「跑满了但方差大」。")

    enabled = bool(feedback_retries)
    llm, fb_llm, cache = [], [], []
    triggers, malformed, trigger_files = [], 0, 0
    problems, triggers_without_requests = [], 0
    for k in range(1, reps + 1):
        out = arm_dir / f"rep{k}" / "output"
        llm.append(read_int_file(out / LLM_FILE, f"{pair}/{arm}/rep{k} 的 {LLM_FILE}"))
        fbv = read_int_file(out / FEEDBACK_LLM_FILE,
                            f"{pair}/{arm}/rep{k} 的 {FEEDBACK_LLM_FILE}")
        fb_llm.append(fbv)
        cache.append(sum(read_int_list(out / CACHE_FILE)))
        tpath = out / TRIGGER_FILE
        if tpath.is_file():
            trigger_files += 1
            rows, bad = read_triggers(tpath)
            triggers.extend(rows)
            malformed += bad
            if fbv == 0:
                # 合法但值得披露：闭环跑了、却一次真实请求都没发（全部命中缓存）。
                # 不报错——报错会让一个正常的缓存行为变成批次失败。
                triggers_without_requests += 1
        elif fbv > 0:
            # FeedbackRetryLoop.retry 结束时**必然**调一次 onTrigger，而反馈域的真实请求
            # 只可能发生在该循环内部。所以「发了反馈请求却没有触发记录」是硬矛盾：
            # 要么埋点漏了，要么这个 rep 的产物被清理过。
            problems.append(f"{arm_dir / f'rep{k}' / 'output' / TRIGGER_FILE} 不存在，"
                            f"但该 rep 有 {fbv} 次反馈请求")
        if not enabled and fbv > 0:
            # k=0 臂发出反馈请求 = FeedbackGate 漏了（验收第 5 条被破坏，
            # 且 B2/B3 的 off/full 基线可比性被污染）。Task 10 的 M4 变异钉的就是这条门控。
            problems.append(f"{arm_dir / f'rep{k}'}: k=0 臂却有 {fbv} 次反馈请求"
                            f"——准入门（FeedbackGate）漏了")
    if problems:
        raise FeedbackError(
            f"{pair}/{arm} 的触发证据自相矛盾，拒绝出统计：\n  " + "\n  ".join(problems))

    try:
        rows = _read_chains(arm_dir / CHAINS_NAME, f"{pair}/{arm}")
        outcome = cell_outcome(rows, budget_ms)
        outcome["mean_success_step"] = _mean([int(r["success_step"]) for r in rows])
    except BudgetError:
        # 链级证据不可得 → 这一格无法参与走通比较。不硬失败（否则一个案例的链级缺失
        # 会让整份报告产不出来），但也**绝不**退化成「不劣化」——那是把缺证据当成好结果。
        outcome = None

    return {"pair": pair, "arm": arm, "reps": reps,
            "feedback_retries": feedback_retries,
            "triggers": len(triggers),
            "flips": sum(1 for t in triggers if t["flipped"]),
            "by_category": {c: sum(1 for t in triggers if t["category"] == c)
                            for c in ALL_CATEGORIES},
            "unknown_categories": sorted({t["category"] for t in triggers}
                                         - set(ALL_CATEGORIES)),
            "malformed_trigger_lines": malformed,
            "trigger_files_found": trigger_files,
            "triggers_without_requests": triggers_without_requests,
            "llm_calls": llm, "feedback_llm_calls": fb_llm, "cache_hits": cache,
            "outcome": outcome}


def llm_comparison(cells, arms):
    out = {}
    for arm in arms:
        rows = [c for c in cells if c["arm"] == arm]
        # ⚠️ 两臂对比只用 llm-calls.txt（已剔除反馈调用）。用 llm + feedback 之和的话，
        # k=3 臂必然更大，"反馈有没有让基线侧变贵"这个问题就被自己的算式回答了。
        flat_llm = [v for c in rows for v in c["llm_calls"]]
        flat_fb = [v for c in rows for v in c["feedback_llm_calls"]]
        flat_cache = [v for c in rows for v in c["cache_hits"]]
        out[arm] = {
            "n": len(flat_llm),
            "mean_llm_calls": _mean(flat_llm),
            "sd_llm_calls": _sd(flat_llm),
            "total_llm_calls": sum(flat_llm),
            "mean_feedback_llm_calls": _mean(flat_fb),
            "total_feedback_llm_calls": sum(flat_fb),
            "mean_cache_hits": _mean(flat_cache),
            "total_cache_hits": sum(flat_cache),
        }
    return out


def non_degradation(cells, arms, pairs):
    """三态不劣化判定。

    **主判据走通比例、次判据 success_step 深度均值**，两个都比。只比走通比例的话，
    本批次那种"三个案例没有任何一条链走通"的情形会让两臂都是 0.00，
    「不劣化」于是一个空转结论——它没说错，但也不携带任何信息，
    而深度上的退化会被完全掩盖（B4 的真实数据正是这个形态，故 walk_degenerate 必须显式披露）。

    仍不出 p 值/区间：见 NO_SIGNIFICANCE_NOTE。
    """
    base, treat = arms[0], arms[1]
    by = {(c["pair"], c["arm"]): c for c in cells}
    per_case, incomplete, worse, comparable = [], [], [], []
    for pair in pairs:
        a, b = by.get((pair, base)), by.get((pair, treat))
        entry = {"pair": pair}
        if a is None or b is None or a["outcome"] is None or b["outcome"] is None:
            incomplete.append(pair)
            entry["comparable"] = False
            for arm, c in ((base, a), (treat, b)):
                entry[arm] = ({"walked": None, "walk_fraction": None, "n": None,
                               "mean_success_step": None} if c is None or c["outcome"] is None
                              else {"walked": c["outcome"]["walked"],
                                    "walk_fraction": c["outcome"]["walk_fraction"],
                                    "n": c["outcome"]["n"],
                                    "mean_success_step": c["outcome"]["mean_success_step"]})
        else:
            entry["comparable"] = True
            for arm, c in ((base, a), (treat, b)):
                entry[arm] = {"walked": c["outcome"]["walked"],
                              "walk_fraction": c["outcome"]["walk_fraction"],
                              "n": c["outcome"]["n"],
                              "mean_success_step": c["outcome"]["mean_success_step"]}
            comparable.append(entry)
            bw, tw = entry[base]["walk_fraction"], entry[treat]["walk_fraction"]
            bd = entry[base]["mean_success_step"]
            td = entry[treat]["mean_success_step"]
            # 走通比例优先；两臂走通比例相等时，退一步比深度
            if tw < bw or (tw == bw and td is not None and bd is not None and td < bd):
                worse.append(pair)
        per_case.append(entry)
    # 走通判据是否失去判别力：所有可比案例的两臂走通比例都是 0
    walk_degenerate = bool(comparable) and all(
        e[base]["walk_fraction"] == 0 and e[treat]["walk_fraction"] == 0 for e in comparable)
    if incomplete:
        v = DEGRADE_UNKNOWN
    elif worse:
        v = DEGRADE_WORSE
    else:
        v = DEGRADE_OK
    return {"verdict": v, "baseline_arm": base, "treatment_arm": treat,
            "cells": per_case, "incomplete": incomplete, "degraded": worse,
            "walk_degenerate": walk_degenerate,
            "criteria": "主判据 walk_fraction（success_step == chain_len − 1），"
                        "两臂相等时次判据 mean_success_step"}


def fmt(v, nd=2):
    if v is None:
        return "n/a"
    if isinstance(v, float):
        return f"{v:.{nd}f}"
    return str(v)


def render_markdown(data):
    j = data
    tot = j["totals"]
    lines = []
    lines.append("## B4 反馈闭环消融（k=0 vs k=3）")
    lines.append("")
    lines.append(f"证据根 `{j['evidence']}`｜矩阵 `{j['matrix']}`｜"
                 f"案例 {len(j['cases'])} 个｜每格 {j['reps_expected']} 轮｜"
                 f"臂 {' / '.join(j['arms'])}")
    lines.append("")
    lines.append("### 判定")
    lines.append("")
    lines.append(f"**判定：** {j['verdict']}")
    lines.append("")
    lines.append(f"**不劣化判定：** {j['non_degradation']['verdict']}"
                 f"（{j['non_degradation']['baseline_arm']} → "
                 f"{j['non_degradation']['treatment_arm']}，"
                 f"判据 `success_step == chain_len − 1`，与 budget_analysis / cmh_analysis 同源）")
    if j["non_degradation"]["incomplete"]:
        lines.append("")
        lines.append("链级证据不足、无法参与比较的案例："
                     + "、".join(f"`{p}`" for p in j["non_degradation"]["incomplete"])
                     + "。**缺证据不退化成「不劣化」**，故总判定为「无法判定」。")
    if j["non_degradation"]["degraded"]:
        lines.append("")
        lines.append("走通比例（或走通比例相等时的 success_step 深度）低于 k=0 臂的案例："
                     + "、".join(f"`{p}`" for p in j["non_degradation"]["degraded"]))
    if j["non_degradation"].get("walk_degenerate"):
        lines.append("")
        lines.append("⚠️ **走通判据在本批数据上失去判别力**：所有可比案例的两臂走通比例都是 "
                     "0.00——没有任何一条链达到 `success_step == chain_len − 1`。"
                     "因此上面的判定完全由次判据（`success_step` 深度均值）支撑，"
                     "读者不应把它理解成走通率上的结论。深度逐案例对照见下表。")
    lines.append("")
    lines.append("### ① 触发次数与 ② 翻转次数（验收第 9 条）")
    lines.append("")
    lines.append(f"- 触发总数：**{tot['triggers']}**（= 各 rep `feedback-trigger-count.txt` 行数之和）")
    lines.append(f"- 翻转总数：**{tot['flips']}**（= 第 5 列为 `true` 的行数之和，即从失败翻成成功）")
    if tot["malformed_trigger_lines"]:
        lines.append(f"- ⚠️ 列数≠5 而被跳过的触发行：**{tot['malformed_trigger_lines']}** 行"
                     f"（未静默丢弃，触发数已按有效行计）")
    lines.append("")
    lines.append("### 按 FailureCategory 的触发分布")
    lines.append("")
    lines.append("5 类**全部**列出。计数为 0 的类别是「本次没观测到」，不是「没统计」——")
    lines.append("只给触发总数会把这个差距藏起来。其中 TIMEOUT 结构上就近乎不可达：")
    lines.append("`validateInvokeResult` 把「已到达 + 输入合法 + 超时」判成**成功**，闭环不会启动；")
    lines.append("且 `FuzzRunner.TIME_OUT` 为 90000 ms，大于 60 s 的步预算。")
    lines.append("")
    lines.append("| 类别 | 触发数 | 其中翻转 |")
    lines.append("|---|---|---|")
    for c in ALL_CATEGORIES:
        lines.append(f"| {c} | {tot['by_category'][c]} | {tot['flips_by_category'][c]} |")
    if tot["unknown_categories"]:
        for c in tot["unknown_categories"]:
            lines.append(f"| ⚠️ 未知类别 {c} | {tot['by_category_extra'][c]} | — |")
    lines.append("")
    lines.append("### ③ 剔除反馈调用后的两臂 LLM 对比（验收第 9 条）")
    lines.append("")
    lines.append("| 臂 | reps | llm-calls 均值 | SD | feedback-llm-calls 均值 | 缓存命中均值 |")
    lines.append("|---|---|---|---|---|---|")
    for arm in j["arms"]:
        c = j["llm_comparison"][arm]
        lines.append(f"| {arm} | {c['n']} | {fmt(c['mean_llm_calls'])} | {fmt(c['sd_llm_calls'])} "
                     f"| {fmt(c['mean_feedback_llm_calls'])} | {fmt(c['mean_cache_hits'])} |")
    lines.append("")
    lines.append("两臂对比用的是 `llm-calls.txt`（**已剔除**反馈调用），不是两个计数器之和："
                 "k=3 臂的反馈调用是机制本身的成本，把它算进基线侧会让「反馈有没有让常规"
                 "请求变多」这个问题被算式自己回答掉。")
    lines.append("")
    lines.append("### 逐案例逐臂明细")
    lines.append("")
    lines.append("| 案例 | 臂 | k | 触发 | 翻转 | llm-calls 均值 | 反馈 llm 均值 | 走通 | 走通比例 | success_step 均值 |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|")
    for c in j["cells"]:
        o = c["outcome"] or {}
        lines.append(
            f"| {c['pair']} | {c['arm']} | {fmt(c['feedback_retries'])} | {c['triggers']} "
            f"| {c['flips']} | {fmt(_mean(c['llm_calls']))} | {fmt(_mean(c['feedback_llm_calls']))} "
            f"| {fmt(o.get('walked'))} | {fmt(o.get('walk_fraction'))} "
            f"| {fmt(o.get('mean_success_step'))} |")
    lines.append("")
    lines.append("### 免责注记")
    lines.append("")
    lines.append(f"- {NO_SIGNIFICANCE_NOTE}")
    lines.append(f"- {CACHE_HIT_NOTE}")
    lines.append("")
    return "\n".join(lines)


def analyse(evidence, matrix_path, arms, reps, expect_cases, expect_arms):
    if len(arms) != expect_arms:
        raise FeedbackError(
            f"臂数不符：收到 {len(arms)} 个（{arms}），要求 {expect_arms} 个。"
            f"B4 的消融是 k=0 / k=3 两臂配对，多一个或少一个都不是这个设计。")
    retries_by_arm, budget_ms = load_matrix(matrix_path)
    for arm in arms:
        if arm not in retries_by_arm:
            raise FeedbackError(
                f"矩阵 {matrix_path} 里没有臂 {arm} 的 feedback_retries——"
                f"无法判断该臂是否启用了反馈，也就无法判断缺触发文件是正常还是异常。")

    # 不劣化判定是 arms[0] → arms[1] 的**方向**比较。顺序颠倒不会报错，只会把结论静默反向
    # （同一批数据从「劣化」变成「不劣化」），所以要求 feedback_retries 严格递增。
    ordered = [(retries_by_arm[a] or 0) for a in arms]
    if any(ordered[i] >= ordered[i + 1] for i in range(len(ordered) - 1)):
        raise FeedbackError(
            f"--arms 的顺序必须是「基线臂在前、处理臂在后」：收到 {arms}，"
            f"对应 feedback_retries = {ordered}。顺序颠倒会把不劣化判定的方向静默反转。")

    tree = evidence / "tree"
    if not tree.is_dir():
        raise FeedbackError(f"{tree} 不存在——批次还没跑，或 --evidence 指错了目录")
    pairs = sorted(p.name for p in tree.iterdir() if p.is_dir())
    if not pairs:
        raise FeedbackError(f"{tree} 下没有任何案例目录")
    if expect_cases is not None and len(pairs) != expect_cases:
        raise FeedbackError(
            f"案例数不符：{tree} 下有 {len(pairs)} 个（{pairs}），--expect-cases 要求 "
            f"{expect_cases} 个。少了就是批次没跑全，多了就是目录里混进了别的实验。")

    cells = []
    for pair in pairs:
        for arm in arms:
            cells.append(cell(evidence, pair, arm, reps, retries_by_arm[arm], budget_ms))

    triggers = sum(c["triggers"] for c in cells)
    flips = sum(c["flips"] for c in cells)
    by_cat = {cat: sum(c["by_category"][cat] for c in cells) for cat in ALL_CATEGORIES}
    flips_by_cat = {cat: 0 for cat in ALL_CATEGORIES}
    # 逐类别的翻转数要重读一遍原始行（cell 里只留了计数），故在此重算
    for pair in pairs:
        for arm in arms:
            for k in range(1, reps + 1):
                tp = evidence / "tree" / pair / arm / f"rep{k}" / "output" / TRIGGER_FILE
                rows, _ = read_triggers(tp)
                for r in rows:
                    if r["flipped"] and r["category"] in flips_by_cat:
                        flips_by_cat[r["category"]] += 1
    unknown = sorted({u for c in cells for u in c["unknown_categories"]})
    by_cat_extra = {}
    if unknown:
        for pair in pairs:
            for arm in arms:
                for k in range(1, reps + 1):
                    tp = evidence / "tree" / pair / arm / f"rep{k}" / "output" / TRIGGER_FILE
                    rows, _ = read_triggers(tp)
                    for r in rows:
                        if r["category"] in unknown:
                            by_cat_extra[r["category"]] = by_cat_extra.get(r["category"], 0) + 1

    data = {
        "experiment": evidence.name,
        "evidence": str(evidence),
        "matrix": str(matrix_path),
        "arms": list(arms),
        "reps_expected": reps,
        "cases": pairs,
        "budget_ms": budget_ms,
        "feedback_retries_by_arm": {a: retries_by_arm[a] for a in arms},
        "totals": {
            "triggers": triggers,
            "flips": flips,
            "by_category": by_cat,
            "flips_by_category": flips_by_cat,
            "unknown_categories": unknown,
            "by_category_extra": by_cat_extra,
            "malformed_trigger_lines": sum(c["malformed_trigger_lines"] for c in cells),
        },
        "verdict": verdict(triggers, flips),
        "llm_comparison": llm_comparison(cells, arms),
        "non_degradation": non_degradation(cells, arms, pairs),
        "cells": [{k: v for k, v in c.items() if k != "outcome"} | {"outcome": c["outcome"]}
                  for c in cells],
        "notes": {"no_significance": NO_SIGNIFICANCE_NOTE, "cache_hits": CACHE_HIT_NOTE},
    }
    return data


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--evidence", required=True, help="批次证据根（含 tree/<pair>/<arm>/）")
    ap.add_argument("--matrix", default=None,
                    help="参数矩阵 JSON；默认取 <evidence>.json（B1 起的命名惯例）")
    ap.add_argument("--arms", default="fb-k0,fb-k3")
    ap.add_argument("--reps", type=int, default=5)
    ap.add_argument("--expect-cases", dest="expect_cases", type=int, default=None)
    ap.add_argument("--expect-arms", dest="expect_arms", type=int, default=EXPECTED_ARMS)
    ap.add_argument("--out", required=True, help="JSON 输出路径")
    ap.add_argument("--md", required=True, help="Markdown 片段输出路径")
    args = ap.parse_args()

    evidence = Path(args.evidence)
    matrix_path = Path(args.matrix) if args.matrix else evidence.with_suffix(".json")
    arms = [a.strip() for a in args.arms.split(",") if a.strip()]

    try:
        data = analyse(evidence, matrix_path, arms, args.reps,
                       args.expect_cases, args.expect_arms)
        # 两份输出都算好了才落盘：任何一步抛错都不留下半成品
        md = render_markdown(data)
        payload = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    except (FeedbackError, BudgetError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(payload, encoding="utf-8")
    Path(args.md).parent.mkdir(parents=True, exist_ok=True)
    Path(args.md).write_text(md, encoding="utf-8")

    t = data["totals"]
    print(f"写出 {out} 与 {args.md}")
    print(f"  {len(data['cases'])} 案例 × {len(arms)} 臂 × {args.reps} 轮")
    print(f"  触发 {t['triggers']} 次 / 翻转 {t['flips']} 次 / 畸形行 {t['malformed_trigger_lines']}")
    print(f"  判定：{data['verdict']}")
    print(f"  不劣化：{data['non_degradation']['verdict']}")
    if t["malformed_trigger_lines"]:
        print(f"  ⚠️ 有 {t['malformed_trigger_lines']} 行列数≠5 被跳过，详见 JSON", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
