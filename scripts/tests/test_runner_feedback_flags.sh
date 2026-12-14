#!/usr/bin/env bash
# B4 验收测试：run_projection_experiment.sh 的 feedback 开关（SPEC2 §3.4 / §4 B4 任务 4）。
#
# 为什么这一层值得单独测：properties 文件是「哪个臂跑了什么配置」的唯一权威记录。
# 少写一行 config.feedback-max-retries，k=3 臂就会静默按默认 0 跑——批次照常 30/30 ok、
# 触发计数恒为 0，而报告只能写成「机制未生效」。这个失效模式在数据上完全看不见，
# 只能在生成期挡住。
#
# 不真跑 JVM：--jar 指向一个假文件，java 必然失败，但 properties 与 run.log 头部
# 在 java 调用之前就已写好（脚本 L142-172），足够断言。--skip-fuzz 让 token 检查跳过，
# 因此本测试不需要任何凭证。
#
# 用法：scripts/tests/test_runner_feedback_flags.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUN="$REPO_ROOT/scripts/run_projection_experiment.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }

# 负向断言必须先确认文件存在且非空，否则「文件不存在」会让 grep -q 失败、
# 断言空过为绿。阶段 B 已五次栽在这上面。
nohas(){
  if [ ! -f "$1" ];     then bad "$3（文件 $1 不存在，断言无意义）"
  elif [ ! -s "$1" ];   then bad "$3（文件 $1 为空，断言无意义）"
  elif grep -q -e "$2" "$1"; then bad "$3"
  else ok "$3"; fi
}
has(){
  if [ ! -f "$1" ];     then bad "$3（文件 $1 不存在）"
  elif grep -q -e "$2" "$1"; then ok "$3"
  else bad "$3"; fi
}

# 致命前置条件：被测脚本不存在时，下面所有「期望非零退出」的用例都会因为
# bash 打不开文件而空过为绿。
if [ ! -f "$RUN" ]; then
  bad "run_projection_experiment.sh 存在"
  echo; echo "通过 $PASS / 失败 $FAIL"
  echo "（被测脚本不存在，后续断言全部无意义，直接终止）"; exit 1
fi

mkdir -p "$WORK/proj" "$WORK/gt"
: > "$WORK/fake.jar"

N=0
# run_case <name> [runner 参数...] —— 跑一次，把 properties 与 run.log 路径导出为全局
PROPS=""; RLOG=""; RC=0; ERR=""
run_case() {
  local name="$1"; shift
  N=$((N+1))
  local out="$WORK/out$N"
  rm -rf "$out"
  # MAGNETO_GPT_TOKEN 刻意设成一个假值：脚本在 --skip-fuzz 下不检查它，
  # 但万一检查了，用一个明显的假串能让「密钥被写进 properties」这条断言有意义。
  ERR="$(MAGNETO_GPT_TOKEN=FAKE-TOKEN-MUST-NOT-APPEAR \
        bash "$RUN" --project "$WORK/proj" --cve CVE-X --mode full --out "$out" \
             --reps 1 --skip-fuzz --jar "$WORK/fake.jar" --groundtruth "$WORK/gt" \
             "$@" 2>&1 >/dev/null)"
  RC=$?
  PROPS="$out/full/rep1/application.properties"
  RLOG="$out/full/rep1/run.log"
}

echo "== T-RF-1: --feedback-retries 3 写进 properties =="
run_case t1 --feedback-retries 3
has "$PROPS" "^config.feedback-max-retries=3$" "k=3 写进了 config.feedback-max-retries"

echo "== T-RF-2: 不传任何 --feedback-* 时 properties 里一个 feedback 键都没有 =="
run_case t2
nohas "$PROPS" "config\.feedback-" "未指定时不写 feedback 键（properties 与改动前字节一致）"
# 同一份 properties 必须仍含既有的键，否则上面那条是「文件根本没生成」造成的空过
has "$PROPS" "^config.projection-mode=full$" "既有键仍在（证明文件确实生成了）"

echo "== T-RF-3: --feedback-retries 0 显式写出（与「不传」区分开） =="
run_case t3 --feedback-retries 0
has "$PROPS" "^config.feedback-max-retries=0$" "显式 k=0 落盘，溯源链不断"

echo "== T-RF-4: 另外三个开关各自落盘 =="
run_case t4 --feedback-retries 3 --feedback-k 7 --feedback-constraints-max 2 \
            --feedback-store-path /tmp/store.jsonl
has "$PROPS" "^config.feedback-experience-k=7$"        "--feedback-k -> feedback-experience-k"
has "$PROPS" "^config.feedback-constraints-max=2$"     "--feedback-constraints-max 落盘"
has "$PROPS" "^config.feedback-store-path=/tmp/store.jsonl$" "--feedback-store-path 落盘"

echo "== T-RF-5: --dump-prompts 加进 JVM 参数（run.log 头部可查） =="
run_case t5 --dump-prompts
has "$RLOG" "Dmagneto.prompt.dump=true" "JVM_OPTS 含 -Dmagneto.prompt.dump=true"

echo "== T-RF-6: 不传 --dump-prompts 时不得出现该属性 =="
run_case t6
nohas "$RLOG" "magneto.prompt.dump" "默认不落盘 prompt（保证 off 模式产物与基线一致）"
# 既有的度量开关必须仍在，否则上面那条是「run.log 头部根本没写」造成的空过
has "$RLOG" "Dmagneto.llm.calls.metric=true" "既有度量开关仍在（证明头部确实写了）"

echo "== T-RF-7: 非法取值在解析期就被挡下（exit 2 且点名该选项） =="
for bad_val in "abc" "-1" "" "0x3"; do
  run_case "t7-$bad_val" --feedback-retries "$bad_val"
  check "--feedback-retries '$bad_val' -> exit 2" "$RC" "2"
  if printf '%s' "$ERR" | grep -q "feedback-retries"; then
    ok "  错误信息点名了 --feedback-retries ('$bad_val')"
  else
    bad "  错误信息点名了 --feedback-retries ('$bad_val')：实际 [$ERR]"
  fi
  # ⚠️ 光看 exit 2 与「点名选项」是不够的：选项**未被识别**时脚本报
  # "unknown option: --feedback-retries"，同样 exit 2、同样含选项名，
  # 于是这两条断言在实现之前就是绿的——空过。必须排除 unknown option。
  if printf '%s' "$ERR" | grep -q "unknown option"; then
    bad "  是「取值非法」而非「选项未识别」('$bad_val')：实际 [$ERR]"
  else
    ok "  是「取值非法」而非「选项未识别」('$bad_val')"
  fi
done

echo "== T-RF-8: --feedback-k / --feedback-constraints-max 必须 ≥1 =="
# 同 T-RF-7：必须排除 "unknown option"，否则这三条在实现之前就是绿的
run_case t8a --feedback-k 0
check "--feedback-k 0 -> exit 2" "$RC" "2"
if printf '%s' "$ERR" | grep -q "unknown option"; then
  bad "--feedback-k 0 是取值非法而非选项未识别：实际 [$ERR]"
else
  ok "--feedback-k 0 是取值非法而非选项未识别"
fi
run_case t8b --feedback-constraints-max 0
check "--feedback-constraints-max 0 -> exit 2" "$RC" "2"
run_case t8c --feedback-k xyz
check "--feedback-k xyz -> exit 2" "$RC" "2"
if printf '%s' "$ERR" | grep -q "unknown option"; then
  bad "--feedback-k xyz 是取值非法而非选项未识别：实际 [$ERR]"
else
  ok "--feedback-k xyz 是取值非法而非选项未识别"
fi

echo "== T-RF-9: 密钥绝不落进 properties（铁律，B4 新增的开关不得开后门） =="
run_case t9 --feedback-retries 3 --feedback-store-path /tmp/s.jsonl
nohas "$PROPS" "FAKE-TOKEN-MUST-NOT-APPEAR" "properties 里没有 token"
nohas "$PROPS" "access-token"               "properties 里没有 access-token 键"

echo "== T-RF-10: --help 列出新增的五个选项 =="
HELP="$(bash "$RUN" --help 2>&1)"
for opt in "--feedback-retries" "--feedback-k" "--feedback-store-path" \
           "--feedback-constraints-max" "--dump-prompts"; do
  if printf '%s' "$HELP" | grep -q -e "$opt"; then ok "--help 提到 $opt"; else bad "--help 提到 $opt"; fi
done

echo "== T-RF-11: --retry 0 / 负数被拒绝（最终评审 Minor #4 升级处理）=="
# StepFuzzRunner 的完整 fuzz 路径是 while (tryCount < maxRetryCount)。retry=0 时循环一次都不进：
# 该步骤根本不发起合成，而 feedbackActive 下 lastFuzzSeed / lastInvokeResult 仍留着
# **上一个步骤甚至上一条链**的信号，FailureDiagnoser 于是静默诊断出错误的类别，
# 并被写进经验库污染后续检索。make_screen_queue.py 的 positive_int 挡得住生成器这条路，
# 但手工调 runner 挡不住，故在 runner 自己的校验块里挡。
run_case t11a --retry 0
check "--retry 0 退出码 2" "$RC" "2"
if printf '%s' "$ERR" | grep -qF -- "--retry"; then ok "错误信息点名 --retry"
else bad "错误信息点名 --retry（实得: $ERR）"; fi
# 锚点：unknown option 也返回 2，只断言退出码会空过为绿（阶段 B 第六次事故的形态）
nohas_str(){ if printf '%s' "$1" | grep -qiF -e "$2"; then bad "$3"; else ok "$3"; fi; }
nohas_str "$ERR" "unknown option" "错误信息不是 argparse 式的未知选项"
run_case t11b --retry -1
check "--retry -1 退出码 2" "$RC" "2"
# 注意本 harness 的正常路径 RC 就是 1（--skip-fuzz 下仍会去跑假 jar 并失败），
# 所以"被接受"的判据是**properties 被写出来了**，不是 RC=0。
run_case t11c --retry 1
if [ -f "$PROPS" ]; then ok "--retry 1 仍被接受（properties 已写出，未被误伤）"
else bad "--retry 1 仍被接受（properties 未写出，RC=$RC，ERR=$ERR）"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
