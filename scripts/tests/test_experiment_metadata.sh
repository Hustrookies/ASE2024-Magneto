#!/usr/bin/env bash
# B0 / T4d 验收测试：run_projection_experiment.sh 写入 per-rep 的 jar/git 溯源元数据，
# 并把 java 命令行（含 JVM 参数）记进 run.log。
#
# 对应 SPEC2.md §4 B0 验收标准：
#   - 每 rep 写 jar-sha256.txt / git-head.txt（聚合脚本据此做跨 rep 一致性校验）
#   - `--xmx` 生效且「run.log 可见 JVM 参数」
#   - batch_runner.sh 冻结的副本经 MAGNETO_FROZEN_JAR 生效
#
# 手法：用一个假 jar 让 java 立即失败，从而在秒级内验证元数据写入，不必跑真实实验。
#
# 用法：scripts/tests/test_experiment_metadata.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXP="$REPO_ROOT/scripts/run_projection_experiment.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

FAKE_JAR="$WORK/fake.jar"; echo "not a real jar" > "$FAKE_JAR"
FAKE_SHA=$(sha256sum "$FAKE_JAR" | awk '{print $1}')
FROZEN="$WORK/frozen.jar"; echo "frozen copy" > "$FROZEN"
FROZEN_SHA=$(sha256sum "$FROZEN" | awk '{print $1}')
GIT_HEAD=$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)

mkdir -p "$WORK/proj"                       # --project 只校验目录存在
GT="$REPO_ROOT/Magneto/groundtruth"

run_exp() {   # run_exp <out> [额外参数...]
  local out="$1"; shift
  bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$out" \
       --reps 1 --skip-fuzz --groundtruth "$GT" "$@" >"$out.log" 2>&1
}

echo "== T4d-1: 每 rep 写入 jar-sha256.txt 与 git-head.txt =="
run_exp "$WORK/e1" --jar "$FAKE_JAR"
REP="$WORK/e1/off/rep1"
if [ -f "$REP/jar-sha256.txt" ]; then
  check "jar-sha256.txt 内容 = 实际所用 jar 的 sha256" "$(cat "$REP/jar-sha256.txt")" "$FAKE_SHA"
else
  bad "jar-sha256.txt 已写入"
fi
if [ -f "$REP/git-head.txt" ]; then
  check "git-head.txt 内容 = 仓库 HEAD" "$(cat "$REP/git-head.txt")" "$GIT_HEAD"
else
  bad "git-head.txt 已写入"
fi

echo "== T4d-2: MAGNETO_FROZEN_JAR 优先于默认 target jar =="
MAGNETO_FROZEN_JAR="$FROZEN" run_exp "$WORK/e2"
REP2="$WORK/e2/off/rep1"
if [ -f "$REP2/jar-sha256.txt" ]; then
  check "未显式 --jar 时采用冻结副本" "$(cat "$REP2/jar-sha256.txt")" "$FROZEN_SHA"
else
  bad "jar-sha256.txt 已写入"
fi

echo "== T4d-3: 显式 --jar 覆盖 MAGNETO_FROZEN_JAR =="
MAGNETO_FROZEN_JAR="$FROZEN" run_exp "$WORK/e3" --jar "$FAKE_JAR"
REP3="$WORK/e3/off/rep1"
check "显式 --jar 生效" "$(cat "$REP3/jar-sha256.txt" 2>/dev/null)" "$FAKE_SHA"

echo "== T4d-4: run.log 可见 JVM 参数（--xmx 经 MAGNETO_XMX 传入）=="
MAGNETO_XMX=1500m run_exp "$WORK/e4" --jar "$FAKE_JAR"
has "$WORK/e4/off/rep1/run.log" "\-Xmx1500m" "run.log 记录了 -Xmx1500m"
has "$WORK/e4/off/rep1/run.log" "magneto-engine\|fake.jar" "run.log 记录了所用 jar 路径"

echo "== T4d-5: 未设 MAGNETO_XMX 时不得注入空的 -Xmx =="
run_exp "$WORK/e5" --jar "$FAKE_JAR"
if grep -q -- "-Xmx" "$WORK/e5/off/rep1/run.log" 2>/dev/null; then
  bad "未设 MAGNETO_XMX 时出现了 -Xmx（会传入空值）"
else
  ok "未设 MAGNETO_XMX 时不注入 -Xmx"
fi

echo "== T4d-6: 多 rep 各自写入且 sha 一致（聚合脚本校验的前提）=="
bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$WORK/e6" \
     --reps 3 --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" >"$WORK/e6.log" 2>&1
N=$(find "$WORK/e6/off" -name jar-sha256.txt | wc -l)
U=$(cat "$WORK/e6"/off/rep*/jar-sha256.txt 2>/dev/null | sort -u | wc -l)
check "3 个 rep 都有 jar-sha256.txt" "$N" "3"
check "3 个 sha 完全一致" "$U" "1"

echo "== T4d-7: JVM 失败时脚本自身必须非零退出（评审 C1 的根因）=="
# 此前 JVM 退出码只写进 exit-status，脚本自己照常跑到结尾 exit 0；而 batch_runner.sh 判定
# status 只看外层 rc，于是崩溃的一轮被记成 ok、批跑收尾还打印全绿。
run_exp "$WORK/e7" --jar "$FAKE_JAR"
RC=$?
if [ "$RC" -ne 0 ]; then ok "假 jar 让 JVM 失败 -> 脚本非零退出 (rc=$RC)"; else bad "假 jar 让 JVM 失败 -> 脚本非零退出（实际 rc=0，批跑会把崩溃记成 ok）"; fi
S7=$(cat "$WORK/e7/off/rep1/exit-status" 2>/dev/null)
if [ -n "$S7" ] && [ "$S7" != "0" ]; then ok "exit-status 仍如实记录 JVM 退出码 ($S7)"; else bad "exit-status 仍如实记录 JVM 退出码（实得 '$S7'）"; fi
if [ -f "$WORK/e7/off/summary.json" ]; then
  ok "失败时仍产出聚合（失败轮次的 summary 正是诊断输入）"
else
  bad "失败时仍产出聚合"
fi
has "$WORK/e7.log" "非零退出" "报错点名是哪一轮失败"

echo "== T4d-8: --first-rep k 让第 k 轮写进 rep<k>，且不碰 rep1..rep(k-1) =="
# B2/B3 的批次要求「一个 batch_runner rep = 一次 JVM 运行」，这样 11 小时的批次可以
# 在 rep 粒度上续跑；而聚合器要求 rep1..repN 同级，故必须由本脚本把轮次写到正确的名字上。
bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$WORK/e8" \
     --reps 1 --first-rep 3 --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" >"$WORK/e8.log" 2>&1
if [ -d "$WORK/e8/off/rep3" ]; then ok "写出了 rep3"; else bad "写出了 rep3"; fi
if [ -d "$WORK/e8/off/rep1" ]; then bad "没有顺带创建 rep1（实际创建了）"; else ok "没有顺带创建 rep1"; fi
if [ -d "$WORK/e8/off/rep2" ]; then bad "没有顺带创建 rep2（实际创建了）"; else ok "没有顺带创建 rep2"; fi
check "rep3 的 jar-sha256.txt 正确" "$(cat "$WORK/e8/off/rep3/jar-sha256.txt" 2>/dev/null)" "$FAKE_SHA"

echo "== T4d-9: --first-rep 缺省仍为 1（现有单调用用法逐字不变）=="
bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$WORK/e9" \
     --reps 2 --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" >"$WORK/e9.log" 2>&1
check "缺省时写出 rep1 与 rep2" "$(find "$WORK/e9/off" -maxdepth 1 -name 'rep*' | sort | xargs -n1 basename | tr '\n' ' ')" "rep1 rep2 "

echo "== T4d-10: --first-rep 的取值必须在解析期校验（B0 的数值参数纪律）=="
# 不校验的话 --first-rep abc 会让 bash 算术求值成 0，写出 rep0/rep-1 之类的目录，
# 而聚合器按 rep1..repN 找，于是整批数据静默丢失。
# 只测拒绝会是空过：--first-rep 尚未实现时它是"未知选项"，任何值都 rc=2，
# 五条断言全绿却没测到任何东西。故配一条正向断言钉住"合法值必须被接受"。
for bad_val in 0 abc -1 1.5; do
  bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$WORK/e10" \
       --reps 1 --first-rep "$bad_val" --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" \
       >"$WORK/e10-$bad_val.log" 2>&1
  RC=$?
  if [ "$RC" -ne 0 ]; then ok "--first-rep '$bad_val' 被拒绝 (rc=$RC)"
  else bad "--first-rep '$bad_val' 被拒绝（实际 rc=0）"; fi
done
# 0002 必须按**十进制**接受为 2（bash 算术里前导 0 是八进制，与 batch_runner 的 10# 纪律一致）
bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$WORK/e10b" \
     --reps 1 --first-rep 0002 --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" >"$WORK/e10b.log" 2>&1
if [ -d "$WORK/e10b/off/rep2" ]; then ok "--first-rep 0002 按十进制写成 rep2"
else bad "--first-rep 0002 按十进制写成 rep2（实际: $(find "$WORK/e10b/off" -maxdepth 1 -name 'rep*' 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' ')）"; fi

echo "== T4d-11: 分三次调用跑满 3 轮后，summary.json 必须报告 3 轮而不是 1 轮 =="
# 这是 B2 的实际接线：每轮一次独立调用。若聚合仍按 --reps 1 去读 rep1，
# 三次调用会各自把 rep1 当成"全部数据"，summary.json 永远 n=1 —— 而 B3 的 CMH
# 检验直接吃这个 n，等于用 1/3 的样本量算统计功效。
O="$WORK/e11"
for k in 1 2 3; do
  bash "$EXP" --project "$WORK/proj" --cve CVE-2019-10086 --mode off --out "$O" \
       --reps 1 --first-rep "$k" --skip-fuzz --groundtruth "$GT" --jar "$FAKE_JAR" \
       >"$WORK/e11-$k.log" 2>&1
done
check "三个 rep 目录都在" "$(find "$O/off" -maxdepth 1 -name 'rep*' | wc -l)" "3"
if [ -f "$O/off/summary.json" ]; then
  NREQ=$(python3 -c "import json;print(json.load(open('$O/off/summary.json'))['reps_requested'])")
  NREP=$(python3 -c "import json;print(len(json.load(open('$O/off/summary.json'))['per_rep']))")
  check "summary.json 的 reps_requested = 3（按 rep1..rep3 整个区间聚合）" "$NREQ" "3"
  # 断言 per_rep 的长度而不是 reps_completed：后者是「有有效数据的轮数」，
  # 而本 fixture 用假 jar、JVM 立即失败、产不出 output，completed 恒为 0。
  # 要证的是聚合器**读了三轮**，这正是分轮调用最容易错的地方。
  check "summary.json 的 per_rep 覆盖 3 轮" "$NREP" "3"
else
  bad "summary.json 存在"; bad "reps_requested = 3"; bad "per_rep 覆盖 3 轮"
fi

echo "== T4d-12: 后一轮不得删掉前一轮的产物（rm -rf 只作用于本轮目录）=="
if [ -f "$O/off/rep1/exit-status" ] && [ -f "$O/off/rep2/exit-status" ]; then
  ok "rep1 与 rep2 的 exit-status 都还在"
else
  bad "rep1 与 rep2 的 exit-status 都还在"
fi
U=$(cat "$O"/off/rep*/jar-sha256.txt 2>/dev/null | sort -u | wc -l)
check "三轮 jar sha 一致" "$U" "1"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
