/// 「Fushi 卡片」的媒体字段能不能交给复习页的**原生**卡面画（见
/// `SrsRenderedCard.fushiCardDefinitions` 与 app 侧 `srs_fushi_card_view.dart`）。
///
/// 原生卡面认得制卡链路写出的全部媒体形态：Picture 里的 `<img src>`（栅格图片、GIF / WebP
/// 动图、AVIF 静图与动图）、视频片段（WebM `<video>` / MP4 `[sound:]`，原生片段播放器），
/// 音频字段里的 `[sound:]` 与内嵌重播按钮 + `<audio src>`。只有原生确实画不出来的形态才留在
/// 整面 WebView（与 Anki 同一份 Fushi 卡片模板）：
///
/// - SVG / 远程 URL 的 `<img>`；
/// - Picture 里图片、片段之外的其它内容（文字、按钮、非视频的 `[sound:]`）；
/// - 音频字段里的 `<video>` / `<iframe>` 等嵌入元素。
///
/// 判据是「原生能不能把这些字段**原样**画全」，不是挑卡型：画得全就原生，画不全就整面
/// WebView，两边用的是同一份模板设计。
library;

import 'package:fushi_anki/fushi_anki_core.dart';

import 'package:fushi_engine/srs/srs_builtin.dart';

/// 原生卡面直接画的图片字段。
final String kSrsFushiNativePictureField = FushiFieldRole.media.fushiCardName;

/// 原生卡面按 `[sound:]` 出播放按钮的音频字段。
final List<String> kSrsFushiNativeAudioFields = <String>[
  FushiFieldRole.termAudio.fushiCardName,
  FushiFieldRole.sentenceAudio.fushiCardName,
];

final RegExp _img = RegExp(r'<img\b[^>]*>', caseSensitive: false);
final RegExp _imgSrc = RegExp(
  // 带引号或不带引号（`<img src=x.jpg>`，老制卡工具 / Anki 字段常见，浏览器同样认）。
  r'''\ssrc\s*=\s*(?:(["'])([^"']*)\1|([^\s"'=<>`]+))''',
  caseSensitive: false,
);

/// 不带内容的排版包装（`<div><img></div>`、`<br>`）：去掉后不影响「只有图片」的判断。
final RegExp _wrapperTag = RegExp(
  r'</?(?:div|span|p|br|figure)\b[^>]*>',
  caseSensitive: false,
);
final RegExp _nbsp = RegExp(r'&nbsp;|&#160;| ', caseSensitive: false);

/// 音频字段里原生卡面认不了的元素。制卡内嵌的重播按钮 + `<audio src>` 原生认得
/// （app 侧 `srsAudioSources` 出按钮、`srsCardMediaNames` 排进自动播放）。
final RegExp _foreignAudioElement = RegExp(
  r'<(?:video|object|embed|iframe)\b',
  caseSensitive: false,
);

/// Picture 里的视频片段：WebM 内嵌 `<video …></video>`（原生 `SrsCardVideoClip` 播）。
final RegExp _videoElement = RegExp(
  r'<video\b[^>]*>(?:\s*<source\b[^>]*>)*\s*(?:</video>)?',
  caseSensitive: false,
);

/// Picture 里的 MP4 片段：`[sound:x.mp4]`（Anki 惯例），原生同样当视频片段播。
final RegExp _videoSound = RegExp(
  r'\[sound:[^\]]+\.(?:webm|mp4|m4v|mov|mkv)\]',
  caseSensitive: false,
);

final RegExp _schemePrefix = RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*:');

String _unescapeAttr(String s) => s
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// `<img src>` 的值原生能不能画：栅格 `data:image/...` 与媒体库裸文件名可以；
/// SVG（原生不渲染）与远程 / 其它 scheme 不行。
bool _nativeImageSource(String src) {
  final String s = src.trim();
  if (s.isEmpty) return false;
  final String lower = s.toLowerCase();
  if (lower.startsWith('data:')) {
    return lower.startsWith('data:image/') &&
        !lower.startsWith('data:image/svg');
  }
  if (_schemePrefix.hasMatch(s) || s.startsWith('/')) return false;
  return !lower.endsWith('.svg');
}

/// 回退原因里引用原文的长度上限。
const int _kDetailMax = 80;

String _clip(String s) {
  final String t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length <= _kDetailMax ? t : '${t.substring(0, _kDetailMax)}…';
}

/// [fields]（按字段名，已展开）里的媒体原生卡面画不全时，第一处画不了的原文（见文件头）；
/// 画得全为 null。字段还是旧名（`Picture`、`ExpressionAudio`）时按旧名取，与原生卡面
/// 读字段的口径一致。
String? srsFushiCardMediaProbe(Map<String, String> fields) {
  for (final String name in kSrsFushiNativeAudioFields) {
    final String? value = FushiCardFields.value(fields, name);
    if (value == null) continue;
    final Match? foreign = _foreignAudioElement.firstMatch(value);
    if (foreign != null) {
      return '$name: ${_clip(value.substring(foreign.start))}';
    }
  }
  final String picture =
      (FushiCardFields.value(fields, kSrsFushiNativePictureField) ?? '')
          .replaceAll(_videoElement, '')
          .replaceAll(_videoSound, '');
  final List<String> sources = <String>[];
  for (final Match m in _img.allMatches(picture)) {
    final Match? src = _imgSrc.firstMatch(m.group(0)!);
    if (src == null) {
      return '$kSrsFushiNativePictureField: ${_clip(m.group(0)!)}';
    }
    sources.add(_unescapeAttr(src.group(2) ?? src.group(3)!));
  }
  final String rest = picture
      .replaceAll(_img, '')
      .replaceAll(_wrapperTag, '')
      .replaceAll(_nbsp, '')
      .trim();
  if (rest.isNotEmpty) return '$kSrsFushiNativePictureField: ${_clip(rest)}';
  for (final String src in sources) {
    if (!_nativeImageSource(src)) {
      return '$kSrsFushiNativePictureField: <img src="${_clip(src)}">';
    }
  }
  return null;
}

/// [fields]（按字段名，已展开）里的媒体原生卡面能否原样画全（见文件头）。
bool srsFushiCardMediaIsNative(Map<String, String> fields) =>
    srsFushiCardMediaProbe(fields) == null;

/// 卡面没走原生、退回整面 WebView 的原因类别。名字即 wire / 诊断日志里的值，不改名。
enum SrsCardNativeFallbackCode {
  /// 不是内置 Fushi 卡片（非 Fushi 卡片另走原生 HTML 判据，见 [html]）。
  notBuiltin,

  /// 样式表与任一版内置样式都不一致。
  cssModified,

  /// 正面模板骨架被改过（或区块结构坏了）。
  frontTemplate,

  /// 背面模板骨架被改过（或区块结构坏了）。
  backTemplate,

  /// 媒体字段里有原生画不了的内容。
  media,

  /// 字段区块 / HTML 区块里有原生 HTML 子集画不了的写法（app 侧判）。
  block,

  /// 非 Fushi 卡片的 HTML / CSS 不在原生 HTML 子集里（app 侧判）。
  html,

  /// 远程主机没带回退原因（老版本主机）。
  remoteUnknown,
}

/// 卡面退回整面 WebView 的原因：类别 + 第一处不一致的原文（骨架差异处前后约 40 字、
/// 媒体里第一段画不了的内容、HTML 子集第一句画不了的写法）。
class SrsCardNativeFallback {
  const SrsCardNativeFallback(this.code, [this.detail = '']);

  final SrsCardNativeFallbackCode code;
  final String detail;

  /// wire / 日志形式：`code` 或 `code: detail`。
  @override
  String toString() => detail.isEmpty ? code.name : '${code.name}: $detail';

  @override
  bool operator ==(Object other) =>
      other is SrsCardNativeFallback &&
      other.code == code &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(code, detail);
}

/// 原生混合渲染要的东西：只含释义区的背面 HTML（交给释义 WebView）与正面 / 背面的区块布局。
/// 布局里的 HTML 区块（[FushiCardHtmlItem]）已按笔记字段展开，app 侧交给原生 HTML 渲染器。
///
/// [css] 是释义 WebView 用的样式表：样式是当前内置版时就是笔记类型的原样式；是历史内置版
/// （冻住的旧版本，见 `fushiCardCssIsBuiltin`）时换成**当前**内置样式——释义 HTML 由当前的
/// [fushiCardDefinitionsTemplateFor] 生成，类名要和样式对得上。
typedef SrsFushiCardNative = ({
  String definitions,
  List<FushiCardItem> front,
  List<FushiCardItem> back,
  String css,
});

/// [srsFushiCardNative] 的结果：能原生画时 [native] 非 null；否则 [fallback] 说明卡在哪一道。
typedef SrsFushiCardNativeProbe = ({
  SrsFushiCardNative? native,
  SrsCardNativeFallback? fallback,
});

/// 一张卡能否走原生混合渲染：内置 Fushi 卡片、样式是某一版内置样式（[fushiCardCssIsBuiltin]）、
/// 正面与背面都认得出区块布局（[fushiCardLayoutProbe]：当前骨架上调序 / 增删区块、改内置
/// 区块选项、字段区块、HTML 区块；历史登记里的旧版本；自证标记一致的未知新骨架）、媒体
/// 原生画得全（[srsFushiCardMediaProbe]）。能则返回释义区 HTML 与正背面布局，否则带上卡在
/// 哪一道的原因（[SrsCardNativeFallback]，整面 WebView）。HTML 区块原生画不画得了由 app 侧
/// 再判（画不了同样整面 WebView）。
///
/// 复习页渲染（`SrsDbStore.renderCard`）与笔记编辑页的实时预览共用这一处判据：两边若各写
/// 一份，编辑页预览会退回整面 WebView，与复习页画出来的不是同一张卡（片段 / 图片尺寸都不同）。
///
/// [front] / [back] 是名字形式的模板；[fieldsByName] 已展开共享样式引用。同一笔记类型下
/// 另加的模板（反向卡等）同样按它自己的正背面判定。
SrsFushiCardNativeProbe srsFushiCardNative({
  required String? builtinKey,
  required String front,
  required String back,
  required String css,
  required Map<String, String> fieldsByName,
  required int cardOrd,
  AnkiCardSpecialFields specials = const AnkiCardSpecialFields(),
}) {
  SrsFushiCardNativeProbe off(SrsCardNativeFallbackCode code, [String? d]) =>
      (native: null, fallback: SrsCardNativeFallback(code, d ?? ''));
  if (builtinKey != kSrsBuiltinFushiCardKey) {
    return off(SrsCardNativeFallbackCode.notBuiltin, builtinKey ?? '');
  }
  if (!fushiCardCssIsBuiltin(css)) {
    return off(SrsCardNativeFallbackCode.cssModified);
  }
  final FushiCardLayoutProbe frontLayout = fushiCardLayoutProbe(
    front,
    FushiCardSide.front,
  );
  final List<FushiCardItem>? frontItems = frontLayout.items;
  if (frontItems == null) {
    return off(SrsCardNativeFallbackCode.frontTemplate, frontLayout.mismatch);
  }
  final FushiCardLayoutProbe backLayout = fushiCardLayoutProbe(
    back,
    FushiCardSide.back,
  );
  final List<FushiCardItem>? backItems = backLayout.items;
  if (backItems == null) {
    return off(SrsCardNativeFallbackCode.backTemplate, backLayout.mismatch);
  }
  final String? media = srsFushiCardMediaProbe(fieldsByName);
  if (media != null) return off(SrsCardNativeFallbackCode.media, media);
  final FushiCardBlockItem defs =
      backItems
          .whereType<FushiCardBlockItem>()
          .where(
            (FushiCardBlockItem x) => x.block == FushiCardBlock.definitions,
          )
          .firstOrNull ??
      FushiCardBlockItem(FushiCardBlock.definitions);
  final String definitions = renderAnkiCard(
    questionTemplate: front,
    answerTemplate: fushiCardDefinitionsTemplateFor(defs),
    noteFields: fieldsByName,
    cardOrd: cardOrd,
    isCloze: false,
    specials: specials,
  ).answer;
  final Map<String, String> all = ankiFieldMapWithSpecials(
    noteFields: fieldsByName,
    cardOrd: cardOrd,
    specials: specials,
  );
  List<FushiCardItem> resolve(List<FushiCardItem> items) =>
      List<FushiCardItem>.unmodifiable(<FushiCardItem>[
        for (final FushiCardItem x in items)
          if (x is FushiCardHtmlItem)
            FushiCardHtmlItem(
              renderAnkiCardSide(
                template: x.html,
                fields: all,
                cardOrd: cardOrd,
              ),
              wrapped: x.wrapped,
            )
          else
            x,
      ]);
  return (
    native: (
      definitions: definitions,
      front: resolve(frontItems),
      back: resolve(backItems),
      css: fushiCardCssIsDefault(css) ? css : kFushiCardStylingCss,
    ),
    fallback: null,
  );
}
