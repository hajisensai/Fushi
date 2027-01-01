import 'dart:convert' show base64Decode;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_frame.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_runtime.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_avatar.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_config.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_illustrations.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_layout.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_messages.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/modes/cappella/cappella_visualizer.dart';

import '../visualizer_test_helpers.dart';
import '../../../../helpers/real_until.dart';

List<CappellaLine> _wordLines() =>
    buildCappellaLines(LyricVisualizerRuntime(sampleWordTimeline()).lines);

/// 无演唱者、每句都长于短句上限的行级时间轴（[n] 句，每句 2s，紧挨着）。
LyricTimeline _plainTimeline(int n) => LyricTimeline(
  format: 'lrc',
  lines: <LyricLine>[
    for (int i = 0; i < n; i++)
      LyricLine(
        startMs: i * 2000,
        endMs: i * 2000 + 2000,
        syllables: <LyricSyllable>[
          LyricSyllable(
            text: 'This is a fairly long lyric line number $i',
            startMs: i * 2000,
            endMs: i * 2000 + 2000,
          ),
        ],
      ),
  ],
);

ui.Image _solidImage(Color color) {
  final ui.PictureRecorder rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 8, 8), Paint()..color = color);
  final ui.Picture pic = rec.endRecording();
  final ui.Image img = pic.toImageSync(8, 8);
  pic.dispose();
  return img;
}

CappellaSceneConfig _sceneConfig(
  List<CappellaLine> lines, {
  bool motion = true,
  bool showEmo = true,
  CappellaAvatarSource avatarSource = CappellaAvatarSource.generated,
  CappellaImagePool? avatarPool,
  CappellaImagePool? emojiPool,
  FontWeight fontWeight = kCappellaBubbleFontWeight,
}) {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF6750A4),
    brightness: Brightness.dark,
  );
  final CappellaIntensityConfig cfg = cappellaIntensityConfig(
    LyricVisualizerIntensity.normal,
  );
  return CappellaSceneConfig(
    lines: lines,
    messages: buildCappellaMessages(
      lines: lines,
      titleText: 'Song',
      sequencing: cfg.sequencing,
      showEmo: showEmo,
      stickerPoolSize: emojiPool?.length ?? kCappellaStickerCount,
    ),
    intensity: cfg,
    palette: LyricVisualizerPalette.fromScheme(scheme),
    avatarSource: avatarSource,
    seed: 7,
    fontScale: 1,
    motionEnabled: motion,
    initials: const <CappellaSender, String>{},
    avatarPool: avatarPool,
    emojiPool: emojiPool,
    fontWeight: fontWeight,
  );
}

/// 1×1 PNG。
final Uint8List kTransparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

void main() {
  group('有声书说话人', () {
    // 0 旁白、1 认不出的台词、2 太郎、3 花子。
    const List<int> agents = <int>[0, 3, 3, 2, 0, 3];
    LyricTimeline book([String? phrase]) => LyricTimeline(
      format: 'audiobook',
      agents: const <LyricAgent>[
        LyricAgent(id: 'n'),
        LyricAgent(id: 'u'),
        LyricAgent(id: '太郎', name: '太郎'),
        LyricAgent(id: '花子', name: '花子'),
      ],
      lines: <LyricLine>[
        for (int i = 0; i < agents.length; i++)
          LyricLine(
            startMs: i * 2000,
            endMs: i * 2000 + 2000,
            agent: agents[i],
            syllables: <LyricSyllable>[
              LyricSyllable(
                text: phrase ?? 'せりふ$i',
                startMs: i * 2000,
                endMs: i * 2000 + 2000,
              ),
            ],
          ),
      ],
    );
    test('书中只显示当前角色明确匹配的表情，不随机补图', () {
      List<CappellaMessage> reactions(
        String text, {
        bool enabled = true,
        int agent = 3,
        BookMood image = BookMood.smile,
        Map<int, BookMood?> moods = const <int, BookMood?>{},
      }) =>
          buildCappellaMessages(
                lines: buildCappellaLines(
                  LyricVisualizerRuntime(book(text)).lines,
                ),
                titleText: 'book',
                sequencing: cappellaIntensityConfig(
                  LyricVisualizerIntensity.normal,
                ).sequencing,
                showEmo: enabled,
                stickerPoolSize: 2,
                leadAgents: const <int>{2},
                bookStickers: <BookReaction, int>{(agent, image): 1},
                lineMoods: moods,
              )
              .where((CappellaMessage m) => m.kind == CappellaMessageKind.emo)
              .toList();
      final CappellaMessage reaction = reactions('「うん、可愛い。」').single;
      expect(reaction.stickerIndex, 1);
      expect(reaction.line!.agent, 3);
      expect(reaction.activationStartMs, reaction.line!.endMs);
      expect(reactions('さすが仙台さん。'), isEmpty);
      expect(reactions('可愛くない'), isEmpty);
      expect(reactions('可愛い？'), isEmpty);
      expect(reactions('悲しい'), isEmpty);
      expect(reactions('ありがとう', agent: 7), isEmpty);
      expect(reactions('ありがとう', enabled: false), isEmpty);
      // 标注过的句子只认标注：盖过短句判断，对不上表情就不插；没有那张图的照旧不插。
      final CappellaMessage marked = reactions(
        'さすが仙台さん。',
        image: BookMood.angry,
        moods: const <int, BookMood?>{5: BookMood.angry},
      ).single;
      expect(marked.line!.source!.timelineIndex, 5);
      expect(
        reactions('さすが仙台さん。', moods: const <int, BookMood?>{5: BookMood.angry}),
        isEmpty,
      );
      expect(
        reactions(
          'ありがとう',
          moods: const <int, BookMood?>{1: null, 2: BookMood.sad, 5: null},
        ),
        isEmpty,
      );
      expect(BookMood.of('「あはは！」'), BookMood.laugh);
      expect(BookMood.of('寂しい'), BookMood.sad);
      expect(BookMood.of('むかつく'), BookMood.angry);
    });
    testWidgets('表情图解码后可见，切换到没有图的章节不残留', (WidgetTester tester) async {
      final FakeVisualizerClock clock = FakeVisualizerClock()
        ..positionMs = 4100;
      final LyricTimeline timeline = book('「可愛い」');
      Widget app(Map<BookReaction, ImageProvider> images) => MaterialApp(
        home: CappellaVisualizer(
          context:
              visualizerContextFor(
                cappellaVisualizerEntry,
                clock: clock,
                timeline: timeline,
              ).copyWith(
                leadAgents: const <int>{2},
                agentImages: BookPortraits(
                  const <int, ImageProvider>{},
                  images,
                ),
              ),
        ),
      );
      Iterable<String> stickers() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((CustomPaint p) => p.painter)
          .whereType<CappellaPainter>()
          .single
          .scene
          .visibleIds
          .where(
            (String id) =>
                id.startsWith('book-reaction-') || id.startsWith('emo-'),
          );
      final MemoryImage image = MemoryImage(kTransparentPng);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.runAsync(
        () => precacheImage(
          ResizeImage(
            image,
            width: 320,
            height: 320,
            policy: ResizeImagePolicy.fit,
          ),
          tester.element(find.byType(SizedBox).last),
        ),
      );
      await tester.pumpWidget(
        app(<BookReaction, ImageProvider>{(3, BookMood.smile): image}),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(stickers(), hasLength(1));
      await tester.pumpWidget(app(const <BookReaction, ImageProvider>{}));
      await tester.pump(const Duration(milliseconds: 600));
      expect(stickers(), isEmpty);
    });

    List<CappellaMessage> messagesOf(Set<int>? lead) => buildCappellaMessages(
      lines: buildCappellaLines(LyricVisualizerRuntime(book()).lines),
      titleText: 't',
      sequencing: cappellaIntensityConfig(
        LyricVisualizerIntensity.normal,
      ).sequencing,
      showEmo: false,
      stickerPoolSize: 0,
      leadAgents: lead,
      speakerNames: lead == null
          ? const <String>[]
          : const <String>['', '', '太郎', '花子'],
    ).skip(1).toList();

    test('指定的「我」在右、其余在左且头像按人固定；换人才标名字，旁白不标', () {
      final List<CappellaMessage> m = messagesOf(const <int>{2});
      expect(m.map((CappellaMessage x) => x.right), <bool>[
        false,
        false,
        false,
        true,
        false,
        false,
      ]);
      expect(m.map((CappellaMessage x) => x.speaker), <String?>[
        null,
        '花子',
        null,
        '太郎',
        null,
        '花子',
      ]);
      expect(m[1].sender, m[5].sender);
      expect(m[0].sender, isNot(m[1].sender));
    });

    test('一章多位主角都在右侧，各用各的头像；同一个人换边不换头像', () {
      final List<CappellaMessage> both = messagesOf(const <int>{2, 3});
      expect(both[1].right && both[3].right, isTrue);
      expect(both[0].right, isFalse);
      expect(both[1].sender, isNot(both[3].sender));
      expect(
        cappellaCoverCell(both[1].sender),
        isNot(cappellaCoverCell(both[3].sender)),
      );
      final CappellaSender left = messagesOf(const <int>{2})[1].sender;
      expect(cappellaCoverCell(left), cappellaCoverCell(both[1].sender));
    });

    test('合声的头像位里是每个人各一张脸，不超出头像位', () {
      final CappellaSender joint = cappellaSenderOfAgent(4, right: false);
      const Map<int, List<int>> members = <int, List<int>>{
        4: <int>[2, 3],
      };
      expect(cappellaFacesOf(joint, members).map(cappellaAgentOf), <int>[2, 3]);
      final CappellaSender solo = cappellaSenderOfAgent(2, right: true);
      expect(cappellaFacesOf(solo, members), <CappellaSender>[solo]);
      const Rect slot = Rect.fromLTWH(10, 20, 40, 40);
      expect(cappellaFaceRects(slot, 1), <Rect>[slot]);
      for (int n = 2; n <= kCappellaMaxFaces; n++) {
        final List<Rect> rects = cappellaFaceRects(slot, n);
        expect(rects, hasLength(n));
        for (final Rect r in rects) {
          expect(slot.inflate(1e-6).expandToInclude(r), slot.inflate(1e-6));
        }
      }
    });

    test('合声画出两个人各自的头像，点哪张就是谁', () {
      const Size size = Size(800, 600);
      final CappellaSceneConfig base = _sceneConfig(const <CappellaLine>[]);
      final List<CappellaLine> lines = buildCappellaLines(
        LyricVisualizerRuntime(
          LyricTimeline(
            format: 'audiobook',
            lines: const <LyricLine>[
              LyricLine(
                startMs: 0,
                endMs: 2000,
                agent: 4,
                syllables: <LyricSyllable>[
                  LyricSyllable(text: 'お邪魔します', startMs: 0, endMs: 2000),
                ],
              ),
            ],
          ),
        ).lines,
      );
      final CappellaScene scene = CappellaScene(
        CappellaSceneConfig(
          lines: lines,
          messages: buildCappellaMessages(
            lines: lines,
            titleText: 'Book',
            sequencing: base.intensity.sequencing,
            showEmo: false,
            stickerPoolSize: 0,
            leadAgents: const <int>{2},
          ),
          intensity: base.intensity,
          palette: base.palette,
          avatarSource: base.avatarSource,
          seed: base.seed,
          fontScale: 1,
          motionEnabled: false,
          initials: const <CappellaSender, String>{},
          agentMembers: const <int, List<int>>{
            4: <int>[2, 3],
          },
        ),
      );
      final ui.PictureRecorder rec = ui.PictureRecorder();
      scene.paint(
        Canvas(rec),
        size,
        const LyricVisualizerTick(timeMs: 1900, dt: 0, elapsed: 0),
      );
      rec.endRecording().dispose();
      final Set<int?> hit = <int?>{
        for (double x = 0; x < size.width; x += 4)
          for (double y = 0; y < size.height; y += 4)
            if (scene.avatarAt(Offset(x, y)) case final CappellaSender s)
              cappellaAgentOf(s),
      };
      expect(hit, containsAll(<int>[2, 3]));
      expect(hit, isNot(contains(4)));
    });

    test('歌曲（没有指定）照旧：先出场的在右，不标名字', () {
      final List<CappellaMessage> m = messagesOf(null);
      expect(m.first.right, isTrue);
      expect(m.any((CappellaMessage row) => row.standalone), isFalse);
      expect(m.every((CappellaMessage x) => x.speaker == null), isTrue);
    });

    test('标名字的一条在排版上多占一行名字的高度', () {
      final CappellaMessage named = messagesOf(const <int>{2})[1];
      final CappellaMessage plain = CappellaMessage(
        id: named.id,
        kind: named.kind,
        sender: named.sender,
        line: named.line,
      );
      double heightOf(CappellaMessage m) => cappellaEstimatedHeight(
        message: m,
        active: false,
        motion: cappellaIntensityConfig(LyricVisualizerIntensity.normal).motion,
        viewport: CappellaViewport.of(const Size(800, 600), 1),
        cache: CappellaMeasureCache(),
      );
      expect(heightOf(named) - heightOf(plain), kCappellaSpeakerHeight);
    });

    final List<LyricVisualizerIllustration> pics =
        <LyricVisualizerIllustration>[
          for (final int at in <int>[0, 4000, 99999])
            LyricVisualizerIllustration(
              id: at,
              atMs: at,
              image: MemoryImage(kTransparentPng),
              aspect: 0.7,
            ),
        ];

    test('插画独立显示、排在同一时刻那句前面；之后接着说的人重新标名字', () {
      final List<CappellaMessage> m = buildCappellaMessages(
        lines: buildCappellaLines(LyricVisualizerRuntime(book()).lines),
        titleText: 't',
        sequencing: cappellaIntensityConfig(
          LyricVisualizerIntensity.normal,
        ).sequencing,
        showEmo: false,
        stickerPoolSize: 0,
        leadAgents: const <int>{2},
        speakerNames: const <String>['', '', '太郎', '花子'],
        illustrations: pics,
      ).skip(1).toList();
      expect(
        m.map((CappellaMessage x) => x.illustration?.id ?? x.line!.text),
        <Object>[
          0,
          'せりふ0',
          'せりふ1',
          4000,
          'せりふ2',
          'せりふ3',
          'せりふ4',
          'せりふ5',
          99999,
        ],
      );
      expect(m.first.standalone, isTrue);
      expect(m[1].standalone, isTrue);
      expect(m[2].standalone, isFalse);
      expect(m[4].speaker, '花子', reason: '同一人被图隔开后重新标名字');
      expect(cappellaSentMessages(m, 3999, 1).length, 3);
      expect(cappellaSentMessages(m, 4000, 2).length, 5);
    });

    test('插画保持比例、不超过气泡宽与视口高的一部分', () {
      final CappellaViewport vp = CappellaViewport.of(const Size(800, 600), 1);
      for (final double aspect in <double>[0.3, 0.7, 1.4, 3]) {
        final Size s = cappellaIllustrationSize(aspect, vp);
        expect(s.width / s.height, closeTo(aspect, 0.03));
        expect(s.height, lessThanOrEqualTo(271));
        expect(s.width, lessThanOrEqualTo(vp.maxTextWidth));
      }
    });

    testWidgets('点插画看大图；点别处留给宿主；打码中的也画得出来', (WidgetTester tester) async {
      final FakeVisualizerClock clock = FakeVisualizerClock()..positionMs = 100;
      final List<int> opened = <int>[];
      int host = 0;
      Widget app(Set<int> locked) => MaterialApp(
        home: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => host++,
          child: CappellaVisualizer(
            context:
                visualizerContextFor(
                  cappellaVisualizerEntry,
                  clock: clock,
                  timeline: book(),
                ).copyWith(
                  leadAgents: const <int>{2},
                  illustrations: pics,
                  lockedIllustrations: locked,
                  onOpenIllustration: opened.add,
                ),
          ),
        ),
      );
      await tester.pumpWidget(app(const <int>{0}));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpWidget(app(const <int>{}));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      final CappellaPainter painter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((CustomPaint p) => p.painter)
          .whereType<CappellaPainter>()
          .single;
      Offset? hit;
      for (double y = 0; y < 600 && hit == null; y += 10) {
        if (painter.scene.illustrationAt(Offset(400, y)) == 0) {
          hit = Offset(400, y + 5);
        }
      }
      expect(hit, isNotNull);
      final Offset inside = hit!;
      expect(
        painter.scene.illustrationAt(Offset(200, inside.dy)),
        isNull,
        reason: '竖幅插画居中，不占左侧气泡位置',
      );
      for (
        double y = inside.dy;
        y < 600 && painter.scene.illustrationAt(Offset(400, y)) == 0;
        y += 8
      ) {
        for (double x = 0; x < 800; x += 8) {
          if (painter.scene.avatarAt(Offset(x, y)) != null) {
            fail('插画行不应命中头像 ($x, $y)');
          }
        }
      }
      await tester.tapAt(inside);
      expect(opened, <int>[0]);
      expect(host, 0);
      await tester.tapAt(const Offset(795, 595));
      expect(opened, <int>[0]);
      expect(host, 1);
      await tester.pumpWidget(const SizedBox());
    });

    test('字号倍数不封顶：气泡、头像、名字、时间戳一起按比例变', () {
      CappellaViewport at(double s) =>
          CappellaViewport.of(const Size(1600, 900), s);
      for (final double s in <double>[0.5, 1, 1.5, 2, 3]) {
        expect(at(s).baseFontSize, closeTo(18 * s, 1e-9));
        expect(at(s).avatarSize, closeTo(kCappellaAvatarSize * s, 1e-9));
        expect(at(s).timestampFontSize, closeTo(11 * s, 1e-9));
      }
      final CappellaViewport phone = CappellaViewport.of(
        const Size(390, 844),
        3,
      );
      expect(phone.avatarSize, lessThan(phone.panelWidth * 0.17));
      expect(
        phone.maxTextWidth + phone.avatarSize + kCappellaGap,
        lessThan(phone.panelWidth),
      );
    });

    test('放大到放不下两条时只留当前句', () {
      final List<CappellaMessage> m = messagesOf(null).take(3).toList();
      expect(cappellaFitMessages(m, 844, (_) => 500), hasLength(1));
      expect(cappellaFitMessages(m, 844, (_) => 320), hasLength(2));
    });

    testWidgets('点头像看大图、点字查词；点气泡空白留给宿主', (WidgetTester tester) async {
      for (final bool motion in <bool>[true, false]) {
        final FakeVisualizerClock clock = FakeVisualizerClock()
          ..positionMs = 100;
        final List<Widget> pictures = <Widget>[];
        final List<LyricVisualizerTextHit> hits = <LyricVisualizerTextHit>[];
        final LyricVisualizerLookupLink link = LyricVisualizerLookupLink();
        int host = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => host++,
              child: CappellaVisualizer(
                context:
                    visualizerContextFor(
                      cappellaVisualizerEntry,
                      clock: clock,
                      timeline: book(),
                    ).copyWith(
                      leadAgents: const <int>{2},
                      motion: motion,
                      onOpenPicture: pictures.add,
                      onLookup: hits.add,
                      lookupLink: link,
                    ),
              ),
            ),
          ),
        );
        // 走到第三句：前两句唱过（缩小），第三句是当前行（放大）。
        clock.positionMs = book().lines[2].endMs - 1;
        for (int i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final CappellaScene scene = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((CustomPaint p) => p.painter)
            .whereType<CappellaPainter>()
            .single
            .scene;
        final Map<String, Offset> chars = <String, Offset>{};
        Offset? avatar;
        for (double y = 0; y < 600; y += 3) {
          for (double x = 0; x < 800; x += 3) {
            final Offset at = Offset(x, y);
            if (scene.avatarAt(at) case final CappellaSender sender) {
              expect(cappellaAgentOf(sender), isNot(0));
              avatar ??= at + const Offset(1, 3);
            }
            final CappellaTextHit? hit = scene.textAt(at);
            if (hit == null) continue;
            expect(hit.rect.inflate(6).contains(at), isTrue);
            chars['${hit.text}#${hit.charIndex}'] = hit.rect.center;
          }
        }
        // 唱过的行与当前行，每个字都点得中。
        for (final String line in <String>['せりふ0', 'せりふ2']) {
          for (int i = 0; i < line.length; i++) {
            expect(chars.keys, contains('$line#$i'), reason: 'motion=$motion');
          }
        }
        expect(
          (chars['せりふ0#0']!.dx + chars['せりふ0#3']!.dx) / 2,
          closeTo(400, 4),
        );
        expect(chars['せりふ2#1']!.dx, lessThan(400));
        await tester.tapAt(chars['せりふ2#1']!);
        await tester.pump();
        expect(hits.single.text, 'せりふ2');
        expect(hits.single.charIndex, 1);
        expect(book().lines[hits.single.timelineIndex].text, 'せりふ2');
        expect(hits.single.globalRect.contains(chars['せりふ2#1']!), isTrue);
        await tester.tapAt(avatar!);
        await tester.pump();
        expect(pictures, hasLength(1));
        expect(host, 0);
        await tester.tapAt(const Offset(795, 595));
        await tester.pump();
        expect(host, 1);
        // 查词弹窗开着时宿主转交的落点（BUG-6783）：点中字才查，气泡内外的空白都不查。
        hits.clear();
        expect(link.lookupAt(chars['せりふ2#2']!), isTrue);
        expect(hits.single.text, 'せりふ2');
        expect(hits.single.charIndex, 2);
        final Rect last = hits.single.globalRect;
        hits.clear();
        expect(link.lookupAt(last.topCenter - const Offset(0, 6)), isFalse);
        expect(link.lookupAt(const Offset(795, 595)), isFalse);
        expect(link.lookupAt(avatar), isFalse);
        expect(hits, isEmpty);
        // 查到词之后宿主送回的高亮：画在这几个字后面，返回整个词的外框（摆弹窗用）。
        final LyricVisualizerTextMark mark = LyricVisualizerTextMark(
          timelineIndex: book().lines.indexWhere(
            (LyricLine l) => l.text == 'せりふ2',
          ),
          start: 1,
          end: 3,
        );
        final Finder canvas = find.byWidgetPredicate(
          (Widget w) => w is CustomPaint && w.painter is CappellaPainter,
        );
        PaintPattern marked(Rect rect) => paints
          ..something(
            (Symbol method, List<dynamic> args) =>
                method == #drawRRect &&
                ((args[0] as RRect).width - rect.width).abs() <
                    rect.width / 2 &&
                ((args[1] as Paint).color.a - kCappellaLookupMarkOpacity)
                        .abs() <
                    0.05,
          );
        final Rect word = link.markLookup(mark)!;
        await tester.pump();
        expect(word.contains(chars['せりふ2#1']!), isTrue);
        expect(word.contains(chars['せりふ2#2']!), isTrue);
        expect(word.contains(chars['せりふ2#0']!), isFalse);
        expect(word.contains(chars['せりふ2#3']!), isFalse);
        expect(canvas, marked(word));
        expect(link.markLookup(null), isNull);
        await tester.pump();
        expect(canvas, isNot(marked(word)));
        await tester.pumpWidget(const SizedBox());
        expect(link.markLookup(mark), isNull, reason: '卸载即撤');
        expect(link.lookupAt(chars['せりふ2#2']!), isFalse, reason: '卸载即撤');
      }
    });

    test('发送者认得出是哪位说话人；歌曲的发送者不是', () {
      final List<CappellaMessage> m = messagesOf(const <int>{2});
      expect(m.map((CappellaMessage x) => cappellaAgentOf(x.sender)), agents);
      for (final CappellaMessage x in messagesOf(null)) {
        expect(cappellaAgentOf(x.sender), isNull);
      }
    });

    testWidgets('设了头像的说话人画自己的图，没设的画自动头像', (WidgetTester tester) async {
      await tester.runAsync(() async {
        const Rect rect = Rect.fromLTWH(0, 0, 40, 40);
        final ui.PictureRecorder red = ui.PictureRecorder();
        Canvas(red).drawColor(const Color(0xFFFF0000), BlendMode.src);
        final ui.Image own = await red.endRecording().toImage(8, 8);
        Future<List<int>> centerOf(ui.Image? image) async {
          final ui.PictureRecorder r = ui.PictureRecorder();
          paintCappellaAvatar(
            Canvas(r),
            rect,
            source: CappellaAvatarSource.generated,
            sender: messagesOf(const <int>{2})[1].sender,
            seed: 1,
            palette: LyricVisualizerPalette.fromScheme(
              const ColorScheme.dark(),
            ),
            opacity: 1,
            own: image,
          );
          final ui.Image out = await r.endRecording().toImage(40, 40);
          final ByteData px = (await out.toByteData())!;
          out.dispose();
          return px.buffer.asUint8List((20 * 40 + 20) * 4, 4).toList();
        }

        expect(await centerOf(own), <int>[255, 0, 0, 255]);
        expect(await centerOf(null), isNot(<int>[255, 0, 0, 255]));
        own.dispose();
      });
    });

    testWidgets('逐帧画出来不抛异常', (WidgetTester tester) async {
      final FakeVisualizerClock clock = FakeVisualizerClock();
      final LyricVisualizerContext c = visualizerContextFor(
        cappellaVisualizerEntry,
        clock: clock,
        timeline: book(),
      ).copyWith(leadAgents: const <int>{2, 3});
      await tester.pumpWidget(
        MaterialApp(home: CappellaVisualizer(context: c)),
      );
      for (final int ms in <int>[100, 2500, 6500, 11000]) {
        clock.positionMs = ms;
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('lines', () {
    test('render end reads the shared render hints', () {
      final LyricVisualizerRuntime rt = LyricVisualizerRuntime(
        sampleWordTimeline(),
      );
      final List<CappellaLine> lines = buildCappellaLines(rt.lines);
      // 歌词行：直接用 runtime 的 renderEndMs。
      expect(lines[0].renderEndMs, rt.lines[0].renderEndMs);
      expect(cappellaRenderHintsOf(lines[0]), rt.lines[0].renderHints);
      // 间奏行：按同一公式现算（1s 行 → 1.24s，folia normal 过渡）。
      for (final CappellaLine l in lines.where(
        (CappellaLine l) => l.isInterlude,
      )) {
        expect(
          l.renderEndMs,
          LyricVisualizerRenderHints.of(
            startMs: l.startMs,
            endMs: l.endMs,
          ).renderEndMs,
        );
      }
      expect(
        LyricVisualizerRenderHints.of(startMs: 0, endMs: 1000).renderEndMs,
        1240,
      );
      expect(cappellaIsNormalTiming(lines[0]), isTrue);
    });

    test('long gaps get an interlude line, glyphs are trimmed', () {
      final List<CappellaLine> lines = _wordLines();
      expect(lines.map((CappellaLine l) => l.text).toList(), <String>[
        '夜空に光',
        'Hello bright world',
        kCappellaInterludeText,
        'また会おう',
      ]);
      expect(lines[2].isInterlude, isTrue);
      expect(lines[2].startMs, 4850);
      expect(lines[2].endMs, 11950);
      expect(lines[2].chars, hasLength(6));
      expect(lines[1].chars.length, 'Hello bright world'.length);
      expect(lines.map((CappellaLine l) => l.index), <int>[0, 1, 2, 3]);
    });

    test('a late first line gets a leading interlude', () {
      final List<CappellaLine> lines = buildCappellaLines(
        LyricVisualizerRuntime(
          const LyricTimeline(
            format: 'lrc',
            lines: <LyricLine>[
              LyricLine(
                startMs: 10000,
                endMs: 12000,
                syllables: <LyricSyllable>[
                  LyricSyllable(text: 'late', startMs: 10000, endMs: 12000),
                ],
              ),
            ],
          ),
        ).lines,
      );
      expect(lines, hasLength(2));
      expect(lines.first.isInterlude, isTrue);
      expect(lines.first.startMs, 500);
      expect(lines.first.endMs, 9500);
    });

    test('active line keeps the latest line until its render end', () {
      final List<CappellaLine> lines = _wordLines();
      expect(cappellaActiveLineIndexAt(lines, 500), -1);
      expect(cappellaActiveLineIndexAt(lines, 1100), 0);
      expect(cappellaActiveLineIndexAt(lines, 3600), 1);
      expect(cappellaActiveLineIndexAt(lines, 8000), 2);
      expect(cappellaActiveLineIndexAt(lines, 12300), 3);
      expect(cappellaActiveLineIndexAt(lines, 30000), -1);
      expect(cappellaVisibleLineIndexAt(lines, 30000), 3);
    });
  });

  group('messages', () {
    final CappellaSequencing seq = cappellaIntensityConfig(
      LyricVisualizerIntensity.normal,
    ).sequencing;

    test('TTML agents become stable senders: first agent on the right', () {
      final Map<int, CappellaSender>? senders = cappellaAgentSenders(
        _wordLines(),
      );
      expect(senders, isNotNull);
      expect(senders![0], const CappellaSender(right: true, avatarIndex: 8));
      expect(senders[1], const CappellaSender(right: false, avatarIndex: 0));

      final List<CappellaMessage> msgs = buildCappellaMessages(
        lines: _wordLines(),
        titleText: 'Song',
        sequencing: seq,
        showEmo: true,
        stickerPoolSize: kCappellaStickerCount,
      );
      expect(msgs.first.kind, CappellaMessageKind.title);
      final List<CappellaMessage> lyric = msgs
          .where((CappellaMessage m) => m.kind == CappellaMessageKind.lyric)
          .toList();
      expect(lyric.first.right, isTrue);
      expect(lyric[1].right, isFalse);
    });

    test('interludes become stickers only when stickers are on', () {
      List<CappellaMessage> build(bool emo) => buildCappellaMessages(
        lines: _wordLines(),
        titleText: 'Song',
        sequencing: seq,
        showEmo: emo,
        stickerPoolSize: kCappellaStickerCount,
      );
      final CappellaMessage withEmo = build(
        true,
      ).firstWhere((CappellaMessage m) => m.line?.isInterlude ?? false);
      expect(withEmo.kind, CappellaMessageKind.emo);
      expect(withEmo.activationStartMs, 4850);
      expect(withEmo.activationEndMs, greaterThan(4850));
      final CappellaMessage without = build(
        false,
      ).firstWhere((CappellaMessage m) => m.line?.isInterlude ?? false);
      expect(without.kind, CappellaMessageKind.lyric);
      expect(without.displayText, kCappellaInterludeText);
    });

    test('sequencing is deterministic and forces the right side', () {
      final List<CappellaLine> lines = buildCappellaLines(
        LyricVisualizerRuntime(_plainTimeline(100)).lines,
      );
      List<CappellaMessage> build() => buildCappellaMessages(
        lines: lines,
        titleText: 'Song',
        sequencing: seq,
        showEmo: false,
        stickerPoolSize: kCappellaStickerCount,
      );
      final List<CappellaMessage> a = build();
      final List<CappellaMessage> b = build();
      expect(
        a.map((CappellaMessage m) => (m.id, m.sender)).toList(),
        b.map((CappellaMessage m) => (m.id, m.sender)).toList(),
      );
      // 每 5 句强制一句右侧（下标 4、9）。
      expect(
        a[1 + 4].sender,
        const CappellaSender(right: true, avatarIndex: 8),
      );
      expect(
        a[1 + 9].sender,
        const CappellaSender(right: true, avatarIndex: 8),
      );
      // 左侧发送者头像下标依次递增。
      final List<int> leftAvatars = <int>[
        for (final CappellaMessage m in a)
          if (m.kind == CappellaMessageKind.lyric && !m.right)
            m.sender.avatarIndex,
      ];
      expect(leftAvatars, contains(kCappellaRightAvatarIndex + 1));
      expect(a.any((CappellaMessage row) => row.standalone), isFalse);
      for (int i = 1; i < leftAvatars.length; i++) {
        expect(leftAvatars[i], greaterThanOrEqualTo(leftAvatars[i - 1]));
      }
    });

    test('random reactions respect the cap', () {
      final List<CappellaLine> lines = buildCappellaLines(
        LyricVisualizerRuntime(_plainTimeline(48)).lines,
      );
      final CappellaSequencing chaotic = cappellaIntensityConfig(
        LyricVisualizerIntensity.chaotic,
      ).sequencing;
      final List<CappellaMessage> msgs = buildCappellaMessages(
        lines: lines,
        titleText: 'Song',
        sequencing: chaotic,
        showEmo: true,
        stickerPoolSize: kCappellaStickerCount,
      );
      final int reactions = msgs
          .where((CappellaMessage m) => m.id.startsWith('emo-reaction'))
          .length;
      expect(reactions, lessThanOrEqualTo((48 / 6).floor()));
      for (final CappellaMessage m in msgs.where(
        (CappellaMessage m) => m.id.startsWith('emo-reaction'),
      )) {
        expect(m.activationStartMs, m.line!.endMs);
      }
      // 平静档不插表情回复。
      final List<CappellaMessage> calm = buildCappellaMessages(
        lines: lines,
        titleText: 'Song',
        sequencing: cappellaIntensityConfig(
          LyricVisualizerIntensity.calm,
        ).sequencing,
        showEmo: true,
        stickerPoolSize: kCappellaStickerCount,
      );
      expect(
        calm.where((CappellaMessage m) => m.kind == CappellaMessageKind.emo),
        isEmpty,
      );
    });

    test('no lyrics: title plus a sticker', () {
      final List<CappellaMessage> msgs = buildCappellaMessages(
        lines: const <CappellaLine>[],
        titleText: 'Song',
        sequencing: seq,
        showEmo: true,
        stickerPoolSize: kCappellaStickerCount,
      );
      expect(msgs.map((CappellaMessage m) => m.kind), <CappellaMessageKind>[
        CappellaMessageKind.title,
        CappellaMessageKind.emo,
      ]);
    });

    test('message state and sent filtering', () {
      final List<CappellaLine> lines = _wordLines();
      final List<CappellaMessage> msgs = buildCappellaMessages(
        lines: lines,
        titleText: 'Song',
        sequencing: seq,
        showEmo: true,
        stickerPoolSize: kCappellaStickerCount,
      );
      final CappellaMessage first = msgs[1];
      expect(
        cappellaMessageState(first, 1100, 0, 0),
        CappellaMessageState.active,
      );
      expect(
        cappellaMessageState(first, 3600, 1, 1),
        CappellaMessageState.passed,
      );
      // BUG-6867：句间空隙没有当前行，唱过的仍是 passed，只有最新一句回到 idle。
      expect(
        cappellaMessageState(first, 3600, -1, 1),
        CappellaMessageState.passed,
      );
      expect(
        cappellaMessageState(first, 3600, -1, 0),
        CappellaMessageState.idle,
      );
      expect(
        cappellaMessageState(msgs.first, 3600, 1, 1),
        CappellaMessageState.idle,
      );
      expect(cappellaSentMessages(msgs, 500, -1), hasLength(1));
      expect(cappellaSentMessages(msgs, 3600, 1), hasLength(3));
    });

    test('fit keeps the newest messages within the height budget', () {
      final List<CappellaMessage> msgs = <CappellaMessage>[
        for (int i = 0; i < 30; i++)
          CappellaMessage(
            id: '$i',
            kind: CappellaMessageKind.title,
            text: '$i',
            sender: const CappellaSender(right: true, avatarIndex: 8),
          ),
      ];
      // 可用高度 = 720 - 240 = 480；每条 100 → 4 条。
      final List<CappellaMessage> fit = cappellaFitMessages(
        msgs,
        720,
        (_) => 100,
      );
      expect(fit.map((CappellaMessage m) => m.id), <String>[
        '26',
        '27',
        '28',
        '29',
      ]);
      // 超出预算也留两条；两条连屏幕都放不下时只留最新一条（不把当前句挤出去）。
      expect(cappellaFitMessages(msgs, 720, (_) => 300), hasLength(2));
      expect(cappellaFitMessages(msgs, 720, (_) => 1000), hasLength(1));
      // 最多 20 条。
      expect(cappellaFitMessages(msgs, 100000, (_) => 1), hasLength(20));
    });
  });

  group('reveal', () {
    test('per-character reveal, lookahead and timestamp readiness', () {
      final CappellaLine line = _wordLines().first; // 夜 空 に 光
      final CappellaRevealPlan plan = cappellaRevealPlan(line);
      expect(plan.characters, <String>['夜', '空', 'に', '光']);
      expect(plan.revealMs, <int>[1000, 1300, 1600, 1800]);
      expect(plan.fadeMs, <int>[300, 300, 200, 1400]);
      expect(plan.bubbleTargetMs, <int>[800, 1100, 1400, 1600]);
      expect(plan.timestampReadyMs, 3200);
      expect(cappellaCharCountAt(plan.revealMs, 999), 0);
      expect(cappellaCharCountAt(plan.revealMs, 1000), 1);
      expect(cappellaCharCountAt(plan.revealMs, 1700), 3);
      expect(cappellaCharCountAt(plan.revealMs, 99999), 4);
    });

    test('line-level lyrics are interpolated evenly', () {
      final CappellaLine line = buildCappellaLines(
        LyricVisualizerRuntime(sampleLineTimeline()).lines,
      ).first;
      final CappellaRevealPlan plan = cappellaRevealPlan(line);
      expect(plan.characters.length, 7);
      for (int i = 1; i < plan.revealMs.length; i++) {
        expect(plan.revealMs[i], greaterThan(plan.revealMs[i - 1]));
      }
      expect(plan.revealMs.first, 500);
    });

    test('timestamp format', () {
      expect(cappellaFormatTimestamp(0), '0:00');
      expect(cappellaFormatTimestamp(65400), '1:05');
      expect(cappellaFormatTimestamp(-5), '0:00');
    });
  });

  group('layout', () {
    test('viewport sizing follows folia breakpoints', () {
      final CappellaViewport narrow = CappellaViewport.of(
        const Size(390, 844),
        1,
      );
      expect(narrow.padX, 16);
      expect(narrow.maxTextWidth, 223);
      expect(narrow.baseFontSize, 18);
      final CappellaViewport wide = CappellaViewport.of(
        const Size(1280, 720),
        2,
      );
      expect(wide.padX, 56);
      expect(wide.panelWidth, 896);
      // 200%：folia 在 26 封顶，这里如实放大；头像放大的 40 从文字宽里让出来。
      expect(wide.maxTextWidth, 513);
      expect(wide.baseFontSize, 36);
    });

    testWidgets('prefix bubble sizes grow and wrap within the max width', (
      WidgetTester tester,
    ) async {
      final CappellaMeasureCache cache = CappellaMeasureCache();
      final CappellaLine line = buildCappellaLines(
        LyricVisualizerRuntime(sampleLineTimeline()).lines,
      )[1];
      final CappellaMotion motion = cappellaIntensityConfig(
        LyricVisualizerIntensity.normal,
      ).motion;
      final CappellaBubbleStyle style = CappellaBubbleStyle.of(
        message: CappellaMessage(
          id: 'x',
          kind: CappellaMessageKind.lyric,
          sender: const CappellaSender(right: false, avatarIndex: 0),
          line: line,
        ),
        active: true,
        baseFontSize: 18,
        motion: motion,
      );
      final CappellaBubbleMetrics m = cache.metricsFor(line, style, 223);
      expect(m.sizes, hasLength(line.chars.length + 1));
      expect(identical(cache.metricsFor(line, style, 223), m), isTrue);
      final double maxW = 223 + style.padX * 2 + 2;
      for (final Size s in m.sizes) {
        expect(s.width, lessThanOrEqualTo(maxW + 1));
      }
      expect(m.full.height, greaterThan(m.sizes[1].height));
      expect(m.targetAt(0), m.sizes.first);
      expect(m.targetAt(999999), m.full);
    });

    test('bubble colors keep readable text', () {
      final LyricVisualizerPalette p = LyricVisualizerPalette.fromScheme(
        ColorScheme.fromSeed(
          seedColor: const Color(0xFFFFEB3B),
          brightness: Brightness.light,
        ),
      );
      for (final CappellaSender s in const <CappellaSender>[
        CappellaSender(right: true, avatarIndex: 8),
        CappellaSender(right: false, avatarIndex: 0),
        CappellaSender(right: false, avatarIndex: 4),
      ]) {
        final CappellaBubbleColors c = cappellaBubbleColors(s, p);
        expect(c.text, isNot(c.background));
      }
    });

    test('generated avatars: left senders never reuse the right avatar', () {
      for (int seed = 0; seed < 20; seed++) {
        final int right = cappellaGeneratedAvatarIndex(
          const CappellaSender(right: true, avatarIndex: 8),
          seed,
        );
        for (int i = 0; i < 12; i++) {
          final int left = cappellaGeneratedAvatarIndex(
            CappellaSender(right: false, avatarIndex: i),
            seed,
          );
          expect(left, isNot(right));
          expect(left, inInclusiveRange(0, kCappellaGeneratedAvatarCount - 1));
        }
      }
      expect(
        cappellaCoverCell(const CappellaSender(right: false, avatarIndex: 6)),
        3,
      );
      expect(cappellaAvatarInitial(' alice '), 'A');
      expect(cappellaAvatarInitial(''), isNull);
    });

    test('spring settles on its target', () {
      final CappellaSpringValue s = CappellaSpringValue(1);
      const CappellaSpring spring = CappellaSpring(
        stiffness: 340,
        damping: 28,
        mass: 0.72,
      );
      for (int i = 0; i < 120; i++) {
        s.step(1.12, 1 / 60, spring);
      }
      expect(s.x, closeTo(1.12, 1e-3));
      final CappellaTweenValue tw = CappellaTweenValue(10);
      tw.retarget(20, 0, 0.2);
      expect(tw.valueAt(0), 10);
      expect(tw.valueAt(0.1), inExclusiveRange(10, 20));
      expect(tw.valueAt(0.2), 20);
    });
  });

  group('custom packs', () {
    test('stable pool pick: right fixed, left rotates over the rest', () {
      const CappellaSender right = CappellaSender(
        right: true,
        avatarIndex: kCappellaRightAvatarIndex,
      );
      final int r = cappellaStablePoolIndex(5, right, 7);
      expect(r, inInclusiveRange(0, 4));
      final Set<int> left = <int>{
        for (int i = 0; i < 4; i++)
          cappellaStablePoolIndex(
            5,
            CappellaSender(right: false, avatarIndex: i),
            7,
          ),
      };
      expect(left, isNot(contains(r)));
      expect(left, hasLength(4));
      expect(cappellaStablePoolIndex(1, right, 7), 0);
      expect(
        cappellaGeneratedAvatarIndex(right, 7),
        cappellaStablePoolIndex(kCappellaGeneratedAvatarCount, right, 7),
      );
    });

    test('custom sources fall back when the pack is empty', () {
      final LyricVisualizerTuning custom =
          LyricVisualizerTuning(cappellaTunings, const <String, Object?>{
            kCappellaTuningAvatarSource: 'custom',
            kCappellaTuningEmojiSource: 'custom',
          });
      expect(
        cappellaEffectiveAvatarSource(custom, 0),
        CappellaAvatarSource.cover,
      );
      expect(
        cappellaEffectiveAvatarSource(custom, 3),
        CappellaAvatarSource.custom,
      );
      expect(cappellaUsesCustomEmoji(custom, 0), isFalse);
      expect(cappellaUsesCustomEmoji(custom, 2), isTrue);
      final LyricVisualizerTuning defaults = LyricVisualizerTuning.defaults(
        cappellaTunings,
      );
      expect(cappellaUsesCustomEmoji(defaults, 5), isFalse);
      // 素材包参数只在选了自定义时显示。
      final LyricVisualizerTuningSpec pack = cappellaTunings.firstWhere(
        (LyricVisualizerTuningSpec s) => s.key == kCappellaTuningEmojiPack,
      );
      expect(pack, isA<LyricVisualizerAssetPackSpec>());
      expect(pack.visibleWhen!(defaults), isFalse);
      expect(pack.visibleWhen!(custom), isTrue);
      expect(
        cappellaTunings.map((LyricVisualizerTuningSpec s) => s.key),
        isNot(contains('intensity')),
      );
      expect(
        cappellaVisualizerEntry.backgroundFor(defaults),
        LyricVisualizerBackgroundRequest.selected,
      );
    });

    testWidgets('scene paints custom avatars, custom emoji and theme weight', (
      WidgetTester tester,
    ) async {
      final ui.Image a = _solidImage(const Color(0xFFFF0000));
      final ui.Image b = _solidImage(const Color(0xFF00FF00));
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final CappellaScene scene = CappellaScene(
        _sceneConfig(
          _wordLines(),
          avatarSource: CappellaAvatarSource.custom,
          avatarPool: CappellaFixedImagePool(<ui.Image?>[a, null]),
          emojiPool: CappellaFixedImagePool(<ui.Image?>[b]),
          fontWeight: FontWeight.w700,
        ),
      );
      addTearDown(scene.dispose);
      for (final int t in <int>[0, 1500, 3600, 8000, 12500]) {
        final LyricVisualizerTick tick = LyricVisualizerTick(
          timeMs: t,
          elapsed: t / 1000,
        );
        scene.advance(const Size(1280, 720), tick);
        final ui.PictureRecorder rec = ui.PictureRecorder();
        scene.paint(Canvas(rec), const Size(1280, 720), tick);
        rec.endRecording().dispose();
      }
      expect(scene.visibleIds, isNotEmpty);
    });

    testWidgets('asset pack lists and decodes images from the store', (
      WidgetTester tester,
    ) async {
      final Directory root = Directory.systemTemp.createTempSync('cappella_');
      addTearDown(() => root.deleteSync(recursive: true));
      final CappellaAssetPack pack = CappellaAssetPack(
        openStore: () async => LyricVisualizerAssetStore(root),
      );
      addTearDown(pack.dispose);
      await tester.runAsync(() async {
        final ui.Image img = _solidImage(const Color(0xFF0000FF));
        final ByteData? png = await img.toByteData(
          format: ui.ImageByteFormat.png,
        );
        img.dispose();
        final Directory dir = Directory('${root.path}/cappella/emoji')
          ..createSync(recursive: true);
        File(
          '${dir.path}/0000_smile.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
        pack.load('emoji');
        await untilReal(
          () => pack.imageAt(0) != null,
          what: 'pack.imageAt(0) != null',
        );
      });
      expect(pack.length, 1);
      expect(pack.imageAt(0), isNotNull);
      pack.load(null);
      expect(pack.length, 0);
    });
  });

  group('scene', () {
    testWidgets('visible messages follow the song and old rows scroll off', (
      WidgetTester tester,
    ) async {
      final CappellaScene scene = CappellaScene(
        _sceneConfig(
          buildCappellaLines(LyricVisualizerRuntime(_plainTimeline(30)).lines),
          showEmo: false,
        ),
      );
      addTearDown(scene.dispose);
      const Size size = Size(390, 844);
      scene.advance(size, const LyricVisualizerTick(timeMs: 0, elapsed: 0));
      expect(scene.visibleIds.first, 'title');
      expect(scene.visibleIds, hasLength(2));
      scene.advance(
        size,
        const LyricVisualizerTick(timeMs: 50000, elapsed: 0.5),
      );
      expect(scene.visibleIds, isNot(contains('title')));
      expect(scene.visibleIds.last, 'line-50000-25');
      expect(scene.visibleIds.length, greaterThanOrEqualTo(2));
    });

    testWidgets('BUG-6867 顺着播时滚走的消息不再回来；往回跳才重新出现', (WidgetTester tester) async {
      // 长短句交替、句间留 0.9s 空隙：唱完缩小、换成短句都会空出高度。
      final LyricTimeline timeline = LyricTimeline(
        format: 'lrc',
        lines: <LyricLine>[
          for (int i = 0; i < 24; i++)
            LyricLine(
              startMs: i * 3000,
              endMs: i * 3000 + 2100,
              syllables: <LyricSyllable>[
                LyricSyllable(
                  text: i.isEven
                      ? 'This is a fairly long lyric line that wraps, number $i'
                      : 'Short $i',
                  startMs: i * 3000,
                  endMs: i * 3000 + 2100,
                ),
              ],
            ),
        ],
      );
      for (final Size size in const <Size>[Size(390, 844), Size(1280, 720)]) {
        final CappellaScene scene = CappellaScene(
          _sceneConfig(
            buildCappellaLines(LyricVisualizerRuntime(timeline).lines),
          ),
        );
        addTearDown(scene.dispose);
        final Set<String> gone = <String>{};
        List<String> before = const <String>[];
        for (int t = 0; t <= 72000; t += 50) {
          scene.advance(
            size,
            LyricVisualizerTick(timeMs: t, elapsed: t / 1000),
          );
          final List<String> now = scene.visibleIds;
          expect(
            now.where(gone.contains),
            isEmpty,
            reason: '$size 在 $t ms 又放回了滚走的消息',
          );
          gone.addAll(before.where((String id) => !now.contains(id)));
          before = now;
        }
        expect(gone, isNotEmpty);
        scene.advance(size, const LyricVisualizerTick(timeMs: 0, elapsed: 73));
        expect(scene.visibleIds.first, 'title');
      }
    });
  });

  group('widget', () {
    testWidgets('default tuning', (WidgetTester tester) async {
      await pumpVisualizerAcross(tester, cappellaVisualizerEntry);
    });

    testWidgets('color avatars, no stickers, chaotic', (
      WidgetTester tester,
    ) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        intensity: LyricVisualizerIntensity.chaotic,
        tuning: const <String, Object?>{
          kCappellaTuningAvatarSource: 'color',
          kCappellaTuningShowEmo: false,
        },
      );
    });

    testWidgets('generated avatars, calm', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        intensity: LyricVisualizerIntensity.calm,
        tuning: const <String, Object?>{kCappellaTuningAvatarSource: 'builtin'},
      );
    });

    testWidgets('custom packs selected (no store in tests) + theme + audio', (
      WidgetTester tester,
    ) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        tuning: const <String, Object?>{
          kCappellaTuningAvatarSource: 'custom',
          kCappellaTuningEmojiSource: 'custom',
        },
        theme: const LyricVisualizerTheme(
          fontWeight: FontWeight.w700,
          intensity: LyricVisualizerIntensity.chaotic,
        ),
        audio: SyntheticVisualizerAudio(),
      );
    });

    testWidgets('line-level timeline', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        timeline: sampleLineTimeline(),
        timesMs: const <int>[0, 600, 1500, 3100, 4500, 5900, 7000],
      );
    });

    testWidgets('motion off', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        motion: false,
        playing: false,
      );
    });

    testWidgets('narrow phone', (WidgetTester tester) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        size: const Size(390, 844),
      );
    });

    testWidgets('long song on a narrow phone, seeking backwards', (
      WidgetTester tester,
    ) async {
      await pumpVisualizerAcross(
        tester,
        cappellaVisualizerEntry,
        timeline: _plainTimeline(40),
        size: const Size(390, 844),
        timesMs: const <int>[0, 30000, 60000, 79000, 10000, 2000],
      );
    });
  });
}
