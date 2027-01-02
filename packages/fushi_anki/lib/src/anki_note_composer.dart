import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:meta/meta.dart';

import 'anki_compact_glossaries.dart';
import 'anki_glossary_css.dart';
import 'anki_models.dart';
import 'card_source_link.dart';
import 'fushi_card_fields.dart';
import 'fushi_field_role.dart';
import 'lapis_note_type.dart';
import 'mined_field_preview.dart';
import 'note_type_preset.dart';

/// TODO-779：单词远程音频获取的结果载体。两 backend 的远程音频路径
/// （`_prepareWordAudio` / `_addRemoteAudio`）共用，把过去只能返回的裸 ref
/// （`String?`，失败时静默 `null`）升级成「ref + 可见失败原因」二元组。
///
/// - [ref] 非空 = 成功：裸媒体引用（AnkiConnect 的裸文件名 / AnkiDroid `addFileToMedia`
///   返回的文件名），调用方包成 `[sound:ref]` 写进卡片。
/// - [failureReason] 非空 = **可见失败**：卡片仍会建好但音频落空，原因（含 HTTP 码/URL）
///   冒泡到 [MineOutcome.audioWarning]，让用户看到「音频获取失败」而非盲猜。
/// - 两者皆 `null` = 本就没有音频要取（[AnkiAudioRefKind.empty]）或本地文件缺失，
///   不是错误、无需提示（与旧版静默 `null` 行为一致，Never break userspace）。
///
/// **关键不变式**：[failureReason] 非空时 [ref] 必须为 `null`——绝不把非 200 的错误
/// 响应体当 .mp3 字节写入媒体（HBK-AUDIT-019：会嵌坏文件）。
@immutable
class AudioFetchOutcome {
  const AudioFetchOutcome._({this.ref, this.failureReason})
    : assert(
        ref == null || failureReason == null,
        'A successful audio fetch (ref) cannot also carry a failure reason.',
      );

  /// 成功：拿到裸媒体引用 [ref]。
  const AudioFetchOutcome.stored(String ref) : this._(ref: ref);

  /// 没有音频要取 / 本地文件缺失：既非成功也非可见失败（不提示）。
  const AudioFetchOutcome.none() : this._();

  /// 可见失败：[reason] 含 HTTP 码/URL 或异常摘要，冒泡到 [MineOutcome.audioWarning]。
  const AudioFetchOutcome.failed(String reason) : this._(failureReason: reason);

  /// 非空 = 成功取得的裸媒体引用（包成 `[sound:ref]`）。
  final String? ref;

  /// 非空 = 可见失败原因（卡片仍建好，音频落空）。
  final String? failureReason;
}

/// TODO-779：字段渲染的结果载体。把渲染出的卡片字段 [fields] 与**部分成功**信号
/// [audioWarning]（单词远程音频下载失败原因）一起回传，让 `_mineEntryInner` /
/// `updateMinedNote` 的成功分支能把警告带进 [MineOutcome.success]。
@immutable
class RenderedMinedFields {
  const RenderedMinedFields(this.fields, {this.audioWarning});

  /// 渲染出的卡片字段（字段名 → 值，仅含非空值）。
  final Map<String, String> fields;

  /// 非空 = 单词远程音频下载失败的简短原因（含 HTTP 码/URL），来自
  /// [AudioFetchOutcome.failureReason]。
  final String? audioWarning;
}

/// 封面媒体扩展名里属于**视频片段**的那几种（不渲染成 `<img>`）。
const Set<String> kAnkiVideoCoverExtensions = <String>{'mp4', 'webm'};

/// 视频片段里在卡片内 `<video>` **内嵌**播放的扩展名（其余视频走 `[sound:]`）。
///
/// 只有 WebM：Anki 桌面的 Qt WebEngine 不带专利编解码器，**没有 H.264 也没有 AAC**，
/// `<video>` 放 MP4 会失败；VP9/AV1 + Opus 的 WebM 在 Anki 桌面与 AnkiDroid WebView 都
/// 能内嵌解码。Anki 的媒体检查认 `<video src>`（rslib `text.rs` 的媒体标签正则含
/// `video`），不会把片段当成未使用媒体删掉。
const Set<String> kAnkiInlineVideoCoverExtensions = <String>{'webm'};

String _lowerExtension(String name) {
  final int dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// 路径 / 文件名是否为卡片内嵌播放的视频片段（见 [kAnkiInlineVideoCoverExtensions]）。
bool isAnkiInlineVideoCover(String? pathOrName) =>
    pathOrName != null &&
    kAnkiInlineVideoCoverExtensions.contains(_lowerExtension(pathOrName));

/// 纯函数：把已写入 Anki 媒体库的封面文件名 [mediaName] 渲染成卡片字段里的引用串。
///
/// - 图片（jpg / png / gif / webp / avif…）→ `<img src="name">`（`src` 做 HTML 转义；
///   文件名由内容哈希定，实际不含特殊字符，转义只是守底线）；
/// - 内嵌视频（[kAnkiInlineVideoCoverExtensions]：WebM 音画同步片段）→
///   [inlineVideoCoverHtml]，翻面自动播放一次、带播放条；
/// - 其余视频（MP4）→ `[sound:name]`——Anki 桌面用 mpv 弹窗播放，AnkiDroid 用内置
///   VideoView（`<video>` 在 Anki 桌面没有 H.264 解码器，见上）。
///
/// AnkiConnect 与 AnkiDroid 两个 backend 必须都经这里出引用串，杜绝一边会播视频、
/// 另一边把视频塞进 `<img>` 变成坏图。
String coverMediaRef(String mediaName) {
  final String extension = _lowerExtension(mediaName);
  if (kAnkiInlineVideoCoverExtensions.contains(extension)) {
    return inlineVideoCoverHtml(mediaName);
  }
  if (kAnkiVideoCoverExtensions.contains(extension)) {
    return '[sound:$mediaName]';
  }
  return '<img src="${const HtmlEscape().convert(mediaName)}">';
}

/// 在所有内嵌片段里挑**可见**的那一个从头播放、其余暂停的 JS（单行、无反斜杠 /
/// 反引号 / `${`）。
///
/// 为什么要挑：Lapis 背面把 `{{Picture}}` 渲染三次，由 CSS 按布局只显示一处——三个
/// `<video>` 都在 DOM 里，写 `autoplay` 属性会让隐藏的两个也出声（三重叠音）。
///
/// 为什么禁那三种字符：句子音频字段里的重播按钮会被 Lapis 插进一个 JS 模板字面量
/// （`addAudioButtons` 里的 `` `{{ExpressionAudio}}…{{SentenceAudio}}` ``），反引号 /
/// `${` / 反斜杠都会改写或截断那段字面量。守卫见 `inline_video_cover_test.dart`。
const String _inlineVideoPlayVisibleJs =
    "var vs=Array.prototype.slice.call(document.querySelectorAll('video.fushi-inline-video'));"
    'var v=vs.filter(function(e){return e.offsetParent!==null;})[0]||vs[0];'
    'vs.forEach(function(e){if(e!==v){e.pause();}});'
    'if(v){v.currentTime=0;var p=v.play();if(p&&p.catch){p.catch(function(){});}}';

/// 内嵌片段的卡片 HTML：`<video>`（无 `autoplay` 属性，理由见
/// [_inlineVideoPlayVisibleJs]），翻面时由它自己的 `oncanplay` 只播可见那一个。
///
/// BUG-2837：必须是内联事件属性，不能是 `<script>`——Anki 编辑器回写字段时用
/// DOMParser 删掉所有 `script` / `link` 标签（25.9 `editor.js`），卡片在编辑器里被
/// 改过一次，翻面自动播放就永久消失。事件属性原样保留（同卡句子音频字段的
/// `onclick` / `oncanplay` 实测完好）。
///
/// 每份副本都会触发 `canplay`，重播 seek 回 0 也会再触发；第一次触发把所有副本标上
/// `data-fushi-started`，其余一律直接返回。`canplay` 在媒体载入后才来，此时整张卡
/// 已插入 DOM、CSS 已生效，可见性判得准。`play()` 被拒（卡组关了自动播放 → Anki 恢复
/// 「播放需要用户手势」）时静默吞掉，留播放条给用户手动点。
///
/// BUG-3442：卡上有内嵌单词音频（[inlineVideoWordAudioHtml]）时先播单词、`ended`
/// 之后再播片段——两者都在页内，顺序由这里串起来，不再和 Anki 原生队列抢着出声。
String inlineVideoCoverHtml(String mediaName) =>
    '<video class="fushi-inline-video" '
    'src="${const HtmlEscape().convert(mediaName)}" '
    'preload="auto" playsinline controls style="max-width:100%" '
    'oncanplay="'
    "if(this.getAttribute('data-fushi-started'))return;"
    "Array.prototype.forEach.call(document.querySelectorAll('video.fushi-inline-video'),"
    "function(e){e.setAttribute('data-fushi-started','1');});"
    '${_inlineWordAudioThenJs(_inlineVideoPlayVisibleJs)}'
    '"></video>';

/// 页面上所有内嵌单词音频副本里取第一个、其余暂停（单行、无反斜杠 / 反引号 / `${`）。
/// Lapis 把 `{{ExpressionAudio}}` 复制进 header / alt 两个按钮容器，音频没有可见性
/// 之分，只要保证同时只有一份在响。
const String _inlineWordAudioPickJs =
    "var ws=Array.prototype.slice.call(document.querySelectorAll('audio.fushi-word-audio'));"
    'var w=ws[0];ws.forEach(function(e){if(e!==w){e.onended=null;e.pause();}});';

/// 先播内嵌单词音频，`ended` 后执行 [next]；页面上没有单词音频时直接执行 [next]。
///
/// `play()` 被拒分两种：`NotAllowedError`（卡组关了自动播放、需要用户手势）时 [next]
/// 一样会被拒，什么都不做；其余（文件缺失 / 解码失败）跳过单词、照常执行 [next]，
/// 不让坏掉的单词音频把句子也吞掉。
String _inlineWordAudioThenJs(String next) =>
    _inlineWordAudioPickJs +
    'if(w){w.currentTime=0;w.onended=function(){w.onended=null;$next};'
        'var wp=w.play();if(wp&&wp.catch){wp.catch(function(err){'
        "if(err&&err.name==='NotAllowedError')return;"
        'w.onended=null;$next});}}'
        'else{$next}';

/// 手动重播句子时停掉单词音频并撤销「播完接句子」，否则单词稍后播完会把句子再
/// 从头拉一遍（单行、无反斜杠 / 反引号 / `${`）。
const String _inlineWordAudioStopJs =
    "Array.prototype.forEach.call(document.querySelectorAll('audio.fushi-word-audio'),"
    'function(e){e.onended=null;e.pause();});';

/// 同步片段卡的单词音频字段：重播按钮 + 一个隐藏 `<audio>`，取代原来的 `[sound:]`。
///
/// BUG-3442：`[sound:]` 由 Anki 原生队列在翻面时自动播放，而内嵌片段由页内
/// `oncanplay` 自己播放；原生播放结束不会通知卡片 JS，两路没法排先后，于是单词和
/// 句子同时出声。把单词音频也放进页内，由 [inlineVideoCoverHtml] 的脚本先播单词、
/// 再播片段。代价：Anki 的「重播音频」快捷键（R）不再重播单词，改用卡上的按钮。
///
/// - 按钮：只重播单词，并撤销「播完接句子」。带 `replay-button` 类，沿用 Lapis 按钮样式。
/// - `<audio>` 的 `oncanplay`：页面上**没有**内嵌片段时由它开头——播一次单词，
///   `ended` 后接句子音频字段里的隐藏 `<audio>`（句子那边见到单词音频就让出）；
///   有片段时什么都不做（画面那边的脚本负责整条顺序）。
/// - `onerror`：单词文件坏掉、又没有片段时直接放句子，不让整张卡静音。
///
/// 与句子音频字段一样会被 Lapis 插进 JS 模板字面量（`addAudioButtons`），所以同样
/// 不能有反斜杠 / 反引号 / `${` / `<script>`。守卫见 `inline_video_cover_test.dart`。
String inlineVideoWordAudioHtml(String mediaName) =>
    '<button type="button" class="replay-button fushi-word-audio-replay" '
    'aria-label="Replay word audio" '
    'onclick="event.stopPropagation();$_inlineWordAudioPickJs'
    'if(w){w.onended=null;w.currentTime=0;var p=w.play();'
    'if(p&&p.catch){p.catch(function(){});}}'
    'return false;">&#9654;</button>'
    '<audio class="fushi-word-audio" '
    'src="${const HtmlEscape().convert(mediaName)}" preload="auto" '
    'oncanplay="'
    "if(document.querySelector('video.fushi-inline-video')||"
    "document.querySelector('audio.fushi-word-audio[data-fushi-started]'))"
    'return;'
    "this.setAttribute('data-fushi-started','1');"
    '${_inlineWordAudioThenJs(_inlineAudioPlayJs)}" '
    'onerror="'
    "if(document.querySelector('video.fushi-inline-video')||"
    "document.querySelector('audio.fushi-word-audio[data-fushi-started]'))"
    'return;'
    "this.setAttribute('data-fushi-started','1');"
    '$_inlineAudioPlayJs'
    '"></audio>';

/// 页面上**没有**内嵌片段时，改用句子音频字段里的隐藏 `<audio>` 播放同一个片段文件的
/// 声音（单行、无反斜杠 / 反引号 / `${`）。
const String _inlineAudioPlayJs =
    "var a=document.querySelector('audio.fushi-inline-audio');"
    'if(a){a.currentTime=0;var q=a.play();if(q&&q.catch){q.catch(function(){});}}';

/// 内嵌片段的句子音频字段：重播按钮 + 一个隐藏 `<audio>`（同一个片段文件）。
///
/// - 按钮：页面上有内嵌片段 → 片段回到开头音画一起重播；没有（Lapis「音频卡」正面只
///   渲染 `{{SentenceAudio}}`、自定义模板把 Picture 放在另一面）→ 播隐藏 `<audio>`。
/// - `<audio>` 的 `oncanplay`：页面上**没有**内嵌片段时自动播放一次（音频卡正面照旧
///   自动出声）；有片段时什么都不做（画面那边的脚本负责播，不能叠音）；有内嵌单词
///   音频时也让出（[inlineVideoWordAudioHtml] 播完单词再接它，BUG-3442）。
/// - 按钮先停掉单词音频并撤销它的「播完接句子」，免得句子被拉两遍。
///
/// 为什么用内联事件属性而不是 `<script>`：Lapis 背面把 `{{SentenceAudio}}` 插进一个
/// `<script>` 块里的 JS 模板字面量，字段里出现 `</script>` 会让 HTML 解析器提前结束那个
/// 脚本块，整张卡背面脚本失效。守卫见 `inline_video_cover_test.dart`。
///
/// 带 `replay-button` 类：内置 Lapis 的「点例句重播」逻辑查找
/// `.fushi-sentence-audio .replay-button` 并 `click()`，于是点例句同样重播，不必改模板；
/// 带 `fushi-synced-video-replay` 类：Lapis 靠它判断这张卡是同步片段卡。
String inlineVideoSentenceAudioHtml(String mediaName) =>
    '<button type="button" class="replay-button fushi-synced-video-replay '
    'fushi-inline-video-replay" aria-label="Replay video" '
    'onclick="event.stopPropagation();$_inlineWordAudioStopJs'
    "if(document.querySelector('video.fushi-inline-video')){"
    '$_inlineVideoPlayVisibleJs}else{$_inlineAudioPlayJs}'
    'return false;">&#9654;</button>'
    '<audio class="fushi-inline-audio" '
    'src="${const HtmlEscape().convert(mediaName)}" preload="auto" '
    'oncanplay="'
    "if(document.querySelector('video.fushi-inline-video')||"
    "document.querySelector('audio.fushi-word-audio')||"
    "document.querySelector('audio.fushi-inline-audio[data-fushi-started]'))"
    'return;'
    "this.setAttribute('data-fushi-started','1');"
    'var q=this.play();if(q&&q.catch){q.catch(function(){});}'
    '"></audio>';

/// Replay the native sentence video without adding a second autoplay entry.
/// Uses client-created buttons instead of undocumented client URL schemes.
const String synchronizedVideoReplayHtml =
    '<button type="button" class="fushi-synced-video-replay" '
    'aria-label="Replay video" onclick="event.stopPropagation();'
    "var p=document.querySelector('.fushi-synced-sentence-media "
    ".replay-button, .fushi-synced-sentence-media .replaybutton, "
    ".fushi-synced-sentence-media .soundLink, "
    ".fushi-sentence-audio .replay-button, .fushi-sentence-audio .replaybutton, "
    ".fushi-sentence-audio .soundLink');"
    'if(p){p.click();}return false;">&#9654;</button>';

/// 制卡字段的纯渲染逻辑：牌组 / 笔记类型解析、标签、字段映射、媒体引用、预检。
///
/// 不依赖 Flutter：app 的各 Anki 后端经 [BaseAnkiRepository] 混入，无头服务端的
/// 落地后端也直接混入同一份，两边渲染出的卡一字不差。
mixin AnkiNoteComposer {
  /// Installed with the profile database. Never consulted by overwrite paths.
  static Future<List<String>> Function(CardSourceLink)? workTagNames;

  /// 新建一张卡要写入的全部标签。所有制卡目标（各 Anki 后端、Anki 同步、Fushi 复习）新建时
  /// 都只调这一处：「附加作品的自定义标签」在这里并进来，目标自己拼标签就会漏（BUG-6976，Fushi 复习漏过）。
  /// 覆写 / 追加已有的卡走 [buildNoteTagsForContext]，不带作品标签。
  @protected
  Future<List<String>> newNoteTags(
    AnkiSettings settings,
    AnkiMiningContext context, {
    bool nsfwCover = false,
  }) async => buildNoteTagsForContext(
    await _newNoteUserTags(settings, context),
    settings,
    context,
    nsfwCover: nsfwCover,
  );

  /// 用户标签 [userTags] 加上按设置附带的 `fushi` / 分类 / 书名 / 合集标签。
  @protected
  List<String> buildNoteTagsForContext(
    String userTags,
    AnkiSettings settings,
    AnkiMiningContext context, {
    bool nsfwCover = false,
  }) => buildNoteTags(
    userTags,
    source: context.source,
    includeHibiki: settings.tagIncludeHibiki,
    includeCategory: settings.tagIncludeCategory,
    nestTitleUnderCategory: settings.tagNestTitleUnderCategory,
    titleTag: context.bookTitleTag,
    collectionTag: context.collectionTag,
    nsfwCover: context.nsfwCover || nsfwCover,
    speechTag: context.speechSubtitle && settings.tagSpeechSubtitle
        ? sanitizeTitleTag(settings.speechSubtitleTag) ??
              kDefaultSpeechSubtitleTag
        : null,
  );

  Future<String> _newNoteUserTags(
    AnkiSettings settings,
    AnkiMiningContext context,
  ) async {
    final CardSourceLink? source = context.sourceLink;
    final Future<List<String>> Function(CardSourceLink)? resolve = workTagNames;
    if (!settings.includeWorkTags || source == null || resolve == null) {
      return settings.noteTags;
    }
    final List<String> tags = <String>[settings.noteTags];
    final Set<String> seen = settings.noteTags
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .toSet();
    for (final String name in await resolve(source)) {
      final String tag = name
          .split('::')
          .map(sanitizeTitleTag)
          .whereType<String>()
          .join('::');
      if (tag.isNotEmpty && seen.add(tag.toLowerCase())) tags.add(tag);
    }
    return tags.join(' ').trim();
  }

  /// BUG-1549：按设置解析**当前制卡目标牌组**（id 优先、name 兜底）的单一真相。
  /// 此前这段两级 firstWhereOrNull 在 AnkiConnect / AnkiDroid / AnkiMobile 三个
  /// mine 路径各复制一份；解析结果的 `name` 现在还要随 [MineOutcome.success] 带回
  /// 成功 toast（toast 不再从 `selectedDeckName` 字段猜——旧存档只有 id 时它是
  /// null，但按 id 照样落卡成功，表现为「已添加到『』」空引号）。服务端也用它说明「此刻落不落得下
  /// 卡」，所以是公开的。
  AnkiDeck? resolveSelectedDeck(AnkiSettings settings) =>
      settings.availableDecks.firstWhereOrNull(
        (AnkiDeck d) => d.id == settings.selectedDeckId,
      ) ??
      (settings.selectedDeckName != null
          ? settings.availableDecks.firstWhereOrNull(
              (AnkiDeck d) => d.name == settings.selectedDeckName,
            )
          : null);

  /// 本次制卡**实际**写进的卡组：「高级制卡」的卡组覆盖（[AnkiMiningPayload.overrides]
  /// 的 `deckName`）在 [AnkiSettings.availableDecks] 里按名精确命中就用它，否则退回
  /// [resolveSelectedDeck]。
  ///
  /// 覆盖是单次请求的裁决，不改设置里的卡组；按名而不是按 id，因为请求可能来自另一台
  /// 设备（互联转发），两边 Anki 的卡组 id 不同，但卡组名全库唯一。找不到时**不新建**
  /// 卡组——那是用户没有确认过的副作用（多半是对端的卡组列表比本机新，或拼写改过），
  /// 只留诊断说明请求了什么、实际落到哪，卡照常进设置卡组而不是整张失败。
  @protected
  AnkiDeck? resolveTargetDeck(
    AnkiSettings settings,
    AnkiMiningPayload payload,
  ) => resolveRequestedDeck(settings, payload.overrides?.deckName);

  /// [resolveTargetDeck] 的判据本体：只看点名的卡组 [requested]，没有载荷时
  /// （提示里显示「这颗按钮写进哪」）也用它。
  @protected
  AnkiDeck? resolveRequestedDeck(AnkiSettings settings, String? requested) {
    if (requested == null || requested.isEmpty) {
      return resolveSelectedDeck(settings);
    }
    final AnkiDeck? hit = settings.availableDecks.firstWhereOrNull(
      (AnkiDeck d) => d.name == requested,
    );
    if (hit != null) return hit;
    final AnkiDeck? fallback = resolveSelectedDeck(settings);
    fushiDebugPrint(
      'resolveTargetDeck: requested deck "$requested" not in '
      '${settings.availableDecks.length} available decks; '
      'falling back to "${fallback?.name}"',
    );
    return fallback;
  }

  /// 刷新后把选中项对回新清单：真实 id 优先（Anki 里改名也跟得上），名字兜底；旧版存的
  /// 列表下标不参与比较（[isAnkiListIndexId]，BUG-6819）。
  @protected
  AnkiDeck selectDeckAfterFetch(List<AnkiDeck> decks, AnkiSettings current) {
    final int? id = current.selectedDeckId;
    final bool idIsIndex = isAnkiListIndexId(
      id,
      current.availableDecks.map((AnkiDeck d) => d.id),
    );
    final String? name =
        resolveSelectedDeck(current)?.name ?? current.selectedDeckName;
    return (idIsIndex ? null : decks.firstWhereOrNull((d) => d.id == id)) ??
        decks.firstWhereOrNull((d) => d.name == name) ??
        decks.firstWhereOrNull(
          (d) => !d.name.toLowerCase().startsWith('default'),
        ) ??
        decks.first;
  }

  @protected
  AnkiNoteType selectNoteTypeAfterFetch(
    List<AnkiNoteType> noteTypes,
    AnkiSettings current,
  ) {
    final int? id = current.selectedNoteTypeId;
    final bool idIsIndex = isAnkiListIndexId(
      id,
      current.availableNoteTypes.map((AnkiNoteType t) => t.id),
    );
    final String? name =
        current.selectedNoteType?.name ?? current.selectedNoteTypeName;
    return (idIsIndex ? null : noteTypes.firstWhereOrNull((t) => t.id == id)) ??
        noteTypes.firstWhereOrNull((t) => t.name == name) ??
        NoteTypePresets.preferred(noteTypes) ??
        noteTypes.first;
  }

  @protected
  Map<String, String> fieldMappingsAfterFetch(
    AnkiNoteType selectedNoteType,
    AnkiSettings current,
  ) {
    if (NoteTypePresets.hasPreset(selectedNoteType) &&
        !_currentSelectionHasPreset(current)) {
      return NoteTypePresets.applyDefaults(selectedNoteType, {});
    }
    // 现有映射一个字段都不属于选中的笔记类型（空表，或留着上一个笔记类型的字段名）：
    // 原样沿用 = 每张卡都是空卡。按字段名补默认映射。
    // Fushi 卡片 9 个字段改过名：映射偏好里还是旧名（或 Anki 里的笔记类型还是旧名）时，
    // 先把键对到笔记类型实际的字段名上，用户配置不丢。
    return NoteTypePresets.applyDefaults(
      selectedNoteType,
      FushiCardFields.alignToFields(
        current.fieldMappings,
        selectedNoteType.fields,
      ),
    );
  }

  bool _currentSelectionHasPreset(AnkiSettings current) {
    final matched = current.availableNoteTypes.firstWhereOrNull(
      (t) =>
          t.id == current.selectedNoteTypeId ||
          t.name == current.selectedNoteTypeName,
    );
    if (matched != null) return NoteTypePresets.hasPreset(matched);
    return NoteTypePresets.nameHasPreset(current.selectedNoteTypeName);
  }

  // ── note tags：两 backend 共用（杜绝两份漂移） ──────────────────

  /// 标记每张经 Fushi 制出的卡片的固定 tag。所有 Fushi 制卡都会带上它，
  /// 便于用户在 Anki 里按来源筛选/统计。改名前的旧卡带的是字面 tag `hibiki`
  /// ——那是用户 Anki 库里的外部数据，只决定新卡默认值、不迁移不重写（W7）。
  static const String fushiTag = 'fushi';

  /// 书籍来源（EPUB 阅读、独立查词、有声书）的分类标签。
  static const String bookTag = 'book';

  /// 视频来源的分类标签。旧版本曾写入 `anime`；这里仅决定新制卡默认标签，不迁移
  /// 或重写用户 Anki 中的既有卡片，避免碰旧数据。
  static const String videoTag = 'video';

  /// galgame Hook 来源的分类标签（BUG-1137）。仅决定新制卡默认标签，既有误标
  /// `video` 的旧卡不迁移不重写。
  static const String gameTag = 'game';

  /// 音乐模块（歌词制卡）的分类标签（所有者 2026-10-24）。仅决定新制卡默认标签，
  /// 此前打成 `book` 的旧音乐卡不迁移不重写。
  static const String musicTag = 'music';

  /// 漫画阅读器的分类标签（反馈 uOanUXUIDt 拍板）。仅决定新制卡默认标签，此前打成
  /// `book` 的旧漫画卡不迁移不重写。
  static const String mangaTag = 'manga';

  /// 给制卡生成的 `<img ...>` 或可见 `<video ...>` 挂上全图模糊 + 悬停取消打码属性：
  /// 鼠标移入时平滑取消模糊，点击事件不拦截（照常触发 Lapis / Fushi 卡片放大层），
  /// 鼠标移出后恢复模糊。隐藏的托管视频源（`hidden`）不动，由 `NSFW` 标签交给模板处理。
  static String? applyHoverUnblurToCoverRef(String? coverRef) {
    if (coverRef == null || coverRef.isEmpty) return coverRef;
    if (coverRef.contains('data-fushi-blur="1"')) return coverRef;
    final RegExp tagPattern = RegExp(
      r'<(img|video)\b([^>]*)>',
      caseSensitive: false,
    );
    return coverRef.replaceFirstMapped(tagPattern, (Match m) {
      final String tagName = m.group(1)!;
      final String attrs = m.group(2)!;
      if (tagName.toLowerCase() == 'video' &&
          RegExp(r'\bhidden\b', caseSensitive: false).hasMatch(attrs)) {
        return m.group(0)!;
      }
      final bool selfClosing = attrs.trimRight().endsWith('/');
      String cleanAttrs = selfClosing
          ? attrs.trimRight().substring(0, attrs.trimRight().length - 1)
          : attrs;
      const String blurStyle = 'filter:blur(24px);transition:filter 0.2s';
      final RegExp styleAttr = RegExp(
        r'''\bstyle\s*=\s*"([^"]*)"''',
        caseSensitive: false,
      );
      if (styleAttr.hasMatch(cleanAttrs)) {
        cleanAttrs = cleanAttrs.replaceFirstMapped(styleAttr, (Match sm) {
          final String existing = sm.group(1)!.trim();
          final String sep = existing.isEmpty || existing.endsWith(';')
              ? ''
              : ';';
          return 'style="$existing$sep$blurStyle"';
        });
      } else {
        cleanAttrs = '$cleanAttrs style="$blurStyle"';
      }
      const String blurEvents =
          ' data-fushi-blur="1"'
          ' onmouseenter="this.style.filter=\'none\'"'
          ' onmouseleave="this.style.filter=\'blur(24px)\'"';
      final String closing = selfClosing ? ' />' : '>';
      return '<$tagName$cleanAttrs$blurEvents$closing';
    });
  }

  /// 把制卡来源类别映射成分类标签；`null`（未指定来源）时返回 `null`（不追加）。
  static String? _categoryTagForSource(AnkiMiningSource? source) {
    switch (source) {
      case AnkiMiningSource.book:
        return bookTag;
      case AnkiMiningSource.video:
        return videoTag;
      case AnkiMiningSource.game:
        return gameTag;
      case AnkiMiningSource.music:
        return musicTag;
      case AnkiMiningSource.manga:
        return mangaTag;
      case null:
        return null;
    }
  }

  /// 解析用户配置的 [userTags]（空白分隔，即用户自定义 DIY 标签），按开关
  /// **追加** [fushiTag] 与 [source] 对应的分类标签后去重（保序）。
  ///
  /// - 追加而非覆盖：用户已配置的 tag 全部保留，只是按开关额外多 `fushi` + 分类标签。
  /// - 顺序：用户 tag → `fushi` → 分类标签（`book`/`video`/`game`/`music`/`manga`）。
  /// - 去重：用户若已手动配置了 `fushi` 或任一分类标签，不会出现两个。
  /// - [includeHibiki]（TODO-117 开关）为 `false` 时不追加 `fushi`。
  /// - [includeCategory]（TODO-117 开关）为 `false` 时不追加分类标签；为 `true` 但
  ///   [source] 为 `null`（未指定来源，如独立查词/悬浮窗）时本就没有分类标签可加。
  /// - 两个开关默认 `true`，等价 TODO-115/062 的固定行为（Never break userspace）。
  /// - [titleTag]（TODO-681 开关，「自动添加书名到标签」）非空时追加**已清洗的书名/番名
  ///   标签**（去重后），书籍/视频同语义。
  /// - [collectionTag]（同「自动添加书名到标签」开关）非空时追加**已清洗的合集/系列名
  ///   标签**（去重后）：视频=播放列表系列名，书籍=所属合集名。与 [titleTag] 并列，二者
  ///   字面量不同则各成一个 tag，相同时由 [seen] 去重合并。
  /// - 制卡位置**不进标签**（反馈 MhQHXQI-sB）：它写进 MiscInfo 字段，见
  ///   [charPositionTargetField] / [buildMinedFields]。
  /// - [nestTitleUnderCategory]（「作品名标签挂在分类下」开关，默认关）为 `true` 且
  ///   [source] 有分类时，[titleTag] / [collectionTag] 输出为 Anki 层级标签
  ///   `<分类>::<作品名>`（如 `video::<番名>`，同 GameSentenceMiner 的 `game::<名>`），
  ///   Anki 标签树里作品名挂在分类下。与 [includeCategory] 互不依赖：后者只管要不要
  ///   **另外**单独打一个分类标签。[source] 为 `null`（无分类）时照旧输出平级作品名。
  /// - [nsfwCover]（[AnkiMiningContext.nsfwCover]）为 `true` 时追加 [kAnkiNsfwTag]，卡片模板
  ///   据此遮住卡图。必传：漏传的后端会把没遮的 NSFW 图直接亮在卡面上。
  /// - [speechTag] 非空时追加它：句子来自语音识别字幕、且用户开了这个标签（已清洗的
  ///   [AnkiSettings.speechSubtitleTag]）。它标的是句子可能有误，不挂在分类下。
  /// - 所有后端（AnkiConnect / AnkiDroid / AnkiMobile / Anki 同步）与 SRS 制卡共用
  ///   同一逻辑，避免一端漏加或漂移。
  @protected
  List<String> buildNoteTags(
    String userTags, {
    required bool nsfwCover,
    AnkiMiningSource? source,
    bool includeHibiki = true,
    bool includeCategory = true,
    bool nestTitleUnderCategory = false,
    String? titleTag,
    String? collectionTag,
    String? speechTag,
  }) {
    final seen = <String>{};
    final result = <String>[];
    for (final tag in userTags.split(RegExp(r'\s+'))) {
      if (tag.isEmpty || !seen.add(tag)) continue;
      result.add(tag);
    }
    if (includeHibiki && seen.add(fushiTag)) result.add(fushiTag);
    if (includeCategory) {
      final categoryTag = _categoryTagForSource(source);
      if (categoryTag != null && seen.add(categoryTag)) result.add(categoryTag);
    }
    // TODO-681 / BUG-393：「自动添加书名到标签」开启时调用方注入已清洗书名/番名标签
    // （书籍/视频同语义）。去重 [seen] 保证：经卡片创建器 `TagsField` 走 [userTags] 已带过
    // 同一标题标签时不会重复追加（两处清洗规则同源故字面量相同）。
    final String? titleParent = nestTitleUnderCategory
        ? _categoryTagForSource(source)
        : null;
    String? nested(String? tag) =>
        tag == null || titleParent == null ? tag : '$titleParent::$tag';
    final clean = nested(sanitizeTitleTag(titleTag));
    if (clean != null && seen.add(clean)) result.add(clean);
    // 合集/系列名标签（与 titleTag 同「自动添加书名到标签」开关）：视频=播放列表系列名、
    // 书籍=所属合集名。调用方读开关 + 取合集名 + 清洗后注入；与书名标签并列，字面量相同时
    // 由 [seen] 去重合并（如单视频合集名==剧集名时不重复追加）。
    final cleanCollection = nested(sanitizeTitleTag(collectionTag));
    if (cleanCollection != null && seen.add(cleanCollection)) {
      result.add(cleanCollection);
    }
    if (speechTag != null && seen.add(speechTag)) result.add(speechTag);
    if (nsfwCover && !ankiTagsMarkNsfw(result)) result.add(kAnkiNsfwTag);
    return result;
  }

  /// [AnkiMiningContext.charPositionText]（制卡位置）写进哪个字段；`null` = 不写。
  ///
  /// 反馈 MhQHXQI-sB：制卡位置原先是一卡一个的 `chars_12345` 标签，把 Anki 标签列表
  /// 撑爆；位置属于「这张卡从哪来」的来源信息，和出处链接 / 片段时间同住 MiscInfo。
  ///
  /// - Lapis：恒为 `MiscInfo`（Lapis 官方字段，卡背「Misc info」折叠块里显示），用户
  ///   映射里没列这个字段也照写——Lapis 一定有它。
  /// - 其它笔记类型：映射里第一个 **MiscInfo 等价字段**——名字（忽略大小写）是
  ///   `MiscInfo`（Lapis 系 / Senren 的 `miscInfo`）或 `Source`（Fushi 卡片改名后的
  ///   MiscInfo，见 [FushiFieldRole.source.fushiCardName]，也是用户自建类型里放出处的惯用名）。
  ///   只认映射里有的：用户没映射的字段我们不知道它是不是真在笔记类型里。
  /// - 都没有：不写。不猜一个别的字段塞进去——写进 Sentence / Glossary 会污染卡面。
  ///
  /// [mappedFields] 是映射的**键**，返回值也是其中一个键（调用方按键写 `fields`）。
  /// [fieldNames] 把键换成真实字段名：Anki 后端的键就是字段名，传 `null`；Fushi 复习
  /// （SRS）的键是 fieldId（`SrsIds.field`），由它传 fieldId → 字段名（内置类型给字段键
  /// `MiscInfo` / `Source`，自建类型给字段名），否则按名字永远匹配不上、位置被静默丢掉。
  static String? charPositionTargetField({
    required Iterable<String> mappedFields,
    required String? noteTypeName,
    Map<String, String>? fieldNames,
  }) {
    final String miscInfo = FushiCardFields.legacyNameOf(
      FushiFieldRole.source.fushiCardName,
    );
    String nameOf(String key) => fieldNames?[key] ?? key;
    if (noteTypeName == LapisNoteType.modelName) {
      for (final String key in mappedFields) {
        if (nameOf(key) == miscInfo) return key;
      }
      // 键即字段名（Anki）：Lapis 一定有 MiscInfo，映射里没列也照写。键是 fieldId 时
      // 不能拿字段名冒充键——那个键不在映射里，写进去也会被调用方按映射过滤掉。
      return fieldNames == null ? miscInfo : null;
    }
    final Set<String> equivalents = <String>{
      miscInfo.toLowerCase(),
      FushiFieldRole.source.fushiCardName.toLowerCase(),
    };
    for (final String key in mappedFields) {
      if (equivalents.contains(nameOf(key).toLowerCase())) return key;
    }
    return null;
  }

  /// 把制卡位置追加进 [fields] 里 [charPositionTargetField] 选中的字段（原地修改）。
  ///
  /// - 追加在渲染值之后，`<br>` 分隔（MiscInfo 是 HTML 字段，出处链接后另起一行）；
  ///   字段渲染为空时就只有位置本身。
  /// - 位置文本 HTML 转义：互联转发端送来的是外部输入，不能把标签带进卡面。
  /// - 用户在「高级制卡」里手改过目标字段（[manualFields] 有非空值）时不追加：预览已经
  ///   带上位置，用户改完的就是最终值，再追加一次会重复。
  static void appendCharPosition({
    required Map<String, String> fields,
    required String? charPositionText,
    required Iterable<String> mappedFields,
    required String? noteTypeName,
    required Map<String, String> manualFields,
    Map<String, String>? fieldNames,
  }) {
    final String position = charPositionText?.trim() ?? '';
    if (position.isEmpty) return;
    final String? target = charPositionTargetField(
      mappedFields: mappedFields,
      noteTypeName: noteTypeName,
      fieldNames: fieldNames,
    );
    if (target == null) return;
    if ((manualFields[target] ?? '').trim().isNotEmpty) return;
    final String escaped = const HtmlEscape().convert(position);
    final String existing = fields[target] ?? '';
    fields[target] = existing.isEmpty ? escaped : '$existing<br>$escaped';
  }

  /// 把任意标题字符串清洗成**单个合法 Anki tag**：Anki tag 以空白分隔，故空格 / Tab
  /// 全替换成下划线（与卡片创建器 `TagsField` 的清洗规则一致，保证两条路径产出同一字面量，
  /// 从而被 [buildNoteTags] 的去重正确合并、不重复追加）。空/全空白返回 `null`。
  /// TODO-1007/1008：把一个卡片字段值（可能含 HTML）压成给用户看的**一行纯文本预览**：
  /// 去标签、折叠空白、截断到 [maxLen]。供 note viewer / 多张命中选择列表区分卡片用。
  /// 纯函数、可单测。
  static String previewFromFieldValue(String value, {int maxLen = 60}) {
    // 标签替换成**空格**（随后统一折叠），与 fushi_audio 字幕解析的
    // `stripHtmlTags`（替换成空串）**故意不同**：Anki 字段 HTML 里 `<br>` /
    // 块级标签承担换行分词，直接删空会把相邻词粘连成一个词；字幕行内标签则
    // 紧贴正文、删空才不会在日文句中引入假空格。两份实现不强并（G11）。
    final String noTags = value.replaceAll(RegExp(r'<[^>]*>'), ' ');
    final String collapsed = noTags
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (collapsed.length <= maxLen) return collapsed;
    return '${collapsed.substring(0, maxLen)}…';
  }

  static String? sanitizeTitleTag(String? title) {
    if (title == null) return null;
    // 先 trim 再替换内部空白：纯空白标题 → 空 → null（不产出 `___` 之类垃圾标签）；
    // 标题内部空格/Tab → 下划线，整体当一个 Anki tag。
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.replaceAll(' ', '_').replaceAll('	', '_');
  }

  // ── 词典媒体（gaiji 外字）嵌入：两 backend 共用，杜绝两份实现漂移 ──────────────

  /// 把每条词典媒体（gaiji 外字等）存进 Anki，返回「占位符 → **裸媒体引用**」映射。
  ///
  /// - 键 = popup.js 注入到义项 HTML 里的占位符文件名（`fushi_dict_N.ext`，即
  ///   [DictionaryMedia.filename]）。
  /// - 值 = [storeBareRef] 返回的**裸文件名**（如 `real.svg`），**不是** `<img src>` 标签。
  ///
  /// 关键不变式：值必须是裸文件名。导出的义项 HTML 已经是
  /// `<img class="gloss-image" src="fushi_dict_N.ext">`，[buildMinedFields] 用
  /// `replaceAll` 把 `src` 里的占位符替换成真实文件名。若值是完整 `<img src="real.svg">`
  /// 标签，会被塞进 `src="..."` 里变成 `<img src="<img src="real.svg">">` 的嵌套坏图，
  /// Anki 卡片上外字不显示（AnkiConnect 旧实现的 BUG，AnkiDroid 经
  /// [ankiInlineMediaReference] 裸化故正常；本统一令两端同契约）。
  @protected
  Future<Map<String, String>> buildDictionaryMediaTags(
    List<DictionaryMedia> media,
    Future<String?> Function(DictionaryMedia media) storeBareRef,
  ) async {
    final tags = <String, String>{};
    for (final m in media) {
      // 没有占位符就没有可替换的位置；空键进映射会让 buildMinedFields 的
      // `replaceAll('', ref)` 把媒体名插进字段每个字符之间，整张卡变乱码。
      if (m.filename.isEmpty) continue;
      final ref = await storeBareRef(m);
      if (ref != null && ref.isNotEmpty) {
        tags[m.filename] = ref;
      }
    }
    return tags;
  }

  /// 按 [fieldMappings] 渲染卡片字段：模板渲染 → 替换词典媒体占位符 → HTML 规范化。
  /// 两 backend 共用同一逻辑（原先在两个 repo 各有一份 byte 级重复实现）。
  ///
  /// BUG-858：[keepEmpty] 区分「新建」与「覆盖」语义。
  /// - 新建（默认 false）：渲染为空的字段直接跳过——新卡该字段本就空白，无意义。
  /// - 覆盖（true）：**保留所有映射字段**（含渲染为空的），使 `updateNoteFields`
  ///   按 id 真正整体替换。否则句子（`{sentence}` 取瞬时选区状态，覆盖那刻可能已空）
  ///   会被这里过滤掉、字段名不进 map，两后端 native 都「未给出的字段保留旧值」，
  ///   表现为「只覆盖图片和语音、原文句子不更新」。用户选定语义：覆盖=整体替换，
  ///   句子为空则随之清空（`updateMinedNote` 另有「全部字段皆空 → 拒绝清整卡」总守卫）。
  @protected
  Map<String, String> buildMinedFields({
    required Map<String, String> fieldMappings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    required Map<String, String> dictionaryMediaTags,
    String? noteTypeName,
    bool keepEmpty = false,
    bool keepDictionaryMediaPlaceholders = false,
    Map<String, String>? fieldNames,
  }) {
    final fields = <String, String>{};
    // 「高级制卡」里手改过的字段（反馈 -K86qlwBg6）：整段替换该字段的渲染结果，只对
    // 映射里有的字段生效。手写内容不是占位符模板，不走 handlebar 渲染；但它是从
    // [previewMinedFields] 的预填值改出来的，里面的词典媒体占位符（`fushi_dict_N`）
    // 照常换成本次真正落进 Anki 的媒体引用——不然改了一个字的释义就丢了外字图片。
    // 手改值按**字段名**记；映射键不是字段名时（SRS 的键是 fieldId）先换成映射键，否则
    // 一个都对不上，改了的字段照映射自动填（BUG-7052）。
    final Map<String, String> editedByName =
        payload.overrides?.fieldValues ?? const <String, String>{};
    final Map<String, String> edited = fieldNames == null
        ? editedByName
        : <String, String>{
            for (final String key in fieldMappings.keys)
              key: ?editedByName[fieldNames[key] ?? key],
          };
    for (final entry in fieldMappings.entries) {
      final String? manual = edited[entry.key];
      var value = manual != null && manual.trim().isNotEmpty
          ? manual
          : AnkiHandlebarRenderer.render(entry.value, payload, context);
      for (final mediaEntry in dictionaryMediaTags.entries) {
        value = value.replaceAll(mediaEntry.key, mediaEntry.value);
      }
      // 预览（[previewMinedFields]）保留占位符：它要原样回到确认后的这一步再替换。
      if (!keepDictionaryMediaPlaceholders) {
        value = degradeUnresolvedDictionaryMedia(value);
      }
      // 旧格式（仍带 gloss-* class）释义的外字中和兜底；新导出不命中门控，原样通过。
      value = normalizeAnkiDictionaryHtml(value);
      // 判空与写入用同一个 trim 口径。此前判空 trim、写入却是原值，于是一个字段里
      // 拼多个占位符时（出厂默认 MiscInfo = `{document-title} {clip-timestamp}`），
      // 某个占位符渲染成空串就会把模板里的字面分隔符留成首尾空白写进 Anki 字段。
      // 首尾空白对 Anki 字段没有任何语义（HTML 渲染同样忽略），trim 掉即可；
      // keepEmpty 路径上空值 trim 后仍是空串，照常写入，覆盖语义不变。
      final String trimmed = value.trim();
      if (keepEmpty || trimmed.isNotEmpty) {
        fields[entry.key] = trimmed;
      }
    }
    appendCharPosition(
      fields: fields,
      charPositionText: context.charPositionText,
      mappedFields: fieldMappings.keys,
      noteTypeName: noteTypeName,
      manualFields: edited,
      fieldNames: fieldNames,
    );
    return fields;
  }

  /// BUG-3270：popup.js 的占位符形如 `fushi_dict_<序号>.<ext>`；缓存文件名中段恒为
  /// 40 位 sha1（[ankiDictionaryMediaCacheFilename]），序号上限 9 位即与之不相交。
  /// 属性段按「引号内整段 | 引号外非 `>`」匹配：旧 WebView 序列化属性时不转义 `>`，
  /// 裸 `[^>]*` 会在 alt 里的 `>` 处截断，整张图漏网。
  static final RegExp _unresolvedMediaImg = RegExp(
    r'<img\b(?:"[^"]*"|[^>"])*?\ssrc="fushi_dict_\d{1,9}\.[A-Za-z0-9]+"'
    r'(?:"[^"]*"|[^>"])*>',
  );
  static final RegExp _unresolvedMediaHref = RegExp(
    r'\s+href="fushi_dict_\d{1,9}\.[A-Za-z0-9]+"',
  );
  static final RegExp _imgAlt = RegExp(r'\salt="([^"]*)"');

  /// BUG-3270：把替换后**仍残留**的词典媒体占位符降级成 alt 文本。
  ///
  /// 某条外字没存进 Anki（词典取不到字节 / 媒体存储失败）时它不进
  /// [buildDictionaryMediaTags] 的映射，占位符原样留在字段里——卡片就永久引用一个
  /// 媒体库里不存在的 `fushi_dict_N.svg`，AnkiDroid 每次渲染都报「卡片内容错误：
  /// 加载…失败」。降级必须真的落到卡面：`<img>` 换成它的 alt 文本（与 popup.js 没
  /// 媒体可嵌时的退化同义），外层 `<a>` 去掉指向占位符的 `href`。
  ///
  /// alt 来自 outerHTML 序列化：`&` / `"` 已转义，但属性值里的 `<` / `>` 不会被转义，
  /// 挪进文本节点前必须补上，否则 alt 里的尖括号会被当成标签。
  @visibleForTesting
  static String degradeUnresolvedDictionaryMedia(String html) {
    if (!html.contains('fushi_dict_')) return html;
    return html
        .replaceAllMapped(_unresolvedMediaImg, (Match m) {
          final String alt = _imgAlt.firstMatch(m.group(0)!)?.group(1) ?? '';
          return alt.replaceAll('<', '&lt;').replaceAll('>', '&gt;');
        })
        .replaceAll(_unresolvedMediaHref, '');
  }

  /// BUG-2606：覆盖 = 这张卡变成「此刻新制会得到的那张」——note 现有的每个字段都要
  /// 被写：映射到的写渲染值，**没映射到的写空串**。
  ///
  /// 此前只发映射字段，两后端 native 都「未给出的字段保留旧值」。用户报告的形态是
  /// Lapis：`SentenceFurigana` 由别的工具填过，Fushi 不映射它，覆盖后 `Sentence`
  /// 换新、`SentenceFurigana` 留旧，而模板 `{{#SentenceFurigana}}` 优先显示它——
  /// 卡面照旧是老句子，直到用户手动清空。同理 `Hint` 等任何模板会读的字段。
  /// 新制的卡这些字段本来就是空的，覆盖不该比新制多留一截旧内容。
  ///
  /// 只补 [existingFieldNames] 里有、[rendered] 里没有的名字；[rendered] 里 note
  /// 没有的名字原样保留（服务端按名匹配自会丢弃，与 BUG-1900 同口径）。AnkiDroid
  /// 后端在 native `updateNoteFields` 里按位置做同一件事（`clearUnspecified`），
  /// 那边本来就握着整条 note，不必再经通道回读一次。
  ///
  /// 反馈 nWWjBp3Clo：[onlyFields] 非 null 时只覆写用户选中的字段——返回值**只含**
  /// 选中且属于这张 note 的字段（映射到的写渲染值，没映射到的写空串），其余字段一个
  /// 都不点名，两后端都按「未给出的字段保留旧值」原样留着。[existingFieldNames] 为空
  /// （手上没有字段真相）时按 [onlyFields] 原样点名，交由后端按名 / 按位置裁决。
  @protected
  static Map<String, String> fieldsForOverwrite({
    required Iterable<String> existingFieldNames,
    required Map<String, String> rendered,
    Set<String>? onlyFields,
  }) {
    if (onlyFields != null) {
      final List<String> known = existingFieldNames.toList();
      final Iterable<String> targets = known.isEmpty
          ? onlyFields
          : known.where(onlyFields.contains);
      return <String, String>{
        for (final String name in targets) name: rendered[name] ?? '',
      };
    }
    final Map<String, String> out = <String, String>{...rendered};
    for (final String name in existingFieldNames) {
      out.putIfAbsent(name, () => '');
    }
    return out;
  }

  /// BUG-1900：只保留**属于 [noteType] 的字段**。
  ///
  /// AnkiConnect 按字段**名**匹配，不认识的名字被服务端静默丢弃。而
  /// [fieldMappingsAfterFetch] 对非 Lapis 笔记类型直接 `return current.fieldMappings`
  /// ——换了笔记类型，映射里的字段名可能一个都不属于新类型。此前这些名字原样送出，
  /// Anki 收到一张全空的卡，`fields_check()` 判首字段空后返回
  /// `cannot create note because it is empty`，用户既看不出是选错了笔记类型，也不知道
  /// 去哪儿改（用户 2026-08-28 报告）。
  ///
  /// AnkiDroid 后端按 `noteType.fields` 的**位置**取值，天然免疫；这里把同一条纪律
  /// 补给 AnkiConnect。
  ///
  /// [noteType] 的字段清单为空时**原样返回**：那说明我们手上没有可信的字段真相
  /// （设置陈旧 / 从未 fetch 过），此时猜不如不猜，交由服务端裁决。
  @protected
  Map<String, String> fieldsForNoteType(
    AnkiNoteType noteType,
    Map<String, String> rendered,
  ) {
    if (noteType.fields.isEmpty) return rendered;
    final Set<String> known = noteType.fields.toSet();
    // 渲染键用新名而 Anki 里的笔记类型还是旧名（或反过来）时，按别名对上再过滤。
    final Map<String, String> aligned = FushiCardFields.alignToFields(
      rendered,
      noteType.fields,
    );
    return <String, String>{
      for (final MapEntry<String, String> e in aligned.entries)
        if (known.contains(e.key)) e.key: e.value,
    };
  }

  /// BUG-1900：本地预检，把服务端那句不可操作的英文原文换成能照着做的分类错误。
  ///
  /// Anki 的 `fields_check()` **只看第一个字段**：空就拒收整张卡。返回非 null 即表示
  /// 这张卡送出去必然失败，调用方应回滚媒体事务并把它当作失败结果返回。
  ///
  /// [rendered] 是渲染出的原始字段（映射键），[outgoing] 是 [fieldsForNoteType] 过滤后
  /// 真正会送出的字段——两者的差别正是「配置的字段名不属于当前笔记类型」这一情形，
  /// 需要与「字段确实没渲染出内容」区分开，否则用户拿到的建议是错的。
  @protected
  MineOutcome? preflightNoteFields(
    AnkiNoteType noteType,
    Map<String, String> rendered,
    Map<String, String> outgoing,
  ) {
    if (noteType.fields.isEmpty) return null;
    final String firstField = noteType.fields.first;
    if ((outgoing[firstField] ?? '').trim().isNotEmpty) return null;

    if (outgoing.isEmpty && rendered.isNotEmpty) {
      return MineOutcome.failure(
        'None of the configured field names exist on note type '
        '"${noteType.name}" (configured: ${rendered.keys.join(", ")}; '
        'available: ${noteType.fields.join(", ")}). Re-map the fields in Anki '
        'settings, or use "Create Lapis deck".',
        errorCode: AnkiErrorCode.fieldMappingMismatch,
      );
    }
    return MineOutcome.failure(
      'The first field "$firstField" of note type "${noteType.name}" is empty; '
      'Anki refuses such a note. Map a field to it in Anki settings.',
      errorCode: AnkiErrorCode.firstFieldEmpty,
    );
  }

  /// 从 [inlineVideoCoverHtml] 渲染出的封面引用里取回媒体库文件名（`src` 反转义）；
  /// 不是内嵌片段引用时 null。
  static String? _inlineVideoMediaName(String? coverRef) {
    if (coverRef == null) return null;
    final RegExpMatch? m = RegExp(
      r'^<video class="fushi-inline-video" src="([^"]*)"',
    ).firstMatch(coverRef);
    if (m == null) return null;
    return m
        .group(1)!
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&#47;', '/')
        .replaceAll('&amp;', '&');
  }

  /// 落卡时才生成、预览里拿不到真值的占位符：媒体（卡图 / 片段 / 句子音频 / 单词音频）
  /// 与制卡那一刻才定下来的语境（出处链接、片段时间窗、标题）。
  static const List<String> lateBoundPlaceholders = <String>[
    '{audio}',
    '{card-video}',
    '{card-image}',
    '{book-cover}',
    '{video-clip}',
    '{sentence-audio}',
    '{source-link}',
    '{url}',
    '{url-plain}',
    '{clip-timestamp}',
    '{subtitle-timings}',
    '{document-title}',
  ];

  /// [template] 里有 [lateBoundPlaceholders]：这个字段只能在落卡时生成，「高级制卡」
  /// 里不给手改（手改等于把媒体 / 语境冻结成预览时的空值）。
  static bool isLateBoundTemplate(String template) =>
      lateBoundPlaceholders.any(template.contains);

  /// 「高级制卡」字段预填（反馈 -K86qlwBg6）：与落卡**同一条**
  /// [renderMediaPayload] → [buildMinedFields] 管线渲染，只是媒体引用一律空（它们在
  /// 确认后才生成），词典媒体占位符原样保留（确认后由落卡路径替换，见
  /// [buildMinedFields] 的手改分支）。返回映射里每个字段（空值也在）。
  Map<String, String> previewMinedFields({
    MiningGlossaries? preparedGlossaries,
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    Map<String, String>? fieldNames,
  }) => renderMediaPayload(
    preparedGlossaries: preparedGlossaries,
    settings: settings,
    payload: payload,
    context: context,
    coverRef: null,
    sentenceAudioRef: null,
    processedAudio: '',
    dictionaryMediaTags: const <String, String>{},
    keepEmpty: true,
    keepDictionaryMediaPlaceholders: true,
    fieldNames: fieldNames,
  ).fields;

  /// 这张卡落卡前列给用户改的字段：[settings] 的映射里模板非空的那些（映射顺序），值由
  /// [previewMinedFields] 渲染。[settings] 必须已是这一次的实际映射；[fieldNames] 同
  /// [renderMediaPayload]，给了就用它把映射键换成字段名。
  List<MinedFieldPreview> previewCardFields({
    MiningGlossaries? preparedGlossaries,
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    Map<String, String>? fieldNames,
  }) {
    final Map<String, String> values = previewMinedFields(
      preparedGlossaries: preparedGlossaries,
      settings: settings,
      payload: payload,
      context: context,
      fieldNames: fieldNames,
    );
    return <MinedFieldPreview>[
      for (final MapEntry<String, String> e in settings.fieldMappings.entries)
        if (e.value.trim().isNotEmpty)
          MinedFieldPreview(
            name: fieldNames?[e.key] ?? e.key,
            value: isLateBoundTemplate(e.value) ? '' : values[e.key] ?? '',
            generatedAtMining: isLateBoundTemplate(e.value),
            suggested: e.value.contains('glossary'),
          ),
    ];
  }

  /// 用已备好的媒体引用把 [payload] + [context] 组装成最终渲染结果。
  ///
  /// 两 backend 的差异只在「媒体引用怎么准备」（AnkiConnect 远程上传后内联
  /// `<img>` / `[sound:]`；AnkiDroid 平台通道写入返回已格式化引用）；引用备好
  /// 之后的 payload 字段透传 + [buildMinedFields] 渲染 + 打包完全一致，收敛在
  /// 这里，杜绝两份 16 字段透传漂移。
  ///
  /// [coverRef] / [sasayakiRef] / [processedAudio] 均须是**已格式化**的最终
  /// 引用（`<img src>` / `[sound:]`；无则 null / 空串）。
  ///
  /// [fieldNames]：映射键不是字段名时（SRS 的键是 fieldId）的键 → 字段名，见
  /// [charPositionTargetField]；Anki 后端传 `null`。
  @protected
  RenderedMinedFields renderMediaPayload({
    MiningGlossaries? preparedGlossaries,
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    required String? coverRef,
    required String? sentenceAudioRef,
    required String processedAudio,
    required Map<String, String> dictionaryMediaTags,
    String? audioWarning,
    bool keepEmpty = false,
    bool keepDictionaryMediaPlaceholders = false,
    Map<String, String>? fieldNames,
  }) {
    // A muxed video owns sentence playback. Keep only one native sound tag:
    // Lapis renders Picture three times, but SentenceAudio is interpolated once
    // after ExpressionAudio and its already-rendered replay buttons are copied.
    //
    // 内嵌片段（WebM）反过来：画面本身就在 Picture 的 `<video>` 里播，句子音频字段只放
    // 重播按钮 + 隐藏 <audio>（[inlineVideoSentenceAudioHtml]），不再有任何 `[sound:]`——否则 Anki 原生
    // 队列会把同一段声音再放一遍。
    final bool managedVideo = settings.fieldMappings.values.any(
      (String value) => value.contains('{card-video}'),
    );
    if (context.synchronizedVideo && managedVideo) {
      final String? audioField = AnkiHandlebarOptions.singleSentenceAudioField(
        settings.fieldMappings,
      );
      if (audioField == null ||
          settings.fieldMappings[audioField]!.contains('{card-video}')) {
        throw StateError(
          'Video adaptation requires exactly one sentence-audio token in one separate field. Check the Anki field mappings.',
        );
      }
    }
    final String? inlineVideoName = _inlineVideoMediaName(coverRef);
    if (context.synchronizedVideo &&
        inlineVideoName != null &&
        isAnkiInlineVideoCover(context.coverPath)) {
      if (managedVideo) {
        coverRef =
            '<video class="fushi-video-source" '
            'src="${const HtmlEscape().convert(inlineVideoName)}" '
            'hidden preload="none" playsinline></video>';
        sentenceAudioRef = null;
      } else {
        sentenceAudioRef =
            AnkiHandlebarOptions.anyFieldConsumesSentenceAudio(
              settings.fieldMappings,
            )
            ? inlineVideoSentenceAudioHtml(inlineVideoName)
            : null;
        // BUG-3442：单词音频若留成 `[sound:]`，Anki 原生队列翻面就放，和片段的
        // oncanplay 同时出声。改成页内 <audio>，由片段脚本先播单词再播片段。
        final RegExpMatch? wordAudio = RegExp(
          r'^\[sound:([^\]]+)\]$',
        ).firstMatch(processedAudio);
        if (wordAudio != null) {
          processedAudio = inlineVideoWordAudioHtml(wordAudio.group(1)!);
        }
      }
    } else if (context.synchronizedVideo && coverRef != null) {
      if (AnkiHandlebarOptions.anyFieldConsumesSentenceAudio(
        settings.fieldMappings,
      )) {
        sentenceAudioRef =
            '<span class="fushi-synced-sentence-media">$coverRef</span>';
        coverRef = managedVideo
            ? '<span data-fushi-native-video="1"></span>'
            : synchronizedVideoReplayHtml;
      } else {
        // Custom templates without sentence audio retain a playable Picture.
        sentenceAudioRef = null;
      }
    }
    if (payload.overrides?.blurImage == true && coverRef != null) {
      coverRef = applyHoverUnblurToCoverRef(coverRef);
    }
    final AnkiMiningContext mediaContext = context.withMediaRefs(
      coverRef: coverRef,
      sentenceAudioRef: sentenceAudioRef,
    );

    // issue #1432：「紧凑释义」开关只在这里落地——payload 进 handlebar 渲染前给
    // 释义 HTML 注入紧凑样式；关闭时三份释义原样透传，输出逐字节不变。
    final bool compactGlossaries = settings.compactGlossaries;
    // BUG-3224：词典 CSS 先按本条释义内容裁剪（见 anki_glossary_css.dart），再注入紧凑样式。
    // 整份词典 CSS 逐字段内联会把笔记撑到 AnkiDroid 预览过不了 Binder 的大小。
    final MiningGlossaries slimmed =
        preparedGlossaries ??
        slimMiningGlossaries((
          combined: payload.glossary,
          first: payload.glossaryFirst,
          singles: payload.singleGlossaries,
        ));
    final mediaPayload = AnkiMiningPayload(
      expression: payload.expression,
      reading: payload.reading,
      matched: payload.matched,
      furiganaPlain: payload.furiganaPlain,
      frequenciesHtml: payload.frequenciesHtml,
      freqHarmonicRank: payload.freqHarmonicRank,
      singleFrequencyNumbers: payload.singleFrequencyNumbers,
      singleFrequenciesHtml: payload.singleFrequenciesHtml,
      glossary: compactAnkiGlossaryHtml(
        slimmed.combined,
        enabled: compactGlossaries,
      ),
      glossaryFirst: compactAnkiGlossaryHtml(
        slimmed.first,
        enabled: compactGlossaries,
      ),
      singleGlossaries: compactAnkiGlossaryMap(
        slimmed.singles,
        enabled: compactGlossaries,
      ),
      pitchPositions: payload.pitchPositions,
      pitchPositionsInline: payload.pitchPositionsInline,
      pitchCategories: payload.pitchCategories,
      phoneticTranscriptions: payload.phoneticTranscriptions,
      popupSelectionText: payload.popupSelectionText,
      popupSelectionHtml: payload.popupSelectionHtml,
      glossarySelectionHighlighted: payload.glossarySelectionHighlighted,
      audio: processedAudio,
      selectedDictionary: payload.selectedDictionary,
      dictionaryMedia: payload.dictionaryMedia,
      // 「高级制卡」的手改字段要跟到渲染那一步（buildMinedFields 读它）。
      overrides: payload.overrides,
    );

    return RenderedMinedFields(
      buildMinedFields(
        fieldMappings: settings.fieldMappings,
        payload: mediaPayload,
        context: mediaContext,
        dictionaryMediaTags: dictionaryMediaTags,
        noteTypeName: settings.selectedNoteTypeName,
        keepEmpty: keepEmpty,
        keepDictionaryMediaPlaceholders: keepDictionaryMediaPlaceholders,
        fieldNames: fieldNames,
      ),
      audioWarning: audioWarning,
    );
  }

  // ── 远程单词音频失败原因（TODO-779）：两 backend 共用，杜绝两份文案漂移 ──────────

  /// 把单词远程音频的**非 200 HTTP 响应**格式化成给用户看的简短失败原因
  /// （含状态码与 URL）。两 backend 的远程音频路径在拒绝把错误响应体当 .mp3
  /// 写入（HBK-AUDIT-019）的同时调用本方法，把原因经 [AudioFetchOutcome.failed]
  /// 冒泡到 [MineOutcome.audioWarning]，让用户看到「为什么没音频」。纯函数、可单测。
  @protected
  String audioFetchHttpFailureReason(int statusCode, String url) =>
      'HTTP $statusCode for $url';

  /// 把单词远程音频抓取期间抛出的**异常**（DNS/连接失败/超时等）格式化成给用户看的
  /// 简短失败原因（含异常摘要与 URL）。与 [audioFetchHttpFailureReason] 同语义，覆盖
  /// 非 HTTP-码类的可见失败。纯函数、可单测。
  @protected
  String audioFetchErrorReason(Object error, String url) => '$error for $url';
}
