/// 选角表的改动记录：一次写入到底改了哪几处、改前改后各是什么，以及按它条件还原。
///
/// 操作目录的撤销（标注说话人 / 改角色声音 / 改一句的说话人）共用这一份：只记真正变了的
/// 条目，所以撤销只动自己改过的地方，别处之后的改动原样留着；自己改过的地方后来又被改过
/// 就整次不还原（[revertTtsCastChanges] 返回 false）。
///
/// 与设计系统无关：只有数据。
library;

import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 系列档案的声音指派在改动记录里的字段名；其余字段名就是选角表落盘 JSON 的顶层键。
const String kTtsCastSeriesVoicesField = 'series.voices';

/// 系列档案的头像在改动记录里的字段名（按角色一条，值与选角表的 `avatars` 同样写法）。
const String kTtsCastSeriesAvatarsField = 'series.avatars';

/// 属于系列档案的字段。
const Set<String> _seriesFields = <String>{
  kTtsCastSeriesVoicesField,
  kTtsCastSeriesAvatarsField,
};

/// 标注说话人会改到的选角表字段（合并角色时声音 / 主角 / 头像跟着人走）。
const Set<String> kTtsCastAnnotateFields = <String>{
  'lines',
  'cues',
  'roster',
  'annotated',
  'pov',
  'voices',
  'leads',
  'avatars',
};

/// 一处改动：[field] 里的 [key] 这一条，从 [before] 变成 [after]（null = 没有这一条）。
class TtsCastChange {
  const TtsCastChange({
    required this.field,
    required this.key,
    this.before,
    this.after,
  });

  final String field;
  final String key;
  final Object? before;
  final Object? after;

  Map<String, Object?> toJson() => <String, Object?>{
    'f': field,
    'k': key,
    if (before != null) 'o': before,
    if (after != null) 'n': after,
  };

  static TtsCastChange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? field = raw['f'];
    final Object? key = raw['k'];
    if (field is! String || key is! String) return null;
    return TtsCastChange(
      field: field,
      key: key,
      before: raw['o'],
      after: raw['n'],
    );
  }
}

/// 字段 → 条目键 → 值（JSON 值，与来源不共享引用）。
typedef _State = Map<String, Map<String, Object?>>;

const DeepCollectionEquality _same = DeepCollectionEquality();

/// 非映射、非列表成员的顶层字段（重试声音、默认种子）整个当一条。
const String _whole = '';

_State _castState(TtsCast cast) {
  final Map<String, Object?> json =
      jsonDecode(jsonEncode(cast.toJson())) as Map<String, Object?>;
  return <String, Map<String, Object?>>{
    for (final MapEntry<String, Object?> e in json.entries)
      if (e.key != 'v')
        e.key: switch ((e.key, e.value)) {
          ('roster', final List<Object?> list) => <String, Object?>{
            for (final Object? c in list)
              '${(c! as Map<Object?, Object?>)['n']}': c,
          },
          ('annotated', final List<Object?> list) => <String, Object?>{
            for (final Object? section in list) '$section': true,
          },
          (_, final Map<String, Object?> map) => map,
          (_, final Object? value) => <String, Object?>{_whole: value},
        },
  };
}

TtsCast _castOf(_State state) => TtsCast.fromJson(<String, Object?>{
  for (final MapEntry<String, Map<String, Object?>> e in state.entries)
    if (e.value.isNotEmpty)
      e.key: switch (e.key) {
        'roster' => e.value.values.toList(),
        'annotated' => <int>[for (final String s in e.value.keys) int.parse(s)],
        _ when e.value.containsKey(_whole) => e.value[_whole],
        _ => e.value,
      },
});

/// 系列档案：声音指派按 `<级>/<角色>` 平铺，头像按角色一条（不含重试候选——这里的写入
/// 不碰它们）。
_State _voicesState(CastVoiceAssignment voices) {
  final Map<String, Object?> json =
      jsonDecode(jsonEncode(voices.toJson())) as Map<String, Object?>;
  Map<String, Object?> level(String name) =>
      (json[name] as Map<String, Object?>?) ?? const <String, Object?>{};
  return <String, Map<String, Object?>>{
    kTtsCastSeriesVoicesField: <String, Object?>{
      'narration/': ?json['narration'],
      for (final MapEntry<String, Object?> e in level('char').entries)
        'char/${e.key}': e.value,
      for (final MapEntry<String, Object?> e in level('charKind').entries)
        'charKind/${e.key}': e.value,
    },
    kTtsCastSeriesAvatarsField: <String, Object?>{...level('avatars')},
  };
}

void _assignVoices(CastVoiceAssignment target, _State state) {
  final Map<String, Object?> json = target.toJson()
    ..remove('narration')
    ..remove('char')
    ..remove('charKind')
    ..['avatars'] = state[kTtsCastSeriesAvatarsField];
  final Map<String, Object?> char = <String, Object?>{};
  final Map<String, Object?> kinds = <String, Object?>{};
  state[kTtsCastSeriesVoicesField]!.forEach((String key, Object? value) {
    final int at = key.indexOf('/');
    final String name = key.substring(at + 1);
    switch (key.substring(0, at)) {
      case 'narration':
        json['narration'] = value;
      case 'char':
        char[name] = value;
      case 'charKind':
        kinds[name] = value;
    }
  });
  target.assignFrom(
    CastVoiceAssignment.fromJson(<String, Object?>{
      ...json,
      'char': char,
      'charKind': kinds,
    }),
  );
}

List<TtsCastChange> _diff(_State before, _State after) => <TtsCastChange>[
  for (final String field in <String>{...before.keys, ...after.keys})
    for (final String key in <String>{
      ...?before[field]?.keys,
      ...?after[field]?.keys,
    })
      if (!_same.equals(before[field]?[key], after[field]?[key]))
        TtsCastChange(
          field: field,
          key: key,
          before: before[field]?[key],
          after: after[field]?[key],
        ),
];

/// 把 [changes] 从 [state] 里退回去；任一处的现值不是当初写下的值就什么都不动、返回
/// false。
bool _revert(_State state, Iterable<TtsCastChange> changes) {
  for (final TtsCastChange c in changes) {
    if (!_same.equals(state[c.field]?[c.key], c.after)) return false;
  }
  for (final TtsCastChange c in changes) {
    final Map<String, Object?> entries = state[c.field] ??= <String, Object?>{};
    if (c.before == null) {
      entries.remove(c.key);
    } else {
      entries[c.key] = c.before;
    }
  }
  return true;
}

/// 在 [cast] 上做 [edit]，返回它改了哪些条目。
List<TtsCastChange> recordTtsCastChanges(
  TtsCast cast,
  void Function(TtsCast cast) edit,
) {
  final _State before = _castState(cast);
  edit(cast);
  return _diff(before, _castState(cast));
}

/// 在系列的声音指派（含头像）[voices] 上做 [edit]，返回它改了哪些条目。
List<TtsCastChange> recordTtsSeriesVoiceChanges(
  CastVoiceAssignment voices,
  void Function(CastVoiceAssignment voices) edit,
) {
  final _State before = _voicesState(voices);
  edit(voices);
  return _diff(before, _voicesState(voices));
}

/// 退回 [changes] 里属于选角表的那些；有冲突时 [cast] 不变、返回 false。
bool revertTtsCastChanges(TtsCast cast, Iterable<TtsCastChange> changes) {
  final List<TtsCastChange> own = <TtsCastChange>[
    for (final TtsCastChange c in changes)
      if (!_seriesFields.contains(c.field)) c,
  ];
  if (own.isEmpty) return true;
  final _State state = _castState(cast);
  if (!_revert(state, own)) return false;
  cast.assignFrom(_castOf(state));
  return true;
}

/// 退回 [changes] 里属于系列档案的那些；有冲突时 [voices] 不变、返回 false。
bool revertTtsSeriesVoiceChanges(
  CastVoiceAssignment voices,
  Iterable<TtsCastChange> changes,
) {
  final List<TtsCastChange> own = <TtsCastChange>[
    for (final TtsCastChange c in changes)
      if (_seriesFields.contains(c.field)) c,
  ];
  if (own.isEmpty) return true;
  final _State state = _voicesState(voices);
  if (!_revert(state, own)) return false;
  _assignVoices(voices, state);
  return true;
}

/// [changes] 换掉的头像图片（改之前用着、改之后不再用）与新用上的，都是文件名。
({Set<String> dropped, Set<String> added}) ttsCastChangedAvatarFiles(
  Iterable<TtsCastChange> changes,
) {
  Set<String> files(Object? Function(TtsCastChange c) value) =>
      castAvatarFiles(<CastAvatars>[
        for (final TtsCastChange c in changes)
          if (c.field == 'avatars' || c.field == kTtsCastSeriesAvatarsField)
            castAvatarsFromJson(<String, Object?>{c.key: value(c)}),
      ]);
  final Set<String> before = files((TtsCastChange c) => c.before);
  final Set<String> after = files((TtsCastChange c) => c.after);
  return (dropped: before.difference(after), added: after.difference(before));
}

/// 先后两批改动合成一批：同一条的改前取先一批、改后取后一批，改回原样的去掉。
List<TtsCastChange> mergeTtsCastChanges(
  Iterable<TtsCastChange> first,
  Iterable<TtsCastChange> second,
) {
  final Map<(String, String), TtsCastChange> merged =
      <(String, String), TtsCastChange>{
        for (final TtsCastChange c in first) (c.field, c.key): c,
      };
  for (final TtsCastChange c in second) {
    final TtsCastChange? old = merged[(c.field, c.key)];
    merged[(c.field, c.key)] = old == null
        ? c
        : TtsCastChange(
            field: c.field,
            key: c.key,
            before: old.before,
            after: c.after,
          );
  }
  return <TtsCastChange>[
    for (final TtsCastChange c in merged.values)
      if (!_same.equals(c.before, c.after)) c,
  ];
}
