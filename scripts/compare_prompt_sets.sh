#!/usr/bin/env bash
# 比较两次运行落盘的 prompt 集合（SPEC2 §4 B4 验收第 5 条的判据）。
#
# prompt 文件名是 sha256(prompt) 的前 16 位，所以「文件名集合相等」蕴含「prompt 内容
# 集合相等」——不必读文件内容，也不必担心大文件。反馈 prompt 带 .feedback 中缀，
# 与同名主 prompt 是**不同**条目：中缀若被剥掉，反馈臂的 prompt 就会被算成与基线相同。
#
# 用法：
#   scripts/compare_prompt_sets.sh DIR_A DIR_B [DIR_BPRIME]
#
#   DIR_A       基线（f18be25f + dump 补丁）的 prompts 目录
#   DIR_B       当前 jar、k=0 的 prompts 目录
#   DIR_BPRIME  与 B **完全相同**配置的第二次运行（同 jar、同开关）
#
# 为什么第三个参数是必需的而不是可选的：RNG 未播种（§1 非目标），
# PromptGenerator 用 fuzzContext 的运行时取值渲染约束，而那些取值取决于 fuzzing 的
# 随机过程。同一个 jar 连跑两次，prompt 集合本身就可能不同。没有 B′ 这个对照，
# A/B 之间的任何差异都无法归因到 B4——所以缺 B′ 时本脚本报 NEEDS_REPEAT，
# 不替使用者猜。
#
# 输出（机器可读，每行 `键 值` 或 `entry 桶 文件名`）：
#   only_in_a N / only_in_b N
#   noise_only_in_b N / noise_only_in_bprime N     （仅在给了 DIR_BPRIME 时）
#   entry <桶> <文件名>                             （逐条列出，不许只报「存在差异」）
#   verdict <EQUIVALENT|NEEDS_REPEAT|NOISE_EXPLAINS|REAL_DIFFERENCE>
#
# 退出码：0 = 比较完成（verdict 见输出）；2 = 用法错误或比较无意义。
set -uo pipefail

usage() { echo "用法: $(basename "$0") DIR_A DIR_B [DIR_BPRIME]" >&2; exit 2; }

[ $# -eq 2 ] || [ $# -eq 3 ] || usage
DIR_A="$1"; DIR_B="$2"; DIR_BP="${3:-}"

for d in "$DIR_A" "$DIR_B" ${DIR_BP:+"$DIR_BP"}; do
  [ -d "$d" ] || { echo "目录不存在: $d" >&2; exit 2; }
done

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# 只列文件（不含子目录），LC_ALL=C 保证字节序稳定、跨机器可复现
list_dir() { ( cd "$1" && find . -maxdepth 1 -type f | sed 's|^\./||' | LC_ALL=C sort ); }

list_dir "$DIR_A"  > "$WORK/a"
list_dir "$DIR_B"  > "$WORK/b"

NA=$(wc -l < "$WORK/a"); NB=$(wc -l < "$WORK/b")

# 假绿防线：两边都空说明 --dump-prompts 根本没生效，此时「集合相等」是真的，
# 但它证明的是"两次都没落盘"，不是"k=0 没改变 prompt"。必须硬失败。
if [ "$NA" -eq 0 ] && [ "$NB" -eq 0 ]; then
  echo "两个 prompt 集合都是 empty（0 个文件）：--dump-prompts 可能没生效，" >&2
  echo "比较无意义。请先确认运行确实落盘了 prompt。目录: $DIR_A / $DIR_B" >&2
  exit 2
fi

# comm 要求两边都已按同一 collation 排序；list_dir 已保证
comm -23 "$WORK/a" "$WORK/b" > "$WORK/only_a"
comm -13 "$WORK/a" "$WORK/b" > "$WORK/only_b"
OA=$(wc -l < "$WORK/only_a"); OB=$(wc -l < "$WORK/only_b")

echo "count_a $NA"
echo "count_b $NB"
echo "only_in_a $OA"
echo "only_in_b $OB"
while IFS= read -r n; do [ -n "$n" ] && echo "entry only_in_a $n"; done < "$WORK/only_a"
while IFS= read -r n; do [ -n "$n" ] && echo "entry only_in_b $n"; done < "$WORK/only_b"

NOISE_TOTAL=0
if [ -n "$DIR_BP" ]; then
  list_dir "$DIR_BP" > "$WORK/bp"
  comm -23 "$WORK/b" "$WORK/bp" > "$WORK/nb"
  comm -13 "$WORK/b" "$WORK/bp" > "$WORK/nbp"
  NB1=$(wc -l < "$WORK/nb"); NB2=$(wc -l < "$WORK/nbp")
  NOISE_TOTAL=$((NB1 + NB2))
  echo "noise_only_in_b $NB1"
  echo "noise_only_in_bprime $NB2"
  while IFS= read -r n; do [ -n "$n" ] && echo "entry noise_only_in_b $n"; done < "$WORK/nb"
  while IFS= read -r n; do [ -n "$n" ] && echo "entry noise_only_in_bprime $n"; done < "$WORK/nbp"
fi

if [ "$OA" -eq 0 ] && [ "$OB" -eq 0 ]; then
  # 集合已经相等，同 jar 噪声不改变这个结论（但仍如实报出，见上面的 noise_* 行）
  V=EQUIVALENT
elif [ -z "$DIR_BP" ]; then
  V=NEEDS_REPEAT
elif [ "$NOISE_TOTAL" -gt 0 ]; then
  V=NOISE_EXPLAINS
else
  V=REAL_DIFFERENCE
fi
echo "verdict $V"
exit 0
