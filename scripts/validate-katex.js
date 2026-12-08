#!/usr/bin/env node
/*
 * 校验 Markdown 里的 KaTeX 公式能否真正渲染。
 *
 * 为什么需要它：论文草稿用 KaTeX 渲染，而 KaTeX 支持的宏是 LaTeX 的子集。
 * 12 月就踩过一次——草稿里 29 处 \textsc{} 全部报 "Undefined control sequence"，
 * 靠肉眼审阅发现不了，只有真的调用渲染器才知道。
 *
 * 用法：
 *   node validate-katex.js [--strict] <markdown 文件>
 *
 * 退出码：0 = 全部通过；1 = 有公式渲染失败或存在落单的 $；2 = 参数/文件错误。
 *
 * 依赖：cd scripts && npm i   （katex 声明在 scripts/package.json，node_modules 不入库）
 */
'use strict';

const fs = require('fs');
const path = require('path');

let katex;
try {
  katex = require('katex');
} catch (e) {
  console.error('找不到 katex 模块。请先执行: cd scripts && npm i');
  process.exit(2);
}

function usage() {
  console.error('用法: node validate-katex.js [--strict] <markdown 文件>');
  process.exit(2);
}

const argv = process.argv.slice(2);
let strict = false;
const files = [];
for (const a of argv) {
  if (a === '--strict') strict = true;
  else if (a === '-h' || a === '--help') usage();
  else files.push(a);
}
if (files.length !== 1) usage();

const file = files[0];
if (!fs.existsSync(file)) {
  console.error(`文件不存在: ${file}`);
  process.exit(2);
}

const source = fs.readFileSync(file, 'utf8');

/*
 * 把围栏代码块与行内代码替换成等长的空格，但保留换行——
 * 这样后续扫描到的字符偏移仍能换算回正确的行号。
 * 代码里的 $（如 shell 的 "$HOME"）不是公式定界符，必须先排除。
 */
function blankOutCode(text) {
  const out = text.split('');
  // 围栏代码块 ``` ... ``` （也处理 ~~~）
  const fenceRe = /^(```|~~~)[^\n]*\n[\s\S]*?^\1[^\n]*$/gm;
  let m;
  while ((m = fenceRe.exec(text)) !== null) {
    for (let i = m.index; i < m.index + m[0].length; i++) {
      if (out[i] !== '\n') out[i] = ' ';
    }
  }
  const joined = out.join('');
  // 行内代码 `...`（不跨行）
  const out2 = joined.split('');
  const inlineRe = /`[^`\n]*`/g;
  while ((m = inlineRe.exec(joined)) !== null) {
    for (let i = m.index; i < m.index + m[0].length; i++) {
      if (out2[i] !== '\n') out2[i] = ' ';
    }
  }
  return out2.join('');
}

function lineOf(text, index) {
  let line = 1;
  for (let i = 0; i < index && i < text.length; i++) {
    if (text[i] === '\n') line++;
  }
  return line;
}

/*
 * 扫描 $...$ 与 $$...$$。反斜杠转义的 \$ 是字面美元符号，不是定界符。
 * 找不到闭合定界符时记为「落单」，这通常意味着公式写漏了一半。
 */
function extractMath(text) {
  const segments = [];
  const strays = [];
  let i = 0;
  while (i < text.length) {
    if (text[i] === '\\' && text[i + 1] === '$') { i += 2; continue; }
    if (text[i] !== '$') { i++; continue; }

    const isBlock = text[i + 1] === '$';
    const openLen = isBlock ? 2 : 1;
    const start = i;
    let j = i + openLen;
    let close = -1;
    while (j < text.length) {
      if (text[j] === '\\' && text[j + 1] === '$') { j += 2; continue; }
      if (isBlock) {
        if (text[j] === '$' && text[j + 1] === '$') { close = j; break; }
      } else {
        if (text[j] === '$') { close = j; break; }
      }
      j++;
    }
    if (close < 0) {
      strays.push({ line: lineOf(text, start), isBlock });
      i += openLen;
      continue;
    }
    segments.push({
      tex: text.slice(start + openLen, close),
      line: lineOf(text, start),
      block: isBlock,
    });
    i = close + (isBlock ? 2 : 1);
  }
  return { segments, strays };
}

const cleaned = blankOutCode(source);
const { segments, strays } = extractMath(cleaned);

const failures = [];
const uniqueTex = new Set();
for (const seg of segments) {
  uniqueTex.add(seg.tex);
  try {
    katex.renderToString(seg.tex, { throwOnError: true, strict, displayMode: seg.block });
  } catch (err) {
    failures.push({ line: seg.line, tex: seg.tex, message: err.message });
  }
}

const base = path.basename(file);
if (failures.length === 0 && strays.length === 0) {
  console.log(`${base}: 公式总数 ${segments.length}（去重后 ${uniqueTex.size}），失败 0`
    + (strays.length ? '' : '，落单 $ 0') + (strict ? '（strict 模式）' : ''));
  process.exit(0);
}

for (const f of failures) {
  const shown = f.tex.length > 90 ? f.tex.slice(0, 90) + '…' : f.tex;
  console.error(`${base}:${f.line}  渲染失败: ${f.message}`);
  console.error(`    公式: ${shown.replace(/\n/g, ' ')}`);
}
for (const s of strays) {
  console.error(`${base}:${s.line}  落单的 ${s.isBlock ? '$$' : '$'} 定界符（找不到配对）`);
}
console.error(`${base}: 公式总数 ${segments.length}（去重后 ${uniqueTex.size}），`
  + `失败 ${failures.length}，落单定界符 ${strays.length}`);
process.exit(1);
