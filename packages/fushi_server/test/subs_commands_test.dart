/// `fushi_server subs …` 的契约：参数解析 → 引擎调用、`--json` 形状、退出码
/// （64 用法 / 66 缺输入 / 69 缺凭据或 ffmpeg / 1 业务失败）。
///
/// 不连网络：字幕来源全部换成注入的假 provider；视频时长与内嵌参考轨也走注入。
/// 只有最后一组用真 ffmpeg 现做一个带内嵌字幕轨的 mkv 跑通「对齐 → 还原」，本机没有
/// ffmpeg 时整组 skip（原因写在 skip 文案里）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_alignment_backup.dart';
import 'package:fushi_server/src/commands/subs_commands.dart';
import 'package:fushi_cli/cli_output.dart'
    show
        CommandIo,
        kExitFailure,
        kExitNoInput,
        kExitOk,
        kExitUnavailable,
        kExitUsage;
import 'package:fushi_server/src/server_runtime.dart';
import 'package:fushi_server/src/server_subtitle_providers.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _MapPrefs implements PrefStore {
  _MapPrefs([Map<String, Object?>? values])
    : values = values ?? <String, Object?>{};

  final Map<String, Object?> values;

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}

class _FakeCandidate extends VideoSubtitleCandidate {
  _FakeCandidate(String id, {required super.fileName, required super.language})
    : super(
        providerId: 'jimaku',
        remoteId: id,
        providerPriority: 100,
        releaseName: 'Group',
      );
}

/// 只有 id 的假来源（测装配门控：装了哪几家，不搜不下）。
class _IdOnlyProvider implements VideoSubtitleProvider {
  _IdOnlyProvider(this.id);

  @override
  final String id;

  @override
  int get priority => 100;

  @override
  bool get allowsFreeProbeDownload => false;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async => ProviderBatchResult<VideoSubtitleCandidate>.success(
    const <VideoSubtitleCandidate>[],
  );

  @override
  Future<VideoSubtitleDownload> download(VideoSubtitleCandidate candidate) =>
      throw UnimplementedError();

  @override
  void close() {}
}

/// 记录请求、按 remoteId 回字节的假来源（冒用 jimaku 的 id，好过凭据门）。
class _FakeProvider implements VideoSubtitleProvider {
  _FakeProvider(
    this.candidates, {
    this.bytes = const <String, String>{},
    this.failure,
  });

  final List<VideoSubtitleCandidate> candidates;
  final Map<String, String> bytes;
  final ExternalProviderFailure? failure;
  final List<VideoSubtitleSearchRequest> requests =
      <VideoSubtitleSearchRequest>[];
  int downloads = 0;
  bool closed = false;

  @override
  String get id => 'jimaku';

  @override
  int get priority => 100;

  @override
  bool get allowsFreeProbeDownload => true;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    requests.add(request);
    if (failure != null) {
      return ProviderBatchResult<VideoSubtitleCandidate>.failure(failure!);
    }
    return ProviderBatchResult<VideoSubtitleCandidate>.success(candidates);
  }

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async {
    downloads++;
    return VideoSubtitleDownload(
      bytes: Uint8List.fromList(utf8.encode(bytes[candidate.remoteId] ?? '')),
      fileName: candidate.fileName,
      language: candidate.language,
    );
  }

  @override
  void close() => closed = true;
}

ArgResults _parse(List<String> args) {
  final ArgParser parser = ArgParser();
  buildSubsParser(parser);
  return parser.parse(args).command!;
}

/// 一份 SRT：[count] 条，开始时刻按 [starts] 给（秒）。
String _srt(List<double> starts, {double length = 1.5}) {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < starts.length; i++) {
    b
      ..writeln(i + 1)
      ..writeln('${_ts(starts[i])} --> ${_ts(starts[i] + length)}')
      ..writeln('台词 $i')
      ..writeln();
  }
  return b.toString();
}

String _ts(double seconds) {
  final int ms = (seconds * 1000).round();
  final Duration d = Duration(milliseconds: ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))},'
      '${d.inMilliseconds.remainder(1000).toString().padLeft(3, '0')}';
}

/// 不规则间隔的台词开始时刻（对齐算法要能在时间模板上找到唯一相关峰）。
List<double> _irregularStarts(int count, {double from = 10}) {
  final List<double> out = <double>[];
  double t = from;
  for (int i = 0; i < count; i++) {
    out.add(double.parse(t.toStringAsFixed(3)));
    t += 2.0 + (i * 7 % 5) * 0.9 + (i % 3) * 0.37;
  }
  return out;
}

void main() {
  late Directory temp;
  late File config;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('fushi_subs_cli_');
    config = File(p.join(temp.path, 'fushi_server.yaml'));
    expect(await runFushiServerCli(<String>['-c', config.path, 'init']), 0);
  });

  tearDownAll(() async {
    await temp.delete(recursive: true);
  });

  Future<T> withRt<T>(Future<T> Function(ServerRuntime rt) body) async {
    late T value;
    final StringBuffer errors = StringBuffer();
    final int code = await withServerRuntime(
      config,
      false,
      io: CommandIo(err: errors),
      (ServerRuntime rt) async {
        value = await body(rt);
        return kExitOk;
      },
    );
    expect(code, kExitOk, reason: errors.toString());
    return value;
  }

  group('凭据', () {
    test('环境变量优先且视为启用；偏好次之；缺 key 给配置提示', () {
      final _MapPrefs prefs = _MapPrefs(<String, Object?>{
        kSubdlApiKeyPref: 'from-pref',
        kSubdlEnabledPref: false,
        kJimakuApiKeyPref: '',
      });
      final SubsCredentials none = resolveSubsCredentials(
        prefs,
        const <String, String>{},
      );
      expect(none.unavailableReason(kSubsProviderIds[1]), contains('disabled'));
      expect(none.unavailableReason('jimaku'), contains(kJimakuApiKeyEnv));

      final SubsCredentials env =
          resolveSubsCredentials(prefs, const <String, String>{
            kSubdlApiKeyEnv: 'env-key',
            kJimakuApiKeyEnv: 'jk',
            kOpenSubtitlesApiKeyEnv: 'os-key',
          });
      expect(env.subdlApiKey, 'env-key');
      expect(env.unavailableReason('subdl'), isNull);
      expect(env.unavailableReason('jimaku'), isNull);
      expect(env.openSubtitles.effectiveApiKey, 'os-key');
      expect(env.unavailableReason('opensubtitles'), isNull);
    });

    test('OpenSubtitles 偏好 JSON 与 app 同口径解码', () {
      final _MapPrefs prefs = _MapPrefs(<String, Object?>{
        kOpenSubtitlesConfigPref: jsonEncode(<String, Object?>{
          'apiKey': 'k1',
          'enabled': true,
        }),
      });
      expect(
        resolveSubsCredentials(
          prefs,
          const <String, String>{},
        ).openSubtitles.effectiveApiKey,
        'k1',
      );
    });
  });

  group('无人值守的来源装配（下载 / 补字幕）', () {
    List<String> ids(_MapPrefs prefs, Map<String, String> env) {
      final registry = buildServerSubtitleRegistry(
        prefs,
        environment: env,
        providerFactory: (String id, SubsCredentials _) => _IdOnlyProvider(id),
      );
      try {
        return <String>[
          for (final VideoSubtitleProvider p in registry.providers) p.id,
        ];
      } finally {
        registry.close();
      }
    }

    test('有 key 且开着的来源才装（key 可来自偏好或环境变量）', () {
      expect(
        ids(
          _MapPrefs(<String, Object?>{
            kJimakuApiKeyPref: 'jk',
            kOpenSubtitlesConfigPref: jsonEncode(<String, Object?>{
              'apiKey': 'k1',
            }),
          }),
          const <String, String>{kSubdlApiKeyEnv: 'sd'},
        ),
        <String>['opensubtitles', 'subdl', 'jimaku'],
      );
      // SubDL / Jimaku 没有内置密钥：什么都没配就不装。OpenSubtitles 是否在取决于
      // 构建里的内置应用密钥（入库占位为空，发布构建注入）。
      expect(
        ids(_MapPrefs(), const <String, String>{}),
        isNot(contains('subdl')),
      );
      expect(
        ids(_MapPrefs(), const <String, String>{}),
        isNot(contains('jimaku')),
      );
    });

    test('偏好里关掉的来源不装，环境变量只补 key、推翻不了关闭', () {
      final _MapPrefs prefs = _MapPrefs(<String, Object?>{
        kOpenSubtitlesConfigPref: jsonEncode(<String, Object?>{
          'apiKey': 'k1',
          'enabled': false,
        }),
        kSubdlEnabledPref: false,
        kJimakuEnabledPref: false,
      });
      const Map<String, String> env = <String, String>{
        kOpenSubtitlesApiKeyEnv: 'os',
        kSubdlApiKeyEnv: 'sd',
        kJimakuApiKeyEnv: 'jk',
      };
      expect(ids(prefs, env), isEmpty);
      // 命令行口径不变：人在场点名，环境变量仍可临时启用。
      final SubsCredentials cli = resolveSubsCredentials(prefs, env);
      expect(cli.unavailableReason('opensubtitles'), isNull);
      expect(cli.unavailableReason('subdl'), isNull);
      expect(cli.unavailableReason('jimaku'), isNull);
    });

    test('每系列字幕语言记忆与默认内容语言按 app 同名偏好读', () {
      final _MapPrefs prefs = _MapPrefs(<String, Object?>{
        kSeriesSubtitleLanguagesPref: jsonEncode(<String, String>{
          'show name': 'zh',
        }),
        kDefaultContentLanguagePref: 'ja',
      });
      expect(serverSeriesSubtitleLanguage(prefs, 'show name'), 'zh');
      expect(serverSeriesSubtitleLanguage(prefs, 'other'), isNull);
      expect(
        serverSeriesSubtitleLanguage(
          _MapPrefs(<String, Object?>{kSeriesSubtitleLanguagesPref: '{bad'}),
          'x',
        ),
        isNull,
      );
      expect(serverDefaultContentLanguage(prefs), 'ja');
      expect(serverDefaultContentLanguage(_MapPrefs()), isNull);
      expect(serverPreferredSubtitleLanguages(' ja '), <String>['ja']);
      expect(serverPreferredSubtitleLanguages(''), isEmpty);
    });
  });

  group('subs search / download', () {
    late File video;

    setUp(() async {
      video = File(p.join(temp.path, '[Group] Show Name - 03 [1080p].mkv'));
      await video.writeAsBytes(List<int>.filled(256 * 1024, 7));
    });

    test('按文件名解析出标题与集号，合并结果并落搜索缓存', () async {
      final _FakeProvider provider = _FakeProvider(<VideoSubtitleCandidate>[
        _FakeCandidate(
          '11:ep03.ja.srt',
          fileName: 'ep03.ja.srt',
          language: 'ja',
        ),
        _FakeCandidate(
          '11:ep03.en.srt',
          fileName: 'ep03.en.srt',
          language: 'en',
        ),
      ]);
      final StringBuffer out = StringBuffer();
      final int code = await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>[
            'search',
            video.path,
            '-l',
            'ja,EN',
            '--provider',
            'jimaku',
            '--json',
          ]),
          rt: rt,
          io: CommandIo(out: out, err: StringBuffer(), json: true),
          deps: SubsDeps(
            providerFactory: (String id, SubsCredentials c) => provider,
            environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
          ),
        ),
      );
      expect(code, kExitOk);
      final VideoSubtitleSearchRequest request = provider.requests.single;
      expect(request.query, 'Show Name');
      expect(request.episode, 3);
      expect(request.languages, <String>['ja', 'en']);
      expect(request.fingerprint?.fileSize, 256 * 1024);
      expect(request.fingerprint?.openSubtitlesMovieHash, isNotNull);
      expect(provider.closed, isTrue);
      final Map<String, Object?> json =
          jsonDecode(out.toString()) as Map<String, Object?>;
      expect(json['ok'], isTrue);
      final List<Object?> results = json['results'] as List<Object?>;
      expect(results, hasLength(2));
      expect(
        (results.first as Map<String, Object?>)['id'],
        'jimaku:11:ep03.ja.srt',
      );
      expect((results.first as Map<String, Object?>)['language'], 'ja');
      expect(
        await withRt(
          (ServerRuntime rt) async => subsSearchCacheFile(rt).existsSync(),
        ),
        isTrue,
      );
    });

    test('download 按缓存的请求重新定位同一条，写到视频旁', () async {
      final _FakeProvider provider = _FakeProvider(
        <VideoSubtitleCandidate>[
          _FakeCandidate(
            '11:ep03.ja.srt',
            fileName: 'ep03.ja.srt',
            language: 'ja',
          ),
        ],
        bytes: <String, String>{
          '11:ep03.ja.srt': _srt(<double>[1, 5, 9, 1300]),
        },
      );
      final SubsDeps deps = SubsDeps(
        providerFactory: (String id, SubsCredentials c) => provider,
        environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
        probeDurationMs: (String path) async => 24 * 60 * 1000,
      );
      await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>['search', video.path, '--provider', 'jimaku']),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: deps,
        ),
      );
      final StringBuffer out = StringBuffer();
      final int code = await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>[
            'download',
            'jimaku:11:ep03.ja.srt',
            '--to',
            video.path,
            '--json',
          ]),
          rt: rt,
          io: CommandIo(out: out, err: StringBuffer(), json: true),
          deps: deps,
        ),
      );
      expect(code, kExitOk);
      final String expected = p.join(
        temp.path,
        '[Group] Show Name - 03 [1080p].ja.srt',
      );
      final Map<String, Object?> json =
          jsonDecode(out.toString()) as Map<String, Object?>;
      expect(json['output'], expected);
      expect((json['timing'] as Map<String, Object?>)['verdict'], 'ok');
      expect(File(expected).readAsStringSync(), contains('台词 3'));
      expect(provider.downloads, 1);

      // 已存在且没给 --force → 业务失败，不覆盖。
      final int again = await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>[
            'download',
            'jimaku:11:ep03.ja.srt',
            '--to',
            video.path,
          ]),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: deps,
        ),
      );
      expect(again, kExitFailure);
      // 不在上次结果里的 id → 66；缺 --to → 64。
      Future<int> dl(List<String> args) => withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(args),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: deps,
        ),
      );
      expect(
        await dl(<String>['download', 'jimaku:nope', '--to', video.path]),
        kExitNoInput,
      );
      expect(
        await dl(<String>['download', 'jimaku:11:ep03.ja.srt']),
        kExitUsage,
      );
      expect(
        await dl(<String>['download', 'bad-id', '--to', video.path]),
        kExitUsage,
      );
    });

    test('点名的来源没配凭据 → 69，且不造 provider、不发请求', () async {
      bool built = false;
      final StringBuffer out = StringBuffer();
      final int code = await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>[
            'search',
            video.path,
            '--provider',
            'subdl',
            '--json',
          ]),
          rt: rt,
          io: CommandIo(out: out, err: StringBuffer(), json: true),
          deps: SubsDeps(
            providerFactory: (String id, SubsCredentials c) {
              built = true;
              return _FakeProvider(const <VideoSubtitleCandidate>[]);
            },
            environment: const <String, String>{},
          ),
        ),
      );
      expect(code, kExitUnavailable);
      expect(built, isFalse);
      expect(
        (jsonDecode(out.toString()) as Map<String, Object?>)['exitCode'],
        kExitUnavailable,
      );
    });

    test('唯一的来源搜索失败 → 69；没有结果 → 1', () async {
      Future<int> search(_FakeProvider provider) => withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>['search', video.path, '--provider', 'jimaku']),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: SubsDeps(
            providerFactory: (String id, SubsCredentials c) => provider,
            environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
          ),
        ),
      );
      expect(
        await search(
          _FakeProvider(
            const <VideoSubtitleCandidate>[],
            failure: const ExternalProviderFailure(
              providerId: 'jimaku',
              operation: 'search',
              kind: ExternalProviderFailureKind.unavailable,
              message: 'down',
            ),
          ),
        ),
        kExitUnavailable,
      );
      expect(
        await search(_FakeProvider(const <VideoSubtitleCandidate>[])),
        kExitFailure,
      );
    });

    test('经主 CLI：缺参数 64、目标既非文件也非库内 id 66', () async {
      expect(
        await runFushiServerCli(<String>['-c', config.path, 'subs']),
        kExitUsage,
      );
      expect(
        await runFushiServerCli(<String>['-c', config.path, 'subs', 'search']),
        kExitUsage,
      );
      expect(
        await runFushiServerCli(<String>[
          '-c',
          config.path,
          'subs',
          'search',
          'no-such-video-id',
        ]),
        kExitNoInput,
      );
      expect(
        await runFushiServerCli(<String>[
          '-c',
          config.path,
          'subs',
          'search',
          '--provider',
          'nope',
          'x',
        ]),
        64,
      );
    });

    test('库内视频 id 解析到文件', () async {
      await withRt((ServerRuntime rt) async {
        await rt.db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'vid-1',
            title: 'Show Name 03',
            videoPath: rootRegistry.toStored(video.path),
          ),
        );
        return 0;
      });
      final _FakeProvider provider = _FakeProvider(
        const <VideoSubtitleCandidate>[],
      );
      await withRt(
        (ServerRuntime rt) => runSubsCommand(
          // 点名 jimaku：CI 会注入内置 OpenSubtitles key，不点名时 opensubtitles 也算可用，
          // 假工厂对两家返回同一个实例，请求就记了两条。
          _parse(<String>[
            'search',
            'vid-1',
            '--season',
            '2',
            '--provider',
            'jimaku',
          ]),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: SubsDeps(
            providerFactory: (String id, SubsCredentials c) => provider,
            environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
          ),
        ),
      );
      expect(provider.requests.single.query, 'Show Name');
      expect(provider.requests.single.season, 2);
      expect(provider.requests.single.episode, 3);
    });

    test('库内视频 id：作品名末尾的数字按刮削绑定核对（BUG-6452）', () async {
      final File file = File(p.join(temp.path, '[Sub] Babylon 5 - 03.mkv'))
        ..writeAsStringSync('not a real video');
      await withRt((ServerRuntime rt) async {
        await rt.db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'vid-b5',
            title: 'Babylon 5 03',
            videoPath: rootRegistry.toStored(file.path),
          ),
        );
        final int workId = await rt.db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            bookUid: const Value<String?>('vid-b5'),
            mediaType: 'tv',
            title: 'Babylon 5',
            updatedAt: 0,
          ),
        );
        await rt.db.replaceVideoMetadataSeasons(
          workId,
          <VideoMetadataSeasonsCompanion>[
            VideoMetadataSeasonsCompanion.insert(
              workId: workId,
              seasonNumber: 1,
              updatedAt: 0,
            ),
          ],
        );
        final int seasonId = (await rt.db.getVideoMetadataSeasons(
          workId,
        )).single.id;
        await rt.db.replaceVideoMetadataEpisodes(
          seasonId,
          <VideoMetadataEpisodesCompanion>[
            VideoMetadataEpisodesCompanion.insert(
              seasonId: seasonId,
              bookUid: const Value<String?>('vid-b5'),
              episodeNumber: 3,
              updatedAt: 0,
            ),
          ],
        );
        return 0;
      });
      final _FakeProvider provider = _FakeProvider(
        const <VideoSubtitleCandidate>[],
      );
      await withRt(
        (ServerRuntime rt) => runSubsCommand(
          _parse(<String>['search', 'vid-b5', '--provider', 'jimaku']),
          rt: rt,
          io: CommandIo(out: StringBuffer(), err: StringBuffer()),
          deps: SubsDeps(
            providerFactory: (String id, SubsCredentials c) => provider,
            environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
          ),
        ),
      );
      expect(provider.requests.single.query, 'Babylon 5');
      expect(provider.requests.single.season, 1);
      expect(provider.requests.single.episode, 3);
    });

    for (final (String path, int? season) in <(String, int?)>[
      ('Show Name Season 2/[Sub] Show Name - 03.mkv', 2),
      ('Show Name/Season 2/[Sub] Show Name - 03.mkv', 2),
      // 文件名写着的优先。
      ('Show Name Season 2/Show Name S03E03.mkv', 3),
      // 归档目录与没核对过的裸数字不当季号发给字幕源。
      ('2024年第2季/Show Name/[Sub] Show Name - 03.mkv', null),
      ('2024年第2季度/[Sub] Show Name - 03.mkv', null),
      ('Show Name 2/[Sub] Show Name - 03.mkv', null),
    ]) {
      test('季号只写在目录上：$path → $season', () async {
        final File file =
            File(p.joinAll(<String>[temp.path, ...path.split('/')]))
              ..createSync(recursive: true)
              ..writeAsStringSync('not a real video');
        final _FakeProvider provider = _FakeProvider(
          const <VideoSubtitleCandidate>[],
        );
        await withRt(
          (ServerRuntime rt) => runSubsCommand(
            _parse(<String>['search', file.path, '--provider', 'jimaku']),
            rt: rt,
            io: CommandIo(out: StringBuffer(), err: StringBuffer()),
            deps: SubsDeps(
              providerFactory: (String id, SubsCredentials c) => provider,
              environment: const <String, String>{kJimakuApiKeyEnv: 'jk'},
            ),
          ),
        );
        expect(provider.requests.single.query, 'Show Name');
        expect(provider.requests.single.season, season);
        expect(provider.requests.single.episode, 3);
      });
    }
  });

  group('subs check', () {
    late File video;
    setUp(() async {
      video = File(p.join(temp.path, 'check.mkv'))
        ..writeAsStringSync('not a real video');
    });

    Future<(int, Map<String, Object?>)> check(
      String subtitle,
      int? durationMs,
    ) async {
      final File sub = File(p.join(temp.path, 'check.srt'))
        ..writeAsStringSync(subtitle);
      final StringBuffer out = StringBuffer();
      final int code = await subsCheck(
        _parse(<String>['check', video.path, sub.path, '--json']),
        io: CommandIo(out: out, err: StringBuffer(), json: true),
        deps: SubsDeps(probeDurationMs: (String path) async => durationMs),
      );
      return (code, jsonDecode(out.toString()) as Map<String, Object?>);
    }

    test('与视频自洽 → 0；整季合并文件（远超视频）→ 1；读不出时间 → 1', () async {
      final (int ok, Map<String, Object?> okJson) = await check(
        _srt(<double>[5, 600, 1300]),
        24 * 60 * 1000,
      );
      expect(ok, kExitOk);
      expect(okJson['verdict'], 'ok');
      expect(okJson['cueCount'], 3);
      expect(okJson['videoDurationMs'], 24 * 60 * 1000);
      final (int over, Map<String, Object?> overJson) = await check(
        _srt(<double>[5, 5 * 3600]),
        24 * 60 * 1000,
      );
      expect(over, kExitFailure);
      expect(overJson['verdict'], 'overrunsVideo');
      expect((await check('garbage', 24 * 60 * 1000)).$1, kExitFailure);
    });

    test('量不到视频时长 → 69（主判据没跑，不能报通过）', () async {
      final (int code, Map<String, Object?> json) = await check(
        _srt(<double>[5, 600]),
        null,
      );
      expect(code, kExitUnavailable);
      expect(json['videoDurationMs'], isNull);
    });

    test('缺文件 66、缺参数 64', () async {
      final CommandIo io = CommandIo(out: StringBuffer(), err: StringBuffer());
      expect(
        await subsCheck(
          _parse(<String>['check', video.path]),
          io: io,
          deps: const SubsDeps(),
        ),
        kExitUsage,
      );
      expect(
        await subsCheck(
          _parse(<String>['check', video.path, '/no/such.srt']),
          io: io,
          deps: const SubsDeps(),
        ),
        kExitNoInput,
      );
    });
  });

  group('subs sync / restore（注入参考轨，不跑 ffmpeg）', () {
    test('ffmpeg 不可用 → 69；视频没有参考轨 → 1；非对齐产物 restore → 1', () async {
      final File video = File(p.join(temp.path, 'sync.mkv'))
        ..writeAsStringSync('x');
      final File sub = File(p.join(temp.path, 'sync.srt'))
        ..writeAsStringSync(_srt(_irregularStarts(30)));
      await withRt((ServerRuntime rt) async {
        final CommandIo io = CommandIo(
          out: StringBuffer(),
          err: StringBuffer(),
        );
        expect(
          await subsSync(
            _parse(<String>['sync', video.path, sub.path]),
            io: io,
            deps: SubsDeps(
              ffmpegProblem: ({required bool probe}) async => '找不到 ffmpeg',
            ),
          ),
          kExitUnavailable,
        );
        final StringBuffer out = StringBuffer();
        expect(
          await subsSync(
            _parse(<String>['sync', video.path, sub.path, '--json']),
            io: CommandIo(out: out, err: StringBuffer(), json: true),
            deps: SubsDeps(
              ffmpegProblem: ({required bool probe}) async => null,
              loadReferences: (String path) async => const [],
              probeDurationMs: (String path) async => null,
            ),
          ),
          kExitFailure,
        );
        expect(
          (jsonDecode(out.toString()) as Map<String, Object?>)['status'],
          'noReference',
        );
        expect(
          await subsRestore(_parse(<String>['restore', sub.path]), io: io),
          kExitFailure,
        );
        expect(
          await subsSync(
            _parse(<String>['sync', video.path]),
            io: io,
            deps: const SubsDeps(),
          ),
          kExitUsage,
        );
        return 0;
      });
    });
  });

  test(
    'subs sync / restore 的 -o：已存在要 --overwrite / --force，指向字幕本身算原地，指向视频拒绝',
    () async {
      final File video = File(p.join(temp.path, 'o.mkv'))
        ..writeAsStringSync('x');
      final File sub = File(p.join(temp.path, 'o.srt'))
        ..writeAsStringSync('aligned');
      final File mine = File(p.join(temp.path, 'mine.srt'))
        ..writeAsStringSync('mine');
      final StringBuffer err = StringBuffer();
      final CommandIo io = CommandIo(out: StringBuffer(), err: err);
      await withRt((ServerRuntime rt) async {
        Future<int> sync(List<String> args) => subsSync(
          _parse(<String>['sync', video.path, sub.path, ...args]),
          io: io,
          deps: SubsDeps(
            ffmpegProblem: ({required bool probe}) async => 'none',
          ),
        );
        expect(await sync(<String>['-o', mine.path]), kExitFailure);
        expect('$err', contains('--overwrite'));
        // --force 只管「待确认」档，不管覆盖。
        expect(await sync(<String>['-o', mine.path, '--force']), kExitFailure);
        expect(
          await sync(<String>['-o', video.path, '--force', '--overwrite']),
          kExitUsage,
        );
        // 走到了 ffmpeg 那一步 = 没被输出检查拦下。
        expect(
          await sync(<String>['-o', mine.path, '--overwrite']),
          kExitUnavailable,
        );
        expect(
          await sync(<String>['-o', mine.path, '--dry-run']),
          kExitUnavailable,
        );
        expect(await sync(<String>['-o', sub.path]), kExitUnavailable);

        await saveSubtitleAlignmentOriginal(
          original: utf8.encode('original'),
          aligned: utf8.encode('aligned'),
        );
        Future<int> restore(List<String> args) =>
            subsRestore(_parse(<String>['restore', sub.path, ...args]), io: io);
        expect(await restore(<String>['-o', mine.path]), kExitFailure);
        expect(mine.readAsStringSync(), 'mine');
        expect(await restore(<String>['-o', mine.path, '--force']), kExitOk);
        expect(mine.readAsStringSync(), 'original');
        expect(await restore(<String>['-o', sub.path]), kExitOk);
        expect(sub.readAsStringSync(), 'original');
        return 0;
      });
    },
  );

  group('真 ffmpeg：对齐 → 还原', () {
    final bool hasFfmpeg = _which('ffmpeg') && _which('ffprobe');
    test(
      '外挂字幕整体晚 4 秒 → 按内嵌轨拉回，restore 找回原稿',
      () async {
        final List<double> starts = _irregularStarts(40);
        final File ref = File(p.join(temp.path, 'ref.srt'))
          ..writeAsStringSync(_srt(starts));
        final File video = File(p.join(temp.path, 'with_subs.mkv'));
        final ProcessResult made = await Process.run('ffmpeg', <String>[
          '-y', '-v', 'error', //
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=32x32:r=2:d=${(starts.last + 30).ceil()}',
          '-i', ref.path,
          '-map', '0:v', '-map', '1:s',
          '-c:v', 'mpeg4', '-c:s', 'srt',
          video.path,
        ]);
        expect(made.exitCode, 0, reason: '${made.stderr}');
        final String original = _srt(
          starts.map((double s) => s + 4.0).toList(),
        );
        final File sub = File(p.join(temp.path, 'late.srt'))
          ..writeAsStringSync(original);

        await withRt((ServerRuntime rt) async {
          final StringBuffer out = StringBuffer();
          final int code = await subsSync(
            _parse(<String>['sync', video.path, sub.path, '--force', '--json']),
            io: CommandIo(out: out, err: StringBuffer(), json: true),
            deps: const SubsDeps(),
          );
          final Map<String, Object?> json =
              jsonDecode(out.toString()) as Map<String, Object?>;
          expect(code, kExitOk, reason: '$json');
          expect(json['applied'], isTrue);
          final double offset =
              ((json['offsets'] as List<Object?>).first
                      as Map<String, Object?>)['offsetSeconds']
                  as double;
          expect(offset, closeTo(-4.0, 0.2));
          expect(sub.readAsStringSync(), isNot(original));

          // 已是对齐产物：再 sync 被拒（先 restore）。
          expect(
            await subsSync(
              _parse(<String>['sync', video.path, sub.path]),
              io: CommandIo(out: StringBuffer(), err: StringBuffer()),
              deps: const SubsDeps(),
            ),
            kExitFailure,
          );
          expect(
            await subsRestore(
              _parse(<String>['restore', sub.path]),
              io: CommandIo(out: StringBuffer(), err: StringBuffer()),
            ),
            kExitOk,
          );
          expect(sub.readAsStringSync(), original);

          // 真 ffprobe 探时长：ref 与视频自洽。
          expect(
            await subsCheck(
              _parse(<String>['check', video.path, ref.path]),
              io: CommandIo(out: StringBuffer(), err: StringBuffer()),
              deps: const SubsDeps(),
            ),
            kExitOk,
          );

          // 只有一部分台词对得上 → 「待确认」档：--overwrite 只管覆盖，档位照样要 --force。
          final File weak = File(p.join(temp.path, 'weak.srt'))
            ..writeAsStringSync(
              _srt(<double>[
                for (final (int i, double s) in starts.indexed)
                  i % 5 == 4 ? s + 4 : s + (i.isEven ? 5 : 3),
              ]),
            );
          final File mine = File(p.join(temp.path, 'weak-out.srt'))
            ..writeAsStringSync('mine');
          Future<(int, String)> syncWeak(List<String> flags) async {
            final StringBuffer err = StringBuffer();
            final int code = await subsSync(
              _parse(<String>[
                'sync', video.path, weak.path, '-o', mine.path, ...flags, //
              ]),
              io: CommandIo(out: StringBuffer(), err: err),
              deps: const SubsDeps(),
            );
            return (code, '$err');
          }

          final (int refused, String why) = await syncWeak(<String>[
            '--overwrite',
          ]);
          expect(refused, kExitFailure);
          expect(why, contains('--force'), reason: '拦下它的是证据档位');
          expect(mine.readAsStringSync(), 'mine');
          final (int applied, String err) = await syncWeak(<String>[
            '--overwrite', '--force', //
          ]);
          expect(applied, kExitOk, reason: err);
          expect(mine.readAsStringSync(), isNot('mine'));
          return 0;
        });
      },
      skip: hasFfmpeg ? false : '本机 PATH 上没有 ffmpeg / ffprobe：对齐要抽内嵌字幕轨，跳过真机路径',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}

bool _which(String tool) {
  try {
    return Process.runSync(tool, <String>['-version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
