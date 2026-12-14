#!/usr/bin/env bash
# SPEC S5：约束投影实验的一键运行脚本。
#
# 用法：
#   scripts/run_projection_experiment.sh \
#       --project <客户端工程路径> --cve <CVE 名> --mode <off|classify|full> \
#       --out <输出根目录> [--reps N] [--first-rep N] [--fuzz-time MS] [--chains N] [--retry N]
#       [--skip-fuzz] [--jar <jar 路径>] [--groundtruth <路径>]
#       [--no-inject-constraints] [--tag <子目录名>]
#       [--feedback-retries N] [--feedback-k N] [--feedback-store-path P]
#       [--feedback-constraints-max N] [--dump-prompts]
#
# --feedback-retries N     B4 反馈闭环：断点步骤完整 fuzz 失败后的「诊断→精炼→检索→重试」
#                          上限（SPEC2 §3.4）。**不传则一个 config.feedback-* 键都不写**，
#                          properties 与本脚本改动前字节一致。N>0 只在 --mode full 下生效：
#                          闭环只挂在投影激活的断点步骤上，off/classify 不进该路径，
#                          拿 off 臂做等价性验证恒真、毫无意义。
# --feedback-k N           Experience Store 的 Top-k 检索条数（默认 3，须 ≥1）。
# --feedback-store-path P  Experience Store 的 JSONL 位置；不传则落在 output/ 下。
# --feedback-constraints-max N  Constraint Refiner 单次输出上限（默认 5，须 ≥1）。
# --dump-prompts           把每个生成的 prompt 落进 output/prompts/<sha256前16位>.txt
#                          （反馈 prompt 加 .feedback 中缀）。纯观测，不改 fuzz 行为。
#
# --first-rep              本轮从第几号 rep 开始写，默认 1。配合 --reps 1 使用，
#                          使「一次调用 = 一个 rep」，从而让 batch_runner 能在 rep 粒度上
#                          续跑一个十几小时的批次；产物仍落在聚合器要求的
#                          <out>/<mode>/rep<N> 同级布局里。
#
# --tag                    结果子目录名，默认取 --mode。消融实验用它区分同一模式的多个臂。
#
# --no-inject-constraints  消融用：仍然跳过非断点步骤，但不把约束文本注入 prompt。
#                          用来把「跳过带来的收益」与「注入对断点步骤的影响」分开测量。
#
# 每次重复都在独立子目录里跑（先整目录删除），输出与 gpt-cache 互不污染。LLM 凭证只从环境变量读取：
#   MAGNETO_GPT_TOKEN / MAGNETO_GPT_ENDPOINT / MAGNETO_GPT_MODEL
# 脚本本身不含任何密钥，可安全提交。
#
# 产物：
#   <out>/<mode>/rep<N>/run.log                  完整日志
#   <out>/<mode>/rep<N>/output/                  工具原始产物
#   <out>/<mode>/steps.csv                       所有重复汇总的步骤级 CSV
#   <out>/<mode>/summary.json                    该模式的聚合指标（含均值/标准差）

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT=""
CVE=""
MODE=""
OUT=""
REPS=1
FIRST_REP=1
FUZZ_TIME=20000
CHAINS=2
RETRY=1
SKIP_FUZZ=0
# batch_runner.sh 冻结的 jar 副本优先于 target 下的构建产物：Maven 会**原地覆盖**
# target/magneto-engine-1.0.jar，跨夜批次若被开发动作重建就会静默换 jar（阶段 A 踩过）。
# 显式 --jar 仍可覆盖，便于手工复现。
JAR="${MAGNETO_FROZEN_JAR:-$REPO_ROOT/Magneto/magneto-engine/target/magneto-engine-1.0.jar}"
GROUNDTRUTH="$REPO_ROOT/Magneto/groundtruth"
INJECT=1
TAG=""
# B4 反馈闭环开关（SPEC2 §3.4）。默认**空串**而非 0：空串表示「未指定」，
# 此时一个 config.feedback-* 键都不写，properties 与本脚本改动前字节一致——
# 这是 B4 验收第 5 条「k=0 时与 f18be25f 等价」证据链的第一环。
FEEDBACK_RETRIES=""
FEEDBACK_K=""
FEEDBACK_STORE_PATH=""
FEEDBACK_CONSTRAINTS_MAX=""
DUMP_PROMPTS=0

# 选项给了但取值为空，几乎一定是调用方的变量没展开（--feedback-retries "$K" 而 K 未设）。
# 静默当成「未指定」会让一个本该 k=3 的臂按 k=0 跑完，批次照常全绿、触发计数恒为 0，
# 报告只能写「机制未生效」却查不出原因。故在解析期就响亮失败。
need_val() {
  [[ -n "${2-}" ]] || { echo "$1 需要一个非空取值" >&2; exit 2; }
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)     PROJECT="$2"; shift 2 ;;
    --cve)         CVE="$2"; shift 2 ;;
    --mode)        MODE="$2"; shift 2 ;;
    --out)         OUT="$2"; shift 2 ;;
    --reps)        REPS="$2"; shift 2 ;;
    --first-rep)   FIRST_REP="$2"; shift 2 ;;
    --fuzz-time)   FUZZ_TIME="$2"; shift 2 ;;
    --chains)      CHAINS="$2"; shift 2 ;;
    --retry)       RETRY="$2"; shift 2 ;;
    --skip-fuzz)   SKIP_FUZZ=1; shift ;;
    --jar)         JAR="$2"; shift 2 ;;
    --groundtruth) GROUNDTRUTH="$2"; shift 2 ;;
    --no-inject-constraints) INJECT=0; shift ;;
    --tag)         TAG="$2"; shift 2 ;;
    --feedback-retries)         need_val "$1" "${2-}"; FEEDBACK_RETRIES="$2"; shift 2 ;;
    --feedback-k)               need_val "$1" "${2-}"; FEEDBACK_K="$2"; shift 2 ;;
    --feedback-store-path)      need_val "$1" "${2-}"; FEEDBACK_STORE_PATH="$2"; shift 2 ;;
    --feedback-constraints-max) need_val "$1" "${2-}"; FEEDBACK_CONSTRAINTS_MAX="$2"; shift 2 ;;
    --dump-prompts)             DUMP_PROMPTS=1; shift ;;
    # 打印头部注释块本身，不写死行号——写死的范围会随注释增删静默截断
    -h|--help)     awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

for required in PROJECT CVE MODE OUT; do
  if [[ -z "${!required}" ]]; then
    echo "missing required option: --$(echo "$required" | tr 'A-Z' 'a-z')" >&2
    exit 2
  fi
done

# 轮次参数必须在解析期校验。不校验的话 --reps abc 在 bash 算术里求值为 0、一轮都不跑，
# 脚本却照常走到聚合并"成功"退出；--first-rep 0002 更会被当成八进制的 2（此处恰好同值，
# 但 0010 就成了 8），于是产物落进谁都没预期的 rep 目录，而聚合器按 rep1..repN 找。
for pair in "--reps:$REPS" "--first-rep:$FIRST_REP"; do
  name="${pair%%:*}"; val="${pair#*:}"
  case "$val" in
    ''|*[!0-9]*) echo "$name 需为非负整数，收到: '$val'" >&2; exit 2 ;;
  esac
done
REPS=$((10#$REPS)); FIRST_REP=$((10#$FIRST_REP))
[[ $REPS -ge 1 ]]      || { echo "--reps 需 ≥1，收到: $REPS" >&2; exit 2; }
[[ $FIRST_REP -ge 1 ]] || { echo "--first-rep 需 ≥1（rep 目录从 rep1 起编号），收到: $FIRST_REP" >&2; exit 2; }
# --retry 0 会让 StepFuzzRunner 完整 fuzz 路径的 `while (tryCount < maxRetryCount)` 一次都不进：
# 该步骤根本不发起合成，而 feedbackActive 下 lastFuzzSeed / lastInvokeResult 仍留着**上一个
# 步骤甚至上一条链**的信号，FailureDiagnoser 于是静默诊断出错误的类别并写进经验库。
# make_screen_queue.py 的 positive_int 挡得住生成器那条路，手工调 runner 挡不住，故在此挡。
[[ $RETRY -ge 1 ]]     || { echo "--retry 需 ≥1（0 会让完整 fuzz 一次都不执行，反馈诊断会读到上一步的陈旧信号），收到: $RETRY" >&2; exit 2; }

case "$MODE" in
  off|classify|full) ;;
  *) echo "--mode must be off|classify|full, got: $MODE" >&2; exit 2 ;;
esac

# B4 反馈开关的取值校验。空串 = 未指定 = 不写 property，是合法的（选项给了却取值为空
# 已由 need_val 在解析期挡下，不会走到这里）；一旦给了值就必须是纯十进制非负整数。
# *[!0-9]* 同时挡住 "-1"（负号不在 0-9 内）与 "0x3"（x 不在 0-9 内）。
for pair in "--feedback-retries:$FEEDBACK_RETRIES" "--feedback-k:$FEEDBACK_K" \
            "--feedback-constraints-max:$FEEDBACK_CONSTRAINTS_MAX"; do
  name="${pair%%:*}"; val="${pair#*:}"
  [[ -z "$val" ]] && continue
  case "$val" in
    *[!0-9]*) echo "$name 需为非负整数，收到: '$val'" >&2; exit 2 ;;
  esac
done
# Top-0 检索与「单次最多加 0 条约束」都让闭环退化成空转，而触发计数照常 ≥1，
# 报告会被迫写成「机制未生效」却查不出原因。在生成期挡掉。
[[ -z "$FEEDBACK_K"               || $((10#$FEEDBACK_K)) -ge 1 ]] \
  || { echo "--feedback-k 需 ≥1（Top-0 检索无意义），收到: $FEEDBACK_K" >&2; exit 2; }
[[ -z "$FEEDBACK_CONSTRAINTS_MAX" || $((10#$FEEDBACK_CONSTRAINTS_MAX)) -ge 1 ]] \
  || { echo "--feedback-constraints-max 需 ≥1，收到: $FEEDBACK_CONSTRAINTS_MAX" >&2; exit 2; }
# --feedback-retries > 0 只在 --mode full 下有意义：闭环挂在「投影激活的断点步骤」上，
# off / classify 模式根本不产生断点，重试分支永远进不去（B4 验收第 5 条那句 ⚠️ 的由来）。
if [[ -n "$FEEDBACK_RETRIES" && $((10#$FEEDBACK_RETRIES)) -gt 0 && "$MODE" != "full" ]]; then
  echo "WARNING: --feedback-retries=$FEEDBACK_RETRIES 在 --mode=$MODE 下不会生效——" >&2
  echo "         反馈闭环只挂在 full 模式的断点步骤上，off/classify 不进该路径。" >&2
fi

[[ -f "$JAR" ]] || { echo "jar not found: $JAR (run mvn package first)" >&2; exit 1; }
[[ -d "$PROJECT" ]] || { echo "project dir not found: $PROJECT" >&2; exit 1; }
[[ -d "$GROUNDTRUTH" ]] || { echo "groundtruth dir not found: $GROUNDTRUTH" >&2; exit 1; }

# 所有会 fuzz 的臂都需要 token，off 也不例外——off 臂走的就是原始 LLM 定向 fuzz 流程。
# 缺 token 时 GPTServer 会退回仓库里的占位串，每次请求 401、askGPT 返回 null、每步都失败，
# 而 JVM 仍然 exit 0，最终会让 compare_modes.py 打出一个假的 PASS。
if [[ $SKIP_FUZZ -eq 0 ]]; then
  : "${MAGNETO_GPT_TOKEN:?MAGNETO_GPT_TOKEN must be set for a fuzzing run (all modes fuzz, including off)}"
fi

# --tag 让同一实验目录下能放多个同模式不同配置的臂（如消融：full 与 full-noinject）
# docs/s4-evidence/VERIFICATION.md 的结论：预算接近某步实际所需时间时，成败对预算高度敏感，
# 短预算下的成功率不具判别力。低于该阈值时给出提示，避免用噪声数据下结论。
if [[ $SKIP_FUZZ -eq 0 && $FUZZ_TIME -lt 60000 ]]; then
  echo "WARNING: --fuzz-time=${FUZZ_TIME}ms 低于 60s。短预算下断点步骤的成败接近抛硬币，" >&2
  echo "         成功率差异不具判别力（见 docs/s4-evidence/VERIFICATION.md 的归因记录）。" >&2
fi

MODE_DIR="$OUT/${TAG:-$MODE}"
mkdir -p "$MODE_DIR"

FUZZ_ARGS=()
[[ $SKIP_FUZZ -eq 1 ]] && FUZZ_ARGS+=("-skipFuzz")

# JVM 参数。-Xmx 只在 MAGNETO_XMX 明确给出时才加：传空的 -Xmx 会让 java 直接报参数错误。
# 上限建议 1500m —— 本机仅约 1 GB 可用内存，抬到 2g 会把宿主机推进 swap。
JVM_OPTS=(-Dmagneto.llm.calls.metric=true)
[[ -n "${MAGNETO_XMX:-}" ]] && JVM_OPTS+=("-Xmx$MAGNETO_XMX")
# prompt 落盘：文件名取 sha256(prompt) 前 16 位，于是「两个 prompt 集合是否相等」
# 退化成 ls 比较。B4 验收第 5 条拿它与 f18be25f 的快照做 diff，靠的就是这一点。
# 默认关闭，保证未开启时产物与基线一致。
[[ $DUMP_PROMPTS -eq 1 ]] && JVM_OPTS+=("-Dmagneto.prompt.dump=true")

# 溯源元数据：聚合脚本用 jar-sha256.txt 做跨 rep 一致性校验，不一致直接拒绝出数据。
JAR_SHA256="$(sha256sum "$JAR" | awk '{print $1}')"
GIT_HEAD="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"

FAILED_REPS=()

LAST_REP=$((FIRST_REP + REPS - 1))
for ((rep = FIRST_REP; rep <= LAST_REP; rep++)); do
  RUN_DIR="$MODE_DIR/rep$rep"
  rm -rf "$RUN_DIR"
  mkdir -p "$RUN_DIR"

  {
    echo "config.ground-truth-path=$GROUNDTRUTH"
    echo "config.output-dir=output"
    echo "config.projection-mode=$MODE"
    echo "config.max-fuzz-chain-number=$CHAINS"
    echo "config.max-fuzz-time=$FUZZ_TIME"
    echo "config.max-retry-count=$RETRY"
    # token 与 endpoint 刻意不写进文件：GPTServer 会优先读 MAGNETO_GPT_TOKEN /
    # MAGNETO_GPT_ENDPOINT 环境变量。落盘会让密钥有被误提交的风险。
    [[ -n "${MAGNETO_GPT_MODEL:-}" ]] && echo "config.gpt-model-name=$MAGNETO_GPT_MODEL"
    # 消融开关：--no-inject-constraints 时只跳过、不注入约束
    [[ $INJECT -eq 0 ]] && echo "config.projection-inject-constraints=false"
    # B4 反馈闭环开关（SPEC2 §3.4）。未指定就一个键都不写，使 k=0 臂的 properties
    # 与本脚本改动前字节一致；显式传 --feedback-retries 0 则会写出 0，
    # 让「这一臂确实是 k=0」在产物里可查，而不是靠"没写就是默认"去推。
    [[ -n "$FEEDBACK_RETRIES" ]]         && echo "config.feedback-max-retries=$FEEDBACK_RETRIES"
    [[ -n "$FEEDBACK_K" ]]               && echo "config.feedback-experience-k=$FEEDBACK_K"
    [[ -n "$FEEDBACK_STORE_PATH" ]]      && echo "config.feedback-store-path=$FEEDBACK_STORE_PATH"
    [[ -n "$FEEDBACK_CONSTRAINTS_MAX" ]] && echo "config.feedback-constraints-max=$FEEDBACK_CONSTRAINTS_MAX"
  } > "$RUN_DIR/application.properties"
  chmod 600 "$RUN_DIR/application.properties"
  echo "$JAR_SHA256" > "$RUN_DIR/jar-sha256.txt"
  echo "$GIT_HEAD"   > "$RUN_DIR/git-head.txt"

  # gpt-cache 必然被清掉：上面 rm -rf "$RUN_DIR" 已删除整个运行目录。
  # 这是刻意的——缓存命中会让 off/full 的对照失去意义（SPEC 5 风险表）。

  echo "[$MODE rep$rep] running..."
  set +e
  # JVM_OPTS 里的 -Dmagneto.llm.calls.metric=true 让工具把真实 LLM API 请求数写进
  # output/llm-calls.txt。该文件默认不生成，开启后也不影响 fuzz 行为，故 off 与 full 口径可比。
  # 命令行先写进 run.log 头部，使 JVM 参数（含 -Xmx）事后可查；这几行不匹配
  # baseline-snapshot/compare.py 的 key_lines 过滤规则，不影响 off 模式与基线的一致性判定。
  {
    echo "# cmd: java ${JVM_OPTS[*]} -jar $JAR -p $PROJECT -vul $CVE -output $RUN_DIR/output ${FUZZ_ARGS[*]}"
    echo "# jar_sha256: $JAR_SHA256"
    echo "# git_head: $GIT_HEAD"
  } > "$RUN_DIR/run.log"
  ( cd "$RUN_DIR" && java "${JVM_OPTS[@]}" -jar "$JAR" -p "$PROJECT" -vul "$CVE" \
      -output "$RUN_DIR/output" ${FUZZ_ARGS[@]+"${FUZZ_ARGS[@]}"} >> run.log 2>&1 )
  status=$?
  set -e
  echo "[$MODE rep$rep] exit=$status"
  echo "$status" > "$RUN_DIR/exit-status"
  if [[ $status -ne 0 ]]; then FAILED_REPS+=("rep$rep(exit=$status)"); fi
done

# 聚合照跑：失败轮次的 summary.json 正是诊断输入，不该因为有一轮崩了就什么都不产出。
# 聚合的是 rep1..rep$LAST_REP 这一整个区间，不是本次调用的那几轮：分轮调用时
# 若仍按 --reps 1 去读 rep1，三次调用会各自把 rep1 当成全部数据，summary.json
# 永远 n=1 —— 而 B3 的 CMH 检验直接吃这个 n，等于用 1/3 的样本量算统计功效。
# --allow-partial-reps 是必要的（前几轮可能还没跑），但 summary.json 里的
# reps_requested / reps_completed 如实记录了区间与实到数，
# 批次收尾的严格聚合（不带该开关）会把"没跑满"抓出来。
python3 "$REPO_ROOT/scripts/aggregate_projection_results.py" \
  --mode-dir "$MODE_DIR" --mode "$MODE" --reps "$LAST_REP" --allow-partial-reps

echo "[$MODE] done -> $MODE_DIR/steps.csv , $MODE_DIR/summary.json"

# JVM 失败必须让本脚本自身也非零退出。此前退出码只写进 exit-status 就照常 exit 0，
# 而 batch_runner.sh 判定 status 只看外层 rc —— 于是崩溃的一轮被记成 ok、批跑收尾还打印
# 全绿，B2/B3「exit-status=0 的 rep ≥N」这条判据就彻底失去了信号来源（评审 C1 实测）。
if [[ ${#FAILED_REPS[@]} -gt 0 ]]; then
  echo "ERROR: ${#FAILED_REPS[@]}/$REPS 个 rep 的 JVM 非零退出: ${FAILED_REPS[*]}" >&2
  echo "       聚合产物已生成，但这一批不可直接用于统计；逐 rep 查 run.log 定位后重跑。" >&2
  exit 1
fi
