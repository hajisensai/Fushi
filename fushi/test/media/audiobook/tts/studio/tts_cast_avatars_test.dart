import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatar_picker.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cast_avatars'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File png(String name, int width, int height) => File(p.join(tmp.path, name))
    ..createSync(recursive: true)
    ..writeAsBytesSync(img.encodePng(img.Image(width: width, height: height)));

  testWidgets('存盘缩到上限、每次新名字；越界名字与缺文件按没设处理', (WidgetTester tester) async {
    await tester.runAsync(() async {
      final Directory dir = Directory(p.join(tmp.path, 'avatars'));
      final File source = png('src.png', 900, 900);
      final String a = await saveTtsCastAvatar(dir, source);
      final String b = await saveTtsCastAvatar(dir, source);
      expect(a, isNot(b));
      final Uint8List bytes = ttsCastAvatarFile(dir, a)!.readAsBytesSync();
      expect(img.decodePng(bytes)!.width, kTtsCastAvatarMaxPixels);
      expect(dir.listSync(), hasLength(2), reason: '不留 .tmp');

      expect(ttsCastAvatarFile(dir, '../src.png'), isNull);
      expect(ttsCastAvatarFile(dir, 'gone.png'), isNull);
      expect(ttsCastAvatarFile(dir, null), isNull);

      await deleteTtsCastAvatar(dir, a);
      expect(ttsCastAvatarFile(dir, a), isNull);
      await deleteTtsCastAvatar(dir, '../src.png');
      expect(source.existsSync(), isTrue);

      final TtsCast cast = TtsCast(
        avatars: <String, List<CastAvatar>>{
          'B': <CastAvatar>[CastAvatar(file: b, book: 'v', section: 0)],
          kTtsNarrator: const <CastAvatar>[
            CastAvatar(file: 'gone.png', book: 'v', section: 0),
          ],
        },
      );
      png('avatars/$b.smile.png', 64, 64);
      final BookPortraits portraits =
          ttsCastAvatarImages(
                cast,
                dir,
                audiobookAgentIndex(const <String>['A', 'B']),
                book: 'v',
                section: 2,
                volumes: const <String>['v'],
              )
              as BookPortraits;
      expect(portraits.keys, <int>[3]);
      expect(portraits.reactions.keys, <BookReaction>[(3, BookMood.smile)]);
    });
  });

  testWidgets('裁剪：按源图像素取方块并缩到上限；不给取正中；越界抛；删头像连表情图一起删', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(() async {
      // 左半红右半蓝，2000×1000。
      final img.Image two = img.Image(width: 2000, height: 1000);
      img.fillRect(
        two,
        x1: 0,
        y1: 0,
        x2: 999,
        y2: 999,
        color: img.ColorRgb8(255, 0, 0),
      );
      img.fillRect(
        two,
        x1: 1000,
        y1: 0,
        x2: 1999,
        y2: 999,
        color: img.ColorRgb8(0, 0, 255),
      );
      final File source = File(p.join(tmp.path, 'two.png'))
        ..writeAsBytesSync(img.encodePng(two));
      Future<img.Image> cut(TtsCastAvatarCrop? crop) async =>
          img.decodePng(await encodeTtsCastAvatar(source, crop: crop))!;
      (num, num) redBlue(img.Image i, int x, int y) =>
          (i.getPixel(x, y).r, i.getPixel(x, y).b);

      final img.Image right = await cut((x: 1100, y: 100, size: 800));
      expect((right.width, right.height), (512, 512));
      expect(redBlue(right, 5, 256), (0, 255));
      expect(redBlue(right, 506, 256), (0, 255));
      // 框比上限小：不放大。
      final img.Image small = await cut((x: 10, y: 10, size: 100));
      expect((small.width, small.height), (100, 100));
      expect(redBlue(small, 50, 50), (255, 0));
      final img.Image centre = await cut(null);
      expect((centre.width, centre.height), (512, 512));
      expect(redBlue(centre, 5, 256), (255, 0));
      expect(redBlue(centre, 506, 256), (0, 255));
      for (final TtsCastAvatarCrop bad in <TtsCastAvatarCrop>[
        (x: 1500, y: 0, size: 600),
        (x: -1, y: 0, size: 10),
        (x: 0, y: 0, size: 0),
      ]) {
        await expectLater(
          cut(bad),
          throwsA(
            isA<TtsCastAvatarCropOutOfRange>().having(
              (TtsCastAvatarCropOutOfRange e) => (e.width, e.height),
              'size',
              (2000, 1000),
            ),
          ),
        );
      }

      final Directory dir = Directory(p.join(tmp.path, 'avatars'));
      final String name = await saveTtsCastAvatar(dir, source);
      png('avatars/${ttsCastReactionName(name, BookMood.sad)}', 8, 8);
      expect(ttsCastReactionFiles(dir, name).keys, <BookMood>[BookMood.sad]);
      await deleteTtsCastAvatar(dir, name);
      expect(dir.listSync(), isEmpty);
    });
  });

  test('书中插画：书序去重，跳过行内小图、越界路径和不存在的文件', () {
    png('book/a.png', 600, 800);
    png('book/gaiji.png', 16, 16);
    png('book/b.png', 800, 600);
    png('outside.png', 600, 800);
    expect(
      scanTtsCastAvatarSources((
        extractDir: p.join(tmp.path, 'book'),
        images: <({String src, int section})>[
          (src: 'a.png', section: 0),
          (src: 'gaiji.png', section: 1),
          (src: '../outside.png', section: 1),
          (src: 'gone.png', section: 1),
          (src: 'b.png', section: 4),
          (src: 'a.png', section: 5),
        ],
      )).map(
        (TtsCastBookImage i) =>
            (p.basename(i.path), i.section, i.width, i.height),
      ),
      <(String, int, int, int)>[('a.png', 0, 600, 800), ('b.png', 4, 800, 600)],
    );
  });

  Future<T? Function()> openDialog<T>(
    WidgetTester tester,
    Widget dialog,
  ) async {
    T? result;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async => result = await showDialog<T>(
                context: context,
                builder: (_) => dialog,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return () => result;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('插画网格：能换到系列的别的卷，返回图、卷和章', (WidgetTester tester) async {
    final File b = png('b.png', 60, 80);
    final TtsCastPickedImage? Function() result =
        await openDialog<TtsCastPickedImage>(
          tester,
          TtsCastBookImageDialog(
            volumes: const <TtsCastVolume>[
              (bookKey: 'v1', title: '第一卷'),
              (bookKey: 'v2', title: '第二卷'),
            ],
            initial: 'v1',
            load: (String book) async => <TtsCastBookImage>[
              if (book == 'v2')
                (path: b.path, section: 3, width: 60, height: 80),
            ],
          ),
        );
    expect(find.text(t.audiobook_studio_cast_avatar_no_images), findsOneWidget);
    await tester.tap(find.text('第一卷'));
    await settle(tester);
    await tester.tap(find.text('第二卷'));
    await settle(tester);
    final Finder image = find.byKey(
      const ValueKey<String>('tts-cast-avatar-image-0'),
    );
    expect(image, findsOneWidget);
    await tester.tap(image);
    await settle(tester);
    expect(result(), (
      bookKey: 'v2',
      image: (path: b.path, section: 3, width: 60, height: 80),
    ));
  });

  testWidgets('插画读不出来显示加载出错，不当成没有插画', (WidgetTester tester) async {
    await openDialog<TtsCastPickedImage>(
      tester,
      TtsCastBookImageDialog(
        volumes: const <TtsCastVolume>[(bookKey: 'v1', title: '第一卷')],
        initial: 'v1',
        load: (_) async => throw StateError('x'),
      ),
    );
    expect(find.text(t.error_load_failed), findsOneWidget);
    expect(find.text(t.audiobook_studio_cast_avatar_no_images), findsNothing);
  });

  testWidgets('头像管理框：列出起点与只用于本书的，移除返回那一张', (WidgetTester tester) async {
    const CastAvatar shared = CastAvatar(file: 'a', book: 'v1', section: 0);
    const CastAvatar own = CastAvatar(file: 'b', book: 'v2', section: 3);
    final TtsCastAvatarChoice? Function() result =
        await openDialog<TtsCastAvatarChoice>(
          tester,
          TtsCastAvatarDialog(
            speakerLabel: '花子',
            avatars: const <CastAvatar>[shared, own],
            fileOf: (_) => null,
            startLabelOf: (CastAvatar a) => '${a.book}-${a.section}',
            ownOf: (CastAvatar a) => a == own,
            scopeLabel: t.audiobook_studio_voice_scope_series,
          ),
        );
    expect(
      find.text(t.audiobook_studio_cast_avatar_from(place: 'v1-0')),
      findsOneWidget,
    );
    expect(find.text(t.audiobook_studio_voice_scope_book), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-cast-avatar-b-remove')),
    );
    await settle(tester);
    expect(result(), (action: TtsCastAvatarAction.remove, avatar: own));
  });
}
