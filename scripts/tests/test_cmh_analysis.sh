#!/usr/bin/env bash
# B3 验收测试：cmh_analysis.py —— 按 (案例, 链签名) 分层的 Cochran–Mantel–Haenszel 检验。
#
# 对应 SPEC2.md §4 B3 验收标准与 §5 全文：
#   §5.1 观测单元 = 单 rep 在单 (案例, 链签名) 上「该链是否走通」；分层变量 = (案例, **链签名**)
#        而不是 chain_index；主要分析 = CMH；效应量 = 层加权 RD + 95% CI
#   §5.2 四类互斥判定标签；只有「证据不足」算未达标
#   §5.3 某 (案例, 臂) 有效 rep n<18 -> 整体剔除，不得用不等样本量硬凑
#
# 为什么用 Simpson 反转当预言机（T-CMH-2）：CMH 的全部意义就是分层。一个把所有数据
# 粗合并的实现会得到**反号**的 RD 而照样跑通、照样输出一个像样的 p 值。只断言
# 「p 值在 [0,1]」这类性质是抓不到它的——必须造一个分层与合并结论相反的数据。
#
# 为什么单链签名而不是 chain_index：validator 有 6 条 puring 链但只 fuzz 前 2 条，
# 两臂的第 0 条未必是同一条链（SPEC2 §3.1）。用 index 分层会把不同的链并进同一层。
#
# 用法：scripts/tests/test_cmh_analysis.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CMH="$REPO_ROOT/scripts/cmh_analysis.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if [ -f "$1" ] && grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
noent(){ if [ -e "$1" ]; then bad "$2"; else ok "$2"; fi; }
# 反向断言必须先判文件存在：`[ -f ] && grep -q` 在文件缺失时短路成 false，
# 断言会空过——B2 的 T-CE-2 与 B3 的 T-CE-6 都因为这个验出过假绿。
nohas(){ if [ ! -f "$1" ]; then bad "$3（文件 $1 不存在，断言无意义）"
         elif grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
# 浮点比较：$1 描述 $2 实得 $3 期望 $4 容差
near(){ python3 -c "
import sys
got, want, tol = float(sys.argv[1]), float(sys.argv[2]), float(sys.argv[3])
sys.exit(0 if abs(got-want) <= tol else 1)" "$2" "$3" "$4" \
  && ok "$1" || bad "$1 (期望 $3±$4 实得 $2)"; }

# mk_ev <evidence-dir> <pair> <arm> <chain_sig> <n_reps> <n_success> <chain_len>
# 追加式：同一 (pair, arm) 可多次调用以叠加多条链。
mk_ev() {
  python3 - "$@" <<'PY'
import csv, sys, pathlib
ev, pair, arm, sig, n, nsucc, clen = sys.argv[1:8]
n, nsucc, clen = int(n), int(nsucc), int(clen)
d = pathlib.Path(ev) / pair / arm
d.mkdir(parents=True, exist_ok=True)
f = d / "chains.csv"
cols = ["mode", "rep", "chain_index", "chain_sig", "vul_name", "chain_len",
        "success_step", "fuzz_chain_time_ms"]
new = not f.exists()
rows = []
for r in range(1, n + 1):
    # success_step == chain_len-1 -> 走通（StepFuzzRunner.java:135 的 i 从 1 起，L253 赋值）
    rows.append({"mode": arm, "rep": r, "chain_index": 0, "chain_sig": sig,
                 "vul_name": "CVE-X", "chain_len": clen,
                 "success_step": clen - 1 if r <= nsucc else 0,
                 "fuzz_chain_time_ms": 100})
with f.open("a" if not new else "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=cols)
    if new:
        w.writeheader()
    w.writerows(rows)
PY
}

# jq-ish：从 --out 的 JSON 里取一个字段
jget() { python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
for k in sys.argv[2].split('.'):
    d = d[int(k)] if isinstance(d,list) else d.get(k)
    if d is None: break
print(d)" "$1" "$2"; }

echo "== 前置 =="
if [ -f "$CMH" ]; then ok "cmh_analysis.py 存在"; else bad "cmh_analysis.py 存在（脚本未创建）"; fi

echo "== T-CMH-1: 单层时 CMH 退化为该 2x2 表的 Yates 卡方，RD 退化为裸风险差 =="
# 单层是能用独立公式手算的情形：CMH 的 Σ 只有一项，层加权 RD 的权重约掉。
# 预言机用另一条代码路径（直接写死 2x2 公式），不复用被测实现的累加器。
E="$WORK/e1"; mk_ev "$E" caseP off S1 20 5 4; mk_ev "$E" caseP full S1 20 15 4
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/1.json" >"$WORK/1.log" 2>&1
check "单层分析退出码 0" "$?" "0"
RD=$(jget "$WORK/1.json" rd)
near "RD = 15/20 - 5/20 = 0.5" "$RD" 0.5 1e-9
P=$(jget "$WORK/1.json" p_value)
CHI=$(jget "$WORK/1.json" cmh_chi2)
# 独立预言机：Yates 校正的 Pearson 卡方
EXP=$(python3 -c "
a,b,c,d = 15,5,5,15          # treat 成功/失败, control 成功/失败
n1,n0 = a+b, c+d; m1,m0 = a+c, b+d; N = n1+n0
e = n1*m1/N
v = n1*n0*m1*m0/(N*N*(N-1))
print(f'{((abs(a-e)-0.5)**2)/v:.10f}')")
near "CMH 卡方 = 单层 Yates 卡方（独立公式）" "$CHI" "$EXP" 1e-9
P2=$(python3 -c "import math;print(math.erfc(math.sqrt($EXP/2)))")
near "p = erfc(sqrt(chi2/2))（χ²₁ 上尾）" "$P" "$P2" 1e-12
# 手算量级校验：a=15,b=5,c=5,d=15 -> E=10, V=20^4/(40^2*39)=2.5641,
# χ²=(|15-10|-0.5)²/2.5641=7.898, p=erfc(√3.949)=0.00495。
# 这条独立于上面两条（那两条验的是公式一致性，这条验的是数值尺度没整体错一个量级）。
near "p ≈ 0.00495（手算量级）" "$P" 0.00495 5e-5
check "层数 = 1" "$(jget "$WORK/1.json" n_strata_used)" "1"

echo "== T-CMH-2: 分层真的发生 —— Simpson 反转下 RD 与粗合并反号 =="
# 构造：两个层各自 RD = +0.10，但样本量交叉倾斜，粗合并后 RD = -0.38。
# 粗合并（错）: treat (18+8)/100 = 26%, control (1+63)/100 = 64% -> RD = -0.38
# 分层（对）  : 两层都 +0.10, MH 权重相等 -> RD = +0.10
# 一个把数据粗合并的实现会得到**负号** RD，照样输出一个像样的 p 值——只有这个用例能抓到。
E="$WORK/e2"; mk_ev "$E" caseP off S1 10 1 3; mk_ev "$E" caseP full S1 90 18 3
mk_ev "$E" caseP off S2 90 63 3; mk_ev "$E" caseP full S2 10 8 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/2.json" >"$WORK/2.log" 2>&1
# 该用例 CI 宽度 0.35 ≥ 0.15 且 p≥0.05 -> §5.2 第四类「证据不足」-> 退出码 2（设计如此）。
check "Simpson 用例退出码 2（判定为证据不足，非分析失败）" "$?" "2"
RD2=$(jget "$WORK/2.json" rd)
CRUDE=$(python3 -c "print((18+8)/100 - (1+63)/100)")
near "粗合并 RD = -0.38（这就是分层要避开的错误答案）" "$CRUDE" -0.38 1e-9
if python3 -c "import sys;sys.exit(0 if float(sys.argv[1])>0 else 1)" "$RD2"; then
  ok "分层 RD 为正（+$(printf '%.3f' "$RD2")），与粗合并反号 -> 分层确实生效"
else
  bad "分层 RD 为正（实得 $RD2；粗合并为 $CRUDE）"
fi
near "分层 RD ≈ +0.10（两层各 +0.10、MH 权重相等）" "$RD2" 0.10 1e-9
check "层数 = 2" "$(jget "$WORK/2.json" n_strata_used)" "2"
# 反向：把分层变量换成 chain_index 会把 S1/S2 当成同一层（两条链都是 chain_index=0），
# 于是退化成粗合并。这里验脚本用的是 chain_sig 而不是 chain_index。
E2I="$WORK/e2i"; mkdir -p "$E2I/caseP/full" "$E2I/caseP/off"
python3 - "$E" "$E2I" <<'PY'
import csv, sys, pathlib
src, dst = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
for arm in ("full", "off"):
    rows = list(csv.DictReader((src / "caseP" / arm / "chains.csv").open()))
    for r in rows:
        r["chain_index"] = 0          # 两条链塌成同一个 index
    with (dst / "caseP" / arm / "chains.csv").open("w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=rows[0].keys()); w.writeheader(); w.writerows(rows)
PY
python3 "$CMH" --evidence "$E2I" --treat full --control off --min-n 1 \
        --out "$WORK/2i.json" >/dev/null 2>&1
check "chain_index 全为 0 时层数仍为 2（分层按 chain_sig 而非 index）" \
      "$(jget "$WORK/2i.json" n_strata_used)" "2"
near "按 chain_sig 分层的 RD 不受 index 塌陷影响" "$(jget "$WORK/2i.json" rd)" 0.10 1e-9

echo "== T-CMH-3: 二值化口径 success_step == chain_len-1（且只有这一条规则能过）=="
# 源码依据：步循环 `for (int i = 1; i < methodCallChain.size(); i++)`（StepFuzzRunner.java:135）
# -> 长度 L 的链有 L-1 步；`setSuccessStepNum(i)`（L253）是**赋值不是累加**，记最后一个成功步的
# 下标；失败即 break（L258）。故 success_step == L-1 ⟺ 整链走通。
# 实测 B2 全部 150 条 (rep,链,vul)：本规则与「len(fuzzStepList)==L-1」两条独立推导 150/150 一致。
#
# fixture 特意造成「RD 恰好只在正确规则下等于 1.0」：
#   cB: off success_step=0 (L=5, 未走通) vs full success_step=4 (L=5, 走通)  -> +1
#   cD: off success_step=1 (L=5, 未走通) vs full success_step=4 (L=5, 走通)  -> +1
# 若规则误写成 `success_step > 0`：cD 两侧都算成功 -> RD=0，总体 0.5 ≠ 1.0
# 若规则误写成 `success_step == chain_len`：四处全不算走通 -> RD=0 ≠ 1.0
mk_raw() {   # mk_raw <evidence> <pair> <arm> <sig> <chain_len> <success_step>...
  python3 - "$@" <<'PY'
import csv, sys, pathlib
ev, pair, arm, sig, clen = sys.argv[1:6]
clen = int(clen)
steps = [int(x) for x in sys.argv[6:]]
d = pathlib.Path(ev) / pair / arm
d.mkdir(parents=True, exist_ok=True)
f = d / "chains.csv"
cols = ["mode", "rep", "chain_index", "chain_sig", "vul_name", "chain_len",
        "success_step", "fuzz_chain_time_ms"]
new = not f.exists()
with f.open("w" if new else "a", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=cols)
    if new:
        w.writeheader()
    for i, ss in enumerate(steps, start=1):
        w.writerow({"mode": arm, "rep": i, "chain_index": 0, "chain_sig": sig,
                    "vul_name": "CVE-X", "chain_len": clen, "success_step": ss,
                    "fuzz_chain_time_ms": 100})
PY
}
E="$WORK/e3"
mk_raw "$E" cB off SB 5 0 0 0;  mk_raw "$E" cB full SB 5 4 4 4
mk_raw "$E" cD off SD 5 1 1 1;  mk_raw "$E" cD full SD 5 4 4 4
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 3 \
        --out "$WORK/3.json" >/dev/null 2>&1
check "二值化用例退出码 0" "$?" "0"
near "RD = 1.0（success_step=4/L=5 判走通，0 与 1 判未走通）" "$(jget "$WORK/3.json" rd)" 1.0 1e-9
# 反向对照：全都不走通时 RD 必须为 0（证明 1.0 不是常数）
E3B="$WORK/e3b"
mk_raw "$E3B" cB off SB 5 0 0 0; mk_raw "$E3B" cB full SB 5 3 3 3
mk_raw "$E3B" cD off SD 5 1 1 1; mk_raw "$E3B" cD full SD 5 3 3 3
python3 "$CMH" --evidence "$E3B" --treat full --control off --min-n 3 \
        --out "$WORK/3b.json" >/dev/null 2>&1
near "两侧都只到 success_step=3/L=5 -> RD = 0.0（不是常数 1.0）" "$(jget "$WORK/3b.json" rd)" 0.0 1e-9

echo "== T-CMH-4: §5.3 缺轮处置 —— n<阈值的 (案例,臂) 整体剔除，不得硬凑 =="
E="$WORK/e4"
mk_ev "$E" caseOK off S1 20 5 3;  mk_ev "$E" caseOK full S1 20 15 3
mk_ev "$E" caseSHORT off S1 20 5 3; mk_ev "$E" caseSHORT full S1 7 6 3   # full 侧 n=7 <18
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/4.json" >"$WORK/4.log" 2>&1
check "缺轮用例退出码 0（有一个案例仍可用）" "$?" "0"
check "caseSHORT 被整体剔除：层数 = 1" "$(jget "$WORK/4.json" n_strata_used)" "1"
check "剔除记录在案（dropped 列表长度 1）" "$(jget "$WORK/4.json" n_dropped_cells)" "1"
has "$WORK/4.log" "caseSHORT" "告警点名了被剔除的案例"
has "$WORK/4.log" "n=7" "告警说明了实际轮数（7 < 18）"
# 剔除后 RD 只由 caseOK 贡献 = 0.5，不是把 7 轮混进去的加权值
near "剔除后 RD = 0.5（未把 7 轮硬凑进来）" "$(jget "$WORK/4.json" rd)" 0.5 1e-9
# 两臂都不足 -> 该案例退出，且案例级一致性表分母随之变小
E="$WORK/e4b"
mk_ev "$E" caseOK off S1 20 5 3; mk_ev "$E" caseOK full S1 20 15 3
mk_ev "$E" caseGONE off S1 3 1 3; mk_ev "$E" caseGONE full S1 3 2 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/4b.json" >/dev/null 2>&1
check "案例数 = 1（caseGONE 退出分层）" "$(jget "$WORK/4b.json" n_cases)" "1"

echo "== T-CMH-5: §5.2 四类标签各就各位 =="
mk5() {   # mk5 <dir> <treat_succ> <control_succ>  5 个案例各 1 层、各 20 轮
  local D="$1" T="$2" C="$3" i
  for i in 1 2 3 4 5; do
    mk_ev "$D" "case$i" off  "S$i" 20 "$C" 3
    mk_ev "$D" "case$i" full "S$i" 20 "$T" 3
  done
}
E="$WORK/l1"; mk5 "$E" 18 5
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/l1.json" >/dev/null 2>&1
check "强正效应 -> 标签「显著正向」" "$(jget "$WORK/l1.json" label)" "显著正向"
check "  且退出码 0（达标）" "$?" "0"
check "  5/5 案例方向一致" "$(jget "$WORK/l1.json" cases_consistent)" "5"
if python3 -c "import json,sys;sys.exit(0 if json.load(open(sys.argv[1]))['p_value']<0.05 else 1)" "$WORK/l1.json"
then ok "  p < 0.05"; else bad "  p < 0.05"; fi

E="$WORK/l2"; mk5 "$E" 5 18
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/l2.json" >/dev/null 2>&1
check "强负效应 -> 标签「显著负向」" "$(jget "$WORK/l2.json" label)" "显著负向"
if python3 -c "import json,sys;sys.exit(0 if json.load(open(sys.argv[1]))['rd']<0 else 1)" "$WORK/l2.json"
then ok "  RD < 0"; else bad "  RD < 0"; fi

E="$WORK/l3"; mk5 "$E" 1 1
for i in 1 2 3 4 5; do :; done
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/l3.json" >/dev/null 2>&1
check "零效应 + 窄区间 -> 标签「无显著效应」" "$(jget "$WORK/l3.json" label)" "无显著效应"
W=$(jget "$WORK/l3.json" ci_width)
if python3 -c "import sys;sys.exit(0 if float(sys.argv[1])<0.15 else 1)" "$W"
then ok "  95% CI 宽度 $W < 0.15"; else bad "  95% CI 宽度 $W < 0.15"; fi
if python3 -c "import json,sys;sys.exit(0 if json.load(open(sys.argv[1]))['p_value']>=0.05 else 1)" "$WORK/l3.json"
then ok "  p ≥ 0.05"; else bad "  p ≥ 0.05"; fi

E="$WORK/l4"
python3 "$CMH" --evidence "$WORK/e2" --treat full --control off --min-n 1 \
        --out "$WORK/l4.json" >/dev/null 2>&1
check "宽区间 + 不显著 -> 标签「证据不足」" "$(jget "$WORK/l4.json" label)" "证据不足"
python3 "$CMH" --evidence "$WORK/e2" --treat full --control off --min-n 1 \
        --out "$WORK/l4b.json" >/dev/null 2>&1
check "  证据不足 -> 退出码 2（未达标，可被门禁机械判定）" "$?" "2"
W4=$(jget "$WORK/l4.json" ci_width)
if python3 -c "import sys;sys.exit(0 if float(sys.argv[1])>=0.15 else 1)" "$W4"
then ok "  95% CI 宽度 $W4 ≥ 0.15"; else bad "  95% CI 宽度 $W4 ≥ 0.15"; fi

echo "== T-CMH-6: §5.2 的覆盖缺口 —— p<0.05 且 RD>0 但案例方向 <4/5 =="
# §5.2 声称四类「互斥且穷尽」，但「显著正向」要求 ≥4/5 案例一致，而三、四类都要求 p≥0.05，
# 于是 p<0.05 ∧ RD>0 ∧ 3/5 一致落不进任何一类。这是 SPEC 的缺口，必须在 PREREG 里裁定，
# 不能等到看见数据再挑。此处验实现按裁定走：归入「证据不足」（唯一非达标的类）。
E="$WORK/gap"
for i in 1 2 3; do mk_ev "$E" "case$i" off "S$i" 20 0 3; mk_ev "$E" "case$i" full "S$i" 20 20 3; done
for i in 4 5; do mk_ev "$E" "case$i" off "S$i" 20 20 3; mk_ev "$E" "case$i" full "S$i" 20 0 3; done
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/gap.json" >"$WORK/gap.log" 2>&1
RC=$?
if python3 -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(0 if d['p_value']<0.05 and d['rd']>0 else 1)" "$WORK/gap.json"
then ok "  前置成立：p<0.05 且 RD>0"; else bad "  前置成立：p<0.05 且 RD>0（用例造错了）"; fi
check "  案例方向一致数 = 3（<4/5）" "$(jget "$WORK/gap.json" cases_consistent)" "3"
check "  落入「证据不足」而非「显著正向」" "$(jget "$WORK/gap.json" label)" "证据不足"
check "  退出码 2（未达标）" "$RC" "2"
has "$WORK/gap.log" "4/5" "告警说明了是案例一致性门槛未过（而非 p 值）"

echo "== T-CMH-7: 案例级一致性只作描述性报告，不参与检验 =="
E="$WORK/e7"; mk5 "$E" 18 5
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/7.json" --md "$WORK/7.md" >/dev/null 2>&1
check "退出码 0" "$?" "0"
has "$WORK/7.md" "描述性" "MD 里把案例级一致性标注为描述性检查"
has "$WORK/7.md" "0.0625" "MD 说明了 n=5 时置换检验最小 p=0.0625（为何不能当检验用）"
check "案例表条数 = 5" "$(jget "$WORK/7.json" n_cases)" "5"

echo "== T-CMH-8: 硬失败 —— 数据不可用时不产出结论 =="
python3 "$CMH" --evidence "$WORK/nope" --treat full --control off --out "$WORK/8a.json" >/dev/null 2>&1
RC=$?; if [ "$RC" -eq 1 ]; then ok "evidence 目录不存在 -> rc=1"; else bad "evidence 目录不存在 -> rc=1（实得 $RC）"; fi
noent "$WORK/8a.json" "  不产出 JSON（半成品结论比没有更危险）"
E="$WORK/e8b"; mk_ev "$E" caseP off S1 20 5 3; mk_ev "$E" caseP full S1 20 15 3
python3 "$CMH" --evidence "$E" --treat nosucharm --control off --out "$WORK/8b.json" >"$WORK/8b.log" 2>&1
RC=$?; if [ "$RC" -eq 1 ]; then ok "未知臂名 -> rc=1"; else bad "未知臂名 -> rc=1（实得 $RC）"; fi
has "$WORK/8b.log" "nosucharm" "  报错点名了不存在的臂"
noent "$WORK/8b.json" "  不产出 JSON"
# 只有一个臂 -> 无从比较
E="$WORK/e8c"; mk_ev "$E" caseP full S1 20 15 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 --out "$WORK/8c.json" >"$WORK/8c.log" 2>&1
RC=$?; if [ "$RC" -eq 1 ]; then ok "控制臂完全缺数据 -> rc=1"; else bad "控制臂完全缺数据 -> rc=1（实得 $RC）"; fi
if grep -q 'Traceback' "$WORK/8b.log" "$WORK/8c.log" 2>/dev/null; then bad "  报错是校验信息而非 traceback"
else ok "  报错是校验信息而非 traceback"; fi

echo "== T-CMH-9: chains.csv 缺 chain_sig 列 -> 硬失败（分层变量缺失）=="
E="$WORK/e9"; mk_ev "$E" caseP off S1 20 5 3; mk_ev "$E" caseP full S1 20 15 3
python3 - "$E" <<'PY'
import csv, sys, pathlib
for arm in ("full", "off"):
    f = pathlib.Path(sys.argv[1]) / "caseP" / arm / "chains.csv"
    rows = list(csv.DictReader(f.open()))
    cols = [c for c in rows[0].keys() if c != "chain_sig"]
    with f.open("w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=cols, extrasaction="ignore")
        w.writeheader(); w.writerows(rows)
PY
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 --out "$WORK/9.json" >"$WORK/9.log" 2>&1
RC=$?; if [ "$RC" -eq 1 ]; then ok "缺 chain_sig 列 -> rc=1 (rc=$RC)"; else bad "缺 chain_sig 列 -> rc=1（实得 $RC）"; fi
has "$WORK/9.log" "chain_sig" "  报错点名缺失的列"
noent "$WORK/9.json" "  不产出 JSON"

echo "== T-CMH-10: 真实数据冒烟 —— B2 的 dec-screen 证据（18 对 × off/full × 3 轮）=="
REAL="$REPO_ROOT/experiments/dec-screen/tree"
if [ -d "$REAL" ]; then
  # B2 每臂只有 3 轮，--min-n 18 会把一切剔光；这里用 --min-n 3 只为验脚本能跑通真实产物。
  # B2 不是为 CMH 设计的（判据②已把断点率 100% 的对筛掉），此处的 p 值**不是**研究结论。
  python3 "$CMH" --evidence "$REAL" --treat full --control off --min-n 3 \
          --out "$WORK/10.json" --md "$WORK/10.md" >"$WORK/10.log" 2>&1
  RC=$?
  if [ "$RC" -eq 0 ] || [ "$RC" -eq 2 ]; then ok "真实证据上跑通（rc=$RC）"; else bad "真实证据上跑通（rc=$RC）"; fi
  [ -s "$WORK/10.json" ] && ok "产出了非空 JSON" || bad "产出了非空 JSON"
  [ -s "$WORK/10.md" ]   && ok "产出了非空 MD"   || bad "产出了非空 MD"
  NS=$(jget "$WORK/10.json" n_strata_used)
  if [ "${NS:-0}" -ge 1 ] 2>/dev/null; then ok "真实数据上层数 = $NS（≥1）"; else bad "真实数据上层数 ≥1（实得 [$NS]）"; fi
  # 真实链签名是 16 位十六进制，不是 fixture 里的 S1/S2
  python3 -c "
import json,re,sys
d=json.load(open(sys.argv[1]))
sigs=[s['chain_sig'] for s in d.get('strata',[])]
assert sigs, '没有层明细'
assert all(re.fullmatch(r'[0-9a-f]{16}', s) for s in sigs), sigs[:3]
print('  ✅ 层明细里的 chain_sig 均为 16 位十六进制（与 §3.1 口径一致）')
" "$WORK/10.json" || bad "层明细里的 chain_sig 均为 16 位十六进制"
else
  echo "  （跳过：$REAL 不在）"
fi

echo "== T-CMH-11: 某层在一臂只有 1 轮 -> 该层退出 CMH 与 RD 并被点名告警 =="
# 层加权 RD 的方差用无偏二项方差 p·q/(n-1)，n=1 时无定义。把该层同时从点估计与方差里
# 剔掉是唯一对称的处置：只剔方差会低估不确定性，硬套公式则要么除零要么得到一个假数。
# 真实数据里这会发生——某条链可能只在某一臂的个别 rep 里出现（full-noinject 是新臂）。
E="$WORK/e11"
mk_raw "$E" caseP off  S1 3 0 0 0 0 0     # 5 轮，success_step=0 ≠ L-1=2 -> 全未走通
mk_raw "$E" caseP full S1 3 2 2 2 2 2     # 5 轮全走通 -> 该层 RD = +1.0
mk_raw "$E" caseP off  S2 3 2              # 该层 off 侧只有 1 轮 -> 方差无定义，须剔除
mk_raw "$E" caseP full S2 3 0 0 0 0 0      # 若被误纳入，该层 RD = -1.0，会把总体拉到 0.5
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/11.json" >"$WORK/11.log" 2>&1
check "含 n=1 层时退出码 0（其余层仍可用）" "$?" "0"
check "n=1 的层被剔除：层数 = 1" "$(jget "$WORK/11.json" n_strata_used)" "1"
check "剔除计数 = 1" "$(jget "$WORK/11.json" n_strata_dropped_thin)" "1"
has "$WORK/11.log" "S2" "告警点名了被剔除的链签名"
# 两层 RD 反号是刻意的：若 S2 被误纳入，MH 权重 2.5 与 0.833 会把总体拉到 +0.5。
near "RD = +1.0（S2 确已剔除，未把 -1.0 混进来）" "$(jget "$WORK/11.json" rd)" 1.0 1e-9

echo "== T-CMH-12: 报告「被 fuzz 的链子集」是否两臂一致（判据③ 测不到的那层）=="
# B2 判据③ 比的是 puring **候选池**的集合签名，而 --chains 2 只 fuzz 其中 2 条。
# 实测 RuoYi（22 条 puring 链）：off 臂 3 轮抽中 3 条不同链、full 臂 2 条，
# 于是有一条链只在 off 臂出现过。候选池稳定 ≠ 被 fuzz 的子集稳定，
# 而后者才是两臂真正被比较的对象。这件事必须被**报告出来**，不能靠分层悄悄吸收掉。
E="$WORK/e12"
mk_raw "$E" caseP off  S1 3 1 1 1; mk_raw "$E" caseP off S2 3 1        # off 多抽中一条 S2（rep4）
mk_raw "$E" caseP full S1 3 2 2 2 2                                     # full 四轮都是 S1
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/12.json" --md "$WORK/12.md" >"$WORK/12.log" 2>&1
check "退出码 0" "$?" "0"
check "caseP 的 off 臂抽中 2 条不同链" "$(jget "$WORK/12.json" chain_selection.0.n_sigs_control)" "2"
check "caseP 的 full 臂抽中 1 条" "$(jget "$WORK/12.json" chain_selection.0.n_sigs_treat)" "1"
check "标记为两臂不一致" "$(jget "$WORK/12.json" chain_selection.0.subsets_match)" "False"
has "$WORK/12.log" "被 fuzz 的链子集" "告警用的是子集不一致的专属措辞（不与薄层告警混淆）"
has "$WORK/12.log" "caseP" "  且点名了案例"
has "$WORK/12.log" "S2" "  且点名了只在一臂出现的链签名"
has "$WORK/12.md" "被 fuzz" "MD 里有被 fuzz 子集稳定性的小节"
# 一致时不得误报
E="$WORK/e12b"
mk_raw "$E" caseQ off  S1 3 1 1 1; mk_raw "$E" caseQ full S1 3 2 2 2
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/12b.json" >"$WORK/12b.log" 2>&1
check "两臂子集一致时 subsets_match=True" "$(jget "$WORK/12b.json" chain_selection.0.subsets_match)" "True"
if grep -q "只在.*臂出现\|被 fuzz 的链子集.*不一致" "$WORK/12b.log"; then
  bad "两臂子集一致时不应告警"
else
  ok "两臂子集一致时不告警（不是恒定报警）"
fi
# 条数相同但链不同 —— §3.1 点名的失效模式（"条数相同不代表是同一条链"）。
# 只比条数的实现会在这里静默放过，而两臂其实比较的根本不是同一批链。
E="$WORK/e12c"
mk_raw "$E" caseR off  S1 3 1 1 1; mk_raw "$E" caseR off  S2 3 1 1
mk_raw "$E" caseR full S1 3 2 2 2; mk_raw "$E" caseR full S3 3 2 2
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 1 \
        --out "$WORK/12d.json" >"$WORK/12d.log" 2>&1
check "两臂各 2 条但集合不同 -> n_sigs 相等" "$(jget "$WORK/12d.json" chain_selection.0.n_sigs_treat)" "2"
check "  仍必须判为不一致" "$(jget "$WORK/12d.json" chain_selection.0.subsets_match)" "False"
has "$WORK/12d.log" "被 fuzz 的链子集" "  并给出专属告警"
check "  仅 treat 独有的链 = S3" "$(jget "$WORK/12d.json" chain_selection.0.only_treat.0)" "S3"
check "  仅 control 独有的链 = S2" "$(jget "$WORK/12d.json" chain_selection.0.only_control.0)" "S2"
# 真实数据上必须能算出这个诊断（B2 的 RuoYi 就是已知的不一致案例）
REAL="$REPO_ROOT/experiments/dec-screen/tree"
if [ -d "$REAL" ]; then
  python3 "$CMH" --evidence "$REAL" --treat full --control off --min-n 3 \
          --out "$WORK/12c.json" >"$WORK/12c.log" 2>&1
  N_BAD=$(python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
print(sum(1 for c in d['chain_selection'] if not c['subsets_match']))" "$WORK/12c.json")
  if [ "${N_BAD:-0}" -ge 1 ]; then
    ok "真实 B2 数据上检出 ≥1 对子集不一致（已知 RuoYi，实得 $N_BAD）"
  else
    bad "真实 B2 数据上应检出 RuoYi 的子集不一致（实得 $N_BAD）"
  fi
  python3 -c "
import sys
lines=[l for l in open(sys.argv[1]) if '被 fuzz 的链子集' in l and 'RuoYi' in l]
sys.exit(0 if lines else 1)" "$WORK/12c.log" \
  && ok "  子集告警点名了 RuoYi" || bad "  子集告警点名了 RuoYi"
fi

echo "== T-CMH-13: RD 恰为 0 的案例算「不反对」，不算「反对」（§5.1 与 §5.2 的张力裁定）=="
# 为什么要专门钉这条：B2 演练（full vs off，17 案例）里总体 RD 显著为负，但"方向一致"只有
# 3/17 —— 主因不是案例互相矛盾，而是**大量案例 RD 恰为 0**（两臂都全走通或都不走通，
# 即天花板/地板效应）。若把 RD=0 计为"不一致"，§5.2 的「≥4/5 案例方向一致」在存在
# 天花板效应时几乎不可能满足，那就正好落进 §5.1 亲自拒绝过的陷阱：
#   「若把它设为'与主检验冲突时以保守者为准'，等于规定任何正向结论都不可达。」
# 裁定：**只有反号的案例才算不一致**；RD=0 的案例既不支持也不反对。
# 于是 5 案例下「≥4/5」等价于「至多 1 个案例反号」——是个真门槛，但不是否决权。
# 同时把严格口径（只数同号、不含 0）一并输出，两种数字都进 RESULTS.md，
# 若二者会导致不同标签，必须在正文写明。
E="$WORK/e13"
for i in 1 2 3 4; do
  mk_ev "$E" "case$i" off  "S$i" 20 10 3     # 两臂各 10/20 -> 该案例 RD = 0
  mk_ev "$E" "case$i" full "S$i" 20 10 3
done
mk_ev "$E" case5 off  S5 20 0 3              # 唯一有信息的案例：0/20 vs 20/20
mk_ev "$E" case5 full S5 20 20 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/13.json" >"$WORK/13.log" 2>&1
check "天花板效应 fixture 退出码 0（达标）" "$?" "0"
if python3 -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(0 if d['p_value']<0.05 and d['rd']>0 else 1)" "$WORK/13.json"
then ok "  前置成立：p<0.05 且 RD>0"; else bad "  前置成立：p<0.05 且 RD>0（fixture 造错了）"; fi
check "  反号案例数 = 0 -> 一致数(裁定口径) = 5" "$(jget "$WORK/13.json" cases_consistent)" "5"
check "  严格口径(只数同号、不含0) = 1，且被如实输出" "$(jget "$WORK/13.json" cases_consistent_strict)" "1"
check "  标签 = 显著正向" "$(jget "$WORK/13.json" label)" "显著正向"
has "$WORK/13.log" "cases_consistent_strict" "stdout 同时给出两种口径（不藏严格数字）"
# 反例：真有两个案例反号时，裁定口径必须拦住「显著正向」
E="$WORK/e13b"
for i in 1 2 3; do mk_ev "$E" "case$i" off "S$i" 20 0 3; mk_ev "$E" "case$i" full "S$i" 20 20 3; done
for i in 4 5; do mk_ev "$E" "case$i" off "S$i" 20 20 3; mk_ev "$E" "case$i" full "S$i" 20 0 3; done
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/13b.json" >/dev/null 2>&1
check "2 个案例反号 -> 一致数 = 3（<4/5 门槛 4.0）" "$(jget "$WORK/13b.json" cases_consistent)" "3"
check "  故不判「显著正向」（落 §5.2 缺口 -> 证据不足）" "$(jget "$WORK/13b.json" label)" "证据不足"

echo "== T-CMH-14: 连续性次要终点（归一化深度）+ 零余量层披露 =="
# 为什么必须有这个：**二值「整链走通」在真实数据上大面积退化**。
# 实测 B2 的 18 对里 14 对两臂走通率完全相同（deep5 五对**全部**如此：
# OmegaTester/RuoYi/elasticsearch 两臂都 0%，base-starter/bean-query 两臂都 100%）。
# D3 的 OmegaTester 20 轮同样：链 37f8e10c 两臂 20/20 都停在 success_step=3 / chain_len=5，
# 链 f2e591f1 有真方差（18/20 vs 17/20 到 step 2）但都够不到 step 3。
# 根因：B2 判据① 只要求 totalSuccessStep>0（有一步成功），并不保证"整链走通"有方差。
# 于是主判据在多数层上 p=1、CI 宽度 0，会被 §5.2 判成「无显著效应（确定的阴性）」——
# 而那不是确定的阴性，是**没有可测空间**。必须把这件事量化并报出来。
#
# 次要终点 = success_step/(chain_len-1) 的**层加权均值差**（同一套 MH 权重、同一套分层与
# §5.3 剔除规则），保留 §5.1 的观测单元原文「单个 rep 在单个 (案例,链签名) 上的 success_step」，
# 只是不做二值化。§5.2 的判定标签仍**只**由主判据决定，次要终点是敏感性分析。
E="$WORK/e14"
# chain_len=5 -> 走通需 success_step=4；两臂都够不到，故二值主判据必然退化
mk_raw "$E" caseP off  S1 5 1 1 2 1     # 深度 .25 .25 .50 .25 -> 均值 0.3125，走通 0/4
mk_raw "$E" caseP full S1 5 3 3 2 3     # 深度 .75 .75 .50 .75 -> 均值 0.6875，走通 0/4
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 4 \
        --out "$WORK/14.json" >"$WORK/14.log" 2>&1
# A2 之后：该层 100% 零余量，故不得判第三类"确定的阴性"，改判第四类。
check "退出码 2（未达标）" "$?" "2"
near "主判据 RD = 0（两臂走通率都是 0%）" "$(jget "$WORK/14.json" rd)" 0.0 1e-9
check "主判据标签 = 证据不足（不是会被误读成'确定阴性'的无显著效应）" \
      "$(jget "$WORK/14.json" label)" "证据不足"
check "零余量层计数 = 1" "$(jget "$WORK/14.json" n_strata_zero_headroom)" "1"
has "$WORK/14.log" "零余量" "告警点名了零余量层的存在"
near "次要终点：深度均值差 = 0.6875 - 0.3125 = 0.375" "$(jget "$WORK/14.json" depth_md)" 0.375 1e-9
# 手算：两臂样本方差各 0.015625，w=4*4/8=2，Var=4*(0.015625/4+0.015625/4)/4=0.0078125
near "  其标准误 = √0.0078125 ≈ 0.0883883" "$(jget "$WORK/14.json" depth_se)" 0.0883883 1e-6
LO=$(jget "$WORK/14.json" depth_ci_low); HI=$(jget "$WORK/14.json" depth_ci_high)
if python3 -c "import sys;sys.exit(0 if float(sys.argv[1])>0 else 1)" "$LO"; then
  ok "  95% CI [$LO, $HI] 不含 0（主判据说'没差异'时它仍能看出差异）"
else bad "  95% CI [$LO, $HI] 不含 0"; fi
has "$WORK/14.log" "0.3750" "stdout 报出了次要终点的效应量"
# 次要终点必须复用同一套分层与剔除规则，而不是另算一遍
check "次要终点用的层数与主判据相同" "$(jget "$WORK/14.json" depth_n_strata)" "1"
# 反向：两臂深度也相同时，次要终点必须为 0（不是恒正）
E="$WORK/e14b"
mk_raw "$E" caseP off  S1 5 3 3 2 3
mk_raw "$E" caseP full S1 5 3 3 2 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 4 --out "$WORK/14b.json" >/dev/null 2>&1
near "两臂深度相同 -> 次要终点 MD = 0（不是常数）" "$(jget "$WORK/14b.json" depth_md)" 0.0 1e-9

echo "== T-CMH-15: 修正案 A2 —— 零余量层过半时不得判「无显著效应（确定的阴性）」=="
# §5.2 第三类自己的括注是"区间足够窄，**可排除有实际意义的效应**"。但当半数以上的层
# 两臂全走通或全未走通时，CI 变窄是因为**终点无法变动**，不是因为效应被排除——
# 该标签的自陈理由不成立。机制上：零余量层 m1=0 或 m0=0 -> V_i=0，对 CMH 的 p 值
# **毫无贡献**；但 w_i = n1·n0/N > 0，照样进 RD 的加权并把 CI 拉窄。
# 若不加这条，B3 会出现"判达标、同一份 RESULTS.md 又说其实测不出来"的内部矛盾。
E="$WORK/e15"
# 1 个零余量层（两臂全未走通）+ 2 个有余量但无效应的层 -> 零余量占比 1/3 < 50%
mk_ev "$E" caseZ off SZ 20 0 3;  mk_ev "$E" caseZ full SZ 20 0 3
for i in 1 2; do
  mk_ev "$E" "caseH$i" off  "SH$i" 20 1 3; mk_ev "$E" "caseH$i" full "SH$i" 20 1 3
done
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/15.json" >"$WORK/15.log" 2>&1
check "零余量占比 1/3 -> 退出码 0" "$?" "0"
check "  零余量层数 = 1" "$(jget "$WORK/15.json" n_strata_zero_headroom)" "1"
W15=$(jget "$WORK/15.json" ci_width)
if python3 -c "import sys;sys.exit(0 if float(sys.argv[1])<0.15 else 1)" "$W15"
then ok "  CI 宽度 $W15 < 0.15"; else bad "  CI 宽度 $W15 < 0.15"; fi
check "  占比 <50% 时仍判「无显著效应」" "$(jget "$WORK/15.json" label)" "无显著效应"
# 零余量占比 100% -> 必须改判第四类
E="$WORK/e15b"
mk_ev "$E" caseZ off SZ 20 0 3; mk_ev "$E" caseZ full SZ 20 0 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/15b.json" >"$WORK/15b.log" 2>&1
RC=$?
check "零余量占比 100% -> 退出码 2（未达标）" "$RC" "2"
check "  改判「证据不足」而非「无显著效应」" "$(jget "$WORK/15b.json" label)" "证据不足"
if python3 -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(0 if d['ci_width']<0.15 else 1)" "$WORK/15b.json"
then ok "  且这是在 CI 宽度 <0.15 的情况下改判的（不是靠宽度）"; else bad "  CI 宽度应 <0.15"; fi
has "$WORK/15b.log" "零余量" "改判理由点名了零余量层占比"
has "$WORK/15b.log" "可排除" "并说明第三类标签的自陈理由为何不成立"
# 边界：恰好 50% 应判第四类（阈值是"过半"才豁免，即 >=50% 就改判）
E="$WORK/e15c"
mk_ev "$E" caseZ off SZ 20 0 3; mk_ev "$E" caseZ full SZ 20 0 3
mk_ev "$E" caseH off SH 20 1 3; mk_ev "$E" caseH full SH 20 1 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 --out "$WORK/15c.json" >/dev/null 2>&1
check "零余量占比恰 50% -> 判「证据不足」（阈值取 >=50%）" "$(jget "$WORK/15c.json" label)" "证据不足"

echo "== T-CMH-16: 总体 RD 恰为 0 时，「严格同号口径」不得谎报成 n/n =="
# 触发场景不是假设出来的，就是 D3 的次要分析（full − off）：5 个案例的 per-case RD
# **全部恰为 0**（OmegaTester/RuoYi/elasticsearch 两臂都 0%，base-starter/bean-query
# 两臂都 100%），而 rd==0 分支里 `consistent_strict = consistent` 让报告写出「严格同号 5/5」。
# 读 RESULTS.md 的人会把"5 个案例都严格同向"读成佐证，而真相是**没有一个案例有方向**。
# 这不改判定（p≥α 时 classify() 根本不查一致性），但它出现在一份以如实报告为目的的文件里，
# 且方向是**朝有利一侧**夸大——正是本仓反复出现的那类缺陷。
# 裁定：总体 RD=0 时无方向可言，严格同号口径恒为 0，并必须显式说明该列在此情形下无意义。
E="$WORK/e16"
for i in 1 2 3; do mk_ev "$E" "caseF$i" off "SF$i" 20 0 3; mk_ev "$E" "caseF$i" full "SF$i" 20 0 3; done
for i in 4 5;   do mk_ev "$E" "caseC$i" off "SC$i" 20 20 3; mk_ev "$E" "caseC$i" full "SC$i" 20 20 3; done
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/16.json" --md "$WORK/16.md" >"$WORK/16.log" 2>&1
check "三地板两天花板 fixture 退出码 2（未达标）" "$?" "2"
near "  总体 RD 恰为 0" "$(jget "$WORK/16.json" rd)" 0 1e-12
check "  零余量层 5/5（地板 m1=0、天花板 m0=0 都算）" "$(jget "$WORK/16.json" n_strata_zero_headroom)" "5"
check "  不反号口径 = 5（5 个案例都同意「无差异」）" "$(jget "$WORK/16.json" cases_consistent)" "5"
check "  严格同号口径 = 0（没有任何案例有方向）" "$(jget "$WORK/16.json" cases_consistent_strict)" "0"
nohas "$WORK/16.md" "严格同号口径，仅披露） | 5/5" "Markdown 不再写出「严格同号 5/5」"
has "$WORK/16.md" "无方向可言" "Markdown 显式说明总体 RD=0 时严格口径这一列无意义"
check "  标签仍是「证据不足」（A2 驱动，未被本次改动影响）" "$(jget "$WORK/16.json" label)" "证据不足"
# 反向守卫：总体 RD>0 且有零 RD 案例时，严格口径必须照常数同号（T-CMH-13 的语义不得被改坏）。
# 只断言"RD=0 时 strict=0"是不够的——把 strict 无条件写死成 0 也能让上面全绿。
E="$WORK/e16b"
for i in 1 2 3 4; do mk_ev "$E" "case$i" off "S$i" 20 10 3; mk_ev "$E" "case$i" full "S$i" 20 10 3; done
mk_ev "$E" case5 off S5 20 0 3; mk_ev "$E" case5 full S5 20 20 3
python3 "$CMH" --evidence "$E" --treat full --control off --min-n 18 \
        --out "$WORK/16b.json" >/dev/null 2>&1
check "总体 RD>0 时严格口径仍 = 1（未被写死成 0）" "$(jget "$WORK/16b.json" cases_consistent_strict)" "1"
check "  且不反号口径仍 = 5" "$(jget "$WORK/16b.json" cases_consistent)" "5"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
