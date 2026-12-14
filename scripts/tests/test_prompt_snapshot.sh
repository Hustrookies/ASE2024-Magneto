#!/usr/bin/env bash
# B4 验收测试：prompt 集合比较脚本（SPEC2 §4 B4 验收第 5 条的判据本身）。
#
# 为什么判据值得单独测：验收第 5 条要求「k=0 时 prompt 集合与 f18be25f 字节一致」。
# 这条判定有两个方向的假绿，都会在数据上完全看不出来：
#   1) 目录不存在 —— ls 失败、两个集合都为空、diff 为空，于是报「等价」。
#      实际发生的是路径写错了，比较根本没做。
#   2) 两次运行都没落任何 prompt —— 集合确实相等（都空），但那是 --dump-prompts
#      没生效，不是 k=0 没改变 prompt。
# 阶段 B 已有六次「负向断言空过为绿」，这两条是同一种失效在比较脚本里的形态。
#
# 判读规则来自计划 Task 11 Step 4：RNG 未播种（§1 非目标），所以同一个 jar 连跑两次
# prompt 集合也可能不同。必须先量出「同 jar 噪声」B vs B′，才能解释 A vs B 的差异。
# 脚本把这个规则编码成四种 verdict，本测试逐种钉住。
#
# 用法：scripts/tests/test_prompt_snapshot.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CMP="$REPO_ROOT/scripts/compare_prompt_sets.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 致命前置条件：被测脚本不存在时，下面所有「期望非零退出」的用例都会因为
# bash 打不开文件而空过为绿。
if [ ! -f "$CMP" ]; then
  bad "compare_prompt_sets.sh 存在"
  echo; echo "通过 $PASS / 失败 $FAIL"
  echo "（被测脚本不存在，后续断言全部无意义，直接终止）"; exit 1
fi

RC=0; OUT=""; ERR=""
# cmp_sets <dir...> —— 跑一次比较，导出 RC / OUT / ERR
cmp_sets() {
  OUT="$("$CMP" "$@" 2>"$WORK/err")"; RC=$?
  ERR="$(cat "$WORK/err")"
}
# field <key> —— 从输出里取某个计数
field() { printf '%s\n' "$OUT" | awk -v k="$1" '$1==k {print $2; f=1} END{if(!f) print "MISSING"}'; }
# nentries <bucket> —— 数某个 bucket 下报了几条具体条目
nentries() { printf '%s\n' "$OUT" | grep -c "^entry $1 " || true; }

mkd() { local d="$WORK/$1"; mkdir -p "$d"; shift; for f in "$@"; do : > "$d/$f"; done; printf '%s' "$d"; }

# ── T1：集合相同 → EQUIVALENT，且退出码为 0 ─────────────────────────────
A="$(mkd t1a aaa.txt bbb.txt)"; B="$(mkd t1b aaa.txt bbb.txt)"
cmp_sets "$A" "$B"
check "T1 退出码 0"          "$RC"            "0"
check "T1 only_in_a=0"       "$(field only_in_a)" "0"
check "T1 only_in_b=0"       "$(field only_in_b)" "0"
check "T1 verdict"           "$(field verdict)"   "EQUIVALENT"

# ── T2：A 多一个文件、未提供 B′ → 必须报 NEEDS_REPEAT，不得直接判差异 ──
# 没有同 jar 噪声做对照，任何 A/B 差异都无法归因；脚本不许替使用者猜。
A="$(mkd t2a aaa.txt bbb.txt ccc.txt)"; B="$(mkd t2b aaa.txt bbb.txt)"
cmp_sets "$A" "$B"
check "T2 only_in_a=1"       "$(field only_in_a)" "1"
check "T2 报出具体条目"      "$(nentries only_in_a)" "1"
check "T2 条目名可见"        "$(printf '%s' "$OUT" | grep -c 'ccc\.txt')" "1"
check "T2 verdict"           "$(field verdict)"   "NEEDS_REPEAT"

# ── T3：B′ 与 B 相同、A≠B → 真实差异（噪声为零，差异只能来自 B4）──────
A="$(mkd t3a aaa.txt zzz.txt)"; B="$(mkd t3b aaa.txt)"; BP="$(mkd t3bp aaa.txt)"
cmp_sets "$A" "$B" "$BP"
check "T3 noise_only_in_b=0"     "$(field noise_only_in_b)"     "0"
check "T3 noise_only_in_bprime=0" "$(field noise_only_in_bprime)" "0"
check "T3 verdict"               "$(field verdict)"             "REAL_DIFFERENCE"

# ── T4：A≠B 且 B≠B′ → 同 jar 噪声足以解释，判 NOISE_EXPLAINS 并报条数 ──
# 注意 fixture 必须让 A≠B：若 A==B，按 verdict 优先级会先判 EQUIVALENT，
# 噪声再大也不改变结论（那是 T5 要测的情形，不是这一条）。
A="$(mkd t4a aaa.txt x1.txt)"; B="$(mkd t4b aaa.txt x2.txt)"; BP="$(mkd t4bp aaa.txt x3.txt)"
cmp_sets "$A" "$B" "$BP"
check "T4 only_in_a=1"           "$(field only_in_a)"          "1"
check "T4 only_in_b=1"           "$(field only_in_b)"          "1"
check "T4 noise_only_in_b=1"     "$(field noise_only_in_b)"    "1"
check "T4 noise_only_in_bprime=1" "$(field noise_only_in_bprime)" "1"
check "T4 噪声条目逐条列出"      "$(( $(nentries noise_only_in_b) + $(nentries noise_only_in_bprime) ))" "2"
check "T4 verdict"               "$(field verdict)"            "NOISE_EXPLAINS"

# ── T5：A==B 但 B≠B′ → 集合已经相等，噪声不改变结论，仍判 EQUIVALENT ──
A="$(mkd t5a aaa.txt)"; B="$(mkd t5b aaa.txt)"; BP="$(mkd t5bp aaa.txt bbb.txt)"
cmp_sets "$A" "$B" "$BP"
check "T5 verdict（等价优先于噪声）" "$(field verdict)" "EQUIVALENT"
check "T5 仍如实报出噪声条数"        "$(field noise_only_in_bprime)" "1"

# ── T6：假绿防线一 —— 目录不存在必须硬失败，绝不能报 EQUIVALENT ────────
A="$(mkd t6a aaa.txt)"
cmp_sets "$A" "$WORK/does-not-exist"
check "T6 缺失目录退出码 2"  "$RC" "2"
check "T6 stderr 指明目录"   "$(printf '%s' "$ERR" | grep -c 'does-not-exist')" "1"
check "T6 不产出 EQUIVALENT" "$(printf '%s' "$OUT" | grep -c 'EQUIVALENT')" "0"

# ── T7：假绿防线二 —— 两边都空（--dump-prompts 没生效）必须硬失败 ──────
A="$(mkd t7a)"; B="$(mkd t7b)"
cmp_sets "$A" "$B"
check "T7 双空退出码 2"      "$RC" "2"
check "T7 stderr 说明原因"   "$(printf '%s' "$ERR" | grep -c 'empty')" "1"
check "T7 不产出 EQUIVALENT" "$(printf '%s' "$OUT" | grep -c 'EQUIVALENT')" "0"

# ── T8：单边为空不是错误（那正是 k=0 不写反馈 prompt 的情形）───────────
A="$(mkd t8a aaa.txt)"; B="$(mkd t8b)"
cmp_sets "$A" "$B"
check "T8 单边为空可用"      "$RC" "0"
check "T8 only_in_a=1"       "$(field only_in_a)" "1"
check "T8 only_in_b=0"       "$(field only_in_b)" "0"

# ── T9：.feedback.txt 中缀必须被当成不同条目，不得与同名主 prompt 混淆 ──
# 若把中缀剥掉再比，C 臂的反馈 prompt 就会被算成「与基线相同」，验收第 5 条假绿。
A="$(mkd t9a aaa.txt)"; B="$(mkd t9b aaa.feedback.txt)"
cmp_sets "$A" "$B"
check "T9 only_in_a=1"       "$(field only_in_a)" "1"
check "T9 only_in_b=1"       "$(field only_in_b)" "1"
check "T9 未误判等价"        "$(printf '%s' "$OUT" | grep -c 'EQUIVALENT')" "0"

# ── T10：参数个数错误 → 用法错误，退出码 2 ─────────────────────────────
cmp_sets "$(mkd t10a aaa.txt)"
check "T10 单参数退出码 2"   "$RC" "2"
cmp_sets
check "T10 零参数退出码 2"   "$RC" "2"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
