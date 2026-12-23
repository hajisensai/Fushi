import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatar_picker.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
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
        avatars: <String, String>{'B': b, kTtsNarrator: 'gone.png'},
      );
      expect(
        ttsCastAvatarImages(
          cast,
          dir,
          audiobookAgentIndex(const <String>['A', 'B']),
        ).keys,
        <int>[3],
      );
    });
  });

  test('设头像分本书 / 系列两层；移除的是正在显示的那一层', () {
    final SeriesCastProfile series = SeriesCastProfile(seriesKey: 's');
    final TtsCast cast = TtsCast()..series = series.voices;
    bool set(String? avatar, TtsVoiceScope scope) => setTtsCastAvatar(
      cast: cast,
      series: series,
      speaker: 'A',
      avatar: avatar,
      scope: scope,
    );

    expect(set('book.png', TtsVoiceScope.book), isFalse);
    expect(set('series.png', TtsVoiceScope.series), isTrue);
    expect(cast.avatars, isEmpty, reason: '本书的覆盖让开');
    expect(cast.avatarOf('A'), 'series.png');

    set('book.png', TtsVoiceScope.book);
    expect(set(null, TtsVoiceScope.book), isFalse);
    expect(cast.avatarOf('A'), 'series.png', reason: '只清本书的');
    expect(set(null, TtsVoiceScope.book), isTrue);
    expect(cast.avatarOf('A'), isNull);
  });

  test('书中插画：书序去重，跳过行内小图、越界路径和不存在的文件', () {
    png('book/a.png', 600, 800);
    png('book/gaiji.png', 16, 16);
    png('book/b.png', 800, 600);
    png('outside.png', 600, 800);
    expect(
      scanTtsCastAvatarSources((
        extractDir: p.join(tmp.path, 'book'),
        srcs: <String>[
          'a.png',
          'gaiji.png',
          '../outside.png',
          'gone.png',
          'b.png',
          'a.png',
        ],
      )).map(p.basename),
      <String>['a.png', 'b.png'],
    );
  });

  testWidgets('书中插画网格：点一张返回它；没有图时说明', (WidgetTester tester) async {
    final File a = png('a.png', 60, 80);
    String? picked;
    Future<void> open(List<String> images) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async => picked = await showDialog<String>(
                  context: context,
                  builder: (_) => TtsCastBookImageDialog(
                    images: Future<List<String>>.value(images),
                  ),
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
    }

    await open(<String>[a.path]);
    await tester.tap(find.byKey(const ValueKey<String>('tts-cast-avatar-0')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(picked, a.path);

    await open(const <String>[]);
    expect(find.text(t.audiobook_studio_cast_avatar_no_images), findsOneWidget);
  });
}
