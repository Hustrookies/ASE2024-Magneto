#!/usr/bin/env bash
# B0 / T4b 验收测试：聚合脚本对 jar-sha256.txt 的跨 rep 一致性校验。
#
# 对应 SPEC2.md §4 B0 验收标准①：
#   篡改某 rep 的 jar-sha256.txt → 聚合非零退出并打印冲突 rep 名
# 以及本测试认为必须的不变量：
#   - 全批一致时不得误报
#   - 历史数据（无 jar-sha256.txt，如 runs/v3-*）不得因此无法聚合
#   - 部分有部分无 → 告警但不失败（批次可能只跑了一半）
#
# 用法：scripts/tests/test_aggregator_jar_consistency.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
AGG="$REPO_ROOT/scripts/aggregate_projection_results.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
nohas(){ if grep -q "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

make_rep() {   # make_rep <dir> [jar-sha]
  local rep="$1" sha="${2:-}"
  mkdir -p "$rep/output"
  echo 0 > "$rep/exit-status"
  echo "2026-12-08 10:00:01.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}" > "$rep/run.log"
  echo 4 > "$rep/output/llm-calls.txt"
  echo '{"analysisTime":1,"fuzzTime":2,"totalSuccessStep":2,"fuzzChainList":[]}' > "$rep/output/report.json"
  [ -n "$sha" ] && echo "$sha" > "$rep/jar-sha256.txt"
  return 0
}

GOOD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BADJ=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

echo "== T4b-1: 全批 sha 一致 -> 聚合成功、无误报 =="
make_rep "$WORK/ok/rep1" "$GOOD"
make_rep "$WORK/ok/rep2" "$GOOD"
make_rep "$WORK/ok/rep3" "$GOOD"
python3 "$AGG" --mode-dir "$WORK/ok" --mode full --reps 3 >"$WORK/ok.out" 2>"$WORK/ok.err"
check "退出码 0" "$?" "0"
cat "$WORK/ok.err" "$WORK/ok.out" > "$WORK/ok.all"
nohas "$WORK/ok.all" "jar" "未误报 jar 不一致"

echo "== T4b-2: 篡改一个 rep 的 sha -> 非零退出并点名冲突 rep =="
make_rep "$WORK/bad/rep1" "$GOOD"
make_rep "$WORK/bad/rep2" "$BADJ"
make_rep "$WORK/bad/rep3" "$GOOD"
python3 "$AGG" --mode-dir "$WORK/bad" --mode full --reps 3 >"$WORK/bad.out" 2>"$WORK/bad.err"
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0，stale jar 被放过）"; fi
cat "$WORK/bad.err" "$WORK/bad.out" > "$WORK/bad.all"
has "$WORK/bad.all" "rep2" "错误信息点名冲突的 rep2"
has "$WORK/bad.all" "jar"  "错误信息提及 jar"
if [ -f "$WORK/bad/steps.csv" ]; then bad "不一致时不应产出 steps.csv"; else ok "不一致时未产出半成品 CSV"; fi

echo "== T4b-3: 历史数据（全无 jar-sha256.txt）-> 不得失败 =="
make_rep "$WORK/legacy/rep1"
make_rep "$WORK/legacy/rep2"
python3 "$AGG" --mode-dir "$WORK/legacy" --mode full --reps 2 >"$WORK/legacy.out" 2>"$WORK/legacy.err"
check "退出码 0" "$?" "0"
cat "$WORK/legacy.err" "$WORK/legacy.out" > "$WORK/legacy.all"
nohas "$WORK/legacy.all" "不一致" "未误报不一致"

echo "== T4b-4: 部分有部分无 -> 告警但不失败 =="
make_rep "$WORK/mixed/rep1" "$GOOD"
make_rep "$WORK/mixed/rep2"
python3 "$AGG" --mode-dir "$WORK/mixed" --mode full --reps 2 >"$WORK/mixed.out" 2>"$WORK/mixed.err"
check "退出码 0" "$?" "0"
cat "$WORK/mixed.err" "$WORK/mixed.out" > "$WORK/mixed.all"
has "$WORK/mixed.all" "rep2" "告警点名缺失 sha 的 rep2"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
