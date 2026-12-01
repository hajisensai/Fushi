import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 服务端配置 `subtitle_language` 经扫描宿主端口（`preferredSubtitleLanguage`）进引擎：
/// 视频挑同名外挂字幕按它排序（与 app 共用一份扫描器后仍生效，E1 复审拍板）。
void main() {
  late Directory tmp;
  late Directory libraryRoot;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_sub_lang_');
    libraryRoot = Directory(p.join(tmp.path, 'library'))..createSync();
    final ServerPaths paths = ServerPaths(p.join(tmp.path, 'data'));
    await paths.ensureLayout();
    enginePaths = paths;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    File(p.join(libraryRoot.path, 'movie.mkv')).writeAsStringSync('x');
    File(p.join(libraryRoot.path, 'movie.ja.srt')).writeAsStringSync('1');
    File(p.join(libraryRoot.path, 'movie.en.srt')).writeAsStringSync('1');
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<String?> scannedSubtitle(String subtitleLanguage) async {
    await LibraryScanner(
      db: db,
      subtitleLanguage: subtitleLanguage,
      extractCovers: false,
    ).scanAll(<LibraryRootConfig>[
      LibraryRootConfig(
        id: 'v',
        path: libraryRoot.path,
        kind: SourceLibraryKind.video,
      ),
    ]);
    final String? sub = (await VideoBookRepository(
      db,
    ).listAll()).single.subtitleSource;
    return sub == null ? null : p.basename(sub);
  }

  test('subtitle_language: en → 挂 .en 字幕', () async {
    expect(await scannedSubtitle('en'), 'movie.en.srt');
  });

  test('subtitle_language: ja → 挂 .ja 字幕', () async {
    expect(await scannedSubtitle('ja'), 'movie.ja.srt');
  });

  test('subtitle_language 留空（自动）：几种语言混着时不猜', () async {
    expect(await scannedSubtitle(''), isNull);
  });
}
