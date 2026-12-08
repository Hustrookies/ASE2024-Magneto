#!/usr/bin/env bash
# 跑后即删：删掉 rep 目录里的 .dummy，并把 run.log 压成 run.log.gz。
#
# 为什么必须做：单轮 rep 约 82 MB，其中 .dummy/rt.jar 占 61 MB（每轮都复制一份 JDK 运行时），
# run.log 占 19 MB。阶段 B 全月约 700 轮，不清理需 58 GB，而磁盘只有 15 GB 可用。
#
# 前置条件（顺序不可颠倒）：aggregate_projection_results.py 必须已支持 run.log.gz。
# 否则 run_log.exists() 为假会让聚合静默回退到 projection-steps.jsonl——
# steps.csv 丢掉 run.log 独有的记录、summary.json 丢掉 log_gpt_answers 键。
#
# 一律保留：output/（report.json、llm-calls.txt、projection-steps.jsonl、projection.json）、
# exit-status、application.properties、jar-sha256.txt、git-head.txt——它们是聚合与一致性校验的输入。
#
# 幂等：重复执行同一目录不报错、不产生 run.log.gz.gz。
#
# 在跑的 rep 一律跳过：gzip 会截断 JVM 正在写的 run.log（实测 400 行只剩 42 行，其余写进已
# unlink 的 inode 全部丢失），删 .dummy/rt.jar 会直接打断活着的 JVM。判据是该 rep 有没有
# exit-status —— 它由 run_projection_experiment.sh 在 JVM 退出后才写入。确要强制清理加 --force。
# 这条前置检查很关键：SPEC2 §6 R5 恰恰要求在磁盘告急（也就是批次进行中）时执行本脚本。
#
# 用法：clean_run_dir.sh [--force] <rep 目录 | 实验根目录>...
#   传 rep 目录则直接清理；传上层目录则递归查找其中所有 rep* 目录。
set -uo pipefail

is_rep_dir() {
  local d="$1"
  [ -e "$d/run.log" ] || [ -e "$d/run.log.gz" ] || [ -d "$d/.dummy" ] || [ -e "$d/exit-status" ]
}

clean_one() {
  local rep="$1"
  if [ ! -e "$rep/exit-status" ] && [ "$FORCE" -eq 0 ]; then
    echo "  SKIP（无 exit-status，疑似仍在运行）  $rep  —— 确要清理加 --force" >&2
    return 1
  fi
  if [ -d "$rep/.dummy" ]; then
    rm -rf "$rep/.dummy"
    echo "  removed .dummy/  $rep"
  fi
  if [ -f "$rep/run.log" ]; then
    gzip -f "$rep/run.log"
    echo "  gzipped run.log  $rep"
  fi
  return 0
}

FORCE=0
ARGS=()
for a in "$@"; do
  case "$a" in
    --force)   FORCE=1 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *)         ARGS+=("$a") ;;
  esac
done

if [ ${#ARGS[@]} -lt 1 ]; then
  echo "用法: $(basename "$0") [--force] <rep 目录 | 实验根目录>..." >&2
  exit 2
fi

TOTAL=0
SKIPPED=0
for arg in ${ARGS[@]+"${ARGS[@]}"}; do
  if [ ! -e "$arg" ]; then
    echo "ERROR: 路径不存在: $arg" >&2
    exit 1
  fi
  if is_rep_dir "$arg"; then
    if clean_one "$arg"; then TOTAL=$((TOTAL + 1)); else SKIPPED=$((SKIPPED + 1)); fi
    continue
  fi
  if [ -d "$arg" ]; then
    FOUND=0
    while IFS= read -r -d '' rep; do
      if clean_one "$rep"; then FOUND=$((FOUND + 1)); else SKIPPED=$((SKIPPED + 1)); fi
    done < <(find "$arg" -mindepth 1 -type d -name 'rep*' -print0 | sort -z)
    TOTAL=$((TOTAL + FOUND))
    if [ "$FOUND" -eq 0 ] && [ "$SKIPPED" -eq 0 ]; then
      echo "NOTE: $arg 下未找到 rep* 目录，未做任何清理" >&2
    fi
  fi
done

echo "clean_run_dir: 处理 $TOTAL 个 rep 目录，跳过 $SKIPPED 个（疑似仍在运行）"
