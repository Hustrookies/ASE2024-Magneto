#!/usr/bin/env bash
# 跑 scripts/tests/ 下的全部脚本测试。
#
# 阶段 B 的治理脚本（清理、批跑、聚合、KaTeX 校验）都由这些测试守着。
# 每个测试自成一个 bash 文件，内部自带 fixture，跑完自行清理，互不依赖顺序。
#
# 用法：scripts/tests/run_all.sh [测试名过滤子串]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FILTER="${1:-}"

TOTAL=0; FAILED=0; FAILED_NAMES=()
for t in "$HERE"/test_*.sh; do
  name="$(basename "$t")"
  [[ -n "$FILTER" && "$name" != *"$FILTER"* ]] && continue
  TOTAL=$((TOTAL + 1))
  echo "━━━ $name ━━━"
  if bash "$t"; then
    echo "    → PASS"
  else
    echo "    → FAIL"
    FAILED=$((FAILED + 1))
    FAILED_NAMES+=("$name")
  fi
  echo
done

echo "════════════════════════════════"
echo "测试文件 $TOTAL 个，失败 $FAILED 个"
if [ "$FAILED" -gt 0 ]; then
  printf '  ❌ %s\n' "${FAILED_NAMES[@]}"
  exit 1
fi
echo "全部通过"
