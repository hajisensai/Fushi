import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show SourceLibraryKind;
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/config/server_srs_config.dart';
import 'package:fushi_server/src/config/server_torrent_session_config.dart';
import 'package:test/test.dart';

void main() {
  test('默认值 → toYaml → parse 往返一致', () {
    final ServerConfig a = ServerConfig.defaults(dataDir: '/srv/fushi/data')
        .copyWith(
          adminToken: 'tok',
          qbittorrentUrl: 'http://qb:8080',
          qbittorrentUsername: 'admin',
          qbittorrentPassword: 'p"w\\d',
          libraries: const <LibraryRootConfig>[
            LibraryRootConfig(id: 'anime', path: '/srv/media/anime'),
            LibraryRootConfig(
              id: 'books',
              path: '/srv/media/books',
              kind: SourceLibraryKind.book,
              enabled: false,
            ),
          ],
          adminPort: 9000,
          adminBind: '127.0.0.1',
          ffmpegPath: '/usr/bin/ffmpeg',
          ffprobePath: '/usr/bin/ffprobe',
        );
    final ServerConfig b = ServerConfig.parse(
      a.toYaml(),
      configDir: '/etc/fushi',
    );
    expect(b.dataDir, a.dataDir);
    expect(b.port, a.port);
    expect(b.adminPort, 9000);
    expect(b.adminBind, '127.0.0.1');
    expect(b.adminToken, 'tok');
    expect(b.ffmpegPath, '/usr/bin/ffmpeg');
    expect(b.ffprobePath, '/usr/bin/ffprobe');
    expect(b.qbittorrentUrl, 'http://qb:8080');
    expect(b.qbittorrentPassword, 'p"w\\d');
    expect(b.libraries.map((LibraryRootConfig l) => l.id), <String>[
      'anime',
      'books',
    ]);
    expect(b.libraries[1].kind, SourceLibraryKind.book);
    expect(b.libraries[1].enabled, isFalse);
  });

  test('远程可达三项（公网地址 / P2P / 自建中继）往返一致，默认 P2P 关', () {
    final ServerConfig defaults = ServerConfig.parse(
      'port: 1\n',
      configDir: '/etc/fushi',
    );
    expect(defaults.p2p, isFalse, reason: '开 P2P 会连 iroh 公共中继，必须显式开');
    expect(defaults.publicUrls, isEmpty);
    expect(defaults.p2pRelays, isEmpty);

    final ServerConfig a = ServerConfig.defaults(dataDir: '/srv/d').copyWith(
      publicUrls: <String>[
        'https://home.example:8443',
        'http://[2408::5]:38765',
      ],
      p2p: true,
      p2pRelays: <String>['https://relay.example/'],
    );
    final ServerConfig b = ServerConfig.parse(
      a.toYaml(),
      configDir: '/etc/fushi',
    );
    expect(b.publicUrls, a.publicUrls);
    expect(b.p2p, isTrue);
    expect(b.p2pRelays, a.p2pRelays);
  });

  test('简繁互查 lookup_chinese_script_variants：默认关（与 app 一致），往返一致', () {
    final ServerConfig defaults = ServerConfig.parse(
      'port: 1\n',
      configDir: '/etc/fushi',
    );
    expect(defaults.lookupChineseScriptVariants, isFalse);
    expect(
      ServerConfig.defaults(dataDir: '/srv/d').lookupChineseScriptVariants,
      isFalse,
    );

    final ServerConfig on = ServerConfig.defaults(
      dataDir: '/srv/d',
    ).copyWith(lookupChineseScriptVariants: true);
    expect(on.toYaml(), contains('lookup_chinese_script_variants: true'));
    expect(
      ServerConfig.parse(
        on.toYaml(),
        configDir: '/etc/fushi',
      ).lookupChineseScriptVariants,
      isTrue,
    );
    expect(
      ServerConfig.parse(
        'lookup_chinese_script_variants: true\n',
        configDir: '/etc/fushi',
      ).lookupChineseScriptVariants,
      isTrue,
    );
  });

  test(
    '字幕语言 subtitle_language：新装空串（自动，跟随每个视频的语言），旧配置写着的值照旧，空串往返不变（BUG-5465）',
    () {
      expect(ServerConfig.defaults(dataDir: '/srv/d').subtitleLanguage, '');
      final ServerConfig auto = ServerConfig.parse(
        ServerConfig.defaults(dataDir: '/srv/d').toYaml(),
        configDir: '/etc/fushi',
      );
      expect(auto.subtitleLanguage, '');
      expect(
        ServerConfig.parse(
          'subtitle_language: ja\n',
          configDir: '/etc/fushi',
        ).subtitleLanguage,
        'ja',
        reason: '已有配置文件里写着的是用户的显式选择，不改写',
      );
      final ServerConfig hant = ServerConfig.defaults(
        dataDir: '/srv/d',
      ).copyWith(subtitleLanguage: 'zh-Hant');
      expect(
        ServerConfig.parse(
          hant.toYaml(),
          configDir: '/etc/fushi',
        ).subtitleLanguage,
        'zh-Hant',
      );
      expect(
        hant.copyWith(subtitleLanguage: '').subtitleLanguage,
        '',
        reason: 'WebUI 选「自动」发来空串，要能从显式值改回自动',
      );
    },
  );

  test('服务端 host 把偏好 default_content_language 接给自动挑字幕（BUG-5465）', () {
    final String src = File('lib/src/headless_host.dart').readAsStringSync();
    expect(
      RegExp(
        r'videoDefaultContentLanguage:\s*\(\)\s*=>\s*serverDefaultContentLanguage\(prefs\)',
      ).hasMatch(src),
      isTrue,
    );
    expect(
      src.contains(
        'videoSubtitleExplicitLanguage: () => config.subtitleLanguage',
      ),
      isTrue,
    );
  });

  test('任何文本项里的引号、反斜杠、换行、控制字符：写回再读一字不差（BUG-6859）', () {
    const String nasty = 'a"b\\c\\n \n\t\r\u0000\u001b\u0085\u2028 # : {x} 日本';
    const String url = 'https://t.example.com/"x"/\\y\\"?q=a\\nb';
    final ServerConfig a = ServerConfig.defaults(dataDir: '/srv/d').copyWith(
      deviceName: nasty,
      adminToken: nasty,
      ffmpegPath: r'C:\Program Files\ffmpeg "x"\bin',
      qbittorrentUrl: url,
      qbittorrentPassword: nasty,
      libraries: <LibraryRootConfig>[
        const LibraryRootConfig(id: nasty, path: '/srv/a\nb "c"'),
      ],
      torrentSession: const ServerTorrentSessionConfig(
        trackerSubscriptionUrl: url,
      ),
      ai: const ServerAiConfig(preset: 'custom', apiKey: 'k"\\'),
      ankiConnect: const ServerAnkiConnectConfig(apiKey: 'k"\\'),
    );
    final ServerConfig b = ServerConfig.parse(a.toYaml(), configDir: '/x');
    expect(b.deviceName, nasty);
    expect(b.adminToken, nasty);
    expect(b.ffmpegPath, a.ffmpegPath);
    expect(b.qbittorrentUrl, url);
    expect(b.qbittorrentPassword, nasty);
    expect(b.libraries.single.id, nasty);
    expect(b.libraries.single.path, a.libraries.single.path);
    expect(b.torrentSession.trackerSubscriptionUrl, url);
    expect(b.ai!.apiKey, 'k"\\');
    expect(b.ankiConnect.apiKey, 'k"\\');
    expect(b.toYaml(), a.toYaml());
  });

  group('布尔项（BUG-6859）', () {
    /// yaml 里的位置 → （这一项写成 [value] 的配置文本，读出来的值）。
    final Map<String, (String Function(String), bool Function(ServerConfig))>
    keys = <String, (String Function(String), bool Function(ServerConfig))>{
      'tls': ((String v) => 'tls: $v', (ServerConfig c) => c.tls),
      'lan_requires_pin': (
        (String v) => 'lan_requires_pin: $v',
        (ServerConfig c) => c.lanRequiresPin,
      ),
      'p2p': ((String v) => 'p2p: $v', (ServerConfig c) => c.p2p),
      'scan_prune': (
        (String v) => 'scan_prune: $v',
        (ServerConfig c) => c.scanPrune,
      ),
      'scan_scrape': (
        (String v) => 'scan_scrape: $v',
        (ServerConfig c) => c.scanScrape,
      ),
      'profile_transfer': (
        (String v) => 'profile_transfer: $v',
        (ServerConfig c) => c.profileTransfer,
      ),
      'remote_update': (
        (String v) => 'remote_update: $v',
        (ServerConfig c) => c.remoteUpdate,
      ),
      'leaderboard_link': (
        (String v) => 'leaderboard_link: $v',
        (ServerConfig c) => c.leaderboardLink,
      ),
      'lookup_chinese_script_variants': (
        (String v) => 'lookup_chinese_script_variants: $v',
        (ServerConfig c) => c.lookupChineseScriptVariants,
      ),
      'libraries[0].enabled': (
        (String v) => 'libraries:\n  - path: /a\n    enabled: $v',
        (ServerConfig c) => c.libraries.single.enabled,
      ),
      'torrent.upload_enabled': (
        (String v) => 'torrent:\n  upload_enabled: $v',
        (ServerConfig c) => c.torrentSession.uploadEnabled,
      ),
      'torrent.limit_local_peers': (
        (String v) => 'torrent:\n  limit_local_peers: $v',
        (ServerConfig c) => c.torrentSession.limitLocalPeers,
      ),
      'torrent.tracker_subscription': (
        (String v) => 'torrent:\n  tracker_subscription: $v',
        (ServerConfig c) => c.torrentSession.autoAddTrackerSubscription,
      ),
      'torrent.upload_blocklist': (
        (String v) => 'torrent:\n  upload_blocklist: $v',
        (ServerConfig c) => c.torrentSession.uploadBlocklistEnabled,
      ),
      'backup.documents': (
        (String v) => 'backup:\n  documents: $v',
        (ServerConfig c) => c.backup.includeDocuments,
      ),
      'ankiconnect.enabled': (
        (String v) => 'ankiconnect:\n  enabled: $v',
        (ServerConfig c) => c.ankiConnect.enabled,
      ),
      for (final (String key, bool Function(ServerAiConfig) read)
          in <(String, bool Function(ServerAiConfig))>[
            ('allow_insecure_http', (ServerAiConfig a) => a.allowInsecureHttp),
            ('images', (ServerAiConfig a) => a.images),
            ('web_knowledge', (ServerAiConfig a) => a.webKnowledge),
            ('library_organize', (ServerAiConfig a) => a.libraryOrganize),
            ('agent_for_peers', (ServerAiConfig a) => a.agentForPeers),
          ])
        'ai.$key': (
          (String v) => 'ai:\n  preset: openai\n  $key: $v',
          (ServerConfig c) => read(c.ai!),
        ),
    };

    ServerConfig parse(String text) =>
        ServerConfig.parse('$text\n', configDir: '/x');

    test('写出来的每个布尔项都在上面的表里', () {
      final String yaml = ServerConfig.defaults(dataDir: '/d')
          .copyWith(
            ai: const ServerAiConfig(preset: 'openai'),
            libraries: <LibraryRootConfig>[
              const LibraryRootConfig(id: 'a', path: '/a'),
            ],
          )
          .toYaml();
      expect(
        RegExp(
          r'^ *(\w+): (?:true|false)$',
          multiLine: true,
        ).allMatches(yaml).map((Match m) => m[1]).toSet(),
        keys.keys.map((String k) => k.split('.').last).toSet(),
      );
    });

    test('true / yes / on 与 false / no / off，带引号、大小写都认；空 = 默认', () {
      keys.forEach((
        String key,
        (String Function(String), bool Function(ServerConfig)) k,
      ) {
        final (String Function(String) text, bool Function(ServerConfig) read) =
            k;
        for (final String v in <String>[
          'true', 'True', 'TRUE', '"true"', 'yes', 'on', 'On', "'yes'", //
        ]) {
          expect(read(parse(text(v))), isTrue, reason: '$key: $v');
        }
        for (final String v in <String>[
          'false', 'False', '"false"', 'no', 'No', 'off', 'OFF', '"off"', //
        ]) {
          expect(read(parse(text(v))), isFalse, reason: '$key: $v');
        }
        final bool fallback = read(parse(text('')));
        expect(read(parse(text('""'))), fallback, reason: key);
      });
    });

    test('别的写法报错并点名键，不悄悄取默认', () {
      keys.forEach((
        String key,
        (String Function(String), bool Function(ServerConfig)) k,
      ) {
        for (final String v in <String>['maybe', '1', '[]']) {
          expect(
            () => parse(k.$1(v)),
            throwsA(
              isA<FormatException>().having(
                (FormatException e) => e.message,
                'message',
                contains(key),
              ),
            ),
            reason: '$key: $v',
          );
        }
      });
    });
  });

  test('缺项取默认，相对 data_dir 按配置目录解析', () {
    final ServerConfig c = ServerConfig.parse(
      'port: 1234\n',
      configDir: '/etc/fushi',
    );
    expect(c.port, 1234);
    expect(c.adminPort, ServerConfig.defaultAdminPort);
    expect(c.tls, isTrue);
    expect(c.lanRequiresPin, isTrue);
    expect(c.dataDir.replaceAll('\\', '/'), endsWith('/etc/fushi/data'));
  });

  test('界面语言 language：新装英文、旧配置没写保持中文，往返一致，大小写不敏感，非法值报错', () {
    expect(
      ServerConfig.defaults(dataDir: '/srv/d').language,
      ServerConfig.languageEnglish,
    );
    expect(
      ServerConfig.parse('port: 1\n', configDir: '/etc/fushi').language,
      ServerConfig.languageChinese,
      reason: '加 language 之前装的服务端一直是中文界面',
    );
    expect(
      ServerConfig.parse(
        ServerConfig.defaults(dataDir: '/srv/d').toYaml(),
        configDir: '/etc/fushi',
      ).language,
      ServerConfig.languageEnglish,
      reason: 'init 写出的配置显式带 language: en',
    );
    final ServerConfig zh = ServerConfig.defaults(
      dataDir: '/srv/d',
    ).copyWith(language: ServerConfig.languageChinese);
    expect(
      zh.toYaml(),
      contains(RegExp(r'^language: "?zh"?$', multiLine: true)),
    );
    expect(
      ServerConfig.parse(zh.toYaml(), configDir: '/etc/fushi').language,
      ServerConfig.languageChinese,
    );
    expect(
      ServerConfig.parse('language: " ZH "\n', configDir: '/e').language,
      ServerConfig.languageChinese,
    );
    expect(ServerConfig.parseLanguage(null), isNull);
    expect(ServerConfig.parseLanguage(''), isNull);
    expect(
      () => ServerConfig.parse('language: fr\n', configDir: '/e'),
      throwsFormatException,
    );
  });
}
