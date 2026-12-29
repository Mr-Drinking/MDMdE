# 已知的坑 · 键盘

[返回目录](../pitfalls.md)

- 接着实体键盘时，系统把键盘「最小化」，屏幕上只剩输入附件（格式条），**键盘位置通知靠不住**。iOS 27.2模拟器上`keyboardWillShow`、`WillChangeFrame`、`DidHide`都没有；
  iOS 27.3模拟器上，格式条第一次出来时有`DidChangeFrame`、`DidShow`（晚半秒，高度报0），再出来就常常一条都没有，收起时倒是都有。真接着实体键盘的真机**未验证**。
  要知道接没接键盘用 `GCKeyboard.coalesced`（App 刚启动时可能还没发现键盘，开始编辑时再查一次）；要等格式条退下，看它的 `didMoveToWindow`（`FormatBarModule`、`WorkspaceShell`）。
  模拟器出软键盘还是只出格式条，记在它自己的偏好里，跑测试、重装都不变：
  `xcrun simctl spawn <UDID> defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool NO`就一直出软键盘；`YES`时它当成接着实体键盘，就只出格式条。
- iPad 接着实体键盘时，屏幕底下还有系统的快捷栏（撤销、重做、B、I、U、听写……），输入附件叠在它上面；它出来、收走，格式条就跟着上下动。
  把 `inputAssistantItem` 的两组按钮都清空，它才整条收走（`FormatBarModule.setSystemShortcuts`），听写、显示键盘这两个入口也跟着没了。
  编辑到一半接上、拔掉键盘，要 `reloadInputViews()` 才换，组着字时不能调。用屏幕键盘时它是键盘的最上面一排，清空了只剩一条空的，所以拔掉键盘要放回去。
  - 模拟器里 `GCKeyboard.coalesced` 看不到真实的情形，各台还不一样：有的刚启动时有、半秒后又没了，有的一直有。用例自己给接没接键盘（`EditorInteractionTests.testHardwareKeyboardLeavesOnlyOurBar`、
    `PageChromeTests.testTheAddressFieldTakesOverTheKeyboardWhileEditing`），照它的值跳过一段的话，在有的模拟器上就一直没测到。
  - Firefox 在 iPadOS 26 上有过自定义输入附件加实体键盘的闪退，只在真机上出现（[它的问题单](https://github.com/mozilla-mobile/firefox-ios/issues/35991)）。我们会不会**未验证**。
- `UIViewRepresentable`退场时又回来，SwiftUI接着用同一个视图和协调器，不新建。地址栏退出后约0.7秒内再点开就是这样（iOS 27.3模拟器，动画本身只有0.34秒）：
  协调器里「要过键盘了」那个标记还在，搜索页出来了，键盘不出来，路径也不全选。这类「只做一次」的标记要在退出时清掉，不能指望换了新的（`AutoSelectTextField`）。
  - 底栏收完那一刻，系统会把键盘还给收的时候拿着它的输入框。那时它要是正在淡出、关着交互（外面那层`.allowsHitTesting(false)`），拿不了，系统就记着，
    等再点开、交互一恢复（`isUserInteractionEnabled`改回`true`）马上给，不等我们开口。碰得到的情形见[已知问题](../known-issues.md)。
- 光标由系统自己让到键盘上面：点按、打字（组字、上屏、换行都算）、收到`keyboardDidShow`、`keyboardDidChangeFrame`时，`UITextView`会调`scrollRectToVisible`把光标露出来，露着就不动。
  看得见的范围它只认`bounds`减`contentInset`。键盘盖住的那一截算在`textContainerInset`里，它就当成看得见，点靠下的一行、接着打字都躲在键盘后面。
  所以盖住多高写进`contentInset.bottom`，文末其余的空留在`textContainerInset.bottom`（`EditorViewController.updateBottomInset`）。单独的编辑器测不出来，
  用例是`DocumentTabTests.testTheLineBeingWrittenStaysAboveTheKeyboard`（以下几条都是iOS 27.3模拟器）。
  - 只剩格式条时没有通知，就没人让：格式条出来盖住光标，要打了字才露出来。`CaretModule.formatBarDidCover`照系统的做法替它让一次；软键盘不要也这样让，和系统的凑在一起会分两截滚。
  - 换了更高的键盘（比如切到表情），系统也会让一次，手刚滚走的会被带回来。这是系统的规则，不另外拦。
- `UITextView`还记着上次设滚动位置时在不在最底。在最底的，内容高度一变就钉到新的最底：停在文末，点屏幕中间一行，键盘一出来整页被推上去三百来点。
  光改`contentInset`，它不会重新记。加了`contentInset.bottom`以后，把`contentOffset`原样再赋一次，它才知道已经不在最底，然后再改`textContainerInset`。
- 在文末敲回车，光标停在最后的空行上时，系统要露出来的是它连同上一行、底下整块`textContainerInset.bottom`，有一百来点。手机横屏开着软键盘，
  顶栏和格式条之间只有48点（iPhone 17e），放不下，`scrollRectToVisible`就这次对上沿、下次对下沿，打一个字跳一下，正在写的那一行时有时无。
  放不下时由`CaretModule.handlesScroll`自己滚：先不管底下的留白，只露光标；连光标都放不下（字号很大），就贴着格式条露下沿。
- 选中了文字，键盘通知一来，系统要把整块选区露出来；比看得见的地方还高，就跳到选区开头。拖着选择柄往下选好几屏，松手时候选栏一变、通知一发，页面当场跳回去。
  键盘盖住的算进`contentInset`以后，拖到格式条上沿系统才会边拖边滚，这才碰得到。放不下的由`CaretModule.handlesScroll`拦掉，不滚。
- 横屏手机打字时顶栏固定收成小胶囊，`contentInset.top`也要跟着减掉标签条那一截（`WorkspaceShell.pageTopInset`）。照展开的高度留着，开着两个以上标签页时，
  顶栏和格式条之间按留白算只剩14点（iPhone 17e），13 mini更矮，点看得见的行也被系统当成盖住了，挪下来压住半截。滚动收起的顶栏不减：它随时会展开，减了正文跟着跳。
  - 横屏手机打字时长按正文，页面会慢慢往上滚：手指离上沿三四十点以内，系统就当成要往上拖选，而整块正文也就这么高。是系统的规则，没有拦。
- 转屏的同时编辑器换了容器，`keyboardWillChangeFrame` 有时只报格式条那 60pt，主键盘那一块只在 `keyboardDidChangeFrame` 里出现一次，随后又被只报格式条的通知盖掉
  （iOS 27.2 模拟器，软键盘；不换容器时报不报得全**未验证**）；按通知算遮挡，转屏后文末会压在键盘下面。
  遮挡高度按窗口根视图的 `keyboardLayoutGuide` 算，换算到编辑器里（`EditorViewController.keyboardOverlapHeight`）；只读这个值的话，格式条单独变高时没有布局回调，
  要放一块钉在它上沿的隐藏零尺寸视图，让它触发 `viewDidLayoutSubviews`（`keyboardGuideTracker`，每次上屏重新钉）。
- 页面里的视图不要问自己的`keyboardLayoutGuide`。页面外面套着整页右滑、标签页总览的裁剪框，不裁的时候是从（-5000，-5000）起的大矩形，在UIKit里是`bounds`原点不为零的普通视图。
  布局指南和约束不认普通视图的`bounds`原点，每套一层错开5000点，键盘一直读成在屏幕外：文末滚不到键盘上面，查找到的字躲在键盘后面（0.4.0（47），iOS 27.3模拟器）。
  滚动视图的`contentOffset`、`UIView.convert`没有这个问题。单独把编辑器放进窗口测不出来，要挂上整个外壳（`DocumentTabTests.testTextMakesWayForTheKeyboardInsideTheShell`）。
- 开着系统查找时，布局指南自己也会少算：按「搜索」收起软键盘、查找栏落到底部以后再叫出软键盘，少一截底部安全区（竖屏34点，横屏20点）；从查找与替换换成只有查找，少四十来点。
  每一层视图的指南一起错，`keyboardWillChangeFrame`报的是对的（iOS 27.3模拟器）。接着实体键盘时又可能没有通知，所以`FindModule`两个都看，取盖得多的。
- 带着上次的词重新打开查找，系统先调`scrollRangeToVisible`，后回调会话开始，键盘和查找栏最后才出来。会话开始时把记下的匹配清掉，就没人再给它让位了；只在结束时清。
- 手机横屏开着软键盘，两行的查找栏（查找与替换）和顶栏之间只剩两点高（iPhone 17e），匹配处只能贴着查找栏上沿、压进顶栏的留白里。
  所以横屏手机打开时只开「查找」一行，腾出四十来点（`FindModule.present`，用系统的`presentFindNavigator(showingReplace:)`）；要替换从系统的放大镜菜单里切。
  竖屏开着两行转成横屏，还是两行。iPad上查找和替换本来就排在同一行。
- 界面测试里，iPad 软键盘弹起后系统提示框上移，无障碍信息里提示框内的按钮、输入框位置却还是旧的。此后点提示框里的按钮，或再往输入框里输入，XCTest 可能按旧位置点到提示框本体，判成「被提示框挡住」，由默认的打断处理点「取消」（iOS 27.3 模拟器，点按钮连续复现）。等位置稳定没用，读到的位置本身就是旧的。名字和回车用一次 `typeText` 输完，在键盘弹起前提交（`MDMdERegressionTests.testRenameRightAfterCreateKeepsLatestText`）。
- 界面测试里，iPad键盘快捷栏的「撤销」不总在：选中文字时换成剪切、拷贝、粘贴，接着实体键盘时整条缩小、没有撤销。
  一台设备第一次点它，系统还会在键盘上盖一张三指撤销的教学卡片，点完几页「继续」才收起，这期间键盘上的按钮都点不到（iOS 27.3模拟器）。
  看过没有记在`com.apple.keyboard.preferences`的`KeyboardDidShowProductivityTutorial`，删掉就会再弹一次。
- 格式条在iPad上用`isHidden`藏起来的「撤销」「重做」「隐藏键盘」，XCTest的界面树里仍然查得到。按名字找会找到两个，
  取第一个正好是藏起来的那个。用`MDMdEUITestSupport.hittableButton`取点得到的。
- 系统查找框的输入框在系统自己的 `UITextEffectsWindow` 里，它也在 `windowScene.windows` 里，排在最后。只对主窗口 `endEditing(true)` 收不掉它；
  按 `windows` 的次序先收主窗口、再收它，焦点又落回正文，键盘还在。倒过来收，效果和 `sendAction(resignFirstResponder, to: nil)` 一样（iOS 27.3 模拟器）。
  `sendAction` 的 `to: nil` 不分窗口，慢的操作做完再收键盘，会收到用户正在打字的弹窗、另一个窗口上，所以用倒过来收的写法（`WindowModel.dismissKeyboard`；两个窗口并排没有量过）。
- 模型测试里弹过键盘的，等 `keyboardDidHide` 以后再关窗口。收到一半就关，同一个进程里后开的窗口，页面底下一直少 34 点（底部安全区那么高，
  iOS 27.3 模拟器），总览的画面拍不成，后面的用例都「等不到：开窗」，单独跑又能过。
- 屏幕底部有主屏指示条（如iPhone的34pt、iPad的20pt）时，全屏内容视图如果只写`.ignoresSafeArea(.container)`，或把`.ignoresSafeArea(.container)`与`.ignoresSafeArea(.keyboard, edges: .bottom)`分两次写，键盘弹起期间系统仍会让底部退缩一个安全区的高度，直到`keyboardDidHide`才恢复；收键盘时底端文字会被齐齐截断约0.25秒（iOS 27.3模拟器实测，起始页、编辑区、预览网页、并排双栏都复现，真机**未验证**）。必须合并在同一次调用里写成`.ignoresSafeArea([.container, .keyboard])`（保留左右安全区时加`edges: [.top, .bottom]`）（`DocumentTabView`、`WorkspaceShell`、`StartPageView`）。
- 同一个键连同修饰键登记了两条`UIKeyCommand`，系统只认排在前面的那条：它的`canPerformAction`答不归自己，后面那条也轮不到（iOS 27.3）。
  两个模块都要的键只登记一条，按下时再分（Shift+Tab，`EditorTextView.stepOutOfList`）。
- 有条件才用的键也一直登记着，归不归自己到按下时由`canPerformAction`答。临时才放进`keyCommands`的，系统还记着上一次问到的，
  马上按就没认出来：候选列表刚弹出来按下键，插入点跑到了下一行（iOS 27.3模拟器，`LinkCompletionModule.keyCommands`）。
- 实体键盘开着拼音，`docs/ro.md#a`这样的整串都不上屏，`/`、`.`、`#`也在里面。音节之间垫着细空格（U+2006）：打`docs/`，先来的是`do c s/`，
  过一会儿才是理好的`docs/`；接着打的头一个字母前面也先垫一个。拿没上屏的字去认路径，要先去掉，不然找的是一个没有的文件夹；
  也不能直接`unmarkText`，细空格会留在正文里（iOS 27.3模拟器，`LinkCompletion.place(in:composing:allowsSpaces:)`）。
- 英文键盘的灰字预测也是`markedTextRange`，停下来不打字也会自己冒出来，在插入点后面。判断是不是正在组字，不能只看它是不是空的，要看插入点前面有没有标记着的字
  （`EditorTextView.composedRange`），不然一冒灰字，整条格式栏就变灰。替用户改字以前先把它清掉（`discardPrediction`），不清会留在正文里（iOS 27.3模拟器）。
  日文变换时选中的可能是开头一段，要看到选区末尾，不能只看选区开头（没用真的日文键盘试过，**未验证**）。
- 系统的弹出框自己也躲键盘，连格式条一起算，要离16点。不带箭头、自己算位置的，离得比这近就会被它往上挪，压住正在写的那一行
  （iOS 27.3模拟器，`EditorViewController.completionSurroundings`）。iPad上只剩格式条、底下还叠着系统的快捷栏时，它躲得更远，多44点，弹出途中还会变。
  所以弹出来以后要读它真的摆在哪（`frameOfPresentedViewInContainerView`，`present`刚调完时还是零，要到过渡协调器里读），压住了就照它留的再摆一次（`LinkCompletionModule.arrange`）。
- 进程里头一次弹键盘，主线程要卡0.8到0.9秒，空白窗口里放一个`UITextView`也这样，之后再弹只要几十毫秒（iOS 27.3的iPhone、iPad模拟器，调试构建；真机**未验证**）。点进编辑区时起的动画会跟着晚。
  用例里别拿「一秒以内」去等点进编辑区以后的事，量到的是系统的键盘；要查是不是当场做的，看状态当场变没变（`testTypingTakesThePictureAway`）。
