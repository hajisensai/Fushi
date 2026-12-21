import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_unscripted.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

MokuroBlock _v(
  double l,
  double t,
  double r,
  double b,
  List<String> lines, {
  double fontSize = 40,
}) => MokuroBlock(
  rectangle: MokuroRect.fromLTRB(l, t, r, b),
  isVertical: true,
  fontSize: fontSize,
  zIndex: 0,
  lines: lines,
);

/// 竖排「CRYCHICじゃない」与它右侧的注音「クライシック」（同 manga_ruby_test 的夹具）。
final MokuroBlock _base = _v(600, 100, 640, 540, <String>['CRYCHICじゃない']);
final MokuroBlock _ruby = _v(642, 140, 660, 340, <String>[
  'クライシック',
], fontSize: 18);

/// 离得远的普通气泡。
MokuroBlock _bubble(double x, String text) =>
    _v(x, 100, x + 40, 300, <String>[text]);

final MokuroBlock _blank = _v(50, 600, 90, 700, <String>['  ', '']);

MangaScriptLine _line(int page, List<int> blocks, {String speaker = 'A'}) =>
    MangaScriptLine(
      page: page,
      blocks: blocks,
      speaker: speaker,
      kind: CastLineKind.spoken,
    );

void main() {
  group('mangaUnscriptedPages', () {
    test('有字没标过的页算；已标注的页不算，哪怕一句都没有', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_bubble(100, 'おはよう')],
        <MokuroBlock>[_bubble(100, 'ドーン')],
        <MokuroBlock>[_bubble(100, 'またね')],
      ];
      final MangaAudioScript script = MangaAudioScript(
        annotatedPages: <int>{1},
      );
      expect(mangaUnscriptedPages(script, pages), <int>[0, 2]);
    });

    test('没字的页、只有空白块的页不算', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        const <MokuroBlock>[],
        <MokuroBlock>[_blank],
        <MokuroBlock>[_blank, _bubble(100, 'ね')],
      ];
      expect(mangaUnscriptedPages(MangaAudioScript(), pages), <int>[2]);
    });

    test('没标过但块全被已有的句子占用的页不算；还剩一个就算', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_bubble(100, 'あ'), _bubble(300, 'い')],
        <MokuroBlock>[_bubble(100, 'う'), _bubble(300, 'え')],
      ];
      final MangaAudioScript script = MangaAudioScript(
        lines: <MangaScriptLine>[
          _line(0, <int>[0, 1]),
          _line(1, <int>[0]),
        ],
      );
      expect(mangaUnscriptedPages(script, pages), <int>[1]);
    });

    test('注音块单独剩下不算（底本进稿就按注音念）；底本没进稿才算', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_base, _ruby],
        <MokuroBlock>[_base, _ruby],
      ];
      final MangaAudioScript script = MangaAudioScript(
        lines: <MangaScriptLine>[
          _line(0, <int>[0]),
        ],
      );
      expect(mangaUnscriptedPages(script, pages), <int>[1]);
    });
  });

  group('fillMangaPagesByHand', () {
    test('每个该念的块一句：OCR 顺序、说话人不明、说出口、记为用户；注音跟底本', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_base, _bubble(100, 'うん'), _ruby, _blank],
      ];
      final MangaAudioScript script = MangaAudioScript();
      final MangaHandFill fill = fillMangaPagesByHand(script, pages, <int>[
        0,
      ], engineSignature: 'sig');
      expect(fill.linesByPage, <int, int>{0: 2});
      expect(fill.lines, 2);
      expect(
        <List<int>>[for (final MangaScriptLine l in script.lines) l.blocks],
        <List<int>>[
          <int>[0, 2],
          <int>[1],
        ],
      );
      for (final MangaScriptLine l in script.lines) {
        expect(l.speaker, kTtsUnknown);
        expect(l.kind, CastLineKind.spoken);
        expect(l.source, TtsCastSource.user);
      }
      expect(script.annotatedPages, <int>{0});
      expect(script.engineSignature, 'sig');
      expect(mangaUnscriptedPages(script, pages), isEmpty);
    });

    test('已被占用的块不再成句，补的句子排在该页已有句子之后、下一页之前', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_bubble(100, 'あ')],
        <MokuroBlock>[_bubble(100, 'い'), _bubble(300, 'う')],
        <MokuroBlock>[_bubble(100, 'え')],
      ];
      final MangaAudioScript script = MangaAudioScript(
        engineSignature: 'old',
        lines: <MangaScriptLine>[
          _line(0, <int>[0]),
          _line(1, <int>[1], speaker: 'B'),
          _line(2, <int>[0]),
        ],
        annotatedPages: <int>{0, 2},
      );
      final MangaHandFill fill = fillMangaPagesByHand(script, pages, <int>[
        1,
      ], engineSignature: 'new');
      expect(fill.linesByPage, <int, int>{1: 1});
      expect(
        <String>[for (final MangaScriptLine l in script.lines) l.lineId],
        <String>['p0b0', 'p1b1', 'p1b0', 'p2b0'],
      );
      expect(script.lineById('p1b1')!.speaker, 'B');
      // 已有签名不改。
      expect(script.engineSignature, 'old');
    });

    test('底本已进稿时它的注音不单成一句', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_base, _ruby, _bubble(100, 'そう')],
      ];
      final MangaAudioScript script = MangaAudioScript(
        lines: <MangaScriptLine>[
          _line(0, <int>[0]),
        ],
      );
      fillMangaPagesByHand(script, pages, <int>[0]);
      expect(
        <List<int>>[for (final MangaScriptLine l in script.lines) l.blocks],
        <List<int>>[
          <int>[0],
          <int>[2],
        ],
      );
    });

    test('整批：多页一起补，去重、忽略越界；没什么可补的页也记成已标注', () {
      final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
        <MokuroBlock>[_bubble(100, 'あ'), _bubble(300, 'い')],
        <MokuroBlock>[_blank],
        <MokuroBlock>[_bubble(100, 'う')],
      ];
      final MangaAudioScript script = MangaAudioScript();
      final MangaHandFill fill = fillMangaPagesByHand(script, pages, <int>[
        2,
        0,
        2,
        1,
        7,
        -1,
      ]);
      expect(fill.linesByPage, <int, int>{0: 2, 1: 0, 2: 1});
      expect(fill.pages, <int>[0, 1, 2]);
      expect(fill.filledPages, <int>[0, 2]);
      expect(fill.lines, 3);
      expect(script.annotatedPages, <int>{0, 1, 2});
      expect(
        <String>[for (final MangaScriptLine l in script.lines) l.lineId],
        <String>['p0b0', 'p0b1', 'p2b0'],
      );
      expect(script.engineSignature, isNull);
    });
  });
}
