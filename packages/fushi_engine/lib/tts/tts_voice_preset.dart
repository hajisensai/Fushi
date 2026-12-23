/// 声音预设与其持久化。
///
/// 一份预设 = 引擎 + 该引擎的参数（地址、声音、参考音频……）+ 版本号。可以存多份，
/// 有一份是「当前」。整份清单落一个偏好键（JSON），其中 `secret` 类参数按 base64
/// 存（与 `ai_providers` 同一形态）；该键在 `pref_redaction_policy.dart` 点名为凭据，
/// 不进同步 / 备份 / Profile 分享。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/tts_media_voices.dart';

export 'package:fushi_engine/tts/tts_media_voices.dart';

class TtsVoicePreset {
  const TtsVoicePreset({
    required this.id,
    required this.providerId,
    required this.name,
    this.params = const <String, String>{},
    this.secrets = const <String, String>{},
    this.revision = 0,
    this.group = '',
  });

  final String id;
  final String providerId;
  final String name;

  /// 非凭据参数。
  final Map<String, String> params;

  /// 凭据参数（API key / Bearer）。只进内存与本机偏好。
  final Map<String, String> secrets;

  /// 用户「重新生成」时自增：进缓存键，旧缓存自然失效。
  final int revision;

  /// 用户给的分组名（如作品名）；空串 = 未分组。只影响列表怎么排，不进缓存键。
  final String group;

  String param(String key, {String? fallback}) =>
      secrets[key] ?? params[key] ?? fallback ?? '';

  TtsVoicePreset copyWith({
    String? name,
    Map<String, String>? params,
    Map<String, String>? secrets,
    int? revision,
    String? group,
  }) => TtsVoicePreset(
    id: id,
    providerId: providerId,
    name: name ?? this.name,
    params: params ?? this.params,
    secrets: secrets ?? this.secrets,
    revision: revision ?? this.revision,
    group: group ?? this.group,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'provider': providerId,
    'name': name,
    'params': params,
    'secretsB64': <String, String>{
      for (final MapEntry<String, String> e in secrets.entries)
        if (e.value.isNotEmpty) e.key: base64Encode(utf8.encode(e.value)),
    },
    'revision': revision,
    if (group.isNotEmpty) 'group': group,
  };

  /// 同一份声音、读出来也一样：只有名字 / 分组这类给人看的标签不同。朗读中据此
  /// 判断要不要换声音——改个组不该把正在读的那句打断重来。
  bool speaksLike(TtsVoicePreset other) =>
      _speechIdentity == other._speechIdentity;

  /// 从整份 JSON 里去掉标签，而不是另列一份「影响发声的字段」：以后加的字段漏在
  /// 这里时，结果是多换一次声音，而不是换了却没生效。
  String get _speechIdentity =>
      jsonEncode(copyWith(name: '', group: '').toJson());

  static TtsVoicePreset? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['id'],
        provider = raw['provider'],
        name = raw['name'];
    if (id is! String ||
        id.isEmpty ||
        provider is! String ||
        provider.isEmpty) {
      return null;
    }
    Map<String, String> strings(Object? value) => <String, String>{
      if (value is Map)
        for (final MapEntry<Object?, Object?> e in value.entries)
          if (e.key is String && e.value is String)
            e.key! as String: e.value! as String,
    };
    final Map<String, String> secrets = <String, String>{};
    strings(raw['secretsB64']).forEach((String key, String value) {
      try {
        secrets[key] = utf8.decode(base64Decode(value));
      } on FormatException {
        // 坏值丢弃：等同未填，用户在设置页会看到「未配置」。
      }
    });
    final Object? revision = raw['revision'], group = raw['group'];
    return TtsVoicePreset(
      id: id,
      providerId: provider,
      name: name is String ? name : '',
      params: strings(raw['params']),
      secrets: secrets,
      revision: revision is int ? revision : 0,
      group: group is String ? group.trim() : '',
    );
  }
}

/// 当前默认声音的完整状态：选中的预设 id + 是用户手选还是自动回落（BUG-6323）。
typedef TtsVoiceSelection = ({String? id, bool selected});

/// 预设清单 + 当前预设 + 朗读倍速的读写。偏好键集中在这里。
class TtsPresetStore {
  TtsPresetStore(this._prefs);

  final PrefStore _prefs;

  /// 按偏好仓共用：读写同一份偏好的各个 [TtsPresetStore] 实例（设置页、制作页、
  /// CLI 操作的撤销……）互相听得到。
  static final Expando<StreamController<void>> _changesOf =
      Expando<StreamController<void>>();

  StreamController<void> get _changes =>
      _changesOf[_prefs] ??= StreamController<void>.broadcast();

  /// 清单或默认声音写过了。手里留着清单快照的页面据此重读。
  Stream<void> get changes => _changes.stream;

  static const String presetsKey = 'tts_voice_presets';
  static const String activePresetKey = 'tts_active_preset_id';
  static const String speedKey = 'tts_read_aloud_speed';

  /// 清单是否写过（哪怕写的是空列表）。
  bool get hasStoredPresets {
    final Object? raw = _prefs.getPref(presetsKey, defaultValue: '');
    return raw is String && raw.isNotEmpty;
  }

  List<TtsVoicePreset> loadPresets() {
    final Object? raw = _prefs.getPref(presetsKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) return const <TtsVoicePreset>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return const <TtsVoicePreset>[];
      return <TtsVoicePreset>[
        for (final Object? item in decoded)
          if (TtsVoicePreset.fromJson(item) case final TtsVoicePreset p) p,
      ];
    } on FormatException {
      return const <TtsVoicePreset>[];
    }
  }

  Future<void> savePresets(List<TtsVoicePreset> presets) async {
    await _prefs.setPref(
      presetsKey,
      jsonEncode(<Object?>[for (final TtsVoicePreset p in presets) p.toJson()]),
    );
    _changes.add(null);
  }

  /// 按 id 换掉清单里的几份，其余原样；清单里已经没有的（别处删了）不加回来。编辑
  /// 落盘一律走这里：拿自己手里的整份清单 [savePresets] 会盖掉别处这期间的增删。
  Future<void> updatePresets(Iterable<TtsVoicePreset> edited) async {
    final Map<String, TtsVoicePreset> byId = <String, TtsVoicePreset>{
      for (final TtsVoicePreset p in edited) p.id: p,
    };
    if (byId.isEmpty) return;
    await savePresets(<TtsVoicePreset>[
      for (final TtsVoicePreset p in loadPresets()) byId[p.id] ?? p,
    ]);
  }

  String? get activePresetId {
    final Object? raw = _prefs.getPref(activePresetKey, defaultValue: '');
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  // 旧版本初始化也写入 builtin_edge，不能只凭 activePresetId 判断是否手选。
  static const String _selectedKey = 'tts_selected_preset_id';

  bool get hasSelectedVoice {
    final String? id = activePresetId;
    if (id == null) return false;
    final String? selected = _prefs.prefOrNull<String>(_selectedKey);
    final bool chosen = selected == null
        ? id != 'builtin_edge'
        : selected == id;
    return chosen && activePreset()?.id == id;
  }

  /// 当前默认声音的完整状态（id + 是否手选）。撤销 / 临时切换恢复用它，避免把
  /// 自动回落声音误标成用户手选（BUG-6323）。
  TtsVoiceSelection get activeSelection =>
      (id: activePresetId, selected: hasSelectedVoice);

  /// 恢复先前抓取的 [TtsVoiceSelection]。
  Future<void> restoreActiveSelection(TtsVoiceSelection selection) =>
      setActivePresetId(selection.id, selected: selection.selected);

  /// 初始化、删除后递补等自动切换不视为手选，保留仍然有效的手选记录。
  Future<void> setFallbackPresetId(String? id) async {
    if (activePresetId != id) await setActivePresetId(id, selected: false);
  }

  /// 切换当前默认声音：[selected] 必填，强制调用方明确这是用户手选还是自动回落 / 恢复
  /// （BUG-6323）。
  Future<void> setActivePresetId(String? id, {required bool selected}) async {
    await _prefs.setPref(activePresetKey, id ?? '');
    await _prefs.setPref(_selectedKey, selected ? id ?? '' : '');
    _changes.add(null);
  }

  /// 当前预设；未选或已删时取清单第一份。
  TtsVoicePreset? activePreset() {
    final List<TtsVoicePreset> presets = loadPresets();
    if (presets.isEmpty) return null;
    final String? id = activePresetId;
    for (final TtsVoicePreset p in presets) {
      if (p.id == id) return p;
    }
    return presets.first;
  }

  double get speed {
    final Object? raw = _prefs.getPref(speedKey, defaultValue: 1.0);
    return raw is num && raw > 0 ? raw.toDouble() : 1.0;
  }

  Future<void> setSpeed(double value) => _prefs.setPref(speedKey, value);

  /// 朗读声音按作品记（[TtsMediaVoices]）：本书 / 系列 + 语言 → 预设 id。
  static const String mediaVoicesKey = 'tts_media_voices';

  TtsMediaVoices loadMediaVoices() {
    final Object? raw = _prefs.getPref(mediaVoicesKey, defaultValue: '');
    return raw is String ? TtsMediaVoices.decode(raw) : TtsMediaVoices();
  }

  Future<void> saveMediaVoices(TtsMediaVoices voices) =>
      _prefs.setPref(mediaVoicesKey, voices.isEmpty ? '' : voices.encode());

  /// 删声音预设后调：作品表里指向它的条目一起删（不删也会回落到默认，但留着的
  /// 悬空 id 会让「这本书用了单独的声音」的提示失真）。
  Future<void> forgetMediaVoicePreset(String presetId) async {
    final TtsMediaVoices voices = loadMediaVoices();
    if (voices.forgetPreset(presetId)) await saveMediaVoices(voices);
  }
}
