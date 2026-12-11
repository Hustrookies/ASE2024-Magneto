#!/usr/bin/env bash
# B2 验收测试：collect_screen_evidence.py —— 把批跑产物里**该入库的那部分**归集成证据目录。
#
# 为什么要单独一个脚本而不是手抄 cp：批跑根目录里 64 MB 是 frozen.jar、每个 rep 还有
# report.html / projection.json / gpt-cache.json 等原始产物，全量入库会把几十 MB 二进制
# 塞进版本控制；而只入库聚合产物的话，"该拷哪些、拷漏了没有"必须由脚本判定而不是靠人眼。
# 判据是**矩阵**：dec-screen.json 里出现的每个 (pair, arm) 都必须有 summary.json，
# 缺一个就非零退出——静默拷一半的证据目录比没有证据目录更危险。
#
# 用法：scripts/tests/test_collect_evidence.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CE="$REPO_ROOT/scripts/collect_screen_evidence.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if [ -f "$1" ] && grep -q -e "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }
noent(){ if [ -e "$1" ]; then bad "$2"; else ok "$2"; fi; }

mk_batch() {   # mk_batch <workdir> <pair>...
  local W="$1"; shift
  mkdir -p "$W"
  printf 'rep\tok\t0\t100\n' > "$W/status.tsv"
  printf 'jar_sha256 %s\ngit_head deadbeef\n' aaaa > "$W/MANIFEST"
  printf 'checked_at,reps_done,balance_raw,gate_yuan\n2026-12-09T00:00:00,0,9.44,3.5\n' > "$W/cost-ledger.csv"
  echo "64MB-of-jar-bytes" > "$W/frozen.jar"
  local p a k
  for p in "$@"; do
    for a in off full; do
      for k in 1 2 3; do
        mkdir -p "$W/tree/$p/$a/rep$k/output"
        echo '{"reps_requested":3}' > "$W/tree/$p/$a/summary.json"
        echo "mode,rep" > "$W/tree/$p/$a/steps.csv"
        echo "mode,rep" > "$W/tree/$p/$a/chains.csv"
        echo '{"big":true}' > "$W/tree/$p/$a/rep$k/output/report.html"
      done
      mkdir -p "$W/$p--$a--r1"; echo "outer log" > "$W/$p--$a--r1/run.log"
    done
  done
  python3 - "$W/matrix.json" "$@" <<'PY'
import json, sys
out, pairs = sys.argv[1], sys.argv[2:]
reps = [{"rep_id": f"{p}--{a}--r{k}", "pair_id": p, "arm": a, "mode": a, "rep": k,
         "fuzz_time": 60000} for p in pairs for a in ("off", "full") for k in (1, 2, 3)]
json.dump({"experiment": "dec-screen", "design": {"pairs": len(pairs), "arms": ["off", "full"],
           "reps": 3, "total_reps": len(reps), "fuzz_time": 60000}, "reps": reps},
          open(out, "w"), indent=2, ensure_ascii=False)
PY
}

echo "== 前置 =="
if [ -f "$CE" ]; then ok "collect_screen_evidence.py 存在"; else bad "collect_screen_evidence.py 存在"; fi

echo "== T-CE-1: 归集聚合产物与批次溯源文件，且不带进大文件 =="
W="$WORK/w1"; O="$WORK/out1"; mk_batch "$W" pA__CVE-1 pB__CVE-2
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" >"$WORK/1.log" 2>&1
check "退出码 0" "$?" "0"
check "两对 × 两臂 = 4 份 summary.json" "$(find "$O" -name summary.json | wc -l)" "4"
check "steps.csv 同样 4 份" "$(find "$O" -name steps.csv | wc -l)" "4"
[ -f "$O/status.tsv" ]   && ok "status.tsv 已归集"   || bad "status.tsv 已归集"
[ -f "$O/MANIFEST" ]     && ok "MANIFEST 已归集"     || bad "MANIFEST 已归集"
[ -f "$O/cost-ledger.csv" ] && ok "cost-ledger.csv 已归集" || bad "cost-ledger.csv 已归集"
noent "$O/frozen.jar" "frozen.jar（64 MB）没有被拷进证据目录"
check "没有任何 rep 级原始产物被拷入" "$(find "$O" -path '*rep*' | wc -l)" "0"
SZ=$(du -sk "$O" | cut -f1)
if [ "$SZ" -lt 200 ]; then ok "证据目录总量 ${SZ} KB < 200 KB（可入库）"; else bad "证据目录总量 ${SZ} KB < 200 KB"; fi

echo "== T-CE-2: 矩阵声称的 (pair, arm) 缺 summary.json -> 非零退出，不静默拷一半 =="
W="$WORK/w2"; O="$WORK/out2"; mk_batch "$W" pA__CVE-1 pB__CVE-2
rm "$W/tree/pB__CVE-2/full/summary.json"
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" >"$WORK/2.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "缺 summary.json -> 非零退出 (rc=$RC)"; else bad "缺 summary.json -> 非零退出（rc=0）"; fi
has "$WORK/2.log" "pB__CVE-2" "报错点名了缺的是哪一对哪一臂"
# 光看 rc≠0 是不够的：不做前置校验时 shutil.copy2 会以 FileNotFoundError 崩掉，
# rc 同样是 1、traceback 里同样含 pair 名，上面两条断言照样通过。
# 真正的区别是**前置校验不会留下半成品输出目录**，且报错是人话而不是 traceback。
noent "$O" "缺证据时不产出任何输出目录（半成品目录比没有更危险）"
if grep -q 'Traceback' "$WORK/2.log"; then bad "报错是校验信息而非 Python traceback"
else ok "报错是校验信息而非 Python traceback"; fi
has "$WORK/2.log" "拒绝归集" "报错说明了是拒绝归集而不是拷贝中途失败"

echo "== T-CE-3: 写出 INDEX.md，记下 jar sha 与 git head（证据的可追溯性）=="
W="$WORK/w3"; O="$WORK/out3"; mk_batch "$W" pA__CVE-1
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" >/dev/null 2>&1
has "$O/INDEX.md" "aaaa" "INDEX.md 记了 jar sha256"
has "$O/INDEX.md" "deadbeef" "INDEX.md 记了 git head"
has "$O/INDEX.md" "60000" "INDEX.md 记了 fuzz_time（60 s 预算是本月结论的前提）"
has "$O/INDEX.md" "本文实测" "INDEX.md 带了三方口径披露的指向（B1 的纪律沿用）"

echo "== T-CE-4: 幂等 —— 重复归集结果相同，不残留上一次归集出的多余文件 =="
# 幂等的语义是"收集器清掉**自己产出**的东西"，不是"把输出目录清成只剩自己写的文件"。
# 后者会连带删掉 PREREG.md / RESULTS.md 这些同目录下的手写产物（见 T-CE-9）。
W="$WORK/w4"; O="$WORK/out4"; mk_batch "$W" pA__CVE-1
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" >/dev/null 2>&1
find "$O" -type f | sort > "$WORK/list1"
mkdir -p "$O/tree/pStale__CVE-9/off"; echo x > "$O/tree/pStale__CVE-9/off/summary.json"
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" >/dev/null 2>&1
find "$O" -type f | sort > "$WORK/list2"
noent "$O/tree/pStale__CVE-9" "上一次归集残留的 pair 目录被清掉了"
if diff -q "$WORK/list1" "$WORK/list2" >/dev/null; then ok "两次归集的文件清单相同"
else bad "两次归集的文件清单相同"; diff "$WORK/list1" "$WORK/list2" | head -4; fi

echo "== T-CE-5: workdir / 矩阵缺失 -> 非零退出 =="
python3 "$CE" --workdir "$WORK/nope" --matrix "$W/matrix.json" --out "$WORK/o5" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "workdir 缺失 (rc=$RC)"; else bad "workdir 缺失 -> 非零退出（rc=0）"; fi
python3 "$CE" --workdir "$W" --matrix "$WORK/nope.json" --out "$WORK/o5b" >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "矩阵缺失 (rc=$RC)"; else bad "矩阵缺失 -> 非零退出（rc=0）"; fi

echo "== T-CE-6: --experiment 剖面 —— 索引文案必须属于该阶段，不得自我否认 =="
# 收集器的价值在两处：完整性闸门（矩阵里每个 (pair,arm) 都要有 summary.json）与
# "只归集可聚合产物"的策略。这两处与阶段无关，可以复用。
# 但 INDEX.md 的文案是 B2 专属的（标题、选样来源、指向 excluded.md 的交叉引用、
# "60 s 是本月结论的前提"）。直接拿去归集 D3 会得到一份**自我否认**的索引：
# 目录叫 experiments/dec-deep/，里面却写着"B2 广度筛""来源 dataset/screen18.txt"。
W="$WORK/w6"; O="$WORK/out6"; mk_batch "$W" pA__CVE-1
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" --experiment dec-deep >/dev/null 2>&1
check "--experiment dec-deep 退出码 0" "$?" "0"
has "$O/INDEX.md" "深度消融" "索引标题属于 B3 深度消融"
# 文件不存在时必须判失败：`[ -f ] && grep -q` 在文件缺失时短路成 false，
# 断言会空过——B2 就因为这个把"报错方式是校验信息"验成了假绿。
nohas(){ if [ ! -f "$1" ]; then bad "$3（文件 $1 不存在，断言无意义）"
         elif grep -q -e "$2" "$1" 2>/dev/null; then bad "$3"; else ok "$3"; fi; }
nohas "$O/INDEX.md" "screen18" "不再声称选样来源是 screen18.txt"
nohas "$O/INDEX.md" "广度筛" "不再自称 B2 广度筛"
has "$O/INDEX.md" "deep5" "改为指向 deep5.txt"
has "$O/INDEX.md" "PREREG" "指向 PREREG.md（判定规则是预注册的）"
# 缺省必须保持 B2 原文案，否则已入库的 experiments/dec-screen/INDEX.md 无法再逐字重生成
O2="$WORK/out6b"
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O2" >/dev/null 2>&1
has "$O2/INDEX.md" "广度筛" "缺省仍是 B2 广度筛文案"
has "$O2/INDEX.md" "screen18" "  且仍指向 screen18.txt"

echo "== T-CE-7: 未知 --experiment -> 非零退出（不得静默退回缺省文案）=="
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$WORK/out7" \
        --experiment dec-nope >/dev/null 2>&1
RC=$?; if [ "$RC" -ne 0 ]; then ok "未知剖面 -> 非零退出 (rc=$RC)"; else bad "未知剖面 -> 非零退出（rc=0）"; fi
noent "$WORK/out7" "  且不产出目录"

echo "== T-CE-8: dec-budget 剖面不得沿用「60 s 是本月结论的前提」这句话 =="
# D4 用的是 600 s 生产预算；把 B2 那句"60 s 是本月结论的前提、20—40 s 被判定为不具判别力"
# 原样搬到 600 s 的目录里，会让读者以为该目录也是 60 s 跑的。
W8="$WORK/w8"; O8="$WORK/out8"; mk_batch "$W8" pA__CVE-1
python3 - "$W8/matrix.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["design"]["fuzz_time"] = 600000
for r in d["reps"]:
    r["fuzz_time"] = 600000
json.dump(d, open(sys.argv[1], "w"), indent=2, ensure_ascii=False)
PY
python3 "$CE" --workdir "$W8" --matrix "$W8/matrix.json" --out "$O8" --experiment dec-budget >/dev/null 2>&1
check "dec-budget 剖面退出码 0" "$?" "0"
has "$O8/INDEX.md" "600000" "索引记的是 600000 ms"
nohas "$O8/INDEX.md" "本月结论的前提" "不再声称 60 s 是本月结论的前提"
has "$O8/INDEX.md" "生产预算" "改称生产预算对照"
has "$O8/INDEX.md" "budget3" "指向 budget3.txt"

echo "== T-CE-9: 归集不得删掉输出目录里已有的非归集产物（PREREG.md）=="
# collect() 为了幂等会 shutil.rmtree(out)。B2 时 out 是空目录，无所谓；
# 但 B3 的 experiments/dec-deep/ 里**已经放着 PREREG.md**——那是整个 B3 最重要的产物，
# 而验收标准第 1 条要靠 `git log -1 --format=%ct -- experiments/dec-deep/PREREG.md`
# 取它的时间戳。归集证据把它删了，等于亲手销毁预注册的证据链。
# 幂等仍然要保：清的是 tree/ 与归集的那几个根文件，不是整个输出目录。
W="$WORK/w9"; O="$WORK/out9"; mk_batch "$W" pA__CVE-1 pB__CVE-2
mkdir -p "$O"
echo "# 预注册文件，不得被删" > "$O/PREREG.md"
echo "手写说明" > "$O/NOTES.md"
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" --experiment dec-deep >/dev/null 2>&1
check "含既有文件时归集退出码 0" "$?" "0"
has "$O/PREREG.md" "预注册文件" "PREREG.md 未被删除"
has "$O/NOTES.md" "手写说明" "其他既有文件也未被删除"
check "tree/ 仍被正确填充（4 份 summary.json）" "$(find "$O/tree" -name summary.json | wc -l)" "4"
[ -f "$O/INDEX.md" ] && ok "INDEX.md 仍生成" || bad "INDEX.md 仍生成"
# 幂等仍要成立：tree/ 里上一次残留的、已不在设计内的 pair 必须被清掉
mkdir -p "$O/tree/pStale__CVE-9/off"; echo x > "$O/tree/pStale__CVE-9/off/summary.json"
echo "上一次的脏内容" > "$O/status.tsv"     # 污染一个收集器自己产出的文件
python3 "$CE" --workdir "$W" --matrix "$W/matrix.json" --out "$O" --experiment dec-deep >/dev/null 2>&1
noent "$O/tree/pStale__CVE-9" "tree/ 下已不在设计里的 pair 被清掉（幂等未失效）"
if grep -q "上一次的脏内容" "$O/status.tsv" 2>/dev/null; then
  bad "被污染的 status.tsv 已用本批次的真实内容覆盖"
else
  ok "被污染的 status.tsv 已用本批次的真实内容覆盖"
fi
has "$O/PREREG.md" "预注册文件" "  且 PREREG.md 依然健在"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
