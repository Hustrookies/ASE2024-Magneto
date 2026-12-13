#!/usr/bin/env python3
"""汇总 run_projection_experiment.sh 各次重复的产物，产出步骤级 CSV 与含方差的聚合指标。

用法：aggregate_projection_results.py --mode-dir <out>/<mode> --mode <mode> --reps <N>
                          [--allow-jsonl-fallback]

产物：
  <mode-dir>/steps.csv      步骤级明细。source=projection-jsonl 来自埋点（仅 full 模式产出），
                            source=report-json 来自 report.json 的成功步（所有模式都有）
  <mode-dir>/chains.csv     链级结果：success_step / fuzz_chain_time_ms
  <mode-dir>/summary.json   跨重复的聚合指标，含均值与样本标准差

运行日志：透明支持 clean_run_dir.sh 压缩后的 run.log.gz，读取口径与未压缩时逐字节一致
（埋点标记与 log_gpt_answers 两处都走同一个读取器）。

埋点权威源与回退：run.log(.gz) 里的 [projection-step] 行是权威源。两者都缺失时
**默认非零退出**，不静默回退到 projection-steps.jsonl——因为 5c2c92ac 之前产出的 jsonl
只保留最后一条链（丢的往往正是 PASSTHROUGH），且回退后 summary.json 会少掉
log_gpt_answers 键。确需兜底时显式加 --allow-jsonl-fallback，此时会打印 NOTE，
并对早于该修复的 jsonl 额外警示有损。

LLM 调用次数的口径（两种模式来源不同，已在 summary 里注明）：
  full            —— 埋点 llm_calls 之和，含单次合成与完整 fuzz 的全部真实请求
  off / classify  —— run.log 中 "the gpt answer:" 的出现次数。off/classify 模式下
                     每一步都走完整 fuzzing()，该日志每次 LLM 调用恰好打印一次；
                     不能给 off 模式加埋点日志，否则就破坏了它与基线的逐行一致性。
"""
import argparse
import csv
import gzip
import json
import math
import re
import sys
import zlib
from datetime import datetime
from pathlib import Path

from chain_signature import hash_methods

GPT_ANSWER_MARKER = "the gpt answer:"

PROJECTION_STEP_MARKER = "[projection-step] "

RUN_LOG_NAME = "run.log"

RUN_LOG_GZ_NAME = "run.log.gz"

JSONL_NAME = "projection-steps.jsonl"

JAR_SHA_FILE = "jar-sha256.txt"

# ProjectionStepLog 的「构造即截断」缺陷由 commit 5c2c92ac 修复（2026-11-21 04:49:47 +0800）。
# 在此之前产出的 projection-steps.jsonl 只保留最后一条链的记录——丢的往往正是 PASSTHROUGH，
# 即创新点一最核心的信号。回退到这类文件时必须显式警示。
STEPLOG_FIX_COMMIT = "5c2c92ac"
STEPLOG_FIX_TIME = datetime.fromisoformat("2026-11-21T04:49:47+08:00").timestamp()


class MissingAuthoritativeSource(Exception):
    """run.log / run.log.gz 都不在，却要回退到 jsonl。

    这是硬失败而非告警：run.log 是埋点的权威源，缺了它就只能用可能残缺的 jsonl，
    产出的 summary.json 还会静默丢掉 log_gpt_answers 键。静默降级比失败更危险。
    """


class JarMismatch(Exception):
    """同一批次内各 rep 跑在不同的 jar 上。

    阶段 A 曾因此报废一整批实验：guarded 修复改变了断点步骤的 prompt，而批次仍在用旧 jar，
    得到的数字与最终代码不匹配。跨臂比较的前提是同 jar，所以这是硬失败。
    """


class CorruptRunLog(Exception):
    """运行日志存在但读不出来（几乎总是 gzip 被磁盘满或中断打断而残缺）。

    未捕获时会吐一屏 traceback 而不说清是哪个文件；在 15 GB 磁盘上这是可预期事件，
    值得一条能直接照着处置的报错。
    """


class MissingReps(Exception):
    """请求的轮数多于实际找到的 rep 目录。

    批次没跑完就聚合，会得到一份看起来正常、样本量却只有零头的 summary.json。
    与 jsonl 回退同理：把静默降级变成响亮失败。
    """


class MissingChainMethods(Exception):
    """report.json 的某条链没有可用的 methodCallList。

    链签名是 B3 CMH 的分层变量（SPEC2 §5.1）。签名算不出来时若填空值继续，
    该链会被归进一个假的层，分层表被切碎、每层 n 变小、功效下降——而且不报错。
    硬失败：宁可这批数据不能用，也不要一份看起来能用的错分层。
    """


def check_jar_consistency(per_rep):
    """校验各 rep 的 jar-sha256.txt 是否一致。

    - 全批一致：静默通过。
    - 出现两种及以上 sha：**抛 JarMismatch**（点名冲突 rep），因为这批数据不可用于跨臂比较。
    - 全都没有该文件：视为历史数据（如 runs/v3-*，早于本机制），不报错。
    - 部分有部分无：告警并点名缺失的 rep，但不失败——批次可能只跑了一半。
    """
    with_sha = [(r["rep"], r["jar_sha256"]) for r in per_rep if r.get("jar_sha256")]
    if not with_sha:
        return
    distinct = {}
    for rep, sha in with_sha:
        distinct.setdefault(sha, []).append(f"rep{rep}")
    if len(distinct) > 1:
        detail = "; ".join(f"{sha[:12]}… → {', '.join(reps)}" for sha, reps in sorted(distinct.items()))
        conflicting = sorted(r for rep, sha in with_sha if len(distinct[sha]) < len(with_sha)
                             for r in [f"rep{rep}"])
        raise JarMismatch(
            f"同一批次内 jar 不一致，跨臂比较无效。{detail}\n"
            f"  冲突 rep: {', '.join(conflicting)}\n"
            f"  常见原因：批次运行期间执行了 mvn package 覆盖 target/*.jar，"
            f"或断点续跑时未使用 batch_runner.sh 冻结的 jar 副本。")
    missing = [f"rep{r['rep']}" for r in per_rep if not r.get("jar_sha256")]
    if missing:
        print(f"  WARNING: 以下 rep 缺少 {JAR_SHA_FILE}，无法确认 jar 一致性: "
              f"{', '.join(missing)}", file=sys.stderr)

# 最后三列是 B4（SPEC2 §3.5）新增的反馈埋点。加在这里而不是让 DictWriter 自动发现，
# 是因为 fieldnames 一旦固定，extrasaction="ignore" 会把没列出的键**静默丢掉**——
# StepRecord 里有字段、steps.csv 里没有列，这种缺失在数据上完全看不出来。
# 旧产物（B2/B3 的 36 + 15 个 mode-dir）重聚合时这三列为空，不影响任何按名取列的脚本。
JSONL_COLUMNS = ["mode", "rep", "source", "chain_id", "vul_name", "step", "kind", "breakpoint",
                 "fuzz_skipped", "trial_result", "upgraded", "step_time_ms", "llm_calls",
                 "complexity", "branch",
                 "feedback_triggered", "feedback_retries", "feedback_category"]

REPORT_COLUMNS = ["mode", "rep", "source", "chain_index", "vul_name", "success_step_index",
                  "consume_time_ms", "projection_kind", "projection_fuzz_skipped",
                  "projection_upgraded", "projection_llm_calls"]

CHAIN_COLUMNS = ["mode", "rep", "chain_index", "chain_sig", "vul_name", "chain_len",
                 "success_step", "fuzz_chain_time_ms"]


def mean(values):
    return sum(values) / len(values) if values else None


def stdev(values):
    """样本标准差（n-1）。少于 2 个样本时返回 None——单次重复谈不上方差。"""
    if len(values) < 2:
        return None
    mu = mean(values)
    return math.sqrt(sum((v - mu) ** 2 for v in values) / (len(values) - 1))


def stat_block(values):
    return {"n": len(values), "mean": mean(values), "stdev": stdev(values),
            "min": min(values) if values else None,
            "max": max(values) if values else None}


def read_json(path):
    """读取 JSON；失败时打印告警而不是静默返回 None——否则某一轮会悄悄从统计里消失。"""
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text())
    except Exception as exc:
        print(f"  WARNING: cannot parse {path}: {exc}", file=sys.stderr)
        return None


def open_run_log(rep_dir):
    """打开该 rep 的运行日志，透明支持 clean_run_dir.sh 压缩后的 run.log.gz。

    返回 (行迭代器, 关闭函数)；两者都不存在时返回 (None, None)。
    必须先支持 .gz 再允许压缩日志：否则 run_log.exists() 为假会让聚合静默走 jsonl 回退，
    steps.csv 丢掉 run.log 独有的记录、summary.json 丢掉 log_gpt_answers 键。
    """
    plain = rep_dir / RUN_LOG_NAME
    if plain.exists():
        fh = plain.open(errors="replace")
        return fh, fh.close
    compressed = rep_dir / RUN_LOG_GZ_NAME
    if compressed.exists():
        fh = gzip.open(compressed, "rt", encoding="utf-8", errors="replace")
        return fh, fh.close
    return None, None


def scan_run_log(rep_dir):
    """单遍流式扫描运行日志，返回 (埋点记录, gpt answer 计数, 日志是否存在)。

    不一次性 list() 进内存：那会让 21 MB 日志吃到约 63 MB RSS（≈3×），而本机仅约 1 GB 可用，
    D4 的 600 s 预算日志更大，聚合又在每 rep 结束时被调用一次。埋点提取与计数共用这一遍扫描，
    顺带保证 run.log 与 run.log.gz 两条路径的口径完全一致。
    """
    reader, closer = open_run_log(rep_dir)
    if reader is None:
        return [], 0, False
    records, gpt_answers = [], 0
    try:
        for raw in reader:
            if GPT_ANSWER_MARKER in raw:
                gpt_answers += 1
            at = raw.find(PROJECTION_STEP_MARKER)
            if at < 0:
                continue
            try:
                records.append(json.loads(raw[at + len(PROJECTION_STEP_MARKER):].strip()))
            except json.JSONDecodeError:
                print(f"  WARNING: 无法解析埋点行: {raw.strip()[:120]}", file=sys.stderr)
    except (OSError, EOFError, zlib.error) as exc:
        # gzip.BadGzipFile 是 OSError 子类；截断的 gzip 抛 EOFError；坏的 deflate 流抛 zlib.error
        raise CorruptRunLog(
            f"{rep_dir}: 运行日志读取失败——{type(exc).__name__}: {exc}\n"
            f"  若失败的是 {RUN_LOG_GZ_NAME}，多半是 gzip 被磁盘满或中断打断而产出了残缺文件。\n"
            f"  处置：用 gzip -t 逐个体检，删掉残缺的那个（该 rep 需重跑）后再聚合。")
    finally:
        closer()
    return records, gpt_answers, True


def jsonl_lossiness_evidence(jsonl_path, out_dir):
    """该 jsonl 是否是 5c2c92ac 修复前的有损产物（只保留最后一条链）。返回命中的判据列表。

    两条判据取并集，因为单靠任一条都会漏：
      - mtime：cp / rsync / git checkout 都会刷新它，数据一搬迁就失效（12/8 实测踩过）；
      - 结构：jsonl 覆盖的 chain_id 数 < report.json 记录的链数。不依赖文件系统元数据，
        但对"某条链本就零埋点"的极端情形会误报——所以两条都只是**警示**依据，不改变数据。
    """
    evidence = []
    try:
        mtime = jsonl_path.stat().st_mtime
        if mtime < STEPLOG_FIX_TIME:
            evidence.append("mtime {} 早于 {} 的修复时间".format(
                datetime.fromtimestamp(mtime).strftime("%Y-%m-%d %H:%M:%S"), STEPLOG_FIX_COMMIT))
    except OSError:
        pass
    try:
        jsonl_chain_ids = set()
        for line in jsonl_path.read_text().splitlines():
            line = line.strip()
            if line:
                try:
                    jsonl_chain_ids.add(json.loads(line).get("chain_id"))
                except json.JSONDecodeError:
                    pass
        report = json.loads((out_dir / "report.json").read_text())
        report_chains = len(report.get("fuzzChainList") or [])
        if report_chains > len(jsonl_chain_ids):
            evidence.append(f"jsonl 只覆盖 {len(jsonl_chain_ids)} 条链，"
                            f"而 report.json 记录了 {report_chains} 条")
    except (OSError, ValueError, KeyError):
        pass
    return evidence


def collect(mode_dir, mode, reps, allow_jsonl_fallback=False, allow_partial_reps=False):
    step_rows, chain_rows, per_rep = [], [], []

    missing = [r for r in range(1, reps + 1) if not (mode_dir / f"rep{r}").is_dir()]
    if missing and not allow_partial_reps:
        raise MissingReps(
            f"{mode_dir}: 请求 {reps} 轮，只找到 {reps - len(missing)}/{reps} 个 rep 目录"
            f"（缺 {', '.join('rep%d' % r for r in missing)}）。\n"
            f"  批次很可能没跑完就被聚合了——产出的 summary.json 看着正常，样本量却只有零头。\n"
            f"  跑完后重试；确需按现有轮数聚合，显式加 --allow-partial-reps。")

    for rep in range(1, reps + 1):
        rep_dir = mode_dir / f"rep{rep}"
        out_dir = rep_dir / "output"
        info = {"rep": rep, "exit_status": None, "llm_calls": None, "llm_source": None,
                "jar_sha256": None}

        status_file = rep_dir / "exit-status"
        if status_file.exists():
            try:
                info["exit_status"] = int(status_file.read_text().strip())
            except ValueError:
                pass

        sha_file = rep_dir / JAR_SHA_FILE
        if sha_file.exists():
            info["jar_sha256"] = sha_file.read_text().strip() or None

        # ---- 埋点（仅 full 模式产出）----
        # 权威来源是 run.log（或压缩后的 run.log.gz）里的 [projection-step] 行：它对每条链都完整。
        # projection-steps.jsonl 曾有一个缺陷——ProjectionStepLog 在 CVE 循环内被反复构造，
        # 而构造即截断，导致文件里只剩最后一条链的行（已由 5c2c92ac 修复，但那之前的历史数据仍有损）。
        records, log_gpt_answers, log_present = scan_run_log(rep_dir)

        jsonl = out_dir / JSONL_NAME
        if not records and jsonl.exists():
            if not allow_jsonl_fallback:
                # 报错必须说清实际是哪一种：日志根本不在，与日志在但没有埋点行，处置方式不同。
                # 旧版对后者也谎称「都不存在」，会把人引去查一个根本不存在的压缩问题。
                head = "权威源缺失" if not log_present else "权威源无埋点"
                reason = (f"{RUN_LOG_NAME} 与 {RUN_LOG_GZ_NAME} 都不存在" if not log_present else
                          f"{RUN_LOG_NAME}/{RUN_LOG_GZ_NAME} 存在，但无 "
                          f"{PROJECTION_STEP_MARKER.strip()} 埋点行"
                          f"（多半是该 rep 早崩，或本就不是 full 模式）")
                raise MissingAuthoritativeSource(
                    f"{rep_dir}: {head}——{reason}，"
                    f"只剩可能残缺的 {JSONL_NAME}。拒绝静默回退。\n"
                    f"  若确需用 jsonl 兜底（例如日志已被清理且未压缩），显式加 --allow-jsonl-fallback；\n"
                    f"  注意回退后 summary.json 不会有 log_gpt_answers 键，且早于 {STEPLOG_FIX_COMMIT} "
                    f"的 jsonl 只含最后一条链。")
            for line in jsonl.read_text().splitlines():
                line = line.strip()
                if line:
                    try:
                        records.append(json.loads(line))
                    except json.JSONDecodeError:
                        pass
            if records:
                print(f"  NOTE: {rep_dir} 无 [projection-step] 日志，回退使用 jsonl", file=sys.stderr)
                lossiness = jsonl_lossiness_evidence(jsonl, out_dir)
                if lossiness:
                    print(f"  WARNING: {jsonl} 疑似 {STEPLOG_FIX_COMMIT}"
                          f"（2026-11-21 04:49:47 +0800）「构造即截断」修复之前的有损产物"
                          f"——只保留最后一条链的记录，跳过率/升级率等统计不可信。"
                          f"判据：{'；'.join(lossiness)}", file=sys.stderr)

        jsonl_calls = 0
        for r in records:
            row = {"mode": mode, "rep": rep, "source": "projection-jsonl"}
            for col in JSONL_COLUMNS[3:]:
                row[col] = r.get(col)
            step_rows.append(row)
            jsonl_calls += r.get("llm_calls") or 0
        if records:
            info["instrumented_steps"] = len(records)

        # ---- 权威口径：output/llm-calls.txt（真实 API 请求数，所有模式一致）----
        calls_file = out_dir / "llm-calls.txt"
        if calls_file.exists():
            try:
                info["llm_calls"] = int(calls_file.read_text().strip())
                info["llm_source"] = "llm-calls.txt (real API requests)"
            except ValueError:
                pass

        # ---- run.log 里的 LLM 调用计数（旧口径，含缓存命中，仅在无 llm-calls.txt 时用）----
        # 复用上面那遍扫描的结果，使压缩后的 run.log.gz 与未压缩时口径完全一致。
        if log_present:
            info["log_gpt_answers"] = log_gpt_answers
            if info["llm_calls"] is None:
                info["llm_calls"] = log_gpt_answers
                info["llm_source"] = "run.log marker (含缓存命中，偏高)"

        # ---- report.json ----
        report = read_json(out_dir / "report.json")
        if report:
            info["analysis_time_ms"] = report.get("analysisTime")
            info["fuzz_time_ms"] = report.get("fuzzTime")
            info["total_time_ms"] = report.get("totalTime")
            info["total_success_step"] = report.get("totalSuccessStep")

            for ci, chain in enumerate(report.get("fuzzChainList") or []):
                methods = chain.get("methodCallList")
                if not isinstance(methods, list) or not methods:
                    raise MissingChainMethods(
                        f"{out_dir / 'report.json'}: fuzzChainList[{ci}] 的 methodCallList "
                        f"缺失或为空，无法计算链签名（CMH 的分层变量）")
                chain_sig = hash_methods(methods)
                chain_len = len(methods)
                for vul, res in (chain.get("fuzzResultMap") or {}).items():
                    chain_rows.append({
                        "mode": mode, "rep": rep, "chain_index": ci, "chain_sig": chain_sig,
                        "vul_name": vul,
                        "chain_len": chain_len,
                        "success_step": res.get("successStep"),
                        "fuzz_chain_time_ms": res.get("fuzzChainTime"),
                    })
                    for si, step in enumerate(res.get("fuzzStepList") or []):
                        step_rows.append({
                            "mode": mode, "rep": rep, "source": "report-json",
                            "chain_index": ci, "vul_name": vul, "success_step_index": si,
                            "consume_time_ms": step.get("consumeTime"),
                            "projection_kind": step.get("projectionKind"),
                            "projection_fuzz_skipped": step.get("projectionFuzzSkipped"),
                            "projection_upgraded": step.get("projectionUpgraded"),
                            "projection_llm_calls": step.get("projectionLlmCalls"),
                        })

        # ---- projection.json：断点率 ----
        projection = read_json(out_dir / "projection.json")
        if projection:
            steps = [s for c in projection for s in c.get("steps", [])]
            info["projection_steps"] = len(steps)
            info["projection_breakpoints"] = sum(1 for s in steps if s.get("breakpoint"))
            kinds = {}
            for s in steps:
                kinds[s.get("kind")] = kinds.get(s.get("kind"), 0) + 1
            info["kind_histogram"] = kinds

        per_rep.append(info)

    # 在写出任何 CSV 之前校验：跨 rep jar 不一致的数据不可用于比较，产出半成品只会误导。
    check_jar_consistency(per_rep)

    return step_rows, chain_rows, per_rep


def write_csv(path, rows, columns):
    with path.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=columns, extrasaction="ignore")
        writer.writeheader()
        for row in rows:
            writer.writerow(row)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode-dir", required=True)
    ap.add_argument("--mode", required=True)
    ap.add_argument("--reps", type=int, required=True)
    ap.add_argument("--allow-jsonl-fallback", action="store_true",
                    help="run.log / run.log.gz 都缺失时，允许回退到可能残缺的 "
                         "projection-steps.jsonl。默认拒绝并非零退出——静默降级比失败更危险。")
    ap.add_argument("--allow-partial-reps", action="store_true",
                    help="找到的 rep 目录少于 --reps 时仍按现有轮数聚合。"
                         "默认拒绝并非零退出——批次没跑完就聚合会得到样本量只有零头的 summary.json。")
    args = ap.parse_args()

    mode_dir = Path(args.mode_dir)
    try:
        step_rows, chain_rows, per_rep = collect(mode_dir, args.mode, args.reps,
                                                 allow_jsonl_fallback=args.allow_jsonl_fallback,
                                                 allow_partial_reps=args.allow_partial_reps)
    except (MissingAuthoritativeSource, JarMismatch, CorruptRunLog, MissingReps,
            MissingChainMethods) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    columns = JSONL_COLUMNS + [c for c in REPORT_COLUMNS if c not in JSONL_COLUMNS]
    write_csv(mode_dir / "steps.csv", step_rows, columns)
    write_csv(mode_dir / "chains.csv", chain_rows, CHAIN_COLUMNS)

    ok_reps = [r for r in per_rep if r.get("exit_status") == 0]
    ok_rep_ids = {r["rep"] for r in ok_reps}
    jsonl = [r for r in step_rows
             if r["source"] == "projection-jsonl" and r["rep"] in ok_rep_ids]

    summary = {
        "mode": args.mode,
        "reps_requested": args.reps,
        "reps_completed": len(ok_reps),
        "llm_call_counting": {
            "preferred": "output/llm-calls.txt — 真实 API 请求数，缓存命中不计，所有模式同一口径",
            "fallback_jsonl": "sum of llm_calls in projection-steps.jsonl (仅 full)",
            "fallback_log": 'occurrences of "the gpt answer:" in run.log — 含缓存命中，偏高，不可跨模式比较',
        },
        "per_rep": per_rep,
        # 三项耗时都留着，虽然 totalTime ≈ analysisTime + fuzzTime：D4（生产预算对照）的
        # 验收要求四项指标各含均值 ± 标准差、且 analysisTime **单列**——它是投影机制的
        # 开销所在，必须能与 fuzzTime 分开看。让差值可由两个已入库字段复核，
        # 也好过只留一个总数、事后再去翻 12 份 report.json 手抄（PREREG §10 禁止手抄）。
        "across_reps": {
            "total_success_step": stat_block([r["total_success_step"] for r in ok_reps
                                              if r.get("total_success_step") is not None]),
            "total_time_ms": stat_block([r["total_time_ms"] for r in ok_reps
                                         if r.get("total_time_ms") is not None]),
            "analysis_time_ms": stat_block([r["analysis_time_ms"] for r in ok_reps
                                            if r.get("analysis_time_ms") is not None]),
            "fuzz_time_ms": stat_block([r["fuzz_time_ms"] for r in ok_reps
                                        if r.get("fuzz_time_ms") is not None]),
            "llm_calls": stat_block([r["llm_calls"] for r in ok_reps
                                     if r.get("llm_calls") is not None]),
        },
        # 注意：这里把「不同链」和「不同轮次」混在一个样本里，其 stdev 主要是跨链差异，
        # 不是运行间波动。要衡量可复现性请看 across_reps（每轮一个样本）。
        "chain_level_pooled": {
            "_note": "pooled over chains AND reps; stdev is dominated by between-chain variance",
            "success_step": stat_block([c["success_step"] for c in chain_rows
                                        if c.get("success_step") is not None]),
            "fuzz_chain_time_ms": stat_block([c["fuzz_chain_time_ms"] for c in chain_rows
                                              if c.get("fuzz_chain_time_ms") is not None]),
        },
        "projection": {
            "skipped_steps": sum(1 for r in jsonl if r.get("fuzz_skipped")),
            "upgraded_steps": sum(1 for r in jsonl if r.get("upgraded")),
            "total_steps_instrumented": len(jsonl),
            "llm_calls_total_from_jsonl": sum(r.get("llm_calls") or 0 for r in jsonl),
        } if jsonl else None,
    }

    (mode_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False))

    print(f"[{args.mode}] reps {len(ok_reps)}/{args.reps} ok | "
          f"step rows {len(step_rows)} (jsonl {len(jsonl)}) | chain rows {len(chain_rows)}")
    ts = summary["across_reps"]["total_success_step"]
    if ts["mean"] is not None:
        sd = "n/a" if ts["stdev"] is None else f"{ts['stdev']:.2f}"
        print(f"[{args.mode}] total_success_step mean={ts['mean']:.2f} stdev={sd} "
              f"range=[{ts['min']},{ts['max']}]")


if __name__ == "__main__":
    sys.exit(main())
