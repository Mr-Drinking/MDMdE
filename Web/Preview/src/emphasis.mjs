/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// `*`、`_`、`~~` 能不能开合，照 GitHub 判定，和编辑区的 MarkdownCore.EmphasisRules 同一口径。
// markdown-it 照 CommonMark 0.31，把 ¥、℃、→ 这类符号也算标点，`价格**¥100**元` 在它那里是失效的，GitHub 上是粗体。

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
      // GitHub 上只有两个连着的 ~ 是删除线，三个以上照原样显示。单个的在 markdown-it 里走不到这里
      if (marker === '~' && length !== 2) return { can_open: false, can_close: false, length };

      // 看紧挨着的字。GitHub 扫 `*`、`_` 时当 ~ 不存在，再往外看一个；扫 ~~ 时照常看。到头了算空白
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
}
