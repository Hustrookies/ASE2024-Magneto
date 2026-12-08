#!/usr/bin/env python3
"""从 dataset_v1.csv 的 ok∩stable 池里确定性地选出 B2 广度筛的对（SPEC2 §4 B2 任务 1）。

用法：
  select_screen18.py --dataset dataset/dataset_v1.csv
                     [--signatures dataset/chain_signatures.json]
                     [--out dataset/screen18.txt] [--n 18] [--report <txt>]
                     [--min-vuln 8] [--min-ga 3] [--min-repo 12] [--min-throwable 3]

**选样只用 B1 的静态产物，绝不用任何 fuzz 结果。**

这条是硬约束，不是风格偏好：B2 的三判据（off 臂 ≥2/3 轮成功、断点率 <90%、
两臂链签名集合相同）要在**跑完之后**才算。若选样阶段就参考"这一对以前成功过"，
广度筛就成了自我实现的预言——18 对全是已知能跑通的，筛出来的 5 对自然也"能跑通"，
而 B3 的 CMH 检验从选样那一刻起就带上了偏倚，且这个偏倚无法事后修正。
T-SS-8 机械地禁止本脚本引用结果类字段。

同理也不使用仓库录制的三方 baseline 结果：那是别人跑出来的"能不能检出"，
用它选样等于把 B2 的产出预设成已知答案。

选择规则（确定性，可复现）：
  1. 合格池 = build_status=ok ∧ chain_stability=stable ∧ 3 轮都产出 ≥1 条链；
  2. 贪心最大覆盖：每次选「为尚未达标的维度贡献最多新取值」的对；
     平分时比「为所有维度贡献的新取值数」，再平分按 pair_id 字典序；
  3. 选满 --n 对后机械校验五项配额（含「≥1 个 None」这条独立约束），不达标即非零退出。

为什么平分不按"静态分析耗时最短"来断：那样会再叠一层"偏向小而快的工程"的选择偏倚，
而 R10 的稳定性排除已经带来同方向的偏倚了。实测合格池里单 rep 最坏 21 min
（前两条链链长和最大 16 步 × 60 s + 静态 4.4 min），45 min 硬 timeout 有余量，
不需要用耗时来保安全。
"""
import argparse
import csv
import json
import sys
from pathlib import Path

# (维度名, 取值函数, 默认配额)。取值函数返回 None 表示"这一对该维度不贡献任何取值"。
# 「含 None」是一项独立约束而非 expected_throwable 的一部分：池里可以有 13 种 throwable
# 却一个 None 都没有，而 None 的对靠返回值校验、走的是不同的成功判据路径，
# 广度筛必须至少覆盖到一条这样的对。
DIMENSIONS = (
    ("vuln_id",            lambda r: r["vuln_id"] or None,            "min_vuln"),
    ("upstream_ga",        lambda r: r["upstream_ga"] or None,        "min_ga"),
    ("expected_throwable", lambda r: r["expected_throwable"] or None, "min_throwable"),
    ("client_repo",        lambda r: r["client_repo"] or None,        "min_repo"),
    ("含 None 的对",       lambda r: "None" if r["expected_throwable"] == "None" else None,
     "min_none"),
)

DEFAULT_QUOTAS = {"min_vuln": 8, "min_ga": 3, "min_throwable": 3, "min_repo": 12, "min_none": 1}

REQUIRED_COLUMNS = ("pair_id", "client_repo", "vuln_id", "upstream_ga",
                    "expected_throwable", "build_status", "chain_stability")

# 这两类不合格在 dataset_v1.csv 里就看得见，只报个数；其余（跑通了但没产出链、
# 签名文件里缺这一对）只能从 chain_signatures.json 看出来，必须逐条点名——
# 不点名就等于把一个静默的排除藏进了"合格池"的定义里。
COLUMN_REASONS = ("build_status=", "chain_stability=")


class SelectionError(Exception):
    """输入不可用或配额不可达。"""


def load_pool(dataset, signatures):
    """返回 (合格池, 不合格列表 [(pair_id, 原因)])。"""
    with dataset.open(encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        columns = list(reader.fieldnames or [])
        missing = [c for c in REQUIRED_COLUMNS if c not in columns]
        if missing:
            raise SelectionError(f"数据集缺少必需列: {missing}")
        rows = list(reader)

    rejected = []
    pool = []
    for row in rows:
        pair_id = row["pair_id"]
        if row["build_status"] != "ok":
            rejected.append((pair_id, f"build_status={row['build_status']}"))
            continue
        if row["chain_stability"] != "stable":
            rejected.append((pair_id, "chain_stability=unstable"))
            continue
        entry = signatures.get(pair_id)
        if not entry:
            rejected.append((pair_id, "chain_signatures.json 里没有这一对"))
            continue
        counts = [r.get("n_chains") for r in entry.get("runs") or []]
        if not counts or any(c is None for c in counts):
            rejected.append((pair_id, "签名文件里缺链数"))
            continue
        if max(counts) < 1:
            rejected.append((pair_id, f"3 轮都没产出链（chains={counts}）"))
            continue
        pool.append(row)
    return pool, rejected


def select(pool, n, quotas):
    """贪心最大覆盖，返回选中的行（按选择顺序）。"""
    if n > len(pool):
        raise SelectionError(f"--n={n} 超过合格池大小 {len(pool)}：池里没有那么多对可选，"
                             f"触发 SPEC2 §6 R10（stable 子集不足），须按降级路径调整而不是放宽判据")

    limits = {name: quotas[key] for name, _, key in DIMENSIONS}
    seen = {name: set() for name, _, _ in DIMENSIONS}
    chosen = []
    remaining = list(pool)

    def value(row, fn):
        return fn(row)

    while len(chosen) < n:
        def key(row):
            unmet = all_new = 0
            for name, fn, _ in DIMENSIONS:
                val = value(row, fn)
                if val is None or val in seen[name]:
                    continue
                all_new += 1
                if len(seen[name]) < limits[name]:
                    unmet += 1
            return (-unmet, -all_new, row["pair_id"])

        best = min(remaining, key=key)
        for name, fn, _ in DIMENSIONS:
            val = value(best, fn)
            if val is not None:
                seen[name].add(val)
        chosen.append(best)
        remaining.remove(best)

    return chosen, seen


def check_quotas(seen, quotas):
    """返回未达标的维度列表 [(维度名, 实得, 配额)]。"""
    shortfalls = []
    for name, _, key in DIMENSIONS:
        got, want = len(seen[name]), quotas[key]
        if got < want:
            shortfalls.append((name, got, want))
    return shortfalls


def coverage_lines(chosen):
    lines = []
    for name, fn, key in DIMENSIONS:
        vals = sorted({v for v in (fn(r) for r in chosen) if v is not None})
        lines.append(f"  {name:20s} {len(vals):3d} 个不同取值  {vals[:6]}"
                     + ("…" if len(vals) > 6 else ""))
    return lines


def main():
    root = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dataset", default=str(root / "dataset" / "dataset_v1.csv"))
    ap.add_argument("--signatures", default=None,
                    help="默认与 --dataset 同目录的 chain_signatures.json")
    ap.add_argument("--out", default=None, help="默认与 --dataset 同目录的 screen18.txt")
    ap.add_argument("--report", default=None, help="选样与排除理由的报告路径（默认不写）")
    ap.add_argument("--n", type=int, default=18)
    ap.add_argument("--min-vuln", type=int, default=DEFAULT_QUOTAS["min_vuln"])
    ap.add_argument("--min-ga", type=int, default=DEFAULT_QUOTAS["min_ga"])
    ap.add_argument("--min-repo", type=int, default=DEFAULT_QUOTAS["min_repo"])
    ap.add_argument("--min-throwable", type=int, default=DEFAULT_QUOTAS["min_throwable"])
    ap.add_argument("--min-none", type=int, default=DEFAULT_QUOTAS["min_none"])
    args = ap.parse_args()

    if args.n < 1:
        print(f"ERROR: --n 需为正整数，收到 {args.n}", file=sys.stderr)
        return 1

    dataset = Path(args.dataset)
    if not dataset.is_file():
        print(f"ERROR: 数据集不存在: {dataset}", file=sys.stderr)
        return 1
    sig_path = Path(args.signatures) if args.signatures else dataset.parent / "chain_signatures.json"
    if not sig_path.is_file():
        print(f"ERROR: 链签名文件不存在: {sig_path}", file=sys.stderr)
        return 1
    out = Path(args.out) if args.out else dataset.parent / "screen18.txt"

    try:
        signatures = json.loads(sig_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"ERROR: 链签名文件不可解析: {exc}", file=sys.stderr)
        return 1

    quotas = {"min_vuln": args.min_vuln, "min_ga": args.min_ga, "min_repo": args.min_repo,
              "min_throwable": args.min_throwable, "min_none": args.min_none}

    try:
        pool, rejected = load_pool(dataset, signatures)
        chosen, seen = select(pool, args.n, quotas)
    except SelectionError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    shortfalls = check_quotas(seen, quotas)
    if shortfalls:
        print("ERROR: 选样后配额未达标 —— 不得交付一张凑不齐多样性的 screen 文件：", file=sys.stderr)
        for name, got, want in shortfalls:
            print(f"  {name}: 实得 {got} < 配额 {want}", file=sys.stderr)
        if any(name == "含 None 的对" for name, _, _ in shortfalls):
            print("  注：「≥1 个 None」是独立约束，expected_throwable 的种类数再多也不能替代它"
                  "（None 的对靠返回值校验，走的是不同的成功判据路径）。", file=sys.stderr)
        print(f"  合格池只有 {len(pool)} 对，配额要求的多样性在其中不可达 → 触发 SPEC2 §6 R10。",
              file=sys.stderr)
        return 1

    ids = sorted(r["pair_id"] for r in chosen)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(ids) + "\n", encoding="utf-8")

    print(f"合格池 {len(pool)} 对（不合格 {len(rejected)} 对）→ 选出 {len(ids)} 对，写入 {out}")
    print("覆盖：")
    for line in coverage_lines(chosen):
        print(line)

    # build/stability 导致的不合格在 dataset_v1.csv 里就看得见，只报个数；
    # 「跑通了但没产出链」这类必须点名——它只能从 chain_signatures.json 看出来，
    # 不打印就等于把一个静默的排除混进了合格池的定义里。
    column_rejects = [r for r in rejected if r[1].startswith(COLUMN_REASONS)]
    chain_rejects = [r for r in rejected if not r[1].startswith(COLUMN_REASONS)]
    if column_rejects:
        by_reason = {}
        for _, reason in column_rejects:
            key = reason.split("=")[0]
            by_reason[key] = by_reason.get(key, 0) + 1
        print("不合格（dataset_v1.csv 里可见）: "
              + "  ".join(f"{k} {v} 对" for k, v in sorted(by_reason.items())))
    if chain_rejects:
        print("不合格（只有 chain_signatures.json 看得出来，逐条点名）:")
        for pair_id, reason in chain_rejects:
            print(f"  - {pair_id} —— {reason}")

    not_chosen = sorted({r["pair_id"] for r in pool} - set(ids))
    report_lines = [
        f"# B2 广度筛选样报告",
        f"",
        f"数据集: {dataset}",
        f"链签名: {sig_path}",
        f"规则: 合格池 = build_status=ok ∧ chain_stability=stable ∧ 3 轮均产出 ≥1 条链；",
        f"      贪心最大覆盖（先补未达标维度，平分按 pair_id 字典序）；选 {args.n} 对。",
        f"      **未使用任何 fuzz 结果或三方 baseline 结果**（见脚本 docstring）。",
        f"",
        f"## 合格池 {len(pool)} 对，选出 {len(ids)} 对",
        f"",
    ]
    report_lines += coverage_lines(chosen)
    report_lines += ["", f"## 因不合格被排除（{len(rejected)} 对）", ""]
    for pair_id, reason in rejected:
        report_lines.append(f"- `{pair_id}` —— {reason}")
    report_lines += ["", f"## 合格但未被选中（{len(not_chosen)} 对）", "",
                     "未选中不等于被判为不合适，只是名额有限：这些对同样 ok∧stable，"
                     "B3 若需扩样本可从中直接取，无需重跑 B1。", ""]
    report_lines += [f"- `{p}`" for p in not_chosen]

    report_text = "\n".join(report_lines) + "\n"
    if args.report:
        report_path = Path(args.report)
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(report_text, encoding="utf-8")
        print(f"报告写入 {report_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
