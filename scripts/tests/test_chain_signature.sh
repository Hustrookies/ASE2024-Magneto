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

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
