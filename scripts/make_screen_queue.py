#!/usr/bin/env python3
"""生成 B2 广度筛（B3、B4 复用）的参数矩阵与 batch_runner 队列（SPEC2 §4 B2 任务 2）。

用法：
  make_screen_queue.py --queue <tsv> --matrix <json>
                       [--dataset dataset/dataset_v1.csv] [--screen dataset/screen18.txt]
                       [--arms off,full] [--reps 3] [--first-rep 1]
                       [--fuzz-time 60000] [--chains 2] [--retry 1] [--timeout 2700]
                       [--feedback-k N] [--feedback-constraints-max N]

**B4 为什么复用这个生成器而不是另写一个**：消融的可比性取决于「除了被测开关之外，
两臂的每一个参数都逐字相同」。另写一个生成器就会有两份 `--fuzz-time` 守卫、两份
pair_id 安全校验、两份目录布局约定，而它们迟早会分叉——分叉的表现是两臂参数悄悄不同，
批跑照样 30/30 ok，只有事后逐 rep 比对 properties 才发现，那时机时和余额已经花掉了。
所以 B4 的两个臂（`fb-k0` / `fb-k3`）作为 ARM_SPECS 的两条新记录接进来，
`MIN_FUZZ_TIME`、路径校验、`tree/<pair_id>/<arm>/rep<k>` 布局全部原样继承。

**两个新臂的 mode 都是 `full`**：反馈闭环只挂在「投影激活 + 断点步骤」上（`FeedbackGate`），
`off` / `classify` 根本不进该路径——`off` 模式下 `projection == null`，连断点步骤都不存在。
拿 `off` 臂做 k=0/k=3 对照是恒真的，SPEC2 §4 B4 验收第 5 条的 ⚠️ 讲的就是这件事，
而且那还会污染 B2/B3 已经产出的 off 臂基线。

产物两份，职责不同：

  --matrix  实验设计的**记录**（入版本控制）：每个 rep 的全部参数，路径记仓库相对形式。
            验收标准「108 个 rep 的 fuzz_time 全部为 60000，无一继承脚本默认 20000」
            就是机械地查这份文件。
  --queue   给 batch_runner.sh 吃的**执行指令**（不入库，同 B1 的 queue-*.tsv 纪律：
            它是从数据集现生成的中间产物，入库就会与生成器漂移）。

目录布局（聚合器的硬要求）：

    <workdir>/<rep_id>/                       batch_runner 的 rep 目录，只有外层 run.log
    <workdir>/tree/<pair_id>/<arm>/rep<k>/    规范树，聚合器按 <mode_dir>/rep<N> 同级读取

所以队列里传的是 `--out "$PWD/../tree/<pair_id>"` 加 `--reps 1 --first-rep <k>`：
一次调用只写一个 rep，使 11 小时的批次能在 **rep 粒度**上续跑；而三轮仍落在同一个
mode_dir 下，`aggregate_projection_results.py --reps 3` 才读得到 n=3。
`$PWD/..` 就是 workdir —— batch_runner 保证 rep 目录是 workdir 的直接子目录
（rep_id 不得含 /），这个相对层级是稳定的。

**fuzz_time 低于 60000 一律拒绝生成**，而不是只在矩阵里记一笔。
`run_projection_experiment.sh` 的默认值是 20000，且它自己会告警"短预算下断点步骤的
成败接近抛硬币"；11 月的 p≈0.55 有一半就废在这个预算上（§5.4）。在生成期挡掉，
比事后去 108 份 run.log 里 grep `WARNING: --fuzz-time` 可靠——后者只能发现，
前者让它不可能发生。
"""
import argparse
import csv
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
# 复用 B1 的路径安全校验与 groundtruth 根目录推导：--groundtruth 传成漏洞子目录
# 曾让 12/8 的试点批跑 4 轮全废（TestCaseService.getAllDataDir() 列的是根目录的
# 直接子目录）。这条教训只能有一份实现，故从 make_skipfuzz_queue 导入而非重写。
from make_skipfuzz_queue import (  # noqa: E402
    REQUIRED_COLUMNS, SAFE_SEGMENT, QueueError, check_safe_segments, groundtruth_root)

# 臂名 -> 传给 run_projection_experiment.sh 的开关组合。
# mode_dir 的名字在四种情况下都等于臂名（tag 缺省取 mode），故 tree/<pair>/<arm> 成立。
#
# feedback_retries 的 None 与 0 **不等价**：None = 队列里不出现 --feedback-retries，
# properties 与本脚本改动前字节一致（既有四臂必须如此，否则 B2/B3 产物的可复现性被破坏）；
# 0 = 显式写出 --feedback-retries 0，让"这个臂跑的确实是 k=0"留在 rep 的 properties 里。
ARM_SPECS = {
    "off":           {"mode": "off",      "tag": None,            "no_inject": False, "feedback_retries": None},
    "classify":      {"mode": "classify", "tag": None,            "no_inject": False, "feedback_retries": None},
    "full":          {"mode": "full",     "tag": None,            "no_inject": False, "feedback_retries": None},
    # B3 的第三臂：仍跳过非断点步骤，但不注入约束文本——用来把「跳过带来的收益」
    # 与「注入对断点步骤的影响」分开测量。
    "full-noinject": {"mode": "full",     "tag": "full-noinject", "no_inject": True,  "feedback_retries": None},
    # B4 的消融两臂。mode 都是 full：闭环只挂在「投影激活 + 断点步骤」上（FeedbackGate），
    # off/classify 根本不进该路径，拿它们做 k=0/k=3 对照恒真、毫无意义（SPEC2 §4 B4 验收第 5 条
    # 的 ⚠️ 说的就是这件事）。tag 必须等于臂名，否则两臂都落进 tree/<pair>/full/ 互相覆盖，
    # 30 rep 只剩 15 rep 的数据，而批次照样报 30/30 ok。
    "fb-k0":         {"mode": "full",     "tag": "fb-k0",         "no_inject": False, "feedback_retries": 0},
    "fb-k3":         {"mode": "full",     "tag": "fb-k3",         "no_inject": False, "feedback_retries": 3},
}

MIN_FUZZ_TIME = 60000

TREE = "tree"

REQUIRED_ROW_COLUMNS = REQUIRED_COLUMNS + ["client_repo", "upstream_ga", "expected_throwable",
                                           "build_status", "chain_stability"]


def positive_int(value, what, problems=None):
    """解析期校验正整数。bash 算术里前导 0 是八进制，故显式按十进制解释。"""
    text = str(value).strip()
    if not text.isdigit():
        raise QueueError(f"{what} 需为正整数，收到: '{value}'")
    number = int(text)
    if number < 1:
        raise QueueError(f"{what} 需 ≥1，收到: {number}")
    return number


def read_screen(path):
    if not path.is_file():
        raise QueueError(f"screen 文件不存在: {path}")
    ids = [line.strip() for line in path.read_text(encoding="utf-8").splitlines()]
    ids = [i for i in ids if i and not i.startswith("#")]
    if not ids:
        raise QueueError(f"screen 文件为空: {path}")
    dupes = sorted({i for i in ids if ids.count(i) > 1})
    if dupes:
        raise QueueError(f"screen 文件里有重复的对: {dupes}")
    # 去重后按字典序，使输出与 screen 文件的书写顺序无关（重排不该改变矩阵）
    return sorted(set(ids))


def load_rows(dataset, wanted):
    if not dataset.is_file():
        raise QueueError(f"数据集不存在: {dataset}")
    with dataset.open(encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        columns = list(reader.fieldnames or [])
        missing = [c for c in REQUIRED_ROW_COLUMNS if c not in columns]
        if missing:
            raise QueueError(f"数据集缺少必需列: {missing}")
        rows = {r["pair_id"]: r for r in reader}

    unknown = [p for p in wanted if p not in rows]
    if unknown:
        raise QueueError("screen 里的这些对在 dataset_v1.csv 中查无此对: "
                         + ", ".join(unknown))

    rejected = []
    for pair_id in wanted:
        row = rows[pair_id]
        if row["build_status"] != "ok" or row["chain_stability"] != "stable":
            rejected.append(f"{pair_id}: build_status={row['build_status']} "
                            f"chain_stability={row['chain_stability']}（广度筛只接受 ok∧stable，"
                            f"混进不合格的对等于把 B1 已经判死的结果重新拿去做统计）")
    if rejected:
        raise QueueError("\n".join(rejected))
    return [rows[p] for p in wanted]


def build(rows, arms, repo_root, fuzz_time, chains, retry, timeout, reps, first_rep,
          feedback_k=None, feedback_constraints_max=None):
    exp = f"'{(repo_root / 'scripts' / 'run_projection_experiment.sh').as_posix()}'"
    clean = f"'{(repo_root / 'scripts' / 'clean_run_dir.sh').as_posix()}'"

    lines, matrix_reps, problems = [], [], []
    for row in rows:
        pair_id = (row.get("pair_id") or "").strip()
        client_module = (row.get("client_module") or "").strip()
        vuln = (row.get("vuln_id") or "").strip()
        source_rel = (row.get("client_source_path") or "").strip()
        gt_rel = (row.get("groundtruth_path") or "").strip()

        # 按行判定：problems 跨行累积，用本行开始前的条数作基线，
        # 否则第一行出问题后所有行都跳过校验，报出来的清单是残缺的。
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
            if not (repo_root / source_rel).is_dir():
                problems.append(f"{pair_id}: 客户端源码目录不存在——{repo_root / source_rel}"
                                f"（跑了必然失败，白占机时与 LLM 余额）")

        gt_abs = groundtruth_root(repo_root, gt_rel)
        if gt_rel and not gt_abs.is_dir():
            problems.append(f"{pair_id}: groundtruth 根目录不存在——{gt_abs}")
        if problems and len(problems) != baseline:
            continue

        project = (repo_root / source_rel).as_posix()
        groundtruth = gt_abs.as_posix()

        for arm in arms:
            spec = ARM_SPECS[arm]
            mode_dir = f"{TREE}/{pair_id}/{arm}"
            switch = [f"--mode {spec['mode']}"]
            if spec["tag"]:
                switch.append(f"--tag {spec['tag']}")
            if spec["no_inject"]:
                switch.append("--no-inject-constraints")
            # 必须用 `is not None` 而不是真值判断：fb-k0 的值是 **0**，`if spec[...]`
            # 会把它当假而漏掉开关。行为上没差别（runner 默认就是 0），但 rep 的
            # application.properties 里就不再显式记录 k=0，「这个臂跑的什么配置」的溯源链断一环。
            if spec.get("feedback_retries") is not None:
                switch.append(f"--feedback-retries {spec['feedback_retries']}")
            if feedback_k is not None:
                switch.append(f"--feedback-k {feedback_k}")
            if feedback_constraints_max is not None:
                switch.append(f"--feedback-constraints-max {feedback_constraints_max}")
            for k in range(first_rep, first_rep + reps):
                rep_id = f"{pair_id}--{arm}--r{k}"
                rep_dir = f"{mode_dir}/rep{k}"
                command = (
                    f"{exp} --project '{project}' --cve '{vuln}' {' '.join(switch)} "
                    f'--out "$PWD/../{TREE}/{pair_id}" '
                    f"--reps 1 --first-rep {k} --fuzz-time {fuzz_time} "
                    f"--chains {chains} --retry {retry} --groundtruth '{groundtruth}'; "
                    f'rc=$?; {clean} "$PWD/../{TREE}/{pair_id}/{arm}/rep{k}" >/dev/null 2>&1; '
                    f"exit $rc"
                )
                lines.append(f"{rep_id}\t{command}")
                matrix_reps.append({
                    "rep_id": rep_id,
                    "pair_id": pair_id,
                    "client_repo": row.get("client_repo", ""),
                    "client_module": client_module,
                    "vuln_id": vuln,
                    "upstream_ga": row.get("upstream_ga", ""),
                    "expected_throwable": row.get("expected_throwable", ""),
                    "arm": arm,
                    "mode": spec["mode"],
                    "tag": spec["tag"],
                    "no_inject_constraints": spec["no_inject"],
                    "feedback_retries": spec.get("feedback_retries"),
                    "feedback_k": feedback_k,
                    "feedback_constraints_max": feedback_constraints_max,
                    "rep": k,
                    "fuzz_time": fuzz_time,
                    "chains": chains,
                    "retry": retry,
                    "timeout_s": timeout,
                    "skip_fuzz": False,
                    "project": source_rel,
                    "groundtruth": gt_rel and str(Path(gt_rel).parent) or "",
                    "mode_dir": mode_dir,
                    "rep_dir": rep_dir,
                })

    if problems:
        raise QueueError("\n".join(problems))
    return lines, matrix_reps


def main():
    root = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dataset", default=str(root / "dataset" / "dataset_v1.csv"))
    ap.add_argument("--screen", default=str(root / "dataset" / "screen18.txt"))
    ap.add_argument("--queue", required=True, help="batch_runner.sh 的队列 TSV 输出路径")
    ap.add_argument("--matrix", required=True, help="参数矩阵 JSON 输出路径")
    ap.add_argument("--arms", default="off,full", help=f"逗号分隔，可选: {','.join(ARM_SPECS)}")
    ap.add_argument("--reps", default="3")
    ap.add_argument("--first-rep", dest="first_rep", default="1")
    ap.add_argument("--fuzz-time", dest="fuzz_time", default=str(MIN_FUZZ_TIME))
    ap.add_argument("--chains", default="2")
    ap.add_argument("--retry", default="1")
    ap.add_argument("--timeout", default="2700", help="记进矩阵；batch_runner 的 --timeout 须另行传同值")
    ap.add_argument("--repo-root", dest="repo_root", default=str(root))
    # 这两个默认 **不传**：队列里不出现该开关，rep 的 properties 与今天字节一致，
    # 由 run_projection_experiment.sh 的默认值（k=3 / max=5）兜底。
    # 存在的意义是让消融能改 Top-k 而不必改代码——1 月若要跑 k=1/k=5 的敏感性分析，
    # 只改命令行即可，不必再动生成器（改生成器就等于改了矩阵的语义，历史矩阵不再可复现）。
    ap.add_argument("--feedback-k", dest="feedback_k", default=None,
                    help="Experience Store 的 Top-k 检索条数（须 ≥1）；不传则队列里不出现该开关")
    ap.add_argument("--feedback-constraints-max", dest="feedback_constraints_max", default=None,
                    help="Constraint Refiner 单次输出上限（须 ≥1）；不传则队列里不出现该开关")
    # 矩阵是**设计**、要入库，读证据的人靠 experiment/spec_ref 判断它属于哪个阶段。
    # 硬编码成 dec-screen 会让 B3 的 experiments/dec-deep.json 自我否认。
    ap.add_argument("--experiment", default="dec-screen",
                    help="写进矩阵的 experiment 字段（B2=dec-screen，B3=dec-deep / dec-budget）")
    ap.add_argument("--spec-ref", dest="spec_ref", default="SPEC2.md §4 B2",
                    help="写进矩阵的 spec_ref 字段")
    args = ap.parse_args()

    arms = [a.strip() for a in args.arms.split(",") if a.strip()]
    unknown_arms = [a for a in arms if a not in ARM_SPECS]
    if not arms:
        print("ERROR: --arms 为空", file=sys.stderr)
        return 1
    if unknown_arms:
        print(f"ERROR: 未知的臂 {unknown_arms}，可选: {sorted(ARM_SPECS)}", file=sys.stderr)
        return 1
    if len(set(arms)) != len(arms):
        print(f"ERROR: --arms 有重复: {arms}", file=sys.stderr)
        return 1

    try:
        reps = positive_int(args.reps, "--reps")
        first_rep = positive_int(args.first_rep, "--first-rep")
        fuzz_time = positive_int(args.fuzz_time, "--fuzz-time")
        chains = positive_int(args.chains, "--chains")
        retry = positive_int(args.retry, "--retry")
        timeout = positive_int(args.timeout, "--timeout")
        feedback_k = (positive_int(args.feedback_k, "--feedback-k")
                      if args.feedback_k is not None else None)
        feedback_constraints_max = (positive_int(args.feedback_constraints_max,
                                                "--feedback-constraints-max")
                                    if args.feedback_constraints_max is not None else None)

        # 60 s 是脚本自带告警的阈值，也是本月机时能负担的上限（§5.4）。
        if fuzz_time < MIN_FUZZ_TIME:
            raise QueueError(
                f"--fuzz-time {fuzz_time} 低于 {MIN_FUZZ_TIME}（60 s）。SPEC2 §5.4：短预算下"
                f"断点步骤的成败接近抛硬币，11 月的 p≈0.55 无法区分「效应不存在」与「测量本身"
                f"是噪声」。run_projection_experiment.sh 会为此在每份 run.log 里打一条 WARNING，"
                f"而 B2 验收要求该 WARNING 出现 0 次——故在生成期就拒绝，不做事后补救。")

        screen = read_screen(Path(args.screen))
        rows = load_rows(Path(args.dataset), screen)
        lines, matrix_reps = build(rows, arms, Path(args.repo_root), fuzz_time, chains,
                                   retry, timeout, reps, first_rep,
                                   feedback_k, feedback_constraints_max)
    except QueueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    matrix = {
        "experiment": args.experiment,
        "spec_ref": args.spec_ref,
        "design": {
            "pairs": len(rows),
            "arms": arms,
            "reps": reps,
            "first_rep": first_rep,
            "total_reps": len(matrix_reps),
            "fuzz_time": fuzz_time,
            "chains": chains,
            "retry": retry,
            "timeout_s": timeout,
            "skip_fuzz": False,
            "layout": "<workdir>/tree/<pair_id>/<arm>/rep<k>",
            "note": ("fuzz_time 显式写入每个 rep，不继承 run_projection_experiment.sh 的默认 20000；"
                     "低于 60000 时本脚本拒绝生成。路径为仓库相对形式，执行用的绝对路径在队列里。"),
        },
        "reps": matrix_reps,
    }

    queue = Path(args.queue)
    queue.parent.mkdir(parents=True, exist_ok=True)
    queue.write_text("\n".join(lines) + "\n", encoding="utf-8")
    matrix_path = Path(args.matrix)
    matrix_path.parent.mkdir(parents=True, exist_ok=True)
    matrix_path.write_text(json.dumps(matrix, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    print(f"写出 {queue}（{len(lines)} 行）与 {matrix_path}（{len(matrix_reps)} 个 rep）")
    print(f"  {len(rows)} 对 × {len(arms)} 臂（{','.join(arms)}）× {reps} 轮 = {len(matrix_reps)}")
    print(f"  fuzz_time={fuzz_time} ms  chains={chains}  retry={retry}  timeout={timeout} s")
    print(f"  布局 <workdir>/{TREE}/<pair_id>/<arm>/rep<k>")
    return 0


if __name__ == "__main__":
    sys.exit(main())
