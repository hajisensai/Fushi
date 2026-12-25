/// 命令写用户指定的输出文件：已存在不给 `--force` 不动，输出就是输入时一律拒绝，失败不碰
/// 原来的文件（BUG-6838）。
library;

import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrJobFiles;
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_engine/media/system_junk_entries.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/backup_commands.dart';
import 'package:fushi_server/src/commands/cli_output_file.dart';
import 'package:fushi_server/src/commands/export_commands.dart';
import 'package:fushi_server/src/commands/video_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

void main() {
  late Directory tmp;
  late StringBuffer err;
  late CommandIo io;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_cli_out_');
    err = StringBuffer();
    io = CommandIo(out: StringBuffer(), err: err);
  });
  tearDown(() => tmp.delete(recursive: true));

  File file(String name, String content) =>
      File(p.join(tmp.path, name))..writeAsStringSync(content);
  List<String> names() => <String>[
    for (final FileSystemEntity e in tmp.listSync()) p.basename(e.path),
  ]..sort();
  Future<ExitCode?> write(
    String output,
    String content, {
    bool force = false,
  }) => writeCliOutputs(
    io,
    <String>[output],
    force: force,
    produce: (List<File> drafts) async {
      await drafts.single.writeAsString(content);
      return null;
    },
  );

  group('refuseCliOutputs', () {
    test('输出就是输入（同名 / 大小写 / 符号链接 / 硬链接）：--force 也拒绝', () async {
      final File movie = file('Movie.mkv', 'video');
      final Link link = Link(p.join(tmp.path, 'link.mkv'))
        ..createSync(movie.path);
      final List<(String, String)> pairs = <(String, String)>[
        (movie.path, movie.path),
        (movie.path, link.path),
        (link.path, movie.path),
        (movie.path, p.join(tmp.path, '.', 'x', '..', 'Movie.mkv')),
      ];
      final String lower = p.join(tmp.path, 'movie.mkv');
      if (File(lower).existsSync()) pairs.add((movie.path, lower));
      if (!Platform.isWindows) {
        final String hard = p.join(tmp.path, 'hard.mkv');
        expect(Process.runSync('ln', <String>[movie.path, hard]).exitCode, 0);
        pairs.add((movie.path, hard));
      }
      Directory(p.join(tmp.path, 'x')).createSync();
      for (final (String input, String output) in pairs) {
        expect(
          refuseCliOutputs(
            io,
            <String>[output],
            force: true,
            inputs: <String>[input],
          ),
          kExitUsage,
          reason: '$input → $output',
        );
      }
      expect(movie.readAsStringSync(), 'video');
    });

    test('写不进去的名字 / 目录：动手之前就退 1，不留试写的文件和目录', () async {
      final String long = '${'x' * 252}.mkv';
      final File old = file('old.mkv', 'mine');
      for (final (String output, bool force) in <(String, bool)>[
        (p.join(tmp.path, long), false),
        (p.join(tmp.path, long), true),
        (p.join(tmp.path, 'a', 'b', long), false),
        (p.join(old.path, 'under-a-file.mkv'), false),
      ]) {
        expect(
          refuseCliOutputs(io, <String>[output], force: force),
          kExitFailure,
          reason: output,
        );
      }
      expect(
        refuseCliOutputs(io, <String>[
          p.join(tmp.path, 'a', 'b', 'ok.mkv'),
        ], force: false),
        isNull,
      );
      if (!Platform.isWindows) {
        final Directory ro = Directory(p.join(tmp.path, 'ro'))..createSync();
        final File kept = File(p.join(ro.path, 'kept.mkv'))
          ..writeAsStringSync('mine');
        Process.runSync('chmod', <String>['555', ro.path]);
        addTearDown(() => Process.runSync('chmod', <String>['755', ro.path]));
        // root 不受目录权限约束，这两条测不出来。
        if (Process.runSync('id', <String>['-u']).stdout != '0\n') {
          for (final String name in <String>['new.mkv', 'kept.mkv']) {
            expect(
              refuseCliOutputs(io, <String>[
                p.join(ro.path, name),
              ], force: true),
              kExitFailure,
              reason: name,
            );
          }
        }
        expect(kept.readAsStringSync(), 'mine');
        Process.runSync('chmod', <String>['755', ro.path]);
        ro.deleteSync(recursive: true);
      }
      expect(names(), <String>['old.mkv']);
    });

    test('已存在（含断掉的链接）→ 1，--force 放行；目录与设备 --force 也不行', () {
      final File old = file('old.srt', 'mine');
      final Link dangling = Link(p.join(tmp.path, 'dangling'))
        ..createSync(p.join(tmp.path, 'nowhere'));
      for (final String path in <String>[old.path, dangling.path]) {
        expect(refuseCliOutputs(io, <String>[path], force: false), 1);
        expect(refuseCliOutputs(io, <String>[path], force: true), isNull);
      }
      for (final String path in <String>[
        tmp.path,
        if (!Platform.isWindows) '/dev/null',
      ]) {
        expect(refuseCliOutputs(io, <String>[path], force: true), kExitUsage);
      }
      expect(
        refuseCliOutputs(io, <String>[
          p.join(tmp.path, 'new.srt'),
        ], force: false),
        isNull,
      );
    });
  });

  group('writeCliOutputs', () {
    test('失败 / 抛异常：原来的文件不动，不留草稿', () async {
      final File old = file('old.srt', 'mine');
      expect(
        await writeCliOutputs(
          io,
          <String>[old.path],
          force: true,
          produce: (List<File> drafts) async {
            await drafts.single.writeAsString('half');
            return kExitFailure;
          },
        ),
        kExitFailure,
      );
      await expectLater(
        writeCliOutputs(
          io,
          <String>[old.path],
          force: true,
          produce: (List<File> drafts) async => throw StateError('x'),
        ),
        throwsStateError,
      );
      expect(old.readAsStringSync(), 'mine');
      expect(names(), <String>['old.srt']);
    });

    test('输出是链接：换它指向的文件，链接还在', () async {
      final File target = file('real.srt', 'old');
      final Link link = Link(p.join(tmp.path, 'link.srt'))
        ..createSync(target.path);
      expect(await write(link.path, 'new', force: true), isNull);
      expect(target.readAsStringSync(), 'new');
      expect(FileSystemEntity.isLinkSync(link.path), isTrue);
    });

    test('生成期间冒出同名文件：不覆盖，结果留在报出的草稿里', () async {
      final String output = p.join(tmp.path, 'out.srt');
      final ExitCode? code = await writeCliOutputs(
        io,
        <String>[output],
        force: false,
        produce: (List<File> drafts) async {
          await drafts.single.writeAsString('result');
          File(output).writeAsStringSync('user');
          return null;
        },
      );
      expect(code, kExitFailure);
      expect(File(output).readAsStringSync(), 'user');
      final File draft = File(
        p.join(tmp.path, names().singleWhere((String n) => n != 'out.srt')),
      );
      expect(draft.readAsStringSync(), 'result');
      expect(err.toString(), contains(draft.path));
      // 扫描按这个名字跳过强行中断留下的草稿。
      expect(isOutputDraftFileName(p.basename(draft.path)), isTrue);
    });

    test('草稿只带短扩展名（ffmpeg 按它选容器），两种都认得出是草稿', () {
      for (final (String output, String suffix) in <(String, String)>[
        ('Movie.mkv', '.mkv'),
        ('a.${'y' * 15}', '.${'y' * 15}'),
        ('a.${'y' * 16}', ''),
        // 按字节算：6 个字就是 19 字节。
        ('a.${'長' * 6}', ''),
        ('noext', ''),
      ]) {
        final String name = outputDraftFileName(output, tag: 'ab12');
        expect(name, '.fushi-$pid-ab12.partial$suffix');
        expect(isOutputDraftFileName(name), isTrue);
      }
    });

    test('两个产物、第二个被占：第一个也不落位，占位不留下', () async {
      final String a = p.join(tmp.path, 'a.srt');
      final File b = File(p.join(tmp.path, 'a.tokens.jsonl'));
      expect(
        await writeCliOutputs(
          io,
          <String>[a, b.path],
          force: false,
          produce: (List<File> drafts) async {
            for (final File d in drafts) {
              await d.writeAsString('result');
            }
            b.writeAsStringSync('user');
            return null;
          },
        ),
        kExitFailure,
      );
      expect(File(a).existsSync(), isFalse);
      expect(b.readAsStringSync(), 'user');
    });

    test('名字建不出来：草稿留着并报出路径，不抛；其余产物照样落位', () async {
      for (final bool force in <bool>[false, true]) {
        final String ok = p.join(tmp.path, 'ok-$force.srt');
        final String long = p.join(tmp.path, '${'x' * 252}.jsonl');
        err.clear();
        expect(
          await writeCliOutputs(
            io,
            <String>[long, ok],
            force: force,
            produce: (List<File> drafts) async {
              await drafts.first.writeAsString('long');
              await drafts.last.writeAsString('ok');
              return null;
            },
          ),
          kExitFailure,
        );
        expect(File(ok).readAsStringSync(), 'ok');
        final File draft = File(
          p.join(
            tmp.path,
            names().singleWhere((String n) => n.startsWith('.fushi-')),
          ),
        );
        expect(draft.readAsStringSync(), 'long');
        expect(err.toString(), contains(draft.path));
        expect(err.toString(), contains(ok));
        draft.deleteSync();
      }
    });

    test('随机交错的并发写者与用户文件：成功的恰好一个，没人被盖掉', () async {
      for (int seed = 0; seed < 40; seed++) {
        final Random random = Random(seed);
        final String output = p.join(tmp.path, 'race-$seed.srt');
        Future<void> pause() async {
          for (int i = random.nextInt(4); i > 0; i--) {
            await Future<void>.delayed(Duration.zero);
          }
        }

        final List<ExitCode?> codes = await Future.wait(<Future<ExitCode?>>[
          for (int w = 0; w < 3; w++)
            writeCliOutputs(
              io,
              <String>[output],
              force: false,
              produce: (List<File> drafts) async {
                await pause();
                await drafts.single.writeAsString('w$w');
                await pause();
                return random.nextInt(4) == 0 ? kExitFailure : null;
              },
            ),
        ]);
        final List<int> ok = <int>[
          for (final (int i, ExitCode? c) in codes.indexed)
            if (c == null) i,
        ];
        expect(ok.length, lessThanOrEqualTo(1), reason: 'seed $seed');
        expect(File(output).existsSync(), ok.isNotEmpty, reason: 'seed $seed');
        if (ok.isNotEmpty) {
          expect(File(output).readAsStringSync(), 'w${ok.single}');
        }
      }
    });
  });

  group('transcribe', () {
    late CommandHarness h;
    setUp(() async => h = await CommandHarness.create());
    tearDown(() => h.dispose());

    Future<int> transcribe(List<String> args) => runFushiServerCli(<String>[
      '-c',
      h.configFile.path,
      'transcribe',
      ...args,
    ]);

    test('同名 .srt / .tokens.jsonl 已存在：识别前就退 1；--force 才往下走', () async {
      final File movie = file('movie.mkv', 'x');
      final File srt = file('movie.srt', 'proofread');
      expect(await transcribe(<String>[movie.path]), kExitFailure);
      // 放行之后停在「模型没下载」，说明上面确实是在识别之前拦下的。
      expect(
        await transcribe(<String>[movie.path, '--force']),
        kExitUnavailable,
      );
      expect(srt.readAsStringSync(), 'proofread');
      srt.deleteSync();
      file('movie.tokens.jsonl', 'mine');
      expect(await transcribe(<String>[movie.path]), kExitFailure);
    });

    test('--out 指向输入：--force 也是 64', () async {
      final File movie = file('movie.mkv', 'x');
      expect(
        await transcribe(<String>[movie.path, '--force', '--out', movie.path]),
        kExitUsage,
      );
    });

    test('.tokens.jsonl 的名字太长：识别前只提醒，.srt 照样写出来', () async {
      final String stem = 'x' * 246;
      final File movie = file('$stem.mkv', 'x');
      // 没被拦下，停在「模型没下载」。
      expect(await transcribe(<String>[movie.path]), kExitUnavailable);
      final Directory job = Directory(p.join(tmp.path, 'job'))..createSync();
      File(p.join(job.path, AsrJobFiles.cueTokens)).writeAsStringSync('tokens');
      final String out = p.join(tmp.path, '$stem.srt');
      final String tokensOut = p.join(tmp.path, '$stem.tokens.jsonl');
      expect(
        refuseCliOutputs(
          io,
          <String>[out, tokensOut],
          force: false,
          sidecars: <String>[tokensOut],
        ),
        isNull,
      );
      expect(err.toString(), contains(tokensOut));
      expect(
        await writeTranscript(
          io,
          srt: File(p.join(job.path, 'result.srt'))..writeAsStringSync('cues'),
          out: out,
          tokensOut: tokensOut,
          force: false,
        ),
        kExitFailure,
      );
      expect(File(out).readAsStringSync(), 'cues');
      expect(
        File(
          p.join(
            tmp.path,
            names().singleWhere((String n) => n.startsWith('.fushi-')),
          ),
        ).readAsStringSync(),
        'tokens',
      );
    });

    test('最后一个点之后很长（没写 .srt）：预检放行的名字就写得出来', () async {
      final Directory job = Directory(p.join(tmp.path, 'job'))..createSync();
      final File result = File(p.join(job.path, 'result.srt'))
        ..writeAsStringSync('cues');
      for (final String title in <String>['y' * 230, '長' * 80]) {
        final String out = p.join(tmp.path, 'Vol.$title');
        final String tokensOut = p.setExtension(out, '.tokens.jsonl');
        expect(
          refuseCliOutputs(
            io,
            <String>[out, tokensOut],
            force: false,
            sidecars: <String>[tokensOut],
          ),
          isNull,
        );
        for (final bool force in <bool>[false, true]) {
          expect(
            await writeTranscript(
              io,
              srt: result,
              out: out,
              tokensOut: tokensOut,
              force: force,
            ),
            isNull,
          );
        }
        expect(File(out).readAsStringSync(), 'cues');
        expect(names(), <String>[p.basename(out), 'job']);
        File(out).deleteSync();
      }
    });

    test('落位：没有逐词时间就只写 .srt，也不动别人的 .tokens.jsonl', () async {
      final Directory job = Directory(p.join(tmp.path, 'job'))..createSync();
      final File result = File(p.join(job.path, 'result.srt'))
        ..writeAsStringSync('cues');
      final String out = p.join(tmp.path, 'a.srt');
      final String tokens = p.join(tmp.path, 'a.tokens.jsonl');
      Future<ExitCode?> put({bool force = false}) => writeTranscript(
        io,
        srt: result,
        out: out,
        tokensOut: tokens,
        force: force,
      );
      expect(await put(), isNull);
      expect(File(out).readAsStringSync(), 'cues');
      expect(File(tokens).existsSync(), isFalse);
      // 识别期间冒出来的同名文件。
      expect(await put(), kExitFailure);
      File(p.join(job.path, AsrJobFiles.cueTokens)).writeAsStringSync('tokens');
      expect(await put(force: true), isNull);
      expect(File(tokens).readAsStringSync(), 'tokens');
    });
  });

  group('video clip', () {
    late File video;
    setUp(() => video = file('Movie.mkv', 'not a video'));

    Future<int> clip(
      List<String> args, {
      VideoDeps deps = const VideoDeps(),
    }) async {
      final ArgParser parser = ArgParser();
      buildVideoParser(parser);
      return videoClip(
        parser.parse(<String>[
          'clip',
          video.path,
          '--from',
          '0',
          '--to',
          '1',
          ...args,
        ]).command!,
        io: io,
        deps: deps,
      );
    }

    VideoDeps scripted({required bool succeed}) => VideoDeps(
      ffmpegProblem: ({required bool probe}) async => null,
      ffmpegBackend: () => _WritingFfmpeg(succeed: succeed),
      ffmpegFilters: () async => <String>{'subtitles'},
    );

    test('输出已存在：没 --force 退 1，连 ffmpeg 都不探', () async {
      final File out = file('out.mkv', 'mine');
      expect(
        await clip(
          <String>['-o', out.path],
          deps: VideoDeps(
            ffmpegProblem: ({required bool probe}) async => fail('不该走到 ffmpeg'),
          ),
        ),
        kExitFailure,
      );
      expect(out.readAsStringSync(), 'mine');
    });

    test('输出名太长：编码之前就报错退 1', () async {
      expect(
        await clip(
          <String>['-o', p.join(tmp.path, '${'x' * 252}.mkv')],
          deps: VideoDeps(
            ffmpegProblem: ({required bool probe}) async => fail('不该走到 ffmpeg'),
          ),
        ),
        kExitFailure,
      );
      expect(names(), <String>['Movie.mkv']);
    });

    test('输出是指向源的链接 / 只差大小写：--force 也是 64，源还在', () async {
      final Link link = Link(p.join(tmp.path, 'l.mkv'))..createSync(video.path);
      final String lower = p.join(tmp.path, 'movie.mkv');
      for (final String out in <String>[
        link.path,
        if (File(lower).existsSync()) lower,
      ]) {
        expect(
          await clip(<String>[
            '-o',
            out,
            '--force',
          ], deps: scripted(succeed: false)),
          kExitUsage,
          reason: out,
        );
      }
      expect(video.readAsStringSync(), 'not a video');
    });

    test('烧录：--force 失败留着原文件，成功才换', () async {
      final File out = file('out.mkv', 'mine');
      final File subs = file('s.srt', '1\n00:00:00,000 --> 00:00:01,000\nhi\n');
      final List<String> args = <String>[
        '-o', out.path, '--force', '--burn-subs', subs.path, //
      ];
      expect(await clip(args, deps: scripted(succeed: false)), kExitFailure);
      expect(out.readAsStringSync(), 'mine');
      expect(await clip(args, deps: scripted(succeed: true)), kExitOk);
      expect(out.readAsStringSync(), 'burned');
      expect(names(), <String>['Movie.mkv', 'out.mkv', 's.srt']);
    });

    test('真 ffmpeg：源损坏、给了 --force，原来的输出还在', () async {
      final File out = file('out.mkv', 'mine');
      expect(await clip(<String>['-o', out.path, '--force']), isNot(0));
      expect(out.readAsStringSync(), 'mine');
      expect(names(), <String>['Movie.mkv', 'out.mkv']);
    }, skip: _hasFfmpeg() ? false : '本机没有 ffmpeg');
  });

  test('export / backup create：旁边别人的 <输出>.partial 不动', () async {
    final CommandHarness h = await CommandHarness.create();
    addTearDown(h.dispose);
    final File theirs = file('x.zip.partial', 'theirs');
    final String out = p.join(tmp.path, 'x.zip');
    expect(
      await h.run(const ExportModule(), <String>[
        'export', 'dictionary', 'none', '-o', out, //
      ]),
      kExitNoInput,
    );
    expect(theirs.readAsStringSync(), 'theirs');
    expect(
      await h.run(const BackupModule(), <String>[
        'backup', 'create', '-o', out, '--no-documents', //
      ]),
      0,
      reason: '${h.err}',
    );
    expect(theirs.readAsStringSync(), 'theirs');
    expect(names(), <String>['x.zip', 'x.zip.partial']);
    if (!Platform.isWindows) {
      expect(File(out).statSync().mode & 0x1ff, 0x180, reason: '仍是 0600');
    }
  });
}

/// 往命令行最后一个参数（输出路径）写点东西再回成败的 ffmpeg。
class _WritingFfmpeg implements FfmpegBackend {
  _WritingFfmpeg({required this.succeed});

  final bool succeed;

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    File(args.last).writeAsStringSync('burned');
    return FfmpegRunResult(returnCode: succeed ? 0 : 1, output: 'boom');
  }

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 1, output: '');
}

bool _hasFfmpeg() {
  try {
    return Process.runSync('ffmpeg', <String>['-version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
