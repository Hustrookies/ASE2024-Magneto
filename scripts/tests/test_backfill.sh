#!/usr/bin/env bash
# B1 验收测试：backfill_dataset.py —— 把批跑产物回填进 build_status / chain_stability。
#
# 对应 SPEC2.md §4 B1 验收标准：
#   - build_status 84 行全部 ∈ {ok,failed,oom,timeout,skipped}
#   - chain_stability 全部 ∈ {stable,unstable}，判据为**链签名集合相等**
#   - dataset/chain_signatures.json 落盘原始 3 次签名
#
# 两条判定的极性都是刻意选的：
#   - oom / timeout 不得被泛化的 failed 掩盖 —— §6 的 R2（内存）与 R3（机时）就靠这两个信号触发；
#   - 有效签名不足 3 份时判 unstable 而不是 stable —— 少一轮就"集合相等"是空真，
#     而 unstable 只会让该对被排除出广度筛，是保守的那一边。
#
# 用法：scripts/tests/test_backfill.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BF="$REPO_ROOT/scripts/backfill_dataset.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

HEADER="pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes"

# 一个 pair 的批跑产物：mk_rep <workdir> <pair> <轮次> <status> <链集合: a|b|none>
mk_rep() {
  local w="$1" p="$2" k="$3" st="$4" chains="$5"
  local d="$w/$p--r$k/exp/off/rep1"
  mkdir -p "$d/output"
  printf '%s\t%s\t0\t120\n' "$p--r$k" "$st" >> "$w/status.tsv"
  [ "$st" = "ok" ] && echo 0 > "$d/exit-status" || echo 1 > "$d/exit-status"
  case "$chains" in
    none) return 0 ;;
    a) echo '[{"chain":["<A: void f()>","<B: void g()>"],"vuls":["X"]}]' > "$d/output/puring-method-call-chain.json" ;;
    b) echo '[{"chain":["<A: void f()>","<C: void h()>"],"vuls":["X"]}]' > "$d/output/puring-method-call-chain.json" ;;
    ab) echo '[{"chain":["<A: void f()>","<B: void g()>"],"vuls":["X"]},{"chain":["<A: void f()>","<C: void h()>"],"vuls":["X"]}]' > "$d/output/puring-method-call-chain.json" ;;
  esac
}

mk_csv() {   # mk_csv <路径> <pair_id>...
  local f="$1"; shift
  echo "$HEADER" > "$f"
  local p
  for p in "$@"; do
    echo "$p,repo,mod,CVE-1,g:a,1.0,sig,cls,m,None,false,o,v,m,Evaluation_Data/client-apps/x,Magneto/groundtruth/CVE-1,pending,pending," >> "$f"
  done
}

field() { python3 -c "
import csv,sys
for r in csv.DictReader(open(sys.argv[1])):
    if r['pair_id']==sys.argv[2]: print(r[sys.argv[3]]); break
" "$1" "$2" "$3"; }

echo "== 前置 =="
if [ -f "$BF" ]; then ok "backfill_dataset.py 存在"; else bad "backfill_dataset.py 存在"; fi

echo "== T-BF-1: 3 轮全 ok 且链集合相同 -> ok / stable =="
mk_csv "$WORK/d1.csv" p1
W="$WORK/w1"; mkdir -p "$W"; : > "$W/status.tsv"
for k in 1 2 3; do mk_rep "$W" p1 "$k" ok a; done
python3 "$BF" --dataset "$WORK/d1.csv" --batch "$W" --out "$WORK/o1.csv" --signatures "$WORK/s1.json" >"$WORK/bf1.log" 2>&1
check "退出码 0" "$?" "0"
check "build_status = ok"     "$(field "$WORK/o1.csv" p1 build_status)"    "ok"
check "chain_stability = stable" "$(field "$WORK/o1.csv" p1 chain_stability)" "stable"

echo "== T-BF-2: 3 轮全 ok 但有一轮链集合不同 -> unstable =="
mk_csv "$WORK/d2.csv" p2
W="$WORK/w2"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p2 1 ok a; mk_rep "$W" p2 2 ok b; mk_rep "$W" p2 3 ok a
python3 "$BF" --dataset "$WORK/d2.csv" --batch "$W" --out "$WORK/o2.csv" >"$WORK/bf2.log" 2>&1
check "退出码 0" "$?" "0"
check "build_status 仍是 ok"      "$(field "$WORK/o2.csv" p2 build_status)"    "ok"
check "chain_stability = unstable" "$(field "$WORK/o2.csv" p2 chain_stability)" "unstable"

echo "== T-BF-3: 顺序不同但集合相同 -> 仍算 stable（并发调用图的既有行为）=="
mk_csv "$WORK/d3.csv" p3
W="$WORK/w3"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p3 1 ok a; mk_rep "$W" p3 2 ok ab; mk_rep "$W" p3 3 ok a
# ab 是「a 的那条链 + b 的那条链」，与 a 的集合不同，所以这条应当 unstable；
# 真正的「同集合换顺序」由 chain_signature.py 的 T-CS-2 守着，这里守的是集合口径不被条数替代。
python3 "$BF" --dataset "$WORK/d3.csv" --batch "$W" --out "$WORK/o3.csv" >/dev/null 2>&1
check "链条数不同 -> unstable（不按条数判）" "$(field "$WORK/o3.csv" p3 chain_stability)" "unstable"

echo "== T-BF-4: 有一轮 timeout -> build_status=timeout，且不被 failed 掩盖 =="
mk_csv "$WORK/d4.csv" p4
W="$WORK/w4"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p4 1 ok a; mk_rep "$W" p4 2 timeout none; mk_rep "$W" p4 3 ok a
python3 "$BF" --dataset "$WORK/d4.csv" --batch "$W" --out "$WORK/o4.csv" >"$WORK/bf4.log" 2>&1
check "build_status = timeout" "$(field "$WORK/o4.csv" p4 build_status)" "timeout"
check "只有 2 份有效签名 -> unstable" "$(field "$WORK/o4.csv" p4 chain_stability)" "unstable"
has "$WORK/o4.csv" "rep_outcomes=" "notes 记录了逐轮结果"

echo "== T-BF-5: oom 优先于 failed（§6 R2 靠这个信号触发）=="
mk_csv "$WORK/d5.csv" p5
W="$WORK/w5"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p5 1 failed none; mk_rep "$W" p5 2 oom none; mk_rep "$W" p5 3 ok a
python3 "$BF" --dataset "$WORK/d5.csv" --batch "$W" --out "$WORK/o5.csv" >/dev/null 2>&1
check "build_status = oom（不是 failed）" "$(field "$WORK/o5.csv" p5 build_status)" "oom"

echo "== T-BF-6: 该 pair 从未跑过 -> skipped =="
mk_csv "$WORK/d6.csv" p6
W="$WORK/w6"; mkdir -p "$W"; : > "$W/status.tsv"
python3 "$BF" --dataset "$WORK/d6.csv" --batch "$W" --out "$WORK/o6.csv" >/dev/null 2>&1
check "build_status = skipped"     "$(field "$WORK/o6.csv" p6 build_status)"     "skipped"
check "chain_stability = unstable" "$(field "$WORK/o6.csv" p6 chain_stability)"  "unstable"

echo "== T-BF-7: chain_signatures.json 落盘且含每轮的原始签名 =="
python3 - "$WORK/s1.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert "p1" in d, list(d)
v = d["p1"]
assert len(v["runs"]) == 3, v
assert all(r.get("set_sig") for r in v["runs"]), v
assert len({r["set_sig"] for r in v["runs"]}) == 1, "3 轮签名应相同"
assert v["stable"] is True, v
print("  ✅ chain_signatures.json 含 3 轮原始签名且判定 stable")
PY
[ $? -eq 0 ] || bad "chain_signatures.json 结构"

echo "== T-BF-8: 回填只动 build_status / chain_stability / notes，其余 16 列不变 =="
python3 - "$WORK/d1.csv" "$WORK/o1.csv" <<'PY'
import csv, sys
before = list(csv.DictReader(open(sys.argv[1])))
after  = list(csv.DictReader(open(sys.argv[2])))
assert len(before) == len(after)
touch = {"build_status", "chain_stability", "notes"}
diff = [(b["pair_id"], k) for b, a in zip(before, after) for k in b if k not in touch and b[k] != a[k]]
assert not diff, diff
print("  ✅ 16 列原样保留，只有两列 + notes 被回填")
PY
[ $? -eq 0 ] || bad "只动该动的列"

echo "== T-BF-9: 数据集或批跑目录不存在 -> 非零退出 =="
python3 "$BF" --dataset "$WORK/nope.csv" --batch "$WORK/w1" --out "$WORK/o9.csv" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "数据集缺失 -> 非零退出 (rc=$RC)"; else bad "数据集缺失 -> 非零退出（实际 rc=0）"; fi
mk_csv "$WORK/d9.csv" p1
python3 "$BF" --dataset "$WORK/d9.csv" --batch "$WORK/nope-dir" --out "$WORK/o9.csv" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "批跑目录缺失 -> 非零退出 (rc=$RC)"; else bad "批跑目录缺失 -> 非零退出（实际 rc=0）"; fi

echo "== T-BF-10: 每个非 ok 的 pair 必须附一行失败原因（验收标准原文）=="
# 没有失败原因，84 行里几十个 failed 就只是几十个数字，
# 既无法判断是数据集的问题还是本机资源的问题，也没法写进论文的局限性一节。
mk_csv "$WORK/d10.csv" p10
W="$WORK/w10"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p10 1 failed none; mk_rep "$W" p10 2 failed none; mk_rep "$W" p10 3 failed none
INNER="$W/p10--r1/exp/off/rep1"
cat > "$INNER/run.log" <<'LOG'
2026-12-08 02:15:35.772 ERROR 1146485 --- [main] com.magneto.Magneto : Parsing pom failed
Exception in thread "main" java.lang.RuntimeException: wrapper
	at com.magneto.Magneto.generateDependencyTree(Magneto.java:78)
Caused by: java.lang.RuntimeException: dependency tree file is not exist
	at com.magneto.dependency.MavenDependencyTree.<init>(MavenDependencyTree.java:124)
LOG
gzip -f "$INNER/run.log"          # 批跑里 clean_run_dir.sh 已经把它压过了
python3 "$BF" --dataset "$WORK/d10.csv" --batch "$W" --out "$WORK/o10.csv" >/dev/null 2>&1
check "退出码 0" "$?" "0"
REASON=$(field "$WORK/o10.csv" p10 notes)
has "$WORK/o10.csv" "fail_reason=" "notes 里有 fail_reason 字段"
# 优先取最有诊断价值的那行（Caused by），而不是先出现的笼统 ERROR 行
case "$REASON" in
  *"dependency tree file is not exist"*) ok "失败原因取到了根因行（Caused by）" ;;
  *) bad "失败原因取到了根因行（实得: $REASON）" ;;
esac
if [ "$(printf '%s' "$REASON" | wc -l)" -le 1 ]; then
  ok "失败原因是单行（不破坏 CSV 的一行一记录）"
else
  bad "失败原因是单行"
fi

echo "== T-BF-11: ok 的 pair 不该有 fail_reason =="
case "$(field "$WORK/o1.csv" p1 notes)" in
  *fail_reason=*) bad "全 ok 的 pair 没有 fail_reason（实际有）" ;;
  *)              ok "全 ok 的 pair 没有 fail_reason" ;;
esac

echo "== T-BF-12: 就地重跑（--out 与 --dataset 同一路径）必须幂等 =="
# 回填是往 notes 里追加的；不剥掉上一次留下的键，每跑一次就多一份 rep_outcomes=/fail_reason=，
# 而 dataset/README.md 的复现命令用的正是就地覆盖。
mk_csv "$WORK/d12.csv" p12
W="$WORK/w12"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p12 1 ok a; mk_rep "$W" p12 2 ok a; mk_rep "$W" p12 3 ok a
python3 "$BF" --dataset "$WORK/d12.csv" --batch "$W" --out "$WORK/d12.csv" >/dev/null 2>&1
N1=$(field "$WORK/d12.csv" p12 notes)
python3 "$BF" --dataset "$WORK/d12.csv" --batch "$W" --out "$WORK/d12.csv" >/dev/null 2>&1
python3 "$BF" --dataset "$WORK/d12.csv" --batch "$W" --out "$WORK/d12.csv" >/dev/null 2>&1
N3=$(field "$WORK/d12.csv" p12 notes)
check "连跑三次后 notes 完全相同" "$N3" "$N1"
check "rep_outcomes 只出现一次" "$(printf '%s' "$N3" | grep -o 'rep_outcomes=' | wc -l)" "1"

echo "== T-BF-13: build_dataset 写下的原始披露必须保留 =="
python3 - "$WORK/d12.csv" <<'PY'
import csv, sys
p = sys.argv[1]
rows = list(csv.DictReader(open(p)))
cols = list(rows[0].keys())
for r in rows:
    r["notes"] = "testcase_count=2; testcase_rule=sorted-by-(className,methodName)[0]"
with open(p, "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=cols); w.writeheader(); w.writerows(rows)
PY
python3 "$BF" --dataset "$WORK/d12.csv" --batch "$W" --out "$WORK/d12.csv" >/dev/null 2>&1
N=$(field "$WORK/d12.csv" p12 notes)
case "$N" in
  testcase_count=2*rep_outcomes=ok:3*) ok "原始披露保留，回填键追加在后（$N）" ;;
  *) bad "原始披露保留，回填键追加在后（实得 $N）" ;;
esac
check "剥掉回填键后原始两项都还在" "$(printf '%s' "$N" | grep -o 'testcase_rule=' | wc -l)" "1"

echo "== T-BF-14: 外层的笼统 ERROR 不得盖过内层的根因（12/8 回填 84 对时实测踩到）=="
# 生产接线里外层 <rep>/run.log 只有 run_projection_experiment.sh 自己那句
# "ERROR: 1/1 个 rep 的 JVM 非零退出"，而它排序在内层日志之前。逐文件比优先级会永远只拿到它，
# 于是 14 个非 ok 对的 fail_reason 全是同一句废话（等于把 build_status 重说一遍）。
mk_csv "$WORK/d14.csv" p14
W="$WORK/w14"; mkdir -p "$W"; : > "$W/status.tsv"
mk_rep "$W" p14 1 failed none; mk_rep "$W" p14 2 failed none; mk_rep "$W" p14 3 failed none
for k in 1 2 3; do
  R="$W/p14--r$k"
  cat > "$R/run.log" <<'LOG'
[off rep1] running...
[off rep1] exit=1
ERROR: 1/1 个 rep 的 JVM 非零退出: rep1(exit=1)
LOG
  I="$R/exp/off/rep1"
  cat > "$I/run.log" <<'LOG'
2026-12-08 02:15:35.772 ERROR 1146485 --- [main] com.magneto.Magneto : ParsingMavenDependencyTreeError:
Exception in thread "main" java.lang.RuntimeException: java.lang.RuntimeException: wrapper
Caused by: java.lang.RuntimeException: dependency tree file is not exist
LOG
  gzip -f "$I/run.log"
done
python3 "$BF" --dataset "$WORK/d14.csv" --batch "$W" --out "$WORK/o14.csv" >/dev/null 2>&1
R14=$(field "$WORK/o14.csv" p14 notes)
case "$R14" in
  *"dependency tree file is not exist"*) ok "取到内层的根因行" ;;
  *) bad "取到内层的根因行（实得: $R14）" ;;
esac
case "$R14" in
  *"个 rep 的 JVM 非零退出"*) bad "外层那句废话没有盖过根因（实得: $R14）" ;;
  *) ok "外层那句废话没有盖过根因" ;;
esac

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
