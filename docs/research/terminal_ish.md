# Embedding an iSH / iSH-AOK-style Alpine Linux terminal in an App Store Markdown editor (state at 2026-12-05)

All URLs accessed 2026-12-05; bracketed dates are the dates of the facts. Not legal advice.

## 1. iSH status in late 2026 (versions, maintainers, architecture, 32-bit, performance, Alpine)

### Takeaway
iSH is maintained but slow-moving: TestFlight builds reached build 813 (22 Aug 2026), yet the App Store binary is still 1.3.2 (21 May 2023, Alpine 3.14) and the engine remains 32-bit x86 only. Alpine still publishes 32-bit x86 (3.25.0, 3 Dec 2026), but recent packages increasingly break under iSH.

### Cited Findings
- Architecture: "usermode x86 emulation and syscall translation"; the interpreter "generates an array of pointers to functions called gadgets… like the threaded code technique"; "not quite a JIT since it doesn't target machine code" — [README](https://raw.githubusercontent.com/ish-app/ish/master/README.md).
- 32-bit only: "iSH emulates x86_32 … cannot currently run 64-bit ELF executables"; no JIT because it "requires entitlements that cannot be used when uploading to App Store Connect" — [FAQ](https://github.com/ish-app/ish/wiki/FAQ). x86_64 "would require a new 64-bit interpreter backend" (maintainer, 24 Mar 2022; "No changes" 2 Jan 2024; still open) — [#1701](https://github.com/ish-app/ish/issues/1701).
- A Linux-kernel variant exists only as a non-default build option (`kernel`: `ish`|`linux`) — [meson_options.txt](https://raw.githubusercontent.com/ish-app/ish/master/meson_options.txt).
- Activity: 20.8k stars, 609 open issues, 4,275 commits, not archived — [repo](https://github.com/ish-app/ish); 2026 commits by maintainers tbodt and saagarjha, latest 7 Nov 2026 — [commits](https://github.com/ish-app/ish/commits/master); pre-release builds 804 (10 Jan 2026) to 813 (22 Aug 2026) — [releases](https://github.com/ish-app/ish/releases).
- App Store: 1.3.2, 21 May 2023, seller Theodore Dubois, free — [App Store](https://apps.apple.com/us/app/ish-shell/id1436902243).
- Alpine shipped: App Store 1.3.2 = Alpine 3.14 (EOL 2023-05-01) — [release issues](https://github.com/ish-app/ish/wiki/iSH-Alpine-Release-Issues); "As of March 20, 2026 TestFlight uses version 3.19 by default, and the current Alpine release is 3.23" — [repositories wiki](https://github.com/ish-app/ish/wiki/Using-Alpine-Linux-repositories).
- Breakage: on 3.19 nodejs "Illegal instruction", sudo crashes; "rust fails since 3.17"; 3.18 "recommended for general usage" — [release issues](https://github.com/ish-app/ish/wiki/iSH-Alpine-Release-Issues). Works: git, bash, zsh, vim, tmux, gcc, openssh; python "slow"; `go build` freezes; rustup, mysql, nginx, htop fail — [What works?](https://github.com/ish-app/ish/wiki/What-works%3F).
- Alpine x86: `alpine-minirootfs-3.25.0-x86.tar.gz` dated 2026-12-03 — [latest-releases.yaml](https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86/latest-releases.yaml).
- Performance (AOK fork, same gadget engine): i386 guest 4.7x (integer) to 7.3x (float) slower than an arm64 guest on an A9 iPad — [perf doc](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/perf_benchmarks_2026_08.md); i386 7-Zip ≈370 MIPS on an M4 iPad, "about a 500 MHz Pentium III" — [TODO](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/TODO.md); emulated bash arithmetic loop 4.17 s vs 0.09 s native (46x) — [bash plan](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/bash_native_plan.md).

### Inferences
- Upstream iSH ties the feature to an i386-only engine whose usable Alpine (3.18/3.19) lags current Alpine by six or more releases; with no App Store release since 2023, keeping the userland patched falls to the embedder.

### Gaps
- No controlled upstream iSH-vs-native benchmark; no Alpine statement on the future of 32-bit x86 (UNVERIFIED either way); maturity of the `kernel=linux` build: UNVERIFIED.

## 2. Licence, App Store exception, paid third-party embedding, bundling vs. downloading GPL binaries

### Takeaway
iSH is GPLv3 (later contributions also GPLv2) plus a non-enforcement promise that explicitly covers "derived apps" on the App Store, so an open-source app embedding it may be sold, but only as a GPL work with full source. The promise binds iSH's copyright holders only, not the FSF (bash) or the authors of git and BusyBox.

### Cited Findings
- [LICENSE.md](https://raw.githubusercontent.com/ish-app/ish/master/LICENSE.md), verbatim: "iSH is licensed under the [GPLv3][]. The additional terms in LICENSE.IOS also apply. Contributions made after commit 0e3a4144f93135c4fd618c8397d2cfd87194f69f are additionally licensed under the [GPLv2][]. This is intended to allow linking with GPLv2 licensed projects such as Linux and QEMU. The following authors have agreed to relicense their past contributions under GPLv2:" (25 authors listed).
- [LICENSE.IOS](https://raw.githubusercontent.com/ish-app/ish/master/LICENSE.IOS), verbatim: "The iSH developers are aware that the terms of service that apply to apps distributed via Apple's App Store services may conflict with rights granted under the iSH license, the GNU General Public License, version 2 or 3. The copyright holders of the iSH app do not wish this conflict to prevent the otherwise-compliant distribution of derived apps via the App Store. Therefore, we have committed not to pursue any license violation that results solely from the conflict between the GNU GPLv2 or v3 and the Apple App Store terms of service. In other words, as long as you comply with the GPL in all other respects, including its requirements to provide users with source code and the text of the license, we will not object to your distribution of the iSH app through the App Store."
- The wording copies Mosh's [COPYING.iOS](https://raw.githubusercontent.com/mobile-shell/mosh/master/COPYING.iOS); Blink Shell (GPLv3 [COPYING](https://raw.githubusercontent.com/blinksh/blink/raw/COPYING), embeds Mosh) is monetised through in-app purchases, e.g. Blink+ $19.99 — [App Store](https://apps.apple.com/us/app/blink-shell-build-code/id1594898306).
- Selling: "Yes, the GPL allows everyone to do this. The right to sell copies is part of the definition of free software."; for GPLv3 binaries behind a fee "you must offer equivalent access to the source code in the same way through the same place at no further charge" — [GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html).
- FSF: App Store terms add "further restrictions" barred by GPLv2 §6; "this analysis would apply to all versions of the GNU GPL and AGPL"; GNU Go was removed (May 2010) — [FSF](https://www.fsf.org/blogs/licensing/more-about-the-app-store-gpl-enforcement); VLC complaint (Oct 2010) — [FSF](https://www.fsf.org/blogs/licensing/vlc-enforcement).
- Apple's terms now: Usage Rules — "You may use the Services and Content only for personal, noncommercial purposes (except as set forth in the App Store Content section below…)" (updated 14 Sep 2026) — [Media Services Terms](https://www.apple.com/legal/internet-services/itunes/us/terms.html); the Standard EULA bars copying and modification "except … to the extent as may be permitted by the licensing terms governing use of any open-sourced components" — [EULA](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/).
- Incompatibility: "if you tried to combine code released under GPLv2 with code under GPLv3, you would violate section 6 of GPLv2"; "If the modules are included in the same executable file, they are definitely combined in one program" — [GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html). git: "the only valid version of the GPL as far as this project is concerned is _this_ particular version of the license (ie v2…)" — [COPYING](https://raw.githubusercontent.com/git/git/master/COPYING); BusyBox is likewise GPLv2-only — [LICENSE](https://raw.githubusercontent.com/mirror/busybox/master/LICENSE).
- Precedents: (i) AOK-Workstation, a GPLv3 iSH fork by another developer, approved 2026-11-29, free with tip-jar purchases ($1.99–$9.99) — [TODO](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/TODO.md); it dropped native bash: "bash is GPLv3 and an App Store submission cannot contain it"; "LICENSE.IOS is a promise from *this project's* copyright holders… It cannot bind the FSF" — [AOK README](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/README.md). (ii) Open Minis, a free GPLv3 app on an iSH fork — [Gitee](https://gitee.com/darkalley/OpenMinis); removed for review reasons, not licensing (section 4). (iii) iDOS 3, a GPLv2 DOSBox port ([dospad](https://raw.githubusercontent.com/litchie/dospad/master/README.md)) sold at $4.99 — [App Store](https://apps.apple.com/us/app/idos-3/id1580768213).
- Bundling: upstream iSH bundles a root filesystem fetched at build time (`ROOTFS_URL … appstore-apk.tar.gz`) — [xcconfig](https://raw.githubusercontent.com/ish-app/ish/master/app/iSH.xcconfig); packages come from iSH's own pinned mirror since 1.2 (26 Apr 2021) — [blog](https://ish.app/blog/default-repository-update).
- AOK's analysis: downloading the distro "does **not** reduce the GPL obligation by one line. We would still be distributing Devuan, just over the network instead of in the bundle"; the FSF objection "covers bash inside a tarball just as much" (its own inferred reading) — [assessment](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/app_store_assessment.md).

### Inferences
- The whole app must be GPLv3. Charging is allowed, but anyone may rebuild and redistribute it free; source and licence text must be offered at no extra charge.
- Residual risk comes from other GPL holders: (1) GPL code linked into the app binary (native bash → FSF; real git → many GPLv2-only authors); (2) GPL binaries in a bundled rootfs (BusyBox, apk-tools). iSH has shipped (2) since 2020 without known enforcement; (1) is what AOK's developer judged unacceptable. Bash plus real git in one binary conflict regardless of Apple.
- Packages downloaded at first run from Alpine's own CDN make Alpine the distributor (lowest GPL burden, highest 2.5.2 exposure). Bundling or hosting a mirror makes the publisher the distributor, who must provide corresponding source.
- TestFlight and sideloaded builds given to others carry the same GPL duties.

### Gaps
- No court ruling on GPL vs. App Store terms; whether Apple's 2026 terms still conflict is untested.
- No statement from iSH maintainers about *paid* derived apps (UNVERIFIED).
- bash's licence was taken from AOK's README, not its primary COPYING (UNVERIFIED at source).
- Whether ViSH (subscription app with on-device Alpine) embeds iSH: UNVERIFIED — [App Store](https://apps.apple.com/app/id6769461838).

## 3. iSH-AOK (now AOK-Workstation)

### Takeaway
iSH-AOK became "AOK-Workstation": a very active GPLv3 fork, written largely with LLM agents, that has five guest architectures and exactly the requested hybrid of host-native commands dispatched from the emulated shell. It first reached the App Store on 2026-11-29.

### Cited Findings
- 7,934 commits, 295 stars; latest commit 4 Dec 2026 — [repo](https://github.com/emkey1/AOK-Workstation), [commits](https://github.com/emkey1/AOK-Workstation/commits/working); "developed heavily with LLM coding agents" — [README](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/README.md).
- Versus upstream: guests i386, amd64, arm64, riscv64, ppc64le ("an arm64 guest instruction on an ARM host is still one gadget dispatch"); native zsh, dash and the SmallCLUE toolbox (OpenSSH, git on libgit2) under `/AOK/native/<name>`; bundled Alpine 3.24.2 and Devuan 6 (aarch64) — [README](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/README.md).
- Distribution: seller Michael Miller, free, 161.6 MB, iOS 15+ — [App Store](https://apps.apple.com/us/app/aok-workstation/id1551507561); 1.3 approved 2026-11-29 (build 567), 1.3.1 = build 570 (2 Dec 2026); also TestFlight — [TODO](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/TODO.md).
- Licence: "AOK-Workstation is licensed under the [GPLv3][]. The additional terms in LICENSE.IOS also apply." — [LICENSE.md](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/LICENSE.md); its LICENSE.IOS is byte-identical to iSH's (checked with diff).
- AOK-Filesystem-Tools: scripts building Alpine, Debian 10 or Devuan filesystems for iSH and iSH-AOK; the README says MIT while the LICENSE file is Apache-2.0 (conflict) — [README](https://raw.githubusercontent.com/jaclu/AOK-Filesystem-Tools/main/README.md).

### Inferences
- Best technical reference, risky dependency: one maintainer, a huge fast-changing codebase, a 161 MB app. Porting only its native-dispatch mechanism into a small iSH fork is more realistic.

### Gaps
- No field data on the stability of AOK 1.3 (2 ratings).

## 4. App Review (2.5.2, 4.7, history, 2025–2026)

### Takeaway
2.5.2 is unchanged and stays the decisive, discretionary risk: Apple tolerates iSH, a-Shell and UTM SE and approved AOK-Workstation (29 Nov 2026), yet removed Open Minis (about 28 Nov 2026) for "executable code". A new app that downloads packages with apk needs a bundled-only fallback.

### Cited Findings
- 2.5.2 verbatim: "Apps should be self-contained in their bundles, and may not read or write data outside the designated container area, nor may they download, install, or execute code which introduces or changes features or functionality of the app, including other apps. Educational apps designed to teach, develop, or allow students to test executable code may, in limited circumstances, download code provided that such code is not used for other purposes. Such apps must make the source code provided by the app completely viewable and editable by the user." — [Guidelines](https://developer.apple.com/app-store/review/guidelines/).
- Developer agreement §3.3.1(B): "an Application may not download or install executable code. Interpreted code may be downloaded … only so long as such code: (a) does not change the primary purpose of the Application … (c) … does not create a store or storefront for other Applications." — [DPLA](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/).
- 4.7 covers "HTML5 and JavaScript mini apps and mini games, streaming games, chatbots, and plug-ins. Additionally, retro game console and PC emulator apps can offer to download games"; 4.7.2: "Your app may not extend or expose native platform APIs or technologies to the software without prior permission from Apple."; 4.7.4 demands an index with universal links, 4.7.5 an age-restriction mechanism — [Guidelines](https://developer.apple.com/app-store/review/guidelines/).
- 2020: in May Apple held that apk violated 2.5.2, so iSH launched without it; on 26 Oct Apple announced removal; on 8 Nov it reversed — [ish.app](https://ish.app/app-store-removal). a-Shell: "The commands we would have to remove … are curl, pip and wasm"; appeal granted 17 Nov 2020 — [Tsai](https://mjtsai.com/blog/2020/11/09/ish-and-a-shell-vs-the-app-store/).
- iSH 1.1 served packages as App Store on-demand resources so that "Apple can review all packages" — [wiki](https://github.com/ish-app/ish/wiki/Using-Alpine-Linux-repositories).
- 2024: UTM SE rejected in June — [Register](https://www.theregister.com/2024/06/26/apple_emulation_eu/), approved in July — [9to5Mac](https://9to5mac.com/2024/07/14/pc-emulator-app-for-iphone-and-ipa/); PC emulators added to 4.7 on 1 Aug — [MacRumors](https://www.macrumors.com/2024/08/01/app-store-review-guidelines-pc-emulator-apps/).
- 2025–2026 updates left 2.5.2 untouched: 13 Nov 2025 (4.7 scope, 4.7.2, 4.7.5, 4.1(c)) — [Apple](https://developer.apple.com/news/?id=ey6d8onl); 16 Oct 2026 (2.5.19: apps that change after approval risk removal from the Developer Program) — [Apple](https://developer.apple.com/news/?id=vvzx6cul).
- Enforcement in 2026: "vibe coding" app updates blocked under 2.5.2 in March — [MacRumors](https://www.macrumors.com/2026/03/18/apple-blocks-updates-for-vibe-coding-apps/); Open Minis and its TestFlight removed — [Tao of Mac](https://taoofmac.com/space/blog/2026/11/28/1108), a day after a guide used its shell to install SideStore — [iThinkDifferent](https://www.ithinkdiff.com/open-minis-removed-app-store/).
- AOK's assessment: 2.5.2 is the "most likely rejection"; "4.7 is not the shelter here; the precedent is iSH Shell and UTM SE" — [assessment](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/app_store_assessment.md); "A signed package repository of our own reads as code that adds features outside review" — [appeal plan](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/app_store_appeal.md).
- JIT is unavailable to App Store apps — [Apple forum](https://developer.apple.com/forums/thread/858626); iOS 26 broke most sideload JIT — [PiunikaWeb](https://piunikaweb.com/2026/03/26/ios-26-4-may-break-jit-for-sideloaded-apps/).

### Inferences
- Risk ladder: bundled-only tools < packages from a pinned, reviewable mirror < unrestricted apk from Alpine's CDN. A Markdown editor fits neither the "educational" exception nor the emulator framing.
- Ship the terminal as a separable module so the editor survives a rejection; no hidden switches (2.5.19).
- TestFlight offers no shelter (Open Minis lost it); personal sideloaded builds face no review and gain nothing from JIT on iOS 26.

### Gaps
- Apple's own reason for removing Open Minis: only the developer's account exists (UNVERIFIED). Content of the February 2026 guideline update: UNVERIFIED.

## 5. Precompiled native Git and bash (ios_system, a-Shell, hybrids)

### Takeaway
Native arm64 commands can only run in-process, or in app-extension workers on iOS 26+, never as spawned binaries. Native bash is technically proven by AOK but was withdrawn for GPLv3 reasons, and no jailed native port of real git was found. The workable hybrid is a permissive native shell plus a libgit2-based `git`, dispatched from the emulated environment, with real bash and git emulated.

### Cited Findings
- ios_system (BSD-3): commands are frameworks loaded in-process; porting means renaming `main()`, "make all global variables thread-local", and avoiding "`fork`, `exec`, `system`, `popen`"; "shells are hard to compile"; "`git`: WorkingCopy does it very well… Also difficult to compile." — [README](https://raw.githubusercontent.com/holzschu/ios_system/master/README.md).
- a-Shell (BSD-3; 2.4.0, 24 Nov 2026 — [App Store](https://apps.apple.com/us/app/a-shell/id1473805438)): its command table has `lg2`, `gix`, `dash` but no `git` or `bash` — [plist](https://raw.githubusercontent.com/holzschu/a-shell/master/Resources/commandDictionary.plist); gix "has no commit creation, rebase or push command… It is not a replacement for Git's complete CLI" — [gitoxide notes](https://raw.githubusercontent.com/holzschu/a-shell/master/gitoxide/README.md); iOS 26 "shell workers" run commands in extensions, but "App Store acceptance require[s] separate validation" — [README](https://raw.githubusercontent.com/holzschu/a-shell/master/README.md).
- AOK hybrid: "A native program is a function call, not a process… calls a C function on the guest task's own thread"; it "cannot fork", so shells serialize state and re-launch themselves; a libc shim redirects getenv, open and uname to the guest rootfs — [native-programs](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/opt/AOK/docs/native-programs.md).
- Native bash 5.2, measured: arithmetic loop 87 ms vs 1438 ms emulated (16.5x); 30 subshells 83 vs 78 ms (parity); "the win is interpretation, the loss is forking" — [bash plan](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/bash_native_plan.md). Removed in build 556: "the app carries no GPLv3 code" — [release notes](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/docs/release-notes/release-notes-since-iSH-AOK_556.md).
- AOK's native git is SmallCLUE's git on libgit2: "init, clone and fetch over HTTPS, add, commit, status, diff, log, branch, checkout. Not yet `git@host:` (ssh) remotes" — [native-programs](https://raw.githubusercontent.com/emkey1/AOK-Workstation/working/opt/AOK/docs/native-programs.md). libgit2's exception grants "unlimited permission to link the compiled version of this library into combinations with other programs" — [COPYING](https://raw.githubusercontent.com/libgit2/libgit2/main/COPYING).
- Open Minis lists "`Native Offload` (bypass emulation for selected binaries)" — [README](https://raw.githubusercontent.com/OpenMinis/ish-arm64/master/README.md).

### Inferences
- "Native real git + native bash" is not viable as stated: bash needs a fork-emulation layer (about 2,100 lines in AOK) and cannot ship for licence reasons; real git relies on subprocesses and has no known in-process port; the two cannot be linked together.
- Closest design: emulated `/bin/bash` and `/usr/bin/git` for fidelity, plus native fast paths (libgit2 `git`, dash or zsh, coreutils-like tools) reached through an `execve` hook as in AOK. That puts native speed where emulation hurts most: git status/add on large trees and shell loops.

### Gaps
- No App Store app shipping real git or native bash was found (absence of evidence).
- Gaps of a libgit2 CLI (interactive rebase, hooks, submodules, credential helpers) were not measured.

## 6. Alternatives without iSH's GPL code

### Takeaway
v86 (BSD) in a WKWebView is the only permissive, self-contained candidate, but it is a 32-bit full-system emulator with proxy-dependent networking and unmeasured iOS performance. CheerpX is proprietary, UTM SE is heavier, and Apple offers no virtualization on iPadOS.

### Cited Findings
- v86: Simplified BSD; "Machine code is translated to WebAssembly modules at runtime"; "64-bit kernels are not supported"; "Alpine Linux works"; 9p filesystem — [Readme](https://raw.githubusercontent.com/copy/v86/master/Readme.md); network backends need a proxy or a fetch bridge — [networking](https://raw.githubusercontent.com/copy/v86/master/docs/networking.md).
- container2wasm: Apache-2.0; Bochs, TinyEMU or QEMU-wasm; browser networking through Fetch (CORS) or a WebSocket helper; "Tested only on Chrome." — [README](https://raw.githubusercontent.com/ktock/container2wasm/main/README.md).
- WebVM is Apache-2.0, but its CheerpX engine is proprietary: organisations "require a license"; self-hosting "is not permitted without a commercial license" — [README](https://raw.githubusercontent.com/leaningtech/webvm/main/README.md).
- UTM SE: "threaded interpreter… similar to what iSH does"; Apache-2.0 with (L)GPL parts; full-system QEMU — [README](https://raw.githubusercontent.com/utmapp/UTM/main/README.md).
- Apple: Hypervisor and Virtualization list macOS only — [docs](https://developer.apple.com/documentation/virtualization); `AppExtensionProcess` is available from iOS/iPadOS 26.0 — [docs](https://developer.apple.com/documentation/extensionfoundation/appextensionprocess).

### Inferences
- v86 removes the GPL from the engine, yet it still boots a GPL kernel and Alpine image shipped in the bundle, with the same 2.5.2 exposure; files need a 9p bridge and git over HTTPS a native fetch bridge.
- If GPL is unacceptable, the practical route is no Linux at all: ios_system-style BSD commands plus libgit2.

### Gaps
- No measurements of v86 or container2wasm inside WKWebView on iOS 26/27; CheerpX on iOS: UNVERIFIED. No virtualization feature or credible rumour for iPadOS 26/27 was found.

## 7. Terminal UI (SwiftTerm, hterm)

### Takeaway
SwiftTerm (MIT, very active, 2.0 in preview) is the natural native terminal view; iSH uses hterm inside a WKWebView.

### Cited Findings
- MIT, "Copyright (c) 2019-2026 Miguel de Icaza" — [LICENSE](https://raw.githubusercontent.com/migueldeicaza/SwiftTerm/main/LICENSE); UIKit `TerminalView`; used by Secure Shellfish, La Terminal, CodeEdit; Unicode, BiDi, TrueColor, mouse, hyperlinks, Sixel/Kitty graphics, "Optional GPU-accelerated rendering via Metal (macOS, iOS, visionOS)" — [README](https://raw.githubusercontent.com/migueldeicaza/SwiftTerm/main/README.md).
- Releases: v1.99.5 (1 Dec 2026, iOS Korean input fixes), v1.99.0 "Preview before 2.0" (8 Oct 2026) — [releases](https://github.com/migueldeicaza/SwiftTerm/releases).
- iOS source: `TerminalView` implements `UIKeyInput` with marked-text (IME) handling, selection handles, pasteboard and pointer interaction — [iOSTerminalView.swift](https://github.com/migueldeicaza/SwiftTerm/blob/main/Sources/SwiftTerm/iOS/iOSTerminalView.swift); `TerminalAccessory` supplies esc, ctrl, tab, `~ | / -`, F1–F10, auto-repeat arrows and a keyboard toggle — [iOSAccessoryView.swift](https://github.com/migueldeicaza/SwiftTerm/blob/main/Sources/SwiftTerm/iOS/iOSAccessoryView.swift).
- iSH renders with hterm in a WKWebView — [Terminal.m](https://raw.githubusercontent.com/ish-app/ish/master/app/Terminal.m).

### Inferences
- SwiftTerm only needs a byte stream to the emulated pty, and MIT is GPL-compatible. IME fixes were still landing in Nov–Dec 2026, so test Chinese input and wide characters early and pin a version.

### Gaps
- CJK input quality and VoiceOver support were not tested (UNVERIFIED).

## 8. Bridging workspace files (`mount -t ios`, semantics, git reliability)

### Takeaway
`mount -t ios` exposes any Files-app folder through a security-scoped bookmark, but every path operation passes through NSFileCoordinator, and git on such mounts has been slow or has hung for years. Workarounds are the uncoordinated `ios-unsafe` type or keeping repositories on the internal filesystem.

### Cited Findings
- Usage: `mount -t ios <src> <dst>` shows a folder picker; `mount -t real` works only when jailbroken — [wiki](https://github.com/ish-app/ish/wiki/Mounting-other-file-providers).
- Implementation: a document picker for `public.folder`; a bookmark saved per mount point and restored at launch; EPERM if `startAccessingSecurityScopedResource` fails; each operation is wrapped in `NSFileCoordinator`, then passed to realfs; `ios-unsafe` skips coordination — [iOSFS.m](https://raw.githubusercontent.com/ish-app/ish/master/app/iOSFS.m).
- Semantics: the internal fakefs stores mode, uid, gid and rdev in SQLite — [fake.c](https://raw.githubusercontent.com/ish-app/ish/master/fs/fake.c); ios mounts expose host values instead. APFS returns decomposed (NFD) names, which made svn report a directory containing "ü" as both missing and unversioned — [wiki](https://github.com/ish-app/ish/wiki/Filename%E2%80%90Trouble-with-Unicode).
- Performance: "`git status` can be quit slow even with mid-size repositories", hence `ios-unsafe`; works with On My iPad, iCloud Drive, Working Copy and SMB, not Google Drive or OneDrive (merged 12 Apr 2020) — [PR #543](https://github.com/ish-app/ish/pull/543).
- Reliability: "Git Commands Stuck Forever" (opened 3 Dec 2021, closed 24 Apr 2023, reports until Feb 2024; workarounds `git config pack.threads 1`, `ios-unsafe`) — [#1640](https://github.com/ish-app/ish/issues/1640); `git status` on an ios mount fails with "Invalid path '/private'" (open since 13 Feb 2022) — [#1720](https://github.com/ish-app/ish/issues/1720); "`git add .` command is running very slow" (2021) — [Obsidian forum](https://forum.obsidian.md/t/mobile-sync-with-git-on-ios-for-free-using-ish/20861).

### Inferences
- An embedder can mount its own container without coordination and keep coordinated access for iCloud and third-party providers. Executable bits and ownership will not round-trip (use `core.fileMode false`), and NFD names need care.
- This is where a native libgit2 `git` working on host paths clearly beats emulated git.

### Gaps
- No 2025–2026 measurements of git on ios mounts; whether the hangs persist in build 813 is UNVERIFIED. AOK-Workstation's mount behaviour was not examined.
