import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_chapter_probe.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:test/test.dart';

/// ffprobe answers by input path; a path missing from [answers] fails with a
/// non-zero exit, [missingTool] makes every probe throw as if ffprobe were not
/// installed.
class _FakeProbe implements FfmpegBackend {
  _FakeProbe(this.answers, {this.missingTool = false});

  final Map<String, String> answers;
  final bool missingTool;
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '');

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async {
    calls.add(args);
    if (missingTool) throw const ProcessException('ffprobe', <String>[]);
    final String? out = answers[args.last];
    return out == null
        ? const FfmpegRunResult(returnCode: 1, output: '')
        : FfmpegRunResult(returnCode: 0, output: out);
  }

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '');
}

// Trimmed real ffprobe output for an .m4b with two chapters.
const String _m4b = '''
{
  "chapters": [
    {"id": 0, "time_base": "1/1000", "start": 0, "start_time": "0.000000",
     "end": 61500, "end_time": "61.500000", "tags": {"title": "Opening"}},
    {"id": 1, "time_base": "1/1000", "start": 61500, "start_time": "61.500000",
     "end": 120000, "end_time": "120.000000", "tags": {"title": "The Lake"}}
  ],
  "format": {"filename": "x.m4b", "duration": "120.000000",
             "tags": {"title": "A Quiet Book", "artist": "Someone"}}
}
''';

void main() {
  test('parses chapters, title tag and duration from ffprobe JSON', () {
    final AudioFileChapterSource source = parseFfprobeChapterSource(
      _m4b,
      fileName: 'x.m4b',
    );
    expect(source.fileName, 'x.m4b');
    expect(source.titleTag, 'A Quiet Book');
    expect(source.durationMs, 120000);
    expect(
      <(int, String?)>[
        for (final AudioChapterMarker m in source.markers) (m.startMs, m.title),
      ],
      <(int, String?)>[(0, 'Opening'), (61500, 'The Lake')],
    );
  });

  test('upper-case tag keys (Vorbis / Matroska) and missing pieces', () {
    final AudioFileChapterSource source = parseFfprobeChapterSource('''
{"chapters": [{"start_time": "5.0", "tags": {"TITLE": "Side B"}},
              {"start_time": "N/A"}],
 "format": {"tags": {"TITLE": "Album"}}}
''', fileName: 'b.ogg');
    expect(source.titleTag, 'Album');
    expect(source.durationMs, isNull);
    expect(source.markers.single.startMs, 5000);
    expect(source.markers.single.title, 'Side B');
  });

  test('garbage output gives the file name only', () {
    final AudioFileChapterSource source = parseFfprobeChapterSource(
      'not json',
      fileName: 'c.mp3',
    );
    expect(source.fileName, 'c.mp3');
    expect(source.markers, isEmpty);
    expect(source.durationMs, isNull);
  });

  test('probes every file in order; a failing file keeps its name', () async {
    final _FakeProbe probe = _FakeProbe(<String, String>{
      '/books/one/x.m4b': _m4b,
    });
    final List<AudioFileChapterSource> sources =
        await probeAudioFileChapterSources(<String>[
          '/books/one/x.m4b',
          '/books/one/broken.mp3',
        ], backend: probe);
    expect(sources.map((AudioFileChapterSource s) => s.fileName), <String>[
      'x.m4b',
      'broken.mp3',
    ]);
    expect(sources[0].markers, hasLength(2));
    expect(sources[1].markers, isEmpty);
    expect(probe.calls.first, containsAll(<String>['-show_chapters']));
  });

  test('no ffprobe on this host: no markers, no throw', () async {
    final List<AudioFileChapterSource> sources =
        await probeAudioFileChapterSources(<String>[
          '/books/a.mp3',
          '/books/b.mp3',
        ], backend: _FakeProbe(const <String, String>{}, missingTool: true));
    expect(sources.map((AudioFileChapterSource s) => s.fileName), <String>[
      'a.mp3',
      'b.mp3',
    ]);
    expect(
      sources.every((AudioFileChapterSource s) => s.markers.isEmpty),
      isTrue,
    );
  });
}
