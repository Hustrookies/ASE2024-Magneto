#!/usr/bin/env bash
# B4 验收测试：make_screen_queue.py 的两个反馈臂（SPEC2 §4 B4 验收第 9 条的前置）。
#
# 为什么这一层值得单独测：消融的可比性完全由队列生成器决定，而它的失效模式在批跑
# 数据上看不见——
#   · `fb-k0` 漏掉 `--feedback-retries 0`：行为不变（默认就是 0），但 rep 的
#     application.properties 不再显式记录 k=0，「这个臂到底跑的什么配置」的溯源链断一环；
#   · 既有臂被误加 `--feedback-retries`：B2/B3 已产出的 off/full 臂 properties 改变，
#     跨阶段可复现性被破坏；
#   · `--tag` 不等于臂名：产物落到 tree/<pair>/full/ 而不是 tree/<pair>/fb-k0/，
#     两个臂互相覆盖，30 rep 只剩 15 rep 的数据，而批次照样报 30/30 ok。
# 最后一条尤其致命：它不报错，只是让两臂的数据混在一个目录里。
#
# 用法：scripts/tests/test_queue_feedback_arms.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MQ="$REPO_ROOT/scripts/make_screen_queue.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 负向断言必须先确认被检文件存在且非空，否则「文件不存在」会让 grep -q 失败、
# 断言空过为绿。阶段 B 已六次栽在这上面。
nohasF(){
  if [ ! -f "$1" ]; then bad "$3（文件 $1 不存在，断言无意义）"
  else
    local n; n=$(grep -c . "$1")
    if [ "$n" -eq 0 ]; then bad "$3（文件 $1 为空，断言无意义）"
    elif grep -qF -e "$2" "$1"; then bad "$3"
    else ok "$3"; fi
  fi
}

HEADER="pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes"

REAL_CLIENT=$(python3 -c "
import csv
for r in csv.DictReader(open('$REPO_ROOT/dataset/dataset_v1.csv')):
    if r['build_status']=='ok': print(r['client_source_path']); break")
REAL_GT=$(python3 -c "
import csv
for r in csv.DictReader(open('$REPO_ROOT/dataset/dataset_v1.csv')):
    if r['build_status']=='ok': print(r['groundtruth_path']); break")
REAL_VULN=$(basename "$REAL_GT")

if [ ! -f "$MQ" ]; then
  bad "make_screen_queue.py 存在"; echo; echo "通过 $PASS / 失败 $FAIL"; exit 1
fi
if [ -n "$REAL_CLIENT" ] && [ -d "$REPO_ROOT/$REAL_CLIENT" ]; then
  ok "真实客户端目录在场（$REAL_CLIENT）"
else
  bad "真实客户端目录在场"; echo; echo "通过 $PASS / 失败 $FAIL"; exit 1
fi

# mkcsv <path> <pair_id>...  —— 每行都复用同一份真实目录，让"目录必须在场"的校验真的走到
mkcsv() {
  local f="$1"; shift
  echo "$HEADER" > "$f"
  local p
  for p in "$@"; do
    echo "$p,repo,mod,$REAL_VULN,g:a,1.0,sig,cls,m,None,false,o,v,m,$REAL_CLIENT,$REAL_GT,ok,stable," >> "$f"
  done
}

RC=0
gen() { python3 "$MQ" "$@" >"$WORK/gen.log" 2>&1; RC=$?; }
# cmdof <queue> <arm> —— 取该臂第一行的命令部分
cmdof() { awk -F'\t' -v a="$2" '$1 ~ ("--" a "--r") {print $2; exit}' "$1"; }
# matrixval <json> <arm> <key> —— 取该臂所有 rep 的某个键的去重值
matrixval() { python3 -c "
import json,sys
m=json.load(open('$1'))['reps']
print('|'.join(sorted({str(r.get('$3','<MISSING>')) for r in m if r['arm']=='$2'})))"; }
matrixcount() { python3 -c "
import json;m=json.load(open('$1'))['reps']
print(sum(1 for r in m if r['arm']=='$2'))"; }

# ── T-FB-1：两个新臂各自带上正确的 --feedback-retries 值 ─────────────────
# fb-k0 的值是 0。用真值判断（if spec[...]）会把它当假而漏掉开关——本项专治这个。
D="$WORK/d2.csv"; SC="$WORK/s2.txt"; Q="$WORK/q2.tsv"; M="$WORK/m2.json"
mkcsv "$D" "pairA__CVE-2020-1" "pairB__CVE-2020-2"
printf 'pairA__CVE-2020-1\npairB__CVE-2020-2\n' > "$SC"
gen --dataset "$D" --screen "$SC" --queue "$Q" --matrix "$M" --arms fb-k0,fb-k3 --reps 2
check "T1 退出码 0" "$RC" "0"
check "T1 fb-k3 命令行含 --feedback-retries 3" "$(cmdof "$Q" fb-k3 | grep -cF -- '--feedback-retries 3')" "1"
check "T1 fb-k0 命令行含 --feedback-retries 0" "$(cmdof "$Q" fb-k0 | grep -cF -- '--feedback-retries 0')" "1"
# 0 不能被写成"缺省不传"：properties 里必须显式有 k=0 这一环
check "T1 fb-k0 命令行确实出现了该开关名"     "$(cmdof "$Q" fb-k0 | grep -cF -- '--feedback-retries')" "1"

# ── T-FB-2：两个新臂都是 full 模式、--tag 等于臂名 ───────────────────────
# tag≠臂名 → 产物落进 tree/<pair>/full/，两臂互相覆盖，批次仍报全绿。
check "T2 fb-k0 --mode full"  "$(cmdof "$Q" fb-k0 | grep -cF -- '--mode full')" "1"
check "T2 fb-k3 --mode full"  "$(cmdof "$Q" fb-k3 | grep -cF -- '--mode full')" "1"
check "T2 fb-k0 --tag fb-k0"  "$(cmdof "$Q" fb-k0 | grep -cF -- '--tag fb-k0')" "1"
check "T2 fb-k3 --tag fb-k3"  "$(cmdof "$Q" fb-k3 | grep -cF -- '--tag fb-k3')" "1"
check "T2 矩阵 mode 全为 full" "$(matrixval "$M" fb-k3 mode)" "full"
check "T2 矩阵 tag 等于臂名"   "$(matrixval "$M" fb-k0 tag)" "fb-k0"

# ── T-FB-3：矩阵每个 rep 都有 feedback_retries 键，且值与臂一致 ──────────
check "T3 fb-k0 的 feedback_retries 全为 0"  "$(matrixval "$M" fb-k0 feedback_retries)" "0"
check "T3 fb-k3 的 feedback_retries 全为 3"  "$(matrixval "$M" fb-k3 feedback_retries)" "3"
check "T3 无 <MISSING>（键必须存在）"         "$(python3 -c "
import json;m=json.load(open('$M'))['reps']
print(sum(1 for r in m if 'feedback_retries' not in r))")" "0"

# ── T-FB-4：既有臂的命令行**不含** --feedback-retries（回归守卫）─────────
Q4="$WORK/q4.tsv"; M4="$WORK/m4.json"
gen --dataset "$D" --screen "$SC" --queue "$Q4" --matrix "$M4" \
    --arms off,full,full-noinject,classify --reps 1
check "T4 退出码 0" "$RC" "0"
nohasF "$Q4" "--feedback-retries" "T4 既有四臂均不含 --feedback-retries"
check "T4 既有臂 feedback_retries 为 None（不是 0，也不是缺键）" \
  "$(matrixval "$M4" off feedback_retries)" "None"
check "T4 full 臂 feedback_retries 为 None" \
  "$(matrixval "$M4" full feedback_retries)" "None"

# ── T-FB-5：MIN_FUZZ_TIME 守卫不被新臂绕过 ──────────────────────────────
Q5="$WORK/q5.tsv"
gen --dataset "$D" --screen "$SC" --queue "$Q5" --matrix "$WORK/m5.json" \
    --arms fb-k0,fb-k3 --reps 1 --fuzz-time 20000
check "T5 短预算被拒绝（非零退出）" "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
# 锚点：必须点名是 --fuzz-time 这条守卫拒绝的。否则"未知臂"或任何别的失败也会让
# 前一条断言空过为绿（阶段 B 已六次栽在这种形态上）。
check "T5 错误信息点名 --fuzz-time 20000" "$(grep -cF -- '--fuzz-time 20000' "$WORK/gen.log")" "1"
check "T5 错误信息点名 60000"       "$(grep -cF '60000' "$WORK/gen.log")" "1"
check "T5 未生成队列文件"           "$([ -f "$Q5" ] && echo exists || echo absent)" "absent"
gen --dataset "$D" --screen "$SC" --queue "$Q5" --matrix "$WORK/m5.json" \
    --arms fb-k0,fb-k3 --reps 1 --fuzz-time 60000
check "T5 60000 被接受"             "$RC" "0"
check "T5 矩阵 fuzz_time=60000"     "$(matrixval "$WORK/m5.json" fb-k3 fuzz_time)" "60000"

# ── T-FB-6：rep_id 格式，且 pair_id 含 __ 时不被误切分（B3 踩过）────────
FIRST=$(head -1 "$Q" | cut -f1)
check "T6 rep_id = <pair_id>--<arm>--r<k>" "$FIRST" "pairA__CVE-2020-1--fb-k0--r1"
check "T6 矩阵 pair_id 保留完整双下划线" \
  "$(python3 -c "
import json;m=json.load(open('$M'))['reps']
print('|'.join(sorted({r['pair_id'] for r in m})))")" "pairA__CVE-2020-1|pairB__CVE-2020-2"
check "T6 mode_dir 用完整 pair_id 与臂名" \
  "$(python3 -c "
import json;m=json.load(open('$M'))['reps']
print(sorted({r['mode_dir'] for r in m})[0])")" "tree/pairA__CVE-2020-1/fb-k0"
# grep -c 在匹配 0 条时退出码为 1，会误触发 `|| echo NOFILE` 把结果拼成 "0\nNOFILE"，
# 所以计数那一段要用 { …; } 包起来并吞掉退出码。
check "T6 rep_id 不含 / （batch_runner 直接拿它当目录名）" \
  "$([ -s "$Q" ] && { cut -f1 "$Q" | grep -c '/' || true; } || echo NOFILE)" "0"

# ── T-FB-7：3 案例 × 2 臂 × 5 轮 = 恰好 30 行 / 30 rep ──────────────────
D7="$WORK/d7.csv"; SC7="$WORK/s7.txt"; Q7="$WORK/q7.tsv"; M7="$WORK/m7.json"
mkcsv "$D7" "OmegaTester__CVE-2020-13973" \
            "RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408" \
            "elasticsearch-maven-plugin__CVE-2018-1002201"
cat > "$SC7" <<'EOF'
OmegaTester__CVE-2020-13973
RuoYi-Vue-Multi-Tenant+multi-tenant-server__CVE-2020-5408
elasticsearch-maven-plugin__CVE-2018-1002201
EOF
gen --dataset "$D7" --screen "$SC7" --queue "$Q7" --matrix "$M7" \
    --arms fb-k0,fb-k3 --reps 5 --first-rep 1 --fuzz-time 60000 --chains 1 --retry 1
check "T7 退出码 0"        "$RC" "0"
check "T7 队列恰好 30 行"  "$(grep -c . "$Q7")" "30"
check "T7 矩阵 fb-k0 恰好 15 rep" "$(matrixcount "$M7" fb-k0)" "15"
check "T7 矩阵 fb-k3 恰好 15 rep" "$(matrixcount "$M7" fb-k3)" "15"
check "T7 design.total_reps=30" \
  "$(python3 -c "import json;print(json.load(open('$M7'))['design']['total_reps'])")" "30"
check "T7 rep_id 无重复"   "$(cut -f1 "$Q7" | sort -u | grep -c .)" "30"
check "T7 chains=1 与 D3/D4 逐参数可比" "$(matrixval "$M7" fb-k3 chains)" "1"

# ── T-FB-8：--feedback-k / --feedback-constraints-max 透传（默认不传）────
nohasF "$Q7" "--feedback-k"               "T8 默认不传 --feedback-k"
nohasF "$Q7" "--feedback-constraints-max" "T8 默认不传 --feedback-constraints-max"
Q8="$WORK/q8.tsv"
gen --dataset "$D7" --screen "$SC7" --queue "$Q8" --matrix "$WORK/m8.json" \
    --arms fb-k3 --reps 1 --fuzz-time 60000 --chains 1 --feedback-k 5 --feedback-constraints-max 2
check "T8 退出码 0"                        "$RC" "0"
check "T8 --feedback-k 5 透传"             "$(cmdof "$Q8" fb-k3 | grep -cF -- '--feedback-k 5')" "1"
check "T8 --feedback-constraints-max 2 透传" "$(cmdof "$Q8" fb-k3 | grep -cF -- '--feedback-constraints-max 2')" "1"
check "T8 矩阵记录 feedback_k"             "$(matrixval "$WORK/m8.json" fb-k3 feedback_k)" "5"
check "T8 矩阵记录 feedback_constraints_max" "$(matrixval "$WORK/m8.json" fb-k3 feedback_constraints_max)" "2"
# 非法值必须在生成期挡下，不能让批跑跑到一半才发现
gen --dataset "$D7" --screen "$SC7" --queue "$WORK/q9.tsv" --matrix "$WORK/m9.json" \
    --arms fb-k3 --reps 1 --feedback-k 0
check "T8 --feedback-k 0 被拒绝（须 ≥1）"  "$([ "$RC" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
# 锚点：argparse 对未知选项也返回非零（实测 exit 2），只断言退出码的话，
# 这条在实现之前就因为"选项不存在"而空过为绿。必须点名是这个选项的取值校验。
check "T8 错误信息点名 --feedback-k"        "$(grep -cF -- '--feedback-k' "$WORK/gen.log")" "1"
check "T8 错误信息不是 argparse 的未知选项" "$(grep -ciF 'unrecognized arguments' "$WORK/gen.log")" "0"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
