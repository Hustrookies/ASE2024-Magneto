#!/usr/bin/env bash
# B1 验收测试：validate_dataset.py —— dataset_v1.csv 的验收判据机械化。
#
# 对应 SPEC2.md §4 B1 验收标准的全部 8 条。存在的理由：这些判据要人工核 84 行 × 19 列，
# 而且 B2 的广度筛直接吃这张表——判据不机械化，就会像阶段 A 那样出现
# "验收看起来过了、数据其实是残缺的"。
#
# ok<42 用**独立退出码 2**（而不是 1）：它不是"数据错了"，而是触发 §6 R1 降级路径，
# 需要人显式确认样本量调整方案后加 --acknowledge-r1 重跑，不能和硬失败混为一谈。
#
# 用法：scripts/tests/test_validate_dataset.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VD="$REPO_ROOT/scripts/validate_dataset.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }

# gen <输出目录> <变体>  —— 用 python 造一个 84 行的合法数据集，再按变体注入一处缺陷
gen() {
  python3 - "$1" "$2" <<'PY'
import csv, json, os, sys
outdir, variant = sys.argv[1], sys.argv[2]
os.makedirs(outdir, exist_ok=True)
COLUMNS = ["pair_id","client_repo","client_module","vuln_id","upstream_ga","affected_versions",
           "vul_method_signature","testcase_class","testcase_method","expected_throwable",
           "validate_return_value","ours_result","vesta_result","mimicry_result",
           "client_source_path","groundtruth_path","build_status","chain_stability","notes"]
rows = []
for i in range(84):
    r = {c: "x" for c in COLUMNS}
    r.update({
        "pair_id": f"app{i:03d}__CVE-{i}", "client_repo": f"app{i:03d}",
        "client_module": f"app{i:03d}", "vuln_id": f"CVE-{i}",
        "upstream_ga": f"g{i%5}:a{i%7}", "affected_versions": "1.0;1.1",
        "expected_throwable": "None" if i % 9 == 0 else "java.lang.RuntimeException",
        "validate_return_value": "false",
        "ours_result": f"Evaluation_Data/ours-evaluate/app{i:03d}/CVE-{i}/result.json",
        "vesta_result": f"Evaluation_Data/vesta-evaluate/CVE-{i}/app{i:03d}/result.json",
        "mimicry_result": f"Evaluation_Data/mimicry-evaluate/CVE-{i}/app{i:03d}/result.json",
        "client_source_path": f"Evaluation_Data/client-apps/app{i:03d}",
        "groundtruth_path": f"Magneto/groundtruth/CVE-{i}",
        "build_status": "ok", "chain_stability": "stable" if i % 4 else "unstable",
        "notes": "rep_outcomes=ok:3",
    })
    rows.append(r)

def fail_n(n, status="failed"):
    for r in rows[:n]:
        r["build_status"] = status
        r["chain_stability"] = "unstable"
        r["notes"] = f"rep_outcomes={status}:3; fail_reason=Caused by: boom"

if variant == "ok":
    pass
elif variant == "pending":
    rows[5]["build_status"] = "pending"; rows[6]["chain_stability"] = "pending"
elif variant == "bad-enum":
    rows[7]["build_status"] = "crashed"
elif variant == "few-ok":
    fail_n(50)                                   # ok 只剩 34 < 42
elif variant == "no-fail-reason":
    fail_n(3)
    rows[0]["notes"] = "rep_outcomes=failed:3"   # 非 ok 但没写原因
elif variant == "empty-required":
    rows[9]["upstream_ga"] = "  "
elif variant == "unsorted":
    rows[0], rows[1] = rows[1], rows[0]
elif variant == "short":
    rows = rows[:83]
elif variant == "dup-pair":
    rows[3]["pair_id"] = rows[4]["pair_id"]
elif variant == "slash-pair":
    rows[2]["pair_id"] = "a/b__CVE-2"
else:
    raise SystemExit("unknown variant " + variant)

with open(os.path.join(outdir, "dataset_v1.csv"), "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=COLUMNS); w.writeheader(); w.writerows(rows)

if variant != "no-signatures":
    sigs = {r["pair_id"]: {"stable": r["chain_stability"] == "stable",
                           "build_status": r["build_status"],
                           "runs": [{"rep_id": f"{r['pair_id']}--r{k}", "set_sig": "abc123",
                                     "n_chains": 4} for k in (1, 2, 3)]}
            for r in rows}
    json.dump(sigs, open(os.path.join(outdir, "chain_signatures.json"), "w"))
PY
  cat > "$1/README.md" <<'MD'
# 数据集 V1
| 系统 | 数据来源 |
|---|---|
| 本系统 / Magneto | 本文实测 |
| Mimicry (Transfer) | 仓库录制结果，本文未独立复现 |
| Vesta | 仓库录制结果，本文未独立复现 |
MD
}

run_vd() {   # run_vd <目录> [额外参数...] -> 设置 RC / OUT
  local d="$1"; shift
  python3 "$VD" --dataset "$d/dataset_v1.csv" --signatures "$d/chain_signatures.json" \
           --readme "$d/README.md" "$@" >"$d/out.txt" 2>&1
  RC=$?
}
expect_rc() { if [ "$RC" = "$2" ]; then ok "$1 (rc=$RC)"; else bad "$1（期望 rc=$2 实得 rc=$RC）"; sed 's/^/      /' "$3/out.txt" | tail -6; fi; }
grep_out() { if grep -q -e "$2" "$3/out.txt" 2>/dev/null; then ok "$1"; else bad "$1"; sed 's/^/      /' "$3/out.txt" | tail -6; fi; }

echo "== 前置 =="
if [ -f "$VD" ]; then ok "validate_dataset.py 存在"; else bad "validate_dataset.py 存在"; fi

echo "== T-VD-1: 合格数据集 -> rc=0 =="
gen "$WORK/g1" ok; run_vd "$WORK/g1"; expect_rc "84 行全合格时退出码 0" 0 "$WORK/g1"
grep_out "报告行数 84" "84" "$WORK/g1"

echo "== T-VD-2: build_status / chain_stability 还是 pending -> rc=1 =="
gen "$WORK/g2" pending; run_vd "$WORK/g2"; expect_rc "pending 占位值被拒" 1 "$WORK/g2"
grep_out "点名 pending 的行" "pending" "$WORK/g2"

echo "== T-VD-3: 枚举外的取值 -> rc=1 =="
gen "$WORK/g3" bad-enum; run_vd "$WORK/g3"; expect_rc "crashed 不是合法 build_status" 1 "$WORK/g3"
grep_out "点名非法值" "crashed" "$WORK/g3"

echo "== T-VD-4: ok 只有 34/84 -> 独立退出码 2（触发 §6 R1，不是数据错误）=="
gen "$WORK/g4" few-ok; run_vd "$WORK/g4"; expect_rc "ok<42 用退出码 2 与硬失败区分" 2 "$WORK/g4"
grep_out "点名 R1" "R1" "$WORK/g4"
run_vd "$WORK/g4" --acknowledge-r1; expect_rc "加 --acknowledge-r1 后降为 0" 0 "$WORK/g4"

echo "== T-VD-5: 非 ok 的行必须有失败原因 -> rc=1 =="
gen "$WORK/g5" no-fail-reason; run_vd "$WORK/g5"; expect_rc "缺 fail_reason 被拒" 1 "$WORK/g5"
grep_out "点名缺原因的行" "fail_reason" "$WORK/g5"

echo "== T-VD-6: 必填列空值 -> rc=1 =="
gen "$WORK/g6" empty-required; run_vd "$WORK/g6"; expect_rc "upstream_ga 空白被拒" 1 "$WORK/g6"
grep_out "点名列名与行" "upstream_ga" "$WORK/g6"

echo "== T-VD-7: 行数不是 84 -> rc=1 =="
gen "$WORK/g7" short; run_vd "$WORK/g7"; expect_rc "83 行被拒" 1 "$WORK/g7"

echo "== T-VD-8: pair_id 重复 / 含斜杠 / 未排序 -> rc=1 =="
gen "$WORK/g8a" dup-pair;   run_vd "$WORK/g8a"; expect_rc "pair_id 重复被拒" 1 "$WORK/g8a"
gen "$WORK/g8b" slash-pair; run_vd "$WORK/g8b"; expect_rc "pair_id 含 / 被拒" 1 "$WORK/g8b"
gen "$WORK/g8c" unsorted;   run_vd "$WORK/g8c"; expect_rc "行序未按 pair_id 排序被拒" 1 "$WORK/g8c"

echo "== T-VD-9: chain_signatures.json 缺失 -> rc=1 =="
gen "$WORK/g9" no-signatures; run_vd "$WORK/g9"; expect_rc "缺签名文件被拒" 1 "$WORK/g9"

echo "== T-VD-10: README 缺三方口径披露 -> rc=1 =="
gen "$WORK/g10" ok; echo "# 数据集" > "$WORK/g10/README.md"
run_vd "$WORK/g10"; expect_rc "README 未披露口径被拒" 1 "$WORK/g10"
grep_out "点名缺的是录制结果披露" "未独立复现" "$WORK/g10"

echo "== T-VD-11: 阈值可调（--expect-rows / --min-ok）=="
gen "$WORK/g11" ok; run_vd "$WORK/g11" --expect-rows 10; expect_rc "行数不符自定义阈值 -> rc=1" 1 "$WORK/g11"
run_vd "$WORK/g11" --min-ok 85; expect_rc "min-ok=85 而实际 ok=84 -> rc=2" 2 "$WORK/g11"

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
