# GFM preview and VS Code-like Markdown link intelligence on iOS/iPadOS 26+ (state on 2026-12-05)

All sources fetched 2026-12-05 unless dated. "npm" = registry.npmjs.org metadata (version, release date, license). Sizes are my own measurements on the published npm tarballs, written raw / gzip -9. "Own experiment" = run in this session, not a published source.

## 1. Renderer architecture options and GFM feature coverage

### Takeaway
Recommended: WKWebView + markdown-it with the VS Code/MarkEdit plugin set; it is the only route where every required feature has a maintained component. cmark-gfm to HTML is a workable second choice with more custom code; no fully native renderer covers footnotes, inline HTML, alerts and Mermaid.

### Cited Findings
- markdown-it 15.0.3 (2026-10-16, MIT; 14.3.3 legacy line released the same day); browser bundle 100,786 / 41,283 B — [npm](https://registry.npmjs.org/markdown-it)
- Plugins (npm): markdown-it-footnote 4.0.0 (2023-12-06, MIT); markdown-it-task-lists 2.1.1 (2018-03-06, ISC, stale; alternatives @hackmd/markdown-it-task-lists 2.1.4, 2024-03-27, and @mdit/plugin-tasklist 1.3.1, 2026-11-20); markdown-it-github-alerts 1.0.1 (2026-01-16, MIT; output "compatible with the GitHub's output"); markdown-it-front-matter 0.2.4 (2024-04-04, MIT); @vscode/markdown-it-katex 1.1.2 (2025-07-07, MIT) — [npm](https://registry.npmjs.org/markdown-it-github-alerts), [alerts README](https://github.com/antfu/markdown-it-github-alerts)
- VS Code's preview is markdown-it ^14.2.0 with `html: true`, highlight.js ^11.8.0, morphdom ^2.7.7, its own front-matter rule, and KaTeX through the markdown-math extension — [package.json](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/package.json), [markdownEngine.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/markdownEngine.ts)
- MarkEdit-preview 1.15.0 (2026-12-01, MIT) ships the full stack in a WKWebView: markdown-it ^15.0.3, footnote, front-matter, github-alerts, task-lists, highlightjs, dompurify ^3.5.0, katex ^0.19.1, mermaid ^12.3.0, github-markdown-css — [package.json](https://github.com/MarkEdit-app/MarkEdit-preview/blob/main/package.json)
- unified route (all MIT): unified 11.0.5 (2024-06-19); remark-gfm 4.0.1 (2025-02-10) covers "autolink literals, footnotes, strikethrough, tables, tasklists"; remark-math 6.0.0; remark-frontmatter 5.0.0; rehype-raw 7.0.0; rehype-sanitize 6.0.0; rehype-katex 7.0.1; alerts only via third-party remark-github-blockquote-alert 2.1.1 (2026-11-19) — [remark-gfm](https://github.com/remarkjs/remark-gfm), [npm](https://registry.npmjs.org/remark-gfm)
- marked 18.4.0 (2026-11-30, MIT; 57,464 / 17,407 B): `gfm` on by default; footnotes, alerts and token positions come from third-party extensions (marked-footnote, marked-alert, marked-token-position); built-in sanitiser removed in v8, docs recommend DOMPurify — [marked docs](https://marked.js.org/using_advanced), [npm](https://registry.npmjs.org/marked)
- cmark-gfm 0.29.0.gfm.14 (2026-11-18, BSD-2): extensions table, strikethrough, autolink, tagfilter, tasklist; opt-in `CMARK_OPT_FOOTNOTES`; `CMARK_OPT_UNSAFE` to pass raw HTML; no alerts, front matter or math — [cmark-gfm.h](https://github.com/github/cmark-gfm/blob/master/src/cmark-gfm.h), [changelog](https://github.com/github/cmark-gfm/blob/master/changelog.txt)
- Apps using cmark-gfm to HTML to WKWebView: Clearly 3.3.0 (2026-08-23; macOS and iOS 17+; FSL-1.1-MIT) with bundled KaTeX, Mermaid, highlight.js and hand-written front-matter stripping; MiaoYan V4.13.0 (2026-12-03, MIT, macOS) with hand-written alert post-processing — [Clearly](https://github.com/Shpigford/clearly), [MiaoYan](https://github.com/tw93/MiaoYan)
- comrak 1.3.0 (2026-12-03, BSD-2-Clause, Rust): passes GFM spec 670/670; extensions include alerts, footnotes, front matter, math, tasklist, autolink, `sourcepos` — [comrak README](https://github.com/kivikakk/comrak), [crates.io](https://crates.io/crates/comrak)
- MarkdownUI 2.4.1 (2024-10-11, MIT): "MarkdownUI is in maintenance mode. New development is happening in Textual" (README change 2025-12-28); supports images, headings, lists incl. task lists, blockquotes, code blocks, tables — [README](https://github.com/gonzalezreal/swift-markdown-ui), [announcement](https://github.com/gonzalezreal/swift-markdown-ui/discussions/437)
- Textual exists: 0.5.0 (2026-06-15, MIT, iOS 18+), parses with Foundation's `AttributedString` Markdown parser, has math and code highlighting; README names headings, lists, code blocks, tables, images; nothing on footnotes, HTML, alerts — [Textual](https://github.com/gonzalezreal/textual)
- LiYanan2004/MarkdownView 3.0.0 (2026-07-05, MIT, iOS 16+): built on swift-markdown, SwiftMath, Highlightr — [repo](https://github.com/LiYanan2004/MarkdownView)
- Lakr233/MarkdownView 4.8.7 (2026-11-28, MIT, UIKit): "not a full-spec CommonMark renderer"; "HTML blocks and other long-tail CommonMark constructs are rendered as plain text or simplified — by design" — [repo](https://github.com/Lakr233/MarkdownView)
- keitaoouchi/MarkdownView 2.1.1 (2026-10-22, MIT) is itself WKWebView + markdown-it + highlight.js — [repo](https://github.com/keitaoouchi/MarkdownView)

### Inferences
- Own test of the markdown-it 15.0.3 bundle (`html: true, linkify: true`): built in = tables, strikethrough, URL autolinks, raw inline/block HTML, `token.map` line ranges; needs plugins = task lists, footnotes, alerts, front matter, math.
- Coverage of the required set: (a) markdown-it + plugins: all, in JS, inside the web view that Mermaid needs anyway. (b) cmark-gfm: tables, task lists, strikethrough, autolinks, footnotes, raw HTML; alerts, front matter and math delimiters must be written by hand (comrak has them but needs Rust FFI). (c) native SwiftUI/UIKit: none renders inline HTML, footnotes, alerts, video/audio.

### Gaps
- unified and marked coverage taken from docs, not tested. mdast position data: UNVERIFIED in this run.
- A maintained Swift package wrapping comrak: UNVERIFIED (not searched).

## 2. swift-markdown footnotes, cmark-gfm status, and GitHub's own renderer

### Takeaway
swift-markdown does not expose footnotes (nor autolinks, alerts, front matter, math). cmark-gfm has footnotes, no alerts, and still gets security releases. GitHub's open-source pipeline now runs through commonmarker, which wraps Rust comrak.

### Cited Findings
- swift-markdown (now swiftlang/swift-markdown; 0.9.0, 2026-09-21; Apache-2.0; HEAD 2026-11-02) attaches only the `table`, `strikethrough`, `tasklist` cmark extensions and never sets `CMARK_OPT_FOOTNOTES`; no footnote node types exist in its sources — [CommonMarkConverter.swift](https://github.com/swiftlang/swift-markdown/blob/main/Sources/Markdown/Parser/CommonMarkConverter.swift)
- The underlying C fork swift-cmark (gfm branch, 0.9.0, 2026-09-17, BSD-2) does have `CMARK_OPT_FOOTNOTES` and footnote nodes — [swift-cmark](https://github.com/swiftlang/swift-cmark/tree/gfm)
- cmark-gfm 0.29.0.gfm.14 (2026-11-18): "Fix use-after-free in inline footnote reference parsing: GHSA-84x9-qqwv-3w4q"; README, header and changelog contain no alert support — [changelog](https://github.com/github/cmark-gfm/blob/master/changelog.txt)
- github/markup: "Markdown rendering supports CommonMarker 0.x and 2.x"; pipeline = convert, sanitise ("aggressively removing ... `script` tags, inline-styles, and `class` or `id` attributes"), highlight, then filters for emoji, task lists, anchors, autolinking — [github/markup README](https://github.com/github/markup#readme)
- commonmarker is a "Ruby wrapper for Rust's comrak crate" with `alerts`, `footnotes`, `front_matter_delimiter`, `math_dollars` options — [commonmarker README](https://github.com/gjtorikian/commonmarker)
- GitHub alerts (NOTE, TIP, IMPORTANT, WARNING, CAUTION) shipped 2023-12-14 — [GitHub changelog](https://github.blog/changelog/2023-12-14-new-markdown-extension-alerts-provide-distinctive-styling-for-significant-content/)

### Inferences
- swift-markdown also lacks GFM autolink literals and tagfilter (not attached); its `Aside` type handles DocC "Note:" prefixes, not `[!NOTE]`.

### Gaps
- Which parser github.com production runs today (comrak via commonmarker 2.x, or cmark-gfm): UNVERIFIED, not publicly documented.

## 3. Mermaid

### Takeaway
Mermaid 12.4.1 is a 5.8 MB (1.66 MB gzip) offline bundle that needs a browser DOM. One credible DOM-free renderer now exists (merman, Rust, Swift XCFramework), but it is ten months old and 0.x; for full fidelity a web view is still the safe choice.

### Cited Findings
- mermaid 12.4.1 (2026-12-01, MIT; 12.0.0 on 2026-09-10; 13.0.0 betas exist); `dist/mermaid.min.js` 5,757,583 / 1,659,482 B; @mermaid-js/tiny 12.4.1 3,067,636 / 833,705 B — [npm](https://registry.npmjs.org/mermaid), [npm tiny](https://registry.npmjs.org/@mermaid-js/tiny)
- "Mermaid v12.0.0+'s published bundles target ES2024 and are aimed to support Safari 17.4 or later"; ELK is bundled and default since v12; Tiny omits Mindmap, Architecture, KaTeX, lazy loading, ELK — [Mermaid usage docs](https://github.com/mermaid-js/mermaid/blob/master/docs/config/usage.md)
- `securityLevel`: `strict` (default; "HTML tags in the text are encoded and click functionality is disabled"), `antiscript`, `loose`, `sandbox` ("all rendering takes place in a sandboxed iframe") — [same docs](https://github.com/mermaid-js/mermaid/blob/master/docs/config/usage.md)
- GitHub renders Mermaid inside an iframe so user content is isolated (2022-02-14) — [GitHub blog](https://github.blog/developer-skills/github/include-diagrams-markdown-files-mermaid/)
- Offline WKWebView use is proven: MarkEdit-preview calls `mermaid.run({nodes})` in an off-screen element and switches `default`/`dark` theme with `prefers-color-scheme`; Clearly bundles Mermaid on iOS 17+ — [mermaid.ts](https://github.com/MarkEdit-app/MarkEdit-preview/blob/main/src/features/mermaid.ts), [Clearly](https://github.com/Shpigford/clearly)
- merman 0.12.0 (2026-12-04; MIT OR Apache-2.0, with EPL-2.0 ELK in default features; first published 2026-02-23): "targets Mermaid 12.4.1 syntax, behavior, and SVG structure"; "Used by Zed"; Swift binding renders "on iOS and macOS without a WebView or JavaScript runtime" (UniFFI XCFramework, iOS 14+); 37 diagram families in its parity matrix; caveat "Text measurement, host fonts, HTML labels, and hand-drawn paths can differ from browser output"; default SVG may contain `<foreignObject>` HTML labels — [merman README](https://github.com/Latias94/merman), [crates.io](https://crates.io/crates/merman)
- merman release assets: `Merman-swiftpm-v0.12.0.zip` 110 MB (multi-slice archive); one iOS arm64 native library 12.2 MB gzipped — [releases](https://github.com/Latias94/merman/releases)
- mermaid-rs-renderer 0.3.1 (2026-07-06, MIT): 23 diagram types, "under active early development ... may not yet match mermaid-cli in all cases" — [repo](https://github.com/1jehuang/mermaid-rs-renderer)
- beautiful-mermaid 1.1.3 (2026-02-26, MIT): TypeScript, "Zero DOM dependencies", 6 diagram types — [repo](https://github.com/lukilabs/beautiful-mermaid)

### Inferences
- merman outputs SVG, which still has to be displayed; inside a WKWebView preview that is free, natively it needs an SVG rasteriser and merman's `resvg-safe` output. Use mermaid.js first; keep merman as an option for export or thumbnails.
- Lazy-inject the Mermaid script only when a `mermaid` fence exists, given its size.

### Gaps
- No published measurements of Mermaid 12 speed or memory in WKWebView on iPhone/iPad were found.
- merman's linked iOS binary size and on-device performance: UNVERIFIED.

## 4. Math: KaTeX vs MathJax, and native options

### Takeaway
KaTeX 0.19 is about a quarter of MathJax 4's size and is what VS Code and MarkEdit use; GitHub itself uses MathJax, so KaTeX leaves a known gap list. Native libraries cover a smaller LaTeX subset.

### Cited Findings
- GitHub: "math rendering capability uses MathJax"; inline `$...$` or `` $`...`$ ``, blocks `$$...$$` or a `math` fenced block — [GitHub docs](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/writing-mathematical-expressions)
- KaTeX 0.19.1 (2026-10-23, MIT): `katex.min.js` 273,081 / 76,053 B, CSS 24,793 B, woff2 fonts 259,792 B in total — [npm](https://registry.npmjs.org/katex)
- MathJax 4.1.3 (2026-07-03, Apache-2.0): `tex-chtml.js` 997,445 / 280,899 B; `tex-svg.js` 1,849,625 / 615,224 B; package 20 MB with fonts — [npm](https://registry.npmjs.org/mathjax)
- KaTeX "Not supported" list includes `\label`, `\eqref`, `\cancelto`, `\bbox`, `\DeclareMathOperator`, `{eqnarray}`, `\multicolumn`, `\cline`, `\mbox` — [KaTeX support table](https://katex.org/docs/support_table)
- KaTeX docs conflict: "KaTeX does not support the `align` environment" ([Common Issues](https://katex.org/docs/issues)) versus `align`, `gather`, `alignat`, `equation` shown as supported in display mode ([Supported Functions](https://katex.org/docs/supported))
- VS Code math = @vscode/markdown-it-katex ^1.1.2 with katex ^0.16.x — [markdown-math package.json](https://github.com/microsoft/vscode/blob/main/extensions/markdown-math/package.json)
- Native: SwiftMath 1.8.0 (2026-12-02, MIT; CoreText port of iosMath); swiftui-math 0.1.0 (2026-01-11, MIT; "not all LaTeX commands are implemented"); LaTeXSwiftUI 2.0.0 (2026-04-02, MIT) runs MathJax and rasterises SVG — [SwiftMath](https://github.com/mgriebling/SwiftMath), [swiftui-math](https://github.com/gonzalezreal/swiftui-math), [LaTeXSwiftUI](https://github.com/colinc86/LaTeXSwiftUI)

### Inferences
- Default to KaTeX; offer MathJax 4 `tex-chtml` (about 1 MB) if GitHub parity matters. GitHub's `` $`...`$ `` and `math` fence need a small custom markdown-it rule (plugin coverage UNVERIFIED).

### Gaps
- No 2026 KaTeX vs MathJax 4 speed benchmark found. iosMath 2.5.0 license file: UNVERIFIED.

## 5. Source-to-preview scroll synchronisation

### Takeaway
Copy VS Code's technique: stamp block elements with source lines from markdown-it `token.map`, then interpolate between neighbouring stamped elements in both directions.

### Cited Findings
- VS Code adds `data-line` (= `token.map[0]`) and class `code-line` to every block token, plus a marker `<div>` before raw HTML blocks — [markdownEngine.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/markdownEngine.ts)
- Preview side: `getElementsForSourceLine` returns previous/next elements; `scrollToRevealSourceLine` interpolates by `(line - previous.line) / (next.line - previous.line)`; `getEditorLineNumberForPageOffset` does the reverse; code fences map line by line; closed `<details>` content is skipped — [scroll-sync.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/preview-src/scroll-sync.ts)
- Scroll events post `revealLine` throttled to 50 ms; DOM is patched with morphdom; scroll is restored after images load; both sync directions default on — [index.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/preview-src/index.ts)
- MarkEdit-preview sets `data-line-from` / `data-line-to` from `token.map` and syncs editor to preview on `scrollend` (one direction) — [scroll.ts](https://github.com/MarkEdit-app/MarkEdit-preview/blob/main/src/scroll.ts)
- cmark-gfm `CMARK_OPT_SOURCEPOS`: "Include a `data-sourcepos` attribute on all block elements" — [cmark-gfm.h](https://github.com/github/cmark-gfm/blob/master/src/cmark-gfm.h)
- Clearly emits `data-sourcepos` but syncs by scroll fraction; MiaoYan advertises line-based 60 fps sync — [Clearly](https://github.com/Shpigford/clearly), [MiaoYan](https://github.com/tw93/MiaoYan)
- SwiftUI offers `webViewScrollPosition(_:)` and `webViewOnScrollGeometryChange` (iOS 26.0) — [Apple docs](https://developer.apple.com/documentation/webkit/webkit-for-swiftui)

### Inferences
- VS Code's scroll-sync.ts (MIT) can run unchanged in the preview page; the native editor only has to supply top visible line plus fraction.

### Gaps
- No open-source iOS app with line-accurate two-way sync was found (MarkEdit is macOS 26+ only).

## 6. WKWebView on iOS 26/27: local files, context menus, termination, sanitising

### Takeaway
Use a UIKit `WKWebView` (not the SwiftUI `WebView`) with a custom `WKURLSchemeHandler` for workspace files, a strict CSP plus DOMPurify, and `WKUIDelegate` for link long-press menus.

### Cited Findings
- SwiftUI `WebView` / `WebPage` are iOS 26.0+; local content goes through `URLSchemeHandler` (`reply(for:)`), registered in `WebPage.Configuration.urlSchemeHandlers`; the `WebPage` load methods listed have no `loadFileURL(allowingReadAccessTo:)` equivalent — [WebPage](https://developer.apple.com/documentation/webkit/webpage), [URLSchemeHandler](https://developer.apple.com/documentation/webkit/urlschemehandler), [WWDC25 session 231](https://developer.apple.com/videos/play/wwdc2025/231)
- Later additions found: `SecurityRestrictionMode` (iOS 26.4; `.maximizeCompatibility` "Disables JIT compilation"), `WebPage.FormInfo` (iOS 27.0) — [Apple docs](https://developer.apple.com/documentation/webkit/webpage/navigationpreferences/securityrestrictionmode-swift.enum), [FormInfo](https://developer.apple.com/documentation/webkit/webpage/forminfo)
- `webViewContextMenu(menu:)` is macOS-only; iOS has only `webViewLinkPreviews(_:)`; custom menus need `webView(_:contextMenuConfigurationForElement:completionHandler:)` (iOS 13+) — [SwiftUI modifier](https://developer.apple.com/documentation/swiftui/view/webviewcontextmenu(menu:)), [WKUIDelegate](https://developer.apple.com/documentation/webkit/wkuidelegate/webview(_:contextmenuconfigurationforelement:completionhandler:))
- `loadFileURL`: "To read additional files related to the content file, specify a directory"; developers report iOS 26.4 regressions with read-access directories (user reports) — [Apple docs](https://developer.apple.com/documentation/webkit/wkwebview/loadfileurl(_:allowingreadaccessto:)), [forum 817245](https://developer.apple.com/forums/thread/817245), [forum 822885](https://developer.apple.com/forums/thread/822885)
- Scheme-handler precedents: MarkEdit `image-loader://` (with a workaround note for a macOS 26.6 WebKit regression); Clearly iOS `LocalImageSchemeHandler` — [MarkEdit](https://github.com/MarkEdit-app/MarkEdit), [Clearly](https://github.com/Shpigford/clearly)
- `webViewWebContentProcessDidTerminate(_:)` fires when the content process "terminates for any reason"; Apple: "the memory limit is not a set number" — [Apple docs](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate(_:)), [forum 771787](https://developer.apple.com/forums/thread/771787)
- iOS 27 runs JS and Wasm without JIT on plain `http://` pages; a WebKit engineer confirmed "this is intended behaviour" (Enhanced Security) — [WebKit bug 324968](https://bugs.webkit.org/show_bug.cgi?id=324968) (2026-09-23)
- GitHub's sanitiser allowlist includes `details`, `summary`, `kbd`, `sub`, `sup`, `picture`, `img`, tables; it has no `video`, `audio`, `iframe`, `style`, `script` — [SanitizationFilter](https://github.com/gjtorikian/html-pipeline/blob/main/lib/html_pipeline/sanitization_filter.rb)
- VS Code protects the preview with a nonce CSP (`default-src 'none'; ... script-src 'nonce-...'`) and uses DOMPurify only for notebooks; MarkEdit-preview sanitises with DOMPurify; DOMPurify 3.5.1 (2026-12-02, MPL-2.0 OR Apache-2.0; 31,296 / 12,450 B) — [documentRenderer.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/preview/documentRenderer.ts), [sanitize.ts](https://github.com/MarkEdit-app/MarkEdit-preview/blob/main/src/features/sanitize.ts), [npm](https://registry.npmjs.org/dompurify)

### Inferences
- A scheme handler reads files in app code, so it works with security-scoped folder bookmarks and symlink checks; it must answer Range requests (206) itself for video/audio.
- Allow `video`/`audio` beyond GitHub's list; VS Code inserts `<video controls>` / `<audio controls>` snippets on paste.

### Gaps
- Range/seek behaviour of media through `WKURLSchemeHandler` on iOS 26/27: UNVERIFIED (older WebKit bugs existed).
- Whether custom-scheme pages keep JIT under iOS 27 Enhanced Security: UNVERIFIED.
- WWDC26 session 204 content not reviewed; WebContent memory limits are undocumented.

## 7. YAML front matter

### Takeaway
GitHub shows front matter as a table; VS Code does the same by default with about a hundred lines of reusable MIT code.

### Cited Findings
- GitHub renders YAML front matter as a horizontal table at the top of the document (post dated 2013-09-27) — [GitHub blog](https://github.blog/news-insights/product-news/viewing-yaml-metadata-in-your-documents/)
- VS Code has a built-in `front_matter` block rule; `markdown.preview.frontMatter` = `hide | codeBlock | table` (default `table`), parsed with the `yaml` package into `<table class="frontmatter">` — [yamlPreamble.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/extensions/yamlPreamble/yamlPreamble.ts)
- markdown-it-front-matter 0.2.4 (2024-04-04, MIT); remark-frontmatter 5.0.0 (2023-09-18, MIT); yaml 2.9.1 (ISC); js-yaml 5.5.0 — [npm](https://registry.npmjs.org/markdown-it-front-matter)
- MarkEdit-preview combines markdown-it-front-matter with js-yaml — [package.json](https://github.com/MarkEdit-app/MarkEdit-preview/blob/main/package.json)

### Inferences
- With cmark-gfm the front matter must be stripped first and line numbers re-offset, as Clearly does.

### Gaps
- GitHub's exact HTML for nested YAML values was not captured.

## 8. Link intelligence: vscode-markdown-languageservice and alternatives

### Takeaway
Microsoft's language service (0.5.0, MIT) provides path completion, header completion, references, rename and link updates after file moves behind small host interfaces, and it runs without Node.

### Cited Findings
- vscode-markdown-languageservice 0.5.0 (2026-06-09, MIT; repo HEAD 2026-11-27): "The language service that powers VS Code's Markdown support, extracted so that it can be reused by other editors and tools"; "targets CommonMark" — [README](https://github.com/microsoft/vscode-markdown-languageservice), [npm](https://registry.npmjs.org/vscode-markdown-languageservice)
- API: document links, document/workspace symbols, folding, completions (paths, headers, reference links), hover, references, `getFileReferences`, definition, rename, diagnostics, and `getRenameFilesInWorkspaceEdit(edits, token)` returning `{participatingRenames, edit}`; it "should be invoked after the rename has already happened"; files or directories — [index.ts](https://github.com/microsoft/vscode-markdown-languageservice/blob/main/src/index.ts)
- Host supplies `IMdParser` (`tokenize` returning markdown-it tokens, plus a slugifier), `IWorkspace` (`getAllMarkdownDocuments`, `openMarkdownDocument`, `stat`, `readDirectory`, change/create/delete events; optional `watchFile`), `ILogger` — [workspace.ts](https://github.com/microsoft/vscode-markdown-languageservice/blob/main/src/workspace.ts), [parser.ts](https://github.com/microsoft/vscode-markdown-languageservice/blob/main/src/parser.ts)
- Dependencies: @vscode/l10n, node-html-parser, picomatch, vscode-languageserver-protocol, vscode-languageserver-textdocument, vscode-uri; ESM; 250 KB of JS; the only Node built-in imported is `node:path` — [npm tarball](https://registry.npmjs.org/vscode-markdown-languageservice/-/vscode-markdown-languageservice-0.5.0.tgz)
- vscode-markdown-languageserver 0.5.0 (2026-06-10, MIT) ships a browser worker build (1,112,874 / 214,971 B) made with esbuild `platform: 'browser'` and `path-browserify`; README: "has not yet been tested with other clients"; clients must serve `markdown/parse`, `markdown/fs/*`, and call `markdown/getEditForFileRenames` — [repo](https://github.com/microsoft/vscode-markdown-languageserver), [esbuild.mjs](https://github.com/microsoft/vscode-markdown-languageserver/blob/main/esbuild.mjs)
- VS Code web starts that server with `new Worker(serverMain)` — [extension.browser.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/extension.browser.ts)
- VS Code behaviour: on `onDidRenameFiles`, debounce 50 ms, request edits, apply per `markdown.updateLinksOnFileMove.enabled` (`prompt | always | never`, default `never`) — [linkUpdater.ts](https://github.com/microsoft/vscode/blob/main/extensions/markdown-language-features/src/languageFeatures/linkUpdater.ts)
- Embedded elsewhere: volar-service-markdown 0.0.72 (2026-12-04), vscode-langservers-extracted 4.10.0 — [npm](https://registry.npmjs.org/volar-service-markdown)
- Marksman (MIT; F#/.NET desktop binaries; release 2026-02-08): link completion, references, rename; image support still planned — [features](https://github.com/artempyanykh/marksman/blob/main/docs/features.md)
- markdown-oxide v0.25.12 (2026-06-28; LICENSE file Apache-2.0; Rust, Obsidian-style) — [repo](https://github.com/Feel-ix-343/markdown-oxide)

### Inferences
- Own experiment: service 0.5.0 + markdown-it 15.0.3 bundled with esbuild using the official browser defines gives one 618,730 B script (195,381 gzip). It ran in a bare V8 context (no `console`, `setTimeout`, `URL`, `process`, `require`) with zero shims; path completion, header completion, references, diagnostics and `getRenameFilesInWorkspaceEdit` all worked (moving one note produced 65 edits in 31 files, e.g. `../archive/note-5.md`). JavaScriptCore itself was not tested.
- Use the library directly (no LSP transport) with a Swift-backed `IWorkspace`.

### Gaps
- Update-links-on-file-move in Marksman or markdown-oxide: UNVERIFIED. Building either for iOS: no evidence found.
- The service targets CommonMark; wiki-links are out of scope.

## 9. JavaScriptCore without JIT versus a hidden WKWebView

### Takeaway
In-app JavaScriptCore is interpreter-only on iOS, but that looks fast enough for the language service and for markdown-it; only WKWebView gets JIT (and a DOM).

### Cited Findings
- Apple Developer Forums (Feb 2024): "JSCore on non-macOS disabled JIT" (asker); "If you want to run Javascript with JIT on iOS, you can use WKWebView" (reply); Apple DTS pointed only to BrowserEngineKit, "limited scope" — [forum 746159](https://developer.apple.com/forums/thread/746159)
- WebKit itself can drop JIT: `.maximizeCompatibility` and iOS 27 non-secure pages — [Apple docs](https://developer.apple.com/documentation/webkit/webpage/navigationpreferences/securityrestrictionmode-swift.enum), [WebKit bug 324968](https://bugs.webkit.org/show_bug.cgi?id=324968)

### Inferences
- Own experiment (Node 22 V8 on an x86 server, `--jitless` as an interpreter-only proxy; not JSC, not Apple silicon): markdown-it 15.0.3 warm render of a 100 KB document 10.4 ms with JIT vs 37.8 ms without; 1 MB document 95 vs 390 ms. Language service on 1,000 notes: cold index 746 vs 3,129 ms, path completion 21 vs 52 ms, file-rename edit 13 vs 48 ms. Slowdown is roughly 3 to 4 times.
- Simplest layout: language service in a `JSContext` on a background queue (synchronous Swift callbacks for file access), rendering in the preview WKWebView.

### Gaps
- No authoritative Apple document on JSC JIT in third-party apps was found; no JSC-on-device measurement was made.

## 10. Styling and code blocks

### Takeaway
github-markdown-css plus highlight.js is the smallest offline combination and matches VS Code and MarkEdit; pure black needs a custom variable override.

### Cited Findings
- github-markdown-css 5.9.0 (2026-02-03, MIT; repo HEAD 2026-09-19): `github-markdown.css` 31,068 / 5,471 B switches light/dark by `prefers-color-scheme`; separate light, dark, dimmed, high-contrast, colorblind files; no pure-black file — [npm](https://registry.npmjs.org/github-markdown-css), [repo](https://github.com/sindresorhus/github-markdown-css)
- highlight.js 11.12.0 (2026-08-12, BSD-3-Clause): common-languages build 129,254 / 43,396 B; 193 language modules total 1,079,253 B; `github` and `github-dark` themes about 1.3 KB each — [npm](https://registry.npmjs.org/highlight.js)
- Shiki 4.6.0 (2026-11-02, MIT): `shiki/bundle/web` 3.8 MB minified / 695 KB gzip; `bundle/full` 6.4 MB / 1.2 MB; a JavaScript regex engine avoids the Oniguruma WASM — [Shiki bundles](https://shiki.style/guide/bundles), [regex engines](https://shiki.style/guide/regex-engines)
- Prism 1.30.0 (2025-03-10, MIT; 2.0.0-alpha.1 on 2026-09-08): `prism.js` 58,240 / 17,381 B — [npm](https://registry.npmjs.org/prismjs)

### Inferences
- Pure black: override the `--bgColor-*` / `--fgColor-*` custom properties of the dark theme; Mermaid and highlight.js themes must be switched alongside.

### Gaps
- Exact variable names for the override were not checked. Shiki sizes are from its docs, not measured.
