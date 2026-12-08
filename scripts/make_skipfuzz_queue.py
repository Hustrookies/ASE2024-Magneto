#!/usr/bin/env python3
"""由 dataset_v1.csv 生成 batch_runner.sh 的队列：每个 (客户端, 漏洞) 对跑 N 次 --skip-fuzz。

用法：
  make_skipfuzz_queue.py --dataset <csv> [--repo-root <路径>] [--out <queue.tsv>]
                         [--reps 3] [--pairs <pair_id 清单>]

一批数据同时喂两个字段（SPEC2 §4 B1 任务 3）：
  build_status     —— 这一对能不能跑完静态分析（exit-status）
  chain_stability  —— N 次的链签名集合是否相等
分开跑要多耗约 6.7 h，所以合并成一批。

生成的每行是 `<pair_id>--r<k>\t<命令>`，命令以 rep 目录为 cwd 执行，形如：
  <repo>/scripts/run_projection_experiment.sh --project '<客户端源码>' --cve '<漏洞>' \
      --mode off --out "$PWD/exp" --reps 1 --skip-fuzz --groundtruth '<gt>'; \
  rc=$?; <repo>/scripts/clean_run_dir.sh "$PWD/exp" >/dev/null 2>&1; exit $rc

三个不可让步的细节：
  1. **--out 必须绝对路径**。run_projection_experiment.sh 会 `cd` 进 rep 目录后再用
     `$RUN_DIR/output` 传给 java；相对路径会在 rep 目录里再套一层同名目录，产物就找不到了。
     这里用 "$PWD/exp"，由批跑时的内层 bash 展开成 rep 目录的绝对路径。
  2. **清理要保留实验的退出码**。252 轮 × 82 MB ≈ 20 GB，超过 15 GB 可用磁盘，必须边跑边清；
     但 clean_run_dir.sh 的成败不得掩盖实验本身的 exit-status，所以先记 rc、清理后 exit $rc。
  3. **路径字符集必须校验**。batch_runner.sh 的队列第二字段直接进 bash -c（它的设计意图就是
     任意 shell），不做转义。含 $( ) 或反引号的目录名会变成代码执行——校验责任在生成方。
"""
import argparse
import csv
import re
import sys
from pathlib import Path

# 允许的路径段字符集。真实的 84 个客户端路径已核实全部落在这个集合内；
# 一旦出现集合外的字符，宁可拒绝生成，也不要往 bash -c 里塞一个没检查过的字符串。
SAFE_SEGMENT = re.compile(r"^[A-Za-z0-9._+-]+$")

REQUIRED_COLUMNS = ["pair_id", "client_module", "vuln_id", "client_source_path", "groundtruth_path"]

MODE = "off"          # 只做静态分析，不算投影、不 fuzz：B1 要的是链集合与能否跑通，越省越好
OUT_SUBDIR = "exp"


class QueueError(Exception):
    """队列无法安全生成。一次性收集所有问题再报，避免改一条跑一遍。"""


def check_safe_segments(relative_path, what, pair_id, problems):
    """逐段校验相对路径的字符集；不安全就把问题记进 problems。"""
    for index, segment in enumerate(relative_path.split("/"), start=1):
        if not SAFE_SEGMENT.match(segment):
            problems.append(
                f"{pair_id}: {what} 的第 {index} 段 '{segment}' 含允许字符集 "
                f"[A-Za-z0-9._+-] 之外的字符。队列命令字段直接进 bash -c，不做转义，故拒绝生成。")
            return False
    return True


def groundtruth_root(repo_root, gt_rel):
    """把数据集里的 groundtruth_path 换成工具 --groundtruth 该要的**根目录**。

    数据集那一列记的是漏洞子目录（Magneto/groundtruth/CVE-2021-27568），用于溯源；
    而 TestCaseService.getAllDataDir() 列的是 ground-truth-path 的**直接子目录**，
    再逐个读其中的 metainfo.json。传成子目录会让它去 <vuln>/src 里找 metainfo.json，
    然后抛 "Metainfo file is not exist: .../Magneto/groundtruth/<vuln>/src"。
    12/8 的试点批跑 4 轮全废在这上面，故这份推导只有一处实现、由两个生成器共用。
    """
    if not gt_rel:
        return repo_root / "Magneto" / "groundtruth"
    return (repo_root / gt_rel).parent


def build_lines(rows, repo_root, reps, first_rep=1):
    exp = f"'{(repo_root / 'scripts' / 'run_projection_experiment.sh').as_posix()}'"
    clean = f"'{(repo_root / 'scripts' / 'clean_run_dir.sh').as_posix()}'"

    lines, problems = [], []
    for row in rows:
        pair_id = (row.get("pair_id") or "").strip()
        client_module = (row.get("client_module") or "").strip()
        vuln = (row.get("vuln_id") or "").strip()
        source_rel = (row.get("client_source_path") or "").strip()
        gt_rel = (row.get("groundtruth_path") or "").strip()

        # 按行判定：problems 是跨行累积的，用「本行开始前的问题数」作基线，
        # 否则第一行出问题之后所有行都会跳过校验，报出来的清单是残缺的。
        baseline = len(problems)
        for field, value in (("pair_id", pair_id), ("client_module", client_module),
                             ("vuln_id", vuln), ("client_source_path", source_rel),
                             ("groundtruth_path", gt_rel)):
            if not value:
                problems.append(f"{pair_id or '<无 pair_id>'}: {field} 为空")

        # rep_id 会变成 batch_runner 的 $WORKDIR/<rep_id>，含 / 会建出嵌套目录、
        # 以 - 开头会被当成选项、含 .. 会跑到 workdir 外面去。
        if pair_id and (pair_id.startswith("-") or "/" in pair_id or ".." in pair_id):
            problems.append(f"{pair_id}: pair_id 不能以 - 开头、含 / 或含 ..（要直接当 rep_id 用）")
        if len(problems) == baseline:
            check_safe_segments(client_module, "client_module", pair_id, problems)
            check_safe_segments(source_rel, "client_source_path", pair_id, problems)
            check_safe_segments(gt_rel, "groundtruth_path", pair_id, problems)
            if not SAFE_SEGMENT.match(vuln):
                problems.append(f"{pair_id}: vuln_id '{vuln}' 含允许字符集之外的字符")

            source_abs = repo_root / source_rel
            if not source_abs.is_dir():
                problems.append(
                    f"{pair_id}: 客户端源码目录不存在——{source_abs}"
                    f"（跑了必然失败，白占机时；先确认 client-apps 下是否真有这个工程）")

        gt_abs = groundtruth_root(repo_root, gt_rel)   # 见该函数的 docstring：这条曾废掉整批
        if gt_rel and not gt_abs.is_dir():
            problems.append(f"{pair_id}: groundtruth 根目录不存在——{gt_abs}")

        project = (repo_root / source_rel).as_posix()
        groundtruth = gt_abs.as_posix()
        command = (
            f"{exp} --project '{project}' --cve '{vuln}' --mode {MODE} "
            f'--out "$PWD/{OUT_SUBDIR}" --reps 1 --skip-fuzz --groundtruth \'{groundtruth}\'; '
            f"rc=$?; {clean} \"$PWD/{OUT_SUBDIR}\" >/dev/null 2>&1; exit $rc"
        )
        for k in range(first_rep, first_rep + reps):
            lines.append(f"{pair_id}--r{k}\t{command}")

    if problems:
        raise QueueError("\n".join(problems))
    return lines


def main():
    default_root = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dataset", required=True, help="dataset_v1.csv")
    ap.add_argument("--repo-root", default=str(default_root),
                    help="仓库根，用来把 CSV 里的相对路径展开成绝对路径（默认：本脚本所在仓库）")
    ap.add_argument("--out", required=True, help="输出的队列 TSV")
    ap.add_argument("--reps", type=int, default=3, help="每对重复几次（默认 3，用于链稳定性判定）")
    ap.add_argument("--first-rep", type=int, default=1,
                    help="轮次编号从几开始（默认 1）。用来分批：先跑全部对的 r1 量出真实通过率，"
                         "再只对通过的子集跑 r2/r3——失败的对跑三遍纯属浪费机时，"
                         "而 §6 R1 的判据（ok<42）本来也只需要 r1 就能触发。")
    ap.add_argument("--pairs", default=None,
                    help="只选清单里的 pair_id（每行一个，# 开头忽略）；默认全部")
    args = ap.parse_args()

    if args.reps < 1:
        print("ERROR: --reps 必须 ≥1", file=sys.stderr)
        return 1
    if args.first_rep < 1:
        print("ERROR: --first-rep 必须 ≥1", file=sys.stderr)
        return 1

    dataset = Path(args.dataset)
    if not dataset.is_file():
        print(f"ERROR: 数据集不存在: {dataset}", file=sys.stderr)
        return 1
    repo_root = Path(args.repo_root).resolve()

    with dataset.open(encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        missing = [c for c in REQUIRED_COLUMNS if c not in (reader.fieldnames or [])]
        if missing:
            print(f"ERROR: 数据集缺少必需列: {', '.join(missing)}", file=sys.stderr)
            return 1
        rows = list(reader)

    wanted = None
    if args.pairs:
        wanted = {line.strip() for line in Path(args.pairs).read_text(encoding="utf-8").splitlines()
                  if line.strip() and not line.strip().startswith("#")}
        known = {r["pair_id"] for r in rows}
        unknown = sorted(wanted - known)
        if unknown:
            print(f"ERROR: --pairs 里有 {len(unknown)} 个 pair_id 不在数据集中: "
                  f"{', '.join(unknown[:5])}{' …' if len(unknown) > 5 else ''}", file=sys.stderr)
            return 1
        rows = [r for r in rows if r["pair_id"] in wanted]

    rows.sort(key=lambda r: r["pair_id"])
    try:
        lines = build_lines(rows, repo_root, args.reps, args.first_rep)
    except QueueError as exc:
        print(f"ERROR: 队列未生成，共 {len(str(exc).splitlines())} 个问题：", file=sys.stderr)
        print(str(exc), file=sys.stderr)
        return 1

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")

    last_rep = args.first_rep + args.reps - 1
    print(f"写出 {out}：{len(rows)} 对 × r{args.first_rep}—r{last_rep} = {len(lines)} 行")
    print(f"  模式 {MODE} + --skip-fuzz（不 fuzz、不调 LLM，本批不花钱）")
    print(f"  每轮末尾接 clean_run_dir.sh 并保留实验退出码（252 轮 × 82 MB 装不下 15 GB 磁盘）")
    print("  建议的批跑命令：")
    print(f"    scripts/batch_runner.sh --queue {out} --workdir <实验根> \\")
    print("        --jar Magneto/magneto-engine/target/magneto-engine-1.0.jar --timeout 1800")
    return 0


if __name__ == "__main__":
    sys.exit(main())
