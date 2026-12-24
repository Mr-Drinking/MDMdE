# 已知的坑 · 键盘

[返回目录](../pitfalls.md)

- 接着实体键盘时，iOS 27.2 把键盘「最小化」，屏幕上只剩输入附件（格式条），系统**不发任何键盘位置通知**（`keyboardWillShow`、`WillChangeFrame`、`DidHide` 都没有）。
  要知道接没接键盘用 `GCKeyboard.coalesced`（App 刚启动时可能还没发现键盘，开始编辑时再查一次；2026-12-15 iOS 27.3 无头模拟器复测仍符合，但因弹出了软键盘，最小化实体键盘不发通知未在 27.3 复测）；要等格式条退下，看它的 `didMoveToWindow`（`FormatBarModule`、`WorkspaceShell`）。
  模拟器默认接着实体键盘，测屏幕键盘要先在 Device Hub 打开软键盘。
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
