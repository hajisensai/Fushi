/// `fushi_server.yaml` 的 `srs:` 与 `ankiconnect:` 段（docs/specs/2026-11-05-server-srs-design.md §4.1 / §4.5 / §4.8）。
///
/// ```yaml
/// srs:
///   profiles: [<uid>, ...]       # 服务端提供的复习库（空 = 复习关）
///   default_profile: <uid>       # 客户端不点名时用哪份（空 = 第一份）
///   rollover_hour: 4             # profile 设置里没有翻日时刻时的兜底
///   mining_target: auto          # auto | anki | review：互联制卡默认落到哪
///   mining_decks: {<uid>: <deckId>}
///   profile_names: {<uid>: <名字>} # 服务端发布的 profile 名（空 = 用设备报的）
/// ankiconnect:
///   enabled: false
///   bind: 127.0.0.1              # 非回环必须配 key（启动时拒绝裸开到局域网）
///   port: 8765
///   api_key: ""                  # 共用 key：落到默认 profile
///   profile_keys: {<uid>: <key>} # 按 key 选 profile（Yomitan 一门语言一个 key）
///   cors_origins: []
/// ```
library;

import 'package:fushi_server/src/config/server_config.dart'
    show parseBindSetting;
import 'package:fushi_server/src/config/yaml_scalars.dart';
import 'package:fushi_cli/cli_output.dart';

/// 互联制卡默认落到哪：[auto] = 选了复习库且没配 Anki 落地时进复习，否则进 Anki（老的 Anki 落地用户不变）。
enum ServerMiningTarget {
  auto('auto'),
  anki('anki'),
  review('review');

  const ServerMiningTarget(this.wire);

  final String wire;

  static ServerMiningTarget parse(String? raw) {
    for (final ServerMiningTarget t in values) {
      if (t.wire == raw) return t;
    }
    if (raw == null || raw.isEmpty) return auto;
    throw FormatException(
      tr(
        'srs.mining_target 只能是 auto / anki / review，实际 "$raw"',
        'srs.mining_target must be auto / anki / review, got "$raw"',
      ),
    );
  }
}

class ServerSrsConfig {
  const ServerSrsConfig({
    this.profiles = const <String>[],
    this.defaultProfile = '',
    this.rolloverHour = 4,
    this.miningTarget = ServerMiningTarget.auto,
    this.miningDecks = const <String, String>{},
    this.profileNames = const <String, String>{},
  });

  factory ServerSrsConfig.fromYaml(Object? raw) {
    if (raw is! Map) return const ServerSrsConfig();
    final int hour = int.tryParse('${raw['rollover_hour'] ?? ''}') ?? 4;
    if (hour < 0 || hour > 23) {
      throw FormatException(
        tr(
          'srs.rollover_hour 必须在 0–23，实际 $hour',
          'srs.rollover_hour must be 0-23, got $hour',
        ),
      );
    }
    return ServerSrsConfig(
      profiles: _strings(raw['profiles']),
      defaultProfile: _text(raw['default_profile']),
      rolloverHour: hour,
      miningTarget: ServerMiningTarget.parse(_text(raw['mining_target'])),
      miningDecks: _stringMap(raw['mining_decks']),
      profileNames: _stringMap(raw['profile_names']),
    );
  }

  /// 提供的复习库 profile uid（顺序 = WebUI 显示顺序）。空 = 复习关（今天的行为）。
  final List<String> profiles;

  /// 客户端不点名时用的 profile；不在 [profiles] 里（或空）时取第一份，见 [effectiveDefault]。
  final String defaultProfile;
  final int rolloverHour;
  final ServerMiningTarget miningTarget;

  /// 每份 profile 的制卡牌组 id；没有 = 那份的内置默认牌组。
  final Map<String, String> miningDecks;

  /// 管理员给各份 profile 起的名字（键 = profile uid）。服务端发布自己的 profile 说明文件（`profile.json`）与
  /// WebUI / 远程复习的选择列表用它；没有时取别的设备在同步位置里报的名字（server_srs.dart `_resolveName`）。
  /// 只有服务端写过的新代集合（管理员手填目录名开的）没有任何设备报名字，靠这里命名。
  final Map<String, String> profileNames;

  bool get enabled => profiles.isNotEmpty;

  /// 实际的默认 profile；复习关时 null。
  String? get effectiveDefault {
    if (profiles.isEmpty) return null;
    return profiles.contains(defaultProfile) ? defaultProfile : profiles.first;
  }

  ServerSrsConfig copyWith({
    List<String>? profiles,
    String? defaultProfile,
    int? rolloverHour,
    ServerMiningTarget? miningTarget,
    Map<String, String>? miningDecks,
    Map<String, String>? profileNames,
  }) => ServerSrsConfig(
    profiles: profiles ?? this.profiles,
    defaultProfile: defaultProfile ?? this.defaultProfile,
    rolloverHour: rolloverHour ?? this.rolloverHour,
    miningTarget: miningTarget ?? this.miningTarget,
    miningDecks: miningDecks ?? this.miningDecks,
    profileNames: profileNames ?? this.profileNames,
  );

  void writeYaml(StringBuffer b, String Function(String) q) {
    b.writeln('srs:');
    b.writeln('  profiles:${profiles.isEmpty ? ' []' : ''}');
    for (final String uid in profiles) {
      b.writeln('    - ${q(uid)}');
    }
    b.writeln('  default_profile: ${q(defaultProfile)}');
    b.writeln('  rollover_hour: $rolloverHour');
    b.writeln('  mining_target: ${q(miningTarget.wire)}');
    _writeMap(b, 'mining_decks', miningDecks, q);
    _writeMap(b, 'profile_names', profileNames, q);
  }
}

class ServerAnkiConnectConfig {
  const ServerAnkiConnectConfig({
    this.enabled = false,
    this.bind = '127.0.0.1',
    this.port = 8765,
    this.apiKey = '',
    this.profileKeys = const <String, String>{},
    this.corsOrigins = const <String>[],
  });

  factory ServerAnkiConnectConfig.fromYaml(Object? raw) {
    if (raw is! Map) return const ServerAnkiConnectConfig();
    final int port = int.tryParse('${raw['port'] ?? ''}') ?? 8765;
    if (port <= 0 || port > 65535) {
      throw FormatException(
        tr('ankiconnect.port 不合法：$port', 'Invalid ankiconnect.port: $port'),
      );
    }
    return ServerAnkiConnectConfig(
      enabled: yamlBool(raw['enabled'], 'ankiconnect.enabled') ?? false,
      bind: _text(raw['bind']).isEmpty ? '127.0.0.1' : _text(raw['bind']),
      port: port,
      apiKey: _text(raw['api_key']),
      profileKeys: _stringMap(raw['profile_keys']),
      corsOrigins: _strings(raw['cors_origins']),
    );
  }

  /// 默认关（所有者 2026-11-06）。
  final bool enabled;

  /// 默认只听本机；非回环地址必须配了生效的 key 才起（[startProblem]）。
  final String bind;
  final int port;

  /// 共用 key：带它的请求落到默认 profile。只要有一个生效的 key（[hasAnyKey]），本机请求也必须带 key。
  final String apiKey;

  /// profile uid → 它专用的 key（AnkiConnect 没有 profile 字段，按 key 选）。停止提供的 profile 的 key 会留在这里
  /// （重新提供时接着用；同一个 key 又设给别处时删掉），但不生效；取生效的用 [servedProfileKeys]。
  final Map<String, String> profileKeys;

  /// 额外允许的浏览器来源；空 = 引擎默认清单。
  final List<String> corsOrigins;

  /// 提供中的 profile（[served] = `srs.profiles`）的专用 key。
  Map<String, String> servedProfileKeys(List<String> served) =>
      <String, String>{
        for (final MapEntry<String, String> e in profileKeys.entries)
          if (e.value.isNotEmpty && served.contains(e.key)) e.key: e.value,
      };

  /// 有没有生效的 key。「本机请求要不要带 key」与「能不能监听非本机地址」都只看它：两处判据不同就会对外裸开。
  bool hasAnyKey(List<String> served) =>
      apiKey.isNotEmpty || servedProfileKeys(served).isNotEmpty;

  /// 与互联监听同一份判据（[parseBindSetting]）：`::1`、`127.0.0.2` 等回环字面量也算。
  static bool isLoopback(String bind) =>
      parseBindSetting(bind).scope.isLoopbackOnly;

  /// 不能起监听的原因（null = 可以起）：非回环却没有生效的 key / key 重复。
  String? startProblem(List<String> served) {
    if (!isLoopback(bind) && !hasAnyKey(served)) {
      return tr(
        'ankiconnect.bind=$bind 不是本机地址，必须先设 api_key，或给提供中的配置文件设 profile_keys，'
            '否则局域网里谁都能往复习库里加卡',
        'ankiconnect.bind=$bind is not a local address; set api_key, or profile_keys for a served profile, first, '
            'otherwise anyone on the LAN can add cards to the review library',
      );
    }
    final List<String> keys = <String>[
      if (apiKey.isNotEmpty) apiKey,
      ...servedProfileKeys(served).values,
    ];
    if (keys.toSet().length != keys.length) {
      return tr(
        'ankiconnect 的 api_key / profile_keys 有重复的 key，没法分出是哪份 profile',
        'ankiconnect api_key / profile_keys contain duplicate keys, so the profile cannot be told apart',
      );
    }
    return null;
  }

  ServerAnkiConnectConfig copyWith({
    bool? enabled,
    String? bind,
    int? port,
    String? apiKey,
    Map<String, String>? profileKeys,
    List<String>? corsOrigins,
  }) => ServerAnkiConnectConfig(
    enabled: enabled ?? this.enabled,
    bind: bind ?? this.bind,
    port: port ?? this.port,
    apiKey: apiKey ?? this.apiKey,
    profileKeys: profileKeys ?? this.profileKeys,
    corsOrigins: corsOrigins ?? this.corsOrigins,
  );

  void writeYaml(StringBuffer b, String Function(String) q) {
    b.writeln('ankiconnect:');
    b.writeln('  enabled: $enabled');
    b.writeln('  bind: ${q(bind)}');
    b.writeln('  port: $port');
    b.writeln('  api_key: ${q(apiKey)}');
    _writeMap(b, 'profile_keys', profileKeys, q);
    b.writeln('  cors_origins:${corsOrigins.isEmpty ? ' []' : ''}');
    for (final String o in corsOrigins) {
      b.writeln('    - ${q(o)}');
    }
  }
}

String _text(Object? v) => v == null ? '' : '$v'.trim();

List<String> _strings(Object? v) => <String>[
  if (v is List)
    for (final Object? e in v)
      if (e != null && '$e'.trim().isNotEmpty) '$e'.trim(),
];

Map<String, String> _stringMap(Object? v) => <String, String>{
  if (v is Map)
    for (final MapEntry<dynamic, dynamic> e in v.entries)
      if (e.key != null && e.value != null)
        '${e.key}'.trim(): '${e.value}'.trim(),
};

void _writeMap(
  StringBuffer b,
  String key,
  Map<String, String> m,
  String Function(String) q,
) {
  b.writeln('  $key:${m.isEmpty ? ' {}' : ''}');
  for (final MapEntry<String, String> e in m.entries) {
    b.writeln('    ${q(e.key)}: ${q(e.value)}');
  }
}
