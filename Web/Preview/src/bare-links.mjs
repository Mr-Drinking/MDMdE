/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// 直接写在正文里的网址。`http://`、`https://` 开头的由 markdown-it 和 linkify-it 认，这里只管到哪儿为止；`www.` 开头的它们不认，照 GitHub 的 cmark-gfm 补上。
// 编辑区的 InlineParser 也有一份：`www.` 的（parseWWW）和这里是同一套，改一边就改另一边；`https://` 的（parseBareURL）只求停在同一个字上，没有照搬 linkify-it。
import { endsAddress } from './emphasis.mjs';

export function bareLinks(md) {
  // 遇到中文标点、全角符号就停。末尾的 `*`、`_`、`~` 是正文的标记，不算进网址，露出来的标点也不算：`~~见 https://a.com/b.~~`。
  // markdown-it 只去掉 `*`
  for (const schema of ['http:', 'https:', 'ftp:']) {
    md.linkify.add(schema, {
      validate(text, pos, self) {
        const pattern = self.re.get_http_validator();
        pattern.lastIndex = pos;
        const address = pattern.exec(text)?.[0] ?? '';
        const open = []; // 还没合上的括号：停在一对括号中间的，退到括号前面
        let end = 0;
        for (; end < address.length && !endsAddress(address.codePointAt(end)); end += 1) {
          if ('(['.includes(address[end])) open.push(end);
          else if (')]'.includes(address[end])) open.pop();
        }
        if (end < address.length && open.length > 0) [end] = open;
        if (end < address.length || '*_~'.includes(address.at(-1))) while ('*_~.,;:!?'.includes(address[end - 1])) end -= 1;
        return end > '//'.length ? end : 0;
      },
    });
  }
  // `//www.a.com` 这样没有协议的，GitHub 不认
  md.linkify.add('//', null);

  // 还开着的方括号里不认 `www.`，成不成链接都一样。规则排在最后：走到这里的括号都没有成链接
  md.inline.ruler.push('open_bracket', (state, silent) => {
    const c = state.src[state.pos];
    if (silent || (c !== '[' && c !== ']')) return false;
    state.openBrackets = Math.max(0, (state.openBrackets ?? 0) + (c === '[' ? 1 : -1));
    state.pending += c;
    state.pos += 1;
    return true;
  });

  // 取字的规则一口气取到下一个标记，`www.` 夹在中间就错过了，所以让它在每个 `www.` 前面停一下。
  // silent 是在找链接文字到哪儿为止，方括号里的本来就不认
  const text = md.inline.ruler.__rules__.find((rule) => rule.name === 'text').fn;
  md.inline.ruler.at('text', (state, silent) => {
    if (silent) return text(state, silent);
    const { src, pos, posMax } = state;
    // level 大于 0 是在链接文字里。不看 linkLevel：HTML 的 `<a>` 也算在它上面，GitHub 不管那个，落单的 `</a>` 还会把它减成负的
    if (state.level === 0 && !state.openBrackets && src.startsWith('www.', pos)) {
      state.contentEnd ??= contentEnd(src);
      const length = wwwLength(src, pos, state.contentEnd);
      if (length > 0 && pushLink(state, src.slice(pos, pos + length))) return true;
    }
    if (!(state.nextWWW > pos)) {
      const next = src.indexOf('www.', pos + 1);
      state.nextWWW = next < 0 ? Infinity : next;
    }
    state.posMax = Math.min(posMax, state.nextWWW);
    const found = text(state, silent);
    state.posMax = posMax;
    return found;
  });
}

function pushLink(state, address) {
  const href = state.md.normalizeLink(`http://${address}`);
  if (!state.md.validateLink(href)) return false;
  const open = state.push('link_open', 'a', 1);
  open.attrs = [['href', href]];
  open.markup = 'linkify';
  open.info = 'auto';
  state.push('text', '', 0).content = address;
  const close = state.push('link_close', 'a', -1);
  close.markup = 'linkify';
  close.info = 'auto';
  state.pos += address.length;
  return true;
}

const isASCIISpace = (c) => c === ' ' || (c >= '\t' && c <= '\r');

// 末尾的空白不算，到哪儿为止
function contentEnd(src) {
  let end = src.length;
  while (isASCIISpace(src[end - 1])) end -= 1;
  return end;
}

// 从 `start` 起的 `www.…` 有多长，不成网址是 0。`end` 是这一段字的末尾，不算空白
function wwwLength(src, start, end) {
  const before = src[start - 1];
  if (start > 0 && !isASCIISpace(before) && !'*_~('.includes(before)) return 0;

  // 域名：一直看到头一个不能写在域名里的字。最后两节里不能有下划线，节数很多的除外；整段的末一个字不看
  let dots = 0;
  let underscores = [0, 0];
  for (let i = start + 1; i < end - 1; i += 1) {
    if (src[i] === '\\' && i < end - 2) i += 1;
    if (src[i] === '_') underscores[1] += 1;
    else if (src[i] === '.') {
      underscores = [underscores[1], 0];
      dots += 1;
    } else if (!/[-0-9A-Za-z]/.test(src[i])) break;
  }
  if (dots === 0 || (dots <= 10 && underscores.some((count) => count > 0))) return 0;

  // 后面一直算到空白或 `<`。GitHub 连中文标点也算进去，点开是错的，这里到标点为止
  let to = start + 'www.'.length;
  let [opening, closing] = [0, 0];
  for (; to < end && !isASCIISpace(src[to]) && src[to] !== '<' && !endsAddress(src.codePointAt(to)); to += 1) {
    if (src[to] === '(') opening += 1;
    if (src[to] === ')') closing += 1;
  }
  // 末尾的标点、多出来的右括号、`&amp;` 这样的都不算
  for (;;) {
    const last = src[to - 1];
    if (last === ')' && closing > opening) closing -= 1;
    else if (last === ';') {
      let name = to - 2;
      while (/[A-Za-z]/.test(src[name])) name -= 1;
      if (name < to - 2 && src[name] === '&') to = name + 1;
    } else if (!'?!.,:*_~\'"'.includes(last)) break;
    to -= 1;
  }
  return to - start;
}
