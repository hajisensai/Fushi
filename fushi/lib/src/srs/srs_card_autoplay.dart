/// 复习卡面音频的自动播放与重播（对齐 Anki 的「自动播放音频」/「重播时包含问题音频」）。
///
/// - 卡面上的音频就是渲染结果里的 `[sound:x]` 标记（模板里放了哪些音频字段——单词音频、
///   句子音频——就有哪些），按出现顺序**一段接一段**播放。
/// - 问题面：播问题面的全部音频。答案面：只播答案面**新出现**的音频——答案模板里的
///   `{{FrontSide}}` 会把问题面原样带过来，Anki 翻面时不重播这部分（manual：
///   「{{FrontSide}} will not automatically play any audio that was on the front side」）。
/// - 手动「重播」：问题面同上；答案面按 Anki 默认先播问题音频再播答案音频，
///   关掉「重播时包含问题音频」（Anki 的 *Skip question when replaying answer*）则只播答案音频。
/// - 换卡 / 翻面 / 离开复习页都会打断正在播的序列；用户在卡面上手动点了别的音频
///   （共用播放器被换内容），序列也就此停下，不把播放抢回来。
///
/// 纯逻辑 + 一个可注入的播放出口，widget 测试里换成假实现。
library;

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/srs/srs_card_tts_audio.dart';
import 'package:fushi/src/srs/srs_card_video_channel.dart';
import 'package:fushi/src/srs/srs_fushi_card_media.dart'
    show srsDedupeMediaNames;
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_sound_tag.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 卡面 HTML 里的 `[sound:x]` 文件名，按出现顺序（与卡面播放按钮同一套解码）。
List<String> srsCardSoundNames(String html) => <String>[
  for (final Match m in srsSoundTagPattern.allMatches(html))
    if (srsSoundTagName(m.group(1)!).isNotEmpty) srsSoundTagName(m.group(1)!),
];

final RegExp _inlineMediaTag = RegExp(
  r'<(audio|video)\b([^>]*)>',
  caseSensitive: false,
);
final RegExp _srcAttr = RegExp(
  r'''\ssrc\s*=\s*(?:(["'])([^"']*)\1|([^\s"'=<>`]+))''',
  caseSensitive: false,
);
final RegExp _classAttr = RegExp(
  r'''\sclass\s*=\s*(["'])([^"']*)\1''',
  caseSensitive: false,
);

/// 原生卡面的媒体序列：`[sound:x]` 加制卡内嵌的 `<audio src>` / `<video src>`，按出现
/// 顺序、同名只播一次（Lapis 背面把 Picture 渲染多份）。与模板里的页内脚本同一规则：
/// 有视频片段时片段放最后（先单词音频、再片段），句子音频（`fushi-inline-audio`）不播——
/// 片段自带句子声音。整面 WebView 卡面里这些标签由页内脚本自己播，不走这里。
List<String> srsCardMediaNames(String html) {
  final List<(int, String, String)> found = <(int, String, String)>[
    for (final Match m in srsSoundTagPattern.allMatches(html))
      (m.start, srsSoundTagName(m.group(1)!), 'sound'),
    for (final Match m in _inlineMediaTag.allMatches(html))
      if (_srcAttr.firstMatch(m.group(2)!) case final Match src)
        (
          m.start,
          srsUnescapeMediaName((src.group(2) ?? src.group(3)!).trim()),
          m.group(1)!.toLowerCase() == 'video'
              ? 'video'
              : (_classAttr.firstMatch(m.group(2)!)?.group(2) ?? '').contains(
                  'fushi-inline-audio',
                )
              ? 'sentence'
              : 'audio',
        ),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final bool hasVideo = found.any(((int, String, String) f) => f.$3 == 'video');
  final Set<String> seen = <String>{};
  final List<String> out = <String>[];
  final List<String> videos = <String>[];
  for (final (int _, String name, String kind) in found) {
    if (name.isEmpty || !seen.add(name)) continue;
    if (kind == 'video') {
      videos.add(name);
    } else if (!(hasVideo && kind == 'sentence')) {
      out.add(name);
    }
  }
  return <String>[...out, ...videos];
}

/// 一面卡的媒体名：[inlineMedia]（原生卡面）走 [srsCardMediaNames]，否则只认 `[sound:]`。
/// 这里保留重复（按次数扣掉问题面带过来的那几次要靠它），选段结果再去重。
List<String> _faceNames(String html, bool inlineMedia) =>
    inlineMedia ? srsCardMediaNames(html) : srsCardSoundNames(html);

/// 答案面「新出现」的媒体（列表版）：从 [answer] 里按次数扣掉 [question] 带过来的
/// （`{{FrontSide}}` 带过来的不算），结果按出现顺序去重。
List<String> srsAnswerOnlyOf(List<String> question, List<String> answer) {
  final Map<String, int> fromQuestion = <String, int>{};
  for (final String name in question) {
    fromQuestion[name] = (fromQuestion[name] ?? 0) + 1;
  }
  final List<String> out = <String>[];
  for (final String name in answer) {
    final int left = fromQuestion[name] ?? 0;
    if (left > 0) {
      fromQuestion[name] = left - 1;
    } else {
      out.add(name);
    }
  }
  return srsDedupeMediaNames(out);
}

/// 一面卡该**自动**播的媒体（列表版，见 [srsAutoplaySounds]）。
List<String> srsAutoplayOf({
  required List<String> question,
  required List<String> answer,
  required bool answerSide,
}) => answerSide
    ? srsAnswerOnlyOf(question, answer)
    : srsDedupeMediaNames(question);

/// 手动**重播**的媒体（列表版，见 [srsReplaySounds]）。
List<String> srsReplayOf({
  required List<String> question,
  required List<String> answer,
  required bool answerSide,
  required bool includeQuestion,
}) {
  if (!answerSide) return srsDedupeMediaNames(question);
  final List<String> answerOnly = srsAnswerOnlyOf(question, answer);
  return includeQuestion
      ? srsDedupeMediaNames(<String>[...question, ...answerOnly])
      : answerOnly;
}

/// 答案面「新出现」的音频：从答案面音频里按次数扣掉问题面的（`{{FrontSide}}` 带过来的）。
/// [inlineMedia] 见 [srsCardMediaNames]。
List<String> srsAnswerOnlySounds({
  required String questionHtml,
  required String answerHtml,
  bool inlineMedia = false,
}) => srsAnswerOnlyOf(
  _faceNames(questionHtml, inlineMedia),
  _faceNames(answerHtml, inlineMedia),
);

/// 一面卡该**自动**播哪些音频。
List<String> srsAutoplaySounds({
  required String questionHtml,
  required String answerHtml,
  required bool answerSide,
  bool inlineMedia = false,
}) => srsAutoplayOf(
  question: _faceNames(questionHtml, inlineMedia),
  answer: answerSide ? _faceNames(answerHtml, inlineMedia) : const <String>[],
  answerSide: answerSide,
);

/// 手动**重播**该播哪些音频。[includeQuestion] = 答案面上也先播问题音频（Anki 默认）。
List<String> srsReplaySounds({
  required String questionHtml,
  required String answerHtml,
  required bool answerSide,
  required bool includeQuestion,
  bool inlineMedia = false,
}) => srsReplayOf(
  question: _faceNames(questionHtml, inlineMedia),
  answer: answerSide ? _faceNames(answerHtml, inlineMedia) : const <String>[],
  answerSide: answerSide,
  includeQuestion: includeQuestion,
);

/// 卡面音频的播放出口（测试覆写）。
///
/// 解析与开播拆成两步（BUG-3546）：解析（找媒体库、查文件）是异步的，开播必须在
/// [SrsCardAudioSequencer] 确认「这组还没被取代」之后**同步地**交给播放器——否则
/// 换卡 / 翻面 / 关自动播放时的 [stop] 先到、还在解析中的那段随后照样开播。
abstract class SrsCardAudioOutput {
  /// 媒体库里 [name] 的本地路径；找不到返回 null（序列就此停下）。
  Future<String?> resolve(String name);

  /// 播 [path] 并等它播完。true = 自然播完，可以接着播下一段；false = 没能开播 /
  /// 被别的播放或 [stop] 打断。实现必须在**返回 Future 之前**就把这次播放登记进
  /// 播放器（之后的 [stop] 必须能取消它），中间不得先 await 别的东西。
  Future<bool> playToEnd(String path);

  /// 停掉正在播的音频（包括已登记、尚未真正出声的那一段）。
  Future<void> stop();
}

/// 生产实现：从本 profile 的复习媒体库取文件，交给 app 共用的播放器。
class _DefaultSrsCardAudioOutput implements SrsCardAudioOutput {
  _DefaultSrsCardAudioOutput(this._ref);

  final Ref _ref;

  @override
  Future<String?> resolve(String name) async {
    final SrsMediaStore? store = await _ref.read(srsMediaStoreProvider.future);
    // 朗读键（`{{tts}}` / 没有音频的字段，srs_card_tts.dart）：合成或取媒体库里的落盘缓存。
    // 合成失败按自动路径上报（只记日志；系统语音同一原因提示一次），序列跳过这段接着播。
    final SrsTtsResolution tts = await srsResolveTtsSound(
      _ref.read(srsCardTtsAudioProvider),
      store,
      name,
      manual: false,
    );
    if (tts.isTts) return tts.file?.path;
    final File? file = store?.resolve(name);
    if (file == null || !await file.exists()) {
      // 自动播放不弹 toast（每张卡都弹太吵）；手动点按钮时卡面自己会提示缺文件。
      ErrorLogService.instance.logDiagnostic(
        'SrsCardAudio.resolve',
        'media missing: $name',
      );
      return null;
    }
    return file.path;
  }

  /// 卡面上挂着同名视频片段（`SrsCardVideoClip`，见 [SrsCardVideoChannel]）时交给它在画面里播，否则走共用音频播放器。
  /// 片段可能还没挂上（翻面后同步起的序列先于片段那一帧构建）：通道等这轮构建跑完再决定，
  /// 不先退回只播音频（否则画面停在首帧、声音由后台播放器单独放）。
  /// 每条路都在第一个 await 之前就登记了这次播放（片段通道同步登记 / 登记等待；
  /// [DesktopAudioPlayback.playFileToEnd] 先记激活代号再排队），随后的 [stop] 能取消它。
  @override
  Future<bool> playToEnd(String path) => _ref
      .read(srsCardVideoChannelProvider)
      .playToEndOrElse(
        p.basename(path),
        () => DesktopAudioPlayback.playFileToEnd(
          path,
          volume: _ref.read(srsReviewVolumeProvider),
          learning: true,
        ),
        // 走片段时停掉共用播放器里还在响的上一段（同一时刻只出一路声音，#10）。
        stopAudio: DesktopAudioPlayback.stop,
      );

  @override
  Future<void> stop() async {
    await _ref.read(srsCardVideoChannelProvider).stopAll();
    await DesktopAudioPlayback.stop();
  }
}

final Provider<SrsCardAudioOutput> srsCardAudioOutputProvider =
    Provider<SrsCardAudioOutput>(srsDefaultCardAudioOutput);

/// 生产实现：经 [ref] 所在容器的 `srsMediaStoreProvider` 取文件。远程刷卡在子作用域里覆盖了媒体库，
/// 要在同一个子作用域里用它再覆盖 [srsCardAudioOutputProvider]，否则读到的还是根容器的媒体库。
SrsCardAudioOutput srsDefaultCardAudioOutput(Ref ref) =>
    _DefaultSrsCardAudioOutput(ref);

/// 一段一段播一组音频；新的 [play] / [cancel] 打断上一组。
class SrsCardAudioSequencer {
  SrsCardAudioSequencer(this._output, {this.onPlayingChanged});

  final SrsCardAudioOutput _output;

  /// 序列起止（整组算一段，段与段之间不报）。生产接到
  /// `DesktopAudioPlayback.holdLearningSequence`。
  final void Function(bool playing)? onPlayingChanged;

  /// 当前序列的代号；每次 [play] / [cancel] 自增，旧序列据此知道自己被取代了。
  int _generation = 0;
  bool _playing = false;

  /// 此刻是否有序列在播。
  @visibleForTesting
  bool get isPlaying => _playing;

  void _setPlaying(bool playing) {
    if (_playing == playing) return;
    _playing = playing;
    onPlayingChanged?.call(playing);
  }

  /// 依次播放 [names]（空 = 什么都不做，但仍打断上一组）。
  Future<void> play(List<String> names) async {
    final int generation = ++_generation;
    if (names.isEmpty) {
      await _stopIfPlaying();
      return;
    }
    _setPlaying(true);
    try {
      for (final String name in names) {
        if (generation != _generation) return;
        final String? path = await _output.resolve(name);
        // 解析期间被取代（换卡 / 翻面 / 关了自动播放 / 离开复习页）：不再开播。
        // 这一步必须紧挨着开播、中间没有 await，否则 cancel 的 stop 先到、
        // 这段随后照样出声（BUG-3546）。
        if (generation != _generation) return;
        // 媒体库里没有这段（字段引用了没随卡导入的文件）：跳过它接着播后面的，
        // 不让一段缺失的音频把整组都吞掉（#15）。
        if (path == null) continue;
        final bool finished = await _output.playToEnd(path);
        if (!finished) break;
      }
    } finally {
      if (generation == _generation) _setPlaying(false);
    }
  }

  /// 打断当前序列并停掉它在播的音频（没有序列在播时不碰播放器，不误停别处的音频）。
  Future<void> cancel() async {
    _generation++;
    await _stopIfPlaying();
  }

  Future<void> _stopIfPlaying() async {
    if (!_playing) return;
    _setPlaying(false);
    await _output.stop();
  }
}

// ------------------------------------------------------------------ 页内媒体闸门

/// 卡面外壳里的「自动播放」闸门（BUG-3546）：牌组关了自动播放时，卡面页面**自己**
/// 发起的播放一律拒绝，只放行用户在卡面上的点按 / 按键直接引起的播放。
///
/// 为什么需要：`[sound:]` 由宿主（[SrsCardAudioSequencer]）按牌组开关自动播，但卡面
/// HTML 里还有页面自己出声的媒体——视频制卡的同步片段（`anki_note_composer.dart` 的
/// `inlineVideoCoverHtml` / `inlineVideoWordAudioHtml` / `inlineVideoSentenceAudioHtml`：
/// `oncanplay` 里 `play()`）、模板 / 字段里带 `autoplay` 属性的 `<audio>` / `<video>`。
/// 它们约定由宿主在「关了自动播放」时拒绝无手势播放（Anki 的做法：关自动播放 =
/// 恢复「播放需要用户手势」，`play()` 以 `NotAllowedError` 失败，片段脚本静默让出）。
/// 卡面 WebView 原先不看牌组开关：Windows（WebView2）照样自动出声，Android / iOS
/// 默认要手势、开着自动播放也不出声——于是「关了还会播，而且时播时不播」。
///
/// 机制（关闭时，页面能让媒体出声的入口逐个收口；任一入口漏掉 = 照样出声）：
/// - 「用户手势」：不自己判，用外壳的用户激活判据（srs_card_user_activation.dart 的
///   `kSrsCardUserActivationScript`，先于本闸门装进外壳 `<head>`）里「正处在可信派发之中」那一半
///   （`window.__fushiSrsInGesture`）：window 捕获阶段看到可信点按 / 按键即置位，这次派发全部
///   结束后复位——同一次点按里卡片脚本转手 `replay.click()`（Lapis「点例句重播」）照样放行，
///   之后的 `canplay` / `ended` / 定时器都不算手势。原生播放控件的点按 / 按键由控件内部消化、
///   页面监听看不到，改认「元素带 `controls` + 此刻有瞬时用户激活」（同一判据里绑死的
///   `window.__fushiSrsTransientActivation`，模板改 `navigator.userActivation` 骗不过它）。
///   判据没装上时一律按「不在手势里」处理（关了自动播放就全拒，失败即关）。
/// - `play()`：包一层 `HTMLMediaElement.prototype.play`，手势外的调用直接返回以
///   `NotAllowedError` 拒绝的 Promise（与浏览器自动播放策略同一形态，现有片段脚本的
///   `catch` 照常吞掉）。放行的 `play()` 若是源为公网 http(s) 的 `<audio>`，先经宿主取回、
///   换成 `blob:` 再开播（`window.__fushiSrsRemoteAudio`，srs_card_remote_audio.dart：
///   WebKit 播不了不支持 Range 的在线 TTS，反馈 ffWC0TPq1I）；许可在手势里就记下，取回后的
///   开播不再看手势。
/// - `autoplay`：不经 `play()`，插入后再设也照样生效（BUG-3546 第一版只看
///   childList，`el.autoplay = true` / `setAttribute('autoplay')` / 不进文档的
///   `new Audio()` 都绕过去了）。手势外把 `autoplay` 属性 setter 与
///   `setAttribute` / `setAttributeNS` / `toggleAttribute` 写 `autoplay` 一律吞掉（覆盖
///   脱离文档的元素）；新插入节点（换卡 innerHTML、解析出来的 `autoplay` 属性）由
///   MutationObserver 摘掉，关闭那一刻也扫一遍现有内容。
/// - 兜底：文档与每个 shadow root（包 `attachShadow`，`play` 事件不穿出 shadow 边界）
///   上捕获 `play` 事件，不在手势里、不是手势里 `play()` 放行过的元素、也不是用户点
///   原生控件的开播，当场 `pause()`——不管它从哪条路来（例如 iframe 里另一套原型的
///   `play.call(el)`）。脱离文档的元素没有事件可接，靠上面的 `play()` / `autoplay`
///   收口；卡片里嵌的 iframe 自己的文档不在闸门内。
/// - 宿主自己的 `[sound:]` 序列与重播走原生播放器（[SrsCardAudioSequencer]），不经
///   页面媒体元素，不受闸门影响。
/// - 开关由宿主经 `window.__fushiSrsSetAutoplay(bool)` 下发（换卡调用之前）。
const String kSrsCardAutoplayGateScript = r'''
(function(){
  if (window.__fushiSrsSetAutoplay) return;
  var allowed = true;
  var permitted = typeof WeakSet === 'function' ? new WeakSet() : null;
  function isMedia(n){
    return !!n && n.nodeType === 1 && (n.tagName === 'AUDIO' || n.tagName === 'VIDEO');
  }
  // 用户激活判据（kSrsCardUserActivationScript）装的时候就取下：之后页面改不动它们。
  var inGesture = window.__fushiSrsInGesture;
  var transientActivation = window.__fushiSrsTransientActivation;
  function gesture(){ return typeof inGesture === 'function' && inGesture() === true; }
  function blocked(){ return !allowed && !gesture(); }
  // 卡面 `[sound:]` 播放按钮的点击委托（srs_card_media.dart）据此拒绝模板脚本在手势外
  // 合成的 `.click()`（#15：关了自动播放，模板脚本照样把一排音频按钮挨个点响）。
  window.__fushiSrsMediaBlocked = blocked;
  function permit(el){ if (permitted && isMedia(el)) permitted.add(el); }
  function refusal(){
    var msg = 'Autoplay is turned off for this deck';
    try { return new DOMException(msg, 'NotAllowedError'); }
    catch (e) { var err = new Error(msg); err.name = 'NotAllowedError'; return err; }
  }
  // 页面里开过播的媒体（含不进文档的 `new Audio()`、shadow root 里的）：换卡 / 翻面时由
  // `__fushiSrsStopAllMedia` 一起停掉。换内容只能停到文档里那棵卡面根下的元素，脱离文档
  // 的那些会接着响到播完（N-JACNGS-K：换卡后上一张的音频不停）。
  var sounding = typeof Set === 'function' ? new Set() : null;
  function track(el){ if (sounding && isMedia(el)) sounding.add(el); }
  // 远程音频（源是公网 http(s) 的 `<audio>`）：先经宿主取回换成 `blob:` 再播
  // （srs_card_remote_audio.dart，反馈 ffWC0TPq1I）。取回期间：`pause()` 取消这次开播
  // （与浏览器「play() 被 pause() 打断」同形态），换卡 / 翻面（代号 `remoteGen` 自增）同样作废。
  // 换源时 `src` 赋值触发的 `emptied` 不算停播，手势里放行过的许可留着（`swapping`）。
  var remoteGen = 0;
  var pendingRemote = typeof WeakMap === 'function' ? new WeakMap() : null;
  var swapping = typeof WeakSet === 'function' ? new WeakSet() : null;
  function interrupted(){
    var msg = 'The play() request was interrupted';
    try { return new DOMException(msg, 'AbortError'); }
    catch (e) { var err = new Error(msg); err.name = 'AbortError'; return err; }
  }
  var proto = window.HTMLMediaElement && window.HTMLMediaElement.prototype;
  if (proto && typeof proto.play === 'function') {
    var nativePlay = proto.play;
    var playRemote = function(el, urls, args){
      var token = { gen: remoteGen };
      pendingRemote.set(el, token);
      return window.__fushiSrsRemoteAudio.load(urls).then(function(blobUrl){
        if (pendingRemote.get(el) !== token || token.gen !== remoteGen) {
          throw interrupted();
        }
        pendingRemote['delete'](el);
        if (swapping) swapping.add(el);
        el.src = blobUrl;
        permit(el);
        track(el);
        return nativePlay.apply(el, args);
      }, function(err){
        if (pendingRemote.get(el) === token) pendingRemote['delete'](el);
        throw err;
      });
    };
    proto.play = function(){
      if (blocked()) return Promise.reject(refusal());
      permit(this);
      track(this);
      var remote = window.__fushiSrsRemoteAudio;
      var urls = pendingRemote && remote ? remote.sources(this) : null;
      if (urls) return playRemote(this, urls, arguments);
      return nativePlay.apply(this, arguments);
    };
  }
  if (proto && typeof proto.pause === 'function') {
    var nativePause = proto.pause;
    proto.pause = function(){
      if (pendingRemote) pendingRemote['delete'](this);
      return nativePause.apply(this, arguments);
    };
  }
  window.__fushiSrsStopAllMedia = function(){
    remoteGen++;
    if (window.__fushiSrsRemoteAudio) window.__fushiSrsRemoteAudio.release();
    if (!sounding) return;
    sounding.forEach(function(el){ try { el.pause(); } catch (e) {} });
    sounding.clear();
  };
  var autoplayProp = proto && Object.getOwnPropertyDescriptor(proto, 'autoplay');
  if (autoplayProp && autoplayProp.set && autoplayProp.configurable) {
    Object.defineProperty(proto, 'autoplay', {
      configurable: true,
      enumerable: autoplayProp.enumerable,
      get: autoplayProp.get,
      set: function(v){ autoplayProp.set.call(this, blocked() ? false : v); }
    });
  }
  function isAutoplayName(n){
    return typeof n === 'string' && n.toLowerCase().replace(/^.*:/, '') === 'autoplay';
  }
  var elementProto = window.Element && window.Element.prototype;
  function guardAttr(method, nameAt){
    var native = elementProto && elementProto[method];
    if (typeof native !== 'function') return;
    elementProto[method] = function(){
      if (blocked() && isMedia(this) && isAutoplayName(arguments[nameAt])) {
        if (method !== 'toggleAttribute') return undefined;
        // toggleAttribute 只放行「摘掉」。
        if (arguments.length > 1 && arguments[1] !== false) return false;
        if (!this.hasAttribute('autoplay')) return false;
      }
      return native.apply(this, arguments);
    };
  }
  guardAttr('setAttribute', 0);
  guardAttr('setAttributeNS', 1);
  guardAttr('toggleAttribute', 0);
  function unset(el){
    el.removeAttribute('autoplay');
    try { el.autoplay = false; } catch (e) {}
  }
  function strip(node){
    if (!node || node.nodeType !== 1) return;
    if (isMedia(node) && node.hasAttribute('autoplay')) unset(node);
    if (typeof node.querySelectorAll !== 'function') return;
    var list = node.querySelectorAll('audio[autoplay],video[autoplay]');
    for (var j = 0; j < list.length; j++) unset(list[j]);
  }
  var observer = null;
  var observeOpts = { childList: true, subtree: true };
  if (window.MutationObserver) {
    observer = new MutationObserver(function(records){
      if (allowed) return;
      for (var r = 0; r < records.length; r++) {
        var added = records[r].addedNodes || [];
        for (var k = 0; k < added.length; k++) strip(added[k]);
      }
    });
    if (document.documentElement) observer.observe(document.documentElement, observeOpts);
  }
  // 原生播放控件：点按 / 按键由控件内部消化，页面的捕获监听一个也看不到（Chromium
  // 实测），只剩「元素带控件 + 此刻有瞬时用户激活」可认。
  function nativeControlsByUser(el){
    return !!el.controls && typeof transientActivation === 'function' &&
      transientActivation() === true;
  }
  function onPlay(e){
    var el = e && e.target;
    if (!isMedia(el)) return;
    if (!blocked() || (permitted && permitted.has(el)) || nativeControlsByUser(el)) {
      track(el);
      return;
    }
    try { el.pause(); } catch (err) {}
  }
  function onStop(e){
    if (!e || !isMedia(e.target)) return;
    if (e.type === 'emptied' && swapping && swapping.has(e.target)) {
      swapping['delete'](e.target);
      return;
    }
    if (permitted) permitted['delete'](e.target);
    if (sounding) sounding['delete'](e.target);
  }
  function watchRoot(root){
    if (!root || typeof root.addEventListener !== 'function') return;
    root.addEventListener('play', onPlay, true);
    root.addEventListener('pause', onStop, true);
    root.addEventListener('emptied', onStop, true);
  }
  watchRoot(document);
  if (elementProto && typeof elementProto.attachShadow === 'function') {
    var nativeAttachShadow = elementProto.attachShadow;
    elementProto.attachShadow = function(){
      var root = nativeAttachShadow.apply(this, arguments);
      watchRoot(root);
      if (observer) observer.observe(root, observeOpts);
      return root;
    };
  }
  window.__fushiSrsSetAutoplay = function(on){
    allowed = on !== false;
    if (!allowed) strip(document.body || document.documentElement);
  };
})();
''';

/// 下发自动播放开关的调用（见 [kSrsCardAutoplayGateScript]）。
String srsCardSetAutoplayScript({required bool autoplay}) =>
    'if(window.__fushiSrsSetAutoplay)window.__fushiSrsSetAutoplay($autoplay);';

// ------------------------------------------------------------------ 页内可见发音上报

/// 页面 → 宿主：这一面卡**渲染后看得见**的 `[sound:]` 发音键（HrB0STYm3E）。
const String kSrsVisibleSoundsHandler = 'onSrsVisibleSounds';

/// 换卡时随卡片一起下发的「这是哪一面」标记：页面上报可见发音时原样带回，宿主据此丢掉
/// 已经换走的那一面的迟到上报。
String srsCardFaceMediaToken({
  required String cardId,
  required bool showingAnswer,
}) => '${showingAnswer ? 'a' : 'q'}|$cardId';

/// 写入 [srsCardFaceMediaToken]（JSON 字面量，卡号里的引号 / 反斜杠逃不出字符串）。
String srsCardSetFaceTokenScript(String token) =>
    'window.__fushiSrsFaceToken=${jsonEncode(token)};';

/// 整面 WebView 卡面：收集卡面根下**渲染后可见**的 `[sound:]` 发音键（`data-sound`），按文档
/// 顺序、保留重复（宿主按次数扣掉 `{{FrontSide}}` 带过来的）。
///
/// 以前宿主用正则扫整张答案 HTML 的 `[sound:]`：CSS 隐藏的容器（Lapis 把音频容器复制多份、
/// 只显示一处）、收起的 `<details>` 里的音频全被收进自动播放与重播（「隐藏的也播」）。可见性
/// 只有页面自己知道，所以由页面判定：没有布局盒（`display:none` 祖先 / 收起的 `<details>`
/// 内容 / 不在文档里）、自身 `visibility:hidden`、祖先链上**定住的** `opacity:0` 的都不算。
///
/// 入场效果不算隐藏（BUG-5353，反馈 FJXqvneRRp）：模板常让答案块从 opacity:0 淡入（CSS 关键帧、
/// 脚本加类名触发的过渡、`element.animate`），判定那一刻正停在 0 附近。祖先上有一条还在跑、
/// 且动的是 opacity 的动画 / 过渡时，这一层的 opacity 是过渡态，不当隐藏——否则整面发音键被
/// 判成看不见、自动播放什么都不播（Anki 播这一面所有 `[sound:]`）。只认**会把 opacity 带到大于 0**
/// 的动画（按剩余迭代、direction、playbackRate 方向扫过的关键帧判）：关键帧 opacity 始终为 0、
/// 反向 / 交替后不再回到可见值的动画不算淡入，里面的发音键不报（HBK-AUDIT-006）。
/// 外壳在卡片脚本与钩子都跑完、且这一面已经渲染出来之后（以及换主题后）调用，经
/// [kSrsVisibleSoundsHandler] 上报（见 srs_card_face.dart 的 `reportSounds`）。
const String kSrsCardVisibleSoundsScript = r'''
(function(){
  if (window.__fushiSrsVisibleSounds) return;
  function styleOf(n){
    try { return window.getComputedStyle ? window.getComputedStyle(n) : null; }
    catch (e) { return null; }
  }
  function inClosedDetails(el){
    var child = el;
    for (var d = el.parentElement; d; child = d, d = d.parentElement) {
      if (d.tagName !== 'DETAILS' || d.open) continue;
      // 收起的 <details> 只渲染它直属的 <summary>。
      if (!(child.tagName === 'SUMMARY' && child.parentElement === d)) return true;
    }
    return false;
  }
  // 一条动画关键帧里的 opacity 点：[{o: computedOffset, v: 数值}]；没有 opacity 返回 null。
  function opacityPoints(frames){
    var pts = [];
    for (var k = 0; k < frames.length; k++) {
      var f = frames[k];
      if (f.opacity === undefined || f.opacity === null || f.opacity === '') continue;
      var off = typeof f.computedOffset === 'number' ? f.computedOffset : f.offset;
      pts.push({ o: typeof off === 'number' ? off : NaN, v: parseFloat(f.opacity) });
    }
    return pts.length ? pts : null;
  }
  // 方向化进度区间 [lo, hi] 内（含端点 e）opacity 会不会大于 0。分段线性插值的最大值落在
  // 区间内的关键帧或端点上；起点就是当前值（已知为 0）。端点 e 上没有显式关键帧时，
  // 那一端是隐式的底层值，页面读不到，按「可能可见」算（不把淡入误判成隐藏）。
  function rangeVisible(pts, lo, hi, e){
    var hasEnd = false;
    for (var i = 0; i < pts.length; i++) {
      var pt = pts[i];
      if (isNaN(pt.o) || isNaN(pt.v)) return true;
      if (pt.o === e) hasEnd = true;
      if (pt.o >= lo && pt.o <= hi && pt.v > 0) return true;
    }
    return !hasEnd;
  }
  // a 这条正在跑的动画从现在起（按 playbackRate 的方向、剩余的迭代、direction 的交替 / 反向）
  // 会不会把 opacity 带到大于 0。只看动画自身还会扫过的关键帧值；fill 不含 forwards 时结束后
  // 回到的底层值读不到，不算淡入（真正的入场淡入关键帧本身就会到达可见值）。
  function headsVisible(a, pts){
    var rate = typeof a.playbackRate === 'number' ? a.playbackRate : 1;
    if (!(rate > 0 || rate < 0)) return false;
    var any = rangeVisible(pts, 0, 1, 0) || rangeVisible(pts, 0, 1, 1);
    var t = null;
    try { t = a.effect.getComputedTiming(); } catch (e) {}
    if (!t || typeof t.localTime !== 'number') return any;
    var begin = t.delay || 0;
    var stop = begin + (t.activeDuration || 0);
    var lt = t.localTime;
    if (lt < begin) return rate > 0 ? any : false;
    if (lt >= stop) return rate < 0 ? any : false;
    var p = t.progress;
    var ci = t.currentIteration;
    if (typeof p !== 'number' || typeof ci !== 'number') return any;
    var s = t.iterationStart || 0;
    var n = t.iterations;
    var more;
    if (rate > 0) more = n === Infinity || ci < Math.ceil(s + n) - 1;
    else more = ci > Math.floor(s);
    if (more) return any;
    var dir = t.direction || 'normal';
    var fwd = dir === 'normal' ||
      (dir === 'alternate' && ci % 2 === 0) ||
      (dir === 'alternate-reverse' && ci % 2 === 1);
    var e = fwd === (rate > 0) ? 1 : 0;
    return rangeVisible(pts, Math.min(p, e), Math.max(p, e), e);
  }
  // n 上有没有一条还在跑（含 delay 阶段）、且会把 opacity 带向可见值（>0）的动画 / 过渡（入场
  // 淡入）。关键帧 opacity 始终为 0（只拿动画移动隐藏的容器）、反向 / 交替后不再回到可见值
  // 的都不算（HBK-AUDIT-006）。
  function fadingOpacity(n){
    if (typeof n.getAnimations !== 'function') return false;
    var list;
    try { list = n.getAnimations(); } catch (e) { return false; }
    for (var i = 0; i < list.length; i++) {
      var a = list[i];
      if (a.playState !== 'running') continue;
      var frames = null;
      try {
        frames = a.effect && a.effect.getKeyframes ? a.effect.getKeyframes() : null;
      } catch (e) {}
      if (!frames) {
        // 拿不到关键帧的旧引擎：opacity 过渡只能按入场淡入算。
        if (a.transitionProperty === 'opacity') return true;
        continue;
      }
      var pts = opacityPoints(frames);
      if (pts && headsVisible(a, pts)) return true;
    }
    return false;
  }
  function shown(el){
    if (typeof el.getClientRects !== 'function') return false;
    if (el.getClientRects().length === 0) return false;
    if (inClosedDetails(el)) return false;
    var own = styleOf(el);
    if (own && (own.visibility === 'hidden' || own.visibility === 'collapse')) {
      return false;
    }
    for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
      var cs = n === el ? own : styleOf(n);
      if (!cs) continue;
      if (cs.display === 'none') return false;
      if (parseFloat(cs.opacity) === 0 && !fadingOpacity(n)) return false;
    }
    return true;
  }
  window.__fushiSrsVisibleSounds = function(root){
    var out = [];
    if (!root || typeof root.querySelectorAll !== 'function') return out;
    var list = root.querySelectorAll('[data-sound]');
    for (var i = 0; i < list.length; i++) {
      var name = list[i].getAttribute('data-sound');
      if (name && shown(list[i])) out.push(name);
    }
    return out;
  };
})();
''';
