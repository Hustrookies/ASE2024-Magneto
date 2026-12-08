#!/usr/bin/env bash
# B0 / T4c 验收测试：batch_runner.sh —— 队列、断点续跑、硬 timeout、jar 冻结、烧钱闸门。
#
# 对应 SPEC2.md §4 B0 验收标准：
#   - 断点续跑：6 轮队列在第 3 轮后 kill，重启只跑剩余 3 轮、n=6、不产生重复 rep 目录
#   - 硬 timeout：设 1 s，该 rep 标记 timeout 而非挂死
#   - jar 冻结②：批跑中覆盖源 jar，frozen 副本与 MANIFEST 的 sha 不变
#   - jar 冻结③：kill 后续跑，若源 jar 已被重建则 abort
#   - OOM：exit-status 非 0 且标记 oom，不静默跳过
#   - 烧钱闸门：余额低于阈值时暂停并打印提示
#
# 用法：scripts/tests/test_batch_runner.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BR="$REPO_ROOT/scripts/batch_runner.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

printf 'x%.0s' $(seq 1 4096) > "$WORK/fake.jar"        # 假 jar，内容可改写以模拟重建

mk_queue() {   # mk_queue <file> <n> [sleep_sec]
  local f="$1" n="$2" s="${3:-0}" i
  : > "$f"
  for i in $(seq 1 "$n"); do printf 'rep%s\tsleep %s\n' "$i" "$s" >> "$f"; done
}

status_of() { awk -F'\t' -v r="$1" '$1==r{print $2}' "$2/status.tsv" 2>/dev/null | head -1; }

echo "== 前置 =="
if [ -x "$BR" ]; then ok "batch_runner.sh 存在且可执行"; else bad "batch_runner.sh 存在且可执行"; fi

echo "== T4c-1: 跑完整个队列，逐 rep 建目录并记状态 =="
mk_queue "$WORK/q1.tsv" 4
bash "$BR" --queue "$WORK/q1.tsv" --workdir "$WORK/w1" >"$WORK/o1" 2>&1
check "退出码 0" "$?" "0"
check "status.tsv 记录 4 行" "$(wc -l < "$WORK/w1/status.tsv")" "4"
check "全部为 ok" "$(awk -F'\t' '$2=="ok"' "$WORK/w1/status.tsv" | wc -l)" "4"
check "4 个 rep 目录" "$(find "$WORK/w1" -maxdepth 1 -type d -name 'rep*' | wc -l)" "4"

echo "== T4c-2: 断点续跑——第 3 轮后 kill，重启只跑剩余 3 轮 =="
mk_queue "$WORK/q2.tsv" 6 1                     # 每轮 sleep 1，便于在途 kill
bash "$BR" --queue "$WORK/q2.tsv" --workdir "$WORK/w2" >"$WORK/o2" 2>&1 &
BRPID=$!
# 等到 status.tsv 出现 3 行再 kill
for _ in $(seq 1 100); do
  [ -s "$WORK/w2/status.tsv" ] && [ "$(wc -l < "$WORK/w2/status.tsv")" -ge 3 ] && break
  sleep 0.2
done
kill -TERM "$BRPID" 2>/dev/null; wait "$BRPID" 2>/dev/null
DONE_AT_KILL=$(wc -l < "$WORK/w2/status.tsv")
if [ "$DONE_AT_KILL" -ge 3 ] && [ "$DONE_AT_KILL" -lt 6 ]; then
  ok "kill 时已完成 $DONE_AT_KILL 轮（3≤n<6）"
else
  bad "kill 时已完成 $DONE_AT_KILL 轮（期望 3≤n<6）"
fi
bash "$BR" --queue "$WORK/q2.tsv" --workdir "$WORK/w2" >"$WORK/o2b" 2>&1
check "续跑退出码 0" "$?" "0"
check "续跑后 status.tsv 共 6 行" "$(wc -l < "$WORK/w2/status.tsv")" "6"
check "6 个 rep 目录、无重复" "$(find "$WORK/w2" -maxdepth 1 -type d -name 'rep*' | wc -l)" "6"
check "无重复 rep_id 记录" "$(awk -F'\t' '{print $1}' "$WORK/w2/status.tsv" | sort -u | wc -l)" "6"
has "$WORK/o2b" "跳过" "续跑日志说明跳过了已完成的 rep"

echo "== T4c-3: 硬 timeout —— 标记 timeout 且不挂死 =="
printf 'slow\tsleep 60\n' > "$WORK/q3.tsv"
START=$(date +%s)
bash "$BR" --queue "$WORK/q3.tsv" --workdir "$WORK/w3" --timeout 1 >"$WORK/o3" 2>&1
RC=$?
ELAPSED=$(( $(date +%s) - START ))
check "status 标记为 timeout" "$(status_of slow "$WORK/w3")" "timeout"
if [ "$ELAPSED" -lt 20 ]; then ok "未挂死（耗时 ${ELAPSED}s < 20s）"; else bad "未挂死（耗时 ${ELAPSED}s）"; fi
check "整体仍返回 0（timeout 是被记录的状态，不是崩溃）" "$RC" "0"

echo "== T4c-4: 命令失败 -> 标记 failed，且继续跑后面的 rep =="
cat > "$WORK/q4.tsv" <<'Q'
bad1	exit 3
good1	true
Q
bash "$BR" --queue "$WORK/q4.tsv" --workdir "$WORK/w4" >"$WORK/o4" 2>&1
check "bad1 标记 failed" "$(status_of bad1 "$WORK/w4")" "failed"
check "good1 仍被执行且标记 ok" "$(status_of good1 "$WORK/w4")" "ok"

echo "== T4c-5: OOM 识别 —— 日志含 OutOfMemoryError 则标记 oom 而非 failed =="
cat > "$WORK/q5.tsv" <<'Q'
oomrep	echo "java.lang.OutOfMemoryError: Java heap space" >&2; exit 1
Q
bash "$BR" --queue "$WORK/q5.tsv" --workdir "$WORK/w5" >"$WORK/o5" 2>&1
check "标记为 oom（不静默当成 failed）" "$(status_of oomrep "$WORK/w5")" "oom"

echo "== T4c-6: jar 冻结——副本 + MANIFEST；批跑途中覆盖源 jar，后续 rep 仍见冻结 sha =="
# 旧版这里是在队列跑完**之后**才改写源 jar，再断言 cp 出来的副本 sha 不变——恒真断言。
# 改成真正的在途改写：第 1 轮的命令自己覆盖源 jar，第 2 轮打印它实际拿到的 sha 与 jar 路径。
printf 'p%.0s' $(seq 1 4096) > "$WORK/fake6.jar"
{
  printf 'r1\tprintf "q%%.0s" $(seq 1 8192) > %s\n' "$WORK/fake6.jar"
  printf 'r2\techo SHA=[$MAGNETO_JAR_SHA256] FROZEN=[$MAGNETO_FROZEN_JAR]\n'
} > "$WORK/q6.tsv"
bash "$BR" --queue "$WORK/q6.tsv" --workdir "$WORK/w6" --jar "$WORK/fake6.jar" >"$WORK/o6" 2>&1
check "退出码 0" "$?" "0"
if [ -f "$WORK/w6/frozen.jar" ]; then ok "生成 frozen.jar 副本"; else bad "生成 frozen.jar 副本"; fi
if [ -f "$WORK/w6/MANIFEST" ]; then ok "生成 MANIFEST"; else bad "生成 MANIFEST"; fi
SHA_BEFORE=$(awk '/^jar_sha256/{print $2}' "$WORK/w6/MANIFEST")
if [ -n "$SHA_BEFORE" ]; then ok "MANIFEST 记录 jar_sha256"; else bad "MANIFEST 记录 jar_sha256"; fi
has "$WORK/w6/MANIFEST" "git_head" "MANIFEST 记录 git_head"
check "副本 sha 未随在途改写而变" "$(sha256sum "$WORK/w6/frozen.jar" | awk '{print $1}')" "$SHA_BEFORE"
if [ -f "$WORK/w6/r1/jar-sha256.txt" ]; then
  check "rep 目录写入 jar-sha256.txt 且与 MANIFEST 一致" "$(cat "$WORK/w6/r1/jar-sha256.txt")" "$SHA_BEFORE"
else
  bad "rep 目录写入 jar-sha256.txt"
fi
# 关键：源 jar 在第 1 轮就已被改写，第 2 轮仍必须看到冻结副本
if [ -f "$WORK/w6/r2/jar-sha256.txt" ]; then
  check "在途改写后 r2 仍记同一 sha" "$(cat "$WORK/w6/r2/jar-sha256.txt")" "$SHA_BEFORE"
else
  bad "在途改写后 r2 仍记同一 sha（无 jar-sha256.txt）"
fi
has "$WORK/w6/r2/run.log" "SHA=\[$SHA_BEFORE\]" "r2 的命令拿到的 MAGNETO_JAR_SHA256 就是冻结 sha"
has "$WORK/w6/r2/run.log" "FROZEN=\[$WORK/w6/frozen.jar\]" "r2 的命令拿到的是冻结副本路径，不是 target 下的新 jar"

echo "== T4c-7: 续跑时源 jar 已被重建 -> abort =="
mk_queue "$WORK/q7.tsv" 2
bash "$BR" --queue "$WORK/q7.tsv" --workdir "$WORK/w7" --jar "$WORK/fake.jar" >/dev/null 2>&1
# 只保留第 1 轮，制造"需要续跑"的状态
awk -F'\t' 'NR==1' "$WORK/w7/status.tsv" > "$WORK/w7/status.tsv.tmp" && mv "$WORK/w7/status.tsv.tmp" "$WORK/w7/status.tsv"
printf 'z%.0s' $(seq 1 2048) > "$WORK/fake.jar"     # 源 jar 变了
bash "$BR" --queue "$WORK/q7.tsv" --workdir "$WORK/w7" --jar "$WORK/fake.jar" >"$WORK/o7" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "abort 且非零退出 (rc=$RC)"; else bad "abort 且非零退出（实际 rc=0，静默换了 jar）"; fi
has "$WORK/o7" "jar" "abort 信息提及 jar"
check "abort 时未新增 rep 记录" "$(wc -l < "$WORK/w7/status.tsv")" "1"

echo "== T4c-8: 烧钱闸门——余额低于阈值则暂停 =="
printf 'g1\ttrue\ng2\ttrue\ng3\ttrue\n' > "$WORK/q8.tsv"
bash "$BR" --queue "$WORK/q8.tsv" --workdir "$WORK/w8" --cost-gate 3.5 --cost-every 1 \
     --balance-cmd 'echo 1.23' >"$WORK/o8" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "余额不足时非零退出 (rc=$RC)"; else bad "余额不足时非零退出（实际 rc=0）"; fi
has "$WORK/o8" "余额" "打印余额提示"
has "$WORK/o8" "1.23" "提示中包含实际余额数字"
N_DONE=$(wc -l < "$WORK/w8/status.tsv" 2>/dev/null || echo 0)
if [ "$N_DONE" -lt 3 ]; then ok "暂停后未跑完整个队列（只跑了 $N_DONE/3）"; else bad "暂停后未跑完整个队列（跑了 $N_DONE/3）"; fi
if [ -f "$WORK/w8/cost-ledger.csv" ]; then ok "写出 cost-ledger.csv"; else bad "写出 cost-ledger.csv"; fi

echo "== T4c-9: 余额充足时正常跑完 =="
bash "$BR" --queue "$WORK/q8.tsv" --workdir "$WORK/w9" --cost-gate 3.5 --cost-every 1 \
     --balance-cmd 'echo 9.00' >"$WORK/o9" 2>&1
check "退出码 0" "$?" "0"
check "3 轮全部完成" "$(wc -l < "$WORK/w9/status.tsv")" "3"

echo "== T4c-10: --xmx 透传给命令（MAGNETO_XMX 环境变量）=="
# 注意：单引号内不要写 \$，否则反斜杠会原样进入命令、阻止展开（12/8 踩过）
printf 'x1\techo XMX=[$MAGNETO_XMX]\n' > "$WORK/q10.tsv"
bash "$BR" --queue "$WORK/q10.tsv" --workdir "$WORK/w10" --xmx 1500m >"$WORK/o10" 2>&1
has "$WORK/w10/x1/run.log" "XMX=\[1500m\]" "命令可见 MAGNETO_XMX=1500m"

echo "== T4c-11: 队列文件不存在 -> 非零退出 =="
bash "$BR" --queue "$WORK/nope.tsv" --workdir "$WORK/w11" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0）"; fi

echo "== T4c-12: --xmx 上限 1500m（本机仅约 1 GB 可用，2g 会把宿主机推进 swap）=="
mk_queue "$WORK/q12.tsv" 1
bash "$BR" --queue "$WORK/q12.tsv" --workdir "$WORK/w12a" --xmx 1500m >/dev/null 2>&1
check "1500m 被接受" "$?" "0"
bash "$BR" --queue "$WORK/q12.tsv" --workdir "$WORK/w12b" --xmx 2g >"$WORK/o12b" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "2g 被拒绝 (rc=$RC)"; else bad "2g 被拒绝（实际 rc=0，会把宿主机推进 swap）"; fi
has "$WORK/o12b" "1500" "拒绝信息给出上限数值"
bash "$BR" --queue "$WORK/q12.tsv" --workdir "$WORK/w12c" --xmx 2048m >"$WORK/o12c" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "2048m 同样被拒绝 (rc=$RC)"; else bad "2048m 同样被拒绝（m 单位未换算）"; fi
bash "$BR" --queue "$WORK/q12.tsv" --workdir "$WORK/w12d" --xmx abc >"$WORK/o12d" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "无法解析的 --xmx 被拒绝 (rc=$RC)"; else bad "无法解析的 --xmx 被拒绝（实际 rc=0）"; fi
if [ -d "$WORK/w12b" ] && [ -s "$WORK/w12b/status.tsv" ]; then
  bad "拒绝时不应执行任何 rep"
else
  ok "拒绝时未执行任何 rep"
fi

echo "== T4c-13: 生产接线——内层 exit-status 非 0 时不得记 ok（评审 C1）=="
# run_projection_experiment.sh 把 JVM 退出码写进 <out>/<mode>/rep1/exit-status 后自己 exit 0，
# 外层 bash -c 的 rc 因此恒为 0。只看 rc 会让崩溃的 JVM 被记成 ok、批跑收尾打印全绿。
cat > "$WORK/q13.tsv" <<'Q'
inner_fail	mkdir -p out/full/rep1; echo 1 > out/full/rep1/exit-status; exit 0
Q
bash "$BR" --queue "$WORK/q13.tsv" --workdir "$WORK/w13" >"$WORK/o13" 2>&1
check "外层 rc=0 但内层 exit-status=1 -> failed" "$(status_of inner_fail "$WORK/w13")" "failed"

echo "== T4c-14: OOM 写在内层 run.log 里也要被识别（评审 C1）=="
cat > "$WORK/q14.tsv" <<'Q'
inner_oom	mkdir -p out/full/rep1; echo "java.lang.OutOfMemoryError: Java heap space" > out/full/rep1/run.log; echo 1 > out/full/rep1/exit-status; exit 0
Q
bash "$BR" --queue "$WORK/q14.tsv" --workdir "$WORK/w14" >"$WORK/o14" 2>&1
check "内层日志的 OOM 被识别为 oom" "$(status_of inner_oom "$WORK/w14")" "oom"

echo "== T4c-15: TERM 立即停批、不留孤儿、不写未完成 rep 的记录（评审 C2）=="
# bash 在前台命令运行期间推迟 trap：旧实现下 TERM 最长要等 --timeout（生产 2700 s）才生效，
# 且 trap 抢在 printf >> status.tsv 之前触发，会把已跑完的整轮记录丢掉。
printf 'long1\tsleep 30 # BRTOKEN_A\nlong2\tsleep 30\n' > "$WORK/q15.tsv"
bash "$BR" --queue "$WORK/q15.tsv" --workdir "$WORK/w15" --timeout 600 >"$WORK/o15" 2>&1 &
BRPID=$!
sleep 1
T0=$(date +%s)
kill -TERM "$BRPID" 2>/dev/null
for _ in $(seq 1 80); do kill -0 "$BRPID" 2>/dev/null || break; sleep 0.1; done
T1=$(date +%s)
if kill -0 "$BRPID" 2>/dev/null; then
  bad "TERM 后 8 s 内退出（8 s 后仍在跑，意味着要等满 --timeout）"
  kill -9 "$BRPID" 2>/dev/null
else
  ok "TERM 后 $((T1 - T0)) s 内退出（<8 s，不必等满 timeout）"
fi
wait "$BRPID" 2>/dev/null
if pgrep -f BRTOKEN_A >/dev/null 2>&1; then
  bad "未留下孤儿 sleep 占着 2 核里的 1 核"
  pkill -f BRTOKEN_A 2>/dev/null
else
  ok "未留下孤儿 sleep 占着 2 核里的 1 核"
fi
N15=$(wc -l < "$WORK/w15/status.tsv" 2>/dev/null || echo 0)
check "未跑完的 rep 不写 status.tsv（否则续跑会跳过它）" "$N15" "0"

echo "== T4c-16: 续跑不传 --jar 也必须走冻结副本（评审 C3）=="
printf 'c%.0s' $(seq 1 2048) > "$WORK/fake16.jar"
{
  printf 'r1\techo FROZEN=[$MAGNETO_FROZEN_JAR]\n'
  printf 'r2\techo FROZEN=[$MAGNETO_FROZEN_JAR]\n'
} > "$WORK/q16.tsv"
bash "$BR" --queue "$WORK/q16.tsv" --workdir "$WORK/w16" --jar "$WORK/fake16.jar" >/dev/null 2>&1
SHA16=$(awk '/^jar_sha256/{print $2}' "$WORK/w16/MANIFEST")
awk -F'\t' 'NR==1' "$WORK/w16/status.tsv" > "$WORK/w16/s.tmp" && mv "$WORK/w16/s.tmp" "$WORK/w16/status.tsv"
rm -rf "$WORK/w16/r2"
bash "$BR" --queue "$WORK/q16.tsv" --workdir "$WORK/w16" >/dev/null 2>&1   # 注意：不传 --jar
check "不传 --jar 续跑退出码 0" "$?" "0"
has "$WORK/w16/r2/run.log" "FROZEN=\[$WORK/w16/frozen.jar\]" "不传 --jar 时仍指向冻结副本而非 target 下的 jar"
if [ -f "$WORK/w16/r2/jar-sha256.txt" ]; then
  check "不传 --jar 时仍写 jar-sha256.txt 且与 MANIFEST 一致" "$(cat "$WORK/w16/r2/jar-sha256.txt")" "$SHA16"
else
  bad "不传 --jar 时仍写 jar-sha256.txt"
fi

echo "== T4c-17: 续跑不传 --jar 且源 jar 已被重建 -> abort（评审 C3）=="
printf 'a%.0s' $(seq 1 1024) > "$WORK/fake17.jar"
mk_queue "$WORK/q17.tsv" 2
bash "$BR" --queue "$WORK/q17.tsv" --workdir "$WORK/w17" --jar "$WORK/fake17.jar" >/dev/null 2>&1
awk -F'\t' 'NR==1' "$WORK/w17/status.tsv" > "$WORK/w17/s.tmp" && mv "$WORK/w17/s.tmp" "$WORK/w17/status.tsv"
printf 'b%.0s' $(seq 1 1024) > "$WORK/fake17.jar"
bash "$BR" --queue "$WORK/q17.tsv" --workdir "$WORK/w17" >"$WORK/o17" 2>&1   # 不传 --jar
RC=$?
if [ "$RC" -ne 0 ]; then ok "不传 --jar 也 abort (rc=$RC)"; else bad "不传 --jar 也 abort（实际 rc=0，静默换了 jar）"; fi
has "$WORK/o17" "jar" "abort 信息提及 jar"
check "abort 时未新增 rep 记录" "$(wc -l < "$WORK/w17/status.tsv")" "1"

echo "== T4c-18: 批级 jar 一致性——同一 workdir 出现两种 sha 则非零退出（评审 I1）=="
# 聚合脚本的校验只吃一个 --mode-dir，而生产接线是 --reps 1（自己跟自己比），跨臂永不比较。
# 批次层面的校验必须由 batch_runner 自己做。
cat > "$WORK/q18.tsv" <<'Q'
j1	mkdir -p out/off/rep1; echo aaaaaaaa > out/off/rep1/jar-sha256.txt
j2	mkdir -p out/full/rep1; echo bbbbbbbb > out/full/rep1/jar-sha256.txt
Q
bash "$BR" --queue "$WORK/q18.tsv" --workdir "$WORK/w18" >"$WORK/o18" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "两种 jar sha -> 非零退出 (rc=$RC)"; else bad "两种 jar sha -> 非零退出（实际 rc=0，跨臂比较无效却无人报警）"; fi
has "$WORK/o18" "jar" "报错提及 jar"

echo "== T4c-19: 余额输出非数字 -> fail-closed（评审 I2）=="
# 真实余额命令多半输出「余额: 1.23 元」这类文本；awk 会退化成字符串比较，
# UTF-8 首字节 > '3' 使闸门永不触发——钱照烧。取不到确定数字时必须暂停。
printf 'c1\ttrue\nc2\ttrue\n' > "$WORK/q19.tsv"
bash "$BR" --queue "$WORK/q19.tsv" --workdir "$WORK/w19" --cost-gate 3.5 --cost-every 1 \
     --balance-cmd 'echo "余额: 1.23 元"' >"$WORK/o19" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非数字余额 -> 非零退出 (rc=$RC)"; else bad "非数字余额 -> 非零退出（实际 rc=0，闸门被字符串比较绕过）"; fi
has "$WORK/o19" "余额" "报错说明余额无法解析"
N19=$(wc -l < "$WORK/w19/status.tsv" 2>/dev/null || echo 0)
check "非数字余额时一轮都不跑" "$N19" "0"

echo "== T4c-20: --cost-gate 无 --balance-cmd -> 解析期就拒绝（评审 I2）=="
bash "$BR" --queue "$WORK/q19.tsv" --workdir "$WORK/w20" --cost-gate 3.5 >"$WORK/o20" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0，等于装了个查不了的闸门）"; fi
has "$WORK/o20" "balance-cmd" "报错点名缺失的 --balance-cmd"

echo "== T4c-21: 余额命令挂死不得拖住整批（评审 I2）=="
MAGNETO_BALANCE_TIMEOUT=2 bash "$BR" --queue "$WORK/q19.tsv" --workdir "$WORK/w21" \
     --cost-gate 3.5 --cost-every 1 --balance-cmd 'sleep 300' >"$WORK/o21" 2>&1 &
BRPID=$!
for _ in $(seq 1 150); do kill -0 "$BRPID" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$BRPID" 2>/dev/null; then
  bad "余额命令挂死时批次仍在 15 s 内结束"
  kill -9 "$BRPID" 2>/dev/null
else
  ok "余额命令挂死时批次仍在 15 s 内结束（未拖住 300 s）"
fi
wait "$BRPID" 2>/dev/null

echo "== T4c-22: --timeout / --cost-every 非数字 -> 解析期就拒绝 =="
# --timeout abc 会让 timeout 命令自身失败(rc=125)，700 轮瞬间全被标 failed 而无任何提示。
mk_queue "$WORK/q22.tsv" 1
bash "$BR" --queue "$WORK/q22.tsv" --workdir "$WORK/w22a" --timeout abc >"$WORK/o22a" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "--timeout abc 被拒绝 (rc=$RC)"; else bad "--timeout abc 被拒绝（实际 rc=0）"; fi
has "$WORK/o22a" "timeout" "拒绝信息点名 --timeout"
bash "$BR" --queue "$WORK/q22.tsv" --workdir "$WORK/w22b" --cost-every abc \
     --cost-gate 1 --balance-cmd 'echo 9' >"$WORK/o22b" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "--cost-every abc 被拒绝 (rc=$RC)"; else bad "--cost-every abc 被拒绝（实际 rc=0）"; fi

echo "== T4c-23: rep_id 不得越出 workdir（../ 与 / 都拒绝）=="
# B1/B2 的队列由 Evaluation_Data 的客户端路径生成，而客户端路径本身是多级的
# （如 ninja/ninja-core）。不拦下就会在 workdir 外建目录、并让 find -maxdepth 1 的统计失真。
printf '../evil\ttrue\n' > "$WORK/q23.tsv"
bash "$BR" --queue "$WORK/q23.tsv" --workdir "$WORK/w23a" >"$WORK/o23a" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "rep_id='../evil' 被拒绝 (rc=$RC)"; else bad "rep_id='../evil' 被拒绝（实际 rc=0）"; fi
if [ -e "$WORK/evil" ]; then bad "未在 workdir 外建目录"; rm -rf "$WORK/evil"; else ok "未在 workdir 外建目录"; fi
printf 'a/b\ttrue\n' > "$WORK/q23b.tsv"
bash "$BR" --queue "$WORK/q23b.tsv" --workdir "$WORK/w23b" >"$WORK/o23b" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "rep_id='a/b' 被拒绝 (rc=$RC)"; else bad "rep_id='a/b' 被拒绝（实际 rc=0）"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
