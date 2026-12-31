import 'dart:async';
import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;
import 'package:meta/meta.dart';
import 'anki_media_dedup.dart';
import 'anki_models.dart';
import 'anki_note_handle.dart';
import 'anki_settings_store.dart';
// 没装配时的默认设置存储按宿主分：Flutter app / 测试走 SharedPreferences，纯 Dart 宿主（无头
// 服务端）没有 SharedPreferences，落到 stub，由宿主自己传 `settingsStore`。本文件因此零 Flutter，
// 可进 fushi_anki_core 子 barrel。
import 'default_anki_settings_store_stub.dart'
    if (dart.library.ui) 'default_anki_settings_store_flutter.dart';
import 'anki_note_type_definition.dart';
import 'anki_synchronized_clip_template.dart';
import 'card_source_link.dart';
import 'fushi_field_role.dart';
import 'lapis_note_type.dart';
import 'anki_note_composer.dart';
import 'main_definition_swap.dart';
import 'mined_note_meta.dart';
import 'mined_note_overwrite.dart';
import 'mining_field_mappings.dart';
import 'mining_request_overrides.dart';

export 'anki_settings_store.dart';
export 'anki_note_composer.dart'
    show
        AudioFetchOutcome,
        RenderedMinedFields,
        kAnkiInlineVideoCoverExtensions,
        kAnkiVideoCoverExtensions,
        coverMediaRef,
        inlineVideoCoverHtml,
        inlineVideoSentenceAudioHtml,
        isAnkiInlineVideoCover,
        synchronizedVideoReplayHtml;

/// 在一张卡的异步调用链里固定后端读取的设置。保留原始设置，由后端对本次
/// payload 的覆盖项执行一次 forRequest。别的请求、别的后端仍然读自己的设置。
final class AnkiMiningSettings {
  AnkiMiningSettings(this.backend, this.settings, this._options);

  final BaseAnkiRepository backend;
  final AnkiSettings settings;
  static final Object _key = Object();

  static AnkiMiningSettings? get _active {
    final Object? settings = Zone.current[_key];
    return settings is AnkiMiningSettings ? settings : null;
  }

  // 各装饰层以自身为键保存本次选择。补发、后续请求离开该作用域后都要重新读取。
  final Map<Object, Object> _options;

  static Object? forLayer(Object layer) => _active?._options[layer];

  static AnkiSettings? forBackend(BaseAnkiRepository backend) {
    final AnkiMiningSettings? active = _active;
    return active != null && identical(active.backend, backend)
        ? active.settings
        : null;
  }

  bool hasTarget(Map<String, String> fields) {
    // 目标只受本次覆盖项影响，不要为了本地预检再编解码整份词典内容与媒体。
    final String? overrides = fields[MiningRequestOverrides.wireKey];
    final String selection = jsonEncode(<String, String>{
      if (overrides != null) MiningRequestOverrides.wireKey: overrides,
    });
    return backend.prepareMiningTarget(settings, selection).failure == null;
  }

  T run<T>(T Function() body) =>
      runZoned(body, zoneValues: <Object, Object>{_key: this});

  /// 自动补发的是以前入队的卡，不能带上触发补发的这一张的设置。
  static T detached<T>(T Function() body) => Zone.current[_key] == null
      ? body()
      : runZoned(body, zoneValues: <Object, Object?>{_key: null});
}

abstract class BaseAnkiRepository with AnkiNoteComposer {
  /// [settingsStore] 为 null 时用进程（isolate）级装配点 [defaultSettingsStore]。
  BaseAnkiRepository({AnkiSettingsStore? settingsStore})
    : _settingsStore = settingsStore;

  /// 进程级装配点：app 在每个 entry point（主 app / `:popup` / 悬浮词典）打开
  /// Drift 库后换成 Drift 实现；没装配（测试、没有 Drift 库的宿主）时是
  /// SharedPreferences 实现，行为与迁移前一致。纯 Dart 宿主没有默认存储，构造时必须传
  /// `settingsStore`（见 [createDefaultAnkiSettingsStore]）。
  static AnkiSettingsStore defaultSettingsStore =
      createDefaultAnkiSettingsStore();

  final AnkiSettingsStore? _settingsStore;

  /// 本实例实际读写的设置存储（每次取值都解析，装配点后换也立即生效）。
  @protected
  AnkiSettingsStore get settingsStore => _settingsStore ?? defaultSettingsStore;

  /// 载入期一次性迁移（W2-2）：把存量用户卡模板里的音频旧别名
  /// `{sasayaki-audio}` 就地改写为 `{sentence-audio}`（两者从来渲染同一个值，
  /// 改写零语义变化），命中即回写持久层。幂等：改写后源串不再含旧 token。
  /// 旧字面量只允许活在这一处迁移代码里——渲染器/枚举/诊断均已不再受理别名。
  /// 清理条件：无（设置串整份存在单个键里、无版本阶梯，载入期改写即是它的迁移通道）。
  static const String _legacySentenceAudioAlias = '{sasayaki-audio}';

  /// 载入期一次性迁移：存量配置里 `MiscInfo` 的映射**一字不差**还是旧出厂默认
  /// （纯标题、标题+时间、标题+时间+独立链接）时，改为标题自身作为来源链接，
  /// 同时保留片段时间（见 [LapisNoteType]）。
  ///
  /// 为什么只认「等于旧默认」：这等价于「用户从没碰过这个字段」，补齐是在替他
  /// 跟进出厂默认。凡是被改过的值——清空、换成别的占位符、或自己拼过别的
  /// 组合——一律不动，不覆盖用户意图。不会修改已经导出的旧卡。
  /// 幂等：改写后值不再等于旧默认。清理条件：无（设置串无版本阶梯，
  /// 载入期改写即是它的迁移通道，与上面的别名改写同构）。
  static const String _legacyMiscInfoMapping = '{document-title}';
  static const String _miscInfoMappingWithClipTime =
      '{document-title} {clip-timestamp}';
  static const String _miscInfoMappingWithSource =
      '{document-title} {clip-timestamp} {source-link}';
  static const String _miscInfoMappingWithLinkedTitle =
      kFushiSourceDefaultMapping;

  /// 读原始设置 JSON 的**唯一通道**：载入期迁移（W2-2 别名改写 + MiscInfo 补片段
  /// 时间窗）都收敛在这里，改写结果经 [store] 回写——换成 Drift 存储后照样生效。
  /// （W2-7 旧 SP 键搬移属于 SP 存储自身，见 [SharedPreferencesAnkiSettingsStore]。）子类若覆写 [loadSettings]（AnkiDroid 的
  /// legacy deck 迁移）也必须经由本方法取原始串，否则迁移被绕过。返回 null = 从未存过。
  ///
  /// 顺序有意：别名改写只把 `{sasayaki-audio}` 换成 `{sentence-audio}`，不可能凭空
  /// 造出或抹掉 `{document-title}`，故两条迁移互不干扰；但必须先改写再补 MiscInfo，
  /// 否则 `replaceAll` 会作用在已重编码的串上、把后一步的结果覆盖掉。
  @protected
  Future<String?> readSettingsJson(AnkiSettingsStore store) async {
    String? raw = await store.read();
    if (raw != null && raw.contains(_legacySentenceAudioAlias)) {
      raw = raw.replaceAll(_legacySentenceAudioAlias, '{sentence-audio}');
      await store.write(raw);
    }
    if (raw != null) {
      final String? upgraded = upgradeMiscInfoMapping(raw);
      if (upgraded != null) {
        await store.write(upgraded);
        raw = upgraded;
      }
    }
    return raw;
  }

  /// 精确旧默认 → [_miscInfoMappingWithSource] 的纯改写。
  /// 返回改写后的 JSON 串；**不需要改写时返回 `null`**（调用方据此决定要不要回写
  /// 持久层，避免每次启动都白写一遍）。
  ///
  /// 串不可解析 / 结构不对时同样返回 `null`：迁移不是校验器，损坏串该由既有的
  /// [loadSettings] try-catch 报告并退回默认设置，这里静默跳过不改变那条诊断路径。
  @visibleForTesting
  static String? upgradeMiscInfoMapping(String raw) {
    // 廉价前置门，与上面别名迁移的 `raw.contains(...)` 同一模式：loadSettings 在制卡 /
    // 查重 / 反查的热路径上被反复调用，settings 串含 availableDecks|availableNoteTypes
    // 可以很大。没有这一行，迁移完成后每次调用都要白解析一整份 JSON（叠加 loadSettings
    // 自己那次 = 解析两遍）。
    //
    // 门必须是**整个键值对**而不是裸 `{document-title}`：新值里也含那个子串，只判子串
    // 的话已迁移的用户仍会每次解析，门等于没加。形态依据是 `saveSettings` 恒用
    // `jsonEncode`（无空格）；万一哪天形态变了，最坏结果是这条迁移不触发（用户手动改
    // 一次映射），不会误改也不会崩——真正的判据仍是下面的结构化比较。
    if (!raw.contains('"MiscInfo":"$_legacyMiscInfoMapping"') &&
        !raw.contains('"MiscInfo":"$_miscInfoMappingWithClipTime"') &&
        !raw.contains('"MiscInfo":"$_miscInfoMappingWithSource"')) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final Object? mappings = decoded['fieldMappings'];
    if (mappings is! Map) return null;
    if (mappings['MiscInfo'] != _legacyMiscInfoMapping &&
        mappings['MiscInfo'] != _miscInfoMappingWithClipTime &&
        mappings['MiscInfo'] != _miscInfoMappingWithSource)
      return null;
    mappings['MiscInfo'] = _miscInfoMappingWithLinkedTitle;
    return jsonEncode(decoded);
  }

  Future<AnkiSettings> loadSettings() async {
    final AnkiSettings? frozen = AnkiMiningSettings.forBackend(this);
    if (frozen != null) return frozen;
    final String? raw = await readSettingsJson(settingsStore);
    if (raw == null) return const AnkiSettings();
    try {
      return AnkiSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e, stack) {
      fushiDebugPrint('BaseAnkiRepository.loadSettings: $e\n$stack');
      return const AnkiSettings();
    }
  }

  Future<void> saveSettings(AnkiSettings settings) =>
      settingsStore.write(jsonEncode(settings.toJson()));

  Future<AnkiSettings> updateSettings(
    AnkiSettings Function(AnkiSettings) transform,
  ) async {
    final current = await loadSettings();
    final updated = transform(current);
    await saveSettings(updated);
    return updated;
  }

  Future<AnkiFetchResult> fetchConfiguration();

  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  });

  /// TODO-270 D：覆盖一张**已存在**的 Fushi 制卡（[note]）的字段，用同一字段
  /// 渲染链路从 [rawPayloadJson]+[context] 生成 fields 后按 id 覆盖（不新增卡片、
  /// 不查重）。供「刚制完卡又点 ✓」时真实 update 上一张卡片，而非删旧建新。
  ///
  /// **默认实现 = 优雅降级**：基类返回 [MineResult.error]，说明该后端暂不支持覆盖。
  /// 只有能按 id 覆盖字段的后端（[AnkiConnectRepository]）才覆写它做真实更新；
  /// 不能覆写的后端（AnkiMobile 等）继承默认降级（万一被调用也不崩、返回明确失败）。
  ///
  /// 句柄的收藏不是后端此刻那份、或收藏不明（旧数据）时，覆写的后端必须回
  /// [AnkiErrorCode.noteCollectionChanged]、不碰任何笔记（拍板台 pr5240a）。
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => MineOutcome.failure(
    'This Anki backend does not support overwriting a mined card.',
  );

  /// TODO-614：按「与查重同一条件」反查一张可被覆写的**已存在**笔记的句柄。
  ///
  /// 仅当用户把 [AnkiSettings.overwriteScope] 设为 [AnkiOverwriteScope.all] 时才真正
  /// 查询；为 [AnkiOverwriteScope.latest]（默认）时一律返回 `null`——弹窗只覆写本会话
  /// 最近一张（旧行为，Never break userspace）。返回非空句柄时，弹窗据此把更早的卡也
  /// 标记为「最新可改」第三态、点 ✓↩ 走 [updateMinedNote] 按句柄覆写。
  ///
  /// **默认实现 = 优雅降级**：基类恒返回 `null`，表示该后端拿不到可覆写的 note id。
  /// 只有能按内容反查真实 note id 的后端（[AnkiConnectRepository]）才覆写它。AnkiDroid
  /// 后端（只回 bool）继承默认降级，scope=all 对它仍不可覆写更早卡，与现状一致。
  Future<AnkiNoteHandle?> findOverwriteTargetNote(
    String expression,
    String reading,
  ) async => null;

  /// TODO-1007/1008：按「与查重同一条件」（第一字段=expression）反查 Anki 中**所有**
  /// 已存在的同词卡，返回它们的 [MinedNoteRef]（句柄 + 一行预览），**不受
  /// [AnkiSettings.overwriteScope] 影响**——这是「别处/上次会话建的卡也要能被发现并操作」
  /// 的根因修复入口。与 [findOverwriteTargetNote]（只在 scope=all 时回最近一张）不同，
  /// 本方法恒尝试反查全部命中，交给宿主弹操作选择（命中多张让用户选哪张、点 ✓ 弹三选）。
  ///
  /// 返回顺序：note id 降序（最近的在前），便于宿主默认高亮最近一张。查询失败 / 拿不到
  /// id 时返回空列表（fail-soft，绝不让探测把制卡链路搞崩）。
  ///
  /// **默认实现 = 优雅降级**：基类返回空列表。两后端各自覆写（AnkiConnect 经 findNotes +
  /// notesInfo，AnkiDroid 经 ContentProvider findDuplicateNotes → NoteInfo.getId）。
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) async => const <MinedNoteRef>[];

  /// [findMatchingNotes] 的制卡方案版（与 [isDuplicateFor] 同一判据）：制卡方案按钮已制卡
  /// 时的操作单（覆写 / 新增 / 查看）要列的是**这种卡**的同词卡。默认实现同
  /// [isDuplicateFor]：不改身份就是 [findMatchingNotes]，问不了就空列表。
  Future<List<MinedNoteRef>> findMatchingNotesFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async => overrides == null || !overrides.changesNoteIdentity
      ? findMatchingNotes(expression, reading)
      : const <MinedNoteRef>[];

  /// 这个后端能不能回读 Anki、核对「某张卡现在到底还在不在」。
  ///
  /// `true`（AnkiConnect / AnkiDroid）：[isDuplicate] 每次都真问 Anki，用户在 Anki 里
  /// 删掉的卡下一次查词就自动变回「可制卡 +」；[findMatchingNotes] 查不到就等于真的没有。
  ///
  /// `false`（AnkiMobile）：`anki://x-callback-url` 一个回读 collection 的入口都没有，
  /// 「已制卡 ✓」只能建立在本机账本上（`AnkiMobileMinedLedger`），于是
  /// [findMatchingNotes] 恒空**不代表这张卡不在 Anki 里**。在这种后端上把「查不到」
  /// 推断成「已被删、直接重制」是错的（可能默默制出第二张重复卡），也不能把账本里的
  /// ✓ 继续当成真值——编排层必须改成让用户裁决（`runAnkiMinedCardAction`），并用
  /// [forgetMinedCard] 接住用户的答案。
  bool get canVerifyExistingCards => true;

  /// 这个后端每加一张卡是不是都要**切到另一个 app**（AnkiMobile 的
  /// `anki://x-callback-url/addnote`：拉起 AnkiMobile，加完再 `x-success` 跳回）。
  ///
  /// 待发制卡队列据此决定补发方式：`false` 的后端可以在后台自动、连续补发；
  /// `true` 的后端绝不能自动补发（用户只是切回 Fushi，就会被莫名其妙拉去
  /// AnkiMobile），只能由用户显式点「全部发送」，并且一次只发一张、等跳回再发下一张。
  bool get switchesAppPerNote => false;

  /// 用户声明「这张卡我已经在 Anki 里删了」→ 划掉本地的「已制卡」记录，让 ✓ 变回 +。
  ///
  /// 只有 [canVerifyExistingCards] 为 `false` 的后端需要它（也只有它们覆写）：能回读
  /// Anki 的后端不存在「本地记录与 Anki 不一致」这件事，下一次查词就自我纠正了。
  ///
  /// 返回是否真的划掉了（本来就没有记录 / 后端不需要 → `false`）。
  Future<bool> forgetMinedCard(String expression) async => false;

  /// 反馈 JNyykxvuY9：这个后端能不能按 note id **删掉**一张已制卡（制卡成功提示上的
  /// 「撤销」、已制卡 ✓ 对话框里的「从 Anki 删除这张卡」）。
  ///
  /// `true`：AnkiConnect（`deleteNotes`）、AnkiDroid（ContentProvider 删 note）、
  /// Fushi 复习（Rust 核心删笔记，走同步墓碑）。`false`（默认）：AnkiMobile 只有
  /// `anki://x-callback-url/addnote`，没有删卡入口；转发到互联主机的仓库也不删——
  /// 界面据此不出「撤销」/「删除」按钮，而不是出一个点了只会失败的按钮。
  bool get canDeleteMinedNotes => false;

  /// 删掉 [note]（连同它的卡片）。返回 `true` = 删了，`false` = 后端明确回答
  /// 这张 note 已不存在。后端不可达 / 出错照抛（调用方据此提示「删除失败」，不能把
  /// 「问不到」当成「删掉了」）；句柄的收藏不是此刻那份（或不明）抛
  /// [AnkiNoteCollectionMismatch]、不删任何笔记。[canDeleteMinedNotes] 为 `false` 的
  /// 后端调用即抛 [UnsupportedError]。
  Future<bool> deleteMinedNote(AnkiNoteHandle note) async =>
      throw UnsupportedError('$runtimeType cannot delete notes');

  /// TODO-1007/1008：读取一张已存在 note（[note]）的现有字段（字段名 → 值），供
  /// note viewer 只读展示。两后端各自覆写（AnkiConnect `notesInfo` / AnkiDroid
  /// ContentProvider getNote）。note 不存在 / 后端不支持 / 句柄的收藏不是此刻那份
  /// （或不明）时返回 `null`——别的收藏里同号笔记的字段不是这张卡的。
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async => null;

  /// 带着 [overrides]（制卡方案按钮的覆盖项；null = 一键「+」）制的卡此刻会写进哪个牌组
  /// （全名）。与真正制卡同一套解析（[resolveRequestedDeck]），所以点名的牌组找不到时答的
  /// 是回落后的那个。null = 不知道（没选过牌组，或由已配对设备决定）。只读设置，不连后端。
  Future<String?> miningTargetDeckName(
    MiningRequestOverrides? overrides,
  ) async {
    final AnkiSettings settings = await loadSettings();
    return resolveRequestedDeck(settings, overrides?.deckName)?.name ??
        settings.selectedDeckName;
  }

  /// 拍板 b3m0LAqu-p：这个后端能不能把一张已制卡的主释义换成另一本词典的释义
  /// （[swapMainDefinition]）。要能按句柄读字段、只写部分字段：AnkiConnect / AnkiDroid /
  /// Fushi 复习可以；AnkiMobile（只有 addnote）、Anki 同步客户端与转发到配对设备的仓库
  /// 不行，界面据此不出这个入口。
  bool get canSwapMainDefinition => false;

  /// 只渲染主释义字段（字段名 → 值），媒体随渲染落库。[canSwapMainDefinition] 为
  /// `true` 的后端实现；映射里没有主释义字段、或 [note] 不是映射所属的那种笔记类型时抛
  /// [MainDefinitionSwapException]，不落媒体。
  @protected
  Future<Map<String, String>> renderMainDefinition(
    AnkiNoteHandle note,
    MainDefinitionRequest request,
  ) async => throw UnsupportedError('$runtimeType cannot swap main definition');

  /// 把 [note] 的主释义换成 [dictionary] 的释义，只写主释义字段（见
  /// [runMainDefinitionSwap]）。失败抛：[MainDefinitionSwapException] /
  /// [AnkiNoteCollectionMismatch] / 后端错误。[onWriting] 在写之前交出撤销记录，写入
  /// 报错时卡也可能已经变了。
  Future<MainDefinitionSwap> swapMainDefinition({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required String dictionary,
    required void Function(MainDefinitionSwap pending) onWriting,
  }) async => runMainDefinitionSwap(
    note: note,
    request: MainDefinitionRequest.parse(rawPayloadJson, dictionary),
    render: (MainDefinitionRequest request) =>
        renderMainDefinition(note, request),
    read: sourceNoteFields,
    write: writeSourceNoteFields,
    onWriting: onWriting,
  );

  /// 一张卡的笔记类型 [actual] 是不是 [settings] 的字段映射所属的那种；任一边读不出名字
  /// 时放行。候选卡按首字段名反查，别的类型只要首字段同名也会命中，整卡覆写与换主释义
  /// 写之前都要过这一关。
  @protected
  static bool isMappedNoteType(String? actual, AnkiSettings settings) {
    final String? target = settings.selectedNoteType?.name;
    return actual == null || target == null || actual == target;
  }

  /// 撤销 [swap]。主释义在那之后又被改过时抛（不覆盖），失败口径同 [swapMainDefinition]。
  Future<void> undoMainDefinitionSwap(MainDefinitionSwap swap) =>
      runMainDefinitionUndo(
        swap: swap,
        read: sourceNoteFields,
        write: writeSourceNoteFields,
      );

  /// 能不能覆写已有的卡并撤销（[overwriteMinedNoteUndoably]）：要能按句柄严格读整张卡、
  /// 只写部分字段，与 [canSwapMainDefinition] 是同一组能力。
  bool get canUndoOverwrite => canSwapMainDefinition;

  /// 严格读一张卡的全部字段：null = 卡已不在；问不到后端时抛（不同于 fail-soft 的
  /// [noteFields]）。
  Future<Map<String, String>?> readMinedNoteFields(AnkiNoteHandle note) =>
      sourceNoteFields(note);

  /// 只写 [fields] 点名的字段，其余原样留着。
  @protected
  Future<void> writeMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => writeSourceNoteFields(note, fields);

  /// [updateMinedNote] 加一份撤销记录（[runMinedNoteOverwrite]）。只在 [canUndoOverwrite]
  /// 时调用。
  Future<MinedNoteOverwriteResult> overwriteMinedNoteUndoably({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => runMinedNoteOverwrite(
    note: note,
    read: readMinedNoteFields,
    update: () => updateMinedNote(
      note: note,
      rawPayloadJson: rawPayloadJson,
      context: context,
    ),
  );

  /// 撤销 [overwrite]。失败抛：[MinedNoteUndoException] / [AnkiNoteCollectionMismatch] /
  /// 后端错误。
  Future<void> undoMinedNoteOverwrite(MinedNoteOverwrite overwrite) =>
      runMinedNoteOverwriteUndo(
        overwrite: overwrite,
        read: readMinedNoteFields,
        write: writeMinedNoteFields,
      );

  /// 只改 [fields] 点名的字段，写进去的就是给定的值（[runMinedNoteFieldEdit]）；返回撤销记录
  /// （交给 [undoMinedNoteOverwrite]），卡上本来就是这些值时为 null。只在 [canUndoOverwrite]
  /// 时调用。
  Future<MinedNoteOverwrite?> editMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => runMinedNoteFieldEdit(
    note: note,
    fields: fields,
    read: readMinedNoteFields,
    write: writeMinedNoteFields,
  );

  /// 严格读一张卡的牌组 / 标签 / 笔记类型：null = 卡已不在，或这个后端不提供；问不到
  /// 后端时抛。
  Future<MinedNoteMeta?> minedNoteMeta(AnkiNoteHandle note) async => null;

  /// 句柄核对（在 Dart 侧比对收藏的后端用；AnkiDroid 由 native 在同一次调用里比对）：
  /// [note] 收藏不明，或不是后端此刻的收藏 [current]，抛 [AnkiNoteCollectionMismatch]。
  @protected
  static void requireNoteCollection(AnkiNoteHandle note, String? current) {
    if (note.collection == null || note.collection != current) {
      throw AnkiNoteCollectionMismatch(
        handle: note,
        currentCollection: current,
      );
    }
  }

  /// [requireNoteCollection] 的失败结果版（覆写入口回 [MineOutcome]）。
  static MineOutcome noteCollectionChangedOutcome(
    AnkiNoteCollectionMismatch mismatch,
  ) => MineOutcome.failure(
    mismatch.toString(),
    errorCode: AnkiErrorCode.noteCollectionChanged,
    error: mismatch,
  );

  /// Updating an ordinary freshly mined card can capture another locator UUID.
  /// Retain the original note's identity, because field updates never add tags.
  /// Legacy notes have no source marker/link and are not silently migrated.
  ///
  /// [existingFields] 已由调用方读过时直接传入（覆盖链路本来就要读一遍现有字段，
  /// 见 [fieldsForOverwrite]），省一次 `notesInfo` 往返；为 null 时自己读。
  @protected
  Future<AnkiMiningContext> contextForExistingSourceNote(
    AnkiNoteHandle note,
    AnkiMiningContext context, {
    Map<String, String>? existingFields,
  }) async {
    final Map<String, String>? fields =
        existingFields ?? await noteFields(note);
    if (fields == null) throw const AnkiNoteUnreadableException();
    final Map<String, CardSourceLink> sources = <String, CardSourceLink>{
      for (final String field in fields.values)
        for (final CardSourceLink link in CardSourceLink.fromHtml(field))
          link.sourceId: link,
    };
    if (sources.length > 1) {
      throw StateError('Existing source identity is ambiguous');
    }
    if (sources.isEmpty) return context.withSourceLink(null);
    final CardSourceLink previous = sources.values.single;
    return context.withSourceLink(
      context.sourceLink?.withSourceId(previous.sourceId) ?? previous,
    );
  }

  /// Whether this backend can find, read and patch the note carrying a card's
  /// source link ([readSourceNote] / [patchSourceNote] /
  /// [prepareSourceNoteFields]). A backend that cannot (AnkiMobile only opens
  /// the app through x-callback URLs) leaves source review to a paired device
  /// that holds the same collection (`miningChainBase` in the app).
  bool get supportsSourceNotes => false;

  /// Whether the Anki this backend talks to is on this device right now
  /// (AnkiConnect answers, an AnkiDroid API app is installed, AnkiMobile's
  /// `anki://` scheme resolves). It must not open anything or ask the user.
  ///
  /// The app asks it only for a paired client that never chose where its
  /// cards go: with a local Anki present it keeps mining as before, without
  /// one it lets the user choose (decision pr5045a). Backends that need no
  /// external app keep the default `true`.
  Future<bool> probeLocalAnkiPresent() async => true;

  /// Whether this repository's notes live on a paired device it forwards to
  /// rather than on this device's own backend (configuration — settings,
  /// decks, field mappings — still reads the local backend). Decorators report
  /// their inner repository's answer, so callers ask the whole chain instead of
  /// checking the outermost runtime type.
  bool get forwardsToPairedDevice => false;

  /// Rebind [sourceId] to the paired device a saved draft came from. A
  /// repository that never forwards source notes cannot honour it.
  Future<void> bindSourcePeer(
    String sourceId,
    String peerUrl, {
    required String pairingIdentity,
  }) async => throw UnsupportedError(
    'Source notes are not forwarded to a paired device',
  );

  /// Prepare mapped fields/media for an explicit field-diff editor, rendered
  /// for the note [original] was read from (its [AnkiSourceNote.location]).
  /// Never adds a note or changes an existing note. Uploaded unused media may
  /// be cleaned by Anki's normal unused-media cleanup if the user cancels the
  /// editor.
  Future<Map<String, String>> prepareSourceNoteFields({
    required AnkiSourceNote original,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => throw UnsupportedError('Source note editing is unavailable');

  /// A source note handed back to this device's own backend must have been read
  /// here (or carry no location: decoded from the wire / a draft). A handle read
  /// on a paired device or in review is never written through local Anki.
  @protected
  void requireLocalSourceNote(AnkiSourceNote original) {
    final AnkiSourceNoteLocation? location = original.location;
    if (location != null && location is! LocalAnkiSourceNoteLocation) {
      throw StateError('The source note was read on another device');
    }
  }

  /// Candidate notes whose fields contain the source ID substring (see
  /// [CardSourceLink.searchQueryForSourceId]), as handles of the collection the
  /// lookup ran in. Must propagate backend failure instead of reporting "not
  /// found". Candidates are not identities: [readSourceNote] confirms each one
  /// by parsing its field hrefs.
  @protected
  Future<List<AnkiNoteHandle>> findSourceNoteCandidates(
    String sourceId,
  ) async => throw UnsupportedError('Source note lookup is unavailable');

  /// Fields of one candidate note for source identity checks. Returns `null`
  /// only when the note no longer exists; a backend/transport failure must
  /// throw. This is deliberately not [noteFields], whose fail-soft `null`
  /// (viewer convenience) would let a timeout masquerade as "note deleted".
  /// A handle from another collection throws [AnkiNoteCollectionMismatch].
  @protected
  Future<Map<String, String>?> sourceNoteFields(AnkiNoteHandle note) async =>
      throw UnsupportedError('Source note lookup is unavailable');

  @protected
  Future<void> writeSourceNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) async => throw UnsupportedError('Source note editing is unavailable');

  /// Resolve the single note carrying [sourceId] in a `fushi://source` href.
  /// A substring candidate that parses to a different (or no) source link is
  /// not a match; a candidate deleted between search and read is skipped.
  /// Backend failures propagate: "could not ask" is never reported as "gone".
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    CardSourceLink.validateSourceId(sourceId);
    final Set<AnkiNoteHandle> candidates = (await findSourceNoteCandidates(
      sourceId,
    )).toSet();
    final Map<AnkiNoteHandle, Map<String, String>> matches =
        <AnkiNoteHandle, Map<String, String>>{};
    for (final AnkiNoteHandle note in candidates) {
      if (note.noteId <= 0 || !note.hasKnownCollection) {
        throw const AnkiSourceNoteException('Invalid source note candidate');
      }
      final Map<String, String>? fields = await sourceNoteFields(note);
      if (fields == null) continue;
      final bool carriesSource = fields.values.any(
        (String field) => CardSourceLink.fromHtml(
          field,
        ).any((CardSourceLink link) => link.sourceId == sourceId),
      );
      if (carriesSource) matches[note] = fields;
    }
    if (matches.isEmpty) return null;
    if (matches.length != 1) {
      throw const AnkiSourceNoteException('Card source identity is not unique');
    }
    final MapEntry<AnkiNoteHandle, Map<String, String>> match =
        matches.entries.single;
    return AnkiSourceNote(
      sourceId: sourceId,
      note: match.key,
      fields: match.value,
      location: const LocalAnkiSourceNoteLocation(),
    );
  }

  /// Optimistic conflict check immediately before a partial field update.
  /// AnkiConnect exposes no atomic compare-and-swap operation; edits made in
  /// another Anki window between this check and write cannot be locked out.
  /// Untouched fields, tags and card scheduling are never submitted, except that
  /// [nsfwCover] ([AnkiMiningContext.nsfwCover]) adds [kAnkiNsfwTag] so the card
  /// templates mask the picture. The tag lands no later than the fields: a
  /// partial failure must not leave an unmasked picture behind.
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) async {
    if (fields.isEmpty) return;
    requireLocalSourceNote(original);
    final Map<String, String> patch = Map<String, String>.of(fields);
    final AnkiSourceNote? current = await readSourceNote(original.sourceId);
    // 句柄比对带收藏：用户切换了 Anki 应用 / profile 后，新那份收藏里即使有同号、
    // 同出处、字段一模一样的笔记（导入备份），也不是读到快照的那一条。收藏不明的旧
    // 快照（升级前存下的草稿 / 旧对端）以这次按出处找回为准（见 isRefoundAs）。
    if (current == null || !original.note.isRefoundAs(current.note)) {
      throw const AnkiSourceNoteException('Source note identity changed');
    }
    for (final String field in patch.keys) {
      if (!original.fields.containsKey(field) ||
          !current.fields.containsKey(field) ||
          current.fields[field] != original.fields[field]) {
        throw AnkiSourceNoteException('Source note field changed: $field');
      }
    }
    await writeSourceNoteFields(current.note, patch, nsfwCover: nsfwCover);
    // Never retry or restore the old snapshot after a mismatch: another editor
    // may already have saved a newer value. The caller retains its draft and
    // asks the user to resolve the conflict explicitly.
    final AnkiSourceNote? verified = await readSourceNote(original.sourceId);
    if (verified == null || !verified.note.sameNoteAs(current.note)) {
      throw const AnkiSourceNoteException(
        'Source note identity changed after writing',
      );
    }
    for (final MapEntry<String, String> entry in patch.entries) {
      if (verified.fields[entry.key] != entry.value) {
        throw AnkiSourceNoteException(
          'Source note field changed after writing: ${entry.key}',
        );
      }
    }
  }

  /// TODO-1007/1008：在 Anki 中打开 / 浏览 [note] 对应的卡片（AnkiConnect 用
  /// `guiBrowse(nid:<id>)`；AnkiDroid 用 ACTION_VIEW intent 跳 ContentProvider note）。
  /// 成功返回 `true`，后端不支持 / 失败 / 句柄的收藏不是此刻那份（或不明）返回
  /// `false`（不抛，供宿主据此提示）。
  ///
  /// **默认实现 = 优雅降级**：基类返回 `false`。
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async => false;

  /// BUG-3790：已制卡片住在哪（界面据此说「Anki」还是「Fushi 复习」）。
  MinedNoteHome get minedNoteHome => MinedNoteHome.anki;

  /// [openNoteInAnki] 在本后端是否可能成功。基类默认实现恒 `false`，与之同步默认
  /// 为 `false`；真实现了按 id 打开的后端覆写为 `true`。为 `false` 时「已存在的
  /// 卡片」不出「打开」按钮——点下去只能弹「打不开」。
  bool get canOpenMinedNote => false;

  /// BUG-2051：点 ↗「在 Anki 中打开**这个词**已有的卡」。
  ///
  /// 语义是「按词去 Anki 里看」，不是「按我们记下的某个 note id 去看」——后者要求
  /// 先反查一遍 id，而那条反查（按第一字段**名**查）与画 ✓ 的判据（Anki 内建第一
  /// 字段 checksum，跨笔记类型）根本不是一件事，于是出现「✓ 说已制卡、↗ 说没有卡」。
  /// 两条判据只能留一条。
  ///
  /// **默认实现**：没有原生「按词打开」能力的后端（AnkiDroid 只有按 note id 的
  /// deep link）走 [findMatchingNotes] + [openNoteInAnki]。这些后端的查重与反查
  /// 本来就限定同一笔记类型（AnkiDroid 的 `checkForDuplicates` / `findNotesByContent`
  /// 都传 `models:[当前笔记类型]`），两者同源，不存在本 bug；多张命中时打开**最近
  /// 一张**（note id 最大 = 创建时间最新），不再弹选择面板——↗ 的职责是「带我去看」，
  /// 挑哪张是 Anki 浏览器自己的事。
  Future<AnkiOpenWordOutcome> openWordInAnki(
    String expression,
    String reading,
  ) async {
    if (expression.isEmpty) return AnkiOpenWordOutcome.failed;
    final List<MinedNoteRef> matches = await findMatchingNotes(
      expression,
      reading,
    );
    if (matches.isEmpty) return AnkiOpenWordOutcome.noMatch;
    final AnkiNoteHandle newest = matches
        .map((MinedNoteRef m) => m.note)
        .reduce(
          (AnkiNoteHandle a, AnkiNoteHandle b) => a.noteId >= b.noteId ? a : b,
        );
    return await openNoteInAnki(newest)
        ? AnkiOpenWordOutcome.opened
        : AnkiOpenWordOutcome.failed;
  }

  /// BUG-1799：复核 [notes] 里哪些 note **已经不在 Anki 中了**（用户在 Anki 里删了卡）。
  ///
  /// 返回值口径是本方法的全部要害：**只返回「后端明确应答、且应答里没有这张 note」的句柄**。
  /// 收藏不明、或不是后端此刻那份收藏的句柄一律不返回——别的收藏里有没有同号笔记
  /// 说明不了这张卡在不在（拍板台 pr5240a）。
  /// 查询失败、后端不可达、后端不支持一律返回**空集**，而不是「全都当成已删除」——
  /// 调用方拿它去清「已制卡」标记，一旦把「问不到」误判成「已删除」，Anki 没开着就会
  /// 把满屏徽章全部清空，那比不复核更糟。这也是本方法返回**已删除集合**而不是
  /// `bool` / `Map<int,bool>` 的原因：`bool` 表达不了「不知道」这个第三态，
  /// 空集天然等于「没有任何一张被确认删除」。
  ///
  /// **默认实现 = 优雅降级**：基类恒返回空集（拿不到 note 存在性的后端 —— AnkiDroid
  /// 只回 bool 查重、AnkiMobile 只有 URL scheme —— 保持既有 latch 行为不变）。
  Future<Set<AnkiNoteHandle>> findDeletedNotes(
    Set<AnkiNoteHandle> notes,
  ) async => const <AnkiNoteHandle>{};

  Future<bool> isDuplicate(String expression, String reading);

  /// 按**这一次请求的制卡方案**查重（查词弹窗每颗制卡方案按钮各画各的 ✓，拍板台
  /// b1JDe8McbS）：方案换了卡组 / 笔记类型 / 第一字段模板时，「这张卡是否已存在」要按
  /// 它算（[AnkiSettings.forRequest]、[AnkiSettings.duplicateKeyFor]）。
  ///
  /// [overrides] 不改卡的身份（null / 只调音频画面）→ 就是 [isDuplicate]。
  ///
  /// **默认实现**：本后端没法按方案问（互联 / 串流对端、AnkiMobile 账本只记词形）→
  /// `false`，与 [isDuplicate] 的 fail-soft 同口径（画可点的 +，不谎报 ✓）。能问的后端
  /// （AnkiConnect / AnkiDroid）覆写；委派层原样转给里层。
  Future<bool> isDuplicateFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async => overrides == null || !overrides.changesNoteIdentity
      ? isDuplicate(expression, reading)
      : false;

  /// 反馈 JAEwvc6Lmr：[isDuplicate] 的**三态**版本——`true` / `false` 是后端明确
  /// 应答的结论，`null` = 这次**没问到**（后端不可达、未授权、collection 打不开、
  /// 处于不可达冷却窗……）。
  ///
  /// [isDuplicate] 的 `bool` 契约把「不知道」折成了 `false`（查词渲染路径要 fail-soft），
  /// 于是上层分不清「Anki 说没有」和「Anki 没开」，离线时只能一律画 +。离线已制卡缓存
  /// （app 层 `MinedExpressionCacheAnkiRepository`）靠这个第三态决定：问到了就用答案
  /// 刷新缓存，没问到才退回缓存。
  ///
  /// **默认实现**：直接转 [isDuplicate]，即「每次都算问到了」。这对答案不经网络 /
  /// 外部进程的后端（本机复习、AnkiMobile 本机账本）是如实的；会连不上的后端
  /// （AnkiDroid、AnkiConnect）覆写本方法，并让 [isDuplicate] = `probe ?? false`，
  /// 保证两条口径只有一份判据。
  Future<bool?> probeDuplicate(String expression, String reading) =>
      isDuplicate(expression, reading);

  /// 离线已制卡缓存的**作用域键**：同一个键下 [probeDuplicate] 的答案可互相替代。
  ///
  /// 键里必须带上决定查重结果的全部设置（后端种类、连接目标、笔记类型、查重范围
  /// 用到的卡组），换了其中任何一项，旧缓存就不能再拿来回答——那是另一个问题的答案。
  /// 返回 `null` = 本后端不做离线缓存（默认；没配好笔记类型时也返回 `null`）。
  Future<String?> minedCacheScope() async => null;

  /// 当前查重作用域（见 [minedCacheScope]）里**全部**笔记的第一字段原文，供离线缓存
  /// 在后端可达时整份刷新。
  ///
  /// 返回 `null` = 本后端不支持整份列出（默认）；后端可达但查询失败时**抛出**，
  /// 不返回空列表——空列表会被当成「Anki 里一张卡都没有」，把缓存清空。
  Future<List<String>?> listMinedFirstFields() async => null;

  /// Create [template] as a note type in the backend. Idempotent: returns
  /// `false` if a note type with that name already exists (no-op), `true` if
  /// newly created. Throws on backend failure (not-reachable, permission).
  Future<bool> createNoteType(AnkiNoteTypeTemplate template);

  /// Create a deck by [name]. Idempotent: returns `false` if it already
  /// exists, `true` if newly created. Throws on backend failure.
  Future<bool> createDeck(String name);

  // ── note type 模板读写（Lapis 客制化/备份/自动迁移）───────────────────────

  /// 本后端能否读取/覆写**已存在** note type 的卡模板与 styling。
  ///
  /// **默认 = false（优雅降级）**：AnkiDroid Content Provider 与 AnkiMobile
  /// 均无改已存在模板的 API（平台边界，非本仓可修），设置页据此隐藏 Lapis
  /// 样式客制化区。只有 [supportsNoteTypeEditing] 为 true 的后端
  /// （AnkiConnect）才覆写下面三个方法做真实读写。
  bool get supportsNoteTypeEditing => false;

  /// 读取名为 [modelName] 的 note type 完整定义（字段/卡模板/CSS），供备份
  /// 与漂移判定。模型不存在或后端不支持返回 `null`；后端可达性错误照抛
  /// （调用方决定提示还是静默跳过）。**默认实现 = 优雅降级**：返回 `null`。
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => null;

  /// 这一张卡实际要用的字段映射（已叠上 [overrides] 的笔记类型 / 字段模板），连同它
  /// 出自哪一处（[MiningFieldMappings.store]）。
  ///
  /// 制卡入口据此在**取媒体之前**判断「这张卡有没有字段要这段媒体」（句子音频抽取要
  /// 重编码，没人要就不抽），也据此提示「句子没有字段接」。映射必须出自**卡真正落进的
  /// 那一处**：落 Anki 读 Anki 的设置；落 Fushi 复习读复习笔记类型自己的映射（见
  /// `SrsMiningAnkiRepository`），不能让复习目标去读 Anki 的映射。
  ///
  /// [into] = 这次写进的现存笔记（覆写 / 回到出处改卡）；不给 = 新建，落当前制卡落点。
  /// 按笔记自己的类型渲染的后端（复习）必须按 [into] 那条笔记的类型回答，与它的
  /// `updateMinedNote` / `prepareSourceNoteFields` 同一套解析；Anki 后端的覆写本来就
  /// 按设置里的映射渲染（笔记类型不符直接拒绝覆写），所以这里读设置。
  ///
  /// `null` = 无法判定（卡在别的设备上按那边的设置建、要写的笔记读不到），调用方当作
  /// 「要」处理。
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => MiningFieldMappings(
    store: MiningCardStore.anki,
    byField: (await loadSettings()).forRequest(overrides).fieldMappings,
  );

  /// 这一张卡要不要抽句子音频：没选「不要音频」，且卡落进的那一处有字段引用
  /// `{sentence-audio}`。没人要的音频不抽——抽取要重编码，是制卡慢的大头，抽出来也只是
  /// 白丢（反馈 fvCxyVxE9l）。读不到映射（[effectiveFieldMappings] 为 null）时当作要。
  /// 所有会裁句子音频的制卡入口都问这一处，不各自重写判据；覆写 / 回到出处改卡必须把
  /// 要写的那条笔记经 [into] 交进来（否则按当前落点的类型判，原卡的句子音频会被写空）。
  Future<bool> wantsSentenceAudio({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async {
    if (overrides?.omitAudio ?? false) return false;
    final MiningFieldMappings? mappings = await effectiveFieldMappings(
      overrides: overrides,
      into: into,
    );
    return mappings == null || mappings.consumesSentenceAudio;
  }

  /// 本次制卡的目标笔记类型能否承载音画同步片段（判据见
  /// [noteTypeRendersSynchronizedClip]）。`null` = 无法判定（后端读不到模板、没选
  /// 笔记类型、模板列表为空），调用方据此保持用户偏好。
  ///
  /// 设置与模板必须出自**同一个后端**：转发到互联主机的仓库在主机上按主机的设置
  /// 建卡，必须自己覆写，不能拿本机设置去配主机的模板。后端可达性错误照抛。
  Future<bool?> rendersSynchronizedClip() async {
    if (!supportsNoteTypeEditing) return null;
    final AnkiSettings settings = await loadSettings();
    final AnkiNoteType? noteType = settings.selectedNoteType;
    if (noteType == null) return null;
    final AnkiNoteTypeDefinition? definition = await readNoteTypeDefinition(
      noteType.name,
    );
    // AnkiDroid 游标为空时回空模板列表：那是「没读到」，不是「模板不渲染」。
    if (definition == null || definition.templates.isEmpty) return null;
    return noteTypeRendersSynchronizedClip(
      definition: definition,
      fieldMappings: settings.fieldMappings,
    );
  }

  /// 覆写 [modelName] 的 styling（CSS）。返回 `false` = 后端不支持（默认
  /// 降级）；成功返回 `true`；后端失败照抛。
  Future<bool> updateNoteTypeStyling(String modelName, String css) async =>
      false;

  /// 覆写 [modelName] 的全部卡模板正/反面。返回 `false` = 后端不支持（默认
  /// 降级）；成功返回 `true`；后端失败照抛。只在「从备份恢复」时使用——样式
  /// 客制化本身只动 styling。
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => false;

  // ── 媒体存储优化（字节级去重，见 anki_media_dedup.dart）────────────────

  /// 本后端能否做媒体字节级去重。需要**本机可直读** collection.media +
  /// 全库检索 + 字段/模板改写；默认 false，仅 AnkiConnect（Anki 与 Fushi
  /// 同机）支持。
  ///
  /// **后端不对称（有意）**：AnkiDroid（`AnkiRepository`）与 AnkiMobile 都不覆写
  /// 这一对成员——它们**根本不跑媒体去重**，所以 AnkiConnect 那边的批量化
  /// （见 `kAnkiMediaDedupBatchSize`）在这里没有对应实现，也不存在「逐条删除」
  /// 的对称缺口需要补。AnkiDroid 的 ContentProvider 确实有 `bulkInsert`，但那是
  /// 写卡路径的能力，与本功能无关。
  bool get supportsMediaMaintenance => false;

  /// 本后端**此刻真能不能**做媒体去重。
  ///
  /// [supportsMediaMaintenance] 只说「这个后端类型实现了去重」，说不了「媒体
  /// 目录这台机器读得到」——AnkiConnect 是同一个类，桌面上跑是本机直读，手机
  /// 连局域网里的桌面 Anki 也是同一个类，但 `getMediaDirPath` 返回的是**那台
  /// 机器**的路径，本机根本不存在。用静态能力当门控的后果是手机上显示一个
  /// 点了只会说「不可用」的区块。
  ///
  /// 默认实现 = 静态能力（不做任何 I/O）；需要探测的后端覆写。后端不可达时
  /// **照抛**——调用方据此保持「未知」，不要把「Anki 没开」误判成「不支持」。
  Future<bool> probeMediaMaintenance() async => supportsMediaMaintenance;

  /// [runMediaDedup] 的 `onProgress` / `shouldCancel` 是不是真的会被调用。
  ///
  /// 本进程内跑的后端恒 true。互联「制卡到已配对设备」把整轮去重推给主机跑，
  /// 一次 HTTP 往返里没有回传进度的通道、也没有中途叫停的通道——那种后端返回
  /// false，UI 据此画不确定进度条并**隐藏取消按钮**。摆一个点了没反应的取消
  /// 按钮比没有取消按钮更糟：用户会以为已经停了。
  bool get supportsMediaMaintenanceProgress => true;

  /// 跑一轮媒体字节级去重：找出字节完全相同的文件组 → 把笔记字段与卡模板/
  /// styling 里的引用统一改指保留份 → 复核引用清干净后删除多余副本。
  /// **绝不重编码任何文件**。[dryRun] = 只扫描规划，不改动。[onJournal] 在
  /// 每次真实改写/删除**之前**收到一条可回溯记录（调用方负责落盘）。
  /// [onProgress] 每个文件/副本边界报一次进度（长任务，UI 靠它画进度条）；
  /// [shouldCancel] 在每个副本边界检查，返回 true 则干净停下并返回
  /// `cancelled: true` 的部分结果（已做的改写/删除保留，不回滚——引用永远先
  /// 改指保留份，任何时刻停下都自洽）。
  /// **默认实现 = 优雅降级**：返回 null。
  Future<AnkiMediaDedupReport?> runMediaDedup({
    bool dryRun = false,
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
    AnkiMediaDedupOnProgress? onProgress,
    bool Function()? shouldCancel,
  }) async => null;

  // ── 卡组新卡按词频重排 ───────────────────────────────────────────────────

  /// 本后端能不能读某卡组的新卡并改写它们的队列位置。
  ///
  /// **后端不对称（有意）**：只有 AnkiConnect 有卡片级读写（`findCards` /
  /// `cardsInfo` / 原生 `scheduling.repositionNewCards`）。AnkiDroid ContentProvider 与
  /// AnkiMobile 的 URL scheme 都没有改 `due` 的接口；互联「制卡到已配对设备」
  /// 也没有对应端点。这些后端默认 false，UI 据此把入口置灰并说明原因。
  ///
  /// 这是**静态**能力（后端类型）。后端类型支持、但连着的那一端此刻能不能真写，
  /// 由 [probeDeckReposition] 探测。
  bool get supportsDeckReposition => false;

  /// 探测重排此刻真能不能用（一次网络往返的后端会真问一次）。
  ///
  /// * true / false = 明确结论；
  /// * 抛异常 = 下不了结论（后端不可达），调用方按「未知」处理，别记成不支持。
  ///
  /// 默认 = 静态能力 [supportsDeckReposition]。AnkiConnect 覆盖成问
  /// `api.describe` 有没有原生 `scheduling.repositionNewCards`：新版 AnkiConnect
  /// 不再允许直接写 `due`，没有原生接口就不能重排。
  Future<bool> probeDeckReposition() async => supportsDeckReposition;

  /// 制卡后要不要自动重排新卡（「制卡后自动按词频重排」开关与调度器只对它为 true 的后端生效）。
  ///
  /// 缺省 = 能重排就要：Anki 出卡只看队列位置，新卡按词频出只能事后改写位置。Fushi 复习
  /// 覆盖成 false——它出卡时直接按卡上的词频名次排（牌组「新卡顺序」），不需要事后改写。
  bool get supportsAutoReposition => supportsDeckReposition;

  /// 列出 [deckName]（含子卡组、排除筛选牌组）里的全部**新卡**。
  /// 默认实现 = 不支持，抛 [UnsupportedError]；调用前先看
  /// [supportsDeckReposition]。
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async =>
      throw UnsupportedError('This Anki backend cannot list deck cards.');

  /// [deckName] 里此刻全部新卡的 id（写回前重校验「还是不是新卡」用）。
  ///
  /// 默认取 [listNewCards] 的 id；读字段代价高的后端（Fushi 复习要物化笔记）覆盖成
  /// 只读卡片 id 的轻查询——写回前的重校验不需要字段，不该再把整个牌组读一遍。
  Future<Set<int>> newCardIdsIn(String deckName) async => <int>{
    for (final AnkiCardInfo c in await listNewCards(deckName)) c.cardId,
  };

  /// 给已按目标出卡顺序排好的 [ordered] 分配新位置（与 [ordered] 同序、严格递增）。
  ///
  /// 默认 = 从 1 起连续编号，与 Anki 自己的「重新定位」一致（AnkiConnect 走这条）。
  /// 后端可以覆盖成「只移动必须移动的卡」的稀疏方案（Fushi 复习：位置只是排序键、
  /// 每改一张卡就是一条要同步的修改记录）。
  List<int> assignNewCardPositions(List<AnkiCardInfo> ordered) => <int>[
    for (int i = 0; i < ordered.length; i++) i + 1,
  ];

  /// 批量写回新卡位置。默认实现 = 不支持。
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) async =>
      throw UnsupportedError('This Anki backend cannot reposition cards.');

  // 这些 static 搬进了 [AnkiNoteComposer]（Dart 的 static 不随 mixin 继承）；这里
  // 转发一份，既有的 `BaseAnkiRepository.xxx` 调用点不必改。
  static const String fushiTag = AnkiNoteComposer.fushiTag;
  static const String bookTag = AnkiNoteComposer.bookTag;
  static const String videoTag = AnkiNoteComposer.videoTag;
  static const String gameTag = AnkiNoteComposer.gameTag;

  static String previewFromFieldValue(String value, {int maxLen = 60}) =>
      AnkiNoteComposer.previewFromFieldValue(value, maxLen: maxLen);
  static String? sanitizeTitleTag(String? title) =>
      AnkiNoteComposer.sanitizeTitleTag(title);
  @protected
  static Map<String, String> fieldsForOverwrite({
    required Iterable<String> existingFieldNames,
    required Map<String, String> rendered,
    Set<String>? onlyFields,
  }) => AnkiNoteComposer.fieldsForOverwrite(
    existingFieldNames: existingFieldNames,
    rendered: rendered,
    onlyFields: onlyFields,
  );

  /// 反馈 nWWjBp3Clo：覆写结果里**要写的那部分**是否全空。
  ///
  /// [onlyFields] 为 null（覆写全部字段）时沿用 BUG-858 的空卡门（错误码
  /// [AnkiErrorCode.allFieldsEmpty]，提示查字段映射）；用户只选了部分字段、而这次
  /// 这些字段渲染全空（或选中的字段一个都不在这张卡上）时，写下去只会把它们清空，
  /// 用 [AnkiErrorCode.overwriteFieldsEmpty] 拒绝。不拒绝时返回 null。
  static MineOutcome? rejectEmptyOverwrite(
    Map<String, String> toWrite, {
    required Set<String>? onlyFields,
  }) {
    final MineOutcome? none = rejectNoOverwriteFieldsSelectedOutcome(
      onlyFields,
    );
    if (none != null) return none;
    if (toWrite.values.any((String v) => v.trim().isNotEmpty)) return null;
    if (onlyFields == null) {
      return MineOutcome.failure(
        'All fields are empty — refusing to clear an existing card. '
        'Check your note type field mappings.',
        errorCode: AnkiErrorCode.allFieldsEmpty,
      );
    }
    return MineOutcome.failure(
      'The fields chosen for overwriting are all empty for this card — '
      'nothing was changed.',
      errorCode: AnkiErrorCode.overwriteFieldsEmpty,
    );
  }

  /// 反馈 nWWjBp3Clo：覆写 [note] 时按哪种笔记类型取「只覆写这些字段」的选择
  /// （[AnkiSettings.overwriteFieldsFor] 的键）。
  ///
  /// 默认 = 当前选中的笔记类型：Anki 后端只覆写这个类型的卡（AnkiConnect 对别的
  /// 类型直接拒绝，AnkiDroid 按它的字段渲染）。卡按**自己的**笔记类型渲染的后端
  /// （Fushi 复习）覆写本方法。取不到返回 null。
  Future<String?> overwriteNoteTypeName(AnkiNoteHandle note) async {
    final AnkiSettings settings = await loadSettings();
    return settings.selectedNoteType?.name ?? settings.selectedNoteTypeName;
  }

  /// 将拉取到的牌组与笔记类型写入设置并返回统一的 [AnkiFetchResult.success]。
  @protected
  Future<AnkiFetchResult> persistFetchedConfiguration({
    required List<AnkiDeck> decks,
    required List<AnkiNoteType> noteTypes,
  }) async {
    final AnkiSettings updated = await updateSettings((AnkiSettings current) {
      final AnkiDeck selectedDeck = selectDeckAfterFetch(decks, current);
      final AnkiNoteType selectedNoteType = selectNoteTypeAfterFetch(
        noteTypes,
        current,
      );
      return current.copyWith(
        selectedDeckId: selectedDeck.id,
        selectedDeckName: selectedDeck.name,
        selectedNoteTypeId: selectedNoteType.id,
        selectedNoteTypeName: selectedNoteType.name,
        availableDecks: decks,
        availableNoteTypes: noteTypes,
        fieldMappings: fieldMappingsAfterFetch(selectedNoteType, current),
      );
    });
    return AnkiFetchResult.success(
      decks: updated.availableDecks,
      noteTypes: updated.availableNoteTypes,
    );
  }

  /// 解析覆写 / 制卡请求中的原始 JSON payload；格式非法时返回统一的 failure outcome。
  @protected
  ({AnkiMiningPayload? payload, MineOutcome? failure}) parseMiningPayload(
    String rawPayloadJson,
  ) {
    try {
      final Map<String, dynamic> json = Map<String, dynamic>.from(
        jsonDecode(rawPayloadJson) as Map,
      );
      return (payload: AnkiMiningPayload.fromJson(json), failure: null);
    } catch (e, stack) {
      return (
        payload: null,
        failure: MineOutcome.failure(
          'Invalid card data (payload parse failed): $e',
          error: e,
          stackTrace: stack,
        ),
      );
    }
  }

  /// 解析制卡 payload 并按本次制卡方案覆盖（[AnkiSettings.forRequest]）确定目标牌组
  /// 与笔记类型。
  ///
  /// 解析失败时沿用既有判定次序：设置里根本没有牌组时返回 [MineOutcome.notConfigured]，
  /// 否则返回 payload 解析失败；目标牌组或笔记类型缺失时返回 [MineOutcome.notConfigured]。
  @protected
  ({
    AnkiMiningPayload? payload,
    AnkiSettings? settings,
    AnkiDeck? deck,
    AnkiNoteType? noteType,
    MineOutcome? failure,
  })
  prepareMiningTarget(AnkiSettings loaded, String rawPayloadJson) {
    final ({AnkiMiningPayload? payload, MineOutcome? failure}) parsed =
        parseMiningPayload(rawPayloadJson);
    if (parsed.failure != null) {
      if (resolveSelectedDeck(loaded) == null) {
        return (
          payload: null,
          settings: null,
          deck: null,
          noteType: null,
          failure: const MineOutcome.notConfigured(),
        );
      }
      return (
        payload: null,
        settings: null,
        deck: null,
        noteType: null,
        failure: parsed.failure,
      );
    }
    final AnkiMiningPayload payload = parsed.payload!;
    final AnkiSettings settings = loaded.forRequest(payload.overrides);
    final AnkiDeck? deck = resolveTargetDeck(settings, payload);
    if (deck == null) {
      return (
        payload: null,
        settings: null,
        deck: null,
        noteType: null,
        failure: const MineOutcome.notConfigured(),
      );
    }
    final AnkiNoteType? noteType = settings.selectedNoteType;
    if (noteType == null) {
      return (
        payload: null,
        settings: null,
        deck: null,
        noteType: null,
        failure: const MineOutcome.notConfigured(),
      );
    }
    return (
      payload: payload,
      settings: settings,
      deck: deck,
      noteType: noteType,
      failure: null,
    );
  }
}
