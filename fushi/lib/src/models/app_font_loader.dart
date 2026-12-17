import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;
import 'package:fushi/src/media/video/ass_font_metrics.dart';
import 'package:fushi/src/media/video/subtitle_font_names.dart';
import 'package:fushi/src/models/font_face_weight.dart';
import 'package:fushi/src/reader/reader_settings.dart' show ReaderCustomFontCss;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show NativeLibraryUnavailableError;
import 'package:path/path.dart' as p;

/// Registers a user-imported custom font with the Flutter engine so it can be
/// used for the app-wide UI [TextTheme], not just the reader WebView.
///
/// The reader serves font files to its WebView via CSS `@font-face`; that path
/// never touches the Flutter engine. To make a font file usable by Flutter
/// widgets it must be loaded at runtime through [FontLoader] — there is no
/// pubspec asset declaration for user files. This helper resolves entries from
/// the passed font list (TODO-049: the app-wide UI target, `appUiFonts`) and
/// returns the family name(s) to feed into `TextStyle.fontFamily` /
/// `fontFamilyFallback`: [resolveAndLoadAll] for targets that consume the whole
/// ordered list as a fallback chain, [resolveAndLoad] for single-family targets.
class AppFontLoader {
  AppFontLoader._();

  /// Raw sfnt the Flutter engine loads as-is.
  static const Set<String> _directExtensions = <String>{'.ttf', '.otf', '.ttc'};

  /// Family names already registered this process. [FontLoader] cannot unload a
  /// family, so re-registering the same one is wasteful and pointless. Names are
  /// derived from file identity ([fontEntryFamilyName]), so a different file
  /// under the same display name gets its own family instead of hitting this
  /// set (BUG-6231). WOFF / WOFF2 are decoded to sfnt by
  /// [FontFileHealth.loadSfnt] before registration.
  static final Set<String> _loadedFamilies = <String>{};

  /// 这个字体条目能否被 Windows native 分层窗（DirectWrite）真正用上。
  ///
  /// [path] 为 null = 系统字体，native 按族名找，恒 true。文件字体只有裸 sfnt
  /// （[_directExtensions]）能被 DirectWrite 的本地文件 API 吃下；WOFF/WOFF2 在
  /// Flutter 侧能解码（[_resolveEntry]），native 侧不能。
  ///
  /// [resolveForNativeOverlay] 用它跳过不可用项，字体库 UI 用它把对应用途的开关
  /// 置灰——**同一个判据两处共用**，否则 UI 会让用户勾一个浮窗静默忽略的字体，
  /// 表现就是「设了不生效」且毫无反馈。
  static bool nativeOverlayCanUse(String? path) =>
      path == null ||
      _directExtensions.contains(p.extension(path).toLowerCase());

  /// Resolves the first font the Windows native DirectWrite overlay can use.
  ///
  /// System fonts carry only a family name. Imported fonts additionally carry
  /// their canonical file path so the runner can build a private DirectWrite
  /// font collection without installing the font globally. DirectWrite's local
  /// file API accepts raw OpenType containers; WOFF/WOFF2 entries are therefore
  /// skipped here and resolution continues to the next enabled entry (Flutter
  /// targets still support them through [_resolveEntry]'s decoder).
  ///
  /// Returning a record keeps the MethodChannel boundary explicit and avoids
  /// pretending a process-private Flutter [FontLoader] registration is visible
  /// to the separate Win32 DirectWrite renderer.
  static ({String family, String? path})? resolveForNativeOverlay(
    List<Map<String, dynamic>> fonts, {
    required Iterable<String> allowedDirectories,
  }) {
    final Set<String> allowedRoots = allowedDirectories
        .where((String path) => path.isNotEmpty)
        .map(p.canonicalize)
        .toSet();
    // 字体清单来自偏好里存的 JSON（可能是旧版本写的）：按型取，形状不符的项跳过。
    for (final Map<String, dynamic> font in fonts) {
      if (font['enabled'] == false) continue;
      final String? rawName = switch (font['name']) {
        final String name => name,
        _ => null,
      };
      if (rawName == null) continue;
      final String family = ReaderCustomFontCss.normalizedFontFamilyName(
        rawName,
      );
      if (family.isEmpty) continue;

      final Object? pathValue = font['path'];
      if (pathValue == null) return (family: family, path: null);
      if (pathValue is! String) continue;
      final String rawPath = pathValue;
      if (!nativeOverlayCanUse(rawPath)) continue;
      final String? safePath = ReaderCustomFontCss.safeFontPath(
        rawPath,
        allowedRoots: allowedRoots,
      );
      // 与字体库 / CSS / 引擎注册同一个判据（FontFileHealth）：坏文件交给 native，
      // DirectWrite / CoreText / fontconfig 加载失败后只会静默退回默认字族。
      if (safePath == null || !FontFileHealth.of(safePath).isOk) continue;
      // 家族名照旧给显示名：native 端按 [path] 建私有字体集，显示名只是提示（对不上时
      // 取文件自己的第一个家族），不与 Flutter 引擎的家族名空间相交。
      return (family: family, path: safePath);
    }
    return null;
  }

  /// Resolves the app-wide custom font from [fonts] (the `customFonts` list,
  /// each entry `{name, path, enabled}`), registering its file with the engine
  /// when needed. Returns the family name to use, or `null` when no usable
  /// custom font is set — the caller then falls back to the language default.
  ///
  /// Stops at the first usable entry: targets that render with a single family
  /// (video subtitles, which carry their own CJK fallback chain) must not pay
  /// for registering fonts they will never reference. Targets that DO consume
  /// the whole ordered list use [resolveAndLoadAll].
  static Future<String?> resolveAndLoad(
    List<Map<String, dynamic>> fonts,
  ) async {
    for (final Map<String, dynamic> font in fonts) {
      final String? family = await _resolveEntry(font);
      if (family != null) return family;
    }
    return null;
  }

  /// Resolves **every** usable entry of [fonts], in the user's order, and
  /// registers each one with the engine.
  ///
  /// The font library is an ordered list, and for the app-UI target that order
  /// IS the fallback chain (`TextStyle.fontFamily` + `fontFamilyFallback`, see
  /// `app_ui_font_chain.dart`). [resolveAndLoad] returning only the first entry
  /// silently dropped every later one — a user whose primary font lacks a glyph
  /// never reached their own second choice, the engine's default fallback took
  /// over instead. A family that is never registered here is a dead name in a
  /// Flutter fallback chain, so registration must cover the whole list.
  ///
  /// Unusable entries (disabled / unnamed / unreadable / undecodable) are
  /// skipped, never throwing; the result keeps the surviving entries' order.
  static Future<List<String>> resolveAndLoadAll(
    List<Map<String, dynamic>> fonts,
  ) async {
    // 各条目并发解析（读文件 + 解码 + 注册互不依赖），结果按用户顺序收集——
    // 一条 CJK 字体十几二十 MB，三条链串行装是首帧前的可见等待。
    final List<String?> resolved = await Future.wait<String?>(
      fonts.map(_resolveEntry),
    );
    final List<String> families = <String>[];
    for (final String? family in resolved) {
      // 同名条目只保留一次：重复家族名在回退链里没有意义（引擎按名解析），
      // 只会让「第几个生效」变得无法推理。
      if (family != null && !families.contains(family)) families.add(family);
    }
    return families;
  }

  /// 同一文件（同一派生家族名）正在注册中的 future：并发解析时几条链里的同一个文件只装
  /// 一次，后来者等前者的结果（[FontLoader] 不能卸载，重复注册只是白读白解一遍）。
  ///
  /// 键是 [fontEntryFamilyName] 派生出的家族名，它编码了文件身份（规范路径 + 大小 +
  /// mtime），所以「同键」就是「同一份字节」：前者失败，后者重试也只会同样失败。以前键是
  /// 显示名，两个不同文件同名时后者要么被当成已注册跳过（BUG-6231），要么得绕开前者的
  /// 失败结果重装自己那份。
  static final Map<String, Future<String?>> _inFlight =
      <String, Future<String?>>{};

  /// Resolves one `{name, path, enabled}` entry to a registered family name, or
  /// null when the entry is unusable. Registration is idempotent per file.
  static Future<String?> _resolveEntry(Map<String, dynamic> font) async {
    final bool enabled = switch (font['enabled']) {
      final bool v => v,
      _ => true,
    };
    if (!enabled) return null;

    final String? rawName = switch (font['name']) {
      final String v => v,
      _ => null,
    };
    if (rawName == null) return null;

    final Object? pathValue = font['path'];
    // System font (no imported file): the platform resolves it by family
    // name directly, no FontLoader registration is possible or needed.
    if (pathValue == null) {
      return fontEntryFamilyName(name: rawName, file: null);
    }
    if (pathValue is! String) return null;

    // 能不能用只问 FontFileHealth（与字体库徽标、阅读器 / 词典 / 卡面 CSS、WebView 字体
    // 拦截器同一个判据）；家族名按文件身份派生（与 CSS 同一个函数）。
    final FontFileHealth health = FontFileHealth.of(pathValue);
    if (!health.isOk) return null;
    final String? family = fontEntryFamilyName(name: rawName, file: health);
    if (family == null) return null;

    if (_loadedFamilies.contains(family)) return family;
    final Future<String?>? pending = _inFlight[family];
    if (pending != null) return pending;
    final Future<String?> loading = _loadFileFamily(health, family, rawName);
    _inFlight[family] = loading;
    try {
      return await loading;
    } finally {
      _inFlight.remove(family);
    }
  }

  static Future<String?> _loadFileFamily(
    FontFileHealth health,
    String family,
    String displayName,
  ) async {
    FontFileHealth checked = health;
    try {
      // 读 + 判定 + （WOFF / WOFF2）后台 isolate 解码一次做完：FontLoader 只吃裸 sfnt。
      final ({FontFileHealth health, Uint8List? sfnt}) loaded =
          await FontFileHealth.loadSfnt(health.path);
      checked = loaded.health;
      final Uint8List? bytes = loaded.sfnt;
      if (bytes == null) return null;
      // 判定之后文件被换掉（身份变了）：这一轮不注册，下一次刷新按新身份重来。
      if (checked.version != health.version) return null;
      final FontLoader loader = FontLoader(family)
        ..addFont(
          Future<ByteData>.value(
            bytes.buffer.asByteData(bytes.offsetInBytes, bytes.lengthInBytes),
          ),
        );
      await loader.load();
      _loadedFamilies.add(family);
      // 这个 family 只有这一个 face：登记它的字重，卡面等强调处据此避开引擎合成
      // 假粗体（单字重手写体被 w600/w700 描边糊字，反馈 KuZmUL3U-l）。
      FontFaceWeightRegistry.register(family, sfntWeightClass(bytes));
      // 字幕样式按字体内部家族名或显示名点这个文件时，映射到本处的派生家族名
      // （BUG-6231：引擎家族名带文件身份，ASS 按字面永远对不上）。先于下面的字号索引
      // 登记：那边的 revision 触发字幕重绘时映射已就位。
      final List<SfntFaceCellMetrics> faces = parseSfntCellMetrics(bytes);
      SubtitleFontNameIndex.instance.registerImported(
        family: family,
        displayName: displayName,
        faceFamilies: <String>[
          for (final SfntFaceCellMetrics face in faces) ...face.families,
        ],
      );
      // BUG-897：自定义字体不在系统字体目录（扫描不到），把字节同步喂进 ASS 字号
      // 换算索引（OS/2 win cell 语义），别名=本处注册的家族名——视频字幕用自定义
      // 字体时字号也与 mpv/libass 同源。
      AssFontCellIndex.instance.registerFontBytes(
        bytes,
        aliases: <String>[family],
      );
    } on NativeLibraryUnavailableError {
      // fushi_compute 是硬依赖：加载不了是部署缺陷，不并进「这份字体装不上 → null」。
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('AppFontLoader.resolveAndLoad', e, stack);
      // 引擎拒收：记进同一份判定，CSS / 拦截器 / 字体库徽标随之一致地排除它。
      FontFileHealth.markUndecodable(checked, 'engine rejected font: $e');
      return null;
    }
    return family;
  }
}
