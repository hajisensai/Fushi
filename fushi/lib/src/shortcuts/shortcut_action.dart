/// 声明顺序**就是**快捷键设置页的卡片顺序（页面直接遍历 `values`，不另存一份
/// 显示顺序表）：跨页面通用（global / universal / globalExternal）→ 各页面
/// （home / reader / audiobook / manga / video / webBrowser / music / srsReview）→ 输入设备
/// （gamepad 焦点导航、controllerLookup 手柄查词模式）→ 查词弹窗。
/// 没有任何地方按 index 持久化或解析 scope，调整顺序只影响显示。
enum ShortcutScope {
  global,

  // 「返回上一级」这一件事的唯一归属地（用户拍板：Esc 一键从任何界面退一层，
  // 且退书 / 退漫画 / 退视频只能有**一个**配置项）。
  //
  // 为什么是独立 scope 而不是塞进 global：媒体页（reader/manga/video）都只解析
  // 自己那一组 co-active scope，若把「返回」留在 global 就得让它们连 home 组一起
  // 解析——那会把 home+global+reader+audiobook 串成一个巨大的 co-active 组，
  // reader 的 Ctrl+F（readerOpenNavigation）与 home 的 Ctrl+F（homeFocusSearch）
  // 这类**本就永不同时激活**的键会被冲突检测误判成撞键。universal 自成一组，由
  // 每个表面在**自己 scope 未命中之后**兜底解析，故：
  //   · 页面专属键永远优先（阅读器内手柄 B 仍是 audiobookPrevSentence 上一句，
  //     不被「返回」夺舍——这是 TODO-700 T1/T2 的既有约束，不得回归）；
  //   · 页面没占用的键才落到「返回上一级」。
  // ⚠️ 代价说明：正因为它是兜底，页面 scope 绑了同一个键就会**静默遮蔽**它，而
  // 冲突检测（只扫 co-active 组）看不见。守卫 `universal_back_test` 因此对着默认
  // 表核一遍「universal 的默认键不得被任何页面 scope 的默认键遮蔽」，B 在 reader
  // 组是唯一登记在案的有意例外。
  universal,

  // TODO-1066：桌面「app 外全局查词」的系统级触发热键作用域。此 scope 的动作
  // **不经 resolveKeyboard / 页面派发**，而是由 GlobalLookupController 直接读其
  // 绑定注册到操作系统级 hotkey_manager（默认 Ctrl+Alt+D）。它跨页面常驻、不与
  // 任何应用内页面的键盘绑定竞争，故自成独立 co-active 组，冲突检测只扫自己，
  // 绝不与 global/home 等页面 scope 互相牵连。仅桌面（Windows）有意义。
  globalExternal,

  home,
  reader,
  audiobook,
  // 漫画阅读器（mokuro 页图 + OCR 文本层）。与 reader 分开是因为动作集不同：漫画
  // 没有章节/振假名/有声书，翻页是整页跨页步进而非文字流分页，且左右键要按跨页
  // 方向（日漫默认 rtl）校正。
  manga,
  video,
  // app 内浏览器（多标签页 WebView 外壳）。与 video / manga 同理是独立界面：页面只
  // 解析自己这一组绑定，未命中再兜底 universal（Esc 返回）。动作集是桌面浏览器的
  // 肌肉记忆（新建 / 关闭标签页、地址栏、页内查找、缩放…），与任何其它页面都不
  // 同时激活，故自成 co-active 组。
  webBrowser,
  // 音乐播放（播放 / 上下曲 / ±5 s）。曲库页与播放页（歌词页）都解析，与视频 / 阅读器
  // 不同时激活。
  music,
  // 音乐全屏播放页 / 歌词页**独有**的键（拍板台 vo1KPp0_Rh：裸 ←/→ ±5 秒，与视频页
  // 习惯一致）。曲库页的裸方向键是网格焦点移动，不能被播放控制夺走，所以这组绑定单独
  // 成 scope、只在播放页解析：播放页先解析本 scope、未命中再解析 [music]；曲库页只解析
  // [music]。两者在播放页同时激活，故与 music 同一 co-active 组。
  musicPlayer,
  // SRS 复习页（翻面 / 四个评分 / 重播音频 / 撤销 / 卡面缩放，反馈 itlb0djDq6 要求可改键）。
  // 复习页只解析自己这一组绑定，未命中的键（Esc / Alt+← / 手柄 B）冒泡到根上由
  // universal 的「返回上一级」兜底，故自成 co-active 组。
  srsReview,
  // 「焦点导航」：上 / 下 / 左 / 右移焦 + 确认（反馈 bjPjRHsaUy，所有者拍板）。
  // 设置页里显示为「焦点导航」分组；枚举名 `gamepad` 与动作名 `dpad*` 是**冻结**
  // 的历史名（操作目录 / MCP 的 `keys` 路由按 `scope.name` / `action.name` 收发，
  // 持久化按 `dpad_*` key），不追改。
  //
  // 来历：TODO-700 T6 让 dpad 四向成为「可绑触发键」，落在本作用域；摇杆固定做方向
  // 焦点移动、永不经注册表。2026-11 起本作用域开放**键盘**通道：方向键移焦从
  // `global_navigation.dart` 的硬编码收进注册表，用户可给焦点移动加 WASD /
  // Shift+方向键之类的备选键，在左右键被句子导航占用的媒体页里也能把焦点移到按钮上。
  //
  // 与页面的优先级：本作用域自成 co-active 组，与 universal 一样是**兜底**——页面
  // scope（阅读器 / 有声书 / 视频…）先解析，页面没占用的键才落到焦点导航。所以
  // 默认的裸方向键在媒体页仍是翻页 / seek / 句子导航（行为不变），用户要在这些页面
  // 移焦就给焦点导航绑一个页面没占用的键。
  gamepad,

  // 手柄查词模式（`ControllerLookupMode`，2026-11-22 手柄查词统一，见
  // docs/specs/2026-11-22-gamepad-lookup-unification-design.md）：模式激活期间
  // 十字键挪光标、右摇杆左右调选区右端、X/Y 制卡/发音……全部按本 scope 解析，
  // 可在设置里改键。**只在模式激活时解析**（模式在页面派发之前截键），模式关着时
  // 这些键照常归页面，所以它不与任何页面 scope 同时解析，自成 co-active 组。
  // 进入模式的键（按住 L1 / Select）不在这里：由偏好 `controller_lookup_style` 决定。
  controllerLookup,

  // 查词弹窗内部的导航动作（Yomitan 式「上/下一个词条」）。这些动作**不经
  // resolveKeyboard / 页面派发**：弹窗内容是 WebView，输入事件先到 WebView 的
  // JS，故绑定由 popup_settings_injection 注入给 popup.js，命中即调
  // fushiFocusDictionaryEntryMove。它跨所有弹窗宿主（阅读器 / 视频 / 首页词典 /
  // 桌面全局查词窗）常驻，与任何页面 scope 都不竞争，故自成独立 co-active 组。
  dictionaryPopup;

  // Scopes that are resolved together on the same page. The reader page
  // resolves reader + audiobook bindings; the home page resolves home + global.
  // Because the page tries these scopes in sequence, a single physical key can
  // only ever trigger one of them, so a binding shared across a co-active group
  // is a real conflict (the later scope silently never fires). Conflict
  // detection must therefore scan the whole group, not just one scope. This is
  // the single source of truth both the pages and the registry rely on.
  /// ⚠️ [universal]（「返回上一级」）**刻意不进任何组**，它与页面 scope 的关系不是
  /// 「同时解析、谁先声明谁赢」，而是「页面全都没中才轮到」——单向遮蔽，且这个方向
  /// 上有一个**有意**的既存例外：书内手柄 B 归有声书「上一句」，返回键在阅读器被它
  /// 吃掉正是 TODO-700 约束2/4 要的效果。把 universal 并进各组会让默认表自带一条
  /// 需要开例外的「冲突」，反而侵蚀这套冲突检测的可信度。
  ///
  /// 代价（已知限制，不要以为它被覆盖了）：用户在设置页把 Esc 之类的返回键绑给某个
  /// 页面动作时，**不会**收到冲突提示，绑完那个页面就退不出去（改回来即可恢复）。
  /// 默认表这一侧由 `universal_back_test` 的静态守卫逐平台钉死：任何页面 scope 的
  /// 默认键盘绑定都不得与 globalBack 撞键，手柄侧只放行登记在案的 B。
  List<ShortcutScope> get coactiveScopes {
    switch (this) {
      case reader:
      case audiobook:
        return const <ShortcutScope>[reader, audiobook];
      case home:
      case global:
        return const <ShortcutScope>[home, global];
      // The video player page is a standalone surface: it resolves only its own
      // bindings, so the video scope is its own co-active group. Conflict
      // detection therefore scans just video.
      case video:
        return const <ShortcutScope>[video];
      // 漫画阅读器同样是独立界面：只解析自己的绑定，故自成 co-active 组，
      // 冲突检测只扫 manga（与 video 同理）。
      case manga:
        return const <ShortcutScope>[manga];
      // app 内浏览器同样是独立界面：只解析自己的绑定，自成 co-active 组，冲突检测
      // 只扫 webBrowser（与 video / manga 同理）。
      case webBrowser:
        return const <ShortcutScope>[webBrowser];
      // 音乐：播放页（歌词页）先解析 musicPlayer、再解析 music，曲库页只解析 music
      // （见 music_shortcuts.dart 的 MusicShortcutSurface）。两者在播放页同时激活，
      // 冲突检测要扫整组；与 video / manga 等其它页面不同时激活。
      case music:
      case musicPlayer:
        return const <ShortcutScope>[musicPlayer, music];
      // SRS 复习页只解析自己的绑定（与 music / video 同理），自成 co-active 组。
      case srsReview:
        return const <ShortcutScope>[srsReview];
      // gamepad（dpad 四向）是独立 co-active 组：dpad 绑定永不与 reader/home 的
      // 按钮跨组冲突，冲突检测只扫 gamepad 自身。
      case gamepad:
        return const <ShortcutScope>[gamepad];
      // 手柄查词模式只在模式激活时、由 `ControllerLookupMode` 单独解析（它在页面
      // 派发之前截键），与任何页面 scope 都不在同一次解析里，自成 co-active 组。
      case controllerLookup:
        return const <ShortcutScope>[controllerLookup];
      // globalExternal（系统级 app 外查词）是独立 co-active 组：**运行时解析**永不与
      // 任何应用内 scope 牵连（`resolveMouse` / `reverse_binding_index` 都按这里扫）。
      //
      // ⚠ 但「冲突检测只扫自己」这句自 TODO-1066 起已不再成立：键盘那条走 win32
      // `RegisterHotKey`（OS 级），手柄那条在 `GamepadService` 里排在页面 Actions
      // **之前**——两者在 app 内都会抢走页面的那个键。所以手柄冲突检测额外扫这一组，
      // 见 `FushiShortcutRegistry.hasGamepadConflict`；那里只改检测、不动本表，因为
      // 本表同时喂运行时解析。
      case globalExternal:
        return const <ShortcutScope>[globalExternal];
      // universal（「返回上一级」）是独立 co-active 组：它由每个表面在自身 scope
      // 未命中后兜底解析，与任何页面 scope 都不在同一次解析里竞争，故冲突检测只
      // 扫自己。跨组遮蔽由 `universal_back_test` 的默认表守卫兜住（见枚举注释）。
      case universal:
        return const <ShortcutScope>[universal];
      // dictionaryPopup（查词弹窗内导航）同理是独立 co-active 组：它的绑定由弹窗
      // WebView 的 JS 消费，永不与任何页面 scope 的键位竞争，冲突检测只扫自己。
      case dictionaryPopup:
        return const <ShortcutScope>[dictionaryPopup];
    }
  }

  /// 本 scope 真正会被消费的输入通道。设置页的编辑对话框据此渲染章节——绑了不会
  /// 生效的通道根本不给入口，杜绝「设置里能配、按了没反应」的死项。
  ///
  /// ⚠️ 这里开一个通道，就等于对用户承诺该通道真的能用，因此**必须同时存在该通道
  /// 的解析入口**（`resolveKeyboard/resolveGamepad/resolveMouse(scope: 本 scope)`，
  /// 或按 action 取 `bindingsFor(...).<通道>Bindings`）。守卫
  /// `shortcut_channel_wiring_guard_test` 会对着源码核这件事：新开一个没有解析入口
  /// 的通道即红。它与 `shortcut_action_wiring_guard` 互补——后者只看「action 符号
  /// 有没有出现过」，抓不到「同一个 action 的键盘接了、手柄没接」这种半接线。
  ///
  /// 每个 scope 只列**真的存在解析入口**的通道，没有「多数 scope 三通道全通」这种
  /// 省事写法——那正是 7 条死通道的来源（见各 case 注释）。
  ///
  /// mouse 通道现在有**两条**运行时输入源，开通道前先认准自己属于哪一条：
  ///   · **Flutter 侧**（BUG-1995 建起、本轮推广）：`Listener.onPointerDown` →
  ///     `resolveMouseBindingAction` → 与键盘同一个执行体。页面各挂一层只解析自己的
  ///     scope，`universal` / `global` 由 app 根的 `wrapWithGlobalNavigation` 统一兜底
  ///     （指针没有冒泡，两层互斥靠 `MouseBindingDispatch` 的认领，见该文件）。
  ///   · **WebView 的 DOM `mousedown`**：阅读器 `onPointerSeek` / 歌词
  ///     `onLyricsPointerSeek` → `resolveMouse`。原生 WebView 会吃掉指针，Flutter 的
  ///     [Listener] 在那片区域收不到事件，故 WebView 宿主必须走这条。
  ///
  /// 两条都不通的 scope 才不开 mouse（dpad 四向、OS 级全局热键，见各自 case）。
  Set<ShortcutChannel> get channels {
    switch (this) {
      // 阅读器与有声书是 WebView 宿主：键盘/手柄走页面派发，鼠标侧键经 WebView 的
      // DOM mousedown → `resolveMouse`（webview.part.dart / pointer_seek.dart）。
      case reader:
      case audiobook:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // 首页 / 全局：三通道齐全。
      //   · 键盘/手柄：home_page 的 resolveKeyboard/resolveGamepad + global_navigation
      //     + 各页 GamepadButtonIntent；
      //   · 鼠标：home 由 home_page 的 `_handleHomePointerDown` 解析（只解析 home
      //     自己的 scope），global 由 app 根 `_handleGlobalPointerDown` 兜底解析并执行
      //     （全屏切换 / 整页滚动，与手柄 LB/RB 同一条 PageScrollRegistry 路径）。
      //
      // 这两个通道此前是关着的，注释写「纯 Flutter 表面没有 PointerDownEvent →
      // MouseBinding 的管线」——那条管线现在真的建起来了（先 BUG-1995 在视频页，本轮
      // 推广到首页与 app 根），故销账重开。开着而没有派发点正是本文件反复警告的
      // 「设置里能配、按了没反应」，守卫 `shortcut_channel_wiring_guard_test` 盯着。
      case home:
      case global:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // 视频页：BUG-1995。用户报「关闭词典快捷键小说鼠标侧键可以，视频不行」——根因是
      // 这里没开 mouse 通道，导致**设置页不给「添加鼠标按键」入口，用户压根绑不上**。
      //
      // ⚠️ 注意通道开关的真实作用域：它只管**设置页的录入入口**。已经存在的鼠标绑定
      // 一直是可派发的——词典弹窗表面那条路（`dictionaryPopupInputSpecFor` →
      // `resolveDictionaryPopupInputToken`）读 `bindingsFor` / `resolveMouse`，
      // **不查本 getter**。所以「通道关着」≠「该 scope 的鼠标绑定不生效」，别再据此
      // 推出「这些绑定是死的、可以清掉」（那条 v10→v11 迁移正是这么错的，已撤销）。
      //
      // 配套建出的 Flutter 侧派发管线（`video_fushi_page.dart` 的
      // `_handleVideoPointerDown`）只覆盖**浮层不可见**的表面：浮层可见时根 Overlay 的
      // barrier 会吃掉指针事件，那半边由弹窗表面自己回传，见该方法的文档。
      case video:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // universal（「返回上一级」）：三通道齐全。
      //   · 键盘/手柄：每个表面在自身 scope 未命中后按
      //     `resolveKeyboard/resolveGamepad(scope: universal)` 兜底（reader caret.part /
      //     manga page / video page / global_navigation 四处）；
      //   · 鼠标：app 根 `_handleGlobalPointerDown` 的兜底阶梯首段就是 universal，落地
      //     到与键盘同一个 `Navigator.maybePop()`。页面层刻意**不**各自解析它——鼠标
      //     没有冒泡，各页再解析一遍就会与根兜底对同一次按下各派发一次（一键退两级）。
      //
      // 「返回上一级」绑鼠标侧键是本通道最常见的用法（用户复诉的正是它），此前只有
      // 词典弹窗表面那条路能用，正文上按无反应。现在全表面统一。
      case universal:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // 焦点导航（枚举名 gamepad 冻结）：键盘 + 手柄。
      //   · 手柄：GamepadService._dispatchButton 在页面 Actions / 弹窗 / 滚页兜底都
      //     没消费后 `resolveGamepad(scope: gamepad)`，映射成移焦 / ActivateIntent；
      //   · 键盘：app 根 `wrapWithGlobalNavigation` 的 `_handleGlobalFocusNavigation`
      //     `resolveKeyboard(scope: gamepad)`（页面处理器都没消费才轮到它）。
      // 鼠标不开：指针本身就能点按钮，没有「用鼠标键移焦」的派发点。
      case gamepad:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        };
      // 手柄查词模式：只有手柄。解析入口是 `ControllerLookupMode` 的
      // `resolveGamepad(button, scope: ShortcutScope.controllerLookup)`（桌面轮询与
      // Android 早期键处理两条路都先进模式）。键盘有自己的光标模式，不走这里。
      case controllerLookup:
        return const <ShortcutChannel>{ShortcutChannel.gamepad};
      // app 内浏览器：键盘 + 手柄（反馈 wegu0vewts：「浏览器里的快捷键映射只能映射
      // 键盘」）。
      //   · 键盘：浏览器页的键事件节点 `resolveKeyboard(event, scope: webBrowser)`
      //     （→ 未命中兜底 universal）；网页持焦时经键盘桥回传的 token 走同一个解析；
      //   · 手柄：浏览器页根上的 `Actions(GamepadButtonIntent: …)` →
      //     `_handleGamepadButton` → `resolveGamepad(scope: webBrowser)`（桌面轮询的
      //     GamepadButtonIntent 与 Android gameButton* 键事件经全局 wrapper 汇合到同一
      //     Intent，与 SRS 复习页同构）。未命中的按钮显式转发给祖先，焦点遍历 / B 返回
      //     照旧。默认不给任何手柄绑定——浏览器里的手柄默认就是焦点导航，给默认值等于
      //     抢走导航键。
      //   · 鼠标**不开**：正文是原生 WebView，指针归 WebView，侧键「后退 / 前进」由
      //     WebView 自己按浏览器语义处理，宿主没有 `resolveMouse(scope: webBrowser)`。
      // 要开鼠标通道，先在页面里接上对应的解析入口（守卫
      // `shortcut_channel_wiring_guard_test` 盯着）。
      case webBrowser:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        };
      // 音乐：只有键盘有解析入口（曲库页 / 歌词页的键事件节点 →
      // music_shortcuts.dart 的 `resolveKeyboard(scope: music)`）；手柄 / 鼠标还没有
      // 派发点，不开通道（歌词行中键跳转复用 audiobook 的点句绑定，不走 music scope）。
      // musicPlayer 同理：只有播放页的键事件节点解析它（`MusicShortcutSurface.player`）。
      case music:
      case musicPlayer:
        return const <ShortcutChannel>{ShortcutChannel.keyboard};
      // SRS 复习页：键盘 + 手柄。
      //   · 键盘：srs_review_page.dart 的 `_onKey` → `resolveKeyboard(scope: srsReview)`；
      //     WebView 卡面持焦时经键盘桥回传的 token 走同一个 `resolveKeyboard`；
      //   · 手柄：同文件 `_handleGamepadButton` → `resolveGamepad(scope: srsReview)`
      //     （桌面轮询的 GamepadButtonIntent 与 Android gameButton* 键事件经全局
      //     wrapper 汇合到同一 Intent，与漫画页同构）。
      //   · 鼠标**不开**：复习页没有 Flutter 侧 Listener 解析入口，WebView 卡面的指针
      //     归卡面手势（点按区 / 滑动）。要开先接解析入口（守卫
      //     `shortcut_channel_wiring_guard_test`）。
      case srsReview:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        };
      // app 外全局查词：三通道，但**三条通道各走各的 OS 机制**，不共用一套注册。
      // 这是全 app 唯一一处「同一个动作、三种底层触发机制」的 scope，故在此写明
      // 各自的边界（TODO-1066）：
      //   · 键盘：`.keyboardBindings` → hotkey_manager → win32 `RegisterHotKey`。
      //     `HotKey.key` 的类型就是 Flutter 的 `KeyboardKey`（修饰键位掩码 + 虚拟
      //     键码），所以手柄按钮和鼠标键**按构造无法**表达成它——这正是另外两条
      //     必须另起机制的原因，不是偷懒。
      //   · 手柄：`.gamepadBindings` → `GamepadService._dispatchButton` 里一条
      //     **不经 Flutter 焦点树**的分支（`GlobalExternalLookupRoute`）。底层
      //     GameInput 是每手柄一条 native 线程的进程级轮询，与前台焦点无关，所以
      //     app 失焦时按钮照样读得到；断掉的只是 Actions/Focus 那条派发链，那条
      //     分支补的就是它。默认绑定必须留空——它优先于页面，给默认值等于抢键。
      //   · 鼠标：`.mouseBindings` → native RawInput + `RIDEV_INPUTSINK`
      //     （windows/runner/global_mouse_trigger.cpp），且**只在用户真绑了侧键
      //     时才注册**，没绑就一个系统级监听都不留。
      //     刻意**不用** WH_MOUSE_LL：低级鼠标钩子是同步钩子，全系统每一次鼠标
      //     移动都要排队等我们的回调返回（BUG-1048 的原始症状），而 BUG-1077 已
      //     立下「不查词不留全局钩子」的契约。RawInput 是异步投递，不插进系统输入
      //     分发的关键路径。代价是它只能监听、不能拦截——而侧键在浏览器里是"后退"，
      //     本来就**必须放行**，所以这个"限制"恰好就是我们要的语义。
      case globalExternal:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // 漫画页：键盘走 `_resolveMangaKeyAction`（resolveKeyboard），手柄走
      // `_handleGamepadButton`（resolveGamepad manga → universal，桌面轮询的
      // GamepadButtonIntent 与 Android gameButton* 键事件汇合到同一入口，与
      // reader 同构）。滚轮翻页是硬编码的 `wheelInputAction`（不查注册表）。
      //
      // 鼠标本轮接上，**两条腿**——因为本页正文是原生 WebView，指针归谁按平台不同
      // （见 `hostOwnsWebViewPointerInput`）：指针归宿主时走页面根 [Listener] 的
      // `_handleMangaPointerDown`；归 WebView 时走页内 JS 鼠标桥
      // （`onMangaMouseButton`）回传 `_handleNativeNavigationKey`。两条互斥安装，
      // 且都汇进与键盘/手柄同一个 `_executeReaderInputAction`。
      case manga:
        return const <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
          ShortcutChannel.mouse,
        };
      // 查词弹窗：滚轮（上/下一个词条）+ 键盘（制卡）+ 手柄。滚轮/键盘不经
      // resolveKeyboard —— 绑定由 popup_settings_injection 序列化后注入给 popup.js，
      // 命中判定在 JS 侧（弹窗内容是 WebView，输入事件先到它的 JS）；键盘通道的
      // 取用点同样是 `bindingsFor(popupMineEntry).keyboardBindings`。
      // 手柄（P2）走 Dart 侧：GamepadService 在页面 Actions 未消费后按
      // `resolveGamepad(scope: dictionaryPopup)` 解析，经
      // DictionaryPopupGamepadRegistry 的钩子调进弹窗 JS（词条导航/制卡/发音）。
      case dictionaryPopup:
        return const <ShortcutChannel>{
          ShortcutChannel.wheel,
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        };
    }
  }
}

/// 一个 [ShortcutAction] 可能绑定的输入通道（与 [ShortcutBindingSet] 的四组绑定
/// 一一对应）。
enum ShortcutChannel { keyboard, gamepad, mouse, wheel }

enum ShortcutAction {
  // 声明顺序 = 设置页各组的展示顺序（actionsForScope 按 values 声明序过滤），各组
  // 按 关闭/返回 → 高频操作 → 界面/杂项 分簇排列，重要动作靠前。持久化走字符串
  // key，与声明序无关。⚠️ 唯一的顺序敏感点：resolveKeyboard / resolveGamepad 按
  // 声明序取首个命中——同 scope 内故意共享绑定的别名对（readerLookupAtCursor 与
  // readerEnterCaret 同绑 A/Enter），先声明者在 resolve 路径胜出；重排时必须保持
  // readerLookupAtCursor 在 readerEnterCaret 之前。

  // Reader
  // 「只关词典、绝不退出」的可选专用动作（**默认无键盘绑定**）。退出改由
  // universal 的 globalBack 一键阶梯承担（关词典 → 退书），故这里不再需要
  // 一个默认键；保留动作本身是因为它有独立价值：把它绑到鼠标侧键，就能在不退出
  // 的前提下关词典（BUG-1071 那条鼠标通道的唯一消费者）。
  readerDismissDict(ShortcutScope.reader, 'reader_dismiss_dict'),

  // 翻页
  readerPageForward(ShortcutScope.reader, 'reader_page_forward'),
  readerPageBackward(ShortcutScope.reader, 'reader_page_backward'),

  // 查词/制卡
  readerLookupAtCursor(ShortcutScope.reader, 'reader_lookup_at_cursor'),
  readerShiftLookup(ShortcutScope.reader, 'reader_shift_lookup'),
  readerCreateCardFromPopup(
    ShortcutScope.reader,
    'reader_create_card_from_popup',
  ),
  // TODO-700 T7：「进入选字查词光标」可改键（默认手柄 A + 键盘 Enter）。这是
  // enter-trigger 的绑定真相源：reader 写死判 A/Enter 进光标的分支改读它的绑定
  // （见 reader_caret_router.isEnterTrigger*）。默认与旧硬编码一致，行为不变，只
  // 是变成可改键。注意它与 readerLookupAtCursor 默认同绑 A/Enter——这是有意的并行
  // 别名（一个管「进光标」、一个管「进光标后查词/激活」），enter-trigger 不经
  // resolveKeyboard 故无枚举顺序歧义，no-shadow 守卫显式排除它；resolve 路径按
  // 声明序先命中 readerLookupAtCursor（见枚举头部排序契约，勿排到它前面）。
  readerEnterCaret(ShortcutScope.reader, 'reader_enter_caret'),

  // 界面
  readerToggleFurigana(ShortcutScope.reader, 'reader_toggle_furigana'),
  readerToggleChrome(ShortcutScope.reader, 'reader_toggle_chrome'),
  // TODO-728：直接打开阅读器设置菜单（外观/进度/目录的快速设置面板，执行体
  // = _showAppearanceSheet）。与 readerToggleChrome 正交——后者只 show/hide 底栏，
  // 这个一键弹出设置面板，省去先开底栏再焦点移到齿轮按钮的来回。默认键盘 T。
  readerOpenMenu(ShortcutScope.reader, 'reader_open_menu'),
  // TODO-1309①：一键打开阅读器「导航」界面（书内搜索 / 字符跳转 / 目录 / 书签 /
  // 收藏，即快速设置面板的 location 分类）。与 readerOpenMenu 正交——后者落主菜单
  // （窄窗）/ 默认分类（宽窗），这个直达导航子页。默认键盘 Ctrl+F：reader+audiobook
  // co-active 组内 Ctrl+F 未被占用；home 组的 homeFocusSearch 也绑 Ctrl+F，但两组
  // 不同 co-active 组、绝不同时激活，不构成冲突（no-shadow 守卫只扫同组）。执行体
  // = _showAppearanceSheet(initialSubPage: 'location')。
  readerOpenNavigation(ShortcutScope.reader, 'reader_open_navigation'),
  // 桌面端 ッツ 形态工具栏的三个入口各给一键：插图画廊 G / 阅读统计 I / 有声书面板 B
  // （reader+audiobook co-active 组内三键均未被占用；video 组的 I/B 属不同组）。
  readerOpenGallery(ShortcutScope.reader, 'reader_open_gallery'),
  readerOpenStatistics(ShortcutScope.reader, 'reader_open_statistics'),
  readerOpenAudiobook(ShortcutScope.reader, 'reader_open_audiobook'),
  // 一键停 / 续阅读统计计时（执行体 = _toggleStudyClockManualPause，与状态行 /
  // 播放条内联读数里那颗 [ReaderStudyClockButton] 同一入口）。此前停表只能用指针
  // 点那颗键，键盘 / 手柄用户中途离开得先唤出底栏再找按钮。默认键盘 P（reader+
  // audiobook co-active 组内未被占用；video 组的 P 属不同组）。手柄留空，用户可自绑。
  readerToggleStudyClock(ShortcutScope.reader, 'reader_toggle_study_clock'),

  // Home
  homeTabBooks(ShortcutScope.home, 'home_tab_books'),
  homeTabDict(ShortcutScope.home, 'home_tab_dict'),
  homeTabSettings(ShortcutScope.home, 'home_tab_settings'),
  homeTabPrev(ShortcutScope.home, 'home_tab_prev'),
  homeTabNext(ShortcutScope.home, 'home_tab_next'),
  homeFocusSearch(ShortcutScope.home, 'home_focus_search'),
  // 库页（书架 / 漫画库 / 视频库 / 游戏库）页头搜索：展开单行页头的搜索栏
  // （2026-10-14 用户拍板归入快捷键体系，此前在 fushi_header_search.dart 里写死
  // Ctrl+F 与 `/`）。默认 Ctrl+F（macOS ⌘F）+ `/`；homeFocusSearch 同时让出
  // Ctrl+F 改为 Ctrl+K（v14 迁移）。执行体不经 home 页的 _executeShortcutAction：
  // 库页外壳的 FushiHeaderSearchKeys 挂在 home 键事件节点之下，先读本动作的绑定
  // 命中即展开；库页之外 home 解析到它时返回 ignored 照常冒泡。必须声明在
  // homeFocusSearch **之后**：老用户若把两者绑成同一个键，库页之外 resolve 按
  // 声明序先命中 homeFocusSearch，跳查词照旧。
  librarySearch(ShortcutScope.home, 'library_search'),

  // 库页网格「每行数量」缩放（2026-11-24 方案 C，Apple 外壳的捏合同一件事）：
  // 默认 Ctrl + = / −（macOS ⌘）。执行体是库页网格的 `LibraryGridZoom`（挂在
  // home 键事件节点之下，先读本动作绑定命中即调列数），不经 home 页派发；M3E
  // 外壳不接（列数在「排序与显示」里选）。
  libraryGridZoomIn(ShortcutScope.home, 'library_grid_zoom_in'),
  libraryGridZoomOut(ShortcutScope.home, 'library_grid_zoom_out'),

  // 音乐「推荐」（在线）重载全部来源（2026-11-24 Apple 方案 A 拍板 Q7）：默认
  // Ctrl + R（macOS ⌘R）。执行体是推荐页 Apple 布局的键事件节点（挂在 home 键事件
  // 节点之下，焦点在推荐页内时先读本动作绑定命中即刷新），不经 home 页派发；M3E 版
  // 推荐页刷新在各来源段头，不接。
  musicRecommendRefresh(ShortcutScope.home, 'music_recommend_refresh'),

  // Universal —— 全 app 唯一的「返回上一级 / 退出当前界面」。
  //
  // 一个配置项覆盖全部退出语义（用户拍板）：关词典弹窗、退出书籍、退出漫画、
  // 退出视频、退出设置等任意整页界面，全走它。默认键盘 Esc + Alt+←、手柄 B。
  // scope 从 global 挪到 universal（持久化 key `global_back` **保持不变**，老用户
  // 改过的键原样生效）；旧的 `reader_exit_book` / `video_escape` 两个 action 已删除，
  // 它们的自定义绑定由 schema v8 迁移并入本动作（见 shortcut_registry）。
  //
  // 「退出到哪一层」由各表面自己的阶梯执行体决定，本动作只表达「退一层」：
  //   · 阅读器：词典弹窗可见 → 关弹窗；否则 maybePop 退书（PopScope 闸门，BUG-782）
  //   · 漫画：  词典弹窗可见 → 关弹窗；否则 maybePop 退漫画
  //   · 视频：  控件编辑 → 字幕列表 → 剧集列表 → 侧栏 → 沉浸锁 → 全屏 → 浮层 → 退页
  //   · 其它页：maybePop（PopupRoute 让框架自己的 Esc 语义优先，见 global_navigation）
  globalBack(ShortcutScope.universal, 'global_back'),

  // Global —— 页面滚动六件套（整屏 / 单步 / 到顶到底）。
  //
  // 三通道共用一个执行体 `page_scroll_shortcuts.dart`（键盘在
  // wrapWithGlobalNavigation、手柄在 gamepad_service、鼠标在 app 根兜底），滚动目标
  // 一律经 `FushiFocusScroll.resolveActivePageScrollable` 解析——页面**不必**登记
  // PageScrollRegistry 也能被滚到（从 Navigator 当前路由子树里找第一个纵向
  // Scrollable 兜底）。单步上下（默认 ↑/↓）与焦点导航共存：焦点在真实控件上且该
  // 方向有几何目标时仍归焦点导航，只有没目标（列表边缘 / 纯展示页 / 焦点停在
  // 兜底节点）才滚动；文本框聚焦时一律放行给光标。
  globalScrollPageDown(ShortcutScope.global, 'global_scroll_page_down'),
  globalScrollPageUp(ShortcutScope.global, 'global_scroll_page_up'),
  globalScrollLineDown(ShortcutScope.global, 'global_scroll_line_down'),
  globalScrollLineUp(ShortcutScope.global, 'global_scroll_line_up'),
  globalScrollToTop(ShortcutScope.global, 'global_scroll_to_top'),
  globalScrollToBottom(ShortcutScope.global, 'global_scroll_to_bottom'),
  // TODO-1093：窗口级/app 级「全屏切换」（区别于视频播放器内的
  // videoToggleFullscreen——那个只切视频表面）。执行体在 wrapWithGlobalNavigation
  // 里读本 action 的键盘绑定，命中时调 toggleDesktopWindowFullscreen()（macOS 走
  // WindowManipulator、Windows 走 runner 自有全屏（BUG-1933）、Linux 走
  // window_manager）。global scope、桌面（Win/macOS/Linux）生效、移动端 no-op
  // （无桌面窗）。默认键盘 F11。
  globalToggleFullscreen(ShortcutScope.global, 'global_toggle_fullscreen'),
  // 呼出 AI 助手浮层（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
  // D4 ②）：执行体在 wrapWithGlobalNavigation（键盘 / 手柄 / 鼠标三通道），带上
  // 当前悬浮球场景的上下文调 `openAiAgent`；AI 模块关着时不消费、照常冒泡。阅读器 /
  // 漫画 / 视频 / 首页都不认领它，解析到也交回 app 根（与 F11 同一条路）。默认桌面
  // Ctrl+J（macOS ⌘J），手柄留空。
  globalOpenAiAssistant(ShortcutScope.global, 'global_open_ai_assistant'),
  // 打开「待发卡片」列表（应用内反馈 OElRvCndxk，用户拍板：进注册表、默认不绑键，
  // 不在播放器 / 阅读器工具栏常驻按钮）。批量制卡时在视频 / 小说里直接看攒下的卡，
  // 不必退到 设置 → 制卡 → 待发卡片。执行体与「呼出 AI 助手」同一条路（app 根
  // wrapWithGlobalNavigation 的键盘 / Android 手柄键事件 / 鼠标，桌面手柄经
  // GamepadService 的 global 兜底），都交给 [runGlobalCommandAction]。三平台默认空绑定。
  globalOpenPendingCards(ShortcutScope.global, 'global_open_pending_cards'),
  // 卡顿黑匣子「标记刚才卡了」（用户 2026-11-29）：把最近 30 s 的采样、操作轨迹与深度
  // 归因冻结成一条记录（jank_black_box.dart），给工具没判成卡顿、但用户觉得不顺的情形。
  // 执行体与「打开待发卡片」同一条路（[runGlobalCommandAction]），不依赖导航与模块，
  // 总是认领。默认桌面 Ctrl+Shift+J（macOS ⌘⇧J），手柄留空。
  globalMarkJank(ShortcutScope.global, 'global_mark_jank'),

  // 「唤出上下文菜单（右键菜单）」的**按钮归属声明**。它不进任何执行回调表——菜单的
  // 执行体分散在各卡片 / 各媒体表面自己的 `showMenu`，本动作只回答一件事：这次按下的
  // 鼠标键，在当前表面该不该弹菜单（判据收在 `context_menu_trigger.dart`）。
  //
  // 为什么它必须进注册表：在此之前「右键」是二十余处 `GestureDetector.onSecondaryTap*`
  // **硬绑死**的，与鼠标绑定通道是两条互不知情的路——用户把任何动作绑到右键，一次按下
  // 会同时触发该动作**和**右键菜单。进注册表以后，右键这个物理按钮才第一次有唯一的归属
  // 仲裁者：解析阶梯里页面 scope 先命中，命中别的动作就说明右键被派了别的活，菜单自动
  // 让位——用户**不必**先去解绑菜单（"快捷键可以共用，不强制取消另一个"）。
  //
  // scope 选 global 而不是 universal：universal 有「只装 globalBack 一个配置项」的产品
  // 守卫（`universal_back_test`）。global 同样落在每条鼠标解析阶梯的末尾兜底，语义等价。
  // 默认绑鼠标右键（DOM button 2）= 与改造前逐字一致的行为。
  globalContextMenu(ShortcutScope.global, 'global_context_menu'),

  // Audiobook（上一句在前，与视频组「上/下一句字幕」顺序一致）
  audiobookPlayPause(ShortcutScope.audiobook, 'audiobook_play_pause'),
  audiobookPrevSentence(ShortcutScope.audiobook, 'audiobook_prev_sentence'),
  audiobookNextSentence(ShortcutScope.audiobook, 'audiobook_next_sentence'),
  // 鼠标中键点句 → 跳到该句并播放。位置型动作，运行时不走
  // _executeShortcutAction，而是 onPointerSeek 经 resolveMouse 判定后定位执行。
  audiobookSeekToClickedSentence(
    ShortcutScope.audiobook,
    'audiobook_seek_clicked_sentence',
  ),
  // 歌词模式按钮的快捷键（2026-10-25 用户：「可以自定义布局可以自定义快捷键」）：
  // 与歌词页按钮同一执行体，阅读器正文态同样生效（都是有声书动作）。默认**不绑**——
  // reader+audiobook co-active 组的空闲键不多，留给用户自绑，不抢任何现有默认键。
  // 停 / 续计时与统计侧栏沿用 reader 组的 readerToggleStudyClock / readerOpenStatistics。
  audiobookReplaySentence(ShortcutScope.audiobook, 'audiobook_replay_sentence'),
  audiobookSeekBackward(ShortcutScope.audiobook, 'audiobook_seek_backward'),
  audiobookSeekForward(ShortcutScope.audiobook, 'audiobook_seek_forward'),
  audiobookSpeedUp(ShortcutScope.audiobook, 'audiobook_speed_up'),
  audiobookSpeedDown(ShortcutScope.audiobook, 'audiobook_speed_down'),
  audiobookToggleLyricsMode(
    ShortcutScope.audiobook,
    'audiobook_toggle_lyrics_mode',
  ),
  audiobookToggleLyricsMask(
    ShortcutScope.audiobook,
    'audiobook_toggle_lyrics_mask',
  ),

  // Video player (TODO-134): migrated out of the hard-coded
  // buildVideoPlayerShortcuts map so they live in the remappable registry and
  // show up in the shortcut settings page alongside the other scopes. The
  // executed behaviour is unchanged; only the key lookup now goes through the
  // registry. Defaults match the previous asbplayer/mpv-style bindings.
  //
  // 声明顺序 = 设置页展示顺序（actionsForScope 按 values 声明序过滤）。视频组按
  // 播放控制 → 字幕/章节跳转 → 字幕显示 → 字幕对轴 → 音量 → 画面/杂项
  // 分簇排列，重要动作靠前；重排只影响展示，持久化走字符串 key、与声明序无关。
  // 「逐级退出」不在本组——它是全 app 共用的 [globalBack]（universal scope）。

  // 「只关词典、绝不做别的」的可选专用动作（**默认无绑定**，与 [readerDismissDict] /
  // [mangaDismissDict] 同形）。BUG-1995：没有它的话，想用鼠标侧键关词典就只能把侧键
  // 绑到某个**真实**的视频动作（「下一句」之类），浮层不可见时那个动作会照常执行——
  // reader 之所以干净，正是因为它有这个专用空绑定动作。
  // 退出视频仍走 universal 的 [globalBack] 阶梯（浮层可见先关浮层，否则退出）。
  videoDismissDict(ShortcutScope.video, 'video_dismiss_dict'),

  // 播放控制
  videoTogglePlayPause(ShortcutScope.video, 'video_toggle_play_pause'),
  videoPlay(ShortcutScope.video, 'video_play'),
  videoPause(ShortcutScope.video, 'video_pause'),
  videoSeekBackward(ShortcutScope.video, 'video_seek_backward'),
  videoSeekForward(ShortcutScope.video, 'video_seek_forward'),
  // 第二档「长步进」：±longSeekSeconds 秒（VideoAsbplayerConfig，默认 30）。
  videoLongSeekBackward(ShortcutScope.video, 'video_long_seek_backward'),
  videoLongSeekForward(ShortcutScope.video, 'video_long_seek_forward'),
  videoPreviousFrame(ShortcutScope.video, 'video_previous_frame'),
  videoNextFrame(ShortcutScope.video, 'video_next_frame'),
  videoSpeedUp(ShortcutScope.video, 'video_speed_up'),
  videoSpeedDown(ShortcutScope.video, 'video_speed_down'),
  videoResetSpeed(ShortcutScope.video, 'video_reset_speed'),
  // 按住临时倍速（用户请求）：与手机长按画面同语义——按下时临时切到长按倍速
  // （asbplayer 配置 longPressSpeed），松开恢复原速、不落盘。键盘按住需要 keyup
  // 边沿，SingleActivator 表达不了，故它**不进** CallbackShortcuts activator 表，
  // 由视频页最外层 Focus.onKeyEvent 读本 action 的绑定自行判定按下/松开（见
  // video_fushi_page 的 _handleHoldSpeedKey）；手柄通道退化成按一下开/再按恢复
  // 的翻转语义（videoActionCallbacks → toggleHoldSpeed）。
  videoHoldSpeed(ShortcutScope.video, 'video_hold_speed'),

  // 字幕/章节跳转
  videoPreviousSubtitle(ShortcutScope.video, 'video_previous_subtitle'),
  videoNextSubtitle(ShortcutScope.video, 'video_next_subtitle'),
  videoReplayCurrentSubtitle(
    ShortcutScope.video,
    'video_replay_current_subtitle',
  ),
  // 重播上一句（TODO-378，BUG-287）：跳转到上一条 cue 起点并**起播**。与
  // videoPreviousSubtitle（Ctrl+←，只跳不改播放 / 暂停态）是两个独立功能；TODO-328
  // 误当重复删掉，此处恢复。
  videoReplayPreviousSubtitle(
    ShortcutScope.video,
    'video_replay_previous_subtitle',
  ),
  // 复制当前台词（_Eb0txdN4H）：主字幕 / 副字幕各一个动作（与遮蔽开关主副分立同一
  // 体系），把画面上正在显示的那句写进剪贴板，省得开字幕列表再点。默认**空绑定**：
  // Ctrl+C 在视频页没有占用，但默认占它会和用户的系统复制习惯（比如选中查词浮层里的
  // 文字）抢键，留给用户自配。执行体在 video_player_shortcuts。
  videoCopyCurrentSubtitle(ShortcutScope.video, 'video_copy_current_subtitle'),
  videoCopyCurrentSecondarySubtitle(
    ShortcutScope.video,
    'video_copy_current_secondary_subtitle',
  ),
  // 循环当前句开关（Ix4j5SKUth）：按一下开始反复播放当前句（自然播过句尾就回句首），
  // 再按一下关闭、继续往下播；开着时画面上常驻一枚循环标记。默认**空绑定**：反馈人
  // 提议的 Ctrl+R 与「重播当前句」R 太近、易误触，留给用户自配。执行体在
  // video_player_shortcuts，状态归 VideoPlayerController.loopCurrentCue。
  videoToggleLoopCurrentSubtitle(
    ShortcutScope.video,
    'video_toggle_loop_current_subtitle',
  ),
  // 逐句学习工具（副屏 S6，2026-11-08）：重播当前句并在句尾暂停（精听）、开关「每句
  // 播完自动暂停」、A-B 循环三态（标 A → 标 B 开始循环 → 清除）。默认键盘
  // Ctrl+Shift+R / P / B，手柄留空。执行体在 video_player_shortcuts →
  // VideoPlayerController（replayCurrentCueThenPause / setAutoPauseAtCueEnd /
  // toggleAbLoop），副屏视频面板走同一组控制器方法。
  videoReplayCueThenPause(ShortcutScope.video, 'video_replay_cue_then_pause'),
  videoToggleAutoPauseAtCueEnd(
    ShortcutScope.video,
    'video_toggle_auto_pause_at_cue_end',
  ),
  videoToggleAbLoop(ShortcutScope.video, 'video_toggle_ab_loop'),
  // 内封章节上/下一章（TODO-424，默认 PageUp / PageDown）：seek 到相邻章起点，无章节
  // 时 no-op。与「上/下一句字幕」(Ctrl+←/→) 正交——后者按字幕 cue，这里按容器章节。
  videoPreviousChapter(ShortcutScope.video, 'video_previous_chapter'),
  videoNextChapter(ShortcutScope.video, 'video_next_chapter'),

  // 字幕显示
  videoToggleSubtitleList(ShortcutScope.video, 'video_toggle_subtitle_list'),
  // BUG-1907：在字幕列表里搜索台词（默认 Ctrl+F）。列表没开时先开列表再聚焦搜索框。
  videoSearchSubtitleList(ShortcutScope.video, 'video_search_subtitle_list'),
  videoToggleSubtitleBlur(ShortcutScope.video, 'video_toggle_subtitle_blur'),
  // TODO-840 Part B：字幕遮蔽模式（不遮蔽/模糊/隐藏，见 VideoSubtitleObscureMode）。
  // videoCycleSubtitleObscure 在三态间循环；videoToggleSubtitleHide 直接开/关「隐藏
  // 主字幕」。与历史的 videoToggleSubtitleBlur（B，开/关模糊）正交并存——后者保留
  // 不破坏旧绑定（Never break userspace）。三者执行体都在 video_player_shortcuts。
  videoCycleSubtitleObscure(
    ShortcutScope.video,
    'video_cycle_subtitle_obscure',
  ),
  videoToggleSubtitleHide(ShortcutScope.video, 'video_toggle_subtitle_hide'),
  // TODO-1382：**副字幕**遮蔽三态（镜像主字幕，独立开关）。videoCycleSecondarySubtitleObscure
  // 循环 不遮蔽→模糊→隐藏（默认 Shift+G）；videoToggleSecondarySubtitleHide 直接开/关
  // 「隐藏副字幕」（默认 Shift+H）。执行体在 video_player_shortcuts。
  videoCycleSecondarySubtitleObscure(
    ShortcutScope.video,
    'video_cycle_secondary_subtitle_obscure',
  ),
  videoToggleSecondarySubtitleHide(
    ShortcutScope.video,
    'video_toggle_secondary_subtitle_hide',
  ),
  // 键盘字级选词查词（对齐阅读器 readerEnterCaret）：进入后光标停在当前字幕首个可见
  // 字符，方向键逐字移动、Enter 对光标字符查词、Esc 退出。激活期的光标键在页面侧
  // **先于**注册表截获，见 video_fushi/subtitle_caret.part.dart。只有键盘通道（见
  // [channels]）：手柄查词统一走 ControllerLookupMode（2026-11-22）。
  videoEnterCaret(ShortcutScope.video, 'video_enter_caret'),

  // 字幕对轴/匹配快捷键（用户请求）：把埋在快速设置面板深处的「字幕调轴」直接搬到
  // 键盘。videoOpenSubtitleAlign 一键弹波形对轴放大视图（复用 SubtitleWaveformZoomView，
  // 与面板入口同一逻辑、零第二套状态）；videoSubtitleDelayIncrease/Decrease 像 mpv 的
  // z/x 一样按固定步进整体平移字幕延迟（走现有 _setDelayMs 写穿 delayMs 落盘）。三者都
  // 在 video 独立 co-active 组内，默认键与既有视频键无冲突。
  videoOpenSubtitleAlign(ShortcutScope.video, 'video_open_subtitle_align'),
  videoSubtitleDelayIncrease(
    ShortcutScope.video,
    'video_subtitle_delay_increase',
  ),
  videoSubtitleDelayDecrease(
    ShortcutScope.video,
    'video_subtitle_delay_decrease',
  ),
  // asbplayer 式「字幕偏移对齐」（用户请求，默认 Ctrl+Shift+←/→）：把上一句 / 下一句
  // 字幕的起点整体平移到当前播放时间点（按目标 cue 求**绝对**偏移，一键粗对齐整轨；与
  // z/x 的固定步进平移互补）。执行体走同一 _setDelayMs 写穿路径（clamp + 落盘 + OSD），
  // 决策集中在纯函数 VideoPlayerController.snapSubtitleDelayMs。video co-active 组内
  // Ctrl+Shift+箭头未被占用（裸箭头=time seek、Ctrl+箭头=跳句，均不冲突）。
  videoAlignSubtitleToPrev(ShortcutScope.video, 'video_align_subtitle_to_prev'),
  videoAlignSubtitleToNext(ShortcutScope.video, 'video_align_subtitle_to_next'),

  // 音量
  videoVolumeUp(ShortcutScope.video, 'video_volume_up'),
  videoVolumeDown(ShortcutScope.video, 'video_volume_down'),
  videoToggleMute(ShortcutScope.video, 'video_toggle_mute'),

  // 画面/杂项
  videoToggleFullscreen(ShortcutScope.video, 'video_toggle_fullscreen'),
  // 小窗模式：桌面把主窗缩成无边框置顶小窗，Android 进系统画中画（iOS 不支持，
  // 见 mini_window.part.dart 的类文档）。与 videoToggleFullscreen 正交、互斥——
  // 进小窗前会先退全屏。执行体在 video_player_shortcuts。
  videoToggleMiniWindow(ShortcutScope.video, 'video_toggle_mini_window'),
  // 小窗控件显隐：小窗常态只剩画面 + 字幕 + 底部细线（hover 不再唤起任何按钮），
  // 顶部拖动带 / 退出钮 / 居中三键改由本动作显式唤出。只在本仓自绘 chrome 的那一
  // 档（桌面小窗）有效；常规窗口 chrome 归 media_kit、系统画中画归系统，那两处按
  // 下去是 no-op。执行体在 video_player_shortcuts。
  videoToggleMiniChrome(ShortcutScope.video, 'video_toggle_mini_chrome'),
  videoToggleImmersiveLock(ShortcutScope.video, 'video_toggle_immersive_lock'),
  // 截图分两个独立动作而不是一个动作 + 一个「含字幕」开关：两种图的用途不同
  // （纯画面用来做壁纸/封面，带字幕的用来发截图/记台词），要的是两只手都能直接按到，
  // 而不是先去设置里翻开关再回来按。字幕是 Flutter overlay 画的、不在画面里，所以
  // 「含字幕」那条要在 Dart 侧把字幕合成回帧上（`video_screenshot_compose.dart`）。
  videoScreenshot(ShortcutScope.video, 'video_screenshot'),
  videoScreenshotSubtitled(ShortcutScope.video, 'video_screenshot_subtitled'),
  // 识别一次当前画面（反馈 X3ozgOAx8v）：正在播放先暂停，再对当前帧 OCR、原位铺可点
  // 的字查词——不依赖「暂停时自动识别」范围（默认关）。画面上的硬字幕 / 招牌只能靠它查。
  videoOcrFrame(ShortcutScope.video, 'video_ocr_frame'),
  videoToggleShaderCompare(ShortcutScope.video, 'video_toggle_shader_compare'),
  videoToggleFavoriteSentence(
    ShortcutScope.video,
    'video_toggle_favorite_sentence',
  ),
  // 视频的统计侧栏 / 停续学习计时（执行体 = 控制条 statistics / studyTimer 键同一入口）。
  // 小说 / 漫画用的 I / P 在 video 组里已被快进 / 播放暂停占用，**默认不绑键**，用户自绑。
  videoOpenStatistics(ShortcutScope.video, 'video_open_statistics'),
  videoToggleStudyClock(ShortcutScope.video, 'video_toggle_study_clock'),

  // 漫画：翻页存的是**页序语义**（forward=下一页），左右方向键再按跨页方向
  // （日漫默认 rtl）校正——与 reader 的 resolveReaderArrowPageTurn 同构，见
  // resolveMangaArrowPageTurn。这样用户改键改的是「哪个键翻页」，方向仍由书自己
  // 的排版决定，不会出现「改了键之后 rtl 书翻反」。
  mangaPageForward(ShortcutScope.manga, 'manga_page_forward'),
  mangaPageBackward(ShortcutScope.manga, 'manga_page_backward'),
  // 「只关词典、绝不退出」的可选专用动作（**默认无键盘绑定**，与
  // [readerDismissDict] 同形）。漫画与阅读器的差异仍在：本页弹窗可见时左右键要
  // 「关弹窗并翻页」，那条语义在 [MangaReaderInputAction] 侧，与本动作无关。
  // 退出漫画走 universal 的 [globalBack] 阶梯（弹窗可见先关弹窗，否则退出）。
  mangaDismissDict(ShortcutScope.manga, 'manga_dismiss_dict'),
  // BUG-1888：切换漫画界面（顶部页码/工具按钮 + 返回键）。与 [readerToggleChrome]
  // 同形同键（键盘 M / 手柄 Y）——漫画此前**没有任何**隐藏界面的方式，顶栏恒挂在
  // 画面上。隐藏态下右上角仍留一个半透明「显示界面」按钮，触屏也唤得回来。
  mangaToggleChrome(ShortcutScope.manga, 'manga_toggle_chrome'),
  // 放大后在页面上平移视野（默认 Ctrl+方向键）。裸方向键已被翻页占死，所以默认
  // 走修饰键组合；用户可在快捷键设置里改成任意键。语义是「视野往哪个方向走」，
  // 与滚动条直觉一致，不随阅读方向镜像（镜像只对**翻页**有意义）。
  mangaPanUp(ShortcutScope.manga, 'manga_pan_up'),
  mangaPanDown(ShortcutScope.manga, 'manga_pan_down'),
  mangaPanLeft(ShortcutScope.manga, 'manga_pan_left'),
  mangaPanRight(ShortcutScope.manga, 'manga_pan_right'),
  // 漫画的统计侧栏 / 停续学习计时（执行体 = 控制条 statistics / studyTimer 键同一
  // 入口）。与 reader 组的 readerOpenStatistics(I) / readerToggleStudyClock(P) 同键：
  // manga scope 内 I / P 未被占用，与小说分属不同 co-active 组、绝不同时激活，
  // 肌肉记忆跨阅读器复用。手柄留空，用户可自绑。
  mangaOpenStatistics(ShortcutScope.manga, 'manga_open_statistics'),
  mangaToggleStudyClock(ShortcutScope.manga, 'manga_toggle_study_clock'),
  // 当前页书签（反馈 FhspOXxPl_）：屏上没有书签就加一条，有就移除——与书签面板
  // 顶部「当前页」那一行、浏览器 webBrowserToggleBookmark 同一 toggle 语义，执行体
  // 与书签面板同一入口 `_toggleBookmarkHere`。默认键盘 B（manga scope 内空闲），
  // 手柄留空（B 归 universal 返回）。
  mangaToggleBookmark(ShortcutScope.manga, 'manga_toggle_bookmark'),
  // 逐格读（气泡聚焦）进 / 出：视图缩放到当前气泡、按阅读顺序跳气泡。默认键盘 Z
  // （manga scope 内空闲；video 的 Z 是字幕延迟，分属不同 co-active 组）。手柄留空。
  mangaToggleBubbleFocus(ShortcutScope.manga, 'manga_toggle_bubble_focus'),
  // 朗读 / 漫画有声（成品音频）的播放暂停 / 上一句 / 下一句：执行体 = 播放条同名按钮。
  // 只开键盘通道：漫画页手柄的方向键 / 肩键归翻页、B 归 universal 返回（见
  // docs/agent/focus-ownership.md 漫画页第③条），手柄默认不绑。
  mangaAudioPlayPause(ShortcutScope.manga, 'manga_audio_play_pause'),
  mangaAudioPreviousLine(ShortcutScope.manga, 'manga_audio_previous_line'),
  mangaAudioNextLine(ShortcutScope.manga, 'manga_audio_next_line'),

  // Web browser：app 内浏览器（[ShortcutScope.webBrowser]）。声明顺序 = 设置页展示
  // 顺序：标签页 → 导航 → 页面工具 → 缩放。执行体在 fushi_web_browser_page 的
  // `resolveKeyboard(event, scope: webBrowser)` 派发 switch。
  webBrowserNewTab(ShortcutScope.webBrowser, 'web_browser_new_tab'),
  webBrowserCloseTab(ShortcutScope.webBrowser, 'web_browser_close_tab'),
  webBrowserReopenClosedTab(
    ShortcutScope.webBrowser,
    'web_browser_reopen_closed_tab',
  ),
  webBrowserNextTab(ShortcutScope.webBrowser, 'web_browser_next_tab'),
  webBrowserPreviousTab(ShortcutScope.webBrowser, 'web_browser_previous_tab'),
  // Ctrl+1…8 跳到第 N 个标签页、Ctrl+9 跳到最后一个（Chrome / Edge / Firefox 通行）。
  webBrowserSelectTab1(ShortcutScope.webBrowser, 'web_browser_select_tab_1'),
  webBrowserSelectTab2(ShortcutScope.webBrowser, 'web_browser_select_tab_2'),
  webBrowserSelectTab3(ShortcutScope.webBrowser, 'web_browser_select_tab_3'),
  webBrowserSelectTab4(ShortcutScope.webBrowser, 'web_browser_select_tab_4'),
  webBrowserSelectTab5(ShortcutScope.webBrowser, 'web_browser_select_tab_5'),
  webBrowserSelectTab6(ShortcutScope.webBrowser, 'web_browser_select_tab_6'),
  webBrowserSelectTab7(ShortcutScope.webBrowser, 'web_browser_select_tab_7'),
  webBrowserSelectTab8(ShortcutScope.webBrowser, 'web_browser_select_tab_8'),
  webBrowserSelectLastTab(
    ShortcutScope.webBrowser,
    'web_browser_select_last_tab',
  ),
  webBrowserNewIncognitoTab(
    ShortcutScope.webBrowser,
    'web_browser_new_incognito_tab',
  ),
  webBrowserFocusAddress(ShortcutScope.webBrowser, 'web_browser_focus_address'),
  // 网页历史后退 / 前进。⚠️ 后退的桌面默认**不含** Alt+←：那是 universal
  // globalBack 的默认键，页面 scope 绑同键会把「返回上一级」静默遮蔽（守卫
  // universal_back_test）。浏览器页在 universal 兜底里把 globalBack 解释成「能后退
  // 就网页后退、否则退出浏览器」，Alt+← 因此照样是网页后退。
  webBrowserBack(ShortcutScope.webBrowser, 'web_browser_back'),
  webBrowserForward(ShortcutScope.webBrowser, 'web_browser_forward'),
  webBrowserReload(ShortcutScope.webBrowser, 'web_browser_reload'),
  webBrowserFindInPage(ShortcutScope.webBrowser, 'web_browser_find_in_page'),
  webBrowserFindNext(ShortcutScope.webBrowser, 'web_browser_find_next'),
  webBrowserFindPrevious(ShortcutScope.webBrowser, 'web_browser_find_previous'),
  webBrowserToggleBookmark(
    ShortcutScope.webBrowser,
    'web_browser_toggle_bookmark',
  ),
  webBrowserZoomIn(ShortcutScope.webBrowser, 'web_browser_zoom_in'),
  webBrowserZoomOut(ShortcutScope.webBrowser, 'web_browser_zoom_out'),
  webBrowserZoomReset(ShortcutScope.webBrowser, 'web_browser_zoom_reset'),
  // 浏览器数据页：历史 / 书签 / 下载。
  webBrowserHistoryOpen(ShortcutScope.webBrowser, 'web_browser_history_open'),
  webBrowserBookmarksOpen(
    ShortcutScope.webBrowser,
    'web_browser_bookmarks_open',
  ),
  webBrowserDownloadsOpen(
    ShortcutScope.webBrowser,
    'web_browser_downloads_open',
  ),
  // 音乐（音乐模块 P0）：曲库页 / 播放条的播放控制。键盘一条通道，由音乐库页按
  // ShortcutScope.music 解析（曲库页 / 歌词页共用 music_shortcuts.dart）。
  musicTogglePlayPause(ShortcutScope.music, 'music_toggle_play_pause'),
  musicNextTrack(ShortcutScope.music, 'music_next_track'),
  musicPreviousTrack(ShortcutScope.music, 'music_previous_track'),
  musicSeekForward(ShortcutScope.music, 'music_seek_forward'),
  musicSeekBackward(ShortcutScope.music, 'music_seek_backward'),
  // ShortcutScope.musicPlayer：只在全屏播放页 / 歌词页解析（拍板台 vo1KPp0_Rh），
  // 默认裸 ←/→ ±5 秒；曲库页的裸方向键仍是焦点移动。执行体同 music_shortcuts.dart。
  musicPlayerSeekForward(
    ShortcutScope.musicPlayer,
    'music_player_seek_forward',
  ),
  musicPlayerSeekBackward(
    ShortcutScope.musicPlayer,
    'music_player_seek_backward',
  ),

  // SRS 复习页（[ShortcutScope.srsReview]，反馈 itlb0djDq6）。执行体在
  // srs_review_page.dart 的 `_executeShortcut`；键盘 / WebView 键盘桥 / 手柄三条入口
  // 共用。默认键与改造前写死的完全一致（空格 / Enter / 手柄 A、1–4、R、Ctrl+Z、
  // Ctrl+= / - / 0）。四个评分键只在答案面生效；查词弹窗开着时主键与评分键让位给弹窗。
  //
  // 主键：问题面 = 显示答案，答案面 =「良好」（与 Anki 的空格同义）。
  srsReviewPrimary(ShortcutScope.srsReview, 'srs_review_primary'),
  srsReviewAgain(ShortcutScope.srsReview, 'srs_review_again'),
  srsReviewHard(ShortcutScope.srsReview, 'srs_review_hard'),
  srsReviewGood(ShortcutScope.srsReview, 'srs_review_good'),
  srsReviewEasy(ShortcutScope.srsReview, 'srs_review_easy'),
  srsReviewReplayAudio(ShortcutScope.srsReview, 'srs_review_replay_audio'),
  srsReviewUndo(ShortcutScope.srsReview, 'srs_review_undo'),
  srsReviewZoomIn(ShortcutScope.srsReview, 'srs_review_zoom_in'),
  srsReviewZoomOut(ShortcutScope.srsReview, 'srs_review_zoom_out'),
  srsReviewZoomReset(ShortcutScope.srsReview, 'srs_review_zoom_reset'),
  // 「只关词典、绝不做别的」的可选专用动作（**默认无绑定**，与 [readerDismissDict] /
  // [mangaDismissDict] / [videoDismissDict] 同形，反馈 wJmcCQBVn1）：查词弹窗开着时关一层，
  // 没开时不消费。退出复习仍走 universal 的 [globalBack]（弹窗开着先关一层，否则退出）。
  srsReviewDismissDict(ShortcutScope.srsReview, 'srs_review_dismiss_dict'),

  // Gamepad（TODO-700 T6）：dpad 四向作为可绑触发键。默认各绑对应 dpad 键，执行体
  // = 通用方向焦点移动（与摇杆同效果，但摇杆固定走 onStickMove 通道、不经注册表，
  // 故只有 dpad 进注册表）。用户可把 dpad 方向键改绑别的功能，或把别的键绑成方向
  // 焦点移动。
  //
  // 2026-11：这四个动作就是「焦点上 / 下 / 左 / 右移」（设置页文案已改），开放
  // 键盘通道，默认键盘 = 对应裸方向键。名字与持久化 key 冻结（见
  // [ShortcutScope.gamepad] 注释）。
  dpadUp(ShortcutScope.gamepad, 'dpad_up'),
  dpadDown(ShortcutScope.gamepad, 'dpad_down'),
  dpadLeft(ShortcutScope.gamepad, 'dpad_left'),
  dpadRight(ShortcutScope.gamepad, 'dpad_right'),
  // 确认（激活当前焦点控件 = ActivateIntent）。默认 Enter / 手柄 A，与框架 / 手柄
  // 服务的既有确认键一致（行为不变），用户可再加备选键。
  focusActivate(ShortcutScope.gamepad, 'focus_activate'),

  // Global external lookup (TODO-1066)：桌面「app 外全局查词」的系统级触发热键。
  // 执行体是 GlobalLookupController（读本 action 的键盘绑定注册到 hotkey_manager，
  // 默认 Ctrl+Alt+D），而非页面/媒体 _executeShortcutAction 派发——它是唯一一个
  // 走操作系统热键、不经 resolveKeyboard 的 action。设置页据此渲染出可改键行，
  // 修复「app 外查词快捷键没办法设置」。
  globalExternalLookup(ShortcutScope.globalExternal, 'global_external_lookup'),

  // 用户请求：一个键把 Fushi 主窗**唤到前台**并直接落在**查词页**上。
  //
  // 与上面的 globalExternalLookup 是两件不同的事，别合并：
  //   · globalExternalLookup —— 取当前前台程序的选中文本，在**无边框覆盖窗**里出
  //     结果，主窗一动不动（`WS_EX_NOACTIVATE`，刻意不抢焦点）。
  //   · globalExternalOpenLookupPage（本 action）—— 不取任何文本，把**主窗**唤到
  //     前台并切到查词页，让用户自己输入 / 粘贴。
  // 因此它没有「选中什么」这个前提，在任何时刻按都有确定行为。
  //
  // 执行体同样在 GlobalLookupController（globalExternal scope 的动作一律由它读绑定
  // 注册进 hotkey_manager，不经 resolveKeyboard / 页面派发）：唤前台走
  // DesktopLookupService.bringMainWindowToFront（已含 Windows 前台归属判断与任务栏
  // 闪烁清理），落地面走 AppModel.requestHomeDictionaryTab —— 与桌面取词 / 悬浮字幕
  // 点词同一条 `_revealDictionary(carryingPendingLookup: true)` 路径：这是一次**用户
  // 显式发起**的查词，「功能模块 → 查词」关掉的是导航项而不是查词能力，故 tab 不在
  // 时推独立查词路由承载，绝不静默吞掉按键。
  //
  // 键盘-only：鼠标侧键那两个号已被 globalExternalLookup 占（真相源见
  // [allowedMouseButtons]），手柄在 app 外的派发链只有 GlobalExternalLookupRoute
  // 那一条、只认 globalExternalLookup，给了绑定也永不触发。
  globalExternalOpenLookupPage(
    ShortcutScope.globalExternal,
    'global_external_open_lookup_page',
  ),

  // 用户请求（反馈 vTpcneuvAm）：「截屏识字」的全局快捷键。与桌面应用外悬浮球的
  // 「截屏识字」按钮同一个执行体（`AppFloatingBallHost` 的桌面截屏 OCR：截光标所在
  // 显示器 → 冻结层 → 系统 OCR → 点字用全局查词卡查），只是不经球、不必先开应用外
  // 悬浮球。执行体登记在 GlobalLookupController._osHotKeyActions（经
  // `GlobalLookupController.screenOcrHandler` 转给悬浮球宿主）。键盘-only，理由同
  // globalExternalOpenLookupPage。
  globalExternalScreenOcr(
    ShortcutScope.globalExternal,
    'global_external_screen_ocr',
  ),

  // 反馈 uvIcQB5gPG：有声书悬浮字幕的全局快捷键（Fushi 不在前台、用户盯着别的程序
  // 听书时也能控制）。悬浮字幕窗自己的按钮是「上一句 / 播放暂停 / 下一句 / 关闭」，
  // 这里把它们连同「显示 / 隐藏悬浮字幕」与「重播当前句」做成 OS 级热键。
  //
  // 执行体同样登记在 GlobalLookupController._osHotKeyActions（本 scope 的动作一律由
  // 它读绑定注册进 hotkey_manager / GlobalShortcuts portal，不经页面派发）；播放控制
  // 落到 app 级 `AudiobookSession.controller`（悬浮窗按钮走的同一个控制器），显隐落到
  // `AppModel.setFloatingLyricEnabled`（设置页开关的同一个置位入口，窗与意图 pref
  // 原子同步）。没有活动的有声书会话时什么都不做（记日志），不偷偷改 pref。
  //
  // 键盘-only，理由同 globalExternalOpenLookupPage。桌面默认**不绑键**：OS 级热键
  // 全系统吞键（Ctrl+Alt+字母在欧洲键盘上就是 AltGr 字符），不听书的用户不该为它
  // 付这个代价；要用的人在快捷键设置里自己录。
  globalExternalFloatingLyricToggle(
    ShortcutScope.globalExternal,
    'global_external_floating_lyric_toggle',
  ),
  globalExternalAudiobookPlayPause(
    ShortcutScope.globalExternal,
    'global_external_audiobook_play_pause',
  ),
  globalExternalAudiobookPrevSentence(
    ShortcutScope.globalExternal,
    'global_external_audiobook_prev_sentence',
  ),
  globalExternalAudiobookNextSentence(
    ShortcutScope.globalExternal,
    'global_external_audiobook_next_sentence',
  ),
  globalExternalAudiobookReplaySentence(
    ShortcutScope.globalExternal,
    'global_external_audiobook_replay_sentence',
  ),

  // 反馈 N8qzDdzIvD（拍板台「做」）：galgame 台词朗读（TTS）的全局快捷键，方便跟读。
  // 游戏窗口在前台、Fushi 不在前台时也要能按，所以只能是 OS 级热键（本 scope）。
  //
  // 执行体登记在 GlobalLookupController._osHotKeyActions，落到
  // `GalHookTextOverlayController.speakCurrentLine`——台词浮窗「朗读」按钮
  // （`onSpeakLine`）调的同一个方法，热键与按钮行为一致：朗读当前显示的台词，
  // 正在朗读时再按即停止，再按一次从头重读（= 重播）。
  //
  // 只在有台词浮窗的平台注册（`GalHookTextOverlayController.isSupported`，即
  // Windows，见 GlobalLookupController.osHotKeyActionWorksHere）。键盘-only，理由同
  // globalExternalOpenLookupPage：鼠标侧键的 native 触发链只登记了
  // globalExternalLookup 一个消费者。桌面默认不绑键，理由同有声书热键。
  globalExternalGalgameSpeakLine(
    ShortcutScope.globalExternal,
    'global_external_galgame_speak_line',
  ),

  // 反馈 fMicnouU6V（拍板台「做」）：显示 / 隐藏 galgame 台词浮窗（游戏内 overlay）
  // 的全局快捷键。游戏窗口在前台时要能按，所以同样只能是 OS 级热键（本 scope）。
  //
  // 执行体登记在 GlobalLookupController._osHotKeyActions，落到
  // `GalHookTextOverlayController.toggleVisibility`：浮窗可见时走浮窗「关闭」按钮
  // （`onClose`）的同一个 `closeForCurrentSession`（本局不再自动弹），不可见时走
  // 文本钩子页「显示 Hook 浮窗」的同一个 `showManually`。平台门、键盘-only、默认
  // 不绑键的理由与 globalExternalGalgameSpeakLine 相同。
  globalExternalGalgameOverlayToggle(
    ShortcutScope.globalExternal,
    'global_external_galgame_overlay_toggle',
  ),

  // 查词弹窗「上/下一个词条」（用户请求，Yomitan 的 Next/Previous entry）：一次查询
  // 常返回多个词条（.entry），这两个动作把弹窗的词条级焦点（蓝三角 .entry-current）
  // 移到相邻词条并滚进视口。默认 Alt+滚轮下 / Alt+滚轮上，与 Yomitan 手感一致。
  //
  // 执行体不在 Dart 侧：弹窗内容是 WebView，滚轮事件先到 popup.js，故
  // popup_settings_injection 把这两个动作的滚轮绑定注入成
  // `window.__fushiEntryWheelBindings`，popup.js 的 wheel 监听命中即调
  // `fushiFocusDictionaryEntryMove('next'|'prev')`（TODO-1325 #5 part1 已有的能力，
  // 此前只有阅读器选字光标模式下的硬编码 `.` / `,` 能触发，既不可改键也不覆盖
  // 视频/首页/全局查词的弹窗）。
  popupNextEntry(ShortcutScope.dictionaryPopup, 'popup_next_entry'),
  popupPrevEntry(ShortcutScope.dictionaryPopup, 'popup_prev_entry'),

  // 制卡（用户请求：「点那个加号的动作」要有快捷键）。
  // 语义上这个动作属于**弹窗**而非某个页面——同一份 popup.js 同时是 app 内弹窗、app 外裸
  // WebView2 查词窗和浏览器扩展弹窗的实现，加号也只有那一个（`.mine-button`）。故它落在
  // dictionaryPopup scope，一个绑定覆盖三处，而不是给每个页面各开一个「制卡」动作。
  //
  // 执行分工（按**键盘焦点归属**切开，三条路径互斥、绝不双触发 = 绝不重复制卡）：
  //   · app 内（焦点在 Flutter 页）：Dart 侧派发。阅读器沿用既有的
  //     readerCreateCardFromPopup（Never break userspace，默认键与本动作一致）；视频页读
  //     本动作的键盘绑定（见 video_fushi_page 的 _buildVideoShortcuts）。
  //   · app 外（焦点在裸 WebView2 表面）：绑定经 popup_settings_injection 注入成
  //     window.__fushiPopupKeyBindings，由 popup.js 自己判定。
  //   · 浏览器扩展：没有注入通道，吃 popup.js 里的同款内置默认值。
  // in-app 宿主会被显式注入 `null` 关掉 JS 侧判定——那里由 Dart 负责，两边都开就有在
  // 「WebView 键盘桥把同一次按键同时喂给 Flutter 和 JS」时制出两张卡的风险。
  //
  // ⚠️ app 外这一端**实际不可触发**：app 外的查词覆盖窗一律 `WS_EX_NOACTIVATE`
  // （global_lookup_window.cpp OverlayCreateExStyle）——它永不接收键盘焦点，runner 侧
  // 也没有任何键盘转发/钩子，所以本动作在那个表面上**物理上不可能触发**。要覆盖它只有
  // 两条路（去掉 NOACTIVATE = 抢游戏焦点、违背它的设计初衷；或上全局 RegisterHotKey），
  // 都是产品取舍，未做——别把这里的实现说成「app 内 / app 外 / 浏览器都能用」。
  popupMineEntry(ShortcutScope.dictionaryPopup, 'popup_mine_entry'),

  // 手柄重设计 P2：播放第一个可见词条的发音（点既有 `.audio-button`，与制卡同一
  // 「点按钮不另起桥」纪律，JS 入口 `fushiPopupPlayFirstAudio`）。默认只有手柄 Y
  // ——键盘上鼠标点按钮已经够近，而手柄用户没有任何非光标模式的发音入口。
  popupPlayAudio(ShortcutScope.dictionaryPopup, 'popup_play_audio'),

  // 手柄查词模式（ShortcutScope.controllerLookup）。执行体是
  // `ControllerLookupMode._runAction`：模式激活时按本 scope 解析手柄键。
  // 默认键位：十字键挪光标 / 换行、L3 切按词 / 按字、右摇杆 ←/→ 调选区右端、
  // X 制卡、Y 发音、RT / LT 下 / 上一词条、A 进入结果、B 关结果 / 退出模式。
  controllerLookupCursorLeft(
    ShortcutScope.controllerLookup,
    'controller_lookup_cursor_left',
  ),
  controllerLookupCursorRight(
    ShortcutScope.controllerLookup,
    'controller_lookup_cursor_right',
  ),
  controllerLookupLineUp(
    ShortcutScope.controllerLookup,
    'controller_lookup_line_up',
  ),
  controllerLookupLineDown(
    ShortcutScope.controllerLookup,
    'controller_lookup_line_down',
  ),
  controllerLookupToggleGranularity(
    ShortcutScope.controllerLookup,
    'controller_lookup_toggle_granularity',
  ),
  controllerLookupShrinkEnd(
    ShortcutScope.controllerLookup,
    'controller_lookup_shrink_end',
  ),
  controllerLookupExtendEnd(
    ShortcutScope.controllerLookup,
    'controller_lookup_extend_end',
  ),
  controllerLookupMine(
    ShortcutScope.controllerLookup,
    'controller_lookup_mine',
  ),
  controllerLookupPlayAudio(
    ShortcutScope.controllerLookup,
    'controller_lookup_play_audio',
  ),
  controllerLookupNextEntry(
    ShortcutScope.controllerLookup,
    'controller_lookup_next_entry',
  ),
  controllerLookupPrevEntry(
    ShortcutScope.controllerLookup,
    'controller_lookup_prev_entry',
  ),
  controllerLookupEnterResult(
    ShortcutScope.controllerLookup,
    'controller_lookup_enter_result',
  ),
  controllerLookupCloseOrExit(
    ShortcutScope.controllerLookup,
    'controller_lookup_close_or_exit',
  );

  const ShortcutAction(this.scope, this.key);

  final ShortcutScope scope;
  final String key;

  /// 这个动作**真正有派发点**的通道。
  ///
  /// 默认等于 `scope.channels`——绝大多数动作的通道能力就是它所在 scope 的能力。
  /// 但通道能力是按 scope 声明的，个别动作会因此继承到自己根本没有消费者的通道，
  /// 于是出现本文件反复警告的那种状态：**设置里能配、按下去什么都不发生**。
  /// 那比压根没有这个选项更糟——用户会以为是自己配错了。
  ///
  /// 这里是**唯一**的收窄处：设置页读它而不是 `scope.channels`，别在对话框里写特例。
  /// 这个动作在鼠标通道上**真正接得住**的按钮号（DOM `MouseEvent.button` 口径）。
  ///
  /// `null` = 不限（通道里所有按钮都有消费者）。非 null 时设置页的按键录制必须当场
  /// 拒收表外按钮——通道级 gating 只管到「有没有鼠标这条路」，管不到按钮号，于是
  /// 会出现同一个病：**设置里能录、能保存、能回显，按下去什么都不发生**。
  Set<int>? get allowedMouseButtons => switch (this) {
    // app 外全局查词是**不拦截**的（RawInput 只能监听），绑中键(1)/右键(2)等于
    // 「查词 + 前台程序的原有动作同时发生」：右键会同时弹出上下文菜单、中键会
    // 同时触发自动滚动。侧键 3/4 没有这种全系统级默认语义，是唯一能安全共存的
    // 一对，消费侧（`GlobalLookupController._globalMouseTriggerButtons`）也只认
    // 它俩——真相源在这里，那边读它。
    ShortcutAction.globalExternalLookup => const <int>{3, 4},
    _ => null,
  };

  Set<ShortcutChannel> get channels => switch (this) {
    // 右键菜单只有鼠标一条路：`ContextMenuTrigger` 只读鼠标通道，键盘兜底
    // （`global_navigation.dart` 的 `_handleGlobalKey`）只认 globalToggleFullscreen、
    // 其余一律 ignored，手柄同理。它继承 global 的 keyboard+gamepad 就是两条死通道，
    // 而 Windows 键盘上有 Menu 键，用户几乎必然会去试着绑一下。
    ShortcutAction.globalContextMenu => const <ShortcutChannel>{
      ShortcutChannel.mouse,
    },
    // 「置顶并打开查词页」只有键盘一条路：执行体挂在 hotkey_manager 的 OS 热键
    // 上（GlobalLookupController._osHotKeyActions），而本 scope 继承来的另外两条
    // 通道各自只有**一个**消费者、且都只认 globalExternalLookup ——鼠标是 native
    // RawInput 侧键触发（runner 侧只登记那一个按钮号），手柄是进程级单槽
    // `GlobalExternalLookupRoute`。开着它俩就是两条死通道：设置里能录、能保存、
    // 能回显，按下去什么都不发生。
    ShortcutAction.globalExternalOpenLookupPage ||
    ShortcutAction.globalExternalScreenOcr ||
    ShortcutAction.globalExternalFloatingLyricToggle ||
    ShortcutAction.globalExternalAudiobookPlayPause ||
    ShortcutAction.globalExternalAudiobookPrevSentence ||
    ShortcutAction.globalExternalAudiobookNextSentence ||
    ShortcutAction.globalExternalAudiobookReplaySentence ||
    ShortcutAction.globalExternalGalgameSpeakLine ||
    ShortcutAction.globalExternalGalgameOverlayToggle =>
      const <ShortcutChannel>{ShortcutChannel.keyboard},
    // 手柄查词统一（2026-11-22，docs/specs/2026-11-22-gamepad-lookup-unification-design.md）：
    // 手柄只剩 ControllerLookupMode 一套查词，光标模式的三个入口去掉手柄通道（默认
    // 手柄绑定已删；老快照里的自定义手柄绑定在 [FushiShortcutRegistry] 装载时剥掉）。
    // 键盘与鼠标通道照旧。
    ShortcutAction.videoEnterCaret ||
    ShortcutAction.readerEnterCaret ||
    ShortcutAction.readerLookupAtCursor => scope.channels.difference(
      const <ShortcutChannel>{ShortcutChannel.gamepad},
    ),
    _ => scope.channels,
  };

  static ShortcutAction? fromKey(String key) {
    for (final action in values) {
      if (action.key == key) return action;
    }
    return null;
  }

  static List<ShortcutAction> actionsForScope(ShortcutScope scope) {
    return values.where((a) => a.scope == scope).toList(growable: false);
  }
}
