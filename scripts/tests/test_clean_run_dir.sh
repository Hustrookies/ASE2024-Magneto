#!/usr/bin/env bash
# B0 / T4a 验收测试：clean_run_dir.sh 跑后即删 + 日志压缩。
#
# 对应 SPEC2.md §4 B0 验收标准：
#   - clean_run_dir.sh 使单 rep 从 82 MB → ≤20 MB（删 .dummy，其中 rt.jar 占 61 MB）
#   - gzip 后 ≤2 MB 或压缩比 ≥10×
# 另加本测试认为必须的不变量：
#   - output/ 与 exit-status 不得被动（它们是聚合的输入）
#   - 幂等：重复执行不报错、不产生 run.log.gz.gz
#   - 清理后聚合脚本仍能产出与清理前 sha256 相同的三产物（与 T3 联动）
#
# 用法：scripts/tests/test_clean_run_dir.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLEAN="$REPO_ROOT/scripts/clean_run_dir.sh"
AGG="$REPO_ROOT/scripts/aggregate_projection_results.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 造一个仿真的 rep：.dummy/rt.jar（大文件）+ run.log（可压缩的重复文本）+ output/ 产物
make_rep() {
  local rep="$1"
  mkdir -p "$rep/.dummy/jar-files" "$rep/.dummy/decompile" "$rep/output"
  echo 0 > "$rep/exit-status"
  head -c 6291456 /dev/zero | tr '\0' 'A' > "$rep/.dummy/rt.jar"      # ~6 MB 假 rt.jar
  echo "dummy-jar" > "$rep/.dummy/jar-files/x.jar"
  # 高重复度日志，模拟真实 run.log 的可压缩性
  for i in $(seq 1 4000); do
    echo "2026-12-08 10:00:00.000  INFO 1 --- [main] StepFuzzRunner : [projection-step] {\"chain_id\":\"chain-0\",\"step\":$i}"
  done > "$rep/run.log"
  echo '{"chain_id":"chain-0","step":1}' > "$rep/output/projection-steps.jsonl"
  echo 7 > "$rep/output/llm-calls.txt"
  echo '{"analysisTime":1,"fuzzTime":2,"totalSuccessStep":3,"fuzzChainList":[]}' > "$rep/output/report.json"
  echo "config" > "$rep/application.properties"
}

echo "== 前置：脚本存在且可执行 =="
if [ -x "$CLEAN" ]; then ok "clean_run_dir.sh 存在且可执行"; else bad "clean_run_dir.sh 存在且可执行"; fi

echo "== T4a-1: 删除 .dummy，保留 output 与 exit-status =="
make_rep "$WORK/e1/full/rep1"
BEFORE_KB=$(du -sk "$WORK/e1/full/rep1" | awk '{print $1}')
bash "$CLEAN" "$WORK/e1/full/rep1" >"$WORK/c1.out" 2>&1
check "退出码 0" "$?" "0"
if [ -d "$WORK/e1/full/rep1/.dummy" ]; then bad ".dummy 已删除"; else ok ".dummy 已删除"; fi
if [ -f "$WORK/e1/full/rep1/output/report.json" ]; then ok "output/report.json 保留"; else bad "output/report.json 保留"; fi
if [ -f "$WORK/e1/full/rep1/output/llm-calls.txt" ]; then ok "output/llm-calls.txt 保留"; else bad "output/llm-calls.txt 保留"; fi
if [ -f "$WORK/e1/full/rep1/output/projection-steps.jsonl" ]; then ok "output/projection-steps.jsonl 保留"; else bad "output/projection-steps.jsonl 保留"; fi
if [ -f "$WORK/e1/full/rep1/exit-status" ]; then ok "exit-status 保留"; else bad "exit-status 保留"; fi
if [ -f "$WORK/e1/full/rep1/application.properties" ]; then ok "application.properties 保留"; else bad "application.properties 保留"; fi

echo "== T4a-2: run.log 被 gzip，且压缩比 ≥10× =="
if [ -f "$WORK/e1/full/rep1/run.log" ]; then bad "原 run.log 已移除"; else ok "原 run.log 已移除"; fi
if [ -f "$WORK/e1/full/rep1/run.log.gz" ]; then
  ok "run.log.gz 已生成"
  GZ_KB=$(du -sk "$WORK/e1/full/rep1/run.log.gz" | awk '{print $1}')
  # 原日志约 4000 行 × ~120 B ≈ 470 KB
  RATIO=$(( 470 / (GZ_KB > 0 ? GZ_KB : 1) ))
  if [ "$RATIO" -ge 10 ]; then ok "压缩比 ≥10×（约 ${RATIO}×，gz=${GZ_KB}KB）"; else bad "压缩比 ≥10×（仅 ${RATIO}×）"; fi
else
  bad "run.log.gz 已生成"
fi
AFTER_KB=$(du -sk "$WORK/e1/full/rep1" | awk '{print $1}')
echo "     体积 ${BEFORE_KB}KB -> ${AFTER_KB}KB"
if [ "$AFTER_KB" -lt "$BEFORE_KB" ]; then ok "总体积下降"; else bad "总体积下降"; fi

echo "== T4a-3: 幂等——重复执行不报错、不产生 .gz.gz =="
bash "$CLEAN" "$WORK/e1/full/rep1" >"$WORK/c2.out" 2>&1
check "第二次执行退出码 0" "$?" "0"
if [ -f "$WORK/e1/full/rep1/run.log.gz.gz" ]; then bad "未产生 run.log.gz.gz"; else ok "未产生 run.log.gz.gz"; fi
if [ -f "$WORK/e1/full/rep1/run.log.gz" ]; then ok "run.log.gz 仍在"; else bad "run.log.gz 仍在"; fi

echo "== T4a-4: 接受实验根目录，递归清理所有 rep =="
for r in rep1 rep2 rep3; do make_rep "$WORK/e2/full/$r"; done
make_rep "$WORK/e2/off/rep1"
bash "$CLEAN" "$WORK/e2" >"$WORK/c3.out" 2>&1
check "退出码 0" "$?" "0"
N_DUMMY=$(find "$WORK/e2" -name ".dummy" -type d | wc -l)
N_GZ=$(find "$WORK/e2" -name "run.log.gz" | wc -l)
check "所有 .dummy 已删除" "$N_DUMMY" "0"
check "4 个 rep 均生成 run.log.gz" "$N_GZ" "4"

echo "== T4a-5: 清理后聚合仍产出与清理前 sha256 相同的三产物 =="
make_rep "$WORK/e3/full/rep1"
python3 "$AGG" --mode-dir "$WORK/e3/full" --mode full --reps 1 >/dev/null 2>&1
B=$(cd "$WORK/e3/full" && sha256sum steps.csv chains.csv summary.json | awk '{print $1}' | tr '\n' ' ')
bash "$CLEAN" "$WORK/e3/full" >/dev/null 2>&1
rm -f "$WORK/e3/full/steps.csv" "$WORK/e3/full/chains.csv" "$WORK/e3/full/summary.json"
python3 "$AGG" --mode-dir "$WORK/e3/full" --mode full --reps 1 >/dev/null 2>&1
check "清理后聚合退出码 0" "$?" "0"
A=$(cd "$WORK/e3/full" && sha256sum steps.csv chains.csv summary.json | awk '{print $1}' | tr '\n' ' ')
check "三产物 sha256 与清理前逐一相同" "$A" "$B"

echo "== T4a-6: 目录不存在时报错而非静默成功 =="
bash "$CLEAN" "$WORK/does-not-exist" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "不存在的路径 -> 非零退出 (rc=$RC)"; else bad "不存在的路径 -> 非零退出（实际 rc=0）"; fi

echo "== T4a-7: 在跑的 rep 不得被清理（评审 I3）=="
# gzip 会截断 JVM 正在写的 run.log（实测 400 行只剩 42 行），删 .dummy/rt.jar 会打断活 JVM。
# 而 SPEC2 §6 R5 恰恰要求在磁盘告急——也就是批次进行中——时执行本脚本。
make_rep "$WORK/e4/full/rep1"
make_rep "$WORK/e4/full/rep2"
rm -f "$WORK/e4/full/rep2/exit-status"        # rep2 仍在跑：JVM 尚未写出 exit-status
bash "$CLEAN" "$WORK/e4" >"$WORK/c4.out" 2>&1
check "退出码 0（跳过在跑的 rep 不算失败）" "$?" "0"
if [ -d "$WORK/e4/full/rep1/.dummy" ]; then bad "已结束的 rep1 被正常清理"; else ok "已结束的 rep1 被正常清理"; fi
if [ -d "$WORK/e4/full/rep2/.dummy" ]; then
  ok "在跑的 rep2 的 .dummy 未被删（删掉会打断活 JVM）"
else
  bad "在跑的 rep2 的 .dummy 未被删（实际被删了）"
fi
if [ -f "$WORK/e4/full/rep2/run.log" ]; then
  ok "在跑的 rep2 的 run.log 未被 gzip（gzip 会截断正在写的文件）"
else
  bad "在跑的 rep2 的 run.log 未被 gzip（实际已被压走）"
fi
if grep -q "rep2" "$WORK/c4.out" 2>/dev/null; then ok "跳过时点名该 rep"; else bad "跳过时点名该 rep"; fi

echo "== T4a-8: --force 可强制清理仍在跑的 rep =="
bash "$CLEAN" --force "$WORK/e4/full/rep2" >"$WORK/c5.out" 2>&1
check "--force 退出码 0" "$?" "0"
if [ -d "$WORK/e4/full/rep2/.dummy" ]; then bad "--force 下 .dummy 已删除"; else ok "--force 下 .dummy 已删除"; fi
if [ -f "$WORK/e4/full/rep2/run.log.gz" ]; then ok "--force 下 run.log 已压缩"; else bad "--force 下 run.log 已压缩"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
