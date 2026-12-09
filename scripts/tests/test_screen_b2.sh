#!/usr/bin/env bash
# B2 验收测试：screen_b2.py —— 三判据广度筛 + 批次级验收。
#
# 对应 SPEC2.md §4 B2 验收标准：
#   - exit-status=0 的 rep ≥103（失败/缺失 ≤5；>5 触发 §6 R2）
#   - 每个成功 rep 有 output/report.json 与 output/llm-calls.txt
#   - 全批 run.log 中 `WARNING: --fuzz-time` 出现次数 = 0
#   - 全批 jar sha256 一致
#   - 筛出 deep5.txt 恰 5 对，三判据同时满足：
#       ①off 臂 3 轮中 ≥2 轮 totalSuccessStep>0
#       ②断点率 <90%
#       ③两臂链签名集合相同
#   - dataset/excluded.md 列出被排除的对与逐条排除理由
#
# 判据③是这组测试的重点：它挡住的是 11 月 QLExpress 那类事故——两臂实际跑了不同的链，
# 于是"full 臂 LLM 请求数反而更高"这种假象被当成结论。B1 的 chain_stability 是在
# --skip-fuzz 下测的，这里要在**真 fuzz** 的产物上再测一次。
#
# 用法：scripts/tests/test_screen_b2.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SC="$REPO_ROOT/scripts/screen_b2.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
nohas(){ if [ -f "$1" ] && grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

# mk_rep <workdir> <pair> <arm> <k> <exit> <totalSuccessStep> <步数> <断点数> <链: A|B|AB> <llm> [警告]
mk_rep() {
  local W="$1" P="$2" A="$3" K="$4" EX="$5" TSS="$6" NS="$7" NB="$8" CH="$9" LLM="${10}" WARN="${11:-}"
  local R="$W/tree/$P/$A/rep$K"; mkdir -p "$R/output"
  echo "$EX" > "$R/exit-status"
  echo "$SHA" > "$R/jar-sha256.txt"
  echo "deadbeef" > "$R/git-head.txt"
  printf '%s' "$LLM" > "$R/output/llm-calls.txt"
  python3 - "$R/output/report.json" "$TSS" <<'PY'
import json, sys
json.dump({"totalSuccessStep": int(sys.argv[2]), "analysisTime": 1000, "fuzzTime": 2000,
           "fuzzChainList": []}, open(sys.argv[1], "w"))
PY
  # projection.json 只有投影臂才产出；off 臂没有，判据②只看 full 臂
  if [ "$A" != "off" ]; then
    # python3 - 会占掉 argv[0]，故路径在 argv[1]、参数从 argv[2] 起
    python3 - "$R/output/projection.json" "$NS" "$NB" <<'PY'
import json, sys
path, n, b = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
steps = [{"kind": "UNKNOWN", "breakpoint": i < b} for i in range(n)]
json.dump([{"chainId": "c0", "steps": steps}], open(path, "w"))
PY
  fi
  python3 - "$R/output/puring-method-call-chain.json" "$CH" <<'PY'
import json, sys
spec = {"A": [["<X: void a()>", "<Y: void b()>"]],
        "B": [["<X: void a()>", "<Z: void c()>"]],
        "AB": [["<X: void a()>", "<Y: void b()>"], ["<X: void a()>", "<Z: void c()>"]]}[sys.argv[2]]
json.dump([{"chain": c, "vuls": ["V"]} for c in spec], open(sys.argv[1], "w"))
PY
  # 外层 rep 目录：batch_runner 的 run.log 落在这里，--fuzz-time 的告警也在这里
  mkdir -p "$W/$P--$A--r$K"
  { echo "[run] start"; [ -n "$WARN" ] && echo "WARNING: --fuzz-time=20000ms 低于 60s。短预算下…"; } \
    > "$W/$P--$A--r$K/run.log"
  echo "[inner] done" > "$R/run.log"
}

# mk_matrix <workdir> <pair...>  —— 两臂三轮，fuzz_time 60000
mk_matrix() {
  local W="$1"; shift
  python3 - "$W/dec-screen.json" "$@" <<'PY'
import json, sys
out, pairs = sys.argv[1], sys.argv[2:]
reps = [{"rep_id": f"{p}--{a}--r{k}", "pair_id": p, "client_repo": p.split("__")[0],
         "client_module": p.split("__")[0], "vuln_id": p.split("__")[1],
         "upstream_ga": f"g:a{i}", "expected_throwable": "None" if i % 4 == 0 else "java.io.IOException",
         "arm": a, "mode": a, "tag": None, "no_inject_constraints": False, "rep": k,
         "fuzz_time": 60000, "chains": 2, "retry": 1, "timeout_s": 2700, "skip_fuzz": False,
         "project": "Evaluation_Data/client-apps/x", "groundtruth": "Magneto/groundtruth",
         "mode_dir": f"tree/{p}/{a}", "rep_dir": f"tree/{p}/{a}/rep{k}"}
        for i, p in enumerate(pairs) for a in ("off", "full") for k in (1, 2, 3)]
json.dump({"experiment": "dec-screen", "spec_ref": "SPEC2.md §4 B2",
           "design": {"pairs": len(pairs), "arms": ["off", "full"], "reps": 3, "first_rep": 1,
                      "total_reps": len(reps), "fuzz_time": 60000, "chains": 2, "retry": 1,
                      "timeout_s": 2700, "skip_fuzz": False,
                      "layout": "<workdir>/tree/<pair_id>/<arm>/rep<k>"},
           "reps": reps}, open(out, "w"), indent=2, ensure_ascii=False)
PY
}

# mk_dataset <path> <pair...>
mk_dataset() {
  local f="$1"; shift
  echo "pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes" > "$f"
  local i=0 p
  for p in "$@"; do
    i=$((i+1))
    echo "$p,repo$i,mod$i,${p##*__},g:a$i,1.0,sig,cls,m,$( [ $((i % 4)) -eq 0 ] && echo None || echo java.io.IOException ),false,o,v,m,Evaluation_Data/client-apps/x,Magneto/groundtruth/x,ok,stable," >> "$f"
  done
}

nlines() { if [ -f "$1" ]; then grep -c . "$1" || true; else echo 0; fi; }

run_sc() { python3 "$SC" --workdir "$1" --matrix "$1/dec-screen.json" --dataset "$2" \
             --out-deep "$3" --out-excluded "$4" "${@:5}" >"$WORK/sc.log" 2>&1; }

echo "== 前置 =="
if [ -f "$SC" ]; then ok "screen_b2.py 存在"; else bad "screen_b2.py 存在"; fi

# ---------------------------------------------------------------------------
echo "== T-SC-1: 三判据全过的一对入选 deep，且判据值如实记录 =="
W="$WORK/w1"; mkdir -p "$W"; mk_matrix "$W" pA__CVE-1; mk_dataset "$WORK/d1.csv" pA__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pA__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pA__CVE-1 full "$k" 0 3 10 4 A 4     # 断点率 4/10 = 40% < 90%
done
# 只有 1 对参与，故 --n-deep 1：缺省 5 会因"通过数不足名额"走 §6 R10 的退出码 2
run_sc "$W" "$WORK/d1.csv" "$WORK/deep1.txt" "$WORK/exc1.md" --n-deep 1
check "退出码 0" "$?" "0"
check "deep 里恰 1 对" "$(grep -c . "$WORK/deep1.txt")" "1"
has "$WORK/deep1.txt" "pA__CVE-1" "入选的是 pA__CVE-1"
has "$WORK/exc1.md" "pA__CVE-1" "excluded.md 也记录了这一对（含三判据实测值）"

echo "== T-SC-2: 判据① —— off 臂只有 1/3 轮 totalSuccessStep>0 就排除 =="
W="$WORK/w2"; mkdir -p "$W"; mk_matrix "$W" pB__CVE-1; mk_dataset "$WORK/d2.csv" pB__CVE-1
mk_rep "$W" pB__CVE-1 off 1 0 3 0 0 A 5
mk_rep "$W" pB__CVE-1 off 2 0 0 0 0 A 5
mk_rep "$W" pB__CVE-1 off 3 0 0 0 0 A 5
for k in 1 2 3; do mk_rep "$W" pB__CVE-1 full "$k" 0 3 10 4 A 4; done
run_sc "$W" "$WORK/d2.csv" "$WORK/deep2.txt" "$WORK/exc2.md"
check "deep 为空" "$(nlines "$WORK/deep2.txt")" "0"
has "$WORK/exc2.md" "pB__CVE-1" "被排除的对点名在 excluded.md"
has "$WORK/exc2.md" "1/3" "排除理由给出了 off 臂的实际成功轮数（1/3）"

echo "== T-SC-3: 判据① 的边界 —— 2/3 轮成功即入选（≥2，不是 >2）=="
W="$WORK/w3"; mkdir -p "$W"; mk_matrix "$W" pC__CVE-1; mk_dataset "$WORK/d3.csv" pC__CVE-1
mk_rep "$W" pC__CVE-1 off 1 0 1 0 0 A 5
mk_rep "$W" pC__CVE-1 off 2 0 0 0 0 A 5
mk_rep "$W" pC__CVE-1 off 3 0 4 0 0 A 5
for k in 1 2 3; do mk_rep "$W" pC__CVE-1 full "$k" 0 3 10 4 A 4; done
run_sc "$W" "$WORK/d3.csv" "$WORK/deep3.txt" "$WORK/exc3.md"
check "2/3 轮成功 -> 入选" "$(grep -c . "$WORK/deep3.txt")" "1"

echo "== T-SC-4: 判据② —— 断点率恰好 90% 要排除（判据是严格小于）=="
W="$WORK/w4"; mkdir -p "$W"; mk_matrix "$W" pD__CVE-1 pE__CVE-1; mk_dataset "$WORK/d4.csv" pD__CVE-1 pE__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pD__CVE-1 off "$k" 0 2 0 0 A 5
  mk_rep "$W" pD__CVE-1 full "$k" 0 2 10 9 A 4     # 9/10 = 90%，不满足 <90%
  mk_rep "$W" pE__CVE-1 off "$k" 0 2 0 0 A 5
  mk_rep "$W" pE__CVE-1 full "$k" 0 2 100 89 A 4   # 89/100 = 89%，满足
done
run_sc "$W" "$WORK/d4.csv" "$WORK/deep4.txt" "$WORK/exc4.md"
if grep -qx pD__CVE-1 "$WORK/deep4.txt"; then bad "断点率 90% 的对被排除（实际入选）"
else ok "断点率 90% 的对被排除"; fi
if grep -qx pE__CVE-1 "$WORK/deep4.txt"; then ok "断点率 89% 的对入选"
else bad "断点率 89% 的对入选"; fi
has "$WORK/exc4.md" "90" "排除理由里带了断点率的实测数"

echo "== T-SC-5: 判据③ —— 两臂链签名集合不同即排除（QLExpress 那类事故）=="
W="$WORK/w5"; mkdir -p "$W"; mk_matrix "$W" pF__CVE-1; mk_dataset "$WORK/d5.csv" pF__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pF__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pF__CVE-1 full "$k" 0 3 10 4 B 4     # full 臂跑的是另一条链
done
run_sc "$W" "$WORK/d5.csv" "$WORK/deep5.txt" "$WORK/exc5.md"
check "两臂链不同 -> 排除" "$(nlines "$WORK/deep5.txt")" "0"
has "$WORK/exc5.md" "链签名" "排除理由点名是链签名不一致"

echo "== T-SC-6: 判据③ —— 同一臂内部跨轮不稳也算不一致（B1 的集合口径沿用）=="
W="$WORK/w6"; mkdir -p "$W"; mk_matrix "$W" pG__CVE-1; mk_dataset "$WORK/d6.csv" pG__CVE-1
mk_rep "$W" pG__CVE-1 off 1 0 2 0 0 A 5
mk_rep "$W" pG__CVE-1 off 2 0 2 0 0 B 5      # off 臂自己就不稳
mk_rep "$W" pG__CVE-1 off 3 0 2 0 0 A 5
for k in 1 2 3; do mk_rep "$W" pG__CVE-1 full "$k" 0 3 10 4 A 4; done
run_sc "$W" "$WORK/d6.csv" "$WORK/deep6.txt" "$WORK/exc6.md"
check "臂内跨轮不稳 -> 排除" "$(nlines "$WORK/deep6.txt")" "0"
# 集合口径不能被"链条数"替代：AB 是「A 的那条链 + B 的那条链」，条数从 1 变 2，
# 与 off 臂的 A 集合不同，故仍应排除（沿用 chain_signature.py 的集合口径）。
W="$WORK/w6b"; mkdir -p "$W"; mk_matrix "$W" pG2__CVE-1; mk_dataset "$WORK/d6b.csv" pG2__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pG2__CVE-1 off  "$k" 0 2 0 0 A  5
  mk_rep "$W" pG2__CVE-1 full "$k" 0 3 10 4 AB 4
done
run_sc "$W" "$WORK/d6b.csv" "$WORK/deep6b.txt" "$WORK/exc6b.md"
check "集合真的不同（A vs A+B）时仍排除，不按条数判" \
  "$(nlines "$WORK/deep6b.txt")" "0"

echo "== T-SC-7: 批次级验收 —— exit-status≠0 的轮数如实统计，且不计入判据① =="
W="$WORK/w7"; mkdir -p "$W"; mk_matrix "$W" pH__CVE-1; mk_dataset "$WORK/d7.csv" pH__CVE-1
mk_rep "$W" pH__CVE-1 off 1 1 2 0 0 A 5      # 崩溃轮：exit-status=1 但 report 里有成功步
mk_rep "$W" pH__CVE-1 off 2 0 2 0 0 A 5
mk_rep "$W" pH__CVE-1 off 3 0 0 0 0 A 5
for k in 1 2 3; do mk_rep "$W" pH__CVE-1 full "$k" 0 3 10 4 A 4; done
run_sc "$W" "$WORK/d7.csv" "$WORK/deep7.txt" "$WORK/exc7.md"
check "崩溃轮不算成功 -> 只有 1/3 有效成功轮 -> 排除" \
  "$(nlines "$WORK/deep7.txt")" "0"
has "$WORK/sc.log" "exit-status=0" "批次级统计打印了 exit-status=0 的轮数"
has "$WORK/sc.log" "1" "统计里有失败轮数"

echo "== T-SC-8: 失败/缺失轮 >5 -> 打印 §6 R2 触发提示（不是静默通过）=="
W="$WORK/w8"; mkdir -p "$W"
PAIRS=(); for i in 1 2 3; do PAIRS+=("p$i""__CVE-1"); done
mk_matrix "$W" "${PAIRS[@]}"; mk_dataset "$WORK/d8.csv" "${PAIRS[@]}"
for p in "${PAIRS[@]}"; do
  for k in 1 2 3; do mk_rep "$W" "$p" off "$k" 1 0 0 0 A 5; mk_rep "$W" "$p" full "$k" 0 3 10 4 A 4; done
done
run_sc "$W" "$WORK/d8.csv" "$WORK/deep8.txt" "$WORK/exc8.md" --min-ok-reps 15
has "$WORK/sc.log" "R2" "触发了 §6 R2 的提示"
RC=$(run_sc "$W" "$WORK/d8.csv" "$WORK/deep8b.txt" "$WORK/exc8b.md" --min-ok-reps 15; echo $?)
check "失败轮超限时非零退出（不得让不合格的批次喂给 B3）" "$RC" "1"

echo '== T-SC-9: WARNING: --fuzz-time 必须为 0，出现就点名是哪一轮 =='
W="$WORK/w9"; mkdir -p "$W"; mk_matrix "$W" pI__CVE-1; mk_dataset "$WORK/d9.csv" pI__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pI__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pI__CVE-1 full "$k" 0 3 10 4 A 4
done
mk_rep "$W" pI__CVE-1 off 2 0 2 0 0 A 5 "warn"    # 重写第 2 轮，带上告警
run_sc "$W" "$WORK/d9.csv" "$WORK/deep9.txt" "$WORK/exc9.md"
RC=$?
if [ "$RC" -ne 0 ]; then ok "出现 --fuzz-time 告警 -> 非零退出 (rc=$RC)"; else bad "出现 --fuzz-time 告警 -> 非零退出（rc=0）"; fi
has "$WORK/sc.log" "WARNING: --fuzz-time" "报错回显了告警原文"
has "$WORK/sc.log" "pI__CVE-1--off--r2" "报错点名了是哪一轮"

echo "== T-SC-10: jar sha256 跨全批一致，不一致即拒绝 =="
W="$WORK/w10"; mkdir -p "$W"; mk_matrix "$W" pJ__CVE-1; mk_dataset "$WORK/d10.csv" pJ__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pJ__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pJ__CVE-1 full "$k" 0 3 10 4 A 4
done
echo "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
  > "$W/tree/pJ__CVE-1/full/rep2/jar-sha256.txt"
run_sc "$W" "$WORK/d10.csv" "$WORK/deep10.txt" "$WORK/exc10.md"
RC=$?
if [ "$RC" -ne 0 ]; then ok "批次内出现两种 jar sha -> 非零退出 (rc=$RC)"; else bad "批次内出现两种 jar sha -> 非零退出（rc=0）"; fi
has "$WORK/sc.log" "jar" "报错点名是 jar 不一致"

echo "== T-SC-11: 成功 rep 缺 report.json 或 llm-calls.txt -> 点名并报失败 =="
W="$WORK/w11"; mkdir -p "$W"; mk_matrix "$W" pK__CVE-1; mk_dataset "$WORK/d11.csv" pK__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pK__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pK__CVE-1 full "$k" 0 3 10 4 A 4
done
rm "$W/tree/pK__CVE-1/off/rep2/output/llm-calls.txt"
run_sc "$W" "$WORK/d11.csv" "$WORK/deep11.txt" "$WORK/exc11.md"
has "$WORK/sc.log" "llm-calls.txt" "点名了缺失的产物"
has "$WORK/sc.log" "rep2" "点名了是哪一轮"

echo "== T-SC-12: 矩阵说 3 轮而实际只有 2 个 rep 目录 -> 非零退出（不得静默按 n=2 算）=="
W="$WORK/w12"; mkdir -p "$W"; mk_matrix "$W" pL__CVE-1; mk_dataset "$WORK/d12.csv" pL__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pL__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pL__CVE-1 full "$k" 0 3 10 4 A 4
done
rm -rf "$W/tree/pL__CVE-1/full/rep3"
run_sc "$W" "$WORK/d12.csv" "$WORK/deep12.txt" "$WORK/exc12.md"
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 rep -> 非零退出 (rc=$RC)"; else bad "缺 rep -> 非零退出（rc=0）"; fi
has "$WORK/sc.log" "rep3" "报错点名缺的是哪一轮"

echo "== T-SC-13: 通过的对多于 --n-deep 时按最大覆盖挑，且两次运行结果相同 =="
W="$WORK/w13"; mkdir -p "$W"
P13=(pM__CVE-1 pN__CVE-2 pO__CVE-3 pP__CVE-4)
mk_matrix "$W" "${P13[@]}"; mk_dataset "$WORK/d13.csv" "${P13[@]}"
for p in "${P13[@]}"; do
  for k in 1 2 3; do
    mk_rep "$W" "$p" off  "$k" 0 2 0 0 A 5
    mk_rep "$W" "$p" full "$k" 0 3 10 4 A 4
  done
done
run_sc "$W" "$WORK/d13.csv" "$WORK/deep13a.txt" "$WORK/exc13a.md" --n-deep 2
check "退出码 0" "$?" "0"
check "4 对全过判据时只挑 --n-deep=2 对" "$(grep -c . "$WORK/deep13a.txt")" "2"
run_sc "$W" "$WORK/d13.csv" "$WORK/deep13b.txt" "$WORK/exc13b.md" --n-deep 2
if diff -q "$WORK/deep13a.txt" "$WORK/deep13b.txt" >/dev/null; then ok "两次运行挑选结果相同"
else bad "两次运行挑选结果相同"; fi
has "$WORK/exc13a.md" "名额" "落选的对说明了是名额限制而非判据不过"

echo "== T-SC-14: 通过的对不足 --n-deep 时不硬凑，明示触发 §6 R10 ② =="
W="$WORK/w14"; mkdir -p "$W"; mk_matrix "$W" pQ__CVE-1; mk_dataset "$WORK/d14.csv" pQ__CVE-1
for k in 1 2 3; do
  mk_rep "$W" pQ__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pQ__CVE-1 full "$k" 0 3 10 4 A 4
done
run_sc "$W" "$WORK/d14.csv" "$WORK/deep14.txt" "$WORK/exc14.md" --n-deep 5
check "只有 1 对通过就只写 1 行" "$(grep -c . "$WORK/deep14.txt")" "1"
has "$WORK/sc.log" "R10" "提示了 §6 R10（轮数保持 20 不减，案例数降到实际可得）"

echo "== T-SC-15: excluded.md 逐对给出三判据的实测值 =="
has "$WORK/exc4.md" "off_success" "有判据①的实测值"
has "$WORK/exc4.md" "breakpoint_rate" "有判据②的实测值"
has "$WORK/exc4.md" "chain_sig" "有判据③的实测值"
# 每对一行主记录 + 逐条理由，不能只给一个"未通过"
NL=$(grep -c '^- ' "$WORK/exc4.md" 2>/dev/null || echo 0)
if [ "$NL" -ge 2 ]; then ok "两对各有逐条记录（实得 $NL 行）"; else bad "两对各有逐条记录（实得 $NL 行）"; fi

echo "== T-SC-16: --exclude-pair 把该对移出 cohort，批次级判据在剩余对上评估 =="
# 这是"接受并披露"的编码方式：不是把 --max-bad-reps 从 5 抬到 6 让数字过关，
# 而是显式声明"这一对不在本次 cohort 里、理由如下"，于是 102/102 全 ok 是真实读数，
# 且排除理由留在命令行与 excluded.md 两处，谁都改不掉。
W="$WORK/w16"; O="$WORK/out16"; mkdir -p "$W"
mk_matrix "$W" pA__CVE-1 pBad__CVE-9
mk_dataset "$WORK/d16.csv" pA__CVE-1 pBad__CVE-9
for k in 1 2 3; do
  mk_rep "$W" pA__CVE-1 off  "$k" 0 2 0 0 A 5
  mk_rep "$W" pA__CVE-1 full "$k" 0 3 10 4 A 4
  mk_rep "$W" pBad__CVE-9 off  "$k" 1 0 0 0 A 5    # 确定性失败
  mk_rep "$W" pBad__CVE-9 full "$k" 1 0 10 4 A 4
done
# 不排除时：6 轮里 3 轮失败 > 5？不，这里 bad=6 > 5 -> 应当 rc=1
python3 "$SC" --workdir "$W" --matrix "$W/dec-screen.json" --dataset "$WORK/d16.csv" \
  --out-deep "$WORK/deep16a.txt" --out-excluded "$WORK/exc16a.md" --n-deep 1 >"$WORK/16a.log" 2>&1
RC=$?
if [ "$RC" -eq 1 ]; then ok "不排除时批次级判据拦住（rc=1）"; else bad "不排除时批次级判据拦住（实际 rc=$RC）"; fi
python3 "$SC" --workdir "$W" --matrix "$W/dec-screen.json" --dataset "$WORK/d16.csv" \
  --out-deep "$WORK/deep16.txt" --out-excluded "$WORK/exc16.md" --n-deep 1 \
  --exclude-pair 'pBad__CVE-9=确定性失败于上游 FuzzContext.getContext 的 assertNotNull' \
  >"$WORK/16.log" 2>&1
check "排除后退出码 0" "$?" "0"
# 剩下的 1 对仍有**两臂**各 3 轮 = 6 轮，故分母是 6 而不是 3
check "cohort 只剩 1 对，其 6 轮全 ok（被排除对的 6 轮不进分母）" \
  "$(grep -o 'exit-status=0 的 rep [0-9]*/[0-9]*' "$WORK/16.log" | head -1)" "exit-status=0 的 rep 6/6"
noent_p() { if grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
noent_p "$WORK/deep16.txt" "pBad__CVE-9" "被排除的对不会进 deep"
has "$WORK/exc16.md" "pBad__CVE-9" "excluded.md 仍记录了被排除的对"
has "$WORK/exc16.md" "assertNotNull" "excluded.md 带上了排除理由原文"
has "$WORK/16.log" "pBad__CVE-9" "筛选日志里点名了排除"

echo "== T-SC-17: 排除一个矩阵里没有的 pair -> 非零退出（拼写错误必须被发现）=="
python3 "$SC" --workdir "$W" --matrix "$W/dec-screen.json" --dataset "$WORK/d16.csv" \
  --out-deep "$WORK/deep17.txt" --out-excluded "$WORK/exc17.md" --n-deep 1 \
  --exclude-pair 'pTypo__CVE-1=理由' >"$WORK/17.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "排除不存在的对 -> 非零退出 (rc=$RC)"; else bad "排除不存在的对 -> 非零退出（rc=0）"; fi
has "$WORK/17.log" "pTypo__CVE-1" "报错点名了那个 id"

echo "== T-SC-18: --exclude-pair 缺少 =理由 -> 非零退出（不留无名排除）=="
python3 "$SC" --workdir "$W" --matrix "$W/dec-screen.json" --dataset "$WORK/d16.csv" \
  --out-deep "$WORK/deep18.txt" --out-excluded "$WORK/exc18.md" --n-deep 1 \
  --exclude-pair 'pBad__CVE-9' >"$WORK/18.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "无理由的排除被拒绝 (rc=$RC)"; else bad "无理由的排除被拒绝（rc=0）"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
