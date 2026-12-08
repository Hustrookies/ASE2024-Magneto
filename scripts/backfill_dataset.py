#!/usr/bin/env python3
"""把 batch_runner 的批跑产物回填进 dataset_v1.csv 的 build_status 与 chain_stability。

用法：
  backfill_dataset.py --dataset <csv> --batch <批跑 workdir> --out <csv>
                      [--signatures <json>]

一批数据同时喂两个字段（SPEC2 §4 B1 任务 3）：84 对 × 3 次 --skip-fuzz，
既给出「这一对能不能跑完静态分析」，也给出「链签名集合跨轮是否相等」。

两条判定的极性都是刻意选的：

1. **build_status 取最严重的那个非 ok 状态**，严重度 oom > timeout > failed。
   oom 与 timeout 不是"代码有问题"而是"资源不够"，是 §6 里 R2（3 GB 内存）与
   R3（机时超预算）唯一的触发信号；被泛化的 failed 掩盖掉，风险表就永远不会触发。
   一轮都没跑过记 skipped（不是 failed——它没失败，它没跑）。

2. **有效签名不足全部轮次时判 unstable**，不判 stable。
   只有 2 份签名时"集合相等"是弱证据，而 unstable 的后果仅仅是该对被排除出广度筛，
   是保守的那一边。判据始终是**集合签名相等**，不是链的条数（见 chain_signature.py）。

chain_stability 的枚举是封闭的 {stable, unstable}，所以构建失败的对也记 unstable，
并在 notes 里写明 chain_stability_undetermined——它本来就被 build_status != ok 挡在筛外。
"""
import argparse
import csv
import gzip
import json
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chain_signature  # noqa: E402  同一目录，复用集合签名口径，避免两处实现漂移

PURING_NAME = chain_signature.PURING_NAME

# 严重度：oom 与 timeout 是 §6 R2/R3 的触发信号，不得被泛化的 failed 掩盖
SEVERITY = {"ok": 0, "failed": 1, "timeout": 2, "oom": 3}

VALID_BUILD_STATUS = ("ok", "failed", "oom", "timeout", "skipped")

REP_PREFIX = "--r"

# 按诊断价值从高到低：先找根因行，找不到才退到笼统的 ERROR 行。
# 顺序很重要——Spring 的 ERROR 行往往先出现，但它只说"哪一步炸了"，
# Caused by 才说"为什么炸"（12/8 试点里 knetbuilder 的真正原因是
# "dependency tree file is not exist"，而最先出现的 ERROR 行只说 "Parsing…"）。
ERROR_PRIORITY = (
    ("Caused by:",),
    ("Exception in thread", "OutOfMemoryError", "BUILD FAILURE"),
    ("ERROR",),
)

REASON_LIMIT = 180

# 回填往 notes 里追加的键。就地重跑（--out 与 --dataset 同一路径）时必须先把上一次
# 留下的这些键剥掉，否则每跑一次就多一份 rep_outcomes=/fail_reason=，notes 越来越长
# 且无法判断哪一份才是当前批次的结果。
BACKFILL_NOTE_KEYS = ("rep_outcomes=", "chain_sigs_valid=", "chain_stability_undetermined",
                      "fail_reason=", "chains=0")


def strip_backfill_notes(notes):
    """去掉上一次回填留下的键，只保留 build_dataset_v1.py 写下的原始披露。"""
    kept = [tok.strip() for tok in (notes or "").split(";")
            if tok.strip() and not tok.strip().startswith(BACKFILL_NOTE_KEYS)]
    return "; ".join(kept)


class BackfillError(Exception):
    """输入不可用（数据集或批跑目录缺失、CSV 缺列）。"""


def read_status_tsv(batch):
    """读 batch_runner 的 status.tsv -> {rep_id: status}。"""
    path = batch / "status.tsv"
    if not path.is_file():
        return {}
    table = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) >= 2 and parts[0]:
            table[parts[0]] = parts[1]
    return table


def find_puring(rep_dir):
    """在 rep 目录下找 puring-method-call-chain.json（不假定 --out 子目录的名字）。"""
    hits = sorted(rep_dir.rglob(PURING_NAME))
    return hits[0] if hits else None


def worst_status(statuses):
    """取最严重的非 ok 状态；全 ok 返回 ok。"""
    non_ok = [s for s in statuses if s != "ok"]
    if not non_ok:
        return "ok"
    return max(non_ok, key=lambda s: SEVERITY.get(s, 1))


def outcome_text(statuses):
    """把逐轮结果压成 ok:2,timeout:1 这样的一行，供 notes 披露。"""
    counts = {}
    for status in statuses:
        counts[status] = counts.get(status, 0) + 1
    return ",".join(f"{k}:{v}" for k, v in sorted(counts.items()))


def extract_fail_reason(rep_dir, limit=REASON_LIMIT):
    """从该 rep 的**所有**日志里抓一行最有诊断价值的报错，作为「非 ok 的一行失败原因」。

    优先级必须跨日志比、而不是逐日志比：外层 <rep_dir>/run.log 里只有
    run_projection_experiment.sh 自己那句 "ERROR: 1/1 个 rep 的 JVM 非零退出: rep1(exit=1)"，
    而它排序在内层日志之前。逐文件返回会永远只拿到这句——它等于把 build_status 重说一遍，
    真正的根因（Caused by / OutOfMemoryError）在内层 <out>/<mode>/rep1/run.log(.gz) 里。
    12/8 回填 84 对时实测全部 14 个非 ok 对都是这句废话，故改为跨日志取最高优先级。

    批跑里 clean_run_dir.sh 已把日志压成 .gz，两种后缀都要能读。
    单遍流式扫描、每个优先级只记第一条命中，不把整份日志读进内存——
    真实日志 18 MB 起，全量 list() 会吃到约 63 MB RSS，而本机仅约 1 GB 可用。
    """
    logs = sorted(rep_dir.rglob("run.log")) + sorted(rep_dir.rglob("run.log.gz"))
    best = [None] * len(ERROR_PRIORITY)
    for log in logs:
        opener = (gzip.open(log, "rt", encoding="utf-8", errors="replace")
                  if log.name.endswith(".gz") else
                  log.open(encoding="utf-8", errors="replace"))
        try:
            for raw in opener:
                line = raw.strip()
                if not line:
                    continue
                for index, group in enumerate(ERROR_PRIORITY):
                    if best[index] is None and any(marker in line for marker in group):
                        best[index] = line[:limit]
                if all(b is not None for b in best):
                    break
        except (OSError, EOFError, zlib.error):
            continue
        finally:
            opener.close()
        if all(b is not None for b in best):
            break
    for candidate in best:
        if candidate:
            # notes 用 "; " 分隔，报错行里的分号会破坏这个约定
            return candidate.replace(";", ",").replace("\t", " ")
    return None


def backfill(rows, batch):
    if not batch.is_dir():
        raise BackfillError(f"批跑目录不存在: {batch}")
    status_map = read_status_tsv(batch)
    entries = {p.name: p for p in batch.iterdir() if p.is_dir()}

    signatures = {}
    for row in rows:
        pair_id = row["pair_id"]
        rep_names = sorted(n for n in entries if n.startswith(pair_id + REP_PREFIX))
        statuses, runs, chain_counts = [], [], []

        for name in rep_names:
            status = status_map.get(name)
            if status is None:
                # 目录在但 status.tsv 没有这一行：批次在这一轮被中断过（续跑会重跑它）
                status = "failed"
            statuses.append(status)
            puring = find_puring(entries[name])
            if puring is None:
                runs.append({"rep_id": name, "status": status,
                             "set_sig": None, "n_chains": None})
                continue
            try:
                summary = chain_signature.summarize(puring)
            except chain_signature.UnusableInput as exc:
                print(f"WARNING: {name}: {exc}", file=sys.stderr)
                runs.append({"rep_id": name, "status": status,
                             "set_sig": None, "n_chains": None})
                continue
            runs.append({"rep_id": name, "status": status, "set_sig": summary["set_sig"],
                         "n_chains": summary["n_chains"]})
            chain_counts.append(summary["n_chains"])

        if not rep_names:
            build = "skipped"
        else:
            build = worst_status(statuses)
        if build not in VALID_BUILD_STATUS:
            raise BackfillError(f"{pair_id}: status.tsv 给出未知状态 '{build}'，"
                                f"合法取值是 {VALID_BUILD_STATUS}")

        valid_sigs = [r["set_sig"] for r in runs if r["set_sig"] is not None]
        stable = bool(rep_names) and len(valid_sigs) == len(rep_names) and len(set(valid_sigs)) == 1
        stability = "stable" if stable else "unstable"

        extra = [f"rep_outcomes={outcome_text(statuses)}" if statuses else "rep_outcomes=none"]
        if valid_sigs and len(valid_sigs) != len(rep_names):
            extra.append(f"chain_sigs_valid={len(valid_sigs)}/{len(rep_names)}")
        if not rep_names:
            extra.append("chain_stability_undetermined(never-ran)")
        elif build != "ok":
            extra.append(f"chain_stability_undetermined(build={build})")
        if build != "ok" and rep_names:
            reason = None
            for name, status in zip(rep_names, statuses):
                if status != "ok":
                    reason = extract_fail_reason(entries[name])
                    if reason:
                        break
            extra.append(f"fail_reason={reason or '未在日志中找到报错行'}")
        if chain_counts and max(chain_counts) == 0:
            extra.append("chains=0")

        existing = strip_backfill_notes(row.get("notes"))
        row["build_status"] = build
        row["chain_stability"] = stability
        row["notes"] = "; ".join(([existing] if existing else []) + extra)
        signatures[pair_id] = {"stable": stable, "build_status": build, "runs": runs}

    return signatures


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dataset", required=True, help="build_dataset_v1.py 产出的 CSV")
    ap.add_argument("--batch", required=True, help="batch_runner.sh 的 workdir")
    ap.add_argument("--out", required=True, help="回填后的 CSV 输出路径")
    ap.add_argument("--signatures", default=None,
                    help="原始签名 JSON 的输出路径（默认与 --out 同目录的 chain_signatures.json）")
    args = ap.parse_args()

    dataset = Path(args.dataset)
    if not dataset.is_file():
        print(f"ERROR: 数据集不存在: {dataset}", file=sys.stderr)
        return 1
    batch = Path(args.batch)
    sig_path = Path(args.signatures) if args.signatures else Path(args.out).parent / "chain_signatures.json"

    with dataset.open(encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        columns = list(reader.fieldnames or [])
        for required in ("pair_id", "build_status", "chain_stability", "notes"):
            if required not in columns:
                print(f"ERROR: 数据集缺少必需列: {required}", file=sys.stderr)
                return 1
        rows = list(reader)

    try:
        signatures = backfill(rows, batch)
    except BackfillError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=columns, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)
    sig_path.parent.mkdir(parents=True, exist_ok=True)
    sig_path.write_text(json.dumps(signatures, indent=2, ensure_ascii=False), encoding="utf-8")

    builds = {}
    stabilities = {}
    for row in rows:
        builds[row["build_status"]] = builds.get(row["build_status"], 0) + 1
        stabilities[row["chain_stability"]] = stabilities.get(row["chain_stability"], 0) + 1
    print(f"写出 {out}（{len(rows)} 行）与 {sig_path}")
    print("  build_status:    " + "  ".join(f"{k}={v}" for k, v in sorted(builds.items())))
    print("  chain_stability: " + "  ".join(f"{k}={v}" for k, v in sorted(stabilities.items())))
    ok_n = builds.get("ok", 0)
    if ok_n < len(rows) / 2:
        print(f"WARNING: ok 只有 {ok_n}/{len(rows)}，未过半——触发 SPEC2 §6 R1，"
              f"广度筛与深度消融的样本量需按降级路径调整。", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
