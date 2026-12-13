#!/usr/bin/env bash
# B0 / T3+T2 验收测试：聚合脚本的 run.log.gz 支持 与 jsonl 回退硬失败。
#
# 对应 SPEC2.md §4 B0 验收标准：
#   - 压缩 run.log 后重跑聚合，steps.csv / chains.csv / summary.json 三者 sha256 与压缩前逐一相同
#   - 删掉某 rep 的 run.log 后聚合非零退出并打印「权威源缺失」
#   - 加 --allow-jsonl-fallback 后正常产出且打印原有 NOTE
#   - 对有损 jsonl 额外警示（mtime 与结构两条判据，任一命中即警示）
#   - off 模式（既无标记也无 jsonl）不得误报失败
#
# 用法：scripts/tests/test_aggregator_sources.sh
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

# 造一个 full 模式的 rep。两者共用同一份 run.log（2 条埋点）与 report.json（2 条链），
# 只差 projection-steps.jsonl 的完整性：
#   make_rep       —— 健康产物：jsonl 与 run.log 一致（含 chain-0 与 chain-1）
#   make_lossy_rep —— 有损产物：jsonl 只剩 chain-1，即 5c2c92ac 之前「构造即截断」的形态
_make_common() {
  local rep="$1"
  mkdir -p "$rep/output"
  echo 0 > "$rep/exit-status"
  cat > "$rep/run.log" <<'LOG'
2026-12-08 10:00:00.000  INFO 1 --- [main] StepFuzzRunner : [projection-step] {"chain_id":"chain-0","vul_name":"CVE-X","step":1,"kind":"PASSTHROUGH","breakpoint":false,"fuzz_skipped":true,"trial_result":true,"upgraded":false,"step_time_ms":20,"llm_calls":0,"complexity":34,"branch":1}
2026-12-08 10:00:01.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}
2026-12-08 10:00:02.000  INFO 1 --- [main] StepFuzzRunner : [projection-step] {"chain_id":"chain-1","vul_name":"CVE-X","step":1,"kind":"UNKNOWN","breakpoint":true,"fuzz_skipped":false,"trial_result":false,"upgraded":false,"step_time_ms":1500,"llm_calls":1,"complexity":36,"branch":1}
LOG
  echo 7 > "$rep/output/llm-calls.txt"
  # report.json 记录 2 条链——这是判定 jsonl 是否残缺的结构参照
  cat > "$rep/output/report.json" <<'JSON'
{"analysisTime":1000,"fuzzTime":2000,"totalSuccessStep":3,
 "fuzzChainList":[
   {"methodCallList":[{},{}],"fuzzResultMap":{"CVE-X":{"successStep":1,"fuzzChainTime":900,"fuzzStepList":[{"consumeTime":10}]}}},
   {"methodCallList":[{},{},{}],"fuzzResultMap":{"CVE-X":{"successStep":2,"fuzzChainTime":1900,"fuzzStepList":[{"consumeTime":10},{"consumeTime":20}]}}}]}
JSON
}

make_rep() {
  _make_common "$1"
  cat > "$1/output/projection-steps.jsonl" <<'JSONL'
{"chain_id":"chain-0","vul_name":"CVE-X","step":1,"kind":"PASSTHROUGH","breakpoint":false,"fuzz_skipped":true,"trial_result":true,"upgraded":false,"step_time_ms":20,"llm_calls":0,"complexity":34,"branch":1}
{"chain_id":"chain-1","vul_name":"CVE-X","step":1,"kind":"UNKNOWN","breakpoint":true,"fuzz_skipped":false,"trial_result":false,"upgraded":false,"step_time_ms":1500,"llm_calls":1,"complexity":36,"branch":1}
JSONL
}

make_lossy_rep() {
  _make_common "$1"
  cat > "$1/output/projection-steps.jsonl" <<'JSONL'
{"chain_id":"chain-1","vul_name":"CVE-X","step":1,"kind":"UNKNOWN","breakpoint":true,"fuzz_skipped":false,"trial_result":false,"upgraded":false,"step_time_ms":1500,"llm_calls":1,"complexity":36,"branch":1}
JSONL
}

echo "== T3: gzip 前后三产物 sha256 逐一相同 =="
make_rep "$WORK/plain/rep1"
python3 "$AGG" --mode-dir "$WORK/plain" --mode full --reps 1 >/dev/null 2>&1
check "plain 聚合成功" "$?" "0"
BEFORE=$(cd "$WORK/plain" && sha256sum steps.csv chains.csv summary.json | awk '{print $1}' | tr '\n' ' ')

gzip "$WORK/plain/rep1/run.log"          # run.log -> run.log.gz
rm -f "$WORK/plain/steps.csv" "$WORK/plain/chains.csv" "$WORK/plain/summary.json"
python3 "$AGG" --mode-dir "$WORK/plain" --mode full --reps 1 >/dev/null 2>&1
check "gzip 后聚合仍成功" "$?" "0"
AFTER=$(cd "$WORK/plain" && sha256sum steps.csv chains.csv summary.json | awk '{print $1}' | tr '\n' ' ')
check "三产物 sha256 与压缩前逐一相同" "$AFTER" "$BEFORE"
has  "$WORK/plain/summary.json" '"log_gpt_answers"' "summary.json 保留 log_gpt_answers 键"
has  "$WORK/plain/steps.csv"    'PASSTHROUGH'       "steps.csv 保留 PASSTHROUGH 行（权威源仍是 run.log.gz）"

echo "== T2-a: 权威源缺失 -> 硬失败 =="
make_lossy_rep "$WORK/nolog/rep1"
rm -f "$WORK/nolog/rep1/run.log"          # 既无 run.log 也无 run.log.gz，但 jsonl 在
python3 "$AGG" --mode-dir "$WORK/nolog" --mode full --reps 1 >"$WORK/nolog.out" 2>"$WORK/nolog.err"
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0，静默回退了）"; fi
cat "$WORK/nolog.err" "$WORK/nolog.out" > "$WORK/nolog.all"
has "$WORK/nolog.all" "权威源缺失" "打印「权威源缺失」"
if [ -f "$WORK/nolog/steps.csv" ]; then bad "硬失败时不应产出 steps.csv"; else ok "硬失败时未产出半成品 CSV"; fi

echo "== T2-b: --allow-jsonl-fallback 可显式回退 =="
make_lossy_rep "$WORK/fb/rep1"
rm -f "$WORK/fb/rep1/run.log"
python3 "$AGG" --mode-dir "$WORK/fb" --mode full --reps 1 --allow-jsonl-fallback >"$WORK/fb.out" 2>"$WORK/fb.err"
check "回退开关下退出码 0" "$?" "0"
cat "$WORK/fb.err" "$WORK/fb.out" > "$WORK/fb.all"
has "$WORK/fb.all" "回退使用 jsonl" "打印原有 NOTE"

echo "== T2-c: mtime 早于 5c2c92ac 的有损 jsonl -> 警示 =="
touch -d "2026-11-21 04:01:32 +0800" "$WORK/fb/rep1/output/projection-steps.jsonl"
rm -f "$WORK/fb/steps.csv" "$WORK/fb/chains.csv" "$WORK/fb/summary.json"
python3 "$AGG" --mode-dir "$WORK/fb" --mode full --reps 1 --allow-jsonl-fallback >"$WORK/old.out" 2>"$WORK/old.err"
cat "$WORK/old.err" "$WORK/old.out" > "$WORK/old.all"
has "$WORK/old.all" "5c2c92ac" "警示含修复 commit 5c2c92ac"
has "$WORK/old.all" "有损"     "警示含有损字样"

echo "== T2-d: mtime 被复制刷新、但结构上残缺 -> 仍须警示 =="
# 这是本测试的关键用例：cp / rsync / git checkout 都会刷新 mtime，
# 只靠 mtime 判定会让警示在数据搬迁后静默失效（12/8 实测踩过）。
make_lossy_rep "$WORK/struct/rep1"
rm -f "$WORK/struct/rep1/run.log"
touch -d "2026-12-08 10:00:00 +0800" "$WORK/struct/rep1/output/projection-steps.jsonl"
python3 "$AGG" --mode-dir "$WORK/struct" --mode full --reps 1 --allow-jsonl-fallback >"$WORK/struct.out" 2>"$WORK/struct.err"
cat "$WORK/struct.err" "$WORK/struct.out" > "$WORK/struct.all"
has "$WORK/struct.all" "有损" "结构判据命中：mtime 新但 jsonl 覆盖链数少于 report.json"

echo "== T2-e: 健康 jsonl（mtime 新且链数一致）不得误报 =="
make_rep "$WORK/new/rep1"
rm -f "$WORK/new/rep1/run.log"
touch -d "2026-12-08 10:00:00 +0800" "$WORK/new/rep1/output/projection-steps.jsonl"
python3 "$AGG" --mode-dir "$WORK/new" --mode full --reps 1 --allow-jsonl-fallback >"$WORK/new.out" 2>"$WORK/new.err"
cat "$WORK/new.err" "$WORK/new.out" > "$WORK/new.all"
nohas "$WORK/new.all" "有损" "健康 jsonl 未被误报有损"

echo "== T2-f: off 模式（无标记、无 jsonl）不得误报 =="
mkdir -p "$WORK/off/rep1/output"
echo 0 > "$WORK/off/rep1/exit-status"
echo "2026-12-08 10:00:01.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}" > "$WORK/off/rep1/run.log"
echo 4 > "$WORK/off/rep1/output/llm-calls.txt"
echo '{"analysisTime":1000,"fuzzTime":2000,"totalSuccessStep":2,"fuzzChainList":[]}' > "$WORK/off/rep1/output/report.json"
python3 "$AGG" --mode-dir "$WORK/off" --mode off --reps 1 >"$WORK/off.out" 2>"$WORK/off.err"
check "off 模式退出码 0" "$?" "0"
cat "$WORK/off.err" "$WORK/off.out" > "$WORK/off.all"
nohas "$WORK/off.all" "权威源缺失" "off 模式未被误报权威源缺失"

echo "== T2-g: 日志存在但无埋点行时，报错不得谎称日志不存在（评审 I4）=="
# 早崩的 rep 会留下一个有内容但没有 [projection-step] 的 run.log。旧版对这种情形也报
# 「run.log 与 run.log.gz 都不存在」，把人引去查一个根本不存在的压缩问题。
make_lossy_rep "$WORK/nomarker/rep1"
echo "2026-12-08 10:00:00.000 ERROR 1 --- [main] crashed before any step" > "$WORK/nomarker/rep1/run.log"
python3 "$AGG" --mode-dir "$WORK/nomarker" --mode full --reps 1 >"$WORK/nm.out" 2>"$WORK/nm.err"
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0）"; fi
cat "$WORK/nm.err" "$WORK/nm.out" > "$WORK/nm.all"
nohas "$WORK/nm.all" "都不存在" "不得谎称 run.log 与 run.log.gz 都不存在"
has "$WORK/nm.all" "无 \[projection-step\]" "如实说明日志里没有埋点行"

echo "== T2-h: 损坏的 run.log.gz -> 明确诊断，不吐 traceback（评审 I4）=="
make_rep "$WORK/badgz/rep1"
rm -f "$WORK/badgz/rep1/run.log"
printf 'this is not a gzip file at all' > "$WORK/badgz/rep1/run.log.gz"
python3 "$AGG" --mode-dir "$WORK/badgz" --mode full --reps 1 >"$WORK/bg.out" 2>"$WORK/bg.err"
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0）"; fi
cat "$WORK/bg.err" "$WORK/bg.out" > "$WORK/bg.all"
nohas "$WORK/bg.all" "Traceback" "不吐 Python traceback"
has "$WORK/bg.all" "run.log.gz" "诊断点名出问题的是 run.log.gz"
has "$WORK/bg.all" "gzip -t" "给出处置办法"

echo "== T2-i: 请求 5 轮只找到 1 轮 -> 非零退出（评审 minor 提级）=="
# 300 轮的批次只跑完 10 轮就聚合，会得到一份看着正常、样本量只有零头的 summary.json。
make_rep "$WORK/partial/rep1"
python3 "$AGG" --mode-dir "$WORK/partial" --mode full --reps 5 >"$WORK/p.out" 2>"$WORK/p.err"
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 rep 时非零退出 (rc=$RC)"; else bad "缺 rep 时非零退出（实际 rc=0，丢了 4/5 轮也无人报警）"; fi
cat "$WORK/p.err" "$WORK/p.out" > "$WORK/p.all"
has "$WORK/p.all" "1/5" "报告实际找到几轮"
python3 "$AGG" --mode-dir "$WORK/partial" --mode full --reps 5 --allow-partial-reps >"$WORK/p2.out" 2>&1
check "显式 --allow-partial-reps 后退出码 0" "$?" "0"

echo "== T2-j: 单遍扫描不得改变口径——gzip 前后 summary 的 log_gpt_answers 一致 =="
# scan_run_log 把「读两遍」改成「读一遍」以省内存（21 MB 日志曾吃到 63 MB RSS）；
# 这条守住改写没有顺带改掉计数口径。
make_rep "$WORK/scan/rep1"
python3 "$AGG" --mode-dir "$WORK/scan" --mode full --reps 1 >/dev/null 2>&1
G1=$(python3 -c 'import json;print(json.load(open("'"$WORK"'/scan/summary.json"))["per_rep"][0]["log_gpt_answers"])')
check "未压缩时 log_gpt_answers = 1" "$G1" "1"
gzip "$WORK/scan/rep1/run.log"
rm -f "$WORK/scan/steps.csv" "$WORK/scan/chains.csv" "$WORK/scan/summary.json"
python3 "$AGG" --mode-dir "$WORK/scan" --mode full --reps 1 >/dev/null 2>&1
G2=$(python3 -c 'import json;print(json.load(open("'"$WORK"'/scan/summary.json"))["per_rep"][0]["log_gpt_answers"])')
check "压缩后 log_gpt_answers 不变" "$G2" "$G1"

echo "== T4: summary.json 必须跨轮聚合 totalTime 与 analysisTime（B3 验收标准 7 的输入）=="
# D4（生产预算对照）的验收要求四项指标各含**均值 ± 标准差**、且 analysisTime **单列**：
# totalTime / analysisTime / fuzzTime / LLM 请求数。而 across_reps 目前只有
# total_success_step / fuzz_time_ms / llm_calls —— analysisTime 只进了 per_rep、
# 从未跨轮聚合，totalTime 更是**根本没被读取**（report.json 里有，聚合器没取）。
# 不改聚合器就只能从 12 份 report.json 手抄，而 PREREG §10 明令 RESULTS.md 的数字
# **不得手抄**（本项目已两次因凭印象写数字出错：B0 的"Tests run 158"、B2 的"559 项断言"）。
#
# 手算参照（样本标准差 n−1）：
#   analysisTime 1000/2000/3000 -> mean 2000, sd 1000
#   fuzzTime     2000/4000/6000 -> mean 4000, sd 2000（既有字段，回归守卫）
#   totalTime    3000/6000/9000 -> mean 6000, sd 3000
set_report_times() {  # set_report_times <rep_dir> <analysisTime> <fuzzTime> <totalTime>
  python3 - "$@" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]) / "output" / "report.json"
d = json.loads(p.read_text())
d["analysisTime"], d["fuzzTime"], d["totalTime"] = (int(x) for x in sys.argv[2:5])
p.write_text(json.dumps(d, ensure_ascii=False))
PY
}
drop_report_key() {  # drop_report_key <rep_dir> <key>
  python3 - "$@" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]) / "output" / "report.json"
d = json.loads(p.read_text())
d.pop(sys.argv[2], None)
p.write_text(json.dumps(d, ensure_ascii=False))
PY
}
# jv <summary.json> <点号路径>；数字段按下标取。缺键时打印 <MISSING> 而不是抛 traceback：
# RED 阶段键本来就不存在，噪声会盖住"失败的到底是哪一条"。
jv() { python3 -c '
import json, sys
cur = json.load(open(sys.argv[1]))
try:
    for k in sys.argv[2].split("."):
        cur = cur[int(k)] if k.lstrip("-").isdigit() else cur[k]
except (KeyError, IndexError, TypeError):
    cur = "<MISSING>"
print(cur)' "$1" "$2"; }

W="$WORK/t4"; mkdir -p "$W"
for i in 1 2 3; do make_rep "$W/rep$i"; done
set_report_times "$W/rep1" 1000 2000 3000
set_report_times "$W/rep2" 2000 4000 6000
set_report_times "$W/rep3" 3000 6000 9000
python3 "$AGG" --mode-dir "$W" --mode full --reps 3 >"$WORK/t4.log" 2>&1
check "T4 聚合退出码 0" "$?" "0"
S="$W/summary.json"
check "  per_rep[0].total_time_ms = 3000（totalTime 被读进来了）" "$(jv "$S" per_rep.0.total_time_ms)" "3000"
check "  per_rep[2].total_time_ms = 9000" "$(jv "$S" per_rep.2.total_time_ms)" "9000"
check "  across_reps.total_time_ms.n = 3" "$(jv "$S" across_reps.total_time_ms.n)" "3"
check "  across_reps.total_time_ms.mean = 6000.0" "$(jv "$S" across_reps.total_time_ms.mean)" "6000.0"
check "  across_reps.total_time_ms.stdev = 3000.0" "$(jv "$S" across_reps.total_time_ms.stdev)" "3000.0"
check "  across_reps.analysis_time_ms.n = 3（此前只在 per_rep 里）" "$(jv "$S" across_reps.analysis_time_ms.n)" "3"
check "  across_reps.analysis_time_ms.mean = 2000.0" "$(jv "$S" across_reps.analysis_time_ms.mean)" "2000.0"
check "  across_reps.analysis_time_ms.stdev = 1000.0" "$(jv "$S" across_reps.analysis_time_ms.stdev)" "1000.0"
# 回归守卫：新增两个块不得动到既有字段。只断言新字段存在是不够的——
# 把 across_reps 整个换成新字典也能让上面全绿。
check "  既有 fuzz_time_ms.mean 仍 = 4000.0" "$(jv "$S" across_reps.fuzz_time_ms.mean)" "4000.0"
check "  既有 total_success_step.n 仍 = 3" "$(jv "$S" across_reps.total_success_step.n)" "3"
check "  既有 llm_calls.mean 仍 = 7.0" "$(jv "$S" across_reps.llm_calls.mean)" "7.0"

# report.json 缺 totalTime（老批次产物）-> 不得崩，该指标 n=0 而不是伪造一个数。
# 这条比"新增字段"更要紧：B2 的 36 个 mode-dir 与 D3 的 15 个都是旧聚合器产出的，
# 重新聚合时若因缺键崩掉，就等于把已入库的证据变成不可再生成的。
W2="$WORK/t4b"; mkdir -p "$W2"; make_rep "$W2/rep1"; drop_report_key "$W2/rep1" totalTime
python3 "$AGG" --mode-dir "$W2" --mode full --reps 1 >"$WORK/t4b.log" 2>&1
check "缺 totalTime 时退出码仍为 0" "$?" "0"
check "  per_rep[0].total_time_ms = None（不是 0）" "$(jv "$W2/summary.json" per_rep.0.total_time_ms)" "None"
check "  across_reps.total_time_ms.n = 0" "$(jv "$W2/summary.json" across_reps.total_time_ms.n)" "0"
check "  across_reps.total_time_ms.mean = None" "$(jv "$W2/summary.json" across_reps.total_time_ms.mean)" "None"
if grep -q 'Traceback' "$WORK/t4b.log"; then bad "  无 Python traceback"; else ok "  无 Python traceback"; fi

echo "== T5: B4 的三个 feedback_* 埋点字段必须真的出现在 steps.csv 里 =="
# 为什么值得单独测：write_csv 用 DictWriter(fieldnames=JSONL_COLUMNS, extrasaction="ignore")，
# 没列进 JSONL_COLUMNS 的键会被**静默丢掉**。StepRecord 里有字段、CSV 里没有列，
# 这种缺失在数据上完全看不出来——只有把列名写进断言才能钉住。
W5="$WORK/t5"; mkdir -p "$W5/rep1/output"
echo 0 > "$W5/rep1/exit-status"
cat > "$W5/rep1/run.log" <<'LOG'
2026-12-17 10:00:00.000  INFO 1 --- [main] StepFuzzRunner : [projection-step] {"chain_id":"chain-0","vul_name":"CVE-X","step":2,"kind":"UNKNOWN","breakpoint":true,"fuzz_skipped":false,"trial_result":false,"upgraded":false,"step_time_ms":900,"llm_calls":4,"complexity":36,"branch":1,"feedback_triggered":true,"feedback_retries":3,"feedback_category":"REACHED_NOT_TRIGGERED"}
2026-12-17 10:00:01.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}
LOG
echo 4 > "$W5/rep1/output/llm-calls.txt"
cat > "$W5/rep1/output/report.json" <<'JSON'
{"analysisTime":100,"fuzzTime":900,"totalTime":1000,"totalSuccessStep":1,
 "fuzzChainList":[{"methodCallList":[{},{},{}],"fuzzResultMap":{"CVE-X":{"successStep":1,"fuzzChainTime":900,"fuzzStepList":[{"consumeTime":10}]}}}]}
JSON
python3 "$AGG" --mode-dir "$W5" --mode full --reps 1 >"$WORK/t5.log" 2>&1
check "带 feedback 字段的 rep 聚合退出码 0" "$?" "0"
for col in feedback_triggered feedback_retries feedback_category; do
  if head -1 "$W5/steps.csv" | tr ',' '\n' | grep -qx "$col"; then
    ok "  steps.csv 表头含 $col"
  else
    bad "  steps.csv 表头含 $col"
  fi
done
check "  feedback_triggered 的值落到了行里" \
  "$(python3 -c "import csv;print(list(csv.DictReader(open('$W5/steps.csv')))[0]['feedback_triggered'])")" "True"
check "  feedback_retries 的值落到了行里" \
  "$(python3 -c "import csv;print(list(csv.DictReader(open('$W5/steps.csv')))[0]['feedback_retries'])")" "3"
check "  feedback_category 的值落到了行里" \
  "$(python3 -c "import csv;print(list(csv.DictReader(open('$W5/steps.csv')))[0]['feedback_category'])")" "REACHED_NOT_TRIGGERED"

# 旧产物（B2 的 36 个 + D3 的 15 个 mode-dir）的埋点行里没有这三个键。
# 重聚合时必须留空而不是崩，否则已入库的证据就变成不可再生成的。
W6="$WORK/t6"; mkdir -p "$W6"; make_rep "$W6/rep1"
python3 "$AGG" --mode-dir "$W6" --mode full --reps 1 >"$WORK/t6.log" 2>&1
check "旧产物重聚合退出码仍为 0" "$?" "0"
if grep -q 'Traceback' "$WORK/t6.log"; then bad "  旧产物重聚合无 traceback"; else ok "  旧产物重聚合无 traceback"; fi
check "  旧产物的 feedback_triggered 留空而非伪造 False" \
  "$(python3 -c "import csv;r=list(csv.DictReader(open('$W6/steps.csv')))[0]['feedback_triggered'];print(repr(r))")" "''"
check "  既有列 llm_calls 未受影响" \
  "$(python3 -c "import csv;print(list(csv.DictReader(open('$W6/steps.csv')))[0]['llm_calls'])")" "0"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
