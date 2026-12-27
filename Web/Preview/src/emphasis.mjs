/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// `*`、`_`、`~`、`~~` 能不能开合、和哪一个配对，照 GitHub 的 cmark-gfm，和编辑区的 MarkdownCore（EmphasisRules、InlineParser）同一口径。
// markdown-it 照 CommonMark 0.31，有三处不一样：¥、℃、→ 这类符号也算标点，`价格**¥100**元` 在它那里是失效的；单个的 `~` 不算；
// `*` 和 `**` 紧挨着混写时，偶尔配到别的上面去。所以判断和配对都换掉，只留它的记号。

// GitHub 当标点、当空白的字，写成十六进制区间。标点表和 EmphasisRules.swift 里的一字不差，空白在那边按系统类别判断，结果相同；
// 两边都拿 GitHub 的真实结果核对（scripts/gen-github-fixtures.mjs 生成的 punctuation.json）。GitHub 的标点表停在旧版 Unicode，不能换成 \p{P}。
const PUNCTUATION = `
21-2F 3A-40 5B-60 7B-7E A1 A7 AB B6-B7 BB BF 37E 387 55A-55F 589-58A 5BE 5C0 5C3 5C6 5F3-5F4 609-60A 60C-60D 61B
61E-61F 66A-66D 6D4 700-70D 7F7-7F9 830-83E 85E 964-965 970 AF0 DF4 E4F E5A-E5B F04-F12 F14 F3A-F3D F85 FD0-FD4
FD9-FDA 104A-104F 10FB 1360-1368 1400 166D-166E 169B-169C 16EB-16ED 1735-1736 17D4-17D6 17D8-17DA 1800-180A 1944-1945
1A1E-1A1F 1AA0-1AA6 1AA8-1AAD 1B5A-1B60 1BFC-1BFF 1C3B-1C3F 1C7E-1C7F 1CC0-1CC7 1CD3 2010-2027 2030-2043 2045-2051
2053-205E 207D-207E 208D-208E 2308-230B 2329-232A 2768-2775 27C5-27C6 27E6-27EF 2983-2998 29D8-29DB 29FC-29FD
2CF9-2CFC 2CFE-2CFF 2D70 2E00-2E2E 2E30-2E42 3001-3003 3008-3011 3014-301F 3030 303D 30A0 30FB A4FE-A4FF A60D-A60F
A673 A67E A6F2-A6F7 A874-A877 A8CE-A8CF A8F8-A8FA A92E-A92F A95F A9C1-A9CD A9DE-A9DF AA5C-AA5F AADE-AADF AAF0-AAF1
ABEB FD3E-FD3F FE10-FE19 FE30-FE52 FE54-FE61 FE63 FE68 FE6A-FE6B FF01-FF03 FF05-FF0A FF0C-FF0F FF1A-FF1B FF1F-FF20
FF3B-FF3D FF3F FF5B FF5D FF5F-FF65 10100-10102 1039F 103D0 1056F 10857 1091F 1093F 10A50-10A58 10A7F 10AF0-10AF6
10B39-10B3F 10B99-10B9C 11047-1104D 110BB-110BC 110BE-110C1 11140-11143 11174-11175 111C5-111C8 111CD 11238-1123D
114C6 115C1-115C9 11641-11643 12470-12474 16A6E-16A6F 16AF5 16B37-16B3B 16B44 1BC9F
`;
const WHITESPACE = '9-A C-D 20 A0 1680 2000-200A 202F 205F 3000';

function codePoints(table) {
  const all = new Set();
  for (const range of table.trim().split(/\s+/)) {
    const [first, last = first] = range.split('-').map((hex) => parseInt(hex, 16));
    for (let code = first; code <= last; code += 1) all.add(code);
  }
  return all;
}
const punctuation = codePoints(PUNCTUATION);
const whitespace = codePoints(WHITESPACE);

/** 正文里的网址到这个字为止：中文标点、全角符号、特殊的空白。ASCII 的另外判断。 */
export const endsAddress = (code) => code > 0x7F && (punctuation.has(code) || whitespace.has(code) || (code >= 0xFF00 && code <= 0xFFEF));

export function githubEmphasis(md) {
  // markdown-it 的判断写死在 scanDelims 里，换 utils 没用。State 挂在每个实例上，换成子类只管这一个实例。
  // 升级 markdown-it 以后这里若不再起作用，test/emphasis.test.mjs 会失败
  md.inline.State = class extends md.inline.State {
    // canSplitWord：`*` 和 `~` 在词中间也能开合，`_` 不能
    scanDelims(start, canSplitWord) {
      const { src } = this;
      const marker = src[start];
      let end = start;
      while (src[end] === marker) end += 1;
      const length = end - start;
      // 一个、两个连着的 ~ 是删除线，三个以上照原样显示
      if (marker === '~' && length > 2) return { can_open: false, can_close: false, length };

      // 看紧挨着的字。GitHub 扫 `*`、`_` 时当 ~ 不存在，再往外看一个；扫 ~ 时照常看。到头了算空白
      let left = start;
      let right = end;
      if (marker !== '~') {
        while (src[left - 1] === '~') left -= 1;
        while (src[right] === '~') right += 1;
      }
      const pair = src.codePointAt(left - 2);
      const before = pair > 0xFFFF ? pair : (src.codePointAt(left - 1) ?? 0x20);
      const after = src.codePointAt(right) ?? 0x20;

      const opens = !whitespace.has(after) && (!punctuation.has(after) || whitespace.has(before) || punctuation.has(before));
      const closes = !whitespace.has(before) && (!punctuation.has(before) || whitespace.has(after) || punctuation.has(after));
      return {
        can_open: opens && (canSplitWord || !closes || punctuation.has(before)),
        can_close: closes && (canSplitWord || !opens || punctuation.has(after)),
        length,
      };
    }
  };

  md.inline.ruler.at('strikethrough', readRun);
  md.inline.ruler.at('emphasis', readRun);
  md.inline.ruler2.at('balance_pairs', (state) => {
    pairRuns(state.tokens, state.delimiters);
    // 链接文字里的自成一份，不和外面的配对
    for (const meta of state.tokens_meta) if (meta?.delimiters) pairRuns(state.tokens, meta.delimiters);
  });
  md.inline.ruler2.disable(['strikethrough', 'emphasis']);
}

// 一串标记：`*`、`_` 一个字一个记号，`~` 整串一个记号。配上以后再改成开头、结尾，没配上的就是字
function readRun(state, silent) {
  const marker = state.src[state.pos];
  if (silent || (marker !== '*' && marker !== '_' && marker !== '~')) return false;
  const { can_open: opens, can_close: closes, length } = state.scanDelims(state.pos, marker !== '_');
  state.pos += length;
  if (!opens && !closes) {
    state.pending += marker.repeat(length);
    return true;
  }
  const pieces = marker === '~' ? [marker.repeat(length)] : Array(length).fill(marker);
  for (const content of pieces) state.push('text', '', 0).content = content;
  const to = state.tokens.length;
  // 还没用掉的记号是 from 到 to
  state.delimiters.push({ marker, length, opens, closes, from: to - pieces.length, to });
  return true;
}

function turnInto(tokens, open, close, type, tag, markup) {
  Object.assign(tokens[open], { type: `${type}_open`, tag, nesting: 1, markup, content: '' });
  Object.assign(tokens[close], { type: `${type}_close`, tag, nesting: -1, markup, content: '' });
}

// 从左往右，每个能收尾的往回找最近一个配得上的开头（cmark-gfm 的 process_emphasis）。编辑区的 processEmphasis 是同一套，改一边就改另一边
function pairRuns(tokens, runs) {
  const openers = [];
  // 往回找过、没找到的，下次不再往前找，不然会慢成平方。GitHub 按「标记、串长除以 3 的余数」记，不看这一串能不能也当开头；
  // CommonMark 0.31 分开记，配对因此不同
  const searched = new Map();
  runs.forEach((closer, index) => {
    while (closer.closes && closer.from < closer.to) {
      const key = closer.marker + (closer.length % 3);
      const bottom = searched.get(key) ?? 0;
      let at = openers.length - 1;
      while (at >= 0 && openers[at].index >= bottom && !matches(openers[at].run, closer)) at -= 1;
      if (at < 0 || openers[at].index < bottom) {
        searched.set(key, index);
        break;
      }
      const opener = openers[at].run;
      // 夹在中间没配上的都不算了
      openers.length = at + 1;
      if (closer.marker === '~') {
        // 一头一个、一头两个的不成对，两头都不再算
        if (opener.length === closer.length) turnInto(tokens, opener.from, closer.from, 's', 's', '~'.repeat(closer.length));
        opener.to = opener.from;
        closer.from = closer.to;
      } else {
        const isStrong = opener.to - opener.from >= 2 && closer.to - closer.from >= 2;
        if (isStrong) {
          turnInto(tokens, opener.to - 2, closer.from + 1, 'strong', 'strong', closer.marker.repeat(2));
          tokens[opener.to - 1].content = tokens[closer.from].content = '';
        } else {
          turnInto(tokens, opener.to - 1, closer.from, 'em', 'em', closer.marker);
        }
        opener.to -= isStrong ? 2 : 1;
        closer.from += isStrong ? 2 : 1;
      }
      if (opener.from === opener.to) openers.pop();
    }
    if (closer.opens && closer.from < closer.to) openers.push({ index, run: closer });
  });
}

function matches(opener, closer) {
  if (opener.marker !== closer.marker) return false;
  // 两头里有一头开合都行时，长度加起来不能是 3 的倍数，除非各自都是
  return !(opener.closes || closer.opens) || closer.length % 3 === 0 || (opener.length + closer.length) % 3 !== 0;
}
