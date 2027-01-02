import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:test/test.dart';

VideoSubtitleCandidate _candidate(String fileName, String language) =>
    _Candidate(
      providerId: 'p',
      remoteId: fileName,
      fileName: fileName,
      language: language,
      providerPriority: 0,
    );

class _Candidate extends VideoSubtitleCandidate {
  _Candidate({
    required super.providerId,
    required super.remoteId,
    required super.fileName,
    required super.language,
    required super.providerPriority,
  });
}

void main() {
  test('语言优先，同语言里偏好格式在前、别的格式在后；只排序不丢', () {
    List<String> order(SubtitleFormatChoice? format) => <String>[
      for (final VideoSubtitleCandidate c in rankSubtitleCandidates(
        <VideoSubtitleCandidate>[
          _candidate('en.ass', 'en'),
          _candidate('a.srt', 'ja'),
          _candidate('pack', 'ja'),
          _candidate('b.ASS', 'ja'),
          _candidate('c.ssa', 'ja'),
        ],
        language: 'ja',
        format: format,
      ))
        c.fileName,
    ];
    expect(order(SubtitleFormatChoice.ass), <String>[
      'b.ASS',
      'c.ssa',
      'pack',
      'a.srt',
      'en.ass',
    ]);
    expect(order(SubtitleFormatChoice.srt).first, 'a.srt');
    for (final SubtitleFormatChoice? none in <SubtitleFormatChoice?>[
      null,
      SubtitleFormatChoice.any,
    ]) {
      expect(order(none), <String>[
        'a.srt',
        'pack',
        'b.ASS',
        'c.ssa',
        'en.ass',
      ]);
    }
  });

  group('先找现成的，再识别', () {
    late SubtitleSearchLedger ledger;
    setUp(() => ledger = SubtitleSearchLedger());
    SubtitleRecognizeBlock? block({
      String? language = 'ja',
      SubtitleMissingChoice? remembered,
    }) => ledger.recognizeBlock('v', language, remembered: remembered);

    test('没搜过：固定选了识别、以前答过都不行', () {
      ledger.recordAnswer(<String>['v'], SubtitleMissingChoice.recognize);
      expect(
        block(remembered: SubtitleMissingChoice.recognize),
        SubtitleRecognizeBlock.notSearched,
      );
      // 搜的是别的语言也不算。
      ledger.recordSearch('v', 'zh', SubtitleSearchFinding.none);
      expect(block(), SubtitleRecognizeBlock.notSearched);
      expect(block(language: null), SubtitleRecognizeBlock.needsAnswer);
      expect(
        block(remembered: SubtitleMissingChoice.recognize),
        SubtitleRecognizeBlock.notSearched,
      );
    });

    test('搜的是别的语言：看过结果当面选了识别就放行，选先空着不放行', () {
      ledger
        ..recordSearch('v', 'zh', SubtitleSearchFinding.none)
        ..recordAnswer(<String>['v'], SubtitleMissingChoice.recognize);
      expect(block(), isNull);
      ledger.recordAnswer(<String>['v'], SubtitleMissingChoice.leave);
      expect(block(), SubtitleRecognizeBlock.notSearched);
    });

    test('搜过没有：固定选了识别就放行，没固定要问', () {
      ledger.recordSearch('v', 'ja', SubtitleSearchFinding.none);
      expect(block(), SubtitleRecognizeBlock.needsAnswer);
      expect(
        block(remembered: SubtitleMissingChoice.leave),
        SubtitleRecognizeBlock.needsAnswer,
      );
      expect(block(remembered: SubtitleMissingChoice.recognize), isNull);
      ledger.recordAnswer(<String>['v'], SubtitleMissingChoice.recognize);
      expect(block(), isNull);
    });

    test('有候选、没搜成：固定选项不算，要当面再答', () {
      for (final SubtitleSearchFinding finding in <SubtitleSearchFinding>[
        SubtitleSearchFinding.found,
        SubtitleSearchFinding.failed,
      ]) {
        ledger = SubtitleSearchLedger()..recordSearch('v', 'ja', finding);
        expect(
          block(remembered: SubtitleMissingChoice.recognize),
          SubtitleRecognizeBlock.needsAnswer,
        );
        ledger.recordAnswer(<String>['v'], SubtitleMissingChoice.recognize);
        expect(block(), isNull);
      }
    });

    test('答完又搜：结论没变回答还算，变了要重新问；选先空着就不放行', () {
      ledger
        ..recordSearch('v', 'ja', SubtitleSearchFinding.none)
        ..recordAnswer(<String>['v'], SubtitleMissingChoice.recognize)
        ..recordSearch('v', 'ja', SubtitleSearchFinding.none);
      expect(block(), isNull);
      ledger.recordSearch('v', 'ja', SubtitleSearchFinding.found);
      expect(block(), SubtitleRecognizeBlock.needsAnswer);
      ledger.recordAnswer(<String>['v'], SubtitleMissingChoice.leave);
      expect(
        block(remembered: SubtitleMissingChoice.recognize),
        SubtitleRecognizeBlock.needsAnswer,
      );
    });

    test('搜过哪几种语言：没限定的不算，别的视频不算', () {
      ledger
        ..recordSearch('v', null, SubtitleSearchFinding.none)
        ..recordSearch('v', 'zh-CN', SubtitleSearchFinding.none)
        ..recordSearch('w', 'en', SubtitleSearchFinding.none);
      expect(ledger.searchedLanguages('v'), <String>{'zh'});
    });

    test('绕过只管点名的那几集，能收回', () {
      ledger.skipSearch(<String>['v']);
      expect(block(), isNull);
      expect(
        ledger.recognizeBlock('w', 'ja', remembered: null),
        SubtitleRecognizeBlock.notSearched,
      );
      expect(ledger.undoSkipSearch(<String>['v', 'w']), <String>['v']);
      expect(block(), SubtitleRecognizeBlock.notSearched);
    });
  });
}
