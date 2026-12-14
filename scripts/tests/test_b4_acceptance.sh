#!/usr/bin/env bash
# SPEC2 §4 B4 的 11 条验收标准逐条**机械**核验（常驻回归，由 run_all.sh 自动发现）。
#
# 为什么入库：这 11 条是 B4 的验收依据，而"人读一遍就打勾"不算核验。入库后任何人检出仓库
# 都能重跑，SPEC2 §4 B4 清单里每个勾都有可复现的一手命令支撑。
# 依赖的证据全部在版本控制里（experiments/dec-feedback*/、MUTATIONS.md、源码与测试树），
# 不依赖任何 git-ignored 的 scratch 目录。
#
# 为什么必须机械：人读一遍就打勾，等于把"我看过"当成"它成立"。B0—B3 的教训是，
# 每一条验收标准都有一个能让它看起来通过、实际没通过的路径（负向断言空过、
# 文件不存在被当成 0、免责句自己触发禁词、git add 静默跳过被忽略的路径）。
# 本脚本对每条都给出一手命令与一手输出，不达成的一条都不许勾。
#
# 用法：scripts/tests/test_b4_acceptance.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
ROOT="$PWD"

PASS=0; FAIL=0; NOTE=0
p(){ PASS=$((PASS+1)); echo "  ✅ $1"; }
f(){ FAIL=$((FAIL+1)); echo "  ❌ $1"; }
n(){ NOTE=$((NOTE+1));  echo "  ⚠️  $1"; }
# ge <实际> <下限> <说明>
ge(){ if [ "$1" -ge "$2" ] 2>/dev/null; then p "$3（实得 $1 ≥ $2）"; else f "$3（实得 $1 < $2）"; fi; }
eq(){ if [ "$1" = "$2" ]; then p "$3"; else f "$3（期望 [$2] 实得 [$1]）"; fi; }

JAVA=Magneto/magneto-engine/src/main/java/com/magneto
TEST=Magneto/magneto-engine/src/test/java/com/magneto
SNAP=experiments/dec-feedback-snapshot
BATCH=experiments/dec-feedback
MUT="$BATCH/MUTATIONS.md"
ntest(){ local c; c=$(grep -c "@Test" "$1" 2>/dev/null || true); echo "${c:-0}"; }

echo "════ 验收第 1 条：FailureDiagnoser ≥5 类 + ≥12 单测，每类 ≥1 例 ════"
NCAT=$(grep -cE "^    [A-Z_]+\(" "$JAVA/feedback/FailureCategory.java" 2>/dev/null || echo 0)
ge "$NCAT" 5 "FailureCategory 枚举常量数"
ge "$(ntest "$TEST/feedback/FailureDiagnoserTest.java")" 12 "FailureDiagnoserTest 的 @Test 数"
for c in COMPILE_ERROR RUNTIME_EXCEPTION TARGET_UNREACHED TIMEOUT REACHED_NOT_TRIGGERED; do
  ge "$(grep -c "$c" "$TEST/feedback/FailureDiagnoserTest.java")" 1 "第 1 条：类别 $c 在测试里出现"
done
ge "$(grep -c 'allFiveCategoriesAreDeclared' "$TEST/feedback/FailureDiagnoserTest.java")" 1 "存在 allFiveCategoriesAreDeclared"

echo "════ 验收第 2 条：ConstraintRefiner 只增不剪 + 单次 ≤5 条 + ≥8 单测 ════"
ge "$(ntest "$TEST/feedback/ConstraintRefinerTest.java")" 8 "ConstraintRefinerTest 的 @Test 数"
HIT=$(grep -rnE "support|prune|evict|confidence" "$JAVA/feedback/" --include='*.java' 2>/dev/null | grep -c . || true)
eq "$HIT" "0" "feedback 包无 support|prune|evict|confidence（结构上不存在剪枝概念）"
ge "$(grep -c 'DEFAULT_MAX' "$JAVA/feedback/ConstraintRefiner.java")" 1 "存在 DEFAULT_MAX 常量"
eq "$(grep -oE 'DEFAULT_MAX = [0-9]+' "$JAVA/feedback/ConstraintRefiner.java" | grep -oE '[0-9]+')" "5" "DEFAULT_MAX == 5"
ge "$(grep -cE 'nothingIsEverRemovedOrReordered|onlyGrow' "$TEST/feedback/ConstraintRefinerTest.java")" 1 "存在「只增不剪」的断言"

echo "════ 验收第 3 条：ExperienceStore JSONL + Top-k（默认 3）+ ≥8 单测含空库 ════"
ge "$(ntest "$TEST/feedback/ExperienceStoreTest.java")" 8 "ExperienceStoreTest 的 @Test 数"
ge "$(grep -ciE 'empty|missing|noSuchFile|absent' "$TEST/feedback/ExperienceStoreTest.java")" 1 "含空库/缺文件用例"
ge "$(grep -c 'retrieveTopK' "$JAVA/feedback/ExperienceStore.java")" 1 "存在 retrieveTopK"
ge "$(grep -c 'bandOf' "$JAVA/feedback/ExperienceStore.java")" 1 "按分数区间检索（bandOf）"
# 顶 band 必须由 BAND_WIDTH 推导，不能是字面量 0.8（Pre-flight ruling）
# ⚠️ 不能用 grep -n 再按 ^ 过滤注释：-n 会在行首加 "NN:"，锚点因此永不匹配，
#    javadoc 里那句「不要写死 0.8」的解释会被当成代码命中（本脚本第一版就栽在这里）。
LIT08=$(grep -E '0\.8[^0-9]' "$JAVA/feedback/ExperienceStore.java" 2>/dev/null \
        | grep -vE '^\s*(\*|//|/\*)' | grep -c . || true)
eq "${LIT08:-0}" "0" "顶 band 无字面量 0.8（由 1.0 − BAND_WIDTH 推导；javadoc 提及不算）"
eq "$(grep -c 'return 1.0 - FailureDiagnoser.BAND_WIDTH' "$JAVA/feedback/ExperienceStore.java")" "1" \
   "topBand() 确实由 BAND_WIDTH 推导" 

echo "════ 验收第 4 条：复用 validateInvokeResult，未新造成功判据 ════"
HIT=$(grep -rnE "ValidateResult|validateInvokeResult|isSuccess" "$JAVA/feedback/" --include='*.java' 2>/dev/null \
      | grep -vE ':[0-9]+: *(\*|//|/\*)' | grep -c . || true)
eq "$HIT" "0" "feedback 包**代码行**无第二套成功判据（javadoc 提及不算）"
ge "$(grep -c 'assertSame' "$TEST/feedback/FeedbackRetryLoopTest.java")" 1 "FeedbackRetryLoopTest 用 assertSame 钉住「返回的就是 attempt 产出的那个对象」"
ge "$(grep -c 'validateInvokeResult' "$JAVA/fuzz/runner/StepFuzzRunner.java")" 1 "StepFuzzRunner 仍是唯一成功判据的所在地"

echo "════ 验收第 5 条：k=0 时 full 臂 prompt 集合与 f18be25f diff 为空 ════"
V=$(scripts/compare_prompt_sets.sh "$SNAP/baseline-f18be25f/full/rep1/output/prompts" \
        "$SNAP/current-k0/full/rep1/output/prompts" \
        "$SNAP/current-k0-repeat/full/rep1/output/prompts" 2>/dev/null | awk '$1=="verdict"{print $2}')
eq "$V" "EQUIVALENT" "compare_prompt_sets.sh 的判定"
# prompt 快照必须真的入库（.gitignore 的全局 output/ 规则曾静默吞掉它们）
ge "$(git ls-files "$SNAP" | grep -c '/prompts/')" 4 "prompt 快照文件已入版本控制（≥4）"
ge "$(git ls-files "$SNAP" | grep -c 'llm-calls.txt')" 4 "计数文件已入版本控制"
# 不得用 off 臂做这条 diff
# ⚠️ 不能直接 grep "off.*prompt.*diff" 然后断言为 0：RESULTS.md 里那句
#    「本报告**没有**对 off 臂做任何 prompt diff」会自己命中，把合规的披露判成违规
#    ——与 verdict() 里「不得写成阴性」触发禁词断言是同一形态。
#    改为：正向断言披露句在场 + 断言没有对 off 臂**实际执行**过比较脚本。
ge "$(grep -c '没有对' "$BATCH/RESULTS.md")" 1 "RESULTS.md 明确声明未对 off 臂做 prompt diff"
OFFRUN=$(grep -c 'compare_prompt_sets.sh.*--off\|compare_prompt_sets.sh.*[^a-z]off/' "$BATCH/RESULTS.md" 2>/dev/null || true)
eq "${OFFRUN:-0}" "0" "RESULTS.md 里没有对 off 臂实际执行比较脚本的记录"
eq "$(find "$SNAP" -maxdepth 1 -type d -name '*off*' | grep -c . || true)" "0" "快照目录里没有 off 臂（未采集即无从误用）"
ge "$(grep -c '不得测 .off. 臂\|不得测 off 臂' "$BATCH/RESULTS.md")" 1 "RESULTS.md 保留了那句 ⚠️ 警告"
ge "$(grep -c 'EQUIVALENT' "$BATCH/RESULTS.md")" 1 "RESULTS.md 引用了运行级判定"
ge "$(grep -c '111 增 / 2 删' "$BATCH/RESULTS.md")" 1 "RESULTS.md 记录了代码审查的 diff 规模"

echo "════ 验收第 5 条补充：k=0 臂 output/ 的实际产物（正向点数，最终评审 Important #4）════"
K0REP=$(ls -d "$BATCH"/tree/*/fb-k0/rep1 2>/dev/null | head -1)
if [ -z "$K0REP" ]; then f "找不到 fb-k0 的 rep1 目录"; else
  CNT=$(ls "$K0REP/output" | grep -c '^feedback-' || true)
  eq "${CNT:-0}" "2" "k=0 rep 的 output/ 里恰有 2 个 feedback-* 文件（两个计数文件，值恒 0；基线 f18be25f 一个都不写）"
  [ -e "$K0REP/output/feedback-trigger-count.txt" ] && f "k=0 rep 不该有触发日志" || p "k=0 rep 无触发日志"
  [ -e "$K0REP/output/experience-store.jsonl" ]     && f "k=0 rep 不该有经验库"   || p "k=0 rep 无经验库"
  eq "$(cat "$K0REP/output/feedback-llm-calls.txt")" "0" "k=0 rep 的 feedback-llm-calls == 0"
fi
# ⚠️ 这里只能用**正向**断言：RESULTS.md 为了更正而引用了那句错的说法，
#    负向 grep 会被驳斥句自己触发（与 verdict() 的「不得写成阴性」同形态）。
ge "$(grep -c '准确的说法是' "$BATCH/RESULTS.md")" 1 "RESULTS.md §2 已把 k=0 的产物范围更正为「不产生 store 与触发日志」"
ge "$(grep -c '不是.*不产生任何新文件' "$BATCH/RESULTS.md")" 1 "RESULTS.md §7 同步更正"

echo "════ 验收第 6 条：≥6 单测 + ≥2 次故意变异均被捕获 ════"
ge "$(ntest "$TEST/feedback/FeedbackRetryLoopTest.java")" 6 "FeedbackRetryLoopTest 的 @Test 数"
# 变异记录必须在**版本控制里**：scratch ledger 是 git-ignored 的，删掉即永久消失，
# 而验收第 6 条的全部证据就是这张表。
[ -f "$MUT" ] && p "变异记录已入库（$MUT）" || f "变异记录已入库（$MUT 缺失）"
NMUT=$(grep -cE '^\| M' "$MUT" 2>/dev/null || true)
ge "${NMUT:-0}" 2 "MUTATIONS.md 里的变异条数"
NSURV=$(grep -cE 'SURVIVED|存活 [1-9]|未捕获 [1-9]' "$MUT" 2>/dev/null || true)
eq "${NSURV:-0}" "0" "MUTATIONS.md 里没有存活的变异"
ge "$(grep -c '全部被捕获，存活 0 次' "$MUT")" 1 "MUTATIONS.md 明确声明存活 0 次"
# 每条变异都必须记了 red 数（末列），否则"被捕获"没有量化依据
NRED=$(awk -F'|' '/^\| M/ {gsub(/ /,"",$6); if ($6 ~ /^[0-9]+$/ && $6+0 >= 1) n++} END{print n+0}' "$MUT")
eq "$NRED" "${NMUT:-0}" "每条变异都记了 ≥1 的 red 数"

echo "════ 验收第 7 条：触发计数 ≥1 ════"
ge "$(cat "$SNAP"/current-k3/full/rep1/output/feedback-trigger-count.txt | grep -c .)" 1 "快照 C 臂触发日志行数"
BT=$(cat "$BATCH"/tree/*/fb-k3/rep*/output/feedback-trigger-count.txt 2>/dev/null | grep -c .)
ge "$BT" 1 "批次 fb-k3 臂触发日志总行数"
eq "$(head -1 "$SNAP/current-k3/full/rep1/output/feedback-trigger-count.txt" | awk -F'\t' '{print NF}')" "5" "五列 TSV 格式"
# 触发文件必须入库，否则这条验收无法复核
ge "$(git ls-files "$BATCH/tree" | grep -c 'feedback-trigger-count.txt')" 12 "触发日志已入版本控制（12 份）"

echo "════ 验收第 8 条：两个计数文件都存在、后者 >0、无重复计数 ════"
C3="$SNAP/current-k3/full/rep1/output"
[ -f "$C3/llm-calls.txt" ] && p "llm-calls.txt 存在" || f "llm-calls.txt 存在"
[ -f "$C3/feedback-llm-calls.txt" ] && p "feedback-llm-calls.txt 存在" || f "feedback-llm-calls.txt 存在"
FB=$(cat "$C3/feedback-llm-calls.txt")
if [ "$FB" -gt 0 ] 2>/dev/null; then p "feedback-llm-calls > 0（实得 $FB）"; else f "feedback-llm-calls > 0（实得 $FB）"; fi
python3 - <<'PY'
import csv,io,os,sys
S="experiments/dec-feedback-snapshot"
bad=0
for tag,d in [("A","baseline-f18be25f"),("B","current-k0"),("B'","current-k0-repeat"),("C","current-k3")]:
    rep=os.path.join(S,d,"full","rep1")
    def num(fn):
        p=os.path.join(rep,"output",fn)
        return 0 if not os.path.exists(p) else int(open(p).read().split("\n")[0].strip() or 0)
    rows=[r for r in csv.DictReader(io.open(os.path.join(S,d,"full","steps.csv"),encoding="utf-8"))
          if r["source"]=="projection-jsonl"]
    s=sum(int(r["llm_calls"]) for r in rows if r["llm_calls"])
    tot=num("llm-calls.txt")+num("feedback-llm-calls.txt")
    print(f"  {'✅' if tot==s else '❌'} 三数对账 {tag}: {num('llm-calls.txt')} + {num('feedback-llm-calls.txt')} = {tot} vs steps.csv {s}")
    bad += (tot!=s)
sys.exit(1 if bad else 0)
PY
[ $? -eq 0 ] && p "四次运行的三数对账全部 MATCH（无重复计数、无遗漏）" || f "三数对账有 MISMATCH"
eq "$(cat "$SNAP/current-k0/full/rep1/output/feedback-llm-calls.txt")" "0" "k=0 臂 feedback-llm-calls == 0"
[ -e "$SNAP/current-k0/full/rep1/output/feedback-trigger-count.txt" ] \
  && f "k=0 臂不该有触发文件" || p "k=0 臂无触发文件（disabled 分支不建文件）"

echo "════ 验收第 9 条：消融不劣化 + 三项报告 ════"
python3 - <<'PY'
import json,sys
j=json.load(open("experiments/dec-feedback/feedback.json"))
nd=j["non_degradation"]; t=j["totals"]; lc=j["llm_comparison"]
ok = nd["verdict"]=="不劣化"
print(f"  {'✅' if ok else '❌'} 不劣化判定 = {nd['verdict']}（walk_degenerate={nd['walk_degenerate']}）")
need=["触发总数","翻转总数","剔除反馈调用后的两臂 LLM 对比"]
md=open("experiments/dec-feedback/feedback.md",encoding="utf-8").read()
for k in need:
    print(f"  {'✅' if k in md else '❌'} feedback.md 含报告要求①②③之一：{k}")
    ok = ok and (k in md)
print(f"  {'✅' if len(t['by_category'])==5 else '❌'} 按类别分布列全 5 类（实得 {len(t['by_category'])}）")
ok = ok and len(t["by_category"])==5
print(f"  {'✅' if 'p_value' not in json.dumps(j) else '❌'} JSON 不含 p 值/区间")
ok = ok and "p_value" not in json.dumps(j)
sys.exit(0 if ok else 1)
PY
[ $? -eq 0 ] && p "第 9 条全部子项成立" || f "第 9 条有子项不成立"
eq "$(python3 -c "import json;m=json.load(open('experiments/dec-feedback.json'))['reps'];print(len(m))")" "30" "矩阵 30 个 rep"
eq "$(awk -F'\t' '$2=="ok"' "$BATCH/status.tsv" | grep -c .)" "30" "status.tsv 里 ok 的 rep 数"

echo "════ 验收第 10 条：措辞约束 ════"
python3 - <<'PY'
import json,sys,re
j=json.load(open("experiments/dec-feedback/feedback.json"))
t,fl,v=j["totals"]["triggers"],j["totals"]["flips"],j["verdict"]
md=open("experiments/dec-feedback/feedback.md",encoding="utf-8").read()
line=[l for l in md.splitlines() if l.startswith("**判定：**")]
ok=True
if not line: print("  ❌ 找不到判定行"); sys.exit(1)
line=line[0]
print(f"  实测 triggers={t} flips={fl}")
print(f"  判定行: {line}")
if t==0:
    ok = ("机制未生效" in line) and ("阴性" not in line)
elif fl==0:
    ok = ("阴性" in line) and ("机制未生效" not in line)
else:
    ok = ("机制未生效" not in line) and ("阴性" not in line) and (str(fl) in line)
print(f"  {'✅' if ok else '❌'} 判定句用词与 triggers/flips 的实际值匹配")
for w in ("显著优于","显著劣于","显著提升","显著下降"):
    hit = w in md
    print(f"  {'❌' if hit else '✅'} feedback.md 不含方向性措辞「{w}」")
    ok = ok and not hit
sys.exit(0 if ok else 1)
PY
[ $? -eq 0 ] && p "第 10 条成立" || f "第 10 条不成立"
ge "$(grep -c 'verdict()' "$BATCH/RESULTS.md")" 1 "RESULTS.md §6 引用了 verdict() 的三态"

echo "════ 验收第 11 条：新增单测 ≥34 + 全量 mvn 绿 ════"
NEW=$(git diff fd6614dd..HEAD -- '*/src/test/*' | grep -c "^+.*@Test" || true)
ge "$NEW" 34 "B4 新增 @Test 数（fd6614dd..HEAD）"
TOT=$(find "$TEST" -name '*Test.java' | wc -l)
ge "$TOT" 1 "测试文件总数（仅记录）= $TOT"
echo "  ℹ️  mvn -pl magneto-engine test 的结果见 Step 8 的单独运行（本脚本不跑 JVM）"

echo
echo "════════════════════════════════"
echo "机械核验：通过 $PASS / 失败 $FAIL / 提示 $NOTE"
[ "$FAIL" -eq 0 ] && echo "11 条验收标准全部可勾" || echo "有 $FAIL 项不达成 —— 不许勾"
[ "$FAIL" -eq 0 ]
