#!/usr/bin/env bash
# B5 修复轮验收测试：scripts/monthly_ledger.sh。
#
# 为什么这个脚本需要自己的测试：它产出的是「全月总账」四个数字，而这四个数字是
# SPEC2 §4 B5 验收第 6 条的**唯一**依据。一个 fail-open 的判据比一个报错的判据危险得多——
# 它会在证据消失之后继续宣称达标。
#
# 最终整分支评审在 B5 收尾时查出两处：
#   ① `--fuzz-time` 告警判据对**空集**判 PASS：批次目录里一个 application.properties 都没有时，
#      `for v in $VALS` 零次循环 → BAD=0 → 打印「全部 ≥60000」。而本项目的常态就是「跑后即删」
#      （clean_run_dir.sh、R5 的降级动作明写「删 11 月 runs/」），所以这不是假想情形。
#      同一脚本的 stale-jar 判据对空集是**响亮失败**的——两个判据语义相反，宽松的那个还没披露。
#   ② 合并台账的 TOTAL 行把余额来源**硬编码**成「现场查询」，即使是 `--balance-cmd` 注入的值；
#      而验收脚本在没有凭证时正是走注入路径、且没传 `--no-write`，于是每跑一次验收就把一个
#      注入值写成「现场查询」覆盖进**已入库的证据文件**。
#
# 用法：scripts/tests/test_monthly_ledger.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ML="$REPO_ROOT/scripts/monthly_ledger.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 [$3] 实得 [$2]）"; fi; }
has()  { if [ -s "$1" ] && grep -qE -- "$2" "$1"; then ok "$3"; else bad "$3"; fi; }
absent(){ if grep -qE -- "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
# ge <实际> <下限> <说明>
ge()   { if [ "$1" -ge "$2" ] 2>/dev/null; then ok "$3（实得 $1 ≥ $2）"; else bad "$3（实得 $1 < $2）"; fi; }

echo "== 前置 =="
if [ ! -f "$ML" ]; then
  bad "monthly_ledger.sh 已入库（$ML 不存在，后续断言无从判定）"
  echo; echo "通过 $PASS / 失败 $FAIL"; exit 1
fi
ok "monthly_ledger.sh 已入库"
if [ -x "$ML" ]; then ok "monthly_ledger.sh 可执行"; else bad "monthly_ledger.sh 可执行"; fi

# ── 造假批次 ─────────────────────────────────────────────────────────────
# 一个「合格」的批次：MANIFEST 与 rep 的 jar-sha256.txt 一致、properties 是 60000。
mkbatch() {  # $1=目录 $2=sha $3=max-fuzz-time（空则不写 properties）
  # ⚠️ 必须用 ${3-60000} 而不是 ${3:-60000}：T-ML-3 要造一个「properties 缺失」的批次，
  #    显式传空串时 `:-` 会把它当成未设而回落到 60000，于是 properties 照样被写出来、
  #    测的其实是正常路径——第一版就这么空过了一次。
  local d="$1" sha="$2" ft="${3-60000}"
  mkdir -p "$d/rep1"
  printf 'jar_sha256 %s\ngit_head deadbeefdeadbeefdeadbeefdeadbeefdeadbeefde\n' "$sha" > "$d/MANIFEST"
  printf '%s\n' "$sha" > "$d/rep1/jar-sha256.txt"
  if [ -n "$ft" ]; then printf 'config.max-fuzz-time=%s\n' "$ft" > "$d/rep1/application.properties"; fi
}
FAKE_SHA=$(printf 'x' | sha256sum | awk '{print $1}')
GOOD="$WORK/good";        mkbatch "$GOOD" "$FAKE_SHA" 60000
NOPROP="$WORK/noprop";    mkbatch "$NOPROP" "$FAKE_SHA" ""
BADFT="$WORK/badft";      mkbatch "$BADFT" "$FAKE_SHA" 20000
NOJAR="$WORK/nojar";      mkbatch "$NOJAR" "$FAKE_SHA" 60000
rm -f "$NOJAR/rep1/jar-sha256.txt"
LEDG="$WORK/ledg.csv";    printf 'checked_at,reps_done,balance_raw,gate_yuan\n2026-12-09T03:40:41+08:00,0,9.44,3.5\n2026-12-09T07:34:35+08:00,70,9.27,3.5\n' > "$LEDG"

run_ml() { bash "$ML" --balance-cmd 'echo 8.40' --out-ledger "$WORK/out-ledger.csv" "$@" \
             >"$WORK/o" 2>"$WORK/e"; echo $?; }

echo "== T-ML-1: --batch 注入与 --help =="
RC=$(bash "$ML" --help >"$WORK/h" 2>&1; echo $?)
check "--help 退出码 0" "$RC" "0"
for opt in balance-cmd no-write out-ledger batch; do
  if grep -q -- "--$opt" "$WORK/h"; then ok "--help 列出 --$opt"; else bad "--help 列出 --$opt"; fi
done
RC=$(run_ml --batch "GOOD:$GOOD:0:$LEDG")
check "合格假批次 → OVERALL=PASS（rc=0）" "$RC" "0"
has "$WORK/o" 'STALE_JAR_BATCHES=0'        "合格批次判为非 stale"
has "$WORK/o" 'FUZZ_TIME_WARNING_BATCHES=0' "合格批次判为无告警"

echo "== T-ML-2: MANIFEST 是空格分隔（回归守卫）=="
# 第一版用 `awk -F=` 解析 MANIFEST，而 MANIFEST 实际是 `jar_sha256 <sha>`（空格分隔），
# $2 取到空值 → 「期望 sha 为空」→ MISMATCH → **把五个批次全判成 stale**。
# 这个 bug 失败得很响，反而容易被当成真问题去查批次，所以要留一条守卫。
absent "$WORK/o" 'GOOD.*stale|❌ GOOD' "空格分隔的 MANIFEST 被正确解析（未被误判为 stale）"
has "$WORK/o" "${FAKE_SHA:0:16}" "输出里出现了从 MANIFEST 读到的期望 sha 前缀"

echo "== T-ML-3（Important ①）: properties 为空的批次不得判 PASS =="
RC=$(run_ml --batch "NOPROP:$NOPROP:0:$LEDG")
if [ "$RC" -ne 0 ]; then ok "0 份 application.properties → 非零退出（rc=$RC）"; else bad "0 份 application.properties → 非零退出（实际 rc=0，fail-open）"; fi
absent "$WORK/o" 'FUZZ_TIME_WARNING_BATCHES=0 VERDICT=PASS' \
  "  且没有对着**空集**宣称「告警批次 = 0 / PASS」"
has "$WORK/o" 'NOPROP' "  输出点名了这个批次（不是静默跳过）"
has "$WORK/o" '0 份|没有|无从|缺' "  且说明了原因是没有 properties 可查"

echo "== T-ML-4: 低于 60000 的配置值仍被抓到 =="
RC=$(run_ml --batch "BADFT:$BADFT:0:$LEDG")
if [ "$RC" -ne 0 ]; then ok "max-fuzz-time=20000 且非 skip-fuzz → 非零退出（rc=$RC）"; else bad "max-fuzz-time=20000 且非 skip-fuzz → 非零退出（实际 rc=0）"; fi
has "$WORK/o" 'FUZZ_TIME_WARNING_BATCHES=1' "  告警批次计为 1"

echo "== T-ML-5: skip-fuzz 批次的 20000 不计入告警，但必须披露 =="
SKIP="$WORK/skip"; mkbatch "$SKIP" "$FAKE_SHA" 20000
RC=$(run_ml --batch "SKIP:$SKIP:1:$LEDG")
check "skip-fuzz 批次 → 不计入告警（rc=0）" "$RC" "0"
has "$WORK/o" 'FUZZ_TIME_WARNING_BATCHES=0' "  告警批次 = 0"
has "$WORK/o" 'skip-fuzz'                    "  且 NOTE 披露了「因 --skip-fuzz 结构上不触发告警」"

echo "== T-ML-6: 0 份 jar-sha256.txt → 判 stale（响亮失败，回归守卫）=="
RC=$(run_ml --batch "NOJAR:$NOJAR:0:$LEDG")
if [ "$RC" -ne 0 ]; then ok "0 份 jar-sha256.txt → 非零退出（rc=$RC）"; else bad "0 份 jar-sha256.txt → 非零退出（实际 rc=0）"; fi
has "$WORK/o" 'STALE_JAR_BATCHES=1' "  stale 批次计为 1"

echo "== T-ML-7: 余额查询失败必须响亮，不得把花费算成 0 =="
RC=$(bash "$ML" --balance-cmd false --out-ledger "$WORK/o7.csv" --batch "GOOD:$GOOD:0:$LEDG" >"$WORK/o7" 2>"$WORK/e7"; echo $?)
if [ "$RC" -ne 0 ]; then ok "余额查询失败 → 非零退出（rc=$RC）"; else bad "余额查询失败 → 非零退出（实际 rc=0）"; fi
absent "$WORK/o7" 'LLM_SPEND_YUAN=0' "  且没有输出 LLM_SPEND_YUAN=0"
has "$WORK/e7" 'MAGNETO_GPT_TOKEN|余额' "  且 stderr 点名凭证/余额"

echo "== T-ML-8: 无任何台账时不得把起始余额当成 0 =="
RC=$(bash "$ML" --balance-cmd 'echo 8.40' --out-ledger "$WORK/o8.csv" --batch "NOLEDG:$GOOD:0:-" >"$WORK/o8" 2>"$WORK/e8"; echo $?)
if [ "$RC" -ne 0 ]; then ok "无台账 → 非零退出（rc=$RC）"; else bad "无台账 → 非零退出（实际 rc=0）"; fi
absent "$WORK/o8" 'LLM_SPEND_YUAN=' "  且没有输出任何 LLM_SPEND_YUAN"

echo "== T-ML-9（Important ②）: 合并台账必须如实标注余额来源 =="
RC=$(run_ml --batch "GOOD:$GOOD:0:$LEDG")
has "$WORK/out-ledger.csv" '注入' "用 --balance-cmd 注入时，TOTAL 行标注为「注入」而不是「现场查询」"
absent "$WORK/out-ledger.csv" '现场查询' "  且不出现「现场查询」（这次并没有现场查询）"
has "$WORK/out-ledger.csv" '^TOTAL,' "  TOTAL 行在场"
has "$WORK/out-ledger.csv" '^GOOD,'  "  批次行在场"

echo "== T-ML-10: --no-write 不得碰任何台账 =="
RC=$(bash "$ML" --balance-cmd 'echo 8.40' --no-write --out-ledger "$WORK/should-not-exist.csv" \
        --batch "GOOD:$GOOD:0:$LEDG" >"$WORK/o10" 2>&1; echo $?)
check "--no-write 退出码 0" "$RC" "0"
if [ -e "$WORK/should-not-exist.csv" ]; then bad "--no-write 时不写台账"; else ok "--no-write 时不写台账"; fi

echo "== T-ML-11: 默认台账是入库文件，验收脚本必须用 --no-write 跑 =="
# 这条守的是「跑一次验收就把注入值写进已入库证据文件」这个事故：
# test_b5_acceptance.sh 在没有凭证时走 --balance-cmd 注入路径，若不传 --no-write，
# 每跑一次验收就会用注入值覆盖 experiments/cost-ledger.csv 并标成「现场查询」。
ACC="$REPO_ROOT/scripts/tests/test_b5_acceptance.sh"
if [ -f "$ACC" ]; then
  # 两处调用（有凭证 / 无凭证）都要把台账重定向到临时路径，不得写默认路径
  ge "$(grep -c -- '--out-ledger' "$ACC" 2>/dev/null || true)" 2 \
     "验收脚本的两处调用都用 --out-ledger 重定向（不得改写已入库的证据文件）"
else
  bad "验收脚本存在（$ACC）"
fi
# ⚠️ 比 sha，不用 `git diff --quiet`：后者比的是「工作区 vs HEAD」，只要有人合法地用真实余额
#    重新生成过台账就会红；这里要抓的是**本测试**有没有动它。
SHA_B=$(sha256sum "$REPO_ROOT/experiments/cost-ledger.csv" 2>/dev/null | cut -d' ' -f1)
RC=$(run_ml --batch "GOOD:$GOOD:0:$LEDG")
SHA_A=$(sha256sum "$REPO_ROOT/experiments/cost-ledger.csv" 2>/dev/null | cut -d' ' -f1)
if [ "$SHA_B" = "$SHA_A" ]; then
  ok "跑完本测试后入库的 experiments/cost-ledger.csv 未被改写（sha256 一致）"
else
  bad "跑完本测试后入库的 experiments/cost-ledger.csv 被改写了"
fi

echo "== T-ML-12: 密钥与 endpoint 不得落进脚本 =="
absent "$ML" 'sk-[A-Za-z0-9]'                          "脚本不含 sk- 形式的密钥"
absent "$ML" 'https?://[a-zA-Z0-9.-]+\.(com|cn|ai|io)' "脚本不含真实 endpoint 主机名"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
