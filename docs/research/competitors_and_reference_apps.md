# Competitors and reference apps for a native iOS/iPadOS Markdown editor with Git and a local shell

Checked 2026-12-05. **AS** = US App Store page / iTunes Lookup API on that date (version, update date, price, US rating count). **UNVERIFIED** = not confirmed from a source in this session. Research was cut short by a usage limit; gaps are listed.

## 1. Closed-source competitors: engine, folders, preview, Git, shell, price

### Takeaway
No closed-source app covers the whole idea. Writing apps have no Git or shell, developer tools have weak prose and preview features, and Obsidian reaches the feature breadth only through a web view and an unstable mobile Git plugin.

### Cited Findings

| App (version, last update) | Engine | Folder workspace | Preview | Git | Shell | Price | Sources |
|---|---|---|---|---|---|---|---|
| iA Writer 8.2.4 (2026-11-30) | UNVERIFIED | Yes: library tree, open-in-place external folders since 5.2 | KaTeX math, footnotes, task lists, tables; Mermaid not documented | None; pairs with Working Copy | None | One-time. Store shows $19.99 (also £19.99, €19.99); iA's price page says $49.99. Sale or cut: UNVERIFIED | [AS](https://apps.apple.com/us/app/ia-writer-markdown-editor/id775737172), [guide](https://ia.net/writer/support/basics/markdown-guide), [pricing](https://ia.net/pricing), [2019 review](https://thesweetsetup.com/we-updated-our-review-of-the-best-markdown-writing-app-for-ios/) |
| Obsidian 1.15.1 (2026-11-12) | Web view; no Node/Electron APIs on mobile; "Capacitor" per forum users only | Yes: vault of plain .md files; tabs | LaTeX and Mermaid built in (per a competitor's page) | Plugin only: isomorphic-git, "highly unstable", no SSH | None | Free; Sync $4–5/month | [AS](https://apps.apple.com/us/app/obsidian-connected-notes/id1557175442), [docs](https://docs.obsidian.md/Plugins/Getting+started/Mobile+development), [forum](https://forum.obsidian.md/t/what-technology-obsidian-mobile-is-developed-with/40125), [plugin README](https://raw.githubusercontent.com/vinzent03/obsidian-git/master/README.md), [pricing](https://obsidian.md/pricing), [comparison](https://www.inkiostro.app/best-markdown-editor-ipad) |
| Bear 3.0.7 (2026-11-30) | Native UI, home-grown parser | No: own database | MathJax, Mermaid (2.9.2, July 2026), footnotes, tables | None | None | Free; Pro $2.99/month, $29.99/year | [AS](https://apps.apple.com/us/app/bear-markdown-notes-journal/id1016366447), [FAQ](https://bear.app/faq/), [blog](https://blog.bear.app/2023/08/behind-the-scenes-of-the-journey-to-bear-2/) |
| 1Writer 3.3.8 (2025-09-24; only bug fixes since 2021) | UNVERIFIED | Yes: adds folders from iCloud Drive, On My Device, Working Copy | MultiMarkdown, LaTeX (2020), checklists | Via Working Copy folders | None | $4.99 | [AS](https://apps.apple.com/us/app/1writer-markdown-text-editor/id680469088) |
| Taio 1.68.0 (2023-09-13; none since) | UNVERIFIED | "Open file system"; multi-tab | GFM, math, diagrams | None listed | None | Free; Pro $1.49/month, lifetime about $30–47 | [AS](https://apps.apple.com/us/app/taio-markdown-text-actions/id1527036273) |
| Textastic 10.9.10 (2026-10-21) | Native (Core Text) | Opens Working Copy repos as external folders; tabs | HTML/Markdown preview; math and Mermaid not listed | Via Working Copy | SSH terminal (remote only) | Free; Pro $2.99/month, $19.99/year, $69.99 once | [AS](https://apps.apple.com/us/app/textastic-code-editor/id1049254261), [site](https://www.textasticapp.com/) |
| Working Copy 7.0.9 (2026-11-26) | UNVERIFIED | Repos exposed through Files; may live outside the sandbox | Markdown/HTML preview, custom stylesheets | Full client: merge, rebase, LFS, signing, PR review | None; SSH commands were split into a separate app | Free; Pro unlock $29.99 once, upgrades $14.99 | [AS](https://apps.apple.com/us/app/git-client-working-copy/id896694807), [site](https://workingcopyapp.com/), [interview](https://share.transistor.fm/s/36b29bb0/transcription) |
| Runestone 1.6.2 (2026-09-10) | Native (own MIT framework, Tree-sitter) | No file tree or tabs (reviewers ask for both) | None; highlighting only | None | None | Free; Premium $9.99 once | [AS](https://apps.apple.com/us/app/runestone-text-editor/id1548193893), [site](https://runestone.app/) |
| NotePlan 3.22.1 (2026-12-01) | "Native apps" (self-described) | Plain-text notes in folders; CloudKit or iCloud Drive; arbitrary folders UNVERIFIED | UNVERIFIED | None listed | None | Subscription, from $59.99/year | [AS](https://apps.apple.com/us/app/noteplan-to-do-list-notes/id1505432629) |
| Ulysses 42.1 (2026-11-05) | UNVERIFIED | Own library; external folders appear in release notes | Equations (release notes); no Mermaid per a competitor's page | None | None | $5.99/month, $39.99/year; $199.99 perpetual | [AS](https://apps.apple.com/us/app/ulysses-writing-app/id1225570693), [comparison](https://www.inkiostro.app/best-markdown-editor-ipad) |

- **MWeb** 4.8.5 (2026-11-12): UIKit; GFM with TOC, tables, math, task lists, footnotes, Mermaid; Folders mode; $14.99 once or $9.99/year. [AS](https://apps.apple.com/us/app/mweb-markdown-writing-notes/id1183407767). sspai (May 2025) calls it "移动端体验最强的百搭编辑器". [sspai](https://sspai.com/post/99157)
- **Metion** 3.9.10 (2026-11-30; Chinese developer): plain files, iCloud, a built-in Git client since 2.0 (2021), "中文输入法不抖动、中英文字词之间自动空格", WeChat export; ¥128 once plus ¥45 Pro subscription; 2,766 CN ratings. [AS CN](https://apps.apple.com/cn/app/id1530965242), [sspai 2021](https://sspai.com/post/68722)
- **Paper** v117 (2026-11-26): Objective-C, no third-party dependencies, own parser; Pro IAPs from $14.99 to $199.99. [AS](https://apps.apple.com/us/app/paper-writing-app-notes/id1476984841), [developer](https://dev.to/mihhail/9-years-of-apple-text-editor-solo-dev-8hh)
- Stale: [Byword](https://apps.apple.com/us/app/byword/id482063361) (2020-04-09), [Koder](https://apps.apple.com/us/app/koder-code-editor/id1447489375) (2022-04-19), [Kodex](https://apps.apple.com/us/app/kodex/id1038574481) (2024-04-01), [Logseq](https://apps.apple.com/us/app/logseq/id1601013908) (2024-04-23).
- **Lettera** (Bear team): file- and folder-based editor with tabs and MathJax; Swift, AppKit, TextKit 1; macOS TestFlight beta since June 2026; price unannounced. [9to5Mac](https://9to5mac.com/2026/06/19/bear-app-developers-announce-lettera-a-beautiful-markdown-editor-for-mac/), [Tietze](https://christiantietze.de/portfolio/lettera/). An iOS version is UNVERIFIED: the iOS listing indexed as "Lettera" is an unrelated app, now [Inkiostro](https://apps.apple.com/us/app/inkiostro-markdown-editor/id6752715912).
- 2026 newcomers with plain files, KaTeX and Mermaid: Inkiostro, [SoloMD](https://apps.apple.com/us/app/solomd-markdown-editor-note/id6762498874), [Linen](https://apps.apple.com/app/id6775062589), [Dawn](https://apps.apple.com/app/id6761390380); with Git sync: [GitSync.md](https://apps.apple.com/us/app/gitsync-md-git-client/id6758960270), [Klad](https://apps.apple.com/app/id6759737357), [GitWriter](https://apps.apple.com/app/id6757675586).

### Inferences
- The gap is the combination. Each feature already exists somewhere on iOS.
- Metion is the closest writing-focused rival for Chinese users. Lettera would become the closest for file-based writing if it reaches iPad.
- Many 2026 newcomers offer plain files, KaTeX and Mermaid, so differentiation must come from Git, the shell and editing quality.

### Gaps
- No primary statement of the text engine for iA Writer, 1Writer, Taio, Working Copy or Ulysses.
- Nota and "Markdown Editor Pro": no matching iOS app identified (closest: "Markdown゜ / Markdown Pro 2.0").
- CJK handling, large-file performance and tabs were not tested per app.

## 2. Does any app already combine an editor, Git and a local shell?

### Takeaway
Yes for code, no for prose. Code App ships a Monaco editor, libgit2 and an ios_system terminal in one MIT-licensed, $6.99 App Store app. I found no writing-focused Markdown app with both Git and a local shell.

### Cited Findings
- Code App 1.12.4 (2026-11-24): $6.99, no IAP, 4.0 from 306 US ratings, about 1 GB, iPhone/iPad/Vision, on the store since 2020. [AS](https://apps.apple.com/us/app/code-app/id1512938504)
- MIT; 4.0k stars, 579 open issues; last commits 2026-11-05. [repo](https://github.com/thebaselab/codeapp), [commits](https://github.com/thebaselab/codeapp/commits/main)
- Stack: Monaco (web) plus an optional Runestone mode; terminal with "70+ commands" from ios_system frameworks; Git through SwiftGit2/libgit2 (clone, commit, push, pull, branches) and the `lg2` CLI, since command-line git is unavailable "because of a licensing issue"; bundled Python 3.9.2, Node 18.19, PHP 8.3.2, Clang 14, OpenJDK 8. [README](https://raw.githubusercontent.com/thebaselab/codeapp/main/README.md), [build script](https://raw.githubusercontent.com/thebaselab/codeapp/main/downloadFrameworks.sh), [Git docs](https://code.thebaselab.com/guides/version-control)
- Limits: no subprocesses or native modules; cannot open whole folders from OneDrive or Dropbox; reviewers report hard touch text selection and an outdated Python. [docs](https://code.thebaselab.com/), [FAQ](https://code.thebaselab.com/extras/frequently-asked-questions)
- Others: [Pyto](https://apps.apple.com/us/app/pyto-ide/id1436650069) 20.0.4 (2026-12-05; MIT) has an editor, terminal and "basic git operations". [a-Shell](https://apps.apple.com/us/app/a-shell/id1473805438) 2.4.0 (2026-11-24; BSD-3) offers vim, `lg2`, Python and TeX through [ios_system](https://raw.githubusercontent.com/holzschu/a-shell/master/README.md). [iSH](https://raw.githubusercontent.com/ish-app/ish/master/LICENSE.md) (GPLv3 plus iOS terms) emulates x86 Linux. [Blink](https://raw.githubusercontent.com/blinksh/blink/raw/README.md) (GPLv3) adds ios_system commands to SSH/Mosh.
- Textastic, Koder and [Buffer Editor](https://apps.apple.com/us/app/buffer-editor-code-editor/id502633252) terminals are SSH clients.
- App Review: Apple threatened to remove iSH and a-Shell under guideline 2.5.2 in late 2020 and reversed both in November 2020. [iSH](https://ish.app/app-store-removal), [Tsai](https://mjtsai.com/blog/2020/11/09/ish-and-a-shell-vs-the-app-store/). In March 2026 Apple blocked updates to vibe-coding apps (Replit, Vibecode), citing 2.5.2. [MacRumors](https://www.macrumors.com/2026/03/18/apple-blocks-updates-for-vibe-coding-apps/)

### Inferences
- An editor with Git and a local shell is shippable: Code App has passed review for six years, and the shell apps above all shipped updates in November–December 2026.
- The 2026 enforcement hit apps that generate and run new apps. Guideline 2.5.2 remains a risk for anything that downloads executables.

### Gaps
- No sales figures for Code App. "Servediter" is a remote code-server client; status UNVERIFIED.

## 3. Open-source reference code, and open-source apps sold on the App Store

### Takeaway
Permissive code exists for every feature, and several open-source apps are sold on the App Store. None publishes revenue, and their rating counts are small.

### Cited Findings

| Project | License | Stack | Activity | Store model |
|---|---|---|---|---|
| [FSNotes](https://raw.githubusercontent.com/glushchenko/fsnotes/master/README.md) | MIT | Swift, native macOS and iOS; plain files, iCloud Drive, Mermaid, MathJax, "optional Git backups" (iOS scope UNVERIFIED) | [commits](https://github.com/glushchenko/fsnotes/commits/master) to 2026-12-04; 7.6k stars | [$4.99 paid](https://apps.apple.com/us/app/fsnotes/id1346501102); 87 ratings |
| Code App | MIT | Swift, Monaco web view, ios_system, libgit2 | November 2026 | $6.99 paid; 306 ratings |
| [Runestone](https://raw.githubusercontent.com/simonbs/Runestone/main/README.md) | MIT | Swift, Tree-sitter; example app includes Markdown | [commits](https://github.com/simonbs/Runestone/commits/main) to 2026-11-17 | App free plus $9.99 |
| [MarkEdit](https://raw.githubusercontent.com/MarkEdit-app/MarkEdit/main/README.md) | MIT | macOS only; CodeMirror 6 in a native web view; strict GFM; README mentions no iOS version | Active | Free |
| [GitJournal](https://raw.githubusercontent.com/GitJournal/GitJournal/master/README.md) | AGPL (author) plus Apache-2.0 (contributors), because "the Apple App Store ... doesn't allow AGPL" | Dart (Flutter UNVERIFIED) | [Repo](https://github.com/GitJournal/GitJournal/commits/master) May 2026; iOS build 2022-06-29 | [$3.99](https://apps.apple.com/us/app/gitjournal/id1466519634); 18 ratings (3.1) |
| [GitSync.md](https://raw.githubusercontent.com/CodyBontecou/Sync.md/main/README.md) | MIT | SwiftUI, libgit2.xcframework (libssh2, OpenSSL); merge, stash, LFS, SSH | 2026-12-01 | Free plus $9.99 unlock; 17 ratings |
| [SoloMD](https://raw.githubusercontent.com/zhitongblog/solomd/main/README.md) | MIT | Tauri 2, Vue 3, CodeMirror 6, Rust, libgit2 | 2026-12-04; 1.8k stars | Free plus tips |
| [Edhita](https://raw.githubusercontent.com/tnantoka/edhita/master/README.md) | MIT | SwiftUI, Ink parser | 2026-01-15 | Free |
| Blink Shell | [GPLv3](https://raw.githubusercontent.com/blinksh/blink/raw/COPYING) | hterm, ios_system, mosh | 2026-11-16 | [$19.99/year](https://apps.apple.com/us/app/blink-shell-build-code/id1594898306); 3.1 from 431 |
| a-Shell, ios_system | [BSD-3](https://raw.githubusercontent.com/holzschu/ios_system/master/LICENSE) | Commands run in-process; SwiftTerm | 2026-11-24 | Free |

- Building blocks: [SwiftGit2](https://raw.githubusercontent.com/SwiftGit2/SwiftGit2/master/LICENSE.md) MIT; [swift-markdown](https://raw.githubusercontent.com/swiftlang/swift-markdown/main/LICENSE.txt) Apache-2.0; [STTextView](https://raw.githubusercontent.com/krzyzanowskim/STTextView/main/LICENSE.md) GPLv3 or commercial; [Notesnook](https://raw.githubusercontent.com/streetwriters/notesnook/master/README.md) GPLv3, React Native.
- Recent small native Swift Markdown editors are thin: [MDEditor](https://github.com/Seeingu/MDEditor) (Apache-2.0, TextKit 2, archived December 2024); [Markflow](https://github.com/madebysan/markflow) (MIT, 2 commits).
- Blink's reviews repeatedly object to its subscription. A third-party [gist](https://gist.icoder.workers.dev/fguisso/5834e6d2cf04257be8584b2d12e54a9b) says self-built copies hit a paywall since v18.2 (UNVERIFIED).
- Dash's developer reported GPL-violating re-uploads after open-sourcing ([MacStories](https://www.macstories.net/news/dash-returns-to-the-ios-app-store/), search snippet only; UNVERIFIED).

### Inferences
- Paid plus open source is workable but not proven lucrative: every precedent has under 450 US ratings.
- MIT and BSD parts can be shipped freely. GPL and AGPL parts need care on the App Store, as GitJournal's dual licence shows. MIT also permits rebranded resale.

### Gaps
- No revenue data for any paid open-source app; no clone incidents found for FSNotes or Code App.
- A 2025 report that FSNotes was removed from EU App Stores could not be opened (UNVERIFIED).

## 4. User pain points, especially Chinese-language writers

### Takeaway
Complaints cluster around Obsidian's speed and sync on iOS, two-app Git workflows, and second-class CJK handling.

### Cited Findings
- Obsidian iOS: an [8-second startup](https://forum.obsidian.md/t/ios-4-8-second-boot-time/119292) report (2026), [30 fps on iPad](https://forum.obsidian.md/t/ipad-obsidian-frame-rate-capped-at-30-fps-safari-on-the-same-device-runs-at-60/119156), [crash loops past 30k files](https://forum.obsidian.md/t/ios-obsidian-app-crash-loop-once-passing-30k-files/109666). A November 2026 App Store review: a progress bar "almost every time I launch", iCloud "just not reliable".
- Reddit thread titles and snippets (pages not opened): startup on iPad ["is a catastrophe"](https://www.reddit.com/r/ObsidianMD/comments/179y3mx/love_the_product_but_startup_time_on_ipadios_is_a/); Git on iPad ["quite complicated and not fluid"](https://www.reddit.com/r/ObsidianMD/comments/140b306/obsidian_git_ipad/); [slow adoption of native features](https://www.reddit.com/r/ObsidianMD/comments/1vcxlcj/for_those_that_use_obsidian_on_ios_how_do_you/) such as multiple windows.
- V2EX (November 2026), ["Obsidian 愈发卡顿了"](https://www.v2ex.com/t/1258075): plugins blamed; "总感觉打字有延迟".
- External-keyboard freezes on iPadOS 26 were reported in Obsidian, Drafts, iA Writer and Bear, and attributed to Apple. [forum](https://forum.obsidian.md/t/major-ipados-26-bug-with-external-keyboard/106187)
- CJK: CommonMark `**` emphasis fails next to full-width punctuation. [CommonMark](https://talk.commonmark.org/t/bold-failure-in-chinese-sentence-because-of-the-usage-of-chinese-punctuation-is-different-from-english/3478), [Obsidian](https://forum.obsidian.md/t/markdown-treat-cjk-punctuation-symbols-as-letters/34354). Obsidian's iOS [CJK IME](https://forum.obsidian.md/t/bug-ios-cjk-ime-unable-to-work-continuously-when-there-are-long-text-in-the-note/34948) breaks in long notes (date UNVERIFIED).
- iA Writer in Chinese ([sspai 2022](https://sspai.com/post/75025)): templates "遇上中文直接丑到无法直视"; style check "并不支持中文写作模式". A [January 2026 review](https://anotherdayu.com/2026/7669/) likes its iPad feel but finds it weak for long-form version control.
- [sspai 2025](https://sspai.com/post/99157): "iCloud 是便捷同步工具，但不是版本控制系统"; Ulysses is "界面优雅但较为封闭".
- Other signals: Paper's developer brute-forced font fallback for non-alphabetic languages; Runestone shipped Korean and marked-text fixes (2022); iA Writer reviewers miss WYSIWYG and Bear reviewers miss folders (AS pages above); [HN](https://news.ycombinator.com/item?id=49866597) (September 2026) calls a heading outline "an absolute requirement".

### Inferences
- Chinese writers want stable IME composition, CJK–Latin spacing, CJK-safe emphasis, CJK word counts and WeChat export, which is what Metion markets.
- Built-in Git answers a stated need (versions beyond iCloud) that now takes Working Copy plus automation.

### Gaps
- Few 2025–2026 Chinese threads about iPad Markdown apps were found.

## 5. Pricing norms and market size

### Takeaway
One-time prices cluster at $5–30, with outliers at $70–200. Subscriptions run $20–40 per year. Public evidence points to a small niche.

### Cited Findings
- One-time: 1Writer and FSNotes $4.99, Code App $6.99, Runestone and GitSync.md $9.99, MWeb $14.99, iA Writer $19.99 or $49.99, Working Copy $29.99, Textastic $69.99. Subscriptions: Textastic and Blink $19.99/year, Bear $29.99, Ulysses $39.99, Obsidian Sync $48 (AS pages above).
- Working Copy: about $30 once, paid upgrades roughly yearly at half price; no subscription because most users treat it as a second Git client; growth by word of mouth. [interview](https://share.transistor.fm/s/36b29bb0/transcription)
- Paper: a $200 lifetime price drew "1 or 2 sales"; $100 worked; "There are simply not enough (reachable) people who need these kinds of ultra-simple writing apps". [developer](https://dev.to/mihhail/9-years-of-apple-text-editor-solo-dev-8hh)
- Textastic moved from paid upfront to freemium on 2025-04-03. [FAQ](https://www.textasticapp.com/v10/manual/purchasing_billing_faq.html)
- Scale: iA claims over two million writers in 15 years (self-reported). [iA](https://ia.net/writer/zh-hans). US rating counts: Bear 6.9K, Working Copy 3.8K, Obsidian 2.9K, Textastic 2.6K, Runestone 2.2K, iA Writer 1.6K.
- AppGoblin estimates (third party, low reliability): [Working Copy](https://appgoblin.info/apps/896694807) 501K installs, 29K monthly users, under $10K/month; [Textastic](https://appgoblin.info/apps/1049254261) 381K, 18K, under $10K/month; [iA Writer](https://appgoblin.info/apps/775737172) 245K, 13K; [Code App](https://appgoblin.info/apps/1512938504) 107K, 6.8K.

### Inferences
- A paid open-source newcomer should plan for modest sales unless it reaches writers beyond the developer niche.

### Gaps
- No first-party revenue or download figures for any app here.

## 6. First-hand developer accounts, including AI-agent builds

### Takeaway
Native text editing took experienced solo developers 1.5 to 3 years. Agent-built precedents exist for SwiftUI apps and a web-based editor, not for a native text engine.

### Cited Findings
- Runestone took 18 months of spare time to 1.0. [site](https://runestone.app/)
- Bear 2 took "just over three years; five if you want to get technical"; its parser was restarted about six months in. [blog](https://blog.bear.app/2023/08/behind-the-scenes-of-the-journey-to-bear-2/)
- Paper: two years to the Mac launch, iOS two years later; native apps are "death by a thousand crashes". [developer](https://dev.to/mihhail/9-years-of-apple-text-editor-solo-dev-8hh)
- MarkEdit chose CodeMirror: "TextKit is not better than contentEditable". [wiki](https://raw.githubusercontent.com/wiki/MarkEdit-app/MarkEdit/Why-MarkEdit.md)
- STTextView's author, after four years: TextKit 2 is "lacking and unexpectedly difficult to use correctly". [blog](https://blog.krzyzanowskim.com/2025/08/14/textkit-2-the-promised-land/)
- SoloMD is "written, tested and released almost entirely by Claude Code" under a human maintainer (web-based editor). GitSync.md carries agent rules with QA-evidence requirements ([CLAUDE.md](https://raw.githubusercontent.com/CodyBontecou/Sync.md/main/CLAUDE.md)); its agent-written share is UNVERIFIED.
- [Karunaratne](https://indragie.com/blog/i-shipped-a-macos-app-built-entirely-by-claude-code) (July 2025): a 20,000-line macOS SwiftUI app with under 1,000 hand-written lines; the agent was good at SwiftUI, weak at Swift Concurrency and xcodebuild, and could not exercise the running app.
- [Crosley](https://www.blakecrosley.com/guides/ios-agent-development) (updated 2026-11-25; eight App Store apps): agents "fail at hand-editing .pbxproj project files, code signing, and visual debugging".
- [Roua](https://dev.to/dragos_roua/vibe-coding-for-senior-ios-developers-6-takeaways-after-shipping-10-apps-in-4-months-4la0) (2026; ten apps in four months): about 30% spec, 20% generation, 50% verification.

### Inferences
- The riskiest part of an agent-led build is a custom text engine with CJK input, which agents cannot check visually. Reusing Runestone or a CodeMirror web view reduces that risk.

### Gaps
- No credible first-hand account of an agent-built native iOS text editor, Git client or terminal of this complexity.
