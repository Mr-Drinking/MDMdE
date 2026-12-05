# Native (non-WebView) Markdown source editor engines for iOS/iPadOS 26+ (state as of 2026-12-05)

Lens: writing-first editor for long-form Chinese/English prose; GPL-compatible licences acceptable. UNVERIFIED = not confirmed from a primary source. Web editors (CodeMirror in WKWebView) remain the fallback only.

## 1. Runestone: status, features, limits, Markdown grammar, shipping apps

### Takeaway
Verdict: runner-up. Runestone (MIT) is active again and is the most complete ready-made code-editor engine, but its prose features exist only on unreleased `main` and its wrapping and styling model is code-oriented.

### Cited Findings
- MIT, iOS 14+, custom CoreText + Tree-sitter view that "does not subclass UITextView but has an API that is similar" — [LICENSE](https://github.com/simonbs/Runestone/blob/main/LICENSE), [README](https://github.com/simonbs/Runestone).
- Latest release 0.5.2 (25 Mar 2026: iOS 26 and Xcode 26.4 fixes); previous 0.5.1 (11 Jun 2024) — [releases](https://github.com/simonbs/Runestone/releases).
- `main`: last commit 17 Nov 2026; 54 commits since 0.5.2 are unreleased, all by the author on `codex/…` branches: spell checking (#454, 25 Oct), inline Writing Tools (#453), Markdown folding (#467), multilingual spell check (#478, 1 Nov), large-file work (#470, #482) — [commits](https://github.com/simonbs/Runestone/commits/main).
- About 3.3k stars, 13 open issues — [Swift Package Index](https://swiftpackageindex.com/simonbs/Runestone).
- README lists highlighting, line numbers, invisible characters, character pairs, regex search, line-height and kern settings — [README](https://github.com/simonbs/Runestone).
- Exposes `autocorrectionType`, `autocapitalizationType`, smart quotes/dashes, `spellCheckingType`, `inputAccessoryView`; selection UI comes from `UITextInteraction` — [TextView.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/Core/TextView.swift).
- Writing Tools (main only): built on `UIWritingToolsCoordinator`; `writingToolsExcludedRangesProvider`; `writingToolsBehavior` defaults to `.complete`, "Inline support requires iOS 18.2 or later and a device that supports Apple Intelligence" — [PR 453](https://github.com/simonbs/Runestone/pull/453), [TextView.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/Core/TextView.swift).
- Theme API: per-token font, bold/italic traits, colour, background, shadow; no underline or strikethrough — [Theme.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/Appearance/Theme.swift).
- Line height is computed per line fragment from CoreText typographic bounds, so larger heading fonts are architecturally possible but undocumented — [LineTypesetter.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/LineController/LineTypesetter.swift).
- Two wrap modes only. Word mode takes CoreText's break, then looks back up to 100 UTF-16 units for whitespace or punctuation and breaks there; character mode breaks at any cluster — [WordWrappingLineBreakSuggester.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/LineController/LineBreak/WordWrappingLineBreakSuggester.swift).
- `setBaseWritingDirection` is an empty stub (no RTL); no text attachments found — [TextInputView.swift](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/Core/TextInputView.swift).
- IME: marked-text bugs are closed (#312 on 26 Oct 2026; #142; #11 Korean). Open: #407 Gboard backspace deletes three characters (14 Sep 2025), #51 Dynamic Type, #333 gutter blocks selection handle — [issues](https://github.com/simonbs/Runestone/issues).
- Markdown: `TreeSitterMarkdownRunestone` and `TreeSitterMarkdownInlineRunestone`, pinned to tree-sitter-markdown@41ff24a; they "require Runestone's Tree-sitter 0.27.1 integration… A release containing that API is required before switching to a versioned dependency". Captures: `text.title` (not per heading level), `text.strong`, `text.emphasis`, `text.strike`, `text.literal`, `text.uri`, `punctuation.special` — [TreeSitterLanguages](https://github.com/simonbs/TreeSitterLanguages).

### Inferences
- Chinese prose would wrap badly: in word mode each wrapped line ends at its last punctuation mark instead of filling the width, and character mode splits English words. A patch or fork is needed. Device behaviour UNVERIFIED.
- Markdown support today means pinning an unreleased `main` revision.
- Per-level heading sizes need custom queries plus the undocumented variable-height path.

### Gaps
- Third-party apps shipping Runestone: only the author's own app confirmed.
- Look Up/Translate, Scribble and dictation behaviour: UNVERIFIED.

## 2. UITextView + TextKit 2 (iOS 16–27) and SwiftUI TextEditor

### Takeaway
Verdict: build on `UITextView` with TextKit 2, wrapped in `UIViewRepresentable`. It is the only base that supplies the system writing features for free, and Apple is still extending it. SwiftUI `TextEditor` is not realistic here. Main risk: TextKit 2 behaviour on very large documents.

### Cited Findings
- Apple engineer (Jun 2026): UITextView plus the viewport delegate "is definitely the best way to go… You'll have to use your own parser to add syntax highlighting, and then apply this as attributes to the NSTextStorage" — [Apple forum](https://developer.apple.com/forums/thread/832728).
- WWDC26: "Starting with our 2027 releases, UITextView and NSTextView now conform to NSTextViewportLayoutControllerDelegate"; line numbers and collapsible sections by subclassing; `NSTextViewportRenderingSurface` is iOS 27.0+ — [session 370](https://developer.apple.com/videos/play/wwdc2026/370/), [docs](https://developer.apple.com/documentation/uikit/nstextviewportrenderingsurface).
- iOS 27: "`NSTextTable` and its related objects and types are available to UIKit clients" — [release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes).
- "UITextView or NSTextView has to use TextKit 2 to support the full Writing Tools experience. If you are using TextKit 1, you will get a limited experience that just shows rewritten results in a panel" — [WWDC24 session 10168](https://developer.apple.com/videos/play/wwdc2024/10168/).
- Range exclusion: `textView(_:writingToolsIgnoredRangesInEnclosingRange:)` (iOS 18.0), meant for "code listings, proper names, or direct quotes"; `writingToolsBehavior` selects complete, limited or none — [Apple](https://developer.apple.com/documentation/uikit/customizing-writing-tools-behavior-for-system-views).
- Custom views that adopt `UITextInteraction` get only the panel experience for free — [WWDC24 session 10168](https://developer.apple.com/videos/play/wwdc2024/10168/).
- Scribble works by default in "any editable view that implements UITextInput" — [Apple](https://developer.apple.com/documentation/uikit/uiscribbleinteraction).
- Non-destructive styling through `NSTextLayoutManager.setRenderingAttributes(_:for:)` — [Apple](https://developer.apple.com/documentation/uikit/nstextlayoutmanager/setrenderingattributes(_:for:)). Reported TextKit 2 bugs include FB9692714 (rendering attributes do not draw properly) and FB13789916 (bogus `setMarkedText` selection range with the Chinese keyboard) — [STTextView README](https://github.com/krzyzanowskim/STTextView).
- Criticism of TextKit 2, including silent fallback to TextKit 1 when `.layoutManager` is accessed — [Krzyżanowski, 14 Aug 2025](https://blog.krzyzanowskim.com/2025/08/14/textkit-2-the-promised-land/), [Tsai roundup](https://mjtsai.com/blog/2025/08/15/textkit-2-the-promised-land/).
- Caret jumps in a 50,000+-word TextKit 2 UITextView on iOS 17–18.1 (FB15241823) — [Apple forum](https://developer.apple.com/forums/thread/764442).
- SwiftUI: `TextEditor` accepts `Binding<AttributedString>` from iOS 26; "any mutation to an AttributedString invalidates all of its indices"; no attachments — [WWDC25 session 280](https://developer.apple.com/videos/play/wwdc2025/280/), [Apple forum](https://developer.apple.com/forums/thread/787898). WWDC26 advice: "If you have a SwiftUI app, use a ViewRepresentable to include these text views" — [session 370](https://developer.apple.com/videos/play/wwdc2026/370/).
- Typewriter scrolling implemented as a content-offset adjustment on a TextKit 2 UITextView subclass (one small project, 2 Nov 2026) — [quill issue 1309](https://github.com/CodingAnarchy/quill/issues/1309).

### Inferences
- UITextView beats Runestone for prose. Proportional fonts and per-heading sizes are ordinary attributes; system line breaking, autocorrect, text replacement, dictation, Scribble and inline Writing Tools come with the view. Runestone re-implements a subset on unreleased code. Runestone wins only on line numbers before iOS 27 and on very large files.
- Stay on TextKit 2. Dropping to TextKit 1, as FSNotes, Clearly and Paper do, forfeits inline Writing Tools and the iOS 27 hooks. Never touch `layoutManager`.
- On iOS 26, line numbers need a hand-built gutter; the official hooks need iOS 27.
- Typewriter scrolling (offset adjustment on selection change plus bottom inset) and focus mode (dimming outside the current paragraph) look feasible. No authoritative write-up exists.

### Gaps
- No large-document measurements for TextKit 2 on iOS 26/27; fix status of FB15241823 unknown.
- Pitfalls of re-highlighting during IME marked text, and CJK punctuation compression: no sources.
- Look Up/Translate in UITextView was not re-verified (UNVERIFIED).
- SwiftUI `TextEditor` line numbers, find, large-file performance: nothing documented.

## 3. STTextView on iOS

### Takeaway
Verdict: not recommended. An iOS port exists, but it is thinner than the macOS one and adds nothing UITextView lacks for prose. The licence is acceptable in principle.

### Cited Findings
- 2.4.1 (8 Sep 2026), 122 releases, iOS 16+ — [releases](https://github.com/krzyzanowskim/STTextView/releases), [Swift Package Index](https://swiftpackageindex.com/krzyzanowskim/STTextView).
- GPLv3 or commercial: "If you are creating an open source application under a license compatible with the GNU GPL license v3, you may use STTextView under the terms of the GPLv3" — [LICENSE](https://github.com/krzyzanowskim/STTextView/blob/main/LICENSE.md).
- iOS class is `STTextView: UIScrollView` with `UITextInput`, `UITextInteraction`, gutter and marked text. I found no `UIFindInteraction`, `UITextChecker` or Writing Tools code in the UIKit sources (Dec 2026) — [source](https://github.com/krzyzanowskim/STTextView/tree/main/Sources/STTextViewUIKit).
- "mainly developed to serve Swift Studio needs as a source code editor" — [README](https://github.com/krzyzanowskim/STTextView).
- Signal (13 Jun 2016): "the Apple App Store imposes its own license restrictions that are incompatible with the GPL" — [Signal](https://signal.org/blog/license-update/).

### Inferences
- Find, spell check and Writing Tools would all be hand-built on iOS.

### Gaps
- Whether third-party GPLv3 code can ship on the App Store today: UNVERIFIED legal question. The licence text has no App Store exception.

## 4. Neon + SwiftTreeSitter + tree-sitter-markdown

### Takeaway
Verdict: use Tree-sitter only through Runestone. tree-sitter-markdown is adequate for highlighting but declares itself not correctness-grade; Neon is unreleased, recently transferred, and admits TextKit 2 problems.

### Cited Findings
- Neon (BSD-3): "The code on the main branch is still not quite ready for release"; "I have not yet figured out a way to do this with TextKit 2, and it may not be possible without new API" — [README](https://github.com/slsrepo/Neon).
- Repo moved from ChimeHQ to `slsrepo` (last commits 26–27 Aug 2026); no releases. Open: #57 "Doesn't build on OS 26 SDK" (20 Sep 2025), #51 "Markdown highlighting doesn't look right" — [issues](https://github.com/slsrepo/Neon/issues).
- SwiftTreeSitter: BSD-3, v0.10.0 (18 Mar 2026) — [repo](https://github.com/tree-sitter/swift-tree-sitter).
- tree-sitter-markdown (MIT): separate block and inline grammars; "it is not recommended to use this parser where correctness is important"; GFM tables, task lists, strikethrough and front matter on by default. v0.5.4 (24 Oct 2026) "Removes quadratic parse time on long runs of * _ ` ~". 67 open issues, including #273 footnotes — [repo](https://github.com/tree-sitter-grammars/tree-sitter-markdown).

### Inferences
- The two-grammar injection design is why generic clients mis-highlight Markdown; Runestone handles injections itself.

### Gaps
- Identity and plans of Neon's new owner: UNVERIFIED.

## 5. Alternative highlight sources

### Takeaway
Verdict: on UITextView, write a paragraph-scoped highlighter (regex or small scanner) and use the cmark-gfm C core for whole-document structure. Keep the swift-markdown wrapper off the typing path.

### Cited Findings
- Third-party benchmark (22 Nov 2026, Apple M2): 100 KB — cmark-gfm C core 1.68 ms, swift-markdown 24.41 ms; 1 MB — 18.76 ms versus 249.82 ms — [GMSetzer](https://github.com/kerker00/GMSetzer).
- 1.1 MB input: cmark 0.12 s, md4c 0.04 s, commonmark.js 0.59 s (older hardware) — [cmark benchmarks](https://github.com/commonmark/cmark/blob/master/benchmarks.md).
- md4c: SAX-style callbacks, CommonMark 0.31.2, flags for tables, task lists, strikethrough — [md4c](https://github.com/mity/md4c).
- swift-markdown: Apache-2.0, cmark-gfm-based, no tagged releases; draft PR replacing cmark with Swift (20 Jul 2026) unmerged — [repo](https://github.com/swiftlang/swift-markdown), [PR 283](https://github.com/swiftlang/swift-markdown/pull/283).
- FSNotes: regex highlighter (`NotesTextProcessor`) that re-highlights only the edited paragraph from an `NSTextStorageDelegate` — [repo](https://github.com/glushchenko/fsnotes).
- Paper: custom parser with paragraph-level updates on TextKit 1 (4 Mar 2024) — [article](https://dev.to/mihhail/nerdy-internals-of-an-apple-text-editor-10fd).
- Bear uses its own engine, "Panda"; MarkEdit is "built on CodeMirror 6" — [Bear](https://blog.bear.app/2021/06/checking-in-on-panda-the-next-editor-for-bear/), [MarkEdit](https://github.com/MarkEdit-app/MarkEdit).

### Inferences
- A 100 KB full re-parse at about 2 ms fits a debounced keystroke budget. Attribute application, not parsing, is the likely bottleneck.

### Gaps
- Engines of iA Writer, Ulysses, Drafts, 1Writer, Taio and NotePlan: no sources found.

## 6. Open-source native Markdown editors on iOS

### Takeaway
Verdict: FSNotes (MIT) is the only mature, licence-compatible codebase worth mining. The newer TextKit 2 kits are too young to depend on.

### Cited Findings
- FSNotes: MIT, 7.6k stars, 7.6.2 (1 Dec 2026). iOS editor is `class EditTextView: UITextView, UITextViewDelegate, NSLayoutManagerDelegate` (TextKit 1). `TextFormatter` has `bold()`, `italic()`, `list()`, `todo()` and `newLine()` for list continuation — [repo](https://github.com/glushchenko/fsnotes).
- Clearly: FSL-1.1-MIT; "iOS stays on TextKit 1 because TextKit 2 makes `textStorage` effectively dead" — [repo](https://github.com/Shpigford/clearly).
- markdownkit: Apache-2.0, TextKit 2, iOS 17+, source mode, find, formatting controller; pre-1.0, 1 star — [repo](https://github.com/emdzej/markdownkit).
- LapermEditor: TextKit 2 + swift-markdown, requires iOS 27, no LICENSE file — [repo](https://github.com/k-ymmt/LapermEditor).

### Inferences
- Clearly and LapermEditor cannot be reused under a GPL-compatible project; markdownkit is a reference only.

### Gaps
- No known production use of any TextKit 2 kit.

## 7. Spell checking

### Takeaway
Verdict: UITextView gives system spell checking for free, but only as a view-wide switch. A custom view must draw underlines itself with `UITextChecker`.

### Cited Findings
- `spellCheckingType` is a per-view input trait — [Apple](https://developer.apple.com/documentation/uikit/uitextinputtraits/spellcheckingtype).
- `UITextChecker` provides misspelled-range search, guesses, learn/ignore and `availableLanguages` — [Apple](https://developer.apple.com/documentation/uikit/uitextchecker).
- A custom text input view gets no red underline (issue closed 6 Nov 2026) — [Lockbook](https://github.com/lockbook/lockbook/issues/5132).
- Runestone `main` draws its own underlines; exclusion through `textView(_:shouldCheckSpellingIn:)`; "The word being typed and marked text from an input method are excluded until committed"; visible text only — [SpellChecking.md](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/Documentation.docc/SpellChecking.md).
- markdownkit claims spelling suppression for code, LaTeX and links (iOS coverage UNVERIFIED) — [repo](https://github.com/emdzej/markdownkit).

### Inferences
- UITextView appears to have no documented per-range spell-check exclusion (none found; UNVERIFIED that none exists). Accept underlines inside code spans at first.

### Gaps
- Whether `UITextChecker.availableLanguages` includes Chinese: UNVERIFIED; check on device.

## 8. UIFindInteraction

### Takeaway
Verdict: `isFindInteractionEnabled = true` on UITextView gives find and replace for free. Regex search needs custom UI.

### Cited Findings
- iOS 16+, includes replace; custom views adopt `UITextSearching` — [Apple](https://developer.apple.com/documentation/uikit/uifindinteraction).
- `UITextSearchOptions` exposes only string-compare options and `wordMatchMethod` (contains, startsWith, fullWord) — [Apple](https://developer.apple.com/documentation/uikit/uitextsearchoptions). A regex question is unanswered — [Apple forum](https://developer.apple.com/forums/thread/722619).
- Runestone implements the protocol including replace-all; regex only through its own `SearchQuery` API — [source](https://github.com/simonbs/Runestone/blob/main/Sources/Runestone/TextView/SearchAndReplace/UITextSearchingHelper.swift).

### Inferences
- Regex could be added through the options menu plus a custom searcher. UNVERIFIED.

### Gaps
- Known find-panel bugs on iOS 26/27: not researched.

## 9. Table alignment with CJK width

### Takeaway
Verdict: compute cell width with an East Asian Width library. Alignment is only visible in a true 2:1 font, and bundling one costs roughly 16–26 MB per weight.

### Cited Findings
- swift-displaywidth: MIT, v0.2.0, Unicode 18.0 East Asian Width — [repo](https://github.com/ainame/swift-displaywidth).
- Maple Mono CN: OFL 1.1, "CJK with 2:1 alignment… keeping multilingual text and Markdown tables aligned"; V7.9 (5 Dec 2025), V8.0 Beta.4 (22 Nov 2026); CN archive 134 MB — [repo](https://github.com/subframe7536/maple-font).
- Sarasa Gothic (Sarasa Mono SC): OFL 1.1, v1.0.44 (26 Nov 2026) — [repo](https://github.com/be5invis/Sarasa-Gothic).
- LXGW WenKai Mono: OFL 1.1, Regular TTF 26.0 MB — [repo](https://github.com/lxgw/LxgwWenKai).
- Noto Sans Mono CJK SC Regular OTF: 16.4 MB — [repo](https://github.com/notofonts/noto-cjk).

### Inferences
- With a proportional body font, pipes cannot line up on screen; padding then only benefits other editors. Offer alignment as a command, and a monospaced table style as an option.

### Gaps
- Advance ratio of SF Mono/Menlo with PingFang fallback: no source.
- Sarasa per-file size and font subsetting savings: UNVERIFIED.

## 10. Keyboard accessory bar on iOS/iPadOS 26+

### Takeaway
Verdict: use UIKit `inputAccessoryView` on the text view, or a bar pinned to `keyboardLayoutGuide`. Avoid SwiftUI's keyboard toolbar; `UITextInputAssistantItem` is iPad-only.

### Cited Findings
- `UITextInputAssistantItem`: "On iPhone, the text input system ignores the contents" — [Apple](https://developer.apple.com/documentation/uikit/uitextinputassistantitem).
- SwiftUI `.keyboard` placement sits above the software keyboard, or "at the bottom of the screen when a hardware keyboard is attached" — [Apple](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard).
- Sep 2026: the SwiftUI keyboard toolbar's transparent area blocks taps and `Spacer` is ignored on iOS 27 — [Apple forum](https://developer.apple.com/forums/thread/846059).
- Oct 2025 (iOS 26): a `UIMenu` opened from an `inputAccessoryView` toolbar leaves a gap; workaround is pinning the bar to `view.keyboardLayoutGuide.topAnchor` — [Apple forum](https://developer.apple.com/forums/thread/804465).

### Inferences
- Liquid Glass appearance of the bar must be tested on each OS version.

### Gaps
- `inputAccessoryView` behaviour with hardware and floating keyboards: no source.

## 11. CJK emphasis in CommonMark, cmark-gfm and GitHub

### Takeaway
Verdict: still unfixed in CommonMark, cmark-gfm and GitHub. The formatting bar must detect the failing case and fall back to a space, moved punctuation, or `<strong>`/`<em>`.

### Cited Findings
- Spec issue open since 26 May 2020 — [issue 650](https://github.com/commonmark/commonmark-spec/issues/650). Spec PR opened 27 Aug 2026 is still open; the maintainer wants field testing first — [PR 839](https://github.com/commonmark/commonmark-spec/pull/839).
- CJK-friendly amendment: plugins for markdown-it, remark, micromark, marked; ports in Comrak, goldmark, Markdig and GitLab — [markdown-cjk-friendly](https://github.com/tats-u/markdown-cjk-friendly).
- `@lezer/markdown` 1.8.0 supports it; VitePress and Rspress enable it by default (Oct 2026) — [CodeMirror forum](https://discuss.codemirror.net/t/supporting-cjk-friendly-emphasis-in-lezer-markdown/9904).
- cmark-gfm: no adoption found — [repo](https://github.com/github/cmark-gfm). A GitHub API test left literal `**` — [third-party report](https://github.com/NatLee/telepy/pull/362).
- Workarounds: move punctuation outside the delimiters, add a space, or use HTML tags — [MiaoYan](https://miaoyan.app/blog/markdown-bold-italic-strikethrough/).

### Inferences
- Editor highlighting should mirror the chosen target renderer, so text that will not render as bold is not shown bold.

### Gaps
- No first-party GitHub statement found.
