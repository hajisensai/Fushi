import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/page_media_clip.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:path/path.dart' as p;

class _FailingBackend implements FfmpegBackend {
  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 1, output: 'boom');

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

bool _hasFfmpeg() {
  try {
    return Process.runSync(resolveFfmpegExecutable(), <String>[
          '-version',
        ]).exitCode ==
        0;
  } on ProcessException {
    return false;
  }
}

/// BUG-7028：YouTube 判 bot 时匿名取不到流，制卡改裁浏览器页面已经缓冲的分片。
void main() {
  group('载荷', () {
    Map<String, Object?> body(Object? pageClip) => <String, Object?>{
      'fields': <String, String>{'expression': '語'},
      'youtubeVideoId': 'v',
      'clipStartMs': 12000,
      'clipEndMs': 15000,
      'pageClip': pageClip,
    };

    test('音轨、画面轨、起点齐全才算带了', () {
      final PageMediaClip clip = ImmersionMinePayload.fromJson(
        body(<String, Object?>{
          'audioBase64': base64Encode(<int>[1, 2]),
          'videoBase64': base64Encode(<int>[3]),
          'mediaStartMs': 10001,
        }),
      ).pageClip!;
      expect(clip.audio, <int>[1, 2]);
      expect(clip.video, <int>[3]);
      expect(clip.mediaStartMs, 10001);
    });

    test('缺一份 / 坏 base64 / 坏起点当没带，不拒整张卡', () {
      for (final Object? bad in <Object?>[
        null,
        'x',
        <String, Object?>{'videoBase64': 'AQ==', 'mediaStartMs': 0},
        <String, Object?>{
          'audioBase64': '!',
          'videoBase64': 'AQ==',
          'mediaStartMs': 0,
        },
        <String, Object?>{'audioBase64': 'AQ==', 'videoBase64': 'AQ=='},
      ]) {
        final ImmersionMinePayload payload = ImmersionMinePayload.fromJson(
          body(bad),
        );
        expect(payload.pageClip, isNull, reason: '$bad');
        expect(payload.isImmersion, isTrue);
      }
    });
  });

  test('合成失败：返回 null、给出原因、不留临时文件', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('page_clip_t');
    addTearDown(() => tmp.delete(recursive: true));
    String? reason;
    final PageClipFile? out = await muxPageMediaClip(
      PageMediaClip(audio: Uint8List(1), video: Uint8List(1), mediaStartMs: 0),
      tempDir: tmp.path,
      backend: _FailingBackend(),
      onFailure: (String s) => reason = s,
    );
    expect(out, isNull);
    expect(reason, contains('boom'));
    expect(tmp.listSync(), isEmpty);
  });

  test('两条轨起点不同也保持音画对齐，文件 0 点是较早那条', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('page_clip_t');
    addTearDown(() => tmp.delete(recursive: true));
    final String ffmpeg = resolveFfmpegExecutable();
    Future<Uint8List> make(String name, List<String> args) async {
      final String path = p.join(tmp.path, name);
      final ProcessResult r = await Process.run(ffmpeg, <String>[
        '-v',
        'error',
        '-y',
        ...args,
        path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return File(path).readAsBytes();
    }

    // 音轨从 100s 开始，画面轨从 102s 开始（各自的分片边界不同）。
    final Uint8List audio = await make('a.webm', <String>[
      ...<String>['-f', 'lavfi', '-i', 'sine=duration=8'],
      ...<String>['-c:a', 'libopus', '-output_ts_offset', '100'],
    ]);
    final Uint8List video = await make('v.mkv', <String>[
      ...<String>['-f', 'lavfi', '-i', 'testsrc=duration=5:size=64x64:rate=10'],
      ...<String>['-c:v', 'mpeg4', '-output_ts_offset', '102'],
    ]);
    final PageClipFile out = (await muxPageMediaClip(
      PageMediaClip(audio: audio, video: video, mediaStartMs: 100000),
      tempDir: tmp.path,
      onFailure: (String s) => fail(s),
    ))!;
    expect(out.zeroMs, 100000);
    // 看首个包的时间戳：mkv 头里不记各轨自己的起点。
    Future<double> startOf(String stream) async {
      final ProcessResult probe = await Process.run(
        resolveFfprobeExecutable(),
        <String>[
          ...<String>['-v', 'error', '-select_streams', stream],
          ...<String>['-show_entries', 'packet=pts_time', '-of', 'csv=p=0'],
          out.path,
        ],
      );
      return double.parse(
        const LineSplitter()
            .convert('${probe.stdout}')
            .first
            .replaceAll(',', ''),
      );
    }

    expect(await startOf('a'), closeTo(0, 0.05));
    expect(await startOf('v'), closeTo(2, 0.05));
    await out.delete();
    expect(await File(out.path).exists(), isFalse);
  }, skip: _hasFfmpeg() ? false : 'no ffmpeg');
}
