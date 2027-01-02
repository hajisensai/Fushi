import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/utils/adaptive/design_system_preference.dart';
import 'package:fushi/i18n/strings.g.dart';

import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart' show ThemeNotifier;
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_credential_endpoints.dart';
import 'package:fushi/src/ops/ctl_settings_values.dart';
import 'package:fushi/src/ops/settings_flow_ops.dart';
import 'package:fushi/src/settings/settings_actions.dart'
    show notifyReaderSettingsChanged;
import 'package:fushi/src/settings/settings_cli_values.dart'
    show tryParseSettingsCliBool;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_kit.dart'
    show SettingsResetSpec, settingsResetSpecFor;
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/utils/fushi_localisations.dart';

/// 设置索引：把整棵设置 schema（含子页与控制通道逃生口页面）展平成「键 → 条目」，
/// 并提供读值（[settingsIndexEntryJson]）与写值（[applySettingsIndexValue]）。
///
/// 唯一实现，两个消费方：`fushi_cli config`（`ctl_settings_routes.dart`）与第二屏
/// 伴屏的设置页（`second_screen/companion/companion_settings_service.dart`）。
/// 值的读写都直接调该条目在设置页里的 value / onChanged 闭包，与在设置页里操作
/// 等价（同一个 AppModel setter + 同一套联动通知）。失败一律抛 [CtlFailure]
/// （控制通道直接映射成 HTTP 状态，伴屏转成错误应答）。

/// 全局设置上下文（不在任何播放页里）：BuildContext 取主导航器的。主窗口还没
/// 起来时抛 409。[focusMainWindow] 是宿主「唤主窗口到前台」的能力（控制通道给
/// `OpContext.focusMainWindow`；伴屏不给），见 [SettingsContext.focusMainWindow]。
SettingsContext settingsIndexContext(
  WidgetRef ref, {
  Future<void> Function()? focusMainWindow,
}) {
  final BuildContext? buildContext = ref
      .read(appProvider)
      .navigatorKey
      .currentContext;
  if (buildContext == null) {
    throw const CtlFailure.conflict('主窗口尚未就绪，稍后再试');
  }
  return SettingsContext(
    context: buildContext,
    ref: ref,
    readerSource: ReaderFushiSource.instance,
    refresh: () {},
    focusMainWindow: focusMainWindow,
  );
}

/// 自绘行（主题 / 明暗 / 界面语言）没有 schema 值闭包；这里按自绘行里的同一组
/// AppModel 读写方法补上，键沿用该行的 schema id。
class SettingsIndexVirtual {
  const SettingsIndexVirtual({
    required this.read,
    required this.options,
    required this.write,
    this.valueLabel,
    this.linkedKeys = const <String>[],
  });

  final String Function(AppModel appModel) read;

  /// 可选值：（`config set` 收的 token，自绘行上显示的标签——按当前界面语言
  /// 解析，与设置页同一串文案）。`config set` 也认标签。
  final List<(String, String)> Function(AppModel appModel) options;
  final Future<void> Function(SettingsContext context, String value) write;

  /// 当前值不在 [options] 里时（旧预设键、裸 `custom-theme`）它的标签；null =
  /// 原样显示值。
  final String? Function(AppModel appModel, String value)? valueLabel;

  /// 写这一项时会顺带改掉的其他设置项（键）。`settings.set` 的撤销把它们与本项一并
  /// 快照、一并写回（[settingsIndexLinkedKeys]），否则撤销只还原了一半。
  final List<String> linkedKeys;
}

/// [key] 写入时会联动改掉的设置项（见 [SettingsIndexVirtual.linkedKeys]）。
List<String> settingsIndexLinkedKeys(String key) =>
    settingsIndexVirtuals[key]?.linkedKeys ?? const <String>[];

final Map<String, SettingsIndexVirtual> settingsIndexVirtuals =
    <String, SettingsIndexVirtual>{
      // buildDesignSystemSelector（settings_actions.dart）：选项与读写同出
      // design_system_preference.dart。
      'appearance.design_system': SettingsIndexVirtual(
        read: (AppModel appModel) => designSystemPreferenceOf(
          appModel.themeNotifier.designSystemPreference,
        ),
        options: (AppModel _) => <(String, String)>[
          for (final DesignSystemChoice choice in designSystemChoices())
            (choice.value, choice.label),
        ],
        write: (SettingsContext context, String value) =>
            setDesignSystemPreference(
              context.appModel.themeNotifier.designSystemPreference,
              value,
            ),
      ),
      // buildBrightnessSelector（settings_actions.dart）。
      'appearance.brightness': SettingsIndexVirtual(
        read: (AppModel appModel) => appModel.themeNotifier.brightnessMode,
        options: (AppModel _) => <(String, String)>[
          ('light', t.dark_mode_light),
          ('system', t.dark_mode_system),
          ('dark', t.dark_mode_dark),
        ],
        write: (SettingsContext context, String value) async {
          await context.appModel.themeNotifier.setBrightnessMode(value);
          notifyReaderSettingsChanged(context);
        },
      ),
      // buildThemeSelector：系统色 / 预设 / 自定义主题 swatch。
      'appearance.theme': SettingsIndexVirtual(
        read: (AppModel appModel) => appModel.themeNotifier.appThemeKey,
        options: (AppModel appModel) => <(String, String)>[
          ('system-theme', ThemeNotifier.themeLabel('system-theme')),
          for (final String key in ThemeNotifier.themePresets.keys)
            (key, ThemeNotifier.themeLabel(key)),
          for (final (int i, CustomThemeEntry entry)
              in appModel.themeNotifier.customThemes.indexed)
            ('custom-theme:${entry.id}', _customThemeLabel(entry, i)),
        ],
        // 裸 `custom-theme` 指当前活跃的自定义主题；旧预设键由 themeLabel 映射到
        // 替代预设的名字。
        valueLabel: (AppModel appModel, String value) {
          if (value == 'custom-theme') {
            final CustomThemeEntry? active =
                appModel.themeNotifier.activeCustomThemeEntry;
            if (active == null) return null;
            final int i = appModel.themeNotifier.customThemes.indexOf(active);
            return _customThemeLabel(active, i < 0 ? 0 : i);
          }
          if (value.startsWith('custom-theme:')) return null;
          return ThemeNotifier.themeLabel(value);
        },
        // 与设置页点色卡同一入口：用户选主题会关掉正在生效的背景图 / 图标取色。
        write: (SettingsContext context, String value) async {
          await context.appModel.themeNotifier.pickAppThemeKey(value);
          notifyReaderSettingsChanged(context);
        },
        linkedKeys: const <String>[
          'appearance.page_backdrop.follow_accent',
          'appearance.follow_app_icon_accent',
        ],
      ),
      // buildLanguageSelector：界面语言。
      'appearance.language': SettingsIndexVirtual(
        read: (AppModel appModel) => appModel.appLocale.toLanguageTag(),
        options: (AppModel _) => <(String, String)>[
          for (final MapEntry<String, String> e
              in FushiLocalisations.localeNames.entries)
            (e.key, e.value),
        ],
        write: (SettingsContext context, String value) =>
            context.appModel.setAppLocale(value),
      ),
    };

/// 主题色卡上自定义主题的名字（与 buildThemeSelector 同一规则）。
String _customThemeLabel(CustomThemeEntry entry, int index) =>
    entry.name.trim().isNotEmpty
    ? entry.name.trim()
    : t.custom_theme_default_name(n: index + 1);

/// 选择类设置项的一个可选值：`config set` 收的 [token]，设置页上显示的 [label]
/// （当前界面语言）。
class SettingsIndexChoice {
  const SettingsIndexChoice({required this.token, required this.label});

  final String token;
  final String label;
}

/// [entry] 的可选值及其人读标签：自绘选择行（[settingsIndexVirtuals]）与分段行；
/// 其它类型为 null。`config` 的 JSON 只给 token（[settingsIndexEntryJson]），
/// 标签给要按设置页原样显示的消费方（第二屏伴屏）。
List<SettingsIndexChoice>? settingsIndexChoices(
  SettingsIndexEntry entry,
  SettingsContext context,
) {
  final SettingsIndexVirtual? virtual = entry.virtual;
  if (virtual != null) {
    return <SettingsIndexChoice>[
      for (final (String token, String label) in virtual.options(
        context.appModel,
      ))
        SettingsIndexChoice(token: token, label: label),
    ];
  }
  final SettingsItem? item = entry.item;
  if (item is SettingsSegmentedItem<Object>) {
    return <SettingsIndexChoice>[
      for (final SettingsSegmentOption<Object> option in item.optionsFor(
        context,
      ))
        SettingsIndexChoice(
          token: ctlSettingOptionToken(option.value),
          label: option.label,
        ),
    ];
  }
  return null;
}

/// [value]（[entry] 的当前 token）在设置页上的标签；不是选择行、或没有对应
/// 标签时为 null（调用方回落到原值）。
String? settingsIndexValueLabel(
  SettingsIndexEntry entry,
  SettingsContext context,
  Object? value,
) {
  if (value == null) return null;
  final String token = '$value';
  final List<SettingsIndexChoice>? choices = settingsIndexChoices(
    entry,
    context,
  );
  final String? label = choices
      ?.where((SettingsIndexChoice c) => c.token == token)
      .firstOrNull
      ?.label;
  if (label != null) return label;
  return entry.virtual?.valueLabel?.call(context.appModel, token);
}

/// 索引里的一条设置项。
class SettingsIndexEntry {
  SettingsIndexEntry({
    required this.key,
    required this.title,
    required this.breadcrumb,
    required this.visible,
    this.item,
    this.virtual,
    this.destinationId,
    this.pagePath,
  });

  final String key;
  final String title;
  final String breadcrumb;
  final bool visible;

  /// 所属一级分类；逃生口页面（[CtlBodyPage]）与流程入口
  /// （`settings_flow_ops.dart`）的条目为 null——它们不是设置行。
  final SettingsDestinationId? destinationId;

  /// 分类内的位置（「分区」或「子页 › 分区」）；直接在分类首页、没有分区标题的
  /// 条目为 null。
  final String? pagePath;
  final SettingsItem? item;
  final SettingsIndexVirtual? virtual;

  bool get isSecret {
    final SettingsItem? row = item;
    return row is SettingsTextItem &&
        isCtlSecretSetting(key, declaredSecret: row.secret);
  }

  String get type {
    if (virtual != null) return CtlSettingType.choice;
    if (cliValue != null) return CtlSettingType.text;
    return switch (item) {
      SettingsSwitchItem() => CtlSettingType.boolean,
      SettingsSegmentedItem<Object>() => CtlSettingType.choice,
      SettingsSliderItem() ||
      SettingsStepperItem() ||
      SettingsNumberItem() => CtlSettingType.number,
      SettingsTextItem() =>
        isSecret ? CtlSettingType.secret : CtlSettingType.text,
      SettingsActionItem() => CtlSettingKind.action,
      SettingsStatusItem() => CtlSettingKind.status,
      SettingsCustomItem(cliAction: final SettingsCliAction _) =>
        CtlSettingKind.action,
      SettingsCustomItem(cliList: final SettingsCliList _) =>
        CtlSettingKind.list,
      SettingsCustomItem() => CtlSettingKind.custom,
      _ => 'unknown',
    };
  }

  /// 条目大类（`config ls --kind` 的筛选口径）。
  String get kind => switch (item) {
    SettingsActionItem() => CtlSettingKind.action,
    SettingsStatusItem() => CtlSettingKind.status,
    SettingsItem(cliValue: final SettingsCliValue _) => CtlSettingKind.value,
    SettingsCustomItem(cliAction: final SettingsCliAction _) =>
      CtlSettingKind.action,
    SettingsCustomItem(cliList: final SettingsCliList _) => CtlSettingKind.list,
    SettingsCustomItem() => CtlSettingKind.custom,
    _ => CtlSettingKind.value,
  };

  /// 行声明的单值读写（[SettingsItem.cliValue]：自绘行 / 选择器导航行）。
  SettingsCliValue? get cliValue => item?.cliValue;

  /// 自绘行声明的记录列表操作（[SettingsCustomItem.cliList]）。
  SettingsCliList? get cliList => switch (item) {
    SettingsCustomItem(:final SettingsCliList? cliList) => cliList,
    _ => null,
  };

  /// 行只在某个页面（播放页快捷面板…）可见，但声明了离开页面也能写 / 执行：
  /// 值是全局偏好，CLI 不按行可见性拒绝。
  bool get offPage =>
      cliValue?.offPageWritable == true ||
      cliList?.offPageWritable == true ||
      item?.cliAction?.offPageRunnable == true;
}

/// 设置项大类：可读写的值 / 可执行的动作 / 只读状态 / 记录列表 / 自绘行。
abstract final class CtlSettingKind {
  static const String value = 'value';
  static const String action = 'action';
  static const String status = 'status';
  static const String list = 'list';
  static const String custom = 'custom';
  static const List<String> all = <String>[value, action, status, list, custom];
}

const int _kSubPageMaxDepth = 3;

/// 等各设置页声明的异步首载状态（[SettingsDestination.prepare]）就绪：与
/// [buildSettingsIndex] 走同一棵树（含子页）。[buildSettingsIndex] 与各行的值闭包都是
/// 同步读，不先等这一步，冷启动后第一次 `config get` 读到的就是首载落地前的默认值。
/// 不经设置页读写设置的入口（控制通道、伴屏）一律经 [loadSettingsIndex] 或先调它。
Future<void> prepareSettingsState(
  SettingsContext context, {
  List<SettingsDestination>? destinations,
}) async {
  final List<Future<void>> pending = <Future<void>>[];
  void walk(SettingsDestination page, int depth) {
    final Future<void> Function(SettingsContext)? prepare = page.prepare;
    if (prepare != null) pending.add(prepare(context));
    if (depth >= _kSubPageMaxDepth) return;
    for (final SettingsSection section in page.sections) {
      for (final SettingsItem item in section.items) {
        final SettingsDestination Function()? subPage = item.subPage;
        if (subPage != null) walk(subPage(), depth + 1);
      }
    }
  }

  for (final SettingsDestination destination
      in destinations ?? buildSettingsSchema(context)) {
    walk(destination, 0);
  }
  await Future.wait(pending);
}

/// [prepareSettingsState] 之后的 [buildSettingsIndex]：控制通道读写设置的唯一建索引口。
Future<Map<String, SettingsIndexEntry>> loadSettingsIndex(
  SettingsContext context, {
  List<SettingsDestination>? destinations,
  List<CtlBodyPage>? bodyPages,
}) async {
  final List<SettingsDestination> pages =
      destinations ?? buildSettingsSchema(context);
  await prepareSettingsState(context, destinations: pages);
  return buildSettingsIndex(context, destinations: pages, bodyPages: bodyPages);
}

/// 把整棵 schema（含不可见项与子页）展平成「键 → 条目」：有值闭包的条目可读写；
/// 动作行（[SettingsActionItem]）与带按钮的状态行可经 `run` 执行；状态行可读
/// 副标题；自绘行声明了 [SettingsCustomReset] 的可读当前值并恢复默认（主题 /
/// 明暗 / 语言 / 设计系统这几条自绘行另见 [settingsIndexVirtuals]，可直接写值）。
///
/// [destinations] / [bodyPages] 默认是完整 schema 与全部逃生口页面（测试可注入
/// 片段）。
Map<String, SettingsIndexEntry> buildSettingsIndex(
  SettingsContext context, {
  List<SettingsDestination>? destinations,
  List<CtlBodyPage>? bodyPages,
}) {
  final Map<String, SettingsIndexEntry> index = <String, SettingsIndexEntry>{};

  bool safeVisible(bool Function() predicate) {
    try {
      return predicate();
    } catch (_) {
      return false;
    }
  }

  void add(
    SettingsItem item, {
    required String breadcrumb,
    required bool visible,
    SettingsDestinationId? destinationId,
    String? pagePath,
  }) {
    if (index.containsKey(item.id)) return;
    final SettingsIndexVirtual? virtual = settingsIndexVirtuals[item.id];
    final bool indexed =
        virtual != null ||
        item is SettingsSwitchItem ||
        item is SettingsSegmentedItem ||
        item is SettingsSliderItem ||
        item is SettingsStepperItem ||
        item is SettingsNumberItem ||
        item is SettingsTextItem ||
        item is SettingsActionItem ||
        item is SettingsStatusItem ||
        item is SettingsCustomItem ||
        item.cliValue != null;
    if (!indexed) return;
    index[item.id] = SettingsIndexEntry(
      key: item.id,
      title: item is SettingsCustomItem
          ? (item.searchTitle ?? item.id)
          : item.title,
      breadcrumb: breadcrumb,
      visible: visible,
      item: virtual == null ? item : null,
      virtual: virtual,
      destinationId: destinationId,
      pagePath: pagePath,
    );
  }

  void walk(
    SettingsDestination page, {
    required SettingsDestinationId destinationId,
    required String breadcrumb,
    required String? pagePath,
    required bool parentVisible,
    required int depth,
  }) {
    final bool pageVisible =
        parentVisible &&
        safeVisible(
          () => depth == 0
              ? page.isVisible(context)
              : page.isSubPageVisible(context),
        );
    // 正文是数据视图的顶层分类：它的流程入口挂在分类之下（子页共用父分类 id，
    // 只认顶层）。
    for (final SettingsItem op
        in depth == 0 ? settingsPageFlowOps(page.id) : const <SettingsItem>[]) {
      add(
        op,
        breadcrumb: breadcrumb,
        visible: pageVisible && safeVisible(() => op.isVisible(context)),
      );
    }
    for (final SettingsSection section in page.sections) {
      final bool sectionVisible =
          pageVisible && safeVisible(() => section.isVisible(context));
      final String sectionCrumb =
          section.title == null || section.title!.isEmpty
          ? breadcrumb
          : '$breadcrumb › ${section.title}';
      final String? sectionPath =
          section.title == null || section.title!.isEmpty
          ? pagePath
          : pagePath == null
          ? section.title
          : '$pagePath › ${section.title}';
      for (final SettingsItem item in section.items) {
        final bool visible =
            sectionVisible && safeVisible(() => item.isVisible(context));
        add(
          item,
          breadcrumb: sectionCrumb,
          visible: visible,
          destinationId: destinationId,
          pagePath: sectionPath,
        );
        // 本行打开的对话框 / 编辑页里的操作（settings_flow_ops.dart）：挂在本行
        // 之下，不是设置行（不进伴屏 / 搜索，故不带 destinationId）。
        for (final SettingsItem op in settingsRowFlowOps(item.id)) {
          add(
            op,
            breadcrumb: '$sectionCrumb › ${settingsFlowOwnerLabel(item)}',
            visible: visible && safeVisible(() => op.isVisible(context)),
          );
        }
        final SettingsDestination Function()? subPage = item.subPage;
        if (subPage != null && depth < _kSubPageMaxDepth) {
          final SettingsDestination child = subPage();
          walk(
            child,
            destinationId: destinationId,
            breadcrumb: '$sectionCrumb › ${child.title}',
            pagePath: sectionPath == null
                ? child.title
                : '$sectionPath › ${child.title}',
            parentVisible: visible,
            depth: depth + 1,
          );
        }
      }
    }
  }

  for (final SettingsDestination destination
      in destinations ?? buildSettingsSchema(context)) {
    walk(
      destination,
      destinationId: destination.id,
      breadcrumb: destination.title,
      pagePath: null,
      parentVisible: true,
      depth: 0,
    );
  }
  // 逃生口页面（Anki 设置页、媒体服务器配置页…）的条目：schema 树里没有，
  // 用同一套 item 类型在 ctl_settings_body_*.dart 里声明。
  for (final CtlBodyPage page in bodyPages ?? buildCtlBodyPages()) {
    final bool pageVisible = safeVisible(() => page.isVisible(context));
    for (final SettingsItem item in page.items) {
      add(
        item,
        breadcrumb: page.breadcrumb,
        visible: pageVisible && safeVisible(() => item.isVisible(context)),
      );
    }
  }
  return index;
}

/// 读当前值（原始值 + 人读展示）。机密项只给打码后的展示，不给原始值。
Map<String, Object?> settingsIndexEntryJson(
  SettingsIndexEntry entry,
  SettingsContext context,
) {
  Object? value;
  String display;
  List<String>? options;
  num? min;
  num? max;
  String? error;
  try {
    final SettingsIndexVirtual? virtual = entry.virtual;
    final SettingsItem? item = entry.item;
    if (virtual != null) {
      value = virtual.read(context.appModel);
      display = '$value';
      options = <String>[
        for (final (String token, String _) in virtual.options(
          context.appModel,
        ))
          token,
      ];
    } else {
      switch (item) {
        case SettingsSwitchItem():
          value = item.value(context);
          display = '$value';
        case SettingsSegmentedItem<Object>():
          value = ctlSettingOptionToken(item.selected(context));
          display = '$value';
          options = <String>[
            for (final SettingsSegmentOption<Object> option in item.optionsFor(
              context,
            ))
              ctlSettingOptionToken(option.value),
          ];
        case SettingsSliderItem():
          final double v = item.value(context);
          final SettingsSliderBounds bounds = item.resolveBounds(context);
          value = v;
          display = item.label?.call(v) ?? '$v';
          min = bounds.min;
          max = bounds.max;
        case SettingsStepperItem():
          final double v = item.value(context);
          value = v;
          display = item.format(v);
          min = item.min;
          max = item.max;
        case SettingsNumberItem():
          value = item.value(context);
          display = '$value${item.suffixText ?? ''}';
          min = item.min;
          max = item.max;
        case SettingsTextItem():
          final String v = item.value(context);
          if (entry.isSecret) {
            value = null;
            display = redactCtlSecret(v);
          } else {
            value = v;
            display = v;
          }
        case SettingsActionItem():
          value = null;
          display = item.subtitleBuilder?.call(context) ?? item.subtitle ?? '';
        case SettingsStatusItem():
          // 状态行的「值」就是它的副标题（运行期状态只走 subtitleBuilder）。
          final String status =
              item.subtitleBuilder?.call(context) ?? item.subtitle ?? '';
          value = status;
          display = status;
        case SettingsItem(cliValue: final SettingsCliValue cli):
          final String v = cli.read(context);
          value = v;
          display = v;
          options = cli.options?.call(context);
        default:
          value = null;
          display = '';
      }
    }
  } catch (e) {
    value = null;
    display = '<读取失败>';
    error = '$e';
  }
  final SettingsItem? item = entry.item;
  SettingsResetSpec? reset;
  if (item != null && error == null) {
    try {
      reset = settingsResetSpecFor(item, context);
    } catch (_) {
      reset = null;
    }
  }
  // 自绘行没有值闭包；声明了「恢复默认」且没有 cliValue 的，以它的当前值标签作展示。
  if (item is SettingsCustomItem && item.cliValue == null && reset != null) {
    display = reset.currentLabel;
  }
  final SettingsCliAction? cli = item?.cliAction;
  final SettingsCliList? list = entry.cliList;
  return <String, Object?>{
    'key': entry.key,
    'type': entry.type,
    'kind': entry.kind,
    'title': entry.title,
    'section': entry.breadcrumb,
    'visible': entry.visible,
    'value': value,
    'display': display,
    if (entry.isSecret) 'redacted': true,
    // 告诉 AI 这一项它改不了（只能指引用户去改），免得白调一次 settings.set。
    if (entry.item != null && !isModelWritableSetting(entry.key, entry.item))
      'userOnly': true,
    if (options != null) 'options': options,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (reset != null) 'default': reset.defaultLabel,
    if (reset != null) 'modified': reset.modified,
    if (reset != null && reset.pinnedAtDefault) 'pinnedAtDefault': true,
    if (settingsIndexRunnable(entry)) 'runnable': true,
    if ((item is SettingsActionItem && item.destructive) ||
        cli?.confirm == true)
      'destructive': true,
    if (entry.cliValue?.help != null) 'help': entry.cliValue!.help,
    if (cli?.unsupportedHint != null) 'hint': cli!.unsupportedHint,
    if (cli != null && cli.params.isNotEmpty)
      'params': <Map<String, Object?>>[
        for (final SettingsCliParam param in cli.params)
          settingsCliParamJson(param),
      ],
    if (list != null)
      'listOps': <String>[
        'ls',
        if (list.add != null) 'add',
        if (list.update != null) 'set',
        if (list.remove != null) 'rm',
      ],
    if (list != null && list.fields.isNotEmpty)
      'fields': <Map<String, Object?>>[
        for (final SettingsCliParam param in list.fields)
          settingsCliParamJson(param),
      ],
    if (error != null) 'error': error,
  };
}

Map<String, Object?> settingsCliParamJson(SettingsCliParam param) =>
    <String, Object?>{
      'name': param.name,
      'help': param.help,
      'required': param.required,
      if (param.path) 'path': true,
      if (param.secret) 'secret': true,
    };

/// 能经 `config run` 执行：动作行，或带按钮的状态行。
bool settingsIndexRunnable(SettingsIndexEntry entry) {
  final SettingsItem? item = entry.item;
  final SettingsCliAction? cli = item?.cliAction;
  return (cli != null && cli.unsupportedHint == null) ||
      (item is SettingsStatusItem && item.onAction != null);
}

/// 迁移后改了键名的条目：旧键 → 现键（wire 只增不改，旧键永久可用）。
///
/// 值原先另登记在操作层、迁回拥有者行之后，键就是拥有者行的 id；旧脚本 / AI
/// 记住的旧键经这里解析到同一行，不再保留第二份读写实现（架构重构 O3）。
const Map<String, String> kSettingsIndexKeyAliases = <String, String>{
  'appearance.content_language.cli.value': 'appearance.content_language',
  'lookup.ime_language.cli.value': 'lookup.ime_language',
  // 「卡片媒体」页整页迁进 schema（BUG-5915 先迁句子音频三行，拍板项
  // design-card-media-panel-to-schema 迁完其余各行）：原 ctl 正文页的键解析到 schema 行。
  'card_creation.anki.cli.mining_image_quality':
      'card_creation.anki.mining_image_quality',
  'card_creation.anki.cli.mining_audio_quality':
      'card_creation.anki.mining_audio_quality',
  'card_creation.anki.cli.mining_audio_format':
      'card_creation.anki.mining_audio_format',
  'card_creation.anki.cli.mining_audio_head_pad':
      'card_creation.anki.mining_audio_head_pad',
  'card_creation.anki.cli.mining_audio_tail_pad':
      'card_creation.anki.mining_audio_tail_pad',
  'card_creation.anki.cli.mining_untimed_audio':
      'card_creation.anki.mining_untimed_audio',
  'card_creation.anki.cli.mining_untimed_audio_window':
      'card_creation.anki.mining_untimed_audio_window',
  'card_creation.anki.cli.mining_audio_follow_playback_speed':
      'card_creation.anki.mining_audio_follow_playback_speed',
  'card_creation.anki.cli.mining_audio_follow_playback_volume':
      'card_creation.anki.mining_audio_follow_playback_volume',
  'card_creation.anki.cli.video_mining_audio_source':
      'card_creation.anki.video_mining_audio_source',
  'card_creation.anki.cli.video_mining_image_mode':
      'card_creation.anki.video_mining_image_mode',
  'card_creation.anki.cli.video_mining_clip_format':
      'card_creation.anki.video_mining_clip_format',
  'card_creation.anki.cli.video_mining_animated_format':
      'card_creation.anki.video_mining_animated_format',
  'card_creation.anki.cli.mining_animated_play_once':
      'card_creation.anki.mining_animated_play_once',
  'card_creation.anki.cli.video_mining_still_format':
      'card_creation.anki.video_mining_still_format',
  'card_creation.anki.cli.video_online_mining_mode':
      'card_creation.anki.video_online_mining_mode',
  'card_creation.anki.cli.gal_mining_image_mode':
      'card_creation.anki.gal_mining_image_mode',
  'card_creation.anki.cli.gal_mining_clip_format':
      'card_creation.anki.gal_mining_clip_format',
  'card_creation.anki.cli.gal_mining_animated_format':
      'card_creation.anki.gal_mining_animated_format',
  'card_creation.anki.cli.gal_mining_still_format':
      'card_creation.anki.gal_mining_still_format',
  'card_creation.anki.cli.gal_mining_audio_mode':
      'card_creation.anki.gal_mining_audio_mode',
  'card_creation.anki.cli.gal_mining_audio_seconds':
      'card_creation.anki.gal_mining_audio_seconds',
};

SettingsIndexEntry requireSettingsIndexEntry(
  Map<String, SettingsIndexEntry> index,
  String key,
) {
  final SettingsIndexEntry? entry =
      index[key] ?? index[kSettingsIndexKeyAliases[key]];
  if (entry == null) {
    throw CtlFailure.badRequest('未知设置项「$key」（用 config ls --search 查键名）');
  }
  return entry;
}

/// 写一行此刻不可见的设置时的拒绝。声明了 [SettingsItem.visibleParentId]、父项本身
/// 可见的行，点名要先改哪一项——控制通道 / AI 看不到设置页，光说「不可见」分不清是
/// 平台没有还是父开关没开。[pageVerb] = 设置页里同样做不了的事（改 / 点）。
CtlFailure settingsHiddenRejection(
  SettingsIndexEntry entry,
  Map<String, SettingsIndexEntry> index, {
  String pageVerb = '改不了',
}) {
  final SettingsIndexEntry? parent = index[entry.item?.visibleParentId];
  if (parent != null && parent.visible) {
    return CtlFailure.rejected(
      '设置项「${entry.key}」现在不可见：它取决于「${parent.title}」（${parent.key}），'
      '先打开 / 改好那一项再来；改了仍不可见就是当前平台 / 模块不支持',
    );
  }
  return CtlFailure.rejected(
    '设置项「${entry.key}」在当前平台 / 模块 / 状态下不可见，设置页里也$pageVerb',
  );
}

/// 模型（AI 助手的 `settings.set`）能不能写这一行：
/// - [SettingsSwitchItem.userOnly] / [SettingsSegmentedItem.userOnly] 的授权项只能由用户改；
/// - [SettingsCustomItem.userOnly] / [SettingsTextItem.userOnly] 的行（用户亲手写的内容，
///   以及 `execTarget`：app 之后会执行的程序位置 / 脚本 / 原始播放器配置）只能由用户改；
/// - 带凭据服务的地址（[ctlCredentialEndpoints]）：改了就把已存凭据发去新地址；
/// - 机密项本身（spec §10：AI 不读写凭据）。
/// 用户自己（设置页、`fushi_cli`、撤销）不受影响。
bool isModelWritableSetting(
  String key,
  SettingsItem? item, {
  CtlCredentialEndpoints? endpoints,
}) {
  if (item is SettingsSwitchItem && item.userOnly) return false;
  if (item is SettingsSegmentedItem<Object> && item.userOnly) return false;
  if (item is SettingsCustomItem && item.userOnly) return false;
  if (item is SettingsTextItem && item.userOnly) return false;
  if (item is SettingsTextItem &&
      isCtlSecretSetting(key, declaredSecret: item.secret)) {
    return false;
  }
  return !(endpoints ?? ctlCredentialEndpoints()).valueKeys.contains(key);
}

Future<void> applySettingsIndexValue(
  SettingsIndexEntry entry,
  SettingsContext context,
  String raw,
) async {
  final SettingsIndexVirtual? virtual = entry.virtual;
  if (virtual != null) {
    final List<(String, String)> options = virtual.options(context.appModel);
    final int index = indexOfCtlSettingOption(
      raw,
      tokens: <String>[for (final (String token, String _) in options) token],
      labels: <String>[for (final (String _, String label) in options) label],
    );
    await virtual.write(context, options[index].$1);
    return;
  }
  final SettingsItem? item = entry.item;
  switch (item) {
    case SettingsSwitchItem():
      // 开关也可能拒绝某个值（例如要求改走带确认的动作）：ArgumentError → 400。
      await guardSettingsCliInput<void>(() async {
        await item.onChanged(context, parseCtlSettingBool(raw));
      });
    case SettingsSegmentedItem<Object>():
      final List<SettingsSegmentOption<Object>> choices = item.optionsFor(
        context,
      );
      final bool? legacy = item.fromSwitch == null
          ? null
          : tryParseSettingsCliBool(raw);
      final Object? renamed = item.legacyTokens?[raw.trim().toLowerCase()];
      final int index = indexOfCtlSettingOption(
        legacy != null
            ? ctlSettingOptionToken(item.fromSwitch!(legacy))
            : renamed != null
            ? ctlSettingOptionToken(renamed)
            : raw,
        tokens: <String>[
          for (final SettingsSegmentOption<Object> option in choices)
            ctlSettingOptionToken(option.value),
        ],
        labels: <String>[
          for (final SettingsSegmentOption<Object> option in choices)
            option.label,
        ],
      );
      await item.dispatchChange(context, choices[index].value);
    case SettingsSliderItem():
      final SettingsSliderBounds bounds = item.resolveBounds(context);
      final double value = parseCtlSettingNumber(
        raw,
        integer: false,
        min: bounds.min,
        max: bounds.max,
      ).toDouble();
      // 等价于一次「拖到该值并松手」：onChanged 提交，声明了 onChangeEnd 的再补一次松手回调。
      await item.onChanged(context, value);
      await item.onChangeEnd?.call(context, value);
    case SettingsStepperItem():
      await item.onChanged(
        context,
        parseCtlSettingNumber(
          raw,
          integer: false,
          min: item.min,
          max: item.max,
        ).toDouble(),
      );
    case SettingsNumberItem():
      await item.onChanged(
        context,
        parseCtlSettingNumber(
          raw,
          integer: item.integer,
          min: item.min,
          max: item.max,
        ),
      );
    case SettingsTextItem():
      await guardSettingsCliInput<void>(() async {
        await item.onChanged(context, raw);
      });
    case SettingsItem(cliValue: final SettingsCliValue cli):
      await guardSettingsCliInput(() => cli.write(context, raw));
    default:
      final bool resettable =
          item != null && settingsResetSpecFor(item, context) != null;
      throw CtlFailure.badRequest(
        '设置项「${entry.key}」（${entry.type}）不能直接写值'
        '${settingsIndexRunnable(entry) ? '；执行它用 config run' : ''}'
        '${entry.kind == CtlSettingKind.list ? '；记录列表用 config items' : ''}'
        '${resettable ? '；可用 config reset 恢复默认' : ''}',
      );
  }
}

/// 设置项自己的写入 / 执行体对非法参数抛 [ArgumentError] / [FormatException]：
/// 映射成 400，让 CLI 拿到可读原因而不是 500。
Future<T> guardSettingsCliInput<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on ArgumentError catch (e) {
    throw CtlFailure.badRequest('${e.message ?? e}');
  } on FormatException catch (e) {
    throw CtlFailure.badRequest(e.message);
  } on StateError catch (e) {
    // 状态冲突（已有同类任务在跑、服务不在…）：稍后再试。
    throw CtlFailure.conflict(e.message);
  }
}
