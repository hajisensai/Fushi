/// 「制卡 › Anki」分组里「Anki 应用」行（AnkiDroid 包选择）在控制通道上的入口：
/// `fushi_cli config run card_creation.anki.rows [--arg app=<包名|auto>]`。
///
/// 这一行与牌组 / 笔记类型等行同属 `card_creation.anki.rows`（一组自绘行），其余行的
/// 读写已由 `card_creation.anki.cli.*` 覆盖；这里只补 AnkiDroid 包选择。
///
/// 用动作而不是单值读写：装了哪几份 AnkiDroid、用户选了哪份，状态都在 native，只能
/// 异步问（[AnkiRepository.listApps]），单值读写的同步 read 给不出可靠的当前值。
/// 切换与设置页选择器同一个函数 [selectAnkiDroidApp]。
library;

import 'package:fushi_anki/fushi_anki.dart';

Map<String, Object?> _appsJson(AnkiDroidApps apps) => <String, Object?>{
  // null = 自动（官方 AnkiDroid 优先）。
  'preferred': apps.preferredPackage ?? 'auto',
  'active': apps.activePackage,
  'preferredUnavailable': apps.preferredUnavailable,
  'apps': <Map<String, Object?>>[
    for (final AnkiDroidApp app in apps.apps)
      <String, Object?>{
        'package': app.packageName,
        'label': app.label,
        'granted': app.granted,
      },
  ],
  'options': <String>[
    'auto',
    for (final AnkiDroidApp app in apps.apps) app.packageName,
  ],
};

/// 列出 / 切换 AnkiDroid 应用。[app] 为 null = 只列出；`auto` = 自动；否则必须是已装的
/// 包名（或当前指定、但已卸载的那个，同设置页选择器的选项集）。
///
/// [listApps] / [choose] 是测试缝（生产 = native 列表 / [selectAnkiDroidApp]）。
Future<Map<String, Object?>> ankiDroidAppForCli({
  required bool isAndroid,
  required bool useAnkiConnect,
  required Future<AnkiDroidApps> Function() listApps,
  required Future<bool> Function(String? packageName) choose,
  String? app,
}) async {
  if (!isAndroid) {
    throw StateError('「Anki 应用」只在 Android 上有（选装了的哪一份 AnkiDroid）');
  }
  if (useAnkiConnect) {
    throw StateError('当前经 AnkiConnect 制卡，不走 AnkiDroid；先关掉「移动端使用 AnkiConnect」');
  }
  final AnkiDroidApps before = await listApps();
  final String? wanted = app?.trim();
  if (wanted == null || wanted.isEmpty) return _appsJson(before);
  final String? target = wanted == 'auto' ? null : wanted;
  if (target != null &&
      before.appFor(target) == null &&
      target != before.preferredPackage) {
    throw ArgumentError(
      '没有装「$target」；可选：auto'
      '${before.apps.map((AnkiDroidApp a) => ' / ${a.packageName}').join()}',
    );
  }
  final bool changed = target != before.preferredPackage;
  if (changed && !await choose(target)) {
    throw StateError('AnkiDroid 拒绝了这次切换（详见设置页 Anki 分组的提示）');
  }
  return <String, Object?>{
    ..._appsJson(changed ? await listApps() : before),
    'changed': changed,
  };
}
