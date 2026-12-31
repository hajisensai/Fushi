/// 离线有声书对齐：`audiobook align <bookKey> --audio <dir|file…> [--srt <file>]`。
///
/// 对一本**已在库的 EPUB**（书架上的文字书）配上音频 + 字幕，走引擎
/// `alignAndPersistAudiobook`——与 app 有声书导入对话框、服务端代下载的有声书入库
/// （`importDiscoveryAudiobook`）同一个对齐落库内核：解析章节 → 解析 cue → 正文匹配
/// → 字幕 / 音频拷进有声书持久目录 → 写 Audiobooks / SrtBook / cue / 健康度。
///
/// 已有有声书的书再跑一遍 = 换音频 / 换字幕（窄写入整组替换，不会残留旧 cue）。
/// 不做转录：没有字幕时先用 `fushi_server transcribe` 生成 SRT 再 `--srt` 喂进来。
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart'
    show CueFileSplitFailed;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show kDiscoverySubtitleExtensions;
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:path/path.dart' as p;

String get kAudiobookUsage => tr(
  '''
audiobook align <bookKey> --audio <dir|file> [--audio …] [--srt <file>]
                                                     给已在库的 EPUB 配音频 + 字幕并对齐（--json 可用）''',
  '''
audiobook align <bookKey> --audio <dir|file> [--audio …] [--srt <file>]
                                                     attach audio + subtitles to an EPUB already in the library and align them (--json supported)''',
);

const String _kAlignUsageLine =
    'audiobook align <bookKey> --audio <dir|file> [--audio …] [--srt <file>] [--json]';

bool _isAudio(String path) =>
    AudiobookStorage.audioExtensions.contains(p.extension(path).toLowerCase());

bool _isSubtitle(String path) =>
    kDiscoverySubtitleExtensions.contains(p.extension(path).toLowerCase());

/// `--audio` 的输入（目录 = 其下一层的音频与字幕文件；文件 = 它自己）展开成
/// 音频清单与目录里找到的字幕候选。目录里的音频按 [orderAudiobookFiles] 排（与 app
/// 的选择器 / 拖放 / 同步同一个播放顺序，BUG-6018）；逐个给的 `--audio` 文件保持
/// 命令行顺序（调用方明确给出的顺序）。
({List<String> audio, List<String> subtitles}) collectAudiobookInputs(
  List<String> inputs,
) {
  final List<String> audio = <String>[];
  final List<String> subtitles = <String>[];
  for (final String input in inputs) {
    if (FileSystemEntity.isDirectorySync(input)) {
      final List<String> files = <String>[
        for (final FileSystemEntity e in Directory(
          input,
        ).listSync(followLinks: false))
          if (e is File) e.path,
      ]..sort(naturalCompare);
      audio.addAll(orderAudiobookFiles(files.where(_isAudio)));
      subtitles.addAll(files.where(_isSubtitle));
    } else if (_isAudio(input)) {
      audio.add(input);
    }
  }
  return (audio: audio, subtitles: subtitles);
}

class AudiobookCommands extends CliModule {
  const AudiobookCommands();

  @override
  List<String> get commands => const <String>['audiobook'];

  @override
  void register(ArgParser parser) {
    addJsonFlag(parser.addCommand('audiobook').addCommand('align'))
      ..addMultiOption(
        'audio',
        // 文件名里可以有逗号；多个就重复写 --audio。
        splitCommas: false,
        help: tr(
          '音频目录或文件（可重复；目录取其下一层的音频，自然序）',
          'Audio directory or file (repeatable; for a directory, the audio files one level below it are used, in natural order)',
        ),
      )
      ..addOption(
        'srt',
        help: tr(
          '字幕（srt / vtt / lrc / ass）；缺省在 --audio 目录里找唯一一份',
          'Subtitle (srt / vtt / lrc / ass); by default the only one in the --audio directory is used',
        ),
      );
  }

  @override
  String get usage => kAudiobookUsage;

  @override
  Future<ExitCode> run(String name, ArgResults command, CliContext ctx) async {
    final CommandIo io = ctx.io;
    final ArgResults? leaf = command.command;
    if (leaf == null) {
      return io.usage(tr('缺少子命令', 'Missing subcommand'), _kAlignUsageLine);
    }
    if (leaf.rest.length != 1) {
      return io.usage(
        tr('要且只要一个 bookKey', 'Exactly one bookKey is required'),
        _kAlignUsageLine,
      );
    }
    final String bookKey = leaf.rest.single;
    final List<String> audioInputs = <String>[
      for (final String raw in leaf['audio'] as List<String>)
        p.normalize(p.absolute(raw)),
    ];
    if (audioInputs.isEmpty) {
      return io.usage(tr('缺少 --audio', 'Missing --audio'), _kAlignUsageLine);
    }
    final String? srtArg = leaf['srt'] as String?;
    final String? srt = srtArg == null ? null : p.normalize(p.absolute(srtArg));
    final List<String> missing = <String>[
      for (final String path in <String>[...audioInputs, ?srt])
        if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound)
          path,
    ];
    if (missing.isNotEmpty) {
      return io.fail(
        kExitNoInput,
        missing
            .map((String path) => tr('找不到: $path', 'Not found: $path'))
            .join('\n'),
      );
    }
    for (final String input in audioInputs) {
      if (!FileSystemEntity.isDirectorySync(input) && !_isAudio(input)) {
        return io.usage(
          tr('不是音频文件: $input', 'Not an audio file: $input'),
          _kAlignUsageLine,
        );
      }
    }
    if (srt != null && !_isSubtitle(srt)) {
      return io.usage(
        tr(
          '不是字幕文件: $srt（支持 ${kDiscoverySubtitleExtensions.join(' / ')}）',
          'Not a subtitle file: $srt (supported: ${kDiscoverySubtitleExtensions.join(' / ')})',
        ),
        _kAlignUsageLine,
      );
    }
    final ({List<String> audio, List<String> subtitles}) inputs =
        collectAudiobookInputs(audioInputs);
    if (inputs.audio.isEmpty) {
      return io.fail(
        kExitNoInput,
        tr(
          '--audio 里没有音频文件（${AudiobookStorage.audioExtensions.join(' / ')}）',
          'No audio files in --audio (${AudiobookStorage.audioExtensions.join(' / ')})',
        ),
      );
    }
    final String subtitle;
    if (srt != null) {
      subtitle = srt;
    } else if (inputs.subtitles.length == 1) {
      subtitle = inputs.subtitles.single;
    } else if (inputs.subtitles.isEmpty) {
      return io.fail(
        kExitNoInput,
        tr(
          '--audio 目录里没有字幕：用 --srt 指定（没有字幕可先跑 fushi_server transcribe 生成）',
          'No subtitles in the --audio directory: specify one with --srt (without subtitles, run fushi_server transcribe first to generate them)',
        ),
      );
    } else {
      return io.usage(
        tr(
          '--audio 目录里有 ${inputs.subtitles.length} 份字幕，用 --srt 指定用哪一份',
          'The --audio directory has ${inputs.subtitles.length} subtitles; use --srt to pick one',
        ),
        _kAlignUsageLine,
      );
    }
    return ctx.withRuntime((ServerRuntime rt) async {
      final EpubBookRow? row = await rt.db.getEpubBook(bookKey);
      if (row == null) {
        return io.fail(
          kExitNoInput,
          tr('库里没有这本书: $bookKey', 'No such book in the library: $bookKey'),
        );
      }
      if (BookFormat.parseOrEpub(row.format) != BookFormat.epub) {
        return io.fail(
          kExitFailure,
          tr(
            '$bookKey 不是 EPUB 文字书（format=${row.format}），不能配有声书',
            '$bookKey is not an EPUB text book (format=${row.format}), so it cannot take an audiobook',
          ),
        );
      }
      final AudiobookAlignmentResult result;
      try {
        result = await alignAndPersistAudiobook(
          db: rt.db,
          audiobookRepo: AudiobookRepository(rt.db),
          bookKey: bookKey,
          title: row.title,
          subtitlePath: subtitle,
          audioPaths: inputs.audio,
          onProgress: (double fraction, String message) => io.err.writeln(
            '${(fraction * 100).round()}% $message'.trimRight(),
          ),
        );
      } on AudiobookOnGeneratedBodyException catch (e) {
        // 独立字幕书由字幕生成的正文（BUG-4197）不是能另配有声书的正文书：再挂一份就给
        // 同一个书架条目造出第二个身份，字幕书在阅读器里被遮住。
        return io.fail(
          kExitFailure,
          tr(
            '$bookKey 是纯字幕书 ${e.srtBook.uid} 由字幕生成的正文，不能另配有声书',
            '$bookKey is the text generated from the subtitle-only book '
                '${e.srtBook.uid}, so it cannot take its own audiobook',
          ),
        );
      }
      final AudiobookHealth health = result.health;
      if (io.json) {
        io.writeJson(<String, Object?>{
          'bookKey': bookKey,
          'subtitle': subtitle,
          'audio': result.persistedAudioPaths,
          'cueCount': result.cueCount,
          'health': health.kind.name,
          'matchRatePct': health.ratePct,
          if (health.reason != null) 'reason': health.reason,
          // BUG-5957：cue 没能分到各音频文件（健康度已降成 partial，reason 里有说明）。
          if (result.cuesNotSplit case final CueFileSplitFailed notSplit)
            'cuesNotSplitFiles': notSplit.unprobedFileNames,
        });
      } else {
        io.out.writeln(
          tr(
            '对齐完成: $bookKey  ${result.cueCount} 条 cue，${result.persistedAudioPaths.length} 个音频，'
                '健康度 ${health.kind.name}${health.ratePct == null ? '' : ' ${health.ratePct}%'}'
                '${health.reason == null ? '' : '（${health.reason}）'}',
            'Alignment done: $bookKey  ${result.cueCount} cues, ${result.persistedAudioPaths.length} audio files, '
                'health ${health.kind.name}${health.ratePct == null ? '' : ' ${health.ratePct}%'}'
                '${health.reason == null ? '' : ' (${health.reason})'}',
          ),
        );
      }
      // 已落库，但匹配全失败的有声书不能当成功：脚本据此去换字幕 / 正文。
      return health.kind == HealthKind.failed ? kExitFailure : kExitOk;
    });
  }
}
