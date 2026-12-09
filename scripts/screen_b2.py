#!/usr/bin/env python3
"""B2 广度筛：批次级验收 + 三判据筛选 → deep5.txt / excluded.md（SPEC2 §4 B2 任务 4）。

用法：
  screen_b2.py --workdir experiments/dec-screen --matrix experiments/dec-screen.json
               [--dataset dataset/dataset_v1.csv]
               [--out-deep dataset/deep5.txt] [--out-excluded dataset/excluded.md]
               [--n-deep 5] [--max-bad-reps 5] [--min-ok-reps N]
               [--min-off-success 2] [--max-breakpoint-rate 0.9] [--no-reaggregate]
               [--exclude-pair '<pair_id>=<排除理由>']...

退出码：
  0  批次合格且筛出 --n-deep 对
  1  硬失败——批次本身不合格（缺 rep、jar 不一致、出现 --fuzz-time 告警、
     成功 rep 缺产物、失败轮数超限触发 §6 R2）；**不得把不合格的批次喂给 B3**
  2  批次合格但通过三判据的对不足 --n-deep：这不是数据错了，而是触发 §6 R10 ②
     （D3 案例数降到实际可得、**轮数保持 20 不减**）。用独立退出码把它与硬失败分开，
     沿用 validate_dataset.py 对 R1 的处理方式。

三判据（SPEC2 §4 B2，同时满足才入选）：
  ① `off` 臂 3 轮中 ≥2 轮 `totalSuccessStep>0`
     —— off 臂自己就能跑通，才有"注入是否让它更快/更稳"可言；
     off 全败的对两臂都是 0，进 CMH 只会贡献一个全零层。
     只数 `exit-status=0` 的轮：崩溃轮的 report.json 可能残留上一步的成功计数。
  ② 断点率 <90%
     —— 分母取自 `projection.json`，它覆盖**全部 puring 链**而非只被 fuzz 的那 2 条
     （实测 validator：6 条链 28 步 20 断点 = 71.4%）。断点率过高意味着投影几乎没有
     可跳过的步骤，full 与 off 的行为差异被压缩到噪声量级。
  ③ 两臂链签名集合相同
     —— 这是 11 月 QLExpress 事故的直接防线：两臂实际跑了不同的链，于是得出
     "`full` 臂 LLM 请求数反而更高"的假象。B1 的 chain_stability 是在 `--skip-fuzz`
     下测的，这里在**真 fuzz** 的产物上重测一遍，且要求两臂 6 轮的集合签名全部相等
     （不只是"各自内部稳定"）。口径沿用 chain_signature.py：集合相等，不看条数、
     不看 chain_index、不看顺序。

为什么先重新聚合一遍：队列里 `clean_run_dir.sh` 是在 `run_projection_experiment.sh`
返回**之后**才压缩 run.log 的，所以批次期间写下的 summary.json 读的是未压缩日志。
这里不带 `--allow-partial-reps` 严格重跑，一举两得——既在压缩后的产物上复验了
"聚合口径与压缩前一致"（B0 已在 v3-validator 上证过 sha256 逐一相同），
又让"矩阵说 3 轮而实际只有 2 个 rep 目录"这类残缺直接失败而不是静默按 n=2 算。
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import chain_signature  # noqa: E402  集合签名口径只能有一份实现
# 多样性的四个维度与 select_screen18 共用同一份定义：广度筛的选样与"通过者多于名额时挑谁"
# 若各写一套，就会出现两次选择用了不同的多样性口径而无法互相解释。
from select_screen18 import DIMENSIONS  # noqa: E402

AGGREGATOR = HERE / "aggregate_projection_results.py"

FUZZ_TIME_WARNING = "WARNING: --fuzz-time"

CRITERION_KEYS = ("off_success", "breakpoint_rate", "chain_sig")

# excluded.md 里的字段名 -> 判据名。两处必须用同一份映射，
# 否则会出现"文件里写 ✅ 而结论行说未通过"的自相矛盾。
CRITERION_LABELS = {"off_success": "①off臂成功轮数",
                    "breakpoint_rate": "②断点率",
                    "chain_sig": "③两臂链签名集合"}


class BatchError(Exception):
    """批次不合格（硬失败，退出码 1）。"""


def reaggregate(mode_dir, mode, reps):
    """严格重跑聚合器：缺 rep 即失败，不用 --allow-partial-reps 兜过去。"""
    cmd = [sys.executable, str(AGGREGATOR), "--mode-dir", str(mode_dir),
           "--mode", mode, "--reps", str(reps)]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise BatchError(
            f"{mode_dir}: 严格聚合失败（rc={proc.returncode}）。\n"
            + (proc.stdout.strip() or "") + "\n" + (proc.stderr.strip() or "")
            + "\n  处置：矩阵声称的轮数与实际 rep 目录数不符时不得静默按少轮聚合；"
              "补齐缺失的 rep（batch_runner 续跑即可）后重试。")
    summary_path = mode_dir / "summary.json"
    if not summary_path.is_file():
        raise BatchError(f"{mode_dir}: 聚合器退出 0 却没写出 summary.json")
    return json.loads(summary_path.read_text(encoding="utf-8"))


def load_summaries(workdir, matrix, reaggregate_flag, exclusions=None):
    """-> (pairs, arms, reps, {(pair, arm): summary})，并校验每臂的轮数一致。

    exclusions 里的对在**读取任何产物之前**就被移出 cohort：批次级判据（ok 轮数、
    失败轮数、jar 一致性、产物齐全性）只在剩余对上评估，于是一个已根因定位、
    确定不可 fuzz 的对不会把整批判成不合格。
    """
    exclusions = exclusions or {}
    design = matrix["design"]
    reps = design["reps"]
    first = design.get("first_rep", 1)
    arms = list(design["arms"])
    all_pairs = []
    for entry in matrix["reps"]:
        if entry["pair_id"] not in all_pairs:
            all_pairs.append(entry["pair_id"])

    unknown = sorted(set(exclusions) - set(all_pairs))
    if unknown:
        raise BatchError(f"--exclude-pair 点名了矩阵里不存在的对: {unknown}"
                         f"（拼写错误必须被发现，否则会静默排除掉一个本该参与筛选的对）")
    pairs = [p for p in all_pairs if p not in exclusions]
    if not pairs:
        raise BatchError("所有对都被 --exclude-pair 排除了，没有可筛选的 cohort")

    summaries = {}
    for pair in pairs:
        for arm in arms:
            mode_dir = workdir / "tree" / pair / arm
            if not mode_dir.is_dir():
                raise BatchError(f"{mode_dir}: mode 目录不存在（该臂一轮都没跑？）")
            mode = next(e["mode"] for e in matrix["reps"]
                        if e["pair_id"] == pair and e["arm"] == arm)
            if reaggregate_flag:
                summaries[(pair, arm)] = reaggregate(mode_dir, mode, first + reps - 1)
            else:
                path = mode_dir / "summary.json"
                if not path.is_file():
                    raise BatchError(f"{path}: 不存在（用 --no-reaggregate 时须已由批次产出）")
                summaries[(pair, arm)] = json.loads(path.read_text(encoding="utf-8"))
            got = len(summaries[(pair, arm)].get("per_rep") or [])
            if got != reps:
                raise BatchError(f"{mode_dir}: summary.json 只有 {got} 轮，矩阵声称 {reps} 轮")
    return pairs, arms, reps, summaries


def check_batch(workdir, matrix, summaries, pairs, arms, reps, max_bad_reps, min_ok_reps):
    """批次级验收。返回 (ok_reps, total_reps, 问题列表)。"""
    problems = []
    ok_reps = total_reps = 0
    shas = {}
    for (pair, arm), summary in sorted(summaries.items()):
        for info in summary.get("per_rep") or []:
            total_reps += 1
            if info.get("exit_status") == 0:
                ok_reps += 1
            sha = info.get("jar_sha256")
            if sha:
                shas.setdefault(sha, []).append(f"{pair}/{arm}/rep{info.get('rep')}")
            if info.get("exit_status") == 0:
                rep_dir = workdir / "tree" / pair / arm / f"rep{info.get('rep')}"
                for name in ("report.json", "llm-calls.txt"):
                    if not (rep_dir / "output" / name).is_file():
                        problems.append(
                            f"{pair}/{arm}/rep{info.get('rep')}: exit-status=0 却缺 output/{name}"
                            f"（验收标准要求每个成功 rep 都有这两份产物；缺了就无法参与判据①与成本对照）")

    if len(shas) > 1:
        detail = "; ".join(f"{s[:12]}… → {len(v)} 个 rep（如 {v[0]}）" for s, v in sorted(shas.items()))
        problems.append(f"全批 jar sha256 不一致：{detail}。跨臂比较的前提是同一个 jar，"
                        f"这批数据不可用于统计。")

    bad = total_reps - ok_reps
    if min_ok_reps is not None and ok_reps < min_ok_reps:
        problems.append(f"exit-status=0 的 rep 只有 {ok_reps}，低于 --min-ok-reps {min_ok_reps}")
    if bad > max_bad_reps:
        problems.append(f"失败/缺失 {bad} 轮 > {max_bad_reps} —— 触发 SPEC2 §6 R2；"
                        f"降级前先确认是内存（oom）还是工程本身跑不通")

    warn_hits = find_fuzz_time_warnings(workdir)
    if warn_hits:
        problems.append(f"全批出现 {len(warn_hits)} 处 `{FUZZ_TIME_WARNING}` 告警，"
                        f"验收要求 0 处：{', '.join(warn_hits[:6])}"
                        + ("…" if len(warn_hits) > 6 else "")
                        + "。说明这些轮的预算低于 60 s，测的是噪声（§5.4）。")

    return ok_reps, total_reps, problems


def find_fuzz_time_warnings(workdir):
    """扫全批 run.log / run.log.gz，返回命中告警的 rep 名（相对 workdir）。"""
    import gzip
    import zlib
    hits = []
    for log in sorted(list(workdir.rglob("run.log")) + list(workdir.rglob("run.log.gz"))):
        opener = (gzip.open(log, "rt", encoding="utf-8", errors="replace")
                  if log.name.endswith(".gz") else
                  log.open(encoding="utf-8", errors="replace"))
        try:
            for raw in opener:
                if FUZZ_TIME_WARNING in raw:
                    rel = log.relative_to(workdir)
                    hits.append(str(rel.parent if rel.parent != Path(".") else rel))
                    break
        except (OSError, EOFError, zlib.error):
            continue
        finally:
            opener.close()
    return hits


def set_sigs_for(workdir, pair, arm, reps):
    """该 (pair, arm) 各轮的链集合签名；产不出签名的轮记 None。"""
    sigs = []
    for k in range(1, reps + 1):
        rep_dir = workdir / "tree" / pair / arm / f"rep{k}"
        puring = sorted(rep_dir.rglob(chain_signature.PURING_NAME))
        if not puring:
            sigs.append(None)
            continue
        try:
            sigs.append(chain_signature.summarize(puring[0])["set_sig"])
        except chain_signature.UnusableInput:
            sigs.append(None)
    return sigs


def breakpoint_rate(summary):
    """断点率 = 全部有投影埋点的轮的 breakpoints 之和 / steps 之和。"""
    steps = sum(r.get("projection_steps") or 0 for r in summary.get("per_rep") or [])
    bps = sum(r.get("projection_breakpoints") or 0 for r in summary.get("per_rep") or [])
    if steps <= 0:
        return None, 0, 0
    return bps / steps, steps, bps


def off_success(summary):
    """off 臂里 exit-status=0 且 totalSuccessStep>0 的轮数（崩溃轮不计，见 docstring 判据①）。"""
    n = 0
    for r in summary.get("per_rep") or []:
        if r.get("exit_status") != 0:
            continue
        tss = r.get("total_success_step")
        if isinstance(tss, (int, float)) and tss > 0:
            n += 1
    return n


def screen_pair(workdir, pair, arms, reps, summaries, min_off_success, max_rate):
    """返回 (是否通过三判据, 判据明细 dict)。"""
    off_arm = "off" if "off" in arms else arms[0]
    detail = {}

    n_off = off_success(summaries[(pair, off_arm)])
    detail["off_success"] = f"{n_off}/{reps}"
    crit1 = n_off >= min_off_success

    # 断点率只在投影臂上有意义；off 臂没有 projection.json
    proj_arms = [a for a in arms if a != "off"]
    rate, steps, bps = None, 0, 0
    for arm in proj_arms:
        r, s, b = breakpoint_rate(summaries[(pair, arm)])
        if r is not None:
            rate, steps, bps = r, s, b
            break
    if rate is None:
        detail["breakpoint_rate"] = "无投影埋点（projection.json 缺失或 steps=0）"
        crit2 = False
    else:
        detail["breakpoint_rate"] = f"{rate:.1%}（steps={steps} breakpoints={bps}）"
        crit2 = rate < max_rate

    all_sigs = []
    for arm in arms:
        all_sigs.append((arm, set_sigs_for(workdir, pair, arm, reps)))
    flat = [s for _, sigs in all_sigs for s in sigs]
    missing = sum(1 for s in flat if s is None)
    distinct = sorted({s for s in flat if s is not None})
    if missing or len(distinct) != 1:
        per_arm = "  ".join(f"{a}={sorted({x for x in sigs if x}) or '无'}" for a, sigs in all_sigs)
        detail["chain_sig"] = (f"不一致（{len(arms) * reps} 轮里 {missing} 轮无签名、"
                               f"{len(distinct)} 种集合）: {per_arm}")
        crit3 = False
    else:
        detail["chain_sig"] = f"一致（{len(flat)} 轮同为 {distinct[0]}）"
        crit3 = True

    passed = crit1 and crit2 and crit3
    detail["_criteria"] = {"①off臂成功轮数": crit1, "②断点率": crit2, "③两臂链签名集合": crit3}
    return passed, detail


def pick_most_diverse(candidates, rows_by_pair, n):
    """通过者多于名额时，按与 screen18 相同的最大覆盖口径挑 n 个（确定性）。"""
    seen = {name: set() for name, _, _ in DIMENSIONS}
    chosen, remaining = [], list(candidates)
    while remaining and len(chosen) < n:
        best, best_key = None, None
        for pair in remaining:
            row = rows_by_pair[pair]
            new = sum(1 for name, fn, _ in DIMENSIONS
                      if fn(row) is not None and fn(row) not in seen[name])
            # 这里没有配额，四个维度等权；平分按 pair_id 字典序，与 screen18 的确定性口径一致
            key = (-new, pair)
            if best_key is None or key < best_key:
                best, best_key = pair, key
        for name, fn, _ in DIMENSIONS:
            val = fn(rows_by_pair[best])
            if val is not None:
                seen[name].add(val)
        chosen.append(best)
        remaining.remove(best)
    return chosen, remaining


def write_excluded(path, pairs, details, passed, selected, matrix_rows, exclusions=None):
    lines = [
        "# B2 广度筛的排除记录",
        "",
        "对应 [SPEC2.md](../SPEC2.md) §4 B2 验收标准：本文件逐对给出三判据的**实测值**与排除理由，",
        "供 B3 的选择偏倚披露使用。通过但对落选（名额只有 5 个）的对单独标注，",
        "它们不是被判为不合适，B3 若需扩样本可直接取用。",
        "",
        "三判据（须同时满足）：",
        "",
        "- **①off_success** —— `off` 臂 3 轮中 ≥2 轮 `totalSuccessStep>0`（只数 `exit-status=0` 的轮）",
        "- **②breakpoint_rate** —— 断点率 <90%（分母取自 `projection.json`，覆盖全部 puring 链）",
        "- **③chain_sig** —— off 与 full 两臂共 6 轮的链签名**集合**全部相等",
        "",
        f"共 {len(pairs)} 对参与筛选，通过三判据 {len(passed)} 对，入选 {len(selected)} 对。",
        "",
    ]
    exclusions = exclusions or {}
    if exclusions:
        lines += [
            "## 跑批后排除（未进入三判据筛选）",
            "",
            "这些对在批次跑完后被显式移出 cohort，因此**不参与**三判据评估，也不计入批次级",
            "验收的分母。移出是一次人工干预，故理由必须写在这里，并由 `screen_b2.py",
            "--exclude-pair` 的命令行参数同时留痕——两处不一致时就无从判断是谁改的、为什么改。",
            "",
        ]
        for pair_id, reason in sorted(exclusions.items()):
            lines.append(f"- `{pair_id}` —— {reason}")
        lines.append("")
    for pair in pairs:
        detail = details[pair]
        crit = detail["_criteria"]
        if pair in selected:
            verdict = "**入选 deep**"
        elif pair in passed:
            verdict = "通过三判据但落选（名额限制，非判据不过）"
        else:
            failed = [name for name, ok_ in crit.items() if not ok_]
            verdict = "排除 —— 未通过 " + "、".join(failed)
        lines.append(f"## `{pair}`")
        lines.append("")
        lines.append(f"- 结论: {verdict}")
        for key in CRITERION_KEYS:
            lines.append(f"- {key}: {detail[key]}  {'✅' if crit[CRITERION_LABELS[key]] else '❌'}")
        row = matrix_rows.get(pair) or {}
        if row:
            lines.append(f"- 维度: client_repo={row.get('client_repo')} vuln_id={row.get('vuln_id')} "
                         f"upstream_ga={row.get('upstream_ga')} "
                         f"expected_throwable={row.get('expected_throwable')}")
        lines.append("")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines), encoding="utf-8")


def main():
    root = HERE.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--workdir", required=True, help="batch_runner 的实验根目录")
    ap.add_argument("--matrix", required=True, help="make_screen_queue.py 产出的参数矩阵 JSON")
    ap.add_argument("--dataset", default=str(root / "dataset" / "dataset_v1.csv"))
    ap.add_argument("--out-deep", dest="out_deep", default=str(root / "dataset" / "deep5.txt"))
    ap.add_argument("--out-excluded", dest="out_excluded",
                    default=str(root / "dataset" / "excluded.md"))
    ap.add_argument("--n-deep", dest="n_deep", type=int, default=5)
    ap.add_argument("--max-bad-reps", dest="max_bad_reps", type=int, default=5,
                    help="失败/缺失轮数上限（SPEC2 B2：≤5，>5 触发 §6 R2）")
    ap.add_argument("--min-ok-reps", dest="min_ok_reps", type=int, default=None,
                    help="exit-status=0 的轮数下限（默认不设，用 --max-bad-reps 判定）")
    ap.add_argument("--min-off-success", dest="min_off_success", type=int, default=2)
    ap.add_argument("--max-breakpoint-rate", dest="max_rate", type=float, default=0.9)
    ap.add_argument("--no-reaggregate", dest="reaggregate", action="store_false",
                    help="不重跑聚合器，直接读批次产出的 summary.json（默认重跑并严格校验轮数）")
    ap.add_argument("--exclude-pair", dest="exclude_pair", action="append", default=[],
                    metavar="PAIR=理由",
                    help="跑批后把某对移出 cohort（可重复）。移出后批次级判据只在剩余对上评估，"
                         "该对与理由一并写进 excluded.md。**必须带理由**：这是「接受并披露」的"
                         "编码方式，而不是把 --max-bad-reps 抬高让数字过关。")
    args = ap.parse_args()

    exclusions = {}
    for item in args.exclude_pair:
        if "=" not in item:
            print(f"ERROR: --exclude-pair 需为 '<pair_id>=<理由>' 形式，收到: '{item}'。"
                  f"无名的排除等于把一次人工干预藏进数据里。", file=sys.stderr)
            return 1
        pair_id, reason = item.split("=", 1)
        pair_id, reason = pair_id.strip(), reason.strip()
        if not pair_id or not reason:
            print(f"ERROR: --exclude-pair 的 pair_id 与理由都不能为空，收到: '{item}'",
                  file=sys.stderr)
            return 1
        exclusions[pair_id] = reason

    workdir = Path(args.workdir)
    matrix_path = Path(args.matrix)
    for path, what in ((workdir, "workdir"), (matrix_path, "矩阵")):
        if not path.exists():
            print(f"ERROR: {what} 不存在: {path}", file=sys.stderr)
            return 1
    try:
        matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"ERROR: 矩阵不可解析: {exc}", file=sys.stderr)
        return 1

    try:
        pairs, arms, reps, summaries = load_summaries(
            workdir, matrix, args.reaggregate, exclusions)
        ok_reps, total_reps, problems = check_batch(
            workdir, matrix, summaries, pairs, arms, reps,
            args.max_bad_reps, args.min_ok_reps)
    except BatchError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if exclusions:
        print(f"cohort: 矩阵 {len(exclusions) + len(pairs)} 对，跑批后排除 {len(exclusions)} 对，"
              f"实际参与筛选 {len(pairs)} 对")
        for pair_id, reason in sorted(exclusions.items()):
            print(f"  ⛔ {pair_id} —— {reason}")
    print(f"批次验收: exit-status=0 的 rep {ok_reps}/{total_reps}"
          f"（失败/缺失 {total_reps - ok_reps}，上限 {args.max_bad_reps}）")
    if problems:
        print("ERROR: 批次级验收未通过，不得把不合格的批次喂给 B3：", file=sys.stderr)
        for problem in problems:
            print(f"  ❌ {problem}", file=sys.stderr)
        return 1
    print("  ✅ jar sha256 全批一致；成功 rep 的 report.json / llm-calls.txt 齐全；"
          f"`{FUZZ_TIME_WARNING}` 出现 0 处")

    details, passed = {}, []
    for pair in pairs:
        ok_pair, detail = screen_pair(workdir, pair, arms, reps, summaries,
                                      args.min_off_success, args.max_rate)
        details[pair] = detail
        if ok_pair:
            passed.append(pair)

    matrix_rows = {}
    for entry in matrix["reps"]:
        matrix_rows.setdefault(entry["pair_id"], entry)

    print(f"\n三判据筛选: {len(pairs)} 对 → 通过 {len(passed)} 对")
    for pair in pairs:
        crit = details[pair]["_criteria"]
        marks = "".join("✅" if crit[CRITERION_LABELS[k]] else "❌" for k in CRITERION_KEYS)
        print(f"  {marks}  {pair}"
              f"  off_success={details[pair]['off_success']}"
              f"  breakpoint_rate={details[pair]['breakpoint_rate'].split('（')[0]}")

    selected, leftover = pick_most_diverse(passed, matrix_rows, args.n_deep)
    selected = sorted(selected)

    out_deep = Path(args.out_deep)
    out_deep.parent.mkdir(parents=True, exist_ok=True)
    out_deep.write_text("\n".join(selected) + ("\n" if selected else ""), encoding="utf-8")
    write_excluded(Path(args.out_excluded), pairs, details, set(passed), set(selected),
                   matrix_rows, exclusions)
    print(f"\n写出 {out_deep}（{len(selected)} 对）与 {args.out_excluded}")

    if len(passed) < args.n_deep:
        print(f"R10: 只有 {len(passed)} 对通过三判据，少于 --n-deep {args.n_deep} —— "
              f"触发 SPEC2 §6 R10 ②：D3 的案例数降到实际可得的 {len(passed)} 对，"
              f"**轮数保持 20 不减**（轮数决定统计功效、对数决定外推性，先保功效）；"
              f"不得为凑数把未通过判据的对混入 D3，也不得把 unstable 的对捞回来。"
              f"中期报告与选择偏倚段落须明示样本量。", file=sys.stderr)
        return 2
    if leftover:
        print(f"  另有 {len(leftover)} 对通过判据但因名额落选（{', '.join(sorted(leftover)[:4])}"
              + ("…" if len(leftover) > 4 else "") + "）；B3 需扩样本时可直接取用。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
