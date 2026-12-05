# Apple platform capabilities and policies for a native Markdown editor (iOS/iPadOS 26–27, as of 2026-12-05)

Fetched 2026-12-05 unless dated. Quotation marks = verbatim. "Snippet" = search excerpt, page not opened. UNVERIFIED = not confirmed from a primary source.

## 1. Current OS state and what iOS 27 changed for developers

### Takeaway
iOS/iPadOS 27.2.1 (9 Nov 2026) is current and 27.3 is in beta 3, expected in December. Verdict: target iOS 26 as the minimum (about 93% of devices in third-party telemetry); building with the iOS 27 SDK makes scenes, a launch screen and Liquid Glass mandatory.

### Cited Findings
- Releases: 27.0 on 14 Sep 2026; 27.2 on 26 Oct; 27.2.1 (24B156) on 9 Nov; 27.3 beta 3 (24C5058a) on 30 Nov. Still patched: iPadOS 26.7.3 and iOS 18.7.12 (both 9 Nov). — [Apple Developer Releases](https://developer.apple.com/news/releases/)
- Apple "has confirmed that iOS 27.3 will launch to all users in December". — [9to5Mac, 2026-10-29](https://9to5mac.com/2026/10/29/ios-27-3-release-date-heres-when-to-expect-new-iphone-features/)
- iOS 27 runs on iPhone 11 and later, same as iOS 26; "Apple Intelligence features require an iPhone 15 Pro or newer". — [MacRumors, 2026-09-14](https://www.macrumors.com/2026/09/14/ios-27-compatible-iphones/)
- iPadOS 27 drops iPad (8th gen), mini 5, Air 3 and the 2018 iPad Pros. — [MacRumors, 2026-06-08](https://www.macrumors.com/2026/06/08/ipados-27-drops-support-for-a-wave-of-ipads/)
- Adoption: Apple (7 June 2026) has iOS 26 on 79% of all iPhones and iPadOS 26 on 68% of iPads, with no iOS 27 figure yet. — [Apple](https://developer.apple.com/support/app-store/). TelemetryDeck (end of Nov 2026): iOS 27 60.67%, iOS 26 32.18%, iOS 18 5.43%. — [TelemetryDeck](https://telemetrydeck.com/survey/apple/iOS/majorSystemVersions/)
- Since 28 April 2026 uploads must use the iOS 26 SDK; no iOS 27 SDK deadline is announced. — [Apple](https://developer.apple.com/news/upcoming-requirements/). Xcode 27 deploys back to iOS 15. — [Apple](https://developer.apple.com/support/xcode/)
- iOS 27 SDK: apps "must adopt the scene-based life cycle or they fail to launch"; a launch screen is required; `canOpenURL:` is deprecated; iPadOS 27 menus hide item images by default (`preferredImageVisibility`); SwiftUI adds `ReadableDocument`/`WritableDocument` with "direct access to document URLs" and deprecates `FileDocument`/`ReferenceFileDocument`; `NSTextTable` comes to UIKit. — [iOS & iPadOS 27 release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes)

### Inferences
- An iOS 26 minimum reaches about 93% of the TelemetryDeck sample (skewed to Western indie apps) and has Liquid Glass and Foundation Models; iOS 18 adds about 5 points and a second visual design.

### Gaps
- No official iOS 27 adoption figure and no China-specific adoption data. WebKit and TextKit changes in iOS 27 were not itemised.

## 2. Foundation Models framework (commit-message generation)

### Takeaway
Verdict: usable for short summaries on iPhone 15 Pro and later from iOS 26, but only 4,096 tokens are guaranteed on device (Chinese costs about one token per character) and availability on mainland-China devices is unconfirmed, so the feature must be optional with a fallback.

### Cited Findings
- API: `LanguageModelSession` (iOS 26.0+) with `respond`, `streamResponse` and `prewarm`; guided generation with `@Generable`/`@Guide`; `Tool` calling. iOS 27 adds the `LanguageModel` protocol for any provider, `PrivateCloudComputeLanguageModel`, dynamic profiles and image input. — [Foundation Models](https://developer.apple.com/documentation/foundationmodels), [LanguageModelSession](https://developer.apple.com/documentation/foundationmodels/languagemodelsession)
- Context size, sources conflict. "context window of 4096 tokens per language model session" — [TN3193, revised 2026-03-31](https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window). Apple engineer, June 2026: "The on-device model has a 4K context window." — [forum 833642](https://developer.apple.com/forums/thread/833642). But the WWDC26 sample prints `contextSize // 8192`, and says `contextSize` and `tokenCount(for:)` arrived in iOS 26.4. — [WWDC26 session 241](https://developer.apple.com/videos/play/wwdc2026/241/). The model table lists AFM Core "4-8K" and Core Advanced "8K", and size "can vary". — [Detecting available models](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models)
- Tokens: "roughly three to four characters" each in English; Chinese is "roughly one character per token". — [TN3193](https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window)
- Models: AFM 2 Core (iOS 26.0), AFM 2.1 Core (26.4), AFM 3 Core and Core Advanced (27.0). iPhone 15 Pro, iPhone 16/17 and A17 Pro or M1+ iPads run Core; iPhone 17 Pro, Air, 18 Pro, Duo and M4+ iPads run Core Advanced on OS 27. Check `SystemLanguageModel.default.availability` (`.deviceNotEligible`, `.modelNotReady`). — [Detecting available models](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models)
- Languages: the model works "in any language that Apple Intelligence supports"; check `supportsLocale()`. — [Apple](https://developer.apple.com/documentation/foundationmodels/supporting-languages-and-locales-with-foundation-models). The list includes Chinese (Simplified) and Chinese (Traditional). — [Apple Support, 2026-11-05](https://support.apple.com/en-us/121115)
- Private Cloud Compute (iOS 27+): 32,000-token context, no API keys; free for developers "who have less than 2 million first time downloads"; per-user daily limits. — [WWDC26 session 241](https://developer.apple.com/videos/play/wwdc2026/241/). It requires the Small Business Program and a managed entitlement, and works only "Where Apple Intelligence is available". — [Apple](https://developer.apple.com/private-cloud-compute/)
- Mainland China: devices bought there do not currently support Apple Intelligence (paraphrase). — [Apple Support, 2026-11-05](https://support.apple.com/en-us/121115). Apple's China site says core features come "今年稍晚" with iOS 27.3. — [apple.com.cn](https://www.apple.com.cn/apple-intelligence/). iOS 27.3 beta 1 enabled Writing Tools, Live Translation and Visual Intelligence for mainland testers, with optional Alibaba Qwen and without Siri AI. — [MacRumors, 2026-11-03](https://macrumors.com/2026/11/03/ios-27-3-apple-intelligence-china-2/), [IT之家, 2026-11-04](https://tech.ifeng.com/c/8xlUlmpthtT)
- Framework on mainland hardware: one developer reports `unavailable(deviceNotEligible)` on an iPhone 15 Pro (CH/A) running 27.3 beta, unanswered. — [forum 855201, Nov 2026](https://developer.apple.com/forums/thread/855201). DTS: "Apple folks can't comment future plans"; check `availability` at run time. — [forum 854768, Nov 2026](https://developer.apple.com/forums/thread/854768)
- Precedent: Working Copy (iOS Git client) ships AI commit-message suggestions (own service, or own-key OpenAI/Anthropic/Google/Ollama); its release notes say its AI "works with the on-device Apple Intelligence model on iOS 26 with suitable hardware", and 7.0.0 added Private Cloud Compute. — [App Store listing](https://apps.apple.com/us/app/id896694807). Whether its commit messages specifically use the on-device model is UNVERIFIED.
- macOS CLI precedents: [swift-commit-gen](https://github.com/Iron-Ham/swift-commit-gen), [saft](https://github.com/Mechse/saft).

### Inferences
- Design for 4,096 tokens: diff stat plus truncated hunks, per-file summaries for large changes, a `@Generable` subject/body struct, and `contextSize` read at run time.
- A Chinese-prose diff of about 3,000 characters fills the window; Private Cloud Compute or a user-supplied endpoint through the `LanguageModel` protocol is the realistic route for long manuscripts.

### Gaps
- No independent quality benchmark for diff summarisation or Chinese output was found. Framework availability on mainland devices after 27.3 ships is UNVERIFIED.

## 3. Safari tab UI and document-tab APIs

### Takeaway
iPhone offers Compact / Bottom / Top (紧凑 / 底部 / 顶部); "Top" is one address bar above the page with a bottom toolbar and no tab strip. iPad offers Separate or Compact Tab Bar plus a sidebar. Verdict: no public API provides Safari-style document tabs; they must be custom-built.

### Cited Findings
- iPhone (iOS 27), Settings > Apps > Safari > Tabs. Compact compresses the tab bar below the page with controls on both sides (not on iPhone Duo); Bottom expands it below the page with controls at the screen bottom. "Top: Select this option to expand the tab bar, show it above webpages, and show additional controls at the bottom of the screen." — [iPhone User Guide](https://support.apple.com/guide/iphone/change-the-layout-ipha9ffea1a3/ios)
- Chinese labels under "标签页": 紧凑, 底部, 顶部. — [iPhone 使用手册](https://support.apple.com/zh-cn/guide/iphone/ipha9ffea1a3/ios)
- Top: "the URL bar stays affixed to the top of the screen" and "navigation controls appear in a toolbar at the bottom of the screen"; "the toolbar also recedes on scroll". — [9to5Mac, 2025-06-12, updated 2025-09-15](https://9to5mac.com/2025/06/12/iphone-ios-26-safari-new-compact-design/)
- "The Top and Bottom views offer the same setup that's available in iOS 18, but with a new Liquid Glass look"; bars "no longer take up the full width of the display"; on scroll "the tab bar collapses down and you just see a small bar with the website URL". — [MacRumors guide](https://www.macrumors.com/guide/ios-26-safari-features/). Top is the renamed "Single Tab" layout. — [MacStories iOS 26 review](https://www.macstories.net/stories/ios-and-ipados-26-the-macstories-review/16)
- iPhone tabs: the Tabs button opens an overview where each tab has a Close button "in the upper-right corner"; touch and hold New Tab reopens closed tabs; Tab Groups, pinning, drag to reorder. — [iPhone User Guide](https://support.apple.com/guide/iphone/open-and-close-tabs-iph489b9313f/27/ios/27)
- iPad (iPadOS 27): "select either Separate Tab Bar or Compact Tab Bar" (单独显示标签页栏 / 紧凑标签页栏). — [iPad User Guide](https://support.apple.com/guide/ipad/change-the-layout-ipad5cc67b53/ipados)
- iPad toolbar order: "the Sidebar button, the Previous button, the search field, the Share button, the New Tab button, and the Tab Overview button." — [iPad User Guide](https://support.apple.com/guide/ipad/get-started-with-safari-ipad999d68f9/27/ipados/27)
- iPad tab bar: a pinned tab "stays pinned to the left side of the tab bar"; touch and hold a tab for Pin Tab or Move to Tab Group; drag to reorder or "Arrange Tabs By". — [iPad User Guide](https://support.apple.com/guide/ipad/organize-your-tabs-ipadf5a4dd79/27/ipados/27)
- iPad sidebar: lists tabs and Tab Groups; multi-select offers "Move [x] Tabs to New Window" and "Close [x] Tabs". — [iPad User Guide](https://support.apple.com/guide/ipad/work-with-multiple-tabs-in-the-sidebar-ipad4bbf3d69/27/ipados/27)
- History: iPadOS 26.0 removed the compact tab bar and 26.4 restored it. — [9to5Mac, 2026-02-16](https://9to5mac.com/2026/02/16/macos-tahoe-26-4-and-ipados-26-4-add-compact-tab-bar-in-safari/). In it "the address bar and current tab merge into the same element". — [MacStories, 2026-03](https://www.macstories.net/notes/well-i-guess-i-like-safaris-compact-tab-bar-in-ipados-24-also-using-vertical-tabs-in-safari-for-ipad/). iOS 27.3 beta adds Vertical Tabs. — [9to5Mac, 2026-11-03](https://9to5mac.com/2026/11/03/ios-27-3-and-macos-27-3-add-vertical-tabs-adaptive-dark-mode-and-more-to-safari/)
- `UITab` (iOS 18+) "manages a tab in a tab bar" of `UITabBarController`, which is app navigation. — [Apple](https://developer.apple.com/documentation/uikit/uitab)
- `UIDocumentViewController` (iOS 17+) presents one `UIDocument` with title menu, rename, sharing and undo/redo; it has no tab concept. — [Apple](https://developer.apple.com/documentation/uikit/uidocumentviewcontroller)
- Libraries: a search found no maintained Swift library for closable, draggable document tabs; the closest is app source such as [jinlun7/ipadbrowser](https://github.com/jinlun7/ipadbrowser) (`TabStripView.swift`).

### Inferences
- iPhone "Top" imitation: title capsule on top, bottom toolbar, grid overview. iPad: custom tab strip under the toolbar plus a sidebar.

### Gaps
- Exact metrics, animations and landscape behaviour were not measured. Whether Vertical Tabs reaches every iPhone is disputed in the press (UNVERIFIED).

## 4. Liquid Glass

### Takeaway
Standard bars adopt Liquid Glass automatically; custom tab bars, toolbars and keyboard accessories need the glass APIs. Verdict: the opt-out only works for apps linked against the iOS 26 SDK, so design for glass from the start.

### Cited Findings
- Standard components adopt automatically; "Reduce your use of custom backgrounds in controls and navigation elements"; apply custom glass "sparingly"; register custom bars for the scroll edge effect with `safeAreaBar` or `UIScrollEdgeElementContainerInteraction`. — [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- SwiftUI: `glassEffect(_:in:)`, `GlassEffectContainer`, `glassEffectID`; too many effects "can degrade performance". — [Apple](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)
- UIKit: `UIGlassEffect` (iOS 26.0+) with `isInteractive` and `tintColor`. — [Apple](https://developer.apple.com/documentation/uikit/uiglasseffect)
- `UIDesignRequiresCompatibility`: "The system ignores this key when you build for iOS 27 or later". — [Apple](https://developer.apple.com/documentation/bundleresources/information-property-list/uidesignrequirescompatibility)
- DTS, June 2026: an app "linked against the iOS 26 SDK will have `UIDesignRequiresCompatibility` honored by the system even when running on an iOS 27 device"; no iOS 27 SDK deadline is announced; earlier deadlines fell in late April. — [forum 832543](https://developer.apple.com/forums/thread/832543)

### Inferences
- If the pattern holds, the opt-out ends for updates around spring 2027.

### Gaps
- Keyboard accessory behaviour under Liquid Glass is UNVERIFIED; `inputAccessoryView` complaints were seen only as a snippet ([forum 787687](https://developer.apple.com/forums/thread/787687)).

## 5. Folders, file presenters, UIDocument, iCloud Drive

### Takeaway
Verdict: folder workspaces are supported (pick once, keep a bookmark, coordinate access), but change observation and iCloud conflicts are unreliable and need defensive design.

### Cited Findings
- `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])` (iOS 13+): "the URL lets your app recursively access the directory and all of its contents, which includes accessing any new items"; a saved bookmark restores access on later launches; works with local storage, iCloud and third-party File Provider extensions; `startAccessingSecurityScopedResource()` "can fail"; "Use a file coordinator to perform read or write operations". — [Apple](https://developer.apple.com/documentation/uikit/providing-access-to-directories)
- DTS: on iOS "you just use a normal bookmark"; test after a reboot; the first enumeration of a File Provider folder can come back empty. — [forum 797469, 2025](https://developer.apple.com/forums/thread/797469)
- Open bug: a saved "On My iPad" bookmark resolves but access fails "after a while"; DTS, January 2026: "this appears to be a bug". — [forum 807611](https://developer.apple.com/forums/thread/807611)
- `NSFilePresenter`: "Only changes that go through a file coordinator result in notifications"; remove presenters on entering the background. — [Apple](https://developer.apple.com/documentation/foundation/nsfilepresenter)
- Developers find only `presentedSubitemDidChange(at:)` fires consistently. — [forum 689468](https://developer.apple.com/forums/thread/689468)
- `UIDocument`: coordinated background I/O, safe-saving through a temporary file, autosave from `updateChangeCount` or undo, an `.inConflict` state resolved with `NSFileVersion`, automatic revert after another writer. — [Apple](https://developer.apple.com/documentation/uikit/uidocument)
- `NSMetadataQueryUbiquitousDocumentsScope` covers the app's own container; `NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope` finds "iCloud documents that the user previously opened using a document picker". — [Apple](https://developer.apple.com/documentation/foundation/metadata-query-search-scopes)
- Since iOS 18.4 a file can stay "Downloaded" yet stale until `startDownloadingUbiquitousItem(at:)` (unanswered developer report). — [forum 785030](https://developer.apple.com/forums/thread/785030)
- Git repositories inside iCloud Drive get numbered conflict copies that corrupt `.git`. — [dev.to](https://dev.to/architchandra/a-side-effect-of-storing-a-git-repository-in-icloud-drive-7ed), [forum 811085, Dec 2025](https://developer.apple.com/forums/thread/811085)

### Inferences
- Combine a directory presenter, a `UIDocument` per open file, a rescan on foreground and a "re-pick folder" fallback; keep `.git` out of iCloud-synced folders or warn.

### Gaps
- Bookmark-count limits, descriptor limits and placeholder/eviction details are UNVERIFIED.

## 6. iPadOS windowing, menu bar and keyboard

### Takeaway
Verdict: a professional editor is expected to resize freely, open a window per document, fill the menu bar and assign shortcuts.

### Cited Findings
- The menu bar "only appears when Windowed Apps or Stage Manager is turned on". — [iPad User Guide](https://support.apple.com/guide/ipad/use-the-menu-bar-ipadb4ede9db/27/ipados/27)
- "your app should create a new window for each document"; "every app on iPad is getting its own menu bar"; tabs "are great to include in the View menu"; "Hiding menu items is not recommended". — [WWDC25 session 208](https://developer.apple.com/videos/play/wwdc2025/208/)
- "UIRequiresFullscreen is deprecated"; use `sizeRestrictions` and window-control layout guides. — [WWDC25 session 282](https://developer.apple.com/videos/play/wwdc2025/282/)
- `UIMainMenuSystem.shared.setBuildConfiguration` (iOS 26+) builds the menu bar; shortcuts use `UIKeyCommand`. — [Apple](https://developer.apple.com/documentation/uikit/uimainmenusystem), [Apple](https://developer.apple.com/documentation/uikit/uikeycommand)

### Inferences
- In-window tabs plus "Move Tab to New Window" mirrors Safari and fits the guidance.

### Gaps
- Whether the iOS 27 SDK ignores `UIRequiresFullScreen` is UNVERIFIED.

## 7. Preview app versus Quick Look

### Takeaway
Preview (new in iOS/iPadOS 26) views and edits PDFs and images. Verdict: no API or URL scheme targeting it was found; in-app Quick Look or the user-driven open-in menu is the supported route.

### Cited Findings
- Preview is used "to fill out and sign PDF forms, scan documents, and make changes to PDF documents and images". — [iPhone User Guide](https://support.apple.com/guide/iphone/get-started-with-preview-on-iphone-iph7239ea3b5/27/ios/27)
- "By default, PDFs on the iPhone now open in the new Preview app"; users change this in Files with "Open with" or Info > "Always open with"; deleting Preview restores Quick Look. — [heise, 2025-10-22](https://heise.de/-10794198)
- `QLPreviewController` previews PDFs, images, RTF, Office and iWork files, CSV and text files conforming to `public.text`. — [Apple](https://developer.apple.com/documentation/quicklook/qlpreviewcontroller)
- `UIDocumentInteractionController` offers `presentPreview`, `presentOpenInMenu` and `presentOptionsMenu`; the user chooses the app. — [Apple](https://developer.apple.com/documentation/uikit/uidocumentinteractioncontroller)

### Inferences
- Render Markdown in-app; export PDF and show the share or open-in menu so the user can pick Preview.

### Gaps
- A Preview URL scheme is UNVERIFIED (none found).

## 8. Text encoding and line endings

### Takeaway
Verdict: Foundation provides heuristic detection; line-ending preservation is the app's job.

### Cited Findings
- `NSString.stringEncoding(for:encodingOptions:convertedString:usedLossyConversion:)` (iOS 8+) returns the detected encoding or 0, the converted string and a lossy flag. — [Apple](https://developer.apple.com/documentation/foundation/nsstring/stringencoding(for:encodingoptions:convertedstring:usedlossyconversion:))
- Option keys: suggested, disallowed, use-only-suggested, allow-lossy, from-Windows, lossy-substitution, likely-language. — [Apple](https://developer.apple.com/documentation/foundation/stringencodingdetectionoptionskey)
- `NSString` treats LF, CR, CRLF, NEL, U+2028 and U+2029 as line delimiters. — [Apple](https://developer.apple.com/documentation/foundation/nsstring/getlinestart(_:end:contentsend:for:))

### Inferences
- Try UTF-8, then detect with GB 18030 and Big5 suggested; preserve each file's encoding and line ending.

### Gaps
- Detection accuracy for GBK versus Big5 is UNVERIFIED.

## 9. Link previews and context menus

### Takeaway
Verdict: public hooks exist for both text views and web views.

### Cited Findings
- `UITextItem` (iOS 17+) represents links, attachments and custom tagged ranges; `textView(_:primaryActionFor:defaultAction:)` and `textView(_:menuConfigurationFor:defaultMenu:)` control tap action, menu and preview. — [Apple](https://developer.apple.com/documentation/uikit/uitextitem)
- `WKUIDelegate` offers `webView(_:contextMenuConfigurationForElement:completionHandler:)` plus will-present, commit and did-end callbacks. — [Apple](https://developer.apple.com/documentation/webkit/wkuidelegate)

### Inferences
- Wiki-links can be custom tagged items with their own preview.

### Gaps
- Behaviour in fully custom TextKit 2 views was not checked.

## 10. App Store Review Guidelines and mainland China

### Takeaway
Verdict: an editor with an embedded Git library fits 2.5.2 if it never executes downloaded code, and open source plus paid is not restricted. Mainland China is the obstacle: ICP filing is enforced in practice and AI features need a declaration.

### Cited Findings
- Guidelines last updated 16 October 2026. 2.5.2: "Apps should be self-contained in their bundles, and may not read or write data outside the designated container area, nor may they download, install, or execute code which introduces or changes features or functionality of the app, including other apps. Educational apps designed to teach, develop, or allow students to test executable code may, in limited circumstances, download code provided that such code is not used for other purposes. Such apps must make the source code provided by the app completely viewable and editable by the user." — [Apple](https://developer.apple.com/app-store/review/guidelines/)
- 4.7: "Apps may offer certain software that is not embedded in the binary, specifically HTML5 and JavaScript mini apps and mini games, streaming games, chatbots, and plug-ins. [...] You are responsible for all such software offered in your app". 4.7.2: "Your app may not extend or expose native platform APIs or technologies to the software without prior permission from Apple." — [Apple](https://developer.apple.com/app-store/review/guidelines/)
- ICP: MIIT "requires that some apps possess a valid Internet Content Provider (ICP) Filing Number"; it appears on the product page. — [App Store Connect Help](https://developer.apple.com/help/app-store-connect/reference/app-information/app-and-compliance-information)
- A developer says a "purely standalone, offline utility" was "removed from the China mainland App Store due to the missing ICP filing number" (no Apple reply). — [forum 860227, Nov 2026](https://developer.apple.com/forums/thread/860227)
- Every China-mainland app must declare whether it offers AI-generation services (model or algorithm filing; third-party authorisation); existing apps by 31 January 2027; "No" is acceptable if such features are absent or disabled there (paraphrase). — [App Store Connect Help](https://developer.apple.com/help/app-store-connect/manage-compliance-information/view-china-mainland-compliance-information), [TechNode, 2026-11-17](https://technode.com/2026/11/17/apple-adds-generative-ai-compliance-filings-to-app-store-connect-in-china/)
- Open source: the Guidelines have no clause on open-source or paid open-source apps. — [Apple](https://developer.apple.com/app-store/review/guidelines/). The known conflict is GPL versus App Store terms (VLC removed in 2011). — [Computerworld](https://www.computerworld.com/article/1347653/gplv2-blocks-vlc-from-apple-s-app-store.html)

### Inferences
- Prefer permissively licensed dependencies. Disabling in-app generation on the China storefront is the lowest-risk declaration.

### Gaps
- Apple says "some apps" need ICP while developers report blanket enforcement; criteria are UNVERIFIED. Whether system Writing Tools or on-device generation count as "AI-generation services" is UNVERIFIED. No 2026 wording change to 2.5.2 or 4.7 was confirmed.

## 11. System writing features (Writing Tools, prediction, dictation, Scribble, Translate)

### Takeaway
Verdict: a `UITextView` editor gets these features almost free, while a custom text view must adopt `UIWritingToolsCoordinator`. Chinese is supported except for inline predictions, and Writing Tools is not yet public in mainland China.

### Cited Findings
- "The UITextView and UITextField classes automatically support Writing Tools". — [Apple](https://developer.apple.com/documentation/uikit/writing-tools)
- Control: `writingToolsBehavior` (`.none`, limited, complete) and `allowedWritingToolsResultOptions`; `textView(_:writingToolsIgnoredRangesInEnclosingRange:)` can "prevent Writing Tools from changing code listings, proper names, or direct quotes"; `textViewWritingToolsWillBegin`/`DidEnd` let the app pause syncing. — [Apple](https://developer.apple.com/documentation/uikit/customizing-writing-tools-behavior-for-system-views)
- Custom views: `UIWritingToolsCoordinator` (iOS 18.2+); the delegate supplies text, applies changes and supports the animations. — [Apple](https://developer.apple.com/documentation/uikit/uiwritingtoolscoordinator)
- Traits: `autocorrectionType`, `spellCheckingType`, `inlinePredictionType`, `smartQuotesType`, `smartDashesType`. — [Apple](https://developer.apple.com/documentation/uikit/uitextinputtraits)
- Scribble works by default in "any editable view that implements UITextInput". — [Apple](https://developer.apple.com/documentation/uikit/uiscribbleinteraction)
- Translate works on selected text "in apps such as Notes, Mail, and supported third-party apps", with "Replace with Translation". — [iPhone User Guide](https://support.apple.com/guide/iphone/translate-text-in-apps-iphab4dcff1d/ios). Look Up: `UIReferenceLibraryViewController` (iOS 5+). — [Apple](https://developer.apple.com/documentation/uikit/uireferencelibraryviewcontroller)
- Languages (iOS 27): Writing Tools lists "Chinese (Simplified) - not available in China mainland" and Chinese (Traditional); Inline Predictions list only English, French and Spanish; Predictive Typing, Autocorrection (Pinyin), Scribble, Dictation (Mandarin, Cantonese, Shanghainese) and system translation include Chinese. — [Apple feature availability](https://www.apple.com/ios/feature-availability/)
- Writing Tools are "available in most places you write, including third-party apps and websites"; "Apple Intelligence and Siri AI are not available in China mainland." — [iPhone User Guide](https://support.apple.com/guide/iphone/writing-tools-write-improve-summarize-iph6f08da1d2/ios). Mainland launch is tied to iOS 27.3 (section 2).

### Inferences
- Protect Markdown syntax: ignore code blocks and front matter and restrict results to plain text (exact option names UNVERIFIED).

### Gaps
- Whether Look Up and Translate appear automatically in a custom, non-`UITextView` editor is UNVERIFIED.
