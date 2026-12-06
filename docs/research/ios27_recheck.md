# iOS 27 SDK re-check against the local SDK (2026-12-06)

Checked against the local Xcode 27.2 (27B52) and `iPhoneOS27.2.sdk` (24B8118): headers under
`System/Library/Frameworks/*/Headers` and the `.swiftinterface` files, plus Apple developer pages, WWDC26 transcripts,
release notes and WebKit source. Everything below is paraphrased; no verbatim quotes. UNVERIFIED = not confirmed
from a primary source. "Via agent" = read by a research subagent, not re-opened here.

## 1. Deprecation labels on the documentation site

### Takeaway
The website's "Deprecated" version is unreliable for soft-deprecated APIs. Trust the SDK headers.

### Cited Findings
- `textView(_:shouldChangeTextIn:replacementText:)`, `textView(_:editMenuForTextIn:suggestedActions:)` and `UITextView.selectedRange`
  are `API_TO_BE_DEPRECATED` in `UIKit.framework/Headers/UITextView.h`. The doc JSON
  (`https://developer.apple.com/tutorials/data/documentation/<path>.json`) shows iOS `deprecatedAt` 27.0 and 27.3 on other platforms.
- `NSObliquenessAttributeName` and `NSExpansionAttributeName` are `API_TO_BE_DEPRECATED` with the message that TextKit 2 does
  not support them (`UIKit.framework/Headers/NSAttributedString.h`). The doc JSON shows 27.3 on every platform.
- Control cases: `UITableViewCell.textLabel`, soft-deprecated long ago, also shows iOS 27.0 on the site. `UIScreen.main` is a real
  deprecation, `ios(2.0, 26.0)`, and the site shows 26.0.
- `API_TO_BE_DEPRECATED` is defined as 100000 in `usr/include/os/availability.h`.

## 2. TextKit and UITextView

### Cited Findings
- From iOS 27.0, `UITextView` exposes `NSTextViewportLayoutControllerDelegate` methods that subclasses may override, all marked
  `NS_REQUIRES_SUPER`: `viewportBounds(for:)`, `textViewportLayoutControllerWillLayout(_:)`,
  `textViewportLayoutController(_:configureRenderingSurfaceFor:)`, `textViewportLayoutControllerDidLayout(_:)`,
  `textViewportLayoutControllerReceivedSetNeedsLayout(_:)` — `UITextView.h`.
- WWDC26 session 370, "Elevate your app's text experience with TextKit": a line-number example collects fragment frames during
  viewport layout and draws paragraph numbers in a separate view; a collapsible-sections example adds
  `textContentManager(_:shouldEnumerate:options:)` (iOS 15) to skip collapsed paragraphs; text attachment view provider reuse;
  sample code covers all three. SwiftUI apps are told to wrap the text view in a ViewRepresentable.
  — [session 370](https://developer.apple.com/videos/play/wwdc2026/370/)
- Forum thread 832728 (June 2026): for an iOS 27 editor with line numbers, highlighting and folding, an Apple Frameworks Engineer
  recommended UITextView plus the new viewport delegate, and in follow-ups advised against calling `layoutViewport()` directly
  in favour of `textViewportLayoutControllerReceivedSetNeedsLayout(_:)` (via agent; the page blocks curl).
  — [forum 832728](https://developer.apple.com/forums/thread/832728)
- `NSTextViewportRenderingSurface` (27.0) is a marker protocol for views or layers drawing a layout fragment, aimed at custom
  text views — `NSTextViewportRenderingSurface.h`.
- `registerTextAttachmentViewProviderReusePolicy:forTextAttachmentViewProviderType:` (27.0) with policies for editing inline
  paragraphs and scrolling out of the viewport — `UITextView.h`.
- Grammar checking (27.0): `UITextGrammarCheckingType` and `grammarCheckingType` (`UITextInputTraits.h`);
  `requestGrammarCheckingOfString:range:waitForAllResults:completionHandler:` and `ignoreGrammarRange:inSentence:`
  (`UITextChecker.h`); grammar presentation for custom views (`UIWritingToolsCoordinator.h`). Apple's June 2026 newsroom post lists
  typing-time proofreading as an Apple Intelligence feature (via agent). A third-party forum report (thread 842744, Aug 2026)
  describes grammar underlines in a TextKit 2 `UITextView` (via agent).
- `NSTextTable` and related types are available to UIKit from the OS 27 releases (iOS 27 release notes, 159870239). The AppKit
  `NSTextView` page says the view drops to TextKit 1 compatibility mode on content such as `NSTextTable` (via agent).
- No public switch for CJK–Latin automatic spacing was found in the UIKit, CoreText or Foundation headers of the 27.2 SDK.
  The only hit, `kIdeographicSpacingType` in `SFNTLayoutTypes.h`, is a font feature for the width of ideographs.

### Gaps
- Default of `grammarCheckingType` in `UITextView`, Chinese support, and whether Markdown syntax gets flagged: UNVERIFIED.
- Whether `UITextView` falls back to TextKit 1 when it meets `NSTextTable`: UNVERIFIED.

## 3. UIKit, app life cycle and system types

### Cited Findings
- Apps built with the latest SDK must use the scene-based life cycle or they fail to launch (iOS 27 release notes, 141837548;
  WWDC26 session 278). Apps built with the 27.0 SDK need a launch screen or App Store review rejects them (168247372).
- From iOS 27.1 the default layout margins of a `UIView` are zero; a view controller's root view still gets the system minimum
  margins, and subviews inherit them only with `preservesSuperviewLayoutMargins` (iOS 27.2 release notes, 186294594).
- Deprecated in 27.0 (headers): `canOpenURL:` (`UIApplication.h`); `supportedInterfaceOrientationsForWindow:` in favour of the
  window scene delegate; `UIScreen displayLinkWithTarget:selector:` in favour of `UIWindowScene`; `BGTaskScheduler
  submitTaskRequest:error:` in favour of `submitTaskRequest:completionHandler:` / `submitTaskRequest(_:)`, which should not be
  called on the main thread (`BGTaskScheduler.h`); `NSBundleResourceRequest`, to be replaced by Background Assets (`NSBundle.h`).
- `UTTypeMarkdown` (27.0): `net.daringfireball.markdown`, conforming to `public.utf8-plain-text` (`UTCoreTypes.h`).
- `UIWindowScene.closureConfirmation` with `UISceneClosureConfirmation` (27.0) shows a confirmation before a user action destroys
  the scene session (`UISceneClosureConfirmation.h`). SwiftUI `dismissalConfirmationDialog` is available from iOS 27.0.
- `systemPrefersReducedResourceUsage` (27.0): trait, `UIApplication` property and change notification; SwiftUI environment value.
- iPadOS 27 menus show fewer item images; `UIMenuElement.preferredImageVisibility` (iOS 27 release notes, 170479084).
- SwiftUI `Document` (= `ReadableDocument` + `WritableDocument`, 27.0); `FileDocument` is soft-deprecated with a pointer to
  `Document` (`SwiftUI.swiftinterface`). WWDC26 session 269 uses it with `DocumentGroup`.

## 4. Bars and toolbars

### Cited Findings
- Bar minimization (27.0): `UINavigationItem.navigationBarMinimization` (`UIBarMinimization`: never, on scroll down, on scroll up;
  safe-area adjustment; restore only at the scroll edge) replaces `barMinimizeBehavior` (release notes 177953926). SwiftUI
  `toolbarMinimizationBehavior(_:for:)`, `toolbarMinimizationRestoration(_:for:)`, `toolbarMinimizationSafeAreaAdjustment(_:for:)`
  replace `toolbarMinimizeBehavior` (177954148).
- Crowded bars (27.0): `UIBarButtonItem.visibilityPriority` and `isPaddingRemoved`; SwiftUI `visibilityPriority(_:)` (lower priority
  moves to the overflow menu first), `contentMarginsRemoved(_:)`, `toolbarOverflowMenu` (actions always in the overflow menu),
  `ToolbarItemPlacement.topBarPinnedTrailing` (moves to overflow only when search is active and space runs out).
- `GeometryProxy.concentricCornerRadii` (27.0). Title alignment (27.2): `UINavigationItem.titleAlignment`,
  SwiftUI `toolbarTitleAlignment(_:)`.
- iPhone tab bars may opt into a sidebar with `UITabBarController.Sidebar.preferredPlacement = .sidebar` (27.0); the system shows it
  when there is room, check `isAvailable` (WWDC26 session 278).
- SwiftUI reordering (27.0): `reorderable()`, `reorderable(collectionID:)`, `reorderContainer(for:isEnabled:move:)`,
  `reorderDestination(...)`, for lists, stacks, grids and custom layouts (WWDC26 session 269).
- `TabsPickerStyle` (27.0) is a segmented-tabs picker, not a document tab strip. No document-tab control was found.
- WWDC26 session 269 dims custom sidebar content in inactive iPadOS 27 windows with `appearsActive` (available since iOS 18).

## 5. iPhone Duo and resizable iPhone apps

### Cited Findings
- iPhone Duo went on sale on 23 Oct 2026; from April 2027 every submission needs iPhone Duo screenshots.
  — [Apple news, 2026-10-05](https://developer.apple.com/news/?id=kkphp5qo)
- By build SDK: iOS 26 SDK apps run centred with empty space around them; 27.0 SDK apps fill most of the inner display but keep clear
  of the status bar on the right edge; 27.1 SDK and later apps use the full display with toolbars and tab bars laid out
  vertically below the status bar. Apple also asks apps to stop sizing from `UIScreen.main`, to stop using orientation or idiom
  for layout, to treat any size-class combination as possible, and to make the inner display look like an extension of the iPad
  layout. — [Prepare for iPhone Duo](https://developer.apple.com/iphone-duo/prepare/)
- WWDC26 session 278: iPhone apps are resizable in iPhone Mirroring on the Mac and as iPhone apps on iPad; supported orientations
  are a preference in resizable environments; `UIRequiresFullScreen` now gives discrete resizing instead of opting out.
  — [session 278](https://developer.apple.com/videos/play/wwdc2026/278/)
- Vertical bar APIs (27.1): `UIViewController.preferredVerticalBarBehavior` (the header reserves disabling for UIs better served by
  horizontal bars, such as a fullscreen video player or a calculator), `UITraitCollection.verticalBarEdge`,
  `UIBarButtonItem.axisBehavior`, `UINavigationItem.verticalBarCompressionBehavior`; SwiftUI `toolbarVerticalBehavior(_:)`,
  `toolbarVerticalEdge`, `axisBehavior(_:)`, `toolbarVerticalCompressionBehavior(_:)`.
- Hinge and layout APIs (27.1): `UIHinge`, `UIHingeInteraction`, SwiftUI `DeviceHinge` and `onHingeChange`;
  `UIArrangementViewController` with split and overlay arrangements, SwiftUI `ArrangementView`; `UIView` reserved regions with
  occlusion and division kinds, SwiftUI `ReservedRegion`. Apple's `UIHingeInteraction` page says the hinge is input, not a layout
  signal (via agent).
- Size classes: the outer display behaves like a regular iPhone; the inner display is regular in both directions
  (tech talk 111461 and the HIG page on iPhone Duo, via agent).
- Safari offers no Compact tab layout on iPhone Duo (iPhone User Guide, also in `apple_platform.md` section 3). The WebKit blog
  post for Safari 27.1 says the inner display shows the tab bar at the top (via agent).
- The local Xcode 27.2 has an iPhone Duo simulator (runtime iOS 27.2, 24B91016s).

### Gaps
- How our custom address bar, bottom toolbar and tab strip behave in the vertical bar: not tried.

## 6. WebKit

### Cited Findings
- No release note or WWDC26 session announces disabling JIT by origin in iOS 27 or Safari 27 (via agent).
- WebKit source at tag `WebKit-7625.1.29` (Safari 27.0): `EnhancedSecurityHeuristicsEnabled` is stable and on by default on Cocoa,
  triggered by insecure HTTP loads (`UnifiedWebPreferences.yaml`); `EnhancedSecurityTracking.cpp` checks for the `http` scheme and a
  non-localhost host on main-frame navigations. Commit 306909@main enabled it by default.
- `WKWebpagePreferences.securityRestrictionMode` (26.4) with `.maximizeCompatibility` disables JIT (`WKWebpagePreferences.h`).
- Custom schemes are not `http`, so the heuristic does not fire; schemes registered with `WKURLSchemeHandler` count as secure
  contexts (via agent, `SecurityOrigin.cpp`). On-device behaviour: UNVERIFIED.
- `WKUserContentController addBuffer:name:contentWorld:` (27.0) exposes an `NSData` buffer to page scripts as
  `window.webkit.buffers.<name>` (`WKUserContentController.h`).
- Safari 27 fixes that reach `WKWebView` (via agent): Zhuyin input stalling, IME composition event order, a `pushState` regression with
  custom URL schemes (177547157). WWDC26 session 204: over 1,100 improvements and fixes since the previous fall, more than 75 SVG
  improvements, work on HTML tables.

## 7. Foundation Models and Private Cloud Compute

### Cited Findings
- `PrivateCloudComputeLanguageModel` (27.0) with `contextSize`, `quotaUsage` (including a limit-increase suggestion) and a
  quota-limit error; `LanguageModelSession.usage`; `SystemLanguageModel.Variant.core3` and `.coreAdvanced3` (27.0);
  `DataAttachmentRepresentable` and `supportsDataAttachmentType(_:)` (27.2) — `FoundationModels.swiftinterface`.
- Private Cloud Compute: 32,768-token context; needs the App Store Small Business Program, under 2 million first-time downloads per
  app, and the managed entitlement `com.apple.developer.private-cloud-compute`; only where Apple Intelligence is available; per-user
  daily limits (via agent). — [Private Cloud Compute](https://developer.apple.com/private-cloud-compute/), WWDC26 session 319
- Apple Intelligence is not yet available on devices bought in mainland China (support page 121115, 2026-11-05); Apple's China site
  ties the first features to iOS 27.3 (via agent). Foundation Models on mainland devices: UNVERIFIED.

## 8. Status on 2026-12-06

- Latest release iOS/iPadOS 27.2.1 (24B156, 9 Nov); 27.3 beta 3 (24C5058a, 30 Nov); Xcode 27.2 (27B52) released, 27.3 beta 2
  (27C5035i) (via agent). — [Apple Developer Releases](https://developer.apple.com/news/releases/)
- No date yet for requiring the iOS 27 SDK. — [Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/)
- iOS 27 runs on iPhone 11 and later, iPhone SE (2nd and 3rd generation) and iPhone Duo. iPadOS 27 drops iPad Pro 11-inch (1st
  generation), iPad Pro 12.9-inch (3rd generation), iPad Air (3rd generation), iPad (8th generation) and iPad mini (5th generation)
  (Apple support compatibility pages, via agent).

## 9. Second opinion checked

A Gemini report on the same question was checked against the SDK the same day. Its API names and availability for the bar,
iPhone Duo, reorder, clipboard, App Intents and Foundation Models additions match the 27.2 SDK. Not supported by a primary source:
Vertical Tabs limited to iPad and unfolded iPhone Duo (the Safari 27.3 beta notes name no devices); `@State` initialising once per
view lifetime (the `State` macro exists, the behaviour was not found); `appearsActive` as new in iOS 27 (available since iOS 18);
60+ SVG fixes and Grid Lanes as Safari 27 features (session 204 says over 75 SVG improvements; Grid Lanes shipped in Safari 26.4).
