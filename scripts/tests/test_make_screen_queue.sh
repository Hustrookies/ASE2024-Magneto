#!/usr/bin/env bash
# B2 验收测试：make_screen_queue.py —— 生成广度筛的 108-rep 参数矩阵与批跑队列。
#
# 对应 SPEC2.md §4 B2 验收标准：
#   - 矩阵中 108 个 rep 的 fuzz_time 全部为 60000，**无一继承脚本默认 20000**
#   - 全批 run.log 中 `WARNING: --fuzz-time` 出现次数 = 0
#   - screen18.txt 的对全部 ok∧stable
#
# 这两条是同一个缺陷的两种表现：run_projection_experiment.sh 的 FUZZ_TIME 默认 20000，
# 而 11 月的 p≈0.55 有一半就废在这个被工具自己判定"不具判别力"的预算上（§5.4）。
# 所以本脚本不仅默认写 60000，还**拒绝**任何低于 60000 的值——让那条告警在结构上不可能出现。
#
# 用法：scripts/tests/test_make_screen_queue.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MQ="$REPO_ROOT/scripts/make_screen_queue.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
nohas(){ if grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
# token 里可能有正则元字符，比对实值必须用 -F（否则 grep 会把 token 当模式，既可能漏报也可能误报）
nohasF(){ if grep -qF -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

HEADER="pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes"

# 用仓库里真实存在的客户端与 groundtruth 目录，让"目录必须在场"这类校验真的被走到
REAL_CLIENT=$(python3 -c "
import csv
for r in csv.DictReader(open('$REPO_ROOT/dataset/dataset_v1.csv')):
    if r['build_status']=='ok': print(r['client_source_path']); break")
REAL_GT=$(python3 -c "
import csv
for r in csv.DictReader(open('$REPO_ROOT/dataset/dataset_v1.csv')):
    if r['build_status']=='ok': print(r['groundtruth_path']); break")
REAL_VULN=$(basename "$REAL_GT")

mkcsv() {   # mkcsv <path> <pair_id> <client_module> <build> <stable>...
  local f="$1"; shift
  echo "$HEADER" > "$f"
  while [ $# -ge 5 ]; do
    local p="$1" mod="$2" bs="$3" cs="$4" vuln="$5"; shift 5
    echo "$p,repo,$mod,$vuln,g:a,1.0,sig,cls,m,None,false,o,v,m,$REAL_CLIENT,$REAL_GT,$bs,$cs," >> "$f"
  done
}

gen() { python3 "$MQ" "$@" >"$WORK/gen.log" 2>&1; }

echo "== 前置 =="
if [ -f "$MQ" ]; then ok "make_screen_queue.py 存在"; else bad "make_screen_queue.py 存在"; fi
if [ -n "$REAL_CLIENT" ] && [ -d "$REPO_ROOT/$REAL_CLIENT" ]; then ok "真实客户端目录在场（$REAL_CLIENT）"
else bad "真实客户端目录在场（$REAL_CLIENT）"; fi

# ---------------------------------------------------------------------------
D="$WORK/d.csv"; SC="$WORK/screen.txt"; Q="$WORK/q.tsv"; M="$WORK/m.json"
mkcsv "$D" p1 mod1 ok stable "$REAL_VULN" p2 "a/b/c" ok stable "$REAL_VULN"
printf 'p1\np2\n' > "$SC"

echo "== T-SQ-1: 对数 × 臂数 × 轮数 = 队列行数 = 矩阵条目数 =="
gen --dataset "$D" --screen "$SC" --queue "$Q" --matrix "$M" --arms off,full --reps 3
check "退出码 0" "$?" "0"
check "队列 12 行（2 对 × 2 臂 × 3 轮）" "$(grep -c . "$Q")" "12"
check "矩阵 12 个 rep 条目" "$(python3 -c "import json;print(len(json.load(open('$M'))['reps']))")" "12"
check "矩阵 design.total_reps = 12（与实际条目数一致）" \
  "$(python3 -c "
import json
d=json.load(open('$M'))
assert d['design']['total_reps']==len(d['reps']), (d['design']['total_reps'], len(d['reps']))
print(d['design']['total_reps'])")" "12"

echo "== T-SQ-2: fuzz_time 显式为 60000，无一继承脚本默认 20000（验收标准原文）=="
NFT=$(python3 -c "
import json
d=json.load(open('$M'))
print(sum(1 for r in d['reps'] if r['fuzz_time']==60000))")
check "矩阵里 12/12 个 rep 的 fuzz_time = 60000" "$NFT" "12"
N20=$(python3 -c "
import json
d=json.load(open('$M'))
print(sum(1 for r in d['reps'] if r['fuzz_time']!=60000))")
check "没有任何 rep 是别的值" "$N20" "0"
check "队列每行都显式传 --fuzz-time 60000" "$(grep -c -e '--fuzz-time 60000' "$Q")" "12"
nohas "$Q" "20000" "队列里不出现脚本默认值 20000"

echo "== T-SQ-3: 缺省即 60000，且**拒绝**低于 60000 的预算 =="
# 允许传 20000 就等于允许重演 11 月：那条 WARNING 会出现在 108 份 run.log 里，
# 而验收标准要求它出现 0 次。把它在生成期挡掉，比事后 grep 日志可靠。
gen --dataset "$D" --screen "$SC" --queue "$WORK/q3.tsv" --matrix "$WORK/m3.json" \
    --arms off --reps 1
check "不传 --fuzz-time 时缺省为 60000" \
  "$(python3 -c "import json;print(json.load(open('$WORK/m3.json'))['reps'][0]['fuzz_time'])")" "60000"
gen --dataset "$D" --screen "$SC" --queue "$WORK/q3b.tsv" --matrix "$WORK/m3b.json" \
    --arms off --reps 1 --fuzz-time 20000
RC=$?
if [ "$RC" -ne 0 ]; then ok "--fuzz-time 20000 被拒绝 (rc=$RC)"; else bad "--fuzz-time 20000 被拒绝（实际 rc=0）"; fi
has "$WORK/gen.log" "60" "拒绝理由指向 60 s 这条线"
gen --dataset "$D" --screen "$SC" --queue "$WORK/q3c.tsv" --matrix "$WORK/m3c.json" \
    --arms off --reps 1 --fuzz-time 600000
check "--fuzz-time 600000（B3 的生产预算）被接受" "$?" "0"

echo "== T-SQ-4: --groundtruth 传根目录而非漏洞子目录（B1 试点 4 轮全废的那个坑）=="
# 传成子目录时 TestCaseService.getAllDataDir() 会去 <vuln>/src 找 metainfo.json 并抛
# RuntimeException，108 轮全废、白烧 LLM 余额。这条守卫必须和 T-MQ-9 一样在。
GT=$(head -1 "$Q" | grep -o -e "--groundtruth '[^']*'" | sed "s/--groundtruth '//;s/'$//")
if [ -d "$GT" ] && [ -f "$GT/$REAL_VULN/metainfo.json" ]; then
  ok "--groundtruth 是根目录（其下有 $REAL_VULN/metainfo.json）"
else
  bad "--groundtruth 是根目录（实得 '$GT'）"
fi
case "$GT" in
  */"$REAL_VULN") bad "--groundtruth 不是漏洞子目录（实得就是子目录）" ;;
  *)              ok "--groundtruth 不是漏洞子目录" ;;
esac

echo "== T-SQ-5: rep_id 可直接作 batch_runner 的目录名 =="
BADID=0
while IFS=$'\t' read -r id _cmd; do
  case "$id" in ''|-*|*/*|*..*) BADID=$((BADID+1)); echo "    不合格: $id" ;; esac
done < "$Q"
check "12 个 rep_id 全部合格（非空、不以 - 开头、不含 / 与 ..）" "$BADID" "0"
# 多级客户端路径的 pair_id 里 / 已在数据集阶段换成 +；这里守的是臂与轮次分隔符不引入 /
has "$Q" "p2--off--r1" "多级客户端的对也有合法 rep_id"

echo "== T-SQ-6: 队列里不得出现任何密钥（队列会落盘，token 只在环境变量里）=="
set -a; . /root/.magneto/gpt.env 2>/dev/null || true; set +a
if [ -n "${MAGNETO_GPT_TOKEN:-}" ]; then
  nohasF "$Q" "$MAGNETO_GPT_TOKEN" "队列不含 token 值"
else
  ok "队列不含 token 值（本机无 token，跳过实值比对）"
fi
nohas "$Q" "MAGNETO_GPT_TOKEN=" "队列不含 token 赋值"
nohas "$M" "sk-" "矩阵不含疑似密钥"

echo "== T-SQ-7: --out 指向共享树，使 rep1..rep3 同级（聚合器的硬要求）=="
# 聚合器按 <mode_dir>/rep<N> 找同级目录；若每轮各自 --out "$PWD/exp"，
# 三轮就散在三个 batch rep 目录里，summary.json 永远只有 n=1。
OUT=$(head -1 "$Q" | grep -o -e "--out [^ ]*" | head -1)
has "$Q" 'tree/p1' "--out 落在按 pair 分组的共享树下"
R3=$(awk -F'\t' '$1=="p1--off--r3"{print $2}' "$Q" | grep -o -e '--first-rep [0-9]*')
check "第 3 轮传 --first-rep 3" "$R3" "--first-rep 3"
R1=$(awk -F'\t' '$1=="p1--off--r1"{print $2}' "$Q" | grep -o -e '--first-rep [0-9]*')
check "第 1 轮传 --first-rep 1" "$R1" "--first-rep 1"
check "每行都是 --reps 1（一次调用一个 rep，才能在 rep 粒度续跑）" \
  "$(grep -c -e '--reps 1 ' "$Q")" "12"

echo "== T-SQ-8: 每行跑完即清，且原始退出码不被 clean 覆盖 =="
check "12 行都调用 clean_run_dir.sh" "$(grep -c 'clean_run_dir.sh' "$Q")" "12"
check "12 行都以 exit \$rc 结尾（clean 的退出码不得盖掉实验的）" \
  "$(grep -c 'exit \$rc$' "$Q")" "12"
check "12 行都先记 rc=\$?" "$(grep -c 'rc=\$?;' "$Q")" "12"
# clean 的目标必须是**本轮**的 rep 目录，不是整棵树：清整棵会打断正在跑的另一臂
awk -F'\t' '$1=="p1--off--r2"{print $2}' "$Q" | grep -q 'rep2' \
  && ok "clean 的目标点名到本轮 rep 目录" || bad "clean 的目标点名到本轮 rep 目录"

echo "== T-SQ-9: 确定性 —— 矩阵与队列两次生成 diff 为空 =="
gen --dataset "$D" --screen "$SC" --queue "$WORK/q9a.tsv" --matrix "$WORK/m9a.json" --arms off,full --reps 3
gen --dataset "$D" --screen "$SC" --queue "$WORK/q9b.tsv" --matrix "$WORK/m9b.json" --arms off,full --reps 3
if diff -q "$WORK/q9a.tsv" "$WORK/q9b.tsv" >/dev/null; then ok "队列 diff 为空"; else bad "队列 diff 为空"; fi
if diff -q "$WORK/m9a.json" "$WORK/m9b.json" >/dev/null; then ok "矩阵 diff 为空（不含时间戳等非确定字段）"
else bad "矩阵 diff 为空"; diff "$WORK/m9a.json" "$WORK/m9b.json" | head -5; fi

echo "== T-SQ-10: screen 里混进非 ok∧stable 的对 -> 拒绝生成 =="
printf 'p1\np3\n' > "$WORK/bad1.txt"
mkcsv "$WORK/d10.csv" p1 mod1 ok stable "$REAL_VULN" p3 mod3 failed unstable "$REAL_VULN"
gen --dataset "$WORK/d10.csv" --screen "$WORK/bad1.txt" --queue "$WORK/q10.tsv" \
    --matrix "$WORK/m10.json" --arms off --reps 1
RC=$?
if [ "$RC" -ne 0 ]; then ok "混进 failed 对 -> 非零退出 (rc=$RC)"; else bad "混进 failed 对 -> 非零退出（rc=0）"; fi
has "$WORK/gen.log" "p3" "报错点名了不合格的那一对"

echo "== T-SQ-11: screen 里有数据集查无此对 -> 拒绝生成 =="
printf 'p1\nnope\n' > "$WORK/bad2.txt"
gen --dataset "$D" --screen "$WORK/bad2.txt" --queue "$WORK/q11.tsv" \
    --matrix "$WORK/m11.json" --arms off --reps 1
RC=$?
if [ "$RC" -ne 0 ]; then ok "查无此对 -> 非零退出 (rc=$RC)"; else bad "查无此对 -> 非零退出（rc=0）"; fi
has "$WORK/gen.log" "nope" "报错点名了查无此对的那个 id"

echo "== T-SQ-12: B2 是真 fuzz，不得带 --skip-fuzz =="
nohas "$Q" "skip-fuzz" "队列不含 --skip-fuzz"
check "矩阵里 skip_fuzz 全为 false" \
  "$(python3 -c "import json;print(sum(1 for r in json.load(open('$M'))['reps'] if r.get('skip_fuzz')))")" "0"

echo "== T-SQ-13: full-noinject 臂映射为 --mode full + --tag + --no-inject-constraints（B3 复用）=="
gen --dataset "$D" --screen "$SC" --queue "$WORK/q13.tsv" --matrix "$WORK/m13.json" \
    --arms off,full,full-noinject --reps 1
check "三臂退出码 0" "$?" "0"
check "三臂 → 6 行" "$(grep -c . "$WORK/q13.tsv")" "6"
NI=$(awk -F'\t' '$1=="p1--full-noinject--r1"{print $2}' "$WORK/q13.tsv")
# 分三条断言而不是一个顺序敏感的 case：参数顺序不该是契约，缺哪件才是要报的
MISS=0
for frag in "--mode full" "--tag full-noinject" "--no-inject-constraints"; do
  case "$NI" in *"$frag"*) ;; *) MISS=$((MISS+1)); echo "    缺: $frag" ;; esac
done
check "full-noinject 三件套齐全（--mode full / --tag / --no-inject-constraints）" "$MISS" "0"
# off 臂不得带上 --no-inject-constraints（那会让 off 与 full-noinject 无法区分）
OFFL=$(awk -F'\t' '$1=="p1--off--r1"{print $2}' "$WORK/q13.tsv")
case "$OFFL" in *"--no-inject-constraints"*) bad "off 臂没有误带 --no-inject-constraints" ;;
*) ok "off 臂没有误带 --no-inject-constraints" ;; esac
# 臂名含 - 会让 rep_id 以 -- 分隔时产生歧义，故 rep_id 用臂名原样、分隔符为 --
has "$WORK/q13.tsv" "p1--full-noinject--r1" "rep_id 保留了完整臂名"

echo "== T-SQ-14: 真实数据 —— screen18.txt → 108 行，全部 fuzz_time=60000 =="
REALD="$REPO_ROOT/dataset/dataset_v1.csv"
REALS="$REPO_ROOT/dataset/screen18.txt"
if [ -f "$REALD" ] && [ -f "$REALS" ]; then
  gen --dataset "$REALD" --screen "$REALS" --queue "$WORK/qreal.tsv" --matrix "$WORK/mreal.json" \
      --arms off,full --reps 3
  check "真实数据退出码 0" "$?" "0"
  check "队列 108 行" "$(grep -c . "$WORK/qreal.tsv")" "108"
  check "矩阵 108 个 rep" "$(python3 -c "import json;print(len(json.load(open('$WORK/mreal.json'))['reps']))")" "108"
  check "108/108 的 fuzz_time = 60000" \
    "$(python3 -c "import json;print(sum(1 for r in json.load(open('$WORK/mreal.json'))['reps'] if r['fuzz_time']==60000))")" "108"
  check "108 行全部显式传 --fuzz-time 60000" "$(grep -c -e '--fuzz-time 60000' "$WORK/qreal.tsv")" "108"
  check "(pair,arm,rep) 三元组去重后仍为 108" \
    "$(python3 -c "
import json
d=json.load(open('$WORK/mreal.json'))
print(len({(r['pair_id'],r['arm'],r['rep']) for r in d['reps']}))")" "108"
  check "覆盖 18 个不同 pair" \
    "$(python3 -c "
import json
d=json.load(open('$WORK/mreal.json'))
print(len({r['pair_id'] for r in d['reps']}))")" "18"
  check "rep_id 去重后仍为 108" "$(cut -f1 "$WORK/qreal.tsv" | sort -u | grep -c .)" "108"
else
  bad "真实数据集与 screen18.txt 在场"
fi

echo "== T-SQ-15: --experiment / --spec-ref 可配（B3 的 dec-deep 矩阵不能顶着 dec-screen 的名字）=="
# 矩阵是**设计**、要入库，而 collect_screen_evidence.py 与 screen_b2.py 都按矩阵判定
# "该有哪些 (pair,arm)"。若 D3 的矩阵里写着 experiment=dec-screen、spec_ref=§4 B2，
# 那 experiments/dec-deep.json 就在自我否认：读证据的人无法判断这份矩阵属于哪个阶段。
gen --dataset "$D" --screen "$SC" --queue "$WORK/q15.tsv" --matrix "$WORK/m15.json" \
    --arms off --reps 1 --experiment dec-deep --spec-ref "SPEC2.md §4 B3"
check "带 --experiment 时退出码 0" "$?" "0"
check "矩阵 experiment = dec-deep" \
  "$(python3 -c "import json;print(json.load(open('$WORK/m15.json'))['experiment'])")" "dec-deep"
check "矩阵 spec_ref = SPEC2.md §4 B3" \
  "$(python3 -c "import json;print(json.load(open('$WORK/m15.json'))['spec_ref'])")" "SPEC2.md §4 B3"
# 缺省必须保持 B2 的原值，否则已入库的 experiments/dec-screen.json 无法再生成出同样的内容
gen --dataset "$D" --screen "$SC" --queue "$WORK/q15b.tsv" --matrix "$WORK/m15b.json" \
    --arms off --reps 1
check "缺省 experiment 仍为 dec-screen" \
  "$(python3 -c "import json;print(json.load(open('$WORK/m15b.json'))['experiment'])")" "dec-screen"
check "缺省 spec_ref 仍为 SPEC2.md §4 B2" \
  "$(python3 -c "import json;print(json.load(open('$WORK/m15b.json'))['spec_ref'])")" "SPEC2.md §4 B2"
# 真实数据：deep5.txt × 3 臂 × 20 轮 = 300，且 full-noinject 臂在列
if [ -f "$REPO_ROOT/dataset/deep5.txt" ]; then
  gen --dataset "$REPO_ROOT/dataset/dataset_v1.csv" --screen "$REPO_ROOT/dataset/deep5.txt" \
      --queue "$WORK/q15c.tsv" --matrix "$WORK/m15c.json" \
      --arms off,full,full-noinject --reps 20 --experiment dec-deep --spec-ref "SPEC2.md §4 B3"
  check "deep5 × 3 臂 × 20 轮 -> 300 条矩阵条目" \
    "$(python3 -c "import json;print(len(json.load(open('$WORK/m15c.json'))['reps']))")" "300"
  check "  队列同为 300 行" "$(grep -c . "$WORK/q15c.tsv")" "300"
  check "  三臂齐全" \
    "$(python3 -c "
import json
d=json.load(open('$WORK/m15c.json'))
print(','.join(d['design']['arms']))")" "off,full,full-noinject"
  check "  full-noinject 臂带 --no-inject-constraints" \
    "$(grep -c -- "--no-inject-constraints" "$WORK/q15c.tsv")" "100"
  check "  全部 fuzz_time=60000" \
    "$(python3 -c "
import json
d=json.load(open('$WORK/m15c.json'))
print(len({r['fuzz_time'] for r in d['reps']}), d['reps'][0]['fuzz_time'])")" "1 60000"
else
  echo "  （跳过：dataset/deep5.txt 不在）"
fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
