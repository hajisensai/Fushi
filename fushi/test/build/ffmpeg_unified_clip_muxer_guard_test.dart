import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_segments.dart';

import '../helpers/dart_decl_ast.dart';

/// Containers the clip / mining / audiobook pipelines emit must be muxable by
/// the unified FFmpeg on every platform (BUG-460, BUG-917, TODO-1217).
///
/// History: the desktop used to ship "ffmpeg-min", a `--disable-everything`
/// whitelist build without ipod/mov/mp4 muxers; writing `.m4a` / `.mov` or
/// following a `.mkv` source extension made ffmpeg exit -22 and silently lost
/// card audio / clips. Since the unified FFmpeg (tool/ffmpeg-unified, the same
/// build the player links) the build is a full component set, and
/// `capabilities.json` is the floor every platform's artifact is verified
/// against (verify_ffmpeg_capabilities.py on desktop, verify_mobile_outputs.py
/// on mobile). This guard pins that the floor keeps what these pipelines write,
/// and that the Dart pipelines keep their container contracts.
void main() {
  // Tests run with CWD = `fushi/`; the recipe lives at the workspace root.
  final Map<String, dynamic> caps =
      jsonDecode(
            File('../tool/ffmpeg-unified/capabilities.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  Set<String> floor(String key) =>
      (caps[key] as List<dynamic>).cast<String>().toSet();

  String libFile(String relative) => File(relative).readAsStringSync();

  test('capability floor keeps the clip export muxers (mov / adts / mp4)', () {
    expect(
      floor('muxers'),
      containsAll(<String>['mov', 'adts', 'mp4']),
      reason:
          'clip video synth writes .mov (mjpeg+aac), sentence audio .aac '
          '(adts), video clips .mp4; a missing muxer exits -22. BUG-460/917.',
    );
    expect(
      floor('bsfs'),
      contains('aac_adtstoasc'),
      reason: 'muxing ADTS AAC into a .mov requires the aac_adtstoasc bsf.',
    );
    expect(
      floor('encoders'),
      containsAll(<String>['libx264', 'aac', 'mjpeg']),
      reason: 'clip re-encode fallback muxes libx264 into .mp4. BUG-917.',
    );
  });

  test(
    'video clip export names the output .mp4, never the source container',
    () {
      // The output stays .mp4 (universally playable) even though the unified
      // FFmpeg now has matroska/webm muxers: the contract is about the exported
      // file, not about what the build could mux (BUG-917).
      final String clip = libFile(
        'lib/src/pages/implementations/video_fushi/clip_export.part.dart',
      );
      expect(
        clip.contains(".mp4'"),
        isTrue,
        reason: 'clip export must write .mp4 (universally playable). BUG-917.',
      );
      expect(
        clip.contains('p.extension(inputPath)'),
        isFalse,
        reason:
            'clip output extension must NOT follow the source container. '
            'BUG-917.',
      );
    },
  );

  test('audiobook clip pipeline emits .aac audio, never .m4a/.mp4', () {
    final String pipeline = libFile(
      'lib/src/media/audiobook/audiobook_clip_pipeline.dart',
    );
    expect(
      pipeline,
      contains(r"final File audioClip = File('$basePath.aac');"),
      reason: 'sentence audio is written to .aac (adts). BUG-460.',
    );
    // `$basePath.mp4` in this file is the finished video; the audio segment is the one thing
    // handed to extractAudioSegmentViaFfmpeg, and it must be the .aac above.
    final CompilationUnit unit = DartSource.file(
      'lib/src/media/audiobook/audiobook_clip_pipeline.dart',
    ).units.single;
    final List<String?> audioOutputs = <String?>[
      for (final Expression call in callsNamed(
        unit,
        'extractAudioSegmentViaFfmpeg',
      ))
        namedArgumentOf(call, 'outputPath')?.toSource(),
    ];
    expect(
      audioOutputs,
      <String>['audioClip.path'],
      reason: 'the audio segment must not be written to .m4a / .mp4. BUG-460.',
    );
    for (final String source in <String>[
      pipeline,
      libFile('lib/src/pages/implementations/reader_fushi/audiobook.part.dart'),
    ]) {
      expect(
        source,
        isNot(matches(r"'\$(base|basePath)\.m4a'")),
        reason: 'clip pipeline must not write .m4a. BUG-460.',
      );
      expect(
        source,
        isNot(contains(r"'$base.mp4'")),
        reason: 'clip pipeline must not write .mp4 audio. BUG-460.',
      );
    }
  });

  // TODO-1217: iOS AnkiMobile only auto-downloads media-recognized URLs and
  // needs .m4a; desktop + Android stay on .aac (adts), which every build muxes.
  // KVaud-OVEf: the user may pick MP3 instead (AnkiWeb does not play AAC/M4A);
  // FFmpeg has no built-in MP3 encoder, so it needs LAME (libmp3lame).
  test(
    'sentence audio formats: aac = desktop/Android .aac, iOS .m4a; mp3 = .mp3 '
    'via libmp3lame, and the build carries every muxer/encoder they need',
    () {
      expect(SentenceAudioFormat.aac.extensionFor(isIOS: false), 'aac');
      expect(SentenceAudioFormat.aac.extensionFor(isIOS: true), 'm4a');
      expect(SentenceAudioFormat.mp3.extensionFor(isIOS: false), 'mp3');
      expect(SentenceAudioFormat.mp3.extensionFor(isIOS: true), 'mp3');
      expect(SentenceAudioFormat.mp3.ffmpegEncoder, 'libmp3lame');
      expect(
        floor('muxers'),
        containsAll(<String>['adts', 'ipod', 'mp3']),
        reason:
            '.aac needs adts, iOS .m4a needs the ipod muxer (TODO-1217), .mp3 '
            'needs the mp3 muxer (KVaud-OVEf).',
      );
      expect(floor('encoders'), contains('aac'));
      // Every platform's vendored artifact carries LAME (ffmpeg-unified-mobile
      // run 47649066183 + the Windows libmpv bundle), so it is in the floor:
      // verify_ffmpeg_capabilities.py / verify_mobile_outputs.py fail a build
      // without it.
      for (final SentenceAudioFormat f in SentenceAudioFormat.values) {
        expect(
          floor('encoders'),
          contains(f.ffmpegEncoder),
          reason: '${f.name} uses ${f.ffmpegEncoder}; the build must carry it.',
        );
      }
    },
  );

  test('capability floor carries the audiobook studio loudness + M4B set', () {
    // Audiobook studio export: EBU R128 loudness normalisation (loudnorm two
    // pass, ebur128 measure, volume trim, alimiter true-peak guard, apad /
    // anullsrc silence) and an .m4b (ipod muxer) with chapters/metadata from an
    // ;FFMETADATA1 side input (ffmetadata demuxer) plus a jpg/png cover, and
    // the single-timeline subtitles muxed in as a mov_text track from an SRT
    // side input (srt demuxer + mov_text encoder; feedback iUtGmIlZiD).
    expect(
      floor('filters'),
      containsAll(<String>[
        'loudnorm',
        'ebur128',
        'volume',
        'alimiter',
        'apad',
        'anullsrc',
        'aresample',
      ]),
    );
    expect(floor('muxers'), containsAll(<String>['ipod', 'mp4']));
    expect(
      floor('demuxers'),
      containsAll(<String>['ffmetadata', 'image2', 'srt']),
    );
    expect(floor('decoders'), containsAll(<String>['mjpeg', 'png', 'subrip']));
    expect(floor('encoders'), containsAll(<String>['aac', 'mov_text']));
  });

  test('audiobook sentence segment encode only uses filters in the floor', () {
    for (final TtsChapterCodec codec in TtsChapterCodec.values) {
      final List<String> args = buildTtsSegmentEncodeArgs(
        inputPath: 'i.audio',
        outputPath: 'o.m4a',
        codec: codec,
        gainDb: -2,
      );
      expect(
        floor('filters'),
        containsAll(<String>{
          for (final String f in args[args.indexOf('-af') + 1].split(','))
            f.split('=').first,
        }),
      );
      expect(floor('encoders'), contains(codec.encoder));
    }
  });

  test('immersion engine + capture channel derive the audio container from the '
      'per-request sentence audio format, never a hardcoded suffix', () {
    final String engine = libFile(
      'lib/src/mining/immersion_mining_engine.dart',
    );
    final String capture = libFile('lib/src/mining/immersion_capture.dart');
    for (final MapEntry<String, String> e in <String, String>{
      'immersion_mining_engine.dart': engine,
      'immersion_capture.dart': capture,
    }.entries) {
      expect(
        e.value.contains(r'.${compression.audioFormat.extension}'),
        isTrue,
        reason:
            '${e.key} must build the clip audio filename from the request '
            'MiningMediaCompression.audioFormat (TODO-1217 / KVaud-OVEf).',
      );
      expect(
        RegExp(
          r"(immersion_audio|clip|netflix_audio)\.(m4a|aac|mp3)'",
        ).hasMatch(e.value),
        isFalse,
        reason:
            '${e.key} must not hardcode a clip audio suffix '
            '(TODO-1217/BUG-460/KVaud-OVEf).',
      );
    }
  });
}
