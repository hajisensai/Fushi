import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_drift_store.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_work_context_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/commands/ai_route_commands.dart';
import 'package:fushi_server/src/commands/subgen_commands.dart';
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

class _Recognizer implements VideoSubtitleRecognizer {
  final List<String> seen = <String>[];

  /// 文件名含它的那一集识别失败。
  String? failOn;

  @override
  String get id => 'fake';

  @override
  Future<List<SubtitleDraftCue>> recognize({
    required String videoPath,
    required Directory workDir,
    required VideoSubtitleRecognizeProgress onProgress,
    required SubtitleCancelToken cancel,
    int? audioStreamIndex,
  }) async {
    seen.add(p.basename(videoPath));
    if (failOn != null && videoPath.contains(failOn!)) {
      throw const VideoSubtitleRecognizeFailure('no audio track');
    }
    onProgress(1, 'transcribing');
    return <SubtitleDraftCue>[
      for (int i = 0; i < 4; i++)
        SubtitleDraftCue(
          startMs: i * 2000,
          endMs: i * 2000 + 1500,
          text: '結衣ちゃん$i',
        ),
    ];
  }
}

/// 按 `id=N` 行回行协议 `N<TAB>唯ちゃんN` + `END`（BUG-3993 起字幕各阶段不再收
/// JSON），记下每次的前缀。
class _Completer implements AiTextCompleter {
  final List<String> prefixes = <String>[];

  /// 每次请求附了几张图。
  final List<int> imageCounts = <int>[];

  @override
  Future<AiChatCompletion> complete(
    String prompt, {
    String stablePrefix = '',
    List<AiChatImage> images = const <AiChatImage>[],
  }) async {
    prefixes.add(stablePrefix);
    imageCounts.add(images.length);
    return AiChatCompletion(
      text: <String>[
        for (final RegExpMatch m in RegExp(
          r'^id=(\d+) ',
          multiLine: true,
        ).allMatches(prompt))
          '${m.group(1)}\t唯ちゃん${m.group(1)}',
        kAiLineReplyEnd,
      ].join('\n'),
      usage: const AiChatUsage(inputTokens: 7, outputTokens: 3),
      stopReason: 'end_turn',
    );
  }
}

void main() {
  late CommandHarness h;
  late Directory season;
  late _Recognizer recognizer;
  final List<(VideoSubtitleSegmenterMode, MossBackendPreference, String?)>
  asked = <(VideoSubtitleSegmenterMode, MossBackendPreference, String?)>[];
  final List<VideoSubtitleLanguage> askedLanguages = <VideoSubtitleLanguage>[];

  setUp(() async {
    h = await CommandHarness.create();
    season = Directory(p.join(h.tmp.path, 'Show', 'Season 01'))
      ..createSync(recursive: true);
    File(p.join(season.path, 'Show - 01.mkv')).writeAsBytesSync(<int>[1]);
    File(p.join(season.path, 'Show - 02.mkv')).writeAsBytesSync(<int>[1, 2]);
    File(p.join(season.path, 'Show - 02.ja.srt')).writeAsStringSync('old');
    File(p.join(season.path, 'notes.txt')).writeAsStringSync('x');
    Directory(p.join(season.path, 'extras')).createSync();
    File(
      p.join(season.path, 'extras', 'NCOP.mp4'),
    ).writeAsBytesSync(<int>[1, 2, 3]);
    recognizer = _Recognizer();
    asked.clear();
    askedLanguages.clear();
  });
  tearDown(() => h.dispose());

  SubgenModule module({_Completer? completer, List<String>? answers}) =>
      SubgenModule(
        deps: SubgenDeps(
          resolveRecognizer:
              (
                VideoSubtitleSegmenterMode mode,
                MossBackendPreference backend, {
                String? mossCli,
                String? mossModel,
                VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
              }) async {
                asked.add((mode, backend, mossCli));
                askedLanguages.add(language);
                return VideoSubtitleRecognizerChoice(recognizer: recognizer);
              },
          probeDurationMs: (String _) async => 1440000,
          completerFactory: completer == null
              ? null
              : (AiProviderConfig _) => completer,
          interactive: answers != null,
          readLine: () async => answers!.isEmpty ? null : answers.removeAt(0),
          // 测试里不起真 ffmpeg：每个时刻回一张假图。
          frameSource: (String videoPath, int atMs) async =>
              Uint8List.fromList(<int>[1]),
        ),
      );

  Future<void> configureAi({bool images = false}) async {
    final ServerConfig config = await ServerConfig.load(h.configFile);
    await config
        .copyWith(
          ai: ServerAiConfig(
            preset: kAiCustomPresetId,
            baseUrl: 'https://example.com/v1',
            model: 'm',
            apiKey: 'k',
            webKnowledge: false,
            images: images,
          ),
        )
        .save(h.configFile);
  }

  test('画面参考：配置写了 images: true 才带画面；--no-frames 关；没写时不带', () async {
    final File glossary = File(p.join(h.tmp.path, 'g.json'))
      ..writeAsStringSync(
        jsonEncode(<Object?>[
          <String, Object?>{'ja': '唯', 'reading': 'ゆい', 'kind': '人名'},
        ]),
      );
    Future<_Completer> run(String out, List<String> extra) async {
      final _Completer completer = _Completer();
      expect(
        await h.run(module(completer: completer), <String>[
          'subgen',
          p.join(season.path, 'Show - 01.mkv'),
          '--title',
          'けいおん!',
          '--glossary',
          glossary.path,
          '--out-dir',
          p.join(h.tmp.path, out),
          '--ai-route',
          'api',
          ...extra,
        ]),
        0,
        reason: '${h.err}',
      );
      return completer;
    }

    // 没写 images: true：模型当作收不了图，不带画面。
    await configureAi();
    final _Completer textOnly = await run('o1', const <String>[]);
    expect(textOnly.imageCounts, everyElement(0));
    expect(textOnly.prefixes.join('\n'), isNot(contains('補足規則(画面)')));

    // 写了：缺省带画面（开关变了，校对从头重做）。
    await configureAi(images: true);
    final _Completer withFrames = await run('o2', const <String>[]);
    expect(withFrames.imageCounts.any((int n) => n > 0), isTrue);
    expect(withFrames.prefixes.join('\n'), contains('補足規則(画面)'));

    final _Completer optedOut = await run('o3', const <String>['--no-frames']);
    expect(optedOut.imageCounts, everyElement(0));
    expect(optedOut.prefixes, isNotEmpty, reason: '关掉画面后校对重做，不沿用带画面的结果');

    final ArgParser parser = ArgParser();
    module().register(parser);
    SubgenOptions parse(List<String> args) => parseSubgenOptions(
      parser.parse(<String>['subgen', 'a.mkv', ...args]).command!,
    );
    expect(parse(const <String>[]).frames, isTrue);
    expect(parse(const <String>['--no-frames']).frames, isFalse);
  });

  test('--json：识别失败的作品也在结果里，写明原因；退出码是部分失败（BUG-6842）', () async {
    final Directory other = Directory(p.join(h.tmp.path, 'Broken'))
      ..createSync();
    File(p.join(other.path, 'Broken - 01.mkv')).writeAsBytesSync(<int>[9]);
    recognizer.failOn = 'Broken';
    expect(
      await h.run(module(), <String>[
        'subgen', season.path, other.path, '--no-ai', '--json', //
      ]),
      kExitPartial,
      reason: '${h.err}',
    );
    final List<Map<Object?, Object?>> groups =
        (h.json()['groups']! as List<Object?>).cast<Map<Object?, Object?>>();
    expect(groups, hasLength(2));
    final Map<Object?, Object?> failed = groups.singleWhere(
      (Map<Object?, Object?> g) => g['failure'] != null,
    );
    expect(failed['work'], 'Broken');
    expect(failed['failure'], 'recognize_failed');
    expect(failed['reason'], 'no audio track');
  });

  test('参数解析：枚举、覆盖路径、out-dir；没有输入 / 后缀不合法是用法错误', () {
    final ArgParser parser = ArgParser();
    module().register(parser);
    final SubgenOptions o = parseSubgenOptions(
      parser.parse(<String>[
        'subgen',
        season.path,
        '--no-ai',
        '--segmenter',
        'moss',
        '--moss-backend',
        'vulkan',
        '--suffix',
        'ja',
        '--out-dir',
        'out',
        '--moss-cli',
        'C:/a/audiocpp_cli.exe',
        '--moss-model',
        'C:/m.gguf',
        '--regen-glossary',
        '--season',
      ]).command!,
    );
    expect(o.ai, isFalse);
    expect(o.segmenter, VideoSubtitleSegmenterMode.moss);
    expect(o.mossBackend, MossBackendPreference.vulkan);
    expect(o.outDir, 'out');
    expect(o.mossCli, 'C:/a/audiocpp_cli.exe');
    expect(o.regenerateGlossary, isTrue);
    expect(o.season, isTrue);
    expect(o.inputs.single, p.absolute(season.path));
    expect(
      () => parseSubgenOptions(parser.parse(<String>['subgen']).command!),
      throwsFormatException,
    );
    expect(
      () => parseSubgenOptions(
        parser.parse(<String>['subgen', 'x', '--suffix', 'a/b']).command!,
      ),
      throwsFormatException,
    );
    expect(
      () => parser.parse(<String>['subgen', 'x', '--segmenter', 'whisper']),
      throwsFormatException,
    );
  });

  test('分组：目录递归找视频（整季）、文件合一组；不存在 / 不是视频报错', () {
    final List<SubgenGroup> groups = collectSubgenGroups(<String>[
      season.path,
      p.join(season.path, 'Show - 01.mkv'),
    ]);
    expect(groups, hasLength(2));
    expect(groups.first.wholeSeason, isTrue);
    expect(
      groups.first.videos.map(p.basename),
      // 按完整路径排序：`Season 01/Show …` 在 `Season 01/extras/…` 之前。
      <String>['Show - 01.mkv', 'Show - 02.mkv', 'NCOP.mp4'],
    );
    expect(groups.last.wholeSeason, isFalse);
    expect(
      collectSubgenGroups(<String>[
        p.join(season.path, 'Show - 01.mkv'),
      ], season: true).single.wholeSeason,
      isTrue,
    );
    expect(
      () => collectSubgenGroups(<String>[p.join(season.path, 'nope.mkv')]),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      () => collectSubgenGroups(<String>[p.join(season.path, 'notes.txt')]),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('--dry-run：列出处理 / 跳过（整季已有字幕的集），不识别不写盘', () async {
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--no-ai',
        '--dry-run',
      ]),
      0,
      reason: '${h.err}',
    );
    final String out = h.out.toString();
    expect(out, contains('skip  Show - 02.mkv'));
    expect(out, contains('process  Show - 01.mkv'));
    expect(out, contains('process  NCOP.mp4'));
    expect(recognizer.seen, isEmpty);
    expect(File(p.join(season.path, 'Show - 01.ja.srt')).existsSync(), isFalse);
  });

  test('--dry-run + AI：给出按时长估的校对费用', () async {
    await configureAi();
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--dry-run',
        '--json',
      ]),
      0,
      reason: '${h.err}',
    );
    final Map<String, Object?> json = h.json();
    final Map<String, Object?> group =
        ((json['groups']! as List<Object?>).single! as Map<Object?, Object?>)
            .cast<String, Object?>();
    final Map<Object?, Object?> estimate = group['estimate']! as Map;
    expect(estimate['fromDuration'], isTrue);
    expect(estimate['batches'], greaterThan(0));
    expect(estimate['inputTokens'], greaterThan(0));
  });

  test('没配 AI 又没给 --no-ai：69，不悄悄跳过校对', () async {
    expect(await h.run(module(), <String>['subgen', season.path]), 69);
    expect(h.err.toString(), contains('--no-ai'));
    expect(recognizer.seen, isEmpty);
  });

  test('--no-ai --out-dir：字幕全写进 out-dir，不碰视频目录；已有字幕的集跳过', () async {
    final String outDir = p.join(h.tmp.path, 'out');
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--no-ai',
        '--segmenter',
        'moss',
        '--moss-cli',
        'cli.exe',
        '--out-dir',
        outDir,
      ]),
      0,
      reason: '${h.err}',
    );
    expect(asked.single, (
      VideoSubtitleSegmenterMode.moss,
      MossBackendPreference.auto,
      'cli.exe',
    ));
    expect(File(p.join(outDir, 'Show - 01.ja.srt')).existsSync(), isTrue);
    expect(File(p.join(outDir, 'NCOP.ja.srt')).existsSync(), isTrue);
    expect(File(p.join(season.path, 'Show - 01.ja.srt')).existsSync(), isFalse);
    // 整季跳过看的是 out-dir：那里没有 Show - 02.ja.srt，所以也处理了。
    expect(recognizer.seen, hasLength(3));
    expect(h.out.toString(), contains('exported'));
  });

  test('--language：缺省日语；zh 时后缀跟着变成 zh，--suffix 仍可覆盖', () {
    final ArgParser parser = ArgParser();
    module().register(parser);
    SubgenOptions parse(List<String> args) => parseSubgenOptions(
      parser.parse(<String>['subgen', season.path, ...args]).command!,
    );
    expect(parse(<String>[]).language, VideoSubtitleLanguage.japanese);
    expect(parse(<String>[]).suffix, 'ja');
    expect(
      parse(<String>['--language', 'zh']).language,
      VideoSubtitleLanguage.mandarin,
    );
    expect(parse(<String>['--language', 'zh']).suffix, 'zh');
    expect(
      parse(<String>['--language', 'zh', '--suffix', 'zh-Hans']).suffix,
      'zh-Hans',
    );
    expect(
      () => parser.parse(<String>['subgen', 'x', '--language', 'ko']),
      throwsFormatException,
    );
  });

  test('--language zh：按普通话识别、写 .zh.srt（已有 .ja.srt 不算已有字幕）', () async {
    final String outDir = p.join(h.tmp.path, 'out-zh');
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--no-ai',
        '--language',
        'zh',
        '--out-dir',
        outDir,
      ]),
      0,
      reason: '${h.err}',
    );
    expect(askedLanguages.toSet(), <VideoSubtitleLanguage>{
      VideoSubtitleLanguage.mandarin,
    });
    expect(File(p.join(outDir, 'Show - 01.zh.srt')).existsSync(), isTrue);
    expect(File(p.join(outDir, 'Show - 01.ja.srt')).existsSync(), isFalse);
  });

  test('--glossary 坏文件 = 数据错误（65），在识别任何一集之前就退出', () async {
    final File bad = File(p.join(h.tmp.path, 'bad.json'))
      ..writeAsStringSync('{"entries": {"ja": "唯"}}');
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--no-ai',
        '--glossary',
        bad.path,
      ]),
      kExitDataError,
    );
    expect(h.err.toString(), contains('invalid format'));
    expect(asked, isEmpty);
    expect(recognizer.seen, isEmpty);

    final File badField = File(p.join(h.tmp.path, 'bad_field.json'))
      ..writeAsStringSync('[{"ja": 1}]');
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        '--no-ai',
        '--glossary',
        badField.path,
      ]),
      kExitDataError,
    );
    expect(h.err.toString(), contains('entry 1'));
    expect(recognizer.seen, isEmpty);
  });

  test('--glossary 配多部作品 = 用法错误（不把同一份表导进每一部）', () async {
    final Directory other = Directory(p.join(h.tmp.path, 'Other'))
      ..createSync(recursive: true);
    File(p.join(other.path, 'Other - 01.mkv')).writeAsBytesSync(<int>[1]);
    final File glossary = File(p.join(h.tmp.path, 'g.json'))
      ..writeAsStringSync('[]');
    expect(
      await h.run(module(), <String>[
        'subgen',
        season.path,
        other.path,
        '--no-ai',
        '--glossary',
        glossary.path,
      ]),
      kExitUsage,
    );
    expect(recognizer.seen, isEmpty);
  });

  test('--glossary：导入成用户编辑的专名表、资料指纹按当前资料算（不再自动生成），校对用上它', () async {
    await configureAi();
    final File glossary = File(p.join(h.tmp.path, 'g.json'))
      ..writeAsStringSync(
        jsonEncode(<Object?>[
          <String, Object?>{
            'ja': '唯',
            'reading': 'ゆい',
            'kind': '人名',
            'misrecognitions': <String>['結衣'],
          },
        ]),
      );
    final _Completer completer = _Completer();
    final String outDir = p.join(h.tmp.path, 'out');
    expect(
      await h.run(module(completer: completer), <String>[
        'subgen',
        p.join(season.path, 'Show - 01.mkv'),
        '--title',
        'けいおん!',
        '--glossary',
        glossary.path,
        '--out-dir',
        outDir,
        '--ai-route',
        'api',
      ]),
      0,
      reason: '${h.err}',
    );
    // 没有生成专名表的请求（S0 提示词开头是「日本のアニメ」）。
    expect(completer.prefixes, isNotEmpty);
    expect(
      completer.prefixes.where((String s) => s.startsWith('日本のアニメ')),
      isEmpty,
    );
    expect(completer.prefixes.first, contains('唯(ゆい) 人名 誤: 結衣'));
    expect(
      File(p.join(outDir, 'Show - 01.ja.srt')).readAsStringSync(),
      contains('唯ちゃん0'),
    );
    expect(h.out.toString(), contains('AI usage'));

    final FushiDatabase db = h.openDb();
    addTearDown(db.close);
    final SubtitleGlossary? saved = await SubtitleGlossaryDriftStore(
      db,
    ).load(fallbackSubtitleWorkKey(title: 'けいおん!'));
    expect(saved!.entries.single.userEdited, isTrue);
  });

  test('专名表校验失败：退出 1，结果里如实带出已花的 AI 用量（不是 0 次）、候选表路径', () async {
    await configureAi();
    final _WrongWork completer = _WrongWork();
    expect(
      await h.run(module(completer: completer), <String>[
        'subgen',
        p.join(season.path, 'Show - 01.mkv'),
        '--out-dir',
        p.join(h.tmp.path, 'out'),
        '--ai-route',
        'api',
        '--json',
      ]),
      1,
      reason: '${h.err}',
    );
    final Map<String, Object?> group =
        ((h.json()['groups']! as List<Object?>).single!
                as Map<Object?, Object?>)
            .cast<String, Object?>();
    expect(group['failure'], 'glossary_wrongWork');
    expect((group['usage']! as Map<Object?, Object?>)['calls'], 3);
    expect((group['usage']! as Map<Object?, Object?>)['input'], 21);
    expect(File('${group['glossaryCandidate']}').existsSync(), isTrue);
    expect((h.json()['usage']! as Map<Object?, Object?>)['calls'], 3);
    expect(h.err.toString(), contains('AI called 3 times before the failure'));
  });

  group('AI 校对由谁做（命令行算外部 AI 发起）', () {
    late String outDir;
    late List<String> args;
    setUp(() async {
      await configureAi();
      outDir = p.join(h.tmp.path, 'out');
      args = <String>[
        'subgen',
        p.join(season.path, 'Show - 01.mkv'),
        '--title',
        'けいおん!',
        '--out-dir',
        outDir,
      ];
    });

    test('没决定：12，识别都没开始；--json 带 code 与 details', () async {
      final _Completer completer = _Completer();
      final int code = await h.run(module(completer: completer), <String>[
        ...args,
        '--json',
      ]);
      expect(code, kExitChoiceRequired);
      final Map<String, Object?> json = h.json();
      expect(json['ok'], isFalse);
      expect(json['code'], 'ai_route_required');
      expect((json['details']! as Map)['features'], hasLength(1));
      expect(await h.run(module(completer: completer), args), 12);
      expect(h.err.toString(), contains('--ai-route api|agent'));
      expect(asked, isEmpty);
      expect(recognizer.seen, isEmpty);
      expect(completer.prefixes, isEmpty);
    });

    test('外部 AI 自己做：照常出字幕、不发请求，aiPending 指向字幕文件', () async {
      final _Completer completer = _Completer();
      expect(
        await h.run(module(completer: completer), <String>[
          ...args,
          '--ai-route',
          'agent',
          '--json',
        ]),
        0,
        reason: '${h.err}',
      );
      expect(completer.prefixes, isEmpty);
      final Map<Object?, Object?> pending =
          (h.json()['aiPending']! as List<Object?>).single! as Map;
      expect(pending['feature'], 'subtitleProofread');
      expect(pending['writeBack'], isEmpty);
      expect('${pending['note']}', isNotEmpty);
      final List<Object?> files =
          ((pending['input']! as Map)['subject'] as Map)['files']!
              as List<Object?>;
      expect(File(files.single! as String).existsSync(), isTrue);
    });

    test('ai route-set 一次性选定，之后的脚本不再问；route-clear 恢复', () async {
      const AiRouteModule ai = AiRouteModule();
      expect(await h.run(ai, <String>['ai', 'route-set', 'agent']), 0);
      expect(await h.run(module(), args), 0, reason: '${h.err}');
      expect(
        await h.run(ai, <String>[
          'ai',
          'route-set',
          'api',
          '--feature',
          'subtitleProofread',
          '--json',
        ]),
        0,
      );
      expect(h.json()['all'], 'agent');
      expect(await h.run(ai, <String>['ai', 'route-ls']), 0);
      expect(h.out.toString(), contains('subtitleProofread'));
      expect(await h.run(ai, <String>['ai', 'route-clear']), 0);
      expect(await h.run(module(), args), kExitChoiceRequired);
      expect(await h.run(ai, <String>['ai', 'route-set', 'both']), kExitUsage);
      expect(
        await h.run(ai, <String>['ai', 'route-set', 'api', '--feature', 'x']),
        kExitUsage,
      );
    });

    test('终端里当场问；没答就按没决定处理', () async {
      expect(
        await h.run(module(answers: <String>['2', '3']), args),
        0,
        reason: '${h.err}',
      );
      expect(
        await h.run(module(answers: <String>[]), args),
        kExitChoiceRequired,
        reason: '只这一次的选择不留到下一次',
      );
    });

    test('--dry-run 与 --no-ai 不问', () async {
      expect(await h.run(module(), <String>[...args, '--dry-run']), 0);
      expect(await h.run(module(), <String>[...args, '--no-ai']), 0);
    });
  });
}

/// 永远给一张与识别稿无关的表（无刮削路径 → 身份校验硬失败）。
class _WrongWork extends _Completer {
  @override
  Future<AiChatCompletion> complete(
    String prompt, {
    String stablePrefix = '',
    List<AiChatImage> images = const <AiChatImage>[],
  }) async => const AiChatCompletion(
    // 专名表行协议：`ja<TAB>reading<TAB>kind<TAB>误识` 每行一条 + `END`。
    text:
        '別人甲\t\t人名\t\n'
        '別人乙\t\t人名\t\n'
        '別人丙\t\t人名\t\n'
        '別人丁\t\t人名\t\n'
        '$kAiLineReplyEnd',
    usage: AiChatUsage(inputTokens: 7, outputTokens: 3),
    stopReason: 'end_turn',
  );
}
