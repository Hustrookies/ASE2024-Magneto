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

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
