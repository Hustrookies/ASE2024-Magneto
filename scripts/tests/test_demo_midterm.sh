#!/usr/bin/env bash
# B5 / Task 2 验收测试：scripts/demo_midterm.sh。
#
# 对应 SPEC2.md §4 B5 验收第 2 条：「一条命令复现 validator 案例 off vs full 对照，
# ≤5 min 跑完，附预期输出片段」。
#
# 本测试**不真跑** fuzz（那要 4—5 分钟且花 LLM 钱）。它测的是 `--dry-run`：
# dry-run 把所有前置检查真跑一遍（凭证、jar sha、批次互斥、磁盘），然后打印将要执行的
# 命令而不启动 JVM。真实计时只在非 dry-run 下发生，由计划 Task 2 Step 5 的一次真跑覆盖。
#
# 三条 Review Focus 在这里落地：
#   ① 没有凭证时必须**失败得响亮**——否则中期检查现场会展示一张两臂全 0 的空对照表，
#      而没人知道为什么（T-D7）。
#   ② 「≤5 min」必须由脚本自己发现，不能靠人掐表（T-D9 + 脚本的 VERDICT 行）。
#   ③ 密钥与 endpoint 一律不得落进脚本（T-D12）。
#
# 用法：scripts/tests/test_demo_midterm.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
D="$REPO_ROOT/scripts/demo_midterm.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 [$3] 实得 [$2]）"; fi; }
# has <文件> <ERE 模式> <说明> —— 文件必须存在且命中
has()    { if [ -s "$1" ] && grep -qE -- "$2" "$1"; then ok "$3"; else bad "$3"; fi; }
# absent <文件> <ERE 模式> <说明> —— 不得命中；空文件算通过（与 has 相反的空值语义）
absent() { if grep -qE -- "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
# hasin <ERE 模式> <说明> <字符串> —— 在字符串里找
hasin()  { if printf '%s' "$3" | grep -qE -- "$1"; then ok "$2"; else bad "$2"; fi; }
absentin(){ if printf '%s' "$3" | grep -qE -- "$1"; then bad "$2"; else ok "$2"; fi; }

# dry-run 需要一个非空的 MAGNETO_GPT_TOKEN（脚本只检查非空、不调 API），
# 这样测试就不依赖开发者有没有 source /root/.magneto/gpt.env。
export MAGNETO_GPT_TOKEN="dummy-token-for-dry-run"
export MAGNETO_GPT_ENDPOINT="http://127.0.0.1:1/unused"
export MAGNETO_GPT_MODEL="unused-model"

# 假 jar：dry-run 会校验 sha256，所以给它一个真能算出 sha 的小文件，并把期望值设成
# 它自己的 sha —— 这样测的是「校验逻辑通」，不是「真 jar 在不在」（后者由 T-D13 静态查）。
FAKE_JAR="$WORK/fake.jar"
printf 'not a real jar' > "$FAKE_JAR"
FAKE_SHA=$(sha256sum "$FAKE_JAR" | awk '{print $1}')

echo "== 前置 =="
# 被测脚本不存在时必须**前置失败退出**：否则后面所有 grep/dry-run 断言都会因为
# 「命令不存在」而以各种方式空过（B4 有 3 次这种事故）。
if [ ! -f "$D" ]; then
  bad "demo_midterm.sh 已入库（$D 不存在，后续断言无从判定）"
  echo; echo "通过 $PASS / 失败 $FAIL"; exit 1
fi
ok "demo_midterm.sh 已入库"
if [ -x "$D" ]; then ok "demo_midterm.sh 可执行"; else bad "demo_midterm.sh 可执行"; fi

# 所有 dry-run 一律用假 jar + 假 workdir，避免碰真产物
run_dry() { bash "$D" --dry-run --jar "$FAKE_JAR" --jar-sha "$FAKE_SHA" \
                     --workdir "$WORK/wd" "$@" >"$WORK/out" 2>"$WORK/err"; echo $?; }

echo "== T-D2: --help =="
RC=$(bash "$D" --help >"$WORK/h" 2>&1; echo $?)
check "--help 退出码 0" "$RC" "0"
for opt in project cve jar jar-sha fuzz-time chains budget workdir keep dry-run render-table; do
  if grep -q -- "--$opt" "$WORK/h" 2>/dev/null; then ok "--help 列出 --$opt"; else bad "--help 列出 --$opt"; fi
done

echo "== T-D3: dry-run 打印的两条命令，off 在前 =="
RC=$(run_dry); check "dry-run 退出码 0" "$RC" "0"
has "$WORK/out" 'run_projection_experiment\.sh' "dry-run 点名了它要调的运行脚本"
NOFF=$(grep -c 'CMD=.*--mode off' "$WORK/out" 2>/dev/null || true)
NFULL=$(grep -c 'CMD=.*--mode full' "$WORK/out" 2>/dev/null || true)
check "恰好一条 off 臂命令" "${NOFF:-0}" "1"
check "恰好一条 full 臂命令" "${NFULL:-0}" "1"
OFFLINE=$(grep -n 'CMD=.*--mode off' "$WORK/out" 2>/dev/null | head -1 | cut -d: -f1)
FULLLINE=$(grep -n 'CMD=.*--mode full' "$WORK/out" 2>/dev/null | head -1 | cut -d: -f1)
if [ -n "${OFFLINE:-}" ] && [ -n "${FULLLINE:-}" ] && [ "$OFFLINE" -lt "$FULLLINE" ]; then
  ok "off 臂排在 full 臂之前（先跑基线，现场演示时对照才有方向）"
else
  bad "off 臂排在 full 臂之前（off=$OFFLINE full=$FULLLINE）"
fi

echo "== T-D4/T-D5: 两臂命令的内容 =="
for arm in off full; do
  L=$(grep "CMD=.*--mode $arm" "$WORK/out" 2>/dev/null | head -1)
  if [ -z "$L" ]; then bad "$arm 臂命令行存在"; continue; fi
  ok "$arm 臂命令行存在"
  hasin '--chains 1'    "$arm 臂含 --chains 1"    "$L"
  hasin '--reps 1'      "$arm 臂含 --reps 1"      "$L"
  hasin '--first-rep 1' "$arm 臂含 --first-rep 1" "$L"
  # 绝对路径：12/16 探针实测，相对路径会让 JVM 报 "the input project directory must be
  # exist"，因为 JVM 的 cwd 是 rep 目录而不是仓库根。
  hasin '--project /[^ ]*commons-validator' "$arm 臂的 --project 是绝对路径且指向 commons-validator" "$L"
  hasin '--out /'  "$arm 臂的 --out 是绝对路径"  "$L"
  hasin '--jar /'  "$arm 臂的 --jar 是绝对路径"  "$L"
  absentin 'MAGNETO_GPT_TOKEN=[^ ]' "$arm 臂命令行没有把凭证写进去" "$L"
done
has "$WORK/out" 'CVE-2019-10086' "默认漏洞是 CVE-2019-10086"

echo "== T-D6: --fuzz-time 默认值与覆盖 =="
has "$WORK/out" "--fuzz-time 60000" "默认 --fuzz-time 是 60000（全月口径，不触发短预算告警）"
RC=$(run_dry --fuzz-time 20000)
check "显式 --fuzz-time 20000 时退出码仍为 0" "$RC" "0"
has "$WORK/out" "--fuzz-time 20000" "显式传入后命令行随之改变"
absent "$WORK/out" "--fuzz-time 60000" "  且不再出现默认的 60000"

echo "== T-D7: 无凭证时失败得响亮（Review Focus ①）=="
RC=$(env -u MAGNETO_GPT_TOKEN bash "$D" --dry-run --jar "$FAKE_JAR" --jar-sha "$FAKE_SHA" \
        --workdir "$WORK/wd7" >"$WORK/o7" 2>"$WORK/e7"; echo $?)
if [ "$RC" -ne 0 ]; then ok "缺 MAGNETO_GPT_TOKEN → 非零退出（rc=$RC）"; else bad "缺 MAGNETO_GPT_TOKEN → 非零退出（实际 rc=0）"; fi
has "$WORK/e7" 'MAGNETO_GPT_TOKEN' "  且 stderr 点名 MAGNETO_GPT_TOKEN"
absent "$WORK/o7" 'VERDICT=PASS' "  且没有打印 VERDICT=PASS（不得让空对照看起来像成功）"
absent "$WORK/o7" 'CMD=' "  且没有打印任何将要执行的命令（前置检查就该拦住）"

echo "== T-D8: --budget 非法值 =="
for v in 0 abc -5; do
  RC=$(run_dry --budget "$v")
  check "--budget $v → 退出码 2" "$RC" "2"
  has "$WORK/err" "--budget" "  且 stderr 点名 --budget（值 $v）"
done

echo "== T-D9: 收尾三行格式（Review Focus ②）=="
RC=$(run_dry)
has "$WORK/out" 'ELAPSED=' "dry-run 输出含 ELAPSED="
has "$WORK/out" 'BUDGET='  "dry-run 输出含 BUDGET="
has "$WORK/out" 'VERDICT=' "dry-run 输出含 VERDICT="
has "$WORK/out" 'VERDICT=DRY_RUN' "dry-run 的判定是 DRY_RUN 而不是 PASS（没跑就不能宣称达标）"
has "$WORK/out" 'ELAPSED=0s'  "dry-run 的 ELAPSED 是 0"
has "$WORK/out" 'BUDGET=300s' "默认预算打印为 300s"

echo "== T-D10/T-D11: 跑后即删与 groundtruth 复原 =="
RC=$(run_dry)
has "$WORK/out" 'clean_run_dir\.sh' "dry-run 输出含 clean_run_dir.sh（默认跑后即删）"
has "$WORK/out" 'groundtruth'       "dry-run 输出含 groundtruth 复原步骤"
has "$WORK/out" 'git checkout'      "  且点名了复原手段 git checkout"
RC=$(run_dry --keep)
has "$WORK/out" 'keep' "--keep 时说明将保留产物"

echo "== T-D12: 密钥与 endpoint 不得落进脚本（Review Focus ③）=="
absent "$D" 'sk-[A-Za-z0-9]'                           "脚本不含 sk- 形式的密钥"
absent "$D" 'https?://[a-zA-Z0-9.-]+\.(com|cn|ai|io)'  "脚本不含真实 endpoint 主机名"
absent "$D" 'MAGNETO_GPT_TOKEN=[^ "$]'                 "脚本不含硬编码的 token 赋值"
has "$D" 'MAGNETO_GPT_TOKEN'                           "脚本确实检查了 MAGNETO_GPT_TOKEN（从环境读）"

echo "== T-D13: 默认 jar 是 B4 的冻结副本 =="
has "$D" 'runs/b4-feedback/frozen-current\.jar' "默认 jar 指向 B4 冻结副本"
has "$D" 'fd3dfa0f2076f5ecf9aae372d8c81d4f83984794e2ee47c23f5bd666d5e9de99' "默认期望 sha256 是全月唯一的那份"

echo "== T-D14: jar sha 不符必须拒跑 =="
RC=$(bash "$D" --dry-run --jar "$FAKE_JAR" \
       --jar-sha 0000000000000000000000000000000000000000000000000000000000000000 \
       --workdir "$WORK/wd14" >"$WORK/o14" 2>"$WORK/e14"; echo $?)
if [ "$RC" -ne 0 ]; then ok "jar sha 不符 → 非零退出（rc=$RC）"; else bad "jar sha 不符 → 非零退出（实际 rc=0）"; fi
has "$WORK/e14" 'sha256|jar' "  且 stderr 点名 jar/sha256"
has "$WORK/e14" "$FAKE_SHA"  "  且打印了实测 sha（便于定位是不是有人重建了 jar）"

echo "== T-D15: jar 文件缺失必须拒跑 =="
RC=$(bash "$D" --dry-run --jar "$WORK/nope.jar" --workdir "$WORK/wd15" \
       >"$WORK/o15" 2>"$WORK/e15"; echo $?)
if [ "$RC" -ne 0 ]; then ok "jar 不存在 → 非零退出（rc=$RC）"; else bad "jar 不存在 → 非零退出（实际 rc=0）"; fi
has "$WORK/e15" 'nope\.jar' "  且 stderr 点名缺失的路径"

echo "== T-D16: dry-run 不启动 JVM、不产生产物 =="
RC=$(run_dry --workdir "$WORK/wd16")
if [ -d "$WORK/wd16/off" ] || [ -d "$WORK/wd16/full" ]; then
  bad "dry-run 不应创建 rep 产物目录"
else
  ok "dry-run 未创建 rep 产物目录"
fi

echo "== T-D17: 不写 /tmp（1.8 GB tmpfs，12/15 曾因写满导致 Bash 整体失效）=="
absent "$D" '/tmp/' "脚本不往 /tmp 写任何东西"

echo "== T-D18: 批次互斥守卫 =="
has "$D" 'batch_runner' "脚本检查了是否有 batch_runner 在跑（批次窗口与开发窗口互斥）"

echo "== T-D19: 对照表读的是 summary.json 的 per_rep，不是 steps.csv 的行求和 =="
# 为什么单独测：第一版实现把 steps.csv 的所有行求和，而 steps.csv 混了两种行
# （projection-jsonl 逐步埋点 + report-json 链级汇总），且 off 臂根本不产生逐步埋点。
# 结果是「两臂 LLM 请求数都是 0、耗时都是 0」——一张看起来跑完了、其实什么都没测到的表。
# 真正的权威源是 summary.json 的 per_rep[0].llm_calls（来自 output/llm-calls.txt）。
FX="$WORK/fx"
mkdir -p "$FX/off" "$FX/full"
cat > "$FX/off/summary.json" <<'JSON'
{"mode":"off","per_rep":[{"rep":1,"exit_status":0,"llm_calls":4,"llm_source":"llm-calls.txt (real API requests)",
"analysis_time_ms":49570,"fuzz_time_ms":16440,"total_time_ms":66114,"total_success_step":3}]}
JSON
cat > "$FX/full/summary.json" <<'JSON'
{"mode":"full","per_rep":[{"rep":1,"exit_status":0,"llm_calls":1,"llm_source":"llm-calls.txt (real API requests)",
"instrumented_steps":2,"projection_steps":28,"projection_breakpoints":20,
"kind_histogram":{"PASSTHROUGH":1,"SIMPLE_DERIVATION":7,"UNKNOWN":14,"COMPLEX_CONSTRUCTION":6},
"analysis_time_ms":41483,"fuzz_time_ms":10707,"total_time_ms":52556,"total_success_step":3}]}
JSON
# steps.csv 里故意放**矛盾**的行：若实现仍在对它求和，下面的断言就会抓到
for a in off full; do
  cat > "$FX/$a/steps.csv" <<'CSV'
mode,rep,source,chain_id,vul_name,step,kind,breakpoint,fuzz_skipped,trial_result,upgraded,step_time_ms,llm_calls,complexity,branch,feedback_triggered,feedback_retries,feedback_category,chain_index,success_step_index,consume_time_ms,projection_kind,projection_fuzz_skipped,projection_upgraded,projection_llm_calls
off,1,report-json,,CVE-2019-10086,,,,,,,,,999,999,0,0,7,,,,
CSV
done
RC=$(bash "$D" --render-table "$FX" >"$WORK/tbl" 2>"$WORK/tblerr"; echo $?)
check "--render-table 退出码 0" "$RC" "0"
# ⚠️ 必须**按行取单元格**再断言。第一版写的是全文 grep '\b4\b'，而 `\b4\b` 会命中
#    耗时行 `16.4` 里的那个 4（`.` 是非词字符，词边界成立）——把两臂 llm_calls 改成 7 或 0，
#    该断言照样 PASS。这是本项目第 15 次「断言空过」，且发生在**专门为防空过而写的那条测试里**。
llm_row() { grep -E '^LLM 真实请求数' "$1" | head -1; }
# 取该行的第 2、3 个字段（off / full 两臂的值），按空白切
llm_cell() { llm_row "$1" | awk -v c="$2" '{n=0; for(i=1;i<=NF;i++){ if($i ~ /^[0-9—]+$/){n++; if(n==c){print $i; exit}} } }'; }
check "off 臂 LLM 单元格 == 4（来自 summary.json）" "$(llm_cell "$WORK/tbl" 1)" "4"
check "full 臂 LLM 单元格 == 1（来自 summary.json）" "$(llm_cell "$WORK/tbl" 2)" "1"
absent "$WORK/tbl" '999' "  且没有出现 steps.csv 里那个矛盾值 999（证明没有对 steps.csv 求和）"
has "$WORK/tbl" '49\.6|49570' "表里出现 off 臂静态分析耗时（49.6 s）"
has "$WORK/tbl" '16\.4|16440' "表里出现 off 臂 fuzz 耗时（16.4 s）"
has "$WORK/tbl" '66\.1|66114' "表里出现 off 臂总耗时（66.1 s）"
has "$WORK/tbl" '41\.5|41483' "表里出现 full 臂静态分析耗时（41.5 s）"
has "$WORK/tbl" '28'          "表里出现投影分析的步骤总数 28"
has "$WORK/tbl" '20'          "表里出现断点步骤数 20"
has "$WORK/tbl" 'PASSTHROUGH' "表里出现 kind 直方图"
has "$WORK/tbl" 'COMPLEX_CONSTRUCTION' "  且含 COMPLEX_CONSTRUCTION 一类"
# off 臂不做投影，投影类指标必须显示为「不适用」而不是 0——显示 0 会被读成
# 「off 臂找到 0 个断点」，那是个不存在的测量结果。
if grep -qE '—|不适用|n/a' "$WORK/tbl"; then
  ok "off 臂的投影类指标显示为不适用而不是 0"
else
  bad "off 臂的投影类指标显示为不适用而不是 0"
fi
has "$WORK/tbl" 'llm-calls\.txt|summary\.json' "表里点名了数字的来源（便于现场被追问时回答）"
# total_success_step 两臂都是 3 → 必须如实说「持平」，不得说成提升
has "$WORK/tbl" '持平|不变|相同' "total_success_step 相同时如实写「持平」"
absent "$WORK/tbl" '提升|优于|更好' "  且没有把持平写成提升"

echo "== T-D20: --render-table 缺目录 / 目录不完整 =="
RC=$(bash "$D" --render-table >"$WORK/o20" 2>"$WORK/e20"; echo $?)
check "--render-table 缺参数 → 退出码 2" "$RC" "2"
# ⚠️ 上一条会因「未知选项」也退出 2 而空过——必须同时断言报错文本认得这个选项
has "$WORK/e20" 'render-table' "  且 stderr 点名 --render-table（不是因为「未知选项」才退 2）"
absent "$WORK/e20" '未知选项' "  且不是被当成未知选项拒绝的"
mkdir -p "$WORK/empty"
RC=$(bash "$D" --render-table "$WORK/empty" >"$WORK/o20b" 2>"$WORK/e20b"; echo $?)
if [ "$RC" -ne 0 ]; then ok "summary.json 缺失 → 非零退出（rc=$RC）"; else bad "summary.json 缺失 → 非零退出（实际 rc=0）"; fi
has "$WORK/e20b" 'summary\.json' "  且 stderr 点名缺失的 summary.json"
# 渲染表格是对既有产物的纯后处理，不该要求凭证——否则演示现场拿不到 token 就什么都放不出来
RC=$(env -u MAGNETO_GPT_TOKEN bash "$D" --render-table "$FX" >"$WORK/o20c" 2>&1; echo $?)
check "--render-table 无需凭证也能跑（纯后处理）" "$RC" "0"

echo "== T-D21: 耗时读数必须自带「单次运行、方差大」的警示 =="
# 为什么这条是硬要求：12/16 同一配置连跑两次，LLM 请求数（1→0）与最深成功步（1→1）
# 两次都稳定，但**总耗时的方向翻转了**——第一次 66.1 s → 52.6 s（−21%），
# 第二次 56.7 s → 67.8 s（**+20%**）。单次运行、全仓无 RNG 播种，耗时方向的方差
# 大于效应本身。中期检查现场若只放一张「full 更快」的表，下一张就可能反过来说话。
# ⚠️ 断言必须**限定在耗时那一行**。第一版写的是全文 grep '单次|方差'，结果空过了：
# 「最深成功步」那行的说明里本来就有「单次 demo 回答不了」和「B3/B4 的批次数据」，
# 耗时行一个警示都没有也照样绿。这是本项目第 14 次「负向/宽松断言空过」同形态事故。
# 取「→ 总耗时」那一行**及其后 4 行**：警示是紧跟其后的续行，不在同一物理行上。
# 仍然不能放宽成全文 grep——「最深成功步」的说明在耗时行**之前**，取 -A4 不会带到它，
# 所以这三条断言不会被那段文字空过（第一版就是这么栽的）。
TL=$(grep -A4 -E '^→ 总耗时' "$WORK/tbl")
if [ -n "$TL" ]; then ok "找到了「→ 总耗时」及其后续说明"; else bad "找到了「→ 总耗时」及其后续说明"; fi
hasin '单次|方差'          "  耗时警示块含「单次运行/方差」" "$TL"
hasin 'B3|300 轮|批次'     "  耗时警示块把权威口径指向 B3 的批次数据" "$TL"
hasin '播种|RNG'            "  耗时警示块点明方差来源是全仓无 RNG 播种" "$TL"
TL2=$(grep -E '^→ 最深成功步' "$WORK/tbl" | head -1)
hasin '单次|播种|方差' "「最深成功步」那一行同样带单次运行警示" "$TL2"

echo "== T-D22: full 臂更慢时也必须如实报，且不得用方向性措辞 =="
FX2="$WORK/fx2"
mkdir -p "$FX2/off" "$FX2/full"
cat > "$FX2/off/summary.json" <<'JSON'
{"mode":"off","per_rep":[{"rep":1,"exit_status":0,"llm_calls":1,
"analysis_time_ms":44300,"fuzz_time_ms":12300,"total_time_ms":56700,"total_success_step":1}]}
JSON
cat > "$FX2/full/summary.json" <<'JSON'
{"mode":"full","per_rep":[{"rep":1,"exit_status":0,"llm_calls":0,"instrumented_steps":1,
"projection_steps":28,"projection_breakpoints":20,
"kind_histogram":{"PASSTHROUGH":1,"SIMPLE_DERIVATION":7,"UNKNOWN":14,"COMPLEX_CONSTRUCTION":6},
"analysis_time_ms":46200,"fuzz_time_ms":21200,"total_time_ms":67800,"total_success_step":1}]}
JSON
RC=$(bash "$D" --render-table "$FX2" >"$WORK/tbl2" 2>&1; echo $?)
check "更慢的那组也能渲染（退出码 0）" "$RC" "0"
has "$WORK/tbl2" '\+20%|67\.8' "如实打出 full 臂总耗时更高（+20% / 67.8 s）"
absent "$WORK/tbl2" '更快|提升|优于|更好|降低' "  且没有把这次运行说成 full 臂更快"
TLB=$(grep -A4 -E '^→ 总耗时' "$WORK/tbl2")
hasin '单次|方差' "  且耗时警示块同样带着单次运行警示" "$TLB"
has "$WORK/tbl2" '持平' "  最深成功步 1→1 仍如实写持平"

echo "== T-D23—T-D26: 主路径（用 --runner 注入桩，不启动 JVM）=="
# 为什么需要 --runner：主路径的「渲染失败 / 超预算 / 单臂失败」三条分支，用真 jar 各要 1—2 分钟
# 且要真调 LLM，测不起也测不稳。注入一个桩 runner 之后，这四条分支都能在 1 秒内跑到。
# 桩只做两件事：按 --mode 造出 <out>/<mode>/summary.json，然后以指定码退出。
mkstub() {  # $1=桩路径 $2=退出码 $3=写不写 summary（yes/no） $4=sleep 秒
  cat > "$1" <<STUB
#!/usr/bin/env bash
mode=""; out=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    --mode) mode="\$2"; shift 2 ;;
    --out)  out="\$2";  shift 2 ;;
    *) shift ;;
  esac
done
sleep ${4:-0}
mkdir -p "\$out/\$mode"
if [ "${3:-yes}" = "yes" ]; then
  cat > "\$out/\$mode/summary.json" <<'JS'
{"per_rep":[{"rep":1,"exit_status":0,"llm_calls":1,"analysis_time_ms":1000,"fuzz_time_ms":500,"total_time_ms":1500,"total_success_step":1}]}
JS
fi
exit ${2:-0}
STUB
  chmod +x "$1"
}

STUB_OK="$WORK/stub-ok.sh";     mkstub "$STUB_OK" 0 yes 0
STUB_NOSUM="$WORK/stub-nos.sh"; mkstub "$STUB_NOSUM" 0 no 0
STUB_FAIL="$WORK/stub-fail.sh"; mkstub "$STUB_FAIL" 1 yes 0
STUB_SLOW="$WORK/stub-slow.sh"; mkstub "$STUB_SLOW" 0 yes 2

# T-D23: 正常主路径 → 打出对照表 + VERDICT=PASS
RC=$(bash "$D" --runner "$STUB_OK" --workdir "$WORK/w23" --keep >"$WORK/o23" 2>&1; echo $?)
check "T-D23 桩 runner 正常时退出码 0" "$RC" "0"
has "$WORK/o23" 'VERDICT=PASS'      "T-D23 打印 VERDICT=PASS"
has "$WORK/o23" 'LLM 真实请求数'    "T-D23 真的渲染出了对照表"

# T-D24（Important 2）: runner 成功但没产出 summary.json → render_table 失败。
# 修复前：render_table 的退出码被丢弃，脚本照样打印 VERDICT=PASS 并 exit 0。
RC=$(bash "$D" --runner "$STUB_NOSUM" --workdir "$WORK/w24" --keep >"$WORK/o24" 2>&1; echo $?)
if [ "$RC" -ne 0 ]; then ok "T-D24 对照表渲染失败 → 非零退出（rc=$RC）"; else bad "T-D24 对照表渲染失败 → 非零退出（实际 rc=0）"; fi
absent "$WORK/o24" 'VERDICT=PASS' "T-D24 且**不得**打印 VERDICT=PASS（渲染失败就不是 PASS）"
has "$WORK/o24" 'VERDICT=FAIL'    "T-D24 打印 VERDICT=FAIL"

# T-D25（Important 3）: 某一臂失败时，脚本让你去看 <workdir>/<arm>.console.log，
# 修复前 EXIT trap 会把整个 workdir 删掉——被指向的那份日志由同一次执行销毁。
RC=$(bash "$D" --runner "$STUB_FAIL" --workdir "$WORK/w25" >"$WORK/o25" 2>&1; echo $?)
if [ "$RC" -ne 0 ]; then ok "T-D25 单臂失败 → 非零退出（rc=$RC）"; else bad "T-D25 单臂失败 → 非零退出（实际 rc=0）"; fi
absent "$WORK/o25" 'VERDICT=PASS' "T-D25 且不得打印 VERDICT=PASS"
if grep -q 'console\.log' "$WORK/o25" 2>/dev/null; then
  LOGPATH=$(grep -oE '[^ ]*\.console\.log' "$WORK/o25" | head -1)
  if [ -n "$LOGPATH" ] && [ -f "$LOGPATH" ]; then
    ok "T-D25 失败时脚本指向的 console.log **确实还在**（$LOGPATH）"
  else
    bad "T-D25 失败时脚本指向的 console.log 确实还在（指向 [$LOGPATH]，文件不存在）"
  fi
else
  bad "T-D25 失败时给出了 console.log 的路径"
fi

# T-D26（Review Focus 2）: 超预算必须由脚本自己判 FAIL，而不是靠人掐表
RC=$(bash "$D" --runner "$STUB_SLOW" --workdir "$WORK/w26" --budget 1 --keep >"$WORK/o26" 2>&1; echo $?)
if [ "$RC" -ne 0 ]; then ok "T-D26 超预算 → 非零退出（rc=$RC）"; else bad "T-D26 超预算 → 非零退出（实际 rc=0）"; fi
has "$WORK/o26" 'VERDICT=FAIL'    "T-D26 打印 VERDICT=FAIL"
absent "$WORK/o26" 'VERDICT=PASS' "T-D26 且不打印 VERDICT=PASS"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
