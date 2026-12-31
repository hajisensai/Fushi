/// 服务端把卡转发到用户自己电脑上的 Anki（拍板台 rUFQdVw_zN）：连那台电脑的 AnkiConnect 插件写卡。
///
/// 渲染、查重、传媒体、加卡全部是 `fushi_anki` 里与 app 共用的那一份 [AnkiConnectRepository]，这里只有
/// 设置（服务端偏好表）与连接的装配。它是「Anki 落地」的另一种去处，由 [ServerAnkiLanding] 在同步客户端与它
/// 之间选，互联制卡与待发队列因此走同一条路。
library;

import 'dart:convert';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/anki_sync/server_external_anki_prefs.dart';
import 'package:fushi_server/src/credential_http_proxy.dart';
import 'package:fushi_server/src/server_prefs.dart';

/// 外部 AnkiConnect 的地址。WebUI / ctl 填的是一个 URL，拆成 AnkiConnect 客户端要的三段。
final class ExternalAnkiAddress {
  const ExternalAnkiAddress({
    required this.host,
    required this.port,
    this.useHttps = false,
  });

  /// AnkiConnect 插件默认监听的端口：地址里没写端口时用它。
  static const int defaultPort = 8765;

  final String host;
  final int port;
  final bool useHttps;

  /// 解析用户填的地址；没写协议按 http 算（`192.168.1.5:8765`）。不合规抛 [FormatException]。
  ///
  /// 地址里带账号、路径或参数的一律拒收：AnkiConnect 只认根路径，悄悄丢掉那一段会连到用户没想连的地方。
  static ExternalAnkiAddress parse(String raw) {
    final String text = raw.trim();
    if (text.isEmpty) throw const FormatException('the address is empty');
    final Uri? uri = Uri.tryParse(text.contains('://') ? text : 'http://$text');
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const FormatException(
        'the address must look like http://192.168.1.5:8765',
      );
    }
    if (uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException(
        'the address must be only a scheme, host and port',
      );
    }
    // `Uri` 把协议默认端口（80 / 443）规范化掉，写了与没写分不出来，所以看原文。
    final bool explicitPort = RegExp(r':\d+/?$').hasMatch(text);
    return ExternalAnkiAddress(
      // IPv6 地址拼回 URL 时要带方括号，AnkiConnect 客户端是直接拼的。
      host: uri.host.contains(':') ? '[${uri.host}]' : uri.host,
      port: explicitPort ? uri.port : defaultPort,
      useHttps: uri.scheme == 'https',
    );
  }

  String get url => '${useHttps ? 'https' : 'http'}://$host:$port';
}

/// 换地址时造 AnkiConnect 客户端（测试换成假的）。
typedef ExternalAnkiServiceFactory =
    AnkiConnectService Function(AnkiSettings settings);

class ServerExternalAnki {
  ServerExternalAnki({
    required ServerPrefs prefs,
    ExternalAnkiServiceFactory? service,
  }) : _prefs = prefs,
       _service = service ?? _defaultService;

  /// 开没开。与地址分开存：关掉以后地址与字段设置还在，再打开不用重填。
  static const String enabledKey = kServerExternalAnkiEnabledPref;

  /// 这一份 Anki 的全部设置（地址、密钥、牌组、笔记类型、字段映射、标签），[AnkiSettings] 的 JSON。
  /// 与同步客户端那份（`server_anki_settings`）分开：两边是两个收藏，牌组 / 笔记类型的 id 不通用。
  static const String settingsKey = kServerExternalAnkiSettingsPref;

  final ServerPrefs _prefs;
  final ExternalAnkiServiceFactory _service;
  AnkiConnectRepository? _repository;

  static AnkiConnectService _defaultService(AnkiSettings settings) =>
      AnkiConnectService(
        host: settings.ankiConnectHost,
        port: settings.ankiConnectPort,
        apiKey: settings.ankiConnectApiKey,
        useHttps: settings.ankiConnectUseHttps,
        // 地址是回环也可能是隧道的这一头（VPS 上 `ssh -R` 回家里的电脑），那边读不到本机的文件。
        sharesFilesystem: false,
        // 请求带着密钥：明文与回环目标不经代理。
        findProxy: credentialProxyFor,
      );

  /// 填过地址。
  bool get configured => _raw != null;

  bool get enabled =>
      configured && _prefs.getPref(enabledKey, defaultValue: false) == true;

  String? get _raw {
    final Object? raw = _prefs.getPref(settingsKey, defaultValue: '');
    return raw is String && raw.isNotEmpty ? raw : null;
  }

  AnkiSettings get settings {
    final String? raw = _raw;
    if (raw == null) return const AnkiSettings();
    try {
      return AnkiSettings.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } on FormatException {
      return const AnkiSettings();
    }
  }

  Future<void> saveSettings(AnkiSettings next) =>
      _prefs.setPref(settingsKey, jsonEncode(next.toJson()));

  ExternalAnkiAddress? get address {
    if (!configured) return null;
    final AnkiSettings s = settings;
    return ExternalAnkiAddress(
      host: s.ankiConnectHost,
      port: s.ankiConnectPort,
      useHttps: s.ankiConnectUseHttps,
    );
  }

  bool get apiKeySet => configured && settings.ankiConnectApiKey.isNotEmpty;

  /// 与 [AnkiConnectRepository] 同一份设置：它读写的就是 [settingsKey] 这一格。
  AnkiConnectRepository get repository => _repository ??= AnkiConnectRepository(
    service: _service(settings),
    settingsStore: _ExternalAnkiSettingsStore(this),
  );

  /// 改地址 / 密钥 / 开关，没给的不动。
  ///
  /// [apiKey] 空串 = 清掉。换了主机而没有同时给密钥时，旧密钥一并清掉：不把给那台电脑的密钥发给另一台。
  Future<void> configure({
    ExternalAnkiAddress? address,
    String? apiKey,
    bool? enabled,
  }) async {
    if (address == null && !configured) {
      if (enabled == true || (apiKey != null && apiKey.isNotEmpty)) {
        throw const FormatException('set the Anki address first');
      }
      return;
    }
    if (address != null || apiKey != null) {
      final AnkiSettings current = settings;
      final bool sameHost =
          configured &&
          (address == null ||
              address.host.toLowerCase() ==
                  current.ankiConnectHost.toLowerCase());
      await saveSettings(
        current.copyWith(
          ankiConnectHost: address?.host,
          ankiConnectPort: address?.port,
          ankiConnectUseHttps: address?.useHttps,
          ankiConnectApiKey: apiKey ?? (sameHost ? null : ''),
        ),
      );
      _repository = null;
    }
    if (enabled != null) await _prefs.setPref(enabledKey, enabled);
  }

  /// 从那台电脑拉牌组与笔记类型。连不上 / 密钥不对时结果是 error，原设置不动。
  Future<AnkiFetchResult> refresh() => repository.fetchConfiguration();

  /// 所选笔记类型有映射、牌组也选好了：连得上就落得下。
  bool get miningConfigured {
    if (!enabled) return false;
    final AnkiSettings current = settings;
    final AnkiNoteType? noteType = current.selectedNoteType;
    return noteType != null &&
        noteType.fields.any(
          (String f) => (current.fieldMappings[f] ?? '').trim().isNotEmpty,
        ) &&
        repository.resolveSelectedDeck(current) != null;
  }
}

class _ExternalAnkiSettingsStore implements AnkiSettingsStore {
  const _ExternalAnkiSettingsStore(this._owner);

  final ServerExternalAnki _owner;

  @override
  Future<String?> read() async => _owner._raw;

  @override
  Future<void> write(String json) =>
      _owner._prefs.setPref(kServerExternalAnkiSettingsPref, json);
}
