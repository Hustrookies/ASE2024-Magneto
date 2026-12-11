#!/usr/bin/env bash
# B3 验收测试：budget_analysis.py —— D4（生产预算对照）的四项指标方向性检查。
#
# 对应 SPEC2.md §4 B3 验收标准第 7 条与 PREREG §1.2 / 修正案 A3：
#   四项指标（totalTime / analysisTime / fuzzTime / LLM 请求数）各含**均值 ± 标准差**，
#   analysisTime **单列**；判定句形如「totalTime 的 off−full 差值 95% CI 为 [a,b]，
#   下界 >0 / 跨越 0」；**明示 n=12 不具假设检验功效，仅方向性检查**。
#
# 为什么必须有这个脚本而不是手算：PREREG §10 明令「RESULTS.md 的数字必须由生成的片段拼装，
# 不得手抄」——本项目已两次因凭印象写数字出错（B0 的"Tests run 158"、B2 的"559 项断言"）。
#
# 为什么预言机用 statistics 模块另写一遍：A3 的区间是 t(df=2)，临界值 4.302652729911275。
# 一个把 √3 写成 √2、或把 n−1 口径写成 n 口径的实现，输出的仍然是"一个像样的区间"，
# 只断言"CI 下界 < 上界"这类性质抓不到它。
#
# 用法：scripts/tests/test_budget_analysis.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BA="$REPO_ROOT/scripts/budget_analysis.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if [ -f "$1" ] && grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
noent(){ if [ -e "$1" ]; then bad "$2"; else ok "$2"; fi; }
# 反向断言必须先判文件存在：`[ -f ] && grep -q` 在文件缺失时短路成 false，断言会空过。
# 本项目已四次栽在这上面（B2 的 T-CE-2、T-LB-7，B3 的 T-CE-6/8、T-CMH-12）。
nohas(){ if [ ! -f "$1" ]; then bad "$3（文件 $1 不存在，断言无意义）"
         elif grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
# 判定句只出现在两处：汇总表的「判定句」列（`| \`totalTime\` | …`）与逐指标 bullet
# （`- \`totalTime\` 的 …`）。**免责注记里也会引用被禁止的措辞**——A3.2 的退化注记
# 原文就是「此时不得写成『下界 >0』」，对全文做 nohas 会命中注记本身而误报。
# 所以涉及判定措辞的断言一律限定在这两类行上。
verdict_lines() { grep -e "^| \`$2\`" -e "^- \`$2\`" "$1" 2>/dev/null; }
vhas()  { if verdict_lines "$1" "$2" | grep -q -e "$3"; then ok "$4"; else bad "$4"; fi; }
vnohas(){ if [ -z "$(verdict_lines "$1" "$2")" ]; then bad "$4（$2 的判定句一行都没找到，断言无意义）"
          elif verdict_lines "$1" "$2" | grep -q -e "$3"; then bad "$4"; else ok "$4"; fi; }
# 浮点比较：$1 描述 $2 实得 $3 期望 $4 容差
near(){ python3 -c "
import sys
got, want, tol = float(sys.argv[1]), float(sys.argv[2]), float(sys.argv[3])
sys.exit(0 if abs(got-want) <= tol else 1)" "$2" "$3" "$4" \
  && ok "$1" || bad "$1 (期望 $3±$4 实得 $2)"; }
# jv <json> <点号路径>；缺键打印 <MISSING> 而不是抛 traceback（RED 阶段键本来就不存在）
jv() { python3 -c '
import json, sys
cur = json.load(open(sys.argv[1]))
try:
    for k in sys.argv[2].split("."):
        cur = cur[int(k)] if k.lstrip("-").isdigit() else cur[k]
except (KeyError, IndexError, TypeError):
    cur = "<MISSING>"
print(cur)' "$1" "$2"; }

# mk_tree <tree-dir> <mode: normal|degenerate|no-sd>
# 三对 × 两臂 × 两轮。每格的四个指标值固定，便于另写预言机核对。
#   normal:     三个 dₖ 互不相同 -> s_d > 0，区间有宽度
#   degenerate: 三个 dₖ 完全相同 -> s_d = 0，区间退化为一点（A3.2 第 2 条）
mk_tree() {
  python3 - "$@" <<'PY'
import json, pathlib, sys
tree, kind = sys.argv[1], sys.argv[2]
# (pair, arm) -> (total, analysis, fuzz, llm) 的两轮取值
if kind == "degenerate":
    vals = {("pA", "off"): [(4000, 100, 3000, 8), (4000, 100, 3000, 8)],
            ("pB", "off"): [(5000, 100, 3000, 8), (5000, 100, 3000, 8)],
            ("pC", "off"): [(6000, 100, 3000, 8), (6000, 100, 3000, 8)],
            ("pA", "full"): [(3000, 100, 3000, 8), (3000, 100, 3000, 8)],
            ("pB", "full"): [(4000, 100, 3000, 8), (4000, 100, 3000, 8)],
            ("pC", "full"): [(5000, 100, 3000, 8), (5000, 100, 3000, 8)]}
else:
    vals = {("pA", "off"): [(1000, 1000, 2000, 4), (3000, 1000, 2000, 4)],
            ("pA", "full"): [(500, 500, 1500, 3), (1500, 500, 1500, 3)],
            ("pB", "off"): [(2000, 2000, 4000, 6), (2000, 2000, 4000, 6)],
            ("pB", "full"): [(1000, 3000, 2000, 2), (3000, 3000, 6000, 2)],
            ("pC", "off"): [(6000, 3000, 6000, 8), (6000, 3000, 6000, 8)],
            ("pC", "full"): [(3000, 3000, 3000, 5), (3000, 3000, 3000, 5)]}
KEYS = ["total_time_ms", "analysis_time_ms", "fuzz_time_ms", "llm_calls"]
for (pair, arm), reps in vals.items():
    d = pathlib.Path(tree) / pair / arm
    d.mkdir(parents=True, exist_ok=True)
    per_rep = [{"rep": i + 1, "exit_status": 0,
                **{k: r[j] for j, k in enumerate(KEYS)}} for i, r in enumerate(reps)]
    across = {}
    for j, k in enumerate(KEYS):
        col = [r[j] for r in reps]
        mu = sum(col) / len(col)
        sd = (sum((v - mu) ** 2 for v in col) / (len(col) - 1)) ** 0.5 if len(col) > 1 else None
        across[k] = {"n": len(col), "mean": mu, "stdev": sd,
                     "min": min(col), "max": max(col)}
    (d / "summary.json").write_text(json.dumps(
        {"mode": arm, "reps_requested": 2, "reps_completed": 2,
         "per_rep": per_rep, "across_reps": across}, indent=2, ensure_ascii=False))
PY
}

echo "== 前置 =="
# 前置必须是**致命**的：本文件有 5 个用例断言"非零退出"。若脚本压根不存在，
# 那些用例会因为 python3 打不开文件而 rc≠0，从而**空过成绿**——RED 阶段看到的
# 就会是"一半通过"的假象，而不是"全部因为功能缺失而失败"。
if [ ! -f "$BA" ]; then
  bad "budget_analysis.py 存在"
  echo; echo "通过 $PASS / 失败 $FAIL"
  echo "（被测脚本不存在，后续「期望非零退出」的用例全部无意义，直接终止）"
  exit 1
fi
ok "budget_analysis.py 存在"

echo "== T-BA-1: 三对 × 两臂 × 两轮 -> 四项指标各出均值 ± 标准差，analysisTime 单列 =="
T="$WORK/t1"; mk_tree "$T" normal
python3 "$BA" --evidence "$T" --out "$WORK/1.json" --md "$WORK/1.md" >"$WORK/1.log" 2>&1
check "退出码 0" "$?" "0"
for m in total_time_ms analysis_time_ms fuzz_time_ms llm_calls; do
  check "  across_reps 里有 $m 的 D" "$(python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
print('yes' if '$m' in d.get('metrics',{}) else 'no')" "$WORK/1.json")" "yes"
done
has "$WORK/1.md" "analysisTime" "Markdown 单列了 analysisTime"
has "$WORK/1.md" "totalTime" "Markdown 含 totalTime"
has "$WORK/1.md" "fuzzTime" "Markdown 含 fuzzTime"
has "$WORK/1.md" "LLM 请求数" "Markdown 含 LLM 请求数"
# 「单列」不是"提到过就算"：analysisTime 必须有自己的一行/一块，而不是被并进 totalTime。
# 只断言 has 会被"totalTime/analysisTime/fuzzTime"这样一个串一起提的写法满足。
check "  analysisTime 有独立的 D 与 CI（不是只被提了一下）" \
      "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['metrics']['analysis_time_ms']
print('yes' if ('D' in m and 'ci_low' in m and 'ci_high' in m) else 'no')" "$WORK/1.json")" "yes"

echo "== T-BA-2: D / s_d / 95% CI 对上另写的预言机（statistics + t(0.975,2)）=="
# 预言机独立实现 A3.2 的公式：逐对求差 -> 均值 -> n−1 样本标准差 -> ±4.302652729911275·s_d/√3
for m in total_time_ms analysis_time_ms fuzz_time_ms llm_calls; do
  EXP=$(python3 - "$T" "$m" <<'PY'
import json, pathlib, statistics, sys
tree, metric = sys.argv[1], sys.argv[2]
T_CRIT = 4.302652729911275
ds = []
for pair in sorted(p.name for p in pathlib.Path(tree).iterdir() if p.is_dir()):
    a = json.load(open(pathlib.Path(tree)/pair/"off"/"summary.json"))["across_reps"][metric]["mean"]
    b = json.load(open(pathlib.Path(tree)/pair/"full"/"summary.json"))["across_reps"][metric]["mean"]
    ds.append(a - b)
D = statistics.mean(ds)
sd = statistics.stdev(ds)
h = T_CRIT * sd / (len(ds) ** 0.5)
print(f"{D:.6f} {sd:.6f} {D-h:.6f} {D+h:.6f}")
PY
)
  read -r eD esd elo ehi <<< "$EXP"
  near "  [$m] D 对上预言机"      "$(jv "$WORK/1.json" "metrics.$m.D")"      "$eD"   1e-6
  near "  [$m] s_d 对上预言机"    "$(jv "$WORK/1.json" "metrics.$m.s_d")"    "$esd" 1e-6
  near "  [$m] CI 下界对上预言机" "$(jv "$WORK/1.json" "metrics.$m.ci_low")" "$elo" 1e-6
  near "  [$m] CI 上界对上预言机" "$(jv "$WORK/1.json" "metrics.$m.ci_high")" "$ehi" 1e-6
done
# 表格里显示的 dₖ 与真正用来算 D 的差值**必须是同一组数**。
# 变异测试 M6（把 row["d"] 改成 mean_full − mean_off）曾 98/98 全绿：因为 D 是从
# (mean_off, mean_full) 元组另算的，改显示列不影响统计量——于是报告会印出
# dₖ = −1000 而 D = +1000 这种自相矛盾却"各自都对"的组合。
for m in total_time_ms analysis_time_ms fuzz_time_ms llm_calls; do
  check "  [$m] D 等于表格里三个 dₖ 的均值（显示与统计同源）" \
    "$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))['metrics'][sys.argv[2]]
ds = [r['d'] for r in d['per_pair']]
print('ok' if abs(sum(ds)/len(ds) - d['D']) < 1e-9 else
      f'MISMATCH ds={ds} D={d[\"D\"]}')" "$WORK/1.json" "$m")" "ok"
  # dₖ 本身也必须等于该对两臂均值之差，且方向是 off − full（不是反过来）
  check "  [$m] 每个 dₖ = mean_off − mean_full" \
    "$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))['metrics'][sys.argv[2]]
print('ok' if all(abs(r['d'] - (r['mean_off'] - r['mean_full'])) < 1e-9
                 for r in d['per_pair']) else 'MISMATCH')" "$WORK/1.json" "$m")" "ok"
done
check "  df 记为 2" "$(jv "$WORK/1.json" metrics.total_time_ms.df)" "2"
near "  t 临界值 = 4.302652729911275" "$(jv "$WORK/1.json" t_crit)" "4.302652729911275" 1e-12

echo "== T-BA-3: 判定句只允许「下界 >0」或「跨越 0」，且带 df 与 n=3 对 =="
# normal fixture 的 total_time_ms：d = [1000, 0, 3000] -> D=1333.33、s_d=1527.53、
# 半宽 4.3027·1527.53/√3 = 3794.6 -> CI=[-2461.3, +5127.9]，必跨 0
vhas "$WORK/1.md" totalTime "跨越 0" "totalTime 的判定句在区间跨越 0 时如实写「跨越 0」"
has "$WORK/1.md" "df=2" "判定句写出 df=2"
has "$WORK/1.md" "3 对" "判定句写出 n=3 对"

# 反例：三对差值都很大、但**互不相同**（d=[50000,60000,70000] -> D=60000、s_d=10000、
# 半宽 24841.6 -> CI=[35158.4, 84841.6]），区间整体落在正侧 -> 「下界 >0」。
# 差值必须互不相同：若三对差值一样就落进 T-BA-4 的退化分支，A3.2 禁止写「下界 >0」。
mk_offsets() {  # mk_offsets <tree> <dA> <dB> <dC>
  python3 - "$@" <<'PY'
import json, pathlib, sys
tree = sys.argv[1]
deltas = [int(x) for x in sys.argv[2:5]]
KEYS = ("total_time_ms", "analysis_time_ms", "fuzz_time_ms", "llm_calls")
for (pair, base), delta in zip((("pA", 100000), ("pB", 200000), ("pC", 300000)), deltas):
    for arm, v in (("off", base + delta), ("full", base)):
        d = pathlib.Path(tree) / pair / arm
        d.mkdir(parents=True, exist_ok=True)
        per_rep = [{"rep": i + 1, "exit_status": 0, **{k: v for k in KEYS}} for i in (0, 1)]
        across = {k: {"n": 2, "mean": float(v), "stdev": 0.0, "min": v, "max": v} for k in KEYS}
        (d / "summary.json").write_text(json.dumps(
            {"mode": arm, "reps_requested": 2, "reps_completed": 2,
             "per_rep": per_rep, "across_reps": across}, indent=2))
PY
}
T2="$WORK/t2"; mk_offsets "$T2" 50000 60000 70000
python3 "$BA" --evidence "$T2" --out "$WORK/2.json" --md "$WORK/2.md" >/dev/null 2>&1
check "差值互异且区间落在正侧的 fixture 退出码 0" "$?" "0"
near "  total_time_ms 的 D = 60000" "$(jv "$WORK/2.json" metrics.total_time_ms.D)" 60000 1e-6
near "  s_d = 10000" "$(jv "$WORK/2.json" metrics.total_time_ms.s_d)" 10000 1e-6
near "  CI 下界 ≈ 35158.4（>0）" "$(jv "$WORK/2.json" metrics.total_time_ms.ci_low)" 35158.4 1.0
vhas "$WORK/2.md" totalTime "下界 >0" "totalTime 的判定句在区间整体落在正侧时写「下界 >0」"
check "  此时 degenerate 为假" "$(jv "$WORK/2.json" metrics.total_time_ms.degenerate)" "False"

echo "== T-BA-4: s_d = 0 时区间宽度为 0，**不得**写成「下界 >0」（A3.2 第 2 条）=="
# 这是 A3 专门钉的退化情形，也是最容易出事的一种：三个差值恰好相同 -> 区间退化为一点，
# 而这个点的下界**确实 >0**，照常规分支就会印出"下界 >0"，读起来像一个极精确的结论，
# 其实只是 n=3 的算术巧合。故用 d=[50000,50000,50000] 专门触发它。
T2B="$WORK/t2b"; mk_offsets "$T2B" 50000 50000 50000
python3 "$BA" --evidence "$T2B" --out "$WORK/2b.json" --md "$WORK/2b.md" >/dev/null 2>&1
check "三对差值完全相同的 fixture 退出码 0" "$?" "0"
near "  D = 50000（点估计仍在正侧）" "$(jv "$WORK/2b.json" metrics.total_time_ms.D)" 50000 1e-6
check "  s_d = 0" "$(jv "$WORK/2b.json" metrics.total_time_ms.s_d)" "0.0"
check "  degenerate 标志置真" "$(jv "$WORK/2b.json" metrics.total_time_ms.degenerate)" "True"
vnohas "$WORK/2b.md" totalTime "下界 >0" \
  "totalTime 的判定句**不得**因为下界 50000>0 就写「下界 >0」（免责注记引用该措辞不算）"
has "$WORK/2b.md" "区间宽度为 0" "显式说明区间宽度为 0"
has "$WORK/2b.md" "算术后果" "并说明这是 n=3 的算术后果而不是精确性"
# 反向守卫：D<0 且 s_d=0 时同样不得给出方向（把 verdict 写死成"退化"以外的东西要被抓到）
check "  verdict 字段 = 退化（区间宽度为 0）" \
      "$(jv "$WORK/2b.json" metrics.total_time_ms.verdict)" "退化（区间宽度为 0）"
# 反向守卫：非退化时不得乱贴这个标志（否则把 flag 写死成 True 也能让上面全绿）
check "  normal fixture 的 degenerate 为假" "$(jv "$WORK/1.json" metrics.total_time_ms.degenerate)" "False"
check "  差值互异 fixture 的 degenerate 亦为假" "$(jv "$WORK/2.json" metrics.total_time_ms.degenerate)" "False"

echo "== T-BA-5: degenerate fixture（三对差值相同且非零）同样触发退化措辞 =="
T3="$WORK/t3"; mk_tree "$T3" degenerate
python3 "$BA" --evidence "$T3" --out "$WORK/3.json" --md "$WORK/3.md" >/dev/null 2>&1
check "degenerate fixture 退出码 0" "$?" "0"
near "  total D = 1000（每对 off−full 都是 1000）" "$(jv "$WORK/3.json" metrics.total_time_ms.D)" 1000 1e-6
check "  s_d = 0" "$(jv "$WORK/3.json" metrics.total_time_ms.s_d)" "0.0"
check "  degenerate = True" "$(jv "$WORK/3.json" metrics.total_time_ms.degenerate)" "True"
# llm_calls 三对差值也都是 0 -> D=0，这是"两边一样"，不得说成任何方向
near "  llm_calls 的 D = 0" "$(jv "$WORK/3.json" metrics.llm_calls.D)" 0 1e-9
vnohas "$WORK/3.md" "LLM 请求数" "下界 >0" "D=0 的指标不编造方向（判定句里不得出现「下界 >0」）"
vnohas "$WORK/3.md" totalTime "跨越 0" "  s_d=0 时也不得退化成「跨越 0」——那是另一种措辞，同样是编造"

echo "== T-BA-6: 必须明示 n=12 不具假设检验功效（§1.2 与验收标准第 7 条）=="
has "$WORK/1.md" "不具" "Markdown 明示不具假设检验功效"
has "$WORK/1.md" "n=12" "  且点名 n=12"
has "$WORK/1.md" "方向性" "  且写明仅方向性检查"
has "$WORK/1.log" "不具" "stdout 同样给出这条警示（不只在文件里）"
# §9 第 4 条禁止的是**显著性声称**，不是"显著"这两个字——免责句本身就得写
# "不得做任何显著性声称"。所以只断言不得出现方向性的显著措辞。
has "$WORK/1.md" "显著性声称" "Markdown 复述了 §9 第 4 条的禁令"
for w in 显著快 显著慢 显著高于 显著低于 显著优于 显著劣于; do
  nohas "$WORK/1.md" "$w" "  未出现方向性显著措辞「$w」"
  nohas "$WORK/2.md" "$w" "  下界>0 的那份也未出现「$w」"
done

echo "== T-BA-7: 缺 summary.json -> 非零退出、点名缺哪一格、不产出半成品 =="
T4="$WORK/t4"; mk_tree "$T4" normal
rm "$T4/pB/full/summary.json"
python3 "$BA" --evidence "$T4" --out "$WORK/4.json" --md "$WORK/4.md" >"$WORK/4.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 summary.json -> 非零退出 (rc=$RC)"; else bad "缺 summary.json -> 非零退出（rc=0）"; fi
has "$WORK/4.log" "pB" "报错点名了缺的是哪一对"
has "$WORK/4.log" "full" "  和哪一臂"
noent "$WORK/4.json" "不产出 JSON（半成品比没有更危险）"
noent "$WORK/4.md" "不产出 Markdown"
if grep -q 'Traceback' "$WORK/4.log"; then bad "报错是校验信息而非 Python traceback"
else ok "报错是校验信息而非 Python traceback"; fi

echo "== T-BA-8: summary.json 是旧聚合器产物（缺 across_reps.total_time_ms）-> 硬失败 =="
# 这条比"新增字段"更要紧：dec-budget/tree 里的 summary.json 若忘记用新聚合器重跑，
# 就会缺 total_time_ms / analysis_time_ms。静默跳过会让 RESULTS.md 少一项指标而看不出来，
# 而验收标准第 7 条要求**四项**齐全。
T5="$WORK/t5"; mk_tree "$T5" normal
python3 - "$T5/pA/off/summary.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
del d["across_reps"]["total_time_ms"]
json.dump(d, open(sys.argv[1], "w"), indent=2)
PY
python3 "$BA" --evidence "$T5" --out "$WORK/5.json" --md "$WORK/5.md" >"$WORK/5.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 total_time_ms -> 非零退出 (rc=$RC)"; else bad "缺 total_time_ms -> 非零退出（rc=0）"; fi
has "$WORK/5.log" "total_time_ms" "报错点名了缺的指标"
has "$WORK/5.log" "pA" "  和哪一对"
has "$WORK/5.log" "重新聚合" "并给出可操作的修法（用新聚合器重跑）"
noent "$WORK/5.json" "不产出 JSON"

echo "== T-BA-9: 每对每臂必须恰好 2 轮；轮数不符 -> 硬失败（不得用不等样本量硬凑）=="
T6="$WORK/t6"; mk_tree "$T6" normal
python3 - "$T6/pC/off/summary.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["across_reps"]["total_time_ms"]["n"] = 3      # 声称 3 轮，与矩阵的 2 轮不符
json.dump(d, open(sys.argv[1], "w"), indent=2)
PY
python3 "$BA" --evidence "$T6" --out "$WORK/6.json" --md "$WORK/6.md" >"$WORK/6.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "n≠2 -> 非零退出 (rc=$RC)"; else bad "n≠2 -> 非零退出（rc=0）"; fi
has "$WORK/6.log" "pC" "报错点名了哪一对"
noent "$WORK/6.json" "不产出 JSON"

echo "== T-BA-10: 合并三对的 n=6 均值 ± SD 也报，且带「SD 由案例间量级差主导」的附注 =="
# A3.2 要求两个层级都报：逐 (案例,臂) n=2 是主表，逐臂合并 n=6 满足 §1.2 的字面要求。
# 合并那一行的 SD 会被案例间量级差主导（OmegaTester 与 RuoYi 的 totalTime 本就差数倍），
# 不加附注就会被当成"运行间波动"读——聚合器里 chain_level_pooled 已有同一条注记。
has "$WORK/1.md" "案例间" "附注点明 SD 的主导来源是案例间差异"
check "  合并层 n = 6" "$(jv "$WORK/1.json" pooled.off.total_time_ms.n)" "6"
# 预言机：合并三对全部 6 轮的取值
EXP=$(python3 - "$T" <<'PY'
import json, pathlib, statistics, sys
tree = sys.argv[1]
col = []
for pair in sorted(p.name for p in pathlib.Path(tree).iterdir() if p.is_dir()):
    d = json.load(open(pathlib.Path(tree)/pair/"off"/"summary.json"))
    col += [r["total_time_ms"] for r in d["per_rep"]]
print(f"{statistics.mean(col):.6f} {statistics.stdev(col):.6f} {len(col)}")
PY
)
read -r eM eS eN <<< "$EXP"
near "  合并均值对上预言机" "$(jv "$WORK/1.json" pooled.off.total_time_ms.mean)" "$eM" 1e-6
near "  合并 SD 对上预言机"   "$(jv "$WORK/1.json" pooled.off.total_time_ms.stdev)" "$eS" 1e-6
check "  合并 n 对上预言机"   "$(jv "$WORK/1.json" pooled.off.total_time_ms.n)" "$eN"

echo "== T-BA-11: 臂名不符（树里混进 full-noinject）-> 硬失败，不静默当成对照 =="
T7="$WORK/t7"; mk_tree "$T7" normal
mkdir -p "$T7/pA/full-noinject"
cp "$T7/pA/full/summary.json" "$T7/pA/full-noinject/summary.json"
python3 "$BA" --evidence "$T7" --out "$WORK/7.json" --md "$WORK/7.md" >"$WORK/7.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "多余臂 -> 非零退出 (rc=$RC)"; else bad "多余臂 -> 非零退出（rc=0）"; fi
has "$WORK/7.log" "full-noinject" "报错点名了多出来的臂"
noent "$WORK/7.json" "不产出 JSON"

echo "== T-BA-12: 证据目录不存在 / 为空 -> 非零退出 =="
python3 "$BA" --evidence "$WORK/nope" --out "$WORK/8.json" --md "$WORK/8.md" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "目录不存在 (rc=$RC)"; else bad "目录不存在 -> 非零退出（rc=0）"; fi
mkdir -p "$WORK/empty"
python3 "$BA" --evidence "$WORK/empty" --out "$WORK/9.json" --md "$WORK/9.md" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "空目录 (rc=$RC)"; else bad "空目录 -> 非零退出（rc=0）"; fi
noent "$WORK/8.json" "两种情况都不产出 JSON"
noent "$WORK/9.json" "  （空目录同样不产出）"

echo "== T-BA-13: 案例数不是 3 -> 硬失败（df 与 t 临界值都由案例数决定）=="
# A3.2 的 t 临界值 4.302652729911275 是 **df=2**（= 3 对 − 1）的值。案例数一变，
# 临界值就不成立了。少了这条校验，把 --evidence 指到 D3 的 5 案例树上会照样跑出一个
# 像样的区间——用错的临界值，而且没人看得出来。
# 变异测试 M10（删掉案例数校验）曾 106/106 全绿，就是因为所有 fixture 都正好 3 对。
for n in 2 4; do
  TN="$WORK/t$n"; mk_tree "$TN" normal
  if [ "$n" = 2 ]; then rm -rf "$TN/pC"
  else mkdir -p "$TN/pD/off" "$TN/pD/full"
       cp "$TN/pA/off/summary.json"  "$TN/pD/off/summary.json"
       cp "$TN/pA/full/summary.json" "$TN/pD/full/summary.json"; fi
  python3 "$BA" --evidence "$TN" --out "$WORK/n$n.json" --md "$WORK/n$n.md" >"$WORK/n$n.log" 2>&1
  RC=$?
  if [ "$RC" -ne 0 ]; then ok "$n 对 -> 非零退出 (rc=$RC)"; else bad "$n 对 -> 非零退出（rc=0）"; fi
  has "$WORK/n$n.log" "3 对" "  报错说明 PREREG 固定的是 3 对"
  has "$WORK/n$n.log" "df"   "  并点明案例数决定 df（即 t 临界值不再成立）"
  noent "$WORK/n$n.json" "  不产出 JSON"
done

echo "== T-BA-14: --baseline 对比 —— 放大预算是否改变了走通结果 =="
# D4 存在的理由就是回答这个问题（PREREG §1.2：只有"60 s 预算真的卡住了"的对，
# 放大 10 倍才可能改变结果）。这个对比**就是 D4 的结论本身**，所以它也必须由脚本生成：
# 手抄 6 个格子的 success_step 分布正是 PREREG §10 禁止的事。
# 走通判据与 cmh_analysis.py 同源：success_step == chain_len − 1（StepFuzzRunner.java:135/253）。
mk_chains() {  # mk_chains <tree> <pair> <arm> <chain_len> <ss:ss:…> <fuzz:fuzz:…>
  python3 - "$@" <<'PY'
import csv, pathlib, sys
tree, pair, arm, clen, sss, fuzzs = sys.argv[1:7]
d = pathlib.Path(tree) / pair / arm
d.mkdir(parents=True, exist_ok=True)
cols = ["mode", "rep", "chain_index", "chain_sig", "vul_name", "chain_len",
        "success_step", "fuzz_chain_time_ms"]
rows = [{"mode": arm, "rep": i, "chain_index": 0, "chain_sig": f"sig-{pair[:4]}-{arm}",
         "vul_name": "CVE-X", "chain_len": clen, "success_step": s, "fuzz_chain_time_ms": f}
        for i, (s, f) in enumerate(zip(sss.split(":"), fuzzs.split(":")), start=1)]
with (d / "chains.csv").open("w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=cols); w.writeheader(); w.writerows(rows)
PY
}
mk_pair_trees() {  # mk_pair_trees <baseline> <current> <current_ss_for_pC_off>
  local B="$1" C="$2" CSS="${3:-2}"
  # analyse() 先跑，6 格都要有 summary.json；mechanism() 才读 chains.csv。
  # 差值全 0，本组用例只关心链级对比。
  mk_offsets "$B" 0 0 0
  mk_offsets "$C" 0 0 0
  for T in "$B" "$C"; do
    mk_chains "$T" pA off  5 "3:3" "604000:603000"     # L=5,ss=3 -> 未走通（需 ss=4）
    mk_chains "$T" pA full 5 "1:1" "602000:602000"
    mk_chains "$T" pB off  3 "1:1" "640000:638000"
    mk_chains "$T" pB full 3 "1:1" "626000:662000"
    mk_chains "$T" pC off  4 "2:2" "604000:603000"
    mk_chains "$T" pC full 4 "1:1" "602000:602000"
  done
  # current 的 pC/off 用传入的 ss 重造：ss=3 且 L=4 -> 走通
  mk_chains "$C" pC off 4 "$CSS:$CSS" "604000:603000"
}
B="$WORK/base14"; C="$WORK/cur14"; mk_pair_trees "$B" "$C" 2
python3 "$BA" --evidence "$C" --baseline "$B" --out "$WORK/14.json" \
        --md "$WORK/14.md" --mechanism-md "$WORK/14-mech.md" >"$WORK/14.log" 2>&1
check "--baseline 对比退出码 0" "$?" "0"
[ -f "$WORK/14-mech.md" ] && ok "产出了 mechanism 片段" || bad "产出了 mechanism 片段"
has "$WORK/14-mech.md" "success_step" "片段给出 success_step 分布"
has "$WORK/14-mech.md" "走通" "  并给出走通计数"
has "$WORK/14-mech.md" "chain_len" "  且带 chain_len（走通判据是 ss == chain_len−1，缺它无法复核）"
check "  6 格全部走通数 = 0（baseline）" \
  "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['mechanism']
print(sum(c['walked_baseline'] for c in m['cells']))" "$WORK/14.json")" "0"
check "  6 格全部走通数 = 0（current）" \
  "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['mechanism']
print(sum(c['walked_current'] for c in m['cells']))" "$WORK/14.json")" "0"
has "$WORK/14-mech.md" "未改变任何" "两预算下都 0 走通时，结论句写「未改变任何一格」"
nohas "$WORK/14-mech.md" "改变了至少" "  且不误报「改变了至少一格」"

echo "== T-BA-15: 反向守卫 —— 预算真的改变了结果时，结论句必须改口 =="
# 只断言"未改变"是不够的：把结论句写死成"未改变"也能让 T-BA-14 全绿。
# 造一个 current 里 pC/off 走通（L=4, ss=3）的对照。
B="$WORK/base15"; C="$WORK/cur15"; mk_pair_trees "$B" "$C" 3
python3 "$BA" --evidence "$C" --baseline "$B" --out "$WORK/15.json" \
        --md "$WORK/15.md" --mechanism-md "$WORK/15-mech.md" >/dev/null 2>&1
check "有改变的 fixture 退出码 0" "$?" "0"
check "  current 走通数 = 2（pC/off 两轮）" \
  "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['mechanism']
print(sum(c['walked_current'] for c in m['cells']))" "$WORK/15.json")" "2"
has "$WORK/15-mech.md" "改变了至少" "结论句改口为「改变了至少一格」"
nohas "$WORK/15-mech.md" "未改变任何" "  且不再声称「未改变任何一格」"
has "$WORK/15-mech.md" "pC" "  并点名是哪一格变了"

echo "== T-BA-16: baseline 缺格 -> 硬失败（不得只比能比上的那几格）=="
B="$WORK/base16"; C="$WORK/cur16"; mk_pair_trees "$B" "$C" 2
rm -rf "$B/pB"
python3 "$BA" --evidence "$C" --baseline "$B" --out "$WORK/16.json" \
        --md "$WORK/16.md" --mechanism-md "$WORK/16-mech.md" >"$WORK/16.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "baseline 缺格 -> 非零退出 (rc=$RC)"; else bad "baseline 缺格 -> 非零退出（rc=0）"; fi
has "$WORK/16.log" "pB" "报错点名了缺的是哪一对"
noent "$WORK/16.json" "不产出 JSON"
noent "$WORK/16-mech.md" "不产出 mechanism 片段"

echo "== T-BA-17: 撞预算标记 —— fuzz_chain_time ≥ 95% 预算才算「卡住」 =="
# PREREG §1.2 的案例选择依据就是"60 s 预算真的卡住了"。D4 要复核的是同一件事在 600 s
# 下是否仍然成立：若某一格根本没撞预算，那它放大预算后行为不变是**理所当然**的，
# 不能算作"预算不是瓶颈"的证据。
B="$WORK/base17"; C="$WORK/cur17"; mk_pair_trees "$B" "$C" 2
# 把 pA/full 的 current 改成远未撞预算（17 s，实测 OmegaTester full 就是这种形态）
mk_chains "$C" pA full 5 "1:1" "17000:17500"
python3 "$BA" --evidence "$C" --baseline "$B" --budget-ms 600000 \
        --out "$WORK/17.json" --md "$WORK/17.md" --mechanism-md "$WORK/17-mech.md" >/dev/null 2>&1
check "撞预算 fixture 退出码 0" "$?" "0"
check "  pA/full 标记为未撞预算" \
  "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['mechanism']
c=[x for x in m['cells'] if x['pair']=='pA' and x['arm']=='full'][0]
print(c['saturated_current'])" "$WORK/17.json")" "False"
check "  pB/off（640000/638000 ms ≥ 570000）标记为撞预算" \
  "$(python3 -c "
import json,sys
m=json.load(open(sys.argv[1]))['mechanism']
c=[x for x in m['cells'] if x['pair']=='pB' and x['arm']=='off'][0]
print(c['saturated_current'])" "$WORK/17.json")" "True"
has "$WORK/17-mech.md" "未撞预算" "片段点出有格子未撞预算"
has "$WORK/17-mech.md" "理所当然" "  并说明这种格子的「不变」不能当作证据"

echo "== T-BA-18: 基线与当前轮数不同时，必须比走通**比例**而不是走通**计数** =="
# 真实情形正是如此：D3 每格 n=20 或 40，D4 每格只有 n=2。若按计数比较，
# 基线走通 2/40 与当前走通 1/2 会被判成"改变了"，而两者的比例都是 0.5、其实没变。
# 变异测试 M16（把 walk_fraction 比较换成 walked 计数比较）曾 137/137 全绿，
# 就是因为 T-BA-14/15 的 fixture 里基线与当前轮数恰好相同。
B="$WORK/base18"; C="$WORK/cur18"; mk_pair_trees "$B" "$C" 2
# pA/off：基线 4 轮走通 2（比例 0.5），当前 2 轮走通 1（比例 0.5）—— 计数 2≠1，比例相同
mk_chains "$B" pA off 4 "3:3:2:2" "604000:603000:604000:603000"
mk_chains "$C" pA off 4 "3:2"     "604000:603000"
python3 "$BA" --evidence "$C" --baseline "$B" --out "$WORK/18.json" \
        --md "$WORK/18.md" --mechanism-md "$WORK/18-mech.md" >/dev/null 2>&1
check "轮数不等的 fixture 退出码 0" "$?" "0"
check "  pA/off 基线走通 2/4" \
  "$(python3 -c "
import json,sys
c=[x for x in json.load(open(sys.argv[1]))['mechanism']['cells']
   if x['pair']=='pA' and x['arm']=='off'][0]
print(f\"{c['walked_baseline']}/{c['baseline']['n']}\")" "$WORK/18.json")" "2/4"
check "  pA/off 当前走通 1/2" \
  "$(python3 -c "
import json,sys
c=[x for x in json.load(open(sys.argv[1]))['mechanism']['cells']
   if x['pair']=='pA' and x['arm']=='off'][0]
print(f\"{c['walked_current']}/{c['current']['n']}\")" "$WORK/18.json")" "1/2"
check "  比例相同（0.5 = 0.5）故 changed = False" \
  "$(python3 -c "
import json,sys
c=[x for x in json.load(open(sys.argv[1]))['mechanism']['cells']
   if x['pair']=='pA' and x['arm']=='off'][0]
print(c['changed'])" "$WORK/18.json")" "False"
has "$WORK/18-mech.md" "未改变任何" "结论句仍是「未改变任何一格」（计数 2≠1 不算改变）"
nohas "$WORK/18-mech.md" "改变了至少" "  不因计数不等而误报「改变了至少一格」"

echo "== T-BA-19: 基线与当前各按**自己的**预算判定撞线，不共用阈值 =="
# D3 是 60 s 预算、D4 是 600 s。若两侧共用 600 s 的阈值，基线那些跑了 68 s 的链
# （在 60 s 预算下明明是撞线的）会被判成"未撞预算"，而这个字段会写进 JSON。
B="$WORK/base19"; C="$WORK/cur19"; mk_pair_trees "$B" "$C" 2
mk_chains "$B" pA off 5 "3:3" "68000:68000"      # 基线：68 s 对 60 s 预算 -> 撞线
mk_chains "$C" pA off 5 "3:3" "604000:604000"    # 当前：604 s 对 600 s 预算 -> 撞线
sat() { python3 -c "
import json,sys
c=[x for x in json.load(open(sys.argv[1]))['mechanism']['cells']
   if x['pair']=='pA' and x['arm']=='off'][0]
print(c[sys.argv[2]]['saturated'])" "$1" "$2"; }
python3 "$BA" --evidence "$C" --baseline "$B" --budget-ms 600000 --baseline-budget-ms 60000 \
        --out "$WORK/19.json" --md "$WORK/19.md" --mechanism-md "$WORK/19-mech.md" >/dev/null 2>&1
check "分预算 fixture 退出码 0" "$?" "0"
check "  基线 68000 ms 对 60 s 预算 -> 撞线" "$(sat "$WORK/19.json" baseline)" "True"
check "  当前 604000 ms 对 600 s 预算 -> 撞线" "$(sat "$WORK/19.json" current)" "True"
check "  JSON 记下基线预算 60000" "$(jv "$WORK/19.json" mechanism.baseline_budget_ms)" "60000"
check "  JSON 记下当前预算 600000" "$(jv "$WORK/19.json" mechanism.budget_ms)" "600000"
has "$WORK/19-mech.md" "60000" "片段写出基线预算"
has "$WORK/19-mech.md" "600000" "片段写出当前预算"
# 反向：把基线预算误设成 600000，同一批链就该判成未撞线（证明这个字段真由参数驱动，
# 而不是被写死成 True）
python3 "$BA" --evidence "$C" --baseline "$B" --budget-ms 600000 --baseline-budget-ms 600000 \
        --out "$WORK/19b.json" --md "$WORK/19b.md" >/dev/null 2>&1
check "基线预算误设 600000 时 -> 基线判为未撞线" "$(sat "$WORK/19b.json" baseline)" "False"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
