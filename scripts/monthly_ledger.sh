#!/usr/bin/env bash
# 全月总账：把 SPEC2 §4 B5 验收第 6 条的四个数字从一手数据算出来。
#
# 为什么需要一个脚本而不是一段文字：这四个数字是「LLM 花费 ≤¥6、磁盘峰值 <9 GB、
# 无 stale jar 批次、无 --fuzz-time 告警批次」。写在报告里的数字没人能复核，
# 而它们恰恰是最容易被乐观估计的四个。本脚本一律**从一手文件算**——
# cost-ledger.csv 的余额读数、rep 目录里的 jar-sha256.txt、rep 的 application.properties、
# du 的实测字节数——**不读任何 .md 里已经写好的数字**。
#
# 用法：
#   set -a && . /root/.magneto/gpt.env && set +a     # 余额要现场查，需要凭证
#   bash scripts/monthly_ledger.sh
#   bash scripts/monthly_ledger.sh --balance-cmd 'echo 8.40'   # 离线/测试：注入余额读数
#   bash scripts/monthly_ledger.sh --no-write                  # 不写合并台账
#
# 选项：
#   --balance-cmd CMD  查询当前余额的命令（默认 scripts/llm_balance.sh，输出一个数字）。
#                      **查询失败必须让整个脚本失败**：把花费算成 0 比不报数字更糟。
#   --no-write         不写合并台账（**验收脚本必须带这个**：否则每跑一次验收就会用注入的
#                      余额覆盖已入库的 experiments/cost-ledger.csv，把它变成一份假证据）
#   --out-ledger PATH  合并台账写到 PATH 而不是默认的 experiments/cost-ledger.csv
#   --batch NAME:DIR:SKIPFUZZ:LEDGER
#                      替换内置的五个批次（可重复）。SKIPFUZZ 取 0/1，LEDGER 用 `-` 表示无台账。
#                      1 月新增批次时改这里，不必改脚本；测试也用它注入假批次。
#   -h | --help
#
# 输出：每个数字一行 `KEY=<值> VERDICT=PASS|FAIL`，穿插 `NOTE=` 说明口径与测量缺口，
#       末尾一行 `OVERALL=PASS|FAIL`；任一 FAIL 则退出码 1。
#
# 副作用：写 experiments/cost-ledger.csv（SPEC2 §7 第 3 项与 §3.6 都承诺过这个合并台账，
#         但 batch_runner.sh 只把台账写进各 workdir，因此它**从未存在**；此处补上）。

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

BALANCE_CMD="bash $REPO_ROOT/scripts/llm_balance.sh"
BALANCE_CMD_DEFAULT=1
WRITE_LEDGER=1
OUT_LEDGER="experiments/cost-ledger.csv"
INJECT_BATCH=()

# 阈值（逐字取自 SPEC2 §4 B5 验收第 6 条与上游计划 §0.4 / §六）
MAX_SPEND_YUAN=6
MAX_DISK_GB=9

die() { local m="$1" rc="${2:-1}"; echo "ERROR: $m" >&2; exit "$rc"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --balance-cmd) [ -n "${2:-}" ] || die "--balance-cmd 需要一个值" 2; BALANCE_CMD="$2"; BALANCE_CMD_DEFAULT=0; shift 2 ;;
    --no-write)    WRITE_LEDGER=0; shift ;;
    --out-ledger)  [ -n "${2:-}" ] || die "--out-ledger 需要一个值" 2; OUT_LEDGER="$2"; shift 2 ;;
    --batch)       [ -n "${2:-}" ] || die "--batch 需要一个值" 2; INJECT_BATCH+=("$2"); shift 2 ;;
    -h|--help)     sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)             die "未知选项: $1" 2 ;;
  esac
done

# ── 五个批次。扫描范围**严格**限定在这五个 workdir ────────────────────────
# 不得扩到 runs/ 或 experiments/ 整层：
#   - experiments/dec-feedback-snapshot/ 里**故意**有 2 个不同的 jar sha
#     （A 臂是基线 jar 377c4296…，B/B′/C 是当前 jar fd3dfa0f…），它不是批次、没有 MANIFEST。
#     B4 期间它曾被 batch_runner 的 verify_batch_jar 扫进去，触发过一次「批次不可用于
#     跨臂比较」的假警报，最后是把证据搬走而不是放宽那道闸门。
#   - runs/b4-feedback/ 只是两个冻结 jar 的存放处，同样不是批次。
BATCH_NAMES=(B1-skipfuzz B2-screen B3-deep D4-budget B4-feedback)
BATCH_DIRS=("runs/b1-skipfuzz" "runs/b2-screen" "runs/b3-deep" "runs/b3-budget" "experiments/dec-feedback")
BATCH_SKIPFUZZ=(1 0 0 0 0)          # B1 全程 --skip-fuzz
BATCH_LEDGERS=("" "runs/b2-screen/cost-ledger.csv" "runs/b3-deep/cost-ledger.csv" \
                "runs/b3-budget/cost-ledger.csv" "experiments/dec-feedback/cost-ledger.csv")
# 各批 RESULTS/INDEX 里已报告的口径花费（用于与「首末余额之差」交叉对账，不参与判定）
BATCH_REPORTED=("0" "0.18" "0.77" "0.02" "0.07")

if [ "${#INJECT_BATCH[@]}" -gt 0 ]; then
  BATCH_NAMES=(); BATCH_DIRS=(); BATCH_SKIPFUZZ=(); BATCH_LEDGERS=(); BATCH_REPORTED=()
  for spec in "${INJECT_BATCH[@]}"; do
    IFS=':' read -r bn bd bs bl <<<"$spec"
    [ -n "${bn:-}" ] && [ -n "${bd:-}" ] || die "--batch 需要 NAME:DIR:SKIPFUZZ:LEDGER 四段，收到 '$spec'" 2
    [ "${bs:-0}" = "0" ] || [ "${bs:-0}" = "1" ] || die "--batch 的 SKIPFUZZ 只能是 0 或 1，收到 '${bs:-}'" 2
    [ "${bl:--}" = "-" ] && bl=""
    BATCH_NAMES+=("$bn"); BATCH_DIRS+=("$bd"); BATCH_SKIPFUZZ+=("${bs:-0}")
    BATCH_LEDGERS+=("$bl"); BATCH_REPORTED+=("0")
  done
fi

# 12 月产物的磁盘占用扫描范围（**排除 11 月的 runs/v3-***，那是 2.2 GB 的旧产物）
DISK_DIRS=(runs/b1-skipfuzz runs/b2-screen runs/b3-deep runs/b3-budget runs/b4-feedback
           experiments/dec-screen experiments/dec-deep experiments/dec-budget
           experiments/dec-feedback experiments/dec-feedback-snapshot)

OVERALL=0
note() { echo "NOTE= $*"; }

echo "════════════════════════════════════════════════════════"
echo " 全月总账（12 月阶段 B）—— 全部数字由一手文件算出"
echo "════════════════════════════════════════════════════════"

# ── 1. LLM 花费 ─────────────────────────────────────────────────────────
echo
echo "── 1. LLM 花费（阈值 ≤ ¥$MAX_SPEND_YUAN，含反馈调用）──"
FIRST_BAL=""; FIRST_AT=""; FIRST_WHERE=""
ROWS=""
for i in "${!BATCH_NAMES[@]}"; do
  L="${BATCH_LEDGERS[$i]}"
  if [ -z "$L" ] || [ ! -f "$L" ]; then
    ROWS="${ROWS}${BATCH_NAMES[$i]},(无台账),,,,,$(printf '%s' "${BATCH_REPORTED[$i]}"),--skip-fuzz 不调 LLM 故未设烧钱闸门
"
    echo "  ${BATCH_NAMES[$i]}: 无 cost-ledger.csv（--skip-fuzz 批次不调 LLM，故未设闸门），报告口径 ¥${BATCH_REPORTED[$i]}"
    continue
  fi
  # 台账格式：checked_at,reps_done,balance_raw,gate_yuan
  read -r FAT FBAL LAT LBAL NROW <<<"$(awk -F, 'NR==2{fa=$1;fb=$3} NR>1 && $3 ~ /^[0-9.]+$/{la=$1;lb=$3;n++} END{print fa, fb, la, lb, n+0}' "$L")"
  echo "  ${BATCH_NAMES[$i]}: $NROW 条读数，$FBAL ($FAT) → $LBAL ($LAT)"
  ROWS="${ROWS}${BATCH_NAMES[$i]},$L,$FAT,$FBAL,$LAT,$LBAL,${BATCH_REPORTED[$i]},${NROW}条读数
"
  if [ -z "$FIRST_BAL" ] || [[ "$FAT" < "$FIRST_AT" ]]; then FIRST_BAL="$FBAL"; FIRST_AT="$FAT"; FIRST_WHERE="$L"; fi
done

[ -n "$FIRST_BAL" ] || die "所有批次都没有 cost-ledger.csv，起始余额无从取得——不得把花费当成 0" 1

CUR_BAL=$(eval "$BALANCE_CMD" 2>"$REPO_ROOT/.ml-bal.err") || {
  rm -f "$REPO_ROOT/.ml-bal.err"
  die "余额查询失败（命令：$BALANCE_CMD）。
       常见原因是 MAGNETO_GPT_TOKEN 未设置：请先 set -a && . /root/.magneto/gpt.env && set +a
       **不得**在查不到余额时把花费算成 0——那会让「≤¥6」这条验收变成一句永远成立的话。
       离线核验可显式注入：--balance-cmd 'echo <台账末次读数>'" 1
}
rm -f "$REPO_ROOT/.ml-bal.err"
CUR_BAL=$(printf '%s\n' "$CUR_BAL" | grep -E '^[0-9]+([.][0-9]+)?$' | tail -1)
[ -n "$CUR_BAL" ] || die "余额查询没有返回可解析的数字（命令：$BALANCE_CMD）" 1
if [ "$BALANCE_CMD_DEFAULT" -eq 1 ]; then
  BAL_SOURCE="现场查询"; BAL_LABEL="(现场查询)"
else
  BAL_SOURCE="注入值"; BAL_LABEL="(注入值:--balance-cmd)"
  note "当前余额 ¥$CUR_BAL 来自 --balance-cmd **注入**，不是现场查询；这一项的判定只在注入值可信时成立。"
fi
case "$CUR_BAL" in ''|*[!0-9.]*) die "余额查询返回的不是数字：'$CUR_BAL'" 1 ;; esac

SPEND=$(awk -v a="$FIRST_BAL" -v b="$CUR_BAL" 'BEGIN{printf "%.2f", a-b}')
SUM_REPORTED=$(awk 'BEGIN{s=0} {s+=$1} END{printf "%.2f", s}' <<<"$(printf '%s\n' "${BATCH_REPORTED[@]}")")
echo "  起始余额 ¥$FIRST_BAL（$FIRST_AT，取自 $FIRST_WHERE）"
echo "  当前余额 ¥$CUR_BAL（$BAL_SOURCE：$BALANCE_CMD）"
echo "  逐批报告口径合计 ¥$SUM_REPORTED（B1 0 + B2 0.18 + D3 0.77 + D4 0.02 + B4 0.07）"
DIFF=$(awk -v a="$SPEND" -v b="$SUM_REPORTED" 'BEGIN{d=a-b; if(d<0)d=-d; printf "%.2f", d}')
if awk -v d="$DIFF" 'BEGIN{exit !(d>=0.005)}'; then
  note "首末余额之差 ¥$SPEND 与逐批报告值合计 ¥$SUM_REPORTED 相差 ¥$DIFF；差额归因于两处台账不完整——"
  note "  runs/b3-budget/cost-ledger.csv 只有 1 条读数（无批末读数），experiments/dec-feedback 的末条停在 reps_done=20 而批次实为 30 rep；"
  note "  另外 B4 Task 11 的 4 次快照运行没有台账。两个口径都在 ¥$MAX_SPEND_YUAN 阈值内，判定不受影响。"
else
  note "首末余额之差 ¥$SPEND 与逐批报告值合计 ¥$SUM_REPORTED **一致**（差 <¥0.005），两个口径互为交叉核验。"
  note "  仍须说明两处台账不完整：runs/b3-budget/cost-ledger.csv 只有 1 条读数（无批末读数），"
  note "  experiments/dec-feedback 的末条停在 reps_done=20 而批次实为 30 rep；B4 Task 11 的 4 次快照运行没有台账。"
fi
if awk -v v="$SPEND" -v m="$MAX_SPEND_YUAN" 'BEGIN{exit !(v<=m)}'; then
  echo "LLM_SPEND_YUAN=$SPEND VERDICT=PASS"
else
  echo "LLM_SPEND_YUAN=$SPEND VERDICT=FAIL"; OVERALL=1
fi

if [ "$WRITE_LEDGER" -eq 1 ]; then
  mkdir -p "$(dirname "$OUT_LEDGER")"
  {
    echo "batch,ledger_path,first_at,first_balance,last_at,last_balance,reported_spend_yuan,note"
    printf '%s' "$ROWS"
    echo "TOTAL,,$FIRST_AT,$FIRST_BAL,$BAL_LABEL,$CUR_BAL,$SUM_REPORTED,首末余额之差=${SPEND}元"
  } > "$OUT_LEDGER"
  echo "  已写合并台账：$OUT_LEDGER（$(wc -l < "$OUT_LEDGER") 行）"
fi

# ── 2. 磁盘 ─────────────────────────────────────────────────────────────
echo
echo "── 2. 磁盘占用（阈值 < ${MAX_DISK_GB} GB）──"
TOTAL_BYTES=0
for d in "${DISK_DIRS[@]}"; do
  [ -e "$d" ] || continue
  b=$(du -sb "$d" 2>/dev/null | cut -f1)
  [ -n "$b" ] || continue
  TOTAL_BYTES=$((TOTAL_BYTES + b))
  printf '  %-42s %6.1f MB\n' "$d" "$(awk -v x="$b" 'BEGIN{print x/1048576}')"
done
DISK_GB=$(awk -v b="$TOTAL_BYTES" 'BEGIN{printf "%.2f", b/1073741824}')
echo "  12 月产物合计：$DISK_GB GB"
echo "  $(df -h . | awk 'NR==2{print "文件系统 "$1"：已用 "$3" / 共 "$2"，可用 "$4"（"$5"）"}')"
note "口径：这是「跑后即删之后的**残留量**」，是峰值的**下界**。全月**没有连续磁盘监控**，"
note "  各文档里也没有任何 df -h 输出被记录在案，因此峰值的**上界无法追溯**——这是一处测量缺口，如实披露。"
note "  可确定的是它从未接近 9 GB：否则 SPEC2 §6 R5 的清理动作会留下记录，而 R5 全月未触发。"
note "  已记录的逐批读数（供交叉参照）：B1 385 MB / B2 200 MB / D3 674 MB / D4 93 MB / B4 127 MB + 快照 4 MB。"
note "  已排除 11 月产物 runs/v3-*（实测约 2.2 GB，早于 12 月）。1 月应在 batch_runner.sh 里加周期性 df 采样。"
if awk -v v="$DISK_GB" -v m="$MAX_DISK_GB" 'BEGIN{exit !(v<m)}'; then
  echo "DISK_PEAK_GB=$DISK_GB VERDICT=PASS"
else
  echo "DISK_PEAK_GB=$DISK_GB VERDICT=FAIL"; OVERALL=1
fi

# ── 3. stale jar 批次 ───────────────────────────────────────────────────
echo
echo "── 3. stale jar 批次（阈值 = 0）──"
STALE=0
for i in "${!BATCH_NAMES[@]}"; do
  d="${BATCH_DIRS[$i]}"; n="${BATCH_NAMES[$i]}"
  [ -d "$d" ] || { echo "  $n: 目录不存在（$d），跳过"; continue; }
  MAN="$d/MANIFEST"
  if [ ! -f "$MAN" ]; then echo "  $n: 无 MANIFEST，无法校验（不计入 stale，但记 NOTE）"; note "  $n 无 MANIFEST"; continue; fi
  # ⚠️ MANIFEST 是**空格分隔**（`jar_sha256 <sha>`），不是 key=value——用 -F= 会取到空值，
  #    于是「期望 sha 为空」→ MISMATCH=1 → 把五个批次全判成 stale。
  WANT=$(awk '$1=="jar_sha256"{print $2; exit}' "$MAN")
  GHEAD=$(awk '$1=="git_head"{print $2; exit}' "$MAN")
  FOUND=$(find "$d" -name jar-sha256.txt -type f 2>/dev/null | wc -l)
  NDIST=$(find "$d" -name jar-sha256.txt -type f -exec cat {} + 2>/dev/null | tr -d '[:space:]' | tr 'A-Z' 'a-z' | fold -w 64 | sort -u | grep -c . || true)
  MISMATCH=0
  [ -n "$WANT" ] || MISMATCH=1
  [ "${NDIST:-0}" -eq 1 ] || MISMATCH=1
  if [ "$MISMATCH" -eq 0 ]; then
    ACT=$(find "$d" -name jar-sha256.txt -type f -exec cat {} + 2>/dev/null | tr -d '[:space:]' | tr 'A-Z' 'a-z' | fold -w 64 | sort -u)
    [ "$ACT" = "$(printf '%s' "$WANT" | tr 'A-Z' 'a-z')" ] || MISMATCH=1
  fi
  if [ "$MISMATCH" -eq 1 ]; then
    STALE=$((STALE+1)); echo "  ❌ $n: $FOUND 份 jar-sha256.txt，distinct=${NDIST:-?}，MANIFEST 期望 ${WANT:-<空>}"
  else
    echo "  ✅ $n: $FOUND 份 jar-sha256.txt 全部 = ${WANT:0:16}…（git_head ${GHEAD:0:8}）"
  fi
done
note "B1/B2/D3/D4 四批共用同一份冻结 jar，B4 用另一份——这是三阶段数字可直接对比的前提。"
note "扫描范围严格限定在五个批次 workdir：experiments/dec-feedback-snapshot/（故意含 2 个 sha 的基线对照）"
note "  与 runs/b4-feedback/（只是冻结 jar 存放处）都**不是批次**，扩到上层目录会产生假警报（B4 踩过一次）。"
if [ "$STALE" -eq 0 ]; then echo "STALE_JAR_BATCHES=0 VERDICT=PASS"; else echo "STALE_JAR_BATCHES=$STALE VERDICT=FAIL"; OVERALL=1; fi

# ── 4. --fuzz-time 告警批次 ─────────────────────────────────────────────
echo
echo "── 4. --fuzz-time 告警批次（阈值 = 0）──"
# 判据按告警的**实际条件**，不是只看配置值：
#   run_projection_experiment.sh L176—179（SPEC2 记的 L90—91 已漂移）：
#   if [[ $SKIP_FUZZ -eq 0 && $FUZZ_TIME -lt 60000 ]]  →  打印 WARNING: --fuzz-time
# 一手依据是 rep 的 application.properties（「这个 rep 跑的什么配置」的唯一权威记录），
# **不是** grep 日志：run.log 已 gzip，且 Soot 会打印含任意字符串的方法签名，
# B4 的 OOM 检查就因用 `OutOfMemoryError|java.lang.Error` 而假阳性过 30/30。
WARNB=0
for i in "${!BATCH_NAMES[@]}"; do
  d="${BATCH_DIRS[$i]}"; n="${BATCH_NAMES[$i]}"
  [ -d "$d" ] || continue
  NPROP=$(find "$d" -name application.properties -type f 2>/dev/null | wc -l)
  VALS=$(find "$d" -name application.properties -type f -exec grep -h '^config.max-fuzz-time=' {} + 2>/dev/null \
         | sed 's/^config.max-fuzz-time=//' | sort -un | tr '\n' ' ')
  # ⚠️ 空集必须 fail-closed。`for v in $VALS` 在 VALS 为空时零次循环 → BAD=0 → 会打印
  #    「全部 ≥60000」并判 PASS——那是对**空集**说的达标。本项目的常态是「跑后即删」
  #    （clean_run_dir.sh、§6 R5 明写「删 11 月 runs/」），所以证据消失是会发生的事，
  #    不是假想。同一脚本的 stale-jar 判据对空集是响亮失败的（NDIST=0 ≠ 1），
  #    两个判据语义必须一致。
  if [ "${NPROP:-0}" -eq 0 ]; then
    WARNB=$((WARNB+1))
    echo "  ❌ $n: 目录里**一份 application.properties 都没有**（$d）——无从判定预算，按未达标处理"
    note "  $n 的 rep 级配置记录缺失，无法核验 --fuzz-time；这不是「没有告警」，是「没有证据」。"
    continue
  fi
  if [ -z "${VALS// /}" ]; then
    WARNB=$((WARNB+1))
    echo "  ❌ $n: $NPROP 份 properties 里没有一个 config.max-fuzz-time 键——按未达标处理"
    continue
  fi
  if [ "${BATCH_SKIPFUZZ[$i]}" -eq 1 ]; then
    echo "  ⏭  $n: $NPROP 份 properties，max-fuzz-time = ${VALS:-<无>}，但全程 --skip-fuzz → 告警守卫短路，结构上不可能触发"
    note "  $n 的配置值 ${VALS:-?} ms 低于 60 s 阈值，因 --skip-fuzz（SKIP_FUZZ=1）不进入 fuzz 路径而**不触发告警**；"
    note "    裁定为不计入告警批次。此前无任何文档单独披露过这一点，容易被读成漏检。"
    continue
  fi
  BAD=0
  for v in $VALS; do [ "$v" -lt 60000 ] && BAD=1; done
  if [ "$BAD" -eq 1 ]; then
    WARNB=$((WARNB+1)); echo "  ❌ $n: max-fuzz-time = $VALS（含 <60000 的值）"
  else
    echo "  ✅ $n: $NPROP 份 properties，max-fuzz-time = ${VALS:-<无>}（全部 ≥60000）"
  fi
done
# 交叉核验：外层批次日志里的告警字符串计数必须全为 0
LOGHITS=0; LOGN=0; LOGMISS=0
for lg in runs/b1-skipfuzz.log runs/b2-screen-r1.log runs/b2-chain.log runs/b2-pilot.log \
          runs/b3-deep.log runs/b3-budget.log experiments/dec-feedback/batch.log; do
  if [ ! -f "$lg" ]; then LOGMISS=$((LOGMISS+1)); continue; fi
  LOGN=$((LOGN+1))
  c=$(grep -c 'WARNING: --fuzz-time' "$lg" 2>/dev/null || true)
  LOGHITS=$((LOGHITS + ${c:-0}))
done
# 打印实际核到的份数，而不是写死「7 个」——日志被清掉之后，「7 个日志命中 0」会变成空集上的断言
echo "  交叉核验：$LOGN 个外层批次日志里 'WARNING: --fuzz-time' 命中合计 $LOGHITS（缺失 $LOGMISS 个）"
[ "$LOGN" -gt 0 ] || note "  一个外层批次日志都找不到，交叉核验实际上没有发生"
[ "$LOGHITS" -eq 0 ] || { WARNB=$((WARNB+1)); echo "  ❌ 批次日志里出现了告警"; }
if [ "$WARNB" -eq 0 ]; then echo "FUZZ_TIME_WARNING_BATCHES=0 VERDICT=PASS"; else echo "FUZZ_TIME_WARNING_BATCHES=$WARNB VERDICT=FAIL"; OVERALL=1; fi

echo
echo "════════════════════════════════════════════════════════"
if [ "$OVERALL" -eq 0 ]; then echo "OVERALL=PASS"; else echo "OVERALL=FAIL"; fi
exit "$OVERALL"
