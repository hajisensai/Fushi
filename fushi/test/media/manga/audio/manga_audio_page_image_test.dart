import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ai/ai_manga_audio_assistant.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart';
import 'package:image/image.dart' as img;

void main() {
  final img.Image rgba = img.Image(width: 1000, height: 2000, numChannels: 4);
  img.fill(rgba, color: img.ColorRgba8(120, 60, 200, 128));
  for (final MapEntry<String, Uint8List> e in <String, Uint8List>{
    'png': img.encodePng(rgba),
    'gif': img.encodeGif(img.Image(width: 1000, height: 2000)),
  }.entries) {
    test('带 alpha / GIF 的大页图也缩到长边上限再发（${e.key}）', () async {
      final Directory dir = Directory.systemTemp.createTempSync('annotate_img');
      addTearDown(() => dir.deleteSync(recursive: true));
      final String name = 'p.${e.key}';
      final File file = File('${dir.path}/$name')..writeAsBytesSync(e.value);
      final AiChatImage? image = await loadMangaAnnotatePageImage(
        MangaAnnotateVolume(
          row: EpubBookRow(
            bookKey: 'book',
            uid: 'uid',
            title: 'book',
            epubPath: 'manga.json',
            extractDir: rootRegistry.toStored(dir.path),
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 0,
            format: 'manga',
            completedStampAt: 0,
          ),
          payload: MokuroPayload(
            images: <MokuroImage>[
              MokuroImage(
                url: name,
                size: const MokuroSize(1000, 2000),
                blocks: const <MokuroBlock>[],
              ),
            ],
          ),
          pageFiles: <String, File>{name: file},
        ),
        0,
      );
      expect(image!.mimeType, 'image/jpeg');
      final img.Image sent = img.decodeJpg(Uint8List.fromList(image.bytes))!;
      expect((sent.width, sent.height), (640, kMangaAnnotateImageMaxSide));
    });
  }
}
