/// WebUI「单词发音」卡片与 `ctl word-audio` 的读写面：来源的顺序、开关与在线来源的地址。
///
/// 存储与 app「管理音频来源」同一份：在线来源与顺序在偏好 `audio_source_configs`，本地音频库
/// 的开关在它的登记（`local_audio_dbs`）里。本地库只能由 Fushi 客户端推上来，这里不增删，
/// 只排序和开关。
///
/// 规则：整个请求先全部校验再落库，任何一条非法 → [FormatException]（admin API 回 400），一个
/// 字节都不写；在线来源不许指向本机 / 局域网（[isUsableServerAudioUrl]）；服务端用不上的条目
/// （app 写的互联源）原样留在最前面，不显示也不丢。
library;

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/fushi_core.dart' show LocalAudioReferenceKeys;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/models/audio_source_config.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';
import 'package:fushi_server/src/word_audio_host.dart';
import 'package:path/path.dart' as p;

/// 在线来源最多几条：查一次「选择音频源」菜单每条都要出网一次。
const int kServerWordAudioMaxOnlineSources = 20;

const String _kLocal = 'local';
const String _kOnline = 'online';

/// GET 的 JSON 形状：`{sources: [{id, kind, name, enabled, url?, usable}]}`，顺序即优先级。
/// `usable: false` = 开着也不会用（地址指向本机 / 局域网，或不是合法模板）。
Map<String, Object?> wordAudioSettingsToJson(ServerWordAudio audio) {
  final List<AudioSourceConfig> sources = _editable(audio.sources);
  final List<String> ids = _idsOf(sources);
  return <String, Object?>{
    'sources': <Object?>[
      for (int i = 0; i < sources.length; i++)
        switch (sources[i]) {
          final AudioSourceConfig s when s.kind == AudioSourceKind.localAudio =>
            <String, Object?>{
              'id': ids[i],
              'kind': _kLocal,
              'name': s.label ?? '',
              'enabled': s.enabled,
              'usable': true,
            },
          final AudioSourceConfig s => <String, Object?>{
            'id': ids[i],
            'kind': _kOnline,
            'name': s.label ?? '',
            'enabled': s.enabled,
            'url': s.url ?? '',
            'usable': isUsableServerAudioUrl(s.url ?? ''),
          },
        },
    ],
  };
}

/// 一次保存：[sources] 是整份新清单（含服务端用不上、原样保留的条目），[localEnabled] 是要改
/// 的本地库开关（库文件路径 → 开关）。
class WordAudioSettingsUpdate {
  const WordAudioSettingsUpdate({
    required this.sources,
    required this.localEnabled,
  });

  final List<AudioSourceConfig> sources;
  final Map<String, bool> localEnabled;

  Future<void> apply(PrefStore prefs, LocalAudioLibraryStore libraries) async {
    await prefs.setPref(LocalAudioReferenceKeys.sources, <Map<String, dynamic>>[
      for (final AudioSourceConfig s in sources) s.toJson(),
    ]);
    await libraries.setEnabled(localEnabled);
  }
}

/// 解析 PUT 请求体 `{"sources": [{kind: "online", name?, url, enabled?} | {kind: "local", id,
/// enabled?}]}`：整表替换，顺序即优先级。没列出来的本地库保持原样、排到最后。
WordAudioSettingsUpdate parseWordAudioSettingsUpdate(
  ServerWordAudio audio,
  Map<String, dynamic> body,
) {
  final Object? raw = body['sources'];
  if (raw is! List) throw const FormatException('sources must be an array');
  final List<AudioSourceConfig> current = audio.sources;
  final List<AudioSourceConfig> editable = _editable(current);
  final List<String> ids = _idsOf(editable);
  final Map<String, AudioSourceConfig> localById = <String, AudioSourceConfig>{
    for (int i = 0; i < editable.length; i++)
      if (editable[i].kind == AudioSourceKind.localAudio) ids[i]: editable[i],
  };
  final List<AudioSourceConfig> next = <AudioSourceConfig>[];
  final Set<String> seen = <String>{};
  int online = 0;
  for (int i = 0; i < raw.length; i++) {
    final Object? item = raw[i];
    if (item is! Map) throw FormatException('sources[$i] must be an object');
    final Object? enabled = item['enabled'];
    if (enabled != null && enabled is! bool) {
      throw FormatException('sources[$i].enabled must be a boolean');
    }
    switch (item['kind']) {
      case _kLocal:
        final String id = item['id']?.toString() ?? '';
        final AudioSourceConfig? library = localById[id];
        if (library == null) {
          throw FormatException(
            tr(
              '第 ${i + 1} 项：没有这个本地音频库，它可能刚被删掉，请刷新',
              'Item ${i + 1}: no such local audio library. It may have just been deleted; refresh the page',
            ),
          );
        }
        if (!seen.add(id)) {
          throw FormatException('sources[$i]: duplicate id "$id"');
        }
        next.add(library.copyWith(enabled: enabled as bool?));
      case _kOnline:
        final Object? name = item['name'];
        if (name != null && name is! String) {
          throw FormatException('sources[$i].name must be a string');
        }
        final Object? rawUrl = item['url'];
        final String url = normalizeUrlInput(rawUrl is String ? rawUrl : '');
        if (!isValidRemoteAudioUrl(url)) {
          throw FormatException(
            tr(
              '第 ${i + 1} 项：地址必须是 http(s) 链接，且含 {term} 或 {reading}',
              'Item ${i + 1}: the address must be an http(s) link containing {term} or {reading}',
            ),
          );
        }
        if (!isUsableServerAudioUrl(url)) {
          throw FormatException(
            tr(
              '第 ${i + 1} 项：服务端只连公网上的发音来源，不能填本机或局域网地址',
              'Item ${i + 1}: the server only connects to audio sources on the public internet; local and LAN addresses are not allowed',
            ),
          );
        }
        if (!seen.add('url:$url')) {
          throw FormatException(
            tr(
              '第 ${i + 1} 项：同一个地址填了两次',
              'Item ${i + 1}: this address is already in the list',
            ),
          );
        }
        if (++online > kServerWordAudioMaxOnlineSources) {
          throw FormatException(
            tr(
              '在线来源最多 $kServerWordAudioMaxOnlineSources 条',
              'At most $kServerWordAudioMaxOnlineSources online sources',
            ),
          );
        }
        final String label = (name as String? ?? '').trim();
        next.add(
          AudioSourceConfig.remoteAudio(
            url: url,
            label: label.isEmpty ? null : label,
            enabled: enabled as bool? ?? true,
          ),
        );
      default:
        throw FormatException('sources[$i].kind must be "local" or "online"');
    }
  }
  final Set<String> listed = <String>{
    for (final AudioSourceConfig s in next)
      if (s.kind == AudioSourceKind.localAudio) s.path!,
  };
  return WordAudioSettingsUpdate(
    sources: <AudioSourceConfig>[
      for (final AudioSourceConfig s in current)
        if (s.kind == AudioSourceKind.fushiRemote) s,
      ...next,
      for (final AudioSourceConfig s in current)
        if (s.kind == AudioSourceKind.localAudio && !listed.contains(s.path)) s,
    ],
    localEnabled: <String, bool>{
      for (final AudioSourceConfig s in next)
        if (s.kind == AudioSourceKind.localAudio) s.path!: s.enabled,
    },
  );
}

List<AudioSourceConfig> _editable(List<AudioSourceConfig> sources) =>
    <AudioSourceConfig>[
      for (final AudioSourceConfig s in sources)
        if (s.kind != AudioSourceKind.fushiRemote) s,
    ];

/// 本地库 = `local:<库文件名>`（不出整条路径），在线来源 = `online:<地址>`；重复的补 `#2`。
List<String> _idsOf(List<AudioSourceConfig> sources) {
  final Map<String, int> seen = <String, int>{};
  return <String>[
    for (final AudioSourceConfig s in sources)
      () {
        final String base = s.kind == AudioSourceKind.localAudio
            ? '$_kLocal:${p.basename(s.path ?? '')}'
            : '$_kOnline:${s.url ?? ''}';
        final int n = seen.update(base, (int v) => v + 1, ifAbsent: () => 1);
        return n == 1 ? base : '$base#$n';
      }(),
  ];
}
