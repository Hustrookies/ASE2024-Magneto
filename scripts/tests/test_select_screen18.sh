#!/usr/bin/env bash
# B2 验收测试：select_screen18.py —— 从 ok∩stable 池里确定性地选出广度筛的 18 对。
#
# 对应 SPEC2.md §4 B2 验收标准第 1 条：
#   screen18.txt 18 行全部 build_status=ok 且 chain_stability=stable；
#   覆盖 ≥8 个 vuln_id、≥3 个 upstream_ga、≥3 种 expected_throwable（含 ≥1 个 None）、
#   ≥12 个 client_repo。
#
# 这个脚本最容易被做坏的地方不是"选不出来"，而是**偷偷用实验结果来选**：
# 若按"off 臂历史成功过"来挑，广度筛就变成了自我实现的预言，B3 的 CMH 检验
# 从选样那一刻起就已经有偏。T-SS-8 就是守这条的。
#
# 用法：scripts/tests/test_select_screen18.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SEL="$REPO_ROOT/scripts/select_screen18.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
nohas(){ if grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

HEADER="pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes"

# row <csv> <pair_id> <repo> <vuln> <ga> <throwable> <build> <stable>
row() {
  local f="$1" p="$2" repo="$3" vuln="$4" ga="$5" thr="$6" bs="$7" cs="$8"
  echo "$p,$repo,$repo/mod,$vuln,$ga,1.0,sig,cls,m,$thr,false,o,v,m,Evaluation_Data/client-apps/$repo,Magneto/groundtruth/$vuln,$bs,$cs," >> "$f"
}

# sigs <json> <pair_id> <每轮链数>...   （链数 0 表示跑通了但没产出任何链）
sigs() {
  local f="$1" p="$2"; shift 2
  python3 - "$f" "$p" "$@" <<'PY'
import json, os, sys
path, pid, ns = sys.argv[1], sys.argv[2], [int(x) for x in sys.argv[3:]]
d = json.load(open(path)) if os.path.exists(path) else {}
d[pid] = {"stable": True, "build_status": "ok",
          "runs": [{"rep_id": f"{pid}--r{i+1}", "status": "ok",
                    "set_sig": f"sig{i}", "n_chains": n} for i, n in enumerate(ns)]}
json.dump(d, open(path, "w"))
PY
}

nlines() { grep -c . "$1" 2>/dev/null || echo 0; }
haspair() { grep -qx -e "$2" "$1" 2>/dev/null; }

# 从 CSV 反查某对在某维度的取值
dim() { python3 -c "
import csv,sys
for r in csv.DictReader(open(sys.argv[1])):
    if r['pair_id']==sys.argv[2]: print(r[sys.argv[3]]); break
" "$1" "$2" "$3"; }

# 统计 screen 文件里某维度的不同取值数
distinct() {
  local out="$1" csv="$2" col="$3"
  [ -f "$out" ] || { echo 0; return; }
  while read -r p; do dim "$csv" "$p" "$col"; done < "$out" | sort -u | grep -c .
}

echo "== 前置 =="
if [ -f "$SEL" ]; then ok "select_screen18.py 存在"; else bad "select_screen18.py 存在"; fi

# ---------------------------------------------------------------------------
echo "== T-SS-1: 只从 ok∩stable 里选，且选出恰好 --n 对 =="
D="$WORK/d1.csv"; S="$WORK/s1.json"; O="$WORK/o1.txt"
echo "$HEADER" > "$D"; : > "$S"; echo "{}" > "$S"
# 6 个 ok∧stable + 2 个 ok∧unstable + 2 个 failed∧unstable
for i in 1 2 3 4 5 6; do row "$D" "p$i" "repo$i" "CVE-$i" "g:a$i" "java.io.IOException" ok stable; sigs "$S" "p$i" 3 3 3; done
row "$D" u1 repoU1 CVE-U1 g:aU1 "java.io.IOException" ok unstable; sigs "$S" u1 3 4 3
row "$D" u2 repoU2 CVE-U2 g:aU2 "java.io.IOException" ok unstable; sigs "$S" u2 3 4 3
row "$D" f1 repoF1 CVE-F1 g:aF1 "java.io.IOException" failed unstable
row "$D" f2 repoF2 CVE-F2 g:aF2 "java.io.IOException" oom     unstable
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 4 --min-vuln 3 --min-ga 3 --min-repo 3 --min-throwable 1 --min-none 0 >"$WORK/1.log" 2>&1
check "退出码 0" "$?" "0"
check "选出 4 行" "$(nlines "$O")" "4"
SEL_BAD=0
while read -r p; do
  case "$p" in u1|u2|f1|f2) SEL_BAD=1 ;; esac
done < "$O"
check "unstable / failed / oom 一个都没被选" "$SEL_BAD" "0"

echo "== T-SS-2: 跑通但 3 轮里有链数为 0 的对要排除（无 fuzz 信号可言）=="
D="$WORK/d2.csv"; S="$WORK/s2.json"; O="$WORK/o2.txt"
echo "$HEADER" > "$D"; echo "{}" > "$S"
for i in 1 2 3 4 5; do row "$D" "q$i" "repo$i" "CVE-$i" "g:a$i" "java.io.IOException" ok stable; sigs "$S" "q$i" 3 3 3; done
row "$D" z1 repoZ1 CVE-Z1 g:aZ1 "java.io.IOException" ok stable; sigs "$S" z1 0 0 0
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 5 --min-vuln 3 --min-ga 3 --min-repo 3 --min-throwable 1 --min-none 0 >"$WORK/2.log" 2>&1
check "退出码 0" "$?" "0"
if haspair "$O" z1; then bad "chains=0 的对被排除了（实际被选中）"
else ok "chains=0 的对被排除了"; fi
has "$WORK/2.log" "z1" "排除原因里点名了 z1"

echo "== T-SS-3: 四项配额机械校验 —— 达不到就非零退出，不静默交付 =="
# 池里只有 2 个 client_repo，而配额要 ≥12：无论怎么选都不可能达标
D="$WORK/d3.csv"; S="$WORK/s3.json"; O="$WORK/o3.txt"
echo "$HEADER" > "$D"; echo "{}" > "$S"
for i in 1 2 3 4 5 6; do
  row "$D" "c$i" "repo$((i % 2))" "CVE-$i" "g:a$i" "java.io.IOException" ok stable; sigs "$S" "c$i" 2 2 2
done
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 6 >"$WORK/3.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "配额不可达 -> 非零退出 (rc=$RC)"; else bad "配额不可达 -> 非零退出（实际 rc=0）"; fi
has "$WORK/3.log" "client_repo" "报错点名了不达标的维度"
has "$WORK/3.log" "12" "报错里带上了配额数字"

echo "== T-SS-4: 贪心真的在最大化覆盖，而不是按 pair_id 前 N 个截断 =="
# a* 五对全部同 repo/同 vuln/同 ga/同 throwable；b1..b4 各带一个新维度取值。
# 按字典序取前 5 会拿到 a1..a5（覆盖 1 个 repo / 1 个 vuln），
# 贪心则应把 b1..b4 都选进来。
D="$WORK/d4.csv"; S="$WORK/s4.json"; O="$WORK/o4.txt"
echo "$HEADER" > "$D"; echo "{}" > "$S"
for i in 1 2 3 4 5; do row "$D" "a$i" repoA CVE-A g:aA "java.io.IOException" ok stable; sigs "$S" "a$i" 2 2 2; done
row "$D" b1 repoB1 CVE-B1 g:aB1 "java.io.IOException" ok stable; sigs "$S" b1 2 2 2
row "$D" b2 repoB2 CVE-B2 g:aB2 "java.io.IOException" ok stable; sigs "$S" b2 2 2 2
row "$D" b3 repoB3 CVE-B3 g:aB3 "java.io.IOException" ok stable; sigs "$S" b3 2 2 2
row "$D" b4 repoB4 CVE-B4 g:aB4 "java.io.IOException" ok stable; sigs "$S" b4 2 2 2
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 5 \
    --min-vuln 3 --min-ga 3 --min-repo 4 --min-throwable 1 --min-none 0 >"$WORK/4.log" 2>&1
check "退出码 0" "$?" "0"
NB=0; while read -r p; do case "$p" in b*) NB=$((NB+1)) ;; esac; done < "$O"
check "b1..b4 全部入选（字典序截断只会拿到 1 个）" "$NB" "4"
check "client_repo 覆盖 5 个" "$(distinct "$O" "$D" client_repo)" "5"

echo "== T-SS-5: 含 ≥1 个 None 的配额是独立约束（其它 throwable 再多也不算）=="
D="$WORK/d5.csv"; S="$WORK/s5.json"; O="$WORK/o5.txt"
echo "$HEADER" > "$D"; echo "{}" > "$S"
# 12 个不同 repo/vuln/ga，throwable 有 3 种（配额够）但**没有 None**——
# 三种 throwable 都齐了却仍不达标，才能证明「含 ≥1 个 None」是被当成独立约束检查的。
THRS=("java.io.IOException" "java.lang.IllegalArgumentException" "java.lang.NullPointerException")
for i in $(seq 1 12); do row "$D" "n$i" "repo$i" "CVE-$i" "g:a$i" "${THRS[$((i % 3))]}" ok stable; sigs "$S" "n$i" 2 2 2; done
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 12 \
    --min-vuln 3 --min-ga 3 --min-repo 3 --min-throwable 3 >"$WORK/5a.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "池里没有 None -> 非零退出（不把「3 种 throwable」当成已满足）(rc=$RC)"
else bad "池里没有 None -> 非零退出（实际 rc=0，含 None 的配额被漏检）"; fi
has "$WORK/5a.log" "None" "报错点名缺的是 None 这一项"
# 补一个 None 进去就应达标，且贪心必须把它选上
row "$D" nn repoNN CVE-NN g:aNN "None" ok stable; sigs "$S" nn 2 2 2
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$O" --n 12 \
    --min-vuln 3 --min-ga 3 --min-repo 3 --min-throwable 3 >"$WORK/5b.log" 2>&1
check "补上 None 后退出码 0" "$?" "0"
if haspair "$O" nn; then ok "唯一的 None 对被贪心选中"; else bad "唯一的 None 对被贪心选中（未入选）"; fi

echo "== T-SS-6: 确定性 —— 连跑三次输出逐字相同（B1 的 diff-为空纪律沿用）=="
D="$WORK/d6.csv"; S="$WORK/s6.json"
echo "$HEADER" > "$D"; echo "{}" > "$S"
for i in $(seq 1 20); do
  row "$D" "w$(printf '%02d' $i)" "repo$((i % 7))" "CVE-$((i % 5))" "g:a$((i % 3))" \
      "$( [ $((i % 4)) -eq 0 ] && echo None || echo java.io.IOException )" ok stable
  sigs "$S" "w$(printf '%02d' $i)" 2 2 2
done
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$WORK/r1.txt" --n 10 \
    --min-vuln 3 --min-ga 2 --min-repo 4 --min-throwable 2 >/dev/null 2>&1
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$WORK/r2.txt" --n 10 \
    --min-vuln 3 --min-ga 2 --min-repo 4 --min-throwable 2 >/dev/null 2>&1
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$WORK/r3.txt" --n 10 \
    --min-vuln 3 --min-ga 2 --min-repo 4 --min-throwable 2 >/dev/null 2>&1
if diff -q "$WORK/r1.txt" "$WORK/r2.txt" >/dev/null && diff -q "$WORK/r2.txt" "$WORK/r3.txt" >/dev/null; then
  ok "三次运行 diff 为空"
else
  bad "三次运行 diff 为空"; diff "$WORK/r1.txt" "$WORK/r2.txt" | head -5
fi
check "输出无重复 pair" "$(sort "$WORK/r1.txt" | uniq -d | grep -c .)" "0"
check "输出已排序（便于 diff 与人工核对）" "$(sort -c "$WORK/r1.txt" 2>&1; echo $?)" "0"

echo "== T-SS-7: --n 大于可用池时明确报错，不静默选少 =="
python3 "$SEL" --dataset "$D" --signatures "$S" --out "$WORK/o7.txt" --n 99 \
    --min-vuln 1 --min-ga 1 --min-repo 1 --min-throwable 1 >"$WORK/7.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "--n 超池 -> 非零退出 (rc=$RC)"; else bad "--n 超池 -> 非零退出（实际 rc=0）"; fi
has "$WORK/7.log" "99" "报错里带上了请求的 n"

echo "== T-SS-8: 选样不得使用任何实验结果字段（否则广度筛是自我实现的预言）=="
# 11 月的注入消融之所以 p≈0.55 又说不清，一半原因是选样与判定纠缠。
# 这里机械地禁止脚本引用 fuzz 结果类字段：B2 的三判据在**跑完之后**才算，
# 选样阶段能看到的一切都必须来自 B1 的静态产物。
# 必须先确认文件在场：grep 一个不存在的文件也返回非零，nohas 会假绿。
if [ -f "$SEL" ]; then
  for pat in totalSuccessStep success_step report.json summary.json steps.csv \
             ours_result vesta_result mimicry_result result.json; do
    nohas "$SEL" "$pat" "脚本源码不含 '$pat'"
  done
else
  bad "脚本源码不含结果类字段（select_screen18.py 不在场，无法检查）"
fi

echo "== T-SS-9: 输入缺失 -> 非零退出 =="
python3 "$SEL" --dataset "$WORK/nope.csv" --signatures "$S" --out "$WORK/o9.txt" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "数据集缺失 (rc=$RC)"; else bad "数据集缺失 -> 非零退出（rc=0）"; fi
python3 "$SEL" --dataset "$D" --signatures "$WORK/nope.json" --out "$WORK/o9.txt" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "签名文件缺失 (rc=$RC)"; else bad "签名文件缺失 -> 非零退出（rc=0）"; fi

echo "== T-SS-10: 真实数据 —— 62 池选 18，四项配额全部达标 =="
REAL="$REPO_ROOT/dataset/dataset_v1.csv"
REALSIG="$REPO_ROOT/dataset/chain_signatures.json"
if [ -f "$REAL" ] && [ -f "$REALSIG" ]; then
  python3 "$SEL" --dataset "$REAL" --signatures "$REALSIG" --out "$WORK/real18.txt" >"$WORK/10.log" 2>&1
  check "真实数据退出码 0" "$?" "0"
  check "选出 18 对" "$(nlines "$WORK/real18.txt")" "18"
  NV=$(distinct "$WORK/real18.txt" "$REAL" vuln_id)
  NG=$(distinct "$WORK/real18.txt" "$REAL" upstream_ga)
  NR=$(distinct "$WORK/real18.txt" "$REAL" client_repo)
  NT=$(distinct "$WORK/real18.txt" "$REAL" expected_throwable)
  NN=$(while read -r p; do dim "$REAL" "$p" expected_throwable; done < "$WORK/real18.txt" | grep -cx 'None')
  if [ "$NV" -ge 8 ]; then ok "vuln_id $NV ≥ 8"; else bad "vuln_id $NV ≥ 8"; fi
  if [ "$NG" -ge 3 ]; then ok "upstream_ga $NG ≥ 3"; else bad "upstream_ga $NG ≥ 3"; fi
  if [ "$NR" -ge 12 ]; then ok "client_repo $NR ≥ 12"; else bad "client_repo $NR ≥ 12"; fi
  if [ "$NT" -ge 3 ]; then ok "expected_throwable $NT ≥ 3"; else bad "expected_throwable $NT ≥ 3"; fi
  if [ "$NN" -ge 1 ]; then ok "含 ≥1 个 None（实得 $NN）"; else bad "含 ≥1 个 None（实得 $NN）"; fi
  # 全部 ok∧stable（空文件会让 while 一次都不进，必须先挡掉这个假绿）
  if [ -s "$WORK/real18.txt" ]; then
    BADN=0
    while read -r p; do
      bs=$(dim "$REAL" "$p" build_status); cs=$(dim "$REAL" "$p" chain_stability)
      [ "$bs" = ok ] && [ "$cs" = stable ] || BADN=$((BADN+1))
    done < "$WORK/real18.txt"
    check "18 对全部 ok∧stable" "$BADN" "0"
  else
    bad "18 对全部 ok∧stable（选样文件为空，无法检查）"
  fi
  # 真实数据重跑仍确定
  python3 "$SEL" --dataset "$REAL" --signatures "$REALSIG" --out "$WORK/real18b.txt" >/dev/null 2>&1
  if diff -q "$WORK/real18.txt" "$WORK/real18b.txt" >/dev/null; then ok "真实数据两次运行一致"
  else bad "真实数据两次运行一致"; fi
else
  bad "真实数据集在场（$REAL / $REALSIG）"
fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
