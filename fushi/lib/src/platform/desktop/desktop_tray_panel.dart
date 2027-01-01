import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show IconData, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show Brightness, ColorScheme;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show homeNavItemFor;
import 'package:fushi/src/platform/desktop/desktop_tray.dart';
import 'package:fushi/src/second_screen/companion/companion_continue.dart';
import 'package:fushi/src/second_screen/companion/companion_main_services.dart'
    show collectCompanionSrsDue;
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 面板「继续」最多几行（工作区太矮时原生侧还会再减）。
const int kDesktopTrayContinueMax = 2;

/// 封面按 300% 缩放下的实际像素准备：面板里画 36×50。
const int _kCoverWidth = 108;
const int _kCoverHeight = 150;

/// 面板配色：取当前主题，不另立颜色。[reduceMotion] = 系统「减弱动态效果」。
DesktopTrayPanelStyle desktopTrayPanelStyle(
  ColorScheme colors, {
  required bool eink,
  required bool reduceMotion,
}) {
  final bool still = eink || reduceMotion;
  return DesktopTrayPanelStyle(
    surface: eink ? colors.surface : colors.surfaceContainerLow,
    tile: eink ? colors.surface : colors.surfaceContainerHigh,
    hover: eink ? colors.surface : colors.surfaceContainerHighest,
    ink: colors.onSurface,
    sub: eink ? colors.onSurface : colors.onSurfaceVariant,
    accent: eink ? colors.onSurface : colors.primary,
    line: colors.outlineVariant,
    eink: eink,
    open: still ? Duration.zero : FushiMotion.short,
    hoverFade: still ? Duration.zero : FushiMotion.micro,
  );
}

/// 面板上显示的快捷键：当前绑定，用户清掉的不显示。
Map<DesktopTrayEntry, String> desktopTrayHints(FushiShortcutRegistry registry) {
  const Map<DesktopTrayEntry, ShortcutAction> actions =
      <DesktopTrayEntry, ShortcutAction>{
        DesktopTrayEntry.lookup: ShortcutAction.globalExternalOpenLookupPage,
        DesktopTrayEntry.screenOcr: ShortcutAction.globalExternalScreenOcr,
      };
  final Map<DesktopTrayEntry, String> hints = <DesktopTrayEntry, String>{};
  for (final MapEntry<DesktopTrayEntry, ShortcutAction> e in actions.entries) {
    final List<InputBinding> keys = registry
        .bindingsFor(e.value)
        .keyboardBindings;
    if (keys.isNotEmpty) hints[e.key] = keys.first.displayLabel;
  }
  return hints;
}

/// 最近看过的 [kDesktopTrayContinueMax] 项，最新的在前。
List<CompanionContinueCandidate> pickDesktopTrayContinues(
  Iterable<CompanionContinueCandidate> candidates,
) {
  final List<CompanionContinueCandidate> sorted =
      candidates.toList(growable: false)..sort(
        (CompanionContinueCandidate a, CompanionContinueCandidate b) =>
            b.recentAt.compareTo(a.recentAt),
      );
  return sorted.take(kDesktopTrayContinueMax).toList(growable: false);
}

/// 收集并推送托盘面板里会变的那一半（[DesktopTrayPanelContent]）。
///
/// 只在光标移到托盘图标上 / 面板打开时收集，不订阅库：平时零开销。
final Provider<DesktopTrayPanelSource> desktopTrayPanelProvider =
    Provider<DesktopTrayPanelSource>(
      (Ref ref) => DesktopTrayPanelSource(ref, DesktopTray.instance),
    );

class DesktopTrayPanelSource {
  DesktopTrayPanelSource(this._ref, this._tray);

  final Ref _ref;
  final DesktopTray _tray;

  String _subtitle = '';
  List<DesktopTrayContinueItem> _continues = const <DesktopTrayContinueItem>[];
  Future<void>? _running;

  /// 先推配色与快捷键（立刻可得），库里的内容读完再推一次。进行中的收集不重入。
  Future<void> refresh() {
    unawaited(_tray.setPanelContent(_content()));
    return _running ??= _collect().whenComplete(() => _running = null);
  }

  Future<void> _collect() async {
    try {
      final AppModel appModel = _ref.read(appProvider);
      final (
        CompanionSrsDue? due,
        List<CompanionContinueCandidate> all,
      ) = await (
        collectCompanionSrsDue(_ref),
        loadVisibleStatFacts(appModel.database).then(
          (facts) => collectCompanionContinueCandidates(_ref, facts: facts),
        ),
      ).wait;
      final List<DesktopTrayContinueItem> continues = await Future.wait(
        pickDesktopTrayContinues(all).map(_continueItem),
      );
      final int total = due?.total ?? 0;
      _subtitle = total > 0 ? t.desktop_tray_due_today(n: total) : '';
      _continues = continues;
      await _tray.setPanelContent(_content());
    } on Object catch (e, stack) {
      // 面板照样能用，只是「继续」停在上一次的内容。
      debugPrint('[Fushi] tray panel refresh failed: $e\n$stack');
    }
  }

  @visibleForTesting
  DesktopTrayPanelContent get contentForTest => _content();

  DesktopTrayPanelContent _content() {
    final AppModel appModel = _ref.read(appProvider);
    return DesktopTrayPanelContent(
      style: desktopTrayPanelStyle(
        appModel.themeNotifier.buildColorScheme(
          appModel.themeNotifier.isDarkMode
              ? Brightness.dark
              : Brightness.light,
        ),
        eink: appModel.themeNotifier.einkMode,
        reduceMotion: WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations,
      ),
      subtitle: _subtitle,
      continueLabel: t.home_continue,
      continues: _continues,
      hints: desktopTrayHints(appModel.shortcutRegistry),
    );
  }

  Future<DesktopTrayContinueItem> _continueItem(
    CompanionContinueCandidate candidate,
  ) async {
    final CompanionContinueItem item = candidate.item;
    final HomeTab tab = switch (item.kind) {
      CompanionContinueKind.book => HomeTab.books,
      CompanionContinueKind.manga => HomeTab.manga,
      CompanionContinueKind.video => HomeTab.video,
    };
    final IconData icon = switch (item.kind) {
      CompanionContinueKind.book => DesktopTrayEntry.books.icon!,
      CompanionContinueKind.manga => DesktopTrayEntry.manga.icon!,
      CompanionContinueKind.video => DesktopTrayEntry.video.icon!,
    };
    final double? progress = item.progress?.clamp(0.0, 1.0);
    final String label = homeNavItemFor(tab).label;
    final ({String key, Uint8List png})? cover = await _cover(
      await candidate.resolveCover?.call() ?? '',
    );
    return DesktopTrayContinueItem(
      link: item.link,
      title: item.title,
      meta: progress == null ? label : '$label · ${(progress * 100).round()}%',
      icon: icon,
      progress: progress,
      coverKey: cover?.key ?? '',
      cover: cover?.png,
    );
  }

  /// 已缩小的封面。只留面板上那几张。
  final Map<String, Uint8List> _covers = <String, Uint8List>{};

  Future<({String key, Uint8List png})?> _cover(String path) async {
    if (path.isEmpty) return null;
    try {
      final FileStat stat = await File(path).stat();
      if (stat.type == FileSystemEntityType.notFound) return null;
      final String key = '$path|${stat.modified.millisecondsSinceEpoch}';
      final Uint8List? cached = _covers[key];
      if (cached != null) return (key: key, png: cached);
      final Uint8List? png = await shrinkDesktopTrayCover(path);
      if (png == null) return null;
      while (_covers.length >= kDesktopTrayContinueMax * 2) {
        _covers.remove(_covers.keys.first);
      }
      _covers[key] = png;
      return (key: key, png: png);
    } on FileSystemException {
      return null;
    }
  }
}

/// 把封面缩到刚好盖住面板上的封面框（由原生侧居中裁切），编码成 PNG。读不了 / 解不开
/// 回 null，面板画类型图标。
@visibleForTesting
Future<Uint8List?> shrinkDesktopTrayCover(String path) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromFilePath(path);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width <= 0 || descriptor.height <= 0) return null;
    final double scale = math.min(
      1,
      math.max(
        _kCoverWidth / descriptor.width,
        _kCoverHeight / descriptor.height,
      ),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    image = (await codec.getNextFrame()).image;
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } on Object catch (e) {
    debugPrint('[Fushi] tray cover $path: $e');
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
