import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// ASS 作者字体缺失时，系统（libass 同款）给某个字符挑的回退字体面
/// （拍板台 design-ass-missing-font-fallback）。
///
/// [family] 是 Skia 能直接匹配的族名（Windows 为 DirectWrite 的 WWS 族名，macOS 为
/// CoreText 族名，Linux 为 FC_FAMILY 首值），配上 [weightFor] 给出的字重，Flutter
/// 落到的就是 libass 在族 [win32Family] 里选中的那个面（例如 Windows 上
/// `Yu Gothic UI` + w600 = libass 的 `Yu Gothic UI Semibold`）。
@immutable
class SubtitleFallbackFace {
  const SubtitleFallbackFace({
    required this.family,
    required this.win32Family,
    required this.regularWeight,
    required this.boldWeight,
  });

  /// Skia 匹配用的族名（TextStyle.fontFamily）。
  final String family;

  /// libass `get_fallback` 返回的族名（与 mpv 日志对照用）。名字沿用 Windows：
  /// 那里是 Win32（GDI）族名、可与 [family] 不同；macOS / Linux 上与 [family] 相同。
  final String win32Family;

  /// libass 对 ASS `Bold=0`（请求 400）在该族里选中的面的字重。
  final int regularWeight;

  /// libass 对 ASS `Bold=1`（请求 700）选中的面的字重。
  final int boldWeight;

  /// ASS 请求字重 [requested]（≥600 视为粗体，与 libass `Bold=1` → 700 同侧）
  /// 落到的实际面字重。
  FontWeight weightFor(FontWeight requested) => _fontWeightOf(
    requested.index >= FontWeight.w600.index ? boldWeight : regularWeight,
  );

  @override
  bool operator ==(Object other) =>
      other is SubtitleFallbackFace &&
      other.family == family &&
      other.win32Family == win32Family &&
      other.regularWeight == regularWeight &&
      other.boldWeight == boldWeight;

  @override
  int get hashCode =>
      Object.hash(family, win32Family, regularWeight, boldWeight);

  @override
  String toString() =>
      'SubtitleFallbackFace($family / $win32Family, '
      '$regularWeight/$boldWeight)';
}

FontWeight _fontWeightOf(int value) {
  // FontWeight 只有 100 的整数倍档：系统字重（如 350 / 950）就近取档。
  final int clamped = value.clamp(100, 900).toInt();
  final int index = ((clamped + 50) ~/ 100) - 1;
  return FontWeight.values[index
      .clamp(0, FontWeight.values.length - 1)
      .toInt()];
}

/// 一次原生解析的结果：完整 face 列表（只追加、下标不变）+ 与入参码位逐个
/// 对应的 face 下标（-1 = 没有任何系统字体能画它）。
@immutable
class SubtitleFallbackBatch {
  const SubtitleFallbackBatch({required this.faces, required this.faceIndexes});

  final List<SubtitleFallbackFace> faces;
  final List<int> faceIndexes;

  /// 解析 `resolveFallbackFaces` 的回包；形状不对返回 null。
  static SubtitleFallbackBatch? fromChannel(Object? raw) {
    if (raw is! Map) return null;
    final Object? rawFaces = raw['faces'];
    final Object? rawIndexes = raw['faceIndexes'];
    if (rawFaces is! List || rawIndexes is! List) return null;
    final List<SubtitleFallbackFace> faces = <SubtitleFallbackFace>[];
    for (final Object? f in rawFaces) {
      if (f is! Map) return null;
      final Object? family = f['family'];
      final Object? win32 = f['win32Family'];
      final Object? regular = f['regularWeight'];
      final Object? bold = f['boldWeight'];
      if (family is! String || win32 is! String) return null;
      if (regular is! int || bold is! int) return null;
      faces.add(
        SubtitleFallbackFace(
          family: family,
          win32Family: win32,
          regularWeight: regular,
          boldWeight: bold,
        ),
      );
    }
    return SubtitleFallbackBatch(
      faces: faces,
      faceIndexes: <int>[for (final Object? i in rawIndexes) i is int ? i : -1],
    );
  }
}

/// 把一批码位交给平台解析（按字幕文本出现顺序）。
typedef SubtitleFallbackResolver =
    Future<SubtitleFallbackBatch?> Function(Int32List codepoints);

Future<SubtitleFallbackBatch?> _resolveViaChannel(Int32List codepoints) async {
  final Object? raw = await FushiChannels.subtitleFontFallback.invoke<Object?>(
    FushiSubtitleFontFallbackMethods.resolveFallbackFaces,
    codepoints,
  );
  return SubtitleFallbackBatch.fromChannel(raw);
}

/// ASS 缺字体回退的**单一真相源**：码位 → 系统回退面。
///
/// 系统回退是平台给的答案，不由 Fushi 猜：原生侧照 libass 该平台字体提供者的
/// `get_fallback` 向系统查——Windows 走 DirectWrite（Arial 基底、MEDIUM、空
/// locale，`windows/runner/subtitle_font_fallback.h`），macOS 走 CoreText
/// （`CTFontCreateForString`，`macos/Runner/FushiSubtitleFontFallback.swift`），
/// Linux 走 fontconfig（`FcFontSort` 排好的 sans-serif 回退列表，
/// `linux/runner/subtitle_font_fallback.h`）——并保留 libass 的「face 按加入顺序、
/// 先查已有 face」语义。字幕 overlay 的字形渲染、ASS cell/em 字号换算与 strut
/// 行盒都只读这里，三者永远落在同一个面上。
///
/// 只有原生侧实现了查询的平台 [isActive]（有 mpv 的三个桌面端）；其余平台 overlay
/// 走既有回退链。查询是异步的：字幕加载时 [prefetchText] 整轨预取；渲染时遇到
/// 还没解析的码位 [request] 补查，到货后 [revision] +1，overlay 监听它重绘。
class SubtitleSystemFontFallback {
  SubtitleSystemFontFallback({SubtitleFallbackResolver? resolver})
    : _resolver = resolver;

  /// 进程级实例；原生侧实现了 `resolveFallbackFaces` 的平台才带解析器。
  static SubtitleSystemFontFallback instance = SubtitleSystemFontFallback(
    resolver: FushiSubtitleFontFallbackMethods.resolveFallbackFaces.isSupported
        ? _resolveViaChannel
        : null,
  );

  /// 测试：换成带假解析器的实例；返回值用于 tearDown 还原。
  @visibleForTesting
  static SubtitleSystemFontFallback debugReplaceInstance(
    SubtitleSystemFontFallback replacement,
  ) {
    final SubtitleSystemFontFallback previous = instance;
    instance = replacement;
    return previous;
  }

  final SubtitleFallbackResolver? _resolver;

  /// 解析结果代次：每批结果到货 +1。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<SubtitleFallbackFace> _faces = const <SubtitleFallbackFace>[];

  /// 码位 → face 下标（-1 = 无字体可画）。只存已解析的码位。
  final Map<int, int> _faceIndexOf = <int, int>{};

  /// 待查码位（保持首次出现顺序：原生按这个顺序重放 libass 的 face 追加）。
  final LinkedHashSet<int> _pending = LinkedHashSet<int>();
  final Set<int> _inFlight = <int>{};
  bool _flushScheduled = false;

  /// 本平台能问到系统回退。
  bool get isActive => _resolver != null;

  /// [codepoint] 是否已有答案（含「无字体可画」）。
  bool isResolved(int codepoint) => _faceIndexOf.containsKey(codepoint);

  /// [codepoint] 的回退面；未解析或无字体可画时 null。
  SubtitleFallbackFace? faceFor(int codepoint) {
    final int? index = _faceIndexOf[codepoint];
    if (index == null || index < 0 || index >= _faces.length) return null;
    return _faces[index];
  }

  /// 一行字幕的**行盒基准面**：文本里第一个落到非基底面（下标 > 0，即不是
  /// libass 的基底 face——Windows 上是 Arial）的字所用的面；全是基底面就用基底面；一个都没解析
  /// 返回 null。同一行的所有字形共用它定 strut（基线一致，与 libass 整行共用
  /// 基线同语义）。
  SubtitleFallbackFace? lineFaceFor(String text) {
    SubtitleFallbackFace? base;
    for (final int rune in text.runes) {
      final int? index = _faceIndexOf[rune];
      if (index == null || index < 0 || index >= _faces.length) continue;
      if (index > 0) return _faces[index];
      base ??= _faces[index];
    }
    return base;
  }

  /// 预取 [text] 里还没解析的码位（按出现顺序）。
  void prefetchText(String text) {
    if (!isActive) return;
    for (final int rune in text.runes) {
      _enqueue(rune);
    }
  }

  /// 补查单个码位（渲染时遇到未解析的字）。
  void request(int codepoint) {
    if (!isActive) return;
    _enqueue(codepoint);
  }

  void _enqueue(int codepoint) {
    if (codepoint <= 0 ||
        _faceIndexOf.containsKey(codepoint) ||
        _inFlight.contains(codepoint) ||
        !_pending.add(codepoint)) {
      return;
    }
    if (_flushScheduled) return;
    _flushScheduled = true;
    scheduleMicrotask(() => unawaited(_flush()));
  }

  Future<void> _flush() async {
    _flushScheduled = false;
    final SubtitleFallbackResolver? resolver = _resolver;
    if (resolver == null || _pending.isEmpty) return;
    final List<int> batch = _pending.toList(growable: false);
    _pending.clear();
    _inFlight.addAll(batch);
    SubtitleFallbackBatch? result;
    try {
      result = await resolver(Int32List.fromList(batch));
    } on PlatformException catch (e, stack) {
      ErrorLogService.instance.log('SubtitleSystemFontFallback', e, stack);
    } finally {
      _inFlight.removeAll(batch);
    }
    if (result == null || result.faceIndexes.length != batch.length) {
      // 平台答不上来：这批码位记为「无回退面」，overlay 对它们走既有回退链，
      // 不反复重查。
      for (final int codepoint in batch) {
        _faceIndexOf[codepoint] = -1;
      }
    } else {
      // face 列表原生侧只追加，整份替换即可（旧下标仍指向同一个面）。
      _faces = List<SubtitleFallbackFace>.unmodifiable(result.faces);
      for (int i = 0; i < batch.length; i++) {
        _faceIndexOf[batch[i]] = result.faceIndexes[i];
      }
    }
    revision.value++;
  }
}
