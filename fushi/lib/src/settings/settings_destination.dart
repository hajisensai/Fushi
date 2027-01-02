import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleId;
import 'package:fushi/src/models/module_registry.dart'
    show moduleOfSettingsDestination;
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';

/// 书内快捷面板的分组维度，与全局 [SettingsDestinationId] 正交。
/// 一个设置项可以同时出现在全局某 destination 和书内某 [ReaderGroup]。
///
/// TODO-802/774：原「外观」组（appearance）已删——字体/行高/缩进早已并入
/// [layout]（TODO-774），最后只剩主题选择器，亦并入 [layout]（主题改的也是阅读
/// 显示），外观组整个不再存在。
enum ReaderGroup { layout, behavior, lookup, audiobook }

/// 描述某个 [SettingsItem] 在书内快捷面板里的放置位置。
/// 为 null 表示该项不出现在书内面板（仅全局可见）。
class ReaderPlacement {
  const ReaderPlacement({required this.group, required this.order});

  final ReaderGroup group;

  /// 在所属 [group] 内的升序排序键（仅组内有效，可有间隔）。
  final int order;
}

/// 视频快捷设置面板的分组维度，与全局 [SettingsDestinationId] 正交；与
/// [ReaderGroup] 同款设计。取值对齐 video_quick_settings_sheet 的现有大分类
/// （playback/audio/subtitle/shaders/mpv/danmaku/controls），阶段 B 重写该
/// 面板时按此投影 schema。
enum VideoGroup { playback, audio, subtitle, shaders, mpv, danmaku, controls }

/// 描述某个 [SettingsItem] 在视频快捷面板里的放置位置。
/// 为 null 表示该项不出现在视频面板（仅全局可见）。
class VideoPlacement {
  const VideoPlacement({
    required this.group,
    required this.order,
    this.section,
  });

  final VideoGroup group;

  /// 在所属 [group] 内的升序排序键（仅组内有效，可有间隔）。
  final int order;

  /// 组内小节标题（如 mpv 组的「画质 / 画面几何 / 色彩均衡」）。投影时相邻同名
  /// 条目并入同一个带标题 [SettingsSection]；null = 无题小节（相邻 null 合并）。
  final String? section;
}

typedef SettingsVisibility = bool Function(SettingsContext context);

/// [applicability] 在 [context] 这台设备上是否成立；null = 没有设备事实判据（恒成立）。
bool settingApplies(
  SettingApplicability? applicability,
  SettingsContext context,
) =>
    applicability?.applies(
      SettingApplicabilityInputs(
        modules: context.appModel.moduleVisibility,
        prefs: context.prefs,
      ),
    ) ??
    true;

/// [modules] 在 [context] 这台设备上是否全开着（平台上不存在的模块算关；空 = 不挂模块）。
///
/// 一行 / 一组设置属于某些模块的功能时（`requiresModules:`），显隐读这里；运行时由模块
/// 自己的总闸兜住（模块关掉 = 它的功能入口与后台都不再跑，见 `module_registry.dart` 与
/// `setting_applicability.dart` 的说明），两边读的是同一份 `ModuleVisibility`。
bool settingModulesEnabled(List<ModuleId> modules, SettingsContext context) =>
    modules.isEmpty ||
    modules.every(context.appModel.moduleVisibility.isEnabled);

/// 渲染时求值的副标题。返回 null = 用静态 [SettingsItem.subtitle]。
///
/// 与 [SettingsItem.titleBuilder] 同一条纪律：schema 树按 locale 缓存、构造期求值，
/// 任何运行期状态都不许插进 `subtitle` 字面量（守卫见 settings_schema_cache_test 的
/// 「静态文案逐字不变」）。副标题要随运行期状态变，只能走这个闭包。
typedef SettingsSubtitleBuilder = String? Function(SettingsContext context);
typedef SettingsItemAction = FutureOr<void> Function(SettingsContext context);
typedef SettingsItemBuilder = Widget Function(SettingsContext context);

/// 一个 custom item 渲染成**多行**：返回的每个 widget 在所属分组里各占一行
/// （MD3 各是一张分段卡、Apple 行间画 inset 分隔线），见 [SettingsCustomItem.rows]。
typedef SettingsItemRowsBuilder =
    List<Widget> Function(SettingsContext context);
typedef SettingsValueGetter<T extends Object> =
    T Function(SettingsContext context);
typedef SettingsValueChanged<T extends Object> =
    FutureOr<void> Function(SettingsContext context, T value);
typedef SettingsSwitchGetter = bool Function(SettingsContext context);
typedef SettingsSwitchChanged =
    FutureOr<void> Function(SettingsContext context, bool value);
typedef SettingsDoubleFormatter = String Function(double value);

/// 滑条在运行期的取值范围。上限取决于运行环境（如视口尺寸）的滑条经
/// [SettingsSliderItem.boundsOf] 返回它；record 自带结构相等，渲染签名可直接比较。
typedef SettingsSliderBounds = ({double min, double max, int? divisions});

/// 分页页签里的一页（[SettingsDestination.tabs]）：[id] 对上 [SettingsSection.tab]。
class SettingsDestinationTab {
  const SettingsDestinationTab({required this.id, required this.label});

  final String id;
  final String label;
}

/// 实时预览（[SettingsDestination.preview]）：[tabId] 是当前页签（没有页签时为 null），
/// 预览据此换内容（例如歌词页「背景」页签让预览直接换背景）。预览只展示、不声明设置项。
typedef SettingsPreviewBuilder =
    Widget Function(SettingsContext context, String? tabId);

/// 设置导航里的一页。`final class`：库外不许继承 / 实现——子类的 `super(body: …)`
/// 会是一处「设置项只声明一次」棘轮之外的 body 逃生口，见
/// test/helpers/settings_destination_body_scan.dart。
final class SettingsDestination {
  const SettingsDestination({
    required this.id,
    required this.title,
    required this.icon,
    required this.sections,
    this.summary,
    this.visible,
    this.body,
    this.bodyBeforeSections = false,
    this.bodySearchEntries = const <SettingsBodySearchEntry>[],
    this.bodyFillsViewport = false,
    this.tabs = const <SettingsDestinationTab>[],
    this.preview,
    this.prepare,
  });

  final SettingsDestinationId id;
  final String title;
  final IconData icon;
  final String? summary;
  final SettingsVisibility? visible;
  final List<SettingsSection> sections;

  /// 可选的「整页正文」逃生口：非空时，渲染器在渲染完 [sections] 后把
  /// `body(context)` 接在同一个滚动容器里。用于把原本藏在子级菜单（独立路由
  /// 页）的复杂正文——Anki 设置、Profile 管理——直接平铺进本 destination 详情页，
  /// 消掉一层多余跳转。返回的 widget 必须自带 [AdaptiveSettingsSection] 布局且
  /// **不得**自带脚手架/独立滚动（外层渲染器已提供滚动与内边距）。
  final SettingsItemBuilder? body;

  /// Allows an existing grouped form to precede navigation without nesting its
  /// surfaces inside a synthetic schema row.
  final bool bodyBeforeSections;

  /// 自绘正文的搜索元数据。索引器沿子页路径递归收集；声明 hasRevealTarget 的
  /// 行使用真实 SettingsSearchTarget 定位，其余兼容条目只导航到所在页。
  final List<SettingsBodySearchEntry> bodySearchEntries;

  /// 正文自己管滚动、要占满详情视口（吸顶的工具区 / 两栏左侧导航 / 粘性分组
  /// 标题都依赖这一点——装进外层 SingleChildScrollView 就只能整页一起滚）。
  ///
  /// 只对**推入的独立详情页**（[buildDetailPage]）且没有 schema [sections] 的
  /// destination 生效：此时渲染器保留页头与水平内边距，把 [body] 直接放进剩余
  /// 视口，不再套外层滚动容器。嵌进父级可滚动宿主（shrinkWrap）的场合仍按旧
  /// 契约平铺，因为那里本来就没有可占满的视口。
  final bool bodyFillsViewport;

  /// 分页页签：非空时推入的详情页顶上画一排页签，正文只列 [SettingsSection.tab] 等于
  /// 当前页签的分组（宽屏主从 / 嵌进父级滚动的场合不分页，全部分组照序平铺）。
  /// 只是**展示**上的分页：设置搜索、控制通道、伴屏照旧遍历全部 [sections]，搜索跳到
  /// 某一项时页签自动切到它所在的那页（`SettingsPreviewTabsLayout`）。
  final List<SettingsDestinationTab> tabs;

  /// 实时预览：非空时推入的详情页分成「左边设置 + 右边预览」（窄屏 / 竖屏预览在顶部），
  /// 改设置即时看到效果。预览不是设置正文逃生口——它不声明任何设置项。
  final SettingsPreviewBuilder? preview;

  /// 本页各行（值 / 可见性 / 选项闭包）同步读的内存态若是**异步首载**的，在这里
  /// 声明「等它载完」。设置页自己开着时载完会 refresh 重画；不经设置页、同步建索引
  /// 就读值的入口（控制通道 `config ls|get|set|run|items|reset`、伴屏设置）建索引前
  /// 先 await 它（`prepareSettingsState`），不会在首载落地前读到默认值、也不会拿默认
  /// 值做判断后写盘。子页（[SettingsItem.subPage]）照样会被走到，共用父页状态的
  /// 只在父页声明即可。null = 本页没有异步首载的状态。
  final Future<void> Function(SettingsContext context)? prepare;

  /// 推入的详情页走「页签 + 预览」版面（`SettingsPreviewTabsLayout`）。
  bool get hasPreviewLayout => tabs.isNotEmpty || preview != null;

  /// 只含页签 [tabId] 那些分组的副本（页签只剩这一个，版面就不再画页签条），预览照旧。
  /// 版面切页与覆盖测试逐页遍历都走它。
  SettingsDestination tabPage(String tabId) => SettingsDestination(
    id: id,
    title: title,
    icon: icon,
    summary: summary,
    visible: visible,
    sections: <SettingsSection>[
      for (final SettingsSection section in sections)
        if (section.tab == tabId) section,
    ],
    tabs: <SettingsDestinationTab>[
      for (final SettingsDestinationTab tab in tabs)
        if (tab.id == tabId) tab,
    ],
    preview: preview,
    prepare: prepare,
  );

  /// 第一个含 [itemId] 的分组所在的页签；不在任何页签里为 null。
  String? tabOfItem(String itemId) {
    for (final SettingsSection section in sections) {
      if (section.items.any((SettingsItem item) => item.id == itemId)) {
        return section.tab;
      }
    }
    return null;
  }

  /// [bodyFillsViewport] 真正生效的判据（三个渲染器共用，免得各写一份）。
  bool fillsViewport(SettingsContext context) =>
      bodyFillsViewport && body != null && visibleSections(context).isEmpty;

  /// **一级分类**出不出现（子页用 [isSubPageVisible]）：先看 [id] 归属的模块（唯一归属表 `moduleOfSettingsDestination`，
  /// 模块关掉 = 整条分类不渲染 / 不进搜索索引 / 主从详情不可选，三条渲染路径共用），
  /// 再叠纯展示的 [visible]。模块门由 [id] 派生，不在各分类里另写一份。
  bool isVisible(SettingsContext context) =>
      settingModulesEnabled(<ModuleId>[
        ?moduleOfSettingsDestination(id),
      ], context) &&
      (visible?.call(context) ?? true);

  /// 作为**子页**（[SettingsItem.subPage] / `SettingsDetailPage.subPage`）出不出现：
  /// 只看它自己的 [visible]，不看 [id] 归属的模块。
  ///
  /// 子页的 [id] 是向父分类借的（枚举不为子页扩容），不代表「这一页归那个模块」。模块门
  /// 在通往它的路上已经判过：从分类里进去的，分类不可见时入口行本来就不在；从模块之外的
  /// 入口（媒体服务器管理页、曲库「添加服务器」）进去的，本来就该进得去——按借来的 id 再
  /// 判一次，入口点了就当帧弹回（BUG-5445、反馈 YMXmO5xBn4）。整页要跟别的条件走就写
  /// [visible]，单行要跟模块走就写 `requiresModules:`。
  bool isSubPageVisible(SettingsContext context) =>
      visible?.call(context) ?? true;

  /// 换掉 [body]、其余字段原样保留的副本。替换正文（例如测试里把正文换成接假
  /// 服务器的同一个组件）一律走这里，不按字段手抄——手抄会漏掉
  /// [bodyBeforeSections] 这类影响布局的字段，且以后增删字段不会跟着走。
  ///
  /// 名字刻意唯一（不叫 `copyWith`）：给 destination 换上自绘正文就是一处 body
  /// 逃生口，「设置项只声明一次」棘轮按这个名字逐个数调用点
  /// （test/helpers/settings_destination_body_scan.dart），通用的 `copyWith` 名字
  /// 在没有类型信息的语法树上分不出是不是本类。
  SettingsDestination withReplacedBody(SettingsItemBuilder body) {
    return SettingsDestination(
      id: id,
      title: title,
      icon: icon,
      sections: sections,
      summary: summary,
      visible: visible,
      body: body,
      bodyBeforeSections: bodyBeforeSections,
      bodySearchEntries: bodySearchEntries,
      bodyFillsViewport: bodyFillsViewport,
      tabs: tabs,
      preview: preview,
      prepare: prepare,
    );
  }

  List<SettingsSection> visibleSections(SettingsContext context) {
    return sections
        .where((SettingsSection section) => section.isVisible(context))
        .map((SettingsSection section) => section.visibleCopy(context))
        .where((SettingsSection section) => section.items.isNotEmpty)
        .toList(growable: false);
  }
}

/// [SettingsDestination.bodySearchEntries] 的一条：body 逃生口正文里某个设置行
/// 的搜索元数据（标题用与正文行一致的 i18n 文案；[subtitle] 参与元数据打分）。
/// [visible] 为 null 表示恒可搜；否则与渲染同款谓词求值，平台/状态下不显示的
/// 行不会进搜索索引。
class SettingsBodySearchEntry {
  const SettingsBodySearchEntry({
    required this.id,
    required this.title,
    this.subtitle,
    this.visible,
    this.hasRevealTarget = false,
  });

  /// 全局唯一 id（如 `card_creation.anki.deck`），与真实正文挂点使用相同身份。
  final String id;
  final String title;
  final String? subtitle;
  final SettingsVisibility? visible;

  /// True only when the real body row is wrapped in SettingsSearchTarget.
  final bool hasRevealTarget;

  bool isVisible(SettingsContext context) => visible?.call(context) ?? true;
}

/// 测试钩子：为 true 时，渲染器忽略每个 section 的 [SettingsSection.collapsedByDefault]，
/// 把所有可折叠 section 一律按展开渲染。默认折叠会把折叠 section 的行移出 widget 树，
/// 而 `settings_schema_coverage_test` 以 Tab 焦点遍历逐行驱动——够不到的行会被静默跳过、
/// 削弱这道覆盖守卫。凡「枚举/驱动全部设置行」的测试须在 setUp 里置 true、tearDown 复位。
bool debugSettingsForceExpandAllSections = false;

/// Core controls remain visible; secondary groups explicitly opt into folding.
enum SettingsSectionPresentation { alwaysExpanded, expanded, collapsed }

class SettingsSection {
  const SettingsSection({
    required this.items,
    this.id,
    this.title,
    this.footer,
    this.footerBuilder,
    this.visible,
    this.applicability,
    this.requiresModules = const <ModuleId>[],
    bool collapsedByDefault = false,
    SettingsSectionPresentation? presentation,
    this.summaryBuilder,
    this.liveListenable,
    this.tab,
  }) : presentation =
           presentation ??
           (collapsedByDefault
               ? SettingsSectionPresentation.collapsed
               : SettingsSectionPresentation.alwaysExpanded),
       assert(footer == null || footerBuilder == null),
       _unfiltered = null;

  /// [visibleCopy] 的产物：记住过滤前的分组，[liveListenable] 触发时据此重新
  /// 求值行级可见性（被过滤掉的行要能重新出现）。
  const SettingsSection._filtered({
    required this.items,
    required this.presentation,
    required SettingsSection unfiltered,
    this.id,
    this.title,
    this.footer,
    this.footerBuilder,
    this.visible,
    this.applicability,
    this.requiresModules = const <ModuleId>[],
    this.summaryBuilder,
    this.liveListenable,
    this.tab,
  }) : _unfiltered = unfiltered;

  /// Stable identity independent of translated titles or visible row positions.
  final String? id;
  final SettingsSectionPresentation presentation;
  final SettingsSubtitleBuilder? summaryBuilder;

  final String? title;
  final String? footer;

  /// 组尾说明取决于运行期状态时用它（返回 null = 不显示），与 [footer] 二选一。
  /// 状态不经 `SettingsContext.refresh` 变化的，配 [liveListenable] 一起声明。
  final SettingsSubtitleBuilder? footerBuilder;
  final SettingsVisibility? visible;

  /// 整组在这台设备上起不起作用（[SettingApplicability]）：显隐由它派生，再叠 [visible]。
  /// 分组里各行的运行时生效值经同一个判据读（见 `setting_applicability.dart`）。
  final SettingApplicability? applicability;

  /// 整组属于哪些模块的功能（全开着才显示）。见 [settingModulesEnabled]。
  final List<ModuleId> requiresModules;
  final List<SettingsItem> items;

  /// 渲染用的组尾说明（[footerBuilder] 优先于静态 [footer]）。
  String? resolveFooter(SettingsContext context) =>
      footerBuilder != null ? footerBuilder!(context) : footer;

  /// 本分组的行（标题 / 副标题 / 值 / 行级可见性）读的**外部事件源**——不是设置
  /// 偏好、不经 `SettingsContext.refresh` 变化的运行期状态（错误 / 调试日志条数、
  /// galgame hook 异步报上来的准入、推荐包下载阶段……）。渲染层订阅它，变化时
  /// **只重建本分组**（并按 [visibleCopy] 重算行级可见性）。
  ///
  /// 此前这类状态由设置宿主页整页 setState 刷新：调试日志开着时每条 debugPrint
  /// 都把整页设置行重建一遍，日志一刷屏设置页就逐帧掉帧。
  ///
  /// 限制：只能增删本分组里的行，分组本身至少要有一行恒可见（整组的出现 /
  /// 消失仍由宿主重建决定）。
  final Listenable? Function(SettingsContext context)? liveListenable;

  /// 所属页签（[SettingsDestination.tabs] 的 id）；页面没有页签时为 null。
  final String? tab;

  final SettingsSection? _unfiltered;

  /// 旧调用点的兼容读取；新代码显式使用 presentation。折叠仅影响展示，
  /// 搜索可临时展开，业务配置值不受影响。
  bool get collapsedByDefault =>
      presentation == SettingsSectionPresentation.collapsed;

  bool isVisible(SettingsContext context) =>
      settingModulesEnabled(requiresModules, context) &&
      settingApplies(applicability, context) &&
      (visible?.call(context) ?? true);

  /// 换掉行、其余声明（标题 / 组尾说明 / 可见性 / 折叠形态 / 摘要 / 事件源）原样
  /// 保留的副本。投影页（快捷面板等）改行时一律用它，不手抄字段——手抄会在分组
  /// 新增字段时静默丢掉它（曾丢 [liveListenable]）。
  SettingsSection withItems(List<SettingsItem> items) => SettingsSection(
    id: id,
    title: title,
    footer: footer,
    footerBuilder: footerBuilder,
    visible: visible,
    applicability: applicability,
    requiresModules: requiresModules,
    presentation: presentation,
    summaryBuilder: summaryBuilder,
    liveListenable: liveListenable,
    tab: tab,
    items: items,
  );

  SettingsSection visibleCopy(SettingsContext context) {
    final SettingsSection source = _unfiltered ?? this;
    return SettingsSection._filtered(
      unfiltered: source,
      id:
          source.id ??
          (source.items.isEmpty ? null : 'section.${source.items.first.id}'),
      title: source.title,
      footer: source.footer,
      footerBuilder: source.footerBuilder,
      visible: source.visible,
      applicability: source.applicability,
      requiresModules: source.requiresModules,
      presentation: source.presentation,
      summaryBuilder: source.summaryBuilder,
      liveListenable: source.liveListenable,
      tab: source.tab,
      items: source.items
          .where((SettingsItem item) => item.isVisible(context))
          .toList(growable: false),
    );
  }
}

sealed class SettingsItem {
  const SettingsItem({
    required this.id,
    required this.title,
    this.titleBuilder,
    this.subtitle,
    this.subtitleBuilder,
    this.icon,
    this.visible,
    this.visibleParentId,
    this.applicability,
    this.requiresModules = const <ModuleId>[],
    this.reader,
    this.video,
  });

  final String id;

  /// 静态标题。schema 树按 locale 缓存（见 settings_schema.dart 的
  /// `_SettingsSchemaCache`），故本字段在**构造期**求值一次——它只能是 i18n 常量，
  /// 不得插值任何运行期状态。标题要随状态变（计数、当前值），用 [titleBuilder]。
  final String title;

  /// 渲染时求值的标题；非空时覆盖 [title]。
  ///
  /// 存在的理由：`title` 是这个数据结构里唯一「只能构造期求值」的字段，而
  /// `value` / `visible` / `onChanged` 全是渲染时求值的闭包。诊断分区那三行
  /// （错误日志 / 崩溃转储 / 调试日志）需要在标题里带实时条数，此前只能靠
  /// 「每次 build 重建整棵 schema」来刷新——这正是全量重建的成因之一，而且顺带让
  /// 崩溃转储行每帧做一次同步目录扫描。补上这个闭包后标题与其它字段对称，动态
  /// 标题在渲染时算、缓存树保持纯净。
  ///
  /// 目前 [SettingsNavigationItem] / [SettingsStatusItem] / [SettingsSliderItem]
  /// 透传（滑条：无字幕句子音频的窗口滑条按模式在「窗口长度 / 最长」间换标题）；
  /// 其它 item 类型需要时照此加 `super.titleBuilder` 即可。
  final SettingsValueGetter<String>? titleBuilder;

  final String? subtitle;

  /// 渲染时求值的副标题；返回非 null 时覆盖 [subtitle]。见 [SettingsSubtitleBuilder]。
  ///
  /// 目前 [SettingsSwitchItem] / [SettingsActionItem] / [SettingsSegmentedItem] /
  /// [SettingsSliderItem] 等透传（游戏内查词要按 hook 报上来的准入状态说明为什么开关
  /// 被灰了，并把游戏 exe 摘要摆出来）；其它 item 类型需要时照此加
  /// `super.subtitleBuilder`。
  final SettingsSubtitleBuilder? subtitleBuilder;

  final IconData? icon;
  final SettingsVisibility? visible;

  /// [visible] 取决于哪一行（父开关 / 父选项）的 id：父项关着时本行隐藏。
  ///
  /// 只供说明，不参与求值：页面上父项就在旁边，控制通道（`config set` / AI）看不到
  /// 上下文，靠它在拒绝写隐藏行时报出要先改哪一项（`settingsHiddenRejection`）。
  final String? visibleParentId;

  /// 这一行在这台设备上起不起作用（[SettingApplicability]）：显隐由它派生，再叠 [visible]
  /// （纯展示条件）。声明了它的设置，运行时一律经 [SettingApplicability.effective] 读生效值，
  /// 不读存着的原值——藏起来的开关不能照样起作用。
  final SettingApplicability? applicability;

  /// 这一行属于哪些模块的功能（全开着才显示）：放在别的分类里的模块设置（如「通用」里的
  /// 「听歌计入学习」属于音乐）用它声明归属，不在 [visible] 里手拼模块判据。见
  /// [settingModulesEnabled]。
  final List<ModuleId> requiresModules;

  /// 书内快捷面板放置；null = 仅全局可见。
  final ReaderPlacement? reader;

  /// 视频快捷面板放置；null = 不出现在视频面板。
  final VideoPlacement? video;

  bool isVisible(SettingsContext context) =>
      settingModulesEnabled(requiresModules, context) &&
      settingApplies(applicability, context) &&
      (visible?.call(context) ?? true);

  /// 渲染 / 搜索展示用的标题：有 [titleBuilder] 就用它，否则用静态 [title]。
  String resolveTitle(SettingsContext context) =>
      titleBuilder?.call(context) ?? title;

  /// 渲染 / 搜索展示用的副标题：有 [subtitleBuilder] 且它给了值就用它，否则用静态
  /// [subtitle]。
  String? resolveSubtitle(SettingsContext context) =>
      subtitleBuilder?.call(context) ?? subtitle;

  /// 本行推入的子 schema 页：设置搜索、控制通道索引、伴屏、快捷面板投影、凭据
  /// 地址分组都只经这一个入口走进子页（[SettingsNavigationItem.child] 与自绘
  /// 入口行 [SettingsCustomItem.child]）。null = 本行没有子页。
  SettingsDestination Function()? get subPage => null;

  /// 本行的值在控制通道上的读写（`fushi_cli config get/set`），给值闭包不是
  /// 开关 / 分段 / 滑杆那几种标准形态的行用：自绘行（[SettingsCustomItem.cliValue]）
  /// 与「点开选择器选一个值」的导航行（[SettingsNavigationItem.cliValue]）。值只在
  /// 拥有它的这一行上声明一次——选择器的回调与 [SettingsCliValue.write] 调同一个
  /// 写入函数，不另在操作层登记一份（架构重构 O3）。null = 本行没有可直接读写的值。
  SettingsCliValue? get cliValue => null;

  /// 本行在控制通道上可执行的动作（`fushi_cli config run`）：动作行的
  /// [SettingsActionItem.cli]，与行尾带按钮 / 菜单的自绘行的
  /// [SettingsCustomItem.cliAction]。索引、`config run` 与覆盖守卫只经这一个入口读，
  /// 不按行的形态分两套。null = 本行没有可执行的动作。
  SettingsCliAction? get cliAction => null;
}

class SettingsNavigationItem extends SettingsItem {
  const SettingsNavigationItem({
    required super.id,
    required super.title,
    super.titleBuilder,
    this.builder,
    this.onTap,
    this.child,
    this.showIcon = false,
    this.cliValue,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  }) : assert(builder != null || onTap != null || child != null);

  final WidgetBuilder? builder;
  final SettingsItemAction? onTap;

  /// 子 schema 页：点本行推一个与顶层分类同一套详情壳的 [SettingsDestination]
  /// （`SettingsDetailPage.subPage`）。与 [builder] / [SettingsDestination.body]
  /// 逃生口的区别：子页的行是真正的 schema item——进设置搜索索引（命中后先进父页
  /// 再推子页定位）、进焦点覆盖遍历，不需要 `bodySearchEntries` 手工登记。
  ///
  /// 子页共用父分类的 [SettingsDestination.id]（枚举不为子页扩容）；它靠本闭包而非
  /// id 取新鲜树，所以闭包必须是零参、构造期只读 i18n 常量（与顶层分类同一条
  /// `settings_schema_cache_test` 纪律）。
  final SettingsDestination Function()? child;
  final bool showIcon;

  /// 点本行打开选择器选一个值（内容语言、输入法语言…）时，这个值在控制通道上的
  /// 读写；[onTap] 里选择器的回调与 [SettingsCliValue.write] 调同一个写入函数。
  @override
  final SettingsCliValue? cliValue;

  @override
  SettingsDestination Function()? get subPage => child;
}

/// 只读状态行：图标 + 标题 + 状态文本 + 可选一个行尾动作按钮。
///
/// 存在的理由：设置页里「当前账号 / 服务在跑在哪个端口 / 此项已挪到别处」这类
/// 指路与状态行此前只能用 [SettingsCustomItem] 手拼 `AdaptiveSettingsRow`——四处
/// 各写一份、且默认进不了搜索。收成一等 item 后渲染、搜索、焦点遍历都走框架。
/// 状态文本随运行期变化时用 [subtitleBuilder]；无动作时整行不可点。
class SettingsStatusItem extends SettingsItem {
  const SettingsStatusItem({
    required super.id,
    required super.title,
    super.titleBuilder,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
    this.actionLabel,
    this.onAction,
    this.actionVisible,
  }) : assert(
         (actionLabel == null) == (onAction == null),
         'actionLabel 与 onAction 必须同时给或同时不给',
       ),
       assert(
         actionVisible == null || onAction != null,
         'actionVisible 只对带动作的状态行有意义',
       );

  /// 行尾动作按钮文案；null = 无按钮。
  final String? actionLabel;
  final SettingsItemAction? onAction;

  /// 渲染时求值的动作可见性；返回 false 时本行按纯状态行渲染（无按钮、不进焦点）。
  /// null = 有动作就恒显示。用于「只在某状态下才有意义」的动作（如空 key 才给
  /// 「生成密钥」）。
  final SettingsVisibility? actionVisible;

  /// 当前上下文下实际生效的动作；[actionVisible] 判否时为 null。
  SettingsItemAction? resolveAction(SettingsContext context) =>
      (actionVisible?.call(context) ?? true) ? onAction : null;
}

class SettingsActionItem extends SettingsItem {
  const SettingsActionItem({
    required super.id,
    required super.title,
    required this.onTap,
    this.destructive = false,
    this.cli,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  });

  final SettingsItemAction onTap;

  /// true = 不可撤销的危险动作（清空 / 删除 / 重置），渲染成 error 色调的
  /// 危险操作行（settings_kit 的 SettingsDangerRow）。只影响外观，确认框仍由
  /// [onTap] 自己负责。
  final bool destructive;

  /// 控制通道（`fushi_cli config run`）上怎么执行这个动作。[onTap] 常带确认框 /
  /// 选择器 / 文件选择器，CLI 不能去弹主窗口对话框，所以每个动作都要声明：
  /// 直接跑 onTap（无交互）、带参数的入口，或「只是打开界面，用别的命令」。
  /// 守卫：`test/settings/settings_cli_action_coverage_test.dart`。
  final SettingsCliAction? cli;

  @override
  SettingsCliAction? get cliAction => cli;
}

/// 控制通道动作 / 列表操作的一个参数（CLI：`--arg name=value`，单参数可用
/// `--value`）。
class SettingsCliParam {
  const SettingsCliParam(
    this.name, {
    required this.help,
    this.required = true,
    this.path = false,
    this.secret = false,
  });

  final String name;

  /// 给 CLI 用户看的一句说明（含写法）。
  final String help;
  final bool required;

  /// 本机路径：CLI 侧转绝对路径，app 侧要求绝对路径。
  final bool path;

  /// 凭据（密码 / token / API key）：只收 CLI 的 `--secret-stdin` /
  /// `--secret-from-env`，不收命令行明文。
  final bool secret;
}

/// 控制通道执行体：[args] 已按 [SettingsCliAction.params] 校验过必填项；返回值
/// （可 JSON 编码）进应答。参数不合法时抛 [ArgumentError] / [FormatException]
/// （控制通道映射成 400）。
typedef SettingsCliRun =
    Future<Object?> Function(SettingsContext context, Map<String, String> args);

/// [SettingsActionItem.cli]：动作在控制通道上的执行方式。
class SettingsCliAction {
  /// 带参数的无交互入口（把 [SettingsActionItem.onTap] 里对话框收集的值改成
  /// 参数传入）。[confirm] = 破坏性，CLI 必须带 `--yes`。
  const SettingsCliAction({
    required SettingsCliRun this.run,
    this.params = const <SettingsCliParam>[],
    this.confirm = false,
    this.confirmWhen,
    this.offPageRunnable = false,
  }) : unsupportedHint = null,
       sameAsTap = false;

  /// [SettingsActionItem.onTap] 本身没有任何对话框 / 选择器：CLI 直接调它。
  const SettingsCliAction.tap({
    this.confirm = false,
    this.offPageRunnable = false,
  }) : run = null,
       params = const <SettingsCliParam>[],
       confirmWhen = null,
       unsupportedHint = null,
       sameAsTap = true;

  /// 这个动作只是打开页面 / 外部界面，没有能在这里完成的业务；[hint] 指向
  /// 完成同一件事的 CLI 命令（或说明为何只能在界面里做）。
  const SettingsCliAction.unsupported(String hint)
    : run = null,
      params = const <SettingsCliParam>[],
      confirm = false,
      confirmWhen = null,
      offPageRunnable = false,
      unsupportedHint = hint,
      sameAsTap = false;

  final SettingsCliRun? run;
  final List<SettingsCliParam> params;
  final bool confirm;

  /// 只有部分参数组合是破坏性的（同一行既能查状态又能删除）：按已校验的参数判断
  /// 这一次要不要 `--yes`。与 [confirm] 取或。
  final bool Function(Map<String, String> args)? confirmWhen;

  /// 这一次（[args] 已按 [params] 校验）是否需要确认。
  bool needsConfirm(Map<String, String> args) =>
      confirm || (confirmWhen?.call(args) ?? false);

  final bool sameAsTap;
  final String? unsupportedHint;

  /// 行只在某个页面里可见，但动作写的是全局偏好、离开页面执行同样有效：控制
  /// 通道不按行可见性拒绝（同 [SettingsCliValue.offPageWritable]）。
  final bool offPageRunnable;
}

/// [SettingsCustomItem.cliValue]：自绘行在控制通道上的单值读写（颜色、多行
/// 文本、可序列化的布局 JSON…），`fushi_cli config get/set` 直接可用。
class SettingsCliValue {
  const SettingsCliValue({
    required this.read,
    required this.write,
    this.help,
    this.options,
    this.offPageWritable = false,
  });

  /// 值的写法由 [codec] 编解码：[read] 取偏好值、[write] 收偏好值（与该行界面回调
  /// 调的是同一个写入函数）。写法不合法时以失败的 Future 报出（与其它 write 同一
  /// 契约），不同步抛。
  SettingsCliValue.coded({
    required String Function(SettingsContext context) read,
    required Future<void> Function(SettingsContext context, String stored)
    write,
    required SettingsCliCodec codec,
    this.offPageWritable = false,
  }) : read = ((SettingsContext c) => codec.show(read(c))),
       write = ((SettingsContext c, String raw) async =>
           write(c, codec.parse(raw))),
       help = codec.help,
       options = ((SettingsContext _) => codec.options());

  /// 行本身只在某个页面里可见（如只在播放页快捷面板出现），但值是全局偏好、
  /// 离开那个页面写入同样有效（下次进入生效）：控制通道不按行可见性拒绝。
  final bool offPageWritable;

  /// 当前值的文本形式（与 [write] 收的写法同形）。
  final String Function(SettingsContext context) read;

  /// 写入；写法不合法时抛 [ArgumentError] / [FormatException]（→ 400）。
  final Future<void> Function(SettingsContext context, String raw) write;

  /// 写法说明（如 `#AARRGGBB 或 theme`）。
  final String? help;

  /// 可选值（有固定取值集时）。
  final List<String> Function(SettingsContext context)? options;
}

/// 一种值写法的编解码（偏好值 ↔ CLI 写法），多行共用同一份写法时交给
/// [SettingsCliValue.coded]。是记录类型：声明写法的文件不必 import 本文件（本文件经
/// [SettingsContext] 连到 AppModel，写法文件反向连过来就进了 AppModel 的大 import 环，
/// 见 `import_cycle_guard_test.dart`）。
typedef SettingsCliCodec = ({
  /// 偏好值 → CLI 写法。
  String Function(String stored) show,

  /// CLI 写法 → 偏好值；不合法时抛 [ArgumentError] / [FormatException]（→ 400）。
  String Function(String raw) parse,

  /// 可写的取值。
  List<String> Function() options,

  /// 写法说明。
  String help,
});

/// 非偏好列表由实际写入者生成本机回执，载荷与面向用户的新增结果分开。
typedef SettingsListCreationUndo = ({
  Future<Object?> Function(
    SettingsContext context,
    Map<String, String> fields,
    Map<String, Object?> receipt,
  )
  add,
  Future<bool> Function(SettingsContext context, Map<String, Object?> receipt)
  restore,
});

/// [SettingsCustomItem.cliList]：可增删的记录列表在控制通道上的操作
/// （`fushi_cli config items ls|add|set|rm <key>`）。每条记录必须带 `id` 字段。
class SettingsCliList {
  const SettingsCliList({
    required this.list,
    this.creationUndo,
    this.add,
    this.update,
    this.remove,
    this.fields = const <SettingsCliParam>[],
    this.offPageWritable = false,
  });

  /// 同 [SettingsCliValue.offPageWritable]。
  final bool offPageWritable;

  final Future<List<Map<String, Object?>>> Function(SettingsContext context)
  list;

  /// 不提供时走偏好写入事务，按真正写入的键与行版本核对。
  final SettingsListCreationUndo? creationUndo;

  /// 新增一条；返回新记录（含 id）。
  final Future<Object?> Function(
    SettingsContext context,
    Map<String, String> fields,
  )?
  add;

  /// 改一条（只改给出的字段）。
  final Future<Object?> Function(
    SettingsContext context,
    String id,
    Map<String, String> fields,
  )?
  update;

  final Future<void> Function(SettingsContext context, String id)? remove;

  /// add / update 收的字段说明。
  final List<SettingsCliParam> fields;
}

class SettingsSwitchItem extends SettingsItem {
  const SettingsSwitchItem({
    required super.id,
    required super.title,
    required this.value,
    required this.onChanged,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
    this.defaultValue,
    this.enabled,
    this.userOnly = false,
  });

  final SettingsSwitchGetter value;
  final SettingsSwitchChanged onChanged;

  /// 只能由用户自己拨（设置页、`fushi_cli config set`）：AI 助手的 `settings.set`
  /// 读得到、写不进去（路由按 `CtlCall.fromModel` 拒）。只给**授权类**开关用（例如
  /// 「允许已配对设备使用 AI 助手」）——这种开关要是 AI 自己能拨，「用户显式打开」
  /// 就不成立了。
  final bool userOnly;

  /// 渲染时求值的可交互性；null / 返回 true = 可操作，false = 置灰禁用（值照旧显示）。
  ///
  /// 只用于「这个偏好在当前**设置组合**下不生效」（例如翻页动画只在翻页模式生效），
  /// 说明原因走 [subtitleBuilder]。**不要**拿运行期能力（本局游戏用不了等）禁用开关——
  /// 那是用户意图与会话能力两件正交的事（见 settings_schema_game.dart 的说明）。
  final SettingsSwitchGetter? enabled;

  bool isEnabled(SettingsContext context) => enabled?.call(context) ?? true;

  /// 出厂默认值；非 null 时渲染层在值偏离默认时标「已改过」并提供单项恢复默认
  /// （见 settings_kit 的 settingsResetSpecFor）。只是 UI 元数据，与持久化无关——
  /// 必须与读取端的默认一致，能引用 `PrefKey.defaultValue` 就不要再写一份字面量；
  /// settings_catalog_export_test.dart 在全新安装状态下核对每一行。
  final bool? defaultValue;
}

class SettingsSegmentOption<T extends Object> {
  const SettingsSegmentOption({
    required this.value,
    required this.label,
    this.icon,
    this.tooltip,
  });

  final T value;
  final String label;
  final IconData? icon;
  final String? tooltip;
}

/// 「偏好没存值 = 跟出厂默认走」的设置行的存值判据（[SettingsSegmentedItem.storedChoice]）。
///
/// 这类行「显式选了默认值」与「没选过」看上去一样，但以后出厂默认一改，前者钉在旧值、
/// 后者跟着变；页级「恢复本页默认」靠 [isStored] 把前者也列出来并删掉（HBK-AUDIT-235）。
class SettingsStoredChoice {
  const SettingsStoredChoice({required this.isStored, required this.clear});

  /// 偏好里是否存了这一行的显式值。
  final SettingsSwitchGetter isStored;

  /// 删掉显式值（回到跟出厂默认走）。
  final Future<void> Function(SettingsContext context) clear;
}

class SettingsSegmentedItem<T extends Object> extends SettingsItem {
  const SettingsSegmentedItem({
    required super.id,
    required super.title,
    super.titleBuilder,
    required this.options,
    required this.selected,
    required this.onChanged,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
    this.controlBelow = true,
    this.dropdown = false,
    this.intensity = false,
    this.defaultValue,
    this.defaultValueBuilder,
    this.storedChoice,
    this.enabled,
    this.optionsBuilder,
    this.fromSwitch,
    this.legacyTokens,
    this.userOnly = false,
  }) : assert(
         defaultValueBuilder == null || storedChoice != null,
         '出厂默认随别的设置变的行必须声明 storedChoice：恢复默认要删掉自己的'
         '偏好回到「跟着走」，不能把此刻的默认值钉成手选',
       );

  /// 只能由用户自己改（同 [SettingsSwitchItem.userOnly]）。
  final bool userOnly;

  /// 出厂默认选项；语义同 [SettingsSwitchItem.defaultValue]。
  final T? defaultValue;

  /// 出厂默认随别的设置变（没选过时跟着另一项走）的行用它代替 [defaultValue]：
  /// 渲染时求值，「已改过」对照的是此刻真实生效的默认。读一律走 [defaultValueFor]。
  final SettingsValueGetter<T>? defaultValueBuilder;

  /// 「没存值 = 跟出厂默认走」的行声明它：偏好有没有显式存值 + 怎么删掉。
  ///
  /// 声明了它，恢复默认就是删值（回到「跟着走」），而不是把此刻的默认值钉成手选；
  /// 值与默认相同但显式存过的（先改走、再手动选回默认值）也算可恢复——见
  /// [SettingsResetSpec.pinnedAtDefault]。null = 恢复默认把 [defaultValueFor] 的值
  /// 经 [onChanged] 写回（存不存值对这类行没有区别）。[defaultValueBuilder] 行必填。
  final SettingsStoredChoice? storedChoice;

  /// 此刻的出厂默认；null = 没声明默认（不参与恢复默认）。
  T? defaultValueFor(SettingsContext context) =>
      defaultValueBuilder?.call(context) ?? defaultValue;

  /// 可交互性；语义同 [SettingsSwitchItem.enabled]（false = 整条分段置灰）。
  final SettingsSwitchGetter? enabled;

  bool isEnabled(SettingsContext context) => enabled?.call(context) ?? true;

  /// 全部可能的选项（静态值域）：恢复默认的标签格式化按它查。
  final List<SettingsSegmentOption<T>> options;

  /// 渲染时求值的**此刻可选**选项；null = 恒为 [options]。用于值域随设置组合变化的
  /// 行（启动页只能从已开启的模块里选）。渲染、设置搜索、ctl 一律读 [optionsFor]。
  final List<SettingsSegmentOption<T>> Function(SettingsContext context)?
  optionsBuilder;

  List<SettingsSegmentOption<T>> optionsFor(SettingsContext context) =>
      optionsBuilder?.call(context) ?? options;

  final SettingsValueGetter<T> selected;
  final SettingsValueChanged<T> onChanged;

  /// 从开关改成多选一的行声明它：旧的 true / false 写入（`config set`、控制接口）对应哪一项。
  /// 声明了它的行，选项 token 不能与布尔写法（on / off……）撞成别的意思。
  final T Function(bool value)? fromSwitch;

  /// 选项改过名的行声明它：旧选项名（写在脚本 / 命令行里的 token）对应现在哪一项。
  final Map<String, T>? legacyTokens;

  final bool controlBelow;

  /// true = 渲染成下拉单选（AdaptiveSettingsPickerRow）而非分段条。用于标签长 /
  /// 选项多、分段条在窄 pane 只能横向滚动裁断的行（TODO-209 沉浸模式四态、mpv
  /// 解码/几何/声道等）；数据模型不变，仅换行控件。
  final bool dropdown;

  /// true = 渲染成分档的强度滑条：选项按从弱到强排列时用。数据模型不变，仅换行控件。
  final bool intensity;

  /// 渲染器持有的是 `SettingsSegmentedItem<Object>`，静态读 [onChanged]（实际签名
  /// `(ctx, T)`）会因函数参数逆变抛 `_TypeError`——故在真实 [T] 上下文里转回再调。
  FutureOr<void> dispatchChange(SettingsContext context, Object value) =>
      onChanged(context, value as T);
}

class SettingsSliderItem extends SettingsItem {
  const SettingsSliderItem({
    required super.id,
    required super.title,
    required this.value,
    required this.onChanged,
    super.titleBuilder,
    super.subtitle,
    super.subtitleBuilder,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.step,
    this.titleReadout = false,
    this.commitOnRelease = false,
    this.defaultValue,
    this.defaultValueBuilder,
    this.boundsOf,
    this.stepButtons = false,
  }) : assert(
         !commitOnRelease || onChangeEnd == null,
         'commitOnRelease 滑条松手统一走 onChanged 提交，不得再声明 onChangeEnd',
       );

  final double Function(SettingsContext context) value;
  final double min;
  final double max;
  final int? divisions;
  final SettingsDoubleFormatter? label;
  final SettingsValueChanged<double> onChanged;
  final SettingsValueChanged<double>? onChangeEnd;

  /// 键盘 / 手柄左右键单按步进（覆盖默认的「一档 divisions」步进）。
  /// 用于拖动档位（细）与按键步进（粗）需要解耦的滑条。
  final double? step;

  /// 为 true 时渲染器在标题后追加实时读数 `(label(value))`，如「音量 (95%)」。
  /// [title] 本身保持裸标题不变（焦点遍历 / 覆盖测试以裸标题为身份 key）。
  final bool titleReadout;

  /// 为 true 时拖动只更新渲染层本地预览值（跟手 + 读数实时），松手才把最终值经
  /// [onChanged] 提交一次。用于写穿成本高（BUG-963：播放页逐 tick 写穿触发全页
  /// rebuild 掉帧）且拖动过程无实时预览意义的滑条；键盘/手柄步进仍每按即提交。
  /// 与 [onChangeEnd] 互斥（松手提交统一走 [onChanged]）。
  final bool commitOnRelease;

  /// 出厂默认值；语义同 [SettingsSwitchItem.defaultValue]。
  final double? defaultValue;

  /// 出厂默认值随运行环境变化时的取值（例：界面大小的出厂值是首启按视口种子的
  /// 自动值）。非 null 时优先于 [defaultValue]，「已修改」判定与「恢复默认」都经
  /// [defaultValueFor] 取，口径唯一。
  final double Function(SettingsContext context)? defaultValueBuilder;

  /// 本滑条在 [context] 下的出厂默认值。
  double? defaultValueFor(SettingsContext context) =>
      defaultValueBuilder?.call(context) ?? defaultValue;

  /// 为 true 时滑块两端带「−」「＋」步进钮（同一个设置项、同一份范围，不另立步进项）。
  final bool stepButtons;

  /// 运行期取值范围；非 null 时覆盖静态 [min] / [max] / [divisions]。用于上限随
  /// 运行环境变化的滑条（例：视频字幕字号上限随视口短边放大，反馈 CcT_7VQIQr）。
  /// 渲染器、设置索引（CLI / AI）与副屏一律经 [resolveBounds] 取范围，不直读
  /// [min] / [max]——否则同一滑条在不同入口可调范围分叉。
  final SettingsSliderBounds Function(SettingsContext context)? boundsOf;

  /// 本滑条在 [context] 下的实际取值范围（[boundsOf] 优先，缺省回退静态值）。
  SettingsSliderBounds resolveBounds(SettingsContext context) =>
      boundsOf?.call(context) ?? (min: min, max: max, divisions: divisions);
}

class SettingsStepperItem extends SettingsItem {
  const SettingsStepperItem({
    required super.id,
    required super.title,
    required this.value,
    required this.step,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    super.subtitle,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
    this.defaultValue,
    this.inputDecimals,
  });

  /// 出厂默认值；语义同 [SettingsSwitchItem.defaultValue]。
  final double? defaultValue;

  /// 非 null 时读数可点开直接输入数值，保留这么多位小数（见
  /// [AdaptiveSettingsStepperRow.inputDecimals]）。
  final int? inputDecimals;

  final double Function(SettingsContext context) value;
  final double step;
  final double min;
  final double max;
  final SettingsDoubleFormatter format;
  final SettingsValueChanged<double> onChanged;
}

/// 一等文本输入项：字符串值经 getter/setter 闭包同步读写。渲染复用
/// settings_schema_fields 的 [SettingsSecretField] 内部（防抖/提交语义一致），
/// 由共享 SettingsSchemaItem 分发，MD3 / 玻璃同路径。
class SettingsTextItem extends SettingsItem {
  const SettingsTextItem({
    required super.id,
    required super.title,
    required this.value,
    required this.onChanged,
    this.secret = false,
    this.copyable = false,
    this.debounce = const Duration(milliseconds: 500),
    this.resetValue,
    this.placeholder,
    this.keyboardType,
    bool userOnly = false,
    this.execTarget = false,
    super.subtitle,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  }) : userOnly = userOnly || execTarget;

  final SettingsValueGetter<String> value;
  final SettingsValueChanged<String> onChanged;

  /// true = 敏感值：明文遮蔽渲染 + 行尾眼睛按钮切换显隐（API key 等）。
  final bool secret;

  /// true = 行尾提供「复制」按钮，把当前输入框内容（遮蔽时也是明文）写进剪贴板。
  final bool copyable;

  /// 击键到写穿的防抖间隔；[Duration.zero] = 每次击键立即写。提交（回车）恒立即写。
  final Duration debounce;

  /// 非 null 时行尾提供重置按钮，点击把该值写回并回填输入框。
  final SettingsValueGetter<String>? resetValue;

  /// 输入框占位提示；null = 不显示。
  final String? placeholder;

  /// null 时按 [secret] 取 visiblePassword / text。
  final TextInputType? keyboardType;

  /// 只能由用户自己改（同 [SettingsSwitchItem.userOnly]）；[execTarget] 蕴含它。
  final bool userOnly;

  /// 值会变成 app 之后执行的东西：程序位置、启动参数、脚本、能让播放器起外部程序的原始
  /// 配置（例如 Anki 桌面程序位置）。操作参数侧的同一约束是 `OpParamRole.execTarget`；
  /// 设置行没有「先给用户看一眼」的步骤，所以直接只许用户自己改。新增文本类设置漏判这一条
  /// 由 `settings_exec_target_guard_test.dart` 拦。
  final bool execTarget;
}

/// 一等数字输入项：文本框输入 int/double，镜像 [SettingsNumberField] 行为
/// （逐击键解析写穿 + 重置按钮），另支持可选 min/max 夹取；解析失败不写。
class SettingsNumberItem extends SettingsItem {
  const SettingsNumberItem({
    required super.id,
    required super.title,
    required this.value,
    required this.onChanged,
    this.resetValue,
    this.onReset,
    this.integer = false,
    this.min,
    this.max,
    this.suffixText,
    super.subtitle,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  });

  final num Function(SettingsContext context) value;
  final SettingsValueChanged<num> onChanged;

  /// 非 null 时行尾提供重置按钮，点击把该值写回并回填输入框。
  final num Function(SettingsContext context)? resetValue;

  /// 重置按钮的动作；null = 把 [resetValue] 经 [onChanged] 写回。默认值不是单个定值
  /// 的设置（例如按语言取出厂值）用它清掉存储的设置，而不是把某个数写死进去。
  final Future<void> Function(SettingsContext context)? onReset;

  /// true = 整数输入（int 解析），false = 小数（double 解析）。
  final bool integer;

  /// 写穿前的夹取边界；null = 不限。
  final num? min;
  final num? max;

  /// 输入框尾缀单位文字（如 ms / px）。
  final String? suffixText;
}

class SettingsCustomItem extends SettingsItem {
  const SettingsCustomItem({
    required super.id,
    required this.builder,
    super.title = '',
    this.searchTitle,
    this.searchKeywords,
    this.reset,
    this.cliValue,
    this.cliList,
    this.cliAction,
    this.child,
    bool userOnly = false,
    this.execTarget = false,
    super.subtitle,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  }) : rowsBuilder = null,
       userOnly = userOnly || execTarget;

  /// 可增删的记录列表（自定义站点、仓库地址…）：schema 的 item 树表达不了「条数
  /// 随数据变」，但每条记录仍该是分组里的一行。[rowsBuilder] 返回的每个 widget
  /// 由 schema 渲染器拆成分组里的独立行（与同组的声明式行同一分段 / 分隔线规则），
  /// 记录变化后调用 `SettingsContext.refresh` 重建。不认识多行的宿主（快捷设置
  /// 面板等）走 [builder]，退化成一列竖排的行。
  SettingsCustomItem.rows({
    required super.id,
    required SettingsItemRowsBuilder this.rowsBuilder,
    super.title = '',
    this.searchTitle,
    this.searchKeywords,
    this.cliValue,
    this.cliList,
    this.cliAction,
    bool userOnly = false,
    this.execTarget = false,
    super.subtitle,
    super.icon,
    super.visible,
    super.visibleParentId,
    super.applicability,
    super.requiresModules,
    super.reader,
    super.video,
  }) : userOnly = userOnly || execTarget,
       reset = null,
       child = null,
       builder = ((SettingsContext context) => Column(
         mainAxisSize: MainAxisSize.min,
         crossAxisAlignment: CrossAxisAlignment.stretch,
         children: rowsBuilder(context),
       ));

  final SettingsItemBuilder builder;

  /// 非空 = 多行 custom item（见 [SettingsCustomItem.rows]）。
  final SettingsItemRowsBuilder? rowsBuilder;

  /// 搜索元数据 opt-in：custom 行的 [title] 通常为空（正文由 [builder] 自绘），
  /// 默认不可搜。声明本字段后该行以此标题进入设置搜索（展平/打分/结果展示均用它，
  /// 见 settingsItemSearchTitle）；不影响渲染。
  final String? searchTitle;

  /// 自绘正文里的子项名（渲染时求值）：搜其中任何一个都命中本行，结果行露出
  /// 命中的那个词（与分段控件的选项标签同一套，见 settings_search 的
  /// `_optionLabelsOf`）。只在声明了 [searchTitle] 时生效。
  final SettingsValueGetter<List<String>>? searchKeywords;

  /// 自绘行的「恢复默认」元数据：声明后该行参与详情页的「恢复本页默认」
  /// （settings_kit 的 settingsResetSpecFor），与声明了 defaultValue 的开关 /
  /// 滑杆同一套判据。
  final SettingsCustomReset? reset;

  /// 控制通道上的单值读写（见 [SettingsCliValue]）；与 [cliList] 二选一。
  @override
  final SettingsCliValue? cliValue;

  /// 控制通道上的记录列表操作（见 [SettingsCliList]）。
  final SettingsCliList? cliList;

  /// 行尾自绘按钮 / 菜单（「传输 ▾」这类）在控制通道上的执行入口，与
  /// [SettingsActionItem.cli] 同一套 `config run`。自绘行没有 onTap，只能用
  /// [SettingsCliAction.new]（带 run）或 [SettingsCliAction.unsupported]，不能用
  /// [SettingsCliAction.tap]（守卫 `settings_cli_action_coverage_test.dart`）。
  @override
  final SettingsCliAction? cliAction;

  /// 自绘的子页入口行推入的子 schema 页（行要异步状态——「已配置 N 台服务器」
  /// 要读数据库——[SettingsNavigationItem] 画不了时用）。[builder] 负责画行并在
  /// 点按时推 `SettingsDetailPage.subPage(child)`；索引 / 搜索经 [subPage] 走进
  /// 子页，子页里的行与顶层行一样进设置搜索、控制通道与伴屏。
  final SettingsDestination Function()? child;

  @override
  SettingsDestination Function()? get subPage => child;

  /// 只能由用户自己改（同 [SettingsSwitchItem.userOnly]）：AI 助手经控制通道读得到、
  /// 写不进也恢复不了默认（`settings.set` / `settings.reset` 按 `CtlCall.fromModel` 拒）。
  /// 给用户亲手写的内容用（例如卡片字段 AI 的提示词）；[execTarget] 蕴含它。
  final bool userOnly;

  /// 值会变成 app 之后执行的东西（同 [SettingsTextItem.execTarget]；例如 mpv Lua 脚本列表、
  /// 原始 mpv.conf）。
  final bool execTarget;
}

/// [SettingsCustomItem.reset]：自绘行改没改过默认值、怎么恢复、恢复确认框里
/// 当前值 / 默认值怎么写。
class SettingsCustomReset {
  const SettingsCustomReset({
    required this.isModified,
    required this.reset,
    required this.currentLabel,
    required this.defaultLabel,
  });

  final bool Function(SettingsContext context) isModified;
  final Future<void> Function(SettingsContext context) reset;
  final String Function(SettingsContext context) currentLabel;
  final String Function(SettingsContext context) defaultLabel;
}
