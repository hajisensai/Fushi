import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_models.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart';

/// 音频分析模型托管在本仓预发行（拍板 pr4211-model-hosting=b），不再访问第三方 Hugging Face 仓库。
void main() {
  test(
    'offline install verifies all files before publishing and preserves originals',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'music-analysis-',
      );
      addTearDown(() => root.delete(recursive: true));
      final Directory target = await Directory('${root.path}/models').create();
      final File first = await File('${root.path}/a.onnx').writeAsString('abc');
      final File second = await File(
        '${root.path}/b.onnx',
      ).writeAsString('abd');
      final File old = await File('${target.path}/a.onnx').writeAsString('old');
      const String digest =
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      const List<MusicAnalysisModelFile> files = <MusicAnalysisModelFile>[
        MusicAnalysisModelFile(
          fileName: 'a.onnx',
          expectedBytes: 3,
          sha256: digest,
        ),
        MusicAnalysisModelFile(
          fileName: 'b.onnx',
          expectedBytes: 3,
          sha256: digest,
        ),
      ];
      Future<void> install() => importMusicAnalysisModels(
        target,
        files,
        <String>[second.path, first.path],
      ).drain<void>();
      Future<void> expectInstalled(List<String> names) async {
        final List<FileSystemEntity> entries = await target
            .list(followLinks: false)
            .toList();
        expect(
          entries.map((FileSystemEntity entry) => entry.uri.pathSegments.last),
          unorderedEquals(names),
        );
        for (final FileSystemEntity entry in entries) {
          expect(entry, isA<File>());
        }
      }

      await expectLater(install(), throwsFormatException);
      expect(await old.readAsString(), 'old');
      await expectInstalled(const <String>['a.onnx']);
      expect(await second.readAsString(), 'abd');
      await second.writeAsString('abc');
      await install();
      expect(await old.readAsString(), 'abc');
      await expectInstalled(const <String>['a.onnx', 'b.onnx']);
      expect(await File('${target.path}/b.onnx').readAsString(), 'abc');
    },
  );

  tearDown(() => gitHubMirrorsEnabledReader = () => true);

  test('both models download from this repo\'s versioned prerelease', () {
    expect(
      kMusicAnalysisModelsReleaseTag,
      'music-analysis-models-$kMusicAnalysisModelsVersion',
    );
    for (final MusicAnalysisModelFile f in <MusicAnalysisModelFile>[
      kMusicBeatThisModel,
      kMusicHtdemucsModel,
    ]) {
      expect(
        f.url,
        'https://github.com/hajisensai/Fushi/releases/download/'
        '$kMusicAnalysisModelsReleaseTag/${f.fileName}',
      );
      expect(f.url, isNot(contains('huggingface')));
      expect(f.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    }
  });

  test('candidates: GitHub direct first, then the GitHub mirrors', () {
    gitHubMirrorsEnabledReader = () => true;
    final List<String> c = musicAnalysisModelUrlCandidates(kMusicBeatThisModel);
    expect(c.first, kMusicBeatThisModel.url);
    expect(c.length, 1 + kGitHubMirrorPrefixes.length);
    for (final String prefix in kGitHubMirrorPrefixes) {
      expect(c, contains('$prefix${kMusicBeatThisModel.url}'));
    }
    expect(c.toSet().length, c.length);
  });

  test('candidates: only GitHub direct when the user turned mirrors off', () {
    gitHubMirrorsEnabledReader = () => false;
    expect(musicAnalysisModelUrlCandidates(kMusicHtdemucsModel), <String>[
      kMusicHtdemucsModel.url,
    ]);
  });
}
