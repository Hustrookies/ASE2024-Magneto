#!/usr/bin/env bash
# B1 验收测试：make_skipfuzz_queue.py —— 由 dataset_v1.csv 生成 batch_runner 的队列。
#
# 为什么这个脚本必须自己校验路径字符集：batch_runner.sh 的队列第二字段是**直接进 bash -c**
# 的（它的设计意图就是任意 shell），不做转义。B1 的队列由 Evaluation_Data 的客户端路径生成，
# 一个含 $( ) 或反引号的目录名就会变成代码执行。校验责任在生成方——这是 B0 评审的裁定。
#
# 另两条不可让步的性质：
#   - 每轮命令末尾必须接 clean_run_dir.sh 并保留原 rc：252 轮 × 82 MB = 20 GB > 15 GB 可用磁盘，
#     不边跑边清就会在中途把盘写满；而清理失败不得掩盖实验本身的退出码。
#   - rep_id 必须对 batch_runner 安全（不含 /、不以 - 开头），否则会在 workdir 下建出嵌套目录。
#
# 用法：scripts/tests/test_make_queue.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MQ="$REPO_ROOT/scripts/make_skipfuzz_queue.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
nohas(){ if grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }

HEADER="pair_id,client_repo,client_module,vuln_id,upstream_ga,affected_versions,vul_method_signature,testcase_class,testcase_method,expected_throwable,validate_return_value,ours_result,vesta_result,mimicry_result,client_source_path,groundtruth_path,build_status,chain_stability,notes"

# 造一个最小可用的数据集 + 对应的客户端源码目录
mk_dataset() {   # mk_dataset <csv 路径> <仓库根>
  local csv="$1" root="$2"
  echo "$HEADER" > "$csv"
  local i
  for i in 1 2 3; do
    mkdir -p "$root/Evaluation_Data/client-apps/app$i" "$root/Magneto/groundtruth/CVE-$i"
    echo "app${i}__CVE-$i,app$i,app$i,CVE-$i,g:a$i,1.0,sig,cls,m,None,false,o,v,m,Evaluation_Data/client-apps/app$i,Magneto/groundtruth/CVE-$i,pending,pending," >> "$csv"
  done
  # 一个多级客户端路径（真实数据里有 17 个这样的）
  mkdir -p "$root/Evaluation_Data/client-apps/ninja/ninja-core" "$root/Magneto/groundtruth/IO-611"
  echo "ninja+ninja-core__IO-611,ninja,ninja/ninja-core,IO-611,g:a,1.0,sig,cls,m,None,false,o,v,m,Evaluation_Data/client-apps/ninja/ninja-core,Magneto/groundtruth/IO-611,pending,pending," >> "$csv"
}

echo "== 前置 =="
if [ -f "$MQ" ]; then ok "make_skipfuzz_queue.py 存在"; else bad "make_skipfuzz_queue.py 存在"; fi

echo "== T-MQ-1: 4 个 pair × 3 轮 -> 12 行 TSV，rep_id 形如 <pair_id>--r<k> =="
mk_dataset "$WORK/d1.csv" "$WORK/r1"
python3 "$MQ" --dataset "$WORK/d1.csv" --repo-root "$WORK/r1" --out "$WORK/q1.tsv" >"$WORK/q1.log" 2>&1
check "退出码 0" "$?" "0"
check "12 行" "$(wc -l < "$WORK/q1.tsv")" "12"
check "每行都是 <rep_id>\\t<命令> 两字段" "$(awk -F'\t' 'NF!=2' "$WORK/q1.tsv" | wc -l)" "0"
check "rep_id 去重后仍 12 个" "$(cut -f1 "$WORK/q1.tsv" | sort -u | wc -l)" "12"
check "多级客户端的 rep_id 用 + 而非 /" "$(grep -c '^ninja+ninja-core__IO-611--r' "$WORK/q1.tsv")" "3"
if cut -f1 "$WORK/q1.tsv" | grep -q '/'; then bad "rep_id 不含 /（含 / 会在 workdir 下建嵌套目录）"; else ok "rep_id 不含 /"; fi

echo "== T-MQ-2: 命令必须是 --skip-fuzz 的静态分析，且路径为绝对路径 =="
CMD=$(head -1 "$WORK/q1.tsv" | cut -f2)
has "$WORK/q1.tsv" "--skip-fuzz" "命令带 --skip-fuzz（B1 不 fuzz、不花 LLM 钱）"
has "$WORK/q1.tsv" "--mode off" "命令用 off 模式（只做静态分析，不算投影，最省时）"
has "$WORK/q1.tsv" "--reps 1" "命令是 --reps 1（每轮一个 rep，便于断点续跑）"
case "$CMD" in
  *"--project '/"*) ok "--project 是带引号的绝对路径（脚本会先 cd 进 rep 目录，相对路径必然找不到）" ;;
  *) bad "--project 是带引号的绝对路径（实得: $(echo "$CMD" | grep -o -- "--project [^ ]*" | head -1)）" ;;
esac
has "$WORK/q1.tsv" "-vul\|--cve" "命令带上了漏洞 id"

echo "== T-MQ-3: 每轮末尾接 clean_run_dir.sh，且不吞掉实验本身的退出码 =="
has "$WORK/q1.tsv" "clean_run_dir.sh" "命令里调了 clean_run_dir.sh（252 轮 × 82 MB 装不下 15 GB 磁盘）"
# 保留 rc 的写法：先记住 $?，清理后再 exit 回去
if grep -q 'rc=\$?' "$WORK/q1.tsv" && grep -q 'exit \$rc' "$WORK/q1.tsv"; then
  ok "清理前记下 rc、清理后 exit \$rc（清理失败不得掩盖实验退出码）"
else
  bad "清理前记下 rc、清理后 exit \$rc"
fi

echo "== T-MQ-4: 路径含 shell 元字符 -> 拒绝生成并点名 =="
echo "$HEADER" > "$WORK/d2.csv"
mkdir -p "$WORK/r2/Evaluation_Data/client-apps/evil\$(touch PWNED)"
echo "evil__CVE-1,evil,evil\$(touch PWNED),CVE-1,g:a,1.0,sig,cls,m,None,false,o,v,m,Evaluation_Data/client-apps/evil\$(touch PWNED),Magneto/groundtruth/CVE-1,pending,pending," >> "$WORK/d2.csv"
python3 "$MQ" --dataset "$WORK/d2.csv" --repo-root "$WORK/r2" --out "$WORK/q2.tsv" >"$WORK/q2.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "含 \$( ) 的路径 -> 非零退出 (rc=$RC)"; else bad "含 \$( ) 的路径 -> 非零退出（实际 rc=0，队列里就是可执行的命令注入）"; fi
has "$WORK/q2.log" "CVE-1" "报错点名出问题的 pair"
has "$WORK/q2.log" "字符" "报错说明是字符集问题"
if [ -f "$WORK/q2.tsv" ] && [ -s "$WORK/q2.tsv" ]; then bad "拒绝时不产出队列文件"; else ok "拒绝时不产出队列文件"; fi

echo "== T-MQ-5: 客户端源码目录不存在 -> 拒绝（跑了必然失败，白占机时）=="
echo "$HEADER" > "$WORK/d3.csv"
echo "ghost__CVE-1,ghost,ghost,CVE-1,g:a,1.0,sig,cls,m,None,false,o,v,m,Evaluation_Data/client-apps/ghost,Magneto/groundtruth/CVE-1,pending,pending," >> "$WORK/d3.csv"
mkdir -p "$WORK/r3/Evaluation_Data/client-apps"
python3 "$MQ" --dataset "$WORK/d3.csv" --repo-root "$WORK/r3" --out "$WORK/q3.tsv" >"$WORK/q3.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "源码缺失 -> 非零退出 (rc=$RC)"; else bad "源码缺失 -> 非零退出（实际 rc=0）"; fi
has "$WORK/q3.log" "ghost" "报错点名缺失的客户端"

echo "== T-MQ-6: --pairs 只选子集，--reps / --first-rep 可调 =="
printf 'app1__CVE-1\napp2__CVE-2\n' > "$WORK/subset.txt"
python3 "$MQ" --dataset "$WORK/d1.csv" --repo-root "$WORK/r1" --out "$WORK/q6.tsv" \
          --pairs "$WORK/subset.txt" --reps 2 >/dev/null 2>&1
check "子集 2 pair × 2 轮 = 4 行" "$(wc -l < "$WORK/q6.tsv")" "4"
check "只含选中的 pair" "$(cut -f1 "$WORK/q6.tsv" | sed 's/--r[0-9]*$//' | sort -u | tr '\n' ' ')" "app1__CVE-1 app2__CVE-2 "
# --first-rep 用来分批：先跑全部对的 r1 量通过率，再只对通过的子集跑 r2/r3。
python3 "$MQ" --dataset "$WORK/d1.csv" --repo-root "$WORK/r1" --out "$WORK/q6b.tsv" \
          --pairs "$WORK/subset.txt" --reps 2 --first-rep 2 >/dev/null 2>&1
check "--first-rep 2 --reps 2 -> r2 与 r3" "$(cut -f1 "$WORK/q6b.tsv" | grep -o -- '--r[0-9]*$' | sort -u | tr '\n' ' ')" "--r2 --r3 "
check "--first-rep 2 不产生 r1" "$(cut -f1 "$WORK/q6b.tsv" | grep -c -- '--r1$')" "0"
python3 "$MQ" --dataset "$WORK/d1.csv" --repo-root "$WORK/r1" --out "$WORK/q6c.tsv" --first-rep 0 >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "--first-rep 0 被拒绝 (rc=$RC)"; else bad "--first-rep 0 被拒绝（实际 rc=0）"; fi

echo "== T-MQ-7: 两次生成 diff 为空 =="
python3 "$MQ" --dataset "$WORK/d1.csv" --repo-root "$WORK/r1" --out "$WORK/q7.tsv" >/dev/null 2>&1
if diff -q "$WORK/q1.tsv" "$WORK/q7.tsv" >/dev/null; then ok "确定性：两次生成逐字节相同"; else bad "确定性：两次生成逐字节相同"; fi

echo "== T-MQ-8: 真实 dataset_v1.csv -> 84 × 3 = 252 行，全部 rep_id 安全 =="
REAL="$REPO_ROOT/dataset/dataset_v1.csv"
if [ -f "$REAL" ]; then
  python3 "$MQ" --dataset "$REAL" --out "$WORK/qreal.tsv" >"$WORK/qreal.log" 2>&1
  check "真实数据退出码 0" "$?" "0"
  check "252 行" "$(wc -l < "$WORK/qreal.tsv")" "252"
  N_BAD=$(cut -f1 "$WORK/qreal.tsv" | grep -cE '(^/)|(^-)|(/\.\.)|(^r[0-9]+$)' || true)
  check "rep_id 全部对 batch_runner 安全" "$N_BAD" "0"
  # 命令字段里不得出现未加引号的裸路径（含空格会断词）
  N_SPACE=$(cut -f2 "$WORK/qreal.tsv" | grep -c -- '--project [^"'"'"']*[[:space:]]' || true)
  check "--project 的值都带引号或不含空格" "$N_SPACE" "0"
else
  echo "  （跳过：$REAL 尚未生成）"
fi

echo "== T-MQ-9: --groundtruth 必须是根目录，不是本漏洞的子目录（12/8 试点踩到的真 bug）=="
# TestCaseService.getAllDataDir() 列的是 ground-truth-path 的**直接子目录**再逐个读 metainfo.json。
# 传成 <root>/<vuln> 会去 <root>/<vuln>/src 里找 metainfo.json，抛
# "Metainfo file is not exist: .../src"，整轮直接失败。
GT=$(head -1 "$WORK/q1.tsv" | cut -f2 | grep -o -- "--groundtruth '[^']*'" | sed "s/--groundtruth '//;s/'$//")
case "$GT" in
  */CVE-1) bad "--groundtruth 不是漏洞子目录（实得 $GT）" ;;
  *)       ok "--groundtruth 是根目录而非漏洞子目录（$GT）" ;;
esac
if [ -d "$GT" ]; then ok "--groundtruth 指向的目录存在"; else bad "--groundtruth 指向的目录存在（实得 $GT）"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
