import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show SourceLibraryKind;
import 'package:fushi_server/src/config/server_config.dart';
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
