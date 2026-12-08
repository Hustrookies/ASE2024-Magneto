#!/usr/bin/env bash
# B0 / T6 验收测试：scripts/validate-katex.js 入库并脱离 /tmp 可用。
#
# 对应 SPEC2.md §4 B0 验收标准：
#   在仓库内执行 `cd scripts && npm i && node validate-katex.js ../../docs/论文章节草稿-约束投影.md`
#   输出 0 失败、退出码 0；不依赖 /tmp 下任何文件。
#
# 用法：scripts/tests/test_validate_katex.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPTS="$REPO_ROOT/scripts"
V="$SCRIPTS/validate-katex.js"
# 中间输出一律写进临时目录：此前写进受版本控制的 tests/fixtures/，测试被中断就会留下脏文件。
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (期望 [$3] 实得 [$2])"; fi; }
has()  { if grep -q "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3"; fi; }

echo "== 前置 =="
if [ -f "$V" ]; then ok "validate-katex.js 已入库"; else bad "validate-katex.js 已入库"; fi
if [ -f "$SCRIPTS/package.json" ]; then ok "scripts/package.json 已入库"; else bad "scripts/package.json 已入库"; fi
if grep -q '"katex"' "$SCRIPTS/package.json" 2>/dev/null; then ok "package.json 声明 katex 依赖"; else bad "package.json 声明 katex 依赖"; fi
if [ -d "$SCRIPTS/node_modules/katex" ]; then
  ok "katex 已安装（scripts/node_modules/katex）"
else
  bad "katex 已安装——请先执行: cd scripts && npm i"
  echo; echo "通过 $PASS / 失败 $FAIL"; exit 1
fi
if grep -q "/tmp" "$V" 2>/dev/null; then bad "脚本内不含 /tmp 硬编码路径"; else ok "脚本内不含 /tmp 硬编码路径"; fi
if grep -q "node_modules" "$REPO_ROOT/.gitignore" 2>/dev/null; then
  ok ".gitignore 排除 node_modules（依赖不入库）"
else
  bad ".gitignore 排除 node_modules"
fi

# 全部用「cd scripts」的相对调用，复刻验收标准里写的那条命令
run_v() { ( cd "$SCRIPTS" && node validate-katex.js "$@" ) ; }

echo "== T6-1: 正例 fixture -> 退出码 0 =="
run_v "tests/fixtures/katex-valid.md" >"$WORK/out1" 2>&1
check "退出码 0" "$?" "0"
has "$WORK/out1" "失败 0" "报告 0 失败"

echo "== T6-2: \\textsc 反例 -> 非零退出并点名该宏 =="
run_v "tests/fixtures/katex-bad-macro.md" >"$WORK/out2" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0，坏宏被放过）"; fi
has "$WORK/out2" "textsc" "错误信息点名 \\textsc"
has "$WORK/out2" "Undefined control sequence\|KaTeX" "错误信息含 KaTeX 原始报错"

echo "== T6-3: 落单 \$ -> 非零退出并报出 =="
run_v "tests/fixtures/katex-stray-dollar.md" >"$WORK/out3" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0，落单 \$ 被忽略）"; fi
has "$WORK/out3" "落单\|stray" "报出落单定界符"

echo "== T6-4: 验收标准原文命令——真实论文草稿 0 失败 =="
run_v "../../docs/论文章节草稿-约束投影.md" >"$WORK/out4" 2>&1
check "退出码 0" "$?" "0"
has "$WORK/out4" "失败 0" "论文草稿 0 失败"
if grep -q "textsc" "$WORK/out4" 2>/dev/null; then bad "论文草稿已无 \\textsc"; else ok "论文草稿已无 \\textsc"; fi

echo "== T6-5: --strict 模式下正例仍通过 =="
run_v --strict "tests/fixtures/katex-valid.md" >"$WORK/out5" 2>&1
check "strict 退出码 0" "$?" "0"

echo "== T6-6: 文件不存在 -> 非零退出 =="
run_v "does-not-exist.md" >/dev/null 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then ok "非零退出 (rc=$RC)"; else bad "非零退出（实际 rc=0）"; fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
