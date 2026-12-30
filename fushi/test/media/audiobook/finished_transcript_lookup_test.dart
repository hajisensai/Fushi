import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/finished_transcript_lookup.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:path/path.dart' as p;

/// 只答「这种语言转完的字幕在哪」的转录服务。
class _Service implements AsrTranscriptionService {
  _Service(this.finished);

  final Map<AsrLanguage, String> finished;

  @override
  Future<String?> finishedSrtPath(
    List<String> audioPaths,
    AsrLanguage language, {
    List<AsrSegmentSpan>? segments,
  }) async => finished[language];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_transcripts'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String srt(String name, int year) {
    final File f = File(p.join(tmp.path, name))..writeAsStringSync(name);
    f.setLastModifiedSync(DateTime(year));
    return f.path;
  }

  test('各引擎、各语言里取最近转完的；指定语言只看那一种；没有为 null', () async {
    final String old = srt('ja.srt', 2020);
    final String recent = srt('en.srt', 2024);
    final List<AsrTranscriptionService> services = <AsrTranscriptionService>[
      _Service(<AsrLanguage, String>{AsrLanguage.japanese: old}),
      _Service(<AsrLanguage, String>{AsrLanguage.english: recent}),
    ];
    Future<FinishedTranscript?> find([AsrLanguage? language]) =>
        findFinishedTranscript(
          audioPaths: const <String>['a.m4a'],
          services: services,
          language: language,
        );
    expect(await find(), (srtPath: recent, language: AsrLanguage.english));
    expect(await find(AsrLanguage.japanese), (
      srtPath: old,
      language: AsrLanguage.japanese,
    ));
    expect(await find(AsrLanguage.korean), isNull);
  });
}
