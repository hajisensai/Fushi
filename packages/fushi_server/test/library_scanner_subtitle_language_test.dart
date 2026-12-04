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
import 'support/test_database_roots.dart';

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
    await bindServerTestDatabaseRoots(db);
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
    await LibraryScanner(db: db, subtitleLanguage: subtitleLanguage).scanAll(
      <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'v',
          path: libraryRoot.path,
          kind: SourceLibraryKind.video,
        ),
      ],
    );
    final String? sub = localSubtitleSourceText(
      (await VideoBookRepository(db).listAll()).single.subtitleSource,
    );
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

  /// 两份只标中文、分不出繁简的候选。只按文件名挑时选中的是 `.chi`，所以每条用例都把
  /// **想要的**书写系统写进 `.zh`、相反的写进 `.chi`：只有读正文重挑才能挑对。
  void writeChineseCandidates({required bool traditionalInZh}) {
    String srt(String line) =>
        '1\n00:00:01,000 --> 00:00:03,000\n$line\n\n'
        '2\n00:00:04,000 --> 00:00:06,000\n$line\n';
    const String simplified = '这是简体中文的对话，我们说话时会这样写。这里还有国际电视节目。';
    const String traditional = '這是繁體中文的對話，我們說話時會這樣寫。這裡還有國際電視節目。';
    for (final String name in <String>['movie.ja.srt', 'movie.en.srt']) {
      File(p.join(libraryRoot.path, name)).deleteSync();
    }
    File(
      p.join(libraryRoot.path, 'movie.zh.srt'),
    ).writeAsStringSync(srt(traditionalInZh ? traditional : simplified));
    File(
      p.join(libraryRoot.path, 'movie.chi.srt'),
    ).writeAsStringSync(srt(traditionalInZh ? simplified : traditional));
  }

  test('subtitle_language: zh-Hant，标记分不出繁简时读正文挑繁体', () async {
    writeChineseCandidates(traditionalInZh: true);
    expect(await scannedSubtitle('zh-Hant'), 'movie.zh.srt');
  });

  test('subtitle_language: zh-Hans，标记分不出繁简时读正文挑简体', () async {
    writeChineseCandidates(traditionalInZh: false);
    expect(await scannedSubtitle('zh-Hans'), 'movie.zh.srt');
  });
}
