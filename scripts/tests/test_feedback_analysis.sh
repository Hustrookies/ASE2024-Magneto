#!/usr/bin/env bash
# B4 验收测试：feedback_analysis.py —— 消融分析与**措辞闸门**（SPEC2 §4 B4 验收第 9/10 条）。
#
# 为什么措辞闸门值得单独一层测试：验收第 10 条规定「触发=0 → 只能写『机制未生效』；
# 翻转=0 且触发>0 → 才可写『阴性』」。这两句的区别是"没跑起来"与"跑了但没用"，
# 而在数据上两者的表现都是"没有翻转"。人写报告时极易把前者写成后者——那会把一个
# 接线缺陷汇报成一个科学结论。所以判定句由工具的 verdict() 单点产出，本测试钉死它。
#
# 三条已付学费的纪律（B3 的 test_budget_analysis.sh 同款）：
#   · 致命前置条件：被测脚本不存在时立刻 exit 1，否则所有"期望非零退出"的用例
#     都因为 python3 打不开文件而空过为绿。
#   · 行级负向断言：判定句的负向断言用 verdict_line 把范围限定在判定行，
#     因为免责注记会**引用**被禁止的措辞（B3 第五次空过事故）。
#   · 独立 oracle：触发数/翻转数/均值用纯 bash+awk 重算，不复用被测代码。
#
# 用法：scripts/tests/test_feedback_analysis.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FA="$REPO_ROOT/scripts/feedback_analysis.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 负向断言必须先确认文件存在且非空，否则"文件不存在"会让 grep 失败、断言空过为绿
nohas(){
  if [ ! -f "$1" ];   then bad "$3（文件 $1 不存在，断言无意义）"
  elif [ ! -s "$1" ]; then bad "$3（文件 $1 为空，断言无意义）"
  elif grep -qF -e "$2" "$1"; then bad "$3"
  else ok "$3"; fi
}
has(){
  if [ ! -f "$1" ];   then bad "$3（文件 $1 不存在）"
  elif grep -qF -e "$2" "$1"; then ok "$3"
  else bad "$3"; fi
}
# 判定句专用：把负向断言限定在 **判定：** 那一行，避免免责注记里引用被禁措辞而误报
vnohas(){
  local line; line="$(grep -F '**判定：**' "$1" 2>/dev/null)"
  if [ -z "$line" ]; then bad "$3（$1 里没有判定行，断言无意义）"
  elif printf '%s' "$line" | grep -qF -e "$2"; then bad "$3（判定行: $line）"
  else ok "$3"; fi
}
vhas(){
  local line; line="$(grep -F '**判定：**' "$1" 2>/dev/null)"
  if [ -z "$line" ]; then bad "$3（$1 里没有判定行）"
  elif printf '%s' "$line" | grep -qF -e "$2"; then ok "$3"
  else bad "$3（判定行: $line）"; fi
}

if [ ! -f "$FA" ]; then
  bad "feedback_analysis.py 存在"
  echo; echo "通过 $PASS / 失败 $FAIL"
  echo "（被测脚本不存在，后续断言全部无意义，直接终止）"; exit 1
fi

# ── fixture 构造 ─────────────────────────────────────────────────────────
# mkarm <evidence> <pair> <arm> <nreps> <chain_len> <success_step> <llm> <fbllm>
mkarm() {
  local ev="$1" pair="$2" arm="$3" n="$4" clen="$5" ss="$6" llm="$7" fb="$8"
  local ad="$ev/tree/$pair/$arm"; mkdir -p "$ad"
  { echo "mode,rep,chain_index,chain_sig,vul_name,chain_len,success_step,fuzz_chain_time_ms"
    local k; for k in $(seq 1 "$n"); do echo "$arm,$k,0,sig,$pair,$clen,$ss,30000"; done
  } > "$ad/chains.csv"
  python3 - "$ad/summary.json" "$arm" "$n" <<'PY'
import json,sys
p,arm,n=sys.argv[1],sys.argv[2],int(sys.argv[3])
json.dump({"mode":arm,"reps_requested":n,"reps_completed":n,
           "per_rep":[{"rep":k,"exit_status":0,"llm_calls":1,"total_success_step":1}
                      for k in range(1,n+1)]}, open(p,"w",encoding="utf-8"))
PY
  local k
  for k in $(seq 1 "$n"); do
    mkdir -p "$ad/rep$k/output"
    echo "$llm" > "$ad/rep$k/output/llm-calls.txt"
    echo "$fb"  > "$ad/rep$k/output/feedback-llm-calls.txt"
    printf '0\n0\n' > "$ad/rep$k/output/feedback-cache-hits.txt"
  done
}
# mktrig <arm_dir> <rep> <n_lines> <category> <n_flipped>
mktrig() {
  local ad="$1" rep="$2" n="$3" cat="$4" nf="$5"
  # 必须分两条 local：同一条里 `local a=… f="$a/…"` 引用正在声明的变量，set -u 下会炸
  local f="$ad/rep$rep/output/feedback-trigger-count.txt"
  : > "$f"
  local i
  for i in $(seq 1 "$n"); do
    local flipped=false; [ "$i" -le "$nf" ] && flipped=true
    printf 'CASE\t2\t%s\t3\t%s\n' "$cat" "$flipped" >> "$f"
  done
}
# setfb <arm_dir> <value> <rep>...  —— 覆盖指定 rep 的 feedback-llm-calls.txt
# 用于构造「该 rep 闭环没启动」的合法证据：既无反馈请求、也无触发文件。
setfb() {
  local ad="$1" v="$2"; shift 2
  local k
  for k in "$@"; do echo "$v" > "$ad/rep$k/output/feedback-llm-calls.txt"; done
}
# mkmatrix <evidence.json> <pairs...>  —— 两臂 feedback_retries 0 / 3
mkmatrix() {
  local out="$1"; shift
  python3 - "$out" "$@" <<'PY'
import json,sys
out=sys.argv[1]; pairs=sys.argv[2:]
reps=[]
for p in pairs:
    for arm,k in (("fb-k0",0),("fb-k3",3)):
        for r in range(1,6):
            reps.append({"rep_id":f"{p}--{arm}--r{r}","pair_id":p,"arm":arm,
                         "feedback_retries":k,"fuzz_time":60000,"rep":r})
json.dump({"experiment":"dec-feedback","design":{"total_reps":len(reps)},
           "reps":reps}, open(out,"w",encoding="utf-8"))
PY
}

RC=0
run_fa() { python3 "$FA" "$@" >"$WORK/fa.log" 2>&1; RC=$?; }

P1="caseA__CVE-1"; P2="caseB__CVE-2"; P3="caseC__CVE-3"

# ══ 组 1：措辞闸门（验收第 10 条，最高优先级）══════════════════════════
# 1a. 触发=0 → 必须"机制未生效"，禁止"阴性"
# fixture 要表示的是「闭环从未启动」：k=3 臂一次反馈请求都没发、也没有触发文件。
# （若把 feedback-llm-calls 写成 >0 却无触发文件，那是自相矛盾的证据，属于组 4f 的硬失败，
#   不是"机制未生效"——两者在真实批次里的成因完全不同，不能混用一个 fixture。）
EV="$WORK/ev-zero"; mkdir -p "$EV"
mkmatrix "$EV.json" "$P1"
mkarm "$EV" "$P1" fb-k0 5 5 1 1 0
mkarm "$EV" "$P1" fb-k3 5 5 1 1 0
run_fa --evidence "$EV" --matrix "$EV.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV/feedback.json" --md "$EV/feedback.md"
check "1a 退出码 0" "$RC" "0"
vhas   "$EV/feedback.md" "机制未生效" "1a 判定行含「机制未生效」"
vnohas "$EV/feedback.md" "阴性"       "1a 判定行不含「阴性」"

# 1b. 触发>0 且翻转=0 → 必须"阴性"，禁止"机制未生效"
EV="$WORK/ev-neg"; mkdir -p "$EV"
mkmatrix "$EV.json" "$P1"
mkarm "$EV" "$P1" fb-k0 5 5 1 1 0
mkarm "$EV" "$P1" fb-k3 5 5 1 1 3
for k in 1 2 3 4 5; do mktrig "$EV/tree/$P1/fb-k3" "$k" 2 TARGET_UNREACHED 0; done
run_fa --evidence "$EV" --matrix "$EV.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV/feedback.json" --md "$EV/feedback.md"
check "1b 退出码 0" "$RC" "0"
vhas   "$EV/feedback.md" "阴性"       "1b 判定行含「阴性」"
vnohas "$EV/feedback.md" "机制未生效" "1b 判定行不含「机制未生效」"

# 1c. 触发>0 且翻转>0 → 报翻转数，两个禁用措辞都不出现
EV="$WORK/ev-flip"; mkdir -p "$EV"
mkmatrix "$EV.json" "$P1"
mkarm "$EV" "$P1" fb-k0 5 5 1 1 0
mkarm "$EV" "$P1" fb-k3 5 5 1 1 3
for k in 1 2 3 4 5; do mktrig "$EV/tree/$P1/fb-k3" "$k" 2 TARGET_UNREACHED 1; done
run_fa --evidence "$EV" --matrix "$EV.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV/feedback.json" --md "$EV/feedback.md"
check "1c 退出码 0" "$RC" "0"
vnohas "$EV/feedback.md" "机制未生效" "1c 判定行不含「机制未生效」"
vnohas "$EV/feedback.md" "阴性"       "1c 判定行不含「阴性」"
# 5 rep × 1 翻转 = 5 次翻转，5 rep × 2 触发 = 10 次触发
vhas   "$EV/feedback.md" "5"          "1c 判定行含翻转数 5"
check "1c JSON flips=5"  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['flips'])")" "5"
check "1c JSON triggers=10" "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['triggers'])")" "10"

# 1d. 三种 fixture 都不得出现方向性措辞（无播种 → 不构成配对检验）
for d in ev-zero ev-neg ev-flip; do
  for w in "显著优于" "显著劣于" "显著提升" "显著下降"; do
    nohas "$WORK/$d/feedback.md" "$w" "1d $d 不含「$w」"
  done
done
# 正向对照：免责注记必须在场，否则上面 12 条会因为文件几乎为空而集体空过
has "$WORK/ev-flip/feedback.md" "p 值" "1d 免责注记在场（提到不出 p 值）"
has "$WORK/ev-flip/feedback.md" "缓存命中" "1d 缓存命中披露在场"

# ══ 组 2：计数与按类别分布 ═════════════════════════════════════════════
EV="$WORK/ev-count"; mkdir -p "$EV"
mkmatrix "$EV.json" "$P1" "$P2"
mkarm "$EV" "$P1" fb-k0 5 5 4 2 0
mkarm "$EV" "$P1" fb-k3 5 5 4 2 3
mkarm "$EV" "$P2" fb-k0 5 4 3 2 0
mkarm "$EV" "$P2" fb-k3 5 4 3 2 3
# caseA: rep1 有 3 行（1 翻转），rep2 有 2 行（0 翻转），rep3-5 闭环未启动（0 请求、无触发文件）
mktrig "$EV/tree/$P1/fb-k3" 1 3 TARGET_UNREACHED 1
mktrig "$EV/tree/$P1/fb-k3" 2 2 RUNTIME_EXCEPTION 0
setfb "$EV/tree/$P1/fb-k3" 0 3 4 5
# caseB: rep1 有 4 行（2 翻转），rep2-5 闭环未启动
mktrig "$EV/tree/$P2/fb-k3" 1 4 TIMEOUT 2
setfb "$EV/tree/$P2/fb-k3" 0 2 3 4 5
run_fa --evidence "$EV" --matrix "$EV.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 2 \
       --out "$EV/feedback.json" --md "$EV/feedback.md"
check "2 退出码 0" "$RC" "0"
# 独立 oracle：用 shell 直接数行，不经被测代码
ORACLE_TRIG=$(cat "$EV"/tree/*/*/rep*/output/feedback-trigger-count.txt 2>/dev/null | grep -c .)
ORACLE_FLIP=$(awk -F'\t' '$5=="true"' "$EV"/tree/*/*/rep*/output/feedback-trigger-count.txt 2>/dev/null | grep -c .)
check "2 触发数 == 独立 oracle（9）" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['triggers'])")" "$ORACLE_TRIG"
check "2 oracle 触发数确为 9" "$ORACLE_TRIG" "9"
check "2 翻转数 == 独立 oracle（3）" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['flips'])")" "$ORACLE_FLIP"
check "2 oracle 翻转数确为 3（不是 9）" "$ORACLE_FLIP" "3"
# 按类别分布必须列全 5 类，未观测到的显式为 0（缺失 key 会让"没观测到"与"没统计"无法区分）
check "2 类别分布列全 5 类" \
  "$(python3 -c "import json;d=json.load(open('$EV/feedback.json'))['totals']['by_category'];print(len(d))")" "5"
check "2 COMPILE_ERROR 显式为 0（未观测到）" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['by_category']['COMPILE_ERROR'])")" "0"
check "2 REACHED_NOT_TRIGGERED 显式为 0" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['by_category']['REACHED_NOT_TRIGGERED'])")" "0"
check "2 TARGET_UNREACHED=3" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['by_category']['TARGET_UNREACHED'])")" "3"
check "2 RUNTIME_EXCEPTION=2" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['by_category']['RUNTIME_EXCEPTION'])")" "2"
check "2 TIMEOUT=4" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['totals']['by_category']['TIMEOUT'])")" "4"
has "$EV/feedback.md" "COMPILE_ERROR" "2 md 里出现全部 5 类（抽查 COMPILE_ERROR）"
has "$EV/feedback.md" "REACHED_NOT_TRIGGERED" "2 md 里出现 REACHED_NOT_TRIGGERED"

# ══ 组 3：LLM 三项对比（验收第 9 条第③项）══════════════════════════════
# 关键：两臂对比必须用 llm-calls.txt（已剔除反馈调用），**不是** llm+feedback 之和。
# 用**整数总量**判别，比浮点均值更能区分两种实现：fixture 里两臂每 rep 的 llm-calls 都是 2、
# 各 10 个 rep，故两臂总量都必须是 20；fb-k3 另有 9 次反馈请求单列。
# 若实现误用求和，fb-k3 的总量会变成 29 —— 断言立刻分辨得出来。
ORACLE_LLM_K0=$(awk '{s+=$1} END{print s}' "$EV"/tree/*/fb-k0/rep*/output/llm-calls.txt)
ORACLE_LLM_K3=$(awk '{s+=$1} END{print s}' "$EV"/tree/*/fb-k3/rep*/output/llm-calls.txt)
ORACLE_FB_K3=$(awk '{s+=$1} END{print s}' "$EV"/tree/*/fb-k3/rep*/output/feedback-llm-calls.txt)
check "3 独立 oracle：k=0 臂 llm 总量=20"  "$ORACLE_LLM_K0" "20"
check "3 独立 oracle：k=3 臂 llm 总量=20"  "$ORACLE_LLM_K3" "20"
check "3 独立 oracle：k=3 臂反馈 llm 总量=9" "$ORACLE_FB_K3" "9"
check "3 k=0 臂 llm_calls 均值=2.0" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['llm_comparison']['fb-k0']['mean_llm_calls'])")" "2.0"
check "3 k=3 臂 llm_calls 总量与 oracle 一致（**未**把反馈调用算进来）" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['llm_comparison']['fb-k3']['total_llm_calls'])")" "$ORACLE_LLM_K3"
check "3 k=3 臂 feedback_llm_calls 总量与 oracle 一致（单列）" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['llm_comparison']['fb-k3']['total_feedback_llm_calls'])")" "$ORACLE_FB_K3"
check "3 k=0 臂 feedback_llm_calls 总量=0" \
  "$(python3 -c "import json;print(json.load(open('$EV/feedback.json'))['llm_comparison']['fb-k0']['total_feedback_llm_calls'])")" "0"
check "3 两臂剔除反馈后总量相等（差值 0）" \
  "$(python3 -c "
import json;c=json.load(open('$EV/feedback.json'))['llm_comparison']
print(c['fb-k3']['total_llm_calls']-c['fb-k0']['total_llm_calls'])")" "0"
check "3 缓存命中单列存在" \
  "$(python3 -c "import json;print('mean_cache_hits' in json.load(open('$EV/feedback.json'))['llm_comparison']['fb-k3'])")" "True"

# ══ 组 4：硬失败 ═══════════════════════════════════════════════════════
# 4a. 臂数 1 → 非零退出且点名
EV4="$WORK/ev-arms1"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4a 单臂非零退出"  "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4a 点名臂数问题"  "$([ "$(grep -c '臂' "$WORK/fa.log")" -ge 1 ] && echo yes || echo no)" "yes"
check "4a 未产出 json"   "$([ -f "$EV4/f.json" ] && echo exists || echo absent)" "absent"
check "4a 未产出 md"     "$([ -f "$EV4/f.md" ] && echo exists || echo absent)" "absent"
# 4b. 臂数 3
EV4="$WORK/ev-arms3"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3; mkarm "$EV4" "$P1" off 5 5 1 1 0
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3,off --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4b 三臂非零退出"  "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4b 未产出文件"    "$([ -f "$EV4/f.json" ] && echo exists || echo absent)" "absent"
# 4c. 某臂缺 summary.json → 非零退出且点名该路径
EV4="$WORK/ev-nosum"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3
rm -f "$EV4/tree/$P1/fb-k3/summary.json"
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4c 缺 summary.json 非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4c 点名缺失路径"  "$(grep -cF "$P1/fb-k3/summary.json" "$WORK/fa.log")" "1"
# 4d. n=4 而 --reps 5 → 非零退出（不静默用 n=4 出统计）
EV4="$WORK/ev-n4"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 4 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 4 5 1 1 3
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4d n=4 vs --reps 5 非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4d 未产出文件"    "$([ -f "$EV4/f.json" ] && echo exists || echo absent)" "absent"
# 4e. 案例数与 --expect-cases 不符
EV4="$WORK/ev-cases"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 3 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4e 案例数不符非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
# 4f. fb-k3 臂（矩阵 feedback_retries>0）某 rep 缺触发文件 → 硬失败并点名该 rep
EV4="$WORK/ev-notrig"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3
mktrig "$EV4/tree/$P1/fb-k3" 1 2 TARGET_UNREACHED 0
rm -f "$EV4/tree/$P1/fb-k3/rep2/output/feedback-trigger-count.txt"
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4f k>0 臂缺触发文件非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4f 点名该 rep 路径" "$(grep -cF "fb-k3/rep2" "$WORK/fa.log")" "1"
# 4g. 触发文件里列数≠5 的坏行必须被报出，不能静默丢
EV4="$WORK/ev-badline"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3
for k in 1 2 3 4 5; do mktrig "$EV4/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
printf 'BROKEN\tLINE\n' >> "$EV4/tree/$P1/fb-k3/rep1/output/feedback-trigger-count.txt"
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4g 坏行不导致崩溃" "$([ "$RC" -eq 0 ] || [ "$RC" -eq 1 ] && echo handled || echo crashed)" "handled"
if [ "$RC" -eq 0 ]; then
  check "4g 坏行被计数并报出" \
    "$(python3 -c "import json;print(json.load(open('$EV4/f.json'))['totals']['malformed_trigger_lines'])")" "1"
else
  check "4g 硬失败时点名坏行" "$([ "$(grep -c 'BROKEN' "$WORK/fa.log")" -ge 1 ] && echo yes || echo no)" "yes"
fi
# 4h. k=0 臂却出现反馈请求 → FeedbackGate 漏了，必须硬失败并点名
#     （验收第 5 条被破坏、且 B2/B3 的基线可比性被污染；Task 10 的 M4 变异钉的就是这条门控）
EV4="$WORK/ev-leak"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 2 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 2 3
echo "7" > "$EV4/tree/$P1/fb-k0/rep3/output/feedback-llm-calls.txt"
for k in 1 2 3 4 5; do mktrig "$EV4/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4h k=0 臂漏出反馈请求 → 非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4h 点名准入门"      "$(grep -cF 'FeedbackGate' "$WORK/fa.log")" "1"
# 该 rep 会同时触发两条问题（有反馈请求却无触发文件 + k=0 臂漏出反馈请求），都被如实报出，
# 故用 ≥1 而不是 ==1
check "4h 点名出事的 rep"  "$([ "$(grep -cF 'fb-k0/rep3' "$WORK/fa.log")" -ge 1 ] && echo yes || echo no)" "yes"
check "4h 未产出文件"      "$([ -f "$EV4/f.json" ] && echo exists || echo absent)" "absent"
# 4i. 有触发记录但该 rep 零真实反馈请求（全部命中缓存）→ **不得**报错
#     这是合法的缓存行为；报错会让一次正常命中变成整批失败
EV4="$WORK/ev-cachehit"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 1 1 0; mkarm "$EV4" "$P1" fb-k3 5 5 1 3 3
for k in 1 2 3 4 5; do mktrig "$EV4/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
echo "0" > "$EV4/tree/$P1/fb-k3/rep2/output/feedback-llm-calls.txt"
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 \
       --out "$EV4/f.json" --md "$EV4/f.md"
check "4i 全缓存命中的 rep 不导致失败" "$RC" "0"
check "4i 触发数仍为 5"  "$(python3 -c "import json;print(json.load(open('$EV4/f.json'))['totals']['triggers'])")" "5"
check "4i 该情形被单列披露" \
  "$(python3 -c "
import json;c=json.load(open('$EV4/f.json'))['cells']
print(sum(x['triggers_without_requests'] for x in c))")" "1"

# 4j. --arms 顺序颠倒（treat 在前）必须被拒绝，否则不劣化判定的方向会**静默反过来**
#     fixture 刻意造成：正确顺序判「劣化」，颠倒顺序判「不劣化」——差一个参数就是相反的结论。
EV4="$WORK/ev-armsorder"; mkdir -p "$EV4"
mkmatrix "$EV4.json" "$P1"
mkarm "$EV4" "$P1" fb-k0 5 5 4 1 0     # ss=4 == chain_len-1 → 5/5 走通
mkarm "$EV4" "$P1" fb-k3 5 5 1 1 3     # ss=1 → 0/5 走通
for k in 1 2 3 4 5; do mktrig "$EV4/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV4/ok.json" --md "$EV4/ok.md"
check "4j 正确顺序判劣化" \
  "$(python3 -c "import json;print(json.load(open('$EV4/ok.json'))['non_degradation']['verdict'])")" "劣化"
run_fa --evidence "$EV4" --matrix "$EV4.json" --arms fb-k3,fb-k0 --reps 5 --expect-cases 1 \
       --out "$EV4/inv.json" --md "$EV4/inv.md"
check "4j 臂顺序颠倒 → 非零退出" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "4j 错误信息点名基线臂"  "$([ "$(grep -cF '基线' "$WORK/fa.log")" -ge 1 ] && echo yes || echo no)" "yes"
check "4j 未产出被反向的 json" "$([ -f "$EV4/inv.json" ] && echo exists || echo absent)" "absent"

# ══ 组 5：不劣化判据（三态，且不得出 p 值/置信区间）════════════════════
# 5a. 两臂走通比例相同 → 不劣化
check "5a 走通比例相等时判不劣化" \
  "$(python3 -c "import json;print(json.load(open('$WORK/ev-count/feedback.json'))['non_degradation']['verdict'])")" "不劣化"
# 5b. k=3 走通比例低于 k=0 → 劣化
EV5="$WORK/ev-degrade"; mkdir -p "$EV5"
mkmatrix "$EV5.json" "$P1"
mkarm "$EV5" "$P1" fb-k0 5 5 4 1 0     # success_step=4 == chain_len-1 → 全部走通
mkarm "$EV5" "$P1" fb-k3 5 5 1 1 3     # success_step=1 → 全部未走通
for k in 1 2 3 4 5; do mktrig "$EV5/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
run_fa --evidence "$EV5" --matrix "$EV5.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV5/feedback.json" --md "$EV5/feedback.md"
check "5b 退出码 0" "$RC" "0"
check "5b 走通比例下降时判劣化" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['verdict'])")" "劣化"
check "5b k=0 走通 5/5" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['cells'][0]['fb-k0']['walked'])")" "5"
check "5b k=3 走通 0/5" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['cells'][0]['fb-k3']['walked'])")" "0"
# 5c. 某案例缺 chains.csv（summary.json 在场但链级数据不可得）→ 无法判定，且点名该案例
#     这是三态里唯一"证据不足"的出口：它不硬失败（否则一个案例的链级缺失会让整份报告
#     无法产出），但也不许退化成"不劣化"——那正是把缺证据当成好结果。
EV5="$WORK/ev-unknown"; mkdir -p "$EV5"
mkmatrix "$EV5.json" "$P1" "$P2"
mkarm "$EV5" "$P1" fb-k0 5 5 4 1 0; mkarm "$EV5" "$P1" fb-k3 5 5 4 1 3
mkarm "$EV5" "$P2" fb-k0 5 5 4 1 0; mkarm "$EV5" "$P2" fb-k3 5 5 4 1 3
for k in 1 2 3 4 5; do mktrig "$EV5/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0
                       mktrig "$EV5/tree/$P2/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
rm -f "$EV5/tree/$P2/fb-k3/chains.csv"
run_fa --evidence "$EV5" --matrix "$EV5.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 2 \
       --out "$EV5/feedback.json" --md "$EV5/feedback.md"
check "5c 退出码 0" "$RC" "0"
check "5c 判无法判定" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['verdict'])")" "无法判定"
check "5c 点名证据不足的案例（JSON incomplete 恰为 caseB）" \
  "$(python3 -c "import json;print(','.join(json.load(open('$EV5/feedback.json'))['non_degradation']['incomplete']))")" "$P2"
check "5c md 里也提到了该案例" "$([ "$(grep -cF "$P2" "$EV5/feedback.md")" -ge 1 ] && echo yes || echo no)" "yes"
check "5c 未退化成不劣化" \
  "$([ "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['verdict'])")" = "不劣化" ] && echo degraded || echo ok)" "ok"
# 5d. 不得输出 p 值或置信区间
nohas "$EV5/feedback.md" "p=" "5d md 不含 p= 形式的 p 值"
nohas "$EV5/feedback.md" "置信区间 [" "5d md 不含置信区间数值"
check "5d JSON 里没有 p 值/区间键" \
  "$(grep -c 'p_value\|confidence_interval\|ci_low\|ci_high' "$EV5/feedback.json")" "0"

# 5e. 走通比例两臂都是 0（判据失去判别力）但 success_step 深度下降 → 必须判**劣化**
#     真实批次正是这个形态：三个案例没有任何一条链走通，只比走通比例的话
#     "不劣化"就成了空转结论——它没错，却不携带任何信息，而深度的退化会被完全掩盖。
EV5="$WORK/ev-depth-worse"; mkdir -p "$EV5"
mkmatrix "$EV5.json" "$P1"
mkarm "$EV5" "$P1" fb-k0 5 4 2 1 0     # chain_len=4, ss=2 → 未走通（需 3），深度均值 2.0
mkarm "$EV5" "$P1" fb-k3 5 4 1 1 3     # chain_len=4, ss=1 → 未走通，深度均值 1.0
for k in 1 2 3 4 5; do mktrig "$EV5/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
run_fa --evidence "$EV5" --matrix "$EV5.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV5/feedback.json" --md "$EV5/feedback.md"
check "5e 退出码 0" "$RC" "0"
check "5e 两臂走通比例都是 0" \
  "$(python3 -c "
import json;c=json.load(open('$EV5/feedback.json'))['non_degradation']['cells'][0]
print(c['fb-k0']['walk_fraction'], c['fb-k3']['walk_fraction'])")" "0.0 0.0"
check "5e 走通判据失去判别力被标出" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['walk_degenerate'])")" "True"
check "5e 深度下降 → 判劣化（不因走通相等而放过）" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['verdict'])")" "劣化"

# 5f. 走通比例两臂都是 0 但深度上升 → 不劣化，且必须披露"走通判据无判别力、结论只靠深度"
EV5="$WORK/ev-depth-better"; mkdir -p "$EV5"
mkmatrix "$EV5.json" "$P1"
mkarm "$EV5" "$P1" fb-k0 5 4 1 1 0
mkarm "$EV5" "$P1" fb-k3 5 4 2 1 3
for k in 1 2 3 4 5; do mktrig "$EV5/tree/$P1/fb-k3" "$k" 1 TARGET_UNREACHED 0; done
run_fa --evidence "$EV5" --matrix "$EV5.json" --arms fb-k0,fb-k3 --reps 5 --expect-cases 1 \
       --out "$EV5/feedback.json" --md "$EV5/feedback.md"
check "5f 退出码 0" "$RC" "0"
check "5f 深度上升 → 不劣化" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['verdict'])")" "不劣化"
check "5f 仍标出走通判据无判别力" \
  "$(python3 -c "import json;print(json.load(open('$EV5/feedback.json'))['non_degradation']['walk_degenerate'])")" "True"
# 正向对照：md 必须把这件事说出来，否则读者会把"不劣化"当成走通率的结论
has "$EV5/feedback.md" "判别力" "5f md 披露了走通判据无判别力"
check "5f 深度均值两臂可读且不等" \
  "$(python3 -c "
import json;c=json.load(open('$EV5/feedback.json'))['non_degradation']['cells'][0]
print(c['fb-k0']['mean_success_step'], c['fb-k3']['mean_success_step'])")" "1.0 2.0"

# 5g. 走通比例确有判别力时（至少一臂 >0），walk_degenerate 必须为 False
#     否则这个标志会退化成恒真，5e/5f 的披露也就失去意义
check "5g 有走通时 walk_degenerate=False" \
  "$(python3 -c "import json;print(json.load(open('$WORK/ev-degrade/feedback.json'))['non_degradation']['walk_degenerate'])")" "False"

# ══ 组 6：结构断言（Task 10 Step 6 移交本文件常驻）═════════════════════
FB="$REPO_ROOT/Magneto/magneto-engine/src/main/java/com/magneto/feedback"
if [ ! -d "$FB" ]; then
  bad "6 com.magneto.feedback 目录存在"
else
  NJ=$(find "$FB" -name '*.java' | wc -l)
  # 先断言下限，否则"目录里没文件"会让下面的 grep 空过为绿
  if [ "$NJ" -ge 6 ]; then ok "6 feedback 包 ≥6 个 .java（实得 $NJ）"
  else bad "6 feedback 包 ≥6 个 .java（实得 $NJ，后续结构断言无意义）"; fi
  # 只增不剪：不得出现支持度/剪枝/淘汰/置信度概念（验收第 2 条字面要求）
  if grep -rnE "support|prune|evict|confidence" "$FB" --include='*.java' >/dev/null 2>&1; then
    bad "6 feedback 包无 support|prune|evict|confidence"
    grep -rnE "support|prune|evict|confidence" "$FB" --include='*.java' | head -3
  else
    ok "6 feedback 包无 support|prune|evict|confidence"
  fi
  # 不得有第二套成功判据（验收第 4 条）。排除 javadoc/注释行：有三处注释正当地提到该谓词名。
  HITS=$(grep -rnE "ValidateResult|validateInvokeResult|isSuccess" "$FB" --include='*.java' 2>/dev/null \
         | grep -vE ':[0-9]+: *(\*|//|/\*)' | grep -c . || true)
  check "6 feedback 包代码行无第二套成功判据" "$HITS" "0"
fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
