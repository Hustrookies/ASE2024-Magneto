#!/usr/bin/env bash
# B5 六条验收标准的机械核验（常驻，入库）。
#
# 对应 SPEC2.md §4 B5 的 6 条验收标准。为什么必须机械核验：人读一遍就打勾，等于把
# 「我看过」当成「它成立」。B0—B4 的教训是每一条验收标准都有一个能让它看起来通过、
# 实际没通过的路径（负向断言空过、文件不存在被当成 0、免责句自己触发禁词、
# git add 静默跳过被忽略的路径）。本脚本对每条都给出一手命令与一手输出。
#
# 三条自检纪律（B4 的核验脚本第一版在这三处都栽过）：
#   ① 负向 grep 会被「驳斥句」自己触发。若文档为了更正而引用了禁用措辞，
#      负向断言就会命中它自己。处置：改文档的措辞，不给检查开例外。
#   ② `grep -c ... || echo 0` 会输出 "0\n0"（grep -c 打印 0 且退出 1）。
#      一律用 `|| true` + `${VAR:-0}`。
#   ③ 用 `grep -n` 之后再按 `^` 过滤注释是无效的：-n 会在行首加 "NN:"，锚点永不匹配。
#
# 用法：bash scripts/tests/test_b5_acceptance.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT" || exit 1
BI_ROOT="$(cd "$REPO_ROOT/.." && pwd)"          # /root/workspace/bishe（dec26 在这里，不在版本控制内）
CW="scripts/count_words.py"
CH2="docs/论文第2章-相关工作.md"
REPORT="$BI_ROOT/dec26/中期进度报告.md"
P2AUDIT="$BI_ROOT/dec26/P2验收自查.md"
JANLIST="$BI_ROOT/dec26/1月任务清单草稿.md"

PASS=0; FAIL=0; NOTE=0
p(){ PASS=$((PASS+1)); echo "  ✅ $1"; }
f(){ FAIL=$((FAIL+1)); echo "  ❌ $1"; }
n(){ NOTE=$((NOTE+1));  echo "  ⚠️  $1"; }
# ge <实际> <下限> <说明>
ge(){ if [ "$1" -ge "$2" ] 2>/dev/null; then p "$3（实得 $1 ≥ $2）"; else f "$3（实得 $1 < $2）"; fi; }
eq(){ if [ "$1" = "$2" ]; then p "$3"; else f "$3（期望 [$2] 实得 [$1]）"; fi; }
# cnt <文件> <ERE>  —— 命中行数；文件不存在时输出 0（不报错）
cnt(){ local c; c=$(grep -cE "$2" "$1" 2>/dev/null || true); echo "${c:-0}"; }
# rng <文件> <起始节标题ERE> <结束节标题ERE> <ERE>  —— 只在两节之间数命中行数
# ⚠️ 模式一律经 **ENVIRON** 传进 awk，不能用 `awk -v`：`-v` 会**处理转义序列**，
#    `^\[1\]` 会被吃成 `^[1]`（字符类，只匹配 "1"）、`2\.2` 会被吃成 `2.2`（`.` 成了通配符）。
#    gawk 对后者只打一条被 2>/dev/null 吞掉的警告，对前者一声不响——于是那条检查从未生效过。
rng(){
  RNG_A="$2" RNG_B="$3" RNG_PAT="$4" awk '
    $0 ~ ENVIRON["RNG_A"]   {ins=1; next}
    $0 ~ ENVIRON["RNG_B"]   {ins=0}
    ins && $0 ~ ENVIRON["RNG_PAT"] {c++}
    END{print c+0}' "$1" 2>/dev/null || echo 0
}

if [ ! -f "$CW" ]; then
  f "count_words.py 不存在——字数类验收全部无从判定"
  echo; echo "机械核验：通过 $PASS / 失败 $FAIL / 提示 $NOTE"; exit 1
fi

echo "════ 验收第 1 条：../dec26/中期进度报告.md ════"
if [ -s "$REPORT" ]; then
  p "中期进度报告存在且非空（$REPORT）"
else
  f "中期进度报告存在且非空（$REPORT）"
fi
if [ -s "$REPORT" ]; then
  eq "$(cnt "$REPORT" '^### 1\.[1-5]')" "5" "P1 五项逐节在场（### 1.1 … ### 1.5）"
  eq "$(cnt "$REPORT" '^### 2\.[1-4]')" "4" "P2 四项逐节在场（### 2.1 … ### 2.4）"
  # ⚠️ 正则里 `**` 的位置：报告写的是 `**状态：部分（…）**`，星号在**值之后**。
#    第一版写成 `^\*\*状态：\*\*(完成|部分|未做)`，命中 0 —— 而 0 < 9 会红，
#    所以这次不是空过；但若门槛写成 ≥0 就是一次静默的假绿。
ge "$(cnt "$REPORT" '^\*\*状态：(完成|部分|未做)')" 9 "九项各自给出 完成/部分/未做 的状态标注"
  ge "$(cnt "$REPORT" '^\*\*证据：\*\*')" 9 "九项各自给出证据路径"

  # 证据路径必须**真实存在**。这是 Review Focus 4 的机械兜底：一份逐项打勾的报告，
  # 读者只看得到勾；而一条指向不存在文件的路径，比一个空着不填的格子更糟——
  # 它让「已核实」看起来成立过。相对仓库根与相对 /root/workspace/bishe 两种前缀都试。
  MISSING=0; CHECKED=0
  while IFS= read -r raw; do
    for frag in $(printf '%s' "$raw" | tr ',;' '\n\n' | grep -oE '`[^`]+`' | tr -d '`'); do
      case "$frag" in
        */*|*.md|*.csv|*.json|*.sh|*.py|*.txt) ;;
        *) continue ;;
      esac
      CHECKED=$((CHECKED+1))
      if [ -e "$REPO_ROOT/$frag" ] || [ -e "$BI_ROOT/$frag" ] || [ -e "$frag" ]; then :; else
        MISSING=$((MISSING+1)); echo "       缺失: $frag"
      fi
    done
  done < <(grep -E '^\*\*证据：\*\*' "$REPORT")
  ge "$CHECKED" 9 "从证据行里抽出的路径条数（≥9，实抽 $CHECKED）"
  eq "$MISSING" "0" "抽出的证据路径全部真实存在（缺失 $MISSING 个）"

  ge "$(cnt "$REPORT" '1 月安排|1月安排')" 4 "未做/部分项都给了 1 月安排（≥4 项：1.1/1.2/1.3/2.2/2.3）"

  # 三项基线调整说明 + 评审修订摘要（SPEC2 B5 第 1 条明确要求）
  ge "$(cnt "$REPORT" '决定一')" 1 "含 0.3 决定一（证据优先）的说明"
  ge "$(cnt "$REPORT" '决定二')" 1 "含 0.3 决定二（curate 84 对）的说明"
  ge "$(cnt "$REPORT" '决定三')" 1 "含 0.3 决定三（三方录制不复现）的说明"
  ge "$(cnt "$REPORT" '7 (个 )?Critical')" 1 "含计划评审的 7 Critical"
  ge "$(cnt "$REPORT" '11 (个 )?Important')" 1 "含计划评审的 11 Important"

  # Review Focus 4：八项未完成/未达标必须被**正向**点名。
  # 一律用正向断言——负向 grep 会被文档里的驳斥句自己触发（B3/B4 已复发多次）。
  ge "$(cnt "$REPORT" '历史脆弱分数')" 1 "点名了未做项：历史脆弱分数（P1-1.1）"
  ge "$(cnt "$REPORT" '上下文敏感分数|调用耦合度')" 1 "点名了悬空项：上下文敏感分数（既未实现也未正式顺延）"
  ge "$(cnt "$REPORT" '自主编排|ReAct')" 1 "点名了部分项：ReAct 自主编排（P2-2.2）"
  ge "$(cnt "$REPORT" '49')" 1 "点名了 49 个客户端差 1 未达 50（P2-2.3）"
  ge "$(cnt "$REPORT" '证据不足')" 1 "点名了 B3 主判定为「证据不足」"
  ge "$(cnt "$REPORT" '阈值|τ')" 1 "点名了阈值 τ 未系统标定（P1-1.2）"
  ge "$(cnt "$REPORT" '102/108|102 / 108')" 1 "点名了 B2 验收第 3 条未达标（102/108 < 103）"
  ge "$(cnt "$REPORT" 'PREREG')" 1 "点名了 B3 验收第 1 条的预注册时序问题"

  # 措辞纪律
  ge "$(cnt "$REPORT" 'walked|走通')" 1 "披露了 B4 的 walked 全 0 / 走通判据失去判别力"
  ge "$(cnt "$REPORT" '单次新增|合并后')" 1 "主动说明了「≤5 条」指单次新增而非合并后总长"
  eq "$(cnt "$REPORT" '显著[优劣高低提升下降增多减少降低更低更高]')" "0" "不含无检验支撑的「显著+方向词」措辞"
  eq "$(cnt "$REPORT" '\.pptx')" "0" "不含 PPT 交付声称（PPT 由朱一丁本人完成，不在本会话范围）"
  eq "$(cnt "$REPORT" 'sk-[A-Za-z0-9]')" "0" "不含密钥"
  # B3 那一节不得把「证据不足」写成「无显著效应」（§5.2 第三类才是达标的那一类）
  B3BAD=$(rng "$REPORT" '^### 1\.3' '^### 1\.4' '无显著效应')
  eq "${B3BAD:-0}" "0" "1.3 节没有把「证据不足」写成达标的「无显著效应」"
else
  f "报告不存在，其余各项均无从判定（不得当成 0 通过）"
fi

echo "════ 验收第 2 条：scripts/demo_midterm.sh（一条命令、≤5 min、附预期输出片段）════"
# demo 本身的**行为**由 scripts/tests/test_demo_midterm.sh 守着（含 dry-run 的两臂命令构造、
# 无凭证时响亮失败、jar sha 校验、对照表数据源、耗时方差警示）。这里只核三件事：
# 交付物在场、那次真跑确实 PASS、以及 PASS 是在 5 分钟预算内拿到的。
# **不在核验脚本里重跑 5 分钟**——那会让每次验收都烧机时与 LLM 额度。
DM="scripts/demo_midterm.sh"
DMDOC="docs/demo-midterm-expected.md"
[ -f "$DM" ] && p "demo_midterm.sh 已入库" || f "demo_midterm.sh 已入库"
[ -x "$DM" ] && p "demo_midterm.sh 可执行" || f "demo_midterm.sh 可执行"
[ -s "$DMDOC" ] && p "预期输出片段已入库（$DMDOC）" || f "预期输出片段已入库（$DMDOC）"
ge "$(cnt "$DMDOC" 'commons-validator')" 1 "预期输出点名了 validator 案例"
ge "$(cnt "$DMDOC" 'VERDICT=PASS')" 1 "预期输出里有那次真跑的 VERDICT=PASS"
# 「≤5 min」必须由转录下来的实测秒数判定，不能只看到 PASS 就算
EL=$(grep -oE '^ELAPSED=[0-9]+' "$DMDOC" 2>/dev/null | head -1 | cut -d= -f2)
BG=$(grep -oE '^BUDGET=[0-9]+'  "$DMDOC" 2>/dev/null | head -1 | cut -d= -f2)
if [ -n "${EL:-}" ] && [ -n "${BG:-}" ]; then
  p "预期输出里有实测计时（ELAPSED=${EL}s / BUDGET=${BG}s）"
  if [ "$EL" -le 300 ] 2>/dev/null; then p "实测 ${EL}s ≤ 300s（5 min 上限）"; else f "实测 ${EL}s ≤ 300s"; fi
  if [ "$EL" -le "$BG" ] 2>/dev/null; then p "实测未超脚本自设预算"; else f "实测未超脚本自设预算（${EL} > ${BG}）"; fi
else
  f "预期输出里有实测计时（没找到 ELAPSED=/BUDGET= 行）"
fi
# 两臂都要在场，且预期输出必须自带耗时方差的披露（三次真跑里总耗时方向翻转过）
ge "$(cnt "$DMDOC" 'off（原版）')" 1 "预期输出含 off 臂"
ge "$(cnt "$DMDOC" 'full（约束投影）')" 1 "预期输出含 full 臂"
ge "$(cnt "$DMDOC" '单次运行|RNG 播种')" 1 "预期输出披露了「单次运行/无 RNG 播种」的方差来源"
ge "$(cnt "$DMDOC" '方向翻转|翻到')" 1 "预期输出记录了耗时方向在重复运行间翻转过"
# 快检查：--help 与「无凭证必须响亮失败」都不启动 JVM，可以在验收里跑
bash "$DM" --help >/dev/null 2>&1 && p "--help 退出码 0" || f "--help 退出码 0"
RC=$(env -u MAGNETO_GPT_TOKEN bash "$DM" --dry-run >/dev/null 2>&1; echo $?)
[ "$RC" -ne 0 ] && p "无凭证时非零退出（rc=$RC，不会用空表冒充成功）" || f "无凭证时非零退出（实际 rc=0）"

echo "════ 验收第 3 条：docs/论文第2章-相关工作.md ════"
if [ -s "$CH2" ]; then
  p "第 2 章文件存在且非空"
else
  f "第 2 章文件存在且非空（$CH2）"
fi

if [ -s "$CH2" ]; then
  # 字数：口径由 scripts/count_words.py 的 docstring 固定，测试在 test_count_words.sh
  TOT=$(python3 "$CW" "$CH2" 2>/dev/null | awk '$1=="total"{print $2}')
  ge "${TOT:-0}" 3000 "全章字数 ≥3000（底线）"
  if [ "${TOT:-0}" -ge 4000 ] 2>/dev/null; then
    p "全章字数 ≥4000（达成，实得 ${TOT}）"
  else
    n "全章字数在 3000—3999 之间（实得 ${TOT:-0}）：达底线未达「达成」线"
  fi
  RT=$(python3 "$CW" --section 2.1-2.4 "$CH2" 2>/dev/null | awk '$1=="range_total"{print $2}')
  ge "${RT:-0}" 2000 "2.1—2.3 三节合计 ≥2000 字"

  # 引用数：参考文献小节里以 [数字] 开头的条目
  REFS=$(awk '/^## *参考文献/{ins=1;next} ins && /^## /{ins=0} ins && /^\[[0-9]+\]/{c++} END{print c+0}' "$CH2")
  ge "$REFS" 12 "参考文献条目 ≥12 篇"

  eq "$(cnt "$CH2" '^## *2\.[1-6]')" "6" "六节齐全（## 2.1 … ## 2.6）"
  ge "$(cnt "$CH2" '与本文的关系')" 5 "2.1—2.5 每节末都有「与本文的关系」（≥5）"

  # 2.2 必须含三方数据集口径差异说明（SPEC2 把 0.3 决定三的披露前置到相关工作）
  ge "$(rng "$CH2" '^## *2\.2' '^## *2\.3' 'vesta-evaluate|mimicry-evaluate|录制结果')" 2 \
     "2.2 节含三方数据集口径差异（vesta-evaluate / mimicry-evaluate / 录制结果）"
  ge "$(rng "$CH2" '^## *2\.2' '^## *2\.3' '49')" 1 "2.2 节明示客户端数是 49（差 1 未达 P2 的 50+）"
  ge "$(cnt "$CH2" '未独立复现')" 1 "全章含「未独立复现」的披露"

  # 2.6 三个 gap ↔ 三个创新点
  ge "$(rng "$CH2" '^## *2\.6' '^## *(参考文献|$ZZZ)' '[Gg]ap|缺口')" 3 "2.6 节列出 ≥3 个 gap"
  ge "$(rng "$CH2" '^## *2\.6' '^## *(参考文献|$ZZZ)' '创新点[一二三]')" 3 "2.6 节点名三个创新点"

  # P1-1.5 点名的四个对比对象
  for t in VULEUT FIKA LiveFuzz PoC-Gym; do
    ge "$(cnt "$CH2" "$t")" 1 "第 2 章对比了 $t"
  done

  # ── 最终评审 Critical：不得把 VULEUT 的可达性过滤说成「在上游库内部完成」 ──
  # VULEUT 摘要原文是 "VULEUT first analyzes the **client projects** to determine the
  # reachability of vulnerability conditions"，动机段正是「从客户端项目传播到库内漏洞代码的输入」。
  # 本章初稿照抄了 ../docs/创新点与自净化分析.md §3.4 的错误说法，而 Gap 1 与 Gap 2 都靠它撑起来。
  eq "$(cnt "$CH2" '库内完成|在上游库内部|过滤在库内')" "0" \
     "不得把 VULEUT 的可达性过滤说成「在库内完成」（与其摘要原文相反）"
  ge "$(cnt "$CH2" '先分析客户端项目|分析客户端项目')" 1 \
     "  且如实写出 VULEUT 分析的是客户端项目"
  ge "$(cnt "$CH2" '待核实|待读全文|仅基于其\*\*摘要\*\*|基于摘要')" 1 \
     "  且明确标注对 VULEUT 的强对比尚未读全文核实"
  # 参考文献 [1] 的作者与文献类型（arXiv v3 作者页为 4 人、FORGE 2025 会议论文）
  eq "$(cnt "$CH2" 'Xu T')" "0" "参考文献 [1] 不含 Tongtong Xu（arXiv v3 作者页只有 4 人）"
  REF1=$(grep -E '^\[1\] ' "$CH2" 2>/dev/null | head -1)
  if printf '%s' "$REF1" | grep -qF '[C]//'; then
    p "参考文献 [1] 的文献类型是会议论文 [C]（FORGE 2025），不是 [J]"
  else
    f "参考文献 [1] 的文献类型是会议论文 [C]（实得：${REF1:0:90}）"
  fi
  if printf '%s' "$REF1" | grep -qF 'Gao Y, Hu X, Chen Z, Yang X'; then
    p "参考文献 [1] 的作者名单是 arXiv v3 的 4 人"
  else
    f "参考文献 [1] 的作者名单是 arXiv v3 的 4 人（实得：${REF1:0:60}）"
  fi
  # §2.5 表格里「本文」的现场可满足性一格不得写成加粗的「有」（实际只落地第一层）
  eq "$(cnt "$CH2" '\| \*\*有\*\*（三层漏斗的第三层，规划中）')" "0" \
     "§2.5 表格里「本文」的现场可满足性不得写成加粗的「有」（实际只落地第一层）"

  # 措辞纪律：无检验支撑时禁用方向性措辞。
  # ⚠️ 这是负向断言，会被「驳斥句」自己触发——若命中，改文档措辞，不给检查开例外。
  # ⚠️ 禁词不能只列四个精确搭配：初稿的「显著降低」与报告里的「显著更低」都能绕过。
  #    改为「显著」+ 任意方向/程度词的通用形态，再单独放行有检验支撑的用法（本章没有）。
  eq "$(cnt "$CH2" '显著[优劣高低提升下降增多减少降低提高]')" "0" "全章不含无检验支撑的「显著+方向词」措辞"

  # KaTeX：0 失败
  if node scripts/validate-katex.js "$CH2" >"$REPO_ROOT/.b5-katex.out" 2>&1; then
    p "KaTeX 校验退出码 0（$(grep -oE '公式总数 [0-9]+.*' "$REPO_ROOT/.b5-katex.out" | head -1)）"
  else
    f "KaTeX 校验退出码 0"
    tail -5 "$REPO_ROOT/.b5-katex.out" | sed 's/^/       /'
  fi
  rm -f "$REPO_ROOT/.b5-katex.out"
else
  f "第 2 章不存在，字数/引用/KaTeX 各项均无从判定（不得当成 0 通过）"
fi

echo "════ 验收第 4 条：../dec26/P2验收自查.md ════"
if [ -s "$P2AUDIT" ]; then
  p "P2 自查表存在且非空（$P2AUDIT）"
else
  f "P2 自查表存在且非空（$P2AUDIT）"
fi
if [ -s "$P2AUDIT" ]; then
  eq "$(cnt "$P2AUDIT" '^### 2\.[1-4]')" "4" "P2 四项逐节在场"
  # ⚠️ 与第 1 条同一个坑：格式是 `**判定：部分**`，值在星号**内**、不在其后
ge "$(cnt "$P2AUDIT" '^\*\*判定：(达成|部分|未达成)')" 4 "四项各自给出 达成/部分/未达成"
  ge "$(cnt "$P2AUDIT" '^\*\*原文验收标志：\*\*')" 4 "四项各自抄录了 P2 的原文验收标志"
  ge "$(cnt "$P2AUDIT" '^\*\*证据：\*\*')" 4 "四项各自给出证据路径"
  ge "$(cnt "$P2AUDIT" '与调整后口径的差异')" 4 "四项各自给出与调整后口径的差异说明"
  # 证据路径存在性（与第 1 条同一套兜底逻辑）
  MISS4=0; CHK4=0
  while IFS= read -r raw; do
    for frag in $(printf '%s' "$raw" | tr ',;' '\n\n' | grep -oE '`[^`]+`' | tr -d '`'); do
      case "$frag" in */*|*.md|*.csv|*.json|*.sh|*.py|*.txt) ;; *) continue ;; esac
      CHK4=$((CHK4+1))
      [ -e "$REPO_ROOT/$frag" ] || [ -e "$BI_ROOT/$frag" ] || [ -e "$frag" ] || { MISS4=$((MISS4+1)); echo "       缺失: $frag"; }
    done
  done < <(grep -E '^\*\*证据：\*\*' "$P2AUDIT")
  ge "$CHK4" 4 "抽出的证据路径条数（实抽 $CHK4）"
  eq "$MISS4" "0" "P2 自查表的证据路径全部真实存在"
  # 三个必须出现的口径事实
  ge "$(cnt "$P2AUDIT" '49')" 1 "2.3 明示客户端 49、差 1 未达 50"
  ge "$(cnt "$P2AUDIT" '未独立复现|录制结果')" 1 "2.3 明示三方数据为录制结果、本文未独立复现"
  ge "$(cnt "$P2AUDIT" '自主编排|ReAct')" 1 "2.2 明示自主编排顺延"
  ge "$(cnt "$P2AUDIT" '定长')" 1 "2.2 明示已交付的是定长闭环"
  ge "$(cnt "$P2AUDIT" '净化')" 1 "2.1 明示 Experience Store 不含净化"
  ge "$(cnt "$P2AUDIT" 'walked|走通')" 1 "披露 B4 的走通判据失去判别力"
  # 判定不得因「口径调整过」而上调
  eq "$(cnt "$P2AUDIT" '^### 2\.2$')" "0" "2.2 的标题行带状态而不是光秃秃的编号（防止漏标）"
  B22=$(rng "$P2AUDIT" '^### 2\.2' '^### 2\.3' '判定：部分')
  ge "${B22:-0}" 1 "2.2 判定为「部分」而不是「达成」（上游计划 §附 的判定不得上调）"
  B23=$(rng "$P2AUDIT" '^### 2\.3' '^### 2\.4' '判定：部分')
  ge "${B23:-0}" 1 "2.3 判定为「部分」而不是「达成」"
  eq "$(cnt "$P2AUDIT" '显著[优劣高低提升下降增多减少降低更低更高]')" "0" "不含无检验支撑的「显著+方向词」措辞"
  eq "$(cnt "$P2AUDIT" '\.pptx')" "0" "不含 PPT 交付声称"
  eq "$(cnt "$P2AUDIT" 'sk-[A-Za-z0-9]')" "0" "不含密钥"
else
  f "P2 自查表不存在，其余各项均无从判定"
fi

echo "════ 验收第 5 条：../dec26/1月任务清单草稿.md ════"
if [ -s "$JANLIST" ]; then
  p "1 月任务清单存在且非空（$JANLIST）"
else
  f "1 月任务清单存在且非空（$JANLIST）"
fi
if [ -s "$JANLIST" ]; then
  # §七 有 16 项、SPEC2 §1 有 11 条非目标，去重后仍应 ≥25 行表格
  ge "$(cnt "$JANLIST" '^\| ')" 25 "清单条目 ≥25 行（§七 16 项 + SPEC2 §1 11 条非目标，去重后）"
  ge "$(cnt "$JANLIST" '[0-9]+ *(h|天|人日|小时)')" 20 "≥20 条带工作量估算"
  ge "$(cnt "$JANLIST" '^ *\| *依赖|依赖\b')" 1 "有「依赖」这一维度"
  # Review Focus 5：执行期新增项必须在场——只抄 §七 的 16 项会漏掉这些新账
  for kw in '测量端点|走通判据' 'prompt 缓存|逐字重复' 'RNG 播种|真配对' 'groundtruth' \
            '上下文敏感分数|调用耦合度' 'AMENDMENTS|修正案' 'cost-ledger' '支持度剪枝|经验净化' \
            '规则 vs LLM|LLM 式' 'TestTimedOutException|junit'; do
    ge "$(cnt "$JANLIST" "$kw")" 1 "含执行期新增项：$kw"
  done
  # 顺延项不得被悄悄丢掉：抽查 §七 里几项措辞独特的
  for kw in '误报提前终止' '符号级约束表达' '回退到前一断点' '历史脆弱分数' 'Vesta'; do
    ge "$(cnt "$JANLIST" "$kw")" 1 "含 §七 / §1 的顺延项：$kw"
  done
  ge "$(cnt "$JANLIST" 'deferred|遗留小项|Minor')" 1 "B0—B4 的 deferred minors 有归口"
  eq "$(cnt "$JANLIST" '显著[优劣高低提升下降增多减少降低更低更高]')" "0" "不含无检验支撑的「显著+方向词」措辞"
  eq "$(cnt "$JANLIST" 'sk-[A-Za-z0-9]')" "0" "不含密钥"
else
  f "1 月清单不存在，其余各项均无从判定"
fi

echo "════ 验收第 6 条：全月总账（LLM ≤¥6 / 磁盘峰值 <9 GB / 无 stale jar / 无 --fuzz-time 告警）════"
ML="scripts/monthly_ledger.sh"
SUMMARY="docs/stage-B-summary.md"
LEDGER_CSV="experiments/cost-ledger.csv"
[ -f "$ML" ] && p "monthly_ledger.sh 已入库" || f "monthly_ledger.sh 已入库"
[ -x "$ML" ] && p "monthly_ledger.sh 可执行" || f "monthly_ledger.sh 可执行"

if [ -f "$ML" ]; then
  # 余额查询要么真查、要么显式注入；**不得**在查不到时把花费当成 0。
  # 有凭证就真查（这才是那个数字），没有就用台账里最后一次读数注入并记 NOTE 披露。
  # ⚠️ 一律用 --out-ledger 把台账重定向到临时文件：`experiments/cost-ledger.csv` 是**已入库的
  #    证据文件**，而验收脚本在无凭证时走 --balance-cmd 注入路径；不重定向的话，每跑一次验收
  #    就会把注入值写进那份证据、并标成「现场查询」——把证据文件变成假证据。
  #    （最终评审查出：入库版本的 TOTAL 行写着 8.42 / 差=1.02 元，而三份文档都写 ¥1.04。）
  #    **不用 --no-write**：那样就测不到「脚本确实能生成合并台账」这一半。
  TMPLEDGER="$REPO_ROOT/.b5-ledger.csv"
  if [ -n "${MAGNETO_GPT_TOKEN:-}" ]; then
    BASH_ML=(bash "$ML" --out-ledger "$TMPLEDGER")
    p "有 MAGNETO_GPT_TOKEN：monthly_ledger.sh 现场查询真实余额"
  else
    LASTBAL=$(awk -F, 'NR>1 && $3 ~ /^[0-9.]+$/{b=$3} END{print b}' experiments/dec-feedback/cost-ledger.csv 2>/dev/null)
    LASTBAL=${LASTBAL:-8.40}
    BASH_ML=(bash "$ML" --balance-cmd "echo $LASTBAL" --out-ledger "$TMPLEDGER")
    n "无 MAGNETO_GPT_TOKEN：用台账末次读数 $LASTBAL 注入（这一项不是现场查询，已披露）"
  fi
  # 前后各取一次 sha：守的是「验收运行不得改写已入库的证据文件」。
  # 不用 `git diff --quiet`——那比的是「工作区 vs HEAD」，只要有人合法地重新生成过台账就会红，
  # 而它想抓的是**本次运行**有没有动它；更不能用 `git checkout --` 去"修正"，
  # 那会把刚用真实余额重新生成的那份证据直接丢掉。
  LEDGER_SHA_BEFORE=$(sha256sum "$LEDGER_CSV" 2>/dev/null | cut -d' ' -f1)
  "${BASH_ML[@]}" >"$REPO_ROOT/.b5-ml.out" 2>"$REPO_ROOT/.b5-ml.err"
  MLRC=$?
  LEDGER_SHA_AFTER=$(sha256sum "$LEDGER_CSV" 2>/dev/null | cut -d' ' -f1)
  if [ "$LEDGER_SHA_BEFORE" = "$LEDGER_SHA_AFTER" ]; then
    p "本次验收运行没有改写已入库的 $LEDGER_CSV（sha256 前后一致）"
  else
    f "本次验收运行改写了已入库的 $LEDGER_CSV（--no-write 失效）"
  fi
  eq "$MLRC" "0" "monthly_ledger.sh 退出码 0"
  for k in LLM_SPEND_YUAN DISK_PEAK_GB STALE_JAR_BATCHES FUZZ_TIME_WARNING_BATCHES; do
    ge "$(grep -c "^$k=" "$REPO_ROOT/.b5-ml.out" 2>/dev/null || true)" 1 "输出了 $k="
  done
  eq "$(grep -c 'VERDICT=PASS' "$REPO_ROOT/.b5-ml.out" 2>/dev/null || true)" "4" "四项 VERDICT 全为 PASS"
  eq "$(grep -oE '^OVERALL=[A-Z]+' "$REPO_ROOT/.b5-ml.out" 2>/dev/null | head -1)" "OVERALL=PASS" "OVERALL=PASS"
  SPEND=$(grep -oE '^LLM_SPEND_YUAN=[0-9.]+' "$REPO_ROOT/.b5-ml.out" 2>/dev/null | head -1 | cut -d= -f2)
  DISK=$(grep -oE '^DISK_PEAK_GB=[0-9.]+' "$REPO_ROOT/.b5-ml.out" 2>/dev/null | head -1 | cut -d= -f2)
  if [ -n "${SPEND:-}" ]; then
    awk -v v="$SPEND" 'BEGIN{exit !(v<=6)}' && p "LLM 花费 ${SPEND} ≤ ¥6" || f "LLM 花费 ${SPEND} ≤ ¥6"
  else f "LLM 花费可读（没解析出 LLM_SPEND_YUAN）"; fi
  if [ -n "${DISK:-}" ]; then
    awk -v v="$DISK" 'BEGIN{exit !(v<9)}' && p "磁盘占用 ${DISK} GB < 9 GB" || f "磁盘占用 ${DISK} GB < 9 GB"
  else f "磁盘占用可读（没解析出 DISK_PEAK_GB）"; fi
  eq "$(grep -oE '^STALE_JAR_BATCHES=[0-9]+' "$REPO_ROOT/.b5-ml.out" 2>/dev/null | head -1 | cut -d= -f2)" "0" "stale jar 批次 = 0"
  eq "$(grep -oE '^FUZZ_TIME_WARNING_BATCHES=[0-9]+' "$REPO_ROOT/.b5-ml.out" 2>/dev/null | head -1 | cut -d= -f2)" "0" "--fuzz-time 告警批次 = 0"
  # 两处测量缺口必须**主动披露**，不能只报一个好看的数字
  ge "$(grep -c 'NOTE=' "$REPO_ROOT/.b5-ml.out" 2>/dev/null || true)" 2 "至少 2 处 NOTE=（磁盘峰值是下界、B1 的 20000 ms 因 --skip-fuzz 不触发告警）"
  ge "$(grep -ciE '下界|无法追溯|没有.*监控' "$REPO_ROOT/.b5-ml.out" 2>/dev/null || true)" 1 "披露了磁盘峰值只是下界、上界无法追溯"
  ge "$(grep -c 'skip-fuzz' "$REPO_ROOT/.b5-ml.out" 2>/dev/null || true)" 1 "披露了 B1 的 20000 ms 因 --skip-fuzz 而不触发告警"
  # 合并台账（SPEC2 §7 承诺却从未存在，由本脚本补生成）。核**已入库**的那份；
  # 生成能力由 test_monthly_ledger.sh 的 T-ML-9/T-ML-10 守着，验收脚本不改写它。
  [ -s "$LEDGER_CSV" ] && p "$LEDGER_CSV 已入库且非空" || f "$LEDGER_CSV 已入库且非空"
  ge "$(grep -c '^TOTAL,' "$LEDGER_CSV" 2>/dev/null || true)" 1 "  含 TOTAL 行"
  ge "$(( $(wc -l < "$LEDGER_CSV" 2>/dev/null || echo 1) - 1 ))" 5 "  含 ≥5 个批次行"
  git check-ignore -q "$LEDGER_CSV" 2>/dev/null && f "$LEDGER_CSV 没有被 .gitignore 挡住" || p "$LEDGER_CSV 没有被 .gitignore 挡住"
  # 入库那份的 TOTAL 行必须与三份文档写的 ¥1.04 一致（评审查出它写着 1.02，
  # 因为它是在无凭证的验收运行里被注入值覆盖过的那一份）。
  # ⚠️ 用本脚本自己的 cnt/eq 助手，不要引 has/absent——那是 test_demo_midterm.sh 的助手，
  #    在这里不存在，会以 "command not found" 静默失败（本文件第一版就这么写错过）。
  TOTLINE=$(grep '^TOTAL,' "$LEDGER_CSV" 2>/dev/null | head -1)
  # ⚠️ 必须锚定**差额字段**：TOTAL 行的第 7 列（逐批报告值合计）本身就是 1.04，
  #    全文 grep '1.04' 会命中它，于是「余额是 8.42、差额是 1.02」那份坏台账也能通过。
  if printf '%s' "$TOTLINE" | grep -qE -- '首末余额之差=1\.04元'; then
    p "入库台账 TOTAL 行的差额字段是 ¥1.04（与三份文档一致，不是被注入值覆盖过的 1.02）"
  else
    f "入库台账 TOTAL 行的差额字段是 ¥1.04（实得：$TOTLINE）"
  fi
  if printf '%s' "$TOTLINE" | grep -qE -- ',8\.40,'; then
    p "  且末次余额记的是现场查询到的 8.40"
  else
    f "  且末次余额记的是现场查询到的 8.40（实得：$TOTLINE）"
  fi
  if printf '%s' "$TOTLINE" | grep -qE -- '注入值'; then
    f "入库台账的余额来源标注为现场查询（实得含「注入值」）"
  else
    p "入库台账的余额来源标注为现场查询（不是注入值）"
  fi
  [ -s "$TMPLEDGER" ] && p "monthly_ledger.sh 确实能生成合并台账（写到了临时路径）" || f "monthly_ledger.sh 确实能生成合并台账"
  rm -f "$TMPLEDGER"
  # 查不到余额时必须**响亮失败**，不得把花费算成 0
  bash "$ML" --balance-cmd false >"$REPO_ROOT/.b5-ml2.out" 2>"$REPO_ROOT/.b5-ml2.err"
  RC2=$?
  if [ "$RC2" -ne 0 ]; then p "余额查询失败时非零退出（rc=$RC2，不会把花费算成 0）"; else f "余额查询失败时非零退出（实际 rc=0）"; fi
  ge "$(grep -ciE 'MAGNETO_GPT_TOKEN|余额|balance' "$REPO_ROOT/.b5-ml2.err" 2>/dev/null || true)" 1 "  且 stderr 点名了余额/凭证"
  eq "$(grep -c '^LLM_SPEND_YUAN=0' "$REPO_ROOT/.b5-ml2.out" 2>/dev/null || true)" "0" "  且没有输出 LLM_SPEND_YUAN=0"
  rm -f "$REPO_ROOT/.b5-ml.out" "$REPO_ROOT/.b5-ml.err" "$REPO_ROOT/.b5-ml2.out" "$REPO_ROOT/.b5-ml2.err"
fi

# 阶段 B 总结（SPEC2 §7 第 6 项：须含如实记录的阴性/不确定结果与未达成项）
[ -s "$SUMMARY" ] && p "stage-B-summary.md 已入库且非空" || f "stage-B-summary.md 已入库且非空"
if [ -s "$SUMMARY" ]; then
  ge "$(cnt "$SUMMARY" '^## ')" 6 "≥6 个小节"
  ge "$(cnt "$SUMMARY" '证据不足')" 1 "如实记录 B3 主判定为「证据不足」"
  ge "$(cnt "$SUMMARY" '未达成|未做|未达标')" 2 "≥2 处未达成/未做的记录"
  ge "$(cnt "$SUMMARY" '102/108|102 / 108')" 1 "记录 B2 验收第 3 条未达标（102/108）"
  ge "$(cnt "$SUMMARY" 'PREREG')" 1 "记录 B3 验收第 1 条的预注册时序问题"
  ge "$(cnt "$SUMMARY" 'walked|走通')" 1 "披露 B4 的走通判据失去判别力"
  ge "$(cnt "$SUMMARY" '阴性')" 1 "有「如实记录的阴性/不确定结果」一节"
  eq "$(cnt "$SUMMARY" '显著[优劣高低提升下降增多减少降低更低更高]')" "0" "不含无检验支撑的「显著+方向词」措辞"
  eq "$(cnt "$SUMMARY" '\.pptx')" "0" "不含 PPT 交付声称"
  eq "$(cnt "$SUMMARY" 'sk-[A-Za-z0-9]')" "0" "不含密钥"
fi
# 周报段落（仓库外）
WEEKLY="$BI_ROOT/开题/2026年周报-朱一丁.md"
if [ -s "$WEEKLY" ]; then
  # 周报的日期标题沿用既有文件的转义写法（`## 2026\.12\.7\-2026\.12\.16`），
  # 所以模式里那个反斜杠是**可选的字面反斜杠**：`\\?` 在 ERE 里是「0 或 1 个 \」。
  ge "$(cnt "$WEEKLY" '2026\\?\.12')" 1 "周报里已有 12 月段落"
else
  f "周报文件可读（$WEEKLY）"
fi

echo "════ 跨条通用检查 ════"
# 最终评审 Important：`SPEC2.md L307 / L334 / L341 / L464` 这类**行号引用**在 B5 自己往
# SPEC2 头部加了 8 行之后全部失效（12 处），把读者带到无关的行——而报告开篇正写着
# 「每个数字后面都跟着一个真实存在的文件路径，读者可以自己核」。行号引用结构上不可维护，
# 一律改为章节/条目引用。这条检查同时守住四份文档。
for pair in "$REPORT:中期进度报告" "$P2AUDIT:P2 自查表" "$JANLIST:1 月清单" "$REPO_ROOT/docs/stage-B-summary.md:阶段 B 总结" "$REPO_ROOT/SPEC2.md:SPEC2"; do
  fp="${pair%%:*}"; nm="${pair##*:}"
  [ -f "$fp" ] || continue
  eq "$(cnt "$fp" 'SPEC2(\.md)?[` ]*L[0-9]')" "0" "$nm 不用行号引用 SPEC2（行号会随任何一次编辑失效）"
done
# SPEC2 那两个未勾的框必须**保持未勾**：这是「不追认未达标项」这条纪律唯一的机械守卫
eq "$(grep -cE '^\s*- \[ \]' "$REPO_ROOT/SPEC2.md" 2>/dev/null || true)" "2" \
   "SPEC2 里恰好 2 个未勾框（B2 第 3 条与 B3 第 1 条），没有被追认"

echo
echo "════════════════════════════════"
echo "机械核验：通过 $PASS / 失败 $FAIL / 提示 $NOTE"
# ⚠️ 「全部可勾」这句话本身也可能是一份假绿：填充中的占位符记的是 NOTE 而不是 FAIL，
# 于是 FAIL=0 会在 5 条验收还没检查时就宣布达标。所以先数占位符，有占位就**不许说这句**。
# 退出码仍为 FAIL 的函数：占位符不算失败（否则 Task 4—6 期间 run_all.sh 会一直是红的、
# 掩盖真正的失败），但 Task 7 有一条 TODO==0 的断言把「最终必须无占位」钉住。
# ⚠️ 模式必须锚定 `^n "`：本行自己的 grep 命令也含这四个字，不锚定就会把自己数进去
#    （第一版实得 6 而实际只有 5 处占位，于是打印出「只覆盖 0 / 6 条」）。
TODO=$(grep -c '^n "尚未填充' "$0" 2>/dev/null || true)
TODO=${TODO:-0}
# Task 7 的硬断言：收尾时占位符必须归零，否则「6 条全部可勾」这句话没有意义
eq "$TODO" "0" "六条验收标准的检查全部已填充（无占位符）"
if [ "$TODO" -gt 0 ]; then
  echo "⚠️  仍有 $TODO 处验收检查未填充 —— 本脚本目前只覆盖 $((6 - TODO)) / 6 条标准，"
  echo "    不得据此勾选 SPEC2 §4 B5（Task 7 会以 TODO==0 为一条硬断言收尾）"
  [ "$FAIL" -eq 0 ]
  exit $?
fi
if [ "$FAIL" -eq 0 ]; then
  echo "6 条验收标准全部可勾"
else
  echo "有 $FAIL 项不达成 —— 不许勾"
fi
[ "$FAIL" -eq 0 ]
