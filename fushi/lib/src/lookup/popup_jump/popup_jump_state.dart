/// 弹窗跳转条的数据：网页报上来的状态、用户选项、发回网页的命令。纯数据，不碰 widget。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';

/// 跳转动作；[wire] 是 popup.js `fushiPopupJump` 的实参。
enum PopupJumpCommand {
  prevDictionary('dictprev'),
  nextDictionary('dictnext'),
  prevEntry('prev'),
  nextEntry('next'),
  top('top'),
  bottom('bottom');

  const PopupJumpCommand(this.wire);

  final String wire;
}

/// 当前词条里的一本词典。
@immutable
class PopupJumpDictionary {
  const PopupJumpDictionary({required this.name, this.onScreen = false});

  final String name;

  /// 正露在弹窗视口里。
  final bool onScreen;

  @override
  bool operator ==(Object other) =>
      other is PopupJumpDictionary &&
      other.name == name &&
      other.onScreen == onScreen;

  @override
  int get hashCode => Object.hash(name, onScreen);
}

/// 一个词条；打开词条列表时才向网页要（`fushiPopupJumpEntries`）。
@immutable
class PopupJumpEntry {
  const PopupJumpEntry({
    required this.term,
    this.reading = '',
    this.dictionaries = 0,
    this.gloss = '',
  });

  final String term;

  /// 与 [term] 相同时网页给空串。
  final String reading;

  /// 收了它的词典数。
  final int dictionaries;

  /// 第一条释义，已截短。
  final String gloss;

  /// 容错解析：[raw] 是列表或它的 JSON 文本（各平台的执行结果不一样）。坏项占位保留，下标就是
  /// 跳转的实参。
  static List<PopupJumpEntry> parseList(Object? raw) {
    Object? value = raw;
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        return const <PopupJumpEntry>[];
      }
    }
    if (value is! List) return const <PopupJumpEntry>[];
    String text(Object? v) => v is String ? v : '';
    return <PopupJumpEntry>[
      for (final Object? item in value)
        if (item is Map)
          PopupJumpEntry(
            term: text(item['term']),
            reading: text(item['reading']),
            dictionaries: switch (item['dicts']) {
              final num n when n.isFinite => n.toInt(),
              _ => 0,
            },
            gloss: text(item['gloss']),
          )
        else
          const PopupJumpEntry(term: ''),
    ];
  }
}

/// 网页经 `popupNavState` 报的状态。
@immutable
class PopupJumpState {
  const PopupJumpState({
    this.visible = false,
    this.dictIndex = -1,
    this.dictTotal = 0,
    this.entryIndex = 0,
    this.entryTotal = 0,
    this.can = const <PopupJumpCommand>{},
    this.dictionaries = const <PopupJumpDictionary>[],
    this.prevDictionary,
    this.nextDictionary,
  });

  /// 没有状态：还没收到、换了文档。
  static const PopupJumpState hidden = PopupJumpState();

  /// 还没收到状态时用它估条有多长，先定下能不能放在外侧。
  static final PopupJumpState nominal = PopupJumpState(
    dictTotal: 8,
    entryTotal: 2,
    dictionaries: <PopupJumpDictionary>[
      for (int i = 0; i < 8; i++) const PopupJumpDictionary(name: ''),
    ],
  );

  /// 容错解析：不认识的形状按 [hidden]，缺的字段取默认。
  factory PopupJumpState.parse(Object? raw) {
    if (raw is! Map) return hidden;
    int integer(Object? value, int fallback) =>
        value is num && value.isFinite ? value.toInt() : fallback;
    String? text(Object? value) =>
        value is String && value.isNotEmpty ? value : null;
    final Object? rawDicts = raw['dicts'];
    final List<PopupJumpDictionary> dictionaries = <PopupJumpDictionary>[
      if (rawDicts is List)
        for (final Object? item in rawDicts)
          PopupJumpDictionary(
            // 坏项占位保留：下标就是跳转的实参，丢一项后面全错位。
            name: item is Map ? text(item['name']) ?? '' : '',
            onScreen: item is Map && item['onScreen'] == true,
          ),
    ];
    final Object? rawCan = raw['can'];
    final int dictTotal = integer(raw['dictTotal'], dictionaries.length);
    return PopupJumpState(
      visible: raw['visible'] == true,
      dictIndex: integer(raw['dictIndex'], -1).clamp(-1, dictTotal - 1).toInt(),
      dictTotal: dictTotal < 0 ? 0 : dictTotal,
      entryIndex: integer(raw['entryIndex'], 0),
      entryTotal: integer(raw['entryTotal'], 0),
      can: <PopupJumpCommand>{
        if (rawCan is Map)
          for (final PopupJumpCommand command in PopupJumpCommand.values)
            if (rawCan[command.wire] == true) command,
      },
      dictionaries: dictionaries,
      prevDictionary: text(raw['prevDict']),
      nextDictionary: text(raw['nextDict']),
    );
  }

  final bool visible;
  final int dictIndex;
  final int dictTotal;
  final int entryIndex;
  final int entryTotal;
  final Set<PopupJumpCommand> can;
  final List<PopupJumpDictionary> dictionaries;
  final String? prevDictionary;
  final String? nextDictionary;

  /// 第 [index] 本的名字；没有就是空串。
  String dictionaryName(int index) =>
      index >= 0 && index < dictionaries.length ? dictionaries[index].name : '';

  @override
  bool operator ==(Object other) =>
      other is PopupJumpState &&
      other.visible == visible &&
      other.dictIndex == dictIndex &&
      other.dictTotal == dictTotal &&
      other.entryIndex == entryIndex &&
      other.entryTotal == entryTotal &&
      setEquals(other.can, can) &&
      listEquals(other.dictionaries, dictionaries) &&
      other.prevDictionary == prevDictionary &&
      other.nextDictionary == nextDictionary;

  @override
  int get hashCode => Object.hash(
    visible,
    dictIndex,
    dictTotal,
    entryIndex,
    entryTotal,
    Object.hashAllUnordered(can),
    Object.hashAll(dictionaries),
    prevDictionary,
    nextDictionary,
  );
}

/// 用户选项（偏好的快照）。
@immutable
class PopupJumpConfig {
  const PopupJumpConfig({
    required this.display,
    required this.touch,
    this.left = false,
    this.position = 50,
    this.groups = const <PopupNavGroup>{
      PopupNavGroup.dictionary,
      PopupNavGroup.entry,
      PopupNavGroup.end,
    },
    this.scale = 1,
    this.size = 1,
  });

  final PopupNavDisplay display;
  final bool left;

  /// 0（最上）～ 100（最下）。
  final int position;
  final Set<PopupNavGroup> groups;

  /// 触屏：命中区放大到 48。
  final bool touch;

  /// 界面大小。
  final double scale;

  /// 用户调的大小倍率，叠在 [scale] 上；触屏的点按区不小于 1 时的大小。
  final double size;

  bool get showsEnds => groups.contains(PopupNavGroup.end);

  PopupJumpConfig withPosition(int value) => _copy(position: value);

  PopupJumpConfig withSize(double value) => _copy(size: value);

  PopupJumpConfig _copy({int? position, double? size}) => PopupJumpConfig(
    display: display,
    touch: touch,
    left: left,
    position: position ?? this.position,
    groups: groups,
    scale: scale,
    size: size ?? this.size,
  );

  @override
  bool operator ==(Object other) =>
      other is PopupJumpConfig &&
      other.display == display &&
      other.touch == touch &&
      other.left == left &&
      other.position == position &&
      setEquals(other.groups, groups) &&
      other.scale == scale &&
      other.size == size;

  @override
  int get hashCode => Object.hash(
    display,
    touch,
    left,
    position,
    Object.hashAllUnordered(groups),
    scale,
    size,
  );
}

/// 跳转条由哪几段拼成。
enum PopupJumpSegment {
  /// 词典段（竖条）/ 词典书签（书签）。
  dictionaries,

  /// 词条段。
  entries,

  /// 到顶 / 到底：书签末尾的「⋯」；竖条里它在两张列表末尾，只有列表都没有时才单独成段。
  ends,
}

/// 这份选项与状态下要画的段，自前往后。空 = 没有东西可画。
List<PopupJumpSegment> popupJumpSegments(
  PopupJumpConfig config,
  PopupJumpState state,
) {
  if (config.display == PopupNavDisplay.off) return const <PopupJumpSegment>[];
  final bool tabs = config.display == PopupNavDisplay.tabs;
  final bool dictionaries =
      config.groups.contains(PopupNavGroup.dictionary) &&
      (tabs ? state.dictionaries.isNotEmpty : state.dictTotal > 0);
  final bool entries =
      config.groups.contains(PopupNavGroup.entry) && state.entryTotal > 1;
  return tabs
      ? <PopupJumpSegment>[
          if (entries) PopupJumpSegment.entries,
          if (dictionaries) PopupJumpSegment.dictionaries,
          if (config.showsEnds) PopupJumpSegment.ends,
        ]
      : <PopupJumpSegment>[
          if (dictionaries) PopupJumpSegment.dictionaries,
          if (entries) PopupJumpSegment.entries,
          if (config.showsEnds && !dictionaries && !entries)
            PopupJumpSegment.ends,
        ];
}
