// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 生成一份约 10 万汉字的 Markdown 长文，用来测编辑器内核和预览的长文性能。
// 用法：node scripts/generate-long-doc.mjs [字数，默认 100000] > samples/long-100k.md
const target = Number(process.argv[2] || 100000);
const sentences = [
  '写作这件事，最难的往往不是开头，而是在第三千个字的时候仍然知道自己要去哪里。',
  '工具应该退到后面：打开就能写，写完就能找到，改过的地方随时可以回看。',
  '纯文本的好处在于它不属于任何一个软件，十年以后仍然读得出来。',
  '把一段话删掉再写一遍，常常比在原句上修修补补要快。',
  'Markdown 的标记本身就是排版意图，**加粗**是强调，`代码`是原样，链接指向[别处](https://example.com)。',
  '版本记录让人敢于大改：最坏的结果不过是回到昨天。',
];
let out = '---\ntitle: 长文性能样例\n---\n\n# 长文性能样例\n\n';
let count = 0;
let chapter = 0;
let s = 0;
while (count < target) {
  chapter += 1;
  out += `## 第 ${chapter} 章\n\n`;
  for (let p = 0; p < 6 && count < target; p++) {
    let para = '';
    const n = 4 + ((chapter + p) % 4);
    for (let i = 0; i < n; i++) para += sentences[(s++) % sentences.length];
    out += para + '\n\n';
    count += para.length;
    if (p === 2) out += `- 要点一：第 ${chapter} 章的第一条\n- 要点二：带[链接](#第-${chapter}-章)的一条\n- [ ] 待办：回头补一个例子\n\n`;
    if (p === 4 && chapter % 5 === 0) out += '```swift\nlet words = text.split(separator: " ")\nprint(words.count)\n```\n\n';
  }
}
process.stdout.write(out);
