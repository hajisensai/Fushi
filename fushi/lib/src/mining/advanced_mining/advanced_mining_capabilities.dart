import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;

/// 「高级制卡」对话框（查词弹窗里「+」旁边的按钮）的**能力契约**。
///
/// 对话框本身是纯 UI：它只认这里定义的分区。每个分区为 null = 这个页面没有这项能力，
/// 对话框整块不渲染（纯查词页只有卡组；漫画没有句子音频；视频没有裁切……）。
///
/// 职责切分：
/// * 打开对话框、把查词弹窗停到屏外、确认后回点弹窗的「+」（`mineEntryByIndex`，带上
///   [MiningRequestOverrides]）——`BaseSourcePage` / `DictionaryPageMixin` 的开窗函数。
/// * 卡组分区 [AdvancedMiningDeckSection]——开窗函数按 Anki 设置统一组装，页面不管。
/// * 句子 / 音频 / 图片分区 [AdvancedMiningSections]——各页面覆写
///   `buildAdvancedMiningSections` 提供。
/// * 用户的选择编码成 [MiningRequestOverrides] 并进本次制卡的 fields map，由各页面的
///   制卡路径在**同步前缀**里读出来（不挂页面状态，见该类注释）。

/// 对话框确认：把本次覆盖项交给开窗函数去回点弹窗「+」。返回是否真的点到了
/// 那颗按钮（BUG-2627：没点到要如实提示，不静默关窗）。
///
/// [wordAudioUrl]：本次单词音频的选择（[AdvancedMiningWordAudioSection]）。null = 没改，
/// 按一键「+」自己取；空串 = 不要单词音频；否则是弹窗可播 URL（远端 `http(s)`、
/// 本地 `data:`），由查词弹窗层在交宿主前改写进制卡 fields 的 `audio`。它不进
/// [MiningRequestOverrides]：那是要上互联 / 扩展 wire 的契约，而单词音频本来就随
/// fields 的 `audio` 走，没有第二条通道。
typedef AdvancedMiningConfirm =
    Future<bool> Function(
      MiningRequestOverrides overrides, {
      String? wordAudioUrl,
    });

/// 卡组分区。
class AdvancedMiningDeckSection {
  const AdvancedMiningDeckSection({
    required this.decks,
    required this.defaultDeckName,
    this.setDefaultDeck,
  });

  /// 可选卡组名（Anki 设置里已拉取的 `availableDecks`，按名字排序）。空列表 = 还没连过
  /// Anki，对话框只显示默认卡组名、不给下拉。
  final List<String> decks;

  /// 设置里当前的卡组（一键「+」会写进的那个）；null = 尚未选择。
  final String? defaultDeckName;

  /// 「同时设为默认卡组」：持久化到 Anki 设置（走 `AnkiViewModel.selectDeck`）。null =
  /// 该表面不允许改默认（不渲染复选框）。
  final Future<void> Function(String deckName)? setDefaultDeck;
}

/// 卡片字段分区里的一个字段：Anki 字段名 + 它在字段映射里的占位符模板。
class AdvancedMiningField {
  const AdvancedMiningField({
    required this.name,
    required this.template,
    this.generatedAtMining = false,
  });

  /// Anki 字段名（字段映射的键，也是 [MiningRequestOverrides.fieldValues] 的键）。
  final String name;

  /// 一键制卡会写进它的模板（`{glossary-first}` 等），留空时照它自动生成。
  final String template;

  /// 模板里有落卡时才生成的占位符（媒体 / 出处 / 时间窗，见
  /// `AnkiNoteComposer.isLateBoundTemplate`）：对话框里只读，不给手改——手改会把
  /// 它们冻结成预览时的空值。
  final bool generatedAtMining;
}

/// 取「这张卡此刻会自动生成的字段值」（字段名 → 值）。[sentence] 是对话框句子分区
/// 合成的句子（与宿主落卡时 `MiningSentenceDraft.composeText` 同口径）；没有句子分区时
/// 为 null，宿主用自己的当前句。返回 null = 生成失败（对话框退回空输入框 + 提示）。
typedef AdvancedMiningFieldPreview =
    Future<Map<String, String>?> Function(String? sentence);

/// 卡片字段分区（反馈 -K86qlwBg6）：对话框里可手改当前笔记类型映射的字段，改了的
/// 字段经 [MiningRequestOverrides.fieldValues] 只替换这一张卡的对应字段。
class AdvancedMiningFieldsSection {
  const AdvancedMiningFieldsSection({
    required this.fields,
    required this.visibleFields,
    this.setVisibleFields,
    this.loadPreview,
  });

  /// 字段映射里的全部字段（映射顺序）。空 = 还没配置字段映射，分区不渲染。
  final List<AdvancedMiningField> fields;

  /// 用户选了在对话框里显示（可编辑）的字段名。
  final Set<String> visibleFields;

  /// 记住「显示哪些字段」；null = 该表面不持久化（只对这次对话框生效）。
  final Future<void> Function(Set<String> names)? setVisibleFields;

  /// 字段预填：与落卡同一条管线渲染出的值（`AnkiNoteComposer.previewMinedFields`）。
  /// null = 这个表面给不出预览，输入框一律从空开始。
  final AdvancedMiningFieldPreview? loadPreview;
}

/// 单词音频的一个候选：某个启用音频源解析出的一条（远端列表型源会展开成多个变体）。
/// 与查词弹窗 ♪「选择音频源」菜单同一份数据（`listWordAudioSources` 桥）。
class AdvancedMiningWordAudioChoice {
  const AdvancedMiningWordAudioChoice({
    required this.name,
    required this.variant,
    required this.url,
    this.sourceIndex = -1,
    this.variantIndex = 0,
    this.refreshAtConfirm = false,
  });

  /// 源的显示名（用户起的名字 / host / 「TTS 兜底」）；别的设备给的结果可能为空。
  final String name;

  /// 同一源下的变体（说话人等）；没有时为空。
  final String variant;

  /// 弹窗可直接播放的 URL（远端 `http(s)`、本地文件转成的 `data:`）。
  final String url;

  /// 源在音频源配置里的下标；不对应任何已配置源（TTS 兜底、别的设备给的默认一条）
  /// 时为 -1。显示名不能当身份：没起名、同 host 的两个模板源显示名一模一样。
  final int sourceIndex;

  /// 同一源里同名变体的第几条（[WordAudioChoiceRef.variantIndex]）。
  final int variantIndex;

  /// URL 带短时令牌（互联源），确认时要重新解析它那一个源再制卡（popup.js TODO-766）。
  final bool refreshAtConfirm;

  /// 这一条的身份：确认时重新解析后、以及认出弹窗里选过的那条都按它比。
  WordAudioChoiceRef get choiceRef => WordAudioChoiceRef(
    sourceIndex: sourceIndex,
    variant: variant,
    variantIndex: variantIndex,
  );
}

/// 单词音频分区：所有制卡表面都有（与卡组分区一样由开窗函数统一组装）。
///
/// 弹窗里没选过发音时，第一项就是一键「+」会用的那条（[listChoices] 与弹窗默认解析
/// 共用同一个解析器），「选第一项」等价于不改；选过（[initialChoice]）时打开即选中那条。
class AdvancedMiningWordAudioSection {
  const AdvancedMiningWordAudioSection({
    required this.listChoices,
    required this.preview,
    required this.stopPreview,
    this.refreshSource,
    this.initialChoice,
  });

  /// 用户在弹窗「选择音频源」里为这个词选过的那条（反馈 JIzK04ifXB）；没选过为 null。
  final WordAudioChoiceRef? initialChoice;

  /// 当前词每个启用音频源各自解析出的候选（按音频源配置顺序）。空 = 这个词没有发音。
  final Future<List<AdvancedMiningWordAudioChoice>> Function() listChoices;

  /// 只重新解析第 sourceIndex 个源的候选（确认时刷新带令牌的那一条用）；null =
  /// 这个表面不能刷新，一律用打开时的 URL。
  final Future<List<AdvancedMiningWordAudioChoice>> Function(int sourceIndex)?
  refreshSource;

  /// 试听一条候选；返回是否真的开始播放。
  final Future<bool> Function(String url) preview;

  final Future<void> Function() stopPreview;
}

/// 句子分区：沿用原「调整上下文」对话框的宿主回调（语义不变，见 [MiningSentenceDraft]）。
class AdvancedMiningSentenceSection {
  const AdvancedMiningSentenceSection({
    required this.fetchPreview,
    required this.setContext,
    this.editSentence,
    this.removeSentence,
    this.draft,
    this.setLocked,
  });

  /// 上面这些回调改的那份草稿。窗口里的调整只归这一次提交：提交后窗口先走时，
  /// [AdvancedMiningSubmission] 把草稿换回开窗前的样子。null = 草稿在别的设备上。
  final MiningSentenceDraft? draft;

  /// `{prev:[str], current:str, currentOffset:int?, next:[str], prevRemoved:[bool],
  /// nextRemoved:[bool], prevOriginal:[str], nextOriginal:[str], total:int}`
  /// （[buildSentenceContextPreview]）。`prev`/`next` 为生效文本（清空文字 = `''`，
  /// 音频保留），`prevOriginal`/`nextOriginal` 逐位给原句；旧宿主可能不给后两者。
  final Future<Map<String, Object?>> Function() fetchPreview;

  /// 锁定 / 解锁当前上下文（[MiningSentenceDraft.lock]，拍板台 gclRWg-hGa）：锁定后后面查的
  /// 词都用这一段。null = 这个表面没有。锁没锁由预览的 `locked` 给出；预览里没有这个键的
  /// 宿主（旧版电脑端）不支持，对话框不画开关。
  final Future<void> Function(bool locked)? setLocked;

  /// 整体设置「上 prev 句 / 下 next 句」，返回上下文句总数。
  final Future<int> Function(int prev, int next) setContext;

  final Future<void> Function(SentenceContextSlot slot, int index, String text)?
  editSentence;

  final Future<void> Function(
    SentenceContextSlot slot,
    int index,
    bool removed,
  )?
  removeSentence;
}

/// 写进卡片的句子音频区间（宿主时间轴毫秒，已含首尾留白、A/V 偏移与本次起止偏移）。
class AdvancedMiningAudioWindow {
  const AdvancedMiningAudioWindow({required this.startMs, required this.endMs});

  final int startMs;
  final int endMs;

  int get durationMs => endMs - startMs;
}

/// 高级制卡句子音频起止微调可选的步长（毫秒），反馈 3_VB7kAeHj：原先只有固定
/// 0.25 s，对不准短促的句首 / 句尾。
const List<int> kAdvancedMiningAudioNudgeStepsMs = <int>[
  50,
  100,
  250,
  500,
  1000,
];

/// 默认步长（原有固定值，老用户行为不变）。
const int kAdvancedMiningAudioNudgeStepDefaultMs = 250;

/// 把存储值规整到 [kAdvancedMiningAudioNudgeStepsMs] 之一；未知值回退默认。
int normalizeAdvancedMiningAudioNudgeStepMs(int? ms) =>
    ms != null && kAdvancedMiningAudioNudgeStepsMs.contains(ms)
    ? ms
    : kAdvancedMiningAudioNudgeStepDefaultMs;

/// 句子音频区间的最短时长（毫秒）：拖动 / 微调起止都不能把区间压到比这更短，更不能
/// 让起点越过终点（反馈 66LR2RsYcl：端点可拖之后，一把拖过头就会倒挂）。
const int kAdvancedMiningAudioMinDurationMs = 100;

/// 拖动端点时的基础吸附粒度（毫秒）：像素换算出来的时刻取整到这一格，标签不抖。
const int kAdvancedMiningAudioDragSnapMs = 10;

/// 起止微调 / 逐帧挪动按住修饰键时的步长档位（反馈 66LR2RsYcl 维护者留言：「支持
/// shift/ctrl 之类的调整步长」）。所有同类控件（音频起止按钮、区间条方向键与拖动、
/// 首尾帧 / 静态帧逐帧按钮）都按这一处的规则换算，不各算各的。
enum AdvancedMiningStepScale {
  /// 无修饰键：当前选中的步长。
  normal,

  /// Shift：粗调——步长 ×[kAdvancedMiningCoarseStepFactor]；拖动时吸附到当前步长的整数倍。
  coarse,

  /// Ctrl / ⌘：细调——步长 ÷[kAdvancedMiningFineStepDivisor]；拖动时位移按同一比例减速。
  fine,
}

/// 粗调倍数。
const int kAdvancedMiningCoarseStepFactor = 10;

/// 细调除数。
const int kAdvancedMiningFineStepDivisor = 5;

/// 由当前按住的修饰键得出档位。Shift 与 Ctrl 同时按住时以细调为准（更保守）。
AdvancedMiningStepScale advancedMiningStepScaleFor({
  required bool shift,
  required bool control,
}) {
  if (control) return AdvancedMiningStepScale.fine;
  if (shift) return AdvancedMiningStepScale.coarse;
  return AdvancedMiningStepScale.normal;
}

/// 按档位换算一步的毫秒数。[minMs] 是这类控件的最小可分辨步长（音频为
/// [kAdvancedMiningAudioDragSnapMs]，逐帧为一帧的时长），细调不会低于它。
int scaleAdvancedMiningStepMs(
  int baseMs,
  AdvancedMiningStepScale scale, {
  required int minMs,
}) => switch (scale) {
  AdvancedMiningStepScale.normal => baseMs,
  AdvancedMiningStepScale.coarse => baseMs * kAdvancedMiningCoarseStepFactor,
  AdvancedMiningStepScale.fine => math.max(
    minMs,
    (baseMs / kAdvancedMiningFineStepDivisor).round(),
  ),
};

/// 句子音频分区。所有回调都收**本次的起止偏移**（对话框持有，确认时并进覆盖项），
/// 宿主据此算出与写卡完全一致的区间——试听与写卡同源（BUG-2196 ②）。
class AdvancedMiningAudioSection {
  const AdvancedMiningAudioSection({
    required this.describe,
    required this.preview,
    required this.stopPreview,
    this.nudgeStepMs = kAdvancedMiningAudioNudgeStepDefaultMs,
    this.onNudgeStepChanged,
    this.sources,
    this.originNote,
  }) : adjustable = true;

  /// 只能选「要 / 不要」的句子音频（网页视频：画面与声音归站点，制卡时才去流里裁或重放
  /// 录制，对话框里试听不了、也看不到起止）。
  const AdvancedMiningAudioSection.keepOrOmit()
    : adjustable = false,
      describe = _noWindow,
      preview = _noPreview,
      stopPreview = _noStop,
      nudgeStepMs = kAdvancedMiningAudioNudgeStepDefaultMs,
      onNudgeStepChanged = null,
      sources = null,
      originNote = null;

  static Future<AdvancedMiningAudioWindow?> _noWindow(int _, int _) async =>
      null;
  static Future<RangePlayback?> _noPreview(int _, int _) async => null;
  static Future<void> _noStop() async {}

  /// 能不能试听与微调起止；false 时对话框只画「跟随句子 / 不要」。
  final bool adjustable;

  /// 当前会写进卡片的区间；null = 这句没有可用音频（对话框显示「无音频」，不给微调）。
  /// 每次加减句子、改偏移后对话框都会重新调用。
  final Future<AdvancedMiningAudioWindow?> Function(
    int startDeltaMs,
    int endDeltaMs,
  )
  describe;

  /// 试听那段区间。返回 null = 没有可试听的音频；否则返回这次区间播放的句柄，它在
  /// 这段**播完或被打断**时完成——对话框的「正在试听」只跟它走（FDN66-xurt：曾只在
  /// 起播失败 / 显式停止时复位，播完后按钮停在「停止」，下一次点击只是去停）。
  ///
  /// 宿主可以起播后立即返回，也可以等播完才返回（有声书片段播放器即如此）；两种对话框
  /// 都按句柄收尾。
  final Future<RangePlayback?> Function(int startDeltaMs, int endDeltaMs)
  preview;

  final Future<void> Function() stopPreview;

  /// 起止微调的初始步长（宿主传用户上次选的值，见
  /// [kAdvancedMiningAudioNudgeStepsMs]）。
  final int nudgeStepMs;

  /// 用户在对话框里换了步长：宿主据此记住，下次打开沿用。null = 不记。
  final void Function(int stepMs)? onNudgeStepChanged;

  /// 句子音频来源的临时切换（视频，反馈 pNF2ZL7Kfc）；null = 这个页面不给选。
  final AdvancedMiningAudioSources? sources;

  /// 区间不是字幕给的、是猜出来的时，告诉用户怎么来的那一行小字（拍板台 lmJyeqpCaO：
  /// 无字幕轨视频按人声检测 / 固定窗口截取）。null = 区间来自字幕，不显示。
  final String? originNote;
}

/// 句子音频来源的可选项（只对这一张卡生效，不改设置）。
class AdvancedMiningAudioSources {
  const AdvancedMiningAudioSources({
    required this.choices,
    required this.defaultPick,
  });

  /// 对话框里列出的来源（顺序即显示顺序），总包含 [defaultPick]。
  final List<SentenceAudioSourcePick> choices;

  /// 设置里的来源（一键「+」的行为）。
  final SentenceAudioSourcePick defaultPick;
}

/// 视频图片分区。
class AdvancedMiningVideoImageSection {
  const AdvancedMiningVideoImageSection({
    required this.modes,
    required this.defaultMode,
    this.frameAt,
    this.frameStepMs = 42,
    this.lookupFrameMs,
    this.subtitleStartMs,
  }) : framesKnown = true;

  /// 只能选图片方式、看不到也挪不了具体哪一帧（网页视频，理由同
  /// [AdvancedMiningAudioSection.keepOrOmit]）。
  const AdvancedMiningVideoImageSection.modesOnly({
    required this.modes,
    required this.defaultMode,
  }) : framesKnown = false,
       frameAt = null,
       frameStepMs = 42,
       lookupFrameMs = null,
       subtitleStartMs = null;

  /// 静态方式的基准时刻由宿主给出（[lookupFrameMs] / [subtitleStartMs]）；为 null 的静态
  /// 方式就不可选。false = 宿主制卡时自己定帧，[modes] 里的都可选。
  final bool framesKnown;

  /// 这个来源可选的图片方式（模板不支持视频片段时不含 [VideoMiningImageMode.videoClip]）。
  /// 对话框另外总会给一个「不要」。
  final List<VideoMiningImageMode> modes;

  /// 设置里的图片方式（一键「+」的行为）。
  final VideoMiningImageMode defaultMode;

  /// 取某个时刻（播放器轴毫秒）的缩略图字节（JPEG/PNG）；null 回调 = 这个来源取不到
  /// 帧（远端流且缓存不可用），对话框只显示时间戳，偏移照样能调；回调返回 null =
  /// 这一帧没取到。
  final Future<Uint8List?> Function(int atMs)? frameAt;

  /// 逐帧挪动的步长（毫秒，来自 mpv `container-fps`，取不到按 24fps）。
  final int frameStepMs;

  /// 「查词时画面」那一帧的时刻（播放器轴毫秒，查词瞬间记下）；null = 不可用。
  /// 宿主在对话框打开时就已经把这一帧截下锁住，试听挪动播放头不影响它。
  final int? lookupFrameMs;

  /// 「字幕开头」那一帧的时刻（播放器轴毫秒，未留白的句首）；null = 不可用。
  final int? subtitleStartMs;
}

/// 漫画裁切的预选建议（相对原页图的 0..1 归一化坐标）。
class MangaCropSuggestions {
  const MangaCropSuggestions({
    required this.pageSize,
    this.panels = const <Rect>[],
    this.containingPanel,
    this.textRect,
    this.textAreaRect,
  });

  /// 原页图像素尺寸（`bakeOrientation` 之后）。
  final Size pageSize;

  /// 检测到的全部分镜（阅读顺序）；分镜模型不可用 / 条漫时为空。
  final List<Rect> panels;

  /// 这句话所在的分镜；没有分镜时 null。
  final Rect? containingPanel;

  /// 这句话的 OCR 文本块并集；拿不到 OCR 位置时 null。
  final Rect? textRect;

  /// 文本块外扩后的建议框（模型不可用时的预选）；null = 退回整页。
  final Rect? textAreaRect;
}

/// 裁切分区框的是哪种图：漫画原页图，还是截屏识字 / 拍照查词点字用的那张截图。
enum AdvancedMiningCropSource {
  /// 漫画原页图：有分镜检测（所在分镜、Tab 切分镜、未下载模型提示）。
  mangaPage,

  /// 截屏识字 / 拍照查词的截图（反馈 mOe5HjBtuG）：没有分镜，「整页」叫「整张截图」。
  screenshot,
}

/// 漫画图片分区（截屏识字的截图也走这一块，见 [source]）。
class AdvancedMiningMangaImageSection {
  const AdvancedMiningMangaImageSection({
    required this.pageIndex,
    required this.loadPage,
    required this.loadSuggestions,
    required this.panelModelAvailable,
    this.downloadPanelModel,
    this.panelModelSizeBytes,
    this.source = AdvancedMiningCropSource.mangaPage,
  });

  /// 被裁的那一页（查词命中的那一页）。预选建议可能算不出来，框仍要知道落在哪一页。
  final int pageIndex;

  /// 框的是哪种图；[AdvancedMiningCropSource.screenshot] 时不提分镜。
  final AdvancedMiningCropSource source;

  /// 有没有分镜这回事（截图没有：不显示「未下载分镜模型」、图例与提示不提分镜）。
  bool get hasPanels => source == AdvancedMiningCropSource.mangaPage;

  /// 原页图字节（不是屏幕渲染）。
  final Future<Uint8List?> Function() loadPage;

  /// 预选建议（分镜检测可能要几百毫秒，所以是异步的）。
  final Future<MangaCropSuggestions?> Function() loadSuggestions;

  /// 分镜模型是否已下载可用（与「分镜导航」开关无关）。
  final bool panelModelAvailable;

  /// 下载分镜模型；返回已收字节流，结束 = 下载完成。null = 不提供下载入口。
  final Stream<int> Function()? downloadPanelModel;

  /// 模型大小（给「下载（9.8 MB）」文案用）。
  final int? panelModelSizeBytes;
}

/// 静态截图分区（galgame texthooker：这句台词对应的窗口截图）。
///
/// 只给预览与「打码」：宿主在对话框打开时冻结一帧，[loadImage] 交出的就是确认后进卡
/// 的那一张（预览与出卡同源）。
class AdvancedMiningStillImageSection {
  const AdvancedMiningStillImageSection({
    required this.loadImage,
    this.mosaicForcesStill = false,
    this.historicalLine = false,
  });

  /// 冻结的那一帧截图（PNG / JPEG 字节）；null = 抓不到（对话框如实显示「截图不可用」，
  /// 不给打码）。
  final Future<Uint8List?> Function() loadImage;

  /// 一键「+」出的是动图 / 视频片段：打了码就改出静图，对话框据此提示用户。
  final bool mosaicForcesStill;

  /// 制卡的是历史台词（不是最新一行）：截图只能是打开对话框那一刻的窗口画面，不是
  /// 那句台词当时的画面——对话框如实提示（与协调器的 staleScene 同一判据）。
  final bool historicalLine;
}

/// 页面提供的句子 / 音频 / 图片分区（卡组由开窗函数统一组装）。
class AdvancedMiningSections {
  const AdvancedMiningSections({
    this.sentence,
    this.audio,
    this.videoImage,
    this.mangaImage,
    this.stillImage,
    this.onClosed,
    this.onSidePanelChanged,
  });

  static const AdvancedMiningSections none = AdvancedMiningSections();

  final AdvancedMiningSentenceSection? sentence;
  final AdvancedMiningAudioSection? audio;
  final AdvancedMiningVideoImageSection? videoImage;
  final AdvancedMiningMangaImageSection? mangaImage;
  final AdvancedMiningStillImageSection? stillImage;

  /// 对话框关闭（确认或取消）后调用：停试听、归还试听借走的播放头、释放缓存副本等。
  final Future<void> Function()? onClosed;

  /// 非 null = 这个页面自己的画面要在制卡时看得见（视频，拍板台 1svmxWOCYT-preview 方案 A）：
  /// 宽屏上对话框改成贴右的面板，打开时收到 true、关闭时收到 false，页面据此把画面让到左边（面板宽度
  /// `readerSideSheetWidth`）；窄屏仍是对话框 / 底部面板，不碰它。
  final void Function(bool open)? onSidePanelChanged;
}

/// 把表面级句子分区 [surface] 并进页面级分区 [page]（拍板台 rf--UcsGta）：页面自己
/// 给了句子分区时以页面为准，[surface] 为 null 时原样返回。
AdvancedMiningSections withSurfaceSentenceSection(
  AdvancedMiningSections page,
  AdvancedMiningSentenceSection? surface,
) {
  if (surface == null || page.sentence != null) return page;
  return AdvancedMiningSections(
    sentence: surface,
    audio: page.audio,
    videoImage: page.videoImage,
    mangaImage: page.mangaImage,
    stillImage: page.stillImage,
    onClosed: page.onClosed,
    onSidePanelChanged: page.onSidePanelChanged,
  );
}

/// 一次开窗独占。窗口可以先走，宿主接管前仍由这次提交保留停靠的 WebView
/// 和媒体会话。没有显式交接的宿主沿用原来的安全释放时机。
class AdvancedMiningSubmission {
  AdvancedMiningSubmission(this.isCurrent, {this.capture});

  /// 宿主在按下「制卡」的那一刻同步冻结自己的制卡输入（句子、上下文、区间……）。弹窗把
  /// 内容送回来之前隔着查重与取音，其间窗口已经可以关掉：锁定、解锁、换词都会改宿主状态，
  /// 所以这一笔只认 [inputs]，不回读。null = 宿主没有随查词变化的输入。
  final Object? Function(MiningRequestOverrides overrides)? capture;
  Object? _inputs;
  Object? get inputs => _inputs;

  final bool Function() isCurrent;
  final Completer<void> _captured = Completer<void>();
  // 另一个入口可在交接完毕后立即使用同一个 WebView / 播放器，无须等写卡。
  Future<void> get readyForNextDialog => _captured.future;

  Completer<void>? _dialog;

  /// 「高级制卡」窗口已经关掉、它借走的东西也还清了。没有窗口（一键「+」）为 null。
  /// 弹窗与播放跟在它后面收：先关底下的弹窗、先续播，窗口就孤零零地留在上面。
  Future<void>? get dialogClosed => _dialog?.future;

  void dialogOpened() => _dialog ??= Completer<void>();

  void dialogFinished() {
    final Completer<void>? dialog = _dialog;
    if (dialog != null && !dialog.isCompleted) dialog.complete();
  }

  bool _submitted = false;
  bool _reserved = false;
  bool _detached = false;
  bool get detached => _detached;

  bool _settled = false;
  MiningSentenceDraft? _draft;
  MiningDraftSnapshot? _draftBefore;
  MiningDraftSnapshot? _draftSubmitted;
  int? _isolatedRevision;

  /// 开窗时记下 [draft] 的原样（见 [releaseAfterDismissal]）。
  void holdDraft(MiningSentenceDraft? draft) {
    _draft = draft;
    _draftBefore = draft?.snapshot();
  }

  /// 这一笔有了结局（[landed] = 卡已写进去或已交给后台队列）。没成时把窗口里的句子
  /// 调整还给草稿，重开就能接着制——除非这期间查了别的词、又开了窗或动过草稿。
  void settled({required bool landed}) {
    if (_settled) return;
    _settled = true;
    final MiningSentenceDraft? draft = _draft;
    final MiningDraftSnapshot? submitted = _draftSubmitted;
    if (landed ||
        draft == null ||
        submitted == null ||
        draft.revision != _isolatedRevision ||
        !isCurrent()) {
      return;
    }
    draft.restore(submitted);
  }

  void begin(MiningRequestOverrides overrides) {
    _submitted = true;
    _inputs = capture?.call(overrides);
  }

  /// 例如视频需要先等字幕检测和历史日期，再接管锁帧与缓存副本。
  /// 自动关窗的信号可能更早到，不能据此销毁会话。
  void reserveMedia() => _reserved = true;

  void roundTripEnded() {
    if (!_reserved) captured();
  }

  void captured() {
    if (!_captured.isCompleted) _captured.complete();
  }

  Future<void> releaseAfterDismissal() async {
    if (!_submitted) {
      captured();
      return;
    }
    _detached = true;
    await _captured.future;
    // 宿主已经读完这一笔要的句子。卡还在写时草稿不能继续留着它的前后文与手改：
    // 同一个弹窗里的下一张会把它们一起带走。上下文锁着时留给后面的词，只记下解锁时清。
    final MiningSentenceDraft? draft = _draft;
    if (_settled || draft == null || !isCurrent()) return;
    _draftSubmitted = draft.snapshot();
    draft.isLocked ? draft.clear() : draft.restore(_draftBefore!);
    _isolatedRevision = draft.revision;
  }
}

/// 对话框收到的全部输入。
class AdvancedMiningCapabilities {
  const AdvancedMiningCapabilities({
    required this.matched,
    this.deck,
    this.wordAudio,
    required this.sections,
    required this.onConfirm,
    this.handoff,
    this.expression,
    this.fields,
    this.layout,
    this.setLayout,
    this.preset,
  });

  /// 从哪颗制卡按钮进来的：绑了制卡方案的按钮（反馈 riEwJuzcZl）给出那套方案的覆盖项，对话框
  /// 以它为默认值，确认时没改的项原样带回；null = 一键「+」（全按设置）。
  final MiningRequestOverrides? preset;

  /// 用户记住的分区布局（反馈 aZ99bm9R6K：栏位 / 顺序 / 显隐）；null = 默认布局。
  final AdvancedMiningLayout? layout;

  /// 记住布局；null = 该表面不持久化（布局只对这次对话框生效）。
  final Future<void> Function(AdvancedMiningLayout layout)? setLayout;

  /// 卡片字段分区；null = 这个表面不能改字段（例如远端制卡：映射在另一台机器上）。
  final AdvancedMiningFieldsSection? fields;

  /// 查到的词在句中的表现形（当前句高亮用）。
  final String matched;

  /// 词条原形（标题行用）；null 时用 [matched]。
  final String? expression;

  /// null = 这个表面不能选卡组（例如手机遥控电脑制卡：卡组由电脑决定）。
  final AdvancedMiningDeckSection? deck;

  /// null = 这个表面选不了单词音频（拿不到候选列表）。
  final AdvancedMiningWordAudioSection? wordAudio;
  final AdvancedMiningSections sections;
  final AdvancedMiningConfirm onConfirm;
  final AdvancedMiningSubmission? handoff;
}
