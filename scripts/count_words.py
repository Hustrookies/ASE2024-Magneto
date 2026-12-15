#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""论文字数统计（B5 / Task 1）。

为什么需要它：SPEC2 §4 B5 的验收第 3 条要求第 2 章「≥3000 字（底线）/ ≥4000 字（达成）」、
「2.1—2.3 三节 ≥2000 字」。中文字数可以按字符、按词、含不含标点、含不含参考文献——四种口径
能差出 30%。报告若声称 4200 字而评审用另一种口径数出 2800，整份材料的可信度一起受损。
所以口径写在这里、由 `scripts/tests/test_count_words.sh` 用手算的 fixture 钉住。

**口径（逐条都是刻意选的，改动前先看测试）：**

1. 字数 = **CJK 表意字符数 + 连续拉丁字母/数字串的个数**（英文按词计）。
2. **不计**标点。CJK 只数 U+4E00—U+9FFF、U+3400—U+4DBF、U+3040—U+30FF 三个区间，
   全角句号 U+3002、逗号 U+FF0C 都在区间外，因此天然不计。这是**保守**口径：
   同一个文档按「含标点」数会更多，所以按本口径达标的结论更强，不会更弱。
3. **不计**围栏代码块（``` 或 ~~~ 之间）的全部内容。
4. **不计**「参考文献」小节：从文本含「参考文献」的 `##` 标题行**起（含该行）**到文件末尾。
5. **不计** Markdown 语法标记：标题前导 `#`、粗斜体 `*`、行内代码反引号、表格竖线、
   表格分隔行（`|---|---|`）。链接 `[文本](url)` 只计**文本**，url 不计。
6. **计入**小节标题行本身的文字（`## 2.1 可达性分析` 的「可达性分析」与「2.1」都算）——
   标题是正文的一部分，把它排除会让「某几节合计多少字」的口径与读者的直觉不符。

用法：
    count_words.py [--section A-B] <markdown 文件>

输出（每行 `键 值`，便于 shell 用 awk 取）：
    total <n>          全篇字数（口径 1—6）
    cjk <n>            其中 CJK 字符数
    latin_words <n>    其中拉丁词数
    sections <n>       `## ` 小节数（含参考文献节，这是个结构计数，不受口径 4 影响）
    range_total <n>    仅当给了 --section：从 `## A` 行到 `## B` 行**之前**的字数

退出码：0 = 正常；2 = 参数错误 / 文件不存在 / --section 的起止小节找不到。
"""

import re
import sys

CJK_RANGES = (
    (0x4E00, 0x9FFF),   # CJK 统一表意文字
    (0x3400, 0x4DBF),   # CJK 扩展 A
    (0x3040, 0x30FF),   # 平假名 + 片假名
)

LATIN_WORD = re.compile(r"[A-Za-z0-9][A-Za-z0-9.\-_]*")
LINK = re.compile(r"\[([^\]]*)\]\([^)]*\)")
FENCE = re.compile(r"^\s*(```|~~~)")
HEADING2 = re.compile(r"^##\s+(.*)$")
# 表格分隔行：只由 |、-、:、空白组成，且至少各含一个 | 和 -
TABLE_SEP = re.compile(r"^\s*\|?[\s:|\-]+\|?\s*$")


def fail(msg):
    sys.stderr.write("count_words: %s\n" % msg)
    raise SystemExit(2)


def usage():
    fail("用法: count_words.py [--section A-B] <markdown 文件>")


def is_cjk(ch):
    cp = ord(ch)
    for lo, hi in CJK_RANGES:
        if lo <= cp <= hi:
            return True
    return False


def strip_markdown(line):
    """去掉一行里的 Markdown 语法标记，返回只含可计文字的版本。"""
    line = LINK.sub(r"\1", line)          # [文本](url) → 文本（必须先做，否则 url 会被当成词）
    line = re.sub(r"^#{1,6}\s*", "", line)  # 标题前导 #
    line = line.replace("*", "").replace("`", "")
    if TABLE_SEP.match(line) and "-" in line and "|" in line:
        return ""                          # 表格分隔行整行丢弃
    line = line.replace("|", " ")
    return line


def count_text(text):
    cjk = sum(1 for ch in text if is_cjk(ch))
    latin = len(LATIN_WORD.findall(text))
    return cjk, latin


def scan(lines, start=0, end=None):
    """统计 lines[start:end] 的字数。end 为 None 表示到文件末尾。

    代码块与参考文献节的状态机在这里维护；调用方负责把 --section 的区间折算成 start/end。
    """
    cjk = latin = 0
    in_fence = False
    in_refs = False
    stop = len(lines) if end is None else min(end, len(lines))
    for raw in lines[start:stop]:
        line = raw.rstrip("\n")
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        h2 = HEADING2.match(line)
        if h2 and "参考文献" in h2.group(1):
            in_refs = True                  # 从这一行**起**（含本行）全部不计
        if in_refs:
            continue
        c, l = count_text(strip_markdown(line))
        cjk += c
        latin += l
    return cjk, latin


def count_sections(lines):
    return sum(1 for ln in lines if HEADING2.match(ln.rstrip("\n")))


def find_heading(lines, label, start=0):
    """返回 `## <label>` 或 `## <label> …` 的行号；找不到返回 -1。"""
    pat = re.compile(r"^##\s+" + re.escape(label) + r"(\s|$)")
    for i in range(start, len(lines)):
        if pat.match(lines[i].rstrip("\n")):
            return i
    return -1


def main(argv):
    section = None
    args = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--section":
            if i + 1 >= len(argv):
                usage()
            section = argv[i + 1]
            i += 2
            continue
        if a.startswith("--section="):
            section = a.split("=", 1)[1]
            i += 1
            continue
        if a.startswith("-"):
            fail("未知选项 %s（本脚本只认 --section）" % a)
        args.append(a)
        i += 1

    if len(args) != 1:
        usage()
    path = args[0]
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.readlines()
    except OSError as exc:
        fail("读不到文件 %s: %s" % (path, exc))

    total_cjk, total_latin = scan(lines)
    print("total %d" % (total_cjk + total_latin))
    print("cjk %d" % total_cjk)
    print("latin_words %d" % total_latin)
    print("sections %d" % count_sections(lines))

    if section is None:
        return 0

    if "-" not in section:
        fail("--section 需要 A-B 形式（例如 2.1-2.4），收到 %r" % section)
    label_a, label_b = section.split("-", 1)
    if not label_a or not label_b:
        fail("--section 的起止小节名都不能为空，收到 %r" % section)

    start = find_heading(lines, label_a)
    if start < 0:
        fail("--section 的起始小节 `## %s` 在 %s 里找不到" % (label_a, path))
    end = find_heading(lines, label_b, start + 1)
    if end < 0:
        fail("--section 的终止小节 `## %s` 在 %s 里找不到（起始小节 %s 之后）"
             % (label_b, path, label_a))

    r_cjk, r_latin = scan(lines, start, end)
    print("range %s-%s" % (label_a, label_b))
    print("range_total %d" % (r_cjk + r_latin))
    print("range_cjk %d" % r_cjk)
    print("range_latin_words %d" % r_latin)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
