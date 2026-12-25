# 已知的坑 · 编辑器排版（TextKit 2）

[返回目录](../pitfalls.md)

- 倾斜属性 `obliqueness` 和拉伸属性 `expansion` 在 TextKit 2 下不受支持（iOS 27.3 SDK 头文件仍为 `API_TO_BE_DEPRECATED`）。
- 文本视图里系统自带的链接点按与长按，触不触发看链接属性放在哪里，与能不能编辑无关（iOS 27.2 / 27.3 模拟器，ADR-008）：
  只加在显示副本上时不触发；加在文本存储上时，正在编辑也是一点就打开链接。苹果文档「只在不可编辑时可交互」的说法不成立。
- 一个段落只认第一个字符上的段落样式：段落样式要加在整段的范围上。
- 内容存储代理（`textContentStorage(_:textParagraphWith:)`）只在段落重新生成时被调用。`textLayoutManager.invalidateLayout(for:)`
  只重新排版，样式会停在旧的状态；要重新套样式，在 `performEditingTransaction` 里对文本存储标记一次属性改动（见实验 01 的 `restyle(_:)`；iOS 27.3 模拟器复测仍如此）。
- 重套样式的范围要小，只从改动处往后：让整篇失效，TextKit 2 会重新估算视口外的高度，长文里滚动位置会乱跳。
  判断代码块变了没有要先按改动换算位置再比较，在代码块前面打字只是平移（`MarkdownCore.CodeBlockMap.restyleRange`）。
- `enumerateTextLayoutFragments`要自己给尽头。没排过版的段落坐标不往下长，照坐标判断停不下来，会一直数到文末，还把沿途每一段的显示副本都生成一遍：
  108万字往下跳2000点要两百多毫秒，答出来的也是文末那一行；开着行号，打开时多停200毫秒，拼音每个字母多30毫秒（iOS 27.3模拟器）。
  数到`textViewportLayoutController.viewportRange`的末尾就停（`EditorViewController.currentTopLine`、`LineNumberModule.refreshFromCurrentViewport`）。
  先处理这一段，再看它的末尾到没到：文末的空行合在末段里，空文稿的视口是空的，先比起点会漏掉。
  一下跳出视口的，按坐标问`textLayoutFragment(for:)`，答的是估的（10万字长文跳6万点，差二十几到五十几行），等视口排好再读才准。拖滚动条松手以后不会再报一次，所以报给预览的行号也等到那时（`EditorViewController.viewportDidLayout`）。
- 代码与正文要同字号、同一个固定行高，否则段落在代码和正文之间切换时行高变化，下面的内容会挪。行高倍数（`lineHeightMultiple`）
  乘的是每行自己的自然高度，等宽字体的行比含汉字的正文行矮，不能用它。
- 带文字样式的正文字体（`preferredFont(forTextStyle: .body)`）自带约 1.72 点行距，TextKit 2 会把它叠在固定行高之上。
  要每行一样高，排版用同字号、不带文字样式的系统字体（见实验 01 的 `MarkdownStyler`；2026-12-15 iOS 27.3 模拟器复测仍如此）。
- UITextView 自己就是 `NSTextLayoutManager` 的代理（UIKit 内部类），不要覆盖。要自定义排版片段，
  插一层转发，只在 UIKit 给的是普通 `NSTextLayoutFragment` 时才替换（见实验 01 的 `LayoutFragmentProvider`）。底色不要画在那里，见下一条。
- 文本视图里从下往上是选区、排版片段（文字）、光标和选择柄、顶栏后面的边缘虚化、滚动条（iOS 27.3 模拟器的视图树）。
  画在排版片段里的底色和文字同一层，会把选区盖住；叠在文本视图外面的东西，边缘虚化在它底下，虚化不到它。
  所以代码底色、行号都是文本视图最底下的子视图（`insertSubview(_:at: 0)`），横着的位置每次布局重摆，竖着的跟着正文滚。
  底色用半透明的，同一个代码块要合成一整块：一段一块，缩放以后接缝处露出细线。
- 汉字不是正好一个字号那么宽：系统字体里的汉字用界面版苹方，整体比普通苹方小，再按字号补回一点字距。17 号是 16.85 点，13 号 12.90；
  大字换成缩得更多的 Display 版，21 号 20.05（iOS 27.3 模拟器，19 号还是 Text 版）。普通苹方的字宽才等于字号。
  按字号给栏宽取整，两边还是差一截，要用排出来的宽度（`StylingModule.characterWidth`）。
- 标点和汉字不一样宽。夹在汉字中间的，。、；：！？比汉字宽，12～19 号宽 1.4%，21 号起宽 3.2%：17 号的逗号占 17.08 点，汉字 16.85（iOS 27.3 模拟器）。
  栏宽正好是整数个汉字的话，带标点的行总差零点几点，末尾的字被挤到下一行，散文里 88% 的行这样；右边要另留一点（`MarkdownCore.ReadingColumn`）。
  单独量一个标点、放在末尾量，答的都是半个字宽，要夹在两个字中间量（`StylingModule.punctuationExcess`）。引号、括号、书名号成对时反而比汉字窄。
  只用纯汉字的样例测不出这些，量排版的用例要带标点。
- 行末的标点系统只算半个字宽，但不能放在行首：右边放不下它，就连前一个字一起换行，这一行少一个字，散文里约八行有一行。
  右边多留 0.6 个字，标点就挂在外面，每行都齐；可中西混排的行也会伸进那块地方，比别的行长出十点，代码块的字也会顶到灰底的边。
  - 没有只让标点挂出去的接口。用自己的 `NSTextContainer`（覆盖 `lineFragmentRect`，`isSimpleRectangularTextContainer` 答 `false`）做得到，
    但 TextKit 2 从此不再只排看得见的，载入、打每个字都把全文排一遍：10万字长文一个字要 170 毫秒，原来不到 10 毫秒（iOS 27.3 模拟器）。
- 给字加间距用 `.tracking`，不用 `.kern`。中文逗号、句号后面的字带着 `.kern` 时，系统把标点自带的半格空白挪到这个字后面：`` ，`代码` `` 里的
  `` ` `` 贴着逗号，离代码有十三点。两种都是一半加在这个字后面、一半加在下一个字前面，`locationForCharacter(at:)` 答的是正中间，
  照它画底色要各去掉半份（iOS 27.3 模拟器）。
- iOS 27 起 `UITextView` 遵从视口布局控制器的代理协议，子类可以覆盖那几个方法（ADR-008），但一律要调 super：
  头文件标了 `NS_REQUIRES_SUPER`。
- 中文和西文混排的表格，只有在中文恰为两个西文字宽的等宽字体下才看得出对齐。
- `NSTextTable` 在 iOS 27 开放给了 UIKit，但不要放进编辑器：macOS 的 `NSTextView` 遇到它会退回 TextKit 1，
  `UITextView` 在 iOS 27.3（24C64）模拟器实测同样会退回（2026-12-15：插入 `NSTextTableBlock` 后未访问 `layoutManager`，系统日志报 `switching to TextKit 1 compatibility mode`，`textLayoutManager` 变为 `nil`；真机未验证）。
- `UITextView` 自己记着顶端是哪段文字，文本容器一换宽就问 TextKit 那一段排在哪儿，照着滚过去。容器宽是视图宽减左右 `textContainerInset`，
  两样分两步改、中间没排版，TextKit 会把某一段答成 `y = 0`，以后也一直这么答：是顶端那一段就滚到文首（转屏、开关并排，十次里约四次），
  是末段内容高度就只剩一两百点、滚不动。去掉我们所有代码的原生 `UITextView` 也一样（iOS 27.3 模拟器）。
  带着动画换还多一样：它要等动画完了才去找位置，滚动位置跟着动画滑过几万点，转屏时正文整块空白。
  就算找得对，它也是从文首附近一屏一屏排过去找，停得越深越久：10万字长文停在第1000行，一次要排六十来屏、一百多毫秒，开关并排的动画只剩十几帧。
  所以换宽一口气做完（`EditorViewController.changeColumn`）：不带动画，先滚到顶（它记着的就成了文首，不用找），依次改 `contentInset`、
  `textContainerInset`、文本视图的 `frame`，当场排版，再跳回换之前那一行。字号、行高、行号这些会让整篇重排的，也走它。
  滚到顶以后不能省掉「当场排版」直接跳：位置对，但往回滚几步会跳一下（iOS 27.3 模拟器，差过 163 点）。
  - 文本视图不挂约束，大小只在 `updateReadingInsets` 里换。又挂约束又自己换，`UIViewPropertyAnimator` 的动画里约束算得晚一步，
    会把刚换好的宽度改回旧的，来回抢着换，正文一次往上漂两行（iOS 27.3 模拟器；`UIView.animate`、关键帧、SwiftUI 动画不会）。
    换宽的用例两种动画都要试。
  - 只差 1 点也算换宽：SwiftUI 动画的最后一步常常是 1211 → 1210，漏掉这一步照样回文首。那一栏一样宽、只是左右平移（宽窗口开关边栏），排版也作废了，一样要当场排。
  - 边距和宽度之间不要滚动、不要读位置，排好以后再做；查找结果重新露出来也是滚动。
  - 顶部留白和宽度可能分两轮变：开、关并排预览标签页时，标签条这一轮就出来、收走，宽度的动画下一帧才开始（iOS 27.3 模拟器）。
    光是留白变了正文不动，顶端已经是另一行，接着换宽守的就错了，开关一次漂一行。换标签页的那一刻先记住（`holdTopLine`，`WindowModel.selectedID`）。
  - 停在文末换成更高、更宽的样子，会被底边截住。记着原来那一行（`keptTopLine`，一滚动、一改字、一跳转就作废），换回来才还在文末。
  - 不要在 `updateUIViewController` 或键盘通知里直接改 `textContainerInset`，标 `setNeedsLayout()`，等布局时和宽度一起换。
  - 内容高度塌掉以后，只让末段或视口重新排版、`layoutViewport()` 都救不回来，要让整篇 `invalidateLayout(for: documentRange)` 再排版。
    换宽一口气做完以后没再塌过，`repairCollapsedLayoutIfNeeded` 留着兜底：末段不是首段、坐标却是 0，就这样救（10万字长文上检查约 0.06ms）。
  - 除了救塌陷，不要整篇 `invalidateLayout(for: documentRange)`：TextKit 会把一部分高度记错，以后往上滚到没排过的段落时正文跳一下
    （iOS 27.3 模拟器，固定差一百来点）。文稿在零宽度下载入、上屏时才有真实宽度的，也不用它，照样一口气换宽就行。
  - TextKit 2 的 `UITextView` 不认 `textContainer.widthTracksTextView = false`：设了以后改视图宽度，容器照样按「视图宽度减当前边距」变
    （iOS 27.3 模拟器，设 500pt 后视图缩至 250pt、左右各 20pt 边距，仍被改写为 210pt）。
- 常驻的 `EditorViewController` 换容器时，新旧两个容器会短暂并存，旧容器的 update 晚到会把编辑器抢回去，
  随后旧容器拆除时编辑器被一起摘掉，正文整块空白（深色下全黑；机制是推断，按它改后复现用例通过）。只让最新认领的容器挂编辑器，拆除时交还给剩下的最新容器，
  留白、外观也只听它挂着的那个（`EditorContainerController` 的 `claim(_:)`、`releaseClaim()`、`configure`）。这个问题浅色、接硬件键盘时复现不出来，要用深色加软键盘试。
  转屏、拉窄拉宽、进出并排都不换容器（外壳只有一棵视图树），会换的只有离开一篇文稿又马上回来（旧的那一页还在淡出），以及系统哪天把分栏整棵重建。
- 程序滚动前，目标段落不在视口里的，先用 `textViewportLayoutController.relocateViewport(to:)` 把视口挪过去，滚到它**返回**的位置，当场排版，
  再问那一段排在哪儿，对到不再动为止（`EditorViewController.align`，大纲跳转、对回行号、查找跳到远处都走它）。没排过版的段落位置是估的，换过宽度以后差得离谱：
  10万字长文第788行估在离顶104点处，照着滚就落在文首。挪完、还没排的时候，段落自己报的位置也还是旧的，照它滚会差十几行、上百行（iOS 27.3 模拟器）。
  没排过的视口是空的，这时读到的行号是要去的那一行，不是真停着的那一行：用例读行号之前先让视口重排一次
  （`textViewportLayoutControllerReceivedSetNeedsLayout(_:)`，见 `EditorPlaceTests`），不然停错了也看不出来。
- `firstRect(for:)`、`caretRect(for:)`对没排过版的段落答的也是估的，不报错。先看这个位置在不在`textViewportLayoutController.viewportRange`里，不在的先走`align`再量
  （`FindModule.reveal`）。以前查找照`firstRect`滚一次就完，108万字里差几百行到一千多行。系统给匹配处罩的黄色气泡也是照估的坐标先摆上去的，正文排好以后它自己跟过来，不用管。
- 查找的黄色气泡能单独用：`UITextView`遵循`UITextSearching`，调`decorate(foundTextRange:document:usingStyle:)`、样式给`.highlighted`就弹一下，
  没有查找会话时约半秒后自己淡掉，不压暗正文，滚动、改字、换宽都不会再冒出来（iOS 27.3 模拟器）。它会顺手把那几个字选中，接着打字就覆盖掉了，调完当场把`selectedRanges`放回去，气泡不受影响
  （`FindModule.flash`）。气泡在哪个视图里问不到，用例只能看画面上有没有那种黄（`UIView.highlightedPoints`）。
- 往上滚到没排过的段落，高度从估的变成真的，下面各段的坐标跟着变。`UITextView` 自己会补一次滚动位置，补完清空视口、从头再排一遍，同一段又落到别处，正文就突然跳一下，
  顶栏也会被当成在滚而收起。栏越窄、屏幕越矮越容易碰到：手机横屏并排里从大纲跳到远处再往上滚，40 次有 14 次（10万字长文，iOS 27.3 模拟器）。
  `ScrollAnchorModule` 守着：视口一排完，看着的那一段挪了多少，滚动位置就补多少（`MarkdownCore.ScrollAnchor`）。抢在 `UITextView` 前面补，它看到已经对了就不动，也不清空视口。
  - 两轮之间内容总高变过，说明它已经补过了（按回车时就这样），这一轮不能再补，否则补重。
  - 补的次数按每轮运行循环设上限。只数接连补了几次不够：和 `UITextView` 来回改时中间会隔着没动的一轮，会一直卡在布局里（iOS 27.3 模拟器卡死过）。
  - 直接给 `contentOffset` 赋值，惯性接着走；`setContentOffset(_:animated: false)` 会让它停住。
  - 停到远处以后先往上多露一截、让它提前排好，治不了：露半屏还会跳，露到 600 点跳得更多。
  - 量跳没跳要比画面（`EditorPlaceTests.Picture`），不听 TextKit 报的坐标：没排过的那一片，报的和画出来的不是一回事。
- 不要在改字的同一刻滚。光标贴着下沿打字、回车，系统自己就会边改边滚，这时TextKit正在重新估前面没排过的段落有多高，内容总高来回差几千到十几万点，
  `UITextView`照着估错的坐标放滚动位置，画出来的是几百段以外的文字，有时自己回得来，有时就停在那儿。十万字的编辑区里打24个字要跑四五次，
  原生`UITextView`在百万字里也会（iOS 27.3模拟器）；带动画更容易碰到。只改字不滚、只滚不改字都稳。
  所以`CaretModule`把两件事错开：改字时系统要滚，先不滚，记下改的那一段原来画在屏幕上多高（`ScrollAnchorModule.drawn`）；这次改动排完，
  把那一段放回原来的高度，光标要被盖住了才往上让，不带动画。改字那一刻光标报的坐标也可能是估错的，不能拿它当基准；放回去以后一排版又会变，要对到不动为止。
- 停在哪儿一律按源码行号记（顶端是哪一段，加上这一段走过了几分之几），不按离文首的点数。点数要知道前面每一段多高才换得回是哪一行，没排过版的都是估的：
  10万字长文存点数，重开以后宽度没变也偏几百行（iOS 27.3 模拟器，中位 455 行）。存盘存的也是行号（`SavedViewportSnapshot`）。
  开着的时候原件在别处改过、另一个窗口改了字，手里有新旧两份正文，顶端那一行和光标都跟着原来的文字走（`MarkdownCore.PlaceFollower`）；
  关着的时候在别处改过的，没有旧正文可比，还停在存下的那一行。
- 问编辑器停在第几行用 `EditorViewController.place`，不直接读 `currentTopLine`。不在屏幕上的编辑器（刚载入、切到了别的标签页）改了字号也不重排，
  上屏前后系统自己还会挪滚动位置，读出来是乱的。这时停在哪儿只认 `pendingPlace`，正文改了、要跳到哪里也都写进它，上屏以后再去。
- 从只看预览变成并排时，编辑区照着预览此刻停的那一行对过去，隔一轮布局再对一次（`DocumentTabView` 的 `alignEditorToPreview`）。
- 预览网页不重建，换了宽度 WebKit 也不会自己留在原来那一段。网页自己守着：平时记着顶上是哪一行，正文那一栏一变宽变窄就滚回去
  （`Web/Preview/src/preview.js` 的 `followWidth`）。窗口换尺寸、换留白时要当场滚，不能只等 `ResizeObserver`：
  换宽那一帧系统自己也会挪一下滚动位置，机器忙时那次 `scroll` 先报上来，会被记成人滚到的地方（iOS 27.3 模拟器）。
  要看正文那一栏的宽度，不看窗口的、不算留白：iPad 开关边栏时网页一样宽，变的是左边的留白，窗口够宽时正文只是平移。
  只看预览时编辑区藏在下面，停在它自己那一行，它报的位置不能带着预览走（`DocumentSession` 的 `isSideBySide`）。
