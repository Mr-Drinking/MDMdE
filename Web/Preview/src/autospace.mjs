// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 中西文之间的间距，照编辑区的规则加，编辑区的是系统排版加的。WebKit 也有自带的（text-autospace），规则不一样：
// 「100%的」「中(甲)」它不加，「12月27日」「用了Swift」它加得比系统多，链接、加粗的边上还会画错地方。
//
// 走法仿照 Chromium 的 TextAutoSpace::Apply：一段里的字连成一串，从头扫一遍，只看相邻两个字，中间隔着什么标签都不管。
// 找出哪几处要加以后再放回去。两套规则结果一样的那些字，打开 WebKit 自带的让它自己加，不去拆开：链接里的字拆开以后，旁白会分几次念。
import { HAN, WESTERN } from './autospace-table.mjs';

// ---- 规则：相邻两个字之间加多少 ----

// 样式表里的类名，头一个是字号的 12.5%，后一个是 4%
const GAP = 'autospace-gap';
const DATE_GAP = 'autospace-gap date';

const oneOf = (ranges) => new RegExp(`[${ranges.replace(/[0-9A-F]+/g, '\\u{$&}').replace(/\s+/g, '')}]`, 'u');
const TRAITS = [
  oneOf(HAN),
  oneOf(WESTERN),
  // 括号只在外侧加
  /\(/,
  /\)/,
  // 这两个字两边留白大，挨着数字只加一点，挨着别的不加。「了、弓、卜、丨、丫、卩、彡、彳」也是，一点都不加，所以不在 HAN 里
  /[日月]/,
  /[0-9]/,
  // 看不见的格式字符不隔断：零宽空格、软连字符、方向控制符（通讯录里拷来的号码带着一对）。零宽连接符、改成从右往左排的除外
  /(?![\u200d\u202b\u202e\u2067])\p{Cf}/u,
  // WebKit 自带的认哪些字（TextSpacing.cpp）
  /[\p{Script=Han}\u3041-\u309f\u30a1-\u30fa\u30fc-\u30ff\u31c0-\u31ff]/u,
  /(?![\p{Script=Han}\u3041-\u30ff\u31c0-\u31ff\uff10-\uff5a])[\p{L}\p{M}\p{Nd}]/u,
];
const [IS_HAN, IS_WESTERN, IS_OPENING, IS_CLOSING, IS_DAY, IS_DIGIT, IS_INVISIBLE, IS_NATIVE_HAN, IS_NATIVE_WESTERN] = TRAITS.map((_, i) => 1 << i);
const known = new Map();
function traitsOf(code) {
  let traits = known.get(code);
  if (traits === undefined) {
    const char = String.fromCodePoint(code);
    traits = TRAITS.reduce((all, test, i) => (test.test(char) ? all | 1 << i : all), 0);
    known.set(code, traits);
  }
  return traits;
}

function gapBetween(a, b) {
  if (a & IS_HAN && b & (IS_WESTERN | IS_OPENING)) return GAP;
  if (b & IS_HAN && a & (IS_WESTERN | IS_CLOSING)) return GAP;
  if ((a & IS_DAY && b & IS_DIGIT) || (a & IS_DIGIT && b & IS_DAY)) return DATE_GAP;
  return '';
}
const doesWebKitAdd = (a, b) => (a & IS_NATIVE_HAN && b & IS_NATIVE_WESTERN) || (a & IS_NATIVE_WESTERN && b & IS_NATIVE_HAN);

// 一串字里哪几处要加。at 是后面那个字的位置；gap 是空的，说明不该加、但 WebKit 自带的会加；isNative：它自带的在这里加得一样
export function gapsIn(text) {
  const gaps = [];
  let last = 0;
  let lastAt = -1;
  for (let at = 0; at < text.length;) {
    const code = text.codePointAt(at);
    const end = at + (code > 0xffff ? 2 : 1);
    const traits = traitsOf(code);
    if (!(traits & IS_INVISIBLE)) {
      const gap = gapBetween(last, traits);
      const added = doesWebKitAdd(last, traits);
      // 隔着看不见的字、占两个编码单元的字（𠀀、𝐀），它有时加有时不加，不指望它
      const isSure = at === lastAt + 1 && end === at + 1;
      if (gap || added) gaps.push({ at, gap, isNative: gap === GAP && !!added && isSure });
      last = traits;
      lastAt = at;
    }
    at = end;
  }
  return gaps;
}

// ---- 放到网页里 ----

// 不隔断一串字的标签。别的（段落、单元格、换行、图片、方框）前后都算另起一串
const INLINE = new Set(['A', 'ABBR', 'ACRONYM', 'B', 'BDI', 'BDO', 'BIG', 'CITE', 'DATA', 'DEL', 'DFN', 'EM', 'FONT', 'I', 'INS', 'MARK', 'NOBR',
  'S', 'SMALL', 'SPAN', 'STRIKE', 'STRONG', 'SUB', 'SUP', 'TIME', 'U', 'VAR']);
// 代码、按键有底色，里面不加。不管写的是什么，整块当成一个西文字，和汉字之间的间距留在底色外面
const BOXED = new Set(['CODE', 'KBD', 'SAMP', 'TT']);
// 画着线的字。链接按住、指着时也有下划线
const LINED = 'a, del, s, strike, ins, u, abbr';
// 里面不是正文，或者会被换成图
const SKIPPED = 'pre, .math-inline, .math-block, .mermaid-block, svg';

// 每一串字，和它是由哪几截拼起来的
function runsIn(root) {
  const runs = [];
  let run = { text: '', pieces: [] };
  const add = (node, text) => {
    run.pieces.push({ node, start: run.text.length });
    run.text += text;
  };
  const finish = () => {
    if (run.text) runs.push(run);
    run = { text: '', pieces: [] };
  };
  const visit = (parent) => {
    for (const node of parent.childNodes) {
      if (node.nodeType === Node.TEXT_NODE) add(node, node.data);
      else if (BOXED.has(node.tagName)) add(node, 'A');
      else if (INLINE.has(node.tagName) && !node.matches(SKIPPED)) visit(node);
      else {
        finish();
        if (node.nodeType === Node.ELEMENT_NODE && !node.matches(SKIPPED)) visit(node);
        finish();
      }
    }
  };
  visit(root);
  finish();
  return runs;
}

function spacer(gap, char = '') {
  const span = document.createElement('span');
  span.className = gap;
  span.textContent = char;
  return span;
}

function wrap(text) {
  const span = document.createElement('span');
  text.replaceWith(span);
  span.append(text);
  return span;
}

// 不拆开，让 WebKit 自己加
function letWebKitSpace(text) {
  const host = text.previousSibling || text.nextSibling ? wrap(text) : text.parentNode;
  host.classList.add('autospace');
}

// gaps 是从后往前的，at 从这一截的开头数起
function split(text, gaps) {
  // 拆开的几截套在同一层里：外面是弹性布局时（提示块的标题），不套的话每一截会各成一栏
  const host = wrap(text);
  // 旁白会把拆开的字重新连成一句，只有链接里的不会，要说明这是一整段字
  if (host.closest('a')) host.setAttribute('role', 'text');
  // 线只画在字上，不画在空元素上，会在每处断开。所以把前一个字放进去，间距算在它的宽度里
  const isLined = host.closest(LINED);
  // 前半截留在原来的节点里，后面的一次接上去：逐处 splitText 每次都要抄一遍整段字
  const { data } = text;
  const rest = document.createDocumentFragment();
  let end = data.length;
  for (const { at, gap } of gaps) {
    const last = [...data.slice(Math.max(0, at - 2), at)].at(-1);
    const char = isLined && !(traitsOf(last.codePointAt(0)) & IS_INVISIBLE) ? last : '';
    rest.prepend(spacer(gap, char), data.slice(at, end));
    end = at - char.length;
  }
  text.data = data.slice(0, end);
  text.after(rest);
}

export function applyAutospace(root) {
  for (const { text, pieces } of runsIn(root)) {
    const gaps = gapsIn(text);
    let atEnd = null; // 后面那一截开头的间距，要算在这一截最后一个字里
    // 从后往前放，前面的位置才不会挪动
    for (let i = pieces.length - 1; i >= 0 && (gaps.length || atEnd); i--) {
      const { node, start } = pieces[i];
      const inside = atEnd ? [atEnd] : [];
      atEnd = null;
      while (gaps.at(-1)?.at > start) {
        const gap = gaps.pop();
        inside.push({ ...gap, at: gap.at - start });
      }
      const wanted = inside.filter(({ gap }) => gap);
      if (inside.length && inside.every(({ isNative }) => isNative)) letWebKitSpace(node);
      else if (wanted.length) split(node, wanted);
      // 正好在这一截的开头：放在前后两截共同的那一层里，不进链接，也不进代码的底色
      if (gaps.at(-1)?.at !== start) continue;
      const { gap } = gaps.pop();
      if (!gap) continue;
      const before = pieces[i - 1].node;
      let next = node;
      while (!next.parentNode.contains(before)) next = next.parentNode;
      if (before.length && next.parentNode.closest(LINED)) atEnd = { at: before.length, gap };
      else next.before(spacer(gap));
    }
  }
}
