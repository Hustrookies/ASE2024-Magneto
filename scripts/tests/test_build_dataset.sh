#!/usr/bin/env bash
# B1 验收测试：build_dataset_v1.py —— 三方 result.json 归一化求交集 + metainfo 补字段。
#
# 对应 SPEC2.md §4 B1 验收标准：
#   - dataset_v1.csv = 表头 + 84 行 × 19 列
#   - client_repo/client_module/vuln_id/upstream_ga/ours_result/vesta_result/mimicry_result 七列零空值
#   - 构建脚本打印的三方交集 = 84
#   - 从空目录重跑，产出与已提交版本 diff 为空
#
# 为什么必须有 fixture 那一半：真实数据只能验证「结果是 84」，验证不了归一化逻辑本身。
# ours-evaluate 是 <客户端>/<漏洞>/，vesta 与 mimicry 是 <漏洞>/<客户端>/——方向相反，
# 而客户端路径可以多级（ninja/ninja-core、CarStoreApi/account/account-web）。
# 写反方向在真实数据上会**恰好**也得到 84（因为三方各自都是 84 且一一对应），
# 只有 fixture 里放一个「只在 ours 出现」的对，才能证明交集真的是交集。
#
# 用法：scripts/tests/test_build_dataset.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BD="$REPO_ROOT/scripts/build_dataset_v1.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

# csv 取值：col <文件> <列名> <行号(不含表头,从1起)>
col() { python3 -c "
import csv,sys
rows=list(csv.DictReader(open(sys.argv[1])))
print(rows[int(sys.argv[3])-1][sys.argv[2]])
" "$1" "$2" "$3"; }
nrows() { python3 -c "
import csv,sys; print(sum(1 for _ in csv.DictReader(open(sys.argv[1]))))" "$1"; }
ncols() { head -1 "$1" | awk -F',' '{print NF}'; }

echo "== 前置 =="
if [ -f "$BD" ]; then ok "build_dataset_v1.py 存在"; else bad "build_dataset_v1.py 存在"; fi

# ---------------------------------------------------------------- fixture 假仓库
FR="$WORK/fakerepo"
mkdir -p "$FR/Evaluation_Data/client-apps/ninja/ninja-core"
mkdir -p "$FR/Magneto/groundtruth/IO-611"
echo '<project/>' > "$FR/Evaluation_Data/client-apps/ninja/ninja-core/pom.xml"
# 三方都有的对：ninja/ninja-core × IO-611（注意 vesta/mimicry 是反向布局）
mkdir -p "$FR/Evaluation_Data/ours-evaluate/ninja/ninja-core/IO-611"
mkdir -p "$FR/Evaluation_Data/vesta-evaluate/IO-611/ninja/ninja-core"
mkdir -p "$FR/Evaluation_Data/mimicry-evaluate/IO-611/ninja/ninja-core"
for d in ours-evaluate/ninja/ninja-core/IO-611 vesta-evaluate/IO-611/ninja/ninja-core \
         mimicry-evaluate/IO-611/ninja/ninja-core; do
  echo '[]' > "$FR/Evaluation_Data/$d/result.json"
done
# 只在 ours 出现的对 —— 交集必须把它排除掉（这是 fixture 存在的全部理由）
mkdir -p "$FR/Evaluation_Data/ours-evaluate/solo/CVE-ONLY-OURS"
echo '[]' > "$FR/Evaluation_Data/ours-evaluate/solo/CVE-ONLY-OURS/result.json"
# 只在 vesta 出现的对
mkdir -p "$FR/Evaluation_Data/vesta-evaluate/CVE-ONLY-VESTA/solo"
echo '[]' > "$FR/Evaluation_Data/vesta-evaluate/CVE-ONLY-VESTA/solo/result.json"
# 两个 testcase 的漏洞：取值规则必须确定
cat > "$FR/Magneto/groundtruth/IO-611/metainfo.json" <<'JSON'
{"groupId":"com.example","artifactId":"ninja-core","complete_version":["1.2.3","1.2.2"],
 "vulName":"IO-611","affectedVersion":["1.2.3"],
 "testcases":[
   {"className":"com.m.Zeta_Testcase","methodName":"testB","vulMethodSignature":"<com.e.Z: void b()>",
    "exceptedThrowable":null,"needValidateReturnValue":true},
   {"className":"com.m.Alpha_Testcase","methodName":"testA","vulMethodSignature":"<com.e.A: void a()>",
    "exceptedThrowable":"java.lang.IllegalArgumentException","needValidateReturnValue":false}]}
JSON

echo "== T-BD-1: fixture——反向布局归一化后交集只含三方都有的对 =="
python3 "$BD" --repo-root "$FR" --out-dir "$WORK/f1" >"$WORK/f1.log" 2>&1
check "退出码 0" "$?" "0"
CSV="$WORK/f1/dataset_v1.csv"
if [ -f "$CSV" ]; then
  check "交集行数 = 1（solo/CVE-ONLY-OURS 与 CVE-ONLY-VESTA/solo 都被排除）" "$(nrows "$CSV")" "1"
  check "19 列" "$(ncols "$CSV")" "19"
  check "client_repo = 路径首段"        "$(col "$CSV" client_repo 1)"   "ninja"
  check "client_module = 完整相对路径"  "$(col "$CSV" client_module 1)" "ninja/ninja-core"
  check "vuln_id"                       "$(col "$CSV" vuln_id 1)"       "IO-611"
  check "upstream_ga = groupId:artifactId" "$(col "$CSV" upstream_ga 1)" "com.example:ninja-core"
  check "affected_versions 由列表拼成"  "$(col "$CSV" affected_versions 1)" "1.2.3;1.2.2"
  check "pair_id 不含 / （可直接当 rep_id）" "$(case "$(col "$CSV" pair_id 1)" in */*) echo slash;; *) echo safe;; esac)" "safe"
  has "$CSV" "ninja+ninja-core__IO-611" "pair_id = <client_module 把 / 换成 +>__<vuln_id>"
  check "ours_result 指向 ours-evaluate"    "$(case "$(col "$CSV" ours_result 1)"    in *ours-evaluate/ninja/ninja-core/IO-611*) echo y;; *) echo n;; esac)" "y"
  check "vesta_result 指向反向布局"          "$(case "$(col "$CSV" vesta_result 1)"   in *vesta-evaluate/IO-611/ninja/ninja-core*) echo y;; *) echo n;; esac)" "y"
  check "mimicry_result 指向反向布局"        "$(case "$(col "$CSV" mimicry_result 1)" in *mimicry-evaluate/IO-611/ninja/ninja-core*) echo y;; *) echo n;; esac)" "y"
  check "client_source_path 存在性已核实"    "$([ -d "$FR/$(col "$CSV" client_source_path 1)" ] && echo y || echo n)" "y"
else
  bad "产出 dataset_v1.csv"
fi

echo "== T-BD-2: 多 testcase 的取值必须确定且被披露 =="
# 工具用 RandomUtil.randomChoose 随机挑 testcase，所以数据集必须写明取的是哪一个、共几个，
# 否则后面复现不出「这一行为什么是这个 exceptedThrowable」。
TC="$(col "$CSV" testcase_class 1)"
if [ "$TC" = "com.m.Alpha_Testcase" ]; then
  ok "取排序后的第一个 testcase（Alpha < Zeta，与文件内顺序无关）"
else
  bad "取排序后的第一个 testcase（实得 $TC）"
fi
check "对应的 expected_throwable 随之确定" "$(col "$CSV" expected_throwable 1)" "java.lang.IllegalArgumentException"
check "validate_return_value 与之匹配"     "$(col "$CSV" validate_return_value 1)" "false"
has "$CSV" "testcase_count=2" "notes 披露该漏洞共有 2 个 testcase"

echo "== T-BD-3: 打印的三方交集数（自证）=="
# fixture 里 ours 有 2 份（ninja/ninja-core/IO-611 + solo/CVE-ONLY-OURS）、vesta 2 份、
# mimicry 1 份，交集只有 1 份。日志必须把这几个数都打出来，否则「交集=84」无从自证。
has "$WORK/f1.log" "ours=2"    "日志给出 ours 计数"
has "$WORK/f1.log" "vesta=2"   "日志给出 vesta 计数"
has "$WORK/f1.log" "mimicry=1" "日志给出 mimicry 计数"
has "$WORK/f1.log" "交集 = 1"  "日志给出交集数"

echo "== T-BD-4: 从空目录重跑，产出逐字节相同 =="
python3 "$BD" --repo-root "$FR" --out-dir "$WORK/f2" >/dev/null 2>&1
if diff -q "$WORK/f1/dataset_v1.csv" "$WORK/f2/dataset_v1.csv" >/dev/null; then
  ok "两次运行产出 diff 为空（确定性）"
else
  bad "两次运行产出 diff 为空"
  diff "$WORK/f1/dataset_v1.csv" "$WORK/f2/dataset_v1.csv" | head -5
fi

echo "== T-BD-5: build_status / chain_stability 初值为 pending，由批跑回填 =="
# 验收标准要求最终值 ∈ {ok,failed,oom,timeout,skipped} 与 {stable,unstable}；
# 批跑之前只能是 pending，而 validate_dataset.py 必须拒绝 pending（否则占位值会混进统计）。
check "build_status 初值 pending"    "$(col "$CSV" build_status 1)"    "pending"
check "chain_stability 初值 pending" "$(col "$CSV" chain_stability 1)" "pending"

echo "== T-BD-6: 真实数据——84 行 × 19 列，七列零空值 =="
python3 "$BD" --out-dir "$WORK/real" >"$WORK/real.log" 2>&1
check "真实数据退出码 0" "$?" "0"
RC="$WORK/real/dataset_v1.csv"
if [ -f "$RC" ]; then
  check "行数 = 84"  "$(nrows "$RC")" "84"
  check "列数 = 19"  "$(ncols "$RC")" "19"
  has "$WORK/real.log" "84" "脚本自证三方交集 = 84"
  python3 - "$RC" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
required = ["client_repo","client_module","vuln_id","upstream_ga",
            "ours_result","vesta_result","mimicry_result"]
bad = [(r["pair_id"], c) for r in rows for c in required if not (r[c] or "").strip()]
if bad:
    print("  ❌ 七列零空值（%d 处为空，例：%s）" % (len(bad), bad[:3]))
    sys.exit(1)
print("  ✅ 七个必填列零空值（%d 行 × %d 列）" % (len(rows), len(required)))
ids = [r["pair_id"] for r in rows]
assert len(set(ids)) == len(ids), "pair_id 有重复"
assert ids == sorted(ids), "行序未按 pair_id 排序（重跑 diff 会不稳定）"
for r in rows:
    assert "/" not in r["pair_id"], r["pair_id"]
print("  ✅ pair_id 唯一、已排序、且不含 /（可直接作 batch_runner 的 rep_id）")
PY
  [ $? -eq 0 ] || bad "真实数据的一致性检查"
else
  bad "真实数据产出 dataset_v1.csv"
fi

echo "== T-BD-7: 真实数据重跑 diff 为空 =="
python3 "$BD" --out-dir "$WORK/real2" >/dev/null 2>&1
if diff -q "$RC" "$WORK/real2/dataset_v1.csv" >/dev/null; then
  ok "真实数据两次运行 diff 为空"
else
  bad "真实数据两次运行 diff 为空"
fi

echo "== T-BD-8: 客户端源码缺失时必须报出来，不能静默留空 =="
FR2="$WORK/fakerepo2"
cp -r "$FR" "$FR2"
rm -rf "$FR2/Evaluation_Data/client-apps/ninja"
python3 "$BD" --repo-root "$FR2" --out-dir "$WORK/f3" >"$WORK/f3.log" 2>&1
has "$WORK/f3.log" "ninja/ninja-core" "点名缺失的客户端路径"
has "$WORK/f3.log" "client-apps\|客户端源码" "说明缺的是什么"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
