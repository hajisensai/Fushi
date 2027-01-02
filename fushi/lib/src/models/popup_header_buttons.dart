import 'dart:convert';

import 'package:collection/collection.dart' show ListEquality, SetEquality;
import 'package:fushi_anki/fushi_anki.dart'
    show CardType, MiningRequestOverrides;
import 'package:fushi_core/fushi_core.dart' show PrefKey, PrefKind, PrefPolicy;

/// 查词弹窗目录（TOC）与内容内搜索（Find）功能开关。
///
/// 2026-12-18 因建目录卡顿关过（BUG-6244），扫描改成分片、菜单不等建完就开后重新打开
/// （BUG-6378）。关闭时隐藏顶栏/词条头/设置入口、停用快捷键触发，JS 侧同步不执行目录扫描
/// 与标题行目录按钮注入。
const bool kPopupTocSearchFeatureEnabled = true;

/// 查词弹窗词条头上的按钮（拍板台 b1JDe8McbS：「按钮可自定义与排序，含高级制卡、音频」）。
///
/// [wire] 是 popup.js `createEntryHeader` 里每颗按钮的槽位名，改名会让存量顺序失效，
/// 冻结不改。新增按钮在这里加一项，并在 popup.js 里按同名槽位登记；宿主自己执行的动作
/// （[hostAction]）不在 popup.js 登记，由宿主经 `fushiSetHostChrome` 声明给不给、什么状态。
///
/// 每颗按钮放在哪由 [PopupHeaderButtonTier] 定：常驻词头行 / 收进「⋯」/ 隐藏。
enum PopupHeaderButton {
  /// 单词音频 ♪（含音频源菜单）。固定跟在词头后面。
  audio('audio', fixed: true),

  /// 收藏 ☆。
  favorite('favorite'),

  /// Fushi 复习状态标记（复习模块关着时不渲染）。
  srsStatus('srs'),

  /// 默认制卡「+」（当前 Anki 设置的字段映射）。固定在词头行右侧。
  mine('mine', fixed: true),

  /// 在 Anki 中打开 ↗（只在已制卡时出现）。
  openInAnki('openAnki'),

  /// 句子上下文「上 N / 下 N」选择器与清空按钮（只在支持句子草稿的表面出现）。画在「⋯」
  /// 菜单里原句的下面，不是一颗能常驻的按钮，只分显示 / 隐藏。
  sentenceContext('context'),

  /// 「复制当前句」：把本次查词所在的那一句写进系统剪贴板；只有宿主接得出当前句的表面才渲染。
  copySentence('copySentence'),

  /// 应用外查词卡的「调整句子音频」。
  crossAppAudio('crossAppAudio'),

  /// 高级制卡。
  advancedMining('advanced'),

  /// 目录：打开总目录（全部词条 × 词典，含「在内容中搜索」）。
  toc('toc'),

  /// 收藏当前句（书内句子 / 字幕句 / 漫画对话框）。
  favoriteSentence('favoriteSentence', hostAction: true),

  /// 重播当前句的音频。
  replaySentence('replay', hostAction: true),

  /// 播放 / 暂停有声书。
  playPause('playPause', hostAction: true),

  /// 从当前句接着播放。
  playFromSentence('playFrom', hostAction: true),

  /// 「编辑例句后制卡」（应用外查词窗）。
  sentenceEdit('sentenceEdit'),

  /// 在释义里搜索。
  find('find'),

  /// 切换制卡目标（配置 / 牌组）。
  miningTarget('miningTarget', hostAction: true);

  const PopupHeaderButton(
    this.wire, {
    this.fixed = false,
    this.hostAction = false,
  });

  /// 位置固定、不分档（发音跟着词头，制卡是这一行唯一的实心按钮）。早先把它们隐藏了的用户
  /// 保持隐藏，设置里给一个恢复入口。
  final bool fixed;

  /// 由宿主（Flutter）执行的动作：popup.js 不登记，宿主声明了才画。
  final bool hostAction;

  final String wire;

  static PopupHeaderButton? fromWire(String wire) {
    for (final PopupHeaderButton b in values) {
      if (b.wire == wire) return b;
    }
    return null;
  }
}

/// 按钮放在哪。
enum PopupHeaderButtonTier {
  /// 一直露在词头那一行（放不下时退进「⋯」）。
  pinned,

  /// 收在「⋯」菜单里。
  more,

  /// 哪里都不画。
  hidden,
}

/// 出厂常驻的按钮：只有收藏。没有存过档位的按钮（含新增的）一律进「更多」。
const Set<String> kDefaultPinnedPopupHeaderButtons = <String>{'favorite'};

/// 一颗额外的制卡按钮绑定的制卡方案：只记它和当前字段映射不一样的项，其余继承。
///
/// 拍板台 b1JDe8McbS 方案 A：不绑旧的整包配置（Profile），以免组合拆分后再迁一次。
/// 落卡时经 [MiningRequestOverrides] 随这一次请求走（待发队列、互联转发、暂存原样保留）。
class PopupMiningScheme {
  const PopupMiningScheme({
    required this.id,
    required this.label,
    this.deckName,
    this.noteTypeName,
    this.fieldTemplates = const <String, String>{},
    this.cardType,
    this.omitAudio = false,
    this.omitImage = false,
    this.openAdvanced = false,
  });

  /// 稳定 id（槽位名 `scheme:<id>` 的后半段），创建后不变。
  final String id;

  /// 按钮上显示的短名（如「假名」）。
  final String label;

  /// 写进哪个卡组；null = 跟随设置。
  final String? deckName;

  /// 用哪个笔记类型；null = 跟随设置。落点（Anki / Fushi 复习）里找不到这个名字时照设置走。
  final String? noteTypeName;

  /// 字段名 → 这颗按钮改用的模板；不在表里的字段继承字段映射。值为空串 = 这颗按钮
  /// 刻意让该字段留空（与「继承」不同）。
  final Map<String, String> fieldTemplates;

  /// 这颗按钮制的卡型；null = 跟随设置（`AnkiSettings.cardType`，再没设就照笔记类型的映射）。
  /// 优先于字段模板里写的开关字段；笔记类型没有这个卡型的开关时不生效。
  final CardType? cardType;

  /// 不要句子音频。
  final bool omitAudio;

  /// 不要卡图。
  final bool omitImage;

  /// 点这颗按钮先打开「高级制卡」（以本方案为默认值），确认后才制卡（反馈 riEwJuzcZl）。只
  /// 在能打开「高级制卡」的表面生效；浏览器扩展等没有它的地方照常直接制卡。
  final bool openAdvanced;

  /// 弹窗词条头上的槽位名。
  String get slot => '$kPopupMiningSchemeSlotPrefix$id';

  /// 这套方案作为单次制卡请求的覆盖项。
  MiningRequestOverrides get overrides => MiningRequestOverrides(
    deckName: deckName,
    noteTypeName: noteTypeName,
    fieldTemplates: fieldTemplates,
    cardType: cardType,
    omitAudio: omitAudio,
    omitImage: omitImage,
  );

  PopupMiningScheme copyWith({
    String? label,
    String? deckName,
    bool clearDeckName = false,
    String? noteTypeName,
    bool clearNoteTypeName = false,
    Map<String, String>? fieldTemplates,
    CardType? cardType,
    bool clearCardType = false,
    bool? omitAudio,
    bool? omitImage,
    bool? openAdvanced,
  }) => PopupMiningScheme(
    id: id,
    label: label ?? this.label,
    deckName: clearDeckName ? null : (deckName ?? this.deckName),
    noteTypeName: clearNoteTypeName
        ? null
        : (noteTypeName ?? this.noteTypeName),
    fieldTemplates: fieldTemplates ?? this.fieldTemplates,
    cardType: clearCardType ? null : (cardType ?? this.cardType),
    omitAudio: omitAudio ?? this.omitAudio,
    omitImage: omitImage ?? this.omitImage,
    openAdvanced: openAdvanced ?? this.openAdvanced,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    if (deckName != null) 'deck': deckName,
    if (noteTypeName != null) 'noteType': noteTypeName,
    if (fieldTemplates.isNotEmpty) 'fieldTemplates': fieldTemplates,
    // 卡型 wire 名（`CardType.wire`，冻结）；不设 = 跟随设置。
    if (cardType != null) 'cardType': cardType!.wire,
    if (omitAudio) 'omitAudio': true,
    if (omitImage) 'omitImage': true,
    if (openAdvanced) 'openAdvanced': true,
  };

  /// 坏项返回 null（id / 名字缺失）。
  static PopupMiningScheme? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['id'];
    final Object? label = raw['label'];
    if (id is! String || id.isEmpty || label is! String) return null;
    final Object? deck = raw['deck'];
    final Object? noteType = raw['noteType'];
    final Object? templates = raw['fieldTemplates'];
    final Object? cardType = raw['cardType'];
    return PopupMiningScheme(
      id: id,
      label: label,
      deckName: deck is String && deck.trim().isNotEmpty ? deck : null,
      noteTypeName: noteType is String && noteType.trim().isNotEmpty
          ? noteType
          : null,
      fieldTemplates: templates is Map
          ? Map<String, String>.unmodifiable(<String, String>{
              for (final MapEntry<Object?, Object?> e in templates.entries)
                if (e.key case final String name
                    when name.isNotEmpty && e.value is String)
                  name: e.value! as String,
            })
          : const <String, String>{},
      // 认不出的卡型（更新版本写的）= 跟随设置，不让整套方案作废。
      cardType: CardType.tryParse(cardType is String ? cardType : null),
      omitAudio: raw['omitAudio'] == true,
      omitImage: raw['omitImage'] == true,
      openAdvanced: raw['openAdvanced'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PopupMiningScheme &&
      other.id == id &&
      other.label == label &&
      other.deckName == deckName &&
      other.noteTypeName == noteTypeName &&
      other.cardType == cardType &&
      other.omitAudio == omitAudio &&
      other.omitImage == omitImage &&
      other.openAdvanced == openAdvanced &&
      _mapEquals(other.fieldTemplates, fieldTemplates);

  @override
  int get hashCode => Object.hash(
    id,
    label,
    deckName,
    noteTypeName,
    cardType,
    omitAudio,
    omitImage,
    openAdvanced,
    Object.hashAllUnordered(
      fieldTemplates.entries.map(
        (MapEntry<String, String> e) => Object.hash(e.key, e.value),
      ),
    ),
  );
}

bool _mapEquals(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final MapEntry<String, String> e in a.entries) {
    if (b[e.key] != e.value) return false;
  }
  return true;
}

/// 制卡方案槽位名的前缀。
const String kPopupMiningSchemeSlotPrefix = 'scheme:';

/// 新建制卡方案的 id（设置页编辑器与控制通道共用）：微秒时间戳的 36 进制。
String newPopupMiningSchemeId({DateTime? now}) =>
    (now ?? DateTime.now()).microsecondsSinceEpoch.toRadixString(36);

/// 出厂顺序。
const List<PopupHeaderButton> kDefaultPopupHeaderButtonOrder =
    PopupHeaderButton.values;

/// 查词弹窗词条头按钮的排布：顺序、每颗放哪一档（[tierOf]）、额外的制卡按钮（制卡方案）。
///
/// 存一个偏好键（[kPopupHeaderButtonsPrefKey]），JSON。读时总是先 [normalized]：
/// 未知槽位丢掉、缺的内置按钮按出厂位置补回、方案按 id 去重——存储里有什么坏数据都
/// 不会让某颗按钮从弹窗里消失。
///
/// 档位拆成两个集合存：`hidden`（早先就有的键，语义不变）与 `pinned`。没有 `pinned` 键 =
/// 三档之前存下的排布，常驻按出厂（[kDefaultPinnedPopupHeaderButtons]）算；顺序、已隐藏的
/// 按钮和制卡方案原样保留。
class PopupHeaderButtonsConfig {
  const PopupHeaderButtonsConfig({
    required this.order,
    this.hidden = const <String>{},
    this.pinned = kDefaultPinnedPopupHeaderButtons,
    this.schemes = const <PopupMiningScheme>[],
  });

  /// 出厂：内置按钮按原顺序，常驻只有收藏，其余进「更多」，没有额外制卡按钮。
  static final PopupHeaderButtonsConfig defaults = PopupHeaderButtonsConfig(
    order: <String>[
      for (final PopupHeaderButton b in kDefaultPopupHeaderButtonOrder) b.wire,
    ],
  );

  /// 全部槽位（内置按钮 wire 名 + `scheme:<id>`）的显示顺序。
  final List<String> order;

  /// 用户隐藏的槽位。隐藏只是不显示：快捷键 / 高级制卡确认回点照常能找到「+」。
  final Set<String> hidden;

  /// 用户放在常驻档的槽位（同时在 [hidden] 里的以隐藏为准）。
  final Set<String> pinned;

  /// 额外的制卡按钮。
  final List<PopupMiningScheme> schemes;

  bool get isDefault =>
      hidden.isEmpty &&
      const SetEquality<String>().equals(pinned, defaults.pinned) &&
      schemes.isEmpty &&
      const ListEquality<String>().equals(order, defaults.order);

  bool isHidden(String slot) => hidden.contains(slot);

  /// [slot] 放在哪一档。固定显示的（[PopupHeaderButton.fixed]）只有常驻 / 隐藏两种。
  PopupHeaderButtonTier tierOf(String slot) {
    if (hidden.contains(slot)) return PopupHeaderButtonTier.hidden;
    if (PopupHeaderButton.fromWire(slot)?.fixed ?? false) {
      return PopupHeaderButtonTier.pinned;
    }
    return pinned.contains(slot)
        ? PopupHeaderButtonTier.pinned
        : PopupHeaderButtonTier.more;
  }

  /// [slot] 能选哪几档。
  static List<PopupHeaderButtonTier> tiersFor(String slot) =>
      switch (PopupHeaderButton.fromWire(slot)) {
        PopupHeaderButton(fixed: true) => const <PopupHeaderButtonTier>[
          PopupHeaderButtonTier.pinned,
        ],
        PopupHeaderButton.sentenceContext => const <PopupHeaderButtonTier>[
          PopupHeaderButtonTier.more,
          PopupHeaderButtonTier.hidden,
        ],
        _ => PopupHeaderButtonTier.values,
      };

  PopupMiningScheme? schemeById(String id) {
    for (final PopupMiningScheme s in schemes) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// 修正后的副本：
  /// * 方案按 id 去重（先到先得）；
  /// * [order] 去掉未知 / 重复槽位，缺的内置按钮插回它出厂时的前一位之后，缺的方案
  ///   插在最后一颗制卡按钮（「+」或已有方案）之后；
  /// * [hidden] / [pinned] 只留存在的槽位，[pinned] 另去掉不能常驻的。
  PopupHeaderButtonsConfig normalized() {
    final List<PopupMiningScheme> uniqueSchemes = <PopupMiningScheme>[];
    final Set<String> schemeIds = <String>{};
    for (final PopupMiningScheme s in schemes) {
      if (schemeIds.add(s.id)) uniqueSchemes.add(s);
    }
    final Set<String> known = <String>{
      for (final PopupHeaderButton b in PopupHeaderButton.values) b.wire,
      for (final PopupMiningScheme s in uniqueSchemes) s.slot,
    };
    final List<String> out = <String>[];
    for (final String slot in order) {
      if (known.contains(slot) && !out.contains(slot)) out.add(slot);
    }
    // 缺的内置按钮：插在出厂顺序里它前面那颗（已在 out 里的）之后；前面都没有就放最前。
    for (int i = 0; i < kDefaultPopupHeaderButtonOrder.length; i++) {
      final String wire = kDefaultPopupHeaderButtonOrder[i].wire;
      if (out.contains(wire)) continue;
      int insertAt = 0;
      for (int j = i - 1; j >= 0; j--) {
        final int at = out.indexOf(kDefaultPopupHeaderButtonOrder[j].wire);
        if (at >= 0) {
          insertAt = at + 1;
          break;
        }
      }
      out.insert(insertAt, wire);
    }
    for (final PopupMiningScheme s in uniqueSchemes) {
      if (out.contains(s.slot)) continue;
      out.insert(_afterLastMineSlot(out), s.slot);
    }
    return PopupHeaderButtonsConfig(
      order: List<String>.unmodifiable(out),
      hidden: Set<String>.unmodifiable(hidden.where(known.contains)),
      pinned: Set<String>.unmodifiable(
        pinned.where(
          (String slot) =>
              known.contains(slot) &&
              tiersFor(slot).length > 1 &&
              tiersFor(slot).contains(PopupHeaderButtonTier.pinned),
        ),
      ),
      schemes: List<PopupMiningScheme>.unmodifiable(uniqueSchemes),
    );
  }

  static int _afterLastMineSlot(List<String> order) {
    int last = -1;
    for (int i = 0; i < order.length; i++) {
      final String slot = order[i];
      if (slot == PopupHeaderButton.mine.wire ||
          slot.startsWith(kPopupMiningSchemeSlotPrefix)) {
        last = i;
      }
    }
    return last < 0 ? order.length : last + 1;
  }

  /// 把 [from] 位移到最终下标 [to]（FushiReorderableColumn 语义）。
  PopupHeaderButtonsConfig moved(int from, int to) {
    if (from == to || from < 0 || from >= order.length) return this;
    final List<String> next = <String>[...order];
    final String slot = next.removeAt(from);
    next.insert(to.clamp(0, next.length), slot);
    return PopupHeaderButtonsConfig(
      order: next,
      hidden: hidden,
      pinned: pinned,
      schemes: schemes,
    ).normalized();
  }

  /// 把 [slot] 放进 [tier]。
  PopupHeaderButtonsConfig withTier(String slot, PopupHeaderButtonTier tier) {
    final Set<String> nextHidden = <String>{...hidden}..remove(slot);
    final Set<String> nextPinned = <String>{...pinned}..remove(slot);
    switch (tier) {
      case PopupHeaderButtonTier.pinned:
        nextPinned.add(slot);
      case PopupHeaderButtonTier.more:
        break;
      case PopupHeaderButtonTier.hidden:
        nextHidden.add(slot);
    }
    return PopupHeaderButtonsConfig(
      order: order,
      hidden: nextHidden,
      pinned: nextPinned,
      schemes: schemes,
    ).normalized();
  }

  /// [tier] 那一档的槽位，按显示顺序。目录与搜索功能关着时不含那两颗（存量顺序不删）。
  List<String> zone(PopupHeaderButtonTier tier) => <String>[
    for (final String slot in order)
      if (tierOf(slot) == tier &&
          (kPopupTocSearchFeatureEnabled ||
              (slot != PopupHeaderButton.toc.wire &&
                  slot != PopupHeaderButton.find.wire)))
        slot,
  ];

  /// 把 [slot] 放进 [tier] 并排到 [before] 前面；[before] 为 null 或不在那一档 = 排到那一档最后。
  /// [slot] 去不了 [tier]（见 [tiersFor]）时原样返回。
  PopupHeaderButtonsConfig placed(
    String slot,
    PopupHeaderButtonTier tier, {
    String? before,
  }) {
    if (tier != tierOf(slot) && !tiersFor(slot).contains(tier)) return this;
    final PopupHeaderButtonsConfig moved = tier == tierOf(slot)
        ? this
        : withTier(slot, tier);
    final List<String> next = <String>[...moved.order]..remove(slot);
    final List<String> peers = moved.zone(tier)..remove(slot);
    final int at;
    if (before != null && peers.contains(before)) {
      at = next.indexOf(before);
    } else {
      at = peers.isEmpty ? next.length : next.indexOf(peers.last) + 1;
    }
    next.insert(at, slot);
    return PopupHeaderButtonsConfig(
      order: next,
      hidden: moved.hidden,
      pinned: moved.pinned,
      schemes: moved.schemes,
    ).normalized();
  }

  /// 新增或替换（按 id）一套方案；新增的插在最后一颗制卡按钮之后。
  PopupHeaderButtonsConfig withScheme(PopupMiningScheme scheme) {
    final List<PopupMiningScheme> next = <PopupMiningScheme>[
      for (final PopupMiningScheme s in schemes)
        if (s.id == scheme.id) scheme else s,
    ];
    if (!next.any((PopupMiningScheme s) => s.id == scheme.id)) {
      next.add(scheme);
    }
    return PopupHeaderButtonsConfig(
      order: order,
      hidden: hidden,
      pinned: pinned,
      schemes: next,
    ).normalized();
  }

  PopupHeaderButtonsConfig withoutScheme(String id) => PopupHeaderButtonsConfig(
    order: order,
    hidden: hidden,
    pinned: pinned,
    schemes: <PopupMiningScheme>[
      for (final PopupMiningScheme s in schemes)
        if (s.id != id) s,
    ],
  ).normalized();

  Map<String, Object?> toJson() => <String, Object?>{
    'order': order,
    if (hidden.isNotEmpty) 'hidden': hidden.toList(),
    'pinned': pinned.toList(),
    if (schemes.isNotEmpty)
      'schemes': <Map<String, Object?>>[
        for (final PopupMiningScheme s in schemes) s.toJson(),
      ],
  };

  /// 解析存储值；null / 坏 JSON → 出厂排布。结果总是 [normalized] 过的。
  static PopupHeaderButtonsConfig parse(String? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return defaults;
      final Object? order = decoded['order'];
      final Object? hidden = decoded['hidden'];
      final Object? pinned = decoded['pinned'];
      final Object? schemes = decoded['schemes'];
      return PopupHeaderButtonsConfig(
        order: <String>[
          if (order is List)
            for (final Object? s in order)
              if (s is String) s,
        ],
        hidden: <String>{
          if (hidden is List)
            for (final Object? s in hidden)
              if (s is String) s,
        },
        pinned: pinned is List
            ? <String>{
                for (final Object? s in pinned)
                  if (s is String) s,
              }
            : kDefaultPinnedPopupHeaderButtons,
        schemes: <PopupMiningScheme>[
          if (schemes is List)
            for (final Object? s in schemes)
              if (PopupMiningScheme.fromJson(s) case final PopupMiningScheme p)
                p,
        ],
      ).normalized();
    } on FormatException {
      return defaults;
    }
  }

  String encode() => jsonEncode(toJson());

  /// 槽位名对应的制卡方案的覆盖项；一键「+」与认不出的槽位（方案刚被删）为 null。
  MiningRequestOverrides? overridesForSlot(String slot) =>
      slot.startsWith(kPopupMiningSchemeSlotPrefix)
      ? schemeById(
          slot.substring(kPopupMiningSchemeSlotPrefix.length),
        )?.overrides
      : null;

  /// 注入 popup.js 的 `window.__fushiHeaderButtons`：顺序、隐藏、常驻、方案（槽位 → 按钮名
  /// 与单次制卡覆盖项，覆盖项形态与 `MiningRequestOverrides.toJson` 一致，popup.js
  /// 原样塞进 payload 的 `miningOverrides`）。
  ///
  /// [detailsOf]：按钮提示里名字下面的各行（这颗按钮做什么，已按界面语言写好；
  /// 本模型层不碰界面文字，由注入方传 `popupMiningSchemeTipJson`）。null = 提示只写名字
  /// （用户关了 [kPopupMiningSchemeDetailsPrefKey]）。
  Map<String, Object?> toPopupJson({
    Map<String, Object?> Function(PopupMiningScheme scheme)? detailsOf,
  }) => <String, Object?>{
    'order': order,
    'hidden': hidden.toList(),
    'pinned': pinned.toList(),
    'schemes': <String, Object?>{
      for (final PopupMiningScheme s in schemes)
        s.slot: <String, Object?>{
          'label': s.label,
          'details': ?detailsOf?.call(s),
          'overrides': s.overrides.toJson(),
          if (s.openAdvanced) 'openAdvanced': true,
        },
    },
  };

  /// 浏览器扩展弹窗的同一份排布。方案只给按钮名与槽位：覆盖项留在 app，制卡时按槽位现查。
  Map<String, Object?> toExtensionJson() => <String, Object?>{
    'order': order,
    'hidden': hidden.toList(),
    'pinned': pinned.toList(),
    'schemes': <String, Object?>{
      for (final PopupMiningScheme s in schemes)
        if (!isHidden(s.slot))
          s.slot: <String, Object?>{
            'label': s.label,
            'overrides': <String, String>{'miningButtonId': s.slot},
          },
    },
  };

  @override
  bool operator ==(Object other) =>
      other is PopupHeaderButtonsConfig &&
      const ListEquality<dynamic>().equals(other.order, order) &&
      other.hidden.length == hidden.length &&
      other.hidden.containsAll(hidden) &&
      const SetEquality<String>().equals(other.pinned, pinned) &&
      const ListEquality<dynamic>().equals(other.schemes, schemes);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(order),
    Object.hashAllUnordered(hidden),
    Object.hashAllUnordered(pinned),
    Object.hashAll(schemes),
  );
}

/// 词头行放不下的常驻按钮换到第二排，而不是进「更多」菜单。
const PrefKey<bool> kPopupHeaderOverflowWrapPref = PrefKey<bool>(
  'popup_header_overflow_wrap',
  defaultValue: false,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 额外制卡按钮的提示要不要分行写出牌组等详情（拍板台 pr5389b），默认开。持久化名冻结。
const String kPopupMiningSchemeDetailsPrefKey = 'popup_mining_scheme_details';

/// 偏好键名（JSON，见 [PopupHeaderButtonsConfig.encode]），持久化名冻结。
const String kPopupHeaderButtonsPrefKey = 'popup_header_buttons';

/// 偏好键登记（`kAppPrefKeyDefs`）：随 Profile / 组合走的设置，空串 = 出厂排布。
/// 组合设置树里归「制卡 › 制卡按钮」叶子（`FushiComboNode.miningButtons`），可以只在
/// 视频等媒体类型 / 作品上单独拆这一个节点。
const PrefKey<String> kPopupHeaderButtonsPref = PrefKey<String>(
  kPopupHeaderButtonsPrefKey,
  defaultValue: '',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);
