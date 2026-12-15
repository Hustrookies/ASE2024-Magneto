#!/usr/bin/env bash
# 中期检查 demo：一条命令复现 validator 案例的 off vs full 对照。
#
# 对应 SPEC2.md §4 B5 验收第 2 条与上游计划 D7-c：「一条命令复现 validator 案例
# off vs full 对照，脚本 ≤5 min 跑完，附预期输出片段供现场演示或录屏」。
#
# 用法：
#   set -a && . /root/.magneto/gpt.env && set +a      # 凭证只从环境读，脚本内不含密钥
#   bash scripts/demo_midterm.sh                       # 真跑，约 3—5 分钟
#   bash scripts/demo_midterm.sh --dry-run             # 只做前置检查并打印将执行的命令
#
# 选项：
#   --project PATH    客户端工程（默认 Evaluation_Data/client-apps/commons-validator）
#   --cve CVE         漏洞名（默认 CVE-2019-10086）
#   --jar PATH        冻结 jar（默认 runs/b4-feedback/frozen-current.jar）
#   --jar-sha SHA     期望的 jar sha256（默认 B4 全批唯一的那份，见下）
#   --fuzz-time MS    每步 fuzz 预算（默认 60000，与全月所有批次一致）
#   --chains N        fuzz 的链数（默认 1；链数直接决定耗时，演示只跑 1 条）
#   --budget SEC      demo 总时长预算（默认 300 = 5 min，超出则 VERDICT=FAIL 且退出 1）
#   --workdir DIR     产物目录（默认 runs/demo-midterm，跑完即删）
#   --keep            跑完保留产物（默认调 clean_run_dir.sh 后整目录删除）
#   --dry-run         前置检查照跑、命令照打印，但不启动 JVM
#   --render-table D  只对已有产物目录 D 打印对照表（不需凭证、不跑 JVM）
#   --runner PATH     替代 run_projection_experiment.sh 的命令（测试/调试用；
#                     让主路径的「渲染失败 / 超预算 / 单臂失败」三条分支能在 1 秒内被测到，
#                     否则每条都要真跑一次 JVM 并真调 LLM）
#   -h | --help
#
# 为什么这些默认值是这些：
#
# - **案例**：`commons-validator__CVE-2019-10086` 在 `dataset/dataset_v1.csv` 里是
#   `build_status=ok` / `chain_stability=stable`，属「合格但未被选中」的 44 对之一。
#   选它是因为阶段 A 已实测过它的对照可见性：断点率 71%、LLM 请求 4.20 → 3.40（−19%）、
#   透传步骤 2000 ms → 20 ms。上游计划 D7-c 点名的就是「validator 案例」。
# - **jar**：用 B4 的冻结副本而不是 `target/` 下的构建产物，也不重新 `mvn package`。
#   Maven 会原地覆盖 `target/magneto-engine-1.0.jar`，11 月与 12 月都因此吃过
#   「跨夜批次被开发动作静默换了 jar」的亏。脚本会校验 sha256，不符就拒跑。
# - **绝对路径**：`--project` / `--out` / `--jar` 一律转成绝对路径再传给运行脚本。
#   12/16 实测：传相对路径时 JVM 报 `the input project directory must be exist`，
#   因为运行脚本把 JVM 的 cwd 设成了 rep 目录，相对路径因此指向别处。
# - **计时自检**：「≤5 min」是硬验收标准，但单次耗时受断点步骤是否烧满预算支配
#   （阶段 A 实测 validator 有个别断点步骤独占总时长 80%），方差极大。靠人掐表等于
#   每次演示都赌一次，所以脚本自己计时并打印 VERDICT。
# - **不写 tmpfs**：产物一律落在仓库内的 `runs/` 下。本机 tmpfs 只有 1.8 GB 且占用
#   计入内存，12/15 曾因它写满导致整条 shell 工具链失效。
#
# 退出码：0 = 两臂都跑完且在预算内；1 = 某臂失败或超预算；2 = 参数错误；3 = 前置检查不通过。

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNNER="$REPO_ROOT/scripts/run_projection_experiment.sh"
CLEANER="$REPO_ROOT/scripts/clean_run_dir.sh"

# B4 全批 30 rep 的唯一 jar sha256（experiments/dec-feedback/MANIFEST 的 jar_sha256）
DEFAULT_JAR_SHA="fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99"

PROJECT="Evaluation_Data/client-apps/commons-validator"
CVE="CVE-2019-10086"
JAR="runs/b4-feedback/frozen-current.jar"
JAR_SHA="$DEFAULT_JAR_SHA"
FUZZ_TIME=60000
CHAINS=1
BUDGET=300
WORKDIR="runs/demo-midterm"
KEEP=0
DRY_RUN=0
RENDER_TABLE=""
RUNNER_OVERRIDE=""
RUN_FAILED=0

die()  { local msg="$1" rc="${2:-3}"; echo "ERROR: $msg" >&2; exit "$rc"; }
usage() {
  # 打到「第一行不是注释」为止，而不是写死行号范围：原来写的是 `sed -n '2,40p'`，
  # 而文件头注释已经长到 L47，于是 --help **永远看不到退出码表**（0/1/2/3）——
  # 那恰好是现场演示失败时最需要的一段。写死范围的帮助文本会随注释增长静默截断。
  awk 'NR>=2 && /^#/ {sub(/^# ?/, ""); print; next} NR>=2 {exit}' "${BASH_SOURCE[0]}"
  exit "${1:-0}"
}
need_val() { [ -n "${2:-}" ] || die "$1 需要一个值" 2; }
# 正整数校验：$1 值 $2 选项名
need_posint() {
  case "$1" in
    ''|*[!0-9]*) die "$2 需要正整数，收到: '$1'" 2 ;;
  esac
  [ "$1" -ge 1 ] || die "$2 需要 ≥1，收到: $1" 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --project)   need_val "$1" "${2-}"; PROJECT="$2"; shift 2 ;;
    --cve)       need_val "$1" "${2-}"; CVE="$2"; shift 2 ;;
    --jar)       need_val "$1" "${2-}"; JAR="$2"; shift 2 ;;
    --jar-sha)   need_val "$1" "${2-}"; JAR_SHA="$2"; shift 2 ;;
    --fuzz-time) need_val "$1" "${2-}"; FUZZ_TIME="$2"; shift 2 ;;
    --chains)    need_val "$1" "${2-}"; CHAINS="$2"; shift 2 ;;
    --budget)    need_val "$1" "${2-}"; BUDGET="$2"; shift 2 ;;
    --workdir)   need_val "$1" "${2-}"; WORKDIR="$2"; shift 2 ;;
    --keep)      KEEP=1; shift ;;
    --dry-run)   DRY_RUN=1; shift ;;
    --render-table) need_val "$1" "${2-}"; RENDER_TABLE="$2"; shift 2 ;;
    --runner)    need_val "$1" "${2-}"; RUNNER_OVERRIDE="$2"; shift 2 ;;
    -h|--help)   usage 0 ;;
    *)           die "未知选项: $1（--help 看用法）" 2 ;;
  esac
done

need_posint "$FUZZ_TIME" "--fuzz-time"
need_posint "$CHAINS"    "--chains"
need_posint "$BUDGET"    "--budget"

# ── 对照表渲染 ──────────────────────────────────────────────────────────
# 数字一律取自 summary.json 的 per_rep[0]，**不是** steps.csv 的行求和。
# 为什么这条要写死：steps.csv 混了两种行——`projection-jsonl`（逐步埋点，只有 full 臂
# 才产生）与 `report-json`（链级汇总，两臂都有）。对它按列求和会得到一张 off 臂全 0、
# 两臂 LLM 请求数都是 0 的表，看起来跑完了、其实什么都没测到。而 per_rep[0].llm_calls
# 由聚合器直接取自 output/llm-calls.txt，是全月所有报告共用的那个权威口径。
# off 臂不做投影，投影类指标一律显示「—」而不是 0：0 会被读成「off 臂找到 0 个断点」，
# 那是一个不存在的测量结果。
render_table() {  # $1 = workdir
  python3 - "$1" <<'PY'
import json, os, sys

wd = sys.argv[1]
NA = "—"

def die(msg):
    sys.stderr.write("demo: %s\n" % msg)
    raise SystemExit(3)

def load_summary(arm):
    p = os.path.join(wd, arm, "summary.json")
    if not os.path.exists(p):
        die("找不到 %s —— 该臂没跑完？对照需要两臂各自的 summary.json" % p)
    try:
        with open(p, encoding="utf-8") as fh:
            j = json.load(fh)
    except ValueError as exc:
        die("%s 解析失败: %s" % (p, exc))
    per = j.get("per_rep") or []
    if not per:
        die("%s 的 per_rep 为空 —— 没有任何成功的 rep，无从对照" % p)
    return per[0]

def load_report(arm):
    p = os.path.join(wd, arm, "rep1", "output", "report.json")
    if not os.path.exists(p):
        return {}
    try:
        with open(p, encoding="utf-8") as fh:
            return json.load(fh)
    except ValueError:
        return {}

def secs(ms):
    return NA if ms is None else "%.1f" % (float(ms) / 1000.0)

off, full = load_summary("off"), load_summary("full")
roff, rfull = load_report("off"), load_report("full")

def chains(r):
    fl = r.get("fuzzChainList") or []
    return len(fl) if fl else None

def chain_len(r):
    fl = r.get("fuzzChainList") or []
    if not fl:
        return None
    return len(fl[0].get("methodCallList") or [])

def val(x):
    return NA if x is None else str(x)

ROWS = [
    ("fuzz 的链数",            val(chains(roff)), val(chains(rfull)),      "report.json fuzzChainList"),
    ("该链的方法数",           val(chain_len(roff)), val(chain_len(rfull)), "report.json methodCallList"),
    ("投影分析的步骤总数",     NA,                val(full.get("projection_steps")),      "summary.json per_rep（仅 full 臂做投影）"),
    ("  其中断点步骤",         NA,                val(full.get("projection_breakpoints")), "summary.json per_rep"),
    ("本次实跑的埋点步骤",     NA,                val(full.get("instrumented_steps")),     "summary.json per_rep"),
    ("LLM 真实请求数",         val(off.get("llm_calls")), val(full.get("llm_calls")),      "output/llm-calls.txt → summary.json per_rep"),
    ("静态分析耗时 (s)",       secs(off.get("analysis_time_ms")), secs(full.get("analysis_time_ms")), "summary.json per_rep.analysis_time_ms"),
    ("fuzz 阶段耗时 (s)",      secs(off.get("fuzz_time_ms")),     secs(full.get("fuzz_time_ms")),     "summary.json per_rep.fuzz_time_ms（report.json 顶层 fuzzTime）"),
    ("总耗时 (s)",             secs(off.get("total_time_ms")),    secs(full.get("total_time_ms")),    "summary.json per_rep.total_time_ms"),
    ("最深成功步",             val(off.get("total_success_step")), val(full.get("total_success_step")), "summary.json per_rep.total_success_step"),
]

# 按**显示宽度**对齐，不是按码位数：中日韩字符与全角括号在等宽字体里占两列，
# str.ljust 只数码位，直接用会让整张表错位——而这张表是要贴进中期检查幻灯片的。
import unicodedata

def dw(text):
    return sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in text)

def pad(text, width):
    return text + " " * max(0, width - dw(text))

w0 = max([dw(r[0]) for r in ROWS] + [dw("指标")]) + 2
w1 = max([dw(r[1]) for r in ROWS] + [dw("off（原版）")]) + 3
w2 = max([dw(r[2]) for r in ROWS] + [dw("full（约束投影）")]) + 3
print(pad("指标", w0) + pad("off（原版）", w1) + pad("full（约束投影）", w2) + "来源")
print("-" * (w0 + w1 + w2 + 24))
for name, a, b, src in ROWS:
    print(pad(name, w0) + pad(a, w1) + pad(b, w2) + src)

hist = full.get("kind_histogram") or {}
if hist:
    print()
    print("投影分类直方图（full 臂，全部 puring 链的 %d 个步骤）：" % (full.get("projection_steps") or 0))
    for k in ("PASSTHROUGH", "SIMPLE_DERIVATION", "CONDITIONAL_SELECT", "COMPLEX_CONSTRUCTION", "UNKNOWN"):
        if k in hist:
            print("  %s %d" % (pad(k, 22), hist[k]))
    for k, v in sorted(hist.items()):
        if k not in ("PASSTHROUGH", "SIMPLE_DERIVATION", "CONDITIONAL_SELECT",
                     "COMPLEX_CONSTRUCTION", "UNKNOWN"):
            print("  %s %d" % (pad(k, 22), v))

print()
lo, lf = off.get("llm_calls"), full.get("llm_calls")
if isinstance(lo, int) and isinstance(lf, int) and lo > 0:
    if lf < lo:
        print("→ LLM 真实请求 %d → %d（少 %d 次，−%.0f%%）。这一项是**机制性**的：被投影判为可跳过的"
              % (lo, lf, lo - lf, 100.0 * (lo - lf) / lo))
        print("  步骤，其种子由投影约束直接实例化、根本不进变异循环，因此与随机性无关，重复运行间稳定。")
    elif lf == lo:
        print("→ 两臂 LLM 真实请求数相同（%d）。⚠️ 本次运行没体现出跳过收益；先看断点步骤数与实跑链的步数，"
              "别把「这条链恰好没有可跳过的步骤」当成机制失效。" % lo)
    else:
        print("→ ⚠️ full 臂的 LLM 请求数（%d）高于 off 臂（%d）。阶段 A 在 QLExpress 上见过同一现象，"
              "根因是两臂抽到了不同的链。如实说明，不要掩盖。" % (lf, lo))

so, sf = off.get("total_success_step"), full.get("total_success_step")
if isinstance(so, int) and isinstance(sf, int):
    if sf == so:
        print("→ 最深成功步 %d → %d：**持平**。省掉 LLM 请求的同时没有牺牲走到的深度——这是单次 demo" % (so, sf))
        print("  能负责的那一半主张；深度是否真能增加，得由 B3/B4 的批次数据回答。单次运行、全仓无 RNG")
        print("  播种，这张表答不了那一半。")
    elif sf > so:
        print("→ 最深成功步 %d → %d：本次 full 臂走得更深。⚠️ 单次运行、无播种，这个差异不能当成效应，"
              "只能当成一次观察。" % (so, sf))
    else:
        print("→ ⚠️ 最深成功步 %d → %d：本次 full 臂反而更浅。单次运行、无播种，如实报告。" % (so, sf))

to, tf = off.get("total_time_ms"), full.get("total_time_ms")
if isinstance(to, (int, float)) and isinstance(tf, (int, float)) and to > 0:
    print("→ 总耗时 %.1f s → %.1f s（%+.0f%%）。⚠️ 表中三项耗时（静态分析 / fuzz 阶段 / 总耗时）都是"
          % (to / 1000.0, tf / 1000.0, 100.0 * (tf - to) / to))
    print("  **单次运行**读数：全仓无 RNG 播种（RandomUtil / InputGenerator 都是裸 new Random()），")
    print("  方差大于效应——12/16 同一配置连跑两次，这一项从 −21% 翻到了 +20%。耗时的权威口径是")
    print("  B3 的 300 轮批次（experiments/dec-deep/RESULTS.md），不是这张表。演示时请把这句一起念出来。")
PY
}

# --render-table 是对既有产物的纯后处理：不需要凭证、不需要 jar、不跑 JVM，
# 因此在前置检查**之前**分派。否则演示现场拿不到 token 就连已有的结果都放不出来。
if [ -n "$RENDER_TABLE" ]; then
  [ -d "$RENDER_TABLE" ] || die "--render-table 的目录不存在: $RENDER_TABLE" 2
  render_table "$RENDER_TABLE"
  exit $?
fi

# ── 前置检查（顺序即优先级：缺任何一项都在打印 CMD= 之前退出，
#    这样「没跑起来」永远不会长得像「跑完了但两臂都是 0」）────────────────
if [ -z "${MAGNETO_GPT_TOKEN:-}" ]; then
  die "MAGNETO_GPT_TOKEN 未设置。demo 要真调 LLM，没有凭证就跑不出对照。
       请先执行： set -a && . /root/.magneto/gpt.env && set +a" 3
fi
if [ -n "$RUNNER_OVERRIDE" ]; then RUNNER="$RUNNER_OVERRIDE"; fi
[ -f "$RUNNER" ]  || die "找不到运行脚本 $RUNNER" 3
[ -f "$CLEANER" ] || die "找不到清理脚本 $CLEANER" 3
[ -f "$JAR" ]     || die "找不到 jar: $JAR（demo 用 B4 的冻结副本，不重新构建；
       若确实没有，先确认 runs/b4-feedback/ 是否被清理过）" 3

ACTUAL_SHA=$(sha256sum "$JAR" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$JAR_SHA" ]; then
  die "jar sha256 不符 —— 拒绝跑。
       期望: $JAR_SHA
       实测: $ACTUAL_SHA
       路径: $JAR
       全月的结论都建立在「同一份冻结 jar」上；sha 变了意味着有人重建过它，
       这时跑出来的对照无法与任何已记录的数字比较。确要用别的 jar 就显式传 --jar-sha。" 3
fi

# 批次窗口与开发窗口互斥（上游计划 §0.6）：demo 会跑 JVM 抢 2 核 / 3 GB，
# 与在跑的批次争资源会让两边的数字都不可用。
if ps -eo args 2>/dev/null | grep -q '[b]atch_runner\.sh'; then
  die "检测到 batch_runner.sh 在跑。批次窗口与开发窗口互斥，请等批次结束再演示。" 3
fi

AVAIL_KB=$(df -Pk "$REPO_ROOT" | awk 'NR==2{print $4}')
if [ "${AVAIL_KB:-0}" -lt 2097152 ]; then
  die "磁盘可用空间不足 2 GB（实得 $((AVAIL_KB / 1024)) MB）。单臂产物约 63 MB，
       但静态分析的中间产物会临时膨胀；先跑 scripts/clean_run_dir.sh 清理。" 3
fi

# 转绝对路径（理由见文件头）
abspath() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *)  printf '%s/%s' "$REPO_ROOT" "$1" ;;
  esac
}
PROJECT_ABS="$(abspath "$PROJECT")"
JAR_ABS="$(abspath "$JAR")"
WORKDIR_ABS="$(abspath "$WORKDIR")"

[ -d "$PROJECT_ABS" ] || die "客户端工程目录不存在: $PROJECT_ABS" 3

# ── groundtruth 复原 ────────────────────────────────────────────────────
# 跑批会就地改写版本控制内的 Magneto/groundtruth/<vuln>/pom.xml（12 月实测改过 4 个）。
# 只复原 pom.xml —— 那是工具的已知副作用；其它任何改动只**警告不动手**，
# 因为它可能是人正在编辑的东西。
restore_groundtruth() {
  local dirty poms
  dirty=$(git -C "$REPO_ROOT" status --short Magneto/groundtruth 2>/dev/null)
  [ -z "$dirty" ] && return 0
  echo
  echo "⚠️  运行改写了版本控制内的 groundtruth："
  echo "$dirty" | sed 's/^/     /'
  poms=$(printf '%s\n' "$dirty" | awk '{print $2}' | grep 'pom\.xml$' | tr '\n' ' ')
  if [ -n "${poms// /}" ]; then
    echo "   → 复原其中的 pom.xml（工具已知副作用，B2—B4 每批跑完都这么做）："
    # shellcheck disable=SC2086
    git -C "$REPO_ROOT" checkout -- $poms 2>/dev/null
    echo "   → 已执行 git checkout -- 复原 pom.xml"
  fi
  local n_all n_pom
  n_all=$(printf '%s\n' "$dirty" | grep -c . || true)
  n_pom=$(printf '%s\n' "$poms" | tr ' ' '\n' | grep -c . || true)
  if [ "${n_all:-0}" -gt "${n_pom:-0}" ]; then
    echo "   ⚠️  另有 $((n_all - n_pom)) 个非 pom.xml 的改动，**未触碰**——那可能是你自己在改，请人工确认。"
  fi
}

cleanup() {
  local rc=$?
  # dry-run 不许改仓库：它只是打印计划，没有跑过任何东西，也就没有副作用要复原。
  if [ "$DRY_RUN" -eq 1 ]; then return $rc; fi
  restore_groundtruth
  if [ "$RUN_FAILED" -eq 1 ]; then
    # 失败时**必须**留下证据：脚本在失败分支里让读者去看 <workdir>/<arm>.console.log，
    # 而 EXIT trap 若照常规把 workdir 整个删掉，被指向的那份日志就由同一次执行销毁了——
    # 现场只剩 stdout 上 tail -15 的残片。
    echo
    echo "⚠️  本次运行失败，**保留**产物目录以便排查：$WORKDIR_ABS"
    echo "    排查完请手动清理：bash scripts/clean_run_dir.sh '$WORKDIR_ABS' && rm -rf '$WORKDIR_ABS'"
    return $rc
  fi
  if [ "$KEEP" -eq 1 ]; then
    echo
    echo "--keep：产物保留在 $WORKDIR_ABS（约 $(du -sh "$WORKDIR_ABS" 2>/dev/null | cut -f1)）"
  else
    echo
    echo "跑后即删：clean_run_dir.sh 压缩日志并删 .dummy，然后整目录删除"
    bash "$CLEANER" "$WORKDIR_ABS" >/dev/null 2>&1
    rm -rf "$WORKDIR_ABS"
    echo "已删除 $WORKDIR_ABS"
  fi
  return $rc
}
trap cleanup EXIT

# ── 将要执行 / 实际执行的两条命令 ────────────────────────────────────────
cmd_for() {  # $1 = off|full
  printf 'bash %s --project %s --cve %s --mode %s --out %s --reps 1 --first-rep 1 --fuzz-time %s --chains %s --retry 1 --jar %s' \
    "$RUNNER" "$PROJECT_ABS" "$CVE" "$1" "$WORKDIR_ABS" "$FUZZ_TIME" "$CHAINS" "$JAR_ABS"
}

echo "════════════════════════════════════════════════════════════"
echo " 中期检查 demo：约束投影 off vs full"
echo "════════════════════════════════════════════════════════════"
echo " 案例      : $(basename "$PROJECT_ABS") / $CVE"
echo " jar       : $JAR_ABS"
echo " jar sha256: $ACTUAL_SHA"
echo " fuzz 预算 : ${FUZZ_TIME} ms/步 × ${CHAINS} 条链"
echo " 产物目录  : $WORKDIR_ABS"
echo " 时长预算  : ${BUDGET} s"
echo
echo " 前置检查：凭证 ✓  jar sha ✓  无批次在跑 ✓  磁盘可用 $((AVAIL_KB / 1024)) MB ✓"
echo
echo " 将要执行（off 在前——先有基线，对照才有方向）："
echo "CMD=$(cmd_for off)"
echo "CMD=$(cmd_for full)"
echo
echo " 收尾：调 clean_run_dir.sh 压缩并删 .dummy，再删整个产物目录；"
echo "       若运行改写了 Magneto/groundtruth 下的 pom.xml，用 git checkout -- 复原。"
if [ "$KEEP" -eq 1 ]; then
  echo "       --keep 已指定：产物将保留，不删除。"
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo
  echo "── dry-run：不启动 JVM，不产生 rep 产物 ──"
  echo " 真实运行时的收尾三行格式为："
  echo "   ELAPSED=<秒>s   BUDGET=<秒>s   VERDICT=PASS|FAIL"
  echo " 以及一张 off/full 并排对照表（链数、断点步骤数、LLM 请求数、success_step、耗时）。"
  echo
  echo "ELAPSED=0s"
  echo "BUDGET=${BUDGET}s"
  echo "VERDICT=DRY_RUN"
  exit 0
fi

# ── 真跑 ────────────────────────────────────────────────────────────────
rm -rf "$WORKDIR_ABS"
mkdir -p "$WORKDIR_ABS"
START=$(date +%s)
FAILED_ARM=""
for arm in off full; do
  echo
  echo "━━━ [$arm] 开始 $(date +%H:%M:%S) ━━━"
  t0=$(date +%s)
  if ! eval "$(cmd_for "$arm")" >"$WORKDIR_ABS/$arm.console.log" 2>&1; then
    FAILED_ARM="$arm"
    RUN_FAILED=1
    echo "[$arm] 失败，末尾输出："
    tail -15 "$WORKDIR_ABS/$arm.console.log" | sed 's/^/    /'
    break
  fi
  echo "[$arm] 完成，耗时 $(( $(date +%s) - t0 )) s"
done
ELAPSED=$(( $(date +%s) - START ))

if [ -n "$FAILED_ARM" ]; then
  echo
  echo "ELAPSED=${ELAPSED}s"
  echo "BUDGET=${BUDGET}s"
  echo "VERDICT=FAIL"
  echo "（$FAILED_ARM 臂非零退出，对照不完整；详见 $WORKDIR_ABS/$FAILED_ARM.console.log）"
  exit 1
fi

# ── 对照表 ──────────────────────────────────────────────────────────────
echo
echo "════════════════════════════════════════════════════════════"
echo " off vs full 对照（同一份冻结 jar、同一案例、同一预算）"
echo "════════════════════════════════════════════════════════════"
# ⚠️ 必须接住退出码：render_table 内部的 python 用 SystemExit(3) 报错（summary.json 缺失 /
#    JSON 解析失败 / per_rep 为空），而本脚本是 `set -uo pipefail` **没有 -e**，
#    不接的话 3 会被吞掉，接着照样打印 VERDICT=PASS 并 exit 0——
#    那就是「聚合器坏了却宣称演示成功」，与凭证缺失时那张空表是同一种事故。
if ! render_table "$WORKDIR_ABS"; then
  echo
  echo "ELAPSED=${ELAPSED}s"
  echo "BUDGET=${BUDGET}s"
  echo "VERDICT=FAIL"
  echo "（两臂都跑完了，但对照表渲染失败——产物不完整或聚合器出错。**不得**把这当成演示成功。）"
  exit 1
fi

echo
if [ "$ELAPSED" -le "$BUDGET" ]; then
  echo "ELAPSED=${ELAPSED}s"
  echo "BUDGET=${BUDGET}s"
  echo "VERDICT=PASS"
  exit 0
fi
echo "ELAPSED=${ELAPSED}s"
echo "BUDGET=${BUDGET}s"
echo "VERDICT=FAIL"
echo "（超出 ${BUDGET} s 的验收上限。断点步骤是否烧满 fuzz 预算决定了这个方差；"
echo " 可用 --fuzz-time 降到 40000 重跑，但那样会触发运行脚本自己的短预算告警，"
echo " 必须在演示时一并说明：告警针对的是统计判别力，demo 不做统计声称。）"
exit 1
