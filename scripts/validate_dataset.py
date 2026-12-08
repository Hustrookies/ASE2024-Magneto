#!/usr/bin/env python3
"""dataset_v1.csv 的验收判据机械化（SPEC2 §4 B1 验收标准）。

用法：
  validate_dataset.py [--dataset <csv>] [--signatures <json>] [--readme <md>]
                      [--expect-rows 84] [--min-ok 42] [--acknowledge-r1]

退出码：
  0  全部判据通过
  1  硬失败——数据本身不合格（缺列、空值、枚举外取值、pair_id 重复/乱序、
     非 ok 的行没写失败原因、签名文件缺失或与 CSV 判定不一致、README 未披露口径）
  2  **只有** ok 数不足 --min-ok：这不是数据错了，而是触发 SPEC2 §6 R1 降级路径
     （广度筛降到全部 ok∩stable、深度消融从 5 对降到 3 对但轮数不减）。
     需要人确认降级方案后加 --acknowledge-r1 重跑，用独立退出码把它与硬失败分开，
     否则「样本量不够」会被当成「数据有问题」去查，或者反过来被 --force 一类开关一并放过。

为什么要机械化：这些判据要人工核 84 行 × 19 列，而 B2 的广度筛直接吃这张表。
阶段 A 的教训是"验收看起来过了、数据其实是残缺的"——判据不进脚本就会重演。
"""
import argparse
import csv
import json
import sys
from pathlib import Path

COLUMNS = [
    "pair_id", "client_repo", "client_module", "vuln_id", "upstream_ga",
    "affected_versions", "vul_method_signature", "testcase_class", "testcase_method",
    "expected_throwable", "validate_return_value", "ours_result", "vesta_result",
    "mimicry_result", "client_source_path", "groundtruth_path", "build_status",
    "chain_stability", "notes",
]

# 验收标准点名「零空值」的七列
REQUIRED_NON_EMPTY = ["client_repo", "client_module", "vuln_id", "upstream_ga",
                      "ours_result", "vesta_result", "mimicry_result"]

BUILD_STATUS = ("ok", "failed", "oom", "timeout", "skipped")

STABILITY = ("stable", "unstable")

# README 必须写明的三方口径：Mimicry 与 Vesta 的数据是仓库录制结果，本文没有独立复现。
# 不披露这一点，四方对比就会被读成"我们复现了三个 baseline"。
README_MARKERS = ("本文实测", "仓库录制结果", "未独立复现")

FAIL_REASON_KEY = "fail_reason="


class Report:
    """把每条判据的结果攒起来，最后统一决定退出码。"""

    def __init__(self):
        self.failures = []
        self.passes = 0

    def check(self, condition, label, detail=""):
        if condition:
            self.passes += 1
            print(f"  PASS  {label}")
        else:
            self.failures.append(label)
            print(f"  FAIL  {label}" + (f" —— {detail}" if detail else ""))
        return condition


def validate(dataset, signatures_path, readme_path, expect_rows, min_ok, report):
    with dataset.open(encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        header = list(reader.fieldnames or [])
        rows = list(reader)

    report.check(header == COLUMNS, f"表头为约定的 {len(COLUMNS)} 列且顺序一致",
                 f"实得 {len(header)} 列" + (f"，首个差异在第 {next(i for i, (a, b) in enumerate(zip(header, COLUMNS)) if a != b) + 1} 列"
                                            if len(header) == len(COLUMNS) and header != COLUMNS else ""))
    report.check(len(rows) == expect_rows, f"行数 = {expect_rows}", f"实得 {len(rows)}")

    ids = [r["pair_id"] for r in rows]
    dupes = sorted({i for i in ids if ids.count(i) > 1})
    report.check(not dupes, "pair_id 唯一", f"重复: {dupes[:5]}")
    report.check(ids == sorted(ids), "行按 pair_id 排序（重跑 diff 为空的前提）",
                 "存在乱序行")
    slashed = [i for i in ids if "/" in i or i.startswith("-") or ".." in i]
    report.check(not slashed, "pair_id 可直接作 batch_runner 的 rep_id（不含 /、..，不以 - 开头）",
                 f"不合格: {slashed[:5]}")

    blanks = [(r["pair_id"], c) for r in rows for c in REQUIRED_NON_EMPTY
              if not (r.get(c) or "").strip()]
    report.check(not blanks, f"{len(REQUIRED_NON_EMPTY)} 个必填列零空值",
                 f"{len(blanks)} 处为空，例: {blanks[:3]}")

    bad_build = [(r["pair_id"], r["build_status"]) for r in rows
                 if r["build_status"] not in BUILD_STATUS]
    report.check(not bad_build, f"build_status 全部 ∈ {{{','.join(BUILD_STATUS)}}}",
                 f"非法值: {bad_build[:5]}（pending 说明批跑还没回填）")

    bad_stab = [(r["pair_id"], r["chain_stability"]) for r in rows
                if r["chain_stability"] not in STABILITY]
    report.check(not bad_stab, f"chain_stability 全部 ∈ {{{','.join(STABILITY)}}}",
                 f"非法值: {bad_stab[:5]}（pending 说明批跑还没回填）")

    no_reason = [r["pair_id"] for r in rows
                 if r["build_status"] != "ok" and FAIL_REASON_KEY not in (r["notes"] or "")]
    report.check(not no_reason, "每个非 ok 的行都附了一行失败原因",
                 f"{len(no_reason)} 行缺 {FAIL_REASON_KEY}，例: {no_reason[:5]}")

    # ---- chain_signatures.json：原始签名要可审计，且判定必须与 CSV 一致 ----
    if not signatures_path.is_file():
        report.check(False, "chain_signatures.json 存在", f"{signatures_path} 不在")
    else:
        try:
            sigs = json.loads(signatures_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            sigs = None
            report.check(False, "chain_signatures.json 可解析", str(exc))
        if isinstance(sigs, dict):
            missing = sorted(set(ids) - set(sigs))
            report.check(not missing, "chain_signatures.json 覆盖全部 pair",
                         f"缺 {len(missing)} 个，例: {missing[:5]}")
            disagreed = [r["pair_id"] for r in rows
                         if r["pair_id"] in sigs
                         and bool(sigs[r["pair_id"]].get("stable")) != (r["chain_stability"] == "stable")]
            report.check(not disagreed, "CSV 的 chain_stability 与签名文件里的判定一致",
                         f"{len(disagreed)} 处不一致，例: {disagreed[:5]}")
            ran = [k for k, v in sigs.items()
                   if any(r.get("set_sig") for r in v.get("runs") or [])]
            print(f"        （{len(ran)} 个 pair 至少有一轮产出了链签名，"
                  f"{len(sigs) - len(ran)} 个从未跑出链——即 build_status 非 ok 的那些）")

    # ---- README 的三方口径披露 ----
    if not readme_path.is_file():
        report.check(False, "dataset/README.md 存在", f"{readme_path} 不在")
    else:
        text = readme_path.read_text(encoding="utf-8", errors="replace")
        absent = [m for m in README_MARKERS if m not in text]
        report.check(not absent, "README 披露了三方数据口径（本文实测 / 仓库录制结果 / 未独立复现）",
                     f"缺少: {absent}")

    # ---- ok 数：触发 R1 用独立退出码，不算硬失败 ----
    counts = {}
    for r in rows:
        counts[r["build_status"]] = counts.get(r["build_status"], 0) + 1
    ok_n = counts.get("ok", 0)
    stable_n = sum(1 for r in rows if r["chain_stability"] == "stable")
    both = sum(1 for r in rows if r["build_status"] == "ok" and r["chain_stability"] == "stable")
    print(f"        build_status: " + "  ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    print(f"        ok={ok_n}  stable={stable_n}  ok∩stable={both}（广度筛的候选池）")
    return ok_n


def main():
    default_root = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dataset", default=str(default_root / "dataset" / "dataset_v1.csv"))
    ap.add_argument("--signatures", default=None,
                    help="默认与 --dataset 同目录的 chain_signatures.json")
    ap.add_argument("--readme", default=None, help="默认与 --dataset 同目录的 README.md")
    ap.add_argument("--expect-rows", type=int, default=84)
    ap.add_argument("--min-ok", type=int, default=42,
                    help="ok 的下限，低于它就触发 §6 R1（退出码 2）")
    ap.add_argument("--acknowledge-r1", action="store_true",
                    help="已确认按 R1 降级路径调整样本量，接受 ok 不足 --min-ok")
    args = ap.parse_args()

    dataset = Path(args.dataset)
    if not dataset.is_file():
        print(f"ERROR: 数据集不存在: {dataset}", file=sys.stderr)
        return 1
    base = dataset.parent
    signatures_path = Path(args.signatures) if args.signatures else base / "chain_signatures.json"
    readme_path = Path(args.readme) if args.readme else base / "README.md"

    report = Report()
    print(f"校验 {dataset}")
    ok_n = validate(dataset, signatures_path, readme_path,
                    args.expect_rows, args.min_ok, report)

    print(f"\n判据 {report.passes + len(report.failures)} 条，通过 {report.passes} 条，"
          f"失败 {len(report.failures)} 条")
    if report.failures:
        for label in report.failures:
            print(f"  ❌ {label}", file=sys.stderr)
        return 1

    if ok_n < args.min_ok:
        msg = (f"ok 只有 {ok_n}，低于下限 {args.min_ok} —— 触发 SPEC2 §6 R1（构建通过率过低）。"
               f"降级路径：广度筛降到全部 ok∩stable；深度消融从 5 对降到 3 对但**轮数保持 20 不减**"
               f"（轮数决定统计功效、对数决定外推性，先保功效）；中期报告须明示样本量。"
               f"确认按此调整后加 --acknowledge-r1 重跑。")
        if not args.acknowledge_r1:
            print(f"R1: {msg}", file=sys.stderr)
            return 2
        print(f"R1（已确认）: {msg}")
    print("dataset_v1.csv 通过全部验收判据")
    return 0


if __name__ == "__main__":
    sys.exit(main())
