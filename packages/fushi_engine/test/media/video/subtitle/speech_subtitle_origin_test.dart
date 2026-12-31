import 'dart:io';

import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fushi-speech-origin-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
  });
  tearDown(() {
    enginePaths = const UninstalledEnginePaths();
    temp.deleteSync(recursive: true);
  });

  File write(String relative, String text) {
    final File file = File(p.join(temp.path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(text);
    return file;
  }

  String srt(String text) => '1\n00:00:01,000 --> 00:00:02,000\n$text\n';

  test('登记过的内容改名、换目录仍认得；没登记的不认', () async {
    final File made = write('videos/a.srt', srt('こんにちは'));
    expect(await isSpeechSubtitleFile(made.path), isFalse);
    await recordSpeechSubtitleFile(made.path);
    final File moved = await made.rename(p.join(temp.path, '字幕.srt'));
    expect(await isSpeechSubtitleFile(moved.path), isTrue);
    expect(
      await isSpeechSubtitleFile(write('b.srt', srt('人が書いた')).path),
      isFalse,
    );
  });

  test('有登记之前生成的旧档按文件名认，认出后改名也认得', () async {
    final String root = (await enginePaths.videoSubtitlesDirectory()).path;
    for (final String name in <String>[
      'speech-small.srt',
      'ep01.asr.srt',
      'generated/ep01.srt',
    ]) {
      final File old = write(p.join(root, name), srt(name));
      expect(await isSpeechSubtitleFile(old.path), isTrue, reason: name);
      final File moved = await old.rename(
        p.join(temp.path, 'renamed-${name.hashCode}.srt'),
      );
      expect(await isSpeechSubtitleFile(moved.path), isTrue, reason: name);
    }
  });

  test('派生稿跟着原稿：识别稿的派生是，人写稿的派生不是', () async {
    final File speech = write('s.srt', srt('識別'));
    await recordSpeechSubtitleFile(speech.path);
    final File human = write('h.srt', srt('手書き'));
    await inheritSpeechSubtitleFileOrigin(
      sourcePath: speech.path,
      derivedText: srt('識別・校正'),
    );
    await inheritSpeechSubtitleFileOrigin(
      sourcePath: human.path,
      derivedText: srt('手書き・校正'),
    );
    await inheritSpeechSubtitleFileOrigin(
      sourcePath: null,
      derivedText: srt('元なし'),
    );
    expect(
      await isSpeechSubtitleFile(write('s2.srt', srt('識別・校正')).path),
      isTrue,
    );
    expect(
      await isSpeechSubtitleFile(write('h2.srt', srt('手書き・校正')).path),
      isFalse,
    );
    expect(
      await isSpeechSubtitleFile(write('n.srt', srt('元なし')).path),
      isFalse,
    );
  });

  test('大到不可能是识别字幕的文件不读、不登记', () async {
    final File big = write('ep01.asr.srt', '');
    big.openSync(mode: FileMode.append)
      ..truncateSync(kMaxSpeechSubtitleBytes + 1)
      ..closeSync();
    expect(await isSpeechSubtitleFile(big.path), isFalse);
    expect(await isRecordedSpeechSubtitleFile(big.path), isFalse);
  });

  test('文件读不了时抛错，由调用方决定怎么算', () {
    expect(
      isSpeechSubtitleFile(p.join(temp.path, 'missing.srt')),
      throwsA(isA<FileSystemException>()),
    );
  });
}
