import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_coverage.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:test/test.dart';

MokuroBlock _block(String text, {double left = 0}) => MokuroBlock(
  rectangle: MokuroRect.fromLTRB(left, 0, left + 40, 100),
  isVertical: true,
  fontSize: 20,
  zIndex: 0,
  lines: <String>[text],
);

MangaScriptLine _line(
  int page,
  List<int> blocks, {
  CastLineKind kind = CastLineKind.spoken,
}) => MangaScriptLine(page: page, blocks: blocks, speaker: 'A', kind: kind);

void main() {
  group('mangaUncoveredKindOf', () {
    test('两个以上假名 / 汉字 / 韩文才像台词', () {
      expect(mangaUncoveredKindOf('元気？'), MangaUncoveredKind.speech);
      expect(mangaUncoveredKindOf('ドン'), MangaUncoveredKind.speech);
      expect(mangaUncoveredKindOf('안녕'), MangaUncoveredKind.speech);
      expect(mangaUncoveredKindOf('ッ'), MangaUncoveredKind.short);
      expect(mangaUncoveredKindOf('え？'), MangaUncoveredKind.short);
    });

    test('标点 / 数字 / 拉丁字母乱码是杂讯', () {
      expect(mangaUncoveredKindOf('……！？'), MangaUncoveredKind.symbols);
      expect(mangaUncoveredKindOf('ーー'), MangaUncoveredKind.symbols);
      expect(mangaUncoveredKindOf('123'), MangaUncoveredKind.digits);
      expect(mangaUncoveredKindOf('１２'), MangaUncoveredKind.digits);
      expect(mangaUncoveredKindOf('IIl'), MangaUncoveredKind.latin);
      expect(mangaUncoveredKindOf('ＯＫ!'), MangaUncoveredKind.latin);
    });
  });

  group('mangaScriptCoverage', () {
    // 第 0 页：块 0 进稿，块 1 台词漏了，块 2 页码，块 3 空白。
    // 第 1 页：已标注、一句都没有（标注判过没有要念的），但有一个台词块。
    // 第 2 页：没标注过（那是「没进稿的页」，不归这里管）。
    // 第 3 页：块 0 归进了一句「不读」类型的句子（标注判过它不念）。
    final List<List<MokuroBlock>> pages = <List<MokuroBlock>>[
      <MokuroBlock>[
        _block('おはよう', left: 0),
        _block('元気？', left: 200),
        _block('12', left: 400),
        _block('  ', left: 600),
      ],
      <MokuroBlock>[_block('待って！')],
      <MokuroBlock>[_block('ただいま')],
      <MokuroBlock>[_block('ドキドキ')],
    ];
    final MangaAudioScript script = MangaAudioScript(
      lines: <MangaScriptLine>[
        _line(0, <int>[0]),
        _line(3, <int>[0], kind: CastLineKind.skip),
      ],
      annotatedPages: <int>{0, 1, 3, 99},
    );

    test('只看已标注的页；进过稿（含不读类型）与空白的块不算', () {
      final MangaScriptCoverage c = mangaScriptCoverage(script, pages);
      expect(
        <int>[for (final MangaUncoveredPage p in c.pages) p.page],
        <int>[0, 1],
      );
      expect(c.blocks, 3);
      expect(c.speechBlocks, 2);
      expect(c.speechPages, <int>[0, 1]);
      final List<MangaUncoveredBlock> p0 = c.blocksOn(0);
      expect(
        <int>[for (final MangaUncoveredBlock b in p0) b.block],
        <int>[1, 2],
      );
      expect(p0.first.text, '元気？');
      expect(p0.first.kind, MangaUncoveredKind.speech);
      expect(p0.last.kind, MangaUncoveredKind.digits);
      expect(c.blocksOn(2), isEmpty);
    });

    test('页面印着的注音块跟着底本念，不算漏掉', () {
      // 竖排：底本「漢字」右侧紧贴一条细的假名注音。
      final List<List<MokuroBlock>> ruby = <List<MokuroBlock>>[
        <MokuroBlock>[
          MokuroBlock(
            rectangle: const MokuroRect.fromLTRB(100, 0, 140, 100),
            isVertical: true,
            fontSize: 40,
            zIndex: 0,
            lines: const <String>['漢字'],
          ),
          MokuroBlock(
            rectangle: const MokuroRect.fromLTRB(140, 0, 152, 100),
            isVertical: true,
            fontSize: 12,
            zIndex: 0,
            lines: const <String>['かんじ'],
          ),
        ],
      ];
      final MangaAudioScript s = MangaAudioScript(
        lines: <MangaScriptLine>[
          _line(0, <int>[0]),
        ],
        annotatedPages: <int>{0},
      );
      expect(mangaScriptCoverage(s, ruby).blocks, 0);
    });
  });
}
