import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show TextEditingController, TextEditingValue, TextSelection;
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;
import 'package:fushi_engine/model_assets/model_asset_manager.dart'
    show ModelAssetCancelled;

/// 漫画卡图的取景方式。
enum MangaCropChoice { wholePage, panel, textArea, custom, none }

/// [AdvancedMiningController.downloadPanelModel] 的结局。
enum PanelModelDownloadOutcome {
  /// 装好了。
  installed,

  /// 被取消（本页或别处取消了这次安装）：不当失败提示。
  cancelled,

  /// 没有发起：这一页没有下载入口，或这一页的下载已在进行（进度照旧由那次显示）。
  /// 不是失败，不提示。
  notStarted,

  /// 下载失败。
  failed,
}

/// 整页（不裁）的归一化矩形。
const Rect kMangaWholePageRect = Rect.fromLTRB(0, 0, 1, 1);

/// 起点 / 终点按当前已知区间 [window] 可去的绝对时刻范围（毫秒）：起点不早于 0、
/// 区间不短于 [kAdvancedMiningAudioMinDurationMs]（起点永远不越过终点）；终点往后
/// 不设上限（媒体时长只有宿主知道，交给它夹）。
///
/// 区间本来就比最短时长还短（宿主夹到媒体两端）时只许往外放、不许再往里收：范围
/// 总是包含当前时刻，不会反把端点往回拽。
({int lo, int hi}) advancedMiningEdgeBoundsMs({
  required AdvancedMiningAudioWindow window,
  required bool start,
}) {
  if (start) {
    return (
      lo: math.min(0, window.startMs),
      hi: math.max(
        window.endMs - kAdvancedMiningAudioMinDurationMs,
        window.startMs,
      ),
    );
  }
  return (
    lo: math.min(
      window.startMs + kAdvancedMiningAudioMinDurationMs,
      window.endMs,
    ),
    // 只是「不设上限」：取一个远超任何媒体时长、又不会在加减里溢出的值。
    hi: math.max(window.endMs, 1 << 52),
  );
}

/// 端点往后 / 往前挪一步 [stepMs] 后**实际**会落到的绝对时刻（按
/// [advancedMiningEdgeBoundsMs] 夹过）：读屏的增减读数用它，边界处不念一个到不了的
/// 时刻。
({int increased, int decreased}) advancedMiningSteppedEdgeMs({
  required AdvancedMiningAudioWindow window,
  required bool start,
  required int stepMs,
}) {
  final int at = start ? window.startMs : window.endMs;
  final ({int lo, int hi}) bounds = advancedMiningEdgeBoundsMs(
    window: window,
    start: start,
  );
  return (
    increased: (at + stepMs).clamp(bounds.lo, bounds.hi),
    decreased: (at - stepMs).clamp(bounds.lo, bounds.hi),
  );
}

/// 「高级制卡」对话框的全部可变状态与宿主往返。
///
/// 为什么把状态从 widget 里抽出来：宽屏双栏、窄屏折叠行、手机全屏框选是三套布局，
/// 同一份选择要在它们之间共享（窄屏点开全屏框选页再「完成」回来，选中框必须还在）。
/// 放在某个 State 里就得层层回调；放进 [ChangeNotifier] 后各布局只管读 + 调方法。
///
/// 它也是**唯一**决定「确认时产出什么覆盖项」的地方（[buildOverrides]），UI 不自己拼。
class AdvancedMiningController extends ChangeNotifier {
  AdvancedMiningController(this.capabilities) {
    _initDefaults();
  }

  final AdvancedMiningCapabilities capabilities;

  AdvancedMiningSections get sections => capabilities.sections;
  AdvancedMiningDeckSection? get deckSection => capabilities.deck;
  AdvancedMiningWordAudioSection? get wordAudioSection =>
      capabilities.wordAudio;
  AdvancedMiningSentenceSection? get sentenceSection => sections.sentence;
  AdvancedMiningAudioSection? get audioSection => sections.audio;
  AdvancedMiningVideoImageSection? get videoSection => sections.videoImage;
  AdvancedMiningMangaImageSection? get mangaSection => sections.mangaImage;
  AdvancedMiningStillImageSection? get stillSection => sections.stillImage;

  /// 裁切分区框的是截屏识字的截图（没有分镜），见 [AdvancedMiningCropSource]。
  bool get cropsScreenshot =>
      mangaSection?.source == AdvancedMiningCropSource.screenshot;

  /// 卡片字段分区；没配字段映射（字段为空）时当作没有这项能力。
  AdvancedMiningFieldsSection? get fieldsSection {
    final AdvancedMiningFieldsSection? section = capabilities.fields;
    return section == null || section.fields.isEmpty ? null : section;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _editController?.dispose();
    for (final TextEditingController c in _fieldControllers.values) {
      c.dispose();
    }
    _downloadSub?.cancel();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 打开后拉一遍所有异步数据（句子预览 → 音频区间；漫画原图与建议框并行）。
  Future<void> load() async {
    // 有句子分区时预填跟着句子走（refreshSentences 末尾触发）；没有就现在取。
    if (sentenceSection == null) unawaited(refreshFieldPreview());
    await Future.wait(<Future<void>>[
      _loadSentenceThenAudio(),
      if (wordAudioSection != null) _loadWordAudio(),
      if (mangaSection != null) _loadManga(),
      if (stillSection != null) _loadStill(),
    ]);
  }

  Future<void> _loadSentenceThenAudio() async {
    if (sentenceSection != null) await refreshSentences(initial: true);
    await refreshAudioWindow();
  }

  // ───────────────────────────── 忙 / 编辑锁 ─────────────────────────────

  bool _busy = false;

  /// 正在与宿主往返（加减句、编辑落地、确认制卡）。
  bool get busy => _busy || _submitted;

  set busy(bool value) {
    if (_busy == value) return;
    _busy = value;
    _notify();
  }

  /// 外层控件（加减句 / 试听 / 取消 / 确认 / 关闭 / 各分区选项）是否禁用：正在跟宿主
  /// 通信，或有一句正在编辑——编辑到一半改句数，宿主会整体重解析上下文、改好的文本
  /// 要么丢要么贴错句（沿用旧「调整上下文」对话框的锁）。
  bool get locked => _busy || editing || _submitted;

  bool _submitted = false;
  bool get submitted => _submitted;

  /// 同步冻结控件值。异步阶段只持有本次请求的数据与宿主回调。
  Future<bool> submit() {
    if (locked) throw StateError('Advanced mining is locked');
    _submitted = true;
    _notify();
    final AdvancedMiningDeckSection? deck = deckSection;
    final String? name = deckName;
    final MiningRequestOverrides overrides = buildOverrides();
    capabilities.handoff?.begin(overrides);
    return _submit(
      capabilities.onConfirm,
      overrides,
      resolveWordAudioUrl(),
      setDeckAsDefault && name != deck?.defaultDeckName ? name : null,
      deck?.setDefaultDeck,
    );
  }

  static Future<bool> _submit(
    AdvancedMiningConfirm confirm,
    MiningRequestOverrides overrides,
    Future<String?> audio,
    String? name,
    Future<void> Function(String)? setDefault,
  ) async {
    final String? wordAudioUrl = await audio;
    if (name != null && setDefault != null) {
      try {
        await setDefault(name);
      } catch (e, stack) {
        // 本次选的卡组已经写进 overrides，持久化失败不影响这张卡。
        fushiDebugPrint('AdvancedMining.setDefaultDeck: $e\n$stack');
      }
    }
    return confirm(overrides, wordAudioUrl: wordAudioUrl);
  }

  // ───────────────────────────── 句子 ─────────────────────────────

  List<String> prev = const <String>[];
  List<String> next = const <String>[];

  /// 与 [prev] / [next] 逐位对应：该句是否已被移除（宿主未给该字段时全 false）。
  List<bool> prevRemoved = const <bool>[];
  List<bool> nextRemoved = const <bool>[];

  /// 与 [prev] / [next] 逐位对应：宿主给的原句（未手改前的文本）。旧宿主不给该字段
  /// 时为空列表，[originalOf] 返回 null，「恢复原文」入口随之不显示。
  List<String> prevOriginal = const <String>[];
  List<String> nextOriginal = const <String>[];

  /// 宿主是否支持「清空前文 / 后文只去文字、音频保留」语义。判据是预览里是否带
  /// `prevOriginal` / `nextOriginal` 字段：这两个字段与该语义同一版宿主引入；旧宿主
  /// （如手机远程连的旧版桌面）不给，其 `editSentence` 仍把空白当「还原原句」，此时
  /// 既不能提示「清空保留音频」，也没有「恢复原文」入口（[originalOf] 返回 null）。
  bool clearKeepsAudio = false;
  String current = '';
  int? currentOffset;

  /// 上下文句中仍保留的句数（宿主 `total`，不含当前句）。
  int contextTotal = 0;
  bool sentenceLoading = true;

  // 打开时的上下文快照：取消 / 「恢复默认」时还原，不把半调整的草稿留给后续一键「+」。
  int _snapPrev = 0;
  int _snapNext = 0;
  bool _snapped = false;

  /// 到边界（请求更多但宿主返回的句数不再增长：段落 / 章 / 文首文尾封顶）时禁用对应
  /// 「加一句」，给诚实反馈而不是点了没反应。
  bool prevAtMax = false;
  bool nextAtMax = false;

  /// 上下文是否锁定；null = 宿主不支持（没有回调，或旧版电脑端的预览里没有 `locked`）。
  bool? contextLocked;

  /// 句子卡此刻能不能改：外层控件忙 / 有一句正在编辑，或上下文已锁定（先解锁再改）。
  bool get sentencesFrozen => locked || (contextLocked ?? false);

  /// 锁定 / 解锁上下文。立即生效、不随「取消」回退：选好、锁住、关掉对话框，接着给别的词
  /// 制卡，正是它的用法。
  Future<void> setContextLocked(bool value) async {
    final Future<void> Function(bool)? setLocked = sentenceSection?.setLocked;
    if (setLocked == null || contextLocked == null || locked) return;
    busy = true;
    try {
      await setLocked(value);
      prevAtMax = false;
      nextAtMax = false;
      await refreshSentences();
    } finally {
      busy = false;
    }
    unawaited(refreshAudioWindow());
  }

  /// 卡片上一共几句（含当前句）。
  int get sentenceCount => contextTotal + 1;

  SentenceContextSlot? _editSlot;
  int _editIndex = 0;
  TextEditingController? _editController;

  SentenceContextSlot? get editSlot => _editSlot;
  int get editIndex => _editIndex;
  TextEditingController? get editController => _editController;

  /// 是否有一句正在编辑。同一时刻只允许一句可编辑：多句同时开输入框会让「确认修改」
  /// 指向不明。
  bool get editing => _editSlot != null;

  static List<String> _stringList(Object? v) => v is List
      ? <String>[for (final Object? e in v) e.toString()]
      : const <String>[];

  static List<bool> _boolList(Object? v, int length) => <bool>[
    for (int i = 0; i < length; i++) v is List && i < v.length && v[i] == true,
  ];

  Future<void> refreshSentences({bool initial = false}) async {
    final AdvancedMiningSentenceSection? section = sentenceSection;
    if (section == null) return;
    final Map<String, Object?> p = await section.fetchPreview();
    if (_disposed) return;
    prev = _stringList(p['prev']);
    next = _stringList(p['next']);
    prevRemoved = _boolList(p['prevRemoved'], prev.length);
    nextRemoved = _boolList(p['nextRemoved'], next.length);
    clearKeepsAudio =
        p.containsKey('prevOriginal') && p.containsKey('nextOriginal');
    prevOriginal = _stringList(p['prevOriginal']);
    nextOriginal = _stringList(p['nextOriginal']);
    current = p['current'] as String? ?? '';
    currentOffset = (p['currentOffset'] as num?)?.toInt();
    contextTotal = (p['total'] as num?)?.toInt() ?? (prev.length + next.length);
    final Object? lockedFlag = p['locked'];
    contextLocked = section.setLocked != null && lockedFlag is bool
        ? lockedFlag
        : null;
    if (initial && !_snapped) {
      // 打开时就锁着的那一段不是这次查词选出来的：解锁后「取消」回到只有当前句。
      final bool own = !(contextLocked ?? false);
      _snapPrev = own ? prev.length : 0;
      _snapNext = own ? next.length : 0;
      _snapped = true;
    }
    sentenceLoading = false;
    _notify();
    // 句子变了（加减句 / 改句 / 移除），句子类字段的预填跟着刷新；用户改过的不动。
    unawaited(refreshFieldPreview());
  }

  /// 前文 / 后文整体加一句或减一句（宿主 `setContext` 是整体替换语义）。
  Future<void> adjustContext({
    required bool prevDir,
    required bool plus,
  }) async {
    final AdvancedMiningSentenceSection? section = sentenceSection;
    if (section == null || sentencesFrozen) return;
    if (!plus && (prevDir ? prev.isEmpty : next.isEmpty)) return;
    if (plus && (prevDir ? prevAtMax : nextAtMax)) return;
    busy = true;
    try {
      final int curPrev = prev.length;
      final int curNext = next.length;
      final int newPrev = prevDir
          ? (plus ? curPrev + 1 : curPrev - 1)
          : curPrev;
      final int newNext = prevDir
          ? curNext
          : (plus ? curNext + 1 : curNext - 1);
      final int before = prevDir ? curPrev : curNext;
      await section.setContext(newPrev, newNext);
      await refreshSentences();
      final int after = prevDir ? prev.length : next.length;
      if (prevDir) {
        prevAtMax = plus && after <= before;
        if (!plus) prevAtMax = false;
      } else {
        nextAtMax = plus && after <= before;
        if (!plus) nextAtMax = false;
      }
    } finally {
      busy = false;
    }
    // 句子一变，写进卡片的音频区间（与画面窗口）就变了，重新问宿主。
    unawaited(refreshAudioWindow());
  }

  /// 某一句前文 / 后文的「×」：
  /// * 最外侧那句（离当前句最远）= 句数减一——用户就是想「少要一句」，留一条删除线
  ///   反而让他以为还占着位置；
  /// * 夹在中间的句子 = 移除（删除线 + 恢复），因为「减一句」只能从两端减，中间的
  ///   旁白 / 语气词没有别的办法拿掉。
  Future<void> dismissSentence(SentenceContextSlot slot, int index) async {
    final bool outermost = slot == SentenceContextSlot.prev
        ? index == 0
        : index == next.length - 1;
    if (outermost) {
      await adjustContext(
        prevDir: slot == SentenceContextSlot.prev,
        plus: false,
      );
      return;
    }
    await setSentenceRemoved(slot, index, true);
  }

  /// 移除 / 恢复某一句前文 / 后文，再从宿主拉一次预览。
  Future<void> setSentenceRemoved(
    SentenceContextSlot slot,
    int index,
    bool removed,
  ) async {
    final Future<void> Function(SentenceContextSlot, int, bool)? remove =
        sentenceSection?.removeSentence;
    if (remove == null || sentencesFrozen) return;
    busy = true;
    try {
      await remove(slot, index, removed);
      await refreshSentences();
    } finally {
      busy = false;
    }
    unawaited(refreshAudioWindow());
  }

  /// 「×」对这一句可用吗：最外侧句总能减；中间句要宿主支持移除。
  bool canDismiss(SentenceContextSlot slot, int index) {
    final bool outermost = slot == SentenceContextSlot.prev
        ? index == 0
        : index == next.length - 1;
    return outermost || sentenceSection?.removeSentence != null;
  }

  /// 进入某一句的编辑态：把该句当前文本灌进输入框。
  void startEdit(SentenceContextSlot slot, int index, String text) {
    if (sentencesFrozen) return;
    _editController?.dispose();
    _editSlot = slot;
    _editIndex = index;
    _editController = TextEditingController(text: text)
      ..selection = TextSelection.collapsed(offset: text.length);
    _notify();
  }

  /// 某一句前文 / 后文的宿主原句；当前句、越界或宿主不支持（[clearKeepsAudio] 为
  /// false）时返回 null。
  String? originalOf(SentenceContextSlot slot, int index) {
    if (!clearKeepsAudio) return null;
    final List<String> list = switch (slot) {
      SentenceContextSlot.prev => prevOriginal,
      SentenceContextSlot.next => nextOriginal,
      SentenceContextSlot.current => const <String>[],
    };
    if (index < 0 || index >= list.length) return null;
    return list[index];
  }

  /// 把正在编辑那句的输入框改回宿主原句（光标放末尾）。不自动提交——用户仍要点
  /// 确认。清空不再等于还原（清空 = 只去文字、保留音频），这是回到原句的入口。
  void restoreEditToOriginal() {
    final SentenceContextSlot? slot = _editSlot;
    final TextEditingController? controller = _editController;
    if (slot == null || controller == null) return;
    final String? original = originalOf(slot, _editIndex);
    if (original == null) return;
    controller.value = TextEditingValue(
      text: original,
      selection: TextSelection.collapsed(offset: original.length),
    );
  }

  /// 退出编辑态（不落地）。
  void cancelEdit() {
    if (!editing) return;
    _editController?.dispose();
    _editSlot = null;
    _editIndex = 0;
    _editController = null;
    _notify();
  }

  /// 确认修改：写回宿主草稿，再重新拉一次预览（宿主是唯一真值——它可能把与原句相同
  /// 的文本还原，UI 不把输入框里的文本直接当成结果显示）。
  ///
  /// 前文 / 后文清空后确认 = **只去掉这句的文字，音频保留**（草稿 `editSentence`
  /// 写入空串）；要连音频一起拿掉走「×」（[dismissSentence]）。当前句清空仍是还原。
  Future<void> commitEdit() async {
    final SentenceContextSlot? slot = _editSlot;
    final AdvancedMiningSentenceSection? section = sentenceSection;
    final Future<void> Function(SentenceContextSlot, int, String)? edit =
        section?.editSentence;
    if (slot == null || edit == null) return;
    final String text = _editController?.text ?? '';
    final int index = _editIndex;
    cancelEdit();
    busy = true;
    try {
      await edit(slot, index, text);
      await refreshSentences();
    } finally {
      busy = false;
    }
    unawaited(refreshAudioWindow());
  }

  /// 把上下文句数还原到打开时的快照。宿主失败尽力而为（取消照样要关窗）。
  Future<void> restoreSentenceSnapshot() async {
    final AdvancedMiningSentenceSection? section = sentenceSection;
    if (section == null || !_snapped || (contextLocked ?? false)) return;
    try {
      await section.setContext(_snapPrev, _snapNext);
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.restoreSentenceSnapshot: $e\n$stack');
    }
  }

  // ───────────────────────────── 卡组 ─────────────────────────────

  String? deckName;

  /// 「同时设为默认卡组」。
  bool setDeckAsDefault = false;

  void selectDeck(String? name) {
    if (locked || name == deckName) return;
    deckName = name;
    _notify();
  }

  void toggleDeckAsDefault(bool value) {
    if (locked) return;
    setDeckAsDefault = value;
    _notify();
  }

  /// 主按钮上显示的目标卡组；null = 不知道（没有卡组分区，或尚未选择任何卡组）。
  String? get targetDeckName => deckSection == null ? null : deckName;

  // ───────────────────────────── 卡片字段 ─────────────────────────────

  /// 在对话框里显示（可编辑）的字段名（初值来自 [AdvancedMiningFieldsSection.visibleFields]，
  /// 只认映射里真有的字段）。
  Set<String> visibleFields = <String>{};

  /// 「选择字段」胶囊行是否展开。
  bool choosingFields = false;

  final Map<String, TextEditingController> _fieldControllers =
      <String, TextEditingController>{};

  /// 某个字段的输入框控制器（懒建，初值是预填；跟着控制器一起释放，隐藏再显示时
  /// 内容还在）。
  TextEditingController fieldController(String name) =>
      _fieldControllers.putIfAbsent(
        name,
        () => TextEditingController(text: _prefill[name] ?? ''),
      );

  /// 预填值：与落卡同一条管线渲染出的「这张卡此刻会自动生成的值」。改没改都拿它比。
  Map<String, String> _prefill = const <String, String>{};

  /// 某字段的预填值（没有 = 空串）。
  String prefillOf(String name) => _prefill[name] ?? '';

  /// 预填正在生成。
  bool previewLoading = false;

  /// 最近一次预填生成失败（输入框保持空 / 上一次的值，对话框提示留空即自动生成）。
  bool previewFailed = false;

  int _previewSeq = 0;

  /// 对话框句子分区合成的句子：与宿主落卡时 `MiningSentenceDraft.composeText` 同口径
  /// （保留的前文 + 当前句 + 保留的后文，[joinMinedSentences]）。没有句子分区为 null。
  String? get composedSentence {
    if (sentenceSection == null) return null;
    return joinMinedSentences(<String>[
      for (int i = 0; i < prev.length; i++)
        if (!(i < prevRemoved.length && prevRemoved[i])) prev[i],
      current,
      for (int i = 0; i < next.length; i++)
        if (!(i < nextRemoved.length && nextRemoved[i])) next[i],
    ]);
  }

  /// 重新生成预填（反馈 -K86qlwBg6）。只覆盖**还停在旧预填值上**的输入框——用户改过的
  /// 字段一个字都不动；失败时保留现有内容并标记 [previewFailed]，不卡对话框。
  Future<void> refreshFieldPreview() async {
    final AdvancedMiningFieldPreview? load = fieldsSection?.loadPreview;
    if (load == null) return;
    final int seq = ++_previewSeq;
    previewLoading = true;
    _notify();
    Map<String, String>? values;
    try {
      values = await load(composedSentence);
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.refreshFieldPreview: $e\n$stack');
      values = null;
    }
    // 晚到的旧结果不许盖掉新结果。
    if (_disposed || seq != _previewSeq) return;
    previewLoading = false;
    previewFailed = values == null;
    if (values != null) {
      for (final MapEntry<String, TextEditingController> e
          in _fieldControllers.entries) {
        if (e.value.text == prefillOf(e.key)) {
          e.value.text = values[e.key] ?? '';
        }
      }
      _prefill = Map<String, String>.unmodifiable(values);
    }
    _notify();
  }

  /// 展开成大编辑框的字段（释义 HTML 很长时用）。
  final Set<String> expandedFields = <String>{};

  void toggleFieldExpanded(String name) {
    if (!expandedFields.remove(name)) expandedFields.add(name);
    _notify();
  }

  /// 映射顺序下当前显示的字段。
  List<AdvancedMiningField> get shownFields => <AdvancedMiningField>[
    for (final AdvancedMiningField f
        in fieldsSection?.fields ?? const <AdvancedMiningField>[])
      if (visibleFields.contains(f.name)) f,
  ];

  void toggleChoosingFields() {
    if (busy) return;
    choosingFields = !choosingFields;
    _notify();
  }

  /// 显示 / 隐藏一个字段，并记住选择（持久化失败不挡本次对话框）。
  Future<void> toggleFieldVisible(String name) async {
    final AdvancedMiningFieldsSection? section = fieldsSection;
    if (busy || section == null) return;
    final Set<String> nextVisible = <String>{...visibleFields};
    if (!nextVisible.remove(name)) nextVisible.add(name);
    visibleFields = nextVisible;
    _notify();
    final Future<void> Function(Set<String>)? persist =
        section.setVisibleFields;
    if (persist == null) return;
    try {
      await persist(nextVisible);
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.setVisibleFields: $e\n$stack');
    }
  }

  /// 确认时带走的手改字段：只取**显示中、可编辑、且与预填值不同**的字段。没改的字段
  /// 不发——照常由落卡管线生成，延迟生成的内容（媒体占位、刷新后的句子）不会被冻结成
  /// 预览时的样子；清空 = 回到自动生成；隐藏的字段即使改过也不发（所见即所得）。
  Map<String, String> get editedFieldValues => <String, String>{
    for (final AdvancedMiningField f in shownFields)
      if (!f.generatedAtMining)
        if (_fieldControllers[f.name]?.text case final String v
            when v.trim().isNotEmpty && v.trim() != prefillOf(f.name).trim())
          f.name: v,
  };

  // ───────────────────────────── 音频 ─────────────────────────────

  bool omitAudio = false;
  int audioStartDeltaMs = 0;
  int audioEndDeltaMs = 0;

  /// 起止微调当前步长（毫秒），初值取宿主给的 [AdvancedMiningAudioSection.nudgeStepMs]。
  late int audioNudgeStepMs = normalizeAdvancedMiningAudioNudgeStepMs(
    audioSection?.nudgeStepMs,
  );

  /// 换微调步长（反馈 3_VB7kAeHj）：只换步长，不动已调好的偏移；宿主记住选择。
  void setAudioNudgeStep(int stepMs) {
    final int next = normalizeAdvancedMiningAudioNudgeStepMs(stepMs);
    if (next == audioNudgeStepMs) return;
    audioNudgeStepMs = next;
    audioSection?.onNudgeStepChanged?.call(next);
    _notify();
  }

  /// 这一张卡的句子音频来源；null = 页面不给选（[AdvancedMiningAudioSection.sources]）。
  SentenceAudioSourcePick? audioSource;

  void setAudioSource(SentenceAudioSourcePick pick) {
    if (locked || audioSource == pick) return;
    audioSource = pick;
    _notify();
  }

  /// 最近一次 describe 的结果；null 且 [audioLoaded] = 这几句没有音频。
  AdvancedMiningAudioWindow? audioWindow;
  bool audioLoaded = false;

  /// 试听是否正在播。只驱动按钮外观；真正的播放状态在宿主控制器里，这里跟着宿主交回
  /// 的 [RangePlayback] 走：那段播完 / 被打断就复位（FDN66-xurt）。
  bool previewing = false;

  // 只移动试听起点。宿主仍按原窗口终点停止，制卡覆盖参数不读此字段。
  int _previewOffsetMs = 0;
  int get previewLimitMs {
    final AdvancedMiningAudioWindow? window = audioWindow;
    if (window == null) return 0;
    final int limit =
        window.endMs - window.startMs - kAdvancedMiningAudioMinDurationMs;
    return limit < 0 ? 0 : limit;
  }

  int get previewOffsetMs => _previewOffsetMs.clamp(0, previewLimitMs);

  void setPreviewOffset(int offsetMs) {
    if (locked || _disposed) return;
    _previewOffsetMs = offsetMs.clamp(0, previewLimitMs);
    _notify();
  }

  Future<void> seekPreview(int offsetMs) async {
    if (locked || _disposed) return;
    setPreviewOffset(offsetMs);
    if (!previewing) return;
    final int expected = _previewGen + 1;
    await stopPreview();
    if (!_disposed && !locked && _previewGen == expected && !omitAudio) {
      await togglePreview();
    }
  }

  /// 每次起播 / 停止都 +1：只认最新一次试听的结局，停掉的旧一段晚到的「结束」不能把
  /// 新一段的按钮复位。
  int _previewGen = 0;

  int _describeGen = 0;

  /// 重新问宿主「现在会写进卡片的区间」。只保留最新一次的结果：连按几下微调时，
  /// 先发的请求可能后回来，不能拿旧区间覆盖新区间。
  Future<void> refreshAudioWindow() async {
    final AdvancedMiningAudioSection? section = audioSection;
    if (section == null) return;
    final int gen = ++_describeGen;
    AdvancedMiningAudioWindow? window;
    try {
      window = await section.describe(audioStartDeltaMs, audioEndDeltaMs);
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.describe: $e\n$stack');
      window = null;
    }
    if (_disposed || gen != _describeGen) return;
    if (audioWindow?.startMs != window?.startMs ||
        audioWindow?.endMs != window?.endMs) {
      _previewOffsetMs = 0;
    }
    audioWindow = window;
    audioLoaded = true;
    _notify();
  }

  void setOmitAudio(bool value) {
    if (locked || omitAudio == value) return;
    omitAudio = value;
    // 视频片段是「画面 + 这段句子音频」一个文件：没有音频就做不出来。已选片段时
    // 退回一个不依赖音频的方式，而不是留一个确认后必然失败的组合。
    if (value && videoImageMode == VideoMiningImageMode.videoClip) {
      videoImageMode = _fallbackWithoutClip();
    }
    if (value) unawaited(stopPreview());
    _notify();
  }

  VideoMiningImageMode? _fallbackWithoutClip() {
    final List<VideoMiningImageMode> modes = availableImageModes;
    if (modes.contains(VideoMiningImageMode.gif)) {
      return VideoMiningImageMode.gif;
    }
    for (final VideoMiningImageMode m in modes) {
      if (m != VideoMiningImageMode.videoClip) return m;
    }
    return null;
  }

  /// 起点 / 终点各挪 [deltaMs]（负 = 提前）。画面窗口（动图 / 片段首尾帧）与音频共用
  /// 这一对偏移，所以视频的逐帧挪动也走这里。
  void nudgeAudioEdge({required bool start, required int deltaMs}) {
    setAudioEdgeDelta(
      start: start,
      deltaMs: (start ? audioStartDeltaMs : audioEndDeltaMs) + deltaMs,
    );
  }

  /// 把起点 / 终点的偏移**直接设成** [deltaMs]（拖动区间条端点走这里；按钮微调经
  /// [nudgeAudioEdge] 也落到这里，两条路径同一套约束）。
  ///
  /// 约束按当前已知区间换算：起点不早于 0、区间不短于
  /// [kAdvancedMiningAudioMinDurationMs]（起点永远不越过终点）。区间还没回来时
  /// 不夹，交给宿主 describe。
  ///
  /// [describe] = false 只做乐观更新、不问宿主：拖动途中每一帧都问一次没有意义，
  /// 松手后调 [refreshAudioWindow] 以宿主为准。
  void setAudioEdgeDelta({
    required bool start,
    required int deltaMs,
    bool describe = true,
  }) {
    if (locked) return;
    final int current = start ? audioStartDeltaMs : audioEndDeltaMs;
    int next = deltaMs;
    final AdvancedMiningAudioWindow? w = audioWindow;
    if (w != null) {
      // 绝对时刻的可去范围换算回偏移：偏移与绝对时刻只差一个常数。
      final int at = start ? w.startMs : w.endMs;
      final ({int lo, int hi}) bounds = advancedMiningEdgeBoundsMs(
        window: w,
        start: start,
      );
      next = (at + (next - current)).clamp(bounds.lo, bounds.hi) - at + current;
    }
    final int moved = next - current;
    if (moved == 0) return;
    _previewOffsetMs = 0;
    unawaited(stopPreview());
    // 偏移一变，所有在途的 describe 都是按旧偏移算的：一律作废，不能等它回来把
    // 乐观区间换回旧窗口（拖动途中按旧窗口算约束会让起点越过终点）。
    _describeGen++;
    if (start) {
      audioStartDeltaMs = next;
    } else {
      audioEndDeltaMs = next;
    }
    // 先按偏移量乐观地平移已知区间，让时间标签 / 区间条 / 首尾帧即时跟手；宿主的
    // describe 回来后再以它为准（它可能夹到 0 或媒体时长）。
    if (w != null) {
      audioWindow = AdvancedMiningAudioWindow(
        startMs: start ? w.startMs + moved : w.startMs,
        endMs: start ? w.endMs : w.endMs + moved,
      );
    }
    _notify();
    if (describe) unawaited(refreshAudioWindow());
  }

  /// 试听 / 停止。返回 false = 宿主说这段没有可试听的音频（调用方如实提示）。
  ///
  /// 每次都把**当前**偏移交给宿主重新算区间，而不是复用打开时的那一段：用户在这里
  /// 加减句子、微调起止的目的就是改变那段区间（BUG-2196 ②）。
  ///
  /// 起播后按宿主交回的句柄收尾：那段播完 / 被打断时 [previewing] 自动复位，下一次点击
  /// 就是重新试听，而不是去停一段早已结束的播放（FDN66-xurt）。
  Future<bool> togglePreview() async {
    final AdvancedMiningAudioSection? section = audioSection;
    if (section == null) return false;
    if (previewing) {
      await stopPreview();
      return true;
    }
    final int gen = ++_previewGen;
    previewing = true;
    _notify();
    // 两段试听不叠着响：句子音频起播前先掐掉单词发音。
    await stopWordAudioPreview();
    RangePlayback? playback;
    try {
      if (_disposed || gen != _previewGen) return true;
      playback = await section.preview(
        audioStartDeltaMs + previewOffsetMs,
        audioEndDeltaMs,
      );
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.preview: $e\n$stack');
      playback = null;
    }
    if (_disposed) return playback != null;
    if (gen != _previewGen) {
      // 起播途中用户已点了停止（stopPreview 已复位按钮）：那次停止早于这次起播落地，
      // 宿主随后才把这段放出来，补停一次，不留一段按钮显示「没在放」却在响的声音。
      if (!previewing && playback != null && !playback.isEnded) {
        await _stopHostPreview(section);
      }
      return true;
    }
    if (playback == null) {
      previewing = false;
      _notify();
      return false;
    }
    unawaited(_resetWhenPreviewEnds(playback, gen));
    return true;
  }

  Future<void> _resetWhenPreviewEnds(RangePlayback playback, int gen) async {
    await playback.ended;
    if (_disposed || gen != _previewGen || !previewing) return;
    previewing = false;
    _notify();
  }

  Future<void> _stopHostPreview(AdvancedMiningAudioSection section) async {
    try {
      await section.stopPreview();
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.stopPreview: $e\n$stack');
    }
  }

  Future<void> stopPreview() async {
    if (!previewing) return;
    final int stopping = ++_previewGen;
    final AdvancedMiningAudioSection? section = audioSection;
    if (section != null) await _stopHostPreview(section);
    if (_disposed || stopping != _previewGen) return;
    previewing = false;
    _notify();
  }

  // ───────────────────────────── 单词音频 ─────────────────────────────

  /// 当前词的全部候选（按音频源配置顺序；第一项 = 一键「+」会用的那条）。
  List<AdvancedMiningWordAudioChoice> wordAudioChoices =
      const <AdvancedMiningWordAudioChoice>[];
  bool wordAudioLoaded = false;

  /// 选中的候选下标；[kWordAudioOmitted] = 「不要」。默认与一键「+」一致：弹窗里选过
  /// 发音就是那条，没选过是第一项。
  int wordAudioIndex = 0;
  int _initialWordAudioIndex = 0;

  /// [wordAudioIndex] 取这个值表示「不要单词音频」。
  static const int kWordAudioOmitted = -1;

  /// 正在试听的候选下标；null = 没在试听。只驱动按钮外观（单词发音只有一两秒，
  /// 宿主不交播放句柄，起播后按「已开始」显示，再点一次就是重播）。
  int? wordAudioPreviewing;

  /// 自上次停止以来是否**可能**在响单词发音（起播请求一发出就算，不等它落地）。
  /// 没发过就不去叫宿主停止：宿主的停止是全局的单词音频播放器，白停一次可能掐掉
  /// 别处的声音。
  bool _wordAudioPlayed = false;

  /// 单词试听的代次：每次起播、每次停止都 +1。起播落地时代次已变 = 途中被停止 /
  /// 被新的试听取代（同 [_previewGen] 之于句子试听）。
  int _wordPreviewGen = 0;

  /// 最近一次起播拿到的代次；落地时代次已变但仍等于它 = 被**停止**而不是被新试听取代。
  int _wordPreviewLatestStart = 0;

  bool get omitWordAudio => wordAudioIndex == kWordAudioOmitted;

  /// 选中的候选；「不要」/ 还没加载 / 没有候选时为 null。
  AdvancedMiningWordAudioChoice? get selectedWordAudio =>
      wordAudioIndex >= 0 && wordAudioIndex < wordAudioChoices.length
      ? wordAudioChoices[wordAudioIndex]
      : null;

  Future<void> _loadWordAudio() async {
    final AdvancedMiningWordAudioSection? section = wordAudioSection;
    if (section == null) return;
    List<AdvancedMiningWordAudioChoice> choices;
    try {
      choices = await section.listChoices();
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.listWordAudio: $e\n$stack');
      choices = const <AdvancedMiningWordAudioChoice>[];
    }
    if (_disposed) return;
    wordAudioChoices = List<AdvancedMiningWordAudioChoice>.unmodifiable(
      choices,
    );
    wordAudioLoaded = true;
    // 加载途中用户已点了「不要」：保留那个选择。
    final WordAudioChoiceRef? initial = section.initialChoice;
    final int preset = initial == null
        ? 0
        : choices.indexWhere(
            (AdvancedMiningWordAudioChoice c) => c.choiceRef == initial,
          );
    _initialWordAudioIndex = preset < 0 ? 0 : preset;
    if (!omitWordAudio) wordAudioIndex = _initialWordAudioIndex;
    _notify();
  }

  void selectWordAudio(int index) {
    if (locked || index == wordAudioIndex) return;
    if (index != kWordAudioOmitted &&
        (index < 0 || index >= wordAudioChoices.length)) {
      return;
    }
    wordAudioIndex = index;
    if (index == kWordAudioOmitted) unawaited(stopWordAudioPreview());
    _notify();
  }

  /// 试听第 [index] 个候选（同时选中它）。返回是否真的开始播放。
  Future<bool> previewWordAudio(int index) async {
    final AdvancedMiningWordAudioSection? section = wordAudioSection;
    if (section == null || locked) return false;
    if (index < 0 || index >= wordAudioChoices.length) return false;
    selectWordAudio(index);
    // 两段试听不叠着响：单词发音起播前先停句子音频。
    await stopPreview();
    final int gen = ++_wordPreviewGen;
    _wordPreviewLatestStart = gen;
    // 发起即视为可能在响：起播还在 await（远端要缓冲、data: 要先落盘）时到来的停止
    // （句子试听起播、取消 / 确认）必须真的叫宿主停，不能因「还没落地」而跳过。
    _wordAudioPlayed = true;
    wordAudioPreviewing = index;
    _notify();
    bool ok;
    try {
      ok = await section.preview(wordAudioChoices[index].url);
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.previewWordAudio: $e\n$stack');
      ok = false;
    }
    if (_disposed || gen != _wordPreviewGen) {
      // 起播途中已被停止 / 对话框已关：那次停止早于这段落地，宿主随后才把它放出来，
      // 补停一次。被更新的试听取代时不停——新的那段起播前宿主自己会打断旧的。
      if (ok && (_disposed || gen == _wordPreviewLatestStart)) {
        await _stopHostWordPreview(section);
      }
      return ok;
    }
    _wordAudioPlayed = ok;
    if (wordAudioPreviewing == index) {
      wordAudioPreviewing = null;
      _notify();
    }
    return ok;
  }

  Future<void> stopWordAudioPreview() async {
    final AdvancedMiningWordAudioSection? section = wordAudioSection;
    if (section == null) return;
    if (wordAudioPreviewing != null) {
      wordAudioPreviewing = null;
      _notify();
    }
    _wordPreviewGen++;
    if (!_wordAudioPlayed) return;
    _wordAudioPlayed = false;
    await _stopHostWordPreview(section);
  }

  Future<void> _stopHostWordPreview(
    AdvancedMiningWordAudioSection section,
  ) async {
    try {
      await section.stopPreview();
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.stopWordAudioPreview: $e\n$stack');
    }
  }

  /// 确认时交给 [AdvancedMiningConfirm] 的 `wordAudioUrl`（语义见该 typedef）：
  /// 弹窗里没选过发音、这里也停在第一项 → null（一键「+」本来就用它）；「不要」→
  /// 空串；其余 → 那一条的 URL。弹窗里选过时一律交出这里选中的那条：一键「+」用的是
  /// 弹窗的选择，在这里改回第一项不能被它盖掉；app 外卡片转交过来的弹窗也没有那份选择。
  ///
  /// 只有 URL 带短时令牌的候选（[AdvancedMiningWordAudioChoice.refreshAtConfirm]：
  /// 互联源，5 分钟令牌，对话框开着的时间可能比它长，拿旧 URL 制卡会得到一个空
  /// `[sound:]`，popup.js TODO-766 同一个坑）才在确认时**只重新解析它那一个源**，
  /// 按 [AdvancedMiningWordAudioChoice.choiceRef] 找回；本地 `data:` 与普通模板
  /// URL 不会过期，直接用打开时那条，不再把全部源跑一遍。重新解析失败 / 找不到
  /// 同一候选时退回打开时那条。
  Future<String?> resolveWordAudioUrl() async {
    final AdvancedMiningWordAudioSection? section = wordAudioSection;
    if (section == null) return null;
    if (omitWordAudio) return '';
    final AdvancedMiningWordAudioChoice? chosen = selectedWordAudio;
    if (chosen == null) return null;
    if (wordAudioIndex == 0 && section.initialChoice == null) return null;
    final Future<List<AdvancedMiningWordAudioChoice>> Function(int)? refresh =
        section.refreshSource;
    if (!chosen.refreshAtConfirm || refresh == null) return chosen.url;
    try {
      final List<AdvancedMiningWordAudioChoice> fresh = await refresh(
        chosen.sourceIndex,
      );
      for (final AdvancedMiningWordAudioChoice c in fresh) {
        if (c.choiceRef == chosen.choiceRef) return c.url;
      }
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.resolveWordAudio: $e\n$stack');
    }
    return chosen.url;
  }

  // ───────────────────────────── 视频图片 ─────────────────────────────

  /// 当前选中的图片方式；null = 「不要」。
  VideoMiningImageMode? videoImageMode;
  VideoMiningImageMode? _initialVideoImageMode;

  /// 静态帧（查词时画面 / 字幕开头）相对各自基准挪过的毫秒数，按方式分开记：切到
  /// 另一种方式再切回来，原来挪好的帧不该丢。
  final Map<VideoMiningImageMode, int> _stillDeltaMs =
      <VideoMiningImageMode, int>{};

  /// 对话框里真正可选的方式：宿主给的 [AdvancedMiningVideoImageSection.modes]，去掉
  /// 基准时刻不可用的静态方式（没有查词瞬间那一帧，就没有「查词时画面」可选）。
  List<VideoMiningImageMode> get availableImageModes {
    final AdvancedMiningVideoImageSection? section = videoSection;
    if (section == null) return const <VideoMiningImageMode>[];
    return <VideoMiningImageMode>[
      for (final VideoMiningImageMode m in section.modes)
        if (!section.framesKnown || stillBaseMs(m) != null || !m.isStill) m,
    ];
  }

  /// 静态方式的基准时刻；非静态方式 / 不可用时 null。
  int? stillBaseMs(VideoMiningImageMode mode) {
    final AdvancedMiningVideoImageSection? section = videoSection;
    if (section == null) return null;
    switch (mode) {
      case VideoMiningImageMode.currentFrame:
        return section.lookupFrameMs;
      case VideoMiningImageMode.subtitleStart:
        return section.subtitleStartMs;
      case VideoMiningImageMode.gif:
      case VideoMiningImageMode.videoClip:
        return null;
    }
  }

  /// 视频片段此刻能不能选（不要音频时不能）。
  bool isImageModeEnabled(VideoMiningImageMode mode) =>
      !(mode == VideoMiningImageMode.videoClip && omitAudio);

  void selectVideoImageMode(VideoMiningImageMode? mode) {
    if (locked || mode == videoImageMode) return;
    if (mode != null && !isImageModeEnabled(mode)) return;
    videoImageMode = mode;
    _notify();
  }

  /// 当前静态帧的时刻（基准 + 已挪）；非静态方式时 null。
  int? get stillFrameMs {
    final VideoMiningImageMode? mode = videoImageMode;
    if (mode == null || !mode.isStill) return null;
    final int? base = stillBaseMs(mode);
    if (base == null) return null;
    return base + (_stillDeltaMs[mode] ?? 0);
  }

  /// 静态帧逐帧挪动。
  ///
  /// [scale] 是按住的修饰键档位（Shift 一次挪 [kAdvancedMiningCoarseStepFactor]
  /// 帧；细调低不过一帧，与普通相同）。
  void nudgeStillFrame({
    required bool forward,
    AdvancedMiningStepScale scale = AdvancedMiningStepScale.normal,
  }) {
    final VideoMiningImageMode? mode = videoImageMode;
    final AdvancedMiningVideoImageSection? section = videoSection;
    if (locked || mode == null || !mode.isStill || section == null) return;
    final int frameMs = _frameStepMs(section, scale);
    final int step = forward ? frameMs : -frameMs;
    final int base = stillBaseMs(mode) ?? 0;
    final int next = (_stillDeltaMs[mode] ?? 0) + step;
    // 不挪到播放器轴 0 之前：那一帧不存在。
    _stillDeltaMs[mode] = base + next < 0 ? -base : next;
    _notify();
  }

  /// 动图 / 片段的首帧 / 尾帧逐帧挪动：挪的就是音频起止偏移（画面窗口与音频共用）。
  void nudgeVideoEdge({
    required bool first,
    required bool forward,
    AdvancedMiningStepScale scale = AdvancedMiningStepScale.normal,
  }) {
    final AdvancedMiningVideoImageSection? section = videoSection;
    if (section == null) return;
    final int frameMs = _frameStepMs(section, scale);
    nudgeAudioEdge(start: first, deltaMs: forward ? frameMs : -frameMs);
  }

  /// 逐帧挪动按档位换算的一步：最小单位是一帧。
  static int _frameStepMs(
    AdvancedMiningVideoImageSection section,
    AdvancedMiningStepScale scale,
  ) => scaleAdvancedMiningStepMs(
    section.frameStepMs,
    scale,
    minMs: section.frameStepMs,
  );

  // ───────────────────────────── 漫画裁切 ─────────────────────────────

  MangaCropChoice cropChoice = MangaCropChoice.wholePage;
  MangaCropChoice _initialCropChoice = MangaCropChoice.wholePage;

  /// 「自定义」的框；切到自定义时从当前框继承，免得一切换框就跳回整页。
  Rect customCropRect = kMangaWholePageRect;
  MangaCropSuggestions? cropSuggestions;
  Uint8List? pageBytes;
  bool mangaLoading = false;
  bool panelModelAvailable = false;

  /// 正在下载分镜模型时已收字节；null = 没在下载。
  int? downloadedBytes;
  StreamSubscription<int>? _downloadSub;

  bool get downloadingPanelModel => downloadedBytes != null;

  Future<void> _loadManga() async {
    final AdvancedMiningMangaImageSection? section = mangaSection;
    if (section == null) return;
    mangaLoading = true;
    _notify();
    final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
      _guard<Uint8List?>(section.loadPage, 'loadPage'),
      _guard<MangaCropSuggestions?>(section.loadSuggestions, 'loadSuggestions'),
    ]);
    if (_disposed) return;
    pageBytes = results[0] as Uint8List?;
    cropSuggestions = results[1] as MangaCropSuggestions?;
    _initialCropChoice = _preset.omitImage
        ? MangaCropChoice.none
        : _defaultCropChoice();
    cropChoice = _initialCropChoice;
    customCropRect = cropRectFor(cropChoice) ?? kMangaWholePageRect;
    mangaLoading = false;
    _notify();
  }

  static Future<T?> _guard<T>(Future<T?> Function() run, String what) async {
    try {
      return await run();
    } catch (e, stack) {
      fushiDebugPrint('AdvancedMining.$what: $e\n$stack');
      return null;
    }
  }

  /// 默认取景：模型可用且找到所在分镜 → 所在分镜；否则有文字外扩框 → 文字周围；
  /// 都没有 → 整页。
  MangaCropChoice _defaultCropChoice() {
    final MangaCropSuggestions? s = cropSuggestions;
    if (s == null) return MangaCropChoice.wholePage;
    if (panelModelAvailable && s.containingPanel != null) {
      return MangaCropChoice.panel;
    }
    if (s.textAreaRect != null) return MangaCropChoice.textArea;
    return MangaCropChoice.wholePage;
  }

  /// 这个取景方式此刻有没有可用的框（没有所在分镜就不给「所在分镜」）。
  bool isCropChoiceAvailable(MangaCropChoice choice) {
    switch (choice) {
      case MangaCropChoice.panel:
        // 「所在分镜」是分镜模型的结论：模型没下好时宿主即便给了框也不当分镜用。
        return panelModelAvailable && cropSuggestions?.containingPanel != null;
      case MangaCropChoice.textArea:
        return cropSuggestions?.textAreaRect != null;
      case MangaCropChoice.wholePage:
      case MangaCropChoice.custom:
      case MangaCropChoice.none:
        return true;
    }
  }

  /// 某个取景方式对应的归一化框；「不要」为 null。
  Rect? cropRectFor(MangaCropChoice choice) {
    switch (choice) {
      case MangaCropChoice.wholePage:
        return kMangaWholePageRect;
      case MangaCropChoice.panel:
        return cropSuggestions?.containingPanel ?? kMangaWholePageRect;
      case MangaCropChoice.textArea:
        return cropSuggestions?.textAreaRect ?? kMangaWholePageRect;
      case MangaCropChoice.custom:
        return customCropRect;
      case MangaCropChoice.none:
        return null;
    }
  }

  Rect? get cropRect => cropRectFor(cropChoice);

  void selectCropChoice(MangaCropChoice choice) {
    if (locked || choice == cropChoice || !isCropChoiceAvailable(choice)) {
      return;
    }
    // 切到「自定义」：从眼前这个框接着调，而不是跳回上一次的自定义框。
    if (choice == MangaCropChoice.custom) {
      customCropRect = cropRect ?? customCropRect;
    }
    cropChoice = choice;
    _notify();
  }

  /// 用户在图上动过框（拖新框 / 平移 / 调大小 / 键盘微调）→ 自动切到「自定义」；
  /// Tab 切到的分镜若恰好是所在分镜，就记成「所在分镜」而不是一个等价的自定义框。
  void setCropRect(Rect rect, {bool fromPanelCycle = false}) {
    if (locked) return;
    final Rect? containing = cropSuggestions?.containingPanel;
    if (fromPanelCycle && containing != null && _sameRect(rect, containing)) {
      cropChoice = MangaCropChoice.panel;
    } else {
      customCropRect = rect;
      cropChoice = MangaCropChoice.custom;
    }
    _notify();
  }

  static bool _sameRect(Rect a, Rect b) =>
      (a.left - b.left).abs() < 1e-6 &&
      (a.top - b.top).abs() < 1e-6 &&
      (a.right - b.right).abs() < 1e-6 &&
      (a.bottom - b.bottom).abs() < 1e-6;

  /// 全屏框选页「×」用：进页时记下、放弃时还原。
  ({MangaCropChoice choice, Rect custom}) snapshotCrop() =>
      (choice: cropChoice, custom: customCropRect);

  void restoreCrop(({MangaCropChoice choice, Rect custom}) snapshot) {
    cropChoice = snapshot.choice;
    customCropRect = snapshot.custom;
    _notify();
  }

  /// 下载分镜模型：显示进度，完成后重新拿建议框并切到「所在分镜」。
  ///
  /// 这次安装被别处（设置页「取消」等）取消时以 [ModelAssetCancelled] 结束，算
  /// [PanelModelDownloadOutcome.cancelled]，不当失败。
  Future<PanelModelDownloadOutcome> downloadPanelModel() async {
    final AdvancedMiningMangaImageSection? section = mangaSection;
    final Stream<int> Function()? download = section?.downloadPanelModel;
    if (section == null || download == null || downloadingPanelModel) {
      return PanelModelDownloadOutcome.notStarted;
    }
    downloadedBytes = 0;
    _notify();
    final Completer<PanelModelDownloadOutcome> done =
        Completer<PanelModelDownloadOutcome>();
    _downloadSub = download().listen(
      (int received) {
        downloadedBytes = received;
        _notify();
      },
      onError: (Object e, StackTrace stack) {
        if (done.isCompleted) return;
        if (e is ModelAssetCancelled) {
          done.complete(PanelModelDownloadOutcome.cancelled);
          return;
        }
        fushiDebugPrint('AdvancedMining.downloadPanelModel: $e\n$stack');
        done.complete(PanelModelDownloadOutcome.failed);
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete(PanelModelDownloadOutcome.installed);
        }
      },
      cancelOnError: true,
    );
    final PanelModelDownloadOutcome outcome = await done.future;
    _downloadSub = null;
    if (_disposed) return outcome;
    downloadedBytes = null;
    if (outcome != PanelModelDownloadOutcome.installed) {
      _notify();
      return outcome;
    }
    panelModelAvailable = true;
    final MangaCropSuggestions? fresh = await _guard<MangaCropSuggestions?>(
      section.loadSuggestions,
      'loadSuggestions',
    );
    if (_disposed) return outcome;
    if (fresh != null) cropSuggestions = fresh;
    if (cropSuggestions?.containingPanel != null) {
      cropChoice = MangaCropChoice.panel;
    }
    _notify();
    return outcome;
  }

  // ───────────────────────────── 静态截图（galgame） ─────────────────────────────

  /// 冻结的那一帧（[AdvancedMiningStillImageSection.loadImage]）；null 且不在加载 =
  /// 抓不到。
  Uint8List? stillImageBytes;
  bool stillImageLoading = false;

  Future<void> _loadStill() async {
    final AdvancedMiningStillImageSection? section = stillSection;
    if (section == null) return;
    stillImageLoading = true;
    _notify();
    final Uint8List? bytes = await _guard<Uint8List?>(
      section.loadImage,
      'loadStill',
    );
    if (_disposed) return;
    stillImageBytes = bytes == null || bytes.isEmpty ? null : bytes;
    stillImageLoading = false;
    _notify();
  }

  // ───────────────────────────── 打码 ─────────────────────────────

  /// 卡图上的打码区域（相对**未裁切**的原图 / 那一帧，见 [MiningMosaicRegion]）。
  ///
  /// 漫画与裁切共存：打码坐标不随取景框变，先打码再裁，取景框改了已打的码照样落在
  /// 原位（框外的码自然被裁掉）。
  List<MiningMosaicRegion> mosaicRegions = const <MiningMosaicRegion>[];

  /// Galgame 静态截图分区的「全图打码」开关（可逆模糊：鼠标移到卡片图片上取消打码、
  /// 点击图片照常走放大层，不破坏原图也不强制将动图 / 视频片段降为静图）。
  bool blurStillImage = false;

  /// 此刻的图片选择能不能局部马赛克打码：漫画选了「不要」时不能；视频选了任一图片
  /// 方式且取得到帧就能——动图 / 片段打了码由宿主降级为「字幕开头」静帧（逐帧打码
  /// 做不到所见即所得），对话框里如实提示（[mosaicForcesStill]）。Galgame 静态截图
  /// 分区已改用「全图打码」（[blurStillImage]），不再走局部马赛克。
  bool get mosaicApplicable {
    if (mangaSection != null) return cropChoice != MangaCropChoice.none;
    if (videoSection != null) {
      return videoImageMode != null &&
          videoSection!.frameAt != null &&
          mosaicFrameMs != null;
    }
    return false;
  }

  /// 视频打码对着哪一帧（播放器轴毫秒）：静态方式 = 那一帧（含逐帧挪动）；动图 / 片段
  /// = 降级后会出的「字幕开头」那一帧（没有就退查词时画面）。null = 没有可打码的帧。
  int? get mosaicFrameMs {
    final VideoMiningImageMode? mode = videoImageMode;
    final AdvancedMiningVideoImageSection? section = videoSection;
    if (mode == null || section == null) return null;
    if (mode.isStill) return stillFrameMs;
    return section.subtitleStartMs ?? section.lookupFrameMs;
  }

  /// 视频选的是动图 / 片段：打了码会改出静图（对话框据此提示）。
  bool get mosaicForcesStill {
    final VideoMiningImageMode? mode = videoImageMode;
    return videoSection != null && mode != null && !mode.isStill;
  }

  /// 整组替换（打码编辑页「完成」时交回）。
  void setMosaicRegions(List<MiningMosaicRegion> regions) {
    if (locked) return;
    mosaicRegions = List<MiningMosaicRegion>.unmodifiable(regions);
    _notify();
  }

  void clearMosaic() {
    if (locked || mosaicRegions.isEmpty) return;
    mosaicRegions = const <MiningMosaicRegion>[];
    _notify();
  }

  void setBlurStillImage(bool value) {
    if (locked || blurStillImage == value) return;
    blurStillImage = value;
    _notify();
  }

  // ───────────────────────────── 默认值 / 产出 ─────────────────────────────

  /// 打开时选中的卡组：设置里的卡组；还没选过而 Anki 已给出卡组列表时取第一个
  /// （对话框里总要显示一个确定的目标，主按钮才能写「制卡到 …」）。
  String? get _initialDeckName {
    final AdvancedMiningDeckSection? deck = deckSection;
    if (deck == null) return null;
    return deck.defaultDeckName ??
        (deck.decks.isEmpty ? null : deck.decks.first);
  }

  /// 入口按钮的制卡方案（一键「+」为空）。
  MiningRequestOverrides get _preset =>
      capabilities.preset ?? const MiningRequestOverrides();

  bool get _presetOmitsAudio => audioSection != null && _preset.omitAudio;

  /// 打开 / 恢复默认时选中的图片方式：方案不要图片就是「不要」；方案不要音频而设置是视频片段
  /// 时退回不依赖音频的方式（同 [setOmitAudio]）。
  VideoMiningImageMode? get _defaultVideoImageMode {
    if (_preset.omitImage) return null;
    return _initialVideoImageMode == VideoMiningImageMode.videoClip &&
            _presetOmitsAudio
        ? _fallbackWithoutClip()
        : _initialVideoImageMode;
  }

  void _initDefaults() {
    deckName = _initialDeckName;
    setDeckAsDefault = false;
    omitAudio = _presetOmitsAudio;
    audioStartDeltaMs = 0;
    audioEndDeltaMs = 0;
    audioSource = audioSection?.sources?.defaultPick;
    _stillDeltaMs.clear();
    final AdvancedMiningVideoImageSection? video = videoSection;
    if (video != null) {
      final List<VideoMiningImageMode> modes = availableImageModes;
      _initialVideoImageMode = modes.contains(video.defaultMode)
          ? video.defaultMode
          : (modes.isEmpty ? null : modes.first);
      videoImageMode = _defaultVideoImageMode;
    }
    panelModelAvailable = mangaSection?.panelModelAvailable ?? false;
    final AdvancedMiningFieldsSection? fields = fieldsSection;
    visibleFields = fields == null
        ? <String>{}
        : <String>{
            for (final AdvancedMiningField f in fields.fields)
              if (fields.visibleFields.contains(f.name)) f.name,
          };
  }

  /// 「恢复为一键制卡的默认」：所有选择回到打开时的值，句子上下文回到打开时的快照。
  Future<void> resetToDefaults() async {
    if (locked) return;
    unawaited(stopPreview());
    unawaited(stopWordAudioPreview());
    deckName = _initialDeckName;
    setDeckAsDefault = false;
    wordAudioIndex = _initialWordAudioIndex;
    omitAudio = _presetOmitsAudio;
    audioStartDeltaMs = 0;
    audioEndDeltaMs = 0;
    audioSource = audioSection?.sources?.defaultPick;
    _stillDeltaMs.clear();
    videoImageMode = _defaultVideoImageMode;
    mosaicRegions = const <MiningMosaicRegion>[];
    blurStillImage = false;
    // 手改的字段回到预填值 = 回到按映射自动生成（显示哪些字段是用户的长期偏好，不还原）。
    for (final MapEntry<String, TextEditingController> e
        in _fieldControllers.entries) {
      e.value.text = prefillOf(e.key);
    }
    if (mangaSection != null && !mangaLoading) {
      cropChoice = isCropChoiceAvailable(_initialCropChoice)
          ? _initialCropChoice
          : MangaCropChoice.wholePage;
      customCropRect = cropRectFor(cropChoice) ?? kMangaWholePageRect;
    }
    prevAtMax = false;
    nextAtMax = false;
    _notify();
    if (sentenceSection != null &&
        _snapped &&
        !(contextLocked ?? false) &&
        (prev.length != _snapPrev || next.length != _snapNext)) {
      busy = true;
      try {
        await restoreSentenceSnapshot();
        await refreshSentences();
      } finally {
        busy = false;
      }
    }
    await refreshAudioWindow();
  }

  /// 把用户的选择编码成这一张卡的覆盖项。没改动的维度一律不写（null / 0 / false），
  /// 宿主按自己的设置走——这样「什么都没动直接确认」与一键「+」完全等价。
  ///
  /// 例外：漫画分区存在时**总是**带裁切（整页也带 0,0,1,1）。用户打开了取景并确认，
  /// 就是对这张图做了明确选择；宿主据此压过「一键制卡默认裁到分镜」设置，否则用户
  /// 选了「整页」却被宿主默认裁成分镜。
  MiningRequestOverrides buildOverrides() {
    final AdvancedMiningDeckSection? deck = deckSection;
    final String? chosenDeck = deck == null ? null : deckName;
    final AdvancedMiningVideoImageSection? video = videoSection;
    final AdvancedMiningMangaImageSection? manga = mangaSection;

    bool omitImage = false;
    String? modeWire;
    int? coverFrame;
    if (video != null) {
      final VideoMiningImageMode? mode = videoImageMode;
      if (mode == null) {
        omitImage = true;
      } else {
        // 与「打开时选中的方式」比，而不是直接与设置比：设置里的方式在这里不可用时
        // （例如模板不支持片段），对话框会退到别的方式——那是宿主一键制卡本来也会
        // 退到的结果，用户没动就不该写覆盖。设置里的方式可用时两者相同。
        if (mode != _initialVideoImageMode) modeWire = mode.wireName;
        if (mode.isStill && (_stillDeltaMs[mode] ?? 0) != 0) {
          coverFrame = stillFrameMs;
        }
      }
    }

    MiningImageCrop? crop;
    if (manga != null) {
      final Rect? rect = cropRect;
      if (cropChoice == MangaCropChoice.none) {
        omitImage = true;
      } else if (rect != null && !mangaLoading) {
        // 预选建议算不出来（检测失败 / 读不到尺寸）不影响用户自己框的范围。
        crop = MiningImageCrop(
          pageIndex: manga.pageIndex,
          left: rect.left,
          top: rect.top,
          right: rect.right,
          bottom: rect.bottom,
        ).clamped();
      }
    }

    // 只在此刻的图片选择能打码时带上（视频切到动图 / 片段、漫画选了「不要」时已打的
    // 码不生效，对话框里有提示）。
    final List<MiningMosaicRegion> mosaic = !omitImage && mosaicApplicable
        ? mosaicRegions
        : const <MiningMosaicRegion>[];

    final bool audio = audioSection != null;
    final SentenceAudioSourcePick? sourceDefault =
        audioSection?.sources?.defaultPick;
    final MiningRequestOverrides preset = _preset;
    return MiningRequestOverrides(
      deckName: chosenDeck != null && chosenDeck != deck?.defaultDeckName
          ? chosenDeck
          : preset.deckName,
      // 对话框没给的分区，方案的选择照旧生效。
      omitAudio: audio ? omitAudio : preset.omitAudio,
      audioStartDeltaMs: audio ? audioStartDeltaMs : 0,
      audioEndDeltaMs: audio ? audioEndDeltaMs : 0,
      // 与设置里的来源相同就不写：没动 = 一键「+」。
      audioSource: !omitAudio && audioSource != sourceDefault
          ? audioSource?.wireName
          : null,
      omitImage: video != null || manga != null ? omitImage : preset.omitImage,
      videoImageMode: modeWire,
      coverFrameAtMs: coverFrame,
      crop: crop,
      mosaic: mosaic,
      blurImage:
          !omitImage &&
          stillSection != null &&
          stillImageBytes != null &&
          blurStillImage,
      fieldValues: editedFieldValues,
      fieldTemplates: preset.fieldTemplates,
      noteTypeName: preset.noteTypeName,
      cardType: preset.cardType,
    );
  }
}
