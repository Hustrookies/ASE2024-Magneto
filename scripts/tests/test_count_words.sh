#!/usr/bin/env bash
# B5 / Task 1 验收测试：scripts/count_words.py 的字数口径。
#
# 对应计划 docs/superpowers/plans/2026-12-16-b5-midterm-and-closeout.md 的
# Global Constraints「字数口径」与 SPEC2 §4 B5 验收第 3 条（全章 ≥3000 字（底线）/
# ≥4000 字（达成）、2.1—2.3 三节合计 ≥2000 字）。
#
# 为什么这个口径必须由测试钉住：中文字数可以按字符、按词、含不含标点、含不含参考文献
# ——四种口径能差出 30%。报告若声称 4200 字而评审用另一种口径数出 2800，整份材料的
# 可信度一起受损。下面每个期望值都是**手算**出来的，不是跑一遍实现再抄回去。
#
# 用法：scripts/tests/test_count_words.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CW="$REPO_ROOT/scripts/count_words.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  ✅ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ❌ $1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 [$3] 实得 [$2]）"; fi; }
# val <输出文件> <键>  —— 取 "key value" 形式里的 value；键不存在时返回 __MISSING__
val()  { local v; v=$(awk -v k="$2" '$1==k{print $2; f=1} END{if(!f)print "__MISSING__"}' "$1"); echo "$v"; }

# fixture 的手算依据（口径见 count_words.py 的 docstring）：
#   L1 `# 第二章 相关工作`                    CJK 7（第二章相关工作）      latin 0
#   L2 `## 2.1 可达性分析`                    CJK 5（可达性分析）          latin 1（2.1）
#   L3 `约束投影是关键节点。`                 CJK 9                       latin 0（句号不计）
#   L4 `Constraint projection matters.`       CJK 0                       latin 3
#   L5 `详见[约束投影](http://…)一节。`       CJK 8（详见+约束投影+一节）  latin 0（URL 不计）
#   L6-8 围栏代码块                            全不计
#   L9 `## 2.6 小结`                          CJK 2                       latin 1（2.6）
#   L10 `三个 gap 与三个创新点。`             CJK 8                       latin 1（gap）
#   L11 `## 参考文献` 起（含本行）             全不计
#   → CJK 39 + latin 6 = 45；`--section 2.1-2.6` 覆盖 L2—L8 = CJK 22 + latin 4 = 26
mkfixture() {
  cat > "$1" <<'FIXTURE'
# 第二章 相关工作
## 2.1 可达性分析
约束投影是关键节点。
Constraint projection matters.
详见[约束投影](http://example.com/a_b-c)一节。
```java
int x = 1; // 代码块内容全部不计
```
## 2.6 小结
三个 gap 与三个创新点。
## 参考文献
[1] VULEUT. 这一节的字全部不计。
FIXTURE
}

echo "== 前置 =="
# 被测脚本不存在时必须**前置失败退出**，不能让后面的断言因为命令不存在而静默通过
# （B4 有 3 次这种「负向断言空过」）。
if [ ! -f "$CW" ]; then
  bad "count_words.py 已入库（$CW 不存在，后续断言无从判定）"
  echo
  echo "通过 $PASS / 失败 $FAIL"
  exit 1
fi
ok "count_words.py 已入库"

F="$WORK/chapter.md"
mkfixture "$F"
if [ -s "$F" ]; then ok "fixture 已生成且非空"; else bad "fixture 已生成且非空"; fi

echo "== T-CW-1: 全篇计数 =="
python3 "$CW" "$F" >"$WORK/o1" 2>"$WORK/e1"; RC=$?
check "退出码 0" "$RC" "0"
check "total == 45（手算）"      "$(val "$WORK/o1" total)"       "45"
check "cjk == 39（手算）"        "$(val "$WORK/o1" cjk)"         "39"
check "latin_words == 6（手算）" "$(val "$WORK/o1" latin_words)" "6"
check "sections == 3（三个 ## 小节）" "$(val "$WORK/o1" sections)" "3"

echo "== T-CW-2: 代码块不计 =="
# 围栏内的 `int x = 1; // 代码块内容全部不计` 若被计入，cjk 会 +9、latin 会 +2
if [ "$(val "$WORK/o1" cjk)" = "39" ] && [ "$(val "$WORK/o1" latin_words)" = "6" ]; then
  ok "围栏代码块内的中英文均未计入"
else
  bad "围栏代码块内的中英文均未计入"
fi

echo "== T-CW-3: 参考文献节不计 =="
# `## 参考文献` 起（含该行）全部排除：若被计入，cjk 会 +4（参考文献）+11（那一行的中文）
mkfixture "$WORK/noref.md"
python3 - "$WORK/noref.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read().split('## 参考文献')[0]
open(p, 'w', encoding='utf-8').write(s)
PY
python3 "$CW" "$WORK/noref.md" >"$WORK/o3" 2>&1
check "删掉参考文献节后 total 不变（说明该节本就不计）" "$(val "$WORK/o3" total)" "45"

echo "== T-CW-4: 链接只计显示文本，URL 不计 =="
# 把 L5 的链接换成纯文本「详见约束投影一节。」，计数应当**不变**
sed 's|\[约束投影\](http://example.com/a_b-c)|约束投影|' "$F" > "$WORK/nolink.md"
python3 "$CW" "$WORK/nolink.md" >"$WORK/o4" 2>&1
check "链接显示文本与等价纯文本计数相同（URL 未被计入）" "$(val "$WORK/o4" total)" "45"

echo "== T-CW-5: Markdown 标记不计 =="
# 粗体/斜体/行内代码的标记符号不得计入 latin_words
cat > "$WORK/md.md" <<'EOF'
## 2.1 节
**约束投影**是*关键*的`机制`。
EOF
python3 "$CW" "$WORK/md.md" >"$WORK/o5" 2>&1
# CJK: 节(1) + 约束投影(4)+是(1)+关键(2)+的(1)+机制(2)=10 → 11；latin: 2.1(1)（** * ` 都不计）
check "粗斜体与行内代码标记不计（total == 12）" "$(val "$WORK/o5" total)" "12"
check "  其中 cjk == 11" "$(val "$WORK/o5" cjk)" "11"
check "  其中 latin_words == 1" "$(val "$WORK/o5" latin_words)" "1"

echo "== T-CW-6: 表格分隔行不计 =="
cat > "$WORK/tbl.md" <<'EOF'
## 2.5 节
| 方法 | 约束保持 |
|---|---|
| Magneto | 无 |
EOF
python3 "$CW" "$WORK/tbl.md" >"$WORK/o6" 2>&1
# CJK: 节(1)+方法(2)+约束保持(4)+无(1) = 8；latin: 2.5(1)+Magneto(1) = 2；竖线与 --- 不计
check "表格分隔行与竖线不计（total == 10）" "$(val "$WORK/o6" total)" "10"

echo "== T-CW-7: --section 区间计数 =="
python3 "$CW" --section 2.1-2.6 "$F" >"$WORK/o7" 2>"$WORK/e7"; RC=$?
check "退出码 0" "$RC" "0"
check "range_total == 26（手算 L2—L8）" "$(val "$WORK/o7" range_total)" "26"
check "total 仍然一并输出 == 45" "$(val "$WORK/o7" total)" "45"
if [ "$(val "$WORK/o7" range_total)" != "__MISSING__" ]; then
  ok "range_total 键存在"
else
  bad "range_total 键存在"
fi
# 区间必须**小于**全篇，否则说明 --section 被忽略（那样任何字数门槛都会假通过）
if [ "$(val "$WORK/o7" range_total)" -lt "$(val "$WORK/o7" total)" ] 2>/dev/null; then
  ok "range_total < total（--section 确实生效）"
else
  bad "range_total < total（--section 确实生效）"
fi

echo "== T-CW-8: 小节标题行的文字计入 =="
# `## 2.1 可达性分析` 的「可达性分析」5 字与「2.1」1 词共 6，若标题行被整行丢弃，
# range_total 会是 20 而不是 26
check "range_total 含小节标题行文字（26 而非 20）" "$(val "$WORK/o7" range_total)" "26"

echo "== T-CW-9: 错误处置 =="
python3 "$CW" "$WORK/does-not-exist.md" >"$WORK/o9" 2>"$WORK/e9"; RC=$?
check "文件不存在 → 退出码 2" "$RC" "2"
if [ -s "$WORK/e9" ]; then ok "文件不存在 → stderr 非空"; else bad "文件不存在 → stderr 非空"; fi

python3 "$CW" >"$WORK/o9b" 2>"$WORK/e9b"; RC=$?
check "缺文件参数 → 退出码 2" "$RC" "2"

python3 "$CW" --section 2.1-9.9 "$F" >"$WORK/o9c" 2>"$WORK/e9c"; RC=$?
check "--section 的终止小节不存在 → 退出码 2" "$RC" "2"
if grep -q '2.9\|9.9\|--section' "$WORK/e9c" 2>/dev/null; then
  ok "  且 stderr 点名问题所在"
else
  bad "  且 stderr 点名问题所在（实得：$(head -c 120 "$WORK/e9c" 2>/dev/null)）"
fi

echo
echo "通过 $PASS / 失败 $FAIL"
[ "$FAIL" -eq 0 ]
