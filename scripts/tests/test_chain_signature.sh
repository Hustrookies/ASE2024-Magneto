#!/usr/bin/env bash
# B1 验收测试：chain_signature.py —— 链签名与「链签名集合」稳定性判据。
#
# 对应 SPEC2.md §4 B1 验收标准：
#   - 同一 rep 两次运行输出**相同**签名
#   - 对 runs/v3-qlexpress 的 3 个 rep 输出**不同**签名（该工程已知不稳定，正好当反例）
# 以及 §3.1 的判据本身：稳定性看的是**链签名集合相等**，不是链的条数、也不是 chain_index。
#
# 为什么必须按「集合」比：11 月实测 QLExpress 的 puring 链数在 74/165/613/687 间波动，
# 而基线快照也记录过 method-call-chain.json「顺序不同、链集合相同」——
# 上游调用图构建启用 set_num_threads(15) 并发，顺序本就不保证。
# 只比条数会把「同集合换了顺序」误判成不稳定，只比索引会把「不同链占了同一索引」误判成稳定。
#
# 用法：scripts/tests/test_chain_signature.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CS="$REPO_ROOT/scripts/chain_signature.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

sigof() { python3 "$CS" "$1" 2>/dev/null | sed -n 's/.*set_sig=//p' | head -1; }

# fixture 生成：ab 与 ba 是「同集合、不同顺序」；abc 多一条链；aXb 把 B 换成方法签名不同的 C。
mk_fixture() {   # mk_fixture <文件> <链序列: ab|ba|abc|aXb>
  python3 - "$1" "$2" <<'PY'
import json, sys
f, which = sys.argv[1], sys.argv[2]
A = {"chain": ["<org.a.A: void f()>", "<org.b.B: void g()>"], "vuls": ["CVE-X"], "stepScores": ["s"]}
B = {"chain": ["<org.a.A: void f()>", "<org.b.B: void g()>", "<org.c.C: int h(int)>"], "vuls": ["CVE-X"], "stepScores": ["s"]}
C = {"chain": ["<org.a.A: void f()>", "<org.b.B: void g(int,int)>"], "vuls": ["CVE-X"], "stepScores": ["s"]}
sets = {"ab": [A, B], "ba": [B, A], "abc": [A, B, C], "aXb": [A, C]}
json.dump(sets[which], open(f, "w"), indent=1)
PY
}

echo "== 前置 =="
if [ -f "$CS" ]; then ok "chain_signature.py 存在"; else bad "chain_signature.py 存在"; fi

echo "== T-CS-1: 同一输入两次运行 -> 签名相同（确定性）=="
mk_fixture "$WORK/ab.json" ab
S1=$(sigof "$WORK/ab.json"); S2=$(sigof "$WORK/ab.json")
if [ -n "$S1" ]; then ok "输出了 set_sig（$S1）"; else bad "输出了 set_sig（为空）"; fi
check "两次运行签名相同" "$S2" "$S1"

echo "== T-CS-2: 链顺序不同但集合相同 -> 签名必须相同 =="
mk_fixture "$WORK/ba.json" ba
check "[A,B] 与 [B,A] 的集合签名相同" "$(sigof "$WORK/ba.json")" "$S1"

echo "== T-CS-3: 多一条链 -> 签名不同（条数变化必须被抓到）=="
mk_fixture "$WORK/abc.json" abc
S3=$(sigof "$WORK/abc.json")
if [ -n "$S3" ] && [ "$S3" != "$S1" ]; then ok "3 条链的签名 ≠ 2 条链的签名"; else bad "3 条链的签名 ≠ 2 条链的签名（实得 $S3 vs $S1）"; fi

echo "== T-CS-4: 条数相同但某个方法签名不同 -> 签名不同 =="
# 这是「不用条数当判据」的关键反例：aXb 与 ab 都是 2 条链，但其中一条的 callee 参数表不同。
mk_fixture "$WORK/aXb.json" aXb
S4=$(sigof "$WORK/aXb.json")
if [ -n "$S4" ] && [ "$S4" != "$S1" ]; then ok "方法签名不同 -> 集合签名不同"; else bad "方法签名不同 -> 集合签名不同（实得 $S4 vs $S1）"; fi
check "aXb 与 abc 也不相同" "$([ "$S4" != "$S3" ] && echo diff || echo same)" "diff"

echo "== T-CS-5: 报告链的条数 =="
N=$(python3 "$CS" "$WORK/abc.json" 2>/dev/null | sed -n 's/.*chains=\([0-9]*\).*/\1/p' | head -1)
check "abc.json 报告 chains=3" "$N" "3"

echo "== T-CS-6: 接受 rep 目录 / output 目录，不只是 json 文件路径 =="
mkdir -p "$WORK/repdir/output"
cp "$WORK/ab.json" "$WORK/repdir/output/puring-method-call-chain.json"
check "传 output 目录" "$(sigof "$WORK/repdir/output")" "$S1"
check "传 rep 目录"     "$(sigof "$WORK/repdir")"          "$S1"

echo "== T-CS-7: 路径不存在 / JSON 非法 -> 非零退出 =="
python3 "$CS" "$WORK/nope.json" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "不存在的路径 -> 非零退出 (rc=$RC)"; else bad "不存在的路径 -> 非零退出（实际 rc=0）"; fi
echo 'not json at all' > "$WORK/bad.json"
python3 "$CS" "$WORK/bad.json" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非法 JSON -> 非零退出 (rc=$RC)"; else bad "非法 JSON -> 非零退出（实际 rc=0）"; fi
echo '[]' > "$WORK/empty.json"
python3 "$CS" "$WORK/empty.json" >/dev/null 2>&1
check "空链列表 -> chains=0 且退出码 0" "$?" "0"
check "空链列表的 chains=0" "$(python3 "$CS" "$WORK/empty.json" 2>/dev/null | sed -n 's/.*chains=\([0-9]*\).*/\1/p')" "0"

echo "== T-CS-8: --json 输出可解析，且含每条链的签名（chain_signatures.json 的输入）=="
python3 "$CS" --json "$WORK/abc.json" > "$WORK/abc.json.out" 2>/dev/null
check "--json 退出码 0" "$?" "0"
python3 - "$WORK/abc.json.out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert isinstance(d, dict) and len(d) == 1, d
v = list(d.values())[0]
assert v["n_chains"] == 3, v
assert len(v["chain_sigs"]) == 3, v
assert len(set(v["chain_sigs"])) == 3, "同集合内不应有重复签名"
assert v["set_sig"] and len(v["set_sig"]) >= 12, v
print("  ✅ --json 结构正确（n_chains / chain_sigs / set_sig 齐备）")
PY
[ $? -eq 0 ] || bad "--json 结构正确"

echo "== T-CS-9: 真实数据——v3-validator/full/rep1 两次运行签名相同 =="
REAL="$REPO_ROOT/runs/v3-validator/full/rep1/output/puring-method-call-chain.json"
if [ -f "$REAL" ]; then
  R1=$(sigof "$REAL"); R2=$(sigof "$REAL")
  check "真实 rep 两次运行签名相同" "$R2" "$R1"
  check "真实 rep 链数 = 6" "$(python3 "$CS" "$REAL" | sed -n 's/.*chains=\([0-9]*\).*/\1/p')" "6"
else
  echo "  （跳过：$REAL 不在，runs/ 可能已清理）"
fi

echo "== T-CS-10: 真实反例——v3-qlexpress 三个 rep 的集合签名互不相同 =="
# 验收标准原文点名的反例：该工程的 puring 链数跨运行在 35/404/583 间波动。
Q=()
for r in 1 2 3; do
  f="$REPO_ROOT/runs/v3-qlexpress/full/rep$r/output/puring-method-call-chain.json"
  [ -f "$f" ] && Q+=("$(sigof "$f")")
done
if [ ${#Q[@]} -eq 3 ]; then
  U=$(printf '%s\n' "${Q[@]}" | sort -u | wc -l)
  check "3 个 rep 的集合签名互不相同（去重后仍为 3）" "$U" "3"
else
  echo "  （跳过：只找到 ${#Q[@]}/3 个 qlexpress rep）"
fi

# ---------------------------------------------------------------------------
# T-CS-11..13：聚合器把链签名写进 chains.csv（B3 的分层变量，SPEC2 §5.1）
#
# 为什么签名要进 chains.csv 而不是让 cmh_analysis.py 现场去 workdir 里算：
# §5.1 的分层变量是 (案例, **链签名**)，明确「不是 chain_index」。签名若只在批跑目录里
# 现算，那 runs/ 一被 R5 的磁盘闸门清掉，已 commit 的 RESULTS.md 就无法复算——
# 统计结论的可复现性不该依赖一个 git-ignored 的临时目录。
# 口径必须与 chain_signature.py **同源**：两处各写一遍 sha256 迟早漂移，
# 而漂移的后果是「同一条链被判成两条」，分层表被切碎、CMH 功效凭空消失且不报错。
# ---------------------------------------------------------------------------
AGG="$REPO_ROOT/scripts/aggregate_projection_results.py"

mk_mode_dir() {   # mk_mode_dir <mode-dir> <n_reps> <链定义: A|B>
  python3 - "$1" "$2" "$3" <<'PY'
import json, sys, pathlib
mode_dir, n, which = pathlib.Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
A = ["<org.a.A: void f()>", "<org.b.B: void g()>"]
Bc = ["<org.a.A: void f()>", "<org.c.C: int h(int)>"]
Cc = ["<org.a.A: void f()>", "<org.d.D: long k(long)>"]
chains = {"A": [A], "B": [Bc], "C": [Cc], "AB": [A, Bc]}[which]
for r in range(1, n + 1):
    rep = mode_dir / f"rep{r}"
    (rep / "output").mkdir(parents=True, exist_ok=True)
    (rep / "exit-status").write_text("0\n")
    (rep / "run.log").write_text("2026-12-09 10:00:00.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}\n")
    (rep / "output" / "llm-calls.txt").write_text("1")
    (rep / "jar-sha256.txt").write_text("aa" * 32 + "\n")
    # successStep = chain_len-1 -> 整链走通（StepFuzzRunner.java:135 的 i 从 1 起、L253 赋值）
    fcl = [{"methodCallList": c,
            "fuzzResultMap": {"CVE-X": {"successStep": len(c) - 1 if r % 2 else 0,
                                        "fuzzChainTime": 100,
                                        "fuzzStepList": [{}] * (len(c) - 1)}}}
           for c in chains]
    json.dump({"analysisTime": 1000, "fuzzTime": 2000, "totalSuccessStep": 1,
               "fuzzChainList": fcl}, (rep / "output" / "report.json").open("w"))
    # 同一批链也写成 puring 产物，供 T-CS-11 验证两处口径同源
    json.dump([{"chain": c, "vuls": ["CVE-X"], "stepScores": ["s"]} for c in chains],
              (rep / "output" / "puring-method-call-chain.json").open("w"))
PY
}

sig_col() {   # sig_col <chains.csv> -> 该文件 chain_sig 列的去重值（换行分隔）
  python3 - "$1" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
seen = []
for r in rows:
    v = r.get("chain_sig")
    if v not in seen:
        seen.append(v)
print("\n".join("" if v is None else v for v in seen))
PY
}

echo "== T-CS-11: chains.csv 含 chain_sig 列，且口径与 chain_signature.py 同源 =="
D="$WORK/agg1"; mk_mode_dir "$D" 2 A
python3 "$AGG" --mode-dir "$D" --mode full --reps 2 >/dev/null 2>&1
check "聚合退出码 0" "$?" "0"
if [ -f "$D/chains.csv" ]; then ok "chains.csv 产出"; else bad "chains.csv 产出"; fi
HDR=$(head -1 "$D/chains.csv")
case ",$HDR," in *,chain_sig,*) ok "表头含 chain_sig 列";; *) bad "表头含 chain_sig 列（实得 $HDR）";; esac
GOT=$(sig_col "$D/chains.csv")
if [ -n "$GOT" ] && [ "$GOT" != "None" ]; then ok "chain_sig 有值（$GOT）"; else bad "chain_sig 有值（实得 [$GOT]）"; fi
# 独立预言机：直接用 hashlib 按 §3.1 口径重算，不经由被测代码
WANT=$(python3 -c "
import hashlib
print(hashlib.sha256('\n'.join(['<org.a.A: void f()>','<org.b.B: void g()>']).encode()).hexdigest()[:16])")
check "chain_sig 等于独立重算的 sha256 前 16 位" "$GOT" "$WANT"
# 同源验证：chain_signature.py 对同一 rep 报出的单链签名必须逐字相同
CS_SIG=$(python3 "$CS" --json "$D/rep1/output/puring-method-call-chain.json" 2>/dev/null \
         | python3 -c "import json,sys; print(list(json.load(sys.stdin).values())[0]['chain_sigs'][0])")
check "与 chain_signature.py 的单链签名逐字相同（口径同源）" "$GOT" "$CS_SIG"

echo "== T-CS-12: 同链跨 rep 签名相同、异链签名不同（分层变量的确定性）=="
D2="$WORK/agg2"; mk_mode_dir "$D2" 3 AB
python3 "$AGG" --mode-dir "$D2" --mode full --reps 3 >/dev/null 2>&1
check "两条链的聚合退出码 0" "$?" "0"
N_UNIQ=$(sig_col "$D2/chains.csv" | sort -u | grep -c . )
check "3 rep × 2 链 -> chain_sig 去重后恰 2 个（跨 rep 稳定）" "$N_UNIQ" "2"
N_ROW=$(python3 -c "import csv;print(len(list(csv.DictReader(open('$D2/chains.csv')))))")
check "行数仍为 6（加列没有增删行）" "$N_ROW" "6"
D3="$WORK/agg3"; mk_mode_dir "$D3" 1 C
python3 "$AGG" --mode-dir "$D3" --mode full --reps 1 >/dev/null 2>&1
SC=$(sig_col "$D3/chains.csv" | head -1)
if [ -n "$SC" ] && ! sig_col "$D2/chains.csv" | grep -qx "$SC"; then
  ok "换一条新链 -> 签名不在原集合内（签名不是常数）"
else
  bad "换一条新链 -> 签名不在原集合内（实得 [$SC]）"
fi
# 反向也要验：只断言「不同」时，一个每次返回随机值的实现同样能通过。
DA="$WORK/aggA"; mk_mode_dir "$DA" 1 A
python3 "$AGG" --mode-dir "$DA" --mode full --reps 1 >/dev/null 2>&1
SA=$(sig_col "$DA/chains.csv" | head -1)
if sig_col "$D2/chains.csv" | grep -qx "$SA"; then
  ok "同一条链 A 在另一个 mode-dir 里签名相同（不是随机值）"
else
  bad "同一条链 A 在另一个 mode-dir 里签名相同（实得 [$SA]）"
fi

echo "== T-CS-13: methodCallList 缺失或为空 -> 非零退出（错误的分层标签会静默切碎 CMH）=="
D4="$WORK/agg4"; mk_mode_dir "$D4" 1 A
python3 - "$D4/rep1/output/report.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
del d["fuzzChainList"][0]["methodCallList"]
json.dump(d, open(sys.argv[1], "w"))
PY
rm -f "$D4/chains.csv" "$D4/steps.csv" "$D4/summary.json"
python3 "$AGG" --mode-dir "$D4" --mode full --reps 1 >"$WORK/13a.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "methodCallList 缺失 -> 非零退出 (rc=$RC)"; else bad "methodCallList 缺失 -> 非零退出（rc=0）"; fi
noent(){ if [ -e "$1" ]; then bad "$2"; else ok "$2"; fi; }
noent "$D4/chains.csv" "缺签名时不产出 chains.csv（半成品比没有更危险）"
has "$WORK/13a.log" "methodCallList" "报错点名了缺失的字段"
D5="$WORK/agg5"; mk_mode_dir "$D5" 1 A
python3 - "$D5/rep1/output/report.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["fuzzChainList"][0]["methodCallList"] = []
json.dump(d, open(sys.argv[1], "w"))
PY
python3 "$AGG" --mode-dir "$D5" --mode full --reps 1 >"$WORK/13b.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "methodCallList 为空列表 -> 非零退出 (rc=$RC)"; else bad "methodCallList 为空列表 -> 非零退出（rc=0）"; fi
if grep -q 'Traceback' "$WORK/13a.log" "$WORK/13b.log"; then bad "报错是校验信息而非 Python traceback"
else ok "报错是校验信息而非 Python traceback"; fi

echo "== T-CS-14: 单链签名必须**顺序敏感**（只有集合签名才排序）=="
# 调用链 A->B 与 B->A 是两条不同的链。若 hash_methods 悄悄对方法序列排序，
# 两者会拿到同一个签名、被并进同一个 CMH 层，功效静默下降且不报错。
# 与 T-CS-2 正好相反：那里要求「链的顺序」不影响**集合**签名，这里要求
# 「方法的顺序」必须影响**单链**签名——两个方向都得钉住，少一个就有漂移空间。
mk_rev() {   # mk_rev <mode-dir> <正序|逆序>
  python3 - "$1" "$2" <<'PY'
import json, sys, pathlib
mode_dir, rev = pathlib.Path(sys.argv[1]), sys.argv[2] == "rev"
m = ["<org.a.A: void f()>", "<org.b.B: void g()>"]
if rev:
    m = list(reversed(m))
rep = mode_dir / "rep1"
(rep / "output").mkdir(parents=True, exist_ok=True)
(rep / "exit-status").write_text("0\n")
(rep / "run.log").write_text("2026-12-09 10:00:00.000  INFO 1 --- [main] GPTSolver : the gpt answer: {}\n")
(rep / "output" / "llm-calls.txt").write_text("1")
(rep / "jar-sha256.txt").write_text("aa" * 32 + "\n")
json.dump({"analysisTime": 1, "fuzzTime": 1, "totalSuccessStep": 1,
           "fuzzChainList": [{"methodCallList": m,
                              "fuzzResultMap": {"CVE-X": {"successStep": 1, "fuzzChainTime": 1,
                                                          "fuzzStepList": [{}]}}}]},
          (rep / "output" / "report.json").open("w"))
json.dump([{"chain": m, "vuls": ["CVE-X"], "stepScores": ["s"]}],
          (rep / "output" / "puring-method-call-chain.json").open("w"))
PY
}
DF="$WORK/fwd"; DR="$WORK/rev"; mk_rev "$DF" fwd; mk_rev "$DR" rev
python3 "$AGG" --mode-dir "$DF" --mode full --reps 1 >/dev/null 2>&1
python3 "$AGG" --mode-dir "$DR" --mode full --reps 1 >/dev/null 2>&1
SF=$(sig_col "$DF/chains.csv" | head -1); SR=$(sig_col "$DR/chains.csv" | head -1)
if [ -n "$SF" ] && [ -n "$SR" ] && [ "$SF" != "$SR" ]; then
  ok "方法序列倒转 -> 单链签名不同（$SF ≠ $SR）"
else
  bad "方法序列倒转 -> 单链签名不同（实得 [$SF] vs [$SR]）"
fi
# 但这两条链构成的**集合**签名在单链集合内仍各自唯一，且 chain_signature.py 的
# 集合签名对「链的顺序」不敏感（T-CS-2 已验）；这里验两个口径同源到同一条链上。
CF=$(python3 "$CS" --json "$DF/rep1/output/puring-method-call-chain.json" 2>/dev/null \
     | python3 -c "import json,sys; print(list(json.load(sys.stdin).values())[0]['chain_sigs'][0])")
check "逆序链在 chain_signature.py 下同样得到 $SR" \
      "$(python3 "$CS" --json "$DR/rep1/output/puring-method-call-chain.json" 2>/dev/null \
        | python3 -c "import json,sys; print(list(json.load(sys.stdin).values())[0]['chain_sigs'][0])")" "$SR"
check "正序链两口径逐字相同" "$SF" "$CF"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
