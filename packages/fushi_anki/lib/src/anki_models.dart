import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_core/fushi_core.dart'
    show fushiDebugPrint, scratchRootDirectory;
import 'package:meta/meta.dart';

import 'lapis_blocks.dart';
import 'note_type_preset.dart';
import 'note_type_default_mappings.dart';
import 'anki_note_handle.dart';
import 'card_source_link.dart';
import 'card_type.dart';
import 'mining_request_overrides.dart';

class AnkiDeck {
  const AnkiDeck({required this.id, required this.name});

  factory AnkiDeck.fromJson(Map<String, dynamic> json) =>
      AnkiDeck(id: json['id'] as int, name: json['name'] as String);
  final int id;
  final String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class AnkiNoteType {
  const AnkiNoteType({
    required this.id,
    required this.name,
    required this.fields,
  });

  factory AnkiNoteType.fromJson(Map<String, dynamic> json) => AnkiNoteType(
    id: json['id'] as int,
    name: json['name'] as String,
    fields: List<String>.from(json['fields'] as List),
  );
  final int id;
  final String name;
  final List<String> fields;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'fields': fields};
}

/// BUG-6819：旧版 AnkiConnect / AnkiMobile 把列表下标当 id 存。真实 id 是毫秒时间戳，
/// 小于这个数的只有内置牌组（1），名字派生的 id 落进来的概率可忽略。
const int _kListIndexIdLimit = 100000;

/// [id] 是不是旧版存下的列表下标：不能拿去和 Anki 的真实 id 比，只能按名字对回。
/// [savedIds] 是与它一起存下的清单；下标清单从 0 起，真实 id 不会是 0，所以清单里
/// 没有 0 且含 [id] 时它是真的（内置牌组改过名也还是 1）。
bool isAnkiListIndexId(int? id, Iterable<int> savedIds) =>
    id != null &&
    id < _kListIndexIdLimit &&
    (savedIds.contains(0) || !savedIds.contains(id));

/// 载入时把选中 [id] 与 [name] 对齐到同一份清单 [saved]。清单全局一份、选中项随
/// Profile 走：一个 Profile 刷新成真实 id 后，别的 Profile 快照里还是旧下标，直接按
/// id 比会命中另一个牌组。名字也对不上时返回 null（未选中），不拿下标碰运气。
int? _reconcileSelectedId(
  int? id,
  String? name,
  List<({int id, String name})> saved,
) {
  if (name == null) return id;
  final ({int id, String name})? hit = saved.firstWhereOrNull(
    (e) => e.id == id,
  );
  if (hit != null && (hit.name == name || hit.id >= _kListIndexIdLimit)) {
    return id;
  }
  final int? byName = saved.firstWhereOrNull((e) => e.name == name)?.id;
  return byName ?? (hit == null ? id : null);
}

/// TODO-614：「给已制卡片开启覆写」的范围。
///
/// 用户痛点：弹窗里点绿色 ✓↩ 只能覆写**本会话刚制的最近一张**卡（`lastMinedNoteId`
/// 内存态，换词/重查即丢）；想覆写「更早制的卡」时按钮只是普通 ✓，点了会按查重
/// 拦下或新建。本枚举把覆写范围做成单选（**不是**多选）：
///
/// - [latest]（默认）：维持旧行为——只有本会话最近一张可改（Never break userspace）。
/// - [all]：查词渲染时用**与查重同一条件**（第一字段=expression）反查 Anki 已存在的
///   note id（多张取最近一张），灌进弹窗的「最新可改」态，使更早的卡也亮起 ✓↩、点它
///   按 id 覆写。AnkiDroid 后端拿不到真实 note id（只回 bool）→ 仍优雅降级为不可覆写
///   更早卡，与现状一致。
enum AnkiOverwriteScope {
  /// 仅覆写本会话最近制的一张卡（旧行为）。
  latest,

  /// 覆写任意同条件已存在的卡（多张命中取最近一张）。
  all,
}

/// 把持久化字符串解析回 [AnkiOverwriteScope]；未知/缺失值容错回 [AnkiOverwriteScope.latest]
/// （旧用户存档没有此字段 → 等价现状，Never break userspace）。
AnkiOverwriteScope ankiOverwriteScopeFromName(String? name) {
  switch (name) {
    case 'all':
      return AnkiOverwriteScope.all;
    case 'latest':
    default:
      return AnkiOverwriteScope.latest;
  }
}

/// 解析持久化的 [AnkiSettings.overwriteFieldsByNoteType]：缺键 / 形状不对一律视为空表
/// （= 每种笔记类型都覆写全部字段，旧存档升级后行为不变）。
///
/// 拍板 lt2wobUYfE：空清单**保留**——它表示「一个字段都不写」（用户在覆写弹窗里点
/// 「全部字段」取消了全选），覆写会被拒绝而不是退回整卡替换。旧存档从来没存过空
/// 清单（旧 [AnkiSettings.withOverwriteFields] 把空选择当删条目），不需要迁移。
Map<String, List<String>> overwriteFieldsByNoteTypeFromJson(Object? raw) {
  if (raw is! Map) return const <String, List<String>>{};
  final Map<String, List<String>> out = <String, List<String>>{};
  for (final MapEntry<Object?, Object?> e in raw.entries) {
    final Object? key = e.key;
    final Object? value = e.value;
    if (key is! String || value is! List) continue;
    out[key] = <String>[
      for (final Object? f in value)
        if (f is String && f.isNotEmpty) f,
    ];
  }
  return out;
}

/// 解析持久化的 [AnkiSettings.appendContextNoteTypes]：缺键 / 形状不对一律视为空
/// （= 每种笔记类型点已有卡都是覆写，旧存档升级后行为不变）。
List<String> appendContextNoteTypesFromJson(Object? raw) {
  if (raw is! List) return const <String>[];
  return <String>{
    for (final Object? name in raw)
      if (name is String && name.isNotEmpty) name,
  }.toList();
}

/// 拍板 lt2wobUYfE：用户在「覆写哪些字段」里一个都没勾（[onlyFields] 是
/// [AnkiSettings.overwriteFieldsFor] 返回的空集）时拒绝覆写，错误码
/// [AnkiErrorCode.overwriteNoFieldsSelected]。各后端在渲染前就调（查词弹窗直接点 ✓
/// 覆写也走这里），不白渲染 / 白下载媒体。不拒绝时返回 null。
MineOutcome? rejectNoOverwriteFieldsSelectedOutcome(Set<String>? onlyFields) {
  if (onlyFields == null || onlyFields.isNotEmpty) return null;
  return MineOutcome.failure(
    'No fields are checked in "Fields to overwrite" — nothing was changed.',
    errorCode: AnkiErrorCode.overwriteNoFieldsSelected,
  );
}

/// 查重（以及据同一条件反查已存在卡）的**搜索范围**。
///
/// 用户痛点：Anki 的 `deck:X` 搜索包含 X 的子卡组，但**不包含**它的父卡组与兄弟
/// 子卡组。所以把制卡目标选成 `Lapis::Vocab` 时，Fushi 只能查到这个子卡组里的卡；
/// 同一个词早先制在 `Lapis::Sentences` 或 `Lapis` 本身，就查不到、被当成新词。
/// Yomitan 对此有 duplicate scope 设置，Fushi 之前恒等于 [deck]。
///
/// - [deck]（默认，等于旧行为）：只查当前选中的卡组（含其子卡组）。
/// - [deckRoot]：查当前卡组的**根卡组**及其全部子卡组（`Lapis::Vocab` → `Lapis`），
///   即用户说的「选子卡组也能查到整个 Lapis 的卡」。
/// - [collection]：不限卡组，整个 Anki 收藏集。
///
/// 仅对 AnkiConnect（桌面 Anki）有意义。AnkiDroid 后端经 ContentProvider
/// `findDuplicateNotes` 按笔记类型全库查，本来就等价 [collection]，不读此设置。
enum AnkiDuplicateScope {
  /// 当前卡组（含子卡组）——旧行为。
  deck,

  /// 当前卡组的根卡组及其全部子卡组。
  deckRoot,

  /// 整个收藏集，不限卡组。
  collection,
}

/// 把持久化字符串解析回 [AnkiDuplicateScope]；未知/缺失值容错回
/// [AnkiDuplicateScope.deck]（旧用户存档没有此字段 → 等价现状，Never break userspace）。
AnkiDuplicateScope ankiDuplicateScopeFromName(String? name) {
  switch (name) {
    case 'deckRoot':
      return AnkiDuplicateScope.deckRoot;
    case 'collection':
      return AnkiDuplicateScope.collection;
    case 'deck':
    default:
      return AnkiDuplicateScope.deck;
  }
}

/// BUG-2051：点 ↗「在 Anki 中打开这个词的卡」的三态结局。
///
/// 用 `bool` 表达不了「Anki 可达、但这个词现在一张卡都没有」这个第三态——那正是
/// 用户唯一需要被解释的情形（徽章说已制卡、卡却刚被删）。三态各自对应一句不同的
/// 提示，调用方不必再从 `false` 猜是「没卡」还是「Anki 没开」。
enum AnkiOpenWordOutcome {
  /// Anki 已经打开到这个词的卡片上（至少命中一张）。
  opened,

  /// 后端可达并明确应答：这个词在判重范围内没有任何卡。
  noMatch,

  /// 打不开（后端不可达 / 未配置 / 不支持）。
  failed,
}

/// BUG-3790：已制卡片存在哪里——决定「已存在的卡片」对话框的标题、「查看 /
/// 打开」文案与打开失败提示用 Anki 还是 Fushi 复习的说法。制卡落点是 Fushi 复习
/// 时界面却一律写「在 Anki 中打开」，用户以为卡进了 Anki。
enum MinedNoteHome {
  /// 卡在 Anki（AnkiConnect / AnkiDroid / AnkiMobile / Anki 同步客户端）。
  anki,

  /// 卡在 Fushi 自带的复习里。
  fushiReview,
}

/// TODO-1007/1008：一张**已存在于 Anki**的、与当前查词同条件匹配的卡片的轻量引用。
///
/// 用户痛点（根因）：旧的「点 ✓ 默默 return / 只覆写本会话最近一张」把「別处或上次会话
/// 建的同词卡」挡死——`findOverwriteTargetNoteId` 在 `overwriteScope != all` 时恒返回
/// `null`，AnkiDroid 后端更是无法按内容反查 note id。本类是新可达性链路的数据载体：
/// 两后端用「与查重同一条件」（第一字段=expression）反查所有命中卡，返回它们的
/// [note] + 一行预览（[preview]），交给宿主弹操作选择（命中多张时让用户选哪张），
/// 而不再默默取最近一张或静默无反应。
///
/// - [note]：笔记句柄（哪份收藏的哪条笔记，见 [AnkiNoteHandle]；拍板台 pr5240a）。
/// - [preview]：给用户区分多张命中卡用的一行文本（第一字段去 HTML 后的纯文本，可能为空）。
@immutable
class MinedNoteRef {
  const MinedNoteRef({required this.note, this.preview = ''});

  /// 读 `{noteId, noteCollection?, preview}`；没有可用 id 时返回 null。
  static MinedNoteRef? fromJson(Map<String, dynamic> json) {
    final AnkiNoteHandle? note = AnkiNoteHandle.fromMap(json);
    if (note == null) return null;
    return MinedNoteRef(note: note, preview: json['preview']?.toString() ?? '');
  }

  /// 这张卡的句柄（note id 是创建时间戳毫秒，越大越新）。
  final AnkiNoteHandle note;

  /// 给用户区分多张命中卡用的一行预览文本（第一字段去 HTML 后的纯文本，可能为空）。
  final String preview;

  Map<String, Object?> toJson() => <String, Object?>{
    ...note.toJson(),
    'preview': preview,
  };

  @override
  bool operator ==(Object other) =>
      other is MinedNoteRef && other.note == note && other.preview == preview;

  @override
  int get hashCode => Object.hash(note, preview);

  @override
  String toString() => 'MinedNoteRef($note, preview: "$preview")';
}

/// 卡组新卡按词频重排的词频来源。
enum AnkiRepositionSource {
  /// 查已装载的词频词典（可指定一本或多本复合）。
  dictionaries,

  /// 直接读笔记里映射为 `{frequency-harmonic-rank}` 的字段（如 Lapis 的
  /// FreqSort），零查询。
  field;

  static AnkiRepositionSource fromName(String? name) =>
      AnkiRepositionSource.values.firstWhere(
        (AnkiRepositionSource v) => v.name == name,
        orElse: () => AnkiRepositionSource.dictionaries,
      );
}

/// 识别字幕标签（[AnkiSettings.speechSubtitleTag]）的默认名字。
const String kDefaultSpeechSubtitleTag = 'AI_Subtitles';

class AnkiSettings {
  const AnkiSettings({
    this.selectedDeckId,
    this.selectedDeckName,
    this.selectedNoteTypeId,
    this.selectedNoteTypeName,
    this.availableDecks = const [],
    this.availableNoteTypes = const [],
    this.fieldMappings = const {},
    this.tags = '',
    this.globalTags = '',
    this.tagIncludeHibiki = true,
    this.tagIncludeCategory = true,
    this.tagNestTitleUnderCategory = false,
    this.tagSpeechSubtitle = false,
    this.speechSubtitleTag = kDefaultSpeechSubtitleTag,
    this.includeWorkTags = false,
    this.allowDupes = false,
    this.compactGlossaries = false,
    this.embedMedia = true,
    this.cardType,
    this.overwriteScope = AnkiOverwriteScope.latest,
    this.overwriteFieldsByNoteType = const <String, List<String>>{},
    this.appendContextNoteTypes = const <String>[],
    this.duplicateScope = AnkiDuplicateScope.deck,
    this.ankiConnectHost = 'localhost',
    this.ankiConnectPort = 8765,
    this.ankiConnectApiKey = '',
    this.ankiConnectUseHttps = false,
    this.useAnkiConnectOnMobile = false,
    this.lapisFontScalePercent = 100,
    this.lapisCustomCss = '',
    this.lapisAppliedCssSha,
    this.lapisMigratedBaselineSha,
    this.lapisCustomBlocks = const <LapisCustomBlock>[],
    this.lapisAppliedTemplateSha,
    this.lastMediaDedupAtMs,
    this.lastMediaDedupScanAtMs,
    this.mediaDedupAutoEnabled = false,
    this.mediaDedupAutoDelete = false,
    this.repositionSource = AnkiRepositionSource.dictionaries,
    this.repositionDictionaries = const <String>[],
    this.repositionAggregate = 'harmonic',
    this.repositionRareFirst = false,
    this.autoRepositionEnabled = false,
    this.batchMiningEnabled = false,
    this.queueUndeliveredMinesEnabled = false,
    this.useAnkiSyncClient = false,
    this.autoLaunchAnkiDesktop = false,
    this.ankiDesktopExecutable = '',
  });

  /// 载入时顺带修复「映射一个字段都没覆盖到选中的笔记类型」的存量设置（见
  /// [withDefaultMappingsIfUncovered]）：已经存成空映射的用户不必重选笔记类型。
  factory AnkiSettings.fromJson(Map<String, dynamic> json) =>
      AnkiSettings._fromJson(json).withDefaultMappingsIfUncovered();

  factory AnkiSettings._fromJson(Map<String, dynamic> json) {
    final List<AnkiDeck> decks = <AnkiDeck>[
      for (final Object? e in json['availableDecks'] as List? ?? const [])
        AnkiDeck.fromJson(e! as Map<String, dynamic>),
    ];
    final List<AnkiNoteType> noteTypes = <AnkiNoteType>[
      for (final Object? e in json['availableNoteTypes'] as List? ?? const [])
        AnkiNoteType.fromJson(e! as Map<String, dynamic>),
    ];
    return AnkiSettings(
      selectedDeckId: _reconcileSelectedId(
        json['selectedDeckId'] as int?,
        json['selectedDeckName'] as String?,
        [for (final AnkiDeck d in decks) (id: d.id, name: d.name)],
      ),
      selectedDeckName: json['selectedDeckName'] as String?,
      selectedNoteTypeId: _reconcileSelectedId(
        json['selectedNoteTypeId'] as int?,
        json['selectedNoteTypeName'] as String?,
        [for (final AnkiNoteType t in noteTypes) (id: t.id, name: t.name)],
      ),
      selectedNoteTypeName: json['selectedNoteTypeName'] as String?,
      availableDecks: decks,
      availableNoteTypes: noteTypes,
      fieldMappings: Map<String, String>.from(
        json['fieldMappings'] as Map? ?? {},
      ),
      tags: json['tags'] as String? ?? '',
      globalTags: json['globalTags'] as String? ?? '',
      tagIncludeHibiki: json['tagIncludeHibiki'] as bool? ?? true,
      tagIncludeCategory: json['tagIncludeCategory'] as bool? ?? true,
      tagNestTitleUnderCategory:
          json['tagNestTitleUnderCategory'] as bool? ?? false,
      tagSpeechSubtitle: json['tagSpeechSubtitle'] as bool? ?? false,
      speechSubtitleTag:
          json['speechSubtitleTag'] as String? ?? kDefaultSpeechSubtitleTag,
      includeWorkTags: json['includeWorkTags'] as bool? ?? false,
      allowDupes: json['allowDupes'] as bool? ?? false,
      compactGlossaries: json['compactGlossaries'] as bool? ?? false,
      cardType: CardType.tryParse(json['cardType'] as String?),
      embedMedia: json['embedMedia'] as bool? ?? true,
      overwriteScope: ankiOverwriteScopeFromName(
        json['overwriteScope'] as String?,
      ),
      overwriteFieldsByNoteType: overwriteFieldsByNoteTypeFromJson(
        json['overwriteFieldsByNoteType'],
      ),
      appendContextNoteTypes: appendContextNoteTypesFromJson(
        json['appendContextNoteTypes'],
      ),
      duplicateScope: ankiDuplicateScopeFromName(
        json['duplicateScope'] as String?,
      ),
      ankiConnectHost: json['ankiConnectHost'] as String? ?? 'localhost',
      ankiConnectPort: json['ankiConnectPort'] as int? ?? 8765,
      ankiConnectApiKey: json['ankiConnectApiKey'] as String? ?? '',
      ankiConnectUseHttps: json['ankiConnectUseHttps'] as bool? ?? false,
      // 持久化键名冻结成 `useAnkiConnectOnAndroid`（存量偏好键不追改）。这个
      // 选项现在对 Android 与 iOS 同义，Dart 侧已改名 useAnkiConnectOnMobile；
      // 改键名会让所有老装置的选择在升级后静默丢失。
      useAnkiConnectOnMobile: json['useAnkiConnectOnAndroid'] as bool? ?? false,
      lapisFontScalePercent: json['lapisFontScalePercent'] as int? ?? 100,
      lapisCustomCss: json['lapisCustomCss'] as String? ?? '',
      lapisAppliedCssSha: json['lapisAppliedCssSha'] as String?,
      lapisMigratedBaselineSha: json['lapisMigratedBaselineSha'] as String?,
      lapisCustomBlocks: lapisBlocksFromJson(json['lapisCustomBlocks']),
      lapisAppliedTemplateSha: json['lapisAppliedTemplateSha'] as String?,
      lastMediaDedupAtMs: json['lastMediaDedupAtMs'] as int?,
      lastMediaDedupScanAtMs: json['lastMediaDedupScanAtMs'] as int?,
      // 缺键 = 老装置升级上来：两个自动开关都默认关，升级不会凭空获得
      // 一条会动 Anki 媒体文件的自动路径。
      mediaDedupAutoEnabled: json['mediaDedupAutoEnabled'] as bool? ?? false,
      mediaDedupAutoDelete: json['mediaDedupAutoDelete'] as bool? ?? false,
      repositionSource: AnkiRepositionSource.fromName(
        json['repositionSource'] as String?,
      ),
      repositionDictionaries:
          (json['repositionDictionaries'] as List?)
              ?.map((Object? e) => e.toString())
              .toList() ??
          const <String>[],
      repositionAggregate: json['repositionAggregate'] as String? ?? 'harmonic',
      repositionRareFirst: json['repositionRareFirst'] as bool? ?? false,
      // 缺键 = 老装置升级上来：自动重排默认关，升级不会凭空获得
      // 一条会动 Anki 新卡队列位置的自动路径。
      autoRepositionEnabled: json['autoRepositionEnabled'] as bool? ?? false,
      // 缺键 = 老装置：制卡照旧直接送 Anki。
      batchMiningEnabled: json['batchMiningEnabled'] as bool? ?? false,
      // 缺键 = 一律关：连不上 Anki 时照旧报失败，不再静默攒进待发队列。
      queueUndeliveredMinesEnabled:
          json['queueUndeliveredMinesEnabled'] as bool? ?? false,
      useAnkiSyncClient: json['useAnkiSyncClient'] as bool? ?? false,
      // 缺键 = 老装置：启动 Fushi 不会凭空多拉起一个程序。
      autoLaunchAnkiDesktop: json['autoLaunchAnkiDesktop'] as bool? ?? false,
      ankiDesktopExecutable: json['ankiDesktopExecutable'] as String? ?? '',
    );
  }
  final int? selectedDeckId;
  final String? selectedDeckName;
  final int? selectedNoteTypeId;
  final String? selectedNoteTypeName;
  final List<AnkiDeck> availableDecks;
  final List<AnkiNoteType> availableNoteTypes;
  final Map<String, String> fieldMappings;

  /// 当前 Profile 的自定义标签（空白分隔）。随 Profile 快照切换（`ProfileKeys`）。
  final String tags;

  /// 所有 Profile 共用的自定义标签（反馈 ORHr4_WDOy：「全局标签给所有卡，Profile 标签
  /// 各配各的」）。**故意不进 Profile 快照**（`ProfileKeys.ankiSettingsToMap`）：切
  /// Profile 时 `mapToAnkiSettings` 只覆盖快照里有的字段，它因此原样保留 = 全局。
  final String globalTags;

  /// 制卡时实际要加的自定义标签：全局在前、Profile 在后（[buildNoteTags] 负责去重）。
  /// 所有后端拼标签一律传它，不要再单传 [tags]——那会把全局标签漏掉。
  String get noteTags => globalTags.trim().isEmpty ? tags : '$globalTags $tags';

  /// 是否给每张 Fushi 制出的卡片追加固定的 `fushi` 默认标签（TODO-117 开关）。
  /// 默认 `true`（保持 TODO-115/062 现状）。
  final bool tagIncludeHibiki;

  /// 是否按制卡来源追加分类默认标签（书籍→`book` / 视频→`video`，TODO-117/TODO-185）。
  /// 默认 `true`（保持 TODO-115 现状）。来源为 `null` 时本就不追加分类标签。
  final bool tagIncludeCategory;

  /// 作品名（书名 / 番名 / 游戏名）与合集名标签是否挂在分类标签下，输出 Anki 层级标签
  /// `<分类>::<作品名>`（如 `video::<番名>`）。默认 `false`（保持平级标签现状）。
  final bool tagNestTitleUnderCategory;

  /// 用 Fushi 语音识别出来的字幕 / 歌词制的卡（[AnkiMiningContext.speechSubtitle]）加
  /// [speechSubtitleTag] 标签，方便以后把可能听错的句子筛出来。默认关。
  final bool tagSpeechSubtitle;

  /// [tagSpeechSubtitle] 打的标签名；空白时用 [kDefaultSpeechSubtitleTag]。
  final String speechSubtitleTag;
  final bool includeWorkTags;
  final bool allowDupes;
  final bool compactGlossaries;
  final bool embedMedia;

  /// 制卡时设的卡型（`card_type.dart`）；null = 照笔记类型的字段映射（出厂行为）。
  /// 笔记类型没有对应开关字段时不生效（[applyCardType]）。制卡按钮的
  /// [MiningRequestOverrides.cardType] 优先于它。
  final CardType? cardType;

  /// TODO-614：覆写已制卡片的范围（默认 [AnkiOverwriteScope.latest] = 仅最近一张）。
  final AnkiOverwriteScope overwriteScope;

  /// 反馈 nWWjBp3Clo：覆写已有卡时**只改哪些字段**，按笔记类型名记住。
  ///
  /// 笔记类型名 → 要覆写的字段名清单。**没有条目 = 覆写全部字段**（BUG-2606 的整卡
  /// 替换，旧行为不变）；有条目时只写清单里的字段，其余字段原样保留——预制卡组里的
  /// 释义、JLPT 标注等不会被清空，Fushi 只补句子 / 图片 / 音频。标签照旧只增不减。
  ///
  /// 不进 Profile 快照：键是笔记类型名，切 Profile 换笔记类型时各自的选择互不干扰。
  /// 读写一律经 [overwriteFieldsFor] / [withOverwriteFields]，不直接拼这张表。
  final Map<String, List<String>> overwriteFieldsByNoteType;

  /// [noteTypeName] 这种笔记类型覆写时要写的字段；`null` = 全部字段（旧行为），
  /// 空集 = 一个都不写（拍板 lt2wobUYfE：覆写被拒绝，见
  /// [rejectNoOverwriteFieldsSelectedOutcome]）。
  Set<String>? overwriteFieldsFor(String? noteTypeName) {
    if (noteTypeName == null) return null;
    final List<String>? fields = overwriteFieldsByNoteType[noteTypeName];
    if (fields == null) return null;
    return fields.toSet();
  }

  /// 记住 [noteTypeName] 的覆写字段选择。[fields] 为 `null` = 恢复「全部字段」，
  /// 删掉这个笔记类型的条目；空 = 一个字段都不写（拍板 lt2wobUYfE：「全部字段」可以
  /// 取消全选，空选择要持久化，覆写入口据此禁用 / 拒绝）。
  AnkiSettings withOverwriteFields(
    String noteTypeName,
    Iterable<String>? fields,
  ) {
    final Map<String, List<String>> next = <String, List<String>>{
      ...overwriteFieldsByNoteType,
    };
    if (fields == null) {
      next.remove(noteTypeName);
    } else {
      next[noteTypeName] = fields.toSet().toList();
    }
    return copyWith(overwriteFieldsByNoteType: next);
  }

  /// 反馈 u1ikGj0ams：点已有卡时**追加语境**（写进下一个空编号槽，见
  /// `anki_context_slots.dart`）而不是覆写的笔记类型名。没有条目 = 覆写（旧行为）。
  ///
  /// 与 [overwriteFieldsByNoteType] 同样按笔记类型名记、不进 Profile 快照；读写一律
  /// 经 [appendsContextFor] / [withAppendContext]。
  final List<String> appendContextNoteTypes;

  /// [noteTypeName] 这种笔记类型点已有卡是不是追加语境。
  bool appendsContextFor(String? noteTypeName) =>
      noteTypeName != null && appendContextNoteTypes.contains(noteTypeName);

  /// 记住 [noteTypeName] 点已有卡是追加语境（[append]）还是覆写。
  AnkiSettings withAppendContext(String noteTypeName, {required bool append}) {
    final Set<String> next = <String>{...appendContextNoteTypes};
    if (append) {
      next.add(noteTypeName);
    } else {
      next.remove(noteTypeName);
    }
    return copyWith(appendContextNoteTypes: next.toList());
  }

  /// 查重 / 反查已存在卡的搜索范围（默认 [AnkiDuplicateScope.deck] = 旧行为：
  /// 只查当前卡组及其子卡组）。仅 AnkiConnect 生效，见 [AnkiDuplicateScope]。
  final AnkiDuplicateScope duplicateScope;
  final String ankiConnectHost;
  final int ankiConnectPort;
  final String ankiConnectApiKey;
  final bool ankiConnectUseHttps;

  /// 移动端是否改用 AnkiConnect（HTTP）而不是平台原生后端。
  ///
  /// 两个移动平台的原生后端都受限：Android 的 AnkiDroid Content Provider 改不了
  /// 已存在的 note type，iOS 的 AnkiMobile 只有加卡的 URL scheme。用户在另一台
  /// 可达的机器上跑 AnkiConnect 时可以显式切过去，Lapis 样式客制化等能力随之可用。
  /// 缺键恒 false，升级不会凭空改道。
  ///
  /// 开关本身就是后端选择，与 [ankiConnectApiKey] 是否为空无关：要不要 key 由插件
  /// 配置决定，设置页打开开关时用 `AnkiConnectService.probe` 当场问插件（BUG-5899）。
  /// 持久化键名仍是 `useAnkiConnectOnAndroid`（存量偏好键冻结，见 fromJson/toJson）。
  final bool useAnkiConnectOnMobile;

  /// Lapis 卡片字号整体缩放百分比（100 = 原样）。只影响 Fushi 推送的
  /// styling 用户区段，不写卡片数据。
  final int lapisFontScalePercent;

  /// 追加到 Lapis styling 用户区段的自由 CSS（客制化显示效果）。
  final String lapisCustomCss;

  /// Fushi 上次成功推送到 Anki 的 Lapis styling 指纹（sha256）。null =
  /// 本机从未推送。自动迁移用它区分「Anki 端还是我们写的内容（可安全更新）」
  /// 与「被用户手改（不得静默覆盖）」。
  final String? lapisAppliedCssSha;

  /// Fushi 上次把**出厂基线**（`LapisNoteType.template.css`）迁移到 Anki 时，
  /// 那份基线的指纹（sha256）。null = 本机从未记录过。
  ///
  /// 启动自动迁移的闸门（PR#457 审查 §10-3，用户拍板方案甲）：只有基线**真的
  /// 变了**（vendored Lapis 或 Hibiki delta 升级）才自动推送；用户改了字号/
  /// 自定义 CSS 但没点「应用样式到 Anki」时，绝不自动写 Anki。
  /// 与 [lapisAppliedCssSha] 分工不同：后者是「上次推了什么完整 styling」，
  /// 用于漂移判定（区分自有产物与手改）。
  final String? lapisMigratedBaselineSha;

  /// Lapis 卡片上的**自定义区域**（把已有字段摆到模板的另一个位置）。
  ///
  /// 这是区域的**单一真相源**：推送到 Anki 的背面模板由它派生
  /// （[composeLapisBackTemplate]），区域的样式 CSS 也由它派生。区域只改显示，
  /// 不新增/删除任何 Anki 字段——所以增删区域不会让 Anki 要求 full sync，也
  /// 永远不会删掉卡片数据。
  final List<LapisCustomBlock> lapisCustomBlocks;

  /// Fushi 上次成功推送到 Anki 的**卡模板**指纹（sha256）。null = 本机从未推过
  /// 模板。与 [lapisAppliedCssSha] 同一套语义、各管一边：模板写坏是「卡片内容
  /// 不显示」，比 CSS 写坏严重一个量级，必须有自己的「是不是我们写的」判据，
  /// 不能借用 CSS 的指纹。
  final String? lapisAppliedTemplateSha;

  /// 上次媒体字节级去重**真删**完成时刻（epoch ms）。null = 从未跑过。
  final int? lastMediaDedupAtMs;

  /// 上次媒体去重**扫描**（含自动干跑）完成时刻（epoch ms）。null = 从未扫过。
  /// 自动处理据此按周期节流，避免每次启动都全量哈希媒体目录。
  final int? lastMediaDedupScanAtMs;

  /// 是否启用媒体去重的自动处理。**默认 false**（用户拍板方案 A 的核心：
  /// Fushi 不会主动帮你省空间）；用户可以在设置页主动打开。
  ///
  /// 打开之后的行为仍然保守：自动路径只做**干跑**并把清单提示给用户，
  /// 必须用户确认才真删——除非用户另外显式打开 [mediaDedupAutoDelete]。
  final bool mediaDedupAutoEnabled;

  /// 自动处理是否可以**跳过确认直接删**。默认 false。只有
  /// [mediaDedupAutoEnabled] 也为 true 时才有意义（UI 上是它的从属开关）。
  ///
  /// 单独一个字段而不是把「自动 = 直接删」并进上面那个开关，是因为原实现的
  /// 缺陷正是「自动路径绕过确认框」；加回自动开关不能把这个坑一起加回来。
  final bool mediaDedupAutoDelete;

  /// 卡组新卡按词频重排：词频来源（词典 / 笔记字段）。
  final AnkiRepositionSource repositionSource;

  /// 重排时勾选的词频词典名；**空 = 全部已装载**（新装的词典自动纳入）。
  final List<String> repositionDictionaries;

  /// 多本词典的复合方式名（`FrequencyAggregate.name`；这里存字符串，
  /// fushi_anki 不依赖 fushi_dictionary）。
  final String repositionAggregate;

  /// 重排时罕见词优先（默认常见词优先）。此前只活在对话框的临时
  /// 状态里；自动重排没有对话框，必须能从设置里读到它。
  final bool repositionRareFirst;

  /// 制卡成功后自动按词频重排该牌组的新卡（防抖批量、静默）。
  /// 只管 Anki；Fushi 复习有自己的开关（偏好 `srs_auto_reposition`）。
  /// 默认关：它会在用户没有点任何按钮的情况下写 Anki 的新卡位置，
  /// 必须是显式选择而不是升级送的。仅 AnkiConnect 后端真正生效
  /// （[BaseAnkiRepository.supportsDeckReposition]）。
  final bool autoRepositionEnabled;

  /// 批量制卡：制卡时不直接送 Anki，一律先存进设备端待发队列，之后一次性发送。
  /// 给「每张卡都要切到 AnkiMobile」的 iOS、切 app 很慢的墨水屏准备。默认关。
  final bool batchMiningEnabled;

  /// 连不上 Anki（确定没送到）时把卡存进待发队列，之后自动 / 手动补发；关时照原样
  /// 报失败。默认关：用户 2026-10-27 拍板——不该在用户不知情时攒一堆待发卡片。
  final bool queueUndeliveredMinesEnabled;

  /// 用「Anki 同步客户端」后端：不经 AnkiConnect，由 Fushi 写本地库再同步到
  /// AnkiWeb / 自建 Anki 同步服务器（本机要带 `fushi-anki-sync`，目前只有桌面）。
  /// 默认关。
  final bool useAnkiSyncClient;

  /// 启动 Fushi 时若本机 AnkiConnect 没在监听，就把 Anki 桌面版拉起来（issue #1949）。
  /// 默认关。判据与启动逻辑见 `AnkiDesktopLauncher.autoLaunchOnStartup`。
  final bool autoLaunchAnkiDesktop;

  /// Anki 桌面版的入口程序路径（Windows 的 `anki.exe`、macOS 的 `Anki.app`）。
  /// 空 = 未配置：macOS / Linux 回退到系统标准入口，Windows 无法启动。
  final String ankiDesktopExecutable;

  bool get isConfigured => selectedDeckId != null && selectedNoteTypeId != null;

  /// BUG-2380：不需要真卡内容就能下的结论——当前选中的牌组 + 笔记类型 + 字段映射，
  /// 能不能产出一张 Anki 不会当场拒收的卡。UI 用它决定要不要劝用户去建 Lapis。
  ///
  /// [isConfigured] 只看两个 id 非空，答不了这个问题：id 指向的牌组可能已经被用户
  /// 在 Anki 端删掉，笔记类型的首字段也可能压根没接任何模板——两种情况下卡都制不
  /// 出来，但 [isConfigured] 一律为真。
  ///
  /// 首字段判据与制卡时的 `BaseAnkiRepository.preflightNoteFields` **同源**：Anki
  /// 的 `fields_check()` 只看笔记类型的**第一个字段**，它空了就拒收整张卡（服务端
  /// 原文 `cannot create note because it is empty`）。后端没报出字段表（`fields`
  /// 为空）时无从预检，和 `preflightNoteFields` 一样放行。
  ///
  /// 有意**不**要求「必须是 Lapis」：用户自己配好的笔记类型照样能制卡，拿 Lapis 当
  /// 唯一合格线会把这些人也弹一遍窗。
  bool get canMineCards {
    if (!isConfigured) return false;
    // 选中的牌组还在不在 Anki 里。清单为空 = 这次没拉到清单（离线/没连过），
    // 无从判断，不拦。
    if (availableDecks.isNotEmpty &&
        availableDecks.every(
          (AnkiDeck d) => d.id != selectedDeckId && d.name != selectedDeckName,
        )) {
      return false;
    }
    final AnkiNoteType? noteType = selectedNoteType;
    if (noteType == null) return false;
    if (noteType.fields.isEmpty) return true;
    final String? template = fieldMappings[noteType.fields.first];
    return template != null && template.trim().isNotEmpty;
  }

  /// 选中的笔记类型已知、但 [fieldMappings] 一个字段都没映射到它（空表，或留着别的
  /// 笔记类型的字段名）时，换成按字段名推出的默认映射；否则原样返回。
  ///
  /// 这种设置下每张卡渲染出来都是空卡、必被拒收（反馈 AGLC0BuaKB：选了非 Lapis 笔记
  /// 类型后映射被置成 `{}`，批量制卡逐条失败）。只要覆盖到一个字段就视为用户自己配过，
  /// 不动。
  AnkiSettings withDefaultMappingsIfUncovered() {
    final AnkiNoteType? noteType = selectedNoteType;
    if (noteType == null || noteType.fields.isEmpty) return this;
    if (mappingsCoverNoteType(fieldMappings, noteType)) return this;
    return copyWith(
      fieldMappings: NoteTypePresets.applyDefaults(noteType, const {}),
    );
  }

  AnkiNoteType? get selectedNoteType =>
      availableNoteTypes.firstWhereOrNull((t) => t.id == selectedNoteTypeId) ??
      (selectedNoteTypeName != null
          ? availableNoteTypes.firstWhereOrNull(
              (t) => t.name == selectedNoteTypeName,
            )
          : null);

  /// 一次制卡请求**实际**用的设置：把这一次的制卡方案（[MiningRequestOverrides] 的
  /// 笔记类型与字段模板，拍板台 b1JDe8McbS）叠到设置上。制卡、覆写、查重、反查同词卡
  /// 都从这一份出发，于是「这张卡用哪个笔记类型、哪套映射」只在这里算一次，渲染里按映射
  /// 判定的规则（视频片段、句子音频字段……）看到的也是同一份。
  ///
  /// * 没有方案（或方案只调音频 / 画面）、也没设卡型 → 原样返回。
  /// * 卡型（设置的 [cardType] 与方案的 [MiningRequestOverrides.cardType]）与字段模板一起由
  ///   [MiningRequestOverrides.effectiveMapping] 叠上去（复习后端同一实现）。
  /// * 方案换笔记类型且 [availableNoteTypes] 里按名命中 → 选中它；它的每个字段取
  ///   方案模板 → 当前映射里同名字段 → 按字段名推的出厂默认（[NoteTypePresets]），都
  ///   没有就留空串（新建时不写这个字段）。
  /// * 名字找不到 → 留在设置的笔记类型上（不新建，与卡组覆盖同一纪律），只叠字段模板。
  /// * 卡组不在这里换：由后端的 `resolveTargetDeck` 按同一份覆盖项决定。
  AnkiSettings forRequest(MiningRequestOverrides? overrides) {
    final bool swapsOrTemplates =
        overrides != null &&
        (overrides.noteTypeName != null || overrides.fieldTemplates.isNotEmpty);
    if (!swapsOrTemplates && cardType == null && overrides?.cardType == null) {
      return this;
    }
    final AnkiNoteType? current = selectedNoteType;
    final AnkiNoteType? target = _swapTargetFor(overrides?.noteTypeName);
    if (target == null) {
      return copyWith(
        fieldMappings: MiningRequestOverrides.effectiveMapping(
          fieldMappings,
          overrides: overrides,
          settingsCardType: cardType,
          fieldNameOfKey: <String, String>{
            for (final String f in current?.fields ?? fieldMappings.keys) f: f,
          },
        ),
      );
    }
    final Map<String, String> presets = NoteTypePresets.applyDefaults(
      target,
      const <String, String>{},
    );
    return copyWith(
      selectedNoteTypeId: target.id,
      selectedNoteTypeName: target.name,
      fieldMappings: MiningRequestOverrides.effectiveMapping(
        <String, String>{
          for (final String field in target.fields)
            field: fieldMappings[field] ?? presets[field] ?? '',
        },
        overrides: overrides,
        settingsCardType: cardType,
        fieldNameOfKey: <String, String>{
          for (final String f in target.fields) f: f,
        },
      ),
    );
  }

  /// [forRequest] 要换去的笔记类型：方案点名了、不是当前类型、且在 [availableNoteTypes] 里按名
  /// 命中；否则 null（不换）。
  AnkiNoteType? _swapTargetFor(String? wanted) =>
      wanted == null || wanted == selectedNoteType?.name
      ? null
      : availableNoteTypes.firstWhereOrNull((t) => t.name == wanted);

  /// 方案点名的笔记类型（[MiningRequestOverrides.noteTypeName]）在这里**没有**、[forRequest]
  /// 只能留在设置的笔记类型上时，为点名的那个名字；没点名、点的就是当前类型、或换成了，为 null。
  /// Anki 各后端据它填 [MineOutcome.noteTypeFallback]（判定只在这里，与 [forRequest] 同一个
  /// [_swapTargetFor]）。
  String? noteTypeFallbackFor(MiningRequestOverrides? overrides) {
    final String? wanted = overrides?.noteTypeName;
    if (wanted == null || _swapTargetFor(wanted) != null) return null;
    return wanted == (selectedNoteType?.name ?? selectedNoteTypeName)
        ? null
        : wanted;
  }

  /// 查重 / 反查同词卡时拿去比的**第一字段值**：本设置叠上这一次的制卡方案
  /// （[forRequest]）之后，卡上第一字段会是什么。
  ///
  /// 一键「+」（方案没动第一字段的笔记类型与模板）沿用一贯口径：第一字段 = 词形
  /// [expression]。方案把第一字段换了模板（「假名」按钮写 `{reading}`）或换了笔记
  /// 类型时，卡上的第一字段就不再一定是词形，必须按那份模板渲染出来再比——否则「+假名」
  /// 永远查不到自己制过的卡。渲染只喂词形与读音（查重时手上只有这两样），模板里别的
  /// 占位符渲染为空；整段渲染为空时退回词形。
  String duplicateKeyFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) {
    final AnkiSettings effective = forRequest(overrides);
    if (identical(effective, this)) return expression;
    final AnkiNoteType? noteType = effective.selectedNoteType;
    if (noteType == null || noteType.fields.isEmpty) return expression;
    final String firstField = noteType.fields.first;
    final String? template = effective.fieldMappings[firstField];
    final bool unchanged =
        selectedNoteType?.name == noteType.name &&
        fieldMappings[firstField] == template;
    if (template == null || unchanged) return expression;
    final String rendered = AnkiHandlebarRenderer.render(
      template,
      AnkiMiningPayload(expression: expression, reading: reading),
      const AnkiMiningContext(sentence: ''),
    ).trim();
    return rendered.isEmpty ? expression : rendered;
  }

  AnkiSettings copyWith({
    int? selectedDeckId,
    String? selectedDeckName,
    int? selectedNoteTypeId,
    String? selectedNoteTypeName,
    bool clearSelectedDeck = false,
    bool clearSelectedNoteType = false,
    List<AnkiDeck>? availableDecks,
    List<AnkiNoteType>? availableNoteTypes,
    Map<String, String>? fieldMappings,
    String? tags,
    String? globalTags,
    bool? tagIncludeHibiki,
    bool? tagIncludeCategory,
    bool? tagNestTitleUnderCategory,
    bool? tagSpeechSubtitle,
    String? speechSubtitleTag,
    bool? includeWorkTags,
    bool? allowDupes,
    bool? compactGlossaries,
    bool? embedMedia,
    CardType? cardType,
    bool clearCardType = false,
    AnkiOverwriteScope? overwriteScope,
    Map<String, List<String>>? overwriteFieldsByNoteType,
    List<String>? appendContextNoteTypes,
    AnkiDuplicateScope? duplicateScope,
    String? ankiConnectHost,
    int? ankiConnectPort,
    String? ankiConnectApiKey,
    bool? ankiConnectUseHttps,
    bool? useAnkiConnectOnMobile,
    int? lapisFontScalePercent,
    String? lapisCustomCss,
    String? lapisAppliedCssSha,
    bool clearLapisAppliedCssSha = false,
    String? lapisMigratedBaselineSha,
    List<LapisCustomBlock>? lapisCustomBlocks,
    String? lapisAppliedTemplateSha,
    bool clearLapisAppliedTemplateSha = false,
    int? lastMediaDedupAtMs,
    int? lastMediaDedupScanAtMs,
    bool? mediaDedupAutoEnabled,
    bool? mediaDedupAutoDelete,
    AnkiRepositionSource? repositionSource,
    List<String>? repositionDictionaries,
    String? repositionAggregate,
    bool? repositionRareFirst,
    bool? autoRepositionEnabled,
    bool? batchMiningEnabled,
    bool? queueUndeliveredMinesEnabled,
    bool? useAnkiSyncClient,
    bool? autoLaunchAnkiDesktop,
    String? ankiDesktopExecutable,
  }) => AnkiSettings(
    selectedDeckId: clearSelectedDeck
        ? null
        : (selectedDeckId ?? this.selectedDeckId),
    selectedDeckName: clearSelectedDeck
        ? null
        : (selectedDeckName ?? this.selectedDeckName),
    selectedNoteTypeId: clearSelectedNoteType
        ? null
        : (selectedNoteTypeId ?? this.selectedNoteTypeId),
    selectedNoteTypeName: clearSelectedNoteType
        ? null
        : (selectedNoteTypeName ?? this.selectedNoteTypeName),
    availableDecks: availableDecks ?? this.availableDecks,
    availableNoteTypes: availableNoteTypes ?? this.availableNoteTypes,
    fieldMappings: fieldMappings ?? this.fieldMappings,
    tags: tags ?? this.tags,
    globalTags: globalTags ?? this.globalTags,
    tagIncludeHibiki: tagIncludeHibiki ?? this.tagIncludeHibiki,
    tagIncludeCategory: tagIncludeCategory ?? this.tagIncludeCategory,
    tagNestTitleUnderCategory:
        tagNestTitleUnderCategory ?? this.tagNestTitleUnderCategory,
    tagSpeechSubtitle: tagSpeechSubtitle ?? this.tagSpeechSubtitle,
    speechSubtitleTag: speechSubtitleTag ?? this.speechSubtitleTag,
    includeWorkTags: includeWorkTags ?? this.includeWorkTags,
    allowDupes: allowDupes ?? this.allowDupes,
    compactGlossaries: compactGlossaries ?? this.compactGlossaries,
    embedMedia: embedMedia ?? this.embedMedia,
    cardType: clearCardType ? null : (cardType ?? this.cardType),
    overwriteScope: overwriteScope ?? this.overwriteScope,
    overwriteFieldsByNoteType:
        overwriteFieldsByNoteType ?? this.overwriteFieldsByNoteType,
    appendContextNoteTypes:
        appendContextNoteTypes ?? this.appendContextNoteTypes,
    duplicateScope: duplicateScope ?? this.duplicateScope,
    ankiConnectHost: ankiConnectHost ?? this.ankiConnectHost,
    ankiConnectPort: ankiConnectPort ?? this.ankiConnectPort,
    ankiConnectApiKey: ankiConnectApiKey ?? this.ankiConnectApiKey,
    ankiConnectUseHttps: ankiConnectUseHttps ?? this.ankiConnectUseHttps,
    useAnkiConnectOnMobile:
        useAnkiConnectOnMobile ?? this.useAnkiConnectOnMobile,
    lapisFontScalePercent: lapisFontScalePercent ?? this.lapisFontScalePercent,
    lapisCustomCss: lapisCustomCss ?? this.lapisCustomCss,
    // 恢复「无标记区段」的备份时需要把指纹清回 null（视 Anki 端为来历
    // 不明，自动迁移不再动它），?? 链表达不了清空，故给显式清空开关。
    lapisAppliedCssSha: clearLapisAppliedCssSha
        ? null
        : (lapisAppliedCssSha ?? this.lapisAppliedCssSha),
    lapisMigratedBaselineSha:
        lapisMigratedBaselineSha ?? this.lapisMigratedBaselineSha,
    lapisCustomBlocks: lapisCustomBlocks ?? this.lapisCustomBlocks,
    lapisAppliedTemplateSha: clearLapisAppliedTemplateSha
        ? null
        : (lapisAppliedTemplateSha ?? this.lapisAppliedTemplateSha),
    lastMediaDedupAtMs: lastMediaDedupAtMs ?? this.lastMediaDedupAtMs,
    lastMediaDedupScanAtMs:
        lastMediaDedupScanAtMs ?? this.lastMediaDedupScanAtMs,
    mediaDedupAutoEnabled: mediaDedupAutoEnabled ?? this.mediaDedupAutoEnabled,
    mediaDedupAutoDelete: mediaDedupAutoDelete ?? this.mediaDedupAutoDelete,
    repositionSource: repositionSource ?? this.repositionSource,
    repositionDictionaries:
        repositionDictionaries ?? this.repositionDictionaries,
    repositionAggregate: repositionAggregate ?? this.repositionAggregate,
    repositionRareFirst: repositionRareFirst ?? this.repositionRareFirst,
    autoRepositionEnabled: autoRepositionEnabled ?? this.autoRepositionEnabled,
    batchMiningEnabled: batchMiningEnabled ?? this.batchMiningEnabled,
    queueUndeliveredMinesEnabled:
        queueUndeliveredMinesEnabled ?? this.queueUndeliveredMinesEnabled,
    useAnkiSyncClient: useAnkiSyncClient ?? this.useAnkiSyncClient,
    autoLaunchAnkiDesktop: autoLaunchAnkiDesktop ?? this.autoLaunchAnkiDesktop,
    ankiDesktopExecutable: ankiDesktopExecutable ?? this.ankiDesktopExecutable,
  );

  Map<String, dynamic> toJson() => {
    'selectedDeckId': selectedDeckId,
    'selectedDeckName': selectedDeckName,
    'selectedNoteTypeId': selectedNoteTypeId,
    'selectedNoteTypeName': selectedNoteTypeName,
    'availableDecks': availableDecks.map((d) => d.toJson()).toList(),
    'availableNoteTypes': availableNoteTypes.map((t) => t.toJson()).toList(),
    'fieldMappings': fieldMappings,
    'tags': tags,
    'globalTags': globalTags,
    'tagIncludeHibiki': tagIncludeHibiki,
    'tagIncludeCategory': tagIncludeCategory,
    'tagNestTitleUnderCategory': tagNestTitleUnderCategory,
    'tagSpeechSubtitle': tagSpeechSubtitle,
    'speechSubtitleTag': speechSubtitleTag,
    'includeWorkTags': includeWorkTags,
    'allowDupes': allowDupes,
    'compactGlossaries': compactGlossaries,
    'embedMedia': embedMedia,
    'cardType': cardType?.wire,
    'overwriteScope': overwriteScope.name,
    'overwriteFieldsByNoteType': overwriteFieldsByNoteType,
    'appendContextNoteTypes': appendContextNoteTypes,
    'duplicateScope': duplicateScope.name,
    'ankiConnectHost': ankiConnectHost,
    'ankiConnectPort': ankiConnectPort,
    'ankiConnectApiKey': ankiConnectApiKey,
    'ankiConnectUseHttps': ankiConnectUseHttps,
    // 键名冻结（见 fromJson 的说明）：Dart 侧是 useAnkiConnectOnMobile，
    // 落盘仍写 `useAnkiConnectOnAndroid`，老装置升级后选择不丢。
    'useAnkiConnectOnAndroid': useAnkiConnectOnMobile,
    'lapisFontScalePercent': lapisFontScalePercent,
    'lapisCustomCss': lapisCustomCss,
    'lapisAppliedCssSha': lapisAppliedCssSha,
    'lapisMigratedBaselineSha': lapisMigratedBaselineSha,
    'lapisCustomBlocks': lapisBlocksToJson(lapisCustomBlocks),
    'lapisAppliedTemplateSha': lapisAppliedTemplateSha,
    'lastMediaDedupAtMs': lastMediaDedupAtMs,
    'lastMediaDedupScanAtMs': lastMediaDedupScanAtMs,
    'mediaDedupAutoEnabled': mediaDedupAutoEnabled,
    'mediaDedupAutoDelete': mediaDedupAutoDelete,
    'repositionSource': repositionSource.name,
    'repositionDictionaries': repositionDictionaries,
    'repositionAggregate': repositionAggregate,
    'repositionRareFirst': repositionRareFirst,
    'autoRepositionEnabled': autoRepositionEnabled,
    'batchMiningEnabled': batchMiningEnabled,
    'queueUndeliveredMinesEnabled': queueUndeliveredMinesEnabled,
    'useAnkiSyncClient': useAnkiSyncClient,
    'autoLaunchAnkiDesktop': autoLaunchAnkiDesktop,
    'ankiDesktopExecutable': ankiDesktopExecutable,
  };
}

class AnkiMiningPayload {
  const AnkiMiningPayload({
    required this.expression,
    this.reading = '',
    this.matched = '',
    this.furiganaPlain = '',
    this.frequenciesHtml = '',
    this.freqHarmonicRank = '',
    this.singleFrequencyNumbers = const {},
    this.singleFrequenciesHtml = const {},
    this.glossary = '',
    this.glossaryFirst = '',
    this.singleGlossaries = const {},
    this.sourceLanguage,
    this.pitchPositions = '',
    this.pitchPositionsInline = '',
    this.pitchCategories = '',
    this.phoneticTranscriptions = '',
    this.popupSelectionText = '',
    this.popupSelectionHtml = '',
    this.glossarySelectionHighlighted = false,
    this.allowDuplicate = false,
    this.audio = '',
    this.selectedDictionary = '',
    this.dictionaryMedia = const [],
    this.overrides,
  });

  /// [allowDuplicate] 在 wire 上的键名（应用内桥的 `Map<String, String>` 与远端
  /// `/api/mine/forward` 的 `rawPayloadJson` 都用它）。
  static const String allowDuplicateKey = 'allowDuplicate';

  /// 给一份弹窗字段拍上「用户已裁决：就是要再加一张」的标记（BUG-2605）。
  ///
  /// 「卡已在 Anki」对话框的「新增为重复卡」按钮此前直接复用普通制卡回调，而两后端的
  /// `addNote` 只看 [AnkiSettings.allowDupes]（默认关）——用户明明选了「新增」，
  /// AnkiConnect 仍回 `cannot create note because it is a duplicate`、AnkiDroid 仍在
  /// `checkForDuplicates` 处拦掉，按钮等于没有。标记走 payload 而不是改 `mineEntry`
  /// 签名：制卡请求本来就以这份 map 为唯一载体，互联「制卡到服务端」转发的也是它，
  /// 主机侧 `fromJson` 原样认得，不需要另铺一条 wire 字段。
  static Map<String, String> withAllowDuplicate(Map<String, String> fields) =>
      <String, String>{...fields, allowDuplicateKey: 'true'};

  /// 本 payload 走**两条**线，编码不同，`fromJson` 必须对两条都成立：
  ///
  /// 1. **保类型的 JSON**——浏览器扩展 / 远端 API（`/api/mine`）直接把 JS 对象
  ///    序列化过来，布尔就是布尔。
  /// 2. **全字符串**——应用内 WebView 桥。`dictionary_popup_webview.dart` 与
  ///    `overlay_bridge_handlers.dart` 都把 JS 对象拍平成 `Map<String, String>`
  ///    （逐值 `.toString()`），因为下游 `ImmersionMiningRequest.fields`、
  ///    `miningHandler(fields:)`、互联转发全都是 `Map<String, String>`——Anki 的
  ///    字段渲染本来就是「字段名 → 字符串」。这条线上布尔到达时是 `"true"`/`"false"`。
  ///
  /// 本函数里 `singleGlossaries` 与 `dictionaryMedia` 早就各自按「String 或原生类型」
  /// 两分支处理（见下），**这个约定一直都在**；BUG-2089 是新加的布尔字段没跟上它，
  /// 写成裸 `as bool?`，于是第 2 条线上每一次制卡都抛
  /// `type 'String' is not a subtype of type 'bool?'`。
  ///
  /// 只认这两条线真实产生的形态，不做「任意字符串即真」的宽松解析：那会把
  /// 拼写错误静默变成 true。
  static bool _boolFromPayloadWire(Object? raw) {
    if (raw is bool) return raw;
    if (raw is String) return raw == 'true';
    return false;
  }

  /// 「词典名 → 字符串」的逐词典字段（`singleGlossaries` / `singleFrequencyNumbers` /
  /// `singleFrequenciesHtml`）在两条 wire 上的形态：WebView 桥上是 popup.js
  /// `JSON.stringify` 出来的字符串，保类型 JSON 线上是原生 Map。缺失 / 空串给空 Map。
  static Map<String, String> _stringMapFromPayloadWire(
    Map<String, dynamic> json,
    String key,
  ) {
    final Object? raw = json[key];
    if (raw is String && raw.isNotEmpty) {
      try {
        return Map<String, String>.from(jsonDecode(raw) as Map);
      } catch (e, stack) {
        fushiDebugPrint('AnkiMiningPayload.$key: $e\n$stack');
      }
    } else if (raw is Map) {
      return Map<String, String>.from(raw);
    }
    return <String, String>{};
  }

  factory AnkiMiningPayload.fromJson(Map<String, dynamic> json) {
    final Map<String, String> singleGlossaries = _stringMapFromPayloadWire(
      json,
      'singleGlossaries',
    );

    var dictionaryMedia = <DictionaryMedia>[];
    final dmRaw = json['dictionaryMedia'];
    if (dmRaw is String && dmRaw.isNotEmpty) {
      try {
        dictionaryMedia = (jsonDecode(dmRaw) as List)
            .map((e) => DictionaryMedia.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (e, stack) {
        fushiDebugPrint('AnkiMiningPayload.dictionaryMedia: $e\n$stack');
      }
    } else if (dmRaw is List) {
      dictionaryMedia = dmRaw
          .map((e) => DictionaryMedia.fromJson(e as Map<String, dynamic>))
          .toList();
    }

    return AnkiMiningPayload(
      expression: json['expression'] as String? ?? '',
      reading: json['reading'] as String? ?? '',
      matched: json['matched'] as String? ?? '',
      furiganaPlain: json['furiganaPlain'] as String? ?? '',
      frequenciesHtml: json['frequenciesHtml'] as String? ?? '',
      freqHarmonicRank: json['freqHarmonicRank'] as String? ?? '',
      singleFrequencyNumbers: _stringMapFromPayloadWire(
        json,
        'singleFrequencyNumbers',
      ),
      singleFrequenciesHtml: _stringMapFromPayloadWire(
        json,
        'singleFrequenciesHtml',
      ),
      glossary: json['glossary'] as String? ?? '',
      glossaryFirst: json['glossaryFirst'] as String? ?? '',
      singleGlossaries: singleGlossaries,
      sourceLanguage: json['sourceLanguage'] is String
          ? json['sourceLanguage'] as String
          : null,
      pitchPositions: json['pitchPositions'] as String? ?? '',
      pitchPositionsInline: json['pitchPositionsInline'] as String? ?? '',
      pitchCategories: json['pitchCategories'] as String? ?? '',
      phoneticTranscriptions: json['phoneticTranscriptions'] as String? ?? '',
      popupSelectionText: json['popupSelectionText'] as String? ?? '',
      popupSelectionHtml: json['popupSelectionHtml'] as String? ?? '',
      glossarySelectionHighlighted: _boolFromPayloadWire(
        json['glossarySelectionHighlighted'],
      ),
      allowDuplicate: _boolFromPayloadWire(json[allowDuplicateKey]),
      audio: json['audio'] as String? ?? '',
      selectedDictionary: json['selectedDictionary'] as String? ?? '',
      dictionaryMedia: dictionaryMedia,
      overrides: MiningRequestOverrides.readFrom(json),
    );
  }
  final String expression;
  final String reading;
  final String matched;
  final String furiganaPlain;
  final String frequenciesHtml;
  final String freqHarmonicRank;

  /// 词典名 → 该词典的频率数（popup.js `constructSingleFrequencyNumbers`，与
  /// [freqHarmonicRank] 同一份逐词典取数）。供 Yomitan 的
  /// `{single-frequency-number-<词典>}` 使用（BUG-4272）；没有可用数值的词典不在表里。
  final Map<String, String> singleFrequencyNumbers;

  /// 词典名 → 只含该词典的 `{frequencies}` 列表 HTML（popup.js
  /// `constructSingleFrequenciesHtml`）。供 Yomitan 的 `{single-frequency-<词典>}`。
  final Map<String, String> singleFrequenciesHtml;
  final String glossary;
  final String glossaryFirst;
  final Map<String, String> singleGlossaries;

  /// 明确的词头语言。缺失或多个词典声明不同语言时为空。
  final String? sourceLanguage;
  final String pitchPositions;

  /// `{pitch-accent-positions-inline}`：与 [pitchPositions] 同一组条目的单行变体
  /// （popup.js `constructPitchPositionInlineHtml`，不包 `<ul>`，条目间用「・」连接）。
  /// [pitchPositions] 保持 `<ul>`（BUG-2151，Lapis 靠 `#pitch-tags ul` 归一样式）。
  final String pitchPositionsInline;
  final String pitchCategories;

  /// Yomitan `ipa`-mode 词典的音标（IPA）HTML；纯声调（positions）词典恒为空。
  /// `{pitch-accent-positions}` 已默认并入音标（popup.js 制卡侧），本字段只服务
  /// 想把音标单独映射到独立字段的用户（Yomitan 命名 `{phonetic-transcriptions}`）。
  final String phoneticTranscriptions;
  final String popupSelectionText;

  /// `{popup-selection-html}`：同一次选区的 HTML 片段（popup.js
  /// `snapshotSelectionHtml`，`Range.cloneContents()` 经 `sanitizeSelectionHtmlTree`
  /// 净化，外包 `.yomitan-glossary` 并附所属词典的 scoped CSS），保留弹窗里的显示样式。
  /// [popupSelectionText] 仍是 Yomitan 兼容的纯文本，两者描述同一个选区。旧 payload
  /// 没有这个键 → 空串。
  final String popupSelectionHtml;

  /// 本次制卡里，用户选中的那一段是否**真的**作为 `<mark>` 落进了导出的释义树
  /// （popup.js 的 applyGlossarySelectionHighlight 确实插入了标记）。
  ///
  /// 只是「上报事实」，不影响 `{popup-selection-text}` / `{popup-selection-html}`
  /// 的渲染——选中内容总是照填（BUG-4756）。保留这个线上键是为了 payload 契约
  /// （互联 host 白名单、草稿持久化、BUG-2089 的类型容错）。旧 payload 没有这个键 →
  /// `false`。
  final bool glossarySelectionHighlighted;

  /// 用户在「卡已在 Anki」对话框里明确选了「新增为重复卡」（BUG-2605）。
  ///
  /// 三个后端的 `addNote` 都以 `settings.allowDupes || allowDuplicate` 决定是否放行
  /// 重复：这是**单次请求**的裁决，不改用户的全局「允许重复」偏好。旧 payload 没有
  /// 这个键 → `false` → 行为逐字节不变。见 [withAllowDuplicate]。
  final bool allowDuplicate;
  final String audio;
  final String selectedDictionary;
  final List<DictionaryMedia> dictionaryMedia;

  /// 「高级制卡」对话框里用户为**这一张卡**做的调整（卡组 / 音频 / 卡图等）。
  ///
  /// 与 [allowDuplicate] 同一先例：这是**单次请求**的裁决，随 fields map 走
  /// （键 [MiningRequestOverrides.wireKey]），所以待发队列、互联转发、暂存都不必另铺
  /// 字段；不改用户的任何全局设置。旧 payload 没有这个键（或解析失败 / 什么都没改）
  /// → `null` → 行为逐字节不变。后端只在这里读卡组覆盖，见
  /// `AnkiNoteComposer.resolveTargetDeck`。
  final MiningRequestOverrides? overrides;
}

class DictionaryMedia {
  const DictionaryMedia({
    required this.dictionary,
    required this.path,
    required this.filename,
  });

  factory DictionaryMedia.fromJson(Map<String, dynamic> json) =>
      DictionaryMedia(
        dictionary: json['dictionary'] as String? ?? '',
        path: json['path'] as String? ?? '',
        filename: json['filename'] as String? ?? '',
      );
  final String dictionary;
  final String path;
  final String filename;
}

/// 制卡来源类别：用于给卡片追加分类标签（书籍 vs 视频）。
///
/// 与 `kStatSourceBook`/`kStatSourceVideo`（主 app 的统计/收藏来源标识）一一对应，
/// 但 fushi_anki 是独立包不能依赖主 app，故在此重新声明一个无关枚举；调用方
/// （reader/video/mixin）在构造 [AnkiMiningContext] 时按各自的 `dictionarySourceType`
/// 映射进来。`null`（未指定）时不追加任何分类标签，只保留固定的 `fushi` 标签。
enum AnkiMiningSource {
  /// 书籍/EPUB 阅读、独立查词页、有声书 —— 归「书籍」分类标签。
  book,

  /// 视频字幕查词 —— 归「视频」分类标签（写入 Anki 的标签字面量为 `video`）。
  video,

  /// galgame Hook 制卡（场景卡 / texthooker 行卡）—— 归「游戏」分类标签
  /// （写入 Anki 的标签字面量为 `game`）。BUG-1137：此前枚举没有游戏来源，
  /// gal 制卡链路吃 `video` 默认值，卡片被误标成视频。
  game,

  /// 音乐模块歌词制卡（歌词页手动制卡 / 收藏夹里的音乐句）—— 归「音乐」分类标签
  /// （写入 Anki 的标签字面量为 `music`）。所有者 2026-10-24 拍板：此前沿用收藏夹
  /// 口径打成 `book`；只决定新卡，旧卡不迁移不重写。
  music,

  /// 漫画阅读器制卡（OCR 气泡查词 / 收藏夹里的漫画句）—— 归「漫画」分类标签
  /// （写入 Anki 的标签字面量为 `manga`）。反馈 uOanUXUIDt 拍板：此前漫画卡沿用
  /// 书籍口径打成 `book`；只决定新卡，旧卡不迁移不重写。
  manga,
}

/// 制卡句时间窗内主 / 副两条字幕流各自的原文（反馈 di6Ket2Np7：主字幕、副字幕分别映射到
/// Anki 字段，对齐 asbplayer 的「按字幕轨映射字段」）。渲染 `{primary-subtitle}` /
/// `{secondary-subtitle}` 用。
///
/// 取法的唯一实现在主 app 的 `subtitleStreamTextInWindow`（与制卡句同一时间窗、按重叠
/// 取 cue）；本类只是落卡链路上的载体，随 [AnkiMiningContext] 走转发 / 暂存 / 回看草稿，
/// wire 形状见 [toJson]。某条流没开、没有字幕或窗内没有重叠 cue 时对应字段为 null，
/// 渲染成空串。
class SubtitleTrackTexts {
  const SubtitleTrackTexts({
    this.primary,
    this.secondary,
    this.cues = const <SubtitleCueTiming>[],
  });

  /// 主字幕流（字幕设置里的「主字幕」）在制卡句时间窗内的原文。
  final String? primary;

  /// 副字幕流在制卡句时间窗内的原文。
  final String? secondary;

  /// 制卡句附近（时间窗前后各放宽一段）每一句字幕的起止，按出现顺序，供
  /// `{subtitle-timings}` 用。取的是主字幕流，没有主字幕才取副字幕流。
  ///
  /// 比片段宽是有意的：取字幕时最终片段区间还没定（首尾留白、「高级制卡」挪过的起止）。
  /// 制卡引擎定下区间后用 [AnkiHandlebarRenderer.encodeSubtitleTimings] 裁进片段、换成相对
  /// 秒数写进 [AnkiMiningContext.subtitleTimings]，之后的载体（转发 / 暂存 / 草稿）不再带它。
  final List<SubtitleCueTiming> cues;

  /// 什么都没有：调用方据此不带这份载体（wire 上整键省略）。
  bool get isEmpty =>
      (primary?.isEmpty ?? true) &&
      (secondary?.isEmpty ?? true) &&
      cues.isEmpty;

  /// 只留两侧原文；都没有内容时回 null。
  SubtitleTrackTexts? get withoutCues =>
      ofStored(primary: primary, secondary: secondary);

  /// wire 形状（转发 payload / 暂存 meta / 回看草稿共用）：`{"primary": ..., "secondary": ...}`，
  /// 空的一侧省略；有逐句时间时加 `"cues": [{text, startMs, endMs}]`（播放器轴毫秒）。
  Map<String, Object> toJson() => <String, Object>{
    if (primary case final String p when p.isNotEmpty) 'primary': p,
    if (secondary case final String s when s.isNotEmpty) 'secondary': s,
    if (cues.isNotEmpty)
      'cues': <Map<String, Object>>[
        for (final SubtitleCueTiming cue in cues) cue.toJson(),
      ],
  };

  /// 从持久化的两列（网页档队列 `web_mine_queue`、收藏句 / 收藏词的 `primary_subtitle` /
  /// `secondary_subtitle`）还原：空串当没有，两侧都没有内容时回 null（v187 之前的存量行）。
  /// 各表的读取点都经它，不各拼一份。
  static SubtitleTrackTexts? ofStored({
    String? primary,
    String? secondary,
    List<SubtitleCueTiming> cues = const <SubtitleCueTiming>[],
  }) {
    final SubtitleTrackTexts texts = SubtitleTrackTexts(
      primary: primary == null || primary.isEmpty ? null : primary,
      secondary: secondary == null || secondary.isEmpty ? null : secondary,
      cues: cues,
    );
    return texts.isEmpty ? null : texts;
  }

  /// [toJson] 的逆。不是对象、或两侧都没有字符串内容时回 null（老 payload 没有这个键）。
  static SubtitleTrackTexts? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? primary = json['primary'];
    final Object? secondary = json['secondary'];
    return ofStored(
      primary: primary is String ? primary : null,
      secondary: secondary is String ? secondary : null,
      cues: SubtitleCueTiming.listFromJson(json['cues']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackTexts &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.cues.length == cues.length &&
      Iterable<int>.generate(
        cues.length,
      ).every((int i) => other.cues[i] == cues[i]);

  @override
  int get hashCode => Object.hash(primary, secondary, Object.hashAll(cues));

  @override
  String toString() =>
      'SubtitleTrackTexts(primary: $primary, secondary: $secondary, '
      'cues: $cues)';
}

/// 一句字幕在**播放器轴**上的起止（毫秒，已计入字幕延迟）。[SubtitleTrackTexts.cues] 的元素。
class SubtitleCueTiming {
  const SubtitleCueTiming({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  final String text;
  final int startMs;
  final int endMs;

  Map<String, Object> toJson() => <String, Object>{
    'text': text,
    'startMs': startMs,
    'endMs': endMs,
  };

  /// [toJson] 的列表版的逆：不是列表回空表，坏条目（缺文本 / 时刻、区间非正）跳过。
  static List<SubtitleCueTiming> listFromJson(Object? json) =>
      <SubtitleCueTiming>[
        if (json is List)
          for (final Object? e in json)
            if (e is Map)
              if ((e['text'], e['startMs'], e['endMs']) case (
                final String text,
                final num start,
                final num end,
              ) when text.trim().isNotEmpty && end > start)
                SubtitleCueTiming(
                  text: text,
                  startMs: start.round(),
                  endMs: end.round(),
                ),
      ];

  @override
  bool operator ==(Object other) =>
      other is SubtitleCueTiming &&
      other.text == text &&
      other.startMs == startMs &&
      other.endMs == endMs;

  @override
  int get hashCode => Object.hash(text, startMs, endMs);

  @override
  String toString() => 'SubtitleCueTiming($startMs-$endMs $text)';
}

/// 「卡图要遮住」的 Anki 标签：Lapis 与 Fushi 卡片模板都把标签写进图片容器的 class，
/// 样式表按 `.NSFW` 打模糊。字面量必须与样式表一致。
const String kAnkiNsfwTag = 'NSFW';

/// 笔记标签里有没有 [kAnkiNsfwTag]（Anki 标签不分大小写）。
bool ankiTagsMarkNsfw(Iterable<String> tags) =>
    tags.any((String tag) => tag.toUpperCase() == kAnkiNsfwTag);

class AnkiMiningContext {
  const AnkiMiningContext({
    required this.sentence,
    this.cueSentence,
    this.sentenceFurigana = '',
    this.sentenceReading = '',
    this.subtitleTracks,
    this.documentTitle,
    this.coverPath,
    this.nsfwCover = false,
    this.speechSubtitle = false,
    this.sentenceAudioPath,
    this.originalSentenceAudioMissed = false,
    this.synchronizedVideo = false,
    this.sentenceOffset,
    this.source,
    this.bookTitleTag,
    this.collectionTag,
    this.seriesTitle,
    this.charPositionText,
    this.clipStartMs,
    this.clipEndMs,
    this.subtitleTimings = '',
    this.sourceLink,
    this.sourceUrl,
  });
  final String sentence;
  final String? cueSentence;

  /// 来源明确标注的整句读音。没有来源 ruby 时两个映射都留空。
  final String sentenceFurigana;
  final String sentenceReading;

  /// 制卡句时间窗内主 / 副字幕流的原文（`{primary-subtitle}` / `{secondary-subtitle}`）。
  /// 只有带字幕流的来源（视频页）有值；其余来源为 null，两个占位符渲染成空串。
  final SubtitleTrackTexts? subtitleTracks;
  final String? documentTitle;
  final String? coverPath;

  /// 卡图来自 NSFW 作品、卡面上要默认遮住：落卡时追加 [kAnkiNsfwTag] 标签，卡片模板按它
  /// 打模糊、点按看原图。卡里存的始终是原图。
  final bool nsfwCover;

  /// 制卡句来自 Fushi 语音识别生成的字幕 / 歌词。开了
  /// [AnkiSettings.tagSpeechSubtitle] 时落卡追加 [AnkiSettings.speechSubtitleTag]。
  final bool speechSubtitle;
  final String? sentenceAudioPath;

  /// 来源本来有这句的原声（挂了有声书、漫画有声成品、正在捕获的应用声音），但这次没取到。
  /// 这种卡不用朗读声音顶替：合成音会把「原声没取到」盖过去（BUG-172）。
  final bool originalSentenceAudioMissed;

  /// Explicit opt-in for a cover video muxed with this sentence's audio.
  /// The shared renderer references it once in the native playback queue.
  /// Existing image and galgame callers keep their original media behavior.
  final bool synchronizedVideo;
  final int? sentenceOffset;

  /// 制卡来源类别；决定追加哪个分类标签（见 [AnkiMiningSource]）。`null` 时不追加分类标签。
  final AnkiMiningSource? source;

  /// TODO-681 / BUG-393：「自动添加书名到标签」开关开启时，调用方（reader / video）
  /// 算好的**已清洗书名/番名标签**（空格/Tab→下划线，单个 Anki tag 字面量）；开关关闭
  /// 或无标题时为 `null`，[BaseAnkiRepository.buildNoteTags] 不追加。
  ///
  /// 为什么放 context 而非 [AnkiSettings]：开关真值源是主 app 的
  /// `PreferencesRepository.autoAddBookNameToTags`，而 fushi_anki 是独立包不能依赖主
  /// app；标题来源也按来源不同（书=书名 / 视频=番名）。故由调用方读开关 + 取标题 + 清洗后
  /// 注入，本包只负责按既有 [buildNoteTags] 去重规则追加，与 `book`/`video` 分类标签同构。
  final String? bookTitleTag;

  /// 「自动添加书名到标签」开关开启且当前条目**归属某合集**时，调用方（reader / video）
  /// 算好的**已清洗合集名标签**（空格/Tab→下划线，单个 Anki tag 字面量）；不属任何合集、
  /// 开关关闭或无合集名时为 `null`，[BaseAnkiRepository.buildNoteTags] 不追加。
  ///
  /// 与 [bookTitleTag] 并列：视频从播放列表（系列）名取、reader 从书所属合集反查取，
  /// 二者字面量不同则各成一个 tag（Anki 里可按系列聚合、也可按单集/单本区分）；相同时由
  /// [buildNoteTags] 去重合并。见视频 `lookup_mining` / reader `mining` 注入点。
  final String? collectionTag;

  /// 出处的上一级（系列 / 合集 / 播放列表的**原样名字**，不清洗）：SRS 出处按「系列 → 集」两级分组
  /// （`SrsSourceRef.seriesTitle`，反馈 MCJLSBR5Wg）。与 [collectionTag] 是同一个来源，但不受「自动添加书名到
  /// 标签」开关影响、也不做标签清洗——它是出处层级，不是标签。不属任何系列时 null。
  final String? seriesTitle;

  /// 「制卡位置写入 MiscInfo」开关（冻结偏好键 `auto_add_char_position_to_tags`）开启时，
  /// 调用方（小说阅读器）按界面语言格式化好的**制卡位置文本**（如「制卡位置：第 12345 字」）：
  /// 这张卡是在全书第几个学习字（`countStudyChars` 口径）处制的。开关关闭、非小说来源、
  /// 或锚点取不到（章字数未算完 / JS 拿不到 caret）时为 `null`，什么都不写——宁可不写，
  /// 也不写一个「第 0 字」冒充书首。
  ///
  /// 落点由 [AnkiNoteComposer.charPositionTargetField] 判定（Lapis = `MiscInfo`，其它笔记
  /// 类型 = 映射里的 MiscInfo 等价字段，没有就不写），追加在该字段渲染值之后。不再进 Anki
  /// 标签（反馈 MhQHXQI-sB：`chars_12345` 一卡一个，把标签列表撑爆）。
  ///
  /// 真值源（章内锚 + 每章累计前缀）与 i18n 都在主 app，fushi_anki 是独立包拿不到，故由
  /// 调用方算好文本后注入。
  final String? charPositionText;

  /// 本张卡截取的媒体片段起止（毫秒，媒体时间轴上的**偏移**，非 wall-clock 时刻，
  /// 故按术语表用 `Ms` 后缀）。渲染 `{clip-timestamp}` 用。
  ///
  /// 只有带时间轴的来源才有值：视频页 / 网页视频 / YouTube 由
  /// `ImmersionMiningRequest.clipStartMs|clipEndMs`（已过
  /// `miningClipTimeMs` 的字幕轴→播放器轴校正）经引擎原样透传。
  ///
  /// 两种「没有时间窗」殊途同归地渲染成空串：galgame 走沉浸引擎但恒填 0/0
  /// （`external_window_mining.dart`），书籍根本不进引擎、直接组 context 而不写
  /// 这两个参数（取默认 `null`）。判据见
  /// [AnkiHandlebarRenderer.formatClipTimestamp]。
  final int? clipStartMs;
  final int? clipEndMs;

  /// `{subtitle-timings}` 的成品值：片段内逐句字幕的 `[{"text","start","end"}]` JSON（秒，
  /// 相对导出片段开头），由制卡引擎在片段区间定下后算好
  /// （[AnkiHandlebarRenderer.encodeSubtitleTimings]）。没有字幕时间的来源为空串。
  final String subtitleTimings;

  /// Portable card origin; survives media upload and backend forwarding.
  final CardSourceLink? sourceLink;

  /// 卡片来源的外部网址（app 内浏览器制卡时是当前网页，已去掉 `#片段`）。
  ///
  /// 与 [sourceLink] 是两种来源：[sourceLink] 是书库内可回跳的定位，优先；没有库内
  /// 定位时 `{source-link}` 渲染成指向此网址的 `<a>`（标题取 [documentTitle]），见
  /// [AnkiHandlebarRenderer.renderSourceLink]。只认 http(s)，其它 scheme 不出链接。
  final String? sourceUrl;

  /// Used when updating an existing note: its marker identity must survive a
  /// newly captured position, and legacy notes must not acquire dangling URLs.
  AnkiMiningContext withSourceLink(CardSourceLink? value) => AnkiMiningContext(
    sentence: sentence,
    cueSentence: cueSentence,
    sentenceFurigana: sentenceFurigana,
    sentenceReading: sentenceReading,
    subtitleTracks: subtitleTracks,
    documentTitle: documentTitle,
    coverPath: coverPath,
    nsfwCover: nsfwCover,
    speechSubtitle: speechSubtitle,
    sentenceAudioPath: sentenceAudioPath,
    originalSentenceAudioMissed: originalSentenceAudioMissed,
    synchronizedVideo: synchronizedVideo,
    sentenceOffset: sentenceOffset,
    source: source,
    bookTitleTag: bookTitleTag,
    collectionTag: collectionTag,
    seriesTitle: seriesTitle,
    charPositionText: charPositionText,
    clipStartMs: clipStartMs,
    clipEndMs: clipEndMs,
    subtitleTimings: subtitleTimings,
    sourceLink: value,
    sourceUrl: sourceUrl,
  );

  /// 渲染前把两个**本地媒体路径**换成 backend 落盘后的媒体引用
  /// （`<img src=...>` / `[sound:...]`），其余字段原样带过。
  ///
  /// **落卡路径必须用它，不许再手抄字段。** 此前两个 backend 各自 `AnkiMiningContext(...)`
  /// 逐字段重建这份 context，于是每给本类加一个字段就漏抄一次：`{clip-timestamp}`
  /// 刚加上就整条落卡路径恒空串（渲染器读的是重建出来的那份），而直调渲染器的单测
  /// 结构上照不到。收敛到这里之后，新增字段自动跟着走。
  ///
  /// 两个媒体参数**必传**且允许显式 `null`：媒体没落地时就该把路径清空，
  /// 绝不能退回本地临时文件路径——那会把一个 Anki 读不到的路径写进卡片。
  AnkiMiningContext withMediaRefs({
    required String? coverRef,
    required String? sentenceAudioRef,
  }) => AnkiMiningContext(
    sentence: sentence,
    cueSentence: cueSentence,
    sentenceFurigana: sentenceFurigana,
    sentenceReading: sentenceReading,
    subtitleTracks: subtitleTracks,
    documentTitle: documentTitle,
    coverPath: coverRef,
    nsfwCover: nsfwCover,
    speechSubtitle: speechSubtitle,
    sentenceAudioPath: sentenceAudioRef,
    originalSentenceAudioMissed: originalSentenceAudioMissed,
    synchronizedVideo: synchronizedVideo,
    sentenceOffset: sentenceOffset,
    source: source,
    bookTitleTag: bookTitleTag,
    collectionTag: collectionTag,
    seriesTitle: seriesTitle,
    charPositionText: charPositionText,
    clipStartMs: clipStartMs,
    clipEndMs: clipEndMs,
    subtitleTimings: subtitleTimings,
    sourceLink: sourceLink,
    sourceUrl: sourceUrl,
  );
}

/// 制卡内容占位符（字段映射里写的 `{xxx}`）的唯一登记表（架构重构 K5）：选择器候选
/// （[AnkiHandlebarOptions.coreOptions]）、旧别名标注（[AnkiHandlebarOptions.deprecatedAliases]）
/// 与渲染分派（[AnkiHandlebarRenderer]）都从这一张表出，加一个占位符只改这里，渲染的 `switch`
/// 会在编译期逼出漏接。
///
/// [wire] 是写进用户字段映射 / 卡片模板的字面量，**冻结**（持久化数据）。按词典名展开的
/// `{single-glossary-<名>}` / `{single-frequency-<名>}` 与任意 n 的 `{glossary-first-<n>}` 是
/// 带参数的模式，不在表里：表里认不出时由渲染器按前缀 / 模式再认。
enum AnkiHandlebar {
  expression('{expression}'),
  reading('{reading}'),
  furiganaPlain('{furigana-plain}'),
  audio('{audio}'),
  glossary('{glossary}'),
  glossaryFirst('{glossary-first}'),
  glossaryFirst2('{glossary-first-2}'),
  glossaryFirst3('{glossary-first-3}'),
  selectedGlossary('{selected-glossary}'),
  popupSelectionText('{popup-selection-text}'),
  popupSelectionHtml('{popup-selection-html}'),
  sentence('{sentence}'),
  sentenceFurigana('{sentence-furigana}'),
  sentenceReading('{sentence-reading}'),
  cueSentence('{cue-sentence}'),
  primarySubtitle('{primary-subtitle}'),
  secondarySubtitle('{secondary-subtitle}'),
  frequencies('{frequencies}'),
  frequencyHarmonicRank('{frequency-harmonic-rank}'),
  pitchAccentPositions('{pitch-accent-positions}'),
  pitchAccentPositionsInline('{pitch-accent-positions-inline}'),
  pitchAccentCategories('{pitch-accent-categories}'),
  phoneticTranscriptions('{phonetic-transcriptions}'),
  documentTitle('{document-title}'),
  sourceLink('{source-link}'),
  url('{url}'),
  urlPlain('{url-plain}'),
  clipTimestamp('{clip-timestamp}'),
  subtitleTimings('{subtitle-timings}'),
  cardImage('{card-image}'),
  cardVideo('{card-video}'),
  bookCover('{book-cover}', deprecatedAlias: true),
  videoClip('{video-clip}', deprecatedAlias: true),
  sentenceAudio('{sentence-audio}');

  const AnkiHandlebar(this.wire, {this.deprecatedAlias = false});

  final String wire;

  /// 历史命名的旧别名：语义与新键完全等价、渲染同一个值，保留只为兼容老配置与老卡片模板；
  /// 选择器里默认隐藏、用着时标「已弃用」。
  final bool deprecatedAlias;

  static final Map<String, AnkiHandlebar> _byWire = <String, AnkiHandlebar>{
    for (final AnkiHandlebar h in AnkiHandlebar.values) h.wire: h,
  };

  /// [wire] 对应的占位符；不认识（含带参数的模式）返回 null。
  static AnkiHandlebar? fromWire(String wire) => _byWire[wire];
}

class AnkiHandlebarRenderer {
  static final _handlebarRegex = RegExp(r'\{[^}]*\}');
  static const _singleGlossaryPrefix = '{single-glossary-';

  /// Yomitan 逐词典频率标记（BUG-4272）。`-number-` 版必须先于短前缀判断：
  /// `{single-frequency-number-x}` 同样以 `{single-frequency-` 开头。
  static const _singleFrequencyNumberPrefix = '{single-frequency-number-';
  static const _singleFrequencyPrefix = '{single-frequency-';

  /// `{glossary-first-<n>}`：前 n 本词典的释义（`{glossary-first}` 的多本版）。
  static final RegExp _glossaryFirstNPattern = RegExp(
    r'^\{glossary-first-(\d+)\}$',
  );

  /// [template] 是不是一个主释义字段：用到的占位符全是「长按选词典」会改变内容的那几个
  /// （`{glossary-first}` / `{selected-glossary}` / `{glossary-first-<n>}`），占位符之外的
  /// 固定 HTML 不影响。混着句子、音频等别的占位符时不算——重渲染会把那些一起换掉。
  static bool isMainDefinitionTemplate(String template) {
    final Iterable<RegExpMatch> tokens = _handlebarRegex.allMatches(template);
    return tokens.isNotEmpty &&
        tokens.every((RegExpMatch m) {
          final String token = m.group(0)!;
          return token == AnkiHandlebar.glossaryFirst.wire ||
              token == AnkiHandlebar.selectedGlossary.wire ||
              _glossaryFirstNPattern.hasMatch(token);
        });
  }

  /// [payload] 里有没有 [dictionary] 的释义（与渲染同一套认名规则）。
  static bool hasGlossaryOf(AnkiMiningPayload payload, String dictionary) =>
      _singleGlossaryForDictionary(payload, dictionary).trim().isNotEmpty;

  static String render(
    String template,
    AnkiMiningPayload payload,
    AnkiMiningContext context,
  ) => template.replaceAllMapped(
    _handlebarRegex,
    (match) => _handlebarToValue(match.group(0)!, payload, context),
  );

  static String _handlebarToValue(
    String handlebar,
    AnkiMiningPayload payload,
    AnkiMiningContext context,
  ) {
    // 登记表里的占位符先认（每个都有自己的分支，`switch` 在编译期逼出漏接）；带参数的模式
    // （按词典名展开、任意 n 的 `{glossary-first-<n>}`）只处理表外的写法。
    final AnkiHandlebar? known = AnkiHandlebar.fromWire(handlebar);
    if (known == null) return _patternValue(handlebar, payload);
    switch (known) {
      case AnkiHandlebar.expression:
        return payload.expression;
      case AnkiHandlebar.reading:
        return payload.reading;
      case AnkiHandlebar.furiganaPlain:
        return payload.furiganaPlain;
      case AnkiHandlebar.audio:
        return payload.audio;
      case AnkiHandlebar.glossary:
        return payload.glossary;
      // BUG-1035：「首选词典释义」= 用户在弹窗里长按选中的那本，没长按才退回排在第一位
      // 的那本（[AnkiMiningPayload.glossaryFirst]，popup.js 的 singleGlossaries 首项）。
      //
      // 此前这里只读 glossaryFirst，而全模板里只有 {selected-glossary} 消费
      // [AnkiMiningPayload.selectedDictionary]。Lapis 出厂默认把 MainDefinition 映射成
      // {glossary-first}（lapis_note_type.dart），于是长按选词典对绝大多数用户是**死交互**：
      // 弹窗把词典标题染成主题色加粗（popup.css `.dict-label.selected`）给了明确「已选中」
      // 反馈，制出来的卡片主释义却恒是第一本。长按选中本就是「这张卡我要这本词典的释义」，
      // 让 first 退化成「无选中时的兜底」消除了这个特殊情况，无需任何用户改字段映射。
      //
      // 零破坏：没长按 → selectedDictionary 为空 → _singleGlossaryForDictionary 返回 ''
      // → 原样退回 glossaryFirst，行为逐字节不变。选中的词典名在 singleGlossaries 里查
      // 不到（理论上不该发生：两者同源于同一 dictName）时同样退回，不产出空字段。
      case AnkiHandlebar.glossaryFirst:
        final String selectedGlossary = _singleGlossaryForDictionary(
          payload,
          payload.selectedDictionary,
        );
        return selectedGlossary.isNotEmpty
            ? selectedGlossary
            : payload.glossaryFirst;
      case AnkiHandlebar.selectedGlossary:
        return _singleGlossaryForDictionary(
          payload,
          payload.selectedDictionary,
        );
      case AnkiHandlebar.popupSelectionText:
        // 选中内容总是如实填入，即使同一段已作为 <mark> 高亮进了释义字段
        // （BUG-4756：此前在 Lapis 下让位成空，SelectionText 字段就丢了选中文字）。
        return _plain(payload.popupSelectionText);
      case AnkiHandlebar.popupSelectionHtml:
        return popupSelectionHtmlValue(payload);
      case AnkiHandlebar.sentence:
        return _sentenceValue(payload, context);
      case AnkiHandlebar.sentenceFurigana:
        return context.sentenceFurigana;
      case AnkiHandlebar.sentenceReading:
        return context.sentenceReading;
      case AnkiHandlebar.cueSentence:
        return _cueSentenceValue(payload, context);
      case AnkiHandlebar.primarySubtitle:
        return _boldMatched(context.subtitleTracks?.primary ?? '', payload);
      case AnkiHandlebar.secondarySubtitle:
        return _boldMatched(context.subtitleTracks?.secondary ?? '', payload);
      case AnkiHandlebar.frequencies:
        return payload.frequenciesHtml;
      case AnkiHandlebar.frequencyHarmonicRank:
        return payload.freqHarmonicRank;
      case AnkiHandlebar.pitchAccentPositions:
        return payload.pitchPositions;
      case AnkiHandlebar.pitchAccentPositionsInline:
        return payload.pitchPositionsInline;
      case AnkiHandlebar.pitchAccentCategories:
        return payload.pitchCategories;
      case AnkiHandlebar.phoneticTranscriptions:
        return payload.phoneticTranscriptions;
      case AnkiHandlebar.documentTitle:
        return _plain(context.documentTitle ?? '');
      case AnkiHandlebar.sourceLink:
        return renderSourceLink(context);
      case AnkiHandlebar.url:
        return renderSourceUrl(context);
      case AnkiHandlebar.urlPlain:
        return const HtmlEscape(
          HtmlEscapeMode.element,
        ).convert(webSourceUrlOf(context.sourceUrl)?.toString() ?? '');
      case AnkiHandlebar.clipTimestamp:
        return formatClipTimestamp(context.clipStartMs, context.clipEndMs);
      case AnkiHandlebar.subtitleTimings:
        return context.subtitleTimings;
      // {card-image} 是通用图片键（书籍封面 / 视频 GIF 共用，语义中性、名副其实）：
      // 阅读器场景 coverPath 是书籍封面，视频场景 coverPath 是 GIF/降级帧（见 video
      // lookup_mining）。这是 Lapis Picture 字段的默认映射（TODO-1298）。
      case AnkiHandlebar.cardVideo:
      case AnkiHandlebar.cardImage:
        return context.coverPath ?? '';
      // {book-cover} / {video-clip} 是 {card-image} 的旧别名（历史命名），保留以兼容
      // 老配置与老卡片模板：三者都读同一个 coverPath，运行时零分叉、媒体嵌入零改动。
      case AnkiHandlebar.bookCover:
        return context.coverPath ?? '';
      case AnkiHandlebar.videoClip:
        return context.coverPath ?? '';
      // {sentence-audio} 是句子音频的通用键（语义中性、名副其实）：对应 Lapis
      // SentenceAudio 字段的默认映射，值就是 sentenceAudioPath（有声书 cue / 视频
      // 例句音频片段）。旧别名 {sasayaki-audio} 已由 BaseAnkiRepository 的
      // 载入期迁移一次性改写为本键，渲染器不再受理。
      case AnkiHandlebar.sentenceAudio:
        return context.sentenceAudioPath ?? '';
      // 选择器里的两个固定候选；其余 n 的 `{glossary-first-<n>}` 由 [_patternValue] 的通用模式处理。
      case AnkiHandlebar.glossaryFirst2:
        return _firstGlossaries(payload, 2);
      case AnkiHandlebar.glossaryFirst3:
        return _firstGlossaries(payload, 3);
    }
  }

  /// 表外的带参数占位符；都不是返回空串（未知 handlebar 不让整张卡制卡失败）。
  static String _patternValue(String handlebar, AnkiMiningPayload payload) {
    if (handlebar.startsWith(_singleGlossaryPrefix)) {
      final dictionary = handlebar.substring(
        _singleGlossaryPrefix.length,
        handlebar.length - 1,
      );
      return _singleGlossaryForDictionary(payload, dictionary);
    }
    if (handlebar.startsWith(_singleFrequencyNumberPrefix)) {
      return _valueForDictionary(
        payload.singleFrequencyNumbers,
        handlebar.substring(
          _singleFrequencyNumberPrefix.length,
          handlebar.length - 1,
        ),
      );
    }
    if (handlebar.startsWith(_singleFrequencyPrefix)) {
      return _valueForDictionary(
        payload.singleFrequenciesHtml,
        handlebar.substring(
          _singleFrequencyPrefix.length,
          handlebar.length - 1,
        ),
      );
    }
    final RegExpMatch? firstN = _glossaryFirstNPattern.firstMatch(handlebar);
    if (firstN != null) {
      // 用户手写模板里的超长数字（溢出 int64）不能让整张卡制卡失败：
      // 解析不了就当作无效 handlebar，与未知 handlebar 同样给空串。
      final int? count = int.tryParse(firstN.group(1)!);
      return count == null ? '' : _firstGlossaries(payload, count);
    }
    return '';
  }

  /// 作品标题自身作为来源链接；无定位时保留普通标题，不额外重复标题。
  static String renderSourceLink(AnkiMiningContext context) {
    final String title = context.documentTitle ?? '';
    final CardSourceLink? source = context.sourceLink;
    if (source == null) {
      final Uri? url = webSourceUrlOf(context.sourceUrl);
      if (url != null) {
        // 无标题时用主机名作链接文字：同 toHtml 缺省标签，不落任何自然语言。
        final String label = title.trim().isEmpty ? url.host : title.trim();
        return '<a href="'
            '${const HtmlEscape(HtmlEscapeMode.attribute).convert(url.toString())}'
            '">${const HtmlEscape(HtmlEscapeMode.element).convert(label)}</a>';
      }
      return const HtmlEscape(HtmlEscapeMode.element).convert(title);
    }
    // 无标题时退回 toHtml 的语言中性缺省标签：这是写进用户 Anki 卡面的文本，
    // 17 种界面语言共用一份模板，不能落任何一种自然语言。
    if (title.trim().isEmpty) return source.toHtml();
    return source.toHtml(label: title);
  }

  /// `{url}`：网页来源的链接，文字就是网址本身（与 Yomitan 同名占位符一致）。没有网页来源
  /// （书籍、本地视频、隐身窗口）渲染成空串。只要网址不要链接用 `{url-plain}`。
  static String renderSourceUrl(AnkiMiningContext context) {
    final Uri? url = webSourceUrlOf(context.sourceUrl);
    if (url == null) return '';
    return '<a href="'
        '${const HtmlEscape(HtmlEscapeMode.attribute).convert(url.toString())}'
        '">${const HtmlEscape(HtmlEscapeMode.element).convert(url.toString())}'
        '</a>';
  }

  /// [AnkiMiningContext.sourceUrl] 能否作为卡面链接：只认带主机的 http(s) 网址；
  /// 空 / 解析失败 / `javascript:` 等其它 scheme 一律 null（不往卡面写可执行链接）。
  static Uri? webSourceUrlOf(String? raw) {
    final String value = raw?.trim() ?? '';
    if (value.isEmpty) return null;
    final Uri? url = Uri.tryParse(value);
    if (url == null || url.host.isEmpty) return null;
    if (url.scheme != 'http' && url.scheme != 'https') return null;
    return url;
  }

  /// 把媒体片段起止（毫秒偏移）渲染成人类可读的 `HH:MM:SS - HH:MM:SS`。
  ///
  /// 「有没有有效时间窗」的判据**只有这一条**：`endMs > startMs`。它与
  /// `ImmersionMiningRequest.hasClipWindow` 同语义——**不是** `hasRange`：后者在窗几何
  /// 之外还要求「有可裁的源」，是引擎的抽取开关，与卡面显示无关（BUG-2080 把这两层
  /// 拆开之前它们是同一个 getter）。包不能依赖主 app，故各自自足而非复制出第二套
  /// 规则；所以所有上游——引擎、远端转发——一律**原样传原值**，
  /// 不在各自那头先判一遍再决定传不传 `null`。
  ///
  /// 于是两种「本来就没有时间窗」的情形自然落进同一个出口而渲染成空串：无时间轴
  /// 来源两端为 `null`（书籍）或恒 0/0（galgame）；视频侧取不到 cue 时同样兜底成
  /// 0/0。挡掉的是**「压根没有窗」**，不是「窗很短」——判据在毫秒空间而显示截断到秒，
  /// 所以一个真实存在的 0~0.4 秒片段会渲染成 `00:00:00 - 00:00:00`。那是秒级截断的
  /// 真实结果（片段确实在第 0 秒），不是无中生有的伪信息，故不额外拦。
  static String formatClipTimestamp(int? startMs, int? endMs) {
    if (startMs == null || endMs == null) return '';
    if (endMs <= startMs) return '';
    return '${_clipClockToken(startMs)} - ${_clipClockToken(endMs)}';
  }

  /// [cues]（播放器轴毫秒）→ `{subtitle-timings}` 的 JSON：`[{"text","start","end"}]`，`start` /
  /// `end` 是相对片段开头的秒数（毫秒精度），裁到片段 `[clipStartMs, clipEndMs)` 内；完全落在
  /// 片段外的句子不写。片段区间非正或一句都没有时是空串。
  ///
  /// 文本里的 `<` `>` `&` 写成 `\u003c` 这类 JSON 转义：字段值是 HTML，这样无论模板把它放进
  /// 标签内容还是 `<script>`，原样 `JSON.parse` 都得到原文，不会被当成标签。
  static String encodeSubtitleTimings(
    List<SubtitleCueTiming> cues, {
    required int clipStartMs,
    required int clipEndMs,
  }) {
    final List<Map<String, Object>> lines = <Map<String, Object>>[
      for (final SubtitleCueTiming cue in cues)
        if ((
              cue.startMs > clipStartMs ? cue.startMs : clipStartMs,
              cue.endMs < clipEndMs ? cue.endMs : clipEndMs,
            )
            case (final int start, final int end) when end > start)
          <String, Object>{
            'text': cue.text,
            'start': (start - clipStartMs) / 1000,
            'end': (end - clipStartMs) / 1000,
          },
    ];
    if (lines.isEmpty) return '';
    return jsonEncode(lines)
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        .replaceAll('&', r'\u0026');
  }

  /// 毫秒偏移 → `HH:MM:SS`（截断到秒；负值钳到 0）。
  static String _clipClockToken(int ms) {
    final int totalSeconds = (ms < 0 ? 0 : ms) ~/ 1000;
    final String hh = (totalSeconds ~/ 3600).toString().padLeft(2, '0');
    final String mm = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final String ss = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  /// `{popup-selection-html}` 的值：有选区快照 HTML 就用它（带所属词典 scoped CSS）；
  /// 快照缺席而纯文本在（旧 payload / 草稿、调用方传的文本不是这次快照、快照失败）时
  /// 退回转义后的纯文本，换行转 `<br>`。三个预设的选中字段默认映射到这个占位符
  /// （拍板 RdmYdegMPJ），不退回就会在这些情况下把原本有内容的字段写成空。
  @visibleForTesting
  static String popupSelectionHtmlValue(AnkiMiningPayload payload) {
    if (payload.popupSelectionHtml.isNotEmpty) {
      return payload.popupSelectionHtml;
    }
    final String text = payload.popupSelectionText;
    if (text.isEmpty) return '';
    return const HtmlEscape(
      HtmlEscapeMode.element,
    ).convert(text).replaceAll(RegExp(r'\r\n|\r|\n'), '<br>');
  }

  static String _singleGlossaryForDictionary(
    AnkiMiningPayload payload,
    String dictionary,
  ) {
    return _valueForDictionary(payload.singleGlossaries, dictionary);
  }

  static String? _singleGlossaryKeyForDictionary(
    AnkiMiningPayload payload,
    String dictionary,
  ) => _dictionaryKeyIn(payload.singleGlossaries.keys, dictionary);

  /// 逐词典表 [byDictionary] 里 [dictionary] 对应的值；查不到给空串。
  static String _valueForDictionary(
    Map<String, String> byDictionary,
    String dictionary,
  ) {
    final String? key = _dictionaryKeyIn(byDictionary.keys, dictionary);
    return key == null ? '' : byDictionary[key]!;
  }

  /// 模板里写的 [dictionary] 在逐词典表键 [keys]（词典真名）里对应的键，依次：
  /// 1. 精确命中；
  /// 2. 去掉 `[n]` 后缀的归一化名命中；
  /// 3. Yomitan 的 kebab 名命中——Yomitan 生成的逐词典标记一律是
  ///    `getKebabCase(词典名)`（`anki-template-util.js`），用户从 Yomitan 抄来的
  ///    `{single-frequency-number-jiten}` 写的是 `jiten` 而不是词典真名 `Jiten`。
  /// 查不到返回 null。
  static String? _dictionaryKeyIn(Iterable<String> keys, String dictionary) {
    if (dictionary.isEmpty) return null;
    if (keys.contains(dictionary)) return dictionary;
    final String normalized = _normalizeDictionaryName(dictionary);
    for (final String key in keys) {
      if (_normalizeDictionaryName(key) == normalized) return key;
    }
    final String kebab = yomitanKebabCase(dictionary);
    if (kebab.isEmpty) return null;
    for (final String key in keys) {
      if (yomitanKebabCase(key) == kebab) return key;
    }
    return null;
  }

  /// Yomitan `getKebabCase`（`ext/js/data/anki-template-util.js`）的逐字移植：
  /// 空白 / 下划线 / 全角空格 → `-`，去掉字母数字与 `-` 以外的字符，合并连续 `-`，
  /// 去首尾 `-`，转小写。
  static String yomitanKebabCase(String name) => name
      .replaceAll(RegExp(r'[\s_\u3000]'), '-')
      .replaceAll(RegExp(r'[^\p{L}\p{N}-]', unicode: true), '')
      .replaceAll(RegExp(r'--+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '')
      .toLowerCase();

  /// `{glossary-first-<n>}`：前 [count] 本词典的释义，按弹窗里的词典顺序拼接。
  ///
  /// 与 `{glossary-first}` 同一套「选中优先」（BUG-1035）：长按选中的那本排第一，
  /// 其余按原顺序补足到 [count] 本；没选中就是纯粹的前 [count] 本。词典不足
  /// [count] 本时有几本给几本。`singleGlossaries` 为空（只带 glossaryFirst 的旧
  /// 发送端）时退回 glossaryFirst，不产出空字段。每本已是独立的
  /// `.yomitan-glossary` 块（各自带 `<ol>` 与词典样式），直接相接即可。
  static String _firstGlossaries(AnkiMiningPayload payload, int count) {
    if (payload.singleGlossaries.isEmpty) return payload.glossaryFirst;
    final String? selectedKey = _singleGlossaryKeyForDictionary(
      payload,
      payload.selectedDictionary,
    );
    return <String>[
      if (selectedKey != null) selectedKey,
      ...payload.singleGlossaries.keys.where((String k) => k != selectedKey),
    ].take(count).map((String k) => payload.singleGlossaries[k]!).join();
  }

  static String _normalizeDictionaryName(String name) =>
      name.trim().replaceAll(RegExp(r'\s*\[[^\]]+\]\s*$'), '');

  /// 载荷里的纯文本 → 字段 HTML。例句、字幕原文、标题、弹窗选中文字都可能来自网页，按原文
  /// 写进字段会被 Anki 当成标签执行。只在渲染这一处转义：上游一律传原文，传进来就已经是
  /// HTML 的值（释义、`sentenceFurigana` / `sentenceReading`、媒体引用）不经过这里。
  static String _plain(String text) =>
      const HtmlEscape(HtmlEscapeMode.element).convert(text);

  static String _sentenceValue(
    AnkiMiningPayload payload,
    AnkiMiningContext context,
  ) {
    final int? offset = context.sentenceOffset;
    final bool atOffset =
        offset != null &&
        offset >= 0 &&
        offset <= context.sentence.length &&
        context.sentence.startsWith(payload.matched, offset);
    return _boldMatched(
      context.sentence,
      payload,
      at: atOffset ? offset : null,
    );
  }

  static String _cueSentenceValue(
    AnkiMiningPayload payload,
    AnkiMiningContext context,
  ) => _boldMatched(context.cueSentence ?? context.sentence, payload);

  /// 纯文本 [text] → 字段 HTML，查的词加粗：[at] 是它的位置，没给就取第一次出现处；词不在
  /// 文本里时不加粗。先在原文上定位、再分段转义，词里带 `&` / `<` 也对得上。
  static String _boldMatched(
    String text,
    AnkiMiningPayload payload, {
    int? at,
  }) {
    final String matched = payload.matched;
    final int start = matched.isEmpty ? -1 : at ?? text.indexOf(matched);
    if (start < 0) return _plain(text);
    final int end = start + matched.length;
    return '${_plain(text.substring(0, start))}'
        '<b>${_plain(matched)}</b>'
        '${_plain(text.substring(end))}';
  }
}

class AnkiHandlebarOptions {
  /// 字段占位符选择器的固定候选：`-`（不填）+ [AnkiHandlebar] 按声明顺序。
  static final List<String> coreOptions = List<String>.unmodifiable(<String>[
    '-',
    for (final AnkiHandlebar h in AnkiHandlebar.values) h.wire,
  ]);

  /// [frequencyDictionaryNames]：频率词典名，各出一个 Yomitan 同名的
  /// `{single-frequency-number-<名>}`（BUG-4272，Yomitan 下拉框里也只列这一个；
  /// `{single-frequency-<名>}` 渲染器同样认，只是不占候选位）。
  static List<String> forTermDictionaries(
    List<String> dictionaryNames, {
    List<String> frequencyDictionaryNames = const <String>[],
  }) => [
    ...coreOptions,
    ...dictionaryNames.toSet().map((name) => '{single-glossary-$name}'),
    ...frequencyDictionaryNames.toSet().map(
      (name) => '{single-frequency-number-$name}',
    ),
  ];

  /// 旧别名（历史命名）：语义与新键完全等价、渲染同一个值，保留只为兼容老配置与
  /// 老卡片模板——`{book-cover}` / `{video-clip}` → `{card-image}`（都读
  /// `context.coverPath`）。**渲染器永远继续认它们**，此集合只影响选择器
  /// 展示与「已弃用」标注，不改变任何写进 `fieldMappings` 的字面量真值。
  /// （音频旧别名 `{sasayaki-audio}` 不在此列：它已由 BaseAnkiRepository 的
  /// 载入期迁移一次性改写为 `{sentence-audio}`，运行时零残留。）
  static final Set<String> deprecatedAliases = Set<String>.unmodifiable(
    <String>{
      for (final AnkiHandlebar h in AnkiHandlebar.values)
        if (h.deprecatedAlias) h.wire,
    },
  );

  /// 字段占位符选择器的候选项：默认隐藏**没被用到的**旧别名（新用户只看到新键，
  /// 少三个等价重复项），但当前字段已经用着的旧别名必须继续出现——否则候选列表
  /// 不含当前值，当前选中项在 picker 里不可见、容易被误改成别的（同 BUG-952 那类
  /// 「value 不在 items」坑）。
  ///
  /// [currentValue] 是该字段当前映射的字面量：可能是裸 token，也可能是把多个 token
  /// 拼进 HTML 的大模板，故按子串包含判断（与 [anyFieldConsumesToken] 同一套语义）。
  static List<String> optionsForField({
    required List<String> dictionaryNames,
    required String currentValue,
    List<String> frequencyDictionaryNames = const <String>[],
  }) =>
      forTermDictionaries(
            dictionaryNames,
            frequencyDictionaryNames: frequencyDictionaryNames,
          )
          .where(
            (String option) =>
                !deprecatedAliases.contains(option) ||
                currentValue.contains(option),
          )
          .toList();

  /// TODO-948/952 诊断（纯函数）：当前 note-type 的 [fieldMappings]（Anki 字段名 →
  /// handlebar 模板）里是否**有任何一个字段消费了** [token]（如 `{sentence}` /
  /// `{sentence-audio}`）。字段模板可以是裸 token，也可以是把多个 token 拼进 HTML 的
  /// 大模板，故按子串包含判断（与 [AnkiHandlebarRenderer.render] 用同一套 `{...}`
  /// token 语义）。fieldMappings 为空、或所有字段都映成 `-`/纯字面量时返回 false——
  /// 这正是「句子写进了 context 但卡片没字段接它 → 字段恒空」的可见判据。
  ///
  /// 注意：这只回答「**有没有字段引用这个 token**」，不渲染、不触碰运行时数据，纯
  /// 静态读 [fieldMappings]，因此可单元测试、零副作用。
  static bool anyFieldConsumesToken(
    Map<String, String> fieldMappings,
    String token,
  ) => fieldMappings.values.any((String template) => template.contains(token));

  /// TODO-948/952：是否有字段消费句子文本（`{sentence}` 或语义等价的
  /// `{cue-sentence}`，后者在有声书 cue 场景下也渲染句子文本）。两者任一被引用即视为
  /// 「句子有去处」，避免把只用了 `{cue-sentence}` 的 Lapis 变体误报成未映射。
  static bool anyFieldConsumesSentence(Map<String, String> fieldMappings) =>
      anyFieldConsumesToken(fieldMappings, '{sentence}') ||
      anyFieldConsumesToken(fieldMappings, '{cue-sentence}');

  /// 是否有字段消费句子音频（`{sentence-audio}`）。旧别名 `{sasayaki-audio}`
  /// 已由载入期迁移一次性改写，不再参与判定。
  static bool anyFieldConsumesSentenceAudio(
    Map<String, String> fieldMappings,
  ) => anyFieldConsumesToken(fieldMappings, '{sentence-audio}');

  /// A single native sentence-audio reference is required for managed video.
  /// Returns null for absent consumers, repeated tokens, or multiple fields.
  static String? singleSentenceAudioField(Map<String, String> fieldMappings) {
    const String token = '{sentence-audio}';
    String? field;
    for (final MapEntry<String, String> entry in fieldMappings.entries) {
      final int count = token.allMatches(entry.value).length;
      if (count == 0) continue;
      if (count != 1 || field != null) return null;
      field = entry.key;
    }
    return field;
  }

  /// 是否有字段消费卡片图片（`{card-image}` 或语义等价的旧别名 `{book-cover}` /
  /// `{video-clip}`）。三者任一被引用即视为「卡片图片有去处」，避免把 TODO-1298
  /// 改名前建的、Picture 仍映射到旧别名 `{book-cover}` 的老配置误报成未映射（与
  /// [AnkiHandlebarRenderer.render] 同一套别名语义：三者都渲染 context.coverPath）。
  static bool anyFieldConsumesCardImage(Map<String, String> fieldMappings) =>
      cardImageFieldNames(fieldMappings).isNotEmpty;

  /// 卡片图片 token 及其旧别名（见 [anyFieldConsumesCardImage]）。
  static const List<String> cardImageTokens = <String>[
    '{card-image}',
    '{card-video}',
    '{book-cover}',
    '{video-clip}',
  ];

  /// 映射里消费卡片图片的**字段名**（按 [fieldMappings] 原有顺序）。
  static List<String> cardImageFieldNames(Map<String, String> fieldMappings) =>
      <String>[
        for (final MapEntry<String, String> e in fieldMappings.entries)
          if (cardImageTokens.any(e.value.contains)) e.key,
      ];
}

/// 扩展名（小写、不含点）→ MIME（**镜像副本**，命名统一轮 G8）。
///
/// 真相源是 fushi_core `kMimeTypeByExtension`（单一 MIME 映射表）。fushi_anki
/// 是刻意无 fushi_core 依赖的独立模块，无法直接查那张表，故持有此逐项镜像；
/// `fushi/test/sync/mime_types_test.dart` 的守卫测试锁定两表完全一致——改动任一侧
/// 必须同步另一侧，否则该测试红。
const Map<String, String> kAnkiMimeTypeByExtension = <String, String>{
  // ── 文档 / 容器 ──
  'json': 'application/json',
  'epub': 'application/epub+zip',
  'css': 'text/css',
  'js': 'application/javascript',
  'mjs': 'application/javascript',
  'xhtml': 'text/html',
  'html': 'text/html',
  'htm': 'text/html',
  'xht': 'text/html',
  // ── 图片 ──
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  // 制卡封面动图的默认格式（`MiningAnimatedFormat.avif`），见 fushi_core 侧同项注释。
  'avif': 'image/avif',
  'svg': 'image/svg+xml',
  'ico': 'image/x-icon',
  // ── 字体 ──
  'woff': 'font/woff',
  'woff2': 'font/woff2',
  'ttf': 'font/ttf',
  'otf': 'font/otf',
  'ttc': 'font/collection',
  'eot': 'application/vnd.ms-fontobject',
  // ── 音频 ──
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'm4b': 'audio/mp4',
  'aac': 'audio/aac',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'flac': 'audio/flac',
  // ── 视频 ──
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  'avi': 'video/x-msvideo',
  'mov': 'video/quicktime',
  'ts': 'video/mp2t',
  'm3u8': 'application/vnd.apple.mpegurl',
  'm2ts': 'video/mp2t',
  'mts': 'video/mp2t',
  'flv': 'video/x-flv',
  'wmv': 'video/x-ms-wmv',
  'mpg': 'video/mpeg',
  'mpeg': 'video/mpeg',
  'ogv': 'video/ogg',
  '3gp': 'video/3gpp',
  // ── 字幕 ──
  'srt': 'text/plain; charset=utf-8',
  'ass': 'text/plain; charset=utf-8',
  'ssa': 'text/plain; charset=utf-8',
  'vtt': 'text/vtt; charset=utf-8',
};

/// 按 [path] 的扩展名推断 Anki 媒体上传的 MIME；无扩展名或未知扩展名回退
/// application/octet-stream。查 [kAnkiMimeTypeByExtension]（fushi_core 单一
/// MIME 表的镜像，见其 doc）。
String mimeTypeForPath(String path) {
  int slash = -1;
  for (int i = path.length - 1; i >= 0; i--) {
    final String c = path[i];
    if (c == '/' || c == r'\') {
      slash = i;
      break;
    }
  }
  final String name = path.substring(slash + 1);
  final int dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) {
    return 'application/octet-stream';
  }
  final String ext = name.substring(dot + 1).toLowerCase();
  return kAnkiMimeTypeByExtension[ext] ?? 'application/octet-stream';
}

/// 制卡时词典媒体（gaiji 外字、词典内嵌图等）落盘缓存目录。
///
/// 流程：主 app 在收到 JS `mineEntry` 负载后，把每个 [DictionaryMedia] 的字节
/// （`FushiDicts.mediaFiles`）写到这个目录；两个 Anki repo（AnkiConnect /
/// AnkiDroid）再从这里 **按同一命名** 读出并 storeMediaFile。writer 与 reader
/// 必须共用 [ankiDictionaryMediaCacheDirPath] + [ankiDictionaryMediaCacheFilename]，
/// 否则文件名对不上 → repo 读不到 → 卡片留下未替换的 `fushi_dict_N.ext` 坏图。
String ankiDictionaryMediaCacheDirPath() =>
    '${scratchRootDirectory().path}/$kAnkiMediaStagingDirName';

/// 交给 Anki 的媒体暂存目录在专属临时根下的名字（冻结名：Android 的
/// `provider_paths.xml` 按它声明 FileProvider 根）。fushi_engine 用它登记
/// `EngineStorageArea.ankiMediaStaging`；本包在登记表之下，只在
/// [ankiDictionaryMediaCacheDirPath] 这一处拼路径。
const String kAnkiMediaStagingDirName = 'anki-media';

/// 词典媒体在缓存目录中的文件名：`fushi_dict_<sha1(dictionary NUL path)>.<ext>`。
///
/// 与 popup.js 注入的占位符 `fushi_dict_<序号>.<ext>` 同前缀但不会互相误伤：本函数
/// 的中段恒为 40 位 sha1 hex，永远匹配不上 `fushi_dict_0.svg` 这种序号形态，
/// [BaseAnkiRepository.buildMinedFields] 的 `replaceAll` 因此不会二次替换自己的产物。
///
/// 哈希输入是 **词典名 + NUL(`\u0000`) 分隔 + 相对路径**（BUG-904）：只对 `path`
/// 求哈希时，两本词典含同一相对路径的外字（例如都叫 `gaiji/参照.svg`）会算出同一
/// 文件名 → 后制卡的词典嵌入前者的图片（跨词典串味）。把词典名纳入哈希输入即可让
/// 同 path 不同词典产生不同文件名；用 NUL 分隔避免 `('ab','c')` 与 `('a','bc')`
/// 拼接后相同的歧义。writer 与各 Anki backend 都传各自 [DictionaryMedia] 的
/// `dictionary`，共用这个 helper 读写缓存，命名才对得上。
///
/// 无扩展名（path 不含 `.` 或以 `.` 结尾）时回退 `bin`（HBK-AUDIT-062：旧
/// `split('.').last` 在无点时返回整串当扩展名）。
///
/// 不使用 [String.hashCode]：它不是持久化文件名契约，跨运行时/平台/编译模式不保证
/// 稳定（BUG-640）。稳定 SHA-1 文件名可避免 iOS/Android/桌面制卡时偶发读不到外字 SVG。
String ankiDictionaryMediaCacheFilename(String dictionary, String path) {
  final lastDot = path.lastIndexOf('.');
  final ext = (lastDot >= 0 && lastDot < path.length - 1)
      ? path.substring(lastDot + 1)
      : 'bin';
  final digest = sha1.convert(utf8.encode('$dictionary\u0000$path')).toString();
  return 'fushi_dict_$digest.$ext';
}

/// Kind of audio reference resolved by [WordAudioResolver] and handed to the
/// repo media-store paths.
enum AnkiAudioRefKind { empty, remoteUrl, dataUri, localFile }

/// Classifies a word-audio reference for Anki media storage, decided purely
/// from its string form so the repo audio paths are unit-testable.
///
/// `http(s)://…` is a remote URL to download; **everything else** is a local
/// file: a `file://` URI **or** a bare absolute path, Unix (`/…`) **or**
/// Windows (`C:\…`). The repo media-store helpers used to branch on
/// `file://` / `/` / `http` only and silently dropped Windows drive-letter
/// paths, so local word pronunciation never reached the card on Windows
/// (sibling of BUG-046). Treating any non-URL ref as a file removes that
/// special case instead of bolting on another `startsWith` branch.
class AnkiAudioRef {
  const AnkiAudioRef._();

  static AnkiAudioRefKind classify(String ref) {
    if (ref.isEmpty) return AnkiAudioRefKind.empty;
    if (ref.startsWith('http')) return AnkiAudioRefKind.remoteUrl;
    // BUG-1050：查词弹窗把命中本地音频库的单词发音编码成 `data:<mime>;base64,…`
    // （audioRefToWebViewUrl，本为弹窗 HTML5 <audio> 播放而生）。视频/沉浸制卡时该
    // URI 原样进 fields['audio']；它既不是 http 也不是真实文件路径——早先落到
    // localFile 分支被当成不存在的文件（existsSync()==false）静默丢弃，导致本地源
    // 单词发音永远进不了卡。识别为独立 kind，由各 repo 解码内联字节入库（远程 http
    // 发音源本就正常，不受影响）。
    if (ref.startsWith('data:')) return AnkiAudioRefKind.dataUri;
    return AnkiAudioRefKind.localFile;
  }

  /// Resolves a [AnkiAudioRefKind.localFile] ref to a filesystem path,
  /// decoding `file://` URIs and returning bare paths unchanged.
  static String localPath(String ref) =>
      ref.startsWith('file://') ? Uri.parse(ref).toFilePath() : ref;

  /// Decodes a [AnkiAudioRefKind.dataUri] ref (`data:<mime>;base64,<payload>`,
  /// produced by `audioRefToWebViewUrl` for popup HTML5 playback and reused
  /// verbatim as the mine payload's audio field) into its raw bytes plus a
  /// filename extension derived from the MIME type. Returns null when [ref] is
  /// not a well-formed data: URI or carries no bytes, so callers fall back to
  /// "no audio" instead of writing a broken media file into the card.
  static AnkiAudioData? decodeDataUri(String ref) {
    if (!ref.startsWith('data:')) return null;
    final UriData data;
    try {
      data = UriData.parse(ref);
    } catch (_) {
      return null;
    }
    final Uint8List bytes;
    try {
      bytes = data.contentAsBytes();
    } catch (_) {
      return null;
    }
    if (bytes.isEmpty) return null;
    return AnkiAudioData(
      bytes: bytes,
      extension: _audioExtForMime(data.mimeType),
    );
  }

  /// Inverse of `audioMimeForPath`: the filename extension to store a decoded
  /// `data:` audio payload under, from its MIME type. Unknown types fall back to
  /// `mp3` (the dominant word-audio format).
  static String _audioExtForMime(String mime) {
    switch (mime.toLowerCase()) {
      case 'audio/mpeg':
        return 'mp3';
      case 'audio/ogg':
        return 'ogg';
      case 'audio/mp4':
      case 'audio/aac':
        return 'm4a';
      case 'audio/wav':
      case 'audio/x-wav':
        return 'wav';
      case 'audio/flac':
        return 'flac';
      case 'audio/webm':
        return 'webm';
      default:
        return 'mp3';
    }
  }
}

/// Decoded inline audio payload from a [AnkiAudioRefKind.dataUri] ref: the raw
/// [bytes] and the filename [extension] to store them under in Anki media.
class AnkiAudioData {
  const AnkiAudioData({required this.bytes, required this.extension});
  final Uint8List bytes;
  final String extension;
}

String ankiInlineMediaReference(String addMediaResult) {
  final imageSrc = RegExp(
    r'''<img\s+[^>]*src=["']([^"']+)["'][^>]*>''',
  ).firstMatch(addMediaResult);
  if (imageSrc != null) {
    final src = imageSrc.group(1);
    if (src != null && src.isNotEmpty) return src;
  }
  final soundFile = RegExp(r'\[sound:([^\]]+)\]').firstMatch(addMediaResult);
  if (soundFile != null) {
    final file = soundFile.group(1);
    if (file != null) return file;
  }
  return addMediaResult;
}

/// 旧格式释义 HTML 的外字中和兜底（BUG-2825 起只剩兼容职责）。
///
/// 现行 popup.js 导出已按 Yomitan 形态内联 structured-content 样式并剥掉
/// `structured-content` / `gloss-*` class，新导出不含 `gloss-image`，门控不会命中，
/// 字段原样返回。保留它只为旧版对端（互联制卡里尚未升级的 popup.js）发来的
/// 仍带 `gloss-*` class 的 HTML：那种 HTML 会让词典自带 CSS 在卡片上生效，
/// 需要这层中和样式压住外字框。旧版对端全部升级后可删。
String normalizeAnkiDictionaryHtml(String value) {
  if (!value.contains('data-sc-img') || !value.contains('gloss-image')) {
    return value;
  }
  return value + _ankiGaijiImageStyle;
}

// 外字（gaiji）中和样式：把内联外字框（义项序号 ❶❷、［参照］［参考］等）强制收回
// 到 ~1em 内联尺寸，否则会被正文压重叠。
//
// **特异性铁律**：词典自带 CSS 常用更具体的选择器把同一个 `.gloss-image-container`
// 撑大——明鏡国語辞典 第三版就有一条
// `.yomitan-glossary [data-dictionary="…"] span[data-sc-img][data-sc-class="gaiji"]
//  .gloss-image-container{width:15em!important}`（特异性 0,5,1）。本中和样式虽追加在
// 末尾，但只有当选择器特异性 **不低于** 词典规则时，等特异性才靠靠后的源码顺序取胜；
// 旧版前缀只有 `.yomitan-glossary [data-sc-img][data-sc-class="gaiji"] …`（0,4,0）反被
// 词典压住→外字框 15em 撑爆重叠正文。故现在每条规则做到 (0,6,1)（前缀
// `.yomitan-glossary [data-dictionary]` + 完整 `span[data-sc-img][data-sc-class="gaiji"]
//  .gloss-image-link` 后代链），稳压词典 (0,5,1)。守卫见
// test/anki/anki_gaiji_style_test.dart。
const _ankiGaijiSel =
    '.yomitan-glossary [data-dictionary] span[data-sc-img][data-sc-class="gaiji"]';
const _ankiGaijiImageStyle =
    '<style>'
    '$_ankiGaijiSel'
    '{display:inline!important;white-space:nowrap!important;vertical-align:baseline!important}'
    '$_ankiGaijiSel .gloss-image-link'
    '{display:inline-block!important;vertical-align:text-bottom!important;max-width:1.2em!important}'
    '$_ankiGaijiSel .gloss-image-link .gloss-image-container'
    '{display:inline-block!important;width:1em!important;height:1em!important;max-width:1em!important;max-height:1em!important;vertical-align:text-bottom!important;font-size:1em!important}'
    '$_ankiGaijiSel .gloss-image-link .gloss-image-sizer'
    '{display:none!important}'
    '$_ankiGaijiSel .gloss-image-link .gloss-image'
    '{position:static!important;width:1em!important;height:1em!important;vertical-align:text-bottom!important}'
    '</style>';

/// TODO-292: stable error codes carried back from the AnkiDroid platform
/// channel so the UI layer can map a known failure to a localized, actionable
/// hint instead of surfacing AnkiDroid's raw (English) exception text.
///
/// `collectionUnavailable` is raised when AnkiDroid's `AddContentApi` cannot
/// open the collection database (collection in use / mid-sync / corrupt,
/// AnkiDroid never opened once, API disabled, background process killed). This
/// is *external app state* the host app cannot fix; the app's job is to
/// classify it and tell the user what to do.
class AnkiErrorCode {
  const AnkiErrorCode._();

  /// Mirror of the Java `ANKI_COLLECTION_UNAVAILABLE` channel error code.
  static const String collectionUnavailable = 'ANKI_COLLECTION_UNAVAILABLE';

  /// 拍板台 pr5240a：按句柄操作笔记时，句柄的收藏不是后端此刻那份（用户切换了 Anki
  /// 应用 / profile / 连接地址），或句柄收藏不明（旧数据）。后端没碰任何笔记；界面
  /// 提示「Anki 已切换，请重新查找这张卡」。与 native 的 `ANKI_TARGET_CHANGED` 同值。
  static const String noteCollectionChanged = 'ANKI_TARGET_CHANGED';

  /// BUG-824：AnkiDroid 运行时权限（`READ_WRITE_DATABASE`）未授予的稳定分类码。
  /// native `requirePermission` 守卫返回的 `PERMISSION_DENIED` 码（见
  /// AnkiChannelHandler.java）映射到这里，让主 app 用本地化、可操作的文案提醒用户
  /// «请在弹出的系统对话框中授予权限后重试»，而不是把 provider 抛出的英文
  /// «Permission not granted for: CardContentProvider.query /decks» 直接塞进 toast。
  static const String permissionDenied = 'ANKI_PERMISSION_DENIED';

  /// BUG-2098：权限被**永久拒绝**（系统不再弹框）。
  ///
  /// 与 [permissionDenied] 分开是因为下一步动作完全不同：那个还能靠再点一次按钮
  /// 弹出系统对话框，这个再怎么点都不会弹——唯一出路是应用设置页里手动授予。
  /// 沿用同一条「刚弹出的对话框里允许」文案会把用户直接送进死路。
  static const String permissionPermanentlyDenied =
      'ANKI_PERMISSION_PERMANENTLY_DENIED';

  /// BUG-2098：AnkiDroid 未安装（或其 API 被禁用）。
  ///
  /// `READ_WRITE_DATABASE` 是 AnkiDroid 自己定义的权限：没装 AnkiDroid 时它在系统里
  /// 根本不存在，请求必然静默失败，设置页里也找不到这一项。此时提示「去设置授权」
  /// 是误导，正确的话是「先装 AnkiDroid，或改用 AnkiConnect」。
  static const String ankiDroidUnavailable = 'ANKI_DROID_UNAVAILABLE';

  /// BUG-2150：iOS AnkiMobile 后端的稳定分类码。
  ///
  /// AnkiMobile 没有 API，只有 URL scheme + 系统剪贴板，所以它的失败形态与
  /// AnkiDroid/AnkiConnect 完全不同，必须单列——而且此前这几种情形全是硬编码英文，
  /// 在非英文 UI 里原样显示。
  ///
  /// `ankiMobileOpened`：**不是失败**，是「已跳转 AnkiMobile，等用户在那边点同意」
  ///   的中间态（`fetchConfiguration` 只能这样表达：真正的结果随后经
  ///   `fushi://ankiFetch` 回调送达）。
  /// `ankiMobilePasteboardEmpty`：剪贴板上没有 AnkiMobile 的数据——通常是用户没在
  ///   AnkiMobile 里同意那次请求。
  /// `ankiMobilePasteboardDenied`：数据在，但 iOS 不让读（「允许粘贴」被拒/弹不出）。
  /// `ankiMobileNotActive`：app 一直没回到前台，剪贴板压根没被读过（等待超时）。
  ///   与 denied 必须分开：非 active 时读出来的三态恒为 denied，合并会把「没回
  ///   前台」谎报成「权限被拒」，把用户支去改一个没出问题的权限。
  /// `ankiMobileNoDecks`：AnkiMobile 回传了 JSON，但里面没有牌组或笔记类型。
  /// `ankiMobileUnavailable`：`anki://` 打不开——没装 AnkiMobile。
  static const String ankiMobileOpened = 'ANKI_MOBILE_OPENED';
  static const String ankiMobilePasteboardEmpty =
      'ANKI_MOBILE_PASTEBOARD_EMPTY';
  static const String ankiMobilePasteboardDenied =
      'ANKI_MOBILE_PASTEBOARD_DENIED';
  static const String ankiMobileNotActive = 'ANKI_MOBILE_NOT_ACTIVE';
  static const String ankiMobileNoDecks = 'ANKI_MOBILE_NO_DECKS';
  static const String ankiMobileUnavailable = 'ANKI_MOBILE_UNAVAILABLE';

  /// TODO-752a：AnkiConnect 网络错误的稳定分类码。给用户看的 toast 文案必须由
  /// 主 app 按这些**与 locale 无关、永不乱码**的码映射本地化文案，而不是透传
  /// `SocketException`/`http.ClientException` 的 `toString()`——后者既是英文，又会在
  /// 「连远端进程/代理而非真 AnkiConnect」时把无 charset 的 GBK/UTF-8 错误页经
  /// package:http 的 latin1 默认解码弄成乱码。OS 原文只进诊断日志（[MineOutcome.error]）。
  ///
  /// `connectionRefused`：**建连**就没成（AnkiConnect 没在监听 / Anki 没开 / 地址不通）。
  /// `connectionTimeout`：**连上了但不应答**——TCP 握手成功、请求已发出，却等不到
  ///   AnkiConnect 的回复。连接工厂把建连期 TCP / 握手超时标成 `AnkiConnectPreDeliveryException`
  ///   并归到 `connectionRefused`，所以这个码只剩这一种含义：那个端口上有程序在监听，
  ///   但它不是 AnkiConnect（端口被别的程序占了），或者 Anki 卡住了。
  /// `tlsError`：HTTPS / TLS 握手失败（证书不受信任、域名不匹配、对明文端口误开 HTTPS 等）。
  ///   与 `connectionRefused` 分开，既不误报「Anki 没开」，也不把它当临时离线塞进待发队列。
  /// `httpError`：HTTP 层错误（http.ClientException，非超时非 socket）。
  /// `connectionUnknown`：其余无法分类的连接异常。
  static const String connectionRefused = 'ANKI_CONNECTION_REFUSED';
  static const String connectionTimeout = 'ANKI_CONNECTION_TIMEOUT';
  static const String tlsError = 'ANKI_TLS_ERROR';
  static const String httpError = 'ANKI_HTTP_ERROR';
  static const String connectionUnknown = 'ANKI_CONNECTION_UNKNOWN';

  /// BUG-1988：互联远端制卡没有任何已配对设备可达。
  /// 与本机 AnkiConnect 连接错误分开，让主 app 能提示用户启动对端 Fushi，
  /// 或关闭「制卡到已配对设备」改为本机制卡。
  static const String pairedDeviceUnreachable =
      'ANKI_PAIRED_DEVICE_UNREACHABLE';

  /// 互联远端制卡连上了已配对主机，但它此刻不收卡（制卡端点 404 / 405：主机上没有任何可写的落点，例如服务端没带
  /// Anki helper、复习库又因为要升级而停用）。请求没被执行，卡确定没送到——与 [pairedDeviceUnreachable] 一样可以
  /// 进待发队列，等主机能收卡了再发；文案要告诉用户「连上了、是那台主机没收这张卡」，不是「连不上」——客户端只看得到
  /// 404 / 405，分不清是没有落点还是主机版本没有这个端点，文案不咬定原因。
  static const String pairedDeviceMiningUnavailable =
      'ANKI_PAIRED_DEVICE_MINING_UNAVAILABLE';

  /// 反馈 E52FUMdbR6：互联远端制卡**送到了**已配对设备，但那台设备上的 Anki 落卡失败
  /// （它的 AnkiConnect 没开、牌组缺失……）。[MineOutcome.errorDetail] 是主机回传的
  /// 原因；主 app 必须把它包成「已配对设备上的 Anki 制卡失败：…」——否则用户看到
  /// 「连不上 AnkiConnect」会以为是本机的 Anki，根本想不到卡是发去了电脑。
  /// 主机已经收到请求，所以它**不是**「确定没送到」，不进待发队列。
  static const String pairedDeviceMineFailed = 'ANKI_PAIRED_DEVICE_MINE_FAILED';

  /// BUG-5085：互联远端制卡送到了已配对设备，但那台设备上的 **Fushi 复习**库在换代途中（主机回包的
  /// `errorCode` 是下面四个 `srs*` 之一），卡没写进去。与 [pairedDeviceMineFailed] 分开：那条的文案说的是
  /// 「那台设备上的 Anki」，这里卡要去的是复习，要在那台设备上完成升级。主机已收到请求，不进待发队列。
  static const String pairedDeviceReviewBlocked =
      'ANKI_PAIRED_DEVICE_REVIEW_BLOCKED';

  /// BUG-5085：挖词目标是 Fushi 复习，但复习库在换代途中、此刻不收卡（打开时内核报
  /// `SrsStoreOpenBlocked` / 主库还留着协议 1 的数据）。四类按「用户下一步」分：
  ///
  /// - `srsNeedsMigration`：要做一次升级（去复习页「开始升级」，非主进程去主窗口）；
  /// - `srsMigrationFailed`：上次升级没完成（去复习页重新升级）；
  /// - `srsMigrating`：别的窗口 / 进程正在升级（等完成再试）；
  /// - `srsNeedsAttention`：只剩封存旧库 / 旁边有没迁移的旧库 / 主库里还有协议 1 数据，要人处理（去复习页看说明）。
  ///
  /// 分类在 app 的 `srs_generation_kind.dart`（与代际状态页同一个判据）；这里只放与 locale 无关的码，互联主机原样
  /// 回传，客户端据此包成 [pairedDeviceReviewBlocked]。
  static const String srsNeedsMigration = 'SRS_NEEDS_MIGRATION';
  static const String srsMigrationFailed = 'SRS_MIGRATION_FAILED';
  static const String srsMigrating = 'SRS_MIGRATING';
  static const String srsNeedsAttention = 'SRS_NEEDS_ATTENTION';

  /// BUG-1900：配置的字段名**一个都不属于**当前笔记类型。
  ///
  /// AnkiConnect 按字段**名**匹配，不认识的名字被静默丢弃；而
  /// `BaseAnkiRepository.fieldMappingsAfterFetch` 对非 Lapis 笔记类型直接沿用旧映射
  /// （`return current.fieldMappings`），换了笔记类型字段名就全对不上。此前用户拿到的
  /// 是 AnkiConnect 透传的 `cannot create note because it is empty` —— 既看不出是自己
  /// 选错了笔记类型，也不知道该去哪儿改。
  static const String fieldMappingMismatch = 'ANKI_FIELD_MAPPING_MISMATCH';

  /// BUG-1900：笔记类型的**第一个字段**为空。
  ///
  /// Anki 的 `fields_check()` 只看首字段，空就拒收整张卡（服务端原文同样是
  /// `cannot create note because it is empty`）。本地预检把它变成一句能照着做的话。
  static const String firstFieldEmpty = 'ANKI_FIRST_FIELD_EMPTY';

  /// 按字段映射渲染后**一个字段都没有内容**，本地直接拒收（HBK-AUDIT-018 的空卡门）。
  ///
  /// 几乎总是映射本身是空的：选了非 Lapis 的笔记类型后映射被重置成 `{}`、从没手动配过。
  /// 此前这条失败不带码，toast 里直接是后端的英文原文（用户 2026-10-21 iOS 反馈）。
  static const String allFieldsEmpty = 'ANKI_ALL_FIELDS_EMPTY';

  /// 反馈 nWWjBp3Clo：用户选了「覆写时只改这些字段」，但这次渲染出来这些字段**全是空**
  /// （或选中的字段一个都不在这张卡的笔记类型里）——写下去只会清空它们，本地拒绝。
  /// 与具体词条有关（这次没有图 / 没有音频），**不是**字段映射配错，不进
  /// [isFieldMappingConfigError]。
  static const String overwriteFieldsEmpty = 'ANKI_OVERWRITE_FIELDS_EMPTY';

  /// 拍板 lt2wobUYfE：「覆写哪些字段」一个都没勾（[AnkiSettings.overwriteFieldsFor]
  /// 返回空集）——这是用户的选择，不是渲染结果为空，也不是字段映射配错，单列一码给
  /// 「先勾至少一个字段」的文案；不进 [isFieldMappingConfigError]。
  static const String overwriteNoFieldsSelected =
      'ANKI_OVERWRITE_NO_FIELDS_SELECTED';

  /// 反馈 u1ikGj0ams：追加语境，但字段映射里的字段在这张卡上没有编号兄弟
  /// （`Sentence1` / `Sentence2`…）——没有槽可追加。是笔记类型的形状问题，换个词也
  /// 一样，但不是字段映射配错，不进 [isFieldMappingConfigError]。
  static const String appendContextNoSlots = 'ANKI_APPEND_CONTEXT_NO_SLOTS';

  /// 反馈 u1ikGj0ams：追加语境，这张卡的编号槽全都填过了，没有改动。
  static const String appendContextSlotsFull = 'ANKI_APPEND_CONTEXT_SLOTS_FULL';

  /// 反馈 u1ikGj0ams：追加语境，但这次要进编号槽的字段渲染全空（没句子、没图、
  /// 没音频），没有改动。
  static const String appendContextEmpty = 'ANKI_APPEND_CONTEXT_EMPTY';

  /// BUG-2380：「创建并选用 Lapis」建完之后，Lapis 牌组 / 笔记类型仍然不在后端
  /// 回读的清单里 —— 也就是后端把创建**静默吞掉**了（AnkiDroid 的 `addNewDeck`
  /// 失败返回 null 而 native 侧照样 `result.success`，是已知形态）。
  ///
  /// 必须单列成一个失败码，不能像旧实现那样「找不到 Lapis 就退而选清单里的第一个
  /// 牌组/笔记类型」：那会把用户自己的牌组当成 Lapis 选中、套上 Lapis 的字段映射，
  /// 还照样报「创建成功」。用户看到的就是「点了创建，选中的却是我自己的牌组」。
  static const String lapisSetupMissing = 'ANKI_LAPIS_SETUP_MISSING';

  /// 「Anki 同步客户端」后端（Fushi 自己写本地库再同步到 AnkiWeb / 自建服务器）
  /// 还没登录同步服务器。
  static const String syncClientSignedOut = 'ANKI_SYNC_SIGNED_OUT';

  /// 本机找不到 `fushi-anki-sync`（这个平台 / 安装包没带它）。
  static const String syncClientUnavailable = 'ANKI_SYNC_UNAVAILABLE';

  /// A paired client without a local Anki has not chosen where its cards go
  /// yet, and this entry could not ask (decision pr5045a): out-of-app windows,
  /// background work and op-catalog calls never open a dialog. The app asks the
  /// next time it is in front; the card was not saved.
  static const String miningDestinationUnchosen = 'MINING_DESTINATION_UNCHOSEN';
}

/// [code] 是不是「复习库在换代途中」一类（[AnkiErrorCode.srsNeedsMigration] 等四个，BUG-5085）。与具体词条无关，
/// 批量制卡同样应整批中止。
bool isSrsGenerationErrorCode(String? code) =>
    code == AnkiErrorCode.srsNeedsMigration ||
    code == AnkiErrorCode.srsMigrationFailed ||
    code == AnkiErrorCode.srsMigrating ||
    code == AnkiErrorCode.srsNeedsAttention;

/// [code] 是不是「字段映射配错」一类：映射整体为空、字段名全不属于笔记类型、首字段空。
/// 这类失败与具体词条无关，同一批里后面每一条都会一样失败，批量制卡应整批中止。
bool isFieldMappingConfigError(String? code) =>
    code == AnkiErrorCode.allFieldsEmpty ||
    code == AnkiErrorCode.fieldMappingMismatch ||
    code == AnkiErrorCode.firstFieldEmpty;

sealed class AnkiFetchResult {
  const AnkiFetchResult();
  const factory AnkiFetchResult.success({
    required List<AnkiDeck> decks,
    required List<AnkiNoteType> noteTypes,
  }) = AnkiFetchSuccess;
  const factory AnkiFetchResult.error(String message, {String? code}) =
      AnkiFetchError;
}

class AnkiFetchSuccess extends AnkiFetchResult {
  const AnkiFetchSuccess({required this.decks, required this.noteTypes});
  final List<AnkiDeck> decks;
  final List<AnkiNoteType> noteTypes;
}

class AnkiFetchError extends AnkiFetchResult {
  const AnkiFetchError(this.message, {this.code});
  final String message;

  /// Stable classification code (see [AnkiErrorCode]); null for unclassified
  /// errors, in which case [message] is shown verbatim as before.
  final String? code;
}

/// [queued]：卡没有送到 Anki，而是存进了设备端的待发制卡队列（后端不可达，或
/// 用户开了批量模式），稍后补发。它不是失败——卡没丢；也不是成功——Anki 里还没有。
enum MineResult { success, duplicate, notConfigured, error, queued }

/// 制卡（mineEntry）的结果。
///
/// [result] 是分类枚举，所有调用点据此 `switch` 分支（成功/重复/未配置/错误）。
/// 当 [result] == [MineResult.error] 时，[errorDetail] 带**简短的人类可读原因**
/// （用于 toast，例如 AnkiConnect 自身返回的错误文本、"字段全空" 等），
/// [error] / [stackTrace] 带**完整诊断**（由主 app 的 UI 层写入 ErrorLogService）。
///
/// BUG-089：旧实现 `mineEntry` 返回裸 `MineResult.error`，把真实失败原因丢在
/// 各后端的 `debugPrint`（默认不落 ErrorLogService），用户既看不到 toast 原因、
/// 错误日志页也查不到。fushi_anki 是独立包、不能直接引用主 app 的
/// `ErrorLogService`，故把原因作为返回值带出，由主 app 负责记日志 + 展示。
class MineOutcome {
  const MineOutcome(
    this.result, {
    this.note,
    this.deckName,
    this.audioWarning,
    this.notice,
    this.noteTypeFallback,
    this.errorDetail,
    this.errorCode,
    this.error,
    this.stackTrace,
  }) : landed = null;

  /// TODO-270：成功时可携带后端返回的笔记句柄 [note]（哪份收藏的哪条笔记），供后续
  /// 「更新已制卡片」（`updateMinedNote`）按句柄覆盖字段。不关心句柄的调用点
  /// `MineOutcome.success()` 行为不变。
  ///
  /// TODO-779：[audioWarning] 是**部分成功**信号——卡片已建好，但单词远程音频下载
  /// 失败（非 200 / 网络异常），`[sound:]` 落空。非空时带**简短人类可读原因**
  /// （含 HTTP 码/URL，由 [BaseAnkiRepository.audioFetchHttpFailureReason] /
  /// [BaseAnkiRepository.audioFetchErrorReason] 生成），让主 app 在成功 toast 后追加
  /// 「音频获取失败: …」提示，终结用户「没音频不知为何」的盲猜。默认 `null`（音频本就
  /// 没有、或下载成功）时行为与旧版一致（Never break userspace）。
  /// BUG-1549：[deckName] 是后端**实际落卡**用的牌组名（本地后端 = 按
  /// `selectedDeckId`→`selectedDeckName` 解析出的 deck；互联转发 = 主机回传）。
  /// 成功 toast 的「已添加到『…』」只认它——此前调用点事后用
  /// `loadSettings().selectedDeckName` 猜，旧存档/旧 Profile 快照只有 id 没有
  /// name 时（AnkiConnect 按 id 照样落卡成功）toast 显示空引号。
  ///
  /// [notice]：随成功结果一起告诉用户的另一件事（已本地化的整句），例如「保存到」所选的落点
  /// 主机已不再提供、卡落进了它的默认（BUG-4287）。它必须跟结果走同一条提示：单独再弹一条
  /// 会被紧随其后的结果提示顶掉。
  ///
  /// [noteTypeFallback]：制卡按钮点名的笔记类型在这里没有、卡用了设置里的笔记类型时，为点名的
  /// 那个名字（原始名字，界面自己本地化成整句）。
  const MineOutcome.success({
    this.note,
    this.deckName,
    this.audioWarning,
    this.notice,
    this.noteTypeFallback,
  }) : result = MineResult.success,
       errorDetail = null,
       errorCode = null,
       error = null,
       stackTrace = null,
       landed = null;

  const MineOutcome.duplicate()
    : result = MineResult.duplicate,
      note = null,
      deckName = null,
      audioWarning = null,
      notice = null,
      noteTypeFallback = null,
      errorDetail = null,
      errorCode = null,
      error = null,
      stackTrace = null,
      landed = null;

  /// 已存入待发制卡队列（见 [MineResult.queued]）。
  ///
  /// [deckName] 非空 = 卡进的是**本机后台写入队列**（挖词目标 = Fushi 复习时的
  /// 「后台制卡」，入队即返回、随后依次写进这个牌组），不是等着发往 Anki 的待发卡片；
  /// 提示文案据此区分。Anki 待发队列不知道补发时落进哪个牌组，恒为 null。
  ///
  /// [notice] 非空 = 这张卡不是在等后端可达，而是在等别的事（已本地化的整句，例如这台设备的
  /// 制卡去向还没选）；提示用它代替「稍后发送到 Anki」。
  /// [landed]：本机后台写入队列交出的这次写入的结局（落地后的 [MineOutcome]）；Anki 待发队列补发时机不定，
  /// 恒为 null。只给进程内的后续消费（查词事件把卡关联到发起它的那次查词），不序列化。
  const MineOutcome.queued({this.deckName, this.notice, this.landed})
    : result = MineResult.queued,
      note = null,
      audioWarning = null,
      noteTypeFallback = null,
      errorDetail = null,
      errorCode = null,
      error = null,
      stackTrace = null;

  const MineOutcome.notConfigured()
    : result = MineResult.notConfigured,
      note = null,
      deckName = null,
      audioWarning = null,
      notice = null,
      noteTypeFallback = null,
      errorDetail = null,
      errorCode = null,
      error = null,
      stackTrace = null,
      landed = null;

  /// 失败：[detail] 简短原因（toast 的**回退**文案），[error]/[stackTrace] 完整诊断
  /// （错误日志）。[errorCode] 非空时表示这是一个**已分类**的失败（见 [AnkiErrorCode]），
  /// 主 app 据它映射本地化 toast 文案，[detail] 仅作为映射缺失时的英文回退；OS 原文
  /// 不进 [detail]，只进 [error]（TODO-752a：避免英文/latin1 乱码透传给用户）。
  MineOutcome.failure(
    String detail, {
    String? errorCode,
    Object? error,
    StackTrace? stackTrace,
  }) : result = MineResult.error,
       note = null,
       deckName = null,
       audioWarning = null,
       notice = null,
       noteTypeFallback = null,
       errorDetail = detail,
       errorCode = errorCode,
       error = error,
       stackTrace = stackTrace,
       landed = null;

  final MineResult result;

  /// 仅在 [result] == [MineResult.success] 时可能非空：新建 / 覆写的那条笔记的句柄
  /// （带收藏身份，见 [AnkiNoteHandle]）。用于「制卡后更新同一张卡片字段」
  /// （`updateMinedNote`）、撤销、打开；持久化时收藏与 id 一起存（拍板台 pr5240a）。
  final AnkiNoteHandle? note;

  /// 仅在 [result] == [MineResult.success] 时可能非空：后端实际落卡（或覆写目标
  /// 所属配置）的牌组名，成功 toast「已添加到『…』」的**唯一**来源（BUG-1549）。
  /// `null` 仅出现在旧主机互联转发未回传牌组名的降级路径。
  /// [MineResult.queued] 时非空 = 进了本机后台写入队列、将落进的牌组（见
  /// [MineOutcome.queued]）。
  final String? deckName;

  /// 见 [MineOutcome.queued]：本机后台写入的结局（没有为 null）。
  final Future<MineOutcome>? landed;

  /// 这张卡真正交接出去之后的结局：带 [landed] 的 queued 只是排在**进程内存**里，要等写完才知道
  /// 进没进库；其余结果（含进了持久待发队列、不带 [landed] 的 queued）就是最终结局，原样返回。
  ///
  /// 手里那份持久来源（待定去向的行、「看完再制卡」的暂存、网页重放队列）只能按它决定删不删：
  /// 见到 queued 就删，写入失败或进程退出时卡就丢了（BUG-6316）。
  Future<MineOutcome> settled() async {
    final Future<MineOutcome>? pending = landed;
    return pending == null ? this : (await pending).settled();
  }

  /// 仅在 [result] == [MineResult.success] 时可能非空：单词远程音频下载失败、或例句的
  /// 朗读合成失败的**简短人类可读原因**（含 HTTP 码/URL）。卡片仍已建好，只是 `[sound:]` 落空；
  /// 主 app 据它在成功 toast 后追加「音频获取失败」提示。`null` = 音频本就没有或
  /// 下载成功（TODO-779）。
  final String? audioWarning;

  /// 成功时可能非空：随结果一起提示的另一件事（见 [MineOutcome.success]）。
  /// [MineResult.queued] 时可能非空：这张卡在等什么（见 [MineOutcome.queued]）。
  final String? notice;

  /// 仅成功时可能非空：制卡按钮（[MiningRequestOverrides.noteTypeName]）点名的笔记类型在这次
  /// 落卡的库里没有，卡留在了设置的笔记类型上——这里是点名的那个名字。不报的话用户以为按钮
  /// 生效了（例如「听力卡」按钮在另一个复习库里悄悄制成普通卡）。Anki 后端由
  /// [AnkiSettings.noteTypeFallbackFor]、复习后端由 `resolveSrsMiningDestination` 判定。
  final String? noteTypeFallback;

  /// 同一个结果、只换掉牌组名（转发结果按本地设置补牌组名时用）：其余字段原样带上，新加的
  /// 字段不会在这一步被丢掉（含只在进程内的 [landed]）。
  MineOutcome withDeckName(String? deckName) =>
      _copyWith(deckName: deckName, audioWarning: audioWarning);

  /// 同一个结果、只换掉音频警告（例句的朗读合成失败、卡照常落下时用）。
  MineOutcome withAudioWarning(String? audioWarning) =>
      _copyWith(deckName: deckName, audioWarning: audioWarning);

  MineOutcome _copyWith({
    required String? deckName,
    required String? audioWarning,
  }) => MineOutcome._copy(
    result,
    note: note,
    deckName: deckName,
    audioWarning: audioWarning,
    notice: notice,
    noteTypeFallback: noteTypeFallback,
    errorDetail: errorDetail,
    errorCode: errorCode,
    error: error,
    stackTrace: stackTrace,
    landed: landed,
  );

  /// 逐字段拷贝（[withDeckName] / [withAudioWarning] 用）：公开构造器不收 [landed]（只有 [MineOutcome.queued] 产生它），
  /// 拷贝时要原样带上。
  const MineOutcome._copy(
    this.result, {
    required this.note,
    required this.deckName,
    required this.audioWarning,
    required this.notice,
    required this.noteTypeFallback,
    required this.errorDetail,
    required this.errorCode,
    required this.error,
    required this.stackTrace,
    required this.landed,
  });

  /// 仅在 [result] == [MineResult.error] 时非空：简短的人类可读失败原因（回退文案）。
  final String? errorDetail;

  /// 仅在 [result] == [MineResult.error] 且失败**已分类**时非空：稳定分类码
  /// （见 [AnkiErrorCode]）。主 app 据它映射本地化 toast；为 `null` 时退回
  /// [errorDetail]（既有未分类失败的行为不变，Never break userspace）。
  final String? errorCode;

  /// 仅在错误时可能非空：原始异常对象（写入错误日志，含完整信息）。
  final Object? error;

  /// 仅在错误时可能非空：异常栈（写入错误日志）。
  final StackTrace? stackTrace;
}

// ── 卡组新卡按词频重排（AnkiConnect 卡片级 API）───────────────────────────

/// AnkiConnect `cardsInfo` 的一项里本功能用到的字段。
///
/// `fields` 已拍平成 `字段名 → 值`（原始形状是 `{value, order}`）。`type == 0`
/// 才是新卡；`due` 对新卡来说就是学习队列里的**位置**（对复习卡是天数，
/// 本功能永远不碰）。
class AnkiCardInfo {
  const AnkiCardInfo({
    required this.cardId,
    required this.noteId,
    required this.ord,
    required this.due,
    required this.type,
    required this.queue,
    required this.modelName,
    required this.deckName,
    required this.fields,
    this.hasStoredPosition = true,
  });

  final int cardId;
  final int noteId;

  /// 同一 note 的第几张卡（模板序号）。
  final int ord;
  final int due;

  /// [due] 是不是后端真实存着的位置。AnkiConnect 恒为 true；Fushi 复习里从没排过位置的
  /// 新卡为 false——它的 [due] 只是按此刻出卡顺序临时编的号（不落库），重排时不能当作
  /// 「已经在这个位置、可以不动」的锚点（见 `BaseAnkiRepository.assignNewCardPositions`）。
  final bool hasStoredPosition;

  /// Anki `type`：0 新卡 / 1 学习中 / 2 复习 / 3 重学。
  final int type;

  /// Anki `queue`：0 新卡 / -1 暂停 / -2,-3 搁置 / 1,2,3 学习与复习。
  final int queue;
  final String modelName;
  final String deckName;
  final Map<String, String> fields;

  bool get isNew => type == 0;

  /// 从 AnkiConnect `cardsInfo` 的一项解析；形状异常（不存在的卡返回空对象）
  /// 返回 null。
  static AnkiCardInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final int? cardId = _asInt(raw['cardId']);
    final int? noteId = _asInt(raw['note']);
    if (cardId == null || noteId == null) return null;
    final Map<String, String> fields = <String, String>{};
    final Object? rawFields = raw['fields'];
    if (rawFields is Map) {
      rawFields.forEach((dynamic key, dynamic value) {
        if (value is Map && value['value'] is String) {
          fields[key.toString()] = value['value'] as String;
        } else if (value is String) {
          fields[key.toString()] = value;
        }
      });
    }
    return AnkiCardInfo(
      cardId: cardId,
      noteId: noteId,
      ord: _asInt(raw['ord']) ?? 0,
      due: _asInt(raw['due']) ?? 0,
      type: _asInt(raw['type']) ?? -1,
      queue: _asInt(raw['queue']) ?? 0,
      modelName: raw['modelName']?.toString() ?? '',
      deckName: raw['deckName']?.toString() ?? '',
      fields: fields,
    );
  }

  static int? _asInt(Object? v) =>
      v is int ? v : (v is num ? v.toInt() : int.tryParse(v?.toString() ?? ''));
}

/// 给一张**新卡**写入新的队列位置（AnkiConnect 走原生
/// `scheduling.repositionNewCards`；Fushi 复习写卡上的位置排序键）。
class AnkiCardDueUpdate {
  const AnkiCardDueUpdate({required this.cardId, required this.due});

  final int cardId;
  final int due;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'cardId': cardId,
    'due': due,
  };

  static AnkiCardDueUpdate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? c = raw['cardId'];
    final Object? d = raw['due'];
    if (c is! int || d is! int) return null;
    return AnkiCardDueUpdate(cardId: c, due: d);
  }
}

/// 批量写位置的结果：哪些卡没写进去（AnkiConnect 逐条报告，一条失败不吞整批）。
class AnkiCardDueWriteResult {
  const AnkiCardDueWriteResult({required this.written, required this.failures});

  final int written;

  /// cardId → AnkiConnect 报的错误文本。
  final Map<int, String> failures;

  bool get hasFailures => failures.isNotEmpty;
}

/// 后端**此刻**不能重排新卡（后端类型本身支持，但运行时能力缺失）。
///
/// 现在只有一种成因：连着的 AnkiConnect 没有可用的原生
/// `scheduling.repositionNewCards`（见 `AnkiConnectService.supportsNativeRepositionNewCards`）。
/// 抛出时**一张卡都没写**——不会退回去逐卡写 `due`。UI 据此给出「需要支持该接口的
/// AnkiConnect 版本」的提示，而不是笼统的「重排失败」。
/// 要更新的既有笔记读不出来（Anki 那边删了 / 连接中途断了）：运行期状态，不是编程错误。
class AnkiNoteUnreadableException implements Exception {
  const AnkiNoteUnreadableException();

  @override
  String toString() => 'Existing note could not be read';
}

class AnkiRepositionUnsupportedException implements Exception {
  const AnkiRepositionUnsupportedException();

  @override
  String toString() =>
      'AnkiRepositionUnsupportedException: this AnkiConnect version cannot '
      'reposition new cards (no native scheduling.repositionNewCards)';
}

/// 这次失败是不是「确定没送到」——只有这种才能放心入队、之后原样重发。
///
/// * `connectionRefused`：建连就没成（Anki 没开 / 地址不通）。
/// * `pairedDeviceUnreachable`：互联远端制卡时一个已配对设备都连不上。
/// * `pairedDeviceMiningUnavailable`：连上了主机、但它的制卡端点回 404 / 405（此刻不收卡，例如复习库要升级），
///   请求没被执行。
///
/// 刻意**不**包括：`connectionTimeout`（连上了、请求可能已发出）、
/// `connectionUnknown`（含 AnkiConnect「提交结果未知」与远端兜底异常）——卡可能
/// 已经建好，自动重发会造出重复卡，这类仍按原样报失败给用户。
bool isUndeliveredMineFailure(MineOutcome outcome) =>
    outcome.result == MineResult.error &&
    (outcome.errorCode == AnkiErrorCode.connectionRefused ||
        outcome.errorCode == AnkiErrorCode.pairedDeviceUnreachable ||
        outcome.errorCode == AnkiErrorCode.pairedDeviceMiningUnavailable);
