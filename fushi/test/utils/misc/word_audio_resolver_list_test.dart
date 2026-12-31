import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart'
    show RemoteLookupUnreachableError;
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';

/// 「选择音频源」菜单的数据源 [WordAudioResolver.listConfigured]：每个启用源各自
/// 解析、按配置顺序拼接、远端列表型源展开成带名变体，首项与 resolveConfigured
/// （单击 ♪ 播的默认源）一致。
void main() {
  tearDown(() {
    WordAudioSourceResolver.debugResetRemoteFailureCooldown();
    WordAudioSourceResolver.debugSetNowProvider(null);
  });

  test(
    'lists every enabled source in config order, expanding list sources',
    () async {
      final WordAudioResolver resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        queryLocalAudioByDbIndex: (_, __, int dbIndex) async => dbIndex == 0
            ? const <String, dynamic>{'file': 'a', 'source': 'nhk'}
            : null,
        extractLocalAudio: (_, __, {int dbIndex = 0}) async =>
            '/tmp/local$dbIndex.mp3',
        queryRemoteAudio: (_, __) async => 'https://peer.test/a.mp3',
        // 生产里两者都是同一端点的投影；测试替身分别注入、内容一致。
        fetchAudioSourceList: (String url) async => <String>[
          'https://forvo.test/1.mp3',
          'https://forvo.test/2.mp3',
        ],
        fetchAudioSourceEntries: (String url) async => <AudioSourceListEntry>[
          (name: 'Forvo (alice)', url: 'https://forvo.test/1.mp3'),
          (name: 'Forvo (bob)', url: 'https://forvo.test/2.mp3'),
        ],
      );
      final List<AudioSourceConfig> sources = <AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(
          url: 'https://list.test/?term={term}',
          label: 'Forvo',
        ),
        AudioSourceConfig.localAudio(
          label: 'Local',
          path: '/db',
          enabled: true,
        ),
        AudioSourceConfig.localAudio(
          label: 'Empty',
          path: '/db2',
          enabled: true,
        ),
        AudioSourceConfig.fushiRemote(enabled: true),
        AudioSourceConfig.remoteAudio(
          url: 'https://off.test/?term={term}',
          enabled: false,
        ),
      ];

      final List<WordAudioCandidate> list = await resolver.listConfigured(
        expression: '猫',
        reading: 'ねこ',
        sources: sources,
      );
      final String? first = await resolver.resolveConfigured(
        expression: '猫',
        reading: 'ねこ',
        sources: sources,
      );

      expect(list.map((WordAudioCandidate c) => c.ref).toList(), <String>[
        'https://forvo.test/1.mp3',
        'https://forvo.test/2.mp3',
        '/tmp/local0.mp3',
        'https://peer.test/a.mp3',
      ]);
      expect(list.map((WordAudioCandidate c) => c.variant).take(2), <String>[
        'Forvo (alice)',
        'Forvo (bob)',
      ]);
      expect(list.map((WordAudioCandidate c) => c.sourceIndex).toList(), <int>[
        0,
        0,
        1,
        3,
      ]);
      expect(first, list.first.ref, reason: '菜单首项必须就是单击 ♪ 播的默认源');
    },
  );

  test('resolveChoice 只重新解析选中的源，同名变体按次序分得开，给不出就是 null', () async {
    int token = 0;
    final List<String> fetched = <String>[];
    List<String> names = <String>['forvo', 'nhk', 'forvo'];
    final WordAudioResolver resolver = WordAudioResolver(
      queryLocalAudio: (_, __) async => null,
      extractLocalAudio: (_, __, {int dbIndex = 0}) async => null,
      fetchAudioSourceEntries: (String url) async {
        fetched.add(url);
        token++;
        return <AudioSourceListEntry>[
          for (int i = 0; i < names.length; i++)
            (name: names[i], url: 'https://a.test/$i?t=$token'),
        ];
      },
    );
    final List<AudioSourceConfig> sources = <AudioSourceConfig>[
      AudioSourceConfig.remoteAudio(url: 'https://one.test/{term}'),
      AudioSourceConfig.remoteAudio(url: 'https://two.test/{term}'),
    ];
    final List<WordAudioCandidate> listed = await resolver.listConfiguredSource(
      expression: 'cat',
      reading: '',
      sources: sources,
      sourceIndex: 1,
    );
    expect(listed.map((WordAudioCandidate c) => c.variantIndex), <int>[
      0,
      0,
      1,
    ]);
    fetched.clear();

    Future<WordAudioCandidate?> resolve() => resolver.resolveChoice(
      expression: 'cat',
      reading: '',
      sources: sources,
      choice: listed.last.choiceRef,
    );
    expect((await resolve())?.ref, 'https://a.test/2?t=2');
    expect(fetched, hasLength(1));
    expect(fetched.single, startsWith('https://two.test/'));

    names = <String>['forvo', 'nhk'];
    expect(await resolve(), isNull);
  });

  test('listConfiguredSource resolves only the requested source', () async {
    int remoteCalls = 0;
    final List<int> localDbIndexes = <int>[];
    final WordAudioResolver resolver = WordAudioResolver(
      queryLocalAudio: (_, __) async => null,
      queryLocalAudioByDbIndex: (_, __, int dbIndex) async {
        localDbIndexes.add(dbIndex);
        return <String, dynamic>{'file': 'a$dbIndex', 'source': 'nhk'};
      },
      extractLocalAudio: (_, __, {int dbIndex = 0}) async =>
          '/tmp/local$dbIndex.mp3',
      queryRemoteAudio: (_, __) async {
        remoteCalls++;
        return 'https://peer.test/a.mp3?token=$remoteCalls';
      },
      fetchAudioSourceList: (String url) async =>
          throw StateError('the template source must not be fetched'),
    );
    final List<AudioSourceConfig> sources = <AudioSourceConfig>[
      AudioSourceConfig.remoteAudio(url: 'https://list.test/?term={term}'),
      AudioSourceConfig.localAudio(label: 'A', path: '/a', enabled: true),
      AudioSourceConfig.localAudio(label: 'Off', path: '/b', enabled: false),
      AudioSourceConfig.fushiRemote(enabled: true),
      AudioSourceConfig.localAudio(label: 'C', path: '/c', enabled: true),
    ];

    final List<WordAudioCandidate> remote = await resolver.listConfiguredSource(
      expression: '猫',
      reading: 'ねこ',
      sources: sources,
      sourceIndex: 3,
    );
    expect(remote.single.ref, 'https://peer.test/a.mp3?token=1');
    expect(remote.single.sourceIndex, 3);
    expect(localDbIndexes, isEmpty, reason: '只刷新互联源，不去读本地库');

    final List<WordAudioCandidate> local = await resolver.listConfiguredSource(
      expression: '猫',
      reading: 'ねこ',
      sources: sources,
      sourceIndex: 4,
    );
    // dbIndex 与 listConfigured 同口径：之前启用的本地库个数（停用的那个不算）。
    expect(localDbIndexes, <int>[1]);
    expect(local.single.sourceIndex, 4);

    for (final int i in <int>[2, -1, 9]) {
      expect(
        await resolver.listConfiguredSource(
          expression: '猫',
          reading: 'ねこ',
          sources: sources,
          sourceIndex: i,
        ),
        isEmpty,
        reason: '停用 / 越界的下标没有候选',
      );
    }
  });

  test(
    'an unreachable source is skipped and cooled down, others still listed',
    () async {
      int remoteCalls = 0;
      final WordAudioResolver resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        extractLocalAudio: (_, __, {int dbIndex = 0}) async => null,
        queryRemoteAudio: (_, __) async {
          remoteCalls++;
          throw RemoteLookupUnreachableError('down');
        },
        fetchAudioSourceList: (String url) async => <String>[
          'https://plain.test/x.mp3',
        ],
      );
      final List<AudioSourceConfig> sources = <AudioSourceConfig>[
        AudioSourceConfig.fushiRemote(enabled: true),
        AudioSourceConfig.remoteAudio(url: 'https://plain.test/?t={term}'),
      ];

      final List<WordAudioCandidate> list = await resolver.listConfigured(
        expression: '猫',
        reading: 'ねこ',
        sources: sources,
      );
      expect(list.map((WordAudioCandidate c) => c.ref), <String>[
        'https://plain.test/x.mp3',
      ]);
      // 只注入 URL 列表 fetcher 时变体名为空（与默认播放同一端点）。
      expect(list.single.variant, '');

      await resolver.listConfigured(
        expression: '猫',
        reading: 'ねこ',
        sources: sources,
      );
      expect(remoteCalls, 1, reason: '不可达的互联源进入冷却，第二次列表不再请求');
    },
  );

  test('a local db lists every sub-source hit as its own menu item', () async {
    final WordAudioResolver resolver = WordAudioResolver(
      queryLocalAudio: (_, __) async => null,
      queryLocalAudioByDbIndex: (_, __, int dbIndex) async =>
          const <String, dynamic>{'file': 'u1/neko.mp3', 'source': 'forvo'},
      queryLocalAudioListByDbIndex: (_, __, int dbIndex) async =>
          <Map<String, dynamic>>[
            <String, dynamic>{'file': 'u1/neko.mp3', 'source': 'forvo'},
            <String, dynamic>{'file': 'u2/neko.mp3', 'source': 'forvo'},
            <String, dynamic>{'file': 'neko.mp3', 'source': 'nhk16'},
            <String, dynamic>{'file': 'gone.mp3', 'source': 'jpod'},
          ],
      extractLocalAudio:
          (String file, String source, {int dbIndex = 0}) async =>
              file == 'gone.mp3' ? null : '/cache/$source-${file.hashCode}.mp3',
    );
    final List<AudioSourceConfig> sources = <AudioSourceConfig>[
      AudioSourceConfig.localAudio(
        label: 'android.db',
        path: '/db',
        enabled: true,
      ),
    ];

    final List<WordAudioCandidate> list = await resolver.listConfigured(
      expression: '猫',
      reading: 'ねこ',
      sources: sources,
    );
    final String? first = await resolver.resolveConfigured(
      expression: '猫',
      reading: 'ねこ',
      sources: sources,
    );

    // 提取失败的一条（gone.mp3）不进菜单；同子来源多条带目录名区分。
    expect(list.map((WordAudioCandidate c) => c.variant).toList(), <String>[
      'forvo · u1',
      'forvo · u2',
      'nhk16',
    ]);
    // 首项与单击 ♪ 播的默认一致。
    expect(list.first.ref, first);
  });
}
