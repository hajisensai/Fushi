import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:fushi/src/mining/gal_voice_resource_name.dart';
import 'package:fushi/src/sync/texthooker_line_fold.dart';
import 'package:fushi/src/utils/misc/ruby_markup.dart';

/// 台词行的来源通道。`screenOcr` = OCR 游戏模式（定时截窗 + OCR，见
/// `fushi/lib/src/mining/gal_ocr_line_source.dart`）。
enum TexthookerLineSource { websocket, engineHook, screenOcr, unknown }

/// Hook script line breaks are part of the text, not printable characters.
/// Normalize before ruby parsing so all downstream UTF-16 indexes share the
/// same displayed text (including ruby spans and native hit testing).
final RegExp _hookHtmlLineBreak = RegExp(r'<br\s*/?>', caseSensitive: false);

String normalizeTexthookerLineBreaks(String text) =>
    text.replaceAll(_hookHtmlLineBreak, '\n');

/// 异常长/批量文本的渲染级别。正常台词保持逐字可点；较长文本改普通 Text；
/// 明显历史/批量输出再折叠提示，避免一次 hook 造出成千上万个字级 widget。
enum TexthookerLinePresentation { interactive, plain, collapsed }

const int texthookerInteractiveTextLimit = 300;
const int texthookerCollapsedTextLimit = 800;
const int texthookerCollapsedLineBreakLimit = 8;

TexthookerLinePresentation texthookerLinePresentation(String text) {
  if (text.length > texthookerCollapsedTextLimit) {
    return TexthookerLinePresentation.collapsed;
  }
  int lineBreaks = 0;
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0a &&
        ++lineBreaks > texthookerCollapsedLineBreakLimit) {
      return TexthookerLinePresentation.collapsed;
    }
  }
  if (text.length > texthookerInteractiveTextLimit) {
    return TexthookerLinePresentation.plain;
  }
  return TexthookerLinePresentation.interactive;
}

/// 线程选择弹窗每条线程保留的预览句数上限（BUG-1474）。
///
/// 3 是因为选择弹窗那行本来就写着 `maxLines: 3`；再多也显示不出来，只是白占内存。
const int kTexthookerPreviewHistory = 3;

/// 线程选择下拉的副标题：`[N 行有音频 · ]最近台词预览`。两段都空返回 null
/// （该行保持单行）。[audioLabel] 由调用方用 i18n 拼好传入（纯函数不碰 t）。
String? texthookerThreadSubtitle({
  required int audioLineCount,
  required String? latestText,
  required String audioLabel,

  /// BUG-1474：该线程最近若干句（新→旧，已去重）。非空时**取代** [latestText]，
  /// 一句一行地展示——选择弹窗那行早就写着 `maxLines: 3`，缺的从来是数据不是 UI：
  /// native 线程预览区每线程恒一条，一句话根本不够用户判断"这条是不是正文流"。
  /// 缺省 const [] ⇒ 与旧行为逐字等价（既有调用点/测试不受影响）。
  List<String> recentTexts = const <String>[],

  /// BUG-2112：该线程以伪影为主时（[TexthookerTextThread.isArtifactDominated]）要
  /// 显示的提示，放在副标题**最前**。预览文本经 [collapseTexthookerPreview] 折叠后
  /// 看起来就是干净整句，不加这行字用户根本分不出「这条选了不会有台词」。
  /// null ⇒ 不是伪影线程，与旧行为逐字等价。
  String? artifactLabel,
}) {
  final List<String> previews = <String>[
    for (final String text in recentTexts)
      if (collapseTexthookerPreview(text).isNotEmpty)
        collapseTexthookerPreview(text),
  ];
  final String preview = previews.isNotEmpty
      ? previews.join('\n')
      : (latestText == null ? '' : collapseTexthookerPreview(latestText));
  final List<String> parts = <String>[
    if (artifactLabel != null && artifactLabel.isNotEmpty) artifactLabel,
    if (audioLineCount > 0) audioLabel,
    if (preview.isNotEmpty) preview,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 台词预览归一：先折叠 hook 噪声（[foldRepeatedTextForPreview]），再把连续空白
/// （含换行）折成单空格、trim、按**字素簇**截断到 [maxCharacters]（绝不劈开代理对/
/// 组合字），超长补省略号。纯函数。
///
/// 只用于线程选择下拉的**预览**，不改任何入库/制卡文本——折叠是为了让 KiriKiriZ/
/// TextRender 这类逐字重绘、双写线程在列表里可读（对齐 Luna「选择文本」的清洗展示）。
String collapseTexthookerPreview(String text, {int maxCharacters = 40}) {
  final String folded = foldRepeatedTextForPreview(text);
  final String collapsed = folded.replaceAll(RegExp(r'\s+'), ' ').trim();
  final Characters chars = collapsed.characters;
  if (chars.length <= maxCharacters) return collapsed;
  return '${chars.take(maxCharacters)}…';
}

/// 折叠文本 hook 常见的三类重复噪声，**仅供预览展示**（不改行文本/制卡内容）。纯函数。
///
/// 逐字重绘引擎（KiriKiriZ、内部 TextRender）和双写线程（EmbedKrkrZ）会把一句话喂成
/// 「靴靴靴靴靴ををを脱脱…」「アトリアトリアトリ」「文本文本」这类字符串，Luna 的
/// 「选择文本」会清洗后再展示，Fushi 之前原样显示、可用性差。这里按字素簇做三步：
///
/// 1. **整串周期折叠**：整串恰为某最短单元重复 ≥2 次 → 只留一个单元
///    （`アトリアトリアトリ`→`アトリ`、`文本文本`→`文本`、`ABAB`→`AB`）。
/// 2. **连续单字折叠**：同一字素连续出现 ≥[runThreshold] 次 → 收成 1 个
///    （`靴靴靴靴靴`→`靴`）。日文正常文本极少出现 3 连相同字素，阈值 3 足够保守。
/// 3. 再做一次整串周期折叠，兜住第 2 步之后新暴露出的周期。
///
/// 空串、单字素、正常句子原样返回。
String foldRepeatedTextForPreview(String text, {int runThreshold = 3}) {
  if (text.isEmpty) return text;
  final String periodic = _foldWholeStringRepetition(text);
  final String collapsed = _collapseLongRuns(periodic, runThreshold);
  return _foldWholeStringRepetition(collapsed);
}

/// 整串恰为最短单元重复 ≥2 次时返回该单元，否则原样返回。按字素簇比较。
String _foldWholeStringRepetition(String text) {
  final List<String> units = text.characters.toList();
  final int n = units.length;
  if (n < 2) return text;
  for (int period = 1; period <= n ~/ 2; period++) {
    if (n % period != 0) continue;
    bool periodic = true;
    for (int i = period; i < n && periodic; i++) {
      if (units[i] != units[i - period]) periodic = false;
    }
    if (periodic) return units.take(period).join();
  }
  return text;
}

/// 把连续出现 ≥[threshold] 次的同一字素簇收成**一个**；短于 [threshold] 的游程原样
/// 保留。按字素簇处理。例：threshold=3 时 `靴靴靴靴靴`→`靴`、`をを`→`をを`（不动）。
String _collapseLongRuns(String text, int threshold) {
  if (threshold < 2) return text;
  final List<String> units = text.characters.toList();
  if (units.length < threshold) return text;
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (i < units.length) {
    final String g = units[i];
    int j = i + 1;
    while (j < units.length && units[j] == g) {
      j++;
    }
    final int runLength = j - i;
    if (runLength >= threshold) {
      out.write(g);
    } else {
      for (int k = 0; k < runLength; k++) {
        out.write(g);
      }
    }
    i = j;
  }
  return out.toString();
}

/// 为一批线程分配**互不相同**的下拉展示标签：label 唯一时原样返回；多个线程共用同一
/// label（KiriKiriZ 同一 hook 面在不同调用上下文会报成多个线程，label 只含 hookName +
/// 地址，无法区分）时，给每个追加 `#N` 序号后缀，避免下拉里出现一整列一模一样的
/// `TextRender · 0x… · 0`。纯函数，输入顺序即编号顺序（[TexthookerService.textThreads]
/// 已按活跃度排好）。返回 key→展示 label 映射。
Map<String, String> assignThreadDisplayLabels(
  List<TexthookerTextThread> threads,
) {
  final Map<String, int> labelCounts = <String, int>{};
  for (final TexthookerTextThread thread in threads) {
    labelCounts[thread.label] = (labelCounts[thread.label] ?? 0) + 1;
  }
  final Map<String, int> seen = <String, int>{};
  final Map<String, String> result = <String, String>{};
  for (final TexthookerTextThread thread in threads) {
    if ((labelCounts[thread.label] ?? 0) <= 1) {
      result[thread.key] = thread.label;
    } else {
      final int index = (seen[thread.label] ?? 0) + 1;
      seen[thread.label] = index;
      result[thread.key] = '${thread.label} #$index';
    }
  }
  return result;
}

enum TexthookerLineAudioStatus {
  unavailable,
  pending,
  matched,
  fallback,
  missing,
  encoded,
}

/// [TexthookerLineEntry.fallbackReason] 的三个**语义化**值（其余 reason 是诊断字符串）：
/// UI 靠它们把「这句本来就没配音」从「疑似漏抓」的红标里分出来、把「超长可疑切片」
/// 从正常兜底里分出来、把「用户策略主动抑制了唯一可用音源」从前两者里分出来。
/// 生产与消费两侧共用本常量，别在别处重复字面量。
const String kGalLineNoVoiceReason = 'line_has_no_voice';
const String kGalOverlongSliceSuspectReason = 'slice_overlong_suspect';

/// 系统 loopback 切片已锁到这一行、**人声检测还没出结论**（BUG-5550）。
///
/// loopback 切片只证明「这段时间电脑在出声」，不证明「这句有配音」：旁白句截到的是
/// BGM / 环境音。所以锁定切片后先标这个，检测落定后换成下面三者之一：
/// [kGalLoopbackVoiceDetectedReason]（切片里有人声）/ [kGalLineNoVoiceReason]（没有）/
/// [kGalLoopbackVoiceUnverifiedReason]（判不出）。朗读裁决据此分 pending / voiced /
/// unvoiced，见 `galLineVoiceEvidenceOf`。
const String kGalLoopbackVoiceCheckingReason = 'loopback_voice_checking';

/// loopback 切片里检测到了本句的人声：这句有配音（只是来自整机混音兜底）。
const String kGalLoopbackVoiceDetectedReason = 'loopback_voice_detected';

/// loopback 切片的人声检测判不出（ONNX 不可用 / 模型下不来 / 位深不认识）。没有任何
/// 「这句有配音」的证据——切片本身不算证据，别替游戏宣布有配音。
const String kGalLoopbackVoiceUnverifiedReason = 'loopback_voice_unverified';

/// 干净源策略把整机混音挡掉、且**没有任何证据**能判断这句到底有没有配音时用它。
///
/// 与 [kGalLineNoVoiceReason] 的区别是硬性的：那个是有证据的结论（候选轨在该句时刻
/// 窗内全静默），这个只是「你禁用了本会话唯一可用的音源」。把没证据的抑制说成
/// 「这句没配音」等于用前一阶段推断后一阶段——纯 loopback 降级会话下会把每一行都
/// 说成没配音，资源模式的**真漏抓**也会被这句话盖过去。
const String kGalCleanSourceSuppressedReason = 'clean_source_suppressed';

/// 资源模式下这句越过了配对容差仍没有原件落盘（BUG-4206 审查）。
///
/// 只说「没找到这句的游戏资源」，**不是**「这句没配音」：资源通道活着时多半就是
/// 旁白无配音，但也可能是漏抓 / 引擎绑定没命中，没有 [kGalLineNoVoiceReason] 那种
/// PCM 静默证据。UI 因此给中性的「无原件」标并在悬停里说清两种可能，不给红色
/// 「未匹配」——资源模式下每句无配音旁白都会走到这里，无配音是常态不是故障。
const String kGalResourceNotPairedReason = 'game_resource_not_paired';

/// 实时台词列表的筛选维度。单一枚举驱动 [lineMatchesFilter] 一个 predicate，
/// 消除「有音频 / 已制卡 / 已收藏」各写一条 if 分支的特殊情况。与线程下拉筛选正交：
/// 先按线程取行，再按本枚举过滤。
enum TexthookerLineFilter { all, withAudio, mined, favorited }

/// 引擎适配器自产的**精确文本线程**：适配器在已证明的边界上产出、内容就是屏幕上
/// 那句的线程。两种来源：
///
/// - hook code 以 `ENGINE:` 为前缀（与 Luna 启发式 hook 的 `HQFN-24@...` 一类码区分）：
///   SGRE / BGI / Artemis / YU-RIS / FVP / Luca / Malie / Siglus 原生消息
///   `ENGINE:SIGLUS:message` 等，native 侧命名契约见各 adapter 的 hook code 常量；
/// - native **当前**判定为对白面的道（[TexthookerTextThread.dialogueSurface]，
///   `kTextEventFlagDialogueSurface`）：Unity Mono 画布文本一组件一道、hook code 全是
///   `Mono:...`，靠「显示中的整句在玩家推进输入后被换掉、且明显多于其它画布文本」
///   这一结构判据挑出对白那一道（`unity_mono_dialogue_core.h`）。
///
/// Siglus 的 TextRender（`EXBWX0@%llX:SiglusEngine.exe`）、Unity TextMesh 逐字重组
/// （`UnityEngine.TextMesh.set_text(glyphs)`）与**没被判成对白面**的 Unity 画布文本道
/// 都不算——别把它们写成同样受益。
bool isEngineExactTextThread(TexthookerTextThread thread) =>
    (thread.hookCode ?? '').startsWith('ENGINE:') || thread.dialogueSurface;

/// 一条可由用户选择的文本 Hook 线程。
///
/// [key] 在一次捕获会话内稳定；LunaHook 使用 ThreadParam + hookcode 的哈希，
/// WebSocket/GDI 等没有线程信息的来源不会出现在该列表中。
@immutable
class TexthookerTextThread {
  const TexthookerTextThread({
    required this.key,
    required this.label,
    required this.lineCount,
    required this.latestAt,
    this.hookCode,
    this.hookCodeLaneUnique = false,
    this.dialogueSurface = false,
    this.nativeThreadId,
    this.latestText,
    this.audioLineCount = 0,
    this.previewText,
    this.observedLineCount = 0,
    this.observedArtifactCount = 0,
    this.previewIsArtifact = false,
    this.recentPreviewTexts = const <String>[],
  });

  /// 全字段拷贝。
  ///
  /// BUG-1474：本类原先有**四处**手写全字段构造，加一个字段就得改四处，漏一处就是
  /// 该字段在某条路径上被静默清空（`disambiguateThreadLabels` 只想改个 label，却要
  /// 把十几个字段逐个抄一遍）。纯拷贝的那两处改走这里，结构上不可能再漏。
  TexthookerTextThread copyWith({
    String? label,
    String? previewText,
    int? observedLineCount,
    int? observedArtifactCount,
    bool? previewIsArtifact,
    List<String>? recentPreviewTexts,
  }) => TexthookerTextThread(
    key: key,
    label: label ?? this.label,
    hookCode: hookCode,
    hookCodeLaneUnique: hookCodeLaneUnique,
    dialogueSurface: dialogueSurface,
    nativeThreadId: nativeThreadId,
    lineCount: lineCount,
    latestAt: latestAt,
    latestText: latestText,
    audioLineCount: audioLineCount,
    previewText: previewText ?? this.previewText,
    observedLineCount: observedLineCount ?? this.observedLineCount,
    observedArtifactCount: observedArtifactCount ?? this.observedArtifactCount,
    previewIsArtifact: previewIsArtifact ?? this.previewIsArtifact,
    recentPreviewTexts: recentPreviewTexts ?? this.recentPreviewTexts,
  );

  final String key;
  final String label;
  final String? hookCode;

  /// native 声明 [hookCode] 只对应这一条 lane（`kTextEventFlagLaneUniqueHookCode`，
  /// 见 [GalHookedLine.hookCodeIsLaneUnique]）。只有它为 true 时，跨会话记忆才能
  /// 只凭 hook code 认回线程、不做行长消歧；`ENGINE:` 前缀本身**不**代表唯一——
  /// FVP / Luca / BGI / YU-RIS / Kogado Hy 都是一个 hook code 下多条 lane（正文 +
  /// 名字牌）。
  final bool hookCodeLaneUnique;

  /// native 当前判定这条道是游戏的对白面（`kTextEventFlagDialogueSurface`，见
  /// [GalHookedLine.isDialogueSurface]）。**以这条道最新一条事件为准**，不是粘滞位：
  /// 判定移到别的组件时，native 给旧道补发一条不带该位的线程发现事件把它清掉。
  final bool dialogueSurface;
  final int? nativeThreadId;

  /// 已**发布**到文本环的行数（即当前生效线程的行）。v12 起未被选中的线程恒为 0，
  /// 判断「这条线程有没有内容」必须用 [observedLineCount]，不是本字段。
  final int lineCount;
  final DateTime latestAt;

  /// 该线程最近一条**已发布**台词原文（尚无已发布台词为 null）。
  final String? latestText;

  /// 该线程已配到句音的行数（[TexthookerLineEntry.hasAudio] 计数；语音线程
  /// 通常≈lineCount，UI 线程为 0——选择下拉靠它区分「选哪个」）。
  final int audioLineCount;

  /// native 线程预览区里该线程的最近一行（v12）。**不受线程选择门控影响**：未被选中
  /// 的线程也有值，这正是选择器能像 LunaTranslator 那样展示全部候选的来源。
  final String? previewText;

  /// native 观测到的该线程总行数，**含被伪影过滤和线程门控丢弃的**。
  ///
  /// 它和 [lineCount] 的区别是本次改动的关键：v12 取消自动选线程后，用户选定之前
  /// 文本环恒空，[lineCount] 对所有线程都是 0。凡是「这条线程活不活跃 / 该不该排前面 /
  /// 跨会话记忆能不能认回它」这类判断，都必须读本字段。
  final int observedLineCount;

  /// [observedLineCount] 中被判为重复伪影的行数。UI 据此把脏线程标出来而不是藏掉
  /// （对齐 LunaTranslator：逐字重绘那条一直显示，只是你不选它）。
  final int observedArtifactCount;

  /// 预览里这最近一行是否被判为伪影。
  final bool previewIsArtifact;

  /// 该线程最近若干句 native 预览（新→旧，已去重，最多 [kTexthookerPreviewHistory] 条）。
  ///
  /// native 预览区**每线程恒一条**，所以这份历史只能由 Dart 侧跨轮询累积
  /// （见 [TexthookerService.applyTextThreadPreviews]）。用户诉求是「一条线程要能看到
  /// 2~3 句才判断得出这是不是正文流」——一句话经常是「……」或人名，分辨不了。
  final List<String> recentPreviewTexts;

  /// 下拉展示用的预览文本：优先已发布台词，回落 native 预览行。
  String? get displayPreviewText => latestText ?? previewText;

  /// 该线程是否出过内容（发布与否无关）。
  bool get hasObservedLines => observedLineCount > 0 || lineCount > 0;

  /// 该线程的观测行是否**以伪影为主**（逐字 ×2/×3 重绘等被 native `LunaTextIsArtifact`
  /// 判掉的行超过一半）。
  ///
  /// BUG-2112：native 采集期会把伪影行丢在文本道之外，只在预览槽计数；而预览文本经
  /// [collapseTexthookerPreview] 折叠后**看起来是干净整句**。若不把这个判据显式摆出来，
  /// 用户会照着预览选中一条永远 0 行的线程，且没有任何提示说明为什么。排序、记忆恢复、
  /// 自动选择、选中后的告警都必须读同一个判据，不能各写一份阈值。
  bool get isArtifactDominated =>
      observedLineCount > 0 && observedArtifactCount * 2 > observedLineCount;
}

/// native 线程预览区的一条快照（v12）。按 native thread id 对齐到线程目录。
@immutable
class TexthookerThreadPreview {
  const TexthookerThreadPreview({
    required this.nativeThreadId,
    required this.text,
    required this.observedLineCount,
    required this.observedArtifactCount,
    required this.isArtifact,
  });

  final int nativeThreadId;
  final String text;
  final int observedLineCount;
  final int observedArtifactCount;
  final bool isArtifact;
}

@immutable
class TexthookerLineEntry {
  const TexthookerLineEntry({
    required this.id,
    required this.text,
    required this.source,
    required this.receivedAt,
    this.sourceLabel,
    this.sourceSequence,
    this.hookTimestampMs,
    this.eventOwnedVoice = false,
    this.textThreadKey,
    this.textThreadLabel,
    this.textHookCode,
    this.nativeTextThreadId,
    this.audioStatus = TexthookerLineAudioStatus.unavailable,
    this.audioBackend,
    this.audioResourceId,
    this.audioDurationMs,
    this.fallbackReason,
    this.mined = false,
    this.minedNote,
    this.favorited = false,
    this.rubySpans = const <RubySpan>[],
  });

  final String id;

  /// 纯基准文本：注音标记已在 [TexthookerService.appendLine] 剥掉（注音落在
  /// [rubySpans]）。**全链路唯一坐标系**——浮窗显示、点字查词的 native index、
  /// 制卡 sentence、字数统计都以它为准，任何一处换成别的串都会立刻错位。
  final String text;
  final TexthookerLineSource source;
  final String? sourceLabel;
  final int? sourceSequence;
  final int? hookTimestampMs;

  /// Windows native message producer supplies exact resource event ownership.
  final bool eventOwnedVoice;
  final String? textThreadKey;
  final String? textThreadLabel;
  final String? textHookCode;
  final int? nativeTextThreadId;
  final DateTime receivedAt;
  final TexthookerLineAudioStatus audioStatus;
  final String? audioBackend;

  /// 与本句时间戳精确配对的游戏资源文件名。只保存 dump 目录内的 basename，
  /// 历史句子制卡时可直接定位同一份资源，避免重新扫描后误配到较新的语音。
  final String? audioResourceId;
  final int? audioDurationMs;
  final String? fallbackReason;

  /// 本行是否已成功制卡（会话内存态，不落 DB）。制卡成功由
  /// [GalHookMiningCoordinator] / fallback 制卡回写（见 [TexthookerService.markLineMined]）。
  ///
  /// BUG-1799：这**不是**单向 latch —— 用户在 Anki 里把那张卡删了之后，
  /// [TexthookerService.clearMinedForNotes] 会把它清回 false，徽章随之消失。
  /// 复核凭据是 [minedNote]。
  final bool mined;

  /// BUG-1799：本行制出的那张卡的句柄（note id + 收藏，拍板台 pr5240a），用于日后复核
  /// 它是否还活着——复核只认同一份收藏，切换过 Anki 后另一份里同号的笔记不算数。
  ///
  /// 仅当后端回传了句柄时非空。为 null 时 [mined] 退化回旧的单向 latch —— 没有身份
  /// 就无从复核，此时**保持点亮**而不是清掉（宁可陈旧，不可误清）。
  final AnkiNoteHandle? minedNote;

  /// 本行是否已被用户收藏（会话内存态，不落 DB；重启即失）。
  final bool favorited;

  /// 本行的注音（振假名）区间，下标落在 [text] 上（UTF-16 code unit）。
  /// 空表示这行没有可识别的注音标记。
  final List<RubySpan> rubySpans;

  /// 本行是否已有可用句音：matched（配到游戏资源）/ encoded（音频已提取进卡）/
  /// fallback（回退环回声）三态即有音频；pending/missing/unavailable 视作无。
  bool get hasAudio => switch (audioStatus) {
    TexthookerLineAudioStatus.matched ||
    TexthookerLineAudioStatus.encoded ||
    TexthookerLineAudioStatus.fallback => true,
    TexthookerLineAudioStatus.pending ||
    TexthookerLineAudioStatus.missing ||
    TexthookerLineAudioStatus.unavailable => false,
  };

  /// 这行的音频是否是**已配上的**游戏资源原件（BUG-4206）：backend 是
  /// game_resource 且状态是已配对 / 已编码。只看 backend 会把还在等资源、或没配上
  /// 的行当成有原件（折叠进来的旧事件也可能留着 backend 字样）。UI 的资源弹窗与
  /// 操作目录的「来自游戏资源直提」描述共用这一个判据。
  bool get hasResourceAudio =>
      audioBackend == 'game_resource' &&
      (audioStatus == TexthookerLineAudioStatus.matched ||
          audioStatus == TexthookerLineAudioStatus.encoded);

  TexthookerLineEntry copyWith({
    String? text,
    List<RubySpan>? rubySpans,
    int? sourceSequence,
    int? hookTimestampMs,
    bool? eventOwnedVoice,
    TexthookerLineAudioStatus? audioStatus,
    String? audioBackend,
    String? audioResourceId,
    int? audioDurationMs,
    String? fallbackReason,
    bool? mined,
    AnkiNoteHandle? minedNote,
    bool? favorited,
    bool clearAudioResourceId = false,
    bool clearAudioDuration = false,
    bool clearFallbackReason = false,
    bool clearMinedNote = false,
  }) {
    return TexthookerLineEntry(
      id: id,
      text: text ?? this.text,
      source: source,
      sourceLabel: sourceLabel,
      sourceSequence: sourceSequence ?? this.sourceSequence,
      hookTimestampMs: hookTimestampMs ?? this.hookTimestampMs,
      eventOwnedVoice: eventOwnedVoice ?? this.eventOwnedVoice,
      textThreadKey: textThreadKey,
      textThreadLabel: textThreadLabel,
      textHookCode: textHookCode,
      nativeTextThreadId: nativeTextThreadId,
      receivedAt: receivedAt,
      audioStatus: audioStatus ?? this.audioStatus,
      audioBackend: audioBackend ?? this.audioBackend,
      audioResourceId: clearAudioResourceId
          ? null
          : audioResourceId ?? this.audioResourceId,
      audioDurationMs: clearAudioDuration
          ? null
          : audioDurationMs ?? this.audioDurationMs,
      fallbackReason: clearFallbackReason
          ? null
          : fallbackReason ?? this.fallbackReason,
      mined: mined ?? this.mined,
      minedNote: clearMinedNote ? null : minedNote ?? this.minedNote,
      favorited: favorited ?? this.favorited,
      rubySpans: rubySpans ?? this.rubySpans,
    );
  }
}

/// 收到的 texthooker 结构化文本行 buffer。单例 + [ChangeNotifier]，
/// 外部 texthooker 软件可经 WebSocket 接入，游戏 Hook 则追加带线程与时间戳的行。
/// [lines] 保留旧字符串接口；捕获工作台与句音配对使用 [entries] 的稳定 id、
/// 来源、序号和时间戳，重复台词不会再因以 sentence 字符串作 key 而相互覆盖。
class TexthookerService extends ChangeNotifier {
  TexthookerService._();
  static final TexthookerService instance = TexthookerService._();

  @visibleForTesting
  TexthookerService.test();

  static const int maxLines = 500;

  final List<TexthookerLineEntry> _entries = <TexthookerLineEntry>[];

  /// buffer 里最后一条（没有则 null）。
  ///
  /// [entries] 每次都要复制整张表；折叠判定是**每条 hook 行**都要做一次的热路径，
  /// 走这个 O(1) 的入口。
  TexthookerLineEntry? get lastEntry => _entries.isEmpty ? null : _entries.last;

  /// 折叠「同一句台词的多次快照」（见 [isProgressiveTextUpdate]）。
  ///
  /// 默认开：引擎逐段重绘是 galgame 的常态，不折的话工作台、字数统计、浮窗全都会
  /// 把同一句重复计一遍。留开关是因为万一某个引擎的两句不同台词真的构成前缀关系，
  /// 用户需要一个不改代码就能退回旧行为的逃生口。
  ///
  /// 真值是偏好 `gal_hook_fold_progressive_lines`，每次判定都经
  /// [foldProgressiveLinesReader] 现读，服务里不存副本：偏好随 Profile 走，切
  /// Profile / 别的进程改过偏好后 `AppModel.refreshPrefCache` 只重载偏好缓存，
  /// 存副本就会停在旧 Profile 的值上（BUG-5609）。
  bool get foldProgressiveLines => foldProgressiveLinesReader();

  /// [foldProgressiveLines] 的现读入口。服务是没有 ref 的进程级单例，由
  /// `AppModel.initialise` 接到偏好上；没接（单测 / 初始化前）按默认开算。
  bool Function() foldProgressiveLinesReader = _foldProgressiveLinesDefault;

  static bool _foldProgressiveLinesDefault() => true;

  /// 上一次 [appendLine] 实际**新增**的文本。
  ///
  /// 折叠会把已经在 buffer 里的几条回吞成一条，那时新增的只是增量（甚至为空）。
  /// 学习统计必须按这个值计字，按 `entry.text` 计会把同一句每重绘一次就再算一遍。
  /// 只在 [appendLine] 返回非 null 时有意义。
  String lastAppendedDelta = '';

  /// 上一次 [appendLine] 折叠时**被吞掉、id 就此作废**的那些行 id
  /// （不含合并结果自身——它复用最早那条的 id，见折叠分支）。
  ///
  /// 调用方必须在 [appendLine] 返回后**立刻**读走：这些 id 在 galgame 会话侧是
  /// 一整批 map/timer 的活键（逐行语音缓存、待配对资源、loopback 冻结定时器、
  /// 用户裁决集合…），不迁走就意味着晚到的语音写进死 id 被静默丢弃、用户手动
  /// 裁决失效。与 [lastAppendedDelta] 同址、同生命周期：不用回调，就没有注册/
  /// 注销的生命周期和 observer 顺序问题。
  List<String> get lastFoldedLineIds =>
      List<String>.unmodifiable(_lastFoldedLineIds);

  /// 上一次 [appendLine] 返回行的**文本出处**：null = 文本就是本次入参；否则是被折叠
  /// 回吞、文本更长而胜出的那条旧行的 id（合并结果显示的是它的文本，不是本次入参）。
  ///
  /// galgame 会话据此记住「当前这条字幕到底是哪一份 hook 原文经管线得来的」——规则
  /// 过滤页的预览样本必须是这一份，否则预览看的是一份输入、字幕吃的是另一份（BUG-4029）。
  /// 与 [lastFoldedLineIds] 同生命周期：调用方在 [appendLine] 返回后立刻读走。
  String? get lastAppendTextDonorId => _lastAppendTextDonorId;
  String? _lastAppendTextDonorId;
  final List<String> _lastFoldedLineIds = <String>[];
  final Map<String, TexthookerTextThread> _discoveredTextThreads =
      <String, TexthookerTextThread>{};
  int _nextId = 0;

  List<TexthookerLineEntry> get entries =>
      List<TexthookerLineEntry>.unmodifiable(_entries);
  List<String> get lines =>
      List<String>.unmodifiable(_entries.map((entry) => entry.text));

  /// 按稳定行 id 精确取回捕获项。找不到时返回 null，调用方不得回退到最新行。
  TexthookerLineEntry? entryById(String id) {
    for (final TexthookerLineEntry entry in _entries.reversed) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  /// 已发现的可选文本线程，最近活跃的排在前面。
  ///
  /// Luna 的 ThreadCreate 事件会先放入 [_discoveredTextThreads]，因此被自动赢家过滤、当前
  /// 尚无已发布台词的候选也会以 0 行显示；已有台词再从 [_entries] 聚合计数。
  List<TexthookerTextThread> get textThreads => textThreadsSince(null);

  /// [startedAt] 之后的会话级线程目录。Luna thread id 含进程身份，旧捕获会话里的
  /// `TextRender` 即使标签相同也不再对应当前 helper；把它混进选择器会出现「可选、选择
  /// 成功、但永远 0 行」的死候选。null 保留完整历史目录，供会话外查看。
  List<TexthookerTextThread> textThreadsSince(DateTime? startedAt) {
    final Map<String, TexthookerTextThread> byKey =
        <String, TexthookerTextThread>{
          for (final MapEntry<String, TexthookerTextThread> entry
              in _discoveredTextThreads.entries)
            if (startedAt == null || !entry.value.latestAt.isBefore(startedAt))
              entry.key: entry.value,
        };
    for (final TexthookerLineEntry entry in _entries) {
      if (startedAt != null && entry.receivedAt.isBefore(startedAt)) continue;
      final String? key = entry.textThreadKey;
      if (key == null || key.isEmpty) continue;
      final TexthookerTextThread? previous = byKey[key];
      byKey[key] = TexthookerTextThread(
        key: key,
        label: entry.textThreadLabel ?? previous?.label ?? key,
        hookCode: entry.textHookCode ?? previous?.hookCode,
        hookCodeLaneUnique: previous?.hookCodeLaneUnique ?? false,
        dialogueSurface: previous?.dialogueSurface ?? false,
        nativeThreadId: entry.nativeTextThreadId ?? previous?.nativeThreadId,
        lineCount: (previous?.lineCount ?? 0) + 1,
        latestAt: entry.receivedAt,
        // _entries 按接收顺序迭代，最后一次赋值即最新台词。
        latestText: entry.text,
        audioLineCount:
            (previous?.audioLineCount ?? 0) + (entry.hasAudio ? 1 : 0),
        previewText: previous?.previewText,
        observedLineCount: previous?.observedLineCount ?? 0,
        observedArtifactCount: previous?.observedArtifactCount ?? 0,
        previewIsArtifact: previous?.previewIsArtifact ?? false,
      );
    }
    // native 预览按 thread id 对齐：线程目录的 key 是 Dart 侧字符串，预览区只知道
    // native thread id，故在这里合流而不是在写入侧——写入侧拿不到 key 映射。
    if (_threadPreviews.isNotEmpty) {
      for (final MapEntry<String, TexthookerTextThread> entry
          in byKey.entries) {
        final int? nativeId = entry.value.nativeThreadId;
        if (nativeId == null) continue;
        final TexthookerThreadPreview? preview = _threadPreviews[nativeId];
        if (preview == null) continue;
        byKey[entry.key] = entry.value.copyWith(
          previewText: preview.text.isEmpty ? null : preview.text,
          observedLineCount: preview.observedLineCount,
          observedArtifactCount: preview.observedArtifactCount,
          previewIsArtifact: preview.isArtifact,
          recentPreviewTexts:
              _threadPreviewHistory[nativeId] ?? const <String>[],
        );
      }
    }
    final List<TexthookerTextThread> result = byKey.values.toList()
      ..sort(_compareTextThreads);
    return List<TexthookerTextThread>.unmodifiable(
      disambiguateThreadLabels(result),
    );
  }

  /// 同标签线程补可区分后缀。
  ///
  /// 标签 = `hookName · 0x<线程地址>`（见 `GalHookedLine.textThreadLabel`），而同一个
  /// hook 常有多条并行线程只在 ctx/ctx2 上不同——ctx 没透出到 Dart，于是下拉里出现
  /// 一串**完全相同**的 `CodeX · 0x459f50`，用户只能靠行数猜哪条是自己要的。
  /// 这里给重名的每条补上 key 里那段线程 id 的短哈希（`· #1a2b`），让它们至少可指认；
  /// 唯一的标签保持原样，不给不重名的线程加噪音。
  @visibleForTesting
  static List<TexthookerTextThread> disambiguateThreadLabels(
    List<TexthookerTextThread> threads,
  ) {
    final Map<String, int> labelCounts = <String, int>{};
    for (final TexthookerTextThread thread in threads) {
      labelCounts[thread.label] = (labelCounts[thread.label] ?? 0) + 1;
    }
    if (!labelCounts.values.any((int count) => count > 1)) return threads;
    return <TexthookerTextThread>[
      for (final TexthookerTextThread thread in threads)
        if ((labelCounts[thread.label] ?? 0) <= 1)
          thread
        else
          thread.copyWith(
            label: '${thread.label} · #${_threadKeySuffix(thread.key)}',
          ),
    ];
  }

  /// 线程 key（`<来源>:<线程 id 十六进制>`）里取末 4 位十六进制作可指认后缀。
  static String _threadKeySuffix(String key) {
    final int colon = key.lastIndexOf(':');
    final String tail = colon >= 0 ? key.substring(colon + 1) : key;
    return tail.length <= 4 ? tail : tail.substring(tail.length - 4);
  }

  /// 线程列表排序：**有台词的线程恒排在 0 行线程之前**，其次句音行数多者优先，
  /// 再次最近活跃者优先。此前只按 `latestAt` 排，而每个 ThreadCreate 都会把一条 0 行
  /// 线程的 `latestAt` 顶到当下，导致刚发现、尚无文本的线程压过真正在出台词的线程
  /// （用户看到列表最前面一堆 `· 0`）。有台词优先让「该选哪条」一眼可见（对齐 Luna
  /// 「选择文本」把有内容的线程排在前面的行为）。纯函数、静态，供 [textThreads] 复用。
  ///
  /// v12：判据从「已发布行数」改成 [TexthookerTextThread.hasObservedLines]。取消自动选
  /// 线程后，用户选定之前所有线程的 `lineCount` 都是 0，旧判据会退化成「只按时间排」，
  /// 又把刚发现的空线程顶回最前——正是本函数当初要修的那个症状换个方式复发。
  static int _compareTextThreads(
    TexthookerTextThread a,
    TexthookerTextThread b,
  ) {
    if (a.hasObservedLines != b.hasObservedLines) {
      return a.hasObservedLines ? -1 : 1;
    }
    if (a.audioLineCount != b.audioLineCount) {
      return b.audioLineCount.compareTo(a.audioLineCount);
    }
    // 干净线程排在脏线程之前：伪影占比低者优先。脏线程仍然可见可选（对齐 Luna），
    // 只是不该挡在真台词前面。判据与 UI 标记/记忆恢复同一份（BUG-2112）。
    final bool aDirty = a.isArtifactDominated;
    final bool bDirty = b.isArtifactDominated;
    if (aDirty != bDirty) return aDirty ? 1 : -1;
    if (a.observedLineCount != b.observedLineCount) {
      return b.observedLineCount.compareTo(a.observedLineCount);
    }
    return b.latestAt.compareTo(a.latestAt);
  }

  /// native thread id → 该线程的预览快照（v12 线程预览区的全量快照，每次轮询整体替换）。
  final Map<int, TexthookerThreadPreview> _threadPreviews =
      <int, TexthookerThreadPreview>{};

  /// native thread id → 该线程最近若干句（新→旧）。
  ///
  /// BUG-1474：native 预览区**每线程恒一条**（快照语义，见 [applyTextThreadPreviews]），
  /// 所以「显示 2~3 句」只能由 Dart 侧跨轮询累积。这份历史与 [_threadPreviews] 的
  /// 生命周期一致（同建同清），但**不是**替换语义——它就是要留住上一轮那句。
  final Map<int, List<String>> _threadPreviewHistory = <int, List<String>>{};

  /// 用 native 的线程预览快照整体替换本地副本。
  ///
  /// 是**替换**不是合并：预览区本身就是全量快照（每线程恒一条），合并只会让已经消失的
  /// 线程永远留在列表里。会话结束由 [clearTextThreadPreviews] 清。
  void applyTextThreadPreviews(List<TexthookerThreadPreview> previews) {
    bool changed = previews.length != _threadPreviews.length;
    if (!changed) {
      for (final TexthookerThreadPreview preview in previews) {
        final TexthookerThreadPreview? existing =
            _threadPreviews[preview.nativeThreadId];
        if (existing == null ||
            existing.text != preview.text ||
            existing.observedLineCount != preview.observedLineCount ||
            existing.observedArtifactCount != preview.observedArtifactCount ||
            existing.isArtifact != preview.isArtifact) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return; // 无变化不通知，避免每次轮询都重建线程下拉
    // BUG-1474：先按新快照累积历史，再整体替换快照。顺序不能反——替换之后就再也
    // 分不出「这句是新的还是上一轮那句」了。
    for (final TexthookerThreadPreview preview in previews) {
      final String text = preview.text.trim();
      if (text.isEmpty) continue;
      final List<String> ring = _threadPreviewHistory.putIfAbsent(
        preview.nativeThreadId,
        () => <String>[],
      );
      // 同一句在多轮快照里会重复出现（逐字重绘引擎尤其）；只在**变了**的时候入环。
      if (ring.isNotEmpty && ring.first == text) continue;
      ring.insert(0, text);
      if (ring.length > kTexthookerPreviewHistory) {
        ring.removeRange(kTexthookerPreviewHistory, ring.length);
      }
    }
    // 本轮快照里已消失的线程，其历史也跟着走——否则死线程会一直挂在列表里带着旧句。
    final Set<int> live = <int>{
      for (final TexthookerThreadPreview p in previews) p.nativeThreadId,
    };
    _threadPreviewHistory.removeWhere((int id, _) => !live.contains(id));
    _threadPreviews
      ..clear()
      ..addEntries(
        previews.map(
          (TexthookerThreadPreview p) =>
              MapEntry<int, TexthookerThreadPreview>(p.nativeThreadId, p),
        ),
      );
    notifyListeners();
  }

  void clearTextThreadPreviews() {
    if (_threadPreviews.isEmpty && _threadPreviewHistory.isEmpty) return;
    _threadPreviews.clear();
    _threadPreviewHistory.clear();
    notifyListeners();
  }

  void registerTextThread({
    required String key,
    required String label,
    String? hookCode,
    bool hookCodeLaneUnique = false,
    bool? dialogueSurface,
    int? nativeThreadId,
    DateTime? discoveredAt,
  }) {
    final String normalizedKey = key.trim();
    if (normalizedKey.isEmpty) return;
    final TexthookerTextThread? previous =
        _discoveredTextThreads[normalizedKey];
    final DateTime observedAt = discoveredAt ?? DateTime.now();
    _discoveredTextThreads[normalizedKey] = TexthookerTextThread(
      key: normalizedKey,
      label: label.trim().isEmpty
          ? previous?.label ?? normalizedKey
          : label.trim(),
      hookCode: hookCode ?? previous?.hookCode,
      hookCodeLaneUnique:
          hookCodeLaneUnique || (previous?.hookCodeLaneUnique ?? false),
      // 当前判定：本事件带了就以本事件为准（null = 来源不报这一位，沿用）。
      dialogueSurface: dialogueSurface ?? previous?.dialogueSurface ?? false,
      nativeThreadId: nativeThreadId ?? previous?.nativeThreadId,
      lineCount: 0,
      latestAt: previous != null && previous.latestAt.isAfter(observedAt)
          ? previous.latestAt
          : observedAt,
      // 线程发现事件不携带内容，但**不得清掉已有预览**：ThreadCreate 会在同一条线程上
      // 重复触发，清掉等于每次重新发现都把用户刚看到的预览抹成空白。
      previewText: previous?.previewText,
      observedLineCount: previous?.observedLineCount ?? 0,
      observedArtifactCount: previous?.observedArtifactCount ?? 0,
      previewIsArtifact: previous?.previewIsArtifact ?? false,
    );
    notifyListeners();
  }

  /// 记录文本环里实际出现的一行，同时确保对应线程存在于可选目录。
  ///
  /// 正常启动时 native 的 `threadDiscovered` 事件会先注册线程，预览快照再提供
  /// [observedLineCount]。但重连到一个仍在运行、仍已注入的游戏时，旧的发现事件不会
  /// 重放，某些自定义 hook 也可能已经不在新的 helper 预览快照里；此时正文行本身就是
  /// 唯一仍可靠的线程目录证据。正文仍由控制器的选中线程过滤器决定是否发布，这里只
  /// 补目录和观测计数，不能把未选中的文本塞进 [_entries]。
  ///
  /// [notify] = false 供批量观测用：引擎一次轮询能带回几百条**所有线程**的行
  /// （v13 每线程一道，64 道 × 8 槽），逐行通知会让每个监听者（工作台、浮窗、控制器
  /// 转发）每行都同步跑一遍——Unity 这类每帧重写 set_text 的游戏会因此把 UI isolate
  /// 压满、整个 Fushi 点不动（反馈 bfaVEbHL_s）。批量调用方在整批结束后调一次
  /// [notifyTextThreadsObserved]。
  void observeTextThreadLine({
    required String key,
    required String label,
    required String text,
    String? hookCode,
    bool hookCodeLaneUnique = false,
    bool? dialogueSurface,
    int? nativeThreadId,
    DateTime? observedAt,
    bool notify = true,
  }) {
    final String normalizedKey = key.trim();
    final String normalizedText = text.trim();
    if (normalizedKey.isEmpty || normalizedText.isEmpty) return;
    final TexthookerTextThread? previous =
        _discoveredTextThreads[normalizedKey];
    final DateTime now = observedAt ?? DateTime.now();
    _discoveredTextThreads[normalizedKey] = TexthookerTextThread(
      key: normalizedKey,
      label: label.trim().isEmpty
          ? previous?.label ?? normalizedKey
          : label.trim(),
      hookCode: hookCode ?? previous?.hookCode,
      hookCodeLaneUnique:
          hookCodeLaneUnique || (previous?.hookCodeLaneUnique ?? false),
      // 当前判定：本事件带了就以本事件为准（null = 来源不报这一位，沿用）。
      dialogueSurface: dialogueSurface ?? previous?.dialogueSurface ?? false,
      nativeThreadId: nativeThreadId ?? previous?.nativeThreadId,
      lineCount: previous?.lineCount ?? 0,
      latestAt: now,
      latestText: previous?.latestText,
      audioLineCount: previous?.audioLineCount ?? 0,
      previewText: normalizedText,
      observedLineCount: (previous?.observedLineCount ?? 0) + 1,
      observedArtifactCount: previous?.observedArtifactCount ?? 0,
      previewIsArtifact: false,
      recentPreviewTexts: previous?.recentPreviewTexts ?? const <String>[],
    );
    if (notify) notifyListeners();
  }

  /// 一批 `observeTextThreadLine(notify: false)` 结束后的单次通知。
  void notifyTextThreadsObserved() => notifyListeners();

  /// [threadKey] 为 null 时返回所有行；否则只返回指定 Hook 线程的文本。
  List<TexthookerLineEntry> entriesForTextThread(String? threadKey) {
    if (threadKey == null) return entries;
    return List<TexthookerLineEntry>.unmodifiable(
      _entries.where((entry) => entry.textThreadKey == threadKey),
    );
  }

  /// 折叠回看窗口：同端点上一条最多隔多少条其它端点的行。SGRE 实测两次重绘之间
  /// 插进来的系统串是个位数；给 32 既盖住并行 hook 的喷发，又不让判定退化成扫全表。
  static const int _foldLookback = 32;

  /// 从尾巴往前找同一生产端点（source / sourceLabel / textThreadKey 三段全等）的
  /// 最近一条，最多回看 [_foldLookback] 条；找不到返回 -1。
  int _lastIndexOfEndpoint(
    TexthookerLineSource source,
    String? sourceLabel,
    String? textThreadKey,
  ) {
    final int floor = _entries.length - _foldLookback;
    for (int i = _entries.length - 1; i >= 0 && i >= floor; i--) {
      final TexthookerLineEntry entry = _entries[i];
      if (entry.source == source &&
          entry.sourceLabel == sourceLabel &&
          entry.textThreadKey == textThreadKey) {
        return i;
      }
    }
    return -1;
  }

  TexthookerLineEntry? appendLine(
    String line, {
    TexthookerLineSource source = TexthookerLineSource.unknown,
    String? sourceLabel,
    int? sourceSequence,
    int? hookTimestampMs,
    bool eventOwnedVoice = false,
    String? textThreadKey,
    String? textThreadLabel,
    String? textHookCode,
    int? nativeTextThreadId,
    DateTime? receivedAt,
    TexthookerLineAudioStatus audioStatus =
        TexthookerLineAudioStatus.unavailable,
  }) {
    // 注音标记在这里、也只在这里剥。这是所有下游消费方（浮窗显示 / 点字查词 /
    // 制卡 sentence / 字数统计 / 跨线程折叠）拿到 `entry.text` 之前的唯一收口，
    // 剥在这里才能保证它们天然共用同一坐标系；放到显示层剥会让
    // `_onLookupText` 的 `entry.text != text` 守卫恒真，点字直接失效。
    final RubyMarkupText parsed = parseRubyMarkup(
      normalizeTexthookerLineBreaks(line),
    ).trimmed();
    final String trimmed = parsed.text;
    if (trimmed.isEmpty) return null;
    _lastFoldedLineIds.clear();
    _lastAppendTextDonorId = null;

    // 同一句被引擎分多次吐出来时，把 buffer 尾巴上属于这一句的几条**一次性回吞**成
    // 一条，而不是追加新行。用户报的 Zato 序列是三拍：
    //
    //   ① "Some would call it a miracle."                  第一次点击
    //   ② "And of course, that's a lovely way to put it…"  第二次点击画的新段
    //   ③ "Some would call it a miracle. And of course…"    同一次点击重绘的整行
    //
    // ③ 与 ② 是后缀关系、与 ① 是前缀关系。只折「紧邻的上一条」的话 ② 会被吞掉但
    // ① 留下，第一句照样出现两次；所以要沿尾巴一直回吞到不再相关为止。
    final List<TexthookerLineEntry> absorbed = <TexthookerLineEntry>[];
    String mergedText = trimmed;
    List<RubySpan> mergedSpans = parsed.spans;
    // 折叠只对**引擎 hook 行**成立：逐段重绘是 galgame 引擎的行为；Textractor /
    // mpv / 浏览器扩展经 WebSocket 送来的行是外部工具已经成句的输出，那边的前缀
    // 关系就是两句不同的话。
    //
    // 这个来源门**同时就是平台门**：engineHook 行只由 GalHookSessionController
    // 产出，而它是 Windows-only 的（设置里的 game destination 同门）。所以这里
    // 不要写 `Platform.isWindows` —— 本文件不 import dart:io，而 CI 的真单测门跑
    // 在 Linux 上，那样写会让折叠的 17 条用例集体变成「折叠不发生」而全红。
    //
    // OCR 游戏模式的行同理：打字机停顿时会先识别到半句，再识别到整句——也是同一句的多次
    // 快照（Rust 判定核心把续写输出成「上一句 + 新尾巴」的严格前缀扩展，正好落进这里）。
    // screenOcr 行同样只由 Windows-only 的会话产出。
    if (foldProgressiveLines &&
        (source == TexthookerLineSource.engineHook ||
            source == TexthookerLineSource.screenOcr)) {
      // 回吞深度上限：一句台词的快照数是个位数，给个上限免得畸形输入把每行的
      // 折叠判定拖成 O(buffer)。
      const int maxAbsorb = 8;
      while (absorbed.length < maxAbsorb) {
        // 折叠只在**同一个生产端点**内成立，三段判据缺一不可：
        //   source        —— 通道种类（WS / 引擎 hook）；
        //   sourceLabel   —— 端点身份。WS 路径下 textThreadKey 恒 null、source 恒
        //                    websocket，能区分 Textractor / mpv / 浏览器扩展三个
        //                    并发连接的**只有**它（ws client 传的是 url）；漏了它
        //                    就是把两个工具的输出折成一条。
        //   textThreadKey —— 引擎 hook 的并行线程。
        // 同端点的上一条不一定就在尾巴上：SGRE 一句台词的两次重绘之间，
        // WideCharToMultiByte 这类系统串线程会插进来好几条，只看紧邻尾巴就断链，
        // 工作台里「ねぇね」和整句各留一条。所以向前找同端点的最近一条（有界），
        // 其它端点的行原地保留、不参与折叠。
        final int tailIndex = _lastIndexOfEndpoint(
          source,
          sourceLabel,
          textThreadKey,
        );
        if (tailIndex < 0) break;
        final TexthookerLineEntry tail = _entries[tailIndex];
        final bool layoutRefresh = isWhitespaceOnlyLayoutRefresh(
          tail.text,
          mergedText,
        );
        if (!layoutRefresh && !isProgressiveTextUpdate(tail.text, mergedText)) {
          break;
        }
        // 前/后缀折叠保留信息量更大的那一份。排版刷新不需要在这里额外分支：
        // 它的两侧去空白后逐字符相同、长度必然相等，`>` 是严格比较，天然不会
        // 回退，**后到的那份排版**因此自动胜出。
        if (normalizeForFold(tail.text).length >
            normalizeForFold(mergedText).length) {
          mergedText = tail.text;
          mergedSpans = tail.rubySpans;
          _lastAppendTextDonorId = tail.id;
        }
        absorbed.add(_entries.removeAt(tailIndex));
      }
    }

    if (absorbed.isNotEmpty) {
      // 身份取**最早**那条：这句话是从那一刻开始说的，浮窗与游戏内卡片的 lineId
      // 因此在整句成型过程中保持稳定（文本变化由各自的文本镜像驱动重推）。
      final TexthookerLineEntry base = absorbed.last;
      // absorbed 是新→旧，base 是最老那条、merged 复用它的 id，所以它不算「被吞」。
      // 这条不变式同时保证重定向链不会形成：base 永远是尾巴上最老的，它自己不会
      // 再被别的 id 指走。
      for (int i = 0; i < absorbed.length - 1; i++) {
        _lastFoldedLineIds.add(absorbed[i].id);
      }
      // 未标记资源保留既有渐进折叠合同；带事件身份的音频必须仍属于新 seq。
      TexthookerLineEntry audioDonor = base;
      for (final TexthookerLineEntry candidate in absorbed) {
        if (candidate.audioStatus == TexthookerLineAudioStatus.matched) {
          audioDonor = candidate;
          break;
        }
      }
      // 制卡 / 收藏位取并集：被吞的那几条里只要有一条已制卡（或已收藏），合并
      // 结果就该带着那个徽章 —— 只从 base 继承的话，用户刚给第 ② 拍制的卡会在
      // 第 ③ 拍折叠后从工作台上「消失」。
      final bool anyMined = absorbed.any((TexthookerLineEntry e) => e.mined);
      final bool anyFavorited = absorbed.any(
        (TexthookerLineEntry e) => e.favorited,
      );
      final AnkiNoteHandle? mergedNote = absorbed
          .firstWhere(
            (TexthookerLineEntry e) => e.minedNote != null,
            orElse: () => base,
          )
          .minedNote;
      final bool inheritsAudio = _canInheritAudio(
        audioDonor,
        sourceSequence,
        eventOwnedVoice,
      );
      final TexthookerLineEntry merged = base.copyWith(
        text: mergedText,
        rubySpans: mergedSpans,
        mined: anyMined,
        minedNote: mergedNote,
        favorited: anyFavorited,
        // 身份元数据前移到最新这次事件：逐句语音是按 seq / hook 时间戳配对的，
        // 合并后这一条仍要认领得到本次重绘带出来的那段语音。
        sourceSequence: sourceSequence,
        hookTimestampMs: hookTimestampMs,
        eventOwnedVoice: eventOwnedVoice,
        audioStatus: inheritsAudio ? audioDonor.audioStatus : audioStatus,
        audioBackend: audioDonor.audioBackend,
        audioResourceId: audioDonor.audioResourceId,
        audioDurationMs: audioDonor.audioDurationMs,
        clearAudioResourceId: !inheritsAudio,
        clearAudioDuration: !inheritsAudio,
      );
      // 字数只计真正新增的那段。不变式：buffer 里每条都已经按它**当前**的文本计过
      // 一次，所以这次新增 = 合并结果里**没被任何一条盖住**的部分。被吞掉的每条都
      // 是合并结果的前缀或后缀（[isProgressiveTextUpdate] 的判据），于是已覆盖区间
      // 就是「最长前缀 ∪ 最长后缀」，中间那段才是新字。Zato 三拍走完前后缀正好拼满
      // 整句，新增为空——一个字都不会被重复计进学习统计。
      //
      // 覆盖长度在**归一化**坐标系里判、在**原文**坐标系里切（rawPrefixCoverage /
      // rawSuffixCoverage 同时做这两件事）：在归一化串上切会把空白抹掉，而
      // `countGalgameChars` 对拉丁文本按**词**计数、空白是唯一的词边界 ——
      // `"…a lovely way to put it"` 会被焊成一个词，整段英文台词算成 1。
      int coveredPrefix = 0; // mergedText 上的原始下标
      int coveredSuffix = 0; // mergedText 上的原始后缀长度
      for (final TexthookerLineEntry candidate in absorbed) {
        final int p = rawPrefixCoverage(mergedText, candidate.text);
        if (p > coveredPrefix) coveredPrefix = p;
        final int suffix = rawSuffixCoverage(mergedText, candidate.text);
        if (suffix > coveredSuffix) coveredSuffix = suffix;
      }
      final int uncoveredEnd = mergedText.length - coveredSuffix;
      // 两条路径交给下游的口径统一为「原文（保留内部空白）、两端 trim」。
      lastAppendedDelta = uncoveredEnd > coveredPrefix
          ? mergedText.substring(coveredPrefix, uncoveredEnd).trim()
          : '';
      _entries.add(merged);
      notifyListeners();
      return merged;
    }

    lastAppendedDelta = trimmed;
    final DateTime now = receivedAt ?? DateTime.now();
    final TexthookerLineEntry entry = TexthookerLineEntry(
      id: '${now.microsecondsSinceEpoch}-${_nextId++}',
      text: trimmed,
      rubySpans: parsed.spans,
      source: source,
      sourceLabel: sourceLabel,
      sourceSequence: sourceSequence,
      hookTimestampMs: hookTimestampMs,
      eventOwnedVoice: eventOwnedVoice,
      textThreadKey: textThreadKey,
      textThreadLabel: textThreadLabel,
      textHookCode: textHookCode,
      nativeTextThreadId: nativeTextThreadId,
      receivedAt: now,
      audioStatus: audioStatus,
    );
    _entries.add(entry);
    if (_entries.length > maxLines) {
      _entries.removeRange(0, _entries.length - maxLines);
    }
    notifyListeners();
    return entry;
  }

  // Folding preserves a display row, not ownership of another native event's
  // resource. Legacy unmarked progressive audio retains its existing policy.
  static bool _canInheritAudio(
    TexthookerLineEntry donor,
    int? seq,
    bool eventOnly,
  ) {
    final int? audioSeq = donor.audioResourceId == null
        ? null
        : parseGalVoiceResourceName(donor.audioResourceId!)?.textEventId;
    if (audioSeq != null) return audioSeq == seq;
    return !eventOnly || donor.sourceSequence == seq;
  }

  bool updateLineAudio(
    String id, {
    required TexthookerLineAudioStatus status,
    String? backend,
    String? resourceId,
    int? durationMs,
    String? fallbackReason,
    bool clearResourceId = false,
  }) {
    final int index = _entries.indexWhere((entry) => entry.id == id);
    if (index < 0) return false;
    _entries[index] = _entries[index].copyWith(
      audioStatus: status,
      audioBackend: backend,
      audioResourceId: resourceId,
      audioDurationMs: durationMs,
      clearAudioDuration:
          durationMs == null &&
          resourceId != null &&
          resourceId != _entries[index].audioResourceId,
      fallbackReason: fallbackReason,
      clearAudioResourceId: clearResourceId,
      clearFallbackReason: fallbackReason == null,
    );
    notifyListeners();
    return true;
  }

  /// 把 [id] 行标记为已制卡，[note] 是后端回传的笔记句柄（BUG-1799 的复核凭据，
  /// 无句柄的后端传 null）。制卡成功后由挖矿编排回写，供列表显示「已制卡」徽章。
  ///
  /// 幂等口径：已是 mined **且** 句柄没变化才跳过；已 mined 的行拿到了新的
  /// 句柄（覆写既有卡、或先前那次制卡没带回句柄）仍要写进去，否则这行永远复核不了。
  bool markLineMined(String id, {AnkiNoteHandle? note}) {
    final int index = _entries.indexWhere((entry) => entry.id == id);
    if (index < 0) return false;
    final TexthookerLineEntry entry = _entries[index];
    if (entry.mined && (note == null || entry.minedNote == note)) {
      return false;
    }
    _entries[index] = entry.copyWith(mined: true, minedNote: note);
    notifyListeners();
    return true;
  }

  /// BUG-1799：把 note 已被删除的行清回「未制卡」。[deletedNotes] 必须是
  /// **确认已从 Anki 删除**的 id 集合（见 `BaseAnkiRepository.findDeletedNotes`
  /// 的口径：查不到 / 不可达一律给空集，绝不当成已删除）。
  ///
  /// 只碰 [TexthookerLineEntry.minedNote] 落在集合里的行；没有句柄的行
  /// （拿不到 id 的后端）保持原样点亮 —— 没有身份就没有复核依据。
  /// 返回被清掉的行数；一行都没动时不发通知。
  int clearMinedForNotes(Set<AnkiNoteHandle> deletedNotes) {
    if (deletedNotes.isEmpty) return 0;
    int cleared = 0;
    for (int i = 0; i < _entries.length; i++) {
      final TexthookerLineEntry entry = _entries[i];
      final AnkiNoteHandle? note = entry.minedNote;
      if (!entry.mined || note == null) continue;
      if (!deletedNotes.contains(note)) continue;
      _entries[i] = entry.copyWith(mined: false, clearMinedNote: true);
      cleared++;
    }
    if (cleared > 0) notifyListeners();
    return cleared;
  }

  /// BUG-1799：当前所有「已制卡且带句柄」的行的句柄集合，供页面拿去
  /// 向 Anki 批量复核。没有句柄的行不参与（复核不了）。
  Set<AnkiNoteHandle> get minedNotes => _entries
      .where((TexthookerLineEntry e) => e.mined && e.minedNote != null)
      .map((TexthookerLineEntry e) => e.minedNote!)
      .toSet();

  /// 设置 [id] 行的收藏态（会话内存态，不落 DB）。状态无变化时不通知。
  bool setLineFavorite(String id, bool favorited) {
    final int index = _entries.indexWhere((entry) => entry.id == id);
    if (index < 0 || _entries[index].favorited == favorited) return false;
    _entries[index] = _entries[index].copyWith(favorited: favorited);
    notifyListeners();
    return true;
  }

  /// 翻转 [id] 行的收藏态，返回翻转后的新状态（行不存在返回 false）。
  bool toggleLineFavorite(String id) {
    final int index = _entries.indexWhere((entry) => entry.id == id);
    if (index < 0) return false;
    final bool next = !_entries[index].favorited;
    _entries[index] = _entries[index].copyWith(favorited: next);
    notifyListeners();
    return next;
  }

  void clear() {
    if (_entries.isEmpty &&
        _discoveredTextThreads.isEmpty &&
        _threadPreviews.isEmpty) {
      return;
    }
    _entries.clear();
    _discoveredTextThreads.clear();
    // 预览必须一并清：它是**会话级**快照，thread id 含 processId，跨会话残留会让上一局
    // 的预览挂在这一局的空线程上，用户照着选到一条死线程。
    _threadPreviews.clear();
    notifyListeners();
  }
}

/// 实时台词筛选的唯一 predicate：枚举驱动、无特殊分支。页面/服务共用，
/// 保证「有音频 / 已制卡 / 已收藏」的判据单一真相源。
bool lineMatchesFilter(
  TexthookerLineEntry entry,
  TexthookerLineFilter filter,
) => switch (filter) {
  TexthookerLineFilter.all => true,
  TexthookerLineFilter.withAudio => entry.hasAudio,
  TexthookerLineFilter.mined => entry.mined,
  TexthookerLineFilter.favorited => entry.favorited,
};

/// 「全部文本线程」的展示投影：折叠同一渲染瞬间被不同 Luna 线程各回传一次的同文行。
///
/// 原始 buffer 不删，线程选择、逐行音频和稳定 id 仍消费完整数据；这里只处理 UI 投影。
/// 仅当来源都是 engine hook、线程不同、文本相同，且 hook/接收时间都紧邻时才视为并行
/// 双写。同线程稍后重说同一句、外部来源重复、缺时间戳的行一律保留。
List<TexthookerLineEntry> collapseParallelTextThreadDuplicates(
  Iterable<TexthookerLineEntry> entries, {
  Duration hookWindow = const Duration(milliseconds: 100),
  Duration receiveWindow = const Duration(milliseconds: 500),
}) {
  final List<TexthookerLineEntry> result = <TexthookerLineEntry>[];
  for (final TexthookerLineEntry entry in entries) {
    if (result.isEmpty) {
      result.add(entry);
      continue;
    }
    final TexthookerLineEntry previous = result.last;
    final int? previousHookAt = previous.hookTimestampMs;
    final int? currentHookAt = entry.hookTimestampMs;
    final String? previousThread = previous.textThreadKey;
    final String? currentThread = entry.textThreadKey;
    final bool parallelDuplicate =
        previous.source == TexthookerLineSource.engineHook &&
        entry.source == TexthookerLineSource.engineHook &&
        previousThread != null &&
        currentThread != null &&
        previousThread != currentThread &&
        previous.text == entry.text &&
        previousHookAt != null &&
        currentHookAt != null &&
        (currentHookAt - previousHookAt).abs() <= hookWindow.inMilliseconds &&
        entry.receivedAt.difference(previous.receivedAt).abs() <= receiveWindow;
    if (!parallelDuplicate) {
      result.add(entry);
      continue;
    }
    // 两份里若只有一份已经配到音频，展示那份，避免折叠后把播放/制卡能力藏掉。
    if (!previous.hasAudio && entry.hasAudio) {
      result[result.length - 1] = entry;
    }
  }
  return List<TexthookerLineEntry>.unmodifiable(result);
}
