/// Galgame Hook 台词浮窗的「样式方案」（拍板台 OX0GaMWn7M）：把台词窗的字号 / 字距 /
/// 行高 / 颜色等存成几套有名字的方案，每个游戏记住自己用哪一套，下次启动这个游戏自动
/// 换回来。用台词窗盖住游戏原字幕的玩法里，每款游戏的字幕字号不一样，以前只有一份
/// 全局样式，换游戏就得重调一遍。
///
/// ## 模型（单一真值，不存镜像）
///
/// - 台词窗**当前**样式的真值始终是那一组 `gal_hook_text_*` 偏好（[GalHookTextStyle.fields]
///   列全了这一组；设置页、浮窗工具条、ctl 都只写它们）。
/// - 方案簿（[GalHookTextStylePresetBook]，偏好 [kGalHookTextStylePresetsPref] 里一份
///   JSON）存：方案列表、**使用中**的方案 id、游戏 → 方案的绑定。
/// - 「使用中」的方案的内容就是当前样式本身：用着它的时候怎么调都算在它头上，不需要
///   每改一项就往方案里抄一遍；它存下的那份快照只在**换到别的方案 / 放下它的那一刻**
///   更新一次（[GalHookTextStylePresetBook.activate] /
///   [GalHookTextStylePresetBook.release] 的 `live` 参数）。所以方案簿里永远不会有一份
///   跟当前样式各走各的副本。唯一的例外是「另存为新方案」
///   （[GalHookTextStylePresetBook.saveAsNew]）：改动跟着新方案走，原方案不动。
/// - 游戏绑定：某个游戏在跑时启用 / 新建方案，就把这个游戏绑到它；游戏启动时
///   （[GalHookTextStylePresetBook.onGameStarted]）绑过的换成它的方案，没绑过的把使用中
///   的方案放下（样式原样留着，但之后的改动不再记到别的游戏的方案头上）。
///
/// 不进方案的两样：台词窗的位置大小（`gal_hook_text_window_rect`，本机像素几何，窗口
/// 只在显示时取一次）与字体（走「自定义字体」那套共用目录）。
///
/// 纯数据 + 纯函数，不碰 Flutter；落盘与推给原生窗由 [GalHookTextStylePresetService]
/// 经 [GalHookTextStyleStore] 做。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show Listenable, immutable, mapEquals;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart'
    show GalLookupSurfaceProfileV1;
import 'package:fushi/src/models/preferences_repository.dart';

/// 方案簿的偏好键（String，JSON，见 [GalHookTextStylePresetBook.encode]；'' = 没有方案）。
/// 游戏绑定按本机 exe 路径记：设备本地，不随 Profile / 同步 / 备份走（与台词窗矩形
/// `gal_hook_text_window_rect` 同一类）。
const PrefKey<String> kGalHookTextStylePresetsPref = PrefKey<String>(
  'gal_hook_text_style_presets',
  defaultValue: '',
  policy: PrefPolicy.deviceVisible,
  kind: PrefKind.setting,
);

/// 样式里的一项：对应哪条偏好、默认值、怎么从 [PreferencesRepository] 读写。
/// 读写一律走仓库上带钳位 / 白名单的类型化存取器，不裸读裸写。
@immutable
class GalHookTextStyleField {
  const GalHookTextStyleField._(
    this.prefKey,
    this.defaultValue,
    this._read,
    this._write,
  );

  /// 冻结的偏好键名（也是方案 JSON 里这一项的字段名）。
  final String prefKey;
  final Object defaultValue;
  final Object Function(PreferencesRepository prefs) _read;
  final Future<void> Function(PreferencesRepository prefs, Object value) _write;

  /// [raw] 是不是这一项能存的值（JSON 解出来的类型对得上）。范围钳位在写入时由
  /// 仓库存取器做。
  bool accepts(Object? raw) => switch (defaultValue) {
    double() => raw is num,
    int() => raw is int,
    bool() => raw is bool,
    String() => raw is String,
    _ => false,
  };

  Object _normalize(Object raw) =>
      defaultValue is double ? (raw as num).toDouble() : raw;
}

/// 台词窗样式的一份快照（[fields] 里的每一项各一个值）。
@immutable
class GalHookTextStyle {
  const GalHookTextStyle._(this._values);

  /// 台词窗样式的全部项。新增一条 `gal_hook_text_*` 外观偏好时必须加进来，否则换方案
  /// 时那一项不跟着换（守卫 `test/lookup/gal_hook_text_style_presets_test.dart`）。
  static final List<GalHookTextStyleField> fields = <GalHookTextStyleField>[
    GalHookTextStyleField._(
      'gal_hook_text_font_size',
      PreferencesRepository.galHookTextFontSizeDefault,
      (PreferencesRepository p) => p.galHookTextFontSize,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextFontSize(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_letter_spacing',
      PreferencesRepository.galHookTextLetterSpacingDefault,
      (PreferencesRepository p) => p.galHookTextLetterSpacing,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextLetterSpacing(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_line_height',
      PreferencesRepository.galHookTextLineHeightDefault,
      (PreferencesRepository p) => p.galHookTextLineHeight,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextLineHeight(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_continuation_indent',
      PreferencesRepository.galHookTextContinuationIndentDefault,
      (PreferencesRepository p) => p.galHookTextContinuationIndent,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextContinuationIndent(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_bold',
      true,
      (PreferencesRepository p) => p.galHookTextBold,
      (PreferencesRepository p, Object v) => p.setGalHookTextBold(v as bool),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_direction',
      PreferencesRepository.galHookTextDirectionHorizontal,
      (PreferencesRepository p) => p.galHookTextDirection,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextDirection(v as String),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_alignment',
      'center',
      (PreferencesRepository p) => p.galHookTextAlignment,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextAlignment(v as String),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_vertical_alignment',
      'center',
      (PreferencesRepository p) => p.galHookTextVerticalAlignment,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextVerticalAlignment(v as String),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_color',
      PreferencesRepository.galHookTextColorDefault,
      (PreferencesRepository p) => p.galHookTextColor,
      (PreferencesRepository p, Object v) => p.setGalHookTextColor(v as int),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_background_color',
      PreferencesRepository.galHookTextBackgroundColorDefault,
      (PreferencesRepository p) => p.galHookTextBackgroundColor,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextBackgroundColor(v as int),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_window_bg_opacity',
      PreferencesRepository.galHookTextBackgroundOpacityDefault,
      (PreferencesRepository p) => p.galHookTextBackgroundOpacity,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextBackgroundOpacity(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_outline_color',
      PreferencesRepository.galHookTextOutlineColorDefault,
      (PreferencesRepository p) => p.galHookTextOutlineColor,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextOutlineColor(v as int),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_outline_width',
      PreferencesRepository.galHookTextOutlineWidthDefault,
      (PreferencesRepository p) => p.galHookTextOutlineWidth,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextOutlineWidth(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_padding',
      PreferencesRepository.galHookTextPaddingDefault,
      (PreferencesRepository p) => p.galHookTextPadding,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextPadding(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_corner_radius',
      PreferencesRepository.galHookTextCornerRadiusDefault,
      (PreferencesRepository p) => p.galHookTextCornerRadius,
      (PreferencesRepository p, Object v) =>
          p.setGalHookTextCornerRadius(v as double),
    ),
    GalHookTextStyleField._(
      'gal_hook_text_idle_mode',
      PreferencesRepository.galHookTextIdleModeDefault,
      (PreferencesRepository p) => p.galHookTextIdleMode,
      (PreferencesRepository p, Object v) => p.setGalHookTextIdleMode(v as int),
    ),
  ];

  /// 每一项都是默认值的样式。
  static final GalHookTextStyle defaults = GalHookTextStyle.fromJson(
    const <String, Object?>{},
  );

  final Map<String, Object> _values;

  /// 从方案 JSON 读：缺的 / 类型不对的项取默认值，多出来的字段忽略。
  factory GalHookTextStyle.fromJson(Map<String, Object?> json) =>
      GalHookTextStyle._(<String, Object>{
        for (final GalHookTextStyleField f in fields)
          f.prefKey: switch (json[f.prefKey]) {
            final Object raw when f.accepts(raw) => f._normalize(raw),
            _ => f.defaultValue,
          },
      });

  /// 当前样式（偏好里的现值，已钳位）。
  factory GalHookTextStyle.readFrom(PreferencesRepository prefs) =>
      GalHookTextStyle._(<String, Object>{
        for (final GalHookTextStyleField f in fields) f.prefKey: f._read(prefs),
      });

  /// 把这份样式写成当前样式（每一项经仓库存取器，范围 / 白名单在那里收敛）。
  Future<void> writeTo(PreferencesRepository prefs) async {
    for (final GalHookTextStyleField f in fields) {
      await f._write(prefs, _values[f.prefKey]!);
    }
  }

  Map<String, Object> toJson() => Map<String, Object>.of(_values);

  /// [prefKey] 那一项的值。
  Object operator [](String prefKey) => _values[prefKey]!;

  /// 字号（逻辑 px，列表里做摘要用）。
  double get fontSize => _values['gal_hook_text_font_size']! as double;

  /// 行高倍数。
  double get lineHeight => _values['gal_hook_text_line_height']! as double;

  @override
  bool operator ==(Object other) =>
      other is GalHookTextStyle && mapEquals(other._values, _values);

  @override
  int get hashCode => Object.hashAll(<Object>[
    for (final GalHookTextStyleField f in fields) _values[f.prefKey]!,
  ]);
}

/// 一套方案：稳定 id + 用户起的名字 + 离开它时存下的样式快照。
@immutable
class GalHookTextStylePreset {
  const GalHookTextStylePreset({
    required this.id,
    required this.name,
    required this.style,
  });

  final String id;
  final String name;
  final GalHookTextStyle style;

  @override
  bool operator ==(Object other) =>
      other is GalHookTextStylePreset &&
      other.id == id &&
      other.name == name &&
      other.style == style;

  @override
  int get hashCode => Object.hash(id, name, style);
}

/// 一步操作的结果：新的方案簿，以及要不要把某份样式写成当前样式（null = 当前样式不动）。
typedef GalHookTextStylePresetStep = ({
  GalHookTextStylePresetBook book,
  GalHookTextStyle? apply,
});

/// 游戏在方案簿里的键：规范化的 exe 全路径（[GalLookupSurfaceProfileV1.normalizeExePath]，
/// 与每个游戏的查词浮层方案同一口径）。空 / null = 没有稳定的游戏
/// 身份（窗口附着捕获没走启动路径），返回 null，不绑定也不换方案。
String? galHookStyleGameKey(String? exePath) {
  if (exePath == null) return null;
  final String normalized = GalLookupSurfaceProfileV1.normalizeExePath(exePath);
  return normalized.isEmpty ? null : normalized;
}

/// 方案簿：方案列表 + 使用中的方案 + 游戏绑定。不可变，每个操作返回新的一份。
@immutable
class GalHookTextStylePresetBook {
  const GalHookTextStylePresetBook({
    this.presets = const <GalHookTextStylePreset>[],
    this.activeId,
    this.games = const <String, String>{},
  });

  static const GalHookTextStylePresetBook empty = GalHookTextStylePresetBook();

  /// 方案，按创建顺序。
  final List<GalHookTextStylePreset> presets;

  /// 使用中的方案 id；null = 没在用任何方案（当前样式不记到谁头上）。
  final String? activeId;

  /// 游戏键（[galHookStyleGameKey]）→ 方案 id。
  final Map<String, String> games;

  GalHookTextStylePreset? byId(String? id) {
    if (id == null) return null;
    for (final GalHookTextStylePreset p in presets) {
      if (p.id == id) return p;
    }
    return null;
  }

  GalHookTextStylePreset? get active => byId(activeId);

  /// [gameKey] 这个游戏绑的方案；没绑 / 没有游戏身份为 null。
  GalHookTextStylePreset? presetForGame(String? gameKey) =>
      gameKey == null ? null : byId(games[gameKey]);

  /// 绑到方案 [id] 的游戏数。
  int gameCountOf(String id) =>
      games.values.where((String presetId) => presetId == id).length;

  /// 下一个方案 id（`p<N>`，N 比现有的都大；删掉的 id 不复用，免得旧绑定指到新方案）。
  String get _nextId {
    int max = 0;
    for (final GalHookTextStylePreset p in presets) {
      final int? n = p.id.startsWith('p')
          ? int.tryParse(p.id.substring(1))
          : null;
      if (n != null && n > max) max = n;
    }
    return 'p${max + 1}';
  }

  /// 新方案默认叫「方案 N」里的 N。
  int get nextOrdinal => presets.length + 1;

  /// 把使用中的方案的快照更新成 [live]（离开它之前调用）；没在用方案时原样返回。
  List<GalHookTextStylePreset> _presetsWithActiveCaptured(
    GalHookTextStyle live,
  ) => <GalHookTextStylePreset>[
    for (final GalHookTextStylePreset p in presets)
      p.id == activeId
          ? GalHookTextStylePreset(id: p.id, name: p.name, style: live)
          : p,
  ];

  Map<String, String> _gamesBound(String? gameKey, String presetId) =>
      gameKey == null ? games : <String, String>{...games, gameKey: presetId};

  /// 把当前样式 [live] 存成新方案 [name] 并改用它；[gameKey] 非空时把这个游戏绑上去。
  /// 「另存为」的语义：原来在用的方案停在它上次存下的样子，这段时间的改动只跟着
  /// 新方案走（要改原方案就别另存，直接接着用它）。当前样式不变。
  GalHookTextStylePresetStep saveAsNew({
    required String name,
    required GalHookTextStyle live,
    String? gameKey,
  }) {
    final String id = _nextId;
    return (
      book: GalHookTextStylePresetBook(
        presets: <GalHookTextStylePreset>[
          ...presets,
          GalHookTextStylePreset(id: id, name: name, style: live),
        ],
        activeId: id,
        games: _gamesBound(gameKey, id),
      ),
      apply: null,
    );
  }

  /// 改用方案 [id]：先把原来在用的方案存成 [live]，再把 [id] 的快照写成当前样式；
  /// [gameKey] 非空时把这个游戏绑上去。[id] 不存在时什么都不变；已经在用它时只补绑定。
  GalHookTextStylePresetStep activate(
    String id, {
    required GalHookTextStyle live,
    String? gameKey,
  }) {
    final GalHookTextStylePreset? target = byId(id);
    if (target == null) return (book: this, apply: null);
    if (id == activeId) {
      return (
        book: GalHookTextStylePresetBook(
          presets: presets,
          activeId: activeId,
          games: _gamesBound(gameKey, id),
        ),
        apply: null,
      );
    }
    return (
      book: GalHookTextStylePresetBook(
        presets: _presetsWithActiveCaptured(live),
        activeId: id,
        games: _gamesBound(gameKey, id),
      ),
      apply: target.style == live ? null : target.style,
    );
  }

  /// 放下使用中的方案（先存成 [live]）：当前样式不变，但之后的改动不再记到任何方案
  /// 头上；[gameKey] 非空时同时解除这个游戏的绑定。
  GalHookTextStylePresetBook release({
    required GalHookTextStyle live,
    String? gameKey,
  }) => GalHookTextStylePresetBook(
    presets: _presetsWithActiveCaptured(live),
    games: <String, String>{
      for (final MapEntry<String, String> e in games.entries)
        if (e.key != gameKey) e.key: e.value,
    },
  );

  /// 游戏 [gameKey] 启动：绑过方案的改用它的方案（[activate]）；没绑过的放下使用中的
  /// 方案（样式原样留着，改动不落到别的游戏的方案里）。没有游戏身份（null）什么都不变。
  GalHookTextStylePresetStep onGameStarted(
    String? gameKey, {
    required GalHookTextStyle live,
  }) {
    if (gameKey == null) return (book: this, apply: null);
    final GalHookTextStylePreset? bound = presetForGame(gameKey);
    if (bound != null) return activate(bound.id, live: live);
    if (activeId == null) return (book: this, apply: null);
    return (book: release(live: live), apply: null);
  }

  /// 改名；[id] 不存在时原样返回。
  GalHookTextStylePresetBook rename(String id, String name) =>
      GalHookTextStylePresetBook(
        presets: <GalHookTextStylePreset>[
          for (final GalHookTextStylePreset p in presets)
            p.id == id
                ? GalHookTextStylePreset(id: p.id, name: name, style: p.style)
                : p,
        ],
        activeId: activeId,
        games: games,
      );

  /// 删掉方案 [id]：绑着它的游戏一并解绑；删的是使用中的那套时当前样式原样留着。
  GalHookTextStylePresetBook delete(String id) => GalHookTextStylePresetBook(
    presets: <GalHookTextStylePreset>[
      for (final GalHookTextStylePreset p in presets)
        if (p.id != id) p,
    ],
    activeId: activeId == id ? null : activeId,
    games: <String, String>{
      for (final MapEntry<String, String> e in games.entries)
        if (e.value != id) e.key: e.value,
    },
  );

  /// 偏好里存的 JSON；没有任何方案时是空串（等于键没写过）。
  String encode() {
    if (presets.isEmpty) return '';
    return jsonEncode(<String, Object?>{
      'v': 1,
      'presets': <Object?>[
        for (final GalHookTextStylePreset p in presets)
          <String, Object?>{
            'id': p.id,
            'name': p.name,
            'style': p.style.toJson(),
          },
      ],
      'active': ?activeId,
      if (games.isNotEmpty) 'games': games,
    });
  }

  /// 读偏好里的 JSON。坏数据（不是 JSON / 结构不对）当作没有方案；单条坏方案跳过；
  /// 指向不存在方案的「使用中」与游戏绑定丢掉。
  static GalHookTextStylePresetBook decode(String raw) {
    if (raw.isEmpty) return empty;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return empty;
    }
    if (decoded is! Map<String, Object?>) return empty;
    final List<GalHookTextStylePreset> presets = <GalHookTextStylePreset>[];
    final Set<String> ids = <String>{};
    if (decoded['presets'] case final List<Object?> list) {
      for (final Object? e in list) {
        if (e is! Map<String, Object?>) continue;
        final Object? id = e['id'];
        final Object? name = e['name'];
        final Object? style = e['style'];
        if (id is! String || id.isEmpty || name is! String) continue;
        if (style is! Map<String, Object?> || !ids.add(id)) continue;
        presets.add(
          GalHookTextStylePreset(
            id: id,
            name: name,
            style: GalHookTextStyle.fromJson(style),
          ),
        );
      }
    }
    final Object? active = decoded['active'];
    final Map<String, String> games = <String, String>{};
    if (decoded['games'] case final Map<String, Object?> map) {
      for (final MapEntry<String, Object?> e in map.entries) {
        if (e.value case final String id when ids.contains(id)) {
          games[e.key] = id;
        }
      }
    }
    return GalHookTextStylePresetBook(
      presets: List<GalHookTextStylePreset>.unmodifiable(presets),
      activeId: active is String && ids.contains(active) ? active : null,
      games: Map<String, String>.unmodifiable(games),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GalHookTextStylePresetBook &&
      other.activeId == activeId &&
      mapEquals(other.games, games) &&
      other.presets.length == presets.length &&
      <int>[
        for (int i = 0; i < presets.length; i++) i,
      ].every((int i) => other.presets[i] == presets[i]);

  @override
  int get hashCode =>
      Object.hash(activeId, Object.hashAll(presets), games.length);
}

/// 方案服务读写的两样东西：当前样式（那组偏好）与方案簿 JSON。生产实现是
/// [GalHookTextStylePrefsStore]；测试给内存替身。
abstract interface class GalHookTextStyleStore {
  GalHookTextStyle readLive();
  Future<void> writeLive(GalHookTextStyle style);
  String readBook();
  Future<void> writeBook(String encoded);
}

/// [GalHookTextStyleStore] 的偏好实现。
class GalHookTextStylePrefsStore implements GalHookTextStyleStore {
  const GalHookTextStylePrefsStore(this._prefs);

  final PreferencesRepository _prefs;

  @override
  GalHookTextStyle readLive() => GalHookTextStyle.readFrom(_prefs);

  @override
  Future<void> writeLive(GalHookTextStyle style) => style.writeTo(_prefs);

  @override
  String readBook() => _prefs.get(kGalHookTextStylePresetsPref);

  @override
  Future<void> writeBook(String encoded) =>
      _prefs.set(kGalHookTextStylePresetsPref, encoded);
}

/// 方案的全部写操作：读方案簿 → 纯函数算出下一步 → 先落方案簿、再把要换的样式写成
/// 当前样式。每个方法返回当前样式有没有被换掉（true = 调用方要让台词窗重读样式）。
class GalHookTextStylePresetService {
  const GalHookTextStylePresetService(this._store);

  final GalHookTextStyleStore _store;

  GalHookTextStylePresetBook get book =>
      GalHookTextStylePresetBook.decode(_store.readBook());

  Future<bool> _commit(GalHookTextStylePresetStep step) async {
    await _store.writeBook(step.book.encode());
    final GalHookTextStyle? apply = step.apply;
    if (apply == null) return false;
    await _store.writeLive(apply);
    return true;
  }

  /// 把当前样式存成新方案并改用它（见 [GalHookTextStylePresetBook.saveAsNew]）。
  Future<bool> saveAsNew(String name, {String? gameKey}) => _commit(
    book.saveAsNew(name: name, live: _store.readLive(), gameKey: gameKey),
  );

  /// 改用方案 [id]（见 [GalHookTextStylePresetBook.activate]）。
  Future<bool> activate(String id, {String? gameKey}) =>
      _commit(book.activate(id, live: _store.readLive(), gameKey: gameKey));

  /// 不再使用方案（见 [GalHookTextStylePresetBook.release]）。
  Future<bool> release({String? gameKey}) => _commit((
    book: book.release(live: _store.readLive(), gameKey: gameKey),
    apply: null,
  ));

  /// 游戏启动（见 [GalHookTextStylePresetBook.onGameStarted]）。方案簿没变时不写偏好。
  Future<bool> onGameStarted(String? gameKey) async {
    final GalHookTextStylePresetBook before = book;
    if (before.presets.isEmpty) return false;
    final GalHookTextStylePresetStep step = before.onGameStarted(
      gameKey,
      live: _store.readLive(),
    );
    if (step.apply == null && step.book == before) return false;
    return _commit(step);
  }

  Future<void> rename(String id, String name) =>
      _store.writeBook(book.rename(id, name).encode());

  Future<void> delete(String id) => _store.writeBook(book.delete(id).encode());
}

/// 「样式方案」页操作方案用的口（台词窗控制器实现）：读方案册与当前游戏，存 / 启用 / 放下 /
/// 改名 / 删除；方案册或游戏一变就通知。
///
/// 页面只依赖这个窄口、不依赖整个控制器：控制器连着 AppModel，页面直接持它会把页面连进
/// lib/ 的大 import 环（import_cycle_guard_test）。
abstract interface class GalHookTextStylePresetActions implements Listenable {
  /// 方案册（含使用中的方案与各游戏绑的方案）。
  GalHookTextStylePresetBook get stylePresetBook;

  /// 正在跑的游戏的显示名；没有游戏在跑为 null。
  String? get stylePresetGameLabel;

  /// 把当前样式存成新方案（有游戏在跑时绑到这个游戏）。
  Future<void> saveStylePreset(String name);

  /// 改用方案 [id]（有游戏在跑时绑到这个游戏）。
  Future<void> activateStylePreset(String id);

  /// 不使用方案。
  Future<void> releaseStylePreset();

  /// 方案 [id] 改名。
  Future<void> renameStylePreset(String id, String name);

  /// 删除方案 [id]。
  Future<void> deleteStylePreset(String id);
}
