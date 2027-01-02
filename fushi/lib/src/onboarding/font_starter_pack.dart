/// 新手引导「按语言下载字体」：每种语言一套现成的搭配，下载后只给这种语言用。
///
/// 不下载也有好字体可用——系统已装字体里的自动挑选在 `cjk_font_families.dart`；这里是
/// 给想要统一观感、或系统里没有好字体的用户。字体文件来自推荐字体表
/// （`recommendedFontsCatalog`），落库走 `CustomFontLibrary`，与字体库页同一份目录。
library;

import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_settings.dart' show FontTarget;

/// 一种语言的字体搭配。[bodyFont] 给正文，[textFont] 给查词弹窗与复习卡面。
///
/// 每款都必须自己写全这种语言（见 `cjk_font_families.dart` 的收录规则），所以正文只配
/// 一款，不靠第二款补字。界面文字不在内：界面跟系统走。
enum FontStarterPack {
  japanese(<String>['ja'], 'Klee One', 'Noto Sans JP', 17),
  simplifiedChinese(<String>['zh-Hans'], 'LXGW WenKai', 'Noto Sans SC', 42),
  traditionalChinese(<String>['zh-Hant'], 'LXGW WenKai TC', 'Noto Sans TC', 24),
  korean(<String>['ko'], 'Gowun Batang', 'Noto Sans KR', 18),
  western(
    <String>[
      'en', 'fr', 'de', 'es', 'it', 'pt', 'nl', 'sv', 'da', 'nb', 'no', 'fi', //
      'pl', 'cs', 'sk', 'hu', 'ro', 'hr', 'sl', 'tr', 'vi', 'id', 'ms', //
      'ru', 'uk', 'be', 'bg', 'sr', 'el', 'la',
    ],
    'Noto Serif',
    'Noto Sans',
    4,
  ),
  arabic(
    <String>['ar', 'fa', 'ur'],
    'Noto Naskh Arabic',
    'Noto Sans Arabic',
    1,
  ),
  thai(<String>['th'], 'Noto Serif Thai', 'Noto Sans Thai', 1),
  hindi(<String>['hi'], 'Noto Serif Devanagari', 'Noto Sans Devanagari', 1);

  const FontStarterPack(
    this.languages,
    this.bodyFont,
    this.textFont,
    this.megabytes,
  );

  /// 适用的内容语言标签；第一个用来显示语言名。
  final List<String> languages;
  final String bodyFont;
  final String textFont;

  /// 两款合计下载量，向上取整。
  final int megabytes;

  FontLanguageScope get scope => FontLanguageScope.of(languages);

  Map<String, Set<FontTarget>> get fonts => <String, Set<FontTarget>>{
    bodyFont: const <FontTarget>{FontTarget.body},
    textFont: const <FontTarget>{FontTarget.dictionary, FontTarget.srsCard},
  };
}

/// 一款字体的安装结果；[unreachable] = 所有下载源都连不上。
enum FontInstallOutcome { installed, failed, unreachable, cancelled }

/// 一款字体对某种用途 + 语言来说的状态：[inLibrary] = 文件已在字体库，但还没用于这种语言
/// 的这些用途；[applied] = 已经用上（含用户把它用于所有语言）。
enum FontInstallState { missing, inLibrary, applied }

/// 安装器要的字体库能力，由 `CustomFontLibrary` 实现。接口放在这里，安装器就不必
/// 依赖字体库背后的页面与 AppModel。
abstract interface class FontStarterPackStore {
  /// 字体库变了就通知。
  Listenable get changes;

  Future<FontInstallState> installState(
    String name, {
    required Set<FontTarget> targets,
    required FontLanguageScope languages,
  });

  Future<FontInstallOutcome> installForLanguages(
    String name, {
    required Set<FontTarget> targets,
    required FontLanguageScope languages,
    CancelToken? cancelToken,
    void Function(double? progress)? onProgress,
  });
}

/// 下载并装好选中的搭配。离开引导页后继续下载，所以状态在这里而不在页面里；页面取
/// app 级那一个（`fontStarterPackInstallerProvider`），不自己新建。
class FontStarterPackInstaller extends ChangeNotifier {
  FontStarterPackInstaller(this._store) {
    _store.changes.addListener(_onLibraryChanged);
  }

  final FontStarterPackStore _store;
  bool _disposed = false;

  Set<FontStarterPack> _installed = const <FontStarterPack>{};

  /// 每款都已用上的搭配。
  Set<FontStarterPack> get installed => _installed;

  Set<FontStarterPack> _inLibrary = const <FontStarterPack>{};

  /// 每款都在字体库里、但没全用上的搭配：可以装，不用下载。
  Set<FontStarterPack> get inLibrary => _inLibrary;

  /// 正在下载的字体名；null = 没在下载。
  String? _currentFont;
  String? get currentFont => _currentFont;
  bool get running => _cancelToken != null;

  /// 当前字体的下载进度（0..1）；null = 大小未知 / 还没开始。
  double? _progress;
  double? get progress => _progress;

  /// 上一次没下成的字体名。
  List<String> _failed = const <String>[];
  List<String> get failed => _failed;

  /// 上一次失败里有「所有下载源都连不上」的。
  bool _unreachable = false;
  bool get unreachable => _unreachable;

  CancelToken? _cancelToken;

  Future<void>? _refreshing;
  bool _stale = false;

  /// 从字体库重读各搭配的状态；字体库变了会自动重读。返回时状态一定不早于调用的时刻：
  /// 正在读的那一轮会接着再读一遍。
  Future<void> refreshInstalled() {
    _stale = true;
    return _refreshing ??= _refresh();
  }

  Future<void> _refresh() async {
    Set<FontStarterPack> installed;
    Set<FontStarterPack> inLibrary;
    try {
      do {
        _stale = false;
        installed = <FontStarterPack>{};
        inLibrary = <FontStarterPack>{};
        for (final FontStarterPack pack in FontStarterPack.values) {
          final Set<FontInstallState> states = <FontInstallState>{
            for (final MapEntry<String, Set<FontTarget>> font
                in pack.fonts.entries)
              await _store.installState(
                font.key,
                targets: font.value,
                languages: pack.scope,
              ),
          };
          if (states.contains(FontInstallState.missing)) continue;
          (states.contains(FontInstallState.inLibrary) ? inLibrary : installed)
              .add(pack);
        }
      } while (_stale && !_disposed);
    } finally {
      _refreshing = null;
    }
    _installed = installed;
    _inLibrary = inLibrary;
    _notify();
  }

  void _onLibraryChanged() => unawaited(refreshInstalled());

  /// 依次安装 [packs]；一款失败不影响其它，失败的留在 [failed]。正在下载时不重入。
  Future<void> install(Set<FontStarterPack> packs) async {
    if (running) return;
    final CancelToken token = _cancelToken = CancelToken();
    final List<String> failed = <String>[];
    bool unreachable = false;
    _failed = const <String>[];
    _unreachable = false;
    try {
      install:
      for (final FontStarterPack pack in FontStarterPack.values) {
        if (!packs.contains(pack)) continue;
        for (final MapEntry<String, Set<FontTarget>> font
            in pack.fonts.entries) {
          _currentFont = font.key;
          _progress = null;
          _notify();
          switch (await _store.installForLanguages(
            font.key,
            targets: font.value,
            languages: pack.scope,
            cancelToken: token,
            onProgress: _onProgress,
          )) {
            case FontInstallOutcome.installed:
              break;
            case FontInstallOutcome.failed:
              failed.add(font.key);
            case FontInstallOutcome.unreachable:
              failed.add(font.key);
              unreachable = true;
            case FontInstallOutcome.cancelled:
              // 已装好的留下，其余不算失败。
              break install;
          }
        }
      }
    } finally {
      _cancelToken = null;
      _currentFont = null;
      _progress = null;
      _failed = List<String>.unmodifiable(failed);
      _unreachable = unreachable;
      if (!_disposed) await refreshInstalled();
    }
  }

  void cancel() => _cancelToken?.cancel();

  void _onProgress(double? value) {
    // 百分比没变就不重建界面。
    final int? before = _progress == null ? null : (_progress! * 100).floor();
    final int? after = value == null ? null : (value * 100).floor();
    _progress = value;
    if (before != after) _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 换库时随 provider 换代：停掉在跑的下载，它写的是旧库。
  @override
  void dispose() {
    _disposed = true;
    _store.changes.removeListener(_onLibraryChanged);
    cancel();
    super.dispose();
  }
}
