#!/usr/bin/env bash
# 阶段 B 的批跑调度器：队列驱动、断点续跑、硬 timeout、jar 副本冻结、烧钱闸门。
#
# 为什么需要它：本机只有 2 核 / 3 GB 内存（约 1 GB 可用）/ 15 GB 可用磁盘，批次必须**串行**，
# 且 D3 深度消融一个批次要连跑约 35 h，跨越多个白天。这期间必然有人执行 mvn package，
# 而 Maven 会**原地覆盖** target/magneto-engine-1.0.jar —— 阶段 A 就因此报废过一整批实验。
# 本脚本在批次启动时把 jar 复制成 frozen.jar 并记录 sha256，续跑时校验源 jar 未被重建。
#
# 队列文件格式（TSV，每行一个 rep；# 开头与空行忽略）：
#   <rep_id>\t<shell 命令>
# 命令以 rep 目录为 cwd、经 bash -c 执行，stdout+stderr 收到 <workdir>/<rep_id>/run.log。
# 生产用法里命令就是 run_projection_experiment.sh 的一次调用（--reps 1）。
#
# ⚠️ 命令字段直接进 bash -c，**不做任何转义**。队列必须由可信来源生成；用 Evaluation_Data
#    的客户端路径生成队列时，生成方须先确认路径只含 [A-Za-z0-9._-]（含 $() 或反引号的目录名
#    会变成代码执行）。rep_id 同理受约束：不得为空、以 - 开头、含 / 或含 ..。
#
# 产物：
#   <workdir>/MANIFEST          jar_sha256 / source_jar_sha256 / git_head / frozen_jar
#   <workdir>/frozen.jar        源 jar 的只读副本（仅首次给 --jar 时创建，续跑自动沿用）
#   <workdir>/status.tsv        rep_id \t status \t exit_code \t seconds
#   <workdir>/<rep_id>/         每 rep 的工作目录，含 run.log / jar-sha256.txt / git-head.txt
#   <workdir>/cost-ledger.csv   烧钱闸门每次检查一行（仅 --cost-gate 给定时）
#
# ⚠️ **一个 workdir 只放一个批次的产物。** 收尾的批级 jar 一致性校验（verify_batch_jar）
#   会 `find "$WORKDIR" -name jar-sha256.txt` 扫遍整个目录，因为它必须覆盖
#   tree/<pair>/<arm>/rep<k>/ 的所有嵌套层级与所有臂——聚合脚本只吃一个 --mode-dir，
#   而两臂分属不同 mode_dir，跨臂永远比不到，11 月的事故正是跨臂的。
#   代价是：把别的运行（参考快照、上一阶段的证据、手工复现）放进同一个 workdir，
#   它们的 jar-sha256.txt 也会被扫进来；只要有一份用的是别的 jar，整批就会被判
#   "不可用于跨臂比较"。B4 的 Task 11 快照起初就放在 dec-feedback/ 里，触发过这个假警报。
#   注意 <workdir>/<rep_id>/jar-sha256.txt 是本脚本按 $JAR_SHA 自己写的（L302），
#   拿它自校验是循环论证；真正非循环的证据是 run_projection_experiment.sh 从
#   **它实际用的那个 jar** 算出并写进 tree/ 里的那一份（该脚本 L224）。
#
# status 取值：ok / failed / timeout / oom
#   —— timeout 与 oom 单独标记，因为它们不是"代码有问题"而是"资源不够"，
#      混进 failed 会让 §6 的 R2/R3 风险判据失去触发信号。
#   —— 判定不只看外层 rc：run_projection_experiment.sh 会把 JVM 退出码写进
#      <out>/<mode>/rep1/exit-status 后自己 exit 0，OOM 也只出现在那个**内层** run.log 里。
#      故本脚本递归查内层 exit-status 与内层日志，否则 oom/failed 两个分支对生产命令不可达。
#
# 中断语义：TERM/INT 立即生效（后台 + wait，不必等满 --timeout），当轮**不写入** status.tsv，
#   续跑时会被重新执行。写入反而会被 is_done 跳过，白丢一轮机时与 LLM 花费。
#
# 用法：
#   batch_runner.sh --queue <file> --workdir <dir> [--jar <path>] [--timeout <sec>]
#                   [--xmx <size>] [--cost-gate <元>] [--balance-cmd <cmd>] [--cost-every <n>]
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

QUEUE=""
WORKDIR=""
JAR=""
TIMEOUT=2700          # 45 min：SPEC2 §4 B3 对 600 s 预算批次定的硬上限
XMX=""
COST_GATE=""
BALANCE_CMD=""
COST_EVERY=25
# 余额命令自己也可能挂死（网络/鉴权卡住），拖住整批。可用环境变量收紧，便于测试。
BALANCE_TIMEOUT="${MAGNETO_BALANCE_TIMEOUT:-60}"

CHILD=""
INTERRUPTED=0

die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --queue)        QUEUE="$2"; shift 2 ;;
    --workdir)      WORKDIR="$2"; shift 2 ;;
    --jar)          JAR="$2"; shift 2 ;;
    --timeout)      TIMEOUT="$2"; shift 2 ;;
    --xmx)          XMX="$2"; shift 2 ;;
    --cost-gate)    COST_GATE="$2"; shift 2 ;;
    --balance-cmd)  BALANCE_CMD="$2"; shift 2 ;;
    --cost-every)   COST_EVERY="$2"; shift 2 ;;
    -h|--help)      sed -n '2,48p' "$0"; exit 0 ;;
    *)              die "未知参数: $1" ;;
  esac
done

[ -n "$QUEUE" ]   || die "缺少 --queue"
[ -n "$WORKDIR" ] || die "缺少 --workdir"
[ -f "$QUEUE" ]   || die "队列文件不存在: $QUEUE"

# 数值参数一律在解析期拦下。--timeout abc 会让 timeout 命令自身失败(rc=125)，
# 700 轮在一两秒内全被标成 failed 而不给任何提示；--cost-every abc 会让 [ -gt ] 报错后
# 退化成每轮都查余额。两者都必须在跑第一轮之前死掉。
need_int() {   # need_int <值> <选项名>
  case "$1" in
    ''|*[!0-9]*) die "$2 需为非负整数，收到: '$1'" ;;
  esac
}
need_int "$TIMEOUT"    "--timeout"
need_int "$COST_EVERY" "--cost-every"
# 10# 前缀强制十进制：前导零否则会被 bash 当八进制（0001500 → 832）
TIMEOUT=$((10#$TIMEOUT))
COST_EVERY=$((10#$COST_EVERY))
if [ -n "$COST_GATE" ]; then
  [[ "$COST_GATE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--cost-gate 需为十进制数字（元），收到: '$COST_GATE'"
  # 查不到余额的闸门等于没有闸门：旧实现在这种组合下连 cost-ledger.csv 都不写，
  # 却照样跑完全部轮次——余额耗尽后继续烧钱，正是这个闸门存在的理由。
  [ -n "$BALANCE_CMD" ] || die "--cost-gate 需要配套的 --balance-cmd：无法查询余额的闸门会在余额耗尽后继续烧钱。"
fi
[ -z "$JAR" ] || [ -f "$JAR" ] || die "--jar 指向的文件不存在: $JAR"

# --xmx 上限。本机仅约 1 GB 可用内存（3 GB 总量，swap 已用 1.1 GB），抬到 2g 会把宿主机
# 推进 swap：批次与 mvn 互相拖慢、甚至被 OOM-kill，直接击穿「成功 rep ≥N」这类验收指标。
# 在建工作目录之前就拦下，避免留下半空的批次目录。
XMX_MAX_MB=1500
if [ -n "$XMX" ]; then
  unit="${XMX: -1}"
  num="${XMX%?}"
  case "$unit" in
    m|g) ;;
    *) die "--xmx 需以 m 或 g 结尾（如 1500m / 1g），收到: $XMX" ;;
  esac
  case "$num" in
    ''|*[!0-9]*) die "--xmx 数值无法解析: $XMX" ;;
  esac
  XMX_MB=$((10#$num))
  [ "$unit" = "g" ] && XMX_MB=$((10#$num * 1024))
  if [ "$XMX_MB" -gt "$XMX_MAX_MB" ]; then
    die "--xmx=${XMX}（=${XMX_MB}MB）超过上限 ${XMX_MAX_MB}MB。本机仅约 1 GB 可用内存，抬高会把宿主机推进 swap，导致批次与构建互相拖慢甚至被 OOM-kill。"
  fi
fi

mkdir -p "$WORKDIR"
WORKDIR="$(cd "$WORKDIR" && pwd)"
STATUS_TSV="$WORKDIR/status.tsv"
MANIFEST="$WORKDIR/MANIFEST"
[ -f "$STATUS_TSV" ] || : > "$STATUS_TSV"

sha256_of() { sha256sum "$1" | awk '{print $1}'; }

cleanup_child() {
  [ -n "$CHILD" ] || return 0
  kill -TERM "$CHILD" 2>/dev/null
  pkill -TERM -P "$CHILD" 2>/dev/null
  return 0
}
# bash 在前台命令运行期间**推迟** trap：旧实现把子进程放前台，TERM 最长要等满 --timeout
# （生产 2700 s）才生效，且 trap 抢在写 status.tsv 之前触发，会把那一轮的记录一起带走。
# 改成后台 + wait：wait 收到被 trap 的信号会立即返回（>128），随后 trap 执行，中断是即时的。
trap 'INTERRUPTED=1; cleanup_child' TERM INT
trap 'cleanup_child' EXIT

GIT_HEAD="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"

# ---- jar 副本冻结 ----
# MANIFEST 的读取**不能**嵌在 [ -n "$JAR" ] 里：续跑时不传 --jar 就会完全绕过冻结与 abort，
# 而 run_projection_experiment.sh 会回落到 target/magneto-engine-1.0.jar——
# 也就是 mvn package 刚覆盖出来的那个新 jar，批次因此在无人察觉的情况下混了两种代码。
FROZEN_JAR=""
JAR_SHA=""
manifest_get() { awk -v k="$1" '$1==k { $1=""; sub(/^[ \t]+/, ""); print; exit }' "$MANIFEST"; }

if [ -f "$MANIFEST" ]; then
  RECORDED_SRC="$(manifest_get source_jar_sha256)"
  RECORDED_PATH="$(manifest_get source_jar_path)"
  JAR_SHA="$(manifest_get jar_sha256)"
  FROZEN_JAR="$WORKDIR/frozen.jar"
  # 没传 --jar 时用 MANIFEST 记下的源路径去校验它有没有被重建
  SRC_TO_CHECK="${JAR:-$RECORDED_PATH}"
  if [ -n "$RECORDED_SRC" ] && [ -n "$SRC_TO_CHECK" ] && [ -f "$SRC_TO_CHECK" ]; then
    CUR_SHA="$(sha256_of "$SRC_TO_CHECK")"
    # 续跑：源 jar 被 mvn package 重建过就必须停下。用新 jar 跑完剩余 rep，
    # 会让同一批次内前后 rep 跑在不同代码上——聚合脚本的 jar 一致性校验随后也会拒绝这批数据。
    if [ "$CUR_SHA" != "$RECORDED_SRC" ]; then
      die "源 jar 已被重建，拒绝续跑（跨 rep 的 jar 必须一致）。
  MANIFEST 记录: $RECORDED_SRC
  当前 $SRC_TO_CHECK: $CUR_SHA
  处置：① 用 git stash / checkout 把源码与 jar 还原到 MANIFEST 记录的版本后重跑；
        ② 或换一个新的 --workdir 从头跑该批次。"
    fi
  fi
  if [ ! -f "$FROZEN_JAR" ]; then
    [ -n "$JAR" ] || die "MANIFEST 记录的冻结副本 $FROZEN_JAR 已丢失，且未提供 --jar 无法重建。"
    cp "$JAR" "$FROZEN_JAR"
    chmod a-w "$FROZEN_JAR"
  fi
elif [ -n "$JAR" ]; then
  FROZEN_JAR="$WORKDIR/frozen.jar"
  cp "$JAR" "$FROZEN_JAR"
  chmod a-w "$FROZEN_JAR"
  JAR_SHA="$(sha256_of "$FROZEN_JAR")"
  {
    echo "jar_sha256 $JAR_SHA"
    echo "source_jar_sha256 $(sha256_of "$JAR")"
    echo "source_jar_path $JAR"
    echo "frozen_jar $FROZEN_JAR"
    echo "git_head $GIT_HEAD"
    echo "frozen_at $(date -Is)"
  } > "$MANIFEST"
fi

export MAGNETO_FROZEN_JAR="$FROZEN_JAR"
export MAGNETO_JAR_SHA256="$JAR_SHA"
export MAGNETO_GIT_HEAD="$GIT_HEAD"
export MAGNETO_XMX="$XMX"

is_done() { awk -F'\t' -v r="$1" '$1==r{found=1} END{exit !found}' "$STATUS_TSV"; }

# ---- 内层产物探测 ----
# 生产接线里 JVM 的 stdout/stderr 落在 <rep_dir>/<out>/<mode>/rep1/run.log（内层），
# 退出码落在同目录的 exit-status；外层 run.log 只有 run_projection_experiment.sh 自己的
# 几行进度。只 grep 外层日志、只看外层 rc，会让 oom 与 failed 对生产命令**不可达**。
find_inner_logs() {
  find "$rep_dir" -type f \( -name 'run.log' -o -name 'run.log.gz' \) 2>/dev/null
}

has_oom() {
  local f
  while IFS= read -r f; do
    case "$f" in
      *.gz) gzip -cd "$f" 2>/dev/null | grep -q "OutOfMemoryError" && return 0 ;;
      *)    grep -q "OutOfMemoryError" "$f" 2>/dev/null && return 0 ;;
    esac
  done < <(find_inner_logs)
  return 1
}

inner_failure() {   # 打印第一个非 0 的内层 exit-status，形如 <相对路径>=<码>
  local f s
  while IFS= read -r f; do
    s="$(tr -cd '0-9' < "$f" 2>/dev/null)"
    if [ -n "$s" ] && [ "$s" != "0" ]; then echo "${f#"$rep_dir"/}=$s"; return 0; fi
  done < <(find "$rep_dir" -type f -name 'exit-status' 2>/dev/null | sort)
  return 1
}

# ---- 批级 jar 一致性 ----
# 聚合脚本的校验只吃一个 --mode-dir，而生产接线是 --reps 1（自己跟自己比），
# 且 off 与 full 两臂分属不同 mode_dir，跨臂永远比不到——而 11 月的事故正是跨臂的。
# 这里在整个 workdir 上做一次，覆盖所有嵌套层级与所有臂。
verify_batch_jar() {
  local f s bad=0 seen=""
  while IFS= read -r f; do
    s="$(tr -d '[:space:]' < "$f" 2>/dev/null)"
    [ -n "$s" ] || continue
    if [ -n "$JAR_SHA" ] && [ "$s" != "$JAR_SHA" ]; then
      echo "ERROR: jar 不一致 —— ${f#"$WORKDIR"/} = $s，MANIFEST 记录 = $JAR_SHA" >&2
      bad=1
    elif [ -n "$seen" ] && [ "$s" != "$seen" ]; then
      echo "ERROR: jar 不一致 —— ${f#"$WORKDIR"/} = $s，批次内其他 rep = $seen" >&2
      bad=1
    fi
    [ -n "$seen" ] || seen="$s"
  done < <(find "$WORKDIR" -type f -name 'jar-sha256.txt' 2>/dev/null | sort)
  return $bad
}

# ---- 烧钱闸门 ----
COST_LEDGER="$WORKDIR/cost-ledger.csv"
check_budget() {   # check_budget <已完成轮数>
  [ -n "$COST_GATE" ] || return 0
  local done_n="$1"
  if [ "$COST_EVERY" -gt 0 ] && [ $((done_n % COST_EVERY)) -ne 0 ]; then
    return 0
  fi
  local raw balance
  raw="$(timeout "$BALANCE_TIMEOUT" bash -c "$BALANCE_CMD" 2>/dev/null | tail -1)"
  balance="$(printf '%s' "$raw" | tr -d '[:space:]')"
  [ -f "$COST_LEDGER" ] || echo "checked_at,reps_done,balance_raw,gate_yuan" > "$COST_LEDGER"
  echo "$(date -Is),$done_n,$raw,$COST_GATE" >> "$COST_LEDGER"
  # fail-closed：余额取不到确定数字时**暂停**而不是放行。放行一次的代价是余额耗尽、整批白跑；
  # 暂停一次的代价只是修好 --balance-cmd 后重跑同一条命令续跑。两边不对称，必须选保守那边。
  # 旧实现直接把输出喂给 awk，遇到「余额: 1.23 元」会退化成字符串比较（UTF-8 首字节 > '3'），
  # 闸门永不触发；余额命令无输出时也只打一行 WARNING 就放行。
  if ! [[ "$balance" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "ERROR: 余额查询无法解析为十进制数字（原始输出: ${raw:-<空>}）。" >&2
    echo "       闸门按 fail-closed 处理：宁可信其不足而暂停，也不要在余额未知时继续烧钱。" >&2
    echo "       请让 --balance-cmd 只输出一个数字（如 echo 9.45），再重跑同一命令续跑。" >&2
    return 1
  fi
  if awk -v b="$balance" -v g="$COST_GATE" 'BEGIN{exit !(b < g)}'; then
    echo "ERROR: LLM 余额 ${balance} 元已低于闸门 ${COST_GATE} 元，批跑暂停。" >&2
    echo "       已完成 $done_n 轮，进度记在 $STATUS_TSV，充值后重跑同一命令即可续跑。" >&2
    return 1
  fi
  return 0
}

STARTED_THIS_RUN=0
SKIPPED=0
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%$'\r'}"
  [[ -z "$line" || "$line" == \#* ]] && continue
  rep_id="${line%%$'\t'*}"
  cmd="${line#*$'\t'}"
  [ -n "$rep_id" ] && [ "$rep_id" != "$line" ] || die "队列行格式须为 <rep_id>\\t<命令>: $line"
  # rep_id 会变成 $WORKDIR 下的目录名。B1/B2 的队列由 Evaluation_Data 的客户端路径生成，
  # 而客户端路径本身是多级的（ninja/ninja-core、CarStoreApi/account/account-web）——
  # 不拦下就会在 workdir 外建目录、并让「rep 目录数」这类统计失真。
  case "$rep_id" in
    -*|*/*|*..*) die "rep_id 不安全（不得以 - 开头、含 / 或含 ..）: '$rep_id'" ;;
  esac

  if is_done "$rep_id"; then
    SKIPPED=$((SKIPPED + 1))
    echo "跳过 $rep_id（已在 status.tsv 中: $(awk -F'\t' -v r="$rep_id" '$1==r{print $2}' "$STATUS_TSV" | head -1)）"
    continue
  fi

  if ! check_budget "$STARTED_THIS_RUN"; then
    exit 1
  fi

  rep_dir="$WORKDIR/$rep_id"
  mkdir -p "$rep_dir"
  [ -z "$JAR_SHA" ]  || echo "$JAR_SHA"  > "$rep_dir/jar-sha256.txt"
  [ "$GIT_HEAD" = "unknown" ] || echo "$GIT_HEAD" > "$rep_dir/git-head.txt"

  echo "[$(date +%H:%M:%S)] 运行 $rep_id （timeout ${TIMEOUT}s）"
  t0=$(date +%s)
  INNER_BAD=""
  # exec 让子 shell 被 timeout 取代，$CHILD 就是 timeout 的 pid；GNU timeout 会把收到的信号
  # 转发给它监视的子进程，-k 10 再兜底 SIGKILL，于是不留孤儿占着 2 核里的 1 核。
  ( cd "$rep_dir" && exec timeout -k 10 "$TIMEOUT" bash -c "$cmd" ) > "$rep_dir/run.log" 2>&1 &
  CHILD=$!
  wait "$CHILD"
  rc=$?
  if [ "$INTERRUPTED" -eq 1 ]; then
    wait "$CHILD" 2>/dev/null      # 收割被 TERM 的子进程；timeout -k 10 最迟 10 s 后 SIGKILL
    CHILD=""
    echo "[$(date +%H:%M:%S)] 收到中断信号，$rep_id 未完成、不记入 status.tsv（续跑会重跑它）"
    exit 130
  fi
  CHILD=""
  t1=$(date +%s)

  if   [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then st="timeout"
  elif has_oom; then st="oom"
  elif INNER_BAD="$(inner_failure)"; then st="failed"
  elif [ "$rc" -ne 0 ]; then st="failed"
  else st="ok"
  fi

  printf '%s\t%s\t%s\t%s\n' "$rep_id" "$st" "$rc" "$((t1 - t0))" >> "$STATUS_TSV"
  echo "  -> $st (rc=$rc, $((t1 - t0))s)"
  [ -z "$INNER_BAD" ] || echo "     内层 exit-status 非 0: $INNER_BAD"
  STARTED_THIS_RUN=$((STARTED_THIS_RUN + 1))
done < "$QUEUE"

TOTAL=$(wc -l < "$STATUS_TSV")
OK=$(awk -F'\t' '$2=="ok"' "$STATUS_TSV" | wc -l)

if ! verify_batch_jar; then
  echo "batch_runner: 批级 jar 一致性校验失败——这批数据不可用于跨臂比较。" >&2
  echo "  常见原因：批次期间执行了 mvn package 覆盖 target/*.jar，或续跑时未使用冻结副本。" >&2
  echo "  status.tsv 共 $TOTAL 条（ok=$OK）；请逐 rep 核对 jar-sha256.txt 后决定重跑范围。" >&2
  exit 1
fi

echo "batch_runner: status.tsv 共 $TOTAL 条（ok=$OK），本次新跑 $STARTED_THIS_RUN 条、跳过 $SKIPPED 条"
NON_OK=$(awk -F'\t' '$2!="ok"{print $1"="$2}' "$STATUS_TSV" | tr '\n' ' ')
[ -z "$NON_OK" ] || echo "  非 ok: $NON_OK"
exit 0
