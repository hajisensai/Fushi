import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/audio/mp4_audio_frames.dart';
import 'package:fushi_engine/media/audio/mp4_presentation_duration.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 假编码：每帧一个可辨认的字节串，长度各不相同。
Future<Mp4AudioTrack> _track(
  Directory dir,
  String name,
  int frames, {
  int rate = 44100,
  int seed = 0,
}) async {
  final BytesBuilder raw = BytesBuilder();
  final List<int> offsets = <int>[];
  final List<int> sizes = <int>[];
  for (int i = 0; i < frames; i++) {
    offsets.add(raw.length);
    final int size = 3 + (i * 7 + seed) % 11;
    sizes.add(size);
    raw.add(List<int>.filled(size, (seed + i) & 0xFF));
  }
  final File file = File(p.join(dir.path, '$name.raw'));
  await file.writeAsBytes(raw.takeBytes());
  return Mp4AudioTrack(
    path: file.path,
    sampleEntry: Uint8List.fromList(<int>[
      0,
      0,
      0,
      12,
      ...'mp4a'.codeUnits,
      1,
      2,
      3,
      4,
    ]),
    sampleRate: rate,
    samplesPerFrame: 1024,
    primingSamples: 1024,
    durationSamples: (frames - 1) * 1024,
    offsets: offsets,
    sizes: sizes,
  );
}

Future<List<Uint8List>> _frames(Mp4AudioTrack t) async {
  final Uint8List bytes = await File(t.path).readAsBytes();
  return <Uint8List>[
    for (int i = 0; i < t.frameCount; i++)
      Uint8List.sublistView(bytes, t.offsets[i], t.offsets[i] + t.sizes[i]),
  ];
}

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mp4_frames');
  });
  tearDown(() => dir.delete(recursive: true));

  test('写出再读回：每帧字节、顺序、前导与时长都一致', () async {
    final Mp4AudioTrack a = await _track(dir, 'a', 60);
    final Mp4AudioTrack b = await _track(dir, 'b', 5, seed: 100);
    final String out = p.join(dir.path, 'out.m4a');
    await writeMp4AudioFrames(
      outputPath: out,
      runs: <Mp4FrameRun>[
        Mp4FrameRun.whole(b),
        Mp4FrameRun(a, 10, 40),
        Mp4FrameRun(a, 0, 0),
        Mp4FrameRun(b, 2, 1),
      ],
    );
    final Mp4AudioTrack read = await readMp4AudioTrack(out);
    expect(read.frameCount, 46);
    expect(read.codec, 'mp4a');
    expect(read.sampleEntry, a.sampleEntry);
    expect(read.primingSamples, 1024);
    expect(read.durationSamples, 45 * 1024);
    final List<Uint8List> fa = await _frames(a), fb = await _frames(b);
    expect(await _frames(read), <Uint8List>[
      ...fb,
      ...fa.sublist(10, 50),
      fb[2],
    ]);
    expect(
      await readMp4PresentationDurationMs(out),
      (45 * 1024 * 1000 / 44100).round(),
    );
    expect(File('$out.part').existsSync(), isFalse);
  });

  test('来源文件很多时照样按序写完（同时只开几个）', () async {
    final List<Mp4AudioTrack> many = <Mp4AudioTrack>[
      for (int i = 0; i < 30; i++) await _track(dir, 't$i', 3, seed: i * 5),
    ];
    final String out = p.join(dir.path, 'out.m4a');
    await writeMp4AudioFrames(
      outputPath: out,
      runs: <Mp4FrameRun>[
        for (final Mp4AudioTrack t in many) Mp4FrameRun.whole(t),
        Mp4FrameRun(many.first, 1, 2),
      ],
    );
    expect(await _frames(await readMp4AudioTrack(out)), <Uint8List>[
      for (final Mp4AudioTrack t in many) ...await _frames(t),
      ...(await _frames(many.first)).sublist(1),
    ]);
  });

  test('参数不同的帧不混、越界不写，失败不留半成品', () async {
    final Mp4AudioTrack a = await _track(dir, 'a', 4);
    final Mp4AudioTrack other = await _track(dir, 'o', 4, rate: 48000);
    final String out = p.join(dir.path, 'out.m4a');
    await expectLater(
      writeMp4AudioFrames(
        outputPath: out,
        runs: <Mp4FrameRun>[Mp4FrameRun.whole(a), Mp4FrameRun.whole(other)],
      ),
      throwsArgumentError,
    );
    await expectLater(
      writeMp4AudioFrames(
        outputPath: out,
        runs: <Mp4FrameRun>[Mp4FrameRun(a, 2, 3)],
      ),
      throwsRangeError,
    );
    await File(a.path).writeAsBytes(<int>[1, 2, 3]);
    await expectLater(
      writeMp4AudioFrames(
        outputPath: out,
        runs: <Mp4FrameRun>[Mp4FrameRun.whole(a)],
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(File(out).existsSync(), isFalse);
    expect(File('$out.part').existsSync(), isFalse);
  });

  test('不是 MP4 / 被截断：抛 FormatException', () async {
    final File junk = File(p.join(dir.path, 'junk.m4a'));
    await junk.writeAsBytes(List<int>.filled(100, 7));
    await expectLater(readMp4AudioTrack(junk.path), throwsFormatException);
    final Mp4AudioTrack a = await _track(dir, 'a', 50);
    final String out = p.join(dir.path, 'out.m4a');
    await writeMp4AudioFrames(
      outputPath: out,
      runs: <Mp4FrameRun>[Mp4FrameRun.whole(a)],
    );
    final Uint8List full = await File(out).readAsBytes();
    await junk.writeAsBytes(full.sublist(0, full.length - 20));
    await expectLater(readMp4AudioTrack(junk.path), throwsFormatException);
  });
}
